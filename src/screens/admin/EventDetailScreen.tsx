import { ArrowLeft, Store, Volume2 } from 'lucide-react-native';
import React, { useCallback, useMemo } from 'react';
import { ActivityIndicator, Pressable, ScrollView, StyleSheet, Text, View, useColorScheme } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { useTranslation } from 'react-i18next';
import { supabase } from '../../config/supabase';
import { CLIENT_COLORS, COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import { useAuth } from '../../context/AuthContext';
import { detailLines, entryTitle, fieldLabel, loadDetail, providerLines } from '../../../shared/adminCalendar';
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
});
