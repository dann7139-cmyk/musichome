/**
 * QuotePaymentScreen — Checkout propio de Daricefy (misma cara para programadas
 * y express). El cliente elige método y el PROVEEDOR se enruta por método,
 * sin que el cliente vea marcas:
 *   · Tarjeta / SPEI / Efectivo → Conekta (Hosted Checkout, México)
 *   · Pagar a meses (MSI)       → Stripe (mensualidades reales, hasta que
 *                                  Conekta habilite MSI)
 *   · BNPL                      → oculto hasta habilitar en Conekta
 *
 * Diseño config-driven (PAYMENT_METHODS): activar/ocultar un método es cambiar
 * `enabled`. Es la base del router por país futuro (MX→Conekta / US→Stripe):
 * la capa de proveedor vive detrás de PAY_MX_WITH_CONEKTA + el switch por método.
 *
 * Modos:
 *   - route.params.quote        → cotización nueva: crea evento + reserva + paga
 *   - route.params.reservation  → reserva existente sin pago: va directo al cobro
 */
import React, { useEffect, useRef, useState } from 'react';
import {
  ActivityIndicator,
  Alert,
  Animated,
  Image,
  KeyboardAvoidingView,
  Modal,
  Platform,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  View,
} from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
// Alias: `Calendar` ya está tomado por el ícono de lucide en este archivo.
import { Calendar as DatePickerCalendar } from 'react-native-calendars';
import * as ImagePicker from 'expo-image-picker';
import * as ImageManipulator from 'expo-image-manipulator';
import {
  ArrowLeft, BadgeCheck, Calendar, CheckCircle, ChevronDown, Copy, Lock,
  MapPin, Music2, RotateCcw, Shield, Wallet, ImagePlus, X, Trash2,
} from 'lucide-react-native';
import * as Clipboard from 'expo-clipboard';
import { useStripe } from '@stripe/stripe-react-native';
import { useTranslation } from 'react-i18next';
import { hasTransferOffer } from '../../components/quote/TransferSavings';
import type { TFunction } from 'i18next';
import { supabase } from '../../config/supabase';
import { COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import { calculateFinancedPrice, calculateMonthlyPayment, PUBLIC_MSI_FEE_RATES } from '../../utils/publicPricing';
import { startConektaCheckout, fetchConektaReference, ConektaMethod, ConektaReference } from '../../utils/conektaCheckout';
import { getClientActiveEvents, resolveEventContext } from '../../utils/eventBuilder';

// Fecha -> 'YYYY-MM-DD' en hora LOCAL. No se usa toISOString porque eso pasa a
// UTC y después de las ~18:00 de México devolvería el día siguiente.
const toYmd = (d: Date): string => {
  const mm = String(d.getMonth() + 1).padStart(2, '0');
  const dd = String(d.getDate()).padStart(2, '0');
  return `${d.getFullYear()}-${mm}-${dd}`;
};

// Mínimo de Stripe para meses sin intereses: $100 MXN por cada mes del plazo
// (3 → $300, 6 → $600, 9 → $900, 12 → $1,200).
const msiMinimoMxn = (months: number) => months * 100;

// Meses ofrecidos en "Pagar a meses" (tasas reales desde PUBLIC_MSI_FEE_RATES).
const MSI_MONTHS = [3, 6, 9, 12];

// ⚠️ ROLLOUT COBRO MX: true = México cobra con Conekta (Hosted Checkout);
// false = fallback Stripe (intacto, para el router por país / US). Apagable al instante.
const PAY_MX_WITH_CONEKTA = true;

// ── Métodos del checkout Daricefy (config-driven) ──────────────────────────
// `enabled: false` → el método se OCULTA hasta que lo habilitemos en Conekta.
// Activar uno nuevo (BNPL, Apple/Google Pay…) = poner enabled:true aquí; el
// checkout lo muestra automáticamente sin rediseñar nada.
interface PayMethodDef {
  key: ConektaMethod;
  enabled: boolean;
  emoji: string;
  title: string;
  tag?: string;            // etiqueta corta ("Sin tarjeta", "Tarjeta de crédito")
  recommended?: boolean;   // ⭐ Recomendado
  comingSoon?: boolean;    // visible pero deshabilitado con "Próximamente"
  lines: string[];         // bullets descriptivos
  expandsMonths?: boolean; // despliega el selector 3/6/9/12 (solo 'msi')
}

// Textos de los métodos vienen de i18n (t) — la función se llama dentro del
// componente, donde el hook useTranslation ya está disponible.
const getPaymentMethods = (t: TFunction): PayMethodDef[] => [
  {
    // Pedido 2026-12-21: apagar el pago COMPLETO con tarjeta (este método,
    // la tarjeta de un solo cobro) para empujar al cliente hacia el anticipo
    // por transferencia, que al admin no le cobra Stripe. NO toca 'msi'
    // (pagar a meses, otro método) ni 'spei'/'cash' (Conekta, OXXO/SPEI):
    // esos tres son caminos de cobro distintos y siguen intactos.
    // enabled:false en vez de borrar el bloque: un solo valor para reactivarlo.
    key: 'card', enabled: false, emoji: '💳', title: t('quotePaymentScreen.methods.card.title'),
    lines: [
      t('quotePaymentScreen.methods.card.line1'),
      t('quotePaymentScreen.methods.card.line2'),
      t('quotePaymentScreen.methods.card.line3'),
    ],
  },
  {
    key: 'spei', enabled: true, emoji: '🏦', title: t('quotePaymentScreen.methods.spei.title'),
    tag: t('quotePaymentScreen.methods.spei.tag'),
    lines: [
      t('quotePaymentScreen.methods.spei.line1'),
      t('quotePaymentScreen.methods.spei.line2'),
    ],
  },
  {
    key: 'cash', enabled: true, emoji: '🏪', title: t('quotePaymentScreen.methods.cash.title'),
    tag: t('quotePaymentScreen.methods.cash.tag'),
    lines: [
      t('quotePaymentScreen.methods.cash.line1'),
      t('quotePaymentScreen.methods.cash.line2'),
    ],
  },
  {
    key: 'msi', enabled: true, emoji: '📅', title: t('quotePaymentScreen.methods.msi.title'),
    tag: t('quotePaymentScreen.methods.msi.tag'), expandsMonths: true,
    lines: [t('quotePaymentScreen.methods.msi.line1')],
  },
  {
    // BNPL vía Conekta (Aplazo min $20, Creditea min $500, sin máximo).
    // Registro de producción enviado 2026-07-11; la página de Conekta da
    // "error inesperado" hasta que validen la cuenta (~48h) → se muestra
    // como PRÓXIMAMENTE (visible, no seleccionable). Al validar:
    // comingSoon: false y probar con Aplazo +52 9902949001 / OTP 123456.
    key: 'bnpl', enabled: true, comingSoon: true, emoji: '💰', title: t('quotePaymentScreen.methods.bnpl.title'),
    tag: t('quotePaymentScreen.methods.bnpl.tag'),
    lines: [
      t('quotePaymentScreen.methods.bnpl.line1'),
      t('quotePaymentScreen.methods.bnpl.line2'),
    ],
  },
];

export default function QuotePaymentScreen({ route, navigation }: any) {
  const { t, i18n } = useTranslation();
  const { quote, reservation: existingRes } = route.params as { quote?: any; reservation?: any };
  const { initPaymentSheet, presentPaymentSheet } = useStripe();
  const PAYMENT_METHODS = getPaymentMethods(t);

  // Derivar datos de display desde cotización o reserva existente
  const baseTotal     = existingRes ? (existingRes.total_price ?? 0) : (quote?.total_amount ?? 0);
  // Solo para ETIQUETA visual — no afecta montos cobrados ni al proveedor.
  const payCurrency   = (existingRes?.currency_code ?? quote?.currency_code ?? 'MXN') === 'USD' ? 'USD' : 'MXN';
  const groupName     = existingRes?.group?.name ?? quote?.group?.name ?? t('quotePaymentScreen.genericGroupName');
  const groupImage    = existingRes?.group?.profile_image ?? quote?.group?.profile_image ?? null;
  const eventDateRaw  = existingRes?.event_date ?? quote?.event_date ?? null;
  const address       = existingRes?.address
    ?? [quote?.event_address, quote?.event_municipio, quote?.event_estado].filter(Boolean).join(', ')
    ?? '';
  const durationHours = existingRes?.hours_count
    ?? existingRes?.quote?.duration_hours
    ?? quote?.duration_hours
    ?? '?';

  const [loading, setLoading]         = useState(false);
  const [busyKey, setBusyKey]         = useState<string | null>(null); // método/mes en proceso (spinner localizado)
  const [mesesOpen, setMesesOpen]     = useState(false);               // despliegue del selector de meses
  const [paid, setPaid]               = useState(false);
  const [paidResId, setPaidResId]     = useState<string | null>(null);
  const [paidAmount, setPaidAmount]   = useState(0);                   // monto realmente cobrado (para pantalla de éxito)
  // sql/585 (Fase 1) — event_id resuelto para esta reserva (nuevo o
  // reutilizado), disponible en la pantalla de éxito para el botón real
  // "agregar otro proveedor". Null si por algún motivo no se pudo determinar.
  const [addonEventCtx, setAddonEventCtx] = useState<{ eventId: string; eventDate: string | null; eventAddress: string | null } | null>(null);
  // Pago pendiente SPEI/efectivo: datos para re-mostrar la CLABE/referencia
  // en la app (la página de Conekta la enseña unos segundos y redirige).
  const [pendingRef, setPendingRef]       = useState<ConektaReference | null>(null);
  const [pendingMethod, setPendingMethod] = useState<'spei' | 'cash' | null>(null);
  const [copied, setCopied]               = useState(false);

  // ── sql/773 — anticipo por transferencia con comprobante ─────────────────
  // Solo aplica cuando la reserva YA existe (modo `existingRes`): la RPC pide
  // un reservation_id, y en el modo cotización la reserva todavía no se creó.
  const [transferInfo, setTransferInfo]     = useState<any | null>(null);
  const transferOffer = hasTransferOffer(transferInfo);
  const [transferOpen, setTransferOpen]     = useState(false);
  const [transferAmount, setTransferAmount] = useState('');
  const [transferRef, setTransferRef]       = useState('');
  const [transferUri, setTransferUri]       = useState<string | null>(null);
  const [transferSaving, setTransferSaving] = useState(false);
  const [pickingReceipt, setPickingReceipt] = useState(false);
  const [receiptReady, setReceiptReady] = useState(false);
  const receiptLoading = pickingReceipt || (!!transferUri && !receiptReady);
  const receiptBusy = receiptLoading || transferSaving;

  const removeReceipt = () => {
    setTransferUri(null);
    setReceiptReady(false);
  };
  // Fecha REAL en que el cliente hizo la transferencia, que no tiene por qué
  // ser hoy: puede haber transferido ayer y subir el comprobante después. El
  // admin la coteja contra su banco, así que importa que sea la verdadera.
  const [transferDate, setTransferDate]         = useState<Date>(new Date());
  const [transferDateOpen, setTransferDateOpen] = useState(false);
  // Límites del calendario. Se calculan en el efecto y NO en el render: leer la
  // hora durante el render es impuro y el resultado cambiaría en cada repintado.
  const [transferBounds, setTransferBounds] = useState<{ min: string; max: string } | null>(null);

  // Hay un anticipo en curso: comprobante esperando revisión, o anticipo ya
  // aprobado. En ambos casos los métodos de PAGO COMPLETO quedan bloqueados.
  const anticipoEnCurso = !!transferInfo
    && (transferInfo.ya_enviado === true || transferInfo.payment_status === 'deposit_paid');

  useEffect(() => {
    if (!existingRes?.id) return;
    let alive = true;
    (async () => {
      const { data, error } = await supabase.rpc('client_get_deposit_instructions', {
        p_reservation_id: existingRes.id,
      }).setHeader('x-daricefy-pricing', 'transfer100');
      if (!alive) return;
      if (error || !(data as any)?.ok) {
        // Silencioso a propósito: si la RPC no está aplicada todavía, la
        // opción simplemente no aparece y el resto del checkout sigue igual.
        setTransferInfo(null);
        return;
      }
      setTransferInfo(data);
      if ((data as any).minimo != null) setTransferAmount(String((data as any).minimo));
    })();
    return () => { alive = false; };
  }, [existingRes?.id]);

  const pickTransferReceipt = async () => {
    if (receiptBusy) return;
    setPickingReceipt(true);
    try {
      const res = await ImagePicker.launchImageLibraryAsync({
        mediaTypes: ['images'], quality: 0.8, allowsEditing: false,
      });
      if (res.canceled) return;
      if (!res.assets?.[0]?.uri) {
        Alert.alert(t('quotePaymentScreen.transfer.receiptError'));
        return;
      }
      setReceiptReady(false);
      try {
        const small = await ImageManipulator.manipulateAsync(
          res.assets[0].uri,
          [{ resize: { width: 1200 } }],
          { compress: 0.7, format: ImageManipulator.SaveFormat.JPEG },
        );
        setTransferUri(small.uri);
      } catch {
        setTransferUri(res.assets[0].uri);
      }
    } catch {
      Alert.alert(t('quotePaymentScreen.transfer.receiptError'));
    } finally {
      setPickingReceipt(false);
    }
  };

  // Sube la foto al bucket privado y registra el comprobante. NO confirma el
  // evento: eso lo hace el admin al cotejar contra el banco.
  const submitTransferProof = async () => {
    if (!existingRes?.id) return;
    const monto = parseFloat(transferAmount);
    if (!transferAmount || isNaN(monto) || monto <= 0) {
      Alert.alert(t('quotePaymentScreen.transfer.invalidAmountTitle'), t('quotePaymentScreen.transfer.invalidAmountMsg'));
      return;
    }
    if (transferOffer && (monto < Number(transferInfo.minimo) || monto > Number(transferInfo.transfer_total))) {
      Alert.alert(t('quotePaymentScreen.transfer.invalidAmountTitle'), i18n.language.startsWith('en')
        ? 'The amount is outside the discounted payment range. If you already transferred, contact support before paying again.'
        : 'El importe está fuera del rango con descuento. Si ya transferiste, contacta a soporte antes de volver a pagar.');
      return;
    }
    if (!transferUri) {
      Alert.alert(t('quotePaymentScreen.transfer.missingReceiptTitle'), t('quotePaymentScreen.transfer.missingReceiptMsg'));
      return;
    }

    setTransferSaving(true);
    try {
      const { data: sess } = await supabase.auth.getSession();
      const uid = sess.session?.user.id;
      if (!uid) throw new Error(t('quotePaymentScreen.transfer.sessionError'));

      // La ruta DEBE empezar con el uid: la RPC y la policy del bucket lo exigen.
      const path = `${uid}/${existingRes.id}_${Date.now()}.jpg`;
      const buf  = await fetch(transferUri).then(r => r.arrayBuffer());
      const { error: upErr } = await supabase.storage
        .from('deposit-proofs')
        .upload(path, buf, { contentType: 'image/jpeg', upsert: false });
      if (upErr) throw new Error(upErr.message);

      const { data, error } = await supabase.rpc('client_submit_deposit_proof', {
        p_reservation_id: existingRes.id,
        p_receipt_path: path,
        p_declared_amount: monto,
        p_transferred_at: transferDate.toISOString(),
        p_transfer_reference: transferRef.trim() || null,
        p_note: transferOffer ? 'daricefy:transfer100' : null,
      }).setHeader('x-daricefy-pricing', 'transfer100');
      if (error || (data as any)?.ok === false) {
        const err = (data as any)?.error ?? error?.message;
        const msg = err === 'proof_already_pending' ? t('quotePaymentScreen.transfer.errAlreadyPending')
          : err === 'transfer_terms_changed' ? (i18n.language.startsWith('en')
            ? 'The offer changed. Keep your receipt and contact support before paying again.'
            : 'La oferta cambió. Conserva tu comprobante y contacta a soporte antes de volver a pagar.')
          : err === 'already_paid'        ? t('quotePaymentScreen.transfer.errAlreadyPaid')
          : err === 'amount_above_total'  ? t('quotePaymentScreen.transfer.errAboveTotal')
          : err === 'receipt_file_not_found' ? t('quotePaymentScreen.transfer.errReceiptLost')
          : err ?? t('quotePaymentScreen.transfer.errGeneric');
        throw new Error(msg);
      }

      setTransferOpen(false);
      setTransferUri(null);
      setTransferRef('');
      setTransferInfo((prev: any) => prev ? { ...prev, ya_enviado: true } : prev);
      Alert.alert(
        t('quotePaymentScreen.transfer.sentTitle'),
        t('quotePaymentScreen.transfer.sentMsg'),
      );
    } catch (e: any) {
      Alert.alert(t('quotePaymentScreen.transfer.errTitle'), e.message ?? t('quotePaymentScreen.transfer.errGeneric'));
    } finally {
      setTransferSaving(false);
    }
  };

  // Animación del checkmark de éxito
  const checkScale = useRef(new Animated.Value(0)).current;
  const checkOp    = useRef(new Animated.Value(0)).current;

  // Pulso del pill "⭐ Recomendado" — guía al cliente al mejor método
  const recPulse = useRef(new Animated.Value(1)).current;
  useEffect(() => {
    const loop = Animated.loop(Animated.sequence([
      Animated.timing(recPulse, { toValue: 1.12, duration: 650, useNativeDriver: true }),
      Animated.timing(recPulse, { toValue: 1,    duration: 650, useNativeDriver: true }),
    ]));
    loop.start();
    return () => loop.stop();
  }, []);
  useEffect(() => {
    if (!paid) return;
    Animated.parallel([
      Animated.spring(checkScale, { toValue: 1, tension: 60, friction: 8, useNativeDriver: true }),
      Animated.timing(checkOp,   { toValue: 1, duration: 300, useNativeDriver: true }),
    ]).start();
  }, [paid]);

  // Monto que cobraría cada método (para display). group_earnings nunca cambia.
  const chargeFor = (method: ConektaMethod, months = 1): number => {
    if (method === 'msi')  return calculateFinancedPrice(baseTotal, months);
    return baseTotal;
  };

  const eventDateStr = eventDateRaw
    ? new Date(eventDateRaw + 'T12:00:00').toLocaleDateString('es-MX', {
        weekday: 'long', year: 'numeric', month: 'long', day: 'numeric',
      })
    : '—';

  // Cobro unificado: el cliente elige un método del checkout Daricefy y se abre
  // el Hosted Checkout de Conekta. Mismo camino para programadas y express.
  const pay = async (method: ConektaMethod, months = 1) => {
    if (loading) return;

    // Monto mínimo solo aplica a "pagar a meses", y es POR PLAZO: Stripe pide
    // $300 a 3 meses, $600 a 6, $900 a 9 y $1,200 a 12
    // (docs.stripe.com/payments/mx-installments). Antes aquí había un mínimo
    // plano de $300 para todos: un cobro de $500 a 12 meses pasaba este filtro
    // y Stripe lo rechazaba con un error crudo (revisado 2026-12-26).
    if (method === 'msi') {
      const minimoDelPlazo = msiMinimoMxn(months);
      if (calculateFinancedPrice(baseTotal, months) < minimoDelPlazo) {
        Alert.alert(
          t('quotePaymentScreen.errors.insufficientAmountTitle'),
          t('quotePaymentScreen.errors.insufficientAmountMessage', { minAmount: minimoDelPlazo }),
        );
        return;
      }
    }

    setBusyKey(method === 'msi' ? `msi-${months}` : method);
    setLoading(true);
    try {
      const { data: sd } = await supabase.auth.getSession();
      const clientId = sd.session?.user.id;
      if (!clientId) throw new Error(t('quotePaymentScreen.errors.noSession'));

      let reservationId: string;

      if (existingRes) {
        // Modo reserva existente: saltar creación, ir directo al pago
        reservationId = existingRes.id;
        if (existingRes.event_id) {
          setAddonEventCtx({ eventId: existingRes.event_id, eventDate: existingRes.event_date ?? null, eventAddress: existingRes.address ?? null });
        }
      } else {
        // Modo cotización nueva: crear reserva + aceptar cotización.
        //
        // Resolver evento sigue siendo del lado de la app (Alert.alert es
        // UI, no puede vivir en SQL) — solo importa de verdad para
        // cotizaciones viejas sin su propio event_id.
        const activeEvents = quote.event_id ? [] : await getClientActiveEvents();
        const resolvedEventId = await resolveEventContext({
          t,
          presetEventId: quote.event_id ?? null,
          activeEvents,
        });

        // sql/593 (2026-09-01) — UNA sola llamada atómica en vez de
        // insert+update por separado. Hallazgo real del recorrido de los
        // 3 roles: una falla de red justo entre ambos pasos podía dejar
        // la cotización "viva" con una reserva ya creada, y un reintento
        // podía duplicarla (riesgo real de doble cobro). Idempotente:
        // reintentar tras eso regresa la MISMA reserva, no otra.
        const { data: acceptResult, error: acceptErr } = await supabase.rpc('client_accept_quote', {
          p_quote_id:   quote.id,
          p_event_id:   resolvedEventId,
          p_msi_months: months,
        });
        if (acceptErr || !acceptResult?.ok) {
          const code = acceptErr?.message ?? acceptResult?.error ?? '';
          if (code.includes('date_blocked') || code.includes('date_taken')) {
            throw new Error(t('quotePaymentScreen.errors.dateBlocked'));
          }
          if (code.includes('daily_event_limit')) {
            throw new Error(t('quotePaymentScreen.errors.dailyLimit'));
          }
          if (code.includes('time_overlap')) {
            throw new Error(t('quotePaymentScreen.errors.timeOverlap'));
          }
          if (code.includes('event_group_limit_reached')) {
            throw new Error(t('quotePaymentScreen.errors.groupLimitReached'));
          }
          throw new Error(t('quotePaymentScreen.errors.reservationCreateFailed'));
        }

        reservationId = acceptResult.reservation_id;
        const eventId: string = acceptResult.event_id;
        setAddonEventCtx({ eventId, eventDate: quote.event_date ?? null, eventAddress: address || null });

        // Solo en una aceptación nueva de verdad — un reintento
        // idempotente ya notificó la primera vez.
        if (quote.group?.owner_id && !acceptResult.already_accepted) {
          await supabase.from('notifications').insert({
            user_id: quote.group.owner_id,
            type:    'quote_accepted',
            title:   t('quotePaymentScreen.notifications.quoteAcceptedTitle'),
            body:    t('quotePaymentScreen.notifications.quoteAcceptedBody', { amount: baseTotal.toLocaleString(), currency: payCurrency }),
            data:    { quote_id: quote.id, reservation_id: reservationId },
          });
        }
      }

      // ── Router de cobro POR MÉTODO ──────────────────────────────────
      //   SPEI / Efectivo         → Conekta (Hosted Checkout, México).
      //   Tarjeta y Pagar a meses → Stripe. Conekta aprobó la cuenta solo
      //     para Efectivo/SPEI/BBVA (2026-09-09); tarjeta queda bloqueada
      //     ~90 días, así que se cobra con Stripe igual que MSI. El cliente
      //     nunca ve "Stripe".
      //   Cuando Conekta habilite tarjeta y MSI: quitar `&& method !== 'msi'
      //     && method !== 'card'` y listo.
      //   PAY_MX_WITH_CONEKTA=false → todo cae a Stripe (fallback US/rollback).
      if (PAY_MX_WITH_CONEKTA && method !== 'msi' && method !== 'card') {
        const result = await startConektaCheckout(reservationId, method, baseTotal);
        if (result.status === 'paid') {
          setPaidAmount(chargeFor(method, months));
          setPaidResId(reservationId);
          setPaid(true);
        } else if (result.status === 'pending') {
          // SPEI/efectivo: recuperar la CLABE/referencia de la orden y
          // mostrarla EN LA APP (la página de Conekta la enseña unos
          // segundos y redirige — el cliente la necesita para transferir).
          if ((method === 'spei' || method === 'cash') && result.orderId) {
            const ref = await fetchConektaReference(result.orderId);
            if (ref && (ref.clabe || ref.reference)) {
              setPaidResId(reservationId);
              setPendingMethod(method);
              setPendingRef(ref);
              return;
            }
            // Sin cargo generado (cerró el navegador antes de elegir) →
            // puede reintentar desde "Mis Eventos".
            Alert.alert(
              t('quotePaymentScreen.pendingPayment.title'),
              t('quotePaymentScreen.pendingPayment.message'),
              [{ text: t('quotePaymentScreen.pendingPayment.seeReservations'), onPress: () => navigation.navigate('ClientReservations') }],
            );
            return;
          }
          Alert.alert(
            t('quotePaymentScreen.pendingPayment.incompleteTitle'),
            t('quotePaymentScreen.pendingPayment.incompleteMessage'),
            [{ text: t('quotePaymentScreen.pendingPayment.understood'), onPress: () => navigation.navigate('ClientReservations') }],
          );
        } else {
          throw new Error(t('quotePaymentScreen.errors.conektaInitFailed'));
        }
        return;
      }

      // Pago con Stripe: MESES (MSI real, entrega mensualidades) hoy; y todo el
      // cobro cuando PAY_MX_WITH_CONEKTA=false (fallback US/rollback).
      const { data: piData, error: piErr } = await supabase.functions.invoke('create-payment-intent', {
        body: {
          reservation_id: reservationId,
          msi_months:     months > 1 ? months : undefined,
        },
        headers: { Authorization: `Bearer ${sd.session?.access_token}` },
      });

      if (piErr) {
        // supabase-js solo dice "Edge Function returned a non-2xx status code".
        // El motivo REAL viene en el cuerpo de la respuesta, dentro de
        // `context`. Sin esto, el cliente (y nosotros) veíamos un mensaje que
        // no dice nada: el 26-dic-2026 el error real era
        // "No such customer: cus_…" y quedó escondido tras esa frase.
        let detalle = piErr.message;
        try {
          const cuerpo = await (piErr as any)?.context?.json?.();
          if (cuerpo?.error) detalle = String(cuerpo.error);
        } catch {
          // Si el cuerpo no es JSON legible se queda el mensaje genérico.
        }
        throw new Error(t('quotePaymentScreen.errors.paymentErrorPrefix', { message: detalle }));
      }
      if (!piData) throw new Error(t('quotePaymentScreen.errors.noServerResponse'));
      if (piData.error) {
        // Traducciones de errores Stripe a mensajes amigables
        const stripeMsg: string = piData.error ?? '';
        if (
          months > 1 &&
          (stripeMsg.includes('installment') || stripeMsg.includes('card_not_supported'))
        ) {
          throw new Error(t('quotePaymentScreen.errors.cardInstallmentsNotSupported'));
        }
        throw new Error(stripeMsg || t('quotePaymentScreen.errors.paymentInitFailed'));
      }
      if (!piData.client_secret) throw new Error(t('quotePaymentScreen.errors.noPaymentToken'));

      // Inicializar Payment Sheet
      //
      // `returnURL` usa el esquema de la app (app.json → expo.scheme). Sin él,
      // Stripe avisa en consola y ESCONDE del Payment Sheet todo método que
      // necesite salir de la app y volver — y ahí es donde vuelven los pagos
      // que pasan por 3D Secure del banco. Con tarjetas mexicanas y meses sin
      // intereses el banco pide 3DS muy seguido, así que esto no es cosmético.
      const { error: initError } = await initPaymentSheet({
        paymentIntentClientSecret: piData.client_secret,
        merchantDisplayName: 'Daricefy',
        style: 'alwaysDark',
        returnURL: 'daricefy://stripe-redirect',
      });
      if (initError) throw new Error(initError.message);

      // Presentar Payment Sheet
      const { error: payError } = await presentPaymentSheet();
      if (payError) {
        if (payError.code === 'Canceled') {
          Alert.alert(
            t('quotePaymentScreen.pendingPayment.title'),
            t('quotePaymentScreen.pendingPayment.message'),
            [{ text: t('quotePaymentScreen.pendingPayment.seeReservations'), onPress: () => navigation.navigate('ClientReservations') }],
          );
          return;
        }
        // Errores de MSI desde el PaymentSheet (tarjeta incompatible, etc.)
        const errMsg: string = (payError as any).message ?? '';
        if (
          months > 1 &&
          (errMsg.toLowerCase().includes('installment') ||
           errMsg.toLowerCase().includes('no está disponible') ||
           errMsg.toLowerCase().includes('not available'))
        ) {
          throw new Error(t('quotePaymentScreen.errors.cardInstallmentsNotSupportedRetry'));
        }
        throw new Error(errMsg || t('quotePaymentScreen.errors.paymentProcessingProblem'));
      }

      setPaidAmount(chargeFor(method, months));
      setPaidResId(reservationId);
      setPaid(true);
    } catch (err: any) {
      Alert.alert(t('quotePaymentScreen.errors.paymentErrorTitle'), err.message ?? t('quotePaymentScreen.errors.genericRetry'));
    } finally {
      setLoading(false);
      setBusyKey(null);
    }
  };

  // ── Pantalla de pago pendiente (CLABE SPEI / referencia efectivo) ────────────
  if (pendingRef && pendingMethod) {
    const isSpei  = pendingMethod === 'spei';
    const mainVal = isSpei ? (pendingRef.clabe ?? '') : (pendingRef.reference ?? '');
    const amountStr = (pendingRef.amount ?? chargeFor(pendingMethod, 1)).toLocaleString();
    const copyVal = async () => {
      await Clipboard.setStringAsync(mainVal);
      setCopied(true);
      setTimeout(() => setCopied(false), 2500);
    };
    return (
      <SafeAreaView edges={['top']} style={s.successRoot}>
        <Text style={{ fontSize: 44 }}>{isSpei ? '🏦' : '🏪'}</Text>
        <View style={{ alignItems: 'center', gap: 8 }}>
          <Text style={s.refBigTitle}>{isSpei ? t('quotePaymentScreen.referenceScreen.transferTitle') : t('quotePaymentScreen.referenceScreen.payInStoreTitle')}</Text>
          <Text style={s.successSub}>
            {isSpei
              ? t('quotePaymentScreen.referenceScreen.speiInstructions')
              : t('quotePaymentScreen.referenceScreen.cashInstructions')}
          </Text>
        </View>

        <View style={s.refCard}>
          <Text style={s.refLabel}>{isSpei ? t('quotePaymentScreen.referenceScreen.clabeLabel') : t('quotePaymentScreen.referenceScreen.referenceLabel')}</Text>
          <Text style={s.refValue} selectable>{mainVal}</Text>
          {isSpei && !!pendingRef.bank && (
            <Text style={s.refBank}>{t('quotePaymentScreen.referenceScreen.bankLabel', { bank: pendingRef.bank })}</Text>
          )}
          <Text style={s.refAmount}>{t('quotePaymentScreen.referenceScreen.exactAmount', { amount: amountStr })}</Text>
          <Pressable style={s.refCopyBtn} onPress={copyVal}>
            {copied
              ? <CheckCircle size={16} color="#000" />
              : <Copy size={16} color="#000" />}
            <Text style={s.refCopyText}>{copied ? t('quotePaymentScreen.referenceScreen.copied') : (isSpei ? t('quotePaymentScreen.referenceScreen.copyClabe') : t('quotePaymentScreen.referenceScreen.copyReference'))}</Text>
          </Pressable>
        </View>

        <Text style={s.refNote}>
          {t('quotePaymentScreen.referenceScreen.note')}
        </Text>

        <Pressable
          style={s.whiteBtn}
          onPress={() => navigation.navigate('ClientReservations')}
        >
          <Text style={s.whiteBtnText}>{t('quotePaymentScreen.referenceScreen.seeMyEvents')}</Text>
        </Pressable>
      </SafeAreaView>
    );
  }

  // ── Pantalla de éxito ────────────────────────────────────────────────────────
  if (paid) {
    return (
      <SafeAreaView edges={['top']} style={s.successRoot}>
        <Animated.View style={[s.successIconWrap, { transform: [{ scale: checkScale }], opacity: checkOp }]}>
          <CheckCircle size={72} color={COLORS.green} strokeWidth={1.5} />
        </Animated.View>

        <Animated.View style={{ opacity: checkOp, alignItems: 'center', gap: 8 }}>
          <Text style={s.successTitle}>{t('quotePaymentScreen.success.title')}</Text>
          <Text style={s.successSub}>{t('quotePaymentScreen.success.subtitle')}</Text>
        </Animated.View>

        <Animated.View style={[s.successCard, { opacity: checkOp }]}>
          {groupImage ? (
            <Image source={{ uri: groupImage }} style={s.successAvatar} />
          ) : (
            <View style={s.successAvatarFallback}>
              <Text style={s.successAvatarInitial}>{groupName.charAt(0).toUpperCase()}</Text>
            </View>
          )}
          <View style={{ flex: 1, gap: 4 }}>
            <Text style={s.successGroupName}>{groupName}</Text>
            <Text style={s.successDate}>{eventDateStr}</Text>
          </View>
          <View style={s.successAmtWrap}>
            <Text style={s.successAmt}>${paidAmount.toLocaleString()}</Text>
            <Text style={s.successAmtLabel}>{payCurrency}</Text>
          </View>
        </Animated.View>

        {!!addonEventCtx && (
          <Pressable
            style={s.successBtnSecondary}
            onPress={() => navigation.navigate('EventCategoryPicker', {
              eventId: addonEventCtx.eventId,
              eventDate: addonEventCtx.eventDate,
              eventAddress: addonEventCtx.eventAddress,
            })}
          >
            <Text style={s.successBtnSecondaryText}>{t('quotePaymentScreen.success.addAnotherProvider')}</Text>
          </Pressable>
        )}

        <Pressable
          style={s.successBtn}
          onPress={() => navigation.navigate('ClientReservations', { justPaidReservationId: paidResId })}
        >
          <Text style={s.successBtnText}>{t('quotePaymentScreen.success.seeReservations')}</Text>
        </Pressable>
      </SafeAreaView>
    );
  }

  return (
    <View style={s.root}>
      <SafeAreaView edges={['top']} style={s.header}>
        <Pressable style={s.backBtn} onPress={() => navigation.goBack()}>
          <ArrowLeft size={20} color={COLORS.text} />
        </Pressable>
        <View style={s.headerCenter}>
          {groupImage ? (
            <Image source={{ uri: groupImage }} style={s.groupAvatar} />
          ) : (
            <View style={s.groupAvatarPlaceholder}>
              <Text style={s.groupAvatarInitial}>{groupName.charAt(0).toUpperCase()}</Text>
            </View>
          )}
          <View style={{ flex: 1 }}>
            <Text style={s.headerTitle}>{t('quotePaymentScreen.header.title')}</Text>
            <Text style={s.headerSub}>{groupName}</Text>
          </View>
        </View>
      </SafeAreaView>

      <ScrollView contentContainerStyle={s.scroll} showsVerticalScrollIndicator={false}>

        {/* ── Badges de confianza (sin Stripe) ───────────────────────────────── */}
        <View style={s.badgesRow}>
          <View style={s.badge}>
            <Shield size={12} color={COLORS.green} />
            <Text style={s.badgeText}>{t('quotePaymentScreen.badges.protected')}</Text>
          </View>
          <View style={s.badge}>
            <Lock size={12} color={COLORS.green} />
            <Text style={s.badgeText}>{t('quotePaymentScreen.badges.guarantee')}</Text>
          </View>
        </View>

        {/* ── Detalles del evento ─────────────────────────────────────────────── */}
        <View style={s.section}>
          <View style={s.detailRow}>
            <Calendar size={15} color={COLORS.muted2} />
            <Text style={s.detailText}>{eventDateStr}</Text>
          </View>
          {address ? (
            <View style={s.detailRow}>
              <MapPin size={15} color={COLORS.muted2} />
              <Text style={s.detailText}>{address}</Text>
            </View>
          ) : null}
          <View style={s.detailRow}>
            <Music2 size={15} color={COLORS.muted2} />
            <Text style={s.detailText}>{t('quotePaymentScreen.detail.durationHours', { hours: durationHours })}</Text>
          </View>
          <View style={s.totalRow}>
            <Text style={s.totalLabel}>{t('quotePaymentScreen.detail.totalLabel')}</Text>
            <Text style={s.totalValue}>${baseTotal.toLocaleString()} {payCurrency}</Text>
          </View>
        </View>

        {/* ── Checkout Daricefy: ¿cómo quieres pagar? ─────────────────────────── */}
        <Text style={s.payQuestion}>{t('quotePaymentScreen.payQuestion')}</Text>

        {/* Si hay un anticipo en curso, los métodos de PAGO COMPLETO se
            bloquean. Tarjeta, meses, OXXO y SPEI cobran el evento entero, que
            es un camino distinto al anticipo: pagar por ahí encima de un
            anticipo ya aprobado sería pagar dos veces. La base también lo
            bloquea (sql/777), pero es mucho mejor que el cliente ni siquiera
            llegue a intentarlo. */}
        {anticipoEnCurso && (
          <View style={s.trAvisoBloqueo}>
            <Text style={s.trAvisoBloqueoTx}>
              {transferInfo?.payment_status === 'deposit_paid'
                ? t('quotePaymentScreen.transfer.blockedPaid')
                : t('quotePaymentScreen.transfer.blockedPending')}
            </Text>
          </View>
        )}

        {/* ── Anticipo por transferencia (sql/773) ────────────────────────────
            Petición 2026-12-21: que se note más, para que paguen más por aquí
            — es la única vía que no paga comisión de procesador (tarjeta,
            meses, SPEI y OXXO sí la pagan). Por eso ahora va PRIMERO en la
            lista (antes se dibujaba hasta el final, después de los otros
            cuatro) y lleva borde verde y el pill "⭐ Recomendado" SIEMPRE, no
            solo cuando hay un descuento activo (`transferOffer`). Fondo verde
            en TODA la tarjeta se probó y se quitó: dejaba ilegibles las
            líneas de texto en gris/negro encima — el verde se queda solo en
            el pill y en el total con descuento, no en el fondo.
            Ese pill y su animación ya existían en el código para los métodos
            del arreglo de abajo, pero ningún método los usaba todavía.
            Solo si la reserva ya existe Y el admin cargó los datos bancarios.
            Si falta cualquiera de las dos cosas, no aparece: más vale no
            ofrecerlo que ofrecerlo y dejar al cliente sin a dónde transferir. */}
        {!!existingRes?.id && transferInfo?.disponible && (
          transferInfo?.ya_enviado ? (
            <View style={[s.methodCard, { opacity: 0.85 }]}>
              <Text style={s.methodEmoji}>🧾</Text>
              <View style={{ flex: 1 }}>
                <Text style={s.methodTitle}>{t('quotePaymentScreen.transfer.pendingTitle')}</Text>
                <Text style={s.methodLine}>· {t('quotePaymentScreen.transfer.pendingLine')}</Text>
              </View>
            </View>
          ) : (
            <Pressable
              style={[s.methodCard, s.methodCardRec, loading && { opacity: 0.5 }]}
              onPress={() => setTransferOpen(true)}
              disabled={loading}
            >
              <Text style={s.methodEmoji}>🏦</Text>
              <View style={{ flex: 1 }}>
                <View style={s.methodTitleRow}>
                  <Text style={s.methodTitle}>{t('quotePaymentScreen.transfer.cardTitle')}</Text>
                  <View style={s.methodTag}>
                    <Text style={s.methodTagText}>
                      {transferOffer ? (i18n.language.startsWith('en') ? 'Save $100 MXN' : 'Ahorra $100 MXN')
                        : t('quotePaymentScreen.transfer.cardTag', { percent: Number(transferInfo?.porcentaje_minimo ?? 50) })}
                    </Text>
                  </View>
                  <Animated.View style={[s.recPill, { transform: [{ scale: recPulse }] }]}>
                    <Text style={s.recPillText}>{t('quotePaymentScreen.recommendedPill')}</Text>
                  </Animated.View>
                </View>
                <Text style={s.methodLine}>· {t('quotePaymentScreen.transfer.cardLine1')}</Text>
                <Text style={s.methodLine}>· {t('quotePaymentScreen.transfer.cardLine2')}</Text>
                {transferOffer && (
                  // Bug real encontrado de paso: `savingsText` es texto BLANCO
                  // (#FFFFFF) dibujado suelto sobre esta tarjeta, que es
                  // BLANCA — invisible. `savingsPill` ya existía con fondo
                  // verde para esto mismo y no se usaba en ningún lado. Hoy
                  // esta rama no corre porque falta aplicar
                  // sql/event_transfer_discount_mxn.sql (`transferOffer` no
                  // puede ser true todavía), pero el bug estaba listo para
                  // morder en cuanto se aplicara.
                  <View style={s.savingsPill}>
                    <Text style={s.savingsText}>
                      {i18n.language.startsWith('en') ? 'New total' : 'Total con descuento'} · ${Number(transferInfo.transfer_total).toLocaleString()} MXN
                    </Text>
                  </View>
                )}
              </View>
              <View style={s.methodRight}>
                <Text style={s.methodAmt}>
                  ${Number(transferInfo?.minimo ?? 0).toLocaleString()}
                </Text>
              </View>
            </Pressable>
          )
        )}

        {PAYMENT_METHODS.filter((m) => m.enabled).map((m) => {
          const isMsi = !!m.expandsMonths;
          const busy  = busyKey === m.key;
          const soon  = !!m.comingSoon;
          return (
            <View key={m.key}>
              <Pressable
                style={[
                  s.methodCard,
                  m.recommended && s.methodCardRec,
                  loading && !busy && { opacity: 0.5 },
                  soon && { opacity: 0.55 },
                  anticipoEnCurso && { opacity: 0.4 },
                ]}
                onPress={() => {
                  if (anticipoEnCurso) {
                    Alert.alert(
                      t('quotePaymentScreen.transfer.blockedTitle'),
                      transferInfo?.payment_status === 'deposit_paid'
                        ? t('quotePaymentScreen.transfer.blockedPaid')
                        : t('quotePaymentScreen.transfer.blockedPending'),
                    );
                    return;
                  }
                  if (soon) {
                    Alert.alert(t('quotePaymentScreen.comingSoonAlert.title'), t('quotePaymentScreen.comingSoonAlert.message'));
                    return;
                  }
                  isMsi ? setMesesOpen((o) => !o) : pay(m.key);
                }}
                disabled={loading}
              >
                <Text style={s.methodEmoji}>{m.emoji}</Text>

                <View style={{ flex: 1 }}>
                  <View style={s.methodTitleRow}>
                    <Text style={s.methodTitle}>{m.title}</Text>
                    {soon ? (
                      <View style={s.soonPill}>
                        <Text style={s.soonPillText}>{t('quotePaymentScreen.soonPill')}</Text>
                      </View>
                    ) : m.tag ? (
                      <View style={s.methodTag}>
                        <Text style={s.methodTagText}>{m.tag}</Text>
                      </View>
                    ) : null}
                    {m.recommended ? (
                      <Animated.View style={[s.recPill, { transform: [{ scale: recPulse }] }]}>
                        <Text style={s.recPillText}>{t('quotePaymentScreen.recommendedPill')}</Text>
                      </Animated.View>
                    ) : null}
                  </View>

                  {m.lines.map((l, i) => (
                    <Text key={i} style={s.methodLine}>· {l}</Text>
                  ))}

                </View>

                <View style={s.methodRight}>
                  {busy ? (
                    <ActivityIndicator size="small" color={COLORS.green} />
                  ) : isMsi ? (
                    <ChevronDown
                      size={20}
                      color={COLORS.muted2}
                      style={mesesOpen ? { transform: [{ rotate: '180deg' }] } : undefined}
                    />
                  ) : (
                    <Text style={s.methodAmt}>${baseTotal.toLocaleString()}</Text>
                  )}
                </View>
              </Pressable>

              {/* Sub-selector de meses (solo 'msi', al desplegar) */}
              {/* El selector de meses tiene su propio boton, que no pasa por el
                  onPress de la tarjeta. Si el anticipo arranca mientras ya
                  estaba desplegado, aqui tambien se cierra el paso. */}
              {isMsi && mesesOpen && !anticipoEnCurso ? (
                <View style={s.mesesWrap}>
                  {MSI_MONTHS.map((mo) => {
                    const monthly  = calculateMonthlyPayment(baseTotal, mo);
                    const financed = calculateFinancedPrice(baseTotal, mo);
                    const feePct   = (PUBLIC_MSI_FEE_RATES[mo] ?? 0) * 100;
                    const moBusy   = busyKey === `msi-${mo}`;
                    return (
                      <Pressable
                        key={mo}
                        style={[s.mesRow, loading && !moBusy && { opacity: 0.5 }]}
                        onPress={() => pay('msi', mo)}
                        disabled={loading}
                      >
                        <View style={{ flex: 1 }}>
                          <Text style={s.mesTitle}>{t('quotePaymentScreen.months.label', { count: mo })}</Text>
                          <Text style={s.mesSub}>
                            {t('quotePaymentScreen.months.fee', { feePct: feePct.toFixed(0), amount: financed.toLocaleString(), currency: payCurrency })}
                          </Text>
                        </View>
                        {moBusy ? (
                          <ActivityIndicator size="small" color={COLORS.green} />
                        ) : (
                          <Text style={s.mesAmt}>
                            ${monthly.toLocaleString()}
                            <Text style={s.mesAmtUnit}>{t('quotePaymentScreen.months.perMonth')}</Text>
                          </Text>
                        )}
                      </Pressable>
                    );
                  })}
                </View>
              ) : null}
            </View>
          );
        })}

        {/* ── Beneficios Daricefy ─────────────────────────────────────────────── */}
        <View style={s.benefits}>
          <Text style={s.benefitsTitle}>{t('quotePaymentScreen.benefits.title')}</Text>
          {[
            { Icon: Shield,     text: t('quotePaymentScreen.badges.protected') },
            { Icon: RotateCcw,  text: t('quotePaymentScreen.benefits.refund') },
            { Icon: Wallet,     text: t('quotePaymentScreen.benefits.walletProtected') },
            { Icon: BadgeCheck, text: t('quotePaymentScreen.badges.guarantee') },
          ].map(({ Icon, text }, i) => (
            <View key={i} style={s.benefitRow}>
              <View style={s.benefitIcon}>
                <Icon size={16} color={COLORS.green} />
              </View>
              <Text style={s.benefitText}>{text}</Text>
            </View>
          ))}
        </View>

        <View style={{ height: 40 }} />
      </ScrollView>

      {/* ── Modal: pagar anticipo por transferencia (sql/773) ──────────────── */}
      <Modal
        visible={transferOpen}
        transparent
        animationType="slide"
        onRequestClose={() => setTransferOpen(false)}
      >
        <KeyboardAvoidingView
          style={s.trOverlay}
          behavior={Platform.OS === 'ios' ? 'padding' : 'height'}
        >
          <View style={s.trSheet}>
            <View style={s.trHead}>
              <Text style={s.trTitle}>{t('quotePaymentScreen.transfer.modalTitle')}</Text>
              <Pressable style={s.trClose} accessibilityRole="button" accessibilityLabel={t('quotePaymentScreen.transfer.close')}
                onPress={() => setTransferOpen(false)} hitSlop={8}>
                <X size={19} color={COLORS.text} />
              </Pressable>
            </View>

            <ScrollView keyboardShouldPersistTaps="handled" showsVerticalScrollIndicator={false}>
              <DepositSummary terms={transferInfo} />
              <DepositStep number={1} title={t('quotePaymentScreen.transfer.step1')} />
              <View style={s.trBankCard}>
                <Text style={s.trBankLabel}>{t('quotePaymentScreen.transfer.bank')}</Text>
                <Text style={s.trBankValue}>{transferInfo?.banco ?? '—'}</Text>
                <Text style={[s.trBankLabel, { marginTop: 10 }]}>{t('quotePaymentScreen.transfer.holder')}</Text>
                <Text style={s.trBankValue}>{transferInfo?.titular ?? '—'}</Text>

                <Text style={[s.trBankLabel, { marginTop: 10 }]}>{t('quotePaymentScreen.transfer.clabe')}</Text>
                <Pressable style={s.trCopyBox} accessibilityRole="button"
                  onPress={async () => {
                    if (!transferInfo?.clabe) return;
                    await Clipboard.setStringAsync(String(transferInfo.clabe));
                    Alert.alert(t('quotePaymentScreen.transfer.copiedTitle'), t('quotePaymentScreen.transfer.copiedMsg'));
                  }}
                >
                  <Text style={s.trClabe} numberOfLines={1} adjustsFontSizeToFit>{transferInfo?.clabe ?? '—'}</Text>
                  <CopyHint />
                </Pressable>
                {/* sql/779 — Referencia de pago: el folio de la reserva, que ya
                    viene generado desde que la reserva nace (trigger
                    trg_generate_folio). Sin esto el Admin no podía cotejar el
                    movimiento de su estado de cuenta contra un evento
                    concreto: con dos clientes transfiriendo importes
                    parecidos el mismo día, dependía de la foto y la memoria.
                    Se muestra copiable igual que la CLABE. */}
                {transferInfo?.folio ? (
                  <>
                    <Text style={[s.trBankLabel, { marginTop: 10 }]}>
                      {t('quotePaymentScreen.transfer.concept')}
                    </Text>
                    <Pressable style={s.trCopyBox} accessibilityRole="button"
                      onPress={async () => {
                        await Clipboard.setStringAsync(String(transferInfo.folio));
                        Alert.alert(
                          t('quotePaymentScreen.transfer.conceptCopied'),
                          t('quotePaymentScreen.transfer.copiedMsg'),
                        );
                      }}
                    >
                      <Text style={s.trClabe}>{transferInfo.folio}</Text>
                      <CopyHint />
                    </Pressable>
                    <Text style={s.trNotes}>{t('quotePaymentScreen.transfer.conceptHint')}</Text>
                  </>
                ) : null}

                {transferInfo?.notas ? (
                  <Text style={s.trNotes}>{transferInfo.notas}</Text>
                ) : null}
              </View>

              <DepositStep number={2} title={t('quotePaymentScreen.transfer.step2')} />
              {receiptBusy || transferUri ? (
                <View style={[s.trPick, s.trSelected]}>
                  <View style={s.trStatus} accessibilityLiveRegion="polite" accessibilityState={{ busy: receiptBusy }}>
                    {receiptBusy
                      ? <ActivityIndicator color={COLORS.green} size="small" />
                      : <CheckCircle color={COLORS.green} size={19} />}
                    <Text style={s.trStatusText}>
                      {transferSaving ? t('quotePaymentScreen.transfer.sendingReceipt')
                        : receiptLoading ? t('quotePaymentScreen.transfer.loadingReceipt')
                        : t('quotePaymentScreen.transfer.readyReceipt')}
                    </Text>
                  </View>
                  {!!transferUri && !pickingReceipt && (
                    <Image key={transferUri} source={{ uri: transferUri }} resizeMode="contain"
                      style={receiptReady ? s.trPickImg : s.trPendingImg}
                      onLoad={() => setReceiptReady(true)}
                      onError={() => {
                        removeReceipt();
                        Alert.alert(t('quotePaymentScreen.transfer.receiptError'));
                      }}
                    />
                  )}
                  {!receiptBusy && (
                    <View style={s.trActions}>
                      <Pressable accessibilityRole="button" style={s.trAction} onPress={pickTransferReceipt}>
                        <ImagePlus size={16} color={COLORS.green} />
                        <Text style={s.trActionText}>{t('quotePaymentScreen.transfer.replaceReceipt')}</Text>
                      </Pressable>
                      <Pressable accessibilityRole="button" style={s.trAction} onPress={removeReceipt}>
                        <Trash2 size={16} color="#FF9999" />
                        <Text style={[s.trActionText, { color: '#FF9999' }]}>{t('quotePaymentScreen.transfer.removeReceipt')}</Text>
                      </Pressable>
                    </View>
                  )}
                </View>
              ) : (
                <Pressable style={s.trPick} onPress={pickTransferReceipt} accessibilityRole="button">
                  <ImagePlus size={28} color={COLORS.green} />
                  <Text style={s.trPickText}>{t('quotePaymentScreen.transfer.pickReceipt')}</Text>
                  <Text style={s.trPickHint}>{t('quotePaymentScreen.transfer.receiptHint')}</Text>
                </Pressable>
              )}

              <DepositStep number={3} title={t('quotePaymentScreen.transfer.step3')} />
              <Text style={s.trLabel}>{t('quotePaymentScreen.transfer.amountLabel')}</Text>
              <TextInput
                style={s.trInput}
                value={transferAmount}
                onChangeText={setTransferAmount}
                keyboardType="decimal-pad"
                placeholder={String(transferInfo?.minimo ?? '')}
                placeholderTextColor="#959D9A"
              />

              <Text style={s.trLabel}>{t('quotePaymentScreen.transfer.dateLabel')}</Text>
              <Pressable
                style={[s.trInput, s.trDate]}
                accessibilityRole="button"
                onPress={() => {
                  // Los límites se calculan AQUÍ, en el manejador del toque, no
                  // en el render ni en un efecto: un handler sí puede leer la
                  // hora, y así quedan frescos cada vez que se abre.
                  setTransferBounds({
                    min: toYmd(new Date(Date.now() - 60 * 86400000)),
                    max: toYmd(new Date()),
                  });
                  setTransferDateOpen(o => !o);
                }}
              >
                <Text style={s.trInputText}>
                  {transferDate.toLocaleDateString(i18n.language.startsWith('en') ? 'en-US' : 'es-MX', {
                    weekday: 'long', day: '2-digit', month: 'long', year: 'numeric',
                  })}
                </Text>
                <Calendar size={18} color={COLORS.green} />
              </Pressable>
              <Text style={s.trHint}>{t('quotePaymentScreen.transfer.dateHint')}</Text>

              {/* Calendario EN LÍNEA, no en otro Modal: anidar modales da
                  problemas en Android y aquí no hace falta. */}
              {transferDateOpen && (
                <View style={s.trCalWrap}>
                  <DatePickerCalendar
                    current={toYmd(transferDate)}
                    maxDate={transferBounds?.max}
                    minDate={transferBounds?.min}
                    onDayPress={(day: any) => {
                      // Mediodía local para que el cambio de huso no corra el día.
                      const [y, m, d] = day.dateString.split('-').map(Number);
                      setTransferDate(new Date(y, m - 1, d, 12, 0, 0));
                      setTransferDateOpen(false);
                    }}
                    markedDates={{
                      [toYmd(transferDate)]: { selected: true, selectedColor: COLORS.green },
                    }}
                    theme={{
                      calendarBackground: COLORS.card2,
                      dayTextColor: COLORS.text,
                      monthTextColor: COLORS.text,
                      textDisabledColor: COLORS.muted,
                      arrowColor: COLORS.green,
                      todayTextColor: COLORS.green,
                      selectedDayTextColor: COLORS.bg,
                    }}
                  />
                </View>
              )}

              <Text style={s.trLabel}>{t('quotePaymentScreen.transfer.refLabel')}</Text>
              <TextInput
                style={s.trInput}
                value={transferRef}
                onChangeText={setTransferRef}
                placeholder={t('quotePaymentScreen.transfer.refPlaceholder')}
                placeholderTextColor="#959D9A"
              />

              <Pressable
                style={[s.trSubmit, receiptBusy && { opacity: 0.6 }]}
                onPress={submitTransferProof}
                disabled={receiptBusy}
              >
                {transferSaving && <ActivityIndicator size="small" color={COLORS.bg} />}
                <Text style={s.trSubmitText}>
                  {transferSaving
                    ? t('quotePaymentScreen.transfer.sending')
                    : t('quotePaymentScreen.transfer.submit')}
                </Text>
              </Pressable>

              <Text style={s.trDisclaimer}>{t('quotePaymentScreen.transfer.disclaimer')}</Text>
              <View style={{ height: 24 }} />
            </ScrollView>
          </View>
        </KeyboardAvoidingView>
      </Modal>
    </View>
  );
}

function DepositStep({ number, title }: { number: number; title: string }) {
  return (
    <View style={s.trStepRow}>
      <View style={s.trBadge}><Text style={s.trNumber}>{number}</Text></View>
      <Text style={s.trStep}>{title}</Text>
    </View>
  );
}

function CopyHint() {
  const { t } = useTranslation();
  return (
    <View style={s.trCopyRow}>
      <Copy size={14} color={COLORS.green} />
      <Text style={s.trCopyHint}>{t('quotePaymentScreen.transfer.tapToCopy')}</Text>
    </View>
  );
}

function DepositSummary({ terms }: { terms: Parameters<typeof hasTransferOffer>[0] }) {
  const { t, i18n } = useTranslation();
  const minimum = Number(terms?.minimo);
  const amount = (value: number) => '$' + value.toLocaleString(i18n.language.startsWith('en') ? 'en-US' : 'es-MX', {
    minimumFractionDigits: 2, maximumFractionDigits: 2,
  });
  const total = Number(terms?.transfer_total);
  return (
    <View style={s.trSummary}>
      <Text style={s.trAmountLabel}>{t('quotePaymentScreen.transfer.minimum')}</Text>
      <Text style={s.trAmountValue} adjustsFontSizeToFit numberOfLines={1}>
        {Number.isFinite(minimum) && minimum > 0 ? amount(minimum) : '—'}
        <Text style={s.trCurrency}>{'\u00a0'}{terms?.currency ?? 'MXN'}</Text>
      </Text>
      {hasTransferOffer(terms) && (
        <View style={s.trBreakdown}>
          {[
            [t('quotePaymentScreen.transfer.originalPrice'), amount(Number(terms?.total_price))],
            [t('quotePaymentScreen.transfer.discount'), '−' + amount(Number(terms?.transfer_discount))],
            [t('quotePaymentScreen.transfer.newTotal'), amount(total)],
            [t('quotePaymentScreen.transfer.dueLater'), amount(total - minimum)],
          ].map(([label, value]) => (
            <View key={label} style={s.trLine}>
              <Text style={s.trDetail}>{label}</Text>
              <Text style={s.trValue}>{value}</Text>
            </View>
          ))}
          <Text style={s.trHint}>{t('quotePaymentScreen.transfer.conditions')}</Text>
        </View>
      )}
    </View>
  );
}

const s = StyleSheet.create({
  root:   { flex: 1, backgroundColor: COLORS.bg },
  header: {
    flexDirection: 'row', alignItems: 'center', gap: 14,
    paddingHorizontal: SPACING.xl, paddingVertical: 12,
    borderBottomWidth: 1, borderBottomColor: COLORS.border,
  },
  backBtn: {
    width: 40, height: 40, borderRadius: 12,
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
  },
  headerCenter: { flex: 1, flexDirection: 'row', alignItems: 'center', gap: 10 },
  groupAvatar: {
    width: 38, height: 38, borderRadius: 19,
    borderWidth: 1, borderColor: COLORS.border,
  },
  groupAvatarPlaceholder: {
    width: 38, height: 38, borderRadius: 19,
    backgroundColor: COLORS.card2, borderWidth: 1, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
  },
  groupAvatarInitial: { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.muted2 },
  headerTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.text },
  headerSub:   { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, marginTop: 1 },
  scroll: { padding: SPACING.xl },

  // Badges
  badgesRow: { flexDirection: 'row', gap: 8, flexWrap: 'wrap', marginBottom: 16 },
  badge: {
    flexDirection: 'row', alignItems: 'center', gap: 5,
    backgroundColor: COLORS.card, borderRadius: RADIUS.full,
    borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 10, paddingVertical: 6,
  },
  badgeText: { fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.muted2 },

  // Detalles
  section: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.xl,
    borderWidth: 1, borderColor: COLORS.border,
    padding: SPACING.lg, marginBottom: 16, gap: 12,
    shadowColor: '#000', shadowOffset: { width: 0, height: 2 }, shadowOpacity: 0.07, shadowRadius: 6, elevation: 2,
  },
  detailRow: { flexDirection: 'row', alignItems: 'flex-start', gap: 10 },
  detailText: { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2, flex: 1, lineHeight: 20 },
  totalRow: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    borderTopWidth: 1, borderTopColor: COLORS.border, paddingTop: 12, marginTop: 2,
  },
  totalLabel: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2 },
  totalValue: { fontFamily: FONTS.bodySemiBold, fontSize: 17, color: COLORS.text },

  // ── Checkout Daricefy: métodos de pago ──────────────────────────────────
  payQuestion: {
    fontFamily: FONTS.bodySemiBold, fontSize: 17, color: COLORS.text, marginBottom: 12,
  },
  // Tarjetas de método: BLANCAS y compactas (petición 2026-07-11), texto
  // oscuro, precios en verde — mismo lenguaje que el botón de pagar.
  methodCard: {
    flexDirection: 'row', alignItems: 'flex-start', gap: 10,
    backgroundColor: '#FFFFFF', borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: 'rgba(0,0,0,0.08)',
    paddingVertical: 11, paddingHorizontal: 13, marginBottom: 8,
    shadowColor: '#000', shadowOffset: { width: 0, height: 2 }, shadowOpacity: 0.06, shadowRadius: 5, elevation: 2,
  },
  methodCardRec: {
    borderWidth: 1.5, borderColor: COLORS.green,
  },
  methodEmoji:    { fontSize: 20, width: 26, textAlign: 'center', marginTop: 1 },
  methodTitleRow: { flexDirection: 'row', alignItems: 'center', gap: 8, flexWrap: 'wrap', marginBottom: 3 },
  methodTitle:    { fontFamily: FONTS.bodySemiBold, fontSize: 13.5, color: '#000' },
  methodTag: {
    backgroundColor: 'rgba(0,0,0,0.05)', borderRadius: RADIUS.full,
    borderWidth: 1, borderColor: 'rgba(0,0,0,0.1)', paddingHorizontal: 7, paddingVertical: 2,
  },
  methodTagText:  { fontFamily: FONTS.bodyMedium, fontSize: 9.5, color: 'rgba(0,0,0,0.55)' },
  recPill:        { backgroundColor: COLORS.green2, borderRadius: RADIUS.full, paddingHorizontal: 8, paddingVertical: 3 },
  recPillText:    { fontFamily: FONTS.bodySemiBold, fontSize: 10, color: '#FFFFFF' },
  soonPill:       { backgroundColor: 'rgba(255,179,0,0.15)', borderRadius: RADIUS.full, borderWidth: 1, borderColor: 'rgba(255,179,0,0.4)', paddingHorizontal: 8, paddingVertical: 3 },
  soonPillText:   { fontFamily: FONTS.bodySemiBold, fontSize: 10, color: '#FFB300' },
  methodLine:     { fontFamily: FONTS.body, fontSize: 11.5, color: 'rgba(0,0,0,0.55)', lineHeight: 16 },
  savingsPill: {
    alignSelf: 'flex-start', backgroundColor: COLORS.green2,
    borderRadius: RADIUS.md, paddingHorizontal: 9, paddingVertical: 4, marginTop: 6,
  },
  savingsText:     { fontFamily: FONTS.bodySemiBold, fontSize: 11, color: '#FFFFFF' },
  methodRight:     { alignItems: 'flex-end', justifyContent: 'center', minWidth: 58, gap: 2, paddingLeft: 6 },
  methodAmt:       { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.green2, fontVariant: ['tabular-nums'] },
  methodAmtStrike: { fontFamily: FONTS.body, fontSize: 10.5, color: 'rgba(0,0,0,0.35)', textDecorationLine: 'line-through' },

  // Sub-selector de meses
  mesesWrap: { marginTop: -2, marginBottom: 10, paddingLeft: 12, gap: 8 },
  mesRow: {
    flexDirection: 'row', alignItems: 'center', gap: 12,
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border, padding: 14,
  },
  mesTitle:   { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text },
  mesSub:     { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted, marginTop: 2 },
  mesAmt:     { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.green },
  mesAmtUnit: { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted },

  // Beneficios
  benefits: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.xl,
    borderWidth: 1, borderColor: COLORS.border,
    padding: SPACING.lg, marginTop: 6, gap: 12,
  },
  benefitsTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.text, marginBottom: 2 },
  benefitRow:    { flexDirection: 'row', alignItems: 'center', gap: 10 },
  benefitIcon: {
    width: 28, height: 28, borderRadius: 14,
    backgroundColor: 'rgba(0,230,118,0.1)', alignItems: 'center', justifyContent: 'center',
  },
  benefitText:   { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2, flex: 1 },

  // ── Success ────────────────────────────────────────────────────────────────
  successRoot: {
    flex: 1, backgroundColor: COLORS.bg,
    alignItems: 'center', justifyContent: 'center',
    paddingHorizontal: SPACING.xl, gap: 24,
  },
  successIconWrap: { marginBottom: 8 },
  successTitle: {
    fontFamily: FONTS.title, fontSize: 30, color: COLORS.green, textAlign: 'center',
  },
  successSub: {
    fontFamily: FONTS.body, fontSize: 15, color: COLORS.muted2, textAlign: 'center',
  },
  successCard: {
    width: '100%',
    flexDirection: 'row', alignItems: 'center', gap: 14,
    backgroundColor: COLORS.card, borderRadius: RADIUS.xl,
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.25)',
    padding: 18,
  },
  successAvatar: {
    width: 48, height: 48, borderRadius: 24,
    borderWidth: 1, borderColor: COLORS.border,
  },
  successAvatarFallback: {
    width: 48, height: 48, borderRadius: 24,
    backgroundColor: COLORS.card2, borderWidth: 1, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
  },
  successAvatarInitial: { fontFamily: FONTS.bodySemiBold, fontSize: 18, color: COLORS.muted2 },
  successGroupName: { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.text },
  successDate: { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2 },
  successAmtWrap: { alignItems: 'flex-end' },
  successAmt: { fontFamily: FONTS.bodySemiBold, fontSize: 18, color: COLORS.green },
  successAmtLabel: { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted },
  successBtn: {
    width: '100%',
    backgroundColor: COLORS.green, borderRadius: RADIUS.lg, paddingVertical: 17,
    alignItems: 'center', marginTop: 8,
  },
  successBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.bg },
  successBtnSecondary: {
    width: '100%',
    backgroundColor: 'transparent', borderRadius: RADIUS.lg, borderWidth: 1, borderColor: COLORS.green,
    paddingVertical: 15, alignItems: 'center', marginTop: 10,
  },
  successBtnSecondaryText: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.green },

  // ── Pago pendiente (CLABE SPEI / referencia efectivo) ──
  refCard: {
    width: '100%', alignItems: 'center', gap: 6,
    backgroundColor: COLORS.card, borderRadius: RADIUS.xl,
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.35)',
    paddingVertical: 20, paddingHorizontal: 16,
  },
  refLabel: {
    fontFamily: FONTS.bodySemiBold, fontSize: 11, color: COLORS.muted2,
    letterSpacing: 1.5, textTransform: 'uppercase',
  },
  refValue: {
    fontFamily: FONTS.bodySemiBold, fontSize: 21, color: COLORS.text,
    letterSpacing: 1.2, textAlign: 'center', fontVariant: ['tabular-nums'],
  },
  refBank:   { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2 },
  refAmount: { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.green, marginTop: 2 },
  refCopyBtn: {
    flexDirection: 'row', alignItems: 'center', gap: 8,
    backgroundColor: '#FFFFFF', borderRadius: RADIUS.full,
    paddingHorizontal: 18, paddingVertical: 10, marginTop: 10,
    shadowColor: '#00E676', shadowOpacity: 0.3, shadowRadius: 8, shadowOffset: { width: 0, height: 2 },
    elevation: 4,
  },
  refCopyText: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: '#000' },

  // Título grande y verde de "Transfiere para confirmar"
  refBigTitle: {
    fontFamily: FONTS.title, fontSize: 26, color: COLORS.green,
    textAlign: 'center', lineHeight: 32,
  },
  // Botón blanco (Ver mis eventos en la pantalla de referencia)
  whiteBtn: {
    width: '100%', backgroundColor: '#FFFFFF', borderRadius: RADIUS.full,
    paddingVertical: 16, alignItems: 'center', marginTop: 8,
    shadowColor: '#00E676', shadowOpacity: 0.3, shadowRadius: 10, shadowOffset: { width: 0, height: 3 },
    elevation: 5,
  },
  whiteBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 16, color: '#000' },
  refNote: {
    fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.muted2,
    textAlign: 'center', lineHeight: 18, paddingHorizontal: 10,
  },

  // ── Anticipo por transferencia (sql/773) ──────────────────────────────────
  trOverlay: { flex: 1, backgroundColor: 'rgba(0,0,0,0.72)', justifyContent: 'flex-end' },
  trSheet: {
    backgroundColor: COLORS.card, borderTopLeftRadius: 22, borderTopRightRadius: 22,
    paddingHorizontal: 18, paddingTop: 18, maxHeight: '92%', width: '100%', maxWidth: 540, alignSelf: 'center',
  },
  trHead: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    marginBottom: 14,
  },
  trTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 16, lineHeight: 22, marginRight: 8, color: COLORS.text, flex: 1 },
  trClose: { width: 36, height: 36, borderRadius: 18, backgroundColor: COLORS.card2, alignItems: 'center', justifyContent: 'center' },
  trSummary: { borderRadius: 18, backgroundColor: '#10221C', borderWidth: 1, borderColor: '#234D3C', padding: 16 },
  trAmountLabel: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: '#C3DCD1' },
  trAmountValue: {
    fontFamily: FONTS.bodySemiBold, fontSize: 27, color: COLORS.green, marginTop: 3,
    fontVariant: ['tabular-nums'], includeFontPadding: false,
  },
  trCurrency: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: '#C3DCD1' },
  trBreakdown: { marginTop: 12, paddingTop: 12, borderTopWidth: 1, borderTopColor: '#29453B', gap: 6 },
  trLine: { flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'space-between', gap: 5 },
  trDetail: { fontFamily: FONTS.body, fontSize: 13, color: '#C3D2CC' },
  trValue: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text, fontVariant: ['tabular-nums'] },
  trStepRow: { flexDirection: 'row', alignItems: 'center', gap: 10, marginTop: 22, marginBottom: 10 },
  trBadge: { width: 26, height: 26, borderRadius: 13, backgroundColor: COLORS.greenMuted, alignItems: 'center', justifyContent: 'center' },
  trNumber: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.green },
  trStep: { fontFamily: FONTS.title, fontSize: 16, color: COLORS.text, flex: 1 },
  trBankCard: { backgroundColor: COLORS.card2, borderRadius: RADIUS.lg, padding: 15, borderWidth: 1, borderColor: '#2B2D2D' },
  trBankLabel: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: '#ADB5B3' },
  trBankValue: { fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.text, marginTop: 3 },
  trCopyBox: { backgroundColor: COLORS.card, padding: 11, gap: 7, borderRadius: 12, marginTop: 6 },
  trClabe: { fontFamily: FONTS.bodySemiBold, fontSize: 17, color: COLORS.text, fontVariant: ['tabular-nums'] },
  trCopyRow: { flexDirection: 'row', gap: 6, alignItems: 'center' },
  trCopyHint: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.green, flexShrink: 1 },
  trNotes: { fontFamily: FONTS.body, fontSize: 13, color: '#B8BFBD', marginTop: 9, lineHeight: 19 },
  trPick: {
    borderRadius: 16, borderWidth: 1, borderStyle: 'dashed', borderColor: '#509579',
    alignItems: 'center', padding: 18, backgroundColor: '#101B17', gap: 8,
  },
  trSelected: { borderStyle: 'solid', padding: 12, backgroundColor: COLORS.card2 },
  trStatus: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 8, minHeight: 40 },
  trStatusText: { fontFamily: FONTS.bodySemiBold, color: COLORS.text, fontSize: 14, flexShrink: 1 },
  trPendingImg: { position: 'absolute', width: '100%', height: 200, opacity: 0 },
  trActions: { flexDirection: 'row', flexWrap: 'wrap', gap: 8, alignSelf: 'stretch', marginTop: 4 },
  trAction: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 6, flexGrow: 1,
    minHeight: 44, paddingHorizontal: 8, paddingVertical: 8, borderRadius: 12, backgroundColor: COLORS.card,
  },
  trActionText: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.green, flexShrink: 1 },
  trPickImg: { width: '100%', height: 200 },
  trPickText: { fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.green, textAlign: 'center' },
  trPickHint: { fontFamily: FONTS.body, fontSize: 13, lineHeight: 19, color: '#B8BFBD', textAlign: 'center' },
  trLabel: { fontFamily: FONTS.bodyMedium, fontSize: 14, color: COLORS.text, marginTop: 10, marginBottom: 7 },
  trInput: {
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md, paddingHorizontal: 14, paddingVertical: 13,
    fontFamily: FONTS.body, fontSize: 16, color: COLORS.text, borderWidth: 1, borderColor: '#353937',
  },
  trDate: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  trInputText: { fontFamily: FONTS.body, fontSize: 15, color: COLORS.text, flex: 1 },
  trHint: { fontFamily: FONTS.body, fontSize: 12, lineHeight: 18, color: '#ADB5B3', marginTop: 6 },
  trCalWrap: {
    marginTop: 10, borderRadius: RADIUS.lg, overflow: 'hidden',
    borderWidth: 1, borderColor: 'rgba(255,255,255,0.08)',
  },
  trAvisoBloqueo: {
    borderRadius: RADIUS.lg, paddingVertical: 12, paddingHorizontal: 14,
    backgroundColor: 'rgba(255,152,0,0.10)', borderWidth: 1,
    borderColor: 'rgba(255,152,0,0.35)', marginBottom: 12,
  },
  trAvisoBloqueoTx: {
    fontFamily: FONTS.body, fontSize: 13, color: COLORS.orange, lineHeight: 19,
  },
  trSubmit: {
    flexDirection: 'row', justifyContent: 'center', gap: 8,
    backgroundColor: COLORS.green, borderRadius: RADIUS.full,
    paddingVertical: 16, alignItems: 'center', marginTop: 18,
  },
  trSubmitText: { fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.bg },
  trDisclaimer: {
    fontFamily: FONTS.body, fontSize: 13, color: '#B8BFBD',
    textAlign: 'center', lineHeight: 19, marginTop: 12,
  },
});
