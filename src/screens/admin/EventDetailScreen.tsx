import { ArrowLeft, Store, Volume2 } from 'lucide-react-native';
import React, { useCallback, useMemo, useState } from 'react';
import { ActivityIndicator, Alert, Pressable, ScrollView, StyleSheet, Text, View, useColorScheme } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { useTranslation } from 'react-i18next';
import { supabase } from '../../config/supabase';
import { CLIENT_COLORS, COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import { useAuth } from '../../context/AuthContext';
import { canChangeCollector, detailLines, entryTitle, fieldLabel, loadDetail, providerLines } from '../../../shared/adminCalendar';
import { useCalendarRead } from '../../../shared/useAdminCalendar';

export default function AdminEventDetailScreen({ navigation, route }: any) {
  const { t, i18n } = useTranslation();
  const tr = (key: string, fallback?: string) => t('adminCalendarScreen.' + key, { defaultValue: fallback ?? key });
  const locale = i18n.language?.startsWith('en') ? 'en-US' : 'es-MX';
  const kind = route.params?.eventId ? 'event' : 'reservation';
  const id = route.params?.eventId ?? route.params?.reservationId;
  const { profile, user } = useAuth();
  const allowed = profile?.role === 'admin' && profile.id === user?.id;
  const read = useCallback((signal: AbortSignal) => loadDetail(supabase, kind, id, signal), [kind, id]);
  const query = useCalendarRead(read, allowed && !!id, profile?.id);
  const detail = query.value;
  const colors = useColorScheme() === 'light' ? CLIENT_COLORS : COLORS;
  const s = useMemo(() => makeStyles(colors), [colors]);
  const lines = detail && detailLines(detail, tr, locale);

  // sql/775 + sql/780 — El Admin decide aquí mismo si va él a cobrar el resto
  // en efectivo, sin salir del calendario. Antes había que cruzarse a
  // Finanzas → Anticipos para lo mismo.
  //
  // Es la ÚNICA escritura de esta pantalla, que por lo demás sigue siendo de
  // lectura. Se apoya en canChangeCollector, que replica las guardas del RPC
  // para no ofrecer un botón que el servidor vaya a rechazar; aun así se lee
  // la respuesta, porque entre que se dibuja y se toca alguien pudo registrar
  // el cobro desde otra pantalla.
  const [saving, setSaving] = useState<string | null>(null);
  const setCollector = async (reservationId: string, collector: 'group' | 'admin') => {
    if (saving) return;
    setSaving(reservationId);
    const { data, error } = await supabase.rpc('admin_set_remaining_collector', {
      p_reservation_id: reservationId,
      p_collector: collector,
    });
    setSaving(null);
    if (error || !data?.ok) {
      Alert.alert(tr('collectorFailed'), String(data?.detalle ?? data?.error ?? error?.message ?? ''));
      return;
    }
    Alert.alert(tr('collectorSaved'));
    query.refresh();
  };
  return <SafeAreaView edges={['top']} style={s.container}>
    <View style={s.header}>
      <Pressable accessibilityRole="button" accessibilityLabel={tr('back')} onPress={() => navigation.goBack()} hitSlop={12}>
        <ArrowLeft size={22} color={colors.text} />
      </Pressable>
      <Text style={s.headerTitle}>{t('adminEventDetailScreen.headerTitle')}</Text>
      <View style={{ width: 22 }} />
    </View>
    <ScrollView contentContainerStyle={s.body}>
      {!allowed ? <Text style={s.eventClient}>{tr('restricted')}</Text>
        : !id ? <Text style={s.eventClient}>{tr('notFound')}</Text>
        : query.loading ? <ActivityIndicator color={colors.green} />
        : query.failed ? <View style={s.eventCard}>
          <Text style={s.eventDate}>{tr('error')}</Text>
          <Pressable accessibilityRole="button" onPress={query.refresh} style={s.retry}><Text style={s.eventDate}>{tr('retry')}</Text></Pressable>
        </View>
        : !detail || !lines ? <Text style={s.eventDate}>{tr('notFound')}</Text>
        : <>
          <View style={s.eventCard}>
            <Text style={s.eventDate}>{entryTitle(detail.entry, tr)}</Text>
            <Text style={s.eventDate}>{lines.when}</Text>
            {(!!detail.entry.name || detail.entry.kind === 'reservation') && !!detail.entry.type && <Text style={s.eventClient}>{fieldLabel('type', detail.entry.type, tr)}</Text>}
            {!!detail.address && <Text style={s.eventAddress}>📍 {detail.address}</Text>}
            {lines.facts.map(([label, value]) => <Text key={label} style={s.eventClient}>{label} · {value}</Text>)}
          </View>
          {detail.sound?.needs_review && <View style={s.soundAlert}>
            <Volume2 size={18} color={colors.orange} />
            <View style={{ flex: 1 }}>
              <Text style={s.soundAlertText}>{tr('soundReview')}{detail.sound.max_needs_sound ? ' · ' + tr('equipment.' + detail.sound.max_needs_sound, detail.sound.max_needs_sound) : ''}</Text>
              {!!detail.sound.requested_by?.length && <Text style={s.soundAlertSub}>{t('adminEventDetailScreen.soundRequestedBy', { names: detail.sound.requested_by.join(', ') })}</Text>}
            </View>
          </View>}
          <Text style={s.sectionTitle}>{tr('contractsAndQuotes')} · {detail.providers.length}</Text>
          {detail.providers.map(p => <View key={p.reservation_id} style={s.providerCard}>
            <View style={s.providerRow}><Store size={16} color={colors.muted2} /><Text style={s.providerName}>{p.group_name || '—'}</Text></View>
            {providerLines(p, tr, locale).map(([label, value], i) => <Text key={i} style={s.eventClient}>{label} · {value}</Text>)}
            {canChangeCollector(p) && <View style={s.collectorBox}>
              <Text style={s.collectorLabel}>{tr('collectorChange')}</Text>
              <View style={s.collectorRow}>
                {(['group', 'admin'] as const).map(opt => {
                  const active = (p.deposit?.collector ?? 'group') === opt;
                  return <Pressable
                    key={opt}
                    accessibilityRole="button"
                    accessibilityState={{ selected: active, disabled: saving === p.reservation_id }}
                    disabled={saving === p.reservation_id}
                    onPress={() => setCollector(p.reservation_id, opt)}
                    style={[s.collectorBtn, active && s.collectorBtnOn, saving === p.reservation_id && { opacity: 0.5 }]}
                  >
                    <Text style={[s.collectorBtnText, active && s.collectorBtnTextOn]}>
                      {opt === 'admin' ? tr('collectorMeGo') : tr('collector.group')}
                    </Text>
                  </Pressable>;
                })}
              </View>
            </View>}
          </View>)}
        </>}
    </ScrollView>
  </SafeAreaView>;
}

const makeStyles = (COLORS: typeof CLIENT_COLORS) => StyleSheet.create({
  retry: { paddingVertical: 12, minHeight: 44 },
  container: { flex: 1, backgroundColor: COLORS.bg },
  header: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    paddingHorizontal: SPACING.xl, paddingBottom: 12,
  },
  headerTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.text },
  body: { padding: SPACING.xl, gap: 14 },
  eventCard: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg, borderWidth: 1,
    borderColor: COLORS.border, padding: 16, gap: 6,
  },
  eventDate: { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.text },
  eventAddress: { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2 },
  eventClient: { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2 },
  soundAlert: {
    flexDirection: 'row', alignItems: 'center', gap: 10,
    backgroundColor: 'rgba(255,152,0,0.12)', borderWidth: 1, borderColor: COLORS.orange + '50',
    borderRadius: RADIUS.lg, padding: 14,
  },
  soundAlertText: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.orange },
  soundAlertSub: { fontFamily: FONTS.body, fontSize: 11, color: COLORS.orange, opacity: 0.8, marginTop: 2 },
  sectionTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text, marginTop: 4 },
  providerCard: {
    backgroundColor: COLORS.card2, borderRadius: RADIUS.lg, borderWidth: 1,
    borderColor: COLORS.border, padding: 14, gap: 8,
  },
  providerRow: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', gap: 8 },
  providerName: { flex: 1, fontFamily: FONTS.bodyMedium, fontSize: 14, color: COLORS.text },
  // sql/780 — selector de quién cobra el resto en efectivo.
  collectorBox: { marginTop: 10, paddingTop: 10, borderTopWidth: 1, borderTopColor: COLORS.border, gap: 8 },
  collectorLabel: { fontFamily: FONTS.bodySemiBold, fontSize: 12, color: COLORS.muted2 },
  collectorRow: { flexDirection: 'row', gap: 8 },
  collectorBtn: {
    flex: 1, minHeight: 44, justifyContent: 'center', alignItems: 'center',
    paddingHorizontal: 10, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border, backgroundColor: COLORS.card2,
  },
  collectorBtnOn: { borderColor: COLORS.green, backgroundColor: 'rgba(0,230,118,0.12)' },
  collectorBtnText: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2, textAlign: 'center' },
  collectorBtnTextOn: { color: COLORS.green },
});
