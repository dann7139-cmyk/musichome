import {
  ArrowLeft,
  AlertCircle,
  CheckCircle,
  Clock,
  DollarSign,
  Minus,
  TrendingUp,
  X,
  Zap,
} from 'lucide-react-native';
import React, { useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import type { TFunction } from 'i18next';
import {
  ActivityIndicator,
  Alert,
  Image,
  Keyboard,
  KeyboardAvoidingView,
  Linking,
  Modal,
  Platform,
  Pressable,
  RefreshControl,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  View,
} from 'react-native';
import * as ImagePicker from 'expo-image-picker';
import * as ImageManipulator from 'expo-image-manipulator';
import * as WebBrowser from 'expo-web-browser';
import { Calendar } from 'react-native-calendars';
import { SafeAreaView } from 'react-native-safe-area-context';
import { depositDate, depositLimit, depositPage, proofWarnings, recentCashFirst, reviewSummary } from '../../../shared/adminDeposits';
import { supabase } from '../../config/supabase';
import { COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import FieldTeam from '../../components/FieldTeam';
import Particles from '../../components/ui/Particles';
import TimePickerModal from '../../components/ui/TimePickerModal';
import { calcGroupEarnings, calcServiceFee } from '../../utils/calculations';
import { exportDaricefyReportPdf } from '../../utils/exportDaricefyReportPdf';
import { flagFor, placeLine, methodLabel } from '../../utils/countryFormat';

// ─── Types ────────────────────────────────────────────────────────────────────

interface FinancialOverview {
  total_facturado:  number;
  ganancia_bruta:   number;
  stripe_fees:      number;
  fees_no_capturados?: number;
  mercadopago_fees: number;
  ganancia_neta:    number;
  artistas_payout:  number;
  event_count:      number;
}

interface EventFinancial {
  reservation_id:      string;
  event_date:          string | null;
  group_name:          string | null;
  event_total:         number;
  platform_fee:        number;
  stripe_fee:          number | null;
  mercadopago_fee:     number;
  net_platform_profit: number;
  artists_payout:      number;
  created_at:          string;
}

interface Payout {
  id:                 string;
  user_id:            string | null;
  reservation_id:     string | null;
  stripe_transfer_id: string | null;
  amount:             number;
  payout_type:        string | null;
  status:             string;
  created_at:         string;
  profile?:           { full_name: string | null };
}

type DateFilter = '7d' | '30d' | '90d' | 'all';
type TabView    = 'overview' | 'events' | 'transfers' | 'ads' | 'refunds' | 'deposits';

// Reembolso manual (SPEI/efectivo) — cola de admin_manual_refund_queue
interface ManualRefund {
  id:                 string;
  reservation_id:     string;
  client_id:          string;
  folio:              string | null;
  client_name:        string | null;
  client_phone:       string | null;
  country_code:       string | null;   // 'MX' | 'US' (sql/470)
  country:            string | null;
  state:              string | null;
  city:               string | null;
  currency:           string | null;   // 'MXN' | 'USD'
  payment_method:     string;
  amount:             number;
  clabe:              string | null;
  account_holder:     string | null;
  bank_name:          string | null;
  due_date:           string;
  status:             'pending' | 'processing' | 'sent';
  transfer_reference: string | null;
  receipt_path:       string | null;
  api_error:          string | null;
  created_at:         string;
  processed_at:       string | null;
}

const getDateOptions = (t: TFunction): { label: string; value: DateFilter }[] => [
  { label: t('adminFinancialScreen.dateFilters.days7'),  value: '7d' },
  { label: t('adminFinancialScreen.dateFilters.days30'), value: '30d' },
  { label: t('adminFinancialScreen.dateFilters.days90'), value: '90d' },
  { label: t('adminFinancialScreen.dateFilters.all'),    value: 'all' },
];

function dateFrom(filter: DateFilter): string | null {
  if (filter === 'all') return null;
  const days = filter === '7d' ? 7 : filter === '30d' ? 30 : 90;
  const d = new Date();
  d.setDate(d.getDate() - days);
  return d.toISOString();
}

function daysFrom(filter: DateFilter): number | null {
  if (filter === 'all') return null;
  return filter === '7d' ? 7 : filter === '30d' ? 30 : 90;
}

// ─── Component ────────────────────────────────────────────────────────────────

export default function AdminFinancialScreen({ navigation, route }: any) {
  const { t } = useTranslation();
  const DATE_OPTIONS = getDateOptions(t);
  const [overview, setOverview]         = useState<FinancialOverview | null>(null);
  // Fila USD de la fuente única (monedas separadas, nunca sumadas)
  const [overviewUsd, setOverviewUsd]   = useState<any | null>(null);
  const [downloadingReport, setDownloadingReport] = useState(false);
  const [eventFinancials, setEventFins] = useState<EventFinancial[]>([]);
  const [payouts, setPayouts]           = useState<Payout[]>([]);
  // Fase P1B — cola automática de pagos pendientes por reservation_id (solo lectura)
  const [pendingGroupPayments, setPendingGroupPayments] = useState<any[]>([]);
  const [upcomingGroupPayments, setUpcomingGroupPayments] = useState<any[]>([]);
  const [adIncome, setAdIncome]         = useState<any[]>([]);
  const [filter, setFilter]             = useState<DateFilter>('30d');
  const [activeTab, setActiveTab]       = useState<TabView>(route?.params?.initialTab ?? 'overview');

  // Si la pantalla ya está montada y llega una notificación con initialTab
  useEffect(() => {
    if (route?.params?.initialTab) setActiveTab(route.params.initialTab);
  }, [route?.params?.initialTab]);
  const [loading, setLoading]           = useState(true);
  const [refreshing, setRefreshing]     = useState(false);
  // Cola de reembolsos manuales (SPEI/efectivo)
  const [refunds, setRefunds]           = useState<ManualRefund[]>([]);
  const [refundModal, setRefundModal]   = useState<ManualRefund | null>(null);
  const [payoutModal, setPayoutModal]   = useState<any | null>(null);   // retiro a completar
  const [refundRef, setRefundRef]       = useState('');
  const [receiptUri, setReceiptUri]     = useState<string | null>(null);
  const [refundSaving, setRefundSaving] = useState(false);
  // Fase P1C — registrar anticipo manual por reservation_id
  const [advanceModal, setAdvanceModal]     = useState<any | null>(null); // item de la cola P1B
  const [advanceAmount, setAdvanceAmount]   = useState('');
  const [advanceNote, setAdvanceNote]       = useState('');
  const [advanceReceiptUri, setAdvanceReceiptUri] = useState<string | null>(null);
  const [advanceSaving, setAdvanceSaving]   = useState(false);
  const [advanceTransferRef, setAdvanceTransferRef] = useState('');       // opcional para anticipo
  const [advanceTransferredAt, setAdvanceTransferredAt] = useState<Date>(new Date());
  // Fase P1E — liquidación final por reservation_id (kind='final_settlement')
  const [finalModal, setFinalModal]         = useState<any | null>(null); // item de la cola P1B
  const [finalNote, setFinalNote]           = useState('');
  const [finalReceiptUri, setFinalReceiptUri] = useState<string | null>(null);
  const [finalTransferRef, setFinalTransferRef] = useState('');           // obligatoria
  const [finalTransferredAt, setFinalTransferredAt] = useState<Date>(new Date());
  const [finalSaving, setFinalSaving]       = useState(false);
  // sql/584 — cola de propinas/regalos acumulados, independiente de cualquier reserva
  const [pendingGiftPayouts, setPendingGiftPayouts] = useState<any[]>([]);
  const [giftPayoutModal, setGiftPayoutModal]       = useState<any | null>(null);
  const [giftPayoutReceiptUri, setGiftPayoutReceiptUri] = useState<string | null>(null);
  const [giftPayoutTransferRef, setGiftPayoutTransferRef] = useState('');
  const [giftPayoutTransferredAt, setGiftPayoutTransferredAt] = useState<Date>(new Date());
  const [giftPayoutSaving, setGiftPayoutSaving]     = useState(false);
  // ── sql/773 — comprobantes de anticipo que subió el CLIENTE, por revisar ──
  const [depositProofs, setDepositProofs]   = useState<any[]>([]);
  const [depositMinPct, setDepositMinPct]   = useState<number>(50);
  const [reviewDetails, setReviewDetails] = useState(false);
  const [recentCash, setRecentCash] = useState<string | null>(null);
  const [proofModal, setProofModal]         = useState<any | null>(null);
  const [proofAmount, setProofAmount]       = useState('');   // lo que YO verifiqué en el banco
  const [proofNote, setProofNote]           = useState('');
  const [proofSaving, setProofSaving]       = useState(false);
  // ── sql/775 — cobro en efectivo del resto ────────────────────────────────
  // No hay adeudos del proveedor hacia Daricefy: la comisión se cobró completa
  // del anticipo, así que el efectivo del evento es íntegro del proveedor.
  const [showCash, setShowCash] = useState(route?.params?.depositView === 'cash');
  const [depositQuery, setDepositQuery] = useState('');
  const [pageNumber, setPageNumber] = useState(1);
  const financeScroll = React.useRef<React.ComponentRef<typeof ScrollView>>(null);
  const changeDepositPage = (next: number) => {
    setPageNumber(next);
    financeScroll.current?.scrollTo({ y: 0, animated: true });
  };
  useEffect(() => {
    if (route?.params?.initialTab !== 'deposits') return;
    setShowCash(route?.params?.depositView === 'cash');
    setPageNumber(1);
    setDepositQuery('');
  }, [route?.params?.initialTab, route?.params?.depositView]);
  const [cashPending, setCashPending]       = useState<any[]>([]);
  const [cashModal, setCashModal]           = useState<any | null>(null);
  const [cashNote, setCashNote]             = useState('');
  const [cashSaving, setCashSaving]         = useState(false);
  const [collectorSaving, setCollectorSaving] = useState<string | null>(null);
  // ── sql/773 — mi cuenta a la que el cliente transfiere el anticipo ───────
  const [bankInfo, setBankInfo]       = useState<any | null>(null);
  const [bankModal, setBankModal]     = useState(false);
  const [bankName, setBankName]       = useState('');
  const [bankClabe, setBankClabe]     = useState('');
  const [bankHolder, setBankHolder]   = useState('');
  const [bankNotes, setBankNotes]     = useState('');
  const [bankPct, setBankPct]         = useState('50');
  const [bankSaving, setBankSaving]   = useState(false);
  // Toolbar de las colas (Reembolsos/Transfers): búsqueda + filtros rápidos.
  // Binacional 🇲🇽/🇺🇸 desde sql/470: el país/moneda vienen del servidor.
  const [qSearch, setQSearch] = useState('');
  const [qFilter, setQFilter] = useState<'pending' | 'done' | 'all'>('pending');
  const [qCountry, setQCountry] = useState<'all' | 'MX' | 'US'>('all');

  const matchesQueue = (statusGroup: 'pending' | 'done', countryCode: string | null | undefined, ...fields: (string | null | undefined)[]) => {
    if (qFilter !== 'all' && statusGroup !== qFilter) return false;
    if (qCountry !== 'all' && (countryCode ?? 'MX') !== qCountry) return false;
    const q = qSearch.trim().toLowerCase();
    if (!q) return true;
    return fields.some(f => (f ?? '').toLowerCase().includes(q));
  };

  // Abrir comprobante (URL firmada — bucket privado)
  const openReceipt = async (path: string) => {
    const { data: signed } = await supabase.storage
      .from('refund-receipts')
      .createSignedUrl(path, 3600);
    if (signed?.signedUrl) await WebBrowser.openBrowserAsync(signed.signedUrl);
    else Alert.alert(t('adminFinancialScreen.alerts.receiptTitle'), t('adminFinancialScreen.alerts.receiptOpenError'));
  };

  // Abrir el comprobante que subió el CLIENTE (sql/773). Bucket distinto al de
  // los comprobantes que subo yo, por eso no reusa openReceipt.
  const openDepositProof = async (path: string) => {
    const { data: signed } = await supabase.storage
      .from('deposit-proofs')
      .createSignedUrl(path, 3600);
    if (signed?.signedUrl) await WebBrowser.openBrowserAsync(signed.signedUrl);
    else Alert.alert('Comprobante', 'No se pudo abrir el comprobante.');
  };

  // ── sql/773 — aprobar o rechazar un comprobante de anticipo ───────────────
  // Aprobar MUEVE DINERO: acredita al proveedor su parte proporcional y a
  // Daricefy su comisión. Por eso pide confirmación y el importe verificado.
  const handleReviewProof = async (decision: 'approve' | 'reject') => {
    if (!proofModal) return;

    if (decision === 'reject' && !proofNote.trim()) {
      Alert.alert('Falta el motivo', 'Escribe por qué lo rechazas: el cliente lo va a leer.');
      return;
    }

    let confirmed = 0;
    if (decision === 'approve') {
      confirmed = parseFloat(proofAmount);
      if (!proofAmount || isNaN(confirmed) || confirmed <= 0) {
        Alert.alert('Importe inválido', 'Escribe el importe que verificaste en tu banco.');
        return;
      }
      const minimo = Number(proofModal.minimo_requerido ?? 0);
      if (confirmed < minimo) {
        Alert.alert(
          'Por debajo del mínimo',
          `El anticipo debe cubrir al menos ${fmt(minimo)} (${depositMinPct}% del total). Si el cliente transfirió de menos, recházalo y pídele la diferencia.`,
        );
        return;
      }
    }

    setProofSaving(true);
    try {
      const { data, error } = await supabase.rpc('admin_review_deposit_proof', {
        p_proof_id: proofModal.proof_id,
        p_decision: decision,
        p_confirmed_amount: decision === 'approve' ? confirmed : null,
        p_note: proofNote.trim() || null,
      });
      if (error || (data as any)?.ok === false) {
        const err = (data as any)?.error ?? error?.message;
        const msg = err === 'below_minimum_deposit' ? 'El importe no alcanza el mínimo del anticipo.'
          : err === 'already_paid'            ? 'Esa reserva ya está pagada.'
          : err === 'payout_status_not_eligible' ? 'Esa reserva ya tiene su pago resuelto (liberado, bloqueado o reembolsado). Revísala a mano antes de aprobar un anticipo.'
          : err === 'proof_already_reviewed'  ? 'Ese comprobante ya fue revisado.'
          : err === 'group_earnings_unknown'  ? 'La reserva no tiene la ganancia del proveedor registrada: no se puede repartir sin inventar la comisión. Revisa la cotización.'
          : err === 'currency_mismatch'       ? 'La moneda del comprobante no coincide con la de la reserva.'
          : err === 'amount_above_total'      ? 'El importe es mayor que el total de la reserva.'
          : err === 'not_admin'               ? 'Solo el admin puede aprobar anticipos.'
          : err ?? 'No se pudo registrar la revisión.';
        throw new Error(msg);
      }

      setProofModal(null); setProofAmount(''); setProofNote('');
      if (decision === 'approve') {
        const result = data as any;
        const confirmedMoney = (value: unknown) => value != null && Number.isFinite(Number(value))
          ? fmt(Number(value)) + ' ' + proofModal.currency : '—';
        const remaining = Number(result.remaining);
        let next = result.remaining != null && remaining === 0 ? 'El cliente ya no debe nada.' : '';
        if (remaining > 0) {
          const items = await fetchCashPending().catch(() => null);
          if (items?.some((item: any) => item.reservation_id === proofModal.reservation_id && item.restante > 0)) {
            setRecentCash(proofModal.reservation_id);
            setDepositQuery('');
            setShowCash(true);
            changeDepositPage(1);
            next = 'Elige «El proveedor» o «Voy yo» en la reserva destacada.';
          } else {
            next = 'Actualiza Efectivo para localizar la reserva antes de elegir quién cobra.';
          }
        }
        Alert.alert('Anticipo confirmado', [
          'Daricefy conserva ' + confirmedMoney(result.platform_credited),
          'Del anticipo, al proveedor le corresponden ' + confirmedMoney(result.group_credited),
          ...(remaining > 0 ? ['Falta cobrar ' + confirmedMoney(result.remaining)] : []),
          next,
        ].filter(Boolean).join('\n\n'));
      } else {
        Alert.alert('Comprobante rechazado', 'Le avisamos al cliente con tu motivo.');
      }
      await Promise.allSettled([fetchDepositProofs(), fetchOverview(), fetchUpcomingGroupPayments()]);
    } catch (e: any) {
      Alert.alert('No se pudo', e.message ?? 'Error desconocido');
    } finally {
      setProofSaving(false);
    }
  };

  // ── sql/775 — registrar que YO cobré el resto en efectivo ─────────────────
  // El importe NO se teclea: va el `restante` exacto que calculó el servidor,
  // porque la RPC exige coincidencia exacta y así no hay forma de equivocarse.
  const handleRegisterCash = async (quienCobro: 'group' | 'admin') => {
    if (!cashModal) return;
    setCashSaving(true);
    try {
      const { data, error } = await supabase.rpc('register_event_cash_collection', {
        p_reservation_id: cashModal.reservation_id,
        p_amount: Number(cashModal.restante),
        p_collected_by_role: quienCobro,
        p_note: cashNote.trim() || null,
      });
      if (error || (data as any)?.ok === false) {
        const err = (data as any)?.error ?? error?.message;
        const msg = err === 'already_collected'          ? 'Ese resto ya se había registrado como cobrado.'
          : err === 'event_not_finished'                 ? 'El evento todavía no termina.'
          : err === 'not_a_deposit_reservation'          ? 'Esa reserva no se pagó con anticipo, así que no hay efectivo que cobrar.'
          : err === 'payout_blocked'                     ? 'Esa reserva tiene el pago bloqueado o reembolsado: no admite cobro.'
          : err === 'release_pending'                    ? 'Falta liberar el anticipo de esa reserva (normalmente por verificación de llegada). Libérala primero y vuelve a registrar el cobro.'
          : err === 'amount_must_equal_remaining'        ? 'El importe no coincide con el saldo restante. Recarga la pantalla.'
          : err === 'nothing_outstanding'                ? 'No queda saldo por cobrar en esa reserva.'
          : err === 'not_authorized'                     ? 'No tienes permiso para registrar ese cobro.'
          : err ?? 'No se pudo registrar el cobro.';
        throw new Error(msg);
      }

      const acreditado = Number((data as any).credited_to_group ?? 0);
      Alert.alert(
        'Cobro registrado',
        acreditado > 0
          ? `Cobraste ${fmt(Number((data as any).amount ?? 0))}. Ese importe es del proveedor y queda pendiente de transferirle.`
          : `Quedó registrado que el proveedor cobró ${fmt(Number((data as any).amount ?? 0))}. No te debe nada: tu comisión ya la cobraste del anticipo.`,
      );
      setCashModal(null); setCashNote('');
      await Promise.allSettled([fetchCashPending(), fetchOverview(), fetchPendingGroupPayments(), fetchUpcomingGroupPayments()]);
    } catch (e: any) {
      Alert.alert('No se pudo', e.message ?? 'Error desconocido');
    } finally {
      setCashSaving(false);
    }
  };

  // ── sql/775 — marcar si voy yo al evento a cobrar el resto ───────────────
  // Por omisión cobra el proveedor. Al marcar que voy yo, se le avisa a él y
  // al cliente para que nadie llegue con otra idea el día del evento.
  const setCollector = async (item: any, collector: 'group' | 'admin') => {
    setCollectorSaving(item.reservation_id);
    try {
      const { data, error } = await supabase.rpc('admin_set_remaining_collector', {
        p_reservation_id: item.reservation_id,
        p_collector: collector,
        p_note: null,
      });
      if (error || (data as any)?.ok === false) {
        const err = (data as any)?.error ?? error?.message;
        const msg = err === 'already_collected' ? 'Ese resto ya se cobró.'
          : err === 'not_a_deposit_reservation' ? 'Esa reserva no se pagó con anticipo.'
          : err ?? 'No se pudo guardar.';
        throw new Error(msg);
      }
      await fetchCashPending();
    } catch (e: any) {
      Alert.alert('No se pudo', e.message ?? 'Error desconocido');
    } finally {
      setCollectorSaving(null);
    }
  };

  // Toolbar de cola: KPI de dinero pendiente + búsqueda + filtros rápidos.
  // Es una función (no componente) para no perder el foco del TextInput.
  const renderQueueToolbar = (opts: { label: string; amount: number; count: number; overdue?: number; usdAmount?: number }) => (
    <>
      <View style={s.kpiPendingCard}>
        <View style={{ flex: 1 }}>
          <Text style={s.kpiPendingLabel}>{opts.label}</Text>
          <Text style={s.kpiPendingAmount} numberOfLines={1} adjustsFontSizeToFit minimumFontScale={0.6}>
            {fmt(opts.amount)} <Text style={s.currencyTag}>MXN</Text>
          </Text>
          {(opts.usdAmount ?? 0) > 0 && (
            <Text
              style={[s.kpiPendingAmount, { fontSize: 16, color: COLORS.blue }]}
              numberOfLines={1}
              adjustsFontSizeToFit
              minimumFontScale={0.6}
            >
              {fmt(opts.usdAmount!)} <Text style={s.currencyTag}>USD 🇺🇸</Text>
            </Text>
          )}
        </View>
        <View style={{ alignItems: 'flex-end', gap: 4 }}>
          <View style={[s.statusPill, { backgroundColor: 'rgba(255,179,0,0.14)', borderColor: COLORS.orange }]}>
            <Text style={[s.statusPillTx, { color: COLORS.orange }]}>{t('adminFinancialScreen.queue.pendingCount', { count: opts.count })}</Text>
          </View>
          {(opts.overdue ?? 0) > 0 && (
            <View style={[s.statusPill, { backgroundColor: 'rgba(239,83,80,0.14)', borderColor: '#EF5350' }]}>
              <Text style={[s.statusPillTx, { color: '#EF5350' }]}>⚠️ {t('adminFinancialScreen.queue.overdueCount', { count: opts.overdue })}</Text>
            </View>
          )}
        </View>
      </View>
      <View style={s.queueToolbar}>
        <TextInput
          style={s.queueSearch}
          value={qSearch}
          onChangeText={setQSearch}
          placeholder={t('adminFinancialScreen.queue.searchPlaceholder')}
          placeholderTextColor={COLORS.muted}
        />
        <View style={s.queueChips}>
          {([['pending', t('adminFinancialScreen.queue.filterPending')], ['done', t('adminFinancialScreen.queue.filterDone')], ['all', t('adminFinancialScreen.queue.filterAll')]] as const).map(([key, lbl]) => (
            <Pressable
              key={key}
              style={[s.queueChip, qFilter === key && s.queueChipActive]}
              onPress={() => setQFilter(key)}
            >
              <Text style={[s.queueChipTx, qFilter === key && s.queueChipTxActive]}>{lbl}</Text>
            </Pressable>
          ))}
        </View>
        <View style={s.queueChips}>
          {([['all', t('adminFinancialScreen.queue.countryAll')], ['MX', t('adminFinancialScreen.queue.countryMx')], ['US', t('adminFinancialScreen.queue.countryUs')]] as const).map(([key, lbl]) => (
            <Pressable
              key={key}
              style={[s.queueChip, qCountry === key && s.queueChipActive]}
              onPress={() => setQCountry(key)}
            >
              <Text style={[s.queueChipTx, qCountry === key && s.queueChipTxActive]}>{lbl}</Text>
            </Pressable>
          ))}
        </View>
      </View>
    </>
  );

  useEffect(() => { load(); }, [filter]);

  const load = async (isRefresh = false) => {
    if (isRefresh) setRefreshing(true);
    else setLoading(true);
    try {
      // Promise.all rechaza TODO el grupo en cuanto UNA de las 11 truena, y
      // ninguna de las 11 llega a actualizar su estado — aunque el resto
      // hubiera funcionado bien. Eso dejaba pantallas enteras (p.ej.
      // Transferencias) pegadas en datos viejos sin ningún error visible.
      // allSettled deja que cada una se actualice por su cuenta.
      const results = await Promise.allSettled([fetchOverview(), fetchEventFinancials(), fetchPayouts(), fetchPendingGroupPayments(), fetchUpcomingGroupPayments(), fetchPendingGiftPayouts(), fetchAdIncome(), fetchRefunds(), fetchDepositProofs(), fetchCashPending(), fetchBankInfo()]);
      results.forEach(r => { if (r.status === 'rejected') console.warn('[FinancialScreen] load() fetch failed:', r.reason); });
    } finally {
      setLoading(false);
      setRefreshing(false);
    }
  };

  // ── Cola de reembolsos manuales ───────────────────────────────────────────
  const fetchRefunds = async () => {
    const { data, error } = await supabase.rpc('admin_manual_refund_queue');
    if (error) { console.warn('[FinancialScreen] refund queue:', error.message); return; }
    setRefunds((data ?? []) as ManualRefund[]);
  };

  const markProcessing = async (mr: ManualRefund) => {
    const { data } = await supabase.rpc('admin_process_manual_refund', {
      p_refund_id: mr.id, p_action: 'processing',
    });
    if ((data as any)?.ok === false) { Alert.alert(t('adminFinancialScreen.alerts.errorTitle'), (data as any)?.error ?? t('adminFinancialScreen.alerts.tryAgain')); return; }
    fetchRefunds();
  };

  const pickReceipt = async () => {
    Keyboard.dismiss();
    const res = await ImagePicker.launchImageLibraryAsync({
      mediaTypes: ['images'], quality: 0.8, allowsEditing: false,
    });
    if (res.canceled || !res.assets?.[0]?.uri) return;
    // Comprimir ANTES de subir (una foto de celular pesa 3-8 MB; así queda
    // en ~100-300 KB y el "Marcar como enviado" tarda 1-2 s, no 10+)
    try {
      const small = await ImageManipulator.manipulateAsync(
        res.assets[0].uri,
        [{ resize: { width: 1200 } }],
        { compress: 0.7, format: ImageManipulator.SaveFormat.JPEG },
      );
      setReceiptUri(small.uri);
    } catch {
      setReceiptUri(res.assets[0].uri);   // fallback: subir original
    }
  };

  const completeRefund = async () => {
    if (!refundModal) return;
    const reference = refundRef.trim();
    if (!reference) { Alert.alert(t('adminFinancialScreen.alerts.missingReferenceTitle'), t('adminFinancialScreen.alerts.missingReferenceMessage')); return; }
    setRefundSaving(true);
    try {
      // 1. Subir comprobante (opcional pero recomendado)
      let receiptPath: string | null = null;
      if (receiptUri) {
        receiptPath = `${refundModal.client_id}/${refundModal.id}.jpg`;
        const buf = await fetch(receiptUri).then(r => r.arrayBuffer());
        const { error: upErr } = await supabase.storage
          .from('refund-receipts')
          .upload(receiptPath, buf, { contentType: 'image/jpeg', upsert: true });
        if (upErr) throw new Error(t('adminFinancialScreen.alerts.receiptUploadError', { message: upErr.message }));
      }
      // 2. Marcar enviado + notificar al cliente
      const { data, error } = await supabase.rpc('admin_process_manual_refund', {
        p_refund_id: refundModal.id, p_action: 'sent',
        p_transfer_reference: reference, p_receipt_path: receiptPath,
      });
      if (error || (data as any)?.ok === false) {
        throw new Error((data as any)?.error ?? error?.message ?? t('adminFinancialScreen.alerts.couldNotComplete'));
      }
      Alert.alert(t('adminFinancialScreen.alerts.refundCompletedTitle'), t('adminFinancialScreen.alerts.refundCompletedMessage'));
      setRefundModal(null); setRefundRef(''); setReceiptUri(null);
      fetchRefunds();
    } catch (e: any) {
      Alert.alert(t('adminFinancialScreen.alerts.errorTitle'), e.message ?? t('adminFinancialScreen.alerts.tryAgainPeriod'));
    } finally {
      setRefundSaving(false);
    }
  };

  // ── Resumen financiero (RPC con fallback directo) ────────────────────────
  const fetchOverview = async () => {
    // 📊 FUENTE ÚNICA (sql/490): mismas fórmulas que el Dashboard admin.
    // Monedas separadas — MXN es la vista principal, USD se muestra aparte.
    const days = daysFrom(filter);
    const fromDate = days != null
      ? new Date(Date.now() - days * 86400000).toISOString().substring(0, 10)
      : null;
    const { data: summary, error: sumErr } = await supabase.rpc('admin_finance_summary', {
      p_from: fromDate,
      p_to:   null,
    });
    if ((summary as any)?.ok) {
      const rows: any[] = (summary as any).currencies ?? [];
      const mxn = rows.find(m => m.moneda === 'MXN');
      const usd = rows.find(m => m.moneda === 'USD');
      setOverview({
        total_facturado:    Number(mxn?.total_cobrado ?? 0),
        ganancia_bruta:     Number(mxn?.comision_daricefy ?? 0),
        stripe_fees:        Number(mxn?.fees_reales ?? 0),
        fees_no_capturados: Number(mxn?.fees_no_capturados ?? 0),
        mercadopago_fees:   0,
        ganancia_neta:      Number(mxn?.neto_estimado ?? 0),
        artistas_payout:    Number(mxn?.dinero_grupos ?? 0),
        event_count:        Number(mxn?.eventos_cobrados ?? 0),
      });
      setOverviewUsd(usd ?? null);
      return;
    }
    if (sumErr) console.warn('[FinancialScreen] admin_finance_summary:', sumErr.message);

    // Fallback directo desde reservations (incluye stripe_fee_amount real)
    const from = dateFrom(filter);
    let q = supabase
      .from('reservations')
      .select('total_price, group_earnings, service_fee_amount, commission_amount, msi_fee_amount, base_price, stripe_fee_amount, payment_status')
      .in('payment_status', ['paid', 'fully_paid', 'deposit_paid']);
    if (from) q = q.gte('created_at', from);
    const { data: rows } = await q;
    const paid = rows ?? [];

    const totalRevenue  = paid.reduce((s: number, r: any) => s + (r.total_price ?? 0) + (r.msi_fee_amount ?? 0), 0);
    const totalComm     = paid.reduce((s: number, r: any) =>
      s + (r.service_fee_amount ?? r.commission_amount ?? calcServiceFee(r.total_price ?? 0)) + (r.msi_fee_amount ?? 0), 0);
    const totalArtists  = paid.reduce((s: number, r: any) =>
      s + (r.group_earnings ?? r.base_price ?? calcGroupEarnings(r.total_price ?? 0)), 0);
    // 🔒 CERO estimaciones (Fase 0.3): solo se suman fees REALES guardados.
    // Los eventos sin fee capturado se cuentan aparte y se muestran como
    // "No capturado" — jamás se inventa una cifra.
    const totalFeesReales = paid.reduce((s: number, r: any) => s + (r.stripe_fee_amount ?? 0), 0);
    const feesSinCapturar = paid.filter((r: any) => r.stripe_fee_amount == null).length;

    setOverview({
      total_facturado:  totalRevenue,
      ganancia_bruta:   totalComm,
      stripe_fees:      totalFeesReales,
      fees_no_capturados: feesSinCapturar,
      mercadopago_fees: 0,
      ganancia_neta:    totalComm - totalFeesReales,
      artistas_payout:  totalArtists,
      event_count:      paid.length,
    });
  };

  // ── Desglose por evento ───────────────────────────────────────────────────
  const fetchEventFinancials = async () => {
    const days = daysFrom(filter);
    const { data } = await supabase.rpc('get_admin_event_financials', {
      p_days:  days ?? 3650,
      p_limit: 50,
    });

    if (data && (data as any[]).length > 0) {
      setEventFins(data as EventFinancial[]);
      return;
    }

    // Fallback: construir desde reservations directamente
    const from = dateFrom(filter);
    let q = supabase
      .from('reservations')
      .select(`
        id, event_date, created_at, total_price, group_earnings,
        service_fee_amount, commission_amount, msi_fee_amount, base_price,
        stripe_fee_amount, payment_status,
        groups ( name )
      `)
      .in('payment_status', ['paid', 'fully_paid', 'deposit_paid'])
      .order('created_at', { ascending: false })
      .limit(50);
    if (from) q = q.gte('created_at', from);
    const { data: rows } = await q;

    const mapped: EventFinancial[] = (rows ?? []).map((r: any) => {
      const total      = (r.total_price ?? 0) + (r.msi_fee_amount ?? 0);
      const platFee    = (r.service_fee_amount ?? r.commission_amount ?? calcServiceFee(r.total_price ?? 0))
                         + (r.msi_fee_amount ?? 0);
      // 🔒 CERO estimaciones: fee real o null ("No capturado")
      const stripeFee  = r.stripe_fee_amount ?? null;
      return {
        reservation_id:      r.id,
        event_date:          r.event_date ?? null,
        group_name:          (r.groups as any)?.name ?? null,
        event_total:         total,
        platform_fee:        platFee,
        stripe_fee:          stripeFee,
        mercadopago_fee:     0,
        net_platform_profit: stripeFee != null ? platFee - stripeFee : platFee,
        artists_payout:      r.group_earnings ?? r.base_price ?? calcGroupEarnings(r.total_price ?? 0),
        created_at:          r.created_at,
      };
    });
    setEventFins(mapped);
  };

  // ── Ingresos publicitarios (wallet_transactions) ──────────────────────────
  const fetchAdIncome = async () => {
    const from = dateFrom(filter);
    let q = supabase
      .from('wallet_transactions')
      .select('type, amount, description, created_at')
      .in('type', ['ad_income', 'bid_income', 'recommendation_income'])
      .order('created_at', { ascending: false })
      .limit(100);
    if (from) q = q.gte('created_at', from);
    const { data } = await q;
    setAdIncome(data ?? []);
  };

  // ── Fase P1B: cola automática de pagos pendientes por reservation_id ─────
  // Solo lectura. Aparece automáticamente al liberarse una reserva, sin
  // depender de que el grupo solicite nada. total_anticipado/saldo_pendiente
  // son una aproximación provisional hasta que exista P1C (ver copy en la UI).
  const fetchPendingGroupPayments = async () => {
    const { data, error } = await supabase.rpc('admin_get_pending_group_payments', { p_limit: 50 });
    if (error || !(data as any)?.ok) {
      console.warn('[FinancialScreen] pending group payments:', error?.message ?? (data as any)?.error);
      setPendingGroupPayments([]);
      return;
    }
    setPendingGroupPayments((data as any).items ?? []);
  };

  // sql/669 — reservas ya pagadas cuyo evento aún no termina (payout
  // 'held'). Aquí sí se puede dar anticipo (kind='advance' lo exige) —
  // "para sentirme más seguro de que sí van a ir al evento".
  const fetchUpcomingGroupPayments = async () => {
    const { data, error } = await supabase.rpc('admin_get_upcoming_group_payments', { p_limit: 50 });
    if (error || !(data as any)?.ok) {
      console.warn('[FinancialScreen] upcoming group payments:', error?.message ?? (data as any)?.error);
      setUpcomingGroupPayments([]);
      return;
    }
    setUpcomingGroupPayments((data as any).items ?? []);
  };

  // ── sql/773 — comprobantes de anticipo por revisar ───────────────────────
  // Solo lectura. El importe que manda el cliente es DECLARADO: lo que vale es
  // lo que yo verifique en el banco al aprobar.
  const fetchDepositProofs = async () => {
    const { data, error } = await supabase.rpc('admin_get_pending_deposit_proofs', { p_limit: depositLimit });
    if (error || !(data as any)?.ok) {
      console.warn('[FinancialScreen] deposit proofs:', error?.message ?? (data as any)?.error);
      setDepositProofs([]);
      return;
    }
    setDepositProofs((data as any).items ?? []);
    if ((data as any).deposit_min_percent != null) {
      setDepositMinPct(Number((data as any).deposit_min_percent));
    }
  };

  // ── sql/773 — mi cuenta de cobro de anticipos ────────────────────────────
  const fetchBankInfo = async () => {
    const { data, error } = await supabase.rpc('admin_get_deposit_bank_details');
    if (error || !(data as any)?.ok) {
      console.warn('[FinancialScreen] bank details:', error?.message ?? (data as any)?.error);
      setBankInfo(null);
      return;
    }
    setBankInfo(data);
  };

  // Guardar la cuenta. La CLABE se valida en el servidor (18 dígitos): si está
  // mal, el cliente transferiría a una cuenta que no es.
  const handleSaveBank = async () => {
    setBankSaving(true);
    try {
      const { data, error } = await supabase.rpc('admin_set_deposit_bank_details', {
        p_banco: bankName.trim(),
        p_clabe: bankClabe.trim(),
        p_titular: bankHolder.trim(),
        p_notas: bankNotes.trim() || null,
        p_min_pct: bankPct.trim() ? Number(bankPct) : null,
      });
      if (error || (data as any)?.ok === false) {
        const err = (data as any)?.error ?? error?.message;
        const msg = err === 'clabe_invalid'        ? 'La CLABE debe tener 18 dígitos.'
          : err === 'bank_required'                ? 'Falta el nombre del banco.'
          : err === 'holder_required'              ? 'Falta el titular de la cuenta.'
          : err === 'percent_out_of_range'         ? 'El porcentaje debe estar entre 1 y 100.'
          : err === 'not_admin'                    ? 'Solo el admin puede cambiar la cuenta de cobro.'
          : err ?? 'No se pudo guardar.';
        throw new Error(msg);
      }
      setBankModal(false);
      await fetchBankInfo();
      Alert.alert('Cuenta guardada', 'Ya puedes recibir anticipos por transferencia. El cliente verá estos datos al pagar.');
    } catch (e: any) {
      Alert.alert('No se pudo', e.message ?? 'Error desconocido');
    } finally {
      setBankSaving(false);
    }
  };

  // ── sql/775 — eventos con anticipo cuyo resto falta cobrar en efectivo ───
  const fetchCashPending = async () => {
    const { data, error } = await supabase.rpc('admin_get_pending_cash_collections', { p_limit: depositLimit });
    if (error || !(data as any)?.ok) {
      console.warn('[FinancialScreen] cash pending:', error?.message ?? (data as any)?.error);
      setCashPending([]);
      return;
    }
    const items = (data as any).items ?? [];
    setCashPending(items);
    return items;
  };

  // sql/584 — cola de solicitudes de cobro de propinas/regalos acumulados
  const fetchPendingGiftPayouts = async () => {
    const { data, error } = await supabase.rpc('admin_get_pending_gift_payouts');
    if (error || !(data as any)?.ok) {
      console.warn('[FinancialScreen] pending gift payouts:', error?.message ?? (data as any)?.error);
      setPendingGiftPayouts([]);
      return;
    }
    setPendingGiftPayouts((data as any).items ?? []);
  };

  // Fase P1C — registrar anticipo manual por reservation_id. Único RPC de
  // escritura de esta fase; siempre kind='advance', nunca 'final_settlement'
  // (eso es P1E). No toca withdrawals ni WalletScreen.
  const pickAdvanceReceipt = async () => {
    Keyboard.dismiss();
    const res = await ImagePicker.launchImageLibraryAsync({
      mediaTypes: ['images'], quality: 0.8, allowsEditing: false,
    });
    if (res.canceled || !res.assets?.[0]?.uri) return;
    try {
      const small = await ImageManipulator.manipulateAsync(
        res.assets[0].uri,
        [{ resize: { width: 1200 } }],
        { compress: 0.7, format: ImageManipulator.SaveFormat.JPEG },
      );
      setAdvanceReceiptUri(small.uri);
    } catch {
      setAdvanceReceiptUri(res.assets[0].uri);
    }
  };

  const handleRegisterAdvance = async () => {
    if (!advanceModal) return;
    const numAmount = parseFloat(advanceAmount);
    if (!advanceAmount || isNaN(numAmount) || numAmount <= 0) {
      Alert.alert(t('adminFinancialScreen.alerts.invalidAmountTitle'), t('adminFinancialScreen.alerts.invalidAmountMessage')); return;
    }
    if (!advanceReceiptUri) {
      Alert.alert(t('adminFinancialScreen.alerts.missingReceiptTitle'), t('adminFinancialScreen.alerts.missingReceiptAdvanceMessage')); return;
    }
    setAdvanceSaving(true);
    try {
      const receiptPath = `${advanceModal.group_id}/advance_${advanceModal.reservation_id}_${Date.now()}.jpg`;
      const buf = await fetch(advanceReceiptUri).then(r => r.arrayBuffer());
      const { error: upErr } = await supabase.storage
        .from('refund-receipts')
        .upload(receiptPath, buf, { contentType: 'image/jpeg', upsert: true });
      if (upErr) throw new Error(t('adminFinancialScreen.alerts.receiptUploadError', { message: upErr.message }));
      const { data, error } = await supabase.rpc('admin_register_group_payment', {
        p_reservation_id: advanceModal.reservation_id,
        p_amount: numAmount,
        p_kind: 'advance',
        p_receipt_path: receiptPath,
        p_note: advanceNote.trim() || null,
        p_transfer_reference: advanceTransferRef.trim() || null,
        p_transferred_at: advanceTransferredAt.toISOString(),
      });
      if (error || (data as any)?.ok === false) {
        const err = (data as any)?.error ?? error?.message;
        const msg = err === 'exceeds_group_earnings' ? t('adminFinancialScreen.alerts.advanceExceedsEarnings')
          : err === 'insufficient_wallet_bucket' ? t('adminFinancialScreen.alerts.alreadyReceivedOtherWay')
          : err === 'payout_status_not_eligible' ? t('adminFinancialScreen.alerts.advanceNotEligible')
          : err === 'receipt_required' ? t('adminFinancialScreen.alerts.receiptRequired')
          : err === 'transferred_at_required' ? t('adminFinancialScreen.alerts.transferDateRequired')
          : err ?? t('adminFinancialScreen.alerts.advanceRegisterError');
        throw new Error(msg);
      }
      Alert.alert(t('adminFinancialScreen.alerts.advanceRegisteredTitle'), t('adminFinancialScreen.alerts.groupNotified'));
      setAdvanceModal(null); setAdvanceAmount(''); setAdvanceNote(''); setAdvanceReceiptUri(null);
      setAdvanceTransferRef(''); setAdvanceTransferredAt(new Date());
      fetchPendingGroupPayments();
      fetchUpcomingGroupPayments();
    } catch (e: any) {
      Alert.alert(t('adminFinancialScreen.alerts.errorTitle'), e.message ?? t('adminFinancialScreen.alerts.tryAgainPeriod'));
    } finally {
      setAdvanceSaving(false);
    }
  };

  // Fase P1E — comprobante de la liquidación final (mismo patrón de compresión)
  const pickFinalReceipt = async () => {
    Keyboard.dismiss();
    const res = await ImagePicker.launchImageLibraryAsync({
      mediaTypes: ['images'], quality: 0.8, allowsEditing: false,
    });
    if (res.canceled || !res.assets?.[0]?.uri) return;
    try {
      const small = await ImageManipulator.manipulateAsync(
        res.assets[0].uri,
        [{ resize: { width: 1200 } }],
        { compress: 0.7, format: ImageManipulator.SaveFormat.JPEG },
      );
      setFinalReceiptUri(small.uri);
    } catch {
      setFinalReceiptUri(res.assets[0].uri);
    }
  };

  // Fase P1E — liquidación final: monto SIEMPRE el saldo pendiente exacto,
  // nunca editable (el backend rechaza cualquier otro monto: debe ser el
  // remanente exacto, no un pago parcial adicional).
  const handleRegisterFinalSettlement = async () => {
    if (!finalModal) return;
    const amount = Number(finalModal.saldo_pendiente ?? 0);
    if (!(amount > 0)) { Alert.alert(t('adminFinancialScreen.alerts.noBalanceTitle'), t('adminFinancialScreen.alerts.noBalanceMessage')); return; }
    if (!finalReceiptUri) { Alert.alert(t('adminFinancialScreen.alerts.missingReceiptTitle'), t('adminFinancialScreen.alerts.missingReceiptFinalMessage')); return; }
    if (!finalTransferRef.trim()) { Alert.alert(t('adminFinancialScreen.alerts.missingReferenceTitle'), t('adminFinancialScreen.alerts.missingReferenceFinalMessage')); return; }
    setFinalSaving(true);
    try {
      const receiptPath = `${finalModal.group_id}/final_${finalModal.reservation_id}_${Date.now()}.jpg`;
      const buf = await fetch(finalReceiptUri).then(r => r.arrayBuffer());
      const { error: upErr } = await supabase.storage
        .from('refund-receipts')
        .upload(receiptPath, buf, { contentType: 'image/jpeg', upsert: true });
      if (upErr) throw new Error(t('adminFinancialScreen.alerts.receiptUploadError', { message: upErr.message }));
      const { data, error } = await supabase.rpc('admin_register_group_payment', {
        p_reservation_id: finalModal.reservation_id,
        p_amount: amount,
        p_kind: 'final_settlement',
        p_receipt_path: receiptPath,
        p_note: finalNote.trim() || null,
        p_transfer_reference: finalTransferRef.trim(),
        p_transferred_at: finalTransferredAt.toISOString(),
      });
      if (error || (data as any)?.ok === false) {
        const err = (data as any)?.error ?? error?.message;
        const msg = err === 'final_amount_must_match_balance' ? t('adminFinancialScreen.alerts.balanceChanged')
          : err === 'exceeds_group_earnings' ? t('adminFinancialScreen.alerts.finalExceedsBalance')
          : err === 'insufficient_wallet_bucket' ? t('adminFinancialScreen.alerts.alreadyReceivedOtherWay')
          : err === 'payout_status_not_eligible' ? t('adminFinancialScreen.alerts.finalNotReady')
          : err === 'missing_bank_data' ? t('adminFinancialScreen.alerts.missingBankData')
          : err === 'receipt_required' ? t('adminFinancialScreen.alerts.receiptRequired')
          : err === 'transfer_reference_required' ? t('adminFinancialScreen.alerts.transferReferenceRequired')
          : err === 'transferred_at_required' ? t('adminFinancialScreen.alerts.transferDateRequired')
          : err ?? t('adminFinancialScreen.alerts.finalRegisterError');
        throw new Error(msg);
      }
      Alert.alert(t('adminFinancialScreen.alerts.finalRegisteredTitle'), t('adminFinancialScreen.alerts.finalRegisteredMessage'));
      setFinalModal(null); setFinalNote(''); setFinalReceiptUri(null);
      setFinalTransferRef(''); setFinalTransferredAt(new Date());
      fetchPendingGroupPayments();
    } catch (e: any) {
      Alert.alert(t('adminFinancialScreen.alerts.errorTitle'), e.message ?? t('adminFinancialScreen.alerts.tryAgainPeriod'));
    } finally {
      setFinalSaving(false);
    }
  };

  // sql/584 — comprobante del pago de propinas/regalos acumulados (mismo patrón de compresión)
  const pickGiftPayoutReceipt = async () => {
    Keyboard.dismiss();
    const res = await ImagePicker.launchImageLibraryAsync({
      mediaTypes: ['images'], quality: 0.8, allowsEditing: false,
    });
    if (res.canceled || !res.assets?.[0]?.uri) return;
    try {
      const small = await ImageManipulator.manipulateAsync(
        res.assets[0].uri,
        [{ resize: { width: 1200 } }],
        { compress: 0.7, format: ImageManipulator.SaveFormat.JPEG },
      );
      setGiftPayoutReceiptUri(small.uri);
    } catch {
      setGiftPayoutReceiptUri(res.assets[0].uri);
    }
  };

  // sql/584 — monto SIEMPRE el saldo de propinas exacto, nunca editable
  // (el backend rechaza cualquier otro monto: debe ser el remanente exacto).
  const handleRegisterGiftPayout = async () => {
    if (!giftPayoutModal) return;
    const amount = Number(giftPayoutModal.amount ?? 0);
    if (!giftPayoutReceiptUri) { Alert.alert(t('adminFinancialScreen.alerts.missingReceiptTitle'), t('adminFinancialScreen.alerts.missingReceiptFinalMessage')); return; }
    if (!giftPayoutTransferRef.trim()) { Alert.alert(t('adminFinancialScreen.alerts.missingReferenceTitle'), t('adminFinancialScreen.alerts.missingReferenceFinalMessage')); return; }
    setGiftPayoutSaving(true);
    try {
      const receiptPath = `${giftPayoutModal.group_id}/gift_payout_${Date.now()}.jpg`;
      const buf = await fetch(giftPayoutReceiptUri).then(r => r.arrayBuffer());
      const { error: upErr } = await supabase.storage
        .from('refund-receipts')
        .upload(receiptPath, buf, { contentType: 'image/jpeg', upsert: true });
      if (upErr) throw new Error(t('adminFinancialScreen.alerts.receiptUploadError', { message: upErr.message }));
      const { data, error } = await supabase.rpc('admin_register_gift_payout', {
        p_group_id: giftPayoutModal.group_id,
        p_amount: amount,
        p_currency_code: giftPayoutModal.currency,
        p_receipt_path: receiptPath,
        p_transfer_reference: giftPayoutTransferRef.trim(),
        p_transferred_at: giftPayoutTransferredAt.toISOString(),
      });
      if (error || (data as any)?.ok === false) {
        const err = (data as any)?.error ?? error?.message;
        const msg = err === 'amount_must_match_balance' ? t('adminFinancialScreen.alerts.balanceChanged')
          : err === 'insufficient_wallet_bucket' ? t('adminFinancialScreen.alerts.alreadyReceivedOtherWay')
          : err === 'receipt_required' ? t('adminFinancialScreen.alerts.receiptRequired')
          : err === 'transfer_reference_required' ? t('adminFinancialScreen.alerts.transferReferenceRequired')
          : err === 'transferred_at_required' ? t('adminFinancialScreen.alerts.transferDateRequired')
          : err ?? t('adminFinancialScreen.alerts.finalRegisterError');
        throw new Error(msg);
      }
      Alert.alert(t('adminFinancialScreen.alerts.finalRegisteredTitle'), t('adminFinancialScreen.alerts.groupNotified'));
      setGiftPayoutModal(null); setGiftPayoutReceiptUri(null);
      setGiftPayoutTransferRef(''); setGiftPayoutTransferredAt(new Date());
      fetchPendingGiftPayouts();
    } catch (e: any) {
      Alert.alert(t('adminFinancialScreen.alerts.errorTitle'), e.message ?? t('adminFinancialScreen.alerts.tryAgainPeriod'));
    } finally {
      setGiftPayoutSaving(false);
    }
  };

  // ── Historial de retiros (payout_requests) ───────────────────────────────
  const fetchPayouts = async () => {
    // Fuente única: admin_withdrawals_queue (sql/470) — retiros de `withdrawals`
    // enriquecidos con grupo, país/estado/ciudad, moneda y método esperado.
    // El filtro de fecha del panel se aplica client-side (la cola trae 60 máx).
    const { data, error } = await supabase.rpc('admin_withdrawals_queue');
    if (error) { console.warn('[FinancialScreen] withdrawals queue:', error.message); return; }
    const from = dateFrom(filter);
    const rows = ((data as any) ?? []).filter((x: any) => !from || x.created_at >= from);
    setPayouts(rows);
  };

  // Completar retiro: transferencia hecha → referencia + comprobante → notifica al grupo
  const completePayout = async () => {
    if (!payoutModal) return;
    const reference = refundRef.trim();
    if (!reference) { Alert.alert('Falta la referencia', 'Escribe la clave de rastreo o folio de la transferencia.'); return; }
    setRefundSaving(true);
    try {
      let receiptPath: string | null = null;
      const ownerId = payoutModal.user_id;
      if (receiptUri && ownerId) {
        receiptPath = `${ownerId}/payout_${payoutModal.id}.jpg`;
        const buf = await fetch(receiptUri).then(r => r.arrayBuffer());
        const { error: upErr } = await supabase.storage
          .from('refund-receipts')
          .upload(receiptPath, buf, { contentType: 'image/jpeg', upsert: true });
        if (upErr) throw new Error(`No se pudo subir el comprobante: ${upErr.message}`);
      }
      const { data, error } = await supabase.rpc('admin_complete_payout', {
        p_payout_id: payoutModal.id,
        p_transfer_reference: reference,
        p_receipt_path: receiptPath,
      });
      if (error || (data as any)?.ok === false) {
        throw new Error((data as any)?.error ?? error?.message ?? 'No se pudo completar');
      }
      Alert.alert('✅ Retiro completado', 'El grupo fue notificado con su comprobante.');
      setPayoutModal(null); setRefundRef(''); setReceiptUri(null);
      fetchPayouts();
    } catch (e: any) {
      Alert.alert('Error', e.message ?? 'Intenta de nuevo.');
    } finally {
      setRefundSaving(false);
    }
  };

  const summary = proofModal ? reviewSummary(proofModal, proofAmount) : null;
  const queue = showCash ? recentCashFirst(cashPending, recentCash) : depositProofs;
  const page = depositPage(queue, depositQuery, pageNumber);
  const fmt = (n: number) =>
    `$${n.toLocaleString('es-MX', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;

  const payoutTypeLabel = (t: string | null) => {
    switch (t) {
      case 'deposit_group':   return 'Anticipo (grupo)';
      case 'final_group':     return 'Pago final (grupo)';
      case 'member':          return 'Integrante';
      case 'talent_invited':  return 'Talento invitado';
      case 'final_referral':  return 'Referido';
      default:                return t ?? '—';
    }
  };

  if (loading) {
    return (
      <View style={s.loadingCtr}>
        <ActivityIndicator size="large" color={COLORS.green} />
      </View>
    );
  }

  return (
    <View style={s.container}>
      <Particles />
      <SafeAreaView style={{ flex: 1 }}>

        {/* HEADER */}
        <View style={s.header}>
          <Pressable style={s.backBtn} onPress={() => navigation.goBack()}>
            <ArrowLeft size={20} color={COLORS.text} />
          </Pressable>
          <Text style={s.headerTitle}>Panel Financiero</Text>
          <View style={{ width: 40 }} />
        </View>

        <ScrollView
          ref={financeScroll}
          keyboardShouldPersistTaps="handled"
          showsVerticalScrollIndicator={false}
          contentContainerStyle={s.scroll}
          refreshControl={
            <RefreshControl refreshing={refreshing} onRefresh={() => load(true)} tintColor={COLORS.green} />
          }
        >
          {/* La cola de anticipos no usa el periodo de los informes. */}
          {activeTab !== 'deposits' && <View style={s.filterRow}>
            {DATE_OPTIONS.map(opt => (
              <Pressable
                key={opt.value}
                style={[s.filterChip, filter === opt.value && s.filterChipActive]}
                onPress={() => setFilter(opt.value)}
              >
                <Text style={[s.filterChipText, filter === opt.value && s.filterChipTextActive]}>
                  {opt.label}
                </Text>
              </Pressable>
            ))}
          </View>}

          {/* TABS (scrolleables — 5 secciones ya no caben en una fila fija) */}
          <View style={s.tabRow}>
            <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={s.tabRowContent}>
              {(['overview', 'refunds', 'deposits', 'events', 'ads', 'transfers'] as TabView[]).map(tab => {
                const pendingRefunds = refunds.filter(x => x.status !== 'sent').length;
                // sql/773+775 — lo que espera una decisión mía en Anticipos:
                // comprobantes por revisar + efectivo por cobrar + adeudos.
                const pendingDeposits = depositProofs.length + cashPending.length;
                return (
                <Pressable
                  key={tab}
                  style={[s.tab, activeTab === tab && s.tabActive]}
                  onPress={() => setActiveTab(tab)}
                >
                  <Text style={[s.tabText, activeTab === tab && s.tabTextActive]}>
                    {tab === 'overview' ? 'Resumen'
                      : tab === 'events' ? 'Eventos'
                      : tab === 'ads'    ? '📢 Publicidad'
                      : tab === 'refunds' ? '💸 Reembolsos'
                      : tab === 'deposits' ? '🧾 Anticipos'
                      : '💵 Transferencias'}
                  </Text>
                  {tab === 'refunds' && pendingRefunds > 0 && (
                    <View style={s.tabBadge}>
                      <Text style={s.tabBadgeTx}>{pendingRefunds}</Text>
                    </View>
                  )}
                  {tab === 'deposits' && pendingDeposits > 0 && (
                    <View style={s.tabBadge}>
                      <Text style={s.tabBadgeTx}>{pendingDeposits}</Text>
                    </View>
                  )}
                  {tab === 'transfers' && payouts.filter((x: any) => ['pending','processing'].includes(x.status)).length > 0 && (
                    <View style={s.tabBadge}>
                      <Text style={s.tabBadgeTx}>{payouts.filter((x: any) => ['pending','processing'].includes(x.status)).length}</Text>
                    </View>
                  )}
                </Pressable>
              );})}
            </ScrollView>
          </View>

          {/* ══ TAB: RESUMEN ══ */}
          {activeTab === 'overview' && overview && (
            <>
              {/* 📊 Descargar reporte — igual que en Reportes: formato (Excel/
                  PDF) → país → rango; validado en servidor */}
              <Pressable
                style={[s.reportBtn, downloadingReport && { opacity: 0.6 }]}
                disabled={downloadingReport}
                onPress={() => {
                  const download = async (format: 'xlsx' | 'pdf', country: string, days: number | null) => {
                    setDownloadingReport(true);
                    try {
                      const from = days != null
                        ? new Date(Date.now() - days * 86400000).toISOString().substring(0, 10)
                        : null;
                      const { data, error } = await supabase.functions.invoke('generate-report', {
                        body: { mode: 'admin', format, country, from },
                      });
                      if (error || !(data as any)?.ok) {
                        Alert.alert('No se pudo generar', (data as any)?.error ?? error?.message ?? 'Intenta de nuevo.');
                        return;
                      }
                      if (format === 'pdf') {
                        await exportDaricefyReportPdf((data as any).report);
                      } else {
                        await Linking.openURL((data as any).url);
                      }
                    } catch {
                      Alert.alert('Error', 'No se pudo descargar el reporte.');
                    } finally {
                      setDownloadingReport(false);
                    }
                  };
                  const pickRange = (format: 'xlsx' | 'pdf', country: string) => {
                    Alert.alert('📅 Periodo', 'Elige el rango de fechas', [
                      { text: 'Últimos 30 días', onPress: () => download(format, country, 30) },
                      { text: 'Últimos 90 días', onPress: () => download(format, country, 90) },
                      { text: 'Este año',        onPress: () => download(format, country, 365) },
                      { text: 'Todo',            onPress: () => download(format, country, null) },
                      { text: 'Cancelar', style: 'cancel' },
                    ]);
                  };
                  const pickCountry = (format: 'xlsx' | 'pdf') => {
                    Alert.alert('🌎 Alcance', '¿De qué país?', [
                      { text: '🌎 Todos (reporte global)', onPress: () => pickRange(format, 'all') },
                      { text: '🇲🇽 México',                onPress: () => pickRange(format, 'MX') },
                      { text: '🇺🇸 Estados Unidos',        onPress: () => pickRange(format, 'US') },
                      { text: '🇨🇦 Canadá',                onPress: () => pickRange(format, 'CA') },
                      { text: 'Cancelar', style: 'cancel' },
                    ]);
                  };
                  Alert.alert('⬇ Descargar reporte', '¿En qué formato?', [
                    { text: '📊 Excel (.xlsx)',  onPress: () => pickCountry('xlsx') },
                    { text: '📄 PDF ejecutivo',  onPress: () => pickCountry('pdf') },
                    { text: 'Cancelar', style: 'cancel' },
                  ]);
                }}
              >
                <Text style={s.reportBtnTx}>
                  {downloadingReport ? 'Generando reporte…' : '⬇ Descargar reporte (Excel o PDF)'}
                </Text>
              </Pressable>

              {/* Row 1: Total facturado + Ganancia bruta */}
              <View style={s.kpiRow}>
                <KpiCard
                  icon={<DollarSign size={16} color={COLORS.green} />}
                  label="Total Facturado"
                  value={fmt(overview.total_facturado)}
                  sub={`${overview.event_count} eventos`}
                  accent={COLORS.green}
                />
                <KpiCard
                  icon={<TrendingUp size={16} color={COLORS.blue} />}
                  label="Ganancia Bruta"
                  value={fmt(overview.ganancia_bruta)}
                  sub={overview.total_facturado > 0
                    ? `${((overview.ganancia_bruta / overview.total_facturado) * 100).toFixed(1)}% · fee + MSI`
                    : '—'}
                  accent={COLORS.blue}
                />
              </View>

              {/* Row 2: Comisión plataforma + Pagado artistas.
                  La etiqueta de abajo ya NO lleva porcentaje: la tasa dejó de
                  ser una sola. pricing_config la define por moneda, y hoy MXN
                  va al 15% mientras USD y CAD siguen al 20%, así que escribir
                  un número fijo mentiría en una de las dos. El importe que se
                  muestra es el realmente cobrado, que es lo que importa. */}
              <View style={s.kpiRow}>
                <KpiCard
                  icon={<CheckCircle size={16} color={COLORS.green} />}
                  label="Tu Comisión"
                  value={fmt(overview.ganancia_bruta)}
                  sub="markup de plataforma · ganancia real"
                  accent={COLORS.green}
                />
                <KpiCard
                  icon={<AlertCircle size={16} color={COLORS.gold} />}
                  label="Pagado Artistas"
                  value={fmt(overview.artistas_payout)}
                  sub="al grupo + integrantes"
                  accent={COLORS.gold}
                />
              </View>

              {/* Row 3: comisión de procesadores (solo REAL) + neto */}
              <View style={s.kpiRow}>
                <KpiCard
                  icon={<Zap size={16} color={COLORS.orange} />}
                  label="Comisión procesadores"
                  value={fmt(overview.stripe_fees)}
                  sub={(overview.fees_no_capturados ?? 0) > 0
                    ? `⚠️ ${overview.fees_no_capturados} evento(s) sin fee capturado`
                    : 'solo fees reales'}
                  accent={COLORS.orange}
                />
                <KpiCard
                  icon={<Minus size={16} color={COLORS.muted2} />}
                  label="Neto tras procesadores"
                  value={fmt(overview.ganancia_neta)}
                  sub="comisión − fees reales"
                  accent={COLORS.muted2}
                />
              </View>

              {/* 🇺🇸 Fila USD separada (jamás sumada con MXN) */}
              {overviewUsd && Number(overviewUsd.total_cobrado) > 0 && (
                <View style={s.barCard}>
                  <Text style={s.barTitle}>🇺🇸 Operación en USD (separada)</Text>
                  <Text style={{ fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, lineHeight: 18 }}>
                    Cobrado: US${Number(overviewUsd.total_cobrado).toLocaleString('en-US')}  ·  Grupos: US${Number(overviewUsd.dinero_grupos).toLocaleString('en-US')}  ·  Comisión: US${Number(overviewUsd.comision_daricefy).toLocaleString('en-US')}  ·  Neto: US${Number(overviewUsd.neto_estimado).toLocaleString('en-US')}
                  </Text>
                </View>
              )}

              {/* Barra de distribución */}
              {overview.total_facturado > 0 && (
                <View style={s.barCard}>
                  <Text style={s.barTitle}>Distribución del dinero</Text>
                  <View style={s.barTrack}>
                    <View style={[s.barFill, { flex: overview.ganancia_bruta / overview.total_facturado, backgroundColor: COLORS.green }]} />
                    <View style={[s.barFill, { flex: overview.stripe_fees / overview.total_facturado, backgroundColor: COLORS.orange }]} />
                    <View style={[s.barFill, { flex: overview.mercadopago_fees / overview.total_facturado, backgroundColor: COLORS.muted }]} />
                    <View style={[s.barFill, { flex: overview.artistas_payout / overview.total_facturado, backgroundColor: COLORS.blue }]} />
                  </View>
                  <View style={s.barLegend}>
                    <LegendDot color={COLORS.green}  label={`Tu comisión ${fmt(overview.ganancia_bruta)}`} />
                    <LegendDot color={COLORS.orange} label={`Procesadores ${fmt(overview.stripe_fees)}`} />
                    <LegendDot color={COLORS.blue}   label={`Artistas ${fmt(overview.artistas_payout)}`} />
                  </View>
                </View>
              )}

              {/* Ecuación resumen */}
              <View style={s.equationCard}>
                <Text style={s.equationTitle}>Cómo se calcula tu ganancia</Text>
                <View style={s.equationRow}>
                  {/* Igual que arriba: la tasa es por moneda (MXN 15%, USD y
                      CAD 20%), así que escribirla aquí seria mentir en una de
                      las dos. */}
                  <Text style={s.eqLabel}>Tu comisión cobrada (markup real)</Text>
                  <Text style={[s.eqValue, { color: COLORS.green }]} numberOfLines={1} adjustsFontSizeToFit minimumFontScale={0.7}>{fmt(overview.ganancia_bruta)}</Text>
                </View>
                <View style={s.equationRow}>
                  <Text style={s.eqLabel}>− Comisión procesadores (real)</Text>
                  <Text style={[s.eqValue, { color: COLORS.orange }]} numberOfLines={1} adjustsFontSizeToFit minimumFontScale={0.7}>−{fmt(overview.stripe_fees)}</Text>
                </View>
                <View style={[s.equationRow, s.equationTotal]}>
                  <Text style={s.eqTotalLabel}>= Neto real tras costos</Text>
                  <Text style={s.eqTotalValue} numberOfLines={1} adjustsFontSizeToFit minimumFontScale={0.6}>{fmt(overview.ganancia_neta)}</Text>
                </View>
              </View>
            </>
          )}

          {/* ══ TAB: DESGLOSE POR EVENTO ══ */}
          {activeTab === 'events' && (
            <>
              <Text style={s.sectionTitle}>Desglose por evento</Text>
              {eventFinancials.length === 0 && (
                <View style={s.emptyCard}>
                  <Text style={s.emptyText}>Sin datos en este período</Text>
                  <Text style={s.emptySubText}>Sin reservas pagadas en este período</Text>
                </View>
              )}
              {eventFinancials.map(ev => (
                <View key={ev.reservation_id} style={s.eventCard}>
                  <View style={s.eventCardHeader}>
                    <View style={{ flex: 1 }}>
                      <Text style={s.eventGroup} numberOfLines={1}>
                        {ev.group_name ?? 'Grupo'}
                      </Text>
                      <Text style={s.eventDate}>
                        {ev.event_date
                          ? new Date(ev.event_date).toLocaleDateString('es-MX', { day: '2-digit', month: 'short', year: 'numeric' })
                          : '—'}
                        {' · '}
                        #{ev.reservation_id.slice(0, 8)}
                      </Text>
                    </View>
                    <Text style={s.eventTotal}>{fmt(ev.event_total)}</Text>
                  </View>

                  <View style={s.eventDivider} />

                  <EventRow label="Comisión plataforma" value={fmt(ev.platform_fee)} color={COLORS.blue} />
                  <EventRow
                    label="− Comisión procesador"
                    value={ev.stripe_fee != null ? `−${fmt(ev.stripe_fee)}` : 'No capturado'}
                    color={COLORS.orange}
                  />
                  {ev.mercadopago_fee > 0 && (
                    <EventRow label="− Comisión MercadoPago" value={`−${fmt(ev.mercadopago_fee)}`} color={COLORS.muted2} />
                  )}
                  <EventRow label="Ganancia neta plataforma" value={fmt(ev.net_platform_profit)} color={COLORS.green} bold />
                  <EventRow label="Pagado a artistas" value={fmt(ev.artists_payout)} color={COLORS.gold} />
                </View>
              ))}

              {/* ══ sql/584: propinas/regalos acumulados, independientes de reserva ══ */}
              <Text style={[s.sectionTitle, { marginTop: 20 }]}>Propinas y regalos acumulados</Text>
              <Text style={s.p1bHint}>
                El grupo solicita cobrar cuando su saldo de propinas pasa el mínimo
                ($200 MXN / $12 USD) — no depende de ninguna reserva.
              </Text>
              {pendingGiftPayouts.length === 0 && (
                <View style={s.emptyCard}>
                  <Text style={s.emptyText}>Sin solicitudes de propinas pendientes</Text>
                </View>
              )}
              {pendingGiftPayouts.map((r: any) => (
                <View key={r.request_id} style={s.refundCard}>
                  <Text style={s.payoutName} numberOfLines={1}>{r.group_name ?? '—'}</Text>
                  <View style={{ flexDirection: 'row', justifyContent: 'space-between', marginTop: 8 }}>
                    <Text style={[s.payoutAmount, { fontSize: 16 }]}>Monto solicitado</Text>
                    <Text style={[s.payoutAmount, { fontSize: 16 }]}>
                      {r.currency === 'USD' ? 'US$' : '$'}{Number(r.amount ?? 0).toLocaleString('es-MX', { minimumFractionDigits: 2 })} {r.currency}
                    </Text>
                  </View>
                  {r.bank_clabe ? (
                    <Text style={[s.payoutType, { marginTop: 6 }]}>
                      🏦 {r.bank_name ?? 'Banco'} · CLABE ···{String(r.bank_clabe).slice(-4)} · {r.account_holder ?? '—'}
                    </Text>
                  ) : (
                    <Text style={[s.payoutType, { marginTop: 6, color: COLORS.orange }]}>
                      ⚠️ Sin datos bancarios — pide al grupo que los complete en su Wallet
                    </Text>
                  )}
                  <Pressable
                    style={[s.reportBtn, { marginTop: 10, backgroundColor: COLORS.green }]}
                    onPress={() => {
                      setGiftPayoutModal(r); setGiftPayoutReceiptUri(null);
                      setGiftPayoutTransferRef(''); setGiftPayoutTransferredAt(new Date());
                    }}
                  >
                    <Text style={[s.reportBtnTx, { color: COLORS.bg }]}>🎁 Registrar pago de propinas</Text>
                  </Pressable>
                </View>
              ))}
            </>
          )}

          {/* ══ TAB: RETIROS DE GRUPOS (cola de trabajo + historial) ══ */}
          {/* ══ TAB: ANTICIPOS (sql/773 + sql/775) ══ */}
          {activeTab === 'deposits' && (
            <>
              <View style={s.queueTabs}>
                {[false, true].map(cash => (
                  <Pressable key={String(cash)} accessibilityRole="tab" accessibilityState={{ selected: showCash === cash }}
                    style={[s.queueTab, showCash === cash && s.queueActive]}
                    onPress={() => { setRecentCash(null); setShowCash(cash); setPageNumber(1); setDepositQuery(''); }}>
                    <Text style={[s.queueLabel, showCash === cash && { color: COLORS.green }]}>
                      {cash ? 'Efectivo' : 'Por revisar'} · {cash ? cashPending.length : depositProofs.length}
                    </Text>
                  </Pressable>
                ))}
              </View>
              <Text style={s.queueMeta}>{showCash
                ? 'Elige quién cobrará el efectivo del proveedor. Registra el cobro al terminar el evento.'
                : 'Comprobantes pendientes de verificación bancaria.'}</Text>
              {queue.length > 0 && (
                <View style={s.depositSearch}>
                  <TextInput style={s.queueInput} value={depositQuery} autoCorrect={false}
                    accessibilityLabel="Buscar pendientes" placeholderTextColor="#9DA6AA"
                    placeholder={showCash ? 'Cliente, proveedor o fecha' : 'Cliente, proveedor, folio o fecha'}
                    onChangeText={value => { setDepositQuery(value); setPageNumber(1); }} />
                  {!!depositQuery && <Pressable accessibilityRole="button" accessibilityLabel="Limpiar búsqueda"
                    onPress={() => { setDepositQuery(''); setPageNumber(1); }} hitSlop={8}>
                    <X size={19} color={COLORS.text} />
                  </Pressable>}
                </View>
              )}
              {queue.length >= depositLimit && <Text style={s.queueMeta}>Se muestran los primeros {depositLimit} pendientes. Actualiza después de revisarlos.</Text>}
              {page.count === 0 && (
                <View style={s.emptyCard}>
                  <Text style={s.emptyText}>{queue.length ? 'Sin coincidencias' : showCash ? 'Sin efectivo pendiente por cobrar' : 'Sin comprobantes por revisar'}</Text>
                </View>
              )}
              {!showCash && page.rows.map((d: any) => (
                <Pressable key={d.proof_id} accessibilityRole="button" style={s.queueRow}
                  onPress={() => {
                    setReviewDetails(false);
                    setProofModal(d);
                    setProofAmount(String(d.declared_amount ?? ''));
                    setProofNote('');
                  }}>
                  <View style={{ flex: 1, gap: 3 }}>
                    <Text style={s.queueName} numberOfLines={1}>{d.client_name || 'Cliente'}</Text>
                    <Text style={s.queueMeta} numberOfLines={1}>{d.group_name || 'Proveedor'}</Text>
                    <Text style={s.queueMeta}>{depositDate(d.event_date)}{d.folio ? ' · ' + d.folio : ''}</Text>
                    {proofWarnings(d).length > 0 && <Text style={s.queueWarning}>Con observaciones</Text>}
                  </View>
                  <Text style={s.queueReview}>Revisar</Text>
                </Pressable>
              ))}
              {showCash && page.rows.map((r: any) => (
                <View key={r.reservation_id} style={[s.refundCard, r.reservation_id === recentCash && { borderColor: COLORS.green }]}>
                  {r.reservation_id === recentCash && <Text style={s.queueRef}>Anticipo aprobado · Elige quién cobra</Text>}
                  <Text style={s.payoutName} numberOfLines={1}>
                    {r.group_name ?? 'Proveedor'} · {r.client_name ?? 'Cliente'}
                  </Text>
                  <Text style={s.payoutType}>
                    {depositDate(r.event_date)}
                  </Text>
                  <View style={{ flexDirection: 'row', justifyContent: 'space-between', marginTop: 8 }}>
                    <Text style={s.payoutType}>Total del evento</Text>
                    <Text style={s.payoutType}>{fmt(Number(r.total_price ?? 0))} {r.currency}</Text>
                  </View>
                  <View style={{ flexDirection: 'row', justifyContent: 'space-between' }}>
                    <Text style={s.payoutType}>Anticipo ya cobrado</Text>
                    <Text style={s.payoutType}>{fmt(Number(r.deposit_amount ?? 0))}</Text>
                  </View>
                  <View style={{ flexDirection: 'row', justifyContent: 'space-between' }}>
                    <Text style={[s.payoutAmount, { fontSize: 16 }]}>Falta cobrar</Text>
                    <Text style={[s.payoutAmount, { fontSize: 16 }]}>{fmt(Number(r.restante ?? 0))}</Text>
                  </View>
                  <Text style={[s.payoutType, { marginTop: 4, color: COLORS.muted2 }]}>
                    {r.collector === 'admin' ? 'Cobra Daricefy. Entrega todo el efectivo al proveedor.' : 'El proveedor cobra el saldo y se queda con todo el efectivo.'}
                  </Text>

                  {/* Quién va a cobrar. Por omisión, el proveedor. */}
                  <Text style={[s.payoutType, { marginTop: 10 }]}>¿Quién cobra el efectivo?</Text>
                  <View style={{ flexDirection: 'row', gap: 8, marginTop: 6 }}>
                    <Pressable
                      style={[
                        s.reportBtn,
                        { flex: 1, paddingVertical: 10 },
                        r.collector !== 'admin' && { backgroundColor: COLORS.green },
                        collectorSaving === r.reservation_id && { opacity: 0.5 },
                      ]}
                      onPress={() => setCollector(r, 'group')}
                      disabled={collectorSaving === r.reservation_id}
                    >
                      <Text style={[s.reportBtnTx, r.collector !== 'admin' && { color: COLORS.bg }]}>
                        El proveedor
                      </Text>
                    </Pressable>
                    <Pressable
                      style={[
                        s.reportBtn,
                        { flex: 1, paddingVertical: 10 },
                        r.collector === 'admin' && { backgroundColor: COLORS.greenMuted },
                        collectorSaving === r.reservation_id && { opacity: 0.5 },
                      ]}
                      onPress={() => r.collector !== 'admin' ? setCollector(r, 'admin') :
                        Alert.alert('¿Vas a cobrar personalmente?', 'Si hay un trabajador asignado, perderá el encargo.', [
                          { text: 'Cancelar', style: 'cancel' },
                          { text: 'Voy yo', onPress: () => setCollector(r, 'admin') },
                        ])}
                      disabled={collectorSaving === r.reservation_id}
                    >
                      <Text style={[s.reportBtnTx, r.collector === 'admin' && { color: COLORS.green }]}>
                        Voy yo
                      </Text>
                    </Pressable>
                  </View>

                  <FieldTeam key={r.collector} revision={r} mode="cash" reservation={r.reservation_id}
                    refresh={async () => { await fetchCashPending(); }} />
                  {/* Registrar el cobro: solo tiene sentido si ya terminó. */}
                  {r.ya_termino ? (
                    <Pressable
                      style={[s.reportBtn, { marginTop: 10, backgroundColor: COLORS.green }]}
                      onPress={() => { setCashModal(r); setCashNote(''); }}
                    >
                      <Text style={[s.reportBtnTx, { color: COLORS.bg }]}>
                        💵 Registrar el cobro
                      </Text>
                    </Pressable>
                  ) : (
                    <Text style={[s.payoutType, { marginTop: 10, color: COLORS.muted2 }]}>
                      El cobro se registra desde que el evento empieza
                    </Text>
                  )}
                </View>
              ))}
              {page.pages > 1 && (
                <View style={s.queuePager}>
                  <Pressable accessibilityRole="button" disabled={page.page === 1} onPress={() => changeDepositPage(page.page - 1)}>
                    <Text style={[s.queueNav, page.page === 1 && { opacity: 0.4 }]}>Anterior</Text>
                  </Pressable>
                  <Text style={s.queueMeta}>{page.page} / {page.pages}</Text>
                  <Pressable accessibilityRole="button" disabled={page.page === page.pages} onPress={() => changeDepositPage(page.page + 1)}>
                    <Text style={[s.queueNav, page.page === page.pages && { opacity: 0.4 }]}>Siguiente</Text>
                  </Pressable>
                </View>
              )}
              {/* ── 0. Mi cuenta de cobro ── */}
              <Text style={s.sectionTitle}>Tu cuenta para recibir anticipos</Text>
              <Text style={s.p1bHint}>
                Es la cuenta que el cliente ve cuando elige pagar por
                transferencia. Mientras esté incompleta, esa forma de pago no
                le aparece.
              </Text>
              <View style={s.refundCard}>
                {bankInfo?.completo ? (
                  <>
                    <Text style={s.payoutName}>{bankInfo.banco}</Text>
                    <Text style={s.payoutType}>CLABE ···{String(bankInfo.clabe ?? '').slice(-4)}</Text>
                    <Text style={s.payoutType}>{bankInfo.titular}</Text>
                    <Text style={[s.payoutType, { marginTop: 6 }]}>
                      Anticipo mínimo: {Number(bankInfo.porcentaje_minimo ?? 50)}% del total
                    </Text>
                  </>
                ) : (
                  <View style={[s.statusPill, { alignSelf: 'flex-start', backgroundColor: 'rgba(255,152,0,0.14)', borderColor: COLORS.orange }]}>
                    <Text style={[s.statusPillTx, { color: COLORS.orange }]}>
                      ⚠️ Falta capturar tu cuenta
                    </Text>
                  </View>
                )}
                <Pressable
                  style={[s.reportBtn, { marginTop: 10 }]}
                  onPress={() => {
                    setBankName(bankInfo?.banco ?? '');
                    setBankClabe(bankInfo?.clabe ?? '');
                    setBankHolder(bankInfo?.titular ?? '');
                    setBankNotes(bankInfo?.notas ?? '');
                    setBankPct(String(bankInfo?.porcentaje_minimo ?? 50));
                    setBankModal(true);
                  }}
                >
                  <Text style={s.reportBtnTx}>
                    {bankInfo?.completo ? '✏️ Cambiar cuenta' : '🏦 Capturar cuenta'}
                  </Text>
                </Pressable>
              </View>

              <View style={{ height: 20 }} />
            </>
          )}

          {activeTab === 'transfers' && (() => {
            const pendPay = payouts.filter((x: any) => ['pending', 'processing'].includes(x.status));
            const pendMXN = pendPay.filter((x: any) => (x.currency ?? 'MXN') === 'MXN').reduce((sum: number, x: any) => sum + Number(x.amount ?? 0), 0);
            const pendUSD = pendPay.filter((x: any) => x.currency === 'USD').reduce((sum: number, x: any) => sum + Number(x.amount ?? 0), 0);
            const visiblePay = payouts.filter((p: any) => matchesQueue(
              ['pending', 'processing'].includes(p.status) ? 'pending' : 'done',
              p.country_code,
              p.group_name, p.owner_name, p.bank_name, p.bank_clabe, p.state, p.city,
            ));
            return (
            <>
              {/* ══ sql/669: eventos ya pagados, aún por venir — dar anticipo ══ */}
              <Text style={s.sectionTitle}>Próximos eventos pagados</Text>
              <Text style={s.p1bHint}>
                Ya cobraste el evento pero todavía no sucede. Dale un anticipo al
                proveedor (grupo o cualquier otra categoría) si quieres asegurar
                que sí va a presentarse — el saldo restante se calcula solo.
              </Text>
              {upcomingGroupPayments.length === 0 && (
                <View style={s.emptyCard}>
                  <Text style={s.emptyText}>Sin eventos pagados pendientes por venir</Text>
                </View>
              )}
              {upcomingGroupPayments.map((r: any) => (
                <View key={r.reservation_id} style={s.refundCard}>
                  <Text style={s.payoutName} numberOfLines={1}>
                    {r.group_name ?? '—'}{r.group_genre ? ` · ${r.group_genre}` : ''} · {r.client_name ?? '—'}
                  </Text>
                  <Text style={s.payoutType}>
                    {r.folio ? `Folio ${r.folio} · ` : ''}
                    {r.event_date ? new Date(r.event_date).toLocaleDateString('es-MX', { day: '2-digit', month: 'short', year: 'numeric' }) : '—'}
                    {r.event_time ? ` · ${r.event_time}` : ''}
                  </Text>
                  <View style={{ flexDirection: 'row', justifyContent: 'space-between', marginTop: 8 }}>
                    <Text style={s.payoutType}>Ganancia del proveedor</Text>
                    <Text style={s.payoutType}>{fmt(Number(r.group_earnings ?? 0))}</Text>
                  </View>
                  <View style={{ flexDirection: 'row', justifyContent: 'space-between' }}>
                    <Text style={s.payoutType}>Total anticipado</Text>
                    <Text style={s.payoutType}>{fmt(Number(r.total_anticipado ?? 0))}</Text>
                  </View>
                  <View style={{ flexDirection: 'row', justifyContent: 'space-between' }}>
                    <Text style={[s.payoutAmount, { fontSize: 16 }]}>Le seguirías debiendo</Text>
                    <Text style={[s.payoutAmount, { fontSize: 16 }]}>{fmt(Number(r.saldo_pendiente ?? 0))}</Text>
                  </View>
                  <Pressable
                    style={[s.reportBtn, { marginTop: 10 }]}
                    onPress={() => {
                      setAdvanceModal(r); setAdvanceAmount(''); setAdvanceNote(''); setAdvanceReceiptUri(null);
                      setAdvanceTransferRef(''); setAdvanceTransferredAt(new Date());
                    }}
                  >
                    <Text style={s.reportBtnTx}>💵 Registrar anticipo</Text>
                  </Pressable>
                </View>
              ))}

              {/* ══ Fase P1B: pagos pendientes por reservation_id (solo lectura) ══ */}
              <Text style={[s.sectionTitle, { marginTop: 24 }]}>Pagos pendientes por reserva</Text>
              <Text style={s.p1bHint}>
                El saldo ya descuenta los anticipos registrados — aparece automáticamente
                al liberarse cada reserva, sin depender de que el grupo solicite nada.
                Las reservas ya cubiertas al 100% no aparecen aquí.
              </Text>
              {pendingGroupPayments.length === 0 && (
                <View style={s.emptyCard}>
                  <Text style={s.emptyText}>Sin reservas liberadas pendientes de pago</Text>
                </View>
              )}
              {pendingGroupPayments.map((r: any) => (
                <View key={r.reservation_id} style={s.refundCard}>
                  <Text style={s.payoutName} numberOfLines={1}>
                    {r.group_name ?? '—'} · {r.client_name ?? '—'}
                  </Text>
                  <Text style={s.payoutType}>
                    {r.folio ? `Folio ${r.folio} · ` : ''}
                    {r.event_date ? new Date(r.event_date).toLocaleDateString('es-MX', { day: '2-digit', month: 'short', year: 'numeric' }) : '—'}
                    {r.event_time ? ` · ${r.event_time}` : ''}
                  </Text>
                  <View style={{ flexDirection: 'row', justifyContent: 'space-between', marginTop: 8 }}>
                    <Text style={s.payoutType}>Ganancia del grupo</Text>
                    <Text style={s.payoutType}>{fmt(Number(r.group_earnings ?? 0))}</Text>
                  </View>
                  <View style={{ flexDirection: 'row', justifyContent: 'space-between' }}>
                    <Text style={s.payoutType}>Total anticipado</Text>
                    <Text style={s.payoutType}>{fmt(Number(r.total_anticipado ?? 0))}</Text>
                  </View>
                  <View style={{ flexDirection: 'row', justifyContent: 'space-between' }}>
                    <Text style={[s.payoutAmount, { fontSize: 16 }]}>Saldo estimado</Text>
                    <Text style={[s.payoutAmount, { fontSize: 16 }]}>{fmt(Number(r.saldo_pendiente ?? 0))}</Text>
                  </View>
                  {r.bank_clabe ? (
                    <Text style={[s.payoutType, { marginTop: 6 }]}>
                      🏦 {r.bank_name ?? 'Banco'} · CLABE ···{String(r.bank_clabe).slice(-4)} · {r.account_holder ?? '—'}
                    </Text>
                  ) : (
                    <Text style={[s.payoutType, { marginTop: 6, color: COLORS.orange }]}>
                      ⚠️ Sin datos bancarios — pide al grupo que los complete en su Wallet
                    </Text>
                  )}
                  {r.payment_requested && (
                    <View style={[s.statusPill, { alignSelf: 'flex-start', marginTop: 8, backgroundColor: 'rgba(0,230,118,0.14)', borderColor: COLORS.green }]}>
                      <Text style={[s.statusPillTx, { color: COLORS.green }]}>📢 Pago solicitado por el grupo</Text>
                    </View>
                  )}
                  <View style={{ flexDirection: 'row', gap: 8, marginTop: 10 }}>
                    <Pressable
                      style={[s.reportBtn, { flex: 1, paddingVertical: 10 }]}
                      onPress={() => {
                        setAdvanceModal(r); setAdvanceAmount(''); setAdvanceNote(''); setAdvanceReceiptUri(null);
                        setAdvanceTransferRef(''); setAdvanceTransferredAt(new Date());
                      }}
                    >
                      <Text style={s.reportBtnTx}>💵 Registrar anticipo</Text>
                    </Pressable>
                    <Pressable
                      style={[s.reportBtn, { flex: 1, paddingVertical: 10, backgroundColor: COLORS.green }]}
                      onPress={() => {
                        setFinalModal(r); setFinalNote(''); setFinalReceiptUri(null);
                        setFinalTransferRef(''); setFinalTransferredAt(new Date());
                      }}
                    >
                      <Text style={[s.reportBtnTx, { color: COLORS.bg }]}>✅ Pagar saldo final</Text>
                    </Pressable>
                  </View>
                </View>
              ))}

              <Text style={[s.sectionTitle, { marginTop: 24 }]}>Pagos a grupos</Text>
              {renderQueueToolbar({
                label: pendUSD > 0 ? 'Por transferir (MXN · USD aparte)' : 'Por transferir a grupos',
                amount: pendMXN,
                count: pendPay.length,
                usdAmount: pendUSD,
              })}
              {visiblePay.length === 0 && (
                <View style={s.emptyCard}>
                  <Text style={s.emptyText}>
                    {qSearch.trim() || qCountry !== 'all' ? 'Sin resultados con estos filtros' : 'Sin retiros pendientes 🎉'}
                  </Text>
                </View>
              )}
              {visiblePay.map((p: any) => {
                const isPendingWork = ['pending', 'processing'].includes(p.status);
                const isUS = p.country_code === 'US';
                const isFail = p.status === 'rejected';
                const stColor = isFail ? '#EF5350' : isPendingWork ? COLORS.orange : COLORS.green;
                const stLabel = isFail ? 'Rechazado' : p.status === 'processing' ? 'Procesando' : isPendingWork ? 'Pendiente' : 'Transferido';
                return (
                  <View key={p.id} style={[s.refundCard, isPendingWork && { borderColor: 'rgba(255,179,0,0.45)' }]}>
                    <View style={s.refundHead}>
                      <View style={{ flex: 1 }}>
                        <Text style={s.payoutName} numberOfLines={1}>
                          {flagFor(p.country_code)} {p.group_name ?? p.owner_name ?? '—'}
                        </Text>
                        <Text style={s.payoutType}>
                          {placeLine(p)} · {methodLabel(p.expected_method)}
                        </Text>
                        <Text style={s.payoutType}>
                          Solicitado el {new Date(p.created_at).toLocaleDateString('es-MX', { day: '2-digit', month: 'short' })}
                          {p.owner_phone ? ` · 📞 ${p.owner_phone}` : ''}
                        </Text>
                      </View>
                      <View style={{ alignItems: 'flex-end', gap: 4 }}>
                        <Text style={[s.payoutAmount, isFail && s.payoutAmountFail]}>
                          {fmt(p.amount)} <Text style={s.currencyTag}>{p.currency ?? 'MXN'}</Text>
                        </Text>
                        <View style={[s.statusPill, { backgroundColor: `${stColor}22`, borderColor: stColor }]}>
                          <Text style={[s.statusPillTx, { color: stColor }]}>{stLabel}</Text>
                        </View>
                      </View>
                    </View>
                    <View style={s.refundBank}>
                      {isUS ? (
                        <Text style={[s.refundBankTx, { color: COLORS.blue }]}>
                          💳 Pago vía Stripe/ACH en USD — Pendiente de integración
                        </Text>
                      ) : p.bank_clabe ? (
                        <>
                          <Text style={s.refundBankTx} selectable>CLABE: {p.bank_clabe}{p.bank_name ? ` · ${p.bank_name}` : ''}</Text>
                          {!!p.account_holder && <Text style={s.refundBankTx}>Titular: {p.account_holder}</Text>}
                        </>
                      ) : (
                        <Text style={[s.refundBankTx, { color: COLORS.orange }]}>⚠️ Sin CLABE registrada</Text>
                      )}
                      {p.status === 'completed' && (
                        <Text style={s.refundBankTx}>Ref: {p.transfer_reference ?? '—'}</Text>
                      )}
                    </View>
                    {p.status === 'completed' && !!p.receipt_path && (
                      <Pressable style={s.receiptBtn} onPress={() => openReceipt(p.receipt_path)}>
                        <Text style={s.receiptBtnTx}>📎 Ver comprobante</Text>
                      </Pressable>
                    )}
                    {isPendingWork && (
                      isUS ? (
                        <View style={[s.refundActions, { opacity: 0.85 }]}>
                          <View style={[s.refundBtnGhost, { borderColor: 'rgba(66,133,244,0.5)' }]}>
                            <Text style={[s.refundBtnGhostTx, { color: COLORS.blue }]}>🇺🇸 Se pagará por Stripe/ACH — Próximamente</Text>
                          </View>
                        </View>
                      ) : (
                        <View style={s.refundActions}>
                          <Pressable
                            style={s.refundBtn}
                            onPress={() => { setPayoutModal(p); setRefundRef(''); setReceiptUri(null); }}
                          >
                            <Text style={s.refundBtnTx}>✓ Ya transferí</Text>
                          </Pressable>
                        </View>
                      )
                    )}
                  </View>
                );
              })}
            </>
            );
          })()}

          {/* ══ TAB: REEMBOLSOS MANUALES (SPEI/efectivo) ══ */}
          {activeTab === 'refunds' && (() => {
            const pend = refunds.filter(x => x.status !== 'sent');
            const overdueN = pend.filter(x => new Date(x.due_date) < new Date()).length;
            const visible = refunds.filter(mr => matchesQueue(
              mr.status === 'sent' ? 'done' : 'pending',
              mr.country_code,
              mr.client_name, mr.folio, mr.payment_method, mr.state, mr.city,
            ));
            return (
            <>
              <Text style={s.sectionTitle}>Reembolsos a clientes</Text>
              {renderQueueToolbar({
                label: 'Por reembolsar (SPEI/efectivo)',
                amount: pend.reduce((sum, x) => sum + Number(x.amount ?? 0), 0),
                count: pend.length,
                overdue: overdueN,
              })}
              {visible.length === 0 && (
                <View style={s.emptyCard}>
                  <Text style={s.emptyText}>
                    {qSearch.trim() ? 'Sin resultados para tu búsqueda' : 'Sin reembolsos manuales pendientes 🎉'}
                  </Text>
                </View>
              )}
              {visible.map(mr => {
                const overdue = mr.status !== 'sent' && new Date(mr.due_date) < new Date();
                const stColor = mr.status === 'sent' ? COLORS.green : mr.status === 'processing' ? COLORS.orange : '#EF5350';
                const stLabel = mr.status === 'sent' ? 'Reembolsado' : mr.status === 'processing' ? 'Procesando' : 'Pendiente';
                return (
                  <View key={mr.id} style={[s.refundCard, overdue && s.refundCardOverdue]}>
                    <View style={s.refundHead}>
                      <View style={{ flex: 1 }}>
                        <Text style={s.payoutName} numberOfLines={1}>{flagFor(mr.country_code)} {mr.client_name ?? '—'}</Text>
                        <Text style={s.payoutType}>
                          {placeLine(mr)}
                        </Text>
                        <Text style={s.payoutType}>
                          Folio {mr.folio ?? 's/f'} · {mr.payment_method === 'cash' ? '🏪 Efectivo' : '🏦 SPEI'}
                          {mr.client_phone ? ` · 📞 ${mr.client_phone}` : ''}
                        </Text>
                      </View>
                      <View style={{ alignItems: 'flex-end', gap: 4 }}>
                        <Text style={s.payoutAmount}>
                          {fmt(mr.amount)} <Text style={s.currencyTag}>{mr.currency ?? 'MXN'}</Text>
                        </Text>
                        <View style={[s.statusPill, { backgroundColor: `${stColor}22`, borderColor: stColor }]}>
                          <Text style={[s.statusPillTx, { color: stColor }]}>{stLabel}</Text>
                        </View>
                      </View>
                    </View>
                    <View style={s.refundBank}>
                      {mr.clabe ? (
                        <>
                          <Text style={s.refundBankTx} selectable>CLABE: {mr.clabe}</Text>
                          <Text style={s.refundBankTx}>{mr.bank_name ?? 'Banco s/d'} · {mr.account_holder ?? 'Titular s/d'}</Text>
                        </>
                      ) : (
                        <Text style={[s.refundBankTx, { color: COLORS.orange }]}>
                          ⚠️ Sin CLABE — contactar al cliente{mr.client_phone ? ` (${mr.client_phone})` : ''}
                        </Text>
                      )}
                      <Text style={[s.refundDue, overdue && { color: '#EF5350' }]}>
                        Fecha límite: {new Date(mr.due_date + 'T12:00:00').toLocaleDateString('es-MX', { day: '2-digit', month: 'short' })}
                        {overdue ? ' · ⚠️ VENCIDO' : ''}
                      </Text>
                      {!!mr.api_error && (
                        <Text style={s.refundApiErr} numberOfLines={2}>Fallback API: {mr.api_error}</Text>
                      )}
                      {mr.status === 'sent' && (
                        <Text style={s.refundBankTx}>Ref: {mr.transfer_reference ?? '—'}</Text>
                      )}
                    </View>
                    {mr.status === 'sent' && !!mr.receipt_path && (
                      <Pressable style={s.receiptBtn} onPress={() => openReceipt(mr.receipt_path!)}>
                        <Text style={s.receiptBtnTx}>📎 Ver comprobante</Text>
                      </Pressable>
                    )}
                    {mr.status !== 'sent' && (
                      <View style={s.refundActions}>
                        {mr.status === 'pending' && (
                          <Pressable style={s.refundBtnGhost} onPress={() => markProcessing(mr)}>
                            <Text style={s.refundBtnGhostTx}>Marcar procesando</Text>
                          </Pressable>
                        )}
                        <Pressable
                          style={s.refundBtn}
                          onPress={() => { setRefundModal(mr); setRefundRef(''); setReceiptUri(null); }}
                        >
                          <Text style={s.refundBtnTx}>✓ Ya transferí</Text>
                        </Pressable>
                      </View>
                    )}
                  </View>
                );
              })}
            </>
            );
          })()}

          {/* ══ TAB: PUBLICIDAD ══ */}
          {activeTab === 'ads' && (() => {
            const adRows    = adIncome.filter(t => t.type === 'ad_income');
            const bidRows   = adIncome.filter(t => t.type === 'bid_income');
            const recRows   = adIncome.filter(t => t.type === 'recommendation_income');
            const sumAds    = adRows.reduce((s, t) => s + Number(t.amount ?? 0), 0);
            const sumBids   = bidRows.reduce((s, t) => s + Number(t.amount ?? 0), 0);
            const sumRecs   = recRows.reduce((s, t) => s + Number(t.amount ?? 0), 0);
            const sumTotal  = sumAds + sumBids + sumRecs;
            const periodDays   = daysFrom(filter) ?? 90;
            const dailyAvg     = periodDays > 0 ? sumTotal / periodDays : 0;
            const activeAdCount = new Set(adIncome.map(t => t.reference_id).filter(Boolean)).size;
            const perAd        = activeAdCount > 0 ? sumTotal / activeAdCount : 0;

            const typeLabel = (type: string) =>
              type === 'ad_income'             ? '📢 Publicidad'
              : type === 'bid_income'          ? '🔥 Bidding'
              : type === 'recommendation_income' ? '⭐ Recomendado'
              : type;

            const typeColor = (type: string) =>
              type === 'ad_income'             ? COLORS.gold
              : type === 'bid_income'          ? '#A78BFA'
              : type === 'recommendation_income' ? '#FCD34D'
              : COLORS.muted2;

            return (
              <>
                {/* Resumen por tipo */}
                <View style={s.eventCard}>
                  <Text style={[s.sectionTitle, { marginBottom: 12 }]}>Resumen del período</Text>
                  <EventRow label="📢 Publicidad (banner, dest., perfil)" value={fmt(sumAds)}  color={COLORS.gold} />
                  <EventRow label="🔥 Bidding (posicionamiento)"           value={fmt(sumBids)} color="#A78BFA" />
                  <EventRow label="⭐ Recomendaciones"                     value={fmt(sumRecs)} color="#FCD34D" />
                  <View style={{ borderTopWidth: 1, borderTopColor: COLORS.border, marginTop: 8, paddingTop: 8 }}>
                    <EventRow label="Total ingresos publicitarios" value={fmt(sumTotal)} color={COLORS.green} bold />
                  </View>
                </View>

                {/* Métricas de ritmo */}
                {sumTotal > 0 && (
                  <View style={[s.eventCard, { flexDirection: 'row', gap: 10 }]}>
                    <View style={{ flex: 1, alignItems: 'center' }}>
                      <Text style={[s.overviewVal, { color: COLORS.green }]}>{fmt(dailyAvg)}</Text>
                      <Text style={s.overviewLabel}>Ingreso / día</Text>
                    </View>
                    <View style={{ width: 1, backgroundColor: COLORS.border }} />
                    <View style={{ flex: 1, alignItems: 'center' }}>
                      <Text style={[s.overviewVal, { color: '#FCD34D' }]}>
                        {activeAdCount > 0 ? fmt(perAd) : '—'}
                      </Text>
                      <Text style={s.overviewLabel}>Por anuncio</Text>
                    </View>
                    <View style={{ width: 1, backgroundColor: COLORS.border }} />
                    <View style={{ flex: 1, alignItems: 'center' }}>
                      <Text style={[s.overviewVal, { color: '#A78BFA' }]}>{activeAdCount}</Text>
                      <Text style={s.overviewLabel}>Anuncios únicos</Text>
                    </View>
                  </View>
                )}

                {/* Historial de transacciones */}
                <Text style={[s.sectionTitle, { marginTop: 4 }]}>Transacciones ({adIncome.length})</Text>
                {adIncome.length === 0 && (
                  <View style={s.emptyCard}>
                    <Text style={s.emptyText}>Sin ingresos publicitarios en este período</Text>
                  </View>
                )}
                {adIncome.map((t, i) => (
                  <View key={t.reference_id ?? i} style={s.payoutRow}>
                    <View style={[s.payoutIconWrap, { backgroundColor: typeColor(t.type) + '20' }]}>
                      <Text style={{ fontSize: 14 }}>
                        {t.type === 'ad_income' ? '📢' : t.type === 'bid_income' ? '🔥' : '⭐'}
                      </Text>
                    </View>
                    <View style={{ flex: 1 }}>
                      <Text style={s.payoutName} numberOfLines={1}>
                        {t.description ?? typeLabel(t.type)}
                      </Text>
                      <Text style={s.payoutType}>{typeLabel(t.type)}</Text>
                    </View>
                    <View style={{ alignItems: 'flex-end' }}>
                      <Text style={[s.payoutAmount, { color: typeColor(t.type) }]}>
                        {fmt(Number(t.amount ?? 0))}
                      </Text>
                      <Text style={s.payoutDate}>
                        {new Date(t.created_at).toLocaleDateString('es-MX', { day: '2-digit', month: 'short' })}
                      </Text>
                    </View>
                  </View>
                ))}
              </>
            );
          })()}

          <View style={{ height: 40 }} />
        </ScrollView>

        {/* ── Modal: capturar mi cuenta de cobro (sql/773) ── */}
        <Modal
          visible={bankModal}
          transparent animationType="slide"
          onRequestClose={() => setBankModal(false)}
        >
          <KeyboardAvoidingView
            style={s.refundModalOverlay}
            behavior={Platform.OS === 'ios' ? 'padding' : 'height'}
          >
            <View style={s.refundModalSheet}>
              <View style={s.refundModalHead}>
                <Text style={s.refundModalTitle}>Cuenta para recibir anticipos</Text>
                <Pressable onPress={() => setBankModal(false)} hitSlop={8}>
                  <X size={20} color={COLORS.muted2} />
                </Pressable>
              </View>
              <ScrollView keyboardShouldPersistTaps="handled" showsVerticalScrollIndicator={false}>
                <Text style={s.refundIntro}>
                  Estos datos los ve el cliente al pagar por transferencia.
                  Revísalos bien: si la CLABE está mal, el dinero se va a otra cuenta.
                </Text>

                <Text style={s.refundModalLabel}>Banco *</Text>
                <TextInput
                  style={s.refundModalInput}
                  value={bankName}
                  onChangeText={setBankName}
                  placeholder="Ej. BBVA"
                  placeholderTextColor={COLORS.muted}
                />

                <Text style={s.refundModalLabel}>CLABE (18 dígitos) *</Text>
                <TextInput
                  style={s.refundModalInput}
                  value={bankClabe}
                  onChangeText={setBankClabe}
                  keyboardType="number-pad"
                  maxLength={22}
                  placeholder="012180012345678901"
                  placeholderTextColor={COLORS.muted}
                />

                <Text style={s.refundModalLabel}>Titular de la cuenta *</Text>
                <TextInput
                  style={s.refundModalInput}
                  value={bankHolder}
                  onChangeText={setBankHolder}
                  placeholder="Nombre como aparece en el banco"
                  placeholderTextColor={COLORS.muted}
                />

                <Text style={s.refundModalLabel}>Indicación extra para el cliente (opcional)</Text>
                <TextInput
                  style={s.refundModalInput}
                  value={bankNotes}
                  onChangeText={setBankNotes}
                  placeholder="Ej. pon tu nombre en el concepto"
                  placeholderTextColor={COLORS.muted}
                />

                <Text style={s.refundModalLabel}>Anticipo mínimo (% del total)</Text>
                <TextInput
                  style={s.refundModalInput}
                  value={bankPct}
                  onChangeText={setBankPct}
                  keyboardType="number-pad"
                  maxLength={3}
                  placeholder="50"
                  placeholderTextColor={COLORS.muted}
                />

                <Pressable
                  style={[s.refundBtn, { marginTop: 14 }, bankSaving && { opacity: 0.5 }]}
                  onPress={handleSaveBank}
                  disabled={bankSaving}
                >
                  <Text style={s.refundBtnTx}>{bankSaving ? 'Guardando…' : 'Guardar cuenta'}</Text>
                </Pressable>
                <View style={{ height: 20 }} />
              </ScrollView>
            </View>
          </KeyboardAvoidingView>
        </Modal>

        {/* ── Modal: revisar comprobante de anticipo (sql/773) ── */}
        <Modal
          visible={!!proofModal}
          transparent animationType="slide"
          onRequestClose={() => setProofModal(null)}
        >
          <KeyboardAvoidingView
            style={s.refundModalOverlay}
            behavior={Platform.OS === 'ios' ? 'padding' : 'height'}
          >
            <View style={s.refundModalSheet}>
              <View style={s.refundModalHead}>
                <Text style={s.refundModalTitle}>Revisar anticipo</Text>
                <Pressable onPress={() => setProofModal(null)} hitSlop={8}>
                  <X size={20} color={COLORS.muted2} />
                </Pressable>
              </View>
              <ScrollView keyboardShouldPersistTaps="handled" showsVerticalScrollIndicator={false}>
                {proofModal && summary && (
                  <>
                    <Text style={s.queueName}>{proofModal.client_name || 'Cliente'} · {proofModal.group_name || 'Proveedor'}</Text>
                    <Text style={s.queueMeta}>Evento · {depositDate(proofModal.event_date)}</Text>
                    <View style={s.reviewBox}>
                      {summary.event.map(([label, value], index) => (
                        <View key={label} style={s.reviewLine}>
                          <Text style={s.queueMeta}>{label}</Text>
                          <Text style={index === 2 ? s.queueRef : s.reviewValue}>{value}</Text>
                        </View>
                      ))}
                      {!!summary.warning && <Text style={s.queueWarning}>{summary.warning}</Text>}
                      {summary.split.length > 0 && (
                        <>
                          <Text style={s.reviewDivider}>Del anticipo, si lo apruebas</Text>
                          {summary.split.map(([label, value]) => (
                            <View key={label} style={s.reviewLine}>
                              <Text style={s.queueMeta}>{label}</Text>
                              <Text style={s.reviewValue}>{value}</Text>
                            </View>
                          ))}
                          <Text style={s.queueMeta}>{summary.next}</Text>
                        </>
                      )}
                    </View>
                    <Pressable style={s.reportBtn} onPress={() => openDepositProof(proofModal.receipt_path)}>
                      <Text style={s.reportBtnTx}>Ver comprobante</Text>
                    </Pressable>
                    {!!proofModal.folio && <Text selectable style={s.queueRef}>Concepto · {proofModal.folio}</Text>}
                    {!!proofModal.transfer_reference && <Text selectable style={s.queueMeta}>Rastreo · {proofModal.transfer_reference}</Text>}
                    {proofWarnings(proofModal).map(msg => <Text key={msg} style={s.queueWarning}>{msg}</Text>)}
                    <Pressable accessibilityRole="button" accessibilityState={{ expanded: reviewDetails }}
                      onPress={() => setReviewDetails(value => !value)}>
                      <Text style={s.queueNav}>{reviewDetails ? 'Ocultar detalles −' : 'Ver más detalles +'}</Text>
                    </Pressable>
                    {reviewDetails && (
                      <View style={{ gap: 5, marginBottom: 12 }}>
                        {!!proofModal.transferred_at && <Text style={s.queueMeta}>Transferencia declarada · {depositDate(proofModal.transferred_at)}</Text>}
                        {proofModal.transfer_discount === 100 && proofModal.original_total != null &&
                          <Text style={s.queueMeta}>Original {fmt(Number(proofModal.original_total))} MXN · Daricefy cubre $100 MXN si se aprueba.</Text>}
                        <Text style={s.queueMeta}>Mínimo {proofModal.transfer_discount ? 'con descuento' : '(' + depositMinPct + '%)'} · {fmt(Number(proofModal.minimo_requerido))}</Text>
                        <Text style={s.queueMeta}>Total del proveedor · {proofModal.ganancia_proveedor == null ? '—' : fmt(Number(proofModal.ganancia_proveedor))}</Text>
                        {!!proofModal.client_note && proofModal.client_note !== 'daricefy:transfer100' &&
                          <Text style={s.queueMeta}>Nota del cliente · {proofModal.client_note}</Text>}
                      </View>
                    )}
                    <Text style={s.queueMeta}>El cliente reportó {fmt(Number(proofModal.declared_amount))} {proofModal.currency}. Comprueba el depósito en tu banco antes de aprobar.</Text>
                  </>
                )}
                <Text style={s.refundModalLabel}>¿Cuánto recibiste en el banco? *</Text>
                <TextInput
                  style={s.refundModalInput}
                  value={proofAmount}
                  onChangeText={setProofAmount}
                  keyboardType="decimal-pad"
                  placeholder="Ej. 5000"
                  placeholderTextColor={COLORS.muted}
                />

                <Text style={s.refundModalLabel}>Nota (obligatoria si rechazas)</Text>
                <TextInput
                  style={s.refundModalInput}
                  value={proofNote}
                  onChangeText={setProofNote}
                  placeholder="Ej. No encuentro el depósito con esa referencia"
                  placeholderTextColor={COLORS.muted}
                />

                <Pressable
                  style={[s.refundBtn, { marginTop: 14 }, proofSaving && { opacity: 0.5 }]}
                  onPress={() => handleReviewProof('approve')}
                  disabled={proofSaving}
                >
                  <Text style={s.refundBtnTx}>
                    {proofSaving ? 'Guardando…' : '✅ Aprobar y confirmar el evento'}
                  </Text>
                </Pressable>

                <Pressable
                  style={[s.reportBtn, { marginTop: 10 }, proofSaving && { opacity: 0.5 }]}
                  onPress={() => handleReviewProof('reject')}
                  disabled={proofSaving}
                >
                  <Text style={[s.reportBtnTx, { color: COLORS.orange }]}>Rechazar</Text>
                </Pressable>
                <View style={{ height: 20 }} />
              </ScrollView>
            </View>
          </KeyboardAvoidingView>
        </Modal>

        {/* ── Modal: registrar cobro en efectivo del resto (sql/775) ── */}
        <Modal
          visible={!!cashModal}
          transparent animationType="slide"
          onRequestClose={() => setCashModal(null)}
        >
          <KeyboardAvoidingView
            style={s.refundModalOverlay}
            behavior={Platform.OS === 'ios' ? 'padding' : 'height'}
          >
            <View style={s.refundModalSheet}>
              <View style={s.refundModalHead}>
                <Text style={s.refundModalTitle}>Registrar efectivo cobrado</Text>
                <Pressable onPress={() => setCashModal(null)} hitSlop={8}>
                  <X size={20} color={COLORS.muted2} />
                </Pressable>
              </View>
              <ScrollView keyboardShouldPersistTaps="handled" showsVerticalScrollIndicator={false}>
                {cashModal && (
                  <Text style={s.refundIntro}>
                    {cashModal.group_name ?? 'Proveedor'} · {cashModal.client_name ?? 'Cliente'}
                    {'\n'}Efectivo cobrado al cliente: {fmt(Number(cashModal.restante ?? 0))} {cashModal.currency}
                    {'\n'}Ese importe es completo del proveedor.
                  </Text>
                )}

                <Text style={s.refundModalLabel}>Nota (opcional)</Text>
                <TextInput
                  style={s.refundModalInput}
                  value={cashNote}
                  onChangeText={setCashNote}
                  placeholder="Ej. cobrado al terminar, frente al salón"
                  placeholderTextColor={COLORS.muted}
                />

                <Text style={[s.refundModalLabel, { marginTop: 14 }]}>¿Quién cobró el efectivo?</Text>

                <Pressable
                  style={[s.refundBtn, { marginTop: 8 }, cashSaving && { opacity: 0.5 }]}
                  onPress={() => handleRegisterCash('admin')}
                  disabled={cashSaving}
                >
                  <Text style={s.refundBtnTx}>
                    {cashSaving ? 'Guardando…' : '💵 Lo cobré yo (se lo debo al proveedor)'}
                  </Text>
                </Pressable>

                <Pressable
                  style={[s.reportBtn, { marginTop: 10 }, cashSaving && { opacity: 0.5 }]}
                  onPress={() => handleRegisterCash('group')}
                  disabled={cashSaving}
                >
                  <Text style={s.reportBtnTx}>
                    Lo cobró el proveedor (no me debe nada)
                  </Text>
                </Pressable>
                <View style={{ height: 20 }} />
              </ScrollView>
            </View>
          </KeyboardAvoidingView>
        </Modal>

        {/* ── Modal: completar transferencia (reembolso o retiro) ── */}
        <Modal
          visible={!!refundModal || !!payoutModal}
          transparent animationType="slide"
          onRequestClose={() => { setRefundModal(null); setPayoutModal(null); }}
        >
          <KeyboardAvoidingView
            style={s.refundModalOverlay}
            behavior={Platform.OS === 'ios' ? 'padding' : 'height'}
          >
            <View style={s.refundModalSheet}>
              <View style={s.refundModalHead}>
                <Text style={s.refundModalTitle}>
                  {payoutModal ? 'Confirmar retiro transferido' : 'Confirmar transferencia'}
                </Text>
                <Pressable onPress={() => { setRefundModal(null); setPayoutModal(null); }} hitSlop={8}>
                  <X size={20} color={COLORS.muted2} />
                </Pressable>
              </View>
              <ScrollView keyboardShouldPersistTaps="handled" showsVerticalScrollIndicator={false}>
              {refundModal && (
                <Text style={s.refundIntro}>
                  {refundModal.client_name} · {fmt(refundModal.amount)}
                  {refundModal.clabe ? ` · CLABE ···${String(refundModal.clabe).slice(-4)}` : ''}
                </Text>
              )}
              {payoutModal && (
                <Text style={s.refundIntro}>
                  {flagFor(payoutModal.country_code)} {payoutModal.group_name ?? payoutModal.owner_name ?? 'Grupo'} · {fmt(payoutModal.amount)} {payoutModal.currency ?? 'MXN'}
                  {payoutModal.bank_clabe ? ` · CLABE ···${String(payoutModal.bank_clabe).slice(-4)}` : ''}
                </Text>
              )}
              <Text style={s.refundModalLabel}>Referencia / clave de rastreo *</Text>
              <TextInput
                style={s.refundModalInput}
                value={refundRef}
                onChangeText={setRefundRef}
                placeholder="Ej. clave de rastreo SPEI"
                placeholderTextColor={COLORS.muted}
              />
              <Text style={s.refundModalLabel}>Comprobante (foto/captura)</Text>
              <Pressable style={s.refundReceiptPick} onPress={pickReceipt}>
                {receiptUri
                  ? <Image source={{ uri: receiptUri }} style={s.refundReceiptImg} resizeMode="cover" />
                  : <Text style={s.refundReceiptTx}>📎 Subir comprobante</Text>}
              </Pressable>
              <Pressable
                style={[s.refundBtn, { marginTop: 14 }, refundSaving && { opacity: 0.5 }]}
                onPress={payoutModal ? completePayout : completeRefund}
                disabled={refundSaving}
              >
                {refundSaving
                  ? (
                    <View style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}>
                      <ActivityIndicator size="small" color="#000" />
                      <Text style={s.refundBtnTx}>{receiptUri ? 'Subiendo comprobante…' : 'Enviando…'}</Text>
                    </View>
                  )
                  : <Text style={s.refundBtnTx}>Marcar como enviado y notificar</Text>}
              </Pressable>
              </ScrollView>
            </View>
          </KeyboardAvoidingView>
        </Modal>

        {/* ── Modal: registrar anticipo (Fase P1C) — solo kind='advance' ── */}
        <Modal
          visible={!!advanceModal}
          transparent animationType="slide"
          onRequestClose={() => setAdvanceModal(null)}
        >
          <KeyboardAvoidingView
            style={s.refundModalOverlay}
            behavior={Platform.OS === 'ios' ? 'padding' : 'height'}
          >
            <View style={s.refundModalSheet}>
              <View style={s.refundModalHead}>
                <Text style={s.refundModalTitle}>Registrar anticipo</Text>
                <Pressable onPress={() => setAdvanceModal(null)} hitSlop={8}>
                  <X size={20} color={COLORS.muted2} />
                </Pressable>
              </View>
              <ScrollView keyboardShouldPersistTaps="handled" showsVerticalScrollIndicator={false}>
                {advanceModal && (
                  <Text style={s.refundIntro}>
                    {advanceModal.group_name ?? 'Grupo'} · Saldo pendiente: {fmt(Number(advanceModal.saldo_pendiente ?? 0))}
                  </Text>
                )}
                <Text style={s.refundModalLabel}>Monto del anticipo *</Text>
                <TextInput
                  style={s.refundModalInput}
                  value={advanceAmount}
                  onChangeText={setAdvanceAmount}
                  placeholder="0.00"
                  keyboardType="decimal-pad"
                  placeholderTextColor={COLORS.muted}
                />
                <Text style={s.refundModalLabel}>Nota (opcional)</Text>
                <TextInput
                  style={s.refundModalInput}
                  value={advanceNote}
                  onChangeText={setAdvanceNote}
                  placeholder="Ej. anticipo solicitado por el grupo"
                  placeholderTextColor={COLORS.muted}
                />
                <Text style={s.refundModalLabel}>Referencia de transferencia (opcional)</Text>
                <TextInput
                  style={s.refundModalInput}
                  value={advanceTransferRef}
                  onChangeText={setAdvanceTransferRef}
                  placeholder="Ej. clave de rastreo SPEI"
                  placeholderTextColor={COLORS.muted}
                />
                <TransferDateTimeField
                  label="Fecha y hora de la transferencia *"
                  value={advanceTransferredAt}
                  onChange={setAdvanceTransferredAt}
                />
                <Text style={s.refundModalLabel}>Comprobante (foto/captura) *</Text>
                <Pressable style={s.refundReceiptPick} onPress={pickAdvanceReceipt}>
                  {advanceReceiptUri
                    ? <Image source={{ uri: advanceReceiptUri }} style={s.refundReceiptImg} resizeMode="cover" />
                    : <Text style={s.refundReceiptTx}>📎 Subir comprobante</Text>}
                </Pressable>
                <Pressable
                  style={[s.refundBtn, { marginTop: 14 }, advanceSaving && { opacity: 0.5 }]}
                  onPress={handleRegisterAdvance}
                  disabled={advanceSaving}
                >
                  {advanceSaving
                    ? (
                      <View style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}>
                        <ActivityIndicator size="small" color="#000" />
                        <Text style={s.refundBtnTx}>Registrando…</Text>
                      </View>
                    )
                    : <Text style={s.refundBtnTx}>Registrar anticipo</Text>}
                </Pressable>
              </ScrollView>
            </View>
          </KeyboardAvoidingView>
        </Modal>

        {/* ── Modal: liquidación final (Fase P1E) — solo kind='final_settlement' ── */}
        <Modal
          visible={!!finalModal}
          transparent animationType="slide"
          onRequestClose={() => setFinalModal(null)}
        >
          <KeyboardAvoidingView
            style={s.refundModalOverlay}
            behavior={Platform.OS === 'ios' ? 'padding' : 'height'}
          >
            <View style={s.refundModalSheet}>
              <View style={s.refundModalHead}>
                <Text style={s.refundModalTitle}>Pagar saldo final</Text>
                <Pressable onPress={() => setFinalModal(null)} hitSlop={8}>
                  <X size={20} color={COLORS.muted2} />
                </Pressable>
              </View>
              <ScrollView keyboardShouldPersistTaps="handled" showsVerticalScrollIndicator={false}>
                {finalModal && (
                  <Text style={s.refundIntro}>
                    {finalModal.group_name ?? 'Grupo'} · Liquida el evento por completo
                  </Text>
                )}
                <Text style={s.refundModalLabel}>Monto a pagar (saldo exacto, no editable)</Text>
                <View style={[s.refundModalInput, { justifyContent: 'center' }]}>
                  <Text style={{ fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.green }}>
                    {fmt(Number(finalModal?.saldo_pendiente ?? 0))}
                  </Text>
                </View>
                <Text style={s.refundModalLabel}>Referencia de transferencia *</Text>
                <TextInput
                  style={s.refundModalInput}
                  value={finalTransferRef}
                  onChangeText={setFinalTransferRef}
                  placeholder="Ej. clave de rastreo SPEI"
                  placeholderTextColor={COLORS.muted}
                />
                <TransferDateTimeField
                  label="Fecha y hora de la transferencia *"
                  value={finalTransferredAt}
                  onChange={setFinalTransferredAt}
                />
                <Text style={s.refundModalLabel}>Nota (opcional)</Text>
                <TextInput
                  style={s.refundModalInput}
                  value={finalNote}
                  onChangeText={setFinalNote}
                  placeholder="Ej. liquidación tras el evento"
                  placeholderTextColor={COLORS.muted}
                />
                <Text style={s.refundModalLabel}>Comprobante (foto/captura) *</Text>
                <Pressable style={s.refundReceiptPick} onPress={pickFinalReceipt}>
                  {finalReceiptUri
                    ? <Image source={{ uri: finalReceiptUri }} style={s.refundReceiptImg} resizeMode="cover" />
                    : <Text style={s.refundReceiptTx}>📎 Subir comprobante</Text>}
                </Pressable>
                <Pressable
                  style={[s.refundBtn, { marginTop: 14 }, finalSaving && { opacity: 0.5 }]}
                  onPress={handleRegisterFinalSettlement}
                  disabled={finalSaving}
                >
                  {finalSaving
                    ? (
                      <View style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}>
                        <ActivityIndicator size="small" color="#000" />
                        <Text style={s.refundBtnTx}>Registrando…</Text>
                      </View>
                    )
                    : <Text style={s.refundBtnTx}>Confirmar liquidación final</Text>}
                </Pressable>
              </ScrollView>
            </View>
          </KeyboardAvoidingView>
        </Modal>

        {/* ── Modal: pago de propinas/regalos acumulados (sql/584) ── */}
        <Modal
          visible={!!giftPayoutModal}
          transparent animationType="slide"
          onRequestClose={() => setGiftPayoutModal(null)}
        >
          <KeyboardAvoidingView
            style={s.refundModalOverlay}
            behavior={Platform.OS === 'ios' ? 'padding' : 'height'}
          >
            <View style={s.refundModalSheet}>
              <View style={s.refundModalHead}>
                <Text style={s.refundModalTitle}>Pagar propinas acumuladas</Text>
                <Pressable onPress={() => setGiftPayoutModal(null)} hitSlop={8}>
                  <X size={20} color={COLORS.muted2} />
                </Pressable>
              </View>
              <ScrollView keyboardShouldPersistTaps="handled" showsVerticalScrollIndicator={false}>
                {giftPayoutModal && (
                  <Text style={s.refundIntro}>
                    {giftPayoutModal.group_name ?? 'Grupo'} · Paga el saldo de propinas por completo
                  </Text>
                )}
                <Text style={s.refundModalLabel}>Monto a pagar (saldo exacto, no editable)</Text>
                <View style={[s.refundModalInput, { justifyContent: 'center' }]}>
                  <Text style={{ fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.green }}>
                    {giftPayoutModal?.currency === 'USD' ? 'US$' : '$'}
                    {Number(giftPayoutModal?.amount ?? 0).toLocaleString('es-MX', { minimumFractionDigits: 2 })} {giftPayoutModal?.currency}
                  </Text>
                </View>
                <Text style={s.refundModalLabel}>Referencia de transferencia *</Text>
                <TextInput
                  style={s.refundModalInput}
                  value={giftPayoutTransferRef}
                  onChangeText={setGiftPayoutTransferRef}
                  placeholder="Ej. clave de rastreo SPEI"
                  placeholderTextColor={COLORS.muted}
                />
                <TransferDateTimeField
                  label="Fecha y hora de la transferencia *"
                  value={giftPayoutTransferredAt}
                  onChange={setGiftPayoutTransferredAt}
                />
                <Text style={s.refundModalLabel}>Comprobante (foto/captura) *</Text>
                <Pressable style={s.refundReceiptPick} onPress={pickGiftPayoutReceipt}>
                  {giftPayoutReceiptUri
                    ? <Image source={{ uri: giftPayoutReceiptUri }} style={s.refundReceiptImg} resizeMode="cover" />
                    : <Text style={s.refundReceiptTx}>📎 Subir comprobante</Text>}
                </Pressable>
                <Pressable
                  style={[s.refundBtn, { marginTop: 14 }, giftPayoutSaving && { opacity: 0.5 }]}
                  onPress={handleRegisterGiftPayout}
                  disabled={giftPayoutSaving}
                >
                  {giftPayoutSaving
                    ? (
                      <View style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}>
                        <ActivityIndicator size="small" color="#000" />
                        <Text style={s.refundBtnTx}>Registrando…</Text>
                      </View>
                    )
                    : <Text style={s.refundBtnTx}>Confirmar pago de propinas</Text>}
                </Pressable>
              </ScrollView>
            </View>
          </KeyboardAvoidingView>
        </Modal>
      </SafeAreaView>
    </View>
  );
}

// ─── Sub-components ───────────────────────────────────────────────────────────

function KpiCard({
  icon, label, value, sub, accent,
}: {
  icon: React.ReactNode; label: string; value: string; sub: string; accent: string;
}) {
  return (
    <View style={[kpi.card, { borderColor: accent + '30' }]}>
      <View style={[kpi.iconWrap, { backgroundColor: accent + '15' }]}>{icon}</View>
      <Text style={kpi.label}>{label}</Text>
      <Text style={[kpi.value, { color: accent }]}>{value}</Text>
      <Text style={kpi.sub}>{sub}</Text>
    </View>
  );
}

function LegendDot({ color, label }: { color: string; label: string }) {
  return (
    <View style={s.legendItem}>
      <View style={[s.legendDot, { backgroundColor: color }]} />
      <Text style={s.legendText}>{label}</Text>
    </View>
  );
}

function EventRow({
  label, value, color, bold,
}: {
  label: string; value: string; color: string; bold?: boolean;
}) {
  return (
    <View style={s.eventRow}>
      <Text style={[s.eventRowLabel, bold && { color: COLORS.text, fontFamily: FONTS.bodySemiBold }]}>
        {label}
      </Text>
      <Text style={[s.eventRowValue, { color }, bold && { fontFamily: FONTS.bodySemiBold }]}>
        {value}
      </Text>
    </View>
  );
}

// Selector de fecha/hora real de la transferencia (Fase P1E) — reutiliza el
// mismo patrón ya existente en el proyecto: Calendar (react-native-calendars)
// para la fecha + TimePickerModal para la hora. No es una librería nueva.
function TransferDateTimeField({
  label, value, onChange,
}: {
  label: string; value: Date; onChange: (d: Date) => void;
}) {
  const [dateOpen, setDateOpen] = useState(false);
  const [timeOpen, setTimeOpen] = useState(false);
  const dateStr = value.toISOString().slice(0, 10);
  const timeStr = `${String(value.getHours()).padStart(2, '0')}:${String(value.getMinutes()).padStart(2, '0')}`;

  return (
    <View>
      <Text style={s.refundModalLabel}>{label}</Text>
      <View style={{ flexDirection: 'row', gap: 8 }}>
        <Pressable style={[s.refundModalInput, { flex: 1.3, justifyContent: 'center' }]} onPress={() => setDateOpen(true)}>
          <Text style={{ fontFamily: FONTS.body, fontSize: 14, color: COLORS.text }}>
            {value.toLocaleDateString('es-MX', { day: '2-digit', month: 'short', year: 'numeric' })}
          </Text>
        </Pressable>
        <Pressable style={[s.refundModalInput, { flex: 1, justifyContent: 'center' }]} onPress={() => setTimeOpen(true)}>
          <Text style={{ fontFamily: FONTS.body, fontSize: 14, color: COLORS.text }}>{timeStr}</Text>
        </Pressable>
      </View>

      <Modal visible={dateOpen} transparent animationType="fade" onRequestClose={() => setDateOpen(false)}>
        <View style={{ flex: 1, backgroundColor: 'rgba(0,0,0,0.6)', justifyContent: 'center', padding: 20 }}>
          <View style={{ backgroundColor: COLORS.card, borderRadius: RADIUS.lg, borderWidth: 1, borderColor: COLORS.border, padding: 12 }}>
            <Calendar
              current={dateStr}
              maxDate={new Date().toISOString().slice(0, 10)}
              onDayPress={(day: { dateString: string }) => {
                const [y, m, dd] = day.dateString.split('-').map(Number);
                const d = new Date(value);
                d.setFullYear(y, m - 1, dd);
                onChange(d);
                setDateOpen(false);
              }}
              markedDates={{ [dateStr]: { selected: true, selectedColor: COLORS.green } }}
              theme={{
                calendarBackground: COLORS.card,
                textSectionTitleColor: COLORS.muted,
                selectedDayBackgroundColor: COLORS.green,
                selectedDayTextColor: '#fff',
                todayTextColor: COLORS.green,
                dayTextColor: COLORS.text,
                textDisabledColor: COLORS.muted,
                monthTextColor: COLORS.text,
                textMonthFontFamily: FONTS.bodySemiBold,
                textDayFontFamily: FONTS.body,
                textDayHeaderFontFamily: FONTS.bodyMedium,
              }}
            />
            <Pressable style={{ alignSelf: 'flex-end', padding: 10 }} onPress={() => setDateOpen(false)}>
              <Text style={{ color: COLORS.green, fontFamily: FONTS.bodySemiBold }}>Cerrar</Text>
            </Pressable>
          </View>
        </View>
      </Modal>

      <TimePickerModal
        visible={timeOpen}
        value={timeStr}
        title="Hora de la transferencia"
        onConfirm={(t) => {
          const [h, m] = t.split(':').map(Number);
          const d = new Date(value);
          d.setHours(h, m, 0, 0);
          onChange(d);
          setTimeOpen(false);
        }}
        onClose={() => setTimeOpen(false)}
      />
    </View>
  );
}

// ─── Styles ───────────────────────────────────────────────────────────────────

const s = StyleSheet.create({
  reviewBox: { padding: 12, backgroundColor: COLORS.card2, borderRadius: 14, gap: 8, marginVertical: 12 },
  reviewLine: { flexDirection: 'row', flexWrap: 'wrap', gap: 4, justifyContent: 'space-between' },
  reviewValue: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text, fontVariant: ['tabular-nums'] },
  reviewDivider: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text, paddingTop: 10, borderTopWidth: 1, borderTopColor: '#363936' },
  queueTabs: { flexDirection: 'row', gap: 6, marginBottom: 10 },
  queueTab: { flex: 1, justifyContent: 'center', minHeight: 44, padding: 6, borderRadius: 12, backgroundColor: COLORS.card2 },
  queueActive: { backgroundColor: COLORS.greenMuted },
  queueLabel: { fontFamily: FONTS.bodySemiBold, color: COLORS.text, textAlign: 'center', fontSize: 13 },
  depositSearch: { flexDirection: 'row', alignItems: 'center', gap: 6, backgroundColor: COLORS.card2, borderRadius: 12, paddingHorizontal: 12, marginVertical: 10 },
  queueInput: { flex: 1, minWidth: 0, minHeight: 44, fontFamily: FONTS.body, fontSize: 13, color: COLORS.text },
  queueRow: { flexDirection: 'row', alignItems: 'center', gap: 8, marginBottom: 8, padding: 12, borderRadius: 14, backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border },
  queueName: { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.text },
  queueMeta: { fontFamily: FONTS.body, fontSize: 13, lineHeight: 18, color: '#B4BDBA' },
  queueRef: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.green },
  queueWarning: { fontFamily: FONTS.bodyMedium, fontSize: 12, color: COLORS.orange },
  queueReview: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.green, padding: 10, backgroundColor: COLORS.greenMuted, borderRadius: 10 },
  queuePager: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', marginBottom: 12 },
  queueNav: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.green, paddingVertical: 14 },

  container:  { flex: 1, backgroundColor: COLORS.bg },
  loadingCtr: { flex: 1, backgroundColor: COLORS.bg, alignItems: 'center', justifyContent: 'center' },
  header: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    paddingHorizontal: SPACING.xl, paddingVertical: 14,
    borderBottomWidth: 1, borderBottomColor: COLORS.border,
  },
  backBtn: {
    width: 40, height: 40, borderRadius: 12,
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
  },
  headerTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.text },
  scroll:      { padding: SPACING.xl, gap: 14 },

  // Filter chips
  filterRow:            { flexDirection: 'row', gap: 8, flexWrap: 'wrap' },
  filterChip:           { paddingHorizontal: 14, paddingVertical: 7, borderRadius: RADIUS.full, backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border },
  filterChipActive:     { backgroundColor: COLORS.green, borderColor: COLORS.green },
  filterChipText:       { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted },
  filterChipTextActive: { color: COLORS.bg },

  // Tabs
  tabRow:       { backgroundColor: COLORS.card, borderRadius: RADIUS.lg, borderWidth: 1, borderColor: COLORS.border, padding: 4 },
  tabRowContent:{ flexDirection: 'row', gap: 2 },
  tab:          { paddingVertical: 9, paddingHorizontal: 14, alignItems: 'center', borderRadius: RADIUS.md, flexDirection: 'row', gap: 6 },
  tabActive:    { backgroundColor: COLORS.green },
  tabText:      { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted },
  tabTextActive:{ color: COLORS.bg, fontFamily: FONTS.bodySemiBold },
  tabBadge:     { backgroundColor: '#EF5350', borderRadius: RADIUS.full, minWidth: 18, height: 18, alignItems: 'center', justifyContent: 'center', paddingHorizontal: 4 },
  tabBadgeTx:   { fontFamily: FONTS.bodySemiBold, fontSize: 10, color: '#fff' },

  // KPI grid
  kpiRow: { flexDirection: 'row', gap: 12 },
  reportBtn: {
    paddingVertical: 13, alignItems: 'center',
    backgroundColor: 'rgba(0,230,118,0.08)', borderRadius: RADIUS.full,
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.4)',
  },
  reportBtnTx: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.green },

  // Distribution bar
  barCard:  { backgroundColor: COLORS.card, borderRadius: RADIUS.lg, borderWidth: 1, borderColor: COLORS.border, padding: SPACING.lg },
  barTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.muted2, marginBottom: 12, textTransform: 'uppercase', letterSpacing: 0.6 },
  barTrack: { flexDirection: 'row', height: 10, borderRadius: 5, overflow: 'hidden', marginBottom: 10 },
  barFill:  { height: '100%' },
  barLegend: { flexDirection: 'row', flexWrap: 'wrap', gap: 10 },
  legendItem: { flexDirection: 'row', alignItems: 'center', gap: 6 },
  legendDot:  { width: 8, height: 8, borderRadius: 4 },
  legendText: { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2 },

  // Equation card
  equationCard: { backgroundColor: COLORS.card, borderRadius: RADIUS.lg, borderWidth: 1, borderColor: COLORS.border, padding: SPACING.lg },
  equationTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.muted2, textTransform: 'uppercase', letterSpacing: 0.6, marginBottom: 12 },
  equationRow: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', paddingVertical: 7, borderBottomWidth: 1, borderBottomColor: COLORS.border, gap: 8 },
  equationTotal: { borderBottomWidth: 0, paddingTop: 12, marginTop: 4 },
  eqLabel: { flex: 1, fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2 },
  eqValue: { flexShrink: 1, fontFamily: FONTS.bodyMedium, fontSize: 14, textAlign: 'right' },
  eqTotalLabel: { flex: 1, fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.text },
  eqTotalValue: { flexShrink: 1, fontFamily: FONTS.title, fontSize: 20, color: COLORS.green, textAlign: 'right' },

  // Section
  sectionTitle: { fontFamily: FONTS.title, fontSize: 16, color: COLORS.text },
  p1bHint: {
    fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted,
    marginTop: 4, marginBottom: 10, lineHeight: 17,
  },
  overviewVal:   { fontFamily: FONTS.title, fontSize: 15, color: COLORS.text, textAlign: 'center' },
  overviewLabel: { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted, textAlign: 'center', marginTop: 2 },

  // Empty
  emptyCard:    { backgroundColor: COLORS.card, borderRadius: RADIUS.lg, borderWidth: 1, borderColor: COLORS.border, padding: SPACING.xl, alignItems: 'center', gap: 8 },
  emptyText:    { fontFamily: FONTS.bodyMedium, fontSize: 14, color: COLORS.muted },
  emptySubText: { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted, textAlign: 'center', lineHeight: 18 },

  // Event card
  eventCard: { backgroundColor: COLORS.card, borderRadius: RADIUS.lg, borderWidth: 1, borderColor: COLORS.border, padding: SPACING.lg },
  eventCardHeader: { flexDirection: 'row', alignItems: 'flex-start', justifyContent: 'space-between', marginBottom: 12 },
  eventGroup: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text },
  eventDate:  { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted, marginTop: 2 },
  eventTotal: { fontFamily: FONTS.title, fontSize: 18, color: COLORS.green },
  eventDivider: { height: 1, backgroundColor: COLORS.border, marginBottom: 10 },
  eventRow: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', paddingVertical: 5 },
  eventRowLabel: { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2 },
  eventRowValue: { fontFamily: FONTS.bodyMedium, fontSize: 13 },

  // Payout row
  payoutRow: { flexDirection: 'row', alignItems: 'center', gap: 12, backgroundColor: COLORS.card, borderRadius: RADIUS.lg, borderWidth: 1, borderColor: COLORS.border, padding: SPACING.md },
  payoutIconWrap: { width: 34, height: 34, borderRadius: RADIUS.md, alignItems: 'center', justifyContent: 'center' },
  payoutIconOk:      { backgroundColor: COLORS.greenMuted },
  payoutIconFail:    { backgroundColor: 'rgba(239,83,80,0.1)' },
  payoutIconPending: { backgroundColor: 'rgba(255,152,0,0.1)' },
  payoutName:   { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.text },
  payoutType:   { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted, marginTop: 2 },
  payoutAmount: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.green },
  payoutAmountFail: { color: '#EF5350' },
  payoutDate:   { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted, marginTop: 2 },

  // ── Colas (Reembolsos/Transfers): KPI + toolbar ──
  kpiPendingCard: {
    flexDirection: 'row', alignItems: 'center', gap: 10,
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: 'rgba(255,179,0,0.35)',
    padding: 14, marginTop: 10, marginBottom: 10,
  },
  kpiPendingLabel:  { fontFamily: FONTS.bodyMedium, fontSize: 12, color: COLORS.muted2, marginBottom: 3 },
  kpiPendingAmount: { fontFamily: FONTS.title, fontSize: 22, color: COLORS.text, fontVariant: ['tabular-nums'] },
  queueToolbar: { gap: 8, marginBottom: 12 },
  queueSearch: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 14, paddingVertical: 10,
    fontFamily: FONTS.body, fontSize: 13.5, color: COLORS.text,
  },
  queueChips: { flexDirection: 'row', gap: 8 },
  queueChip: {
    paddingHorizontal: 14, paddingVertical: 7, borderRadius: RADIUS.full,
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
  },
  queueChipActive: { backgroundColor: COLORS.green, borderColor: COLORS.green },
  queueChipTx: { fontFamily: FONTS.bodyMedium, fontSize: 12.5, color: COLORS.muted2 },
  queueChipTxActive: { color: '#000', fontFamily: FONTS.bodySemiBold },
  statusPill: {
    borderRadius: RADIUS.full, borderWidth: 1,
    paddingHorizontal: 8, paddingVertical: 3, alignSelf: 'flex-end',
  },
  statusPillTx: { fontFamily: FONTS.bodySemiBold, fontSize: 10.5 },
  currencyTag:  { fontFamily: FONTS.bodySemiBold, fontSize: 10, color: COLORS.muted2 },
  receiptBtn: {
    marginTop: 10, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.4)',
    backgroundColor: 'rgba(0,230,118,0.08)',
    paddingVertical: 10, alignItems: 'center',
  },
  receiptBtnTx: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.green },

  // ── Reembolsos manuales ──
  refundIntro: { fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.muted2, marginTop: 4, marginBottom: 12, lineHeight: 17 },
  refundCard: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    padding: 14, marginBottom: 10,
  },
  refundCardOverdue: { borderColor: 'rgba(239,83,80,0.55)' },
  refundHead: { flexDirection: 'row', alignItems: 'flex-start', gap: 10 },
  refundStatus: { fontFamily: FONTS.bodySemiBold, fontSize: 11, marginTop: 2 },
  refundBank: { marginTop: 10, gap: 3 },
  refundBankTx: { fontFamily: FONTS.bodyMedium, fontSize: 12.5, color: COLORS.text },
  refundDue: { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2 },
  refundApiErr: { fontFamily: FONTS.body, fontSize: 11, color: COLORS.orange },
  refundActions: { flexDirection: 'row', gap: 8, marginTop: 12 },
  refundBtn: {
    flex: 1, backgroundColor: COLORS.green, borderRadius: RADIUS.md,
    paddingVertical: 11, alignItems: 'center',
  },
  refundBtnTx: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: '#000' },
  refundBtnGhost: {
    flex: 1, backgroundColor: 'transparent', borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    paddingVertical: 11, alignItems: 'center',
  },
  refundBtnGhostTx: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2 },

  // Modal completar reembolso
  refundModalOverlay: { flex: 1, backgroundColor: 'rgba(0,0,0,0.6)', justifyContent: 'flex-end' },
  refundModalSheet: {
    backgroundColor: COLORS.card, borderTopLeftRadius: 20, borderTopRightRadius: 20,
    padding: SPACING.xl, paddingBottom: 36, maxHeight: '85%',
  },
  refundModalHead: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', marginBottom: 8 },
  refundModalTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 17, color: COLORS.text },
  refundModalLabel: { fontFamily: FONTS.bodyMedium, fontSize: 12, color: COLORS.muted2, marginBottom: 6, marginTop: 6 },
  refundModalInput: {
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 14, paddingVertical: 12, marginBottom: 6,
    fontFamily: FONTS.bodyMedium, fontSize: 14, color: COLORS.text,
  },
  refundReceiptPick: {
    height: 110, borderRadius: RADIUS.md, borderWidth: 1, borderStyle: 'dashed',
    borderColor: COLORS.border, backgroundColor: COLORS.card2,
    alignItems: 'center', justifyContent: 'center', overflow: 'hidden',
  },
  refundReceiptImg: { width: '100%', height: '100%' },
  refundReceiptTx: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2 },
});

const kpi = StyleSheet.create({
  card:    { flex: 1, backgroundColor: COLORS.card, borderRadius: RADIUS.lg, borderWidth: 1, padding: SPACING.lg, gap: 6 },
  iconWrap:{ width: 32, height: 32, borderRadius: RADIUS.md, alignItems: 'center', justifyContent: 'center' },
  label:   { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted2, textTransform: 'uppercase', letterSpacing: 0.5 },
  value:   { fontFamily: FONTS.title, fontSize: 20 },
  sub:     { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted },
});
