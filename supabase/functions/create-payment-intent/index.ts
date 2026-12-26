// ═══════════════════════════════════════════════════════════════════
// create-payment-intent  –  Supabase Edge Function (Stripe)
//
// Crea un PaymentIntent por el monto total + MSI fee (si aplica).
// El grupo siempre recibe group_earnings (sin MSI fee).
// El MSI fee queda como revenue adicional de DARICEFY.
//
// Body: { reservation_id, msi_months? }
// Requiere: STRIPE_SECRET_KEY en Supabase Secrets
// ═══════════════════════════════════════════════════════════════════

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { MSI_FEE_RATES } from '../_shared/constants.ts';

const supabase = createClient(
  Deno.env.get('SUPABASE_URL')!,
  Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
);

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

function jsonResponse(body: Record<string, unknown>, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}


function calcMsiFee(totalPrice: number, months: number): number {
  if (months <= 1) return 0;
  return Math.round(totalPrice * (MSI_FEE_RATES[months] ?? 0));
}

/**
 * Monto mínimo que Stripe exige POR PLAZO en meses sin intereses:
 * 3 meses $300, 6 → $600, 9 → $900, 12 → $1200 (MXN).
 * docs.stripe.com/payments/mx-installments#fees
 *
 * Antes no se comprobaba aquí y la app usaba un mínimo plano de $300 para
 * todos los plazos: un cobro de $500 a 12 meses pasaba el filtro de la app y
 * Stripe lo rechazaba sin que nadie supiera por qué.
 */
