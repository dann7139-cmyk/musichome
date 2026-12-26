/**
 * GroupStatsScreen — Estadísticas avanzadas del grupo.
 * 5 tabs: Resumen · Finanzas · Comercial · Reputación · Zona
 */
import React, { useRef, useState } from 'react';
import {
  ActivityIndicator,
  Pressable,
  RefreshControl,
  ScrollView,
  StyleSheet,
  Text,
  View,
} from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import {
  ArrowLeft, BarChart2, DollarSign, MapPin, Star, TrendingUp,
} from 'lucide-react-native';
import { useFocusEffect } from '@react-navigation/native';
import { loadGroupBookings } from '../../utils/loadGroupBookings';
import { groupRevenue, groupMoney, localDay } from '../../utils/groupStats';
import { supabase } from '../../config/supabase';
import { COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';

// ─── Helpers ─────────────────────────────────────────────────────────────────

function fmt(n: number) {
  return n.toLocaleString('es-MX', { minimumFractionDigits: 0, maximumFractionDigits: 0 });
}
function pct(n: number) {
  return `${Math.round(n)}%`;
}

// ─── Sub-components ───────────────────────────────────────────────────────────

function StatCard({ label, value, sub, color = COLORS.green }: any) {
  return (
    <View style={c.statCard}>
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
  const pct = max > 0 ? Math.min(100, (value / max) * 100) : 0;
  return (
    <View style={c.progressBg}>
      <View style={[c.progressFill, { width: `${pct}%` as any, backgroundColor: color }]} />
    </View>
  );
}

function BarChartV({ data }: { data: { label: string; value: number }[] }) {
  const max     = Math.max(...data.map(d => d.value), 1);
  const lastIdx = data.length - 1;
  return (
    <View style={c.chartRow}>
      {data.map((d, i) => {
        const isCurrent = i === lastIdx;
        const barColor  = isCurrent ? COLORS.green : '#2e2e2e';
        const valColor  = isCurrent ? COLORS.green : COLORS.muted;
        const lblColor  = isCurrent ? COLORS.green : COLORS.muted2;
        return (
          <View key={i} style={c.chartBar}>
            <Text style={[c.chartVal, { color: valColor }]}>
              {d.value > 0 ? `$${d.value >= 1000 ? `${(d.value / 1000).toFixed(0)}k` : d.value}` : ''}
            </Text>
            <View style={[c.chartFill, { height: Math.max(4, (d.value / max) * 60), backgroundColor: barColor }]} />
            <Text style={[c.chartLabel, { color: lblColor }]}>{d.label}</Text>
          </View>
        );
      })}
    </View>
  );
}

function RankRow({ rank, label, value, sub }: any) {
  return (
    <View style={c.rankRow}>
      <Text style={c.rankNum}>{rank}</Text>
      <View style={{ flex: 1 }}>
        <Text style={c.rankLabel}>{label}</Text>
        {sub ? <Text style={c.rankSub}>{sub}</Text> : null}
      </View>
      <Text style={c.rankVal}>{value}</Text>
    </View>
  );
}

// ─── TABS ─────────────────────────────────────────────────────────────────────

const TABS = [
  { label: 'Resumen',    icon: BarChart2 },
  { label: 'Finanzas',   icon: DollarSign },
  { label: 'Comercial',  icon: TrendingUp },
  { label: 'Reputación', icon: Star },
  { label: 'Zona',       icon: MapPin },
];

// ─── Screen ───────────────────────────────────────────────────────────────────

export default function GroupStatsScreen({ navigation }: any) {
  const [activeTab, setActiveTab] = useState(0);
  const [loading,   setLoading]   = useState(true);
  const [refreshing, setRefreshing] = useState(false);

  // ── Data states ──────────────────────────────────────────────────────────
  const [reservations, setReservations] = useState<any[]>([]);
  const [quotes,       setQuotes]       = useState<any[]>([]);
  const [group,        setGroup]        = useState<any>(null);
  const [failed, setFailed] = useState(false);
  const revision = useRef(0);
  const loadAll = React.useCallback(async (refresh = false) => {
    const ticket = ++revision.current;
    setRefreshing(refresh);
    setLoading(!refresh);
    setFailed(false);
    try {
      const { data: grp, error } = await supabase.rpc('get_my_group').maybeSingle();
      if (error || !(grp as any)?.id) throw new Error('group');
      const groupId = (grp as any).id;
      async function readQuotes() {
        const rows: any[] = [];
        while (ticket === revision.current) {
          const result = await supabase.from('quotes').select('status,event_date').eq('group_id', groupId)
            .order('id').range(rows.length, rows.length + 499);
          if (result.error || !result.data) throw new Error('quotes');
          rows.push(...result.data);
          if (result.data.length < 500) break;
        }
        return rows;
      }
      const [bookings, requests] = await Promise.all([
        loadGroupBookings(groupId),
        readQuotes(),
      ]);
      if (ticket !== revision.current) return;
      setReservations(bookings);
      setQuotes(requests);
      setGroup(grp);
    } catch {
      if (ticket === revision.current) setFailed(true);
    } finally {
      if (ticket === revision.current) { setLoading(false); setRefreshing(false); }
    }
  }, []);
  useFocusEffect(React.useCallback(() => {
    void loadAll();
    return () => { revision.current++; };
  }, [loadAll]));
  const onRefresh = () => loadAll(true);
  const now = new Date();
  const today = localDay(now);
  const month = today.slice(0, 7);
  const revenue = groupRevenue(reservations, now);
  const completed = reservations.filter(r => r.status === 'completed');
  const completedThisMonth = completed.filter(r => r.event_date?.startsWith(month));
  const upcoming = reservations.filter(r => r.status === 'confirmed' && r.event_date >= today)
    .sort((a, b) => (a.event_date + (a.event_time || '99')).localeCompare(b.event_date + (b.event_time || '99')));
  const pending = quotes.filter(q => q.status === 'pending' && q.event_date >= today);

  const totalRes         = reservations.length;
  const acceptedCount    = reservations.filter(r => ['accepted','confirmed','in_progress','completed'].includes(r.status)).length;
  const cancelledCount   = reservations.filter(r => r.status === 'cancelled').length;
  const acceptanceRate   = totalRes > 0 ? (acceptedCount / totalRes) * 100 : 0;
  const cancellationRate = totalRes > 0 ? (cancelledCount / totalRes) * 100 : 0;

  const quotesResponded = quotes.filter(q => ['quoted', 'accepted', 'rejected'].includes(q.status));
  const quotesAccepted = quotes.filter(q => q.status === 'accepted');
  const convRate = quotes.length ? quotesAccepted.length / quotes.length * 100 : 0;

  // Most popular hour
  const hourCounts: Record<string, number> = {};
  completed.forEach(r => {
    if (r.event_time) {
      const h = r.event_time.split(':')[0];
      hourCounts[h] = (hourCounts[h] ?? 0) + 1;
    }
  });
  const topHour = Object.entries(hourCounts).sort((a, b) => b[1] - a[1])[0];
  const topHourLabel = topHour ? `${topHour[0]}:00 hrs` : 'Sin datos';

  // Most popular day
  const dayNames = ['Dom', 'Lun', 'Mar', 'Mié', 'Jue', 'Vie', 'Sáb'];
  const dayCounts: Record<string, number> = {};
  completed.forEach(r => {
    if (r.event_date) {
      const d = dayNames[new Date(r.event_date + 'T12:00:00').getDay()];
      dayCounts[d] = (dayCounts[d] ?? 0) + 1;
    }
  });
  const topDay = Object.entries(dayCounts).sort((a, b) => b[1] - a[1])[0]?.[0] ?? 'Sin datos';

  // Zone: top locations — desde event_city (la columna real del booking;
  // antes se parseaba r.address, que NUNCA venía en el select → siempre vacío)
  const cityCounts: Record<string, number> = {};
  reservations.filter(r => r.status === 'completed').forEach(r => {
    const city = (r.event_city ?? '').trim();
    if (city) cityCounts[city] = (cityCounts[city] ?? 0) + 1;
  });
  const topCities = Object.entries(cityCounts)
    .sort((a, b) => b[1] - a[1])
    .slice(0, 5)
    .map(([city, count]) => ({ city, count }));

  const maxCityCount = topCities[0]?.count ?? 1;

  return (
    <View style={c.root}>
      <SafeAreaView edges={['top']} style={c.header}>
        <Pressable accessibilityLabel="Volver" style={c.backBtn} onPress={() => navigation.goBack()}>
          <ArrowLeft size={20} color={COLORS.text} />
        </Pressable>
        <Text style={c.headerTitle}>Estadísticas</Text>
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
            <Pressable key={i} accessibilityRole="tab" accessibilityState={{ selected: active }} style={[c.tab, active && c.tabActive]} onPress={() => setActiveTab(i)}>
              <Icon size={13} color={active ? COLORS.green : COLORS.muted2} />
              <Text style={[c.tabText, active && c.tabTextActive]}>{tab.label}</Text>
            </Pressable>
          );
        })}
      </ScrollView>

      {failed ? (
        <View style={c.center}>
          <Text style={c.emptyTxt}>No se pudieron cargar tus estadísticas.</Text>
          <Pressable onPress={() => loadAll()} style={c.card}><Text style={{color: COLORS.green}}>Reintentar</Text></Pressable>
        </View>
      ) : loading ? (
        <View style={c.center}>
          <ActivityIndicator size="large" color={COLORS.green} />
        </View>
      ) : (
        <ScrollView contentContainerStyle={c.scroll} showsVerticalScrollIndicator={false} refreshControl={<RefreshControl refreshing={refreshing} onRefresh={onRefresh} tintColor={COLORS.green} />}>

          {/* ══ TAB 0: RESUMEN ══ */}
          {activeTab === 0 && (
            <View style={{ gap: 14 }}>
              <View style={[c.card, { borderColor: COLORS.green }]}>
                <SectionTitle title={group?.name || 'Mi grupo'} />
                <Text style={c.heroTitle}>{now.toLocaleDateString('es-MX', { month: 'long', year: 'numeric' })}</Text>
                <Row2 label="Reservas completadas" value={String(completedThisMonth.length)} />
                {revenue.currencies.map(item => <Row2 key={item.code} label="Con pago completo" value={groupMoney(item.current, item.code)} color={COLORS.green} />)}
                <Text style={c.note}>Importes del grupo por fecha del evento. Consulta tu saldo en Billetera.</Text>
                {revenue.omitted > 0 && <Text style={c.note}>Importes parciales por datos incompletos · {revenue.omitted}</Text>}
              </View>
              <View style={c.statsGrid}>
                <Pressable accessibilityRole="button" style={c.statCard} onPress={() => navigation.navigate('GroupQuotes')}>
                  <Text style={[c.statVal, { color: COLORS.orange }]}>{pending.length}</Text>
                  <Text style={c.statLabel}>Por cotizar ›</Text>
                </Pressable>
                <Pressable accessibilityRole="button" style={c.statCard} onPress={() => navigation.navigate('GroupCalendar')}>
                  <Text style={c.statVal}>{upcoming.length}</Text>
                  <Text style={c.statLabel}>Confirmadas desde hoy ›</Text>
                </Pressable>
              </View>
              <View style={c.card}>
                <SectionTitle title="Próximas fechas confirmadas" />
                {!upcoming.length && <Text style={c.note}>Aquí aparecerán tus próximas reservas confirmadas.</Text>}
                {upcoming.slice(0, 3).map((r, i) => <Row2 key={i}
                  label={new Date(r.event_date + 'T12:00:00').toLocaleDateString('es-MX', { weekday: 'short', day: 'numeric', month: 'short' }) + ' · ' + (r.event_time?.slice(0, 5) || 'Sin hora')}
                  value={r.event_city || 'Sin ciudad'} />)}
              </View>
              <View style={c.card}>
                <SectionTitle title="Historial del grupo" />
                <Row2 label="Reservas completadas" value={String(completed.length)} />
                {revenue.currencies.map(item => <Row2 key={item.code} label="Importe con pago completo" value={groupMoney(item.amount, item.code)} />)}
              </View>
              <View style={c.card}>
                <SectionTitle title="Rendimiento general" />
                <Row2 label="Nivel actual" value={group?.nivel ?? '—'} color={COLORS.gold} />
                <Row2
                  label="Rating promedio"
                  value={(group?.average_rating ?? group?.rating) != null && Number(group?.average_rating ?? group?.rating) > 0
                    ? `★ ${Number(group?.average_rating ?? group?.rating).toFixed(1)}`
                    : 'Sin reseñas'}
                  color={COLORS.gold}
                />
                <Row2 label="Puntos de reputación" value={group?.reputation_points == null ? '—' : fmt(group.reputation_points)} color={COLORS.green} />
                <Row2 label="Tasa de aceptación" value={totalRes ? pct(acceptanceRate) : "—"} color={acceptanceRate >= 70 ? COLORS.green : COLORS.orange} />
                <Row2 label="Tasa de cancelación" value={totalRes ? pct(cancellationRate) : "—"} color={cancellationRate > 20 ? COLORS.red : COLORS.muted2} />
                <Row2 label="Reservas totales" value={String(totalRes)} />
                <Row2 label="Solicitudes recibidas" value={String(quotes.length)} />
              </View>
            </View>
          )}

          {/* ══ TAB 1: FINANZAS ══ */}
          {activeTab === 1 && (
            <View style={{ gap: 14 }}>
              <View style={c.card}>
                <SectionTitle title="Importes del grupo" />
                <Text style={c.note}>Solo reservas con pago completo, por fecha de evento. Los importes pueden seguir retenidos.</Text>
                <Row2 label="Con anticipo registrado, fuera del total" value={String(revenue.deposits)} />
                {revenue.omitted > 0 && <Row2 label="Fuera del total por datos incompletos" value={String(revenue.omitted)} />}
                {!revenue.currencies.length && <Text style={c.emptyTxt}>Sin importes completos para mostrar.</Text>}
              </View>
              {revenue.currencies.map(item => {
                const money = (n: number) => groupMoney(n, item.code);
                const best = item.chart.reduce((a, b) => a.value > b.value ? a : b);
                return <View key={item.code} style={c.card}>
                  <SectionTitle title={'Historial · ' + item.code} />
                  <Row2 label="Reservas pagadas" value={String(item.count)} />
                  <Row2 label="Importe total" value={money(item.amount)} color={COLORS.green} />
                  <Row2 label="Promedio por reserva" value={money(item.perBooking)} />
                  <Row2 label="Promedio por hora" value={item.perHour == null ? 'Faltan horas' : money(item.perHour)} />
                  <Text style={c.note}>Últimos seis meses · {item.code}</Text>
                  <BarChartV data={item.chart} />
                  <Row2 label="Mes anterior" value={money(item.chart[4].value)} />
                  <Row2 label="Mes en curso" value={money(item.current)} color={COLORS.green} />
                  {best.value > 0 && <Row2 label={'Mes más fuerte · ' + best.label} value={money(best.value)} color={COLORS.gold} />}
                </View>;
              })}
            </View>
          )}

          {/* ══ TAB 2: COMERCIAL ══ */}
          {activeTab === 2 && (
            <View style={{ gap: 14 }}>
              <View style={c.card}>
                <SectionTitle title="Cotizaciones" />
                <Row2 label="Solicitudes recibidas"   value={String(quotes.length)} />
                <Row2 label="Cotizadas, aceptadas o rechazadas"              value={String(quotesResponded.length)} />
                <Row2 label="Aceptadas por cliente"    value={String(quotesAccepted.length)} color={COLORS.green} />
                <Row2 label="Aceptadas sobre recibidas" value={quotes.length ? pct(convRate) : "—"} color={convRate >= 50 ? COLORS.green : COLORS.orange} />
              </View>

              <View style={c.card}>
                <SectionTitle title="Reservas completadas" />
                <Row2 label="Hora de inicio más frecuente"   value={topHourLabel} />
                <Row2 label="Día más frecuente"    value={topDay} color={COLORS.green} />
              </View>
            </View>
          )}

          {/* ══ TAB 3: REPUTACIÓN ══ */}
          {activeTab === 3 && (
            <View>
              {/* ⭐ average_rating es la columna que el trigger de reseñas SÍ
                  mantiene (groups.rating estaba congelada — fix sql/512) */}
              <View style={[c.card, c.ratingHero]}>
                <Text style={c.ratingBig}>
                  {(group?.average_rating ?? group?.rating) != null && Number(group?.average_rating ?? group?.rating) > 0
                    ? Number(group?.average_rating ?? group?.rating).toFixed(1) : '—'}
                </Text>
                <Text style={c.ratingStars}>
                  {(() => {
                    const rv = Number(group?.average_rating ?? group?.rating ?? 0);
                    return rv > 0
                      ? '★'.repeat(Math.round(rv)) + '☆'.repeat(5 - Math.round(rv))
                      : '☆☆☆☆☆';
                  })()}
                </Text>
                <Text style={c.ratingLabel}>Calificación promedio</Text>
              </View>

              <View style={c.card}>
                <SectionTitle title="Nivel y reputación" />
                <Row2 label="Nivel actual"           value={group?.nivel ?? '—'} color={COLORS.gold} />
                <Row2 label="Puntos acumulados"      value={group?.reputation_points == null ? '—' : fmt(group.reputation_points)} color={COLORS.green} />
                <Row2 label="Eventos completados"    value={String(completed.length)} color={COLORS.green} />
                <Row2 label="Eventos cancelados"     value={String(cancelledCount)} color={cancelledCount > 0 ? COLORS.red : COLORS.muted2} />
                <Row2 label="Ciudad base"            value={group?.city ?? 'No registrada'} />
              </View>

              <View style={c.card}>
                <SectionTitle title="Tasas de rendimiento" />
                <Text style={c.progressLabel}>Tasa de aceptación</Text>
                <ProgressBar value={acceptanceRate} max={100} color={acceptanceRate >= 70 ? COLORS.green : COLORS.orange} />
                <View style={c.row2}><Text style={c.row2Label} /><Text style={[c.row2Val, { color: COLORS.green }]}>{pct(acceptanceRate)}</Text></View>

                <Text style={[c.progressLabel, { marginTop: 12 }]}>Tasa de cancelación</Text>
                <ProgressBar value={cancellationRate} max={100} color={cancellationRate > 20 ? COLORS.red : COLORS.green} />
                <View style={c.row2}><Text style={c.row2Label} /><Text style={[c.row2Val, { color: cancellationRate > 20 ? COLORS.red : COLORS.muted2 }]}>{pct(cancellationRate)}</Text></View>
              </View>
            </View>
          )}

          {/* ══ TAB 4: ZONA ══ */}
          {activeTab === 4 && (
            <View style={{ gap: 14 }}>
              <View style={c.card}>
                <SectionTitle title="Zona base del grupo" />
                <Row2 label="Ciudad" value={group?.city ?? 'No registrada'} color={COLORS.green} />
                <Row2 label="País"   value={group?.country ?? 'Sin registrar'} />
              </View>

              <View style={c.card}>
                <SectionTitle title="Ubicaciones frecuentes" />
                {topCities.length === 0 ? (
                  <Text style={c.emptyTxt}>Sin eventos registrados aún</Text>
                ) : (
                  topCities.map((item, i) => (
                    <View key={i} style={{ marginBottom: 12 }}>
                      <View style={c.row2}>
                        <Text style={c.row2Label}>📍 {item.city}</Text>
                        <Text style={c.row2Val}>{item.count} eventos</Text>
                      </View>
                      <ProgressBar value={item.count} max={maxCityCount} />
                    </View>
                  ))
                )}
              </View>

              <View style={c.statsGrid}>
                <StatCard label="Total eventos"   value={completed.length}     sub="Completados" />
                <StatCard label="Ciudades"         value={Object.keys(cityCounts).length}     sub="Distintas" color={COLORS.blue} />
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
  heroTitle: { fontFamily: FONTS.title, color: COLORS.text, fontSize: 23, textTransform: 'capitalize' },
  note: { fontFamily: FONTS.body, color: COLORS.muted2, fontSize: 13, lineHeight: 19, marginVertical: 8 },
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
  center: { flex: 1, alignItems: 'center', justifyContent: 'center' },
  scroll: { padding: SPACING.xl, gap: 16 },

  // Tab bar
  tabBar:        { borderBottomWidth: 1, borderBottomColor: COLORS.border, maxHeight: 48 },
  tabBarContent: { paddingHorizontal: SPACING.xl, gap: 4, alignItems: 'center' },
  tab: {
    flexDirection: 'row', alignItems: 'center', gap: 5,
    paddingHorizontal: 14, paddingVertical: 12,
  },
  tabActive:     { borderBottomWidth: 2, borderBottomColor: COLORS.green },
  tabText:       { fontFamily: FONTS.bodyMedium, fontSize: 12, color: COLORS.muted2 },
  tabTextActive: { color: COLORS.green },

  // Cards
  card: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.xl,
    borderWidth: 1, borderColor: COLORS.border, padding: SPACING.lg,
  },
  statsGrid: { flexDirection: 'row', flexWrap: 'wrap', gap: 10 },
  statCard: {
    flexBasis: '48%', flexGrow: 1,
    backgroundColor: COLORS.card, borderRadius: RADIUS.xl,
    borderWidth: 1, borderColor: COLORS.border, padding: 14,
    alignItems: 'center',
  },
  statVal:   { fontFamily: FONTS.title, fontSize: 20, color: COLORS.green, marginBottom: 3 },
  statLabel: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.text, textAlign: 'center' },
  statSub:   { fontFamily: FONTS.body, fontSize: 10, color: COLORS.muted, marginTop: 2 },

  sectionTitle: {
    fontFamily: FONTS.bodySemiBold, fontSize: 11, color: COLORS.muted2,
    textTransform: 'uppercase', letterSpacing: 1, marginBottom: 14,
  },
  row2: { flexDirection: 'row', justifyContent: 'space-between', paddingVertical: 7, borderBottomWidth: 1, borderBottomColor: COLORS.border },
  row2Label: { flex: 1, marginRight: 8, fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2 },
  row2Val:   { maxWidth: '52%', textAlign: 'right', fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.text },

  progressBg:   { height: 6, backgroundColor: COLORS.border, borderRadius: 3, overflow: 'hidden', marginTop: 4 },
  progressFill: { height: '100%', borderRadius: 3 },
  progressLabel: { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, marginTop: 4 },

  // Chart
  chartRow: { flexDirection: 'row', alignItems: 'flex-end', minHeight: 100, gap: 4, paddingTop: 10 },
  chartBar:  { flex: 1, alignItems: 'center', justifyContent: 'flex-end', gap: 4 },
  chartFill: { width: '80%', borderRadius: 3 },
  chartVal:  { fontFamily: FONTS.body, fontSize: 8, color: COLORS.muted, textAlign: 'center' },
  chartLabel: { fontFamily: FONTS.body, fontSize: 9, color: COLORS.muted2 },

  // Rank
  rankRow: { flexDirection: 'row', alignItems: 'center', gap: 12, paddingVertical: 8, borderBottomWidth: 1, borderBottomColor: COLORS.border },
  rankNum:   { fontFamily: FONTS.title, fontSize: 18, color: COLORS.muted, width: 24, textAlign: 'center' },
  rankLabel: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.text },
  rankSub:   { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted2 },
  rankVal:   { fontFamily: FONTS.title, fontSize: 15, color: COLORS.green },

  // Rating hero
  ratingHero:  { alignItems: 'center', paddingVertical: 24 },
  ratingBig:   { fontFamily: FONTS.title, fontSize: 72, color: COLORS.gold },
  ratingStars: { fontSize: 24, color: COLORS.gold, marginBottom: 8 },
  ratingLabel: { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2 },

  emptyTxt: { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted, textAlign: 'center', paddingVertical: 20 },
});
