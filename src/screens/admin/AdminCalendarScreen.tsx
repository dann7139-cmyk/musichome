import { ArrowLeft, ChevronLeft, ChevronRight, RefreshCw } from 'lucide-react-native';
import React, { useCallback, useMemo, useState } from 'react';
import { ActivityIndicator, FlatList, Pressable, ScrollView, StyleSheet, Text, View, useColorScheme } from 'react-native';
import { useIsFocused } from '@react-navigation/native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { useTranslation } from 'react-i18next';
import { supabase } from '../../config/supabase';
import { CLIENT_COLORS, COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import { useAuth } from '../../context/AuthContext';
import Particles from '../../components/ui/Particles';
import { calendarCountries, civilDate, countryFlag, entryLines, entryTitle, fieldLabel, filterKeys, loadTally, monthCells, type FilterKey } from '../../../shared/adminCalendar';
import { useAdminCalendar, useCalendarRead } from '../../../shared/useAdminCalendar';

export default function AdminCalendarScreen({ navigation }: any) {
  const { t, i18n } = useTranslation();
  const tr = (key: string, fallback?: string) => t('adminCalendarScreen.' + key, { defaultValue: fallback ?? key });
  const locale = i18n.language?.startsWith('en') ? 'en-US' : 'es-MX';
  const focused = useIsFocused();
  const { profile, user } = useAuth();
  const allowed = profile?.role === 'admin' && profile.id === user?.id;
  const cal = useAdminCalendar(supabase, focused && allowed, profile?.id);
  const [openPanel, setOpenPanel] = useState<'filters' | 'summary' | null>(null);
  const [openFilter, setOpenFilter] = useState<FilterKey | null>(null);
  // Conteo de TODA la historia, que el mes por sí solo no puede responder:
  // cuántos eventos van desde el primero, cuántos ya se hicieron y cuántos les
  // faltan por tocar a los proveedores. Se pide una sola vez al abrir el
  // resumen, no en cada cambio de mes, porque no depende del mes.
  const readTally = useCallback(
    (signal: AbortSignal) => loadTally(supabase, cal.today, signal),
    [cal.today],
  );
  const tally = useCalendarRead(readTally, focused && allowed && openPanel === 'summary', profile?.id);
  const light = useColorScheme() === 'light';
  const colors = light ? CLIENT_COLORS : COLORS;
  const styles = useMemo(() => makeStyles(colors), [colors]);
  const activeFilters = Object.values(cal.filters).filter(Boolean).length;
  const weekdays = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
  const monthName = civilDate(cal.month).toLocaleDateString(locale, { month: 'long', year: 'numeric' });
  const ready = !cal.loading && !cal.failed;
  const selectedRows = ready ? cal.days[cal.selected] ?? [] : [];
  const action = (label: string, run: () => void, selected = false) => (
    <Pressable key={label} accessibilityRole="button" accessibilityState={{ selected }}
      style={[styles.action, selected && styles.cellSelected]} onPress={run}>
      <Text style={styles.retryBtnText}>{label}</Text>
    </Pressable>
  );
  return (
    <View style={styles.container}>
      {!light && <Particles />}
      <SafeAreaView style={{ flex: 1 }}>
        <View style={styles.header}>
          <Pressable accessibilityRole="button" accessibilityLabel={tr('back')} style={styles.backBtn} onPress={() => navigation.goBack()}>
            <ArrowLeft size={20} color={colors.text} />
          </Pressable>
          <Text style={styles.headerTitle}>{tr('headerTitle')}</Text>
          {allowed ? <Pressable accessibilityRole="button" accessibilityLabel={tr('refresh')} style={styles.backBtn} onPress={cal.refresh}>
            <RefreshCw size={18} color={colors.text} />
          </Pressable> : <View style={{ width: 44 }} />}
        </View>
        {!allowed ? <Text style={styles.stateText}>{tr('restricted')}</Text> :
        <FlatList data={selectedRows} contentContainerStyle={{ paddingBottom: 36 }}
          keyExtractor={e => e.kind + e.id}
          ListHeaderComponent={<>
            <Text style={styles.hint}>{tr('hint')}</Text>
            <View style={styles.monthNav}>
              <Pressable accessibilityLabel={tr('previous')} accessibilityRole="button" style={styles.navBtn} onPress={() => cal.changeMonth(-1)}>
                <ChevronLeft size={20} color={colors.text} />
              </Pressable>
              <Text style={styles.monthTitle} numberOfLines={2} adjustsFontSizeToFit>{monthName}</Text>
              <Pressable accessibilityLabel={tr('next')} accessibilityRole="button" style={styles.navBtn} onPress={() => cal.changeMonth(1)}>
                <ChevronRight size={20} color={colors.text} />
              </Pressable>
            </View>
            {/* Cambiar de país sin entrar a filtros: el mismo calendario, pero
                parado en los eventos de EE. UU. o Canadá (pedido 2026-12-22).
                Se muestran los tres siempre, aunque ese mes no haya nada. */}
            <View style={styles.controls}>
              {action('🌎 ' + tr('all'), () => cal.setFilters({ ...cal.filters, country: '' }), !cal.filters.country)}
              {calendarCountries.map(c => action(
                countryFlag[c] + ' ' + fieldLabel('country', c, tr),
                () => cal.setFilters({ ...cal.filters, country: c }),
                cal.filters.country === c,
              ))}
            </View>
            <View style={styles.controls}>
              {action(tr('today'), cal.goToday)}
              {action(tr('filters') + (activeFilters ? ' (' + activeFilters + ')' : ''), () => setOpenPanel(openPanel === 'filters' ? null : 'filters'), openPanel === 'filters')}
              {action(tr('summary'), () => setOpenPanel(openPanel === 'summary' ? null : 'summary'), openPanel === 'summary')}
            </View>
            {ready && openPanel === 'summary' && <View style={styles.summary}>
              {(['month', 'today', 'upcoming', 'confirmed', 'pending', 'legacy'] as const).map(key =>
                (key !== 'legacy' || cal.totals.legacy > 0) && (key !== 'today' || cal.month === cal.today.slice(0, 7)) &&
                <Text key={key} style={styles.summaryText}>{tr(key)} · {cal.totals[key]}</Text>)}
            </View>}
            {/* Histórico completo. Va en su propia tira debajo del resumen del
                mes para que no se confunda un número con el otro: arriba es
                este mes, aquí es desde que existe la plataforma. */}
            {openPanel === 'summary' && <View style={styles.summary}>
              <Text style={styles.summaryTitle}>{tr('tallyTitle')}</Text>
              {tally.loading && <ActivityIndicator color={colors.green} />}
              {tally.failed && <Pressable accessibilityRole="button" onPress={tally.refresh}>
                <Text style={styles.summaryText}>{tr('error')} · {tr('retry')}</Text>
              </Pressable>}
              {tally.value && <>
                <Text style={styles.summaryText}>{tr('tallyTotal')} · {tally.value.total}</Text>
                <Text style={styles.summaryText}>{tr('tallyDone')} · {tally.value.done}</Text>
                <Text style={styles.summaryText}>{tr('tallyUpcoming')} · {tally.value.upcoming}</Text>
                {!!tally.value.firstDate && <Text style={styles.summaryText}>
                  {tr('tallyFirst')} · {civilDate(tally.value.firstDate).toLocaleDateString(locale, { day: 'numeric', month: 'long', year: 'numeric' })}
                </Text>}
              </>}
            </View>}
            {openPanel === 'filters' && <View style={styles.filterPanel}>
              <View style={styles.controls}>
                {filterKeys.map(k => action(tr(k) + (cal.filters[k] ? ' · ' + fieldLabel(k, cal.filters[k]!, tr) : ''),
                  () => setOpenFilter(openFilter === k ? null : k), openFilter === k))}
              </View>
              {openFilter && <ScrollView horizontal showsHorizontalScrollIndicator contentContainerStyle={styles.optionRow}>
                {['', ...cal.options[openFilter]].map(v => action(v ? fieldLabel(openFilter, v, tr) : tr('all'), () => {
                  cal.setFilters({ ...cal.filters, [openFilter]: v });
                  setOpenFilter(null);
                }, (cal.filters[openFilter] ?? '') === v))}
              </ScrollView>}
              {activeFilters > 0 && action(tr('clear'), () => { cal.setFilters({}); setOpenFilter(null); })}
            </View>}
            <View style={styles.weekRow}>{weekdays.map(d => <Text key={d} style={styles.weekDay}>{tr('daysShort.' + d)}</Text>)}</View>
            <View style={styles.grid}>
              {monthCells(cal.month).map((key, i) => {
                if (!key) return <View key={i} style={styles.cell} />;
                const list = cal.days[key] ?? [];
                const count = list.filter(e => e.kind === 'event').length;
                const legacy = list.length > count;
                const isToday = key === cal.today;
                const selected = key === cal.selected;
                return <Pressable key={key} accessibilityRole="button" accessibilityState={{ selected }}
                  accessibilityLabel={[key, isToday && tr('today'), ready && (tr('event') + ' ' + count), legacy && tr('legacy')].filter(Boolean).join(', ')}
                  style={[styles.cell, !!list.length && styles.cellHasEvents, isToday && styles.cellToday, selected && styles.cellSelected]}
                  onPress={() => cal.select(key)}>
                  {isToday && <View style={styles.todayDot} />}
                  <Text style={[styles.cellText, key < cal.today && !list.length && styles.cellTextPast, isToday && styles.cellTextToday, selected && styles.selectedNumber]}>{Number(key.slice(8))}</Text>
                  <View style={styles.countRow}>{!!list.length && <View style={styles.countPill}><Text style={styles.countPillText}>{count || ''}{legacy ? '◇' : ''}</Text></View>}</View>
                </Pressable>;
              })}
            </View>
            {cal.totals.legacy > 0 && <Text style={styles.hint}>{tr('legacyMark')}</Text>}
            {cal.loading && <View style={styles.stateBox}><ActivityIndicator color={colors.green} /><Text style={styles.stateText}>{tr('loading')}</Text></View>}
            {cal.failed && <View style={styles.stateBox}><Text style={styles.errorText}>{tr('error')}</Text>{action(tr('retry'), cal.refresh)}</View>}
            {ready && <View style={styles.daySection}>
              <Text style={styles.dayTitle}>{civilDate(cal.selected).toLocaleDateString(locale, { weekday: 'long', day: 'numeric', month: 'long' })}</Text>
              {!selectedRows.length && <Text style={styles.emptyDay}>{tr(cal.totals.month + cal.totals.legacy > 0 ? 'emptyDay' : activeFilters ? 'noMatches' : 'emptyMonth')}</Text>}
            </View>}
          </>}
          renderItem={({ item }) => {
            const lines = entryLines(item, tr, locale);
            const title = entryTitle(item, tr);
            const type = item.type && fieldLabel('type', item.type, tr);
            return <Pressable accessibilityRole="button" style={styles.eventCard} onPress={() => navigation.navigate('AdminEventDetail',
              item.kind === 'event' ? { eventId: item.id } : { reservationId: item.id })}>
              <Text style={styles.eventTime}>{lines.when}</Text>
              <Text style={styles.dayTitle}>{title}</Text>
              {!!type && type !== title && <Text style={styles.eventPlace}>{type}</Text>}
              {lines.facts.map(([label, value]) => <Text key={label} style={styles.eventPlace}>{label} · {value}</Text>)}
              <Text style={styles.link}>{tr('detail')} ›</Text>
            </Pressable>;
          }} />}
      </SafeAreaView>
    </View>
  );
}

const makeStyles = (COLORS: typeof CLIENT_COLORS) => StyleSheet.create({
  controls: { flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'center', gap: 6, marginVertical: 8, paddingHorizontal: 12 },
  action: { minHeight: 44, paddingHorizontal: 12, alignItems: 'center', justifyContent: 'center', borderRadius: RADIUS.md, backgroundColor: COLORS.card, borderColor: COLORS.border, borderWidth: 1 },
  summary: { flexDirection: 'row', flexWrap: 'wrap', gap: 6, paddingHorizontal: SPACING.xl, marginBottom: 12 },
  summaryText: { fontSize: 12, color: COLORS.muted2, padding: 6, backgroundColor: COLORS.card2, borderRadius: 6 },
  // Encabezado de la tira del histórico: ocupa el renglón completo para que se
  // lea como un bloque aparte del resumen del mes.
  summaryTitle: { width: '100%', fontFamily: FONTS.bodySemiBold, fontSize: 12, color: COLORS.green },
  filterPanel: { marginHorizontal: 12, marginBottom: 10 },
  optionRow: { gap: 6, paddingVertical: 6 },
  link: { fontFamily: FONTS.bodySemiBold, color: COLORS.green, marginTop: 6 },
  container: { flex: 1, backgroundColor: COLORS.bg },
  header: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    paddingHorizontal: SPACING.xl, paddingVertical: 14,
    borderBottomWidth: 1, borderBottomColor: COLORS.border,
  },
  backBtn: {
    width: 44, height: 44, borderRadius: 12,
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
  },
  headerTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.text },
  hint: {
    textAlign: 'center', fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2,
    marginTop: 12, marginBottom: 2, paddingHorizontal: SPACING.xl,
  },
  monthNav: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    paddingHorizontal: SPACING.xl, paddingVertical: 12,
  },
  navBtn: {
    width: 44, height: 44, borderRadius: 10,
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
  },
  monthTitle: { flex: 1, paddingHorizontal: 6, textAlign: 'center', fontFamily: FONTS.bodySemiBold, fontSize: 20, color: COLORS.text },
  weekRow: { flexDirection: 'row', paddingHorizontal: 10, marginVertical: 6 },
  weekDay: { flex: 1, textAlign: 'center', fontFamily: FONTS.bodyMedium, fontSize: 12, color: COLORS.muted2 },
  grid: { flexDirection: 'row', flexWrap: 'wrap', paddingHorizontal: 10 },
  cell: {
    width: `${100 / 7}%`, minHeight: 54, paddingVertical: 4,
    alignItems: 'center', justifyContent: 'center',
    borderRadius: 10, marginVertical: 2,
  },
  cellHasEvents: { backgroundColor: 'rgba(0,230,118,0.12)', borderWidth: 1, borderColor: COLORS.green },
  cellToday: { borderWidth: 1.5, borderColor: COLORS.gold },
  cellSelected: { backgroundColor: COLORS.greenMuted, borderWidth: 2, borderColor: COLORS.green2 },
  selectedNumber: { fontFamily: FONTS.bodySemiBold, color: COLORS.text },
  todayDot: { position: 'absolute', top: 5, right: 5, height: 5, width: 5, borderRadius: 3, backgroundColor: COLORS.gold },
  cellText: { fontFamily: FONTS.bodyMedium, fontSize: 16, color: COLORS.text, fontVariant: ['tabular-nums'] },
  cellTextToday: { color: COLORS.gold },
  cellTextPast: { color: COLORS.muted2 },
  countRow: { minHeight: 16, marginTop: 2, justifyContent: 'center' },
  countPill: {
    minWidth: 16, paddingHorizontal: 4, minHeight: 15, borderRadius: 8,
    backgroundColor: COLORS.green,
    alignItems: 'center', justifyContent: 'center',
  },
  countPillText: { fontFamily: FONTS.bodySemiBold, fontSize: 9, color: COLORS.black },
  stateBox: { alignItems: 'center', paddingVertical: 28, paddingHorizontal: SPACING.xl, gap: 8 },
  stateText: { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2 },
  errorText: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.red, textAlign: 'center' },
  retryBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 12, color: COLORS.text },
  daySection: { paddingHorizontal: SPACING.xl, marginTop: 16 },
  dayTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text, marginBottom: 10 },
  emptyDay: { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2 },
  eventCard: {
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
    borderRadius: RADIUS.md, padding: 14, marginBottom: 8, marginHorizontal: SPACING.xl, gap: 4,
  },
  eventTime: { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.green },
  eventPlace: { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2 },
});
