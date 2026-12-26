/**
 * AdminStatsScreen — Estadísticas avanzadas de la plataforma.
 * 6 tabs: Plataforma · Usuarios · Comercial · Finanzas · Riesgo · Inteligencia
 */
import React, { useEffect, useState } from 'react';
import {
  ActivityIndicator,
  Pressable,
  RefreshControl,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  View,
} from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import {
  AlertTriangle, ArrowLeft, DollarSign, Globe, TrendingUp, Users, Zap,
} from 'lucide-react-native';
import { useTranslation } from 'react-i18next';
import type { TFunction } from 'i18next';
import { supabase } from '../../config/supabase';
import { COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import { CountryTabs, StatePicker } from '../../components/reports';

// ─── Helpers ─────────────────────────────────────────────────────────────────

function fmt(n: number) {
  return n.toLocaleString('es-MX', { minimumFractionDigits: 0, maximumFractionDigits: 0 });
}
function fmtM(n: number) { return `$${fmt(n)}`; }
/** Dólares. Prefijo distinto a propósito: ninguna cifra en USD debe poder
 *  confundirse con una en pesos ni sumarse con ella. */
function fmtU(n: number) { return `US$${fmt(n)}`; }
function pct(n: number)  { return `${Math.round(n)}%`; }

// ─── Sub-components ───────────────────────────────────────────────────────────

function StatCard({ label, value, sub, color = COLORS.green, wide = false }: any) {
  return (
    <View style={[c.statCard, wide && { flex: undefined, width: '100%' }]}>
      <Text style={[c.statVal, { color }]}>{value}</Text>
      <Text style={c.statLabel}>{label}</Text>
      {sub ? <Text style={c.statSub}>{sub}</Text> : null}
    </View>
  );
}

function Row2({ label, value, color }: { label: string; value: string; color?: string }) {
  return (
    <View style={c.row2}>
      <Text style={c.row2Label}>{label}</Text>
      <Text style={[c.row2Val, color ? { color } : null]}>{value}</Text>
    </View>
  );
}

function SectionTitle({ title }: { title: string }) {
  return <Text style={c.sectionTitle}>{title}</Text>;
}

function ProgressBar({ value, max, color = COLORS.green }: { value: number; max: number; color?: string }) {
  const p = max > 0 ? Math.min(100, (value / max) * 100) : 0;
  return (
    <View style={c.progressBg}>
      <View style={[c.progressFill, { width: `${p}%` as any, backgroundColor: color }]} />
    </View>
  );
}

function BarChartV({ data, color = COLORS.green }: { data: { label: string; value: number }[]; color?: string }) {
  const max = Math.max(...data.map(d => d.value), 1);
  return (
    <View style={c.chartRow}>
      {data.map((d, i) => (
        <View key={i} style={c.chartBar}>
          <Text style={c.chartVal}>{d.value > 0 ? (d.value >= 1000 ? `${(d.value / 1000).toFixed(0)}k` : String(d.value)) : ''}</Text>
          <View style={[c.chartFill, { height: Math.max(4, (d.value / max) * 60), backgroundColor: color }]} />
          <Text style={c.chartLabel}>{d.label}</Text>
        </View>
      ))}
    </View>
  );
}

function RankRow({ rank, label, value, sub }: any) {
  const medals = ['🥇', '🥈', '🥉'];
  return (
    <View style={c.rankRow}>
      <Text style={c.rankMedal}>{medals[rank - 1] ?? `#${rank}`}</Text>
      <View style={{ flex: 1 }}>
        <Text style={c.rankLabel}>{label}</Text>
        {sub ? <Text style={c.rankSub}>{sub}</Text> : null}
      </View>
      <Text style={c.rankVal}>{value}</Text>
    </View>
  );
}

// ─── TABS ─────────────────────────────────────────────────────────────────────

function getTabs(t: TFunction) {
  return [
    { label: t('adminStatsScreen.tabs.platform'),     icon: Globe },
    { label: t('adminStatsScreen.tabs.users'),        icon: Users },
    { label: t('adminStatsScreen.tabs.commercial'),   icon: TrendingUp },
    { label: t('adminStatsScreen.tabs.finance'),      icon: DollarSign },
    { label: t('adminStatsScreen.tabs.risk'),         icon: AlertTriangle },
    { label: t('adminStatsScreen.tabs.intelligence'), icon: Zap },
  ];
}

// ─── Screen ───────────────────────────────────────────────────────────────────

export default function AdminStatsScreen({ navigation }: any) {
  const { t } = useTranslation();
  const TABS = getTabs(t);
  const [activeTab, setActiveTab] = useState(0);
  const [loading,   setLoading]   = useState(true);
  const [refreshing, setRefreshing] = useState(false);

  // ── Data ─────────────────────────────────────────────────────────────────
  const [reservations, setReservations] = useState<any[]>([]);
  const [profiles,     setProfiles]     = useState<any[]>([]);
  const [groups,       setGroups]       = useState<any[]>([]);
  const [quotes,       setQuotes]       = useState<any[]>([]);
  const [topGroups,    setTopGroups]    = useState<any[]>([]);
  const [riskGroups,   setRiskGroups]   = useState<any[]>([]);
  const [topCities,    setTopCities]    = useState<any[]>([]);
  const [monthly,      setMonthly]      = useState<any[]>([]);
  const [platformStats, setPlatformStats] = useState<any>(null);
  const [marketGaps,    setMarketGaps]    = useState<any[]>([]);
  const [loyaltyMetrics, setLoyaltyMetrics] = useState<any>(null);
  // Wallet transactions del admin (fuente única de verdad financiera)
  const [walletTx,       setWalletTx]       = useState<any[]>([]);
  // Bid orders pagados
  const [bidOrders,      setBidOrders]      = useState<any[]>([]);
  // Wallet balance real del admin
  const [adminWallet,    setAdminWallet]    = useState<any>(null);
  // gift_id → group_id, SOLO para atribuir la comisión de regalos a una ciudad.
  // La fila de comisión del admin no lleva `group_id` (sql/642:725), así que la
  // relación hay que resolverla aparte. Se piden ÚNICAMENTE esas dos columnas:
  // ni importes, ni remitentes, ni referencias de pago.
  const [giftGroupMap,   setGiftGroupMap]   = useState<Record<string, string>>({});
  // Top grupos que generan ingresos (ads + bidding + recomendaciones)
  const [topPayingGroups, setTopPayingGroups] = useState<any[]>([]);
  // Recommendation orders pagadas (para cityRanking)
  const [recOrders,      setRecOrders]      = useState<any[]>([]);
  // 🌎 Filtros de los tops de Inteligencia (sql/504): país + estado
  const [topCountry, setTopCountry] = useState<string | null>(null);
  const [topState,   setTopState]   = useState('');
  const [topRating,  setTopRating]  = useState<any[]>([]);

  useEffect(() => { loadAll(); }, []);

  // 🌎 Tops por país/estado — se recargan al cambiar el filtro
  useEffect(() => {
    const params = {
      p_limit:   5,
      p_country: topCountry,
      p_state:   topState.trim() || null,
    };
    supabase.rpc('get_top_groups_earnings', params)
      .then(({ data }) => { if (data) setTopGroups(data); });
    supabase.rpc('get_top_groups_rating', params)
      .then(({ data }) => { if (data) setTopRating(data ?? []); });
  }, [topCountry, topState]);

  const onRefresh = async () => { setRefreshing(true); await loadAll(); setRefreshing(false); };

  const loadAll = async () => {
    setLoading(true);
    const [resRes, profRes, grpRes, quotesRes, topGrpRes, riskRes, citiesRes, monthRes, statsRes, gapsRes, loyRes, wtRes, bidRes, walletRes, adsGroupRes, recOrdRes] = await Promise.all([
      supabase.from('reservations')
        // `currency_code`: columna confirmada por sql/239:11-13, que la crea
        // con DEFAULT 'MXN' y CHECK IN ('MXN','USD'). Dominio cerrado, así que
        // aquí bastan dos vías (a diferencia de wallet_transactions, cuya
        // columna es TEXT sin restricción y sí necesita una tercera).
        .select('status, total_price, commission_amount, currency_code, group_earnings, event_date, created_at, group_id'),
      supabase.from('profiles')
        .select('role, created_at, id'),
      supabase.from('groups')
        .select('id, name, rating, is_active, city, created_at'),
      supabase.from('quotes')
        .select('status, created_at'),
      supabase.rpc('get_top_groups_earnings', { p_limit: 5 }),
      supabase.rpc('get_risk_groups', { p_limit: 5 }),
      supabase.rpc('get_events_by_city', { p_limit: 5 }),
      supabase.rpc('get_platform_monthly_stats', { p_months: 6 }),
      supabase.rpc('get_admin_platform_stats', { p_days_back: 30 }),
      supabase.rpc('get_platform_gaps', { p_days_back: 30, p_limit: 8 }),
      supabase.rpc('get_loyalty_metrics', { p_days_back: 30 }),
      // Fuente única de verdad: wallet_transactions del admin (plataforma)
      // `currency_code` es imprescindible: MXN y USD JAMÁS se suman. La columna
      // es TEXT con DEFAULT 'MXN' y SIN CHECK (sql/239:22-23) — el CHECK de
      // ('MXN','USD') está en `reservations`, no aquí — así que puede contener
      // un valor inesperado y hay que clasificarlo, nunca descartarlo.
      // `commission` entra por los REGALOS: el flujo vigente acredita al admin
      // su parte con ese tipo (sql/642:724-728). `gift_id` es imprescindible
      // para distinguirlo: esa columna la rellena solo el flujo vivo, mientras
      // los retirados (sql/135:109-112, sql/352:198-202) usaban
      // `reference_event_id` y dejan `gift_id` nulo.
      supabase.from('wallet_transactions')
        .select('type, amount, currency_code, gift_id, created_at, reference_id, description')
        .in('type', ['platform_income', 'ad_income', 'bid_income', 'recommendation_income', 'commission'])
        .eq('status', 'completed'),
      // Bids pagados con ciudad (para ingresos por ciudad)
      supabase.from('bid_orders')
        .select('amount, created_at, group_id, groups(city, name)')
        .eq('status', 'paid'),
      // Wallet balance del admin actual
      // Saldos USD del admin: columnas confirmadas, las escriben
      // confirm_full_payment_and_credit_wallet (sql/509:156-161) y
      // confirm_gift_payment (sql/642:711-713) en su rama USD.
      supabase.from('wallets')
        .select('available_balance, total_earned, available_balance_usd, total_earned_usd')
        .limit(1)
        .maybeSingle(),
      // Ads pagados por grupo (solo link_id + precio — sin join FK incierto)
      supabase.from('advertisements')
        .select('link_id, type, ad_packages(price)')
        .in('status', ['active', 'approved', 'expired', 'pending_review'])
        .not('link_id', 'is', null),
      // Recommendation orders pagadas (para cityRanking + topPayingGroups)
      supabase.from('recommendation_orders')
        .select('amount, group_id, city, groups(name)')
        .eq('status', 'paid'),
    ]);

    setReservations(resRes.data ?? []);
    setProfiles(profRes.data ?? []);
    setGroups(grpRes.data ?? []);
    setQuotes(quotesRes.data ?? []);
    setTopGroups(topGrpRes.data ?? []);
    setRiskGroups(riskRes.data ?? []);
    setTopCities(citiesRes.data ?? []);
    setMonthly(monthRes.data ?? []);
    setPlatformStats(statsRes.data ?? null);
    setMarketGaps(gapsRes.data ?? []);
    setLoyaltyMetrics((loyRes.data as any)?.[0] ?? null);
    setWalletTx(wtRes.data ?? []);

    // ── gift_id → group_id, para el ranking por ciudad ────────────────────────
    //
    // Va DESPUÉS del Promise.all porque los `gift_id` solo se conocen una vez
    // cargados los movimientos. Se acota con `.in('id', …)` a los que de verdad
    // aparecen, y se piden EXCLUSIVAMENTE `id, group_id`.
    //
    // Deliberadamente NO se leen `amount`, `group_amount`, `platform_amount`,
    // `sender_id` ni `payment_ref`: los importes salen de wallet_transactions,
    // que ya están cargados y conciliados. Así el ranking no depende de la
    // política de lectura de `group_gifts` —cuyo ramal `status='paid'` es
    // incondicional y está documentado como pendiente de privacidad— y seguirá
    // funcionando el día que esa política se restrinja.
    const giftIds = [...new Set(
      (wtRes.data ?? [])
        .filter((t: any) => t.type === 'commission' && t.gift_id != null)
        .map((t: any) => t.gift_id)
    )];
    if (giftIds.length === 0) {
      // Sin identificadores no se consulta nada.
      setGiftGroupMap({});
    } else {
      // ── Troceado del `.in()` ────────────────────────────────────────────────
      //
      // PostgREST manda `.in()` en la URL: `?id=in.(uuid,uuid,…)`. Cada UUID son
      // 36 caracteres más el separador, y este ranking NO filtra por fecha, así
      // que `giftIds` crece con todos los regalos pagados de la historia. Con
      // ~250 ids la URL ya roza el límite habitual de proxy; con 1 000 falla con
      // certeza. En lotes de 100 son ~3,7 KB por petición, con margen amplio.
      //
      // SECUENCIAL a propósito: nada de `Promise.all` sobre todos los lotes. Con
      // muchos regalos eso abriría decenas de peticiones a la vez contra la
      // misma pantalla, que ya lanza 16 consultas en su carga inicial.
      const LOTE = 100;
      const mapa: Record<string, string> = {};
      let lotesFallidos = 0;

      for (let i = 0; i < giftIds.length; i += LOTE) {
        const trozo = giftIds.slice(i, i + LOTE);
        const { data: giftRows, error: giftErr } = await supabase
          .from('group_gifts')
          .select('id, group_id')
          .in('id', trozo);

        // Un lote que falla NO invalida los demás: se conserva lo ya resuelto y
        // solo los regalos de ese lote quedarán como «Ciudad no resuelta».
        // Ignorar el error aquí haría que una incidencia técnica se presentara
        // como si esos grupos no tuvieran ciudad.
        if (giftErr) {
          lotesFallidos++;
          console.warn(`[STATS] lote ${Math.floor(i / LOTE) + 1} de gift_id→group_id falló:`,
                       giftErr.message, `· ${trozo.length} regalos quedarán como «Ciudad no resuelta»`);
          continue;
        }
        (giftRows ?? []).forEach((g: any) => { mapa[g.id] = g.group_id; });
      }

      if (lotesFallidos > 0) {
        console.warn(`[STATS] ${lotesFallidos} de ${Math.ceil(giftIds.length / LOTE)} lotes fallaron;`,
                     `resueltos ${Object.keys(mapa).length} de ${giftIds.length} regalos`);
      }
      setGiftGroupMap(mapa);
    }

    setBidOrders(bidRes.data ?? []);
    setAdminWallet(walletRes.data ?? null);
    setRecOrders(recOrdRes.data ?? []);

    // Construir top grupos que pagan: combinar ads + bids + recomendaciones por group_id
    const grpMap: Record<string, string> = {};
    (grpRes.data ?? []).forEach((g: any) => { grpMap[g.id] = g.name; });

    const groupPay: Record<string, { name: string; ads: number; bids: number; recs: number }> = {};
    (adsGroupRes.data ?? []).forEach((a: any) => {
      if (!a.link_id) return;
      const gid   = a.link_id;
      const name  = grpMap[gid] ?? gid;
      const price = Number((a.ad_packages as any)?.price ?? 0);
      if (!groupPay[gid]) groupPay[gid] = { name, ads: 0, bids: 0, recs: 0 };
      groupPay[gid].ads += price;
    });
    (bidRes.data ?? []).forEach((b: any) => {
      const gid  = b.group_id;
      const name = grpMap[gid] ?? (b.groups as any)?.name ?? gid;
      if (!groupPay[gid]) groupPay[gid] = { name, ads: 0, bids: 0, recs: 0 };
      groupPay[gid].bids += Number(b.amount ?? 0);
    });
    (recOrdRes.data ?? []).forEach((r: any) => {
      const gid  = r.group_id;
      const name = grpMap[gid] ?? (r.groups as any)?.name ?? gid;
      if (!groupPay[gid]) groupPay[gid] = { name, ads: 0, bids: 0, recs: 0 };
      groupPay[gid].recs += Number(r.amount ?? 0);
    });
    const ranked = Object.entries(groupPay)
      .map(([id, v]) => ({
        id,
        name:  v.name,
        city:  (grpRes.data ?? []).find((g: any) => g.id === id)?.city ?? t('adminStatsScreen.common.noCity'),
        ads:   v.ads,
        bids:  v.bids,
        recs:  v.recs,
        total: v.ads + v.bids + v.recs,
      }))
      .sort((a, b) => b.total - a.total)
      .slice(0, 5);
    setTopPayingGroups(ranked);
    console.log('[WALLET] resumen', {
      txCount:    wtRes.data?.length ?? 0,
      topGrupos:  ranked.length,
      walletDB:   walletRes.data?.available_balance ?? 'n/a',
    });
    setLoading(false);
  };

  // ── Calculations ─────────────────────────────────────────────────────────
  const now        = new Date();
  const monthStart = new Date(now.getFullYear(), now.getMonth(), 1).toISOString();

  const todayStart = new Date(now.getFullYear(), now.getMonth(), now.getDate()).toISOString();

  const completed  = reservations.filter(r => r.status === 'completed');
  const pending    = reservations.filter(r => ['pending','pending_payment','pending_group_confirmation','accepted'].includes(r.status));
  const cancelled  = reservations.filter(r => ['cancelled','rejected'].includes(r.status));

  const completedThisMonth = completed.filter(r => r.event_date >= monthStart.split('T')[0]);

  // ── Monedas separadas en los ingresos por evento ──────────────────────────
  //
  // Este bloque SOLO separa monedas. No cambia qué reserva entra: sigue siendo
  // `status = 'completed'` con el mismo criterio temporal. Tampoco pasa de
  // "ingresos por evento completado" a "dinero acreditado": son conceptos
  // distintos y aquí se conserva el primero.
  //
  // Dominio cerrado por el CHECK de sql/239:13 → dos vías bastan. El `?? 'MXN'`
  // es defensivo y coincide con el DEFAULT de la columna.
  const curRes  = (r: any) => (r.currency_code ?? 'MXN');
  const resMXN  = (r: any) => curRes(r) === 'MXN';
  const resUSD  = (r: any) => curRes(r) === 'USD';

  // Subconjuntos por moneda. Los denominadores de los promedios salen de AQUÍ,
  // nunca de `completed` entero: dividir pesos entre reservas en dólares daría
  // un promedio falso.
  const completedMxn          = completed.filter(resMXN);
  const completedUsd          = completed.filter(resUSD);
  const completedThisMonthMxn = completedThisMonth.filter(resMXN);
  const completedThisMonthUsd = completedThisMonth.filter(resUSD);

  const sumPrice = (l: any[]) => l.reduce((s, r) => s + (r.total_price ?? 0), 0);
  const sumComm  = (l: any[]) => l.reduce((s, r) => s + (r.commission_amount ?? 0), 0);

  // MXN — nombres existentes conservados: todo lo que ya los mostraba sigue
  // mostrando pesos, y con solo operación en MXN el valor es idéntico al de antes.
  const totalRevenue       = sumPrice(completedMxn);
  const totalCommission    = sumComm(completedMxn);
  const revenueThisMonth   = sumPrice(completedThisMonthMxn);

  // USD — variables nuevas, jamás sumadas con las anteriores.
  const totalRevenueUsd      = sumPrice(completedUsd);
  const totalCommissionUsd   = sumComm(completedUsd);
  const revenueThisMonthUsd  = sumPrice(completedThisMonthUsd);

  // Promedios: cada uno con su propia moneda en el numerador y su propio
  // conteo de reservas en el denominador.
  const avgRevenueMxn    = completedMxn.length > 0 ? Math.round(totalRevenue       / completedMxn.length) : 0;
  const avgCommissionMxn = completedMxn.length > 0 ? Math.round(totalCommission    / completedMxn.length) : 0;
  const avgRevenueUsd    = completedUsd.length > 0 ? Math.round(totalRevenueUsd    / completedUsd.length) : 0;
  const avgCommissionUsd = completedUsd.length > 0 ? Math.round(totalCommissionUsd / completedUsd.length) : 0;

  // Commission projection kept for legacy tabs
  const daysElapsed = now.getDate();

  // Growth (compare this month vs last month events)
  const lastMonthStart = new Date(now.getFullYear(), now.getMonth() - 1, 1).toISOString().split('T')[0];
  const lastMonthEnd   = new Date(now.getFullYear(), now.getMonth(), 0).toISOString().split('T')[0];
  const lastMonthCount = completed.filter(r => r.event_date >= lastMonthStart && r.event_date <= lastMonthEnd).length;
  const thisMonthCount = completedThisMonth.length;
  const growth = lastMonthCount > 0 ? ((thisMonthCount - lastMonthCount) / lastMonthCount) * 100 : 0;

  // Users
  const totalClients = profiles.filter(p => p.role === 'client').length;
  const totalTalents = profiles.filter(p => p.role === 'talent').length;
  const totalGroupP  = profiles.filter(p => p.role === 'group').length;
  const totalGroups  = groups.length;
  const activeGroups = groups.filter(g => g.is_active).length;

  const newProfilesThisMonth = profiles.filter(p => p.created_at >= monthStart).length;
  const newGroupsThisMonth   = groups.filter(g => g.created_at >= monthStart).length;

  // Quotes
  const quotesRespondedTotal  = quotes.filter(q => q.status !== 'pending');
  const quotesAcceptedTotal   = quotes.filter(q => q.status === 'accepted');
  const globalConvRate        = quotesRespondedTotal.length > 0
    ? (quotesAcceptedTotal.length / quotesRespondedTotal.length) * 100 : 0;

  // ── Wallet (fuente única) ─────────────────────────────────────────────────
  //
  // MONEDAS SEPARADAS. Regla del proyecto: MXN y USD jamás se suman.
  //
  // Clasificación de TRES vías, no de dos, y es deliberado:
  //   · isMXN  → 'MXN' y también NULL. El NULL se trata como MXN porque es
  //     lo que hizo el propio esquema: sql/239:26-28 rellenó a 'MXN' todas
  //     las filas antiguas sin moneda, y el DEFAULT de la columna es 'MXN'.
  //   · isUSD  → 'USD'.
  //   · isOtherCur → cualquier otro valor. NO se descarta: antes de este
  //     cambio esas filas SÍ entraban en los totales (mezcladas con pesos),
  //     así que silenciarlas sería perder dinero de la vista. Se suman en
  //     `walletOther` y se muestran en una fila de aviso solo si existen.
  //     El crédito prohíbe CAD (sql/648:368 aborta con excepción), así que
  //     no debería haber ninguna — pero la columna no lo impide.
  const curOf       = (t: any) => (t.currency_code ?? 'MXN');
  const isMXN       = (t: any) => curOf(t) === 'MXN';
  const isUSD       = (t: any) => curOf(t) === 'USD';
  const isOtherCur  = (t: any) => !isMXN(t) && !isUSD(t);

  // ── Admisión de movimientos ───────────────────────────────────────────────
  //
  // `commission` es el tipo que usa el flujo VIVO de regalos para acreditar al
  // admin su parte (sql/642:724-728), y también el que usaban dos flujos YA
  // RETIRADOS (el anticipo del 50% de sql/135 y credit_extra_hour_earnings de
  // sql/352, que hoy no tiene ni un invocador vivo). La diferencia es
  // estructural, no textual: el vivo rellena `gift_id`; los retirados usaban
  // `reference_event_id` y dejan `gift_id` nulo.
  //
  // `isCounted` existe porque los sumadores del CONJUNTO GLOBAL (hoy, semana,
  // otras monedas) filtran por moneda y fecha, no por tipo: sin este predicado
  // arrastrarían los movimientos históricos a los totales.
  const isGiftComm = (t: any) => t.type === 'commission' && t.gift_id != null;
  const isCounted  = (t: any) => t.type !== 'commission' || isGiftComm(t);

  // Históricos no admitidos. No se suman a nada; se muestran aparte para que
  // su existencia sea visible en lugar de quedar silenciada.
  const wtLegacyComm = walletTx.filter(t => t.type === 'commission' && t.gift_id == null);

  const byType = (type: string, cur: (t: any) => boolean) =>
    walletTx.filter(t => t.type === type && cur(t));

  // MXN — vista principal. Los nombres sin sufijo siguen siendo MXN para que
  // todo lo que ya los mostraba sigue mostrando exactamente lo mismo.
  const wtEvents  = byType('platform_income',        isMXN);
  const wtAds     = byType('ad_income',              isMXN);
  const wtBids    = byType('bid_income',             isMXN);
  const wtRec     = byType('recommendation_income',  isMXN);

  // USD — sección aparte. Publicidad, pujas y recomendaciones no fijan moneda
  // al insertar (sql/166:250, sql/179:180), así que caen en el DEFAULT 'MXN';
  // se agrupan igual por si algún día se cobran en dólares.
  const wtEventsUsd = byType('platform_income',       isUSD);
  const wtAdsUsd    = byType('ad_income',             isUSD);
  const wtBidsUsd   = byType('bid_income',            isUSD);
  const wtRecUsd    = byType('recommendation_income', isUSD);

  // Regalos — solo flujo vivo, por moneda. La moneda la fija el propio regalo
  // (sql/642:728), así que aquí sí puede ser MXN o USD de verdad.
  const wtGifts    = walletTx.filter(t => isGiftComm(t) && isMXN(t));
  const wtGiftsUsd = walletTx.filter(t => isGiftComm(t) && isUSD(t));

  const wtOther = walletTx.filter(t => isCounted(t) && isOtherCur(t));

  const sumWt = (list: any[]) => list.reduce((s, t) => s + Number(t.amount ?? 0), 0);

  // Totales históricos
  const walletEvents  = sumWt(wtEvents);
  const walletAds     = sumWt(wtAds);
  const walletBids    = sumWt(wtBids);
  const walletRec     = sumWt(wtRec);
  const walletGifts   = sumWt(wtGifts);
  const walletTotal   = walletEvents + walletAds + walletBids + walletRec + walletGifts;

  const walletEventsUsd = sumWt(wtEventsUsd);
  const walletAdsUsd    = sumWt(wtAdsUsd);
  const walletBidsUsd   = sumWt(wtBidsUsd);
  const walletRecUsd    = sumWt(wtRecUsd);
  const walletGiftsUsd  = sumWt(wtGiftsUsd);
  const walletTotalUsd  = walletEventsUsd + walletAdsUsd + walletBidsUsd + walletRecUsd + walletGiftsUsd;

  const walletOther       = sumWt(wtOther);
  const walletLegacyComm  = sumWt(wtLegacyComm);

  // Este mes
  const inMonth = (t: any) => t.created_at >= monthStart;
  const walletEventsMonth = sumWt(wtEvents.filter(inMonth));
  const walletAdsMonth    = sumWt(wtAds.filter(inMonth));
  const walletBidsMonth   = sumWt(wtBids.filter(inMonth));
  const walletRecMonth    = sumWt(wtRec.filter(inMonth));
  const walletGiftsMonth  = sumWt(wtGifts.filter(inMonth));
  const walletTotalMonth  = walletEventsMonth + walletAdsMonth + walletBidsMonth + walletRecMonth + walletGiftsMonth;

  const walletTotalMonthUsd =
    sumWt(wtEventsUsd.filter(inMonth)) + sumWt(wtAdsUsd.filter(inMonth)) +
    sumWt(wtBidsUsd.filter(inMonth))   + sumWt(wtRecUsd.filter(inMonth)) +
    sumWt(wtGiftsUsd.filter(inMonth));

  // Hoy — ahora también por moneda. Antes sumaba el conjunto global mientras
  // el acumulado sumaba los cuatro grupos: esa asimetría desaparece aquí.
  const inToday = (t: any) => t.created_at >= todayStart;
  // `isCounted` es obligatorio aquí: estos dos filtran el conjunto global por
  // moneda y fecha, así que sin él sumarían las filas `commission` históricas.
  const walletToday    = sumWt(walletTx.filter(t => isCounted(t) && isMXN(t) && inToday(t)));
  const walletTodayUsd = sumWt(walletTx.filter(t => isCounted(t) && isUSD(t) && inToday(t)));

  // Proyección mensual, una por moneda (usa daysElapsed ya declarado arriba)
  const walletProjection    = daysElapsed > 0 ? Math.round((walletTotalMonth    / daysElapsed) * 30) : 0;
  const walletProjectionUsd = daysElapsed > 0 ? Math.round((walletTotalMonthUsd / daysElapsed) * 30) : 0;

  // Publicidad desglosada por tipo
  const adsByType: Record<string, number> = {};
  wtAds.forEach(t => {
    const key = t.description?.includes('banner_home')     ? 'banner_home'
              : t.description?.includes('sponsored_group') ? 'sponsored_group'
              : t.description?.includes('profile_ad')      ? 'profile_ad'
              : 'otros';
    adsByType[key] = (adsByType[key] ?? 0) + Number(t.amount ?? 0);
  });

  // Mapa rápido id→grupo para lookups sin iteración
  const groupMap = new Map(groups.map(g => [g.id, g]));

  // Ingresos por ciudad — FUENTE ÚNICA: wallet_transactions + bids + recs (tienen ciudad)
  // `commission` queda SOLO en MXN y `commissionUsd` aparte. Publicidad, pujas
  // y recomendaciones son MXN (sus escritores no fijan moneda y caen en el
  // DEFAULT), así que `total` es una cifra en pesos coherente.
  // `commission` queda SOLO en MXN y `commissionUsd` aparte. Publicidad, pujas
  // y recomendaciones son MXN (sus escritores no fijan moneda y caen en el
  // DEFAULT), así que `total` es una cifra en pesos coherente.
  //
  // `gifts` / `giftsUsd` NO son un sumando adicional: son el desglose de cuánto
  // de `commission` / `commissionUsd` viene de regalos. Existen solo para poder
  // mostrar el concepto en el ranking sin contarlo dos veces.
  const cityData: Record<string, { events: number; commission: number; commissionUsd: number; gifts: number; giftsUsd: number; ads: number; bids: number; recs: number }> = {};
  const ensureCity = (c: string) => {
    if (!cityData[c]) cityData[c] = { events: 0, commission: 0, commissionUsd: 0, gifts: 0, giftsUsd: 0, ads: 0, bids: 0, recs: 0 };
  };

  // Eventos → comisión desde reservations (bruto real)
  completed.forEach(r => {
    const city = groupMap.get(r.group_id)?.city ?? t('adminStatsScreen.common.noCity');
    ensureCity(city);
    cityData[city].events += 1;
    if (resUSD(r)) cityData[city].commissionUsd += Number(r.commission_amount ?? 0);
    else           cityData[city].commission    += Number(r.commission_amount ?? 0);
  });

  // Regalos → comisión por ciudad.
  //
  // Importes desde `wtGifts` / `wtGiftsUsd`, que ya están filtrados por
  // `gift_id != null` (excluye los flujos retirados) y ya separados por moneda.
  // `giftGroupMap` solo resuelve la ciudad. NO se suma nada a `walletTotal`:
  // los regalos ya están ahí desde la incorporación anterior — esto únicamente
  // los ATRIBUYE a una ciudad.
  //
  // Un regalo pagado cuya comisión no exista —el caso `v_admin_id IS NULL` de
  // sql/642:707— simplemente no tiene movimiento, así que no aparece aquí. No
  // se infiere ni se atribuye una comisión que no se escribió.
  const atribuirRegalos = (lista: any[], usd: boolean) => {
    lista.forEach(tx => {
      // TRES casos distintos, no dos:
      //   · sin `gid`  → el mapa no resolvió la relación: o la consulta falló,
      //     o la fila del regalo no vino. NO es «grupo sin ciudad»: se rotula
      //     aparte para que una incidencia técnica no se disfrace de dato.
      //   · con `gid` y el grupo sin ciudad → el fallback de siempre, igual
      //     que los eventos.
      //   · con `gid` y ciudad → esa ciudad.
      // En los tres el importe se conserva: nada se pierde ni se duplica.
      const gid  = giftGroupMap[tx.gift_id];
      const city = !gid
        ? 'Ciudad no resuelta'
        : (groupMap.get(gid)?.city ?? t('adminStatsScreen.common.noCity'));
      ensureCity(city);
      const amt = Number(tx.amount ?? 0);
      if (usd) { cityData[city].commissionUsd += amt; cityData[city].giftsUsd += amt; }
      else     { cityData[city].commission    += amt; cityData[city].gifts    += amt; }
    });
  };
  atribuirRegalos(wtGifts,    false);
  atribuirRegalos(wtGiftsUsd, true);

  // Bids → ciudad del grupo
  bidOrders.forEach(b => {
    const city = (b.groups as any)?.city ?? groupMap.get(b.group_id)?.city ?? t('adminStatsScreen.common.noCity');
    ensureCity(city);
    cityData[city].bids += Number(b.amount ?? 0);
  });

  // Publicidad → ciudad del grupo (desde topPayingGroups que ya tiene city)
  topPayingGroups.forEach(g => {
    if (g.ads > 0) {
      ensureCity(g.city);
      cityData[g.city].ads += g.ads;
    }
  });

  // Recomendaciones → ciudad del recommendation_order
  recOrders.forEach((r: any) => {
    const city = r.city ?? groupMap.get(r.group_id)?.city ?? t('adminStatsScreen.common.noCity');
    ensureCity(city);
    cityData[city].recs += Number(r.amount ?? 0);
  });

  const cityRanking = Object.entries(cityData).map(([city, d]) => ({
    city,
    events:        d.events,
    commission:    d.commission,
    commissionUsd: d.commissionUsd,
    gifts:         d.gifts,
    giftsUsd:      d.giftsUsd,
    ads:           d.ads,
    bids:          d.bids,
    recs:          d.recs,
    // `total` es MXN: suma comisión en pesos + publicidad + pujas +
    // recomendaciones. El USD NO entra aquí; se muestra como cifra aparte.
    total:         d.commission + d.ads + d.bids + d.recs,
  })).sort((a, b) => b.total - a.total).slice(0, 8);

  const maxCityIncome = cityRanking[0]?.total ?? 1;

  // ── Alertas inteligentes (últimos 7 días vs 7 días anteriores) ────────────
  const week1Start = new Date(now.getTime() - 7  * 86400000).toISOString(); // hace 7 días
  const week2Start = new Date(now.getTime() - 14 * 86400000).toISOString(); // hace 14 días

  // Solo MXN: estas alertas comparan la operación en pesos semana contra
  // semana. Mezclar monedas distorsionaría la razón entre ambas.
  const wtThisWeek = walletTx.filter(t => isCounted(t) && isMXN(t) && t.created_at >= week1Start);
  const wtLastWeek = walletTx.filter(t => isCounted(t) && isMXN(t) && t.created_at >= week2Start && t.created_at < week1Start);

  const thisWeekTotal = sumWt(wtThisWeek);
  const lastWeekTotal = sumWt(wtLastWeek);
  const thisWeekAds   = sumWt(wtThisWeek.filter(t => t.type === 'ad_income'));
  const lastWeekAds   = sumWt(wtLastWeek.filter(t => t.type === 'ad_income'));
  const thisWeekBids  = sumWt(wtThisWeek.filter(t => t.type === 'bid_income'));
  const lastWeekBids  = sumWt(wtLastWeek.filter(t => t.type === 'bid_income'));

  const weekDrop     = lastWeekTotal > 0 && thisWeekTotal < lastWeekTotal * 0.85;
  const adsBoom      = lastWeekAds   > 0 ? thisWeekAds  > lastWeekAds  * 1.2 : thisWeekAds > 0;
  const biddingBoom  = lastWeekBids  > 0 ? thisWeekBids > lastWeekBids * 1.2 : thisWeekBids > 0;
  const weekChangePct = lastWeekTotal > 0
    ? Math.round(((thisWeekTotal - lastWeekTotal) / lastWeekTotal) * 100) : 0;

  const alerts: { icon: string; text: string; color: string }[] = [];
  if (weekDrop)    alerts.push({ icon: '⚠️', text: t('adminStatsScreen.finance.alertRevenueDrop', { pct: Math.abs(weekChangePct) }), color: COLORS.red });
  if (adsBoom)     alerts.push({ icon: '🔥', text: t('adminStatsScreen.finance.alertAdsGrowing'), color: COLORS.gold });
  if (biddingBoom) alerts.push({ icon: '⚡', text: t('adminStatsScreen.finance.alertBiddingGrowing'), color: '#A78BFA' });
  if (!weekDrop && !adsBoom && !biddingBoom && lastWeekTotal > 0)
    alerts.push({ icon: '✅', text: t('adminStatsScreen.finance.alertStable', { sign: weekChangePct >= 0 ? '+' : '', pct: weekChangePct }), color: COLORS.green });

  console.log('[WALLET] MXN', { total: walletTotal, eventos: walletEvents, publicidad: walletAds, bidding: walletBids, recomendaciones: walletRec, regalos: walletGifts });
  console.log('[WALLET] USD', { total: walletTotalUsd, eventos: walletEventsUsd, regalos: walletGiftsUsd, movimientos: wtEventsUsd.length + wtGiftsUsd.length });
  if (walletLegacyComm > 0) {
    console.warn('[WALLET] commission de flujos retirados, NO sumada', { importe: walletLegacyComm, filas: wtLegacyComm.length });
  }
  if (walletOther > 0) {
    console.warn('[WALLET] monedas no reconocidas', { importe: walletOther, filas: wtOther.length, monedas: [...new Set(wtOther.map(curOf))] });
  }

  // Chart data
  const revenueChart   = monthly.map(m => ({ label: m.period, value: Number(m.revenue) }));
  const commChart      = monthly.map(m => ({ label: m.period, value: Number(m.commission) }));

  // Fill missing months
  const fillChartData = (data: any[]) => {
    if (data.length === 0) {
      const filled: any[] = [];
      for (let i = 5; i >= 0; i--) {
        const d = new Date(now.getFullYear(), now.getMonth() - i, 1);
        filled.push({ label: d.toLocaleDateString('es-MX', { month: 'short' }), value: 0 });
      }
      return filled;
    }
    return data;
  };

  const maxCityCount = topCities[0]?.event_count ?? 1;

  // ── Render ───────────────────────────────────────────────────────────────
  return (
    <View style={c.root}>
      <SafeAreaView edges={['top']} style={c.header}>
        <Pressable style={c.backBtn} onPress={() => navigation.goBack()}>
          <ArrowLeft size={20} color={COLORS.text} />
        </Pressable>
        <Text style={c.headerTitle}>{t('adminStatsScreen.header.title')}</Text>
        <View style={{ width: 40 }} />
      </SafeAreaView>

      {/* Tab bar */}
      <ScrollView
        horizontal
        showsHorizontalScrollIndicator={false}
        style={c.tabBar}
        contentContainerStyle={c.tabBarContent}
      >
        {TABS.map((tab, i) => {
          const Icon = tab.icon;
          const active = activeTab === i;
          return (
            <Pressable key={i} style={[c.tab, active && c.tabActive]} onPress={() => setActiveTab(i)}>
              <Icon size={13} color={active ? COLORS.green : COLORS.muted2} />
              <Text style={[c.tabText, active && c.tabTextActive]}>{tab.label}</Text>
            </Pressable>
          );
        })}
      </ScrollView>

      {loading ? (
        <View style={c.center}>
          <ActivityIndicator size="large" color={COLORS.green} />
        </View>
      ) : (
        <ScrollView contentContainerStyle={c.scroll} showsVerticalScrollIndicator={false} refreshControl={<RefreshControl refreshing={refreshing} onRefresh={onRefresh} tintColor={COLORS.green} />}>

          {/* ══ TAB 0: PLATAFORMA ══ */}
          {activeTab === 0 && (
            <View>
              <View style={c.statsGrid}>
                <StatCard label={t('adminStatsScreen.platform.statTotalEvents')}   value={completed.length}          sub={t('adminStatsScreen.common.completed')} />
                <StatCard label={t('adminStatsScreen.platform.statThisMonth')}           value={completedThisMonth.length} sub={t('adminStatsScreen.common.completed')} color={COLORS.blue} />
                <StatCard label={t('adminStatsScreen.platform.statGrossRevenue')}    value={fmtM(totalRevenue)}
                  sub={`${t('adminStatsScreen.platform.statGrossRevenueSub')} · MXN`} />
                {/* «· MXN» explícito: esta cifra ya es pesos puros tras la
                    separación de monedas, y hay que dejar claro que NO es el
                    total en todas las monedas. El USD se ve abajo, en su
                    sección aparte, y en la pestaña Finanzas. */}
                <StatCard label={t('adminStatsScreen.platform.statPlatformProfit')} value={fmtM(walletTotal)}        sub={`${t('adminStatsScreen.platform.statPlatformProfitSub')} · MXN`} color={COLORS.orange} />
              </View>

              {/* Ingresos por evento en USD — SEPARADOS, jamás sumados con los
                  de arriba. Solo aparece si existen reservas completadas en
                  dólares, así que sin operación en USD la pestaña se ve igual
                  que antes. Mismo patrón que FinancialScreen:984. */}
              {completedUsd.length > 0 && (
                <View style={c.card}>
                  <SectionTitle title="🇺🇸 Eventos cobrados en USD (separado)" />
                  <Row2 label="Ingresos brutos"   value={fmtU(totalRevenueUsd)}     color={COLORS.green} />
                  <Row2 label="Comisión"          value={fmtU(totalCommissionUsd)}  color={COLORS.orange} />
                  <Row2 label="Este mes"          value={fmtU(revenueThisMonthUsd)} color={COLORS.blue} />
                  <Row2 label="Eventos completados" value={String(completedUsd.length)} />
                </View>
              )}

              <View style={c.card}>
                <SectionTitle title={t('adminStatsScreen.platform.growthSection')} />
                <Row2 label={t('adminStatsScreen.platform.monthlyGrowth')}    value={`${growth >= 0 ? '+' : ''}${pct(growth)}`}
                  color={growth >= 0 ? COLORS.green : COLORS.red} />
                {/* Las cinco salen de los grupos de cartera, que tras la
                    separación son MXN puro. El sufijo es un código de moneda,
                    igual en español y en inglés, así que no requiere i18n. */}
                <Row2 label={`${t('adminStatsScreen.platform.commissionThisMonth')} (MXN)`}        value={fmtM(walletEventsMonth)} color={COLORS.green} />
                <Row2 label={`${t('adminStatsScreen.platform.adsThisMonth')} (MXN)`}    value={fmtM(walletAdsMonth)} color={COLORS.gold} />
                <Row2 label={`${t('adminStatsScreen.platform.biddingThisMonth')} (MXN)`}       value={fmtM(walletBidsMonth)} color="#A78BFA" />
                <Row2 label={`${t('adminStatsScreen.platform.recoThisMonth')} (MXN)`}     value={fmtM(walletRecMonth)} color="#FCD34D" />
                <Row2 label={`${t('adminStatsScreen.platform.totalIncomeMonth')} (MXN)`}    value={fmtM(walletTotalMonth)} color={COLORS.green} />
                <Row2 label={t('adminStatsScreen.platform.pendingReservations')}    value={String(pending.length)} color={COLORS.orange} />
                <Row2 label={t('adminStatsScreen.platform.cancelledReservations')}    value={String(cancelled.length)} color={COLORS.red} />
                <Row2 label={t('adminStatsScreen.platform.totalReservations')}         value={String(reservations.length)} />
                {platformStats && <>
                  <Row2 label={t('adminStatsScreen.platform.expressRequests30d')}  value={String(platformStats.express_requests ?? 0)} color={COLORS.blue} />
                  <Row2 label={t('adminStatsScreen.platform.expressConversion')}         value={pct(platformStats.express_conversion ?? 0)}  color={COLORS.gold} />
                  <Row2 label={t('adminStatsScreen.platform.newClients30d')}      value={String(platformStats.new_clients ?? 0)}      color={COLORS.green} />
                  <Row2 label={t('adminStatsScreen.platform.newGroups30d')}        value={String(platformStats.new_groups ?? 0)}       color={COLORS.blue} />
                </>}
              </View>

              <View style={c.card}>
                <SectionTitle title={t('adminStatsScreen.platform.last6Months')} />
                <View style={{ flexDirection: 'row', gap: 16, marginBottom: 8 }}>
                  <View style={{ flexDirection: 'row', alignItems: 'center', gap: 5 }}>
                    <View style={{ width: 10, height: 10, borderRadius: 2, backgroundColor: COLORS.green }} />
                    <Text style={c.chartLegend}>{t('adminStatsScreen.platform.legendRevenue')}</Text>
                  </View>
                  <View style={{ flexDirection: 'row', alignItems: 'center', gap: 5 }}>
                    <View style={{ width: 10, height: 10, borderRadius: 2, backgroundColor: COLORS.orange }} />
                    <Text style={c.chartLegend}>{t('adminStatsScreen.platform.legendCommissions')}</Text>
                  </View>
                </View>
                <BarChartV data={fillChartData(revenueChart)} />
                <BarChartV data={fillChartData(commChart)} color={COLORS.orange} />
              </View>
            </View>
          )}

          {/* ══ TAB 1: USUARIOS ══ */}
          {activeTab === 1 && (
            <View>
              <View style={c.statsGrid}>
                <StatCard label={t('adminStatsScreen.users.statGroups')}    value={totalGroups}  color={COLORS.green} />
                <StatCard label={t('adminStatsScreen.users.statTalents')}  value={totalTalents} color={COLORS.blue} />
                <StatCard label={t('adminStatsScreen.users.statClients')}  value={totalClients} color={COLORS.orange} />
                <StatCard label={t('adminStatsScreen.users.statActive')}   value={activeGroups} sub={t('adminStatsScreen.users.statActiveSub')} color={COLORS.green} />
              </View>

              <View style={c.card}>
                <SectionTitle title={t('adminStatsScreen.users.newRegistrations')} />
                <Row2 label={t('adminStatsScreen.users.newUsersAllRoles')} value={String(newProfilesThisMonth)} color={COLORS.green} />
                <Row2 label={t('adminStatsScreen.users.newGroups')}                     value={String(newGroupsThisMonth)} color={COLORS.blue} />
              </View>

              <View style={c.card}>
                <SectionTitle title={t('adminStatsScreen.users.distribution')} />
                <View style={{ marginBottom: 10 }}>
                  <View style={c.row2}><Text style={c.row2Label}>{t('adminStatsScreen.users.clients')}</Text><Text style={[c.row2Val, { color: COLORS.orange }]}>{totalClients}</Text></View>
                  <ProgressBar value={totalClients} max={profiles.length || 1} color={COLORS.orange} />
                </View>
                <View style={{ marginBottom: 10 }}>
                  <View style={c.row2}><Text style={c.row2Label}>{t('adminStatsScreen.users.talents')}</Text><Text style={[c.row2Val, { color: COLORS.blue }]}>{totalTalents}</Text></View>
                  <ProgressBar value={totalTalents} max={profiles.length || 1} color={COLORS.blue} />
                </View>
                <View style={{ marginBottom: 10 }}>
                  <View style={c.row2}><Text style={c.row2Label}>{t('adminStatsScreen.users.groupOwners')}</Text><Text style={[c.row2Val, { color: COLORS.green }]}>{totalGroupP}</Text></View>
                  <ProgressBar value={totalGroupP} max={profiles.length || 1} color={COLORS.green} />
                </View>
              </View>

              {loyaltyMetrics && (
                <View style={c.card}>
                  <SectionTitle title={t('adminStatsScreen.users.loyalty')} />
                  <Row2 label={t('adminStatsScreen.users.loyaltyClients')}    value={String(loyaltyMetrics.total_loyalty_clients ?? 0)} color={COLORS.green} />
                  <Row2 label={t('adminStatsScreen.users.silver')}               value={String(loyaltyMetrics.silver_clients ?? 0)} />
                  <Row2 label={t('adminStatsScreen.users.gold')}                 value={String(loyaltyMetrics.gold_clients ?? 0)} color={COLORS.gold} />
                  <Row2 label={t('adminStatsScreen.users.vip')}                 value={String(loyaltyMetrics.vip_clients ?? 0)} color="#A78BFA" />
                  <Row2 label={t('adminStatsScreen.users.avgEventsPerClient')} value={Number(loyaltyMetrics.avg_events_per_client ?? 0).toFixed(1)} />
                  <Row2 label={t('adminStatsScreen.users.repeatClientsPct')}  value={pct(Number(loyaltyMetrics.repeat_rate_pct ?? 0))} color={COLORS.blue} />
                  <Row2 label={t('adminStatsScreen.users.pointsAwarded30d')}  value={String(loyaltyMetrics.points_awarded_period ?? 0)} />
                  <Row2 label={t('adminStatsScreen.users.goldVipRevenue')}       value={pct(Number(loyaltyMetrics.top_tier_revenue_pct ?? 0))} color={COLORS.gold} />
                </View>
              )}
            </View>
          )}

          {/* ══ TAB 2: COMERCIAL ══ */}
          {activeTab === 2 && (
            <View>
              <View style={c.card}>
                <SectionTitle title="Cotizaciones globales" />
                <Row2 label="Total enviadas"     value={String(quotes.length)} />
                <Row2 label="Respondidas"        value={String(quotesRespondedTotal.length)} />
                <Row2 label="Aceptadas"          value={String(quotesAcceptedTotal.length)} color={COLORS.green} />
                <Row2 label="% Conversión global" value={pct(globalConvRate)} color={globalConvRate >= 50 ? COLORS.green : COLORS.orange} />
              </View>

              <View style={c.card}>
                <SectionTitle title="Promedio por evento" />
                {/* Denominador = reservas EN PESOS, no `completed` entero:
                    dividir pesos entre reservas en dólares daba un promedio falso. */}
                <Row2 label="Ingreso promedio por evento (MXN)" value={fmtM(avgRevenueMxn)} />
                <Row2 label="Comisión promedio (MXN)" value={fmtM(avgCommissionMxn)} color={COLORS.orange} />
                {completedUsd.length > 0 && (
                  <>
                    <Row2 label="🇺🇸 Ingreso promedio por evento" value={fmtU(avgRevenueUsd)} />
                    <Row2 label="🇺🇸 Comisión promedio" value={fmtU(avgCommissionUsd)} color={COLORS.orange} />
                  </>
                )}
                <Row2 label="Total eventos completados" value={String(completed.length)} />
              </View>

              {topCities.length > 0 && (
                <View style={c.card}>
                  <SectionTitle title="Ciudades con más eventos" />
                  {topCities.map((item: any, i: number) => (
                    <View key={i} style={{ marginBottom: 10 }}>
                      <View style={c.row2}>
                        <Text style={c.row2Label}>📍 {item.city}</Text>
                        <Text style={c.row2Val}>{item.event_count} eventos</Text>
                      </View>
                      <ProgressBar value={Number(item.event_count)} max={Number(maxCityCount)} />
                    </View>
                  ))}
                </View>
              )}
            </View>
          )}

          {/* ══ TAB 3: FINANZAS ══ */}
          {activeTab === 3 && (
            <View>

              {/* ── 0. Alertas inteligentes ── */}
              {alerts.length > 0 && (
                <View style={c.alertsCard}>
                  {alerts.map((a, i) => (
                    <View key={i} style={[c.alertRow, { borderLeftColor: a.color }]}>
                      <Text style={c.alertIcon}>{a.icon}</Text>
                      <Text style={[c.alertText, { color: a.color }]}>{a.text}</Text>
                    </View>
                  ))}
                </View>
              )}

              {/* ── 1. KPIs principales ── */}
              <View style={c.statsGrid}>
                <StatCard label="💰 Ingresos hoy (MXN)"  value={fmtM(walletToday)}      color={COLORS.green} />
                <StatCard label="📈 Ingresos mes (MXN)"   value={fmtM(walletTotalMonth)} color={COLORS.blue} />
                {/* El subtítulo avisa de la existencia de USD solo cuando lo
                    hay — mismo criterio que FinancialScreen:1249. Sin dólares,
                    la tarjeta se ve idéntica a antes. */}
                <StatCard label="💵 Ganancia neta total" value={fmtM(walletTotal)}      color={COLORS.green}
                  sub={walletTotalUsd > 0 ? 'MXN · USD aparte' : 'Eventos+Ads+Bids+Reco+Regalos'} wide />
                <StatCard label="🚀 Proyección mes"     value={fmtM(walletProjection)} color={COLORS.gold} wide />
              </View>

              {/* ── 1b. Ganancia neta — solo desglose, sin repetir el total ── */}
              <View style={c.card}>
                <SectionTitle title="💵 Desglose ganancia neta" />
                {/* Sin tasa en la etiqueta, y la decisión envejeció bien: la
                    comisión real es variable y ahora encima es POR MONEDA. La
                    define pricing_config, que hoy tiene MXN al 15% y USD y CAD
                    al 20%, sobre el mayor entre esa tasa y el piso por hora,
                    con techo. Cualquier porcentaje fijo aquí mentiría en al
                    menos una moneda. El «8%» que decía antes venía del modelo
                    de sql/60, tres modelos atrás. */}
                <Row2 label="Eventos (comisión)"     value={fmtM(walletEvents)}      color={COLORS.green} />
                <Row2 label="Publicidad"              value={fmtM(walletAds)}         color={COLORS.gold} />
                <Row2 label="Bidding"                 value={fmtM(walletBids)}        color="#A78BFA" />
                <Row2 label="⭐ Recomendaciones"      value={fmtM(walletRec)}         color="#FCD34D" />
                {/* Regalos: solo flujo vigente (gift_id presente). */}
                <Row2 label="🎁 Regalos"              value={fmtM(walletGifts)}       color={COLORS.green} />
                <View style={{ borderTopWidth: 1, borderTopColor: COLORS.border, marginTop: 8, paddingTop: 8 }}>
                  <Row2 label="Este mes (total)"      value={fmtM(walletTotalMonth)}  color={COLORS.green} />
                </View>
              </View>

              {/* ── 1b-USD. Operación en dólares — SEPARADA, jamás sumada con
                     MXN. Solo aparece si existen movimientos en USD, así que
                     mientras no haya operación en dólares la pantalla se ve
                     exactamente igual que antes. Patrón de FinancialScreen:984. */}
              {walletTotalUsd > 0 && (
                <View style={c.card}>
                  <SectionTitle title="🇺🇸 Operación en USD (separada)" />
                  <Row2 label="Eventos (comisión)"  value={fmtU(walletEventsUsd)}      color={COLORS.green} />
                  {walletAdsUsd  > 0 && <Row2 label="Publicidad"         value={fmtU(walletAdsUsd)}  color={COLORS.gold} />}
                  {walletBidsUsd > 0 && <Row2 label="Bidding"            value={fmtU(walletBidsUsd)} color="#A78BFA" />}
                  {walletRecUsd  > 0 && <Row2 label="⭐ Recomendaciones" value={fmtU(walletRecUsd)}  color="#FCD34D" />}
                  {walletGiftsUsd > 0 && <Row2 label="🎁 Regalos"        value={fmtU(walletGiftsUsd)} color={COLORS.green} />}
                  <View style={{ borderTopWidth: 1, borderTopColor: COLORS.border, marginTop: 8, paddingTop: 8 }}>
                    <Row2 label="Hoy"              value={fmtU(walletTodayUsd)}       color={COLORS.green} />
                    <Row2 label="Este mes"         value={fmtU(walletTotalMonthUsd)}  color={COLORS.blue} />
                    <Row2 label="Acumulado"        value={fmtU(walletTotalUsd)}       color={COLORS.green} />
                    <Row2 label="Proyección mes"   value={fmtU(walletProjectionUsd)}  color={COLORS.gold} />
                  </View>
                </View>
              )}

              {/* ── 1b-OTRAS. Moneda fuera de MXN/USD. No debería existir: el
                     crédito aborta con cualquier otra (sql/648:368), pero la
                     columna no lo impide. Antes de separar monedas estas filas
                     se sumaban a los pesos; se muestran aquí para que ningún
                     movimiento quede fuera de la vista. */}
              {walletOther > 0 && (
                <View style={c.card}>
                  <SectionTitle title="⚠️ Movimientos con moneda no reconocida" />
                  <Row2 label="Importe (sin convertir)" value={fmt(walletOther)} color={COLORS.red} />
                  <Row2 label="Movimientos"             value={String(wtOther.length)} color={COLORS.red} />
                  <Row2 label="Monedas encontradas"
                    value={[...new Set(wtOther.map(curOf))].join(', ')} color={COLORS.orange} />
                </View>
              )}

              {/* ── 1b-LEGADO. Movimientos `commission` SIN `gift_id`: provienen
                     de flujos retirados (el anticipo del 50% de sql/135 y
                     credit_extra_hour_earnings de sql/352, hoy sin invocador
                     vivo). NO se suman a ningún total, a propósito: no se ha
                     demostrado que representen ingreso vigente. Se listan para
                     que su existencia sea visible y pueda decidirse qué hacer
                     con ellos. */}
              {walletLegacyComm > 0 && (
                <View style={c.card}>
                  <SectionTitle title="🗂️ Comisiones de flujos retirados (no sumadas)" />
                  <Row2 label="Importe"     value={fmt(walletLegacyComm)} color={COLORS.muted2} />
                  <Row2 label="Movimientos" value={String(wtLegacyComm.length)} color={COLORS.muted2} />
                  <Row2 label="Monedas"     value={[...new Set(wtLegacyComm.map(curOf))].join(', ')} color={COLORS.muted2} />
                </View>
              )}

              {/* ── 1c. Billetera plataforma — calculada desde wallet_transactions ── */}
              <View style={c.card}>
                <SectionTitle title="🏦 Billetera plataforma" />
                {/* Balance = SUM(wallet_transactions) — fuente de verdad, nunca $0 */}
                <Row2 label="Balance disponible (MXN)"   value={fmtM(walletTotal)}  color={COLORS.green} />
                <Row2 label="Ingresos hoy (MXN)"         value={fmtM(walletToday)}  color={COLORS.green} />
                <Row2 label="Ingresos esta semana (MXN)" value={fmtM(thisWeekTotal)} />
                {/* Solo movimientos admitidos: las filas `commission` de flujos
                    retirados se listan en su propia tarjeta, no aquí. */}
                <Row2 label="Total transacciones"        value={String(walletTx.filter(isCounted).length)} />
                {adminWallet && (
                  <Row2 label="DB balance MXN (tabla wallets)"
                    value={fmtM(Number(adminWallet.available_balance ?? 0))}
                    color={Math.abs(Number(adminWallet.available_balance ?? 0) - walletTotal) < 1
                      ? COLORS.green : COLORS.orange}
                  />
                )}
                {/* Saldo en dólares de la cartera del admin. Columna propia
                    (`available_balance_usd`), nunca sumada con la de pesos.
                    Solo se muestra si hay saldo, para no añadir ruido. */}
                {adminWallet && Number(adminWallet.available_balance_usd ?? 0) > 0 && (
                  <Row2 label="🇺🇸 DB balance USD (tabla wallets)"
                    value={fmtU(Number(adminWallet.available_balance_usd ?? 0))}
                    color={Math.abs(Number(adminWallet.available_balance_usd ?? 0) - walletTotalUsd) < 1
                      ? COLORS.green : COLORS.orange}
                  />
                )}
              </View>

              {/* ── 2. Ingresos por fuente ── */}
              <View style={c.card}>
                <SectionTitle title="Ingresos por fuente" />

                <Text style={c.sourceHeader}>📅 EVENTOS</Text>
                <Row2 label="Comisiones totales"    value={fmtM(walletEvents)}      color={COLORS.green} />
                <Row2 label="Comisiones este mes"   value={fmtM(walletEventsMonth)} color={COLORS.green} />
                <Row2 label="Ingresos brutos"       value={fmtM(totalRevenue)} />
                <Row2 label="Ticket promedio"
                  value={completed.length > 0 ? fmtM(Math.round(totalRevenue / completed.length)) : '—'} />

                <Text style={[c.sourceHeader, { marginTop: 14 }]}>📢 PUBLICIDAD</Text>
                <Row2 label="Total publicidad"      value={fmtM(walletAds)}      color={COLORS.gold} />
                <Row2 label="Publicidad este mes"   value={fmtM(walletAdsMonth)} color={COLORS.gold} />
                {Object.entries(adsByType).map(([type, amt]) => (
                  <Row2
                    key={type}
                    label={`  · ${type === 'banner_home' ? 'Banners home' : type === 'sponsored_group' ? 'Grupos destacados' : type === 'profile_ad' ? 'Anuncios perfil' : 'Otros'}`}
                    value={fmtM(amt)}
                    color={COLORS.muted2}
                  />
                ))}
                {walletAds === 0 && <Row2 label="  · Aún sin pagos confirmados de publicidad" value="$0" color={COLORS.muted} />}

                <Text style={[c.sourceHeader, { marginTop: 14 }]}>🔥 BIDDING</Text>
                <Row2 label="Total posicionamiento"  value={fmtM(walletBids)}      color="#A78BFA" />
                <Row2 label="Bidding este mes"        value={fmtM(walletBidsMonth)} color="#A78BFA" />
                {walletBids === 0 && <Row2 label="  · Aún sin pagos de bidding" value="$0" color={COLORS.muted} />}

                <Text style={[c.sourceHeader, { marginTop: 14 }]}>⭐ RECOMENDACIONES</Text>
                <Row2 label="Total recomendaciones"   value={fmtM(walletRec)}      color="#FCD34D" />
                <Row2 label="Recomendaciones este mes" value={fmtM(walletRecMonth)} color="#FCD34D" />
                <Row2 label="  · Transacciones"       value={String(wtRec.length)} color={COLORS.muted2} />
                {walletRec === 0 && <Row2 label="  · Aún sin recomendaciones pagadas" value="$0" color={COLORS.muted} />}
              </View>

              {/* ── 2b. Top grupos por ingresos ── */}
              <View style={c.card}>
                <SectionTitle title="🏆 Top grupos que más pagan" />
                {topPayingGroups.length === 0 ? (
                  <Text style={c.emptyTxt}>Sin datos aún</Text>
                ) : topPayingGroups.map((g, i) => {
                  const medals = ['🥇', '🥈', '🥉', '#4', '#5'];
                  return (
                    <View key={g.id} style={c.rankRow}>
                      <Text style={c.rankMedal}>{medals[i]}</Text>
                      <View style={{ flex: 1 }}>
                        <Text style={c.rankLabel} numberOfLines={1}>{g.name}</Text>
                        <View style={{ flexDirection: 'row', gap: 8, marginTop: 2 }}>
                          {g.ads  > 0 && <Text style={[c.cityMeta, { color: COLORS.gold }]}>Ads {fmtM(g.ads)}</Text>}
                          {g.bids > 0 && <Text style={[c.cityMeta, { color: '#A78BFA' }]}>Bid {fmtM(g.bids)}</Text>}
                          {(g as any).recs > 0 && <Text style={[c.cityMeta, { color: '#FCD34D' }]}>Reco. {fmtM((g as any).recs)}</Text>}
                        </View>
                      </View>
                      <Text style={c.rankVal}>{fmtM(g.total)}</Text>
                    </View>
                  );
                })}
              </View>

              {/* ── 3. Ingresos por ciudad ── */}
              <View style={c.card}>
                <SectionTitle title="Ingresos por ciudad" />
                {cityRanking.length === 0 ? (
                  <Text style={c.emptyTxt}>Sin datos de ciudad disponibles</Text>
                ) : cityRanking.map((item, i) => (
                  <View key={i} style={{ marginBottom: 12 }}>
                    <View style={c.row2}>
                      <Text style={c.row2Label}>📍 {item.city}</Text>
                      <Text style={[c.row2Val, { color: COLORS.green }]}>{fmtM(item.total)}</Text>
                    </View>
                    <View style={{ flexDirection: 'row', gap: 8, marginTop: 3, flexWrap: 'wrap' }}>
                      <Text style={c.cityMeta}>{item.events} eventos · {fmtM(item.commission)}</Text>
                      {/* Comisión en dólares de esa ciudad, aparte y con su
                          propio prefijo: nunca entra en `item.total` (MXN). */}
                      {item.commissionUsd > 0 && <Text style={[c.cityMeta, { color: COLORS.green }]}>· 🇺🇸 {fmtU(item.commissionUsd)}</Text>}
                      {/* «incl.» a propósito: los regalos YA están dentro de la
                          comisión de arriba. Es desglose, no un sumando más —a
                          diferencia de Ads/Bid/Reco, que sí son fuentes aparte. */}
                      {item.gifts    > 0 && <Text style={[c.cityMeta, { color: COLORS.green }]}>· 🎁 incl. {fmtM(item.gifts)}</Text>}
                      {item.giftsUsd > 0 && <Text style={[c.cityMeta, { color: COLORS.green }]}>· 🎁 incl. {fmtU(item.giftsUsd)}</Text>}
                      {item.ads  > 0 && <Text style={[c.cityMeta, { color: COLORS.gold }]}>· Ads {fmtM(item.ads)}</Text>}
                      {item.bids > 0 && <Text style={[c.cityMeta, { color: '#A78BFA' }]}>· Bid {fmtM(item.bids)}</Text>}
                      {(item as any).recs > 0 && <Text style={[c.cityMeta, { color: '#FCD34D' }]}>· Reco. {fmtM((item as any).recs)}</Text>}
                    </View>
                    <ProgressBar value={item.total} max={maxCityIncome} />
                  </View>
                ))}
              </View>

              {/* ── 4. Eventos (negocio) ── */}
              <View style={c.card}>
                <SectionTitle title="Eventos" />
                <Row2 label="Completados"          value={String(completed.length)} color={COLORS.green} />
                <Row2 label="Activos ahora"        value={String(reservations.filter(r => r.status === 'in_progress').length)} color={COLORS.blue} />
                <Row2 label="Cancelados / rechazados" value={String(cancelled.length)} color={COLORS.red} />
                <Row2 label="Pendientes de pago"   value={String(pending.length)} color={COLORS.orange} />
                <Row2 label="Ingresos brutos este mes (MXN)" value={fmtM(revenueThisMonth)} />
                {revenueThisMonthUsd > 0 && (
                  <Row2 label="🇺🇸 Ingresos brutos este mes" value={fmtU(revenueThisMonthUsd)} />
                )}
              </View>

              {/* ── 5. Conversión ── */}
              <View style={c.card}>
                <SectionTitle title="Conversión" />
                <Row2 label="% Cotizaciones → eventos" value={pct(globalConvRate)} color={globalConvRate >= 50 ? COLORS.green : COLORS.orange} />
                {platformStats && <>
                  <Row2 label="Conversión express"     value={pct(platformStats.express_conversion ?? 0)} color={COLORS.gold} />
                  <Row2 label="Nuevos clientes (30d)"  value={String(platformStats.new_clients ?? 0)} color={COLORS.green} />
                  <Row2 label="Nuevos grupos (30d)"    value={String(platformStats.new_groups ?? 0)} color={COLORS.blue} />
                </>}
              </View>

              {/* ── 6. Gráficas ── */}
              <View style={c.card}>
                <SectionTitle title="Tendencia últimos 6 meses" />
                <View style={{ flexDirection: 'row', gap: 16, marginBottom: 8 }}>
                  <View style={{ flexDirection: 'row', alignItems: 'center', gap: 5 }}>
                    <View style={{ width: 10, height: 10, borderRadius: 2, backgroundColor: COLORS.green }} />
                    <Text style={c.chartLegend}>Ingresos totales</Text>
                  </View>
                  <View style={{ flexDirection: 'row', alignItems: 'center', gap: 5 }}>
                    <View style={{ width: 10, height: 10, borderRadius: 2, backgroundColor: COLORS.orange }} />
                    <Text style={c.chartLegend}>Comisiones</Text>
                  </View>
                </View>
                <BarChartV data={fillChartData(revenueChart)} />
                <BarChartV data={fillChartData(commChart)} color={COLORS.orange} />
              </View>

            </View>
          )}

          {/* ══ TAB 4: RIESGO ══ */}
          {activeTab === 4 && (
            <View>
              {riskGroups.length > 0 ? (
                <View style={c.card}>
                  <SectionTitle title="Grupos con más cancelaciones" />
                  {riskGroups.map((g: any, i: number) => (
                    <View key={i} style={c.rankRow}>
                      <View style={[c.riskBadge, { backgroundColor: i === 0 ? 'rgba(239,83,80,0.15)' : 'rgba(255,152,0,0.1)' }]}>
                        <AlertTriangle size={12} color={i === 0 ? COLORS.red : COLORS.orange} />
                      </View>
                      <View style={{ flex: 1 }}>
                        <Text style={c.rankLabel}>{g.group_name}</Text>
                      </View>
                      <Text style={[c.rankVal, { color: COLORS.red }]}>{g.cancellation_count} cancel.</Text>
                    </View>
                  ))}
                </View>
              ) : (
                <View style={c.card}>
                  <Text style={c.emptyTxt}>Sin grupos con cancelaciones registradas 🎉</Text>
                </View>
              )}

              <View style={c.card}>
                <SectionTitle title="Resumen de riesgo" />
                <Row2 label="Total cancelaciones / rechazos" value={String(cancelled.length)} color={COLORS.red} />
                <Row2 label="% Tasa cancelación global"
                  value={pct(reservations.length > 0 ? (cancelled.length / reservations.length) * 100 : 0)}
                  color={COLORS.orange}
                />
                <Row2 label="Eventos actualmente activos"    value={String(reservations.filter(r => r.status === 'in_progress').length)} color={COLORS.green} />
                <Row2 label="Reservas totales"               value={String(reservations.length)} />
              </View>
            </View>
          )}

          {/* ══ TAB 5: INTELIGENCIA ══ */}
          {activeTab === 5 && (
            <View>
              {/* 🌎 Filtro de los tops: mejores de todo un país o de un estado
                  (los estados se ELIGEN de la lista, no se escriben) */}
              <View style={c.card}>
                <SectionTitle title="Ver los mejores de…" />
                <CountryTabs value={topCountry} onChange={co => { setTopCountry(co); setTopState(''); }} />
                <StatePicker
                  country={topCountry}
                  value={topState || null}
                  onChange={st => setTopState(st ?? '')}
                />
              </View>

              {topGroups.length > 0 && (
                <View style={c.card}>
                  <SectionTitle title="Top grupos por ingresos" />
                  {topGroups.map((g: any, i: number) => (
                    <RankRow
                      key={i}
                      rank={i + 1}
                      label={g.group_name}
                      sub={`${g.event_count} eventos · ${g.group_state ?? '—'} · ${g.group_country ?? ''}`}
                      value={fmtM(Number(g.total_earnings))}
                    />
                  ))}
                </View>
              )}

              <View style={c.card}>
                <SectionTitle title="Top grupos por rating" />
                {topRating.map((g: any, i: number) => (
                  <RankRow
                    key={i}
                    rank={i + 1}
                    label={g.group_name}
                    sub={`${g.total_reviews} reseñas · ${g.group_state ?? '—'} · ${g.group_country ?? ''}`}
                    value={`★ ${Number(g.rating).toFixed(1)}`}
                  />
                ))}
                {topRating.length === 0 && (
                  <Text style={c.emptyTxt}>Sin ratings en este filtro aún</Text>
                )}
              </View>

              {topCities.length > 0 && (
                <View style={c.card}>
                  <SectionTitle title="Eventos por ciudad" />
                  {topCities.map((item: any, i: number) => (
                    <RankRow
                      key={i}
                      rank={i + 1}
                      label={item.city}
                      value={`${item.event_count} eventos`}
                    />
                  ))}
                </View>
              )}

              {marketGaps.length > 0 && (
                <View style={c.card}>
                  <SectionTitle title="Oportunidades de mercado" />
                  {marketGaps.map((gap: any, i: number) => {
                    const levelColor: Record<string, string> = {
                      sin_grupos: COLORS.red,
                      critica:    COLORS.red,
                      alta:       COLORS.orange,
                      moderada:   COLORS.gold,
                    };
                    const col = levelColor[gap.gap_level] ?? COLORS.muted2;
                    return (
                      <View key={i} style={c.rankRow}>
                        <View style={{ flex: 1 }}>
                          <Text style={c.rankLabel}>{gap.city} · {gap.genre}</Text>
                          <Text style={c.rankSub}>{gap.demand_count} solicitudes · {gap.supply_count} grupos</Text>
                        </View>
                        <Text style={[c.rankVal, { color: col, fontSize: 11 }]}>{gap.gap_level.replace('_', ' ')}</Text>
                      </View>
                    );
                  })}
                </View>
              )}

              <View style={c.card}>
                <SectionTitle title="KPIs estratégicos" />
                <Row2 label="Promedio eventos / grupo activo"
                  value={activeGroups > 0 ? String(Math.round(completed.length / activeGroups)) : '—'}
                />
                <Row2 label="% Grupos activos"
                  value={pct(totalGroups > 0 ? (activeGroups / totalGroups) * 100 : 0)}
                  color={COLORS.green}
                />
                {/* Mismo criterio: cada promedio con su moneda y su denominador. */}
                <Row2 label="Ingreso promedio por evento (MXN)" value={fmtM(avgRevenueMxn)} />
                <Row2 label="Comisión promedio (MXN)"           value={fmtM(avgCommissionMxn)} />
                {completedUsd.length > 0 && (
                  <>
                    <Row2 label="🇺🇸 Ingreso promedio por evento" value={fmtU(avgRevenueUsd)} />
                    <Row2 label="🇺🇸 Comisión promedio"           value={fmtU(avgCommissionUsd)} />
                  </>
                )}
              </View>
            </View>
          )}

          <View style={{ height: 40 }} />
        </ScrollView>
      )}
    </View>
  );
}

// ─── Styles ───────────────────────────────────────────────────────────────────

const c = StyleSheet.create({
  root:   { flex: 1, backgroundColor: COLORS.bg },
  header: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    paddingHorizontal: SPACING.xl, paddingVertical: 12,
    borderBottomWidth: 1, borderBottomColor: COLORS.border,
  },
  backBtn: {
    width: 40, height: 40, borderRadius: 12,
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
  },
  headerTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 17, color: COLORS.text },
  center:      { flex: 1, alignItems: 'center', justifyContent: 'center' },
  scroll:      { padding: SPACING.xl, gap: 16 },

  // flexGrow:0 + altura fija: un ScrollView horizontal dentro de una columna
  // flex se colapsa a altura ~0 y los botones "desaparecen" (fix 2026-07-18)
  tabBar:        { borderBottomWidth: 1, borderBottomColor: COLORS.border, flexGrow: 0, height: 48 },
  tabBarContent: { paddingHorizontal: SPACING.xl, gap: 2, alignItems: 'center' },
  tab:           { flexDirection: 'row', alignItems: 'center', gap: 5, paddingHorizontal: 14, paddingVertical: 14 },
  tabActive:     { borderBottomWidth: 2, borderBottomColor: COLORS.green },
  tabText:       { fontFamily: FONTS.bodyMedium, fontSize: 12, color: COLORS.muted2 },
  tabTextActive: { color: COLORS.green },

  card: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.xl,
    borderWidth: 1, borderColor: COLORS.border, padding: SPACING.lg,
  },
  statsGrid: { flexDirection: 'row', gap: 12, flexWrap: 'wrap' },
  statCard: {
    flex: 1, minWidth: '45%', backgroundColor: COLORS.card, borderRadius: RADIUS.xl,
    borderWidth: 1, borderColor: COLORS.border, padding: SPACING.lg,
    alignItems: 'center',
  },
  statVal:   { fontFamily: FONTS.title, fontSize: 20, color: COLORS.green, marginBottom: 4, textAlign: 'center' },
  statLabel: { fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.muted2, textAlign: 'center' },
  statSub:   { fontFamily: FONTS.body, fontSize: 10, color: COLORS.muted, marginTop: 2 },

  sectionTitle: {
    fontFamily: FONTS.bodySemiBold, fontSize: 11, color: COLORS.muted2,
    textTransform: 'uppercase', letterSpacing: 1, marginBottom: 14,
  },
  row2:      { flexDirection: 'row', justifyContent: 'space-between', paddingVertical: 7, borderBottomWidth: 1, borderBottomColor: COLORS.border },
  row2Label: { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2 },
  row2Val:   { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.text },

  progressBg:   { height: 6, backgroundColor: COLORS.border, borderRadius: 3, overflow: 'hidden', marginTop: 4 },
  progressFill: { height: '100%', borderRadius: 3 },

  chartRow:  { flexDirection: 'row', alignItems: 'flex-end', height: 90, gap: 4, paddingTop: 10 },
  chartBar:  { flex: 1, alignItems: 'center', justifyContent: 'flex-end', gap: 4 },
  chartFill: { width: '80%', borderRadius: 3 },
  chartVal:  { fontFamily: FONTS.body, fontSize: 8, color: COLORS.muted, textAlign: 'center' },
  chartLabel:  { fontFamily: FONTS.body, fontSize: 9, color: COLORS.muted2 },
  chartLegend: { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted2 },

  rankRow:   { flexDirection: 'row', alignItems: 'center', gap: 12, paddingVertical: 8, borderBottomWidth: 1, borderBottomColor: COLORS.border },
  rankMedal: { fontSize: 18, width: 28, textAlign: 'center' },
  rankLabel: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.text },
  rankSub:   { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted2 },
  rankVal:   { fontFamily: FONTS.title, fontSize: 14, color: COLORS.green },

  riskBadge: { width: 28, height: 28, borderRadius: 8, alignItems: 'center', justifyContent: 'center' },
  emptyTxt:  { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted, textAlign: 'center', paddingVertical: 20 },
  topStateInput: {
    marginTop: 10, backgroundColor: COLORS.card2, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 12, paddingVertical: 8,
    fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.text,
  },
  sourceHeader: { fontFamily: FONTS.bodySemiBold, fontSize: 11, color: COLORS.muted2, textTransform: 'uppercase' as const, letterSpacing: 0.8, marginTop: 4, marginBottom: 6 },
  cityMeta: { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted2 },
  alertsCard: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.xl,
    borderWidth: 1, borderColor: COLORS.border,
    padding: SPACING.lg, gap: 8,
  },
  alertRow: {
    flexDirection: 'row', alignItems: 'center', gap: 8,
    borderLeftWidth: 3, paddingLeft: 10, paddingVertical: 4,
  },
  alertIcon: { fontSize: 16 },
  alertText: { fontFamily: FONTS.bodyMedium, fontSize: 13, flex: 1 },
});
