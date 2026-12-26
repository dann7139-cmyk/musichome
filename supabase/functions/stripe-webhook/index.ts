// ═══════════════════════════════════════════════════════════════════
// stripe-webhook  –  Supabase Edge Function
// Requiere: STRIPE_SECRET_KEY, STRIPE_WEBHOOK_SECRET en Supabase Secrets
// ═══════════════════════════════════════════════════════════════════

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import Stripe from 'https://esm.sh/stripe@13?target=deno&no-check=1';
import { resolveRefundClaimAction, applyRefundClaimAction } from '../_shared/refund_claim_guard.ts';

const SUPABASE_URL  = Deno.env.get('SUPABASE_URL')!;
const SERVICE_KEY   = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;

const supabase = createClient(SUPABASE_URL, SERVICE_KEY);

export async function handleRequest(req: Request): Promise<Response> {
  const sigHeader     = req.headers.get('stripe-signature') ?? '';
  const webhookSecret = Deno.env.get('STRIPE_WEBHOOK_SECRET') ?? '';
  const stripeKey     = Deno.env.get('STRIPE_SECRET_KEY') ?? '';
  const body          = await req.text();

  if (!stripeKey) {
    console.error('[Stripe Webhook] STRIPE_SECRET_KEY no configurado');
    return new Response('Internal Error', { status: 500 });
  }

  const stripe = new Stripe(stripeKey, {
    apiVersion: '2023-10-16',
    httpClient: Stripe.createFetchHttpClient(),
  });

  // ── Verificar firma ──────────────────────────────────────────────
  // Supabase Edge Runtime no soporta Deno.core — usar SubtleCryptoProvider
  // que usa la Web Crypto API nativa del runtime.
  let event: Stripe.Event;
  try {
    event = await stripe.webhooks.constructEventAsync(
      body,
      sigHeader,
      webhookSecret,
      undefined,
      Stripe.createSubtleCryptoProvider(),
    );
  } catch (err: any) {
    console.error('[Stripe Webhook] Firma inválida:', err.message);
    return new Response('Unauthorized', { status: 401 });
  }

  console.log(`[Stripe Webhook] Evento: ${event.type}`);

  // ── account.updated ─────────────────────────────────────────────
  // Dispara cada vez que Stripe modifica cualquier campo de la cuenta.
  // SIEMPRE evalúa el estado actual completo (no asumas "completado" por recibir el evento).
  if (event.type === 'account.updated') {
    const acct = event.data.object as Stripe.Account;

    // Misma lógica de producción que verify-stripe-account
    const currentlyDue: string[] = (acct as any).requirements?.currently_due ?? [];
    const pastDue:      string[] = (acct as any).requirements?.past_due        ?? [];

    const detailsSubmitted = !!acct.details_submitted;
    const noBlockingReqs   = currentlyDue.length === 0 && pastDue.length === 0;
    const onboardingDone   = detailsSubmitted && noBlockingReqs;
    const payoutsReady     = !!(acct.charges_enabled && acct.payouts_enabled);

    console.log(
      `[account.updated] ${acct.id}: ` +
      `details_submitted=${detailsSubmitted} ` +
      `currently_due=${currentlyDue.length} payouts=${acct.payouts_enabled}`,
    );

    if (onboardingDone) {
      // Actualizar grupos
      await supabase
        .from('groups')
        .update({ stripe_onboarding_completed: true })
        .eq('stripe_account_id', acct.id);

      // Actualizar perfiles individuales
      const profileUpdate: Record<string, unknown> = { stripe_onboarding_completed: true };
      if (payoutsReady) profileUpdate.stripe_payouts_enabled = true;

      const { error: profErr } = await supabase
        .from('profiles')
        .update(profileUpdate)
        .eq('stripe_account_id', acct.id);

      if (profErr) {
        // Fallback si stripe_payouts_enabled no existe aún (SQL 47 no ejecutado)
        await supabase
          .from('profiles')
          .update({ stripe_onboarding_completed: true })
          .eq('stripe_account_id', acct.id);
      }
    } else if (payoutsReady && detailsSubmitted) {
      // Stripe aprobó payouts pero aún hay documentos en revisión (pending_verification).
      // Solo actualizar stripe_payouts_enabled.
      await supabase
        .from('profiles')
        .update({ stripe_payouts_enabled: true })
        .eq('stripe_account_id', acct.id);
    }

    return new Response('OK', { status: 200 });
  }

  // ── account.application.authorized ──────────────────────────────
  // Fired when a connected account authorizes your platform.
  // No necesita acción DB — la cuenta ya existe en nuestro sistema.
  // Útil para logging / auditoría.
  if (event.type === 'account.application.authorized') {
    const acct = event.data.object as any;
    console.log(`[account.application.authorized] Cuenta ${acct.id} autorizó la plataforma.`);
    return new Response('OK', { status: 200 });
  }

  // ── Eventos informativos — sin acción requerida ──────────────────
  // charge.succeeded y charge.updated son consecuencias de payment_intent.succeeded;
  // ya los procesamos arriba. Devolver 200 evita el error de event loop.
  if (
    event.type === 'charge.succeeded' ||
    event.type === 'charge.updated'   ||
    event.type === 'charge.captured'
  ) {
    return new Response('OK', { status: 200 });
  }

  // ── payment_intent.succeeded ────────────────────────────────────
  if (event.type === 'payment_intent.succeeded') {
    const pi = event.data.object as Stripe.PaymentIntent;

    // 🔒 Guardia anti-manipulación: lo COBRADO (pi.amount) debe cubrir el
    // monto de la orden. Si no cuadra, NO se activa (y queda en logs).
    const paidMxn = (pi.amount_received ?? pi.amount ?? 0) / 100;
    const amountCovers = (expected: number | null | undefined): boolean => {
      if (expected == null) return false;
      // tolerancia de $1 por redondeos de centavos
      return paidMxn >= Number(expected) - 1;
    };

    // ── 🎁 ¿Es pago de un REGALO/donación a un grupo? ─────────────
    // create-gift-payment-intent (Stripe, mientras Conekta no tenga
    // tarjeta). Mismo patrón que la rama de regalo en conekta-webhook:
    // verifica que lo cobrado cubra el monto, y llama a la MISMA RPC
    // idempotente confirm_gift_payment (agnóstica del proveedor — el 2º
    // parámetro solo se guarda como payment_ref de texto).
    const giftOrderId = pi.metadata?.gift_order_id;
    if (giftOrderId) {
      const { data: giftRow } = await supabase
        .from('group_gifts').select('amount, status').eq('id', giftOrderId).single();

      if (giftRow?.status === 'paid') {
        console.log(`[Stripe Webhook] gift ${giftOrderId} ya estaba pagado (idempotente)`);
        return new Response('OK', { status: 200 });
      }
      if (!amountCovers(giftRow?.amount)) {
        console.error(`[Stripe Webhook] ⚠️ MISMATCH regalo ${giftOrderId}: cobrado=${paidMxn} orden=${giftRow?.amount} — NO se acredita`);
        return new Response('Amount mismatch', { status: 200 });
      }

      const { data: giftRes, error: giftErr } = await supabase.rpc('confirm_gift_payment', {
        p_group_gift_id:    giftOrderId,
        p_conekta_order_id: pi.id,   // se guarda como payment_ref (texto); aquí es el Stripe PI id
      });

      if (giftErr) {
        console.error('[Stripe Webhook] Error confirm_gift_payment:', giftErr.message);
        return new Response('DB Error', { status: 500 });  // Stripe reintenta — RPC idempotente
      }
      // La RPC devuelve {ok:false} como JSONB normal (no excepción) para
      // currency no soportada u otras validaciones — no dejar pasar como 200.
      if ((giftRes as any)?.ok === false && !(giftRes as any)?.skipped) {
        console.error('[Stripe Webhook] confirm_gift_payment rechazado:', JSON.stringify(giftRes));
        return new Response('Rejected', { status: 500 });
      }

      console.log(`[Stripe Webhook] 🎁 Regalo acreditado gift_order=${giftOrderId} pi=${pi.id}`);
      return new Response('OK', { status: 200 });
    }

    // ── ¿Es pago de recomendación? ────────────────────────────────
    const recOrderId = pi.metadata?.rec_order_id;
    if (recOrderId) {
      const { data: recOrder } = await supabase
        .from('recommendation_orders').select('amount').eq('id', recOrderId).single();
      if (!amountCovers(recOrder?.amount)) {
        console.error(`[Stripe Webhook] ⚠️ MISMATCH recomendación ${recOrderId}: cobrado=${paidMxn} orden=${recOrder?.amount} — NO se activa`);
        return new Response('Amount mismatch', { status: 200 });
      }

      const { error: recErr } = await supabase.rpc('confirm_recommendation_payment', {
        p_order_id:      recOrderId,
        p_mp_payment_id: pi.id,   // guardamos el Stripe PI id como referencia
      });

      if (recErr) {
        console.error('[Stripe Webhook] Error confirm_recommendation_payment:', recErr.message);
        return new Response('DB Error', { status: 500 });
      }

      console.log(`[Stripe Webhook] Recomendación activada: order_id=${recOrderId}`);
      return new Response('OK', { status: 200 });
    }

    // ── ¿Es pago de bidding? ─────────────────────────────────────
    const bidOrderId = pi.metadata?.bid_order_id;
    if (bidOrderId) {
      const { data: bidOrder } = await supabase
        .from('bid_orders').select('amount').eq('id', bidOrderId).single();
      if (!amountCovers(bidOrder?.amount)) {
        console.error(`[Stripe Webhook] ⚠️ MISMATCH bid ${bidOrderId}: cobrado=${paidMxn} orden=${bidOrder?.amount} — NO se activa`);
        return new Response('Amount mismatch', { status: 200 });
      }

      const { error: bidErr } = await supabase.rpc('confirm_bid_payment', {
        p_order_id:      bidOrderId,
        p_mp_payment_id: pi.id,
      });

      if (bidErr) {
        console.error('[Stripe Webhook] Error confirm_bid_payment:', bidErr.message);
        return new Response('DB Error', { status: 500 });
      }

      console.log(`[Stripe Webhook] Bid activado: order_id=${bidOrderId}`);
      return new Response('OK', { status: 200 });
    }

    // ── ¿Es pago de anuncio? ──────────────────────────────────────
    const adId = pi.metadata?.ad_id;
    if (adId) {
      const { data: adRow } = await supabase
        .from('advertisements').select('effective_price').eq('id', adId).single();
      if (!amountCovers(adRow?.effective_price)) {
        console.error(`[Stripe Webhook] ⚠️ MISMATCH anuncio ${adId}: cobrado=${paidMxn} orden=${adRow?.effective_price} — NO se activa`);
        return new Response('Amount mismatch', { status: 200 });
      }

      // Antes se ignoraba el error → Stripe no reintentaba y el pago
      // quedaba cobrado sin registrar. Ahora: error → 500 → reintento.
      const { error: adErr } = await supabase.rpc('mark_ad_payment', {
        p_ad_id:         adId,
        p_mp_payment_id: pi.id,
      });

      if (adErr) {
        console.error('[Stripe Webhook] Error mark_ad_payment:', adErr.message);
        return new Response('DB Error', { status: 500 });
      }

      console.log(`[Stripe Webhook] Anuncio confirmado: ad_id=${adId}`);
      return new Response('OK', { status: 200 });
    }

    // ── ¿Es el cobro MANUAL de Plus (create-plus-subscription, cuando la
    //    cuenta de Stripe no genera el payment_intent automático de la
    //    factura)? Se le avisa a Stripe que la factura quedó pagada
    //    (paid_out_of_band) — eso dispara customer.subscription.updated
    //    con status='active', que activa Plus por la ruta normal (abajo).
    const plusGroupId = pi.metadata?.plus_group_id;
    const plusInvoiceId = pi.metadata?.plus_invoice_id;
    if (plusGroupId && plusInvoiceId) {
      try {
        await stripe.invoices.pay(plusInvoiceId, { paid_out_of_band: true });

        const plusSubId = pi.metadata?.plus_subscription_id;
        const pmId = typeof pi.payment_method === 'string'
          ? pi.payment_method
          : (pi.payment_method as any)?.id ?? null;
        if (plusSubId && pmId) {
          // Guarda la tarjeta como default de la suscripción — sin esto,
          // la renovación del año que viene no tendría con qué cobrar.
          await stripe.subscriptions.update(plusSubId, { default_payment_method: pmId });
        }

        console.log(`[Plus] Invoice pagada out-of-band: invoice=${plusInvoiceId} group=${plusGroupId} pi=${pi.id}`);
      } catch (e: any) {
        console.error('[Plus] Error marcando invoice de Plus como pagada:', e.message);
        return new Response('Stripe error', { status: 500 });
      }
      return new Response('OK', { status: 200 });
    }

    // ── ¿Es pago de hora extra? ──────────────────────────────────
    const extraHourId = pi.metadata?.extra_hour_id;
    if (extraHourId) {
      let stripeFee: number | null = null;
      try {
        const chargeId = typeof pi.latest_charge === 'string'
          ? pi.latest_charge
          : (pi.latest_charge as any)?.id ?? null;
        if (chargeId) {
          const charge = await stripe.charges.retrieve(chargeId, {
            expand: ['balance_transaction'],
          });
          const bt = charge.balance_transaction as any;
          if (bt && typeof bt.fee === 'number') {
            stripeFee = bt.fee / 100;
          }
        }
      } catch (e: any) {
        console.warn('[Webhook] No se pudo obtener stripe fee extra_hour:', e.message);
      }

      const { data: extraData, error: extraErr } = await supabase.rpc(
        'confirm_extra_hour_stripe_payment',
        {
          p_extra_id:          extraHourId,
          p_stripe_payment_id: pi.id,
          p_amount_paid:       pi.amount / 100,
          p_currency:          (pi.currency ?? '').toUpperCase(),
          p_stripe_fee:        stripeFee,
        },
      );

      if (extraErr) {
        console.error('[Webhook] confirm_extra_hour_stripe_payment error:', extraErr.message);
        return new Response('DB Error', { status: 500 });
      }

      // La RPC devuelve {ok:false, ...} como JSONB normal (no excepción) para
      // currency_mismatch, invalid_status, extra_not_found, etc. — sin este
      // chequeo el webhook respondía 200 aunque no se hubiera acreditado nada.
      if (extraData?.ok === false) {
        console.error('[Webhook] confirm_extra_hour_stripe_payment rechazado:', JSON.stringify(extraData));
        return new Response('Rejected', { status: 500 });
      }

      console.log(`[Webhook] Extra hour paid: ${extraHourId}`);
      return new Response('OK', { status: 200 });
    }

    // ── ¿Es pago de reserva? ──────────────────────────────────────
    const reservationId = pi.metadata?.reservation_id;

    if (!reservationId) {
      console.error('[Stripe Webhook] Sin metadata reconocida en payment_intent:', pi.id);
      return new Response('OK', { status: 200 });
    }

    const paymentMethodId = typeof pi.payment_method === 'string'
      ? pi.payment_method
      : (pi.payment_method as any)?.id ?? null;

    // Guardar el payment_method en la reserva
    if (paymentMethodId) {
      await supabase
        .from('reservations')
        .update({ stripe_payment_method_id: paymentMethodId })
        .eq('id', reservationId);
    }

    // ── Obtener el fee real de Stripe desde balance_transaction ──────────────
    // El charge contiene la balance_transaction con el fee exacto cobrado.
    // provider_payment_id del gate = el CHARGE (no el PI) — se deriva aquí,
    // SIN esperar al retrieve (que solo es necesario para el fee).
    const chargeId = typeof pi.latest_charge === 'string'
      ? pi.latest_charge
      : (pi.latest_charge as any)?.id ?? null;

    let stripeFeeCentavos: number | null = null;
    try {
      if (chargeId) {
        const charge = await stripe.charges.retrieve(chargeId, {
          expand: ['balance_transaction'],
        });
        const balanceTx = charge.balance_transaction as any;
        if (balanceTx && typeof balanceTx.fee === 'number') {
          stripeFeeCentavos = balanceTx.fee; // YA en centavos — sin conversión
          console.log(`[Stripe Webhook] Fee real Stripe: ${stripeFeeCentavos} centavos (charge=${chargeId})`);
        }
      }
    } catch (feeErr: any) {
      console.warn('[Stripe Webhook] No se pudo obtener balance_transaction:', feeErr.message);
    }

    if (!chargeId) {
      // Sin charge no hay identidad de pago verificable — 500 para que
      // Stripe reintente (el redelivery del webhook sí trae latest_charge).
      console.error('[Stripe Webhook] payment_intent.succeeded sin latest_charge:', pi.id);
      return new Response('Missing charge', { status: 500 });
    }

    // MSI real = installments del PI; tarjeta normal = 'card'.
    const stripeMethod = (pi.payment_method_options as any)?.card?.installments?.plan
      ? 'card_msi' : 'card';

    // ── F2.2: gate de confirmación (locks, validación preventiva,
    //    idempotencia, tolerancia cero, acreditación atómica) ───────────
    const { data: gateResult, error: gateErr } = await supabase.rpc(
      'confirm_reservation_payment_v2',
      {
        p_provider:            'stripe',
        p_provider_order_id:   pi.id,
        p_provider_payment_id: chargeId,
        p_reservation_id:      reservationId,
        p_amount_minor:        pi.amount_received ?? pi.amount, // YA en centavos
        p_currency:            (pi.currency ?? 'mxn').toUpperCase(),
        p_method:              stripeMethod,
        p_fee_minor:           stripeFeeCentavos,
        p_fee_source:          stripeFeeCentavos != null ? 'stripe_balance_txn' : null,
        // Solo se usa si NO existe payment_attempts para este PI (pagos
        // creados antes del deploy de F2.2) — fuente: el propio evento
        // re-consultado de Stripe, no la reserva.
        p_legacy_expected: {
          amount_minor: Math.round(
            (Number(pi.metadata?.total_price ?? 0) + Number(pi.metadata?.msi_fee_amount ?? 0)) * 100,
          ),
          currency:        (pi.metadata?.currency ?? 'mxn').toUpperCase(),
          reservation_id:  reservationId,
        },
      },
    );

    if (gateErr) {
      // Excepción real de la RPC (parámetros inválidos, anomalía de agenda
      // inesperada) → transacción abortada por completo → reintentable.
      console.error('[Stripe Webhook] Error confirm_reservation_payment_v2:', gateErr.message);
      return new Response('DB Error', { status: 500 });
    }

    const gateOut = gateResult as { result?: string } | null;
    const result  = gateOut?.result;

    // Únicos códigos reintentables — CERO efectos escritos por diseño.
    if (result === 'temporary_lock_timeout' || result === 'temporary_retry') {
      console.warn(`[Stripe Webhook] ${result} para reserva ${reservationId} — Stripe reintentará`);
      return new Response(result, { status: 500 });
    }

    console.log(`[Stripe Webhook] confirm_reservation_payment_v2 → ${result} (reserva ${reservationId})`);

    // Cualquier otro resultado (blocked/mismatch/capture_missing/etc.) es
    // FINAL: ya quedó auditado + en cola si aplica. 200, sin reintento.
    if (result !== 'confirmed') {
      return new Response('OK', { status: 200 });
    }

    const amount    = pi.amount / 100;
    const eventDate = pi.metadata?.event_date ?? '';
    console.log(`[Stripe Webhook] Reserva ${reservationId} → pagada $${amount} | pm=${paymentMethodId}`);

    // ── Notificar a la banda completa (owner + miembros aceptados) ──────
    // El gate solo notifica al owner (g.owner_id); se preserva aquí el
    // comportamiento existente de avisar también a los miembros del grupo.
    // Solo en confirmaciones FRESCAS (nunca en already_processed).
    try {
      const { data: res2 } = await supabase
        .from('reservations')
        .select('group_id, event_date, currency_code, groups(owner_id, name)')
        .eq('id', reservationId)
        .single();

      const groupId  = res2?.group_id;
      const ownerId  = (res2?.groups as any)?.owner_id;
      const evDate   = res2?.event_date ?? eventDate;
      const currency = (res2?.currency_code ?? 'MXN') as string;

      if (groupId && ownerId) {
        const amountFmt = amount.toLocaleString('es-MX');
        const currLabel = currency === 'USD' ? 'USD' : 'MXN';
        const notifBody = `El cliente pagó $${amountFmt} ${currLabel} para el evento del ${evDate}. Tu ganancia queda reservada y se libera 12h después del evento.`;
        const notifData = { reservation_id: reservationId, screen: 'GroupReservations' };

        const notifications: any[] = [
          { user_id: ownerId, type: 'payment', title: '✅ Cliente confirmó el pago', body: notifBody, data: notifData },
        ];

        const { data: members } = await supabase
          .from('job_invitations')
          .select('invited_user_id')
          .eq('group_id', groupId)
          .in('invitation_type', ['membership', 'job'])
          .eq('status', 'accepted');

        (members ?? []).forEach((m: any) => {
          notifications.push({ user_id: m.invited_user_id, type: 'payment', title: '✅ Cliente confirmó el pago', body: notifBody, data: notifData });
        });

        await supabase.from('notifications').insert(notifications);
      }
    } catch (notifErr: any) {
      console.error('[Stripe Webhook] Error enviando notificación:', notifErr.message);
    }
  }

  // ── charge.refund.updated ─────────────────────────────────────────
  // Stripe dispara esto cuando un reembolso es procesado.
  if (event.type === 'charge.refund.updated' || event.type === 'charge.refunded') {
    const charge = event.data.object as any;
    const refund  = charge.refunds?.data?.[0] ?? charge; // charge.refund.updated tiene el refund directo

    const piId = charge.payment_intent ?? refund.payment_intent ?? null;
    if (!piId) return new Response('OK', { status: 200 });

    // Buscar la reserva por mp_payment_id (donde guardamos el PI id)
    const { data: res } = await supabase
      .from('reservations')
      .select('id, total_price')
      .eq('mp_payment_id', piId)
      .maybeSingle();

    if (!res) {
      console.log(`[Stripe Webhook] No se encontró reserva para PI ${piId} en refund event`);
      return new Response('OK', { status: 200 });
    }

    const refundAmount = (refund.amount ?? charge.amount_refunded ?? null) != null
      ? (refund.amount ?? charge.amount_refunded) / 100
      : null;
    const refundId = refund.id ?? null;

    // P1F: NUNCA asumir que este refund es 'full'. Se consulta el claim
    // (creado por process-refund ANTES de llamar a Stripe) para saber si
    // en realidad es una cancelación de cliente o de grupo — y en ese
    // caso completar settle_cancellation/settle_group_cancellation
    // directamente (nunca la RPC genérica), sin importar si este webhook
    // ganó la carrera contra process-refund o llegó después.
    const decision = await resolveRefundClaimAction(SUPABASE_URL, SERVICE_KEY, 'stripe', piId);

    if (decision.action === 'already_done') {
      console.log(`[Stripe Webhook] claim=${decision.claimId} ya estaba 'done' — idempotente, sin cambios (reserva=${res.id})`);
    } else {
      const outcome = await applyRefundClaimAction(
        SUPABASE_URL, SERVICE_KEY, res.id, refundId, refundAmount, decision,
        { provider: 'stripe', providerPaymentId: piId },
      );
      if (!outcome.ok) {
        console.error(`[Stripe Webhook] Error ${outcome.rpc} (decision=${decision.action}):`, JSON.stringify(outcome.result));
      } else if (outcome.rpc === 'none_fail_closed') {
        console.warn(`[Stripe Webhook] FAIL CLOSED — sin claim, sin RPC contable ejecutada (reserva=${res.id}) logged=${outcome.result.logged} notified=${outcome.result.notified}`);
      } else {
        const skipped = 'skipped' in outcome && outcome.skipped;
        console.log(`[Stripe Webhook] ${outcome.rpc}${skipped ? ' (skip, ya liquidado por otra vía)' : ''}: reserva=${res.id} amount=${refundAmount} decision=${decision.action}`);
      }
    }
  }

  // ── charge.dispute.created / charge.dispute.closed ───────────────────
  // Contracargo bancario real (cliente le dice a su banco "no reconozco
  // este cargo") — distinto de charge.refunded (reembolso voluntario de
  // arriba). Petición real 2026-09-22: "que pasa si un cliente paga a
  // meses pero le pone que cargo no reconocido" — antes esto no se
  // procesaba en absoluto. handle_chargeback_created cancela la reserva si
  // el evento no ha pasado, revierte el dinero ya liberado al grupo (puede
  // dejarlo en deuda, se netea contra sus próximos eventos — mismo
  // mecanismo que resolve_dispute/sql/427), y notifica a los admins del
  // país correspondiente + al grupo.
  if (event.type === 'charge.dispute.created') {
    const dispute = event.data.object as any;
    const piId = dispute.payment_intent ?? null;
    if (!piId) {
      console.warn('[Stripe Webhook] charge.dispute.created sin payment_intent:', dispute.id);
    } else {
      const { data, error } = await supabase.rpc('handle_chargeback_created', {
        p_stripe_dispute_id: dispute.id,
        p_payment_intent_id: piId,
        p_amount: (dispute.amount ?? 0) / 100,
        p_currency: (dispute.currency ?? 'mxn').toUpperCase(),
        p_reason: dispute.reason ?? null,
      });
      if (error) console.error('[Stripe Webhook] handle_chargeback_created:', error.message);
      else console.log('[Stripe Webhook] chargeback creado:', JSON.stringify(data));
    }
  }

  if (event.type === 'charge.dispute.closed') {
    const dispute = event.data.object as any;
    const { data, error } = await supabase.rpc('handle_chargeback_closed', {
      p_stripe_dispute_id: dispute.id,
      p_status: dispute.status ?? 'lost',
    });
    if (error) console.error('[Stripe Webhook] handle_chargeback_closed:', error.message);
    else console.log('[Stripe Webhook] chargeback cerrado:', JSON.stringify(data));
  }

  // ── Verificación Plus — Subscriptions ────────────────────────────
  // Estos handlers gestionan el ciclo de vida de Plus.
  // activate_plus / deactivate_plus son SECURITY DEFINER y solo accesibles
  // por service_role (que es como corre este webhook).

  // customer.subscription.created — trial iniciado
  // customer.subscription.updated — cambio de estado (trialing→active, etc.)
  if (
    event.type === 'customer.subscription.created' ||
    event.type === 'customer.subscription.updated'
  ) {
    const sub    = event.data.object as any;
    const groupId = sub.metadata?.group_id as string | undefined;

    // 📣 Las suscripciones de PUBLICIDAD (Recomendado/Destacado) NO son
    // Plus: se activan solo con dinero real en invoice.paid (abajo).
    if (sub.metadata?.promo_sub_kind) {
      return new Response('OK', { status: 200 });
    }

    if (groupId) {
      const isActive = sub.status === 'trialing' || sub.status === 'active';

      if (isActive) {
        // Stripe 2026 API envía timestamps como string ISO o como Unix number
        const toISO = (v: any): string => {
          if (!v) return new Date(Date.now() + 7 * 24 * 60 * 60 * 1000).toISOString();
          if (typeof v === 'string') return new Date(v).toISOString();
          return new Date(v * 1000).toISOString();
        };
        const expiresAt = toISO(sub.current_period_end ?? sub.trial_end);
        const { error: actErr } = await supabase.rpc('activate_plus', {
          p_group_id:   groupId,
          p_sub_id:     sub.id,
          p_expires_at: expiresAt,
          p_status:     sub.status,
        });
        if (actErr) {
          console.error(`[Plus] activate_plus error (${event.type}):`, actErr.message);
        } else {
          console.log(`[Plus] Activado: group=${groupId} status=${sub.status} expires=${expiresAt}`);
        }
      } else if (sub.status === 'canceled' || sub.status === 'unpaid') {
        const { error: deactErr } = await supabase.rpc('deactivate_plus', { p_sub_id: sub.id });
        if (deactErr) {
          console.error(`[Plus] deactivate_plus error (${event.type}):`, deactErr.message);
        } else {
          console.log(`[Plus] Desactivado: group=${groupId} reason=${sub.status}`);
        }
      } else if (sub.status === 'past_due') {
        // Stripe reintentará el cobro automáticamente — is_plus_active NO se toca.
        // Solo se actualiza el status en plus_subscriptions para que PlusDashboardCard
        // pueda mostrar el aviso de pago pendiente al grupo.
        const { error: pdErr } = await supabase
          .from('plus_subscriptions')
          .update({ status: 'past_due' })
          .eq('stripe_subscription_id', sub.id);
        if (pdErr) {
          console.error(`[Plus] Error registrando past_due: sub=${sub.id}`, pdErr.message);
        } else {
          console.log(`[Plus] past_due registrado: group=${groupId} sub=${sub.id} — is_plus_active sin cambio`);
        }
      }
    }

    return new Response('OK', { status: 200 });
  }

  // invoice.paid — renovación automática exitosa (mes 2, mes 3, etc.)
  if (event.type === 'invoice.paid') {
    const inv   = event.data.object as any;
    const subId = inv.subscription as string | undefined;

    if (subId) {
      // Recuperar la suscripción para obtener los metadatos y la nueva fecha de expiración
      const subRes = await fetch(`https://api.stripe.com/v1/subscriptions/${subId}`, {
        headers: { Authorization: `Bearer ${stripeKey}` },
      });
      const subData = await subRes.json();
      const groupId  = subData?.metadata?.group_id as string | undefined;

      // 📣 Suscripciones de PUBLICIDAD: renovar Recomendado/Destacado
      // (RPCs idempotentes de sql/497) y salir — NO tocan Plus.
      const promoKind = subData?.metadata?.promo_sub_kind as string | undefined;
      if (promoKind) {
        const amountMxn = (inv.amount_paid ?? 0) / 100;
        if (amountMxn <= 0) return new Response('OK', { status: 200 });

        if (promoKind === 'rec' && subData?.metadata?.rec_group_id) {
          // rec_days: 7 (semanal) o 30 (mensual) — cuánto extiende cada cobro
          const recDays = parseInt(subData?.metadata?.rec_days ?? '7', 10) || 7;
          const { error: recSubErr } = await supabase.rpc('renew_recommendation_subscription', {
            p_group_id:   subData.metadata.rec_group_id,
            p_payment_id: inv.id,
            p_amount:     amountMxn,
            p_days:       recDays,
          });
          if (recSubErr) {
            console.error('[PromoSub] renew_recommendation error:', recSubErr.message);
            return new Response('DB Error', { status: 500 });
          }
          console.log(`[PromoSub] Recomendado renovado: group=${subData.metadata.rec_group_id}`);
        } else if (promoKind === 'sponsored' && subData?.metadata?.sponsored_ad_id) {
          const { error: sponErr } = await supabase.rpc('renew_sponsored_subscription', {
            p_ad_id:      subData.metadata.sponsored_ad_id,
            p_payment_id: inv.id,
            p_amount:     amountMxn,
          });
          if (sponErr) {
            console.error('[PromoSub] renew_sponsored error:', sponErr.message);
            return new Response('DB Error', { status: 500 });
          }
          console.log(`[PromoSub] Destacado renovado: ad=${subData.metadata.sponsored_ad_id}`);
        }
        return new Response('OK', { status: 200 });
      }

      if (groupId && (subData?.current_period_end ?? subData?.trial_end)) {
        const rawEnd = subData.current_period_end ?? subData.trial_end;
        const expiresAt = typeof rawEnd === 'string'
          ? new Date(rawEnd).toISOString()
          : new Date(rawEnd * 1000).toISOString();
        const { error: actErr } = await supabase.rpc('activate_plus', {
          p_group_id:   groupId,
          p_sub_id:     subId,
          p_expires_at: expiresAt,
          p_status:     'active',
        });
        if (actErr) {
          console.error('[Plus] activate_plus error (invoice.paid):', actErr.message);
        } else {
          console.log(`[Plus] Renovado: group=${groupId} expires=${expiresAt}`);
        }
      }
    }

    return new Response('OK', { status: 200 });
  }

  // invoice.payment_failed — cobro fallido (fallo de tarjeta, fondos insuficientes)
  // FIX R1: log-only. Stripe reintentará automáticamente (Smart Retry, hasta ~4 intentos en ~14 días).
  // Desactivar aquí provocaba que el badge desapareciera en el primer intento aunque la tarjeta
  // se cobrara exitosamente en el siguiente intento.
  // La desactivación definitiva ocurre únicamente en:
  //   • customer.subscription.updated  (status = 'unpaid')  — reintentos agotados
  //   • customer.subscription.deleted                        — cancelación definitiva
  if (event.type === 'invoice.payment_failed') {
    const inv        = event.data.object as any;
    const subId      = inv.subscription as string | undefined;
    const attemptNum = inv.attempt_count ?? '?';
    console.log(`[Plus] Pago fallido intento #${attemptNum} (sub=${subId ?? 'unknown'}) — sin acción, Stripe reintentará`);
    return new Response('OK', { status: 200 });
  }

  // customer.subscription.deleted — suscripción cancelada definitivamente
  if (event.type === 'customer.subscription.deleted') {
    const sub = event.data.object as any;
    // 📣 Publicidad: nada que apagar — el Recomendado/Destacado ya pagado
    // sigue hasta su ends_at y el cron lo expira solo.
    if (sub.metadata?.promo_sub_kind) {
      console.log(`[PromoSub] Suscripción cancelada: ${sub.id} (${sub.metadata.promo_sub_kind}) — vence sola en ends_at`);
      return new Response('OK', { status: 200 });
    }
    const { error: deactErr } = await supabase.rpc('deactivate_plus', { p_sub_id: sub.id });
    if (deactErr) {
      console.error('[Plus] deactivate_plus error (subscription.deleted):', deactErr.message);
    } else {
      console.log(`[Plus] Suscripción eliminada: sub=${sub.id}`);
    }

    return new Response('OK', { status: 200 });
  }

  return new Response('OK', { status: 200 });
}

if (import.meta.main) {
  Deno.serve(handleRequest);
}
