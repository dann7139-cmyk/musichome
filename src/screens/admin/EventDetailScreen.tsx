import { ArrowLeft, Store, Volume2 } from 'lucide-react-native';
import React, { useCallback, useMemo, useState } from 'react';
import { ActivityIndicator, Alert, Image, Modal, Pressable, ScrollView, StyleSheet, Text, TextInput, View, useColorScheme } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { useTranslation } from 'react-i18next';
import * as ImagePicker from 'expo-image-picker';
import * as ImageManipulator from 'expo-image-manipulator';
import { supabase } from '../../config/supabase';
import { CLIENT_COLORS, COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import { useAuth } from '../../context/AuthContext';
import { canChangeCollector, canRegisterCash, detailLines, entryTitle, fieldLabel, loadDetail, needsAdminPrice, owedToProvider, providerLines, quoteIdOf, type Provider } from '../../../shared/adminCalendar';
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

  // Pedido 2026-12-22: "el calendario es donde me guío mejor" — poder darle
  // al grupo su parte del anticipo (sql/773 solo la anota en pending_balance,
  // no es la transferencia real) sin salir de aquí, en vez de cruzarse a
  // Finanzas → Transferencias. Mismo RPC y mismo patrón de foto que ya
  // existía ahí (FinancialScreen.tsx:811-866) — nada nuevo en el servidor.
  const [advanceModal, setAdvanceModal] = useState<Provider | null>(null);
  const [advanceAmount, setAdvanceAmount] = useState('');
  const [advanceReceiptUri, setAdvanceReceiptUri] = useState<string | null>(null);
  const [advanceSaving, setAdvanceSaving] = useState(false);

  const openAdvanceModal = (p: Provider) => {
    setAdvanceModal(p);
    setAdvanceAmount(String(owedToProvider(p) ?? ''));
    setAdvanceReceiptUri(null);
  };

  const pickAdvanceReceipt = async () => {
    const res = await ImagePicker.launchImageLibraryAsync({ mediaTypes: ['images'], quality: 0.8, allowsEditing: false });
    if (res.canceled || !res.assets?.[0]?.uri) return;
    try {
      const small = await ImageManipulator.manipulateAsync(
        res.assets[0].uri, [{ resize: { width: 1200 } }],
        { compress: 0.7, format: ImageManipulator.SaveFormat.JPEG },
      );
      setAdvanceReceiptUri(small.uri);
    } catch {
      setAdvanceReceiptUri(res.assets[0].uri);
    }
  };

  // sql/775 + sql/786 — registrar que el resto en efectivo YA se cobró, aquí
  // mismo. Quién cobró sale del plan que ya se eligió arriba (collector), que
  // es justo para lo que sirve ese selector; si hay que corregirlo a mano,
  // Finanzas → Anticipos sigue permitiendo elegir el rol al registrar.
  const [cashSaving, setCashSaving] = useState<string | null>(null);
  const registerCash = (p: Provider) => {
    const d = p.deposit;
    if (!d || d.remaining == null) return;
    const quienCobro: 'group' | 'admin' = d.collector === 'admin' ? 'admin' : 'group';
    const monto = Number(d.remaining);
    Alert.alert(
      tr('cashConfirmTitle', '¿Ya se cobró el efectivo?'),
      t('adminCalendarScreen.' + (quienCobro === 'admin' ? 'cashConfirmAdmin' : 'cashConfirmGroup'),
        { monto: monto.toLocaleString(locale) }),
      [
        { text: tr('cancel', 'Cancelar'), style: 'cancel' },
        {
          text: tr('cashConfirmYes', 'Sí, ya se cobró'),
          onPress: async () => {
            setCashSaving(p.reservation_id);
            try {
              const { data, error } = await supabase.rpc('register_event_cash_collection', {
                p_reservation_id: p.reservation_id,
                p_amount: monto,
                p_collected_by_role: quienCobro,
                p_note: null,
              });
              if (error || (data as any)?.ok === false) {
                const err = (data as any)?.error ?? error?.message;
                throw new Error(
                  err === 'already_collected'             ? 'Ese resto ya estaba registrado como cobrado.'
                  : err === 'event_not_finished'          ? 'El evento todavía no empieza.'
                  : err === 'amount_must_equal_remaining' ? 'El importe no coincide con el saldo. Recarga la pantalla.'
                  : err === 'payout_blocked'              ? 'Esa reserva tiene el pago detenido.'
                  : err === 'not_authorized'              ? 'No tienes permiso para registrar ese cobro.'
                  : err ?? 'No se pudo registrar el cobro.',
                );
              }
              Alert.alert(tr('cashRegistered', 'Cobro registrado'),
                Number((data as any).credited_to_group ?? 0) > 0
                  ? tr('cashRegisteredAdmin', 'Queda pendiente transferirle ese importe al proveedor.')
                  : tr('cashRegisteredGroup', 'Ese dinero es del proveedor, no te debe nada.'));
              query.refresh();
            } catch (e: any) {
              Alert.alert(tr('cashFailed', 'No se pudo registrar el cobro'), e.message ?? 'Intenta de nuevo.');
            } finally {
              setCashSaving(null);
            }
          },
        },
      ],
    );
  };

  const handleRegisterAdvance = async () => {
    if (!advanceModal) return;
    const numAmount = parseFloat(advanceAmount);
    if (!advanceAmount || isNaN(numAmount) || numAmount <= 0) {
      Alert.alert(tr('advanceFailed', 'No se pudo registrar el anticipo'), tr('advanceInvalidAmount', 'El importe no es válido.')); return;
    }
    if (!advanceReceiptUri) {
      Alert.alert(tr('advanceFailed', 'No se pudo registrar el anticipo'), tr('advanceMissingReceipt', 'Falta la foto del comprobante.')); return;
    }
    setAdvanceSaving(true);
    try {
      // El path solo necesita ser único y servir para la política de lectura
      // del grupo (rr_group_owner_read compara contra groups.id) — booking
      // trae group_id directo; si por lo que sea no vino, se busca en las
      // reservas del propio evento, que sí lo traen siempre.
      const groupId = advanceModal.booking?.group_id
        ?? detail?.entry.bookings.find(b => b.id === advanceModal.reservation_id)?.group_id
        ?? 'sin-grupo';
      const receiptPath = `${groupId}/advance_${advanceModal.reservation_id}_${Date.now()}.jpg`;
      const buf = await fetch(advanceReceiptUri).then(r => r.arrayBuffer());
      const { error: upErr } = await supabase.storage.from('refund-receipts')
        .upload(receiptPath, buf, { contentType: 'image/jpeg', upsert: true });
      if (upErr) throw new Error(upErr.message);
      const { data, error } = await supabase.rpc('admin_register_group_payment', {
        p_reservation_id: advanceModal.reservation_id,
        p_amount: numAmount,
        p_kind: 'advance',
        p_receipt_path: receiptPath,
        p_transferred_at: new Date().toISOString(),
      });
      if (error || (data as any)?.ok === false) {
        // Los códigos del RPC no se le enseñan crudos al Admin. Mismos textos
        // que ya usaba FinancialScreen para este mismo RPC.
        const err = (data as any)?.error ?? error?.message;
        throw new Error(
          err === 'exceeds_group_earnings'      ? 'Ese importe pasa de lo que le toca al proveedor.'
          : err === 'insufficient_wallet_bucket' ? 'Este grupo ya recibió ese dinero por otra vía — revisa su historial.'
          : err === 'payout_status_not_eligible' ? 'Este evento ya no admite anticipos.'
          : err === 'receipt_required'           ? 'Falta la foto del comprobante.'
          : err === 'transferred_at_required'    ? 'Falta la fecha de la transferencia.'
          : err === 'not_admin'                  ? 'Tu cuenta no tiene permiso para registrar pagos.'
          : err ?? 'No se pudo registrar.',
        );
      }
      Alert.alert(tr('advanceRegistered', 'Anticipo registrado'), tr('groupNotified', 'Se le avisó al grupo.'));
      setAdvanceModal(null); setAdvanceAmount(''); setAdvanceReceiptUri(null);
      query.refresh();
    } catch (e: any) {
      Alert.alert(tr('advanceFailed', 'No se pudo registrar el anticipo'), e.message ?? 'Intenta de nuevo.');
    } finally {
      setAdvanceSaving(false);
    }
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
            {/* Pedido 2026-12-22: desde el calendario se debe ver y mover TODO
                el evento. Una fiesta se cotiza en lote — hasta que el último
                servicio no tenga precio, el cliente no ve ni un peso — así que
                aquí se marca cuáles son de fiesta y cuáles esperan precio. */}
            {p.party && <Text style={s.partyBadge}>{tr('partyBadge', '🎉 Arma mi fiesta')}</Text>}
            {providerLines(p, tr, locale).map(([label, value], i) => <Text key={i} style={s.eventClient}>{label} · {value}</Text>)}
            {needsAdminPrice(p) && (
              <>
                {p.party && <Text style={s.partyWait}>{tr('partyWaiting', 'El cliente no ve ningún precio hasta que todos los servicios coticen.')}</Text>}
                <Pressable
                  accessibilityRole="button"
                  style={s.priceBtn}
                  onPress={() => navigation.navigate('AdminManagedQuotes', { quoteId: quoteIdOf(p) })}
                >
                  <Text style={s.advanceBtnText}>🏷️ {tr('setPrice', 'Poner precio')}</Text>
                </Pressable>
              </>
            )}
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
            {!!owedToProvider(p) && owedToProvider(p)! > 0 && (
              <Pressable
                accessibilityRole="button"
                style={s.advanceBtn}
                onPress={() => openAdvanceModal(p)}
              >
                <Text style={s.advanceBtnText}>
                  {/* Ya hubo una entrega: lo que queda ya no es "el anticipo",
                      es el resto que le falta. Decirle anticipo mentiría. */}
                  💵 {Number(p.deposit?.transferred_to_group ?? 0) > 0
                    ? tr('payRest', 'Pagarle lo que falta')
                    : tr('giveAdvance', 'Dar su anticipo')} · {owedToProvider(p)!.toLocaleString(locale)} {p.booking?.currency_code ?? p.currency_code ?? ''}
                </Text>
              </Pressable>
            )}
            {canRegisterCash(p) && (
              <Pressable
                accessibilityRole="button"
                disabled={cashSaving === p.reservation_id}
                style={[s.cashBtn, cashSaving === p.reservation_id && { opacity: 0.5 }]}
                onPress={() => registerCash(p)}
              >
                <Text style={s.cashBtnText}>
                  {cashSaving === p.reservation_id
                    ? tr('saving', 'Guardando…')
                    : `💵 ${tr('registerCash', 'Ya me pagaron el resto')} · ${Number(p.deposit!.remaining).toLocaleString(locale)} ${p.booking?.currency_code ?? p.currency_code ?? ''}`}
                </Text>
              </Pressable>
            )}
          </View>)}
        </>}
    </ScrollView>

    <Modal visible={!!advanceModal} transparent animationType="slide" onRequestClose={() => setAdvanceModal(null)}>
      <View style={s.modalOverlay}>
        <View style={s.modalSheet}>
          <Text style={s.modalTitle}>
            {Number(advanceModal?.deposit?.transferred_to_group ?? 0) > 0
              ? tr('payRest', 'Pagarle lo que falta')
              : tr('giveAdvance', 'Dar su anticipo')}
          </Text>
          <Text style={s.collectorLabel}>{tr('amount', 'Importe')}</Text>
          <TextInput
            value={advanceAmount}
            onChangeText={setAdvanceAmount}
            keyboardType="decimal-pad"
            style={s.modalInput}
          />
          <Pressable style={s.modalPhotoBtn} onPress={pickAdvanceReceipt}>
            {advanceReceiptUri
              ? <Image source={{ uri: advanceReceiptUri }} style={s.modalPhotoPreview} />
              : <Text style={s.modalPhotoBtnText}>{tr('advanceReceipt', 'Foto de comprobante')}</Text>}
          </Pressable>
          <View style={s.modalActions}>
            <Pressable style={[s.modalBtn, { backgroundColor: colors.card2 }]} onPress={() => setAdvanceModal(null)} disabled={advanceSaving}>
              <Text style={s.collectorBtnText}>{tr('cancel', 'Cancelar')}</Text>
            </Pressable>
            <Pressable style={[s.modalBtn, { backgroundColor: colors.green }, advanceSaving && { opacity: 0.6 }]} onPress={handleRegisterAdvance} disabled={advanceSaving}>
              <Text style={[s.collectorBtnText, { color: colors.bg }]}>{advanceSaving ? tr('saving', 'Guardando…') : tr('save', 'Guardar')}</Text>
            </Pressable>
          </View>
        </View>
      </View>
    </Modal>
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
  // Dar el anticipo real al grupo (admin_register_group_payment), sin salir
  // del calendario. Pedido 2026-12-22.
  advanceBtn: {
    marginTop: 10, minHeight: 44, justifyContent: 'center', alignItems: 'center',
    borderRadius: RADIUS.md, backgroundColor: COLORS.green,
  },
  advanceBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.bg },
  partyBadge: {
    alignSelf: 'flex-start', marginBottom: 4,
    fontFamily: FONTS.bodySemiBold, fontSize: 11.5, color: COLORS.green,
  },
  partyWait: { fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.muted2, marginTop: 4, lineHeight: 16 },
  priceBtn: {
    marginTop: 8, backgroundColor: COLORS.green, borderRadius: RADIUS.full,
    paddingVertical: 10, alignItems: 'center',
  },
  cashBtn: {
    marginTop: 8, minHeight: 44, justifyContent: 'center', alignItems: 'center',
    borderRadius: RADIUS.md, borderWidth: 1.5, borderColor: COLORS.green,
    backgroundColor: 'rgba(0,230,118,0.12)', paddingHorizontal: 10,
  },
  cashBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.green, textAlign: 'center' },
  modalOverlay: { flex: 1, backgroundColor: 'rgba(0,0,0,0.6)', justifyContent: 'flex-end' },
  modalSheet: { backgroundColor: COLORS.card, borderTopLeftRadius: RADIUS.xl, borderTopRightRadius: RADIUS.xl, padding: SPACING.xl, gap: 10 },
  modalTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.text },
  modalInput: {
    borderWidth: 1, borderColor: COLORS.border, borderRadius: RADIUS.md,
    paddingHorizontal: 12, paddingVertical: 10, fontFamily: FONTS.body, fontSize: 15, color: COLORS.text,
  },
  modalPhotoBtn: {
    minHeight: 100, borderRadius: RADIUS.md, borderWidth: 1, borderColor: COLORS.border,
    borderStyle: 'dashed', alignItems: 'center', justifyContent: 'center', overflow: 'hidden',
  },
  modalPhotoBtnText: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2 },
  modalPhotoPreview: { width: '100%', height: 140 },
  modalActions: { flexDirection: 'row', gap: 8, marginTop: 6 },
  modalBtn: { flex: 1, minHeight: 44, borderRadius: RADIUS.full, alignItems: 'center', justifyContent: 'center' },
});