function msiMinimoMxn(months: number): number {
  return months > 1 ? months * 100 : 0;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });

  try {
    // ── Autenticar al usuario llamante ──────────────────────────────
    const authHeader = req.headers.get('Authorization') ?? '';
    const jwt = authHeader.replace('Bearer ', '').trim();
    if (!jwt) return jsonResponse({ error: 'No autorizado' }, 401);

    const { data: { user }, error: authErr } = await supabase.auth.getUser(jwt);
    if (authErr || !user) return jsonResponse({ error: 'No autorizado' }, 401);

    // ── Leer body ───────────────────────────────────────────────────
    const body = await req.json();
    const { reservation_id, msi_months: bodyMsiMonths } = body;
    if (!reservation_id) return jsonResponse({ error: 'reservation_id es requerido' }, 400);

    // ── Leer la reserva ─────────────────────────────────────────────
    const { data: res, error: resErr } = await supabase
      .from('reservations')
      .select('id, total_price, base_price, client_id, status, payment_status, msi_months, event_country, currency_code, group:groups(name)')
      .eq('id', reservation_id)
      .single();

    if (resErr || !res) return jsonResponse({ error: 'Reserva no encontrada' }, 404);
    if (res.client_id !== user.id) return jsonResponse({ error: 'Sin permiso' }, 403);

    const terminalStatuses = ['cancelled', 'rejected', 'expired', 'completed'];
    if (terminalStatuses.includes(res.status)) {
      return jsonResponse({ error: 'Esta reserva ya no puede procesarse.' }, 400);
    }
    if (['paid', 'fully_paid'].includes(res.payment_status ?? '')) {
      return jsonResponse({ error: 'Esta reserva ya fue pagada.' }, 400);
    }

    // ── Stripe secret key ───────────────────────────────────────────
    const stripeKey = Deno.env.get('STRIPE_SECRET_KEY');
    if (!stripeKey) return jsonResponse({ error: 'STRIPE_SECRET_KEY no configurado.' }, 500);

    // ── Detectar moneda por país del evento ─────────────────────────
    // MX → mxn  |  US → usd
    // MSI solo aplica en MXN (producto México de Stripe).
    const stripeCurrency = (res.event_country === 'US' || res.currency_code === 'USD') ? 'usd' : 'mxn';
    const isUsd          = stripeCurrency === 'usd';

    // ── Determinar MSI months ───────────────────────────────────────
    // MSI exclusivo de MXN. Para USD forzar 1 pago.
    let msiMonths: number = isUsd ? 1 : (bodyMsiMonths ?? res.msi_months ?? 1);
    const totalPrice      = res.total_price ?? 0;
    const msiFeeAmount    = isUsd ? 0 : calcMsiFee(totalPrice, msiMonths);
    const chargeAmount    = totalPrice + msiFeeAmount;
    // Mínimo: 50 centavos de la moneda correspondiente (Stripe exige $0.50 USD, ~$10 MXN)
    const minCentavos     = isUsd ? 50 : 1000;
    const amountCentavos  = Math.max(Math.round(chargeAmount * 100), minCentavos);

    // El plazo tiene su propio mínimo. Se revisa ANTES de registrar nada y de
    // llamar a Stripe: así el cliente lee por qué no se puede, en vez de un
    // error crudo del proveedor.
    if (!isUsd && msiMonths > 1 && chargeAmount < msiMinimoMxn(msiMonths)) {
      return jsonResponse({
        error: `Para pagar a ${msiMonths} meses el total debe ser de al menos $${msiMinimoMxn(msiMonths)} MXN. `
             + 'Elige menos meses o paga en una sola exhibición.',
      }, 400);
    }

    // ── Guardar MSI en la reserva (service_role bypassa RLS) ────────
    if (msiMonths > 1 || msiFeeAmount > 0) {
      await supabase
        .from('reservations')
        .update({ msi_months: msiMonths, msi_fee_amount: msiFeeAmount })
        .eq('id', reservation_id);
      console.log(`[PI] MSI guardado: reservation=${reservation_id} msi_months=${msiMonths} msi_fee=${msiFeeAmount}`);
    }

    // ── F2.2: captura inmutable del checkout (payment_attempts) ─────
    // Se registra ANTES de tocar Stripe, con la MISMA clave que el
    // Idempotency-Key de más abajo. Si ya existe un PaymentIntent
    // 'created' para esta clave, se reutiliza — jamás se crea un
    // segundo PI ni se entrega una referencia sin captura local.
    // La clave lleva TAMBIEN el plazo. Con solo el importe, dos intentos
    // del mismo monto pero distinto plazo mandaban parametros diferentes
    // bajo la misma Idempotency-Key, y Stripe contesta error en vez de
    // crear el cobro.
    const clientKey = `pi_${reservation_id}_${amountCentavos}_${msiMonths}m`;
    let attemptRow: any = null;
    {
      const { data: inserted, error: insErr } = await supabase
        .from('payment_attempts')
        .insert({
          provider:              'stripe',
          client_key:            clientKey,
          reservation_id,
          expected_amount_minor: amountCentavos,
          currency:              stripeCurrency.toUpperCase(),
          method:                'card',
          discount_minor:        0,
          msi_months:            msiMonths,
          msi_fee_minor:         Math.round(msiFeeAmount * 100),
          status:                'creating',
        })
        .select()
        .single();

      if (insErr) {
        // Conflicto por client_key repetido (reintento del mismo checkout)
        const { data: existing } = await supabase
          .from('payment_attempts')
          .select('*')
          .eq('provider', 'stripe')
          .eq('client_key', clientKey)
          .maybeSingle();
        attemptRow = existing;
      } else {
        attemptRow = inserted;
      }
    }

    // Si ya hay un PI 'created' para esta clave, reutilizarlo tal cual.
    if (attemptRow?.status === 'created' && attemptRow?.provider_order_id) {
      const existingRes = await fetch(
        `https://api.stripe.com/v1/payment_intents/${attemptRow.provider_order_id}`,
        { headers: { Authorization: `Bearer ${stripeKey}` } },
      );
      const existingPi = await existingRes.json() as any;
      if (existingRes.ok && existingPi.status === 'succeeded') {
        // Carrera rara: Stripe ya cobró pero el webhook aún no marcó la
        // reserva — NUNCA crear un segundo PI sobre un cobro ya exitoso.
        return jsonResponse({ error: 'Esta reserva ya fue pagada.' }, 400);
      }
      if (existingRes.ok && existingPi.status !== 'canceled') {
        console.log(`[PI] Reutilizando PaymentIntent existente ${existingPi.id} (client_key=${clientKey})`);
        return jsonResponse({
          client_secret:     existingPi.client_secret,
          payment_intent_id: existingPi.id,
          total_price:       totalPrice,
          msi_fee_amount:    msiFeeAmount,
          charge_amount:     chargeAmount,
          amount_centavos:   amountCentavos,
          msi_months:        msiMonths,
          currency:          stripeCurrency,
        });
      }
    }

    // ── Obtener o crear Stripe Customer para este usuario ───────────
    const { data: profile } = await supabase
      .from('profiles')
      .select('stripe_customer_id, full_name')
      .eq('id', user.id)
      .single();

    let stripeCustomerId: string = profile?.stripe_customer_id ?? '';

    // El id guardado puede ser de OTRO modo (prueba vs real) o de un cliente
    // borrado. Pasarlo igual hace que Stripe conteste 400 "No such customer" y
    // el PaymentIntent NUNCA se cree — el cobro muere antes de empezar y sin
    // dejar rastro en Stripe.
    //
    // Pasó de verdad: la cuenta pasó a modo real el 10-sep-2026 y los dos
    // clientes guardados se habían creado antes, en modo prueba. Por eso
    // "antes jalaba" y después ya no: el mismo id dejó de existir al cambiar
    // de modo. Se comprueba y, si no existe, se vuelve a crear abajo.
    if (stripeCustomerId) {
      const checkRes = await fetch(
        `https://api.stripe.com/v1/customers/${stripeCustomerId}`,
        { headers: { Authorization: `Bearer ${stripeKey}` } },
      );
      if (!checkRes.ok) {
        console.warn(`[Stripe] Customer guardado no existe en este modo (${stripeCustomerId}); se crea uno nuevo.`);
        stripeCustomerId = '';
      }
    }

    if (!stripeCustomerId) {
      const custRes = await fetch('https://api.stripe.com/v1/customers', {
        method: 'POST',
        headers: {
          Authorization:  `Bearer ${stripeKey}`,
          'Content-Type': 'application/x-www-form-urlencoded',
        },
        body: new URLSearchParams({
          email:               user.email ?? '',
          name:                profile?.full_name ?? '',
          'metadata[user_id]': user.id,
        }),
      });
      const cust = await custRes.json() as any;
      if (!custRes.ok) {
        console.error('[Stripe] Error creando customer:', JSON.stringify(cust));
        return jsonResponse({ error: 'Error al crear perfil de pago' }, 502);
      }
      stripeCustomerId = cust.id;
      await supabase
        .from('profiles')
        .update({ stripe_customer_id: stripeCustomerId })
        .eq('id', user.id);
      console.log(`[Stripe] Customer creado: ${stripeCustomerId}`);
    }

    const groupName = (res.group as any)?.name ?? 'Grupo musical';

    // ── Crear PaymentIntent ─────────────────────────────────────────
    const piBody = new URLSearchParams({
      amount:                     String(amountCentavos),
      currency:                   stripeCurrency,
      customer:                   stripeCustomerId,
      description:                `Pago total – ${groupName}`,
      'metadata[reservation_id]': reservation_id,
      'metadata[client_id]':      user.id,
      'metadata[payment_mode]':   msiMonths > 1 ? 'full_msi' : 'full',
      'metadata[total_price]':    String(totalPrice),
      'metadata[msi_months]':     String(msiMonths),
      'metadata[msi_fee_amount]': String(msiFeeAmount),
      'metadata[currency]':       stripeCurrency,
    });

    // Meses sin intereses: SOLO cuando el cliente eligió un plazo.
    //
    // Antes se encendía en TODO pago en pesos, incluido "1 pago". Eso traía dos
    // problemas reales:
    //   1. Fuga de dinero: el cliente elegía "Tarjeta" (sin recargo) y la hoja
    //      de pago le ofrecía igual meses sin intereses. Stripe le cobra a
    //      Daricefy la comisión del plazo (hasta 12.5%) y aquí no se le había
    //      cobrado ni un peso de recargo.
    //   2. Si la cuenta no tiene meses sin intereses activados, Stripe rechaza
    //      el PaymentIntent — y con esto encendido siempre, tumbaba TAMBIÉN los
    //      pagos normales con tarjeta en pesos.
    // Requisitos de Stripe: cuenta de Stripe México, moneda MXN y el método
    // activado en el Dashboard (docs.stripe.com/payments/mx-installments).
    if (!isUsd && msiMonths > 1) {
      piBody.set('payment_method_options[card][installments][enabled]', 'true');
      // Con installments, Stripe exige tarjeta explícita.
      piBody.set('payment_method_types[]', 'card');
    } else {
      piBody.set('automatic_payment_methods[enabled]', 'true');
    }

    // Idempotency-Key garantiza que si el cliente llama dos veces con el mismo
    // reservation_id, Stripe reutiliza el PaymentIntent existente en lugar de
    // crear uno nuevo — elimina el riesgo de doble cargo.
    const stripeRes = await fetch('https://api.stripe.com/v1/payment_intents', {
      method: 'POST',
      headers: {
        Authorization:      `Bearer ${stripeKey}`,
        'Content-Type':     'application/x-www-form-urlencoded',
        'Idempotency-Key':  clientKey,
      },
      body: piBody,
    });

    const stripeData = await stripeRes.json() as any;

    if (!stripeRes.ok) {
      // El motivo se GUARDA (sql/801). Antes solo iba a la consola y el intento
      // se quedaba en 'creating' para siempre: imposible saber despues si fallo
      // por la cuenta, por el plazo, por el monto o por la tarjeta.
      const motivo = stripeData?.error?.message
        ?? stripeData?.error?.code
        ?? 'Error al crear PaymentIntent en Stripe';
      console.error('[Stripe] Error:', JSON.stringify(stripeData));
      await supabase
        .from('payment_attempts')
        .update({ status: 'failed', last_error: String(motivo).slice(0, 500), failed_at: new Date().toISOString() })
        .eq('provider', 'stripe')
        .eq('client_key', clientKey);
      return jsonResponse({ error: motivo }, 502);
    }

    console.log(
      `[Stripe] PI ${stripeData.id} | base=${totalPrice} msi_fee=${msiFeeAmount} total=${chargeAmount} ` +
      `centavos=${amountCentavos} | msi=${msiMonths}m | customer=${stripeCustomerId}`
    );

    // F2.2: cerrar la captura — SOLO ahora se entrega el checkout al cliente.
    await supabase
      .from('payment_attempts')
      .update({ provider_order_id: stripeData.id, status: 'created' })
      .eq('provider', 'stripe')
      .eq('client_key', clientKey);

    return jsonResponse({
      client_secret:     stripeData.client_secret,
      payment_intent_id: stripeData.id,
      total_price:       totalPrice,
      msi_fee_amount:    msiFeeAmount,
      charge_amount:     chargeAmount,
      amount_centavos:   amountCentavos,
      msi_months:        msiMonths,
      currency:          stripeCurrency,
    });

  } catch (err: any) {
    console.error('Error interno:', err);
    return jsonResponse({ error: err.message ?? 'Error interno' }, 500);
  }
});
