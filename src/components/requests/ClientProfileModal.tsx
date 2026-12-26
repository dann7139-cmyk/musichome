/**
 * ClientProfileModal — perfil PÚBLICO del cliente para el grupo.
 *
 * Consume get_client_public_profile (sql/435): nombre, foto, ciudad,
 * rating como cliente y antigüedad. SIN teléfono/email — garantizado
 * por construcción en el RPC (regla anti-robo de contacto: el contacto
 * es solo vía la app).
 */
import React, { useEffect, useState } from 'react';
import {
  ActivityIndicator,
  Image,
  Modal,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  View,
} from 'react-native';
import { X, Star, LockKeyhole, MapPin, Maximize2 } from 'lucide-react-native';
import { supabase } from '../../config/supabase';
import { COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import PhotoViewerModal from '../ui/PhotoViewerModal';

interface ClientPublicProfile {
  ok: boolean;
  full_name: string | null;
  avatar_url: string | null;
  city: string | null;
  rating: number | null;
  reviews_count: number;
  member_since: string | null;
}

interface ClientReview {
  review_id: string;
  rating: number;
  comment: string | null;
  created_at: string;
  group_name: string;
  group_photo: string | null;
}

interface Props {
  clientId: string | null;   // null = cerrado
  onClose:  () => void;
}

export default function ClientProfileModal({ clientId, onClose }: Props) {
  return clientId ? <ClientSheet key={clientId} clientId={clientId} onClose={onClose} /> : null;
}

function ClientSheet({ clientId, onClose }: { clientId: string; onClose: () => void }) {
  const [attempt, retry] = React.useReducer((n: number) => n + 1, 0);
  const [profile,   setProfile]   = useState<ClientPublicProfile | null>(null);
  const [loading,   setLoading]   = useState(true);
  const [photoOpen, setPhotoOpen] = useState(false);

  const [reviews, setReviews] = useState<ClientReview[] | null>(null);
  const [reviewsFailed, setReviewsFailed] = useState(false);

  useEffect(() => {
    let cancelled = false;
    setLoading(true);
    setReviews(null);
    setReviewsFailed(false);
    async function loadProfile() {
      try {
        const { data, error } = await supabase.rpc('get_client_public_profile', { p_client_id: clientId });
        if (!cancelled) setProfile(!error && data?.ok ? data : null);
      } catch {
        if (!cancelled) setProfile(null);
      } finally {
        if (!cancelled) setLoading(false);
      }
    }
    async function loadReviews() {
      try {
        const { data, error } = await supabase.rpc('get_client_public_reviews', { p_client_id: clientId, p_limit: 10 });
        if (cancelled) return;
        if (error || !Array.isArray(data)) setReviewsFailed(true);
        else setReviews(data);
      } catch {
        if (!cancelled) setReviewsFailed(true);
      }
    }
    void loadProfile();
    void loadReviews();
    return () => { cancelled = true; };
  }, [clientId, attempt]);

  const memberSince = profile?.member_since
    ? new Date(profile.member_since).toLocaleDateString('es-MX', { month: 'long', year: 'numeric' })
    : null;

  return (
    <Modal visible={!!clientId} transparent animationType="slide" onRequestClose={onClose}>
      <View style={s.overlay}>
        <View style={s.sheet}>
          <View style={s.header}>
            <Text style={s.headerTitle}>Perfil del cliente</Text>
            <Pressable accessibilityRole="button" accessibilityLabel="Cerrar perfil" hitSlop={6} style={s.closeBtn} onPress={onClose}>
              <X size={18} color={COLORS.text} />
            </Pressable>
          </View>

          {loading && (
            <View style={s.loadingWrap}>
              <ActivityIndicator color={COLORS.green} />
            </View>
          )}

          {!loading && !profile && (
            <View style={s.loadingWrap}>
              <Text style={s.emptyTx}>No se pudo cargar el perfil.</Text>
              <Pressable accessibilityRole="button" onPress={retry}><Text style={s.retry}>Reintentar</Text></Pressable>
            </View>
          )}

          {!loading && profile && (
            <ScrollView style={{ flexShrink: 1 }} contentContainerStyle={s.bodyWrap}>
              <View style={s.identity}>
                {profile.avatar_url ? (
                  <Pressable onPress={() => setPhotoOpen(true)} accessibilityRole="button" accessibilityLabel="Ampliar foto">
                    <Image source={{ uri: profile.avatar_url }} style={s.avatar} />
                    <View style={s.zoom}><Maximize2 size={13} color={COLORS.text} /></View>
                  </Pressable>
                ) : (
                  <View style={s.avatarPlaceholder}>
                    <Text style={s.avatarInitial}>{profile.full_name?.trim().charAt(0).toUpperCase() || '?'}</Text>
                  </View>
                )}
                <View style={{ flex: 1, gap: 5 }}>
                  <Text style={s.name}>{profile.full_name || 'Cliente'}</Text>
                  {!!profile.city && (
                    <View style={s.reviewTop}>
                      <MapPin size={14} color={COLORS.green} />
                      <Text style={s.metaTx}>{profile.city}</Text>
                    </View>
                  )}
                  {memberSince && <Text style={s.metaTx}>Miembro desde {memberSince}</Text>}
                </View>
              </View>
              <View style={s.summary}>
                <Star size={20} color={COLORS.gold} fill={profile.rating != null ? COLORS.gold : 'transparent'} />
                {profile.rating != null && <Text style={s.rating}>{profile.rating} / 5</Text>}
                <Text style={s.metaTx}>
                  {profile.reviews_count ? profile.reviews_count + (profile.reviews_count === 1 ? ' reseña' : ' reseñas') : 'Sin reseñas todavía'}
                </Text>
              </View>
              {reviewsFailed ? (
                <View>
                  <Text style={s.emptyTx}>No se pudieron cargar las reseñas.</Text>
                  <Pressable accessibilityRole="button" onPress={retry}><Text style={s.retry}>Reintentar</Text></Pressable>
                </View>
              ) : !reviews ? <ActivityIndicator color={COLORS.green} /> : reviews.length > 0 && (
                <View style={s.reviewsWrap}>
                  <Text style={s.reviewsTitle}>Reseñas recientes de proveedores</Text>
                    {reviews.map(rv => (
                      <View key={rv.review_id} style={s.reviewCard}>
                        <View style={s.reviewTop}>
                          {rv.group_photo
                            ? <Image source={{ uri: rv.group_photo }} style={s.reviewAvatar} />
                            : (
                              <View style={s.reviewAvatarPh}>
                                <Text style={s.reviewAvatarInitial}>
                                  {(rv.group_name ?? '?').charAt(0).toUpperCase()}
                                </Text>
                              </View>
                            )
                          }
                          <Text style={s.reviewGroupName} >{rv.group_name}</Text>
                          <Star size={13} color={COLORS.gold} fill={COLORS.gold} />
                          <Text style={s.reviewStars}> {rv.rating}</Text>
                        </View>
                        {!!rv.created_at && <Text style={s.metaTx}>{new Date(rv.created_at).toLocaleDateString('es-MX', { day: 'numeric', month: 'short', year: 'numeric' })}</Text>}
                        {rv.comment ? (
                          <Text style={s.reviewComment}>{rv.comment}</Text>
                        ) : (
                          <Text style={[s.reviewComment, { color: COLORS.muted }]}>Sin comentario</Text>
                        )}
                      </View>
                    ))}

                </View>
              )}

              <View style={s.contactNote}>
                <LockKeyhole size={15} color={COLORS.muted2} />
                <Text style={s.contactNoteTx}>El contacto se realiza dentro de Daricefy.</Text>
              </View>
            </ScrollView>
          )}

          <Pressable style={s.closeFullBtn} onPress={onClose}>
            <Text style={s.closeFullBtnTx}>Cerrar</Text>
          </Pressable>
        </View>
      </View>

      <PhotoViewerModal
        uri={photoOpen ? (profile?.avatar_url ?? null) : null}
        onClose={() => setPhotoOpen(false)}
      />
    </Modal>
  );
}

const s = StyleSheet.create({
  overlay: { flex: 1, backgroundColor: 'rgba(0,0,0,0.75)', justifyContent: 'flex-end' },
  sheet: {
    backgroundColor: COLORS.card,
    borderTopLeftRadius: 24, borderTopRightRadius: 24,
    borderTopWidth: 1, borderTopColor: COLORS.border,
    paddingBottom: 32, maxHeight: '92%', width: '100%', maxWidth: 560, alignSelf: 'center',
  },

  header: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    paddingHorizontal: SPACING.xl, paddingVertical: 16,
    borderBottomWidth: 1, borderBottomColor: COLORS.border,
  },
  headerTitle: { fontFamily: FONTS.title, fontSize: 18, color: COLORS.text },
  closeBtn: {
    width: 36, height: 36, borderRadius: 10,
    backgroundColor: COLORS.bg, borderWidth: 1, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
  },

  loadingWrap: { paddingVertical: 48, alignItems: 'center' },
  emptyTx:     { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2 },

  bodyWrap: { paddingHorizontal: SPACING.xl, paddingVertical: 18, gap: 16 },
  identity: { flexDirection: 'row', alignItems: 'center', gap: 15 },
  summary: { flexDirection: 'row', alignItems: 'center', flexWrap: 'wrap', gap: 10, padding: 14, backgroundColor: COLORS.bg, borderRadius: RADIUS.md },
  zoom: { position: 'absolute', bottom: 3, right: 0, backgroundColor: COLORS.bg, borderRadius: 14, padding: 7 },
  retry: { paddingVertical: 14, fontFamily: FONTS.bodySemiBold, color: COLORS.green },
  avatar:            { width: 76, height: 76, borderRadius: 38, marginBottom: 6 },
  avatarPlaceholder: {
    width: 76, height: 76, borderRadius: 38, marginBottom: 6,
    backgroundColor: 'rgba(0,230,118,0.12)', alignItems: 'center', justifyContent: 'center',
  },
  avatarInitial: { fontFamily: FONTS.bodySemiBold, fontSize: 30, color: COLORS.green },
  name:      { fontFamily: FONTS.bodySemiBold, fontSize: 18, color: COLORS.text },
  rating:    { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text },
  metaTx:    { flexShrink: 1, fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2 },

  reviewsWrap:  { gap: 10 },
  reviewsTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.text },
  reviewCard: {
    backgroundColor: COLORS.bg, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    padding: 14, gap: 8,
  },
  reviewTop:           { flexDirection: 'row', alignItems: 'center', gap: 6 },
  reviewAvatar:        { width: 22, height: 22, borderRadius: 11 },
  reviewAvatarPh:      { width: 22, height: 22, borderRadius: 11, backgroundColor: 'rgba(0,230,118,0.12)', alignItems: 'center', justifyContent: 'center' },
  reviewAvatarInitial: { fontFamily: FONTS.bodySemiBold, fontSize: 11, color: COLORS.green },
  reviewGroupName:     { fontFamily: FONTS.bodyMedium, fontSize: 14, color: COLORS.text, flex: 1 },
  reviewStars:         { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text },
  reviewComment:       { fontFamily: FONTS.body, fontSize: 14, color: COLORS.text, lineHeight: 21 },

  contactNote: {
    flexDirection: 'row', alignItems: 'center', gap: 9,
    backgroundColor: 'rgba(255,255,255,0.03)',
    borderRadius: RADIUS.md, borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 14, paddingVertical: 10,
  },
  contactNoteTx: { flex: 1, fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2 },

  closeFullBtn: {
    marginHorizontal: SPACING.xl, marginTop: 6,
    backgroundColor: COLORS.bg,
    borderWidth: 1, borderColor: COLORS.border,
    borderRadius: RADIUS.lg, paddingVertical: 13,
    alignItems: 'center',
  },
  closeFullBtnTx: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.muted2 },
});
