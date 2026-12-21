/**
 * GroupQuoteDetailScreen — wrapper delgado.
 * Toda la lógica de negocio vive aquí; el UI se delega a QuoteFormShared.
 */
import React, { useEffect, useState } from 'react';
import { Alert, Linking, Platform, StyleSheet, Text, View } from 'react-native';
import { Pressable } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { ArrowLeft } from 'lucide-react-native';
import { supabase } from '../../config/supabase';
import { COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import { containsBlockedContact } from '../../utils/contentModeration';
import { analyzeMessage } from '../../utils/phoneFilter';
import i18n from '../../i18n';
import QuoteFormShared, { GroupMember } from '../../components/quote/QuoteFormShared';
import ClientProfileModal from '../../components/requests/ClientProfileModal';
import { calcClientPrice } from '../../utils/calculations';
import { maxExtraHoursAfter } from '../../utils/logistics';
import { categoryKeyForGenre, FLAT_RATE_CATEGORIES } from '../../constants/providerCategories';
import { stateToCountry } from '../../utils/locationUtils';

export default function GroupQuoteDetailScreen({ route, navigation }: any) {
  const { quote: initialQuote } = route.params as { quote: any };
  const [quote, setQuote] = useState(initialQuote);
  const [profileClientId, setProfileClientId] = useState<string | null>(null);

  const [pricePerHour, setPricePerHour] = useState(quote.price_per_hour?.toString() ?? '');
  const [travelCost,   setTravelCost]   = useState(quote.travel_cost?.toString() ?? '0');
  const [overtime1h,   setOvertime1h]   = useState(
    quote.overtime_1h_price ? Math.round(quote.overtime_1h_price / 1.20).toString() : ''
  );
  const [overtime2h,   setOvertime2h]   = useState(
    quote.overtime_2h_price ? Math.round(quote.overtime_2h_price / 1.20).toString() : ''
  );
  const [overtime3h,   setOvertime3h]   = useState(
    quote.overtime_3h_price ? Math.round(quote.overtime_3h_price / 1.20).toString() : ''
  );
  const [groupNotes,   setGroupNotes]   = useState(quote.group_notes ?? '');
  const [notesWarn,    setNotesWarn]    = useState(false);
  const [numIntegrantes, setNumIntegrantes] = useState(
    quote.num_integrantes?.toString() ?? '1',
  );
  const [memberAmounts, setMemberAmounts] = useState<string[]>(() => {
    if (quote.member_distribution?.length) {
      return (quote.member_distribution as any[]).map((m: any) => m.amount?.toString() ?? '');
    }
    return [''];
  });
  const [loading,      setLoading]      = useState(false);
  const [isOwner,      setIsOwner]      = useState<boolean | null>(null);
  // Categoría real del grupo (Comida/Renta/Payasos/Fotógrafos/etc.) — para
  // mostrarle al proveedor los campos de category_details que le aplican
  // (2026-09-05, sql/623). null hasta que se resuelva el fetch de abajo.
  const [groupGenre,   setGroupGenre]   = useState<string | null>(null);
  const [groupCountry, setGroupCountry] = useState<string | null>(null);
  const [ownerName,    setOwnerName]    = useState<string>('');
  const [groupMembers, setGroupMembers] = useState<GroupMember[]>([]);
  // sql/591 — "¿otro proveedor de este mismo evento ya tiene el equipo
  // grande que a mí me falta?" Solo tiene sentido consultarlo mientras la
  // cotización sigue pendiente de respuesta (una vez respondida, coordinar
  // ya no cambia nada de lo que se le mandó al cliente).
  const [soundCoordination, setSoundCoordination] = useState<any>(null);
  // El grupo tiene otra tocada DESPUÉS ese día → sin horas extra en este evento
  const [boxedIn,      setBoxedIn]      = useState(false);

  useEffect(() => {
    maxExtraHoursAfter({
      groupId:       quote.group_id,
      eventDate:     quote.event_date,
      eventTime:     quote.event_time,
      durationHours: quote.duration_hours,
    }).then(cap => setBoxedIn(cap <= 0));
  }, []);

  useEffect(() => {
    if (quote.status !== 'pending') return;
    // sql/591 (no aplicado todavía) — la RPC puede no existir en producción;
    // si falla o no tiene el shape esperado, simplemente no se muestra el
    // banner (comportamiento idéntico al actual, sin romper nada).
    supabase.rpc('group_get_sound_coordination', { p_quote_id: quote.id })
      .then(({ data, error }) => { if (!error && data?.needed) setSoundCoordination(data); });
  }, [quote.id, quote.status]);

  useEffect(() => {
    supabase.auth.getUser().then(async ({ data }) => {
      if (!data.user) return;
      const { data: grp } = await supabase
        .from('groups').select('owner_id, genre, country').eq('id', quote.group_id).single();
      const ownerIsCurrentUser = grp?.owner_id === data.user.id;
      setIsOwner(ownerIsCurrentUser);
      setGroupGenre(grp?.genre ?? null);
      setGroupCountry(grp?.country ?? null);

      const [{ data: ownerProfile }, { data: memberships }] = await Promise.all([
        supabase.from('profiles').select('id, full_name, avatar_url').eq('id', grp?.owner_id).single(),
        supabase
          .from('job_invitations')
          .select('invited_user_id')
          .eq('group_id', quote.group_id)
          .eq('status', 'accepted')
          .is('event_id', null),
      ]);

      if (ownerProfile?.full_name) setOwnerName(ownerProfile.full_name);

      const memberIds = (memberships ?? []).map((m: any) => m.invited_user_id).filter(Boolean);
      let memberProfiles: any[] = [];
      if (memberIds.length > 0) {
        const { data: profiles } = await supabase
          .from('profiles')
          .select('id, full_name, avatar_url')
          .in('id', memberIds);
        memberProfiles = profiles ?? [];
      }

      const memberList: GroupMember[] = [];
      if (ownerProfile) memberList.push({ ...ownerProfile, isOwner: true });
      const seenIds = new Set<string>(ownerProfile ? [ownerProfile.id] : []);
      memberProfiles.forEach((p: any) => {
        if (!seenIds.has(p.id)) {
          seenIds.add(p.id);
          memberList.push({ ...p, isOwner: false });
        }
      });
      setGroupMembers(memberList);

      if (quote.status === 'pending' && !quote.num_integrantes) {
        const total = memberList.length || 1;
        setNumIntegrantes(String(total));
        setMemberAmounts(Array.from({ length: Math.max(0, total - 1) }, () => ''));
      }
    });
  }, []);

  const isReadOnly = quote.status !== 'pending';

  // Comida/Renta cobran por contrato, no por hora (2026-09-05) — ver
  // providerCategories.ts FLAT_RATE_CATEGORIES.
  const categoryKey = categoryKeyForGenre(groupGenre);
  const isFlatRate  = categoryKey != null && FLAT_RATE_CATEGORIES.has(categoryKey);

  // ── Cálculos ──────────────────────────────────────────────────────────────
  const pph     = parseFloat(pricePerHour) || 0;
  const travel  = parseFloat(travelCost)   || 0;
  const hours   = quote.duration_hours ?? 3;
  const base    = isFlatRate ? pph : pph * hours;
  const total   = base + travel;
  const contadoPublico = total > 0 ? calcClientPrice(total) : 0;
  const commission     = contadoPublico - total;
  const commPct        = '20';
  const earnings       = total;

  const numIntegrantesNum = parseInt(numIntegrantes) || 1;
  const numAdditional     = Math.max(0, numIntegrantesNum - 1);
  const memberTotal       = memberAmounts.reduce((sum, v) => sum + (parseFloat(v) || 0), 0);
  const ownerNet          = Math.max(earnings - memberTotal, 0);

  const ot1Val = parseFloat(overtime1h) || 0;
  const ot2Val = parseFloat(overtime2h) || 0;
  const ot3Val = parseFloat(overtime3h) || 0;
  const ot1ClientPrice = ot1Val > 0 ? calcClientPrice(ot1Val) : 0;
  const ot2ClientPrice = ot2Val > 0 ? calcClientPrice(ot2Val) : 0;
  const ot3ClientPrice = ot3Val > 0 ? calcClientPrice(ot3Val) : 0;

  // El evento puede ser en otro país (sql/657) — no forzar "México" aquí,
  // rompía el mapa para eventos en EE.UU. stateToCountry cae a 'México' por
  // defecto si no reconoce el texto, así que solo se usa si hay algo que leer.
  const eventCountry = quote.event_estado ? stateToCountry(quote.event_estado) : null;
  const isCrossBorderEvent = !!groupCountry && !!eventCountry && eventCountry !== groupCountry;

  const openInMaps = () => {
    const addr = encodeURIComponent(
      `${quote.event_address}, ${quote.event_municipio}, ${quote.event_estado}, ${eventCountry ?? groupCountry ?? 'México'}`
    );
    Linking.openURL(`https://maps.google.com/maps?q=${addr}`);
  };

  const updateMemberAmount = (idx: number, val: string) => {
    setMemberAmounts(prev => {
      const next = [...prev];
      next[idx] = val.replace(/[^0-9.]/g, '');
      return next;
    });
  };

  const autoDistributeEqual = () => {
    if (numAdditional <= 0 || earnings <= 0) return;
    const perMember = Math.floor(earnings / numIntegrantesNum);
    setMemberAmounts(Array.from({ length: numAdditional }, () => String(perMember)));
  };

  // Con otra tocada después, o si la categoría cobra por contrato (Comida/
  // Renta), los paquetes de horas extra no aplican.
  const canSend = () => pph > 0 && (isFlatRate || boxedIn || (!!overtime1h && !!overtime2h && !!overtime3h));

  const handleSendQuote = async () => {
    if (notesWarn || containsBlockedContact(groupNotes)) {
      Alert.alert(i18n.t('moderation.title'), i18n.t('moderation.no_contact'));
      return;
    }
    if (!canSend()) {
      Alert.alert('Precio requerido', 'Ingresa el precio por hora del servicio.');
      return;
    }

    const memberDistribution = memberAmounts
      .map((amt, i) => ({ integrante: i + 1, amount: parseFloat(amt) || 0 }))
      .filter(m => m.amount > 0);

    Alert.alert(
      'Confirmar cotización',
      `Tu ganancia neta: $${total.toLocaleString()} MXN\n\nEsta cotización se enviará al cliente.`,
      [
        { text: 'Cancelar', style: 'cancel' },
        {
          text: 'Enviar',
          onPress: async () => {
            setLoading(true);
            // Se pide de vuelta el estado REAL en vez de darlo por hecho. En una
            // cotización de "Arma mi fiesta" el servidor NO la deja en 'quoted':
            // el trigger zz_party_stage guarda la respuesta aparte y la deja en
            // 'party_answered' hasta que estén todas, para que el cliente vea
            // todos los precios juntos y no de uno en uno. Asumir 'quoted' hacía
            // que el grupo viera su precio en pantalla y al recargar le
            // pareciera que se había perdido.
            const { data: actualizada, error } = await supabase
              .from('quotes')
              .update({
                status:              'quoted',
                price_per_hour:      pph,
                base_price:          base,
                travel_cost:         travel,
                commission_amount:   commission,
                commission_pct:      parseFloat(commPct),
                total_amount:        contadoPublico,
                group_earnings:      total,
                overtime_1h_price:   boxedIn ? null : ot1ClientPrice,
                overtime_2h_price:   boxedIn ? null : ot2ClientPrice,
                overtime_3h_price:   boxedIn ? null : ot3ClientPrice,
                num_integrantes:     parseInt(numIntegrantes),
                member_distribution: memberDistribution,
                group_notes:         groupNotes.trim() || null,
              })
              .eq('id', quote.id)
              .select('status, total_amount')
              .single();

            const esFiesta = actualizada?.status === 'party_answered';

            if (!error) {
              await supabase.from('notifications').insert({
                user_id: quote.client_id,
                type:    'quote_received',
                title:   '📋 Recibiste una cotización',
                body:    `${quote.group?.name ?? 'El grupo'} respondió tu solicitud. Total: $${contadoPublico.toLocaleString()} MXN. Toca para aceptar o cancelar.`,
                data:    { quote_id: quote.id },
              });

              const { data: members } = await supabase
                .from('job_invitations')
                .select('invited_user_id')
                .eq('group_id', quote.group_id)
                .eq('status', 'accepted')
                .is('event_id', null);

              if (members && members.length > 0) {
                await supabase.from('notifications').insert(
                  members.map((m: any) => ({
                    user_id: m.invited_user_id,
                    type:    'quote_sent_to_client',
                    title:   '📋 Cotización enviada al cliente',
                    body:    `El dueño envió la cotización. Tu ganancia neta: $${total.toLocaleString()} MXN.`,
                    data:    { quote_id: quote.id },
                  }))
                );
              }
            }

            setLoading(false);
            if (error) {
              // El trigger de fiesta rechaza con motivos concretos. Decirle al
              // grupo "no se pudo enviar" a secas lo deja sin saber qué hacer,
              // y en el caso de 'already_answered' lo invita a reintentar algo
              // que ya está hecho.
              const motivo = error.message ?? '';
              Alert.alert(
                'Error',
                motivo.includes('already_answered')
                  ? 'Ya habías respondido esta cotización. Tu respuesta sigue guardada; se le muestra al cliente junto con las de los demás proveedores de su fiesta.'
                  : motivo.includes('invalid_party_answer')
                    ? 'Revisa los importes: el total tiene que ser exactamente tu ganancia más la comisión.'
                    : motivo.includes('party_incomplete')
                      ? 'Esa fiesta todavía no está completa, así que aún no se puede aceptar.'
                      : 'No se pudo enviar la cotización.',
              );
            } else {
              setQuote((prev: any) => ({
                ...prev,
                status:       actualizada?.status ?? 'quoted',
                total_amount: actualizada?.total_amount ?? contadoPublico,
              }));
              Alert.alert(
                esFiesta ? '✅ Respuesta registrada' : '✅ Cotización enviada',
                esFiesta
                  // El trigger party_single suprime el aviso al cliente a
                  // propósito: en una fiesta se le avisa UNA vez, con todos los
                  // precios juntos. Prometerle aquí que "el cliente recibirá una
                  // notificación" sería falso.
                  ? 'Tu precio quedó guardado. El cliente lo verá junto con el de los demás proveedores de su fiesta, no de uno en uno.'
                  : 'El cliente recibirá una notificación con tu propuesta.',
                [{ text: 'OK', onPress: () => navigation.goBack() }],
              );
            }
          },
        },
      ],
    );
  };

  const handleDecline = async () => {
    Alert.alert(
      'Rechazar solicitud',
      '¿Estás seguro de que quieres rechazar esta cotización?',
      [
        { text: 'Cancelar', style: 'cancel' },
        {
          text: 'Rechazar',
          style: 'destructive',
          onPress: async () => {
            setLoading(true);
            await supabase.from('quotes').update({ status: 'rejected' }).eq('id', quote.id);
            setLoading(false);
            navigation.goBack();
          },
        },
      ],
    );
  };

  const handleNotesChange = (v: string) => {
    setGroupNotes(v);
    setNotesWarn(containsBlockedContact(v));
  };

  const eventDateStr = new Date(quote.event_date + 'T12:00:00').toLocaleDateString('es-MX', {
    weekday: 'long', year: 'numeric', month: 'long', day: 'numeric',
  });
  const durationLabel = `${hours} hora${hours !== 1 ? 's' : ''}`;
  const clientCreatedAt = new Date(quote.created_at).toLocaleDateString('es-MX', {
    day: 'numeric', month: 'long', year: 'numeric',
  });

  return (
    <View style={s.root}>
      <SafeAreaView edges={['top']} style={s.header}>
        <Pressable style={s.backBtn} onPress={() => navigation.goBack()}>
          <ArrowLeft size={20} color={COLORS.text} />
        </Pressable>
        <Text style={[s.headerTitle, { flex: 1 }]}>Solicitud de cotización</Text>
      </SafeAreaView>

      {isCrossBorderEvent && (
        <View style={s.crossBorderBanner}>
          <Text style={s.crossBorderBannerText}>📍 Este evento es en {eventCountry}</Text>
        </View>
      )}

      <QuoteFormShared
        mode="quote"
        // Financial
        earnings={earnings}
        contadoPublico={contadoPublico}
        commission={commission}
        commPct={commPct}
        ownerNet={ownerNet}
        // Quote state
        isReadOnly={isReadOnly}
        quoteStatus={quote.status}
        isOwner={isOwner}
        ownerName={ownerName}
        // Event info
        eventType={quote.event_type}
        eventDateStr={eventDateStr}
        eventTime={quote.event_time}
        durationLabel={durationLabel}
        numPersonas={quote.num_personas}
        comments={quote.comments}
        // Location
        quoteId={quote.id}
        eventAddress={quote.event_address}
        eventLatitude={quote.latitude ?? null}
        eventLongitude={quote.longitude ?? null}
        eventMunicipio={quote.event_municipio}
        eventEstado={quote.event_estado}
        onOpenMaps={openInMaps}
        // Venue
        venueCovered={quote.venue_covered}
        venueSize={quote.venue_size}
        needsSound={quote.needs_sound}
        needsLighting={quote.needs_lighting}
        soundCoordination={soundCoordination}
        needsStage={quote.needs_stage}
        needsLed={quote.needs_led}
        categoryKey={categoryKey}
        categoryDetails={quote.category_details}
        isFlatRate={isFlatRate}
        // Client card — foto + Ver perfil, como ExpressCard
        clientName={quote.client?.full_name ?? 'Cliente'}
        clientCreatedAt={clientCreatedAt}
        clientAvatarUrl={quote.client?.avatar_url ?? null}
        onViewClientProfile={quote.client_id ? () => setProfileClientId(quote.client_id) : undefined}
        // Form state
        pricePerHour={pricePerHour}
        onPriceChange={setPricePerHour}
        travelCost={travelCost}
        onTravelChange={setTravelCost}
        overtime1h={overtime1h}
        overtime2h={overtime2h}
        overtime3h={overtime3h}
        onOt1Change={setOvertime1h}
        onOt2Change={setOvertime2h}
        onOt3Change={setOvertime3h}
        groupNotes={groupNotes}
        onNotesChange={handleNotesChange}
        notesWarn={notesWarn}
        // Computed hints
        hours={hours}
        pph={pph}
        base={base}
        travel={travel}
        ot1Val={ot1Val}
        ot2Val={ot2Val}
        ot3Val={ot3Val}
        ot1ClientPrice={ot1ClientPrice}
        ot2ClientPrice={ot2ClientPrice}
        ot3ClientPrice={ot3ClientPrice}
        // Members
        groupMembers={groupMembers}
        memberAmounts={memberAmounts}
        onMemberAmountChange={updateMemberAmount}
        onAutoDistribute={autoDistributeEqual}
        numAdditional={numAdditional}
        // Overtime
        isOvertimeRequired={false}
        hideOvertime={boxedIn}
        // Actions
        canSend={canSend()}
        loading={loading}
        onSend={handleSendQuote}
        onDecline={handleDecline}
      />

      {/* Perfil público del cliente (RPC 435 — sin teléfono/email) */}
      <ClientProfileModal clientId={profileClientId} onClose={() => setProfileClientId(null)} />
    </View>
  );
}

const s = StyleSheet.create({
  root: { flex: 1, backgroundColor: COLORS.bg },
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
  headerTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.text },
  crossBorderBanner: {
    backgroundColor: COLORS.greenMuted, paddingVertical: 8, paddingHorizontal: SPACING.xl,
  },
  crossBorderBannerText: { fontFamily: FONTS.bodyMedium, fontSize: 12, color: COLORS.green },
});
