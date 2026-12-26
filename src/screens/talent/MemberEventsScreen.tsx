import RequestZoneMap from '../../components/requests/RequestZoneMap';
import { eventCardCenter, approxGroupLocation } from '../../utils/mapUtils';
import { BarChart2, Bell, ChevronRight, Clock, ExternalLink, MapPin, Navigation, PlayCircle, X } from 'lucide-react-native';
import React, { useCallback, useEffect, useMemo, useState } from 'react';
import {
  ActivityIndicator,
  Alert,
  Image,
  Linking,
  Modal,
  Pressable,
  RefreshControl,
  ScrollView,
  StyleSheet,
  Text,
  View,
} from 'react-native';
import { Calendar } from 'react-native-calendars';
import { byStartTime, paymentCaption } from '../../utils/eventCardDetails';
import EventCardSummary from '../../components/EventCardSummary';

import { SafeAreaView } from 'react-native-safe-area-context';
import { isUpcoming, snapshotNow } from '../../utils/eventFilter';
import { supabase } from '../../config/supabase';
import { COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
// Badge ya no se importa aquí: la insignia de estado la pinta EventCardSummary.
import Particles from '../../components/ui/Particles';

const STATUS_MAP: Record<string, { label: string; variant: any; color: string }> = {
  pending:                    { label: 'Pendiente',      variant: 'orange', color: COLORS.orange },
  pending_group_confirmation: { label: 'Por confirmar',  variant: 'orange', color: COLORS.orange },
  accepted:                   { label: 'Aceptada',       variant: 'blue',   color: COLORS.blue   },
  confirmed:                  { label: 'Confirmada',     variant: 'green',  color: COLORS.green  },
  in_progress:                { label: 'En curso',       variant: 'blue',   color: COLORS.blue   },
  completed:                  { label: 'Completada',     variant: 'muted',  color: COLORS.muted  },
  cancelled:                  { label: 'Cancelada',      variant: 'red',    color: COLORS.red    },
  rejected:                   { label: 'Rechazada',      variant: 'red',    color: COLORS.red    },
};

const MONTH_SHORT = ['ENE','FEB','MAR','ABR','MAY','JUN','JUL','AGO','SEP','OCT','NOV','DIC'];

// Mismo avatar y misma insignia de cliente frecuente que en la tarjeta del
// grupo, para que el integrante vea la tarjeta idéntica (pedido 2026-12-22).
const TIER_CFG: Record<string, { emoji: string; label: string; color: string }> = {
  bronze: { emoji: '🥉', label: 'Bronce', color: '#CD7F32' },
  silver: { emoji: '🥈', label: 'Plata',  color: '#B0BEC5' },
  gold:   { emoji: '🥇', label: 'Oro',    color: '#FFD700' },
  vip:    { emoji: '💎', label: 'VIP',    color: '#00E5FF' },
};

function ClientAvatar({ client }: { client: any }) {
  const initial   = client?.full_name?.charAt(0)?.toUpperCase() ?? '?';
  const avatarUrl = client?.avatar_url ?? null;
  const tier      = client?.loyalty_tier ? TIER_CFG[client.loyalty_tier] : null;

  return (
    <View style={{ alignItems: 'center', gap: 4 }}>
      <View style={styles.clientAvatar}>
        {avatarUrl ? (
          <Image source={{ uri: avatarUrl }} style={styles.clientAvatarImg} />
        ) : (
          <Text style={styles.clientAvatarInitial}>{initial}</Text>
        )}
      </View>
      {tier && (
        <View style={[styles.tierBadge, { borderColor: tier.color + '70', backgroundColor: tier.color + '18' }]}>
          <Text style={[styles.tierText, { color: tier.color }]}>{tier.emoji} {tier.label}</Text>
        </View>
      )}
    </View>
  );
}

// Fecha LOCAL en YYYY-MM-DD (toISOString daría el día de UTC, que en México
// cambia de día a las 6 pm). Igual que group/GroupEventsScreen.tsx.
function localDate(d: Date): string {
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

export default function MemberEventsScreen({ navigation }: any) {
  const [reservations,    setReservations]    = useState<any[]>([]);
  const [pendingQuotesList, setPendingQuotesList] = useState<any[]>([]);
  const [groupName,       setGroupName]       = useState<string | null>(null);
  const [loading,         setLoading]         = useState(true);
  const [refreshing,      setRefreshing]      = useState(false);
  const [noGroup,         setNoGroup]         = useState(false);
  const [unreadCount,     setUnreadCount]     = useState(0);
  const [activeTab,       setActiveTab]       = useState<'proximos' | 'pendientes'>('proximos');
  // 📅 Mismo calendario del mes que ve el dueño del grupo (pedido 2026-12-22).
  // Los días tachados se LEEN (group_unavailability es de lectura pública) pero
  // no se pueden tachar desde aquí: esa fecha bloquea las cotizaciones de TODO
  // el grupo, así que es decisión del dueño — y la RLS solo deja escribir a él.
  const [blockedDates, setBlockedDates] = useState<Set<string>>(new Set());
  const [dayModal,     setDayModal]     = useState<string | null>(null);
  const todayYm = localDate(new Date()).slice(0, 7);
  const [visibleYm, setVisibleYm] = useState(todayYm);

  useEffect(() => { fetchEvents(); }, []);

  useEffect(() => {
    const unsub = navigation.addListener('focus', () => {
      fetchEvents();
      fetchUnread();
    });
    return unsub;
  }, [navigation]);

  // Realtime: actualizar estado de reserva en la lista sin recargar manualmente
  useEffect(() => {
    const sub = supabase
      .channel('member-events-status')
      .on('postgres_changes', {
        event: 'UPDATE',
        schema: 'public',
        table: 'reservations',
      }, (payload: any) => {
        const upd = payload.new;
        setReservations(prev =>
          prev.map(r => r.id === upd.id ? { ...r, ...upd } : r)
        );
      })
      .subscribe();
    return () => { supabase.removeChannel(sub); };
  }, []);

  const fetchUnread = async () => {
    const { data: sd } = await supabase.auth.getSession();
    if (!sd.session) return;
    const { count } = await supabase
      .from('notifications')
      .select('*', { count: 'exact', head: true })
      .eq('user_id', sd.session.user.id)
      .eq('is_read', false);
    setUnreadCount(count ?? 0);
  };

  const fetchEvents = async () => {
    try {
      // Obtener el grupo al que pertenece el integrante
      const { data: grpRaw, error: grpErr } = await supabase
        .rpc('get_my_group')
        .maybeSingle();

      if (grpErr || !grpRaw) {
        setNoGroup(true);
        setLoading(false);
        setRefreshing(false);
        return;
      }

      const grp = grpRaw as { id: string; name: string; genre?: string; city?: string; state?: string; profile_image?: string };
      setGroupName(grp.name);
      setNoGroup(false);

      // Días que el dueño tachó: el integrante los ve igual que él, para saber
      // en qué fechas el grupo no acepta eventos.
      const { data: bloqueados } = await supabase
        .from('group_unavailability').select('date').eq('group_id', grp.id);
      setBlockedDates(new Set((bloqueados ?? []).map((b: any) => b.date)));

      // ── Reservas del grupo (join directo a profiles para evitar bloqueos RLS) ──
      const { data: resData, error: resErr } = await supabase
        .from('reservations')
        // latitude/longitude son las coordenadas PROPIAS de la reserva: sin
        // ellas el mapa solo salía en eventos venidos de cotización o express,
        // y en los demás no aparecía nada (mismo arreglo que ba61a73 en la
        // pantalla del grupo).
        .select('id,client_id,group_id,event_date,event_time,address,status,payment_status,total_price,quote_id,event_started_at,break_type,group_arrived_at,notes,folio,created_at,event_request_id,hours_count,latitude,longitude,event_lat,event_lng,client:profiles!client_id(full_name,avatar_url,loyalty_tier)')
        .eq('group_id', grp.id)
        .order('event_date', { ascending: true });

      // ── Cotizaciones aceptadas (eventos sin reserva creada aún) ─
      const { data: quoteData } = await supabase
        .from('quotes')
        .select('*, client:profiles!client_id(full_name,avatar_url,loyalty_tier)')
        .eq('group_id', grp.id)
        .in('status', ['accepted', 'in_progress', 'completed'])
        .order('event_date', { ascending: true });

      // ── Cotizaciones pendientes (tab Pendientes) ────────────────
      const { data: pendingData } = await supabase
        .from('quotes')
        .select('*, client:profiles!client_id(full_name,avatar_url,loyalty_tier)')
        .eq('group_id', grp.id)
        .in('status', ['pending', 'quoted'])
        .order('created_at', { ascending: false });
      setPendingQuotesList(pendingData ?? []);

      // Si resErr (ej. RLS), continuar con array vacío para mostrar cotizaciones
      const resRows = resErr ? [] : (resData ?? []);

      const requestIds = resRows.map(r => r.event_request_id).filter(Boolean);
      const {data: requests} = requestIds.length
        ? await supabase.from('event_requests').select('id,latitude,longitude,event_lat,event_lng,genre').in('id', requestIds)
        : {data: []};
      const merged = resRows.map((r: any) => {
        const request = requests?.find(req => req.id === r.event_request_id);
        const quote = quoteData?.find(q => q.id === r.quote_id);
        // Se le pasa la reserva COMPLETA: eventCardCenter busca primero sus
        // propias coordenadas y solo después las de la cotización o la
        // solicitud express. Antes solo se le daban esas dos, así que una
        // reserva normal se quedaba sin mapa.
        return {...r, mapGroup: grp, mapGenre: request?.genre ?? grp.genre,
          mapCenter: eventCardCenter({...r, quote, event_request: request})};
      });

      // ── Convertir cotizaciones aceptadas a formato unificado ───
      // Solo mostramos las que aún NO tienen una reserva asociada (quote_id match)
      const reservationQuoteIds = new Set(
        merged.map((r: any) => r.quote_id).filter(Boolean)
      );

      const quoteEvents = (quoteData ?? [])
        .filter((q: any) => !reservationQuoteIds.has(q.id))
        .map((q: any) => ({
          id:         `quote-${q.id}`,
          event_date: q.event_date,
          event_time: q.event_time ?? null,
          status:     q.status ?? 'accepted',
          address:    [q.event_municipio, q.event_estado].filter(Boolean).join(', ') || null,
          client:     q.client ?? null,
          package:    { name: `Cotización · ${q.duration_hours}h`, duration_hours: q.duration_hours },
          _isQuote:   true,
          _quoteData: q,
          mapGroup: grp, mapGenre: grp.genre, mapCenter: eventCardCenter(q),
        }));

      // Ordenar todo por event_date
      const all = [...merged, ...quoteEvents].sort((a: any, b: any) => {
        if (!a.event_date) return 1;
        if (!b.event_date) return -1;
        return a.event_date.localeCompare(b.event_date);
      });

      setReservations(all);
    } catch (e: any) {
      console.log('[MemberEvents] Error:', e.message);
    } finally {
      setLoading(false);
      setRefreshing(false);
    }
  };

  const onRefresh = () => {
    setRefreshing(true);
    fetchEvents();
  };

  // Derived arrays — before early returns (Rules of Hooks), memoized so
  // filters run once per reservations change. nowMs computed once per pass.
  const { liveEvents, completedEvts, upcoming, historyEvts } = useMemo(() => {
    const nowMs     = snapshotNow();
    const activeSet = new Set(['accepted', 'confirmed', 'pending', 'pending_group_confirmation']);
    return {
      liveEvents:    reservations.filter(r => r.status === 'in_progress'),
      completedEvts: reservations.filter(r => r.status === 'completed'),
      upcoming:      reservations.filter(r => activeSet.has(r.status) && isUpcoming(r.event_date, r.event_time, nowMs)),
      historyEvts:   reservations.filter(r => activeSet.has(r.status) && !isUpcoming(r.event_date, r.event_time, nowMs)),
    };
  }, [reservations]);

  // 📅 Cuántos eventos hay por día (futuros / pasados), igual que el grupo.
  const calDayInfo = useMemo(() => {
    const m: Record<string, { future: number; past: number }> = {};
    [...liveEvents, ...upcoming].forEach((r: any) => {
      if (r.event_date) { (m[r.event_date] ??= { future: 0, past: 0 }).future++; }
    });
    [...completedEvts, ...historyEvts].forEach((r: any) => {
      if (r.event_date) { (m[r.event_date] ??= { future: 0, past: 0 }).past++; }
    });
    return m;
  }, [liveEvents, upcoming, completedEvts, historyEvts]);

  // "este mes" sigue al mes que se está viendo en el calendario, no al actual.
  const eventStats = useMemo(() => {
    let total = 0, thisMonth = 0;
    Object.entries(calDayInfo).forEach(([date, info]) => {
      const count = info.future + info.past;
      total += count;
      if (date.startsWith(visibleYm)) thisMonth += count;
    });
    return { total, thisMonth };
  }, [calDayInfo, visibleYm]);

  const eventsOfDay = useCallback((ds: string) =>
    reservations.filter((r: any) => r.event_date === ds &&
      !['cancelled', 'rejected', 'expired'].includes(r.status)).sort(byStartTime),
  [reservations]);
  const dayEvents = dayModal ? eventsOfDay(dayModal) : [];

  // Con eventos → abrirlos. Día tachado → explicar quién lo tachó, en vez de
  // dejar al integrante tocando sin respuesta (o fallar contra la RLS).
  const onCalDayPress = useCallback((ds: string) => {
    if (eventsOfDay(ds).length > 0) { setDayModal(ds); return; }
    if (blockedDates.has(ds)) {
      Alert.alert(
        'Día tachado',
        'El dueño del grupo marcó esta fecha como no disponible: los clientes no pueden cotizar al grupo ese día. Solo él puede quitarla.',
      );
    }
  }, [eventsOfDay, blockedDates]);

  if (loading) {
    return (
      <View style={styles.container}>
        <Particles />
        <View style={styles.center}>
          <ActivityIndicator size="large" color={COLORS.green} />
        </View>
      </View>
    );
  }

  if (noGroup) {
    return (
      <View style={styles.container}>
        <Particles />
        <SafeAreaView edges={['top']} style={{ flex: 1 }}>
          <View style={styles.header}>
            <Text style={styles.title}>Eventos del grupo</Text>
          </View>
          <View style={styles.center}>
            <Text style={styles.emptyIcon}>🎸</Text>
            <Text style={styles.emptyTitle}>Sin grupo asignado</Text>
            <Text style={styles.emptyText}>
              Cuando un grupo te invite y aceptes, verás sus eventos aquí.
            </Text>
          </View>
        </SafeAreaView>
      </View>
    );
  }

  return (
    <View style={styles.container}>
      <Particles />
      <SafeAreaView edges={['top']} style={{ flex: 1 }}>
        <View style={styles.header}>
          <View style={{ flex: 1 }}>
            <Text style={styles.title}>Eventos</Text>
            {groupName && <Text style={styles.subtitle}>{groupName}</Text>}
          </View>
          <Pressable style={styles.statsBtn} onPress={() => navigation.navigate('TalentStats')}>
            <BarChart2 size={18} color={COLORS.green} />
          </Pressable>
          <Pressable style={styles.statsBtn} onPress={() => navigation.navigate('Notifications')}>
            <Bell size={18} color={COLORS.muted2} />
            {unreadCount > 0 && (
              <View style={styles.badgeDot}>
                <Text style={styles.badgeDotText}>{unreadCount > 99 ? '99+' : unreadCount}</Text>
              </View>
            )}
          </Pressable>
        </View>

        {/* ── Tabs ── */}
        <View style={styles.tabs}>
          <Pressable
            style={[styles.tab, activeTab === 'proximos' && styles.tabActive]}
            onPress={() => setActiveTab('proximos')}
          >
            <Text style={[styles.tabText, activeTab === 'proximos' && styles.tabTextActive]}>
              Próximos eventos
            </Text>
          </Pressable>
          <Pressable
            style={[styles.tab, activeTab === 'pendientes' && styles.tabActive]}
            onPress={() => setActiveTab('pendientes')}
          >
            <Text style={[styles.tabText, activeTab === 'pendientes' && styles.tabTextActive]}>
              Pendientes{pendingQuotesList.length > 0 ? ` ${pendingQuotesList.length}` : ''}
            </Text>
          </Pressable>
        </View>

        <ScrollView
          showsVerticalScrollIndicator={false}
          contentContainerStyle={styles.list}
          refreshControl={<RefreshControl refreshing={refreshing} onRefresh={onRefresh} tintColor={COLORS.green} />}
        >
          {/* ── Nota de pagos externos ── */}
          <View style={styles.paymentNote}>
            <Text style={styles.paymentNoteText}>
              💡 Los pagos de cada evento los acuerdas y recibes directamente con el dueño del grupo, fuera de la plataforma.
            </Text>
          </View>

          {/* ── Tab: Próximos eventos ── */}
          {activeTab === 'proximos' && (
              <>
                {/* Sin eventos el calendario SÍ se queda: ahí se ven los días
                    que el dueño tachó, que existen aunque no haya reservas. */}
                {reservations.length === 0 && (
                  <View style={styles.emptyState}>
                    <Text style={styles.emptyIcon}>📅</Text>
                    <Text style={styles.emptyTitle}>Sin eventos todavía</Text>
                    <Text style={styles.emptyText}>Los eventos confirmados de tu grupo aparecerán aquí</Text>
                  </View>
                )}
                {/* En curso */}
                {liveEvents.length > 0 && (
                  <>
                    <Text style={[styles.sectionTitle, { color: '#EF5350' }]}>🔴 En curso · {liveEvents.length}</Text>
                    {liveEvents.map(r => (
                      <EventCard key={r.id} reservation={r} navigation={navigation} />
                    ))}
                  </>
                )}
                {/* 📅 Calendario del mes — el mismo que ve el dueño del grupo:
                    eventos por día al tocar la fecha y los días tachados a la
                    vista. Tachar queda solo del lado del dueño. */}
                <View style={[styles.calStatsRow, { marginTop: liveEvents.length > 0 ? 20 : 0 }]}>
                  <Text style={[styles.sectionTitle, { marginBottom: 8 }]}>📅 Calendario del grupo</Text>
                  <View style={styles.calStatsChips}>
                    <View style={styles.calStatChip}>
                      <Text style={styles.calStatChipNum}>{eventStats.thisMonth}</Text>
                      <Text style={styles.calStatChipLbl}>este mes</Text>
                    </View>
                    <View style={styles.calStatChip}>
                      <Text style={styles.calStatChipNum}>{eventStats.total}</Text>
                      <Text style={styles.calStatChipLbl}>total</Text>
                    </View>
                  </View>
                </View>
                <View style={styles.monthCalWrap}>
                  <Calendar
                    firstDay={1}
                    onMonthChange={(m: any) => setVisibleYm(`${m.year}-${String(m.month).padStart(2, '0')}`)}
                    theme={{
                      backgroundColor: COLORS.card, calendarBackground: COLORS.card,
                      monthTextColor: COLORS.text, arrowColor: COLORS.green,
                      textSectionTitleColor: COLORS.muted2,
                    }}
                    dayComponent={({ date, state }: any) => {
                      const ds = date?.dateString ?? '';
                      const info = calDayInfo[ds];
                      const blocked = blockedDates.has(ds);
                      const count = (info?.future ?? 0) + (info?.past ?? 0);
                      const hasFuture = (info?.future ?? 0) > 0;
                      return (
                        <Pressable onPress={() => onCalDayPress(ds)} style={[
                          styles.mcDay,
                          hasFuture && styles.mcDayFuture,
                          !hasFuture && (info?.past ?? 0) > 0 && styles.mcDayPast,
                          blocked && styles.mcDayBlocked,
                        ]}>
                          {count > 0 && (
                            <View style={[styles.mcBadge, !hasFuture && { backgroundColor: COLORS.muted }]}>
                              <Text style={styles.mcBadgeTx}>{count}</Text>
                            </View>
                          )}
                          <Text style={[
                            styles.mcDayTx,
                            state === 'disabled' && { color: COLORS.muted },
                            !hasFuture && (info?.past ?? 0) > 0 && { color: COLORS.muted2 },
                            hasFuture && { color: COLORS.green, fontFamily: FONTS.bodySemiBold },
                            blocked && styles.mcDayTxBlocked,
                          ]}>{date?.day}</Text>
                        </Pressable>
                      );
                    }}
                  />
                  <View style={styles.mcLegend}>
                    <View style={styles.mcLegendItem}>
                      <View style={[styles.mcLegendDot, { backgroundColor: COLORS.green }]} />
                      <Text style={styles.mcLegendTx}>evento próximo</Text>
                    </View>
                    <View style={styles.mcLegendItem}>
                      <View style={[styles.mcLegendDot, { backgroundColor: COLORS.muted }]} />
                      <Text style={styles.mcLegendTx}>evento pasado</Text>
                    </View>
                    <View style={styles.mcLegendItem}>
                      <Text style={[styles.mcLegendTx, { color: '#EF5350', textDecorationLine: 'line-through' }]}>15</Text>
                      <Text style={styles.mcLegendTx}> tachado (no disponible)</Text>
                    </View>
                  </View>
                </View>
                <Text style={styles.calHint}>
                  Toca una fecha con número para ver sus eventos · los días tachados los marca el dueño del grupo
                </Text>
                {/* Próximos */}
                {upcoming.length > 0 && (
                  <>
                    <Text style={[styles.sectionTitle, { marginTop: 4 }]}>
                      Próximos · {upcoming.length}
                    </Text>
                    {upcoming.map(r => (
                      <EventCard key={r.id} reservation={r} navigation={navigation} />
                    ))}
                  </>
                )}
                {/* Las listas de "Historial" y "Finalizados" se quitaron
                    (pedido 2026-12-22): los eventos pasados ya se ven en el
                    calendario, en gris y con su número, y al tocar el día se
                    abren igual. Tener la misma lista dos veces solo alargaba
                    la pantalla. historyEvts/completedEvts siguen contándose
                    arriba para pintar esos días. */}
              </>
          )}

          {/* ── Tab: Pendientes ── */}
          {activeTab === 'pendientes' && (
            pendingQuotesList.length === 0 ? (
              <View style={styles.emptyState}>
                <Text style={styles.emptyIcon}>📋</Text>
                <Text style={styles.emptyTitle}>Sin solicitudes pendientes</Text>
                <Text style={styles.emptyText}>Las cotizaciones nuevas de clientes aparecerán aquí</Text>
              </View>
            ) : (
              <>
                <Text style={styles.sectionTitle}>Solicitudes · {pendingQuotesList.length}</Text>
                {pendingQuotesList.map((q: any) => (
                  <PendingQuoteCard key={q.id} quote={q} navigation={navigation} />
                ))}
              </>
            )
          )}
        </ScrollView>
      </SafeAreaView>

      {/* 📅 Eventos del día que se tocó en el calendario */}
      <Modal visible={!!dayModal} transparent animationType="slide" onRequestClose={() => setDayModal(null)}>
        <Pressable style={styles.dayModalBackdrop} onPress={() => setDayModal(null)} />
        <View style={styles.dayModalSheet}>
          <View style={styles.dayHandle} />
          <View style={styles.dayModalHead}>
            <View style={{ flex: 1 }}>
              <Text style={styles.dayCount}>{dayEvents.length === 1 ? '1 EVENTO' : `${dayEvents.length} EVENTOS`}</Text>
              <Text style={styles.dayModalTitle}>
                {dayModal
                  ? new Date(dayModal + 'T12:00:00').toLocaleDateString('es-MX', { weekday: 'long', day: 'numeric', month: 'long' })
                  : ''}
              </Text>
            </View>
            <Pressable style={styles.dayClose} accessibilityRole="button" accessibilityLabel="Cerrar agenda del día"
              onPress={() => setDayModal(null)} hitSlop={8}>
              <X size={18} color={COLORS.text} />
            </Pressable>
          </View>
          <ScrollView style={{ flexShrink: 1 }} contentContainerStyle={{ gap: 12, paddingBottom: 10 }} showsVerticalScrollIndicator>
            {dayEvents.map((r: any) => (
              <EventCard key={r.id} reservation={r} navigation={navigation}
                onLeaveDay={() => setDayModal(null)} />
            ))}
          </ScrollView>
        </View>
      </Modal>
    </View>
  );
}

function fmtTime(t: string | null | undefined): string {
  if (!t) return '';
  const [hStr, mStr] = t.substring(0, 5).split(':');
  const h = parseInt(hStr, 10);
  const h12 = h % 12 || 12;
  return `${h12}:${mStr} ${h >= 12 ? 'PM' : 'AM'}`;
}

function useCountdown(eventDate: string | null, eventTime: string | null) {
  const [countdown, setCountdown] = useState('');
  useEffect(() => {
    if (!eventDate) return;
    const tick = () => {
      const timeStr = (eventTime ?? '00:00').substring(0, 5);
      const target = new Date(`${eventDate}T${timeStr}:00`);
      const diff = target.getTime() - Date.now();
      if (diff <= 0) { setCountdown(''); return; }
      const d = Math.floor(diff / 86_400_000);
      const h = Math.floor((diff % 86_400_000) / 3_600_000);
      const m = Math.floor((diff % 3_600_000) / 60_000);
      const s = Math.floor((diff % 60_000) / 1_000);
      if (d > 0) setCountdown(`${d}d ${h}h ${String(m).padStart(2,'0')}m`);
      else setCountdown(`${h}h ${String(m).padStart(2,'0')}m ${String(s).padStart(2,'0')}s`);
    };
    tick();
    const id = setInterval(tick, 1_000);
    return () => clearInterval(id);
  }, [eventDate, eventTime]);
  return countdown;
}

function EventCard({ reservation: r, navigation, isPast, onLeaveDay }: any) {
  // La fecha ya la arma EventCardSummary; la burbuja de día/mes era de la
  // tarjeta vieja (la de cotizaciones pendientes la conserva).
  const s       = STATUS_MAP[r.status] ?? STATUS_MAP.pending;
  const isPaid = r.payment_status === 'paid' || r.payment_status === 'deposit_paid' || r.payment_status === 'fully_paid';
  const isLive = r.status === 'in_progress';
  const isAccepted = r.status === 'accepted' || r.status === 'in_progress' || r.status === 'confirmed' || r.status === 'completed';
  const showCountdown = isPaid && !isLive;
  const countdown = useCountdown(showCountdown ? r.event_date : null, r.event_time);
  const isExpress = !!r.event_request_id;

  const handlePress = async () => {
    // Cerrar el panel del día antes de navegar: si no, al volver queda abierto
    // encima de la pantalla.
    onLeaveDay?.();
    if (r._isQuote) {
      if (isAccepted) {
        // Buscar la reserva real por quote_id para navegar al temporizador
        const { data: res } = await supabase
          .from('reservations')
          .select('id,client_id,group_id,event_date,event_time,address,status,payment_status,total_price,quote_id,event_started_at,break_type,group_arrived_at,notes,hours_count,event_request_id')
          .eq('quote_id', r._quoteData.id)
          .maybeSingle();
        if (res) {
          navigation.navigate('EventTimer', { reservation: { ...res, quote: r._quoteData }, readOnly: true, userRole: 'talent' });
        } else {
          // Fallback con datos de la cotización
          navigation.navigate('EventTimer', {
            reservation: {
              id: r._quoteData.id,
              event_date: r.event_date,
              event_time: r.event_time,
              address: r.address,
              status: r.status,
              total_price: r._quoteData.total_amount,
              quote_id: r._quoteData.id,
              event_started_at: null,
              break_type: null,
              group_arrived_at: null,
              quote: r._quoteData,
              payment_status: null,
            },
            readOnly: true,
            userRole: 'talent',
          });
        }
      } else {
        navigation.navigate('GroupQuoteDetail', { quote: r._quoteData });
      }
    } else if (isPaid || isLive || r.status === 'completed') {
      navigation.navigate('EventTimer', { reservation: r, readOnly: true, userRole: 'talent' });
    } else {
      navigation.navigate('GroupReservationDetail', { reservation: r });
    }
  };

  // Misma tarjeta que ve el dueño del grupo (pedido 2026-12-22): mapa arriba y
  // EventCardSummary abajo — el MISMO componente, para que no se vuelvan a
  // separar los diseños con el tiempo. Lo único propio del integrante son los
  // botones de abajo (ver en vivo / cómo llegar).
  return (
    <Pressable
      style={[
        styles.evCard,
        isLive              && styles.evCardLive,
        isExpress && !isLive && styles.evCardExpress,
        r.status === 'completed' && styles.evCardCompleted,
        isPast && { opacity: 0.5 },
      ]}
      onPress={handlePress}
    >
      {r.mapCenter && (
        /* centerPhotoUrl = foto del cliente en el punto del evento, igual que
           en la tarjeta del grupo. */
        <RequestZoneMap mapId={String(r.id)} center={r.mapCenter} genre={r.mapGenre}
          typeLabel={isExpress ? '⚡ Express' : '📅 Programada'}
          groupPhotoUrl={r.mapGroup.profile_image}
          centerPhotoUrl={r.client?.avatar_url ?? null}
          userLocation={approxGroupLocation(r.mapGroup.id, r.mapGroup.city, r.mapGroup.state, r.mapCenter)} />
      )}
      <EventCardSummary
        avatar={<ClientAvatar client={r.client} />}
        name={r.client?.full_name || 'Cliente'}
        status={{ label: s.label, variant: s.variant }}
        kind={r._quoteData?.event_type ?? (r._isQuote ? 'Cotización' : null)}
        origin={!r.mapCenter ? (isExpress ? 'Express' : 'Programada') : undefined}
        date={r.event_date} time={r.event_time}
        hours={r._quoteData?.duration_hours ?? r.hours_count}
        address={isPaid || r._isQuote ? r.address : null}
        folio={r.folio}
        countdown={showCountdown ? countdown : null}
        /* Si el cliente ya pagó o no — sin cantidades (nunca `price`): al
           integrante le sirve saber que el evento está firme, el dinero lo
           arregla con el dueño del grupo. */
        payment={paymentCaption(r.payment_status)
          || (r.status === 'accepted' ? 'En espera del pago del cliente' : null)}
        pending={!isPaid}
      />
      <View style={styles.evCardFoot}>
        {isLive && (
          <View style={styles.liveBtn}>
            <PlayCircle size={14} color={COLORS.green} />
            <Text style={styles.liveBtnText}>🔴 Evento en curso — Ver en vivo</Text>
          </View>
        )}
        {isPaid && r.address ? (
          <Pressable
            style={styles.navBtn}
            onPress={(e: any) => {
              e.stopPropagation?.();
              Linking.openURL(
                `https://www.google.com/maps/dir/?api=1&destination=${encodeURIComponent(r.address)}`
              );
            }}
          >
            <Navigation size={11} color={COLORS.green} />
            <Text style={styles.navBtnText} numberOfLines={1}>Cómo llegar</Text>
            <ExternalLink size={10} color={COLORS.green} />
          </Pressable>
        ) : null}
      </View>
    </Pressable>
  );
}

function PendingQuoteCard({ quote: q, navigation }: any) {
  const isQuoted = q.status === 'quoted';
  const color    = isQuoted ? COLORS.blue : COLORS.orange;
  const label    = isQuoted ? 'Cotización enviada' : 'Esperando respuesta';
  const parts    = q.event_date?.split('-') ?? [];
  const day      = parts[2] ?? '—';
  const monthIdx = parts[1] ? parseInt(parts[1], 10) - 1 : -1;
  const month    = monthIdx >= 0 ? MONTH_SHORT[monthIdx] : '—';

  return (
    <Pressable
      style={[styles.card, styles.cardQuote]}
      onPress={() => navigation.navigate('GroupQuoteDetail', { quote: q })}
    >
      <View style={[styles.dateBubble, { backgroundColor: `${color}18`, borderColor: `${color}40` }]}>
        <Text style={[styles.dateDay, { color }]}>{day}</Text>
        <Text style={[styles.dateMon, { color }]}>{month}</Text>
      </View>
      <View style={styles.cardBody}>
        <View style={styles.cardTop}>
          <Text style={styles.clientName} numberOfLines={1}>
            {q.client?.full_name ?? 'Cliente'}
          </Text>
          <View style={{ paddingHorizontal: 8, paddingVertical: 3, borderRadius: 20, borderWidth: 1, backgroundColor: `${color}18`, borderColor: `${color}40` }}>
            <Text style={{ fontFamily: FONTS.bodyMedium, fontSize: 11, color }}>{label}</Text>
          </View>
        </View>
        <Text style={styles.pkgName}>{q.event_type ?? 'Evento'} · {q.duration_hours}h</Text>
        <View style={styles.metaRow}>
          {q.event_time && (
            <View style={styles.metaItem}>
              <Clock size={11} color={COLORS.muted} />
              <Text style={styles.metaText}>{fmtTime(q.event_time)}</Text>
            </View>
          )}
          {q.event_municipio && (
            <View style={styles.metaItem}>
              <MapPin size={11} color={COLORS.muted} />
              <Text style={styles.metaText} numberOfLines={1}>{q.event_municipio}, {q.event_estado}</Text>
            </View>
          )}
        </View>
        {isQuoted && q.total_amount && (
          <Text style={{ fontFamily: FONTS.bodySemiBold, fontSize: 12, color: COLORS.green, marginTop: 2 }}>
            ${q.total_amount?.toLocaleString()} MXN cotizados
          </Text>
        )}
      </View>
      <ChevronRight size={16} color={COLORS.muted} />
    </Pressable>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: COLORS.bg },
  center:    { flex: 1, alignItems: 'center', justifyContent: 'center', gap: 12, padding: 40 },

  header: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: SPACING.xl,
    paddingTop: 16,
    paddingBottom: 14,
  },
  statsBtn: {
    width: 38, height: 38, borderRadius: 19,
    backgroundColor: 'rgba(0,230,118,0.1)',
    alignItems: 'center', justifyContent: 'center',
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.2)',
  },
  badgeDot: {
    position: 'absolute', top: -2, right: -2,
    minWidth: 16, height: 16, borderRadius: 8,
    backgroundColor: COLORS.green,
    alignItems: 'center', justifyContent: 'center',
    paddingHorizontal: 3,
  },
  badgeDotText: { fontFamily: FONTS.bodySemiBold, fontSize: 9, color: COLORS.bg },
  title:    { fontFamily: FONTS.title, fontSize: 24, color: COLORS.text },
  subtitle: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.green, marginTop: 2 },

  list: { padding: SPACING.xl, gap: 10, paddingBottom: 40 },

  sectionTitle: {
    fontFamily: FONTS.bodySemiBold,
    fontSize: 13,
    color: COLORS.muted2,
    marginBottom: 8,
    letterSpacing: 0.5,
    textTransform: 'uppercase',
  },

  card: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 14,
    backgroundColor: COLORS.card,
    borderRadius: 20,
    borderWidth: 1,
    borderColor: '#1c1c1c',
    padding: 14,
  },
  cardQuote: {
    borderColor: `${COLORS.green}30`,
    backgroundColor: 'rgba(0,230,118,0.03)',
  },
  dateBubble: {
    width: 52, height: 60,
    borderRadius: 14,
    borderWidth: 1,
    alignItems: 'center', justifyContent: 'center',
    flexShrink: 0,
  },
  dateDay: { fontFamily: FONTS.title, fontSize: 20, lineHeight: 24 },
  dateMon: { fontFamily: FONTS.bodyMedium, fontSize: 10, letterSpacing: 1 },

  cardBody: { flex: 1, gap: 5 },
  cardTop: {
    flexDirection: 'row', alignItems: 'flex-start',
    justifyContent: 'space-between', gap: 8,
  },
  clientName: { fontFamily: FONTS.title, fontSize: 16, color: COLORS.text, flex: 1 },
  pkgName:    { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted },
  metaRow:    { flexDirection: 'row', gap: 6, flexWrap: 'wrap', marginTop: 2 },
  metaItem:   {
    flexDirection: 'row', alignItems: 'center', gap: 4,
    backgroundColor: '#151515', borderRadius: 8,
    paddingHorizontal: 7, paddingVertical: 4,
  },
  metaText:   { fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.muted2 },

  emptyState: { alignItems: 'center', paddingTop: 80, gap: 8 },
  emptyIcon:  { fontSize: 48 },
  emptyTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 18, color: COLORS.text },
  emptyText:  { fontFamily: FONTS.body, fontSize: 14, color: COLORS.muted2, textAlign: 'center', lineHeight: 20 },

  cardLive: {
    borderColor: `${COLORS.green}60`,
    backgroundColor: 'rgba(0,230,118,0.05)',
  },
  liveBtn: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 6,
    marginTop: 10, backgroundColor: 'rgba(0,230,118,0.10)',
    borderTopWidth: 1, borderTopColor: 'rgba(0,230,118,0.25)',
    paddingVertical: 10, paddingHorizontal: 14,
    marginHorizontal: -14, marginBottom: -14,
    borderBottomLeftRadius: RADIUS.lg, borderBottomRightRadius: RADIUS.lg,
  },
  liveBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.green },
  // La cuenta regresiva ahora la pinta EventCardSummary ("Inicia en …"), igual
  // que en la tarjeta del grupo; estos dos estilos ya no se usaban.

  expressBadge: {
    backgroundColor: 'rgba(255,179,0,0.15)', borderRadius: 20,
    paddingHorizontal: 7, paddingVertical: 3,
    borderWidth: 1, borderColor: 'rgba(255,179,0,0.40)',
  },
  expressBadgeText: { fontFamily: FONTS.bodyMedium, fontSize: 10, color: '#FFB300' },
  navBtn: {
    flexDirection: 'row' as const, alignItems: 'center' as const, gap: 5,
    backgroundColor: 'rgba(0,230,118,0.08)', borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.3)',
    paddingHorizontal: 8, paddingVertical: 5, marginTop: 4,
  },
  navBtnText: { fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.green, flex: 1 },
  // ── Tabs ──────────────────────────────────────────────────
  tabs: {
    flexDirection: 'row',
    marginHorizontal: SPACING.xl, marginBottom: 12,
    backgroundColor: COLORS.card,
    borderRadius: RADIUS.lg, borderWidth: 1, borderColor: COLORS.border,
    padding: 4,
  },
  tab:           { flex: 1, paddingVertical: 9, alignItems: 'center', borderRadius: RADIUS.md },
  tabActive:     { backgroundColor: COLORS.green },
  tabText:       { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2 },
  tabTextActive: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.bg },

  // ── Calendario del mes (mismos estilos que group/GroupEventsScreen.tsx) ──
  // Tarjeta de evento: mismos estilos que group/GroupEventsScreen.tsx (mapa
  // arriba + resumen abajo). `card`/`cardQuote` se quedan para la tarjeta de
  // cotizaciones pendientes, que sí es la fila horizontal de siempre.
  evCard: {
    backgroundColor: '#060c06', borderRadius: 20, overflow: 'hidden',
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.35)',
  },
  evCardLive:      { borderColor: `${COLORS.green}60`, backgroundColor: 'rgba(0,230,118,0.06)' },
  evCardExpress:   { borderColor: `${COLORS.green}40` },
  evCardCompleted: { borderColor: 'rgba(255,255,255,0.10)' },
  evCardFoot:      { gap: 8, paddingHorizontal: 15, paddingBottom: 15 },
  clientAvatar: {
    width: 40, height: 40, borderRadius: 20,
    backgroundColor: '#1a1a1a', borderWidth: 1, borderColor: '#2a2a2a',
    alignItems: 'center', justifyContent: 'center', overflow: 'hidden',
  },
  clientAvatarImg:     { width: 40, height: 40, borderRadius: 20 },
  clientAvatarInitial: { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.muted2 },
  tierBadge: {
    paddingHorizontal: 6, paddingVertical: 2, borderRadius: 20,
    borderWidth: 1, alignItems: 'center',
  },
  tierText: { fontFamily: FONTS.bodySemiBold, fontSize: 8.5 },

  calStatsRow:    { flexDirection: 'column' },
  calStatsChips:  { flexDirection: 'row', gap: 8 },
  calStatChip:    {
    flex: 1, flexDirection: 'row', alignItems: 'baseline', justifyContent: 'center', gap: 4,
    backgroundColor: 'rgba(0,230,118,0.10)', borderWidth: 1, borderColor: 'rgba(0,230,118,0.28)',
    borderRadius: RADIUS.md, paddingVertical: 8,
  },
  calStatChipNum: { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.green },
  calStatChipLbl: { fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.muted2 },
  monthCalWrap: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    paddingBottom: 10, marginTop: 10, marginBottom: 14, overflow: 'hidden',
  },
  mcDay: {
    width: 40, height: 40, borderRadius: RADIUS.md,
    alignItems: 'center', justifyContent: 'center',
  },
  mcDayFuture:  { backgroundColor: 'rgba(0,230,118,0.10)', borderWidth: 1, borderColor: 'rgba(0,230,118,0.4)' },
  mcDayPast:    { backgroundColor: 'rgba(255,255,255,0.05)' },
  mcDayBlocked: { backgroundColor: 'rgba(239,83,80,0.12)', borderWidth: 1, borderColor: 'rgba(239,83,80,0.4)' },
  mcDayTx:        { fontFamily: FONTS.bodyMedium, fontSize: 14, color: COLORS.text },
  mcDayTxBlocked: { color: '#EF5350', textDecorationLine: 'line-through' },
  mcBadge: {
    position: 'absolute', top: 1, right: 1, zIndex: 2,
    minWidth: 15, height: 15, borderRadius: 8, paddingHorizontal: 3,
    backgroundColor: COLORS.green, alignItems: 'center', justifyContent: 'center',
  },
  mcBadgeTx:    { fontFamily: FONTS.bodySemiBold, fontSize: 9, color: '#000' },
  mcLegend:     { flexDirection: 'row', flexWrap: 'wrap', gap: 12, paddingHorizontal: 14, paddingTop: 8, alignItems: 'center' },
  mcLegendItem: { flexDirection: 'row', alignItems: 'center', gap: 5 },
  mcLegendDot:  { width: 8, height: 8, borderRadius: 4 },
  mcLegendTx:   { fontFamily: FONTS.body, fontSize: 10.5, color: COLORS.muted2 },
  calHint: {
    fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.muted2,
    textAlign: 'center', marginBottom: 16,
  },

  // Panel de los eventos de un día
  dayModalBackdrop: { flex: 1, backgroundColor: 'rgba(0,0,0,0.6)' },
  dayModalSheet: {
    maxHeight: '90%',
    backgroundColor: COLORS.bg, borderTopLeftRadius: 20, borderTopRightRadius: 20,
    paddingHorizontal: 16, paddingTop: 10, paddingBottom: 30,
  },
  dayModalHead:  { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', marginBottom: 12 },
  dayModalTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 19, color: COLORS.text, textTransform: 'capitalize' },
  dayHandle: { alignSelf: 'center', width: 38, height: 4, borderRadius: 2, backgroundColor: COLORS.border, marginBottom: 14 },
  dayClose:  { width: 36, height: 36, borderRadius: 18, alignItems: 'center', justifyContent: 'center', backgroundColor: COLORS.card2 },
  dayCount:  { fontFamily: FONTS.bodySemiBold, fontSize: 11, letterSpacing: 1, color: COLORS.green, marginBottom: 4 },

  // Nota de pagos externos
  paymentNote: {
    marginHorizontal: 0, marginBottom: 14,
    backgroundColor: 'rgba(0,230,118,0.06)', borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.2)',
    paddingHorizontal: SPACING.lg, paddingVertical: 10,
  },
  paymentNoteText: { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, lineHeight: 17 },
});
