import { setAudioModeAsync } from 'expo-audio';
import * as ImagePicker from 'expo-image-picker';
import * as ImageManipulator from 'expo-image-manipulator';
import { useVideoPlayer, VideoView } from 'expo-video';
import VideoPlayer from '../../components/ui/VideoPlayer';
import ImageCropperModal, { CroppedImage, BANNER_HEIGHT_PX, PROFILE_AD_HEIGHT_PX } from '../../components/ui/ImageCropperModal';
import { LinearGradient } from 'expo-linear-gradient';
import { AlertCircle, Check, Clock, Eye, Image as ImageIcon, Pause, Pencil, Play, Trash2, Video as VideoIcon, X } from 'lucide-react-native';
import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  ActivityIndicator,
  Alert,
  Dimensions,
  GestureResponderEvent,
  Image,
  Modal,
  Pressable,
  RefreshControl,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  useWindowDimensions,
  View,
} from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { useTranslation } from 'react-i18next';
import type { TFunction } from 'i18next';
import { supabase } from '../../config/supabase';
import { COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import { checkMediaSize, uploadMediaToStorage } from '../../utils/uploadMediaToStorage';
import { looksLikeHevc } from '../../utils/videoCodecCheck';
import { COUNTRY_LIST, STATES_BY_COUNTRY } from '../../utils/locationUtils';
import { PROVIDER_CATEGORIES, categoryKeyForGenre } from '../../constants/providerCategories';

const getStatusTabs = (t: TFunction) => [
  { key: 'all',            label: t('adminAdApprovalScreen.statusTabs.all'),           color: '#94A3B8' },
  { key: 'active',         label: t('adminAdApprovalScreen.statusTabs.active'),        color: COLORS.green },
  { key: 'pending_review', label: t('adminAdApprovalScreen.statusTabs.pendingReview'), color: '#F59E0B' },
  { key: 'paused',         label: t('adminAdApprovalScreen.statusTabs.paused'),        color: COLORS.muted2 },
  { key: 'rejected',       label: t('adminAdApprovalScreen.statusTabs.rejected'),      color: '#EF4444' },
  { key: 'expired',        label: t('adminAdApprovalScreen.statusTabs.expired'),       color: '#6B7280' },
] as const;

const getTypeLabels = (t: TFunction): Record<string, string> => ({
  banner_home:       t('adminAdApprovalScreen.typeLabels.bannerHome'),
  sponsored_group:   t('adminAdApprovalScreen.typeLabels.sponsoredGroup'),
  profile_ad:        t('adminAdApprovalScreen.typeLabels.profileAd'),
  bid_order:         t('adminAdApprovalScreen.typeLabels.bidOrder'),
  recommendation_ad: t('adminAdApprovalScreen.typeLabels.recommendationAd'),
});

const TYPE_COLORS: Record<string, string> = {
  banner_home:       '#00E676',
  sponsored_group:   '#C9A84C',
  profile_ad:        '#4285F4',
  bid_order:         '#A78BFA',
  recommendation_ad: '#FF6D00',
};

const getTypeFilters = (t: TFunction) => [
  { key: null,                label: t('adminAdApprovalScreen.typeFilters.all') },
  { key: 'banner_home',       label: t('adminAdApprovalScreen.typeFilters.banner') },
  { key: 'sponsored_group',   label: t('adminAdApprovalScreen.typeFilters.sponsored') },
  { key: 'profile_ad',        label: t('adminAdApprovalScreen.typeFilters.profile') },
  { key: 'bid_order',         label: t('adminAdApprovalScreen.typeFilters.bidding') },
  { key: 'recommendation_ad', label: t('adminAdApprovalScreen.typeFilters.recommendation') },
];

// ── Tipos para el modal de creación ─────────────────────────────────────────
const getImageAdTypes = (t: TFunction) => [
  { key: 'banner_home', label: t('adminAdApprovalScreen.imageAdTypes.banner'), icon: '📢', color: '#00E676' },
  { key: 'profile_ad',  label: t('adminAdApprovalScreen.imageAdTypes.profile'), icon: '👤', color: '#4285F4' },
];

const getGroupPromoTypes = (t: TFunction) => [
  { key: 'sponsored'      as const, label: t('adminAdApprovalScreen.groupPromoTypes.sponsored'),      icon: '⭐', color: '#C9A84C' },
  { key: 'recommendation' as const, label: t('adminAdApprovalScreen.groupPromoTypes.recommendation'), icon: '🔥', color: '#FF6D00' },
  { key: 'bidding'        as const, label: t('adminAdApprovalScreen.groupPromoTypes.bidding'),        icon: '⬆️', color: '#A78BFA' },
];

const getFreeDurations = (t: TFunction) => [
  { days: 7,  label: t('adminAdApprovalScreen.freeDurations.days7') },
  { days: 30, label: t('adminAdApprovalScreen.freeDurations.days30') },
  { days: 60, label: t('adminAdApprovalScreen.freeDurations.days60') },
  { days: 0,  label: t('adminAdApprovalScreen.freeDurations.unlimited') },
];

function isExpired(ad: any) {
  return ad.ends_at && new Date(ad.ends_at).getTime() < Date.now();
}

function calcMonetizationScore(ad: any): number {
  const amount     = Number(ad.budget ?? ad.amount ?? 0);
  const days       = Number(ad.duration_days ?? 1);
  const isRecent   = ad.created_at && new Date(ad.created_at).getTime() > Date.now() - 2 * 86400000;
  const nearExpiry = ad.ends_at && new Date(ad.ends_at).getTime() < Date.now() + 86400000;
  return amount + (days * 10) + (isRecent ? 50 : 0) - (nearExpiry ? 30 : 0);
}

function sortAds(list: any[], tabKey: string) {
  return [...list].sort((a, b) => {
    if (tabKey === 'active')         return calcMonetizationScore(b) - calcMonetizationScore(a);
    if (tabKey === 'pending_review') return new Date(a.created_at ?? 0).getTime() - new Date(b.created_at ?? 0).getTime();
    if (tabKey === 'expired')        return new Date(b.ends_at ?? 0).getTime() - new Date(a.ends_at ?? 0).getTime();
    if (tabKey === 'all') {
      const order: Record<string, number> = { active: 0, pending_review: 1, paused: 2, rejected: 3, expired: 4 };
      const aOrd = order[a.status] ?? 5;
      const bOrd = order[b.status] ?? 5;
      if (aOrd !== bOrd) return aOrd - bOrd;
      return new Date(b.created_at ?? 0).getTime() - new Date(a.created_at ?? 0).getTime();
    }
    return 0;
  });
}

export default function AdApprovalScreen({ navigation }: any) {
  const { t } = useTranslation();
  const STATUS_TABS       = getStatusTabs(t);
  const TYPE_LABELS       = getTypeLabels(t);
  const TYPE_FILTERS      = getTypeFilters(t);
  const IMAGE_AD_TYPES    = getImageAdTypes(t);
  const GROUP_PROMO_TYPES = getGroupPromoTypes(t);
  const FREE_DURATIONS    = getFreeDurations(t);
  const [ads, setAds]               = useState<any[]>([]);
  const [tab, setTab]               = useState<string>('all');
  const [typeFilter, setTypeFilter] = useState<string | null>(null);
  const [loading, setLoading]       = useState(true);
  const [refreshing, setRefreshing] = useState(false);
  const [rejectModal, setRejectModal] = useState<{ id: string; title: string } | null>(null);
  const [rejectReason, setRejectReason] = useState('');
  const [preview, setPreview]       = useState<any | null>(null);
  const [walletIncome, setWalletIncome] = useState({ ad: 0, bid: 0, rec: 0, total: 0 });

  // ── Grupos (para el picker del modal "+Gratis") ─────────────────────────────
  const [groups, setGroups]             = useState<any[]>([]);
  const [groupsLoading, setGroupsLoading] = useState(false);

  // ── Modal "Crear anuncio gratis" ────────────────────────────────────────────
  const [createModal, setCreateModal]   = useState(false);
  // Se resuelve cuando el <Modal> de abajo termina de verdad su animación de
  // cierre (onDismiss, iOS) — más confiable que una espera fija a ciegas
  // para el candado de "cerrar antes de abrir la galería" (ver pickFreeMediaInner).
  const createModalDismissResolveRef = useRef<(() => void) | null>(null);
  const [freeSegment, setFreeSegment]   = useState<0 | 1>(0); // 0=imagen, 1=grupo
  // Campos imagen — media subida al bucket 'advertisements' (no URL manual)
  const [freeType, setFreeType]         = useState('banner_home');
  const [freeTitle, setFreeTitle]       = useState('');
  const [freeSub, setFreeSub]           = useState('');
  const [freeShowBtn, setFreeShowBtn]   = useState(true);
  const [freeBtnText, setFreeBtnText]   = useState(t('adminAdApprovalScreen.createModal.buttonTextDefault'));
  const [freeLinkUrl, setFreeLinkUrl]   = useState(''); // enlace que abre el botón
  const [freeImageUrl, setFreeImageUrl] = useState('');
  const [freeMediaType, setFreeMediaType] = useState<'image' | 'video'>('image');
  const [freeMediaUploading, setFreeMediaUploading] = useState(false);
  const [freeUploadPct, setFreeUploadPct] = useState(0);
  // Recorte con marco real (petición real 2026-09-20: "editar un anuncio y
  // la imagen que puse no la puedo acercar ni nada... no aparece nada como
  // el lápiz") — mismo ImageCropperModal ya usado en CreateAdvertisementScreen
  // (compra pagada), ahora también aquí (anuncios gratis del admin, sql/583).
  const [rawPickUri, setRawPickUri] = useState<string | null>(null);
  const [rawPickW,   setRawPickW]   = useState(0);
  const [rawPickH,   setRawPickH]   = useState(0);
  const [cropOpen,   setCropOpen]   = useState(false);
  const { width: winW } = useWindowDimensions();
  const cropAspectRatio = (winW - SPACING.xl * 2) / (freeType === 'profile_ad' ? PROFILE_AD_HEIGHT_PX : BANNER_HEIGHT_PX);
  const cropFrameLabel = freeType === 'profile_ad' ? 'Así se ve en el Perfil' : 'Así se ve en tu Banner';
  const [freeVideoStartSecs, setFreeVideoStartSecs]       = useState(0);
  const [freeVideoDurationSecs, setFreeVideoDurationSecs] = useState(0);
  const [freeVideoTotalSecs, setFreeVideoTotalSecs]       = useState(0);
  const [freeTargetScope, setFreeTargetScope]     = useState<'all' | 'country' | 'state'>('all');
  const [freeTargetCountry, setFreeTargetCountry] = useState('');
  // 📍 Espacios disponibles del área elegida (sql/503) — informativo:
  // el admin SIEMPRE puede publicar (create_free_ad no bloquea)
  const [freeAvail, setFreeAvail] = useState<any | null>(null);
  const [freeState, setFreeState]                 = useState('');
  // Campos grupo
  const [freeGroupPromoType, setFreeGroupPromoType] = useState<'sponsored' | 'recommendation' | 'bidding'>('sponsored');
  const [freeGroupId, setFreeGroupId]   = useState<string | null>(null);
  const [freeGroupSearch, setFreeGroupSearch] = useState('');
  const [freeGroupSearchDisplay, setFreeGroupSearchDisplay] = useState('');
  const [freeGroupCategory, setFreeGroupCategory] = useState<string | null>(null); // filtro por categoría (sql/610: 5 plazas por categoría)
  const [searchLoading, setSearchLoading] = useState(false);
  const searchTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  // Refs del trimmer de video (evitan closure stale en gestos)
  const vsRef   = useRef(0);   // videoStart en segundos
  const vdRef   = useRef(0);   // videoDuration en segundos
  const vtRef   = useRef(0);   // videoTotal en segundos
  const bwRef   = useRef(0);   // ancho de la barra del trimmer en px
  const dragRef = useRef<'left' | 'right' | null>(null);
  // Player dedicado al preview/trim del video (controla play, seek, audio)
  const trimPlayer = useVideoPlayer(null, (p) => { p.muted = false; p.loop = false; });
  const [previewPlaying, setPreviewPlaying] = useState(false);
  const playTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const [freeBidAmount, setFreeBidAmount] = useState(100);
  // Duración compartida
  const [freeDays, setFreeDays]         = useState(30);
  const [freeCreating, setFreeCreating] = useState(false);
  // ── Editar anuncio gratis ya publicado (sql/583) — reusa el mismo modal
  // y los mismos campos "free*" de arriba; solo cambia qué RPC se llama.
  const [editingAdId, setEditingAdId]   = useState<string | null>(null);

  useEffect(() => { fetchAds(); }, []);

  // 📍 Consultar espacios del área elegida para el anuncio gratis
  useEffect(() => {
    if (freeSegment !== 0) { setFreeAvail(null); return; }
    // Con alcance "Estado", esperar a que elija el estado
    if (freeTargetScope === 'state' && !freeState) { setFreeAvail(null); return; }
    const states = freeTargetScope === 'state' && freeState ? [freeState] : null;
    supabase.rpc('check_ad_availability', { p_type: freeType, p_states: states })
      .then(({ data, error }) => setFreeAvail(error ? null : (data ?? null)));
  }, [freeSegment, freeType, freeTargetScope, freeState]);
  useEffect(() => {
    const unsub = navigation.addListener('focus', fetchAds);
    return unsub;
  }, [navigation]);

  // Mantener refs del trimmer en sync con estado
  useEffect(() => { vsRef.current = freeVideoStartSecs; },    [freeVideoStartSecs]);
  useEffect(() => { vdRef.current = freeVideoDurationSecs; }, [freeVideoDurationSecs]);
  useEffect(() => { vtRef.current = freeVideoTotalSecs; },    [freeVideoTotalSecs]);

  // Cargar video en trimPlayer cuando se sube (o al editar un anuncio que
  // ya tenía uno). Al editar no sabemos la duración TOTAL del video
  // original — solo se guarda el recorte elegido (duration_seconds) — así
  // que se toma del reproductor en cuanto carga los metadatos reales,
  // igual que si acabara de subirse. Sin esto la barra de recorte nunca
  // se dibuja al editar (necesita freeVideoTotalSecs > 0).
  useEffect(() => {
    if (freeMediaType !== 'video' || !freeImageUrl) return;
    trimPlayer.replace({ uri: freeImageUrl, useCaching: true });
    const sub = trimPlayer.addListener('statusChange', ({ status }) => {
      if (status === 'readyToPlay' && trimPlayer.duration > 0) {
        const total = Math.max(1, Math.round(trimPlayer.duration));
        setFreeVideoTotalSecs(prev => (prev > 0 ? prev : total));
        // Si no había un recorte guardado (video completo, sin trim), que
        // el recorte por default sea el video entero — no un rango de 0s.
        setFreeVideoDurationSecs(prev => (prev > 0 ? prev : total));
      }
    });
    return () => sub.remove();
  }, [freeImageUrl, freeMediaType]);

  const fetchAds = async () => {
    setLoading(true);
    const now = new Date();

    const [adsRes, bidsRes, recRes, sponRes, txRes] = await Promise.all([
      supabase.from('advertisements').select('*').order('created_at', { ascending: false }),
      supabase.from('bid_orders')
        .select('id, group_id, amount, duration_days, status, starts_at, ends_at, created_at, group:groups(name, city)')
        .order('created_at', { ascending: false }),
      supabase.from('recommendation_orders')
        .select('id, group_id, amount, duration_days, status, stripe_payment_id, starts_at, ends_at, city, created_at, group:groups(name)')
        .order('created_at', { ascending: false }),
      supabase.from('sponsored_groups')
        .select('id, group_id, advertiser_id, starts_at, ends_at, is_active, created_at, group:groups(name, city)')
        .order('created_at', { ascending: false }),
      supabase.from('wallet_transactions')
        .select('type, amount, status')
        .in('type', ['ad_income', 'bid_income', 'recommendation_income'])
        .eq('status', 'completed'),
    ]);

    const txList = txRes.data ?? [];
    const adInc  = txList.filter(t => t.type === 'ad_income').reduce((s, t) => s + Number(t.amount), 0);
    const bidInc = txList.filter(t => t.type === 'bid_income').reduce((s, t) => s + Number(t.amount), 0);
    const recInc = txList.filter(t => t.type === 'recommendation_income').reduce((s, t) => s + Number(t.amount), 0);
    setWalletIncome({ ad: adInc, bid: bidInc, rec: recInc, total: adInc + bidInc + recInc });

    const normalizedBids = (bidsRes.data ?? []).map((b: any) => {
      const expired = b.ends_at && new Date(b.ends_at) <= now;
      const status  = b.status === 'paid' && !expired ? 'active'
                    : b.status === 'paid' && expired  ? 'expired'
                    : b.status === 'expired'           ? 'expired'
                    : 'pending_review';
      return {
        id: b.id, type: 'bid_order',
        title: (b.group as any)?.name ?? 'Grupo',
        subtitle: `Posicionamiento · ${b.duration_days ?? 1}d`,
        status, budget: b.amount, ends_at: b.ends_at, starts_at: b.starts_at,
        created_at: b.created_at, group_name: (b.group as any)?.name,
        advertiser_name: (b.group as any)?.name, city: (b.group as any)?.city, _source: 'bid',
      };
    });

    const normalizedRecs = (recRes.data ?? []).map((r: any) => {
      const expired = r.ends_at && new Date(r.ends_at) <= now;
      const status  = r.status === 'paid' && !expired ? 'active'
                    : r.status === 'paid' && expired  ? 'expired'
                    : r.status === 'expired'           ? 'expired'
                    : r.status === 'cancelled'         ? 'rejected'
                    : 'pending_review';
      return {
        id: r.id, type: 'recommendation_ad',
        title: (r.group as any)?.name ?? 'Grupo',
        subtitle: `Aparecer como recomendado · ${r.duration_days}d`,
        status, budget: r.amount, ends_at: r.ends_at, starts_at: r.starts_at,
        created_at: r.created_at, group_name: (r.group as any)?.name,
        advertiser_name: (r.group as any)?.name, city: r.city, _source: 'rec',
      };
    });

    const coveredByAd = new Set(
      (adsRes.data ?? [])
        .filter((a: any) => a.type === 'sponsored_group' && a.link_id)
        .map((a: any) => a.link_id as string)
    );

    const normalizedSponsored = (sponRes.data ?? [])
      .filter((s: any) => !coveredByAd.has(s.group_id))
      .map((s: any) => {
        const expired = s.ends_at && new Date(s.ends_at) <= now;
        const status  = s.is_active && !expired ? 'active' : 'expired';
        return {
          id: s.id, type: 'sponsored_group',
          title: (s.group as any)?.name ?? 'Grupo',
          subtitle: 'Grupo destacado (directo)',
          status, budget: null, ends_at: s.ends_at, starts_at: s.starts_at,
          created_at: s.created_at, group_name: (s.group as any)?.name,
          advertiser_name: (s.group as any)?.name, city: (s.group as any)?.city, _source: 'sponsored',
        };
      });

    const all = [
      ...(adsRes.data ?? []),
      ...normalizedBids,
      ...normalizedRecs,
      ...normalizedSponsored,
    ].sort((a, b) => new Date(b.created_at).getTime() - new Date(a.created_at).getTime());

    setAds(all);
    setLoading(false);
    setRefreshing(false);
  };

  const stats = useMemo(() => {
    const active = ads.filter(a => a.status === 'active');
    const totalImpressions = active.reduce((s, a) => s + (a.impressions ?? 0), 0);
    const totalClicks      = active.reduce((s, a) => s + (a.clicks ?? 0), 0);
    const avgCtr = totalImpressions > 0
      ? ((totalClicks / totalImpressions) * 100).toFixed(1) : '0.0';
    return { activeCount: active.length, totalImpressions, avgCtr };
  }, [ads]);

  const tabCount = (key: string) => {
    if (key === 'all')     return ads.length;
    if (key === 'expired') return ads.filter(a => isExpired(a) && a.status !== 'rejected').length;
    return ads.filter(a => a.status === key && !isExpired(a)).length;
  };

  const filtered = useMemo(() => {
    let list: any[];
    if (tab === 'all')          list = [...ads];
    else if (tab === 'expired') list = ads.filter(a => isExpired(a) && a.status !== 'rejected');
    else                        list = ads.filter(a => a.status === tab && !isExpired(a));
    if (typeFilter) list = list.filter(a => a.type === typeFilter);
    return sortAds(list, tab);
  }, [ads, tab, typeFilter]);

  // ── Actions ────────────────────────────────────────────────────────────────
  const handleApprove = async (id: string, title: string) => {
    Alert.alert(
      t('adminAdApprovalScreen.alerts.approve.title'),
      t('adminAdApprovalScreen.alerts.approve.message', { title }),
      [
        { text: t('adminAdApprovalScreen.alerts.approve.cancel'), style: 'cancel' },
        {
          text: t('adminAdApprovalScreen.alerts.approve.confirm'), style: 'default',
          onPress: async () => {
            const { data, error } = await supabase.rpc('approve_ad', { p_id: id, p_duration_days: null });
            if (error) { Alert.alert(t('adminAdApprovalScreen.alerts.error'), error.message); return; }
            if (data?.ok === false) {
              const msg = data.error === 'limit_reached'
                ? t('adminAdApprovalScreen.alerts.approve.limitReached', { count: data.count, type: data.type, limit: data.limit })
                : (data.error ?? t('adminAdApprovalScreen.alerts.approve.genericFail'));
              Alert.alert(t('adminAdApprovalScreen.alerts.approve.cannotApproveTitle'), msg);
              return;
            }
            fetchAds();
          },
        },
      ]
    );
  };

  const handleReject = async () => {
    if (!rejectModal) return;
    const { error } = await supabase.rpc('reject_ad', {
      p_id: rejectModal.id, p_reason: rejectReason.trim() || null,
    });
    if (error) { Alert.alert(t('adminAdApprovalScreen.alerts.error'), error.message); return; }
    setRejectModal(null);
    setRejectReason('');
    fetchAds();
  };

  const handleToggle = async (id: string, title: string, status: string) => {
    const action = status === 'active'
      ? t('adminAdApprovalScreen.alerts.toggle.pauseVerb')
      : t('adminAdApprovalScreen.alerts.toggle.reactivateVerb');
    Alert.alert(t('adminAdApprovalScreen.alerts.toggle.title', { action }), title, [
      { text: t('adminAdApprovalScreen.alerts.approve.cancel'), style: 'cancel' },
      {
        text: action.charAt(0).toUpperCase() + action.slice(1), style: 'default',
        onPress: async () => {
          const { error } = await supabase.rpc('toggle_ad', { p_id: id });
          if (error) { Alert.alert(t('adminAdApprovalScreen.alerts.error'), error.message); return; }
          fetchAds();
        },
      },
    ]);
  };

  const handleDelete = (id: string, title: string) => {
    Alert.alert(
      t('adminAdApprovalScreen.alerts.delete.title'),
      t('adminAdApprovalScreen.alerts.delete.message', { title }),
      [
        { text: t('adminAdApprovalScreen.alerts.delete.cancel'), style: 'cancel' },
        {
          text: t('adminAdApprovalScreen.alerts.delete.confirm'), style: 'destructive',
          onPress: async () => {
            const { data, error } = await supabase.rpc('delete_ad', { p_id: id });
            if (error) { Alert.alert(t('adminAdApprovalScreen.alerts.error'), error.message); return; }
            if (data?.ok === false) { Alert.alert(t('adminAdApprovalScreen.alerts.error'), data.error ?? t('adminAdApprovalScreen.alerts.delete.genericFail')); return; }
            fetchAds();
          },
        },
      ]
    );
  };

  // ── Crear anuncio gratis ───────────────────────────────────────────────────
  const resetCreateForm = () => {
    setFreeTitle(''); setFreeSub(''); setFreeShowBtn(true); setFreeBtnText(t('adminAdApprovalScreen.createModal.buttonTextDefault')); setFreeLinkUrl('');
    setFreeImageUrl(''); setFreeMediaType('image');
    setRawPickUri(null); setRawPickW(0); setRawPickH(0); setCropOpen(false);
    setFreeVideoStartSecs(0); setFreeVideoDurationSecs(0); setFreeVideoTotalSecs(0);
    if (playTimerRef.current) clearTimeout(playTimerRef.current);
    trimPlayer.pause(); setPreviewPlaying(false);
    setFreeTargetScope('all'); setFreeTargetCountry('');
    setFreeState(''); setFreeDays(30);
    setFreeType('banner_home'); setFreeSegment(0);
    setFreeGroupId(null); setFreeGroupSearch(''); setFreeGroupSearchDisplay(''); setFreeGroupCategory(null);
    setFreeGroupPromoType('sponsored'); setFreeBidAmount(100);
    setSearchLoading(false);
    if (searchTimer.current) clearTimeout(searchTimer.current);
    setEditingAdId(null);
  };

  // ── Abrir el modal ya lleno con los datos de un anuncio gratis existente ───
  const openEditModal = (ad: any) => {
    setEditingAdId(ad.id);
    setFreeSegment(0);
    setFreeType(ad.type ?? 'banner_home');
    setFreeTitle(ad.title ?? '');
    setFreeSub(ad.subtitle ?? '');
    setFreeShowBtn(!!ad.button_text);
    setFreeBtnText(ad.button_text ?? t('adminAdApprovalScreen.createModal.buttonTextDefault'));
    setFreeLinkUrl(ad.link_url ?? '');
    setFreeImageUrl(ad.media_url ?? '');
    setFreeMediaType(ad.media_type === 'video' ? 'video' : 'image');
    // Sin rawPickUri todavía — es la imagen YA guardada de este anuncio, no
    // una recién elegida. "Recortar de nuevo" la trae de su URL real
    // (openRecrop). Evita además usar por error el rawPickUri de otro
    // anuncio que se haya editado antes en esta misma sesión.
    setRawPickUri(null); setRawPickW(0); setRawPickH(0);
    setFreeVideoStartSecs(ad.video_start_seconds ?? 0);
    setFreeVideoDurationSecs(ad.duration_seconds ?? 0);
    // freeVideoTotalSecs NO se llena aquí — la duración total del video
    // original nunca se guarda en BD (solo el recorte elegido). La llena
    // el efecto de arriba en cuanto el reproductor carga el video real.
    setFreeVideoTotalSecs(0);
    if (ad.target_state) {
      setFreeTargetScope('state');
      setFreeState(ad.target_state);
      setFreeTargetCountry(ad.target_country ?? '');
    } else if (ad.target_country && ad.target_country !== 'global') {
      setFreeTargetScope('country');
      setFreeTargetCountry(ad.target_country);
      setFreeState('');
    } else {
      setFreeTargetScope('all');
      setFreeTargetCountry(''); setFreeState('');
    }
    // Duración total original (para no "resetear" cuándo se publicó al editar)
    const startsMs = ad.starts_at ? new Date(ad.starts_at).getTime() : Date.now();
    const endsMs   = ad.ends_at ? new Date(ad.ends_at).getTime() : null;
    setFreeDays(endsMs ? Math.max(1, Math.round((endsMs - startsMs) / 86400000)) : 30);
    setCreateModal(true);
    if (groups.length === 0) fetchGroups();
  };

  // ── Subir imagen/video al bucket de anuncios (streaming, no memoria) ────────
  const pickFreeMedia = async (kind: 'images' | 'videos') => {
    try {
      await pickFreeMediaInner(kind);
    } catch (e: any) {
      // Hallazgo real (2026-09-22): esta función no tenía try/catch propio —
      // cualquier excepción (ImageManipulator, Image.getSize, lo que sea)
      // se perdía en silencio y la pantalla se quedaba "sin cargar" sin
      // ningún aviso. Reporte real: "elijo la foto, se sale de galería y no
      // carga".
      Alert.alert('Error', e?.message ?? 'No se pudo procesar la imagen/video.');
    }
  };

  const pickFreeMediaInner = async (kind: 'images' | 'videos') => {
    const isVideo = kind === 'videos';
    // Hallazgo real (2026-09-22, segundo intento): el picker seguía sin
    // funcionar ("selecciono la imagen y no se puede") incluso después de
    // actualizar expo-image-picker y quitar el permiso adelantado. Causa
    // más probable que queda: este botón vive DENTRO de un <Modal> ya
    // abierto ("Crear anuncio gratis") — abrir el picker nativo de fotos
    // de iOS mientras OTRO modal nativo ya está presentado es una causa
    // documentada de que el picker se cierre sin regresar nada (ver
    // github.com/expo/expo/issues/13221, #25705). Se cierra este modal
    // ANTES de abrir la galería y se vuelve a abrir después — el
    // formulario no se pierde, closeCreateModal no se llama, solo se
    // oculta un momento.
    //
    // 2026-09-23 — la primera versión usaba una espera fija de 400ms a
    // ciegas, que puede no alcanzar a que iOS termine de verdad la
    // animación de cierre antes de invocar el picker (mismo tipo de choque
    // de origen). Ahora se espera al evento real `onDismiss` del <Modal>
    // (solo iOS, dispara cuando la animación de cierre YA terminó), con un
    // tope de 800ms por si acaso (Android no dispara onDismiss).
    setCreateModal(false);
    await new Promise<void>(resolve => {
      let done = false;
      const finish = () => { if (!done) { done = true; resolve(); } };
      createModalDismissResolveRef.current = finish;
      setTimeout(finish, 800);
    });

    // Hallazgo real (2026-09-23, "regresa a la lista de anuncios y no se ve
    // la foto"): reabrir este modal AQUÍ, justo antes de que la ruta de
    // imagen abra el recortador (otro <Modal> aparte, de pantalla
    // completa), hace que dos presentaciones nativas se disparen casi
    // encimadas — la MISMA clase de choque que ya se arregló para el
    // picker, ahora entre "reabrir este modal" y "abrir el recortador".
    // Por eso ya NO se reabre a ciegas en un `finally` — cada rama decide
    // cuándo es seguro reabrirlo (ver comentarios abajo).
    let result: ImagePicker.ImagePickerResult;
    try {
      result = await ImagePicker.launchImageLibraryAsync({
        mediaTypes: kind,
        allowsEditing: false,
        quality: 0.85,
        // Videos de banner deben ser cortos — también limita el peso
        videoMaxDuration: 60,
      });
    } catch (e) {
      setCreateModal(true); // el picker en sí falló — no hay nada más que abrir encima
      throw e;
    }
    if (result.canceled || !result.assets[0]) {
      setCreateModal(true); // no hay recortador que abrir — seguro reabrir ya
      return;
    }

    const asset = result.assets[0];

    // Validar tamaño ANTES de subir — error claro en vez de timeout
    const sizeError = checkMediaSize(asset.fileSize, isVideo);
    if (sizeError) {
      setCreateModal(true); // se cancela aquí, no hay recortador que abrir
      Alert.alert(t('adminAdApprovalScreen.alerts.heavyFile.title'), sizeError);
      return;
    }

    // Usar el MIME y extensión REALES del archivo — un .mov de iPhone subido
    // como "video/mp4" puede no reproducirse en el banner.
    const mime = asset.mimeType
      ?? (isVideo ? 'video/mp4' : 'image/jpeg');
    const uriExt = asset.uri.split('.').pop()?.toLowerCase() ?? '';
    const ext = isVideo
      ? (mime.includes('quicktime') || uriExt === 'mov' ? 'mov' : 'mp4')
      : (mime.includes('png') ? 'png' : mime.includes('webp') ? 'webp' : 'jpg');
    const contentType = mime;

    // Hallazgo real (2026-09-02): un .mov subido con la etiqueta CORRECTA
    // igual falló en reproducirse para un cliente Android — el contenedor
    // .mov en sí es propenso a fallar ahí en expo-video/ExoPlayer, sin
    // importar que el MIME esté bien puesto. No hay forma de convertir el
    // archivo aquí (no hay pipeline de transcodificación), así que se
    // avisa ANTES de subir para que el admin pueda elegir un .mp4 en vez.
    //
    // Ampliado (2026-09-02, hallazgo real en producción): el problema de
    // fondo NO es la extensión .mov — es el CÓDEC HEVC/H.265 que trae
    // adentro. Un video HEVC dentro de un .mp4 tendría el mismo problema
    // y el aviso de arriba no lo habría detectado. `looksLikeHevc` revisa
    // el códec real del archivo (nunca bloquea si falla la lectura).
    if (isVideo) {
      // El video nunca abre el recortador — seguro reabrir el modal ya.
      setCreateModal(true);
      const isMov = ext === 'mov';
      const isHevc = await looksLikeHevc(asset.uri, asset.fileSize);
      if (isMov || isHevc) {
        const proceed = await new Promise<boolean>(resolve => {
          Alert.alert(
            isHevc ? '⚠️ Video en códec HEVC/H.265' : '⚠️ Video en formato .mov',
            isHevc
              ? 'Este video usa el códec HEVC/H.265 (común en iPhone) — muchos Android NO lo pueden reproducir, sin importar el formato del archivo. Si tienes el mismo video exportado en H.264, es más seguro usarlo. ¿Subir de todos modos?'
              : 'Este video viene en formato .mov (típico de iPhone). Puede NO reproducirse para usuarios de Android — se ha visto fallar antes. Si tienes el mismo video en .mp4, es más seguro usarlo. ¿Subir de todos modos?',
            [
              { text: 'Cancelar', style: 'cancel', onPress: () => resolve(false) },
              { text: 'Subir de todos modos', style: 'destructive', onPress: () => resolve(true) },
            ],
            { cancelable: true, onDismiss: () => resolve(false) },
          );
        });
        if (!proceed) return;
      }
      await uploadFreeAsset(asset.uri, ext, contentType, true, asset.duration);
      return;
    }

    // IMAGEN: recortar con el marco real (banner/perfil) ANTES de subir —
    // petición real 2026-09-20: "la imagen que puse no la puedo acercar
    // ni nada... no aparece nada como el lápiz" (mismo recortador que ya
    // usa CreateAdvertisementScreen para la compra pagada). Foto de cámara
    // moderna: se reduce primero a un ancho de trabajo razonable — mostrarla
    // completa en el recortador se sentía pesado.
    // isHeic fuerza el paso de abajo AUNQUE la foto sea chica — hallazgo
    // real: las fotos de iPhone vienen en HEIC (formato default de la
    // cámara desde iOS 11), y eso no se ve confiable en todos lados (el
    // navegador del admin en la web, ciertos Android) — se convierte a
    // JPEG aquí de una vez, la única vez que se toca el archivo.
    const isHeic = mime.includes('heic') || mime.includes('heif');
    const CROPPER_WORKING_WIDTH = 1600;
    let workUri = asset.uri;
    let workW   = asset.width ?? 0;
    let workH   = asset.height ?? 0;
    if (workW > CROPPER_WORKING_WIDTH || isHeic) {
      try {
        // Sin acción de resize cuando solo es para convertir formato (HEIC
        // chica) — pasarle un resize más grande que la foto real la
        // AGRANDARÍA en vez de solo convertirla.
        const actions = workW > CROPPER_WORKING_WIDTH
          ? [{ resize: { width: CROPPER_WORKING_WIDTH } }]
          : [];
        const resized = await ImageManipulator.manipulateAsync(
          asset.uri,
          actions,
          { compress: 0.9, format: ImageManipulator.SaveFormat.JPEG },
        );
        workUri = resized.uri; workW = resized.width; workH = resized.height;
      } catch (resizeErr) {
        console.warn('[AdApproval] No se pudo reducir/convertir la imagen:', (resizeErr as any)?.message);
      }
    }

    // Hallazgo real: el picker a veces regresa width/height en 0 (típico de
    // un content:// de Android) — el recortador entonces asumía un tamaño
    // inventado y terminaba pidiéndole a ImageManipulator un pedazo de la
    // imagen que no existe (recorte fallaba en silencio, "intento subir una
    // imagen y no la carga"). Se confirma el tamaño real antes de abrir el
    // recortador, nunca se le pasa un tamaño adivinado.
    if (!workW || !workH) {
      try {
        const [realW, realH] = await new Promise<[number, number]>((resolve, reject) => {
          Image.getSize(workUri, (w, h) => resolve([w, h]), reject);
        });
        workW = realW; workH = realH;
      } catch {
        setCreateModal(true); // falló antes de llegar al recortador
        Alert.alert('No se pudo leer la imagen', 'Intenta con otra foto.');
        return;
      }
    }

    // createModal se queda cerrado a propósito — el recortador (abajo) es
    // otro <Modal> de pantalla completa; reabrir este ANTES causaría el
    // mismo choque de dos modales que ya se corrigió arriba. Se reabre en
    // handleCropDone/handleCropCancel, una vez que el recortador ya cerró.
    setRawPickUri(workUri);
    setRawPickW(workW);
    setRawPickH(workH);
    setCropOpen(true);
  };

  // Sube al bucket 'advertisements' — extraído de pickFreeMedia para
  // reutilizarlo también desde el recorte (handleCropDone).
  const uploadFreeAsset = async (
    uri: string, ext: string, contentType: string, isVideo: boolean, durationMs?: number | null,
  ) => {
    // Carpeta del uid — mismo patrón que CreateAdvertisementScreen, compatible
    // con policies de storage restringidas por carpeta del usuario.
    const { data: sd } = await supabase.auth.getSession();
    const uid  = sd.session?.user.id ?? 'admin';
    const path = `${uid}/free_${Date.now()}.${ext}`;

    setFreeUploadPct(0);
    setFreeMediaUploading(true);
    // Ceder el hilo al event loop para que React renderice el spinner
    // antes de que empiece la subida (evita la sensación de freeze).
    await new Promise<void>(r => setTimeout(r, 60));
    try {
      const publicUrl = await uploadMediaToStorage({
        bucket: 'advertisements', path, uri, contentType,
        onProgress: setFreeUploadPct,
      });
      setFreeImageUrl(publicUrl);
      setFreeMediaType(isVideo ? 'video' : 'image');
      if (isVideo && durationMs) {
        // expo-image-picker v17 siempre devuelve ms en ambas plataformas
        const total = Math.max(1, Math.round(durationMs / 1000));
        setFreeVideoTotalSecs(total);
        setFreeVideoDurationSecs(total);
        setFreeVideoStartSecs(0);
        vsRef.current = 0; vdRef.current = total; vtRef.current = total;
      }
    } catch (e: any) {
      Alert.alert('Error', e?.message ?? 'No se pudo subir el archivo.');
    }
    setFreeMediaUploading(false);
  };

  // Recorte listo — subir el resultado (mismo pipeline de siempre).
  // setCreateModal(true) aquí es lo que reabre la hoja de "Crear anuncio"
  // (se dejó cerrada a propósito en pickFreeMediaInner mientras el
  // recortador estaba abierto) — para "Recortar de nuevo" (openRecrop) ya
  // estaba abierta desde antes, así que esto es un no-op ahí, inofensivo.
  const handleCropDone = async (result: CroppedImage) => {
    setCropOpen(false);
    setCreateModal(true);
    await uploadFreeAsset(result.uri, 'jpg', 'image/jpeg', false);
  };
  const handleCropCancel = () => { setCropOpen(false); setCreateModal(true); };

  // "Recortar de nuevo": si la foto se acaba de elegir esta sesión, usa el
  // original sin comprimir (rawPickUri); si es la imagen YA guardada de un
  // anuncio que se está editando, no hay un rawPickUri local todavía — se
  // trae el tamaño real de esa URL remota primero (ImageManipulator sí
  // puede recortar directo desde una URL http, no hace falta descargarla
  // a mano aquí).
  const openRecrop = () => {
    try {
      if (rawPickUri && rawPickW > 0 && rawPickH > 0) { setCropOpen(true); return; }
      if (!freeImageUrl) {
        Alert.alert('Sin imagen', 'Primero sube una imagen para poder recortarla.');
        return;
      }
      Image.getSize(
        freeImageUrl,
        (w, h) => { setRawPickUri(freeImageUrl); setRawPickW(w); setRawPickH(h); setCropOpen(true); },
        (err) => {
          // RN 0.88 ya no tipa este error como `any`. Se lee `message` sin
          // dar por hecho que venga: el mensaje mostrado es el mismo de
          // antes en todos los casos (objeto Error, objeto plano, nulo o
          // ausente), solo deja de leerse a ciegas.
          const detalle = (err as { message?: unknown } | null | undefined)?.message;
          Alert.alert('Error', `No se pudo cargar la imagen para recortar: ${detalle == null ? 'desconocido' : String(detalle)}`);
        },
      );
    } catch (e: any) {
      // Reporte real: "el lápiz para editar no jala" — que nunca quede en
      // silencio si algo truena aquí.
      Alert.alert('Error', e?.message ?? 'No se pudo abrir el recortador.');
    }
  };

  // ── Play/pause del preview de trim ─────────────────────────────────────────
  const handlePreviewPlay = () => {
    if (playTimerRef.current) clearTimeout(playTimerRef.current);
    setAudioModeAsync({ playsInSilentMode: true, shouldPlayInBackground: false }).catch(() => {});
    trimPlayer.currentTime = vsRef.current;
    trimPlayer.play();
    setPreviewPlaying(true);
    const durMs = Math.max(1, vdRef.current) * 1000;
    playTimerRef.current = setTimeout(() => {
      trimPlayer.pause();
      trimPlayer.currentTime = vsRef.current;
      setPreviewPlaying(false);
    }, durMs);
  };

  const handlePreviewPause = () => {
    if (playTimerRef.current) clearTimeout(playTimerRef.current);
    trimPlayer.pause();
    setPreviewPlaying(false);
  };

  // Buscador con debounce 300ms para no filtrar en cada tecla
  const handleGroupSearch = (text: string) => {
    setFreeGroupSearchDisplay(text);
    setSearchLoading(true);
    if (searchTimer.current) clearTimeout(searchTimer.current);
    searchTimer.current = setTimeout(() => {
      setFreeGroupSearch(text);
      setSearchLoading(false);
    }, 300);
  };

  const openCreateModal = () => {
    setCreateModal(true);
    if (groups.length === 0) fetchGroups();
  };

  // ¿El grupo seleccionado ya tiene activa la promoción elegida?
  const selectedGroup    = groups.find(g => g.id === freeGroupId) ?? null;
  const groupPromoActive = !!selectedGroup && (
    freeGroupPromoType === 'sponsored'      ? selectedGroup.sponsored :
    freeGroupPromoType === 'recommendation' ? selectedGroup.recommended :
                                              selectedGroup.bidding
  );

  const handleCreateFreeAd = async () => {
    setFreeCreating(true);
    try {
      if (freeSegment === 0) {
        // Anuncio de imagen
        if (!freeTitle.trim()) {
          Alert.alert('Título requerido', 'Escribe un título para el anuncio.');
          return;
        }
        const rpcName = editingAdId ? 'update_free_ad' : 'create_free_ad';
        const rpcArgs: Record<string, any> = {
          ...(editingAdId ? { p_id: editingAdId } : {}),
          p_type:          freeType,
          p_title:         freeTitle.trim(),
          p_subtitle:      freeSub.trim() || null,
          p_button_text:   freeShowBtn ? (freeBtnText.trim() || 'Ver más') : null,
          p_media_url:     freeImageUrl.trim() || null,
          p_media_type:    freeImageUrl.trim() ? freeMediaType : null,
          p_target_state:       freeTargetScope === 'state' ? (freeState.trim() || null) : null,
          p_target_country:     freeTargetScope !== 'all' ? (freeTargetCountry.trim().toLowerCase() || null) : null,
          p_duration_days:      freeDays > 0 ? freeDays : null,
          p_link_url:           freeLinkUrl.trim() || null,
          p_duration_seconds:   freeMediaType === 'video' && freeVideoDurationSecs > 0 ? freeVideoDurationSecs : null,
          p_video_start_seconds: freeMediaType === 'video' ? freeVideoStartSecs : 0,
        };
        const { data, error } = await supabase.rpc(rpcName, rpcArgs);
        if (error || data?.ok === false) {
          Alert.alert('Error', error?.message ?? data?.error ?? (editingAdId ? 'No se pudo guardar' : 'No se pudo crear'));
          return;
        }
      } else {
        // Promoción de grupo
        if (!freeGroupId) {
          Alert.alert('Grupo requerido', 'Selecciona un grupo para promocionar.');
          return;
        }
        if (groupPromoActive) {
          // Ya activa → desactivar
          const { data, error } = await supabase.rpc('admin_deactivate_group', {
            p_group_id: freeGroupId, p_type: freeGroupPromoType,
          });
          if (error || data?.ok === false) {
            Alert.alert('Error', error?.message ?? data?.error ?? 'No se pudo desactivar');
            return;
          }
        } else {
          const rpc = freeGroupPromoType === 'sponsored'      ? 'admin_activate_sponsored'
                    : freeGroupPromoType === 'recommendation' ? 'admin_activate_recommendation'
                    :                                           'admin_activate_bidding';
          const params: any = { p_group_id: freeGroupId, p_days: freeDays > 0 ? freeDays : 30 };
          if (freeGroupPromoType === 'bidding') params.p_bid_amount = freeBidAmount;
          const { data, error } = await supabase.rpc(rpc, params);
          if (error || data?.ok === false) {
            Alert.alert('Error', error?.message ?? data?.error ?? 'No se pudo activar');
            return;
          }
        }
      }
      setCreateModal(false);
      resetCreateForm();
      fetchAds();
      fetchGroups();
    } finally {
      setFreeCreating(false);
    }
  };

  // ── Fetch grupos ───────────────────────────────────────────────────────────
  const fetchGroups = async () => {
    setGroupsLoading(true);
    const now = new Date().toISOString();
    const [grpRes, sponRes, recRes] = await Promise.all([
      // bid_amount/bid_ends_at directo de groups: es lo único que el
      // Explorador (HomeScreen) de verdad lee para el ranking/insignia
      // "🔥 Top X" — hallazgo real (sql/613): bid_orders puede estar vacío
      // aunque el grupo SÍ esté pujando (place_bid nunca inserta ahí), así
      // que sacar la insignia de bid_orders mentía. Se corrige a la fuente real.
      supabase.from('groups').select('id, name, city, state, genre, bid_amount, bid_ends_at').eq('is_active', true).order('name'),
      supabase.from('sponsored_groups').select('group_id, ends_at').eq('is_active', true),
      supabase.from('recommendation_orders').select('group_id, ends_at').eq('status', 'paid').or(`ends_at.is.null,ends_at.gt.${now}`),
    ]);
    const sponMap = new Map((sponRes.data ?? []).map((s: any) => [s.group_id, s.ends_at]));
    const recMap  = new Map((recRes.data ?? []).map((r: any) => [r.group_id, r.ends_at]));
    setGroups((grpRes.data ?? []).map((g: any) => {
      const biddingActive = (g.bid_amount ?? 0) > 0 && g.bid_ends_at && new Date(g.bid_ends_at) > new Date();
      return {
        ...g,
        categoryKey: categoryKeyForGenre(g.genre),
        sponsored: sponMap.has(g.id),   sponsoredEndsAt: sponMap.get(g.id) ?? null,
        recommended: recMap.has(g.id),  recommendedEndsAt: recMap.get(g.id) ?? null,
        bidding: biddingActive,         biddingEndsAt: biddingActive ? g.bid_ends_at : null,
      };
    }));
    setGroupsLoading(false);
  };

  // ── Helpers ────────────────────────────────────────────────────────────────
  const daysLeft = (endsAt: string | null) => {
    if (!endsAt) return null;
    return Math.ceil((new Date(endsAt).getTime() - Date.now()) / 86400000);
  };

  const daysColor = (days: number | null) => {
    if (days === null) return COLORS.muted2;
    if (days <= 0)  return '#EF4444';
    if (days <= 7)  return '#F59E0B';
    return COLORS.green;
  };

  const calcCtr = (impressions: number, clicks: number) => {
    if (!impressions) return null;
    return ((clicks / impressions) * 100).toFixed(1);
  };

  // Grupos filtrados para el buscador del modal (nombre + categoría)
  const modalFilteredGroups = groups
    .filter(g => !freeGroupSearch || g.name.toLowerCase().includes(freeGroupSearch.toLowerCase()))
    .filter(g => !freeGroupCategory || g.categoryKey === freeGroupCategory)
    .slice(0, 8);

  // ── Render ─────────────────────────────────────────────────────────────────
  return (
    <SafeAreaView edges={['top']} style={s.container}>
      {/* Header */}
      <View style={s.header}>
        <Pressable style={s.backBtn} onPress={() => navigation.goBack()}>
          <Text style={s.backBtnText}>← Volver</Text>
        </Pressable>
        <Text style={s.title}>Anuncios</Text>
        <Pressable style={s.createFreeBtn} onPress={openCreateModal}>
          <Text style={s.createFreeBtnText}>+ Gratis</Text>
        </Pressable>
      </View>

      {/* ── VISTA: ANUNCIOS ─────────────────────────────────────────────────── */}
      <>
        <View style={s.statsRow}>
          <View style={[s.statCard, s.statCardGreen]}>
            <Text style={s.statVal}>{stats.activeCount}</Text>
            <Text style={s.statLabel}>Activos</Text>
          </View>
          <View style={[s.statCard, s.statCardGold]}>
            <Text style={[s.statVal, s.statValGold]}>
              ${walletIncome.total > 0 ? walletIncome.total.toLocaleString() : '—'}
            </Text>
            <Text style={s.statLabel}>Ingresos</Text>
          </View>
          <View style={s.statCard}>
            <Text style={s.statVal}>{stats.totalImpressions.toLocaleString()}</Text>
            <Text style={s.statLabel}>Impresiones</Text>
          </View>
          <View style={s.statCard}>
            <Text style={s.statVal}>{stats.avgCtr}%</Text>
            <Text style={s.statLabel}>CTR</Text>
          </View>
        </View>

        {walletIncome.total > 0 && (
          <View style={s.incomeRow}>
            {walletIncome.ad > 0 && (
              <View style={s.incomeChip}>
                <Text style={s.incomeChipText}>📢 ${walletIncome.ad.toLocaleString()}</Text>
              </View>
            )}
            {walletIncome.bid > 0 && (
              <View style={[s.incomeChip, s.incomeChipBid]}>
                <Text style={[s.incomeChipText, s.incomeChipTextBid]}>⬆️ ${walletIncome.bid.toLocaleString()}</Text>
              </View>
            )}
            {walletIncome.rec > 0 && (
              <View style={[s.incomeChip, s.incomeChipRec]}>
                <Text style={[s.incomeChipText, s.incomeChipTextRec]}>🔥 ${walletIncome.rec.toLocaleString()}</Text>
              </View>
            )}
          </View>
        )}

        <ScrollView horizontal showsHorizontalScrollIndicator={false} style={s.tabsScroll} contentContainerStyle={s.tabs}>
          {STATUS_TABS.map(t => {
            const count = tabCount(t.key);
            return (
              <Pressable
                key={t.key}
                style={[s.tab, tab === t.key && { borderColor: t.color, backgroundColor: `${t.color}18` }]}
                onPress={() => setTab(t.key)}
              >
                <Text style={[s.tabText, tab === t.key && { color: t.color }]}>{t.label}</Text>
                {count > 0 && (
                  <View style={[s.tabBadge, { backgroundColor: t.color }]}>
                    <Text style={s.tabBadgeText}>{count}</Text>
                  </View>
                )}
              </Pressable>
            );
          })}
        </ScrollView>

        <ScrollView horizontal showsHorizontalScrollIndicator={false} style={s.filterScroll} contentContainerStyle={s.filters}>
          {TYPE_FILTERS.map(f => (
            <Pressable
              key={String(f.key)}
              style={[s.filterChip, typeFilter === f.key && s.filterChipActive]}
              onPress={() => setTypeFilter(f.key)}
            >
              <Text style={[s.filterChipText, typeFilter === f.key && s.filterChipTextActive]}>{f.label}</Text>
            </Pressable>
          ))}
        </ScrollView>

        <ScrollView
          style={{ flex: 1 }}
          contentContainerStyle={{ padding: SPACING.xl, paddingBottom: 40 }}
          refreshControl={<RefreshControl refreshing={refreshing} onRefresh={() => { setRefreshing(true); fetchAds(); }} tintColor={COLORS.green} />}
        >
          {loading ? (
            <ActivityIndicator color={COLORS.green} style={{ marginTop: 60 }} />
          ) : filtered.length === 0 ? (
            <View style={s.empty}>
              <AlertCircle size={40} color={COLORS.muted} />
              <Text style={s.emptyText}>Sin anuncios en esta categoría</Text>
            </View>
          ) : (
            filtered.map((ad, idx) => {
              const days            = daysLeft(ad.ends_at);
              const effectiveStatus = tab === 'all'
                ? (isExpired(ad) && ad.status !== 'rejected' ? 'expired' : ad.status)
                : tab;
              const tabCfg     = STATUS_TABS.find(t => t.key === effectiveStatus) ?? STATUS_TABS[0];
              const ctrVal     = calcCtr(ad.impressions ?? 0, ad.clicks ?? 0);
              const advertiser = ad.advertiser_name ?? ad.advertiser_email ?? '—';
              const budget     = ad.budget ?? ad.total_budget ?? null;
              const hasMetrics = (ad.impressions ?? 0) > 0 || (ad.clicks ?? 0) > 0;
              const isTopActive = (tab === 'active' || tab === 'all') && idx === 0 && effectiveStatus === 'active';

              return (
                <View key={ad.id} style={[s.card, effectiveStatus === 'active' && s.cardActive]}>
                  {isTopActive && (
                    <View style={s.topBadge}>
                      <Text style={s.topBadgeText}>🔥 Más alto pago</Text>
                    </View>
                  )}
                  {ad.media_url && ad.media_type === 'image' ? (
                    <Image source={{ uri: ad.media_url }} style={s.cardMedia} resizeMode="cover" />
                  ) : ad.media_url && ad.media_type === 'video' ? (
                    <Pressable style={s.cardMediaVideo} onPress={() => setPreview(ad)}>
                      {/* Primer cuadro del video de fondo (sin reproducir) */}
                      <VideoPlayer
                        uri={ad.media_url}
                        style={StyleSheet.absoluteFill as any}
                        contentFit="cover"
                        muted
                      />
                      <LinearGradient
                        colors={['rgba(0,0,0,0.45)', 'rgba(0,0,0,0.15)']}
                        style={StyleSheet.absoluteFill}
                        start={{ x: 0, y: 0 }} end={{ x: 1, y: 1 }}
                      />
                      <Play size={26} color="#fff" fill="rgba(255,255,255,0.9)" />
                      <Text style={s.cardMediaVideoText}>Ver video</Text>
                    </Pressable>
                  ) : (
                    <LinearGradient
                      colors={['rgba(0,230,118,0.10)', 'rgba(0,0,0,0)']}
                      style={s.cardMediaPlaceholder}
                      start={{ x: 0, y: 0 }} end={{ x: 1, y: 1 }}
                    >
                      <Text style={{ fontSize: 28 }}>📢</Text>
                    </LinearGradient>
                  )}

                  <View style={s.cardBody}>
                    <View style={s.cardTopRow}>
                      {(() => {
                        const tc = TYPE_COLORS[ad.type] ?? COLORS.green;
                        return (
                          <View style={[s.typeBadge, { backgroundColor: tc + '20', borderColor: tc + '55' }]}>
                            <Text style={[s.typeBadgeText, { color: tc }]}>{TYPE_LABELS[ad.type] ?? ad.type}</Text>
                          </View>
                        );
                      })()}
                      {ad.is_free && (
                        <View style={s.freeBadge}>
                          <Text style={s.freeBadgeText}>GRATIS</Text>
                        </View>
                      )}
                      <View style={[s.statusBadge, { backgroundColor: `${tabCfg.color}22`, borderColor: `${tabCfg.color}55` }]}>
                        <Text style={[s.statusBadgeText, { color: tabCfg.color }]}>{tabCfg.label}</Text>
                      </View>
                      {days !== null && (
                        <View style={[s.daysPill, { borderColor: daysColor(days) + '55', backgroundColor: daysColor(days) + '18' }]}>
                          <Clock size={10} color={daysColor(days)} />
                          <Text style={[s.daysPillText, { color: daysColor(days) }]}>
                            {days <= 0 ? 'Expirado' : `${days}d`}
                          </Text>
                        </View>
                      )}
                    </View>

                    <Text style={s.cardTitle} numberOfLines={1}>{ad.title}</Text>
                    {ad.subtitle && <Text style={s.cardSub} numberOfLines={1}>{ad.subtitle}</Text>}

                    <View style={s.metaRow}>
                      <Text style={s.metaItem}>👤 {advertiser}</Text>
                      {ad.package_name && <Text style={s.metaItem}>📦 {ad.package_name}</Text>}
                    </View>

                    {budget && !ad.is_free ? (
                      <View style={s.incomeBar}>
                        <Text style={s.incomeBarIcon}>
                          {ad.type === 'bid_order' ? '⬆️' : ad.type === 'recommendation_ad' ? '🔥' : '📢'}
                        </Text>
                        <Text style={s.incomeBarLabel}>Ingreso:</Text>
                        <Text style={s.incomeBarAmount}>${Number(budget).toLocaleString()}</Text>
                        <View style={s.incomeBarPill}>
                          <Text style={s.incomeBarPillText}>
                            {ad.status === 'active' ? '✓ En billetera' : 'Pendiente pago'}
                          </Text>
                        </View>
                      </View>
                    ) : null}

                    {(ad.starts_at || ad.ends_at) && (
                      <Text style={s.dateText}>
                        📅 {ad.starts_at ? new Date(ad.starts_at).toLocaleDateString('es', { day: '2-digit', month: 'short' }) : '—'}
                        {' → '}
                        {ad.ends_at ? new Date(ad.ends_at).toLocaleDateString('es', { day: '2-digit', month: 'short', year: '2-digit' }) : '∞'}
                      </Text>
                    )}

                    {ad.rejection_reason && (
                      <View style={s.rejectionBox}>
                        <Text style={s.rejectionText}>❌ {ad.rejection_reason}</Text>
                      </View>
                    )}

                    {hasMetrics && (
                      <View style={s.metricsRow}>
                        <View style={s.metricChip}>
                          <Eye size={12} color={COLORS.muted2} />
                          <Text style={s.metricText}>{(ad.impressions ?? 0).toLocaleString()}</Text>
                        </View>
                        <View style={s.metricChip}>
                          <Text style={s.metricText}>🖱 {(ad.clicks ?? 0).toLocaleString()}</Text>
                        </View>
                        {ctrVal !== null && (
                          <View style={[s.metricChip, s.metricCtr]}>
                            <Text style={[s.metricText, { color: COLORS.green }]}>CTR {ctrVal}%</Text>
                          </View>
                        )}
                      </View>
                    )}

                    {(ad._source === 'bid' || ad._source === 'rec') && effectiveStatus === 'pending_review' && (
                      <View style={s.autoActivateNote}>
                        <Text style={s.autoActivateNoteText}>
                          ⚡ Se activa automáticamente al confirmar el pago
                        </Text>
                      </View>
                    )}

                    <View style={s.actions}>
                      <Pressable style={s.actionBtn} onPress={() => setPreview(ad)}>
                        <Eye size={14} color={COLORS.muted2} />
                        <Text style={s.actionBtnText}>Ver</Text>
                      </Pressable>
                      {/* ✏️ Editar — solo anuncios gratis del admin (sql/583), nunca los pagados */}
                      {!ad._source && ad.is_free && (
                        <Pressable style={s.actionBtn} onPress={() => openEditModal(ad)}>
                          <Pencil size={14} color={COLORS.muted2} />
                          <Text style={s.actionBtnText}>Editar</Text>
                        </Pressable>
                      )}
                      {!ad._source && !ad.is_free && effectiveStatus === 'pending_review' && (
                        <>
                          <Pressable style={[s.actionBtn, s.actionApprove]} onPress={() => handleApprove(ad.id, ad.title)}>
                            <Check size={14} color="#000" />
                            <Text style={[s.actionBtnText, { color: '#000' }]}>Aprobar</Text>
                          </Pressable>
                          <Pressable
                            style={[s.actionBtn, s.actionReject]}
                            onPress={() => { setRejectModal({ id: ad.id, title: ad.title }); setRejectReason(''); }}
                          >
                            <X size={14} color="#fff" />
                            <Text style={[s.actionBtnText, { color: '#fff' }]}>Rechazar</Text>
                          </Pressable>
                        </>
                      )}
                      {!ad._source && (effectiveStatus === 'active' || effectiveStatus === 'paused') && (
                        <Pressable
                          style={[s.actionBtn, effectiveStatus === 'active' ? s.actionPause : s.actionApprove]}
                          onPress={() => handleToggle(ad.id, ad.title, ad.status)}
                        >
                          {effectiveStatus === 'active'
                            ? <><Pause size={14} color={COLORS.muted2} /><Text style={s.actionBtnText}>Pausar</Text></>
                            : <><Play size={14} color="#000" /><Text style={[s.actionBtnText, { color: '#000' }]}>Reactivar</Text></>
                          }
                        </Pressable>
                      )}
                      {/* Bug real (2026-09-23, "no puedo borrar anuncios"):
                          este botón era el ÚNICO de la fila sin el candado
                          `!ad._source` — los anuncios de puja/patrocinio
                          (bid_packages/sponsored_groups) se mezclan en esta
                          misma lista con `ad._source` puesto, pero su `id`
                          NO existe en la tabla `advertisements` que busca
                          delete_ad() — de ahí el error "ad_not_found" al
                          intentar borrarlos. Mismo criterio que ya usan
                          Editar/Aprobar/Pausar arriba. */}
                      {!ad._source && (
                        <Pressable style={[s.actionBtn, s.actionDelete]} onPress={() => handleDelete(ad.id, ad.title)}>
                          <Trash2 size={14} color="#EF4444" />
                        </Pressable>
                      )}
                    </View>
                  </View>
                </View>
              );
            })
          )}
        </ScrollView>
      </>

      {/* ════════════════════════════════════════════════════════════════════
          MODAL: Crear anuncio gratis — con SegmentedControl
          ════════════════════════════════════════════════════════════════════ */}
      <Modal
        visible={createModal}
        transparent
        animationType="slide"
        onRequestClose={() => { setCreateModal(false); resetCreateForm(); }}
        onDismiss={() => { createModalDismissResolveRef.current?.(); createModalDismissResolveRef.current = null; }}
      >
        {/* Fondo y cuadro como HERMANOS (ninguno adentro del otro) — no uno
            envolviendo al otro. Petición real 2026-09-20: primero "se traba
            al deslizar" (un Pressable vacío envolviendo el ScrollView
            competía por el gesto de scroll); al quitar ese Pressable, un
            toque en espacio vacío del formulario (la imagen, entre campos)
            ya no tenía nada que lo detuviera y se colaba hasta el fondo,
            cerrando el modal ("me saca"). Con hermanos, un toque golpea a
            quien esté encima en ESE punto — nunca sube de uno a otro — así
            que ninguno de los 2 problemas puede volver a pasar. */}
        <View style={{ flex: 1 }}>
          <Pressable
            style={[StyleSheet.absoluteFill, { backgroundColor: 'rgba(0,0,0,0.6)' }]}
            onPress={() => { setCreateModal(false); resetCreateForm(); }}
          />
          <View style={[s.sheet, { height: Dimensions.get('window').height * 0.92, position: 'absolute', left: 0, right: 0, bottom: 0 }]}>
            <ScrollView style={{ flex: 1 }} showsVerticalScrollIndicator={false} keyboardShouldPersistTaps="handled">
              <View style={s.sheetHandle} />
              <Text style={s.sheetTitle}>{editingAdId ? 'Editar anuncio' : 'Crear anuncio gratis'}</Text>
              <Text style={s.sheetSub}>{editingAdId ? 'Los cambios se aplican de inmediato' : 'Se activa inmediatamente sin cobro'}</Text>

              {/* ── SegmentedControl — oculto al editar: solo aplica a anuncios
                  de imagen ya publicados, cambiar a "Promoción de grupo"
                  a medio editar no tendría sentido. ──────────────────── */}
              {!editingAdId && (
                <View style={s.segmentRow}>
                  <Pressable
                    style={[s.segmentBtn, freeSegment === 0 && s.segmentBtnActive]}
                    onPress={() => setFreeSegment(0)}
                  >
                    <Text style={[s.segmentBtnText, freeSegment === 0 && s.segmentBtnTextActive]}>
                      📷 Anuncios de Imagen
                    </Text>
                  </Pressable>
                  <Pressable
                    style={[s.segmentBtn, freeSegment === 1 && s.segmentBtnActive]}
                    onPress={() => setFreeSegment(1)}
                  >
                    <Text style={[s.segmentBtnText, freeSegment === 1 && s.segmentBtnTextActive]}>
                      👥 Promociones de Grupo
                    </Text>
                  </Pressable>
                </View>
              )}

              {/* ── SEGMENTO 0: Imagen (Banner / Perfil) ─────────────────── */}
              {freeSegment === 0 && (<>
                <Text style={s.sheetLabel}>Tipo</Text>
                <View style={s.chipRow}>
                  {IMAGE_AD_TYPES.map(t => (
                    <Pressable
                      key={t.key}
                      style={[
                        s.typeChip,
                        freeType === t.key
                          ? { backgroundColor: t.color + '22', borderColor: t.color }
                          : { borderColor: t.color + '44' },
                      ]}
                      onPress={() => setFreeType(t.key)}
                    >
                      <Text style={{ fontSize: 16 }}>{t.icon}</Text>
                      <Text style={[s.typeChipText, { color: freeType === t.key ? t.color : COLORS.muted2 }]}>
                        {t.label}
                      </Text>
                    </Pressable>
                  ))}
                </View>

                <Text style={s.sheetLabel}>Título *</Text>
                <TextInput
                  style={s.sheetInput}
                  value={freeTitle} onChangeText={setFreeTitle}
                  placeholder="Ej: ¡Descubre los mejores grupos!"
                  placeholderTextColor={COLORS.muted}
                />

                <Text style={s.sheetLabel}>Subtítulo (opcional)</Text>
                <TextInput
                  style={s.sheetInput}
                  value={freeSub} onChangeText={setFreeSub}
                  placeholder="Ej: Reserva con descuento"
                  placeholderTextColor={COLORS.muted}
                />

                <Text style={s.sheetLabel}>Botón de acción</Text>
                <View style={[s.chipRow, { marginBottom: 12 }]}>
                  <Pressable
                    style={[s.freeTypePill, freeShowBtn && s.freeTypePillActive]}
                    onPress={() => setFreeShowBtn(true)}
                  >
                    <Text style={[s.freeTypePillText, freeShowBtn && s.freeTypePillTextActive]}>
                      Con botón
                    </Text>
                  </Pressable>
                  <Pressable
                    style={[s.freeTypePill, !freeShowBtn && s.freeTypePillActive]}
                    onPress={() => setFreeShowBtn(false)}
                  >
                    <Text style={[s.freeTypePillText, !freeShowBtn && s.freeTypePillTextActive]}>
                      Sin botón
                    </Text>
                  </Pressable>
                </View>

                {freeShowBtn && (
                  <>
                    <Text style={s.sheetLabel}>Texto del botón</Text>
                    <TextInput
                      style={s.sheetInput}
                      value={freeBtnText} onChangeText={setFreeBtnText}
                      placeholder="Ver más"
                      placeholderTextColor={COLORS.muted}
                    />
                    <Text style={s.sheetLabel}>Enlace del botón (opcional)</Text>
                    <TextInput
                      style={s.sheetInput}
                      value={freeLinkUrl} onChangeText={setFreeLinkUrl}
                      placeholder="https://ejemplo.com — se abre al tocar el botón"
                      placeholderTextColor={COLORS.muted}
                      autoCapitalize="none" keyboardType="url"
                    />
                  </>
                )}

                <Text style={s.sheetLabel}>Imagen o video (opcional)</Text>
                {freeImageUrl ? (
                  <View style={s.freeMediaPreview}>
                    {freeMediaType === 'video' ? (
                      <>
                        <VideoView
                          player={trimPlayer}
                          style={s.freeMediaImg}
                          contentFit="cover"
                          nativeControls={false}
                        />
                        {/* Mientras no se sabe la duración total real (recién
                            cargando metadatos del video), avisar en vez de
                            dejar la vista pelada sin explicar por qué tarda. */}
                        {freeVideoTotalSecs === 0 && (
                          <View style={s.freeMediaLoading} pointerEvents="none">
                            <ActivityIndicator color="#fff" />
                            <Text style={s.freeMediaLoadingText}>Cargando video…</Text>
                          </View>
                        )}
                        <Pressable
                          style={s.previewPlayBtn}
                          onPress={previewPlaying ? handlePreviewPause : handlePreviewPlay}
                        >
                          {previewPlaying
                            ? <Pause size={28} color="#fff" />
                            : <Play  size={28} color="#fff" fill="#fff" />
                          }
                        </Pressable>
                      </>
                    ) : (
                      <>
                        <Image source={{ uri: freeImageUrl }} style={s.freeMediaImg} resizeMode="cover" />
                        <Pressable style={s.freeMediaRecrop} onPress={openRecrop} hitSlop={10}>
                          <Pencil size={12} color="#fff" />
                          <Text style={s.freeMediaRecropText}>Recortar de nuevo</Text>
                        </Pressable>
                      </>
                    )}
                    <Pressable
                      style={s.freeMediaRemove}
                      onPress={() => {
                        setFreeImageUrl(''); setFreeMediaType('image');
                        setRawPickUri(null); setRawPickW(0); setRawPickH(0);
                        if (playTimerRef.current) clearTimeout(playTimerRef.current);
                        trimPlayer.pause(); setPreviewPlaying(false);
                      }}
                    >
                      <X size={15} color={COLORS.text} />
                    </Pressable>
                  </View>
                ) : freeMediaUploading ? (
                  <View style={[s.freeMediaPickBtn, { marginBottom: 12, flexDirection: 'column', gap: 8 }]}>
                    <ActivityIndicator color={COLORS.green} />
                    <Text style={[s.freeMediaPickText, { color: COLORS.green }]}>
                      Subiendo… {freeUploadPct}%
                    </Text>
                    <View style={s.uploadBarTrack}>
                      <View style={[s.uploadBarFill, { width: `${freeUploadPct}%` as any }]} />
                    </View>
                  </View>
                ) : (
                  <View style={s.freeMediaPickRow}>
                    <Pressable style={[s.freeMediaPickBtn, { flex: 1 }]} onPress={() => pickFreeMedia('images')}>
                      <ImageIcon size={17} color={COLORS.muted2} />
                      <Text style={s.freeMediaPickText}>Subir imagen</Text>
                    </Pressable>
                    <Pressable style={[s.freeMediaPickBtn, { flex: 1 }]} onPress={() => pickFreeMedia('videos')}>
                      <VideoIcon size={17} color={COLORS.muted2} />
                      <Text style={s.freeMediaPickText}>Subir video</Text>
                    </Pressable>
                  </View>
                )}

                {/* ── Recorte de video — barra draggable estilo CapCut ──── */}
                {freeMediaType === 'video' && freeImageUrl && freeVideoTotalSecs > 0 ? (() => {
                  const total   = freeVideoTotalSecs;
                  const startPct = freeVideoStartSecs / total;
                  const endPct   = (freeVideoStartSecs + freeVideoDurationSecs) / total;
                  const fmt = (secs: number) =>
                    `${Math.floor(secs / 60)}:${String(secs % 60).padStart(2, '0')}`;

                  const onGrant = (e: GestureResponderEvent) => {
                    const x = e.nativeEvent.locationX;
                    const w = bwRef.current;
                    const ls = vsRef.current / vtRef.current * w;
                    const rs = (vsRef.current + vdRef.current) / vtRef.current * w;
                    dragRef.current = Math.abs(x - ls) <= Math.abs(x - rs) ? 'left' : 'right';
                  };

                  const onMove = (e: GestureResponderEvent) => {
                    if (!dragRef.current) return;
                    const w = bwRef.current; const tot = vtRef.current;
                    if (!w || !tot) return;
                    const secs = Math.round(Math.max(0, Math.min(w, e.nativeEvent.locationX)) / w * tot);
                    if (dragRef.current === 'left') {
                      const maxStart = vsRef.current + vdRef.current - 1;
                      const newStart = Math.min(secs, maxStart);
                      const delta = vsRef.current - newStart;
                      vsRef.current = newStart;
                      vdRef.current = Math.max(1, vdRef.current + delta);
                      setFreeVideoStartSecs(newStart);
                      setFreeVideoDurationSecs(vdRef.current);
                    } else {
                      const newEnd = Math.max(vsRef.current + 1, Math.min(tot, secs));
                      vdRef.current = newEnd - vsRef.current;
                      setFreeVideoDurationSecs(vdRef.current);
                    }
                  };

                  return (
                    <View style={s.trimBox}>
                      <Text style={s.sheetLabel}>
                        Recortar video — arrastra los bordes
                      </Text>
                      <View
                        style={s.trimTrack}
                        onLayout={e => { bwRef.current = e.nativeEvent.layout.width; }}
                        onStartShouldSetResponder={() => true}
                        onResponderGrant={onGrant}
                        onResponderMove={onMove}
                        onResponderRelease={() => { dragRef.current = null; }}
                      >
                        {/* Zona fuera de selección — oscura */}
                        <View style={[s.trimOutside, { left: 0, width: `${startPct * 100}%` as any }]} />
                        <View style={[s.trimOutside, { right: 0, width: `${(1 - endPct) * 100}%` as any }]} />
                        {/* Zona seleccionada — borde verde */}
                        <View style={[s.trimSelection, {
                          left: `${startPct * 100}%` as any,
                          width: `${(endPct - startPct) * 100}%` as any,
                        }]} />
                        {/* Handle izquierdo */}
                        <View style={[s.trimHandleWrap, { left: `${startPct * 100}%` as any }]}>
                          <View style={s.trimHandle} />
                        </View>
                        {/* Handle derecho */}
                        <View style={[s.trimHandleWrap, s.trimHandleRight, { left: `${endPct * 100}%` as any }]}>
                          <View style={s.trimHandle} />
                        </View>
                      </View>

                      {/* Etiquetas de tiempo */}
                      <View style={s.trimTimeRow}>
                        <Text style={s.trimTimeLabel}>▶ {fmt(freeVideoStartSecs)}</Text>
                        <Text style={s.trimTimeMid}>{freeVideoDurationSecs}s seleccionados</Text>
                        <Text style={s.trimTimeLabel}>{fmt(freeVideoStartSecs + freeVideoDurationSecs)} ■</Text>
                      </View>
                    </View>
                  );
                })() : null}

                <Text style={s.sheetLabel}>¿Dónde aparece?</Text>
                <View style={[s.chipRow, { marginBottom: 12 }]}>
                  {([
                    { key: 'all',     label: '🌐 Todos' },
                    { key: 'country', label: '🏳️ País' },
                    { key: 'state',   label: '📍 Estado' },
                  ] as const).map(opt => (
                    <Pressable
                      key={opt.key}
                      style={[s.freeTypePill, freeTargetScope === opt.key && s.freeTypePillActive]}
                      onPress={() => setFreeTargetScope(opt.key)}
                    >
                      <Text style={[s.freeTypePillText, freeTargetScope === opt.key && s.freeTypePillTextActive]}>
                        {opt.label}
                      </Text>
                    </Pressable>
                  ))}
                </View>

                {freeTargetScope !== 'all' && (
                  <>
                    <Text style={s.sheetLabel}>País</Text>
                    <ScrollView horizontal showsHorizontalScrollIndicator={false}
                      style={{ marginBottom: 12 }} contentContainerStyle={{ gap: 8, paddingHorizontal: 2 }}>
                      {COUNTRY_LIST.map(c => (
                        <Pressable key={c}
                          style={[s.freeTypePill, freeTargetCountry === c && s.freeTypePillActive]}
                          onPress={() => { setFreeTargetCountry(c); setFreeState(''); }}>
                          <Text style={[s.freeTypePillText, freeTargetCountry === c && s.freeTypePillTextActive]}>
                            {c}
                          </Text>
                        </Pressable>
                      ))}
                    </ScrollView>
                  </>
                )}

                {freeTargetScope === 'state' && freeTargetCountry !== '' && (
                  <>
                    <Text style={s.sheetLabel}>Estado / Región</Text>
                    {STATES_BY_COUNTRY[freeTargetCountry] ? (
                      <ScrollView horizontal showsHorizontalScrollIndicator={false}
                        style={{ marginBottom: 12 }} contentContainerStyle={{ gap: 8, paddingHorizontal: 2 }}>
                        {STATES_BY_COUNTRY[freeTargetCountry].map(st => (
                          <Pressable key={st}
                            style={[s.freeTypePill, freeState === st && s.freeTypePillActive]}
                            onPress={() => setFreeState(st)}>
                            <Text style={[s.freeTypePillText, freeState === st && s.freeTypePillTextActive]}>
                              {st}
                            </Text>
                          </Pressable>
                        ))}
                      </ScrollView>
                    ) : (
                      <TextInput
                        style={s.sheetInput}
                        value={freeState} onChangeText={setFreeState}
                        placeholder="Ej: Bogotá D.C., Barcelona"
                        placeholderTextColor={COLORS.muted}
                        autoCapitalize="words"
                      />
                    )}
                  </>
                )}

                {/* 📍 Espacios del área elegida (informativo — el admin puede
                    publicar igual, pero sabe si el carrusel va lleno) */}
                {freeAvail && (() => {
                  const d = freeAvail.scope === 'state'
                    ? (freeAvail.states_detail?.[0] ?? null)
                    : freeAvail;
                  if (!d) return null;
                  const free = d.free ?? 0;
                  return (
                    <Text style={{
                      fontFamily: FONTS.bodyMedium, fontSize: 12, lineHeight: 17,
                      marginBottom: 12,
                      color: free > 0 ? COLORS.green : '#FF6D00',
                    }}>
                      {free > 0
                        ? `✅ ${free} de ${d.limit} espacios libres en esta área`
                        : `⚠️ Área llena (${d.used ?? d.limit}/${d.limit}) — puedes publicar como admin, pero el carrusel rotará más lento`}
                    </Text>
                  );
                })()}
              </>)}

              {/* ── SEGMENTO 1: Promociones de grupo ─────────────────────── */}
              {freeSegment === 1 && (<>
                <Text style={s.sheetLabel}>Tipo de promoción</Text>
                <View style={s.chipRow}>
                  {GROUP_PROMO_TYPES.map(t => (
                    <Pressable
                      key={t.key}
                      style={[
                        s.typeChip,
                        freeGroupPromoType === t.key
                          ? { backgroundColor: t.color + '22', borderColor: t.color }
                          : { borderColor: t.color + '44' },
                      ]}
                      onPress={() => setFreeGroupPromoType(t.key)}
                    >
                      <Text style={{ fontSize: 16 }}>{t.icon}</Text>
                      <Text style={[s.typeChipText, { color: freeGroupPromoType === t.key ? t.color : COLORS.muted2 }]}>
                        {t.label}
                      </Text>
                    </Pressable>
                  ))}
                </View>

                <Text style={s.sheetLabel}>Categoría (sql/610: 5 plazas por categoría por estado)</Text>
                <ScrollView horizontal showsHorizontalScrollIndicator={false} style={{ marginBottom: 8 }}>
                  <View style={{ flexDirection: 'row', gap: 6, paddingRight: 8 }}>
                    <Pressable
                      style={[
                        s.typeChip,
                        !freeGroupCategory
                          ? { backgroundColor: COLORS.green + '22', borderColor: COLORS.green }
                          : { borderColor: COLORS.muted2 + '44' },
                      ]}
                      onPress={() => { setFreeGroupCategory(null); }}
                    >
                      <Text style={[s.typeChipText, { color: !freeGroupCategory ? COLORS.green : COLORS.muted2 }]}>
                        Todas
                      </Text>
                    </Pressable>
                    {PROVIDER_CATEGORIES.map(cat => (
                      <Pressable
                        key={cat.key}
                        style={[
                          s.typeChip,
                          freeGroupCategory === cat.key
                            ? { backgroundColor: COLORS.green + '22', borderColor: COLORS.green }
                            : { borderColor: COLORS.muted2 + '44' },
                        ]}
                        onPress={() => {
                          setFreeGroupCategory(cat.key);
                          if (selectedGroup && selectedGroup.categoryKey !== cat.key) setFreeGroupId(null);
                        }}
                      >
                        <Text style={{ fontSize: 14 }}>{cat.emoji}</Text>
                        <Text style={[s.typeChipText, { color: freeGroupCategory === cat.key ? COLORS.green : COLORS.muted2 }]}>
                          {t(cat.labelKey)}
                        </Text>
                      </Pressable>
                    ))}
                  </View>
                </ScrollView>

                <Text style={s.sheetLabel}>Buscar grupo</Text>
                <TextInput
                  style={[s.sheetInput, { minHeight: 44, marginBottom: 8 }]}
                  value={freeGroupSearchDisplay} onChangeText={handleGroupSearch}
                  placeholder="Nombre del grupo..."
                  placeholderTextColor={COLORS.muted}
                />

                {groupsLoading || searchLoading ? (
                  <ActivityIndicator color={COLORS.green} style={{ marginBottom: 16 }} />
                ) : (
                  <View style={s.groupPickerList}>
                    {modalFilteredGroups.length === 0 ? (
                      <Text style={[s.sheetLabel, { textAlign: 'center', marginBottom: 8 }]}>
                        Sin resultados
                      </Text>
                    ) : modalFilteredGroups.map(g => (
                      <Pressable
                        key={g.id}
                        style={[
                          s.groupPickerItem,
                          freeGroupId === g.id && s.groupPickerItemActive,
                        ]}
                        onPress={() => setFreeGroupId(g.id)}
                      >
                        <View style={{ flexDirection: 'row', alignItems: 'center', gap: 6 }}>
                          <Text style={[s.groupPickerItemText, { flex: 1 }, freeGroupId === g.id && { color: COLORS.green }]} numberOfLines={1}>
                            {g.name}
                          </Text>
                          {/* Promos ya activas de este grupo */}
                          {g.sponsored   && <Text style={{ fontSize: 12 }}>⭐</Text>}
                          {g.recommended && <Text style={{ fontSize: 12 }}>🔥</Text>}
                          {g.bidding     && <Text style={{ fontSize: 12 }}>⬆️</Text>}
                        </View>
                        <Text style={s.groupPickerItemSub}>{[g.city, g.state].filter(Boolean).join(', ')}</Text>
                      </Pressable>
                    ))}
                  </View>
                )}

                {freeGroupPromoType === 'bidding' && !groupPromoActive && (
                  <>
                    <Text style={s.sheetLabel}>Monto ficticio para ranking ($)</Text>
                    <TextInput
                      style={[s.sheetInput, { minHeight: 44, marginBottom: 16 }]}
                      value={String(freeBidAmount)}
                      onChangeText={v => setFreeBidAmount(Number(v.replace(/[^0-9]/g, '')) || 0)}
                      placeholder="Ej: 100"
                      placeholderTextColor={COLORS.muted}
                      keyboardType="numeric"
                    />
                  </>
                )}

                {/* Targeting automático: la promo solo aparece en el estado del grupo */}
                {selectedGroup && !groupPromoActive && (
                  <View style={s.targetingNote}>
                    <Text style={s.targetingNoteText}>
                      📍 Solo aparecerá en <Text style={{ color: COLORS.green }}>
                        {selectedGroup.state ?? 'el estado del grupo'}
                      </Text> — automático según la ubicación del grupo.
                    </Text>
                  </View>
                )}

                {/* Aviso cuando la promo elegida ya está activa para ese grupo */}
                {groupPromoActive && (
                  <View style={s.activePromoNote}>
                    <Text style={s.activePromoNoteText}>
                      Este grupo ya tiene esta promoción activa — el botón la desactivará.
                    </Text>
                  </View>
                )}
              </>)}

              {/* ── Duración (compartida; oculta si se va a desactivar) ──── */}
              {!(freeSegment === 1 && groupPromoActive) && (
                <>
                  <Text style={[s.sheetLabel, { marginTop: 4 }]}>Duración</Text>
                  <View style={s.chipRow}>
                    {FREE_DURATIONS.map(d => (
                      <Pressable
                        key={d.days}
                        style={[s.freeTypePill, freeDays === d.days && s.freeTypePillActive]}
                        onPress={() => setFreeDays(d.days)}
                      >
                        <Text style={[s.freeTypePillText, freeDays === d.days && s.freeTypePillTextActive]}>
                          {d.label}
                        </Text>
                      </Pressable>
                    ))}
                  </View>
                </>
              )}

              <View style={{ flexDirection: 'row', gap: 12, marginTop: 8 }}>
                <Pressable
                  style={[s.sheetBtn, { flex: 1, backgroundColor: COLORS.card }]}
                  onPress={() => { setCreateModal(false); resetCreateForm(); }}
                >
                  <Text style={[s.sheetBtnText, { color: COLORS.muted2 }]}>Cancelar</Text>
                </Pressable>
                <Pressable
                  style={[
                    s.sheetBtn,
                    {
                      flex: 2,
                      backgroundColor: freeSegment === 1 && groupPromoActive ? '#EF4444' : COLORS.green,
                      opacity: freeCreating || freeMediaUploading ? 0.6 : 1,
                    },
                  ]}
                  onPress={handleCreateFreeAd}
                  disabled={freeCreating || freeMediaUploading}
                >
                  <Text style={[s.sheetBtnText, { color: freeSegment === 1 && groupPromoActive ? '#fff' : '#000' }]}>
                    {freeCreating
                      ? 'Procesando...'
                      : editingAdId
                        ? '✓ Guardar cambios'
                        : freeSegment === 1 && groupPromoActive
                          ? '✕ Desactivar promoción'
                          : '✓ Crear gratis'}
                  </Text>
                </Pressable>
              </View>
            </ScrollView>
          </View>
        </View>
      </Modal>

      {/* Modal: Reject */}
      <Modal visible={!!rejectModal} transparent animationType="slide" onRequestClose={() => setRejectModal(null)}>
        <Pressable style={s.overlay} onPress={() => setRejectModal(null)}>
          <Pressable style={s.sheet} onPress={() => {}}>
            <View style={s.sheetHandle} />
            <Text style={s.sheetTitle}>Rechazar anuncio</Text>
            <Text style={s.sheetSub} numberOfLines={1}>{rejectModal?.title}</Text>
            <Text style={s.sheetLabel}>Motivo del rechazo (opcional)</Text>
            <TextInput
              style={s.sheetInput}
              value={rejectReason} onChangeText={setRejectReason}
              placeholder="Ej: Contenido no apropiado, imagen de baja calidad..."
              placeholderTextColor={COLORS.muted}
              multiline numberOfLines={3} textAlignVertical="top"
            />
            <View style={{ flexDirection: 'row', gap: 12, marginTop: 4 }}>
              <Pressable style={[s.sheetBtn, { flex: 1, backgroundColor: COLORS.card }]} onPress={() => setRejectModal(null)}>
                <Text style={[s.sheetBtnText, { color: COLORS.muted2 }]}>Cancelar</Text>
              </Pressable>
              <Pressable style={[s.sheetBtn, { flex: 1, backgroundColor: '#EF4444' }]} onPress={handleReject}>
                <Text style={[s.sheetBtnText, { color: '#fff' }]}>Rechazar</Text>
              </Pressable>
            </View>
          </Pressable>
        </Pressable>
      </Modal>

      {/* Modal: Preview */}
      <Modal visible={!!preview} transparent animationType="fade" onRequestClose={() => setPreview(null)}>
        <Pressable style={s.overlay} onPress={() => setPreview(null)}>
          <View style={s.previewSheet}>
            <Text style={s.sheetTitle}>{preview?.title}</Text>
            {preview?.subtitle && <Text style={s.sheetSub}>{preview?.subtitle}</Text>}
            {preview?.media_url && preview?.media_type === 'image' && (
              <Image source={{ uri: preview.media_url }} style={s.previewImage} resizeMode="cover" />
            )}
            {preview?.media_url && preview?.media_type === 'video' && (
              <VideoPlayer
                uri={preview.media_url}
                style={s.previewImage}
                contentFit="cover"
                nativeControls
                autoPlay
              />
            )}
            <View style={s.previewRow}>
              <Text style={s.previewLabel}>Tipo</Text>
              <Text style={s.previewVal}>{TYPE_LABELS[preview?.type] ?? preview?.type}</Text>
            </View>
            <View style={s.previewRow}>
              <Text style={s.previewLabel}>Anunciante</Text>
              <Text style={s.previewVal} numberOfLines={1}>{preview?.advertiser_name ?? preview?.advertiser_email ?? '—'}</Text>
            </View>
            {(preview?.budget ?? preview?.total_budget) ? (
              <View style={s.previewRow}>
                <Text style={s.previewLabel}>Presupuesto</Text>
                <Text style={s.previewVal}>${(preview.budget ?? preview.total_budget).toLocaleString()}</Text>
              </View>
            ) : null}
            <View style={s.previewRow}>
              <Text style={s.previewLabel}>Botón CTA</Text>
              <Text style={s.previewVal}>{preview?.button_text ?? '—'}</Text>
            </View>
            {preview?.ends_at && (
              <View style={s.previewRow}>
                <Text style={s.previewLabel}>Expira</Text>
                <Text style={s.previewVal}>{new Date(preview.ends_at).toLocaleDateString()}</Text>
              </View>
            )}
            {(preview?.impressions ?? 0) > 0 && (
              <View style={s.previewRow}>
                <Text style={s.previewLabel}>CTR</Text>
                <Text style={[s.previewVal, { color: COLORS.green }]}>
                  {calcCtr(preview.impressions, preview.clicks ?? 0)}%
                </Text>
              </View>
            )}
            <Pressable style={[s.sheetBtn, { backgroundColor: COLORS.green, marginTop: 16 }]} onPress={() => setPreview(null)}>
              <Text style={[s.sheetBtnText, { color: '#000' }]}>Cerrar</Text>
            </Pressable>
          </View>
        </Pressable>
      </Modal>

      <ImageCropperModal
        visible={cropOpen && !!rawPickUri}
        imageUri={rawPickUri}
        imageWidth={rawPickW}
        imageHeight={rawPickH}
        aspectRatio={cropAspectRatio}
        frameLabel={cropFrameLabel}
        onCancel={handleCropCancel}
        onDone={handleCropDone}
      />
    </SafeAreaView>
  );
}

const s = StyleSheet.create({
  container: { flex: 1, backgroundColor: COLORS.bg },
  header: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    paddingHorizontal: SPACING.xl, paddingVertical: 12,
  },
  backBtn:     { paddingVertical: 4 },
  backBtnText: { fontFamily: FONTS.bodyMedium, fontSize: 14, color: COLORS.green },
  title:       { fontFamily: FONTS.title, fontSize: 20, color: COLORS.text },

  // Botón "+ Gratis" más prominente
  createFreeBtn: {
    backgroundColor: COLORS.green, borderRadius: RADIUS.full,
    paddingHorizontal: 14, paddingVertical: 8,
  },
  createFreeBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: '#000' },

  // ── Stats ──────────────────────────────────────────────────────────────────
  statsRow: { flexDirection: 'row', paddingHorizontal: SPACING.xl, paddingBottom: 12, gap: 8 },
  statCard: {
    flex: 1, backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    padding: 10, alignItems: 'center', borderWidth: 1, borderColor: COLORS.border,
  },
  statCardGreen: { borderColor: 'rgba(0,230,118,0.3)', backgroundColor: 'rgba(0,230,118,0.08)' },
  statCardGold:  { borderColor: 'rgba(201,168,76,0.4)', backgroundColor: 'rgba(201,168,76,0.08)' },
  statVal:       { fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.text },
  statValGold:   { color: '#C9A84C' },
  statLabel:     { fontFamily: FONTS.body, fontSize: 10, color: COLORS.muted2, marginTop: 2 },

  // ── Income row ─────────────────────────────────────────────────────────────
  incomeRow: { flexDirection: 'row', gap: 8, paddingHorizontal: SPACING.xl, paddingBottom: 10, flexWrap: 'wrap' },
  incomeChip: {
    backgroundColor: 'rgba(201,168,76,0.12)', borderWidth: 1, borderColor: 'rgba(201,168,76,0.35)',
    borderRadius: RADIUS.full, paddingHorizontal: 12, paddingVertical: 5,
  },
  incomeChipText:    { fontFamily: FONTS.bodySemiBold, fontSize: 12, color: '#C9A84C' },
  incomeChipBid:     { backgroundColor: 'rgba(167,139,250,0.12)', borderColor: 'rgba(167,139,250,0.35)' },
  incomeChipTextBid: { color: '#A78BFA' },
  incomeChipRec:     { backgroundColor: 'rgba(255,109,0,0.12)', borderColor: 'rgba(255,109,0,0.35)' },
  incomeChipTextRec: { color: '#FF6D00' },

  // ── Tabs ───────────────────────────────────────────────────────────────────
  tabsScroll: { flexGrow: 0 },
  tabs: { paddingHorizontal: SPACING.xl, gap: 10, marginBottom: 4 },
  tab: {
    flexDirection: 'row', alignItems: 'center', gap: 6,
    paddingHorizontal: 16, paddingVertical: 8, borderRadius: RADIUS.full,
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
  },
  tabText:      { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2 },
  tabBadge:     { minWidth: 18, height: 18, borderRadius: 9, alignItems: 'center', justifyContent: 'center', paddingHorizontal: 4 },
  tabBadgeText: { fontFamily: FONTS.bodySemiBold, fontSize: 10, color: '#000' },

  // ── Filter ─────────────────────────────────────────────────────────────────
  filterScroll: { flexGrow: 0, marginBottom: 4 },
  filters: { paddingHorizontal: SPACING.xl, gap: 8, paddingBottom: 8 },
  filterChip: {
    paddingHorizontal: 12, paddingVertical: 6, borderRadius: RADIUS.full,
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
  },
  filterChipActive:     { backgroundColor: 'rgba(0,230,118,0.15)', borderColor: COLORS.green },
  filterChipText:       { fontFamily: FONTS.bodyMedium, fontSize: 12, color: COLORS.muted2 },
  filterChipTextActive: { color: COLORS.green },

  // ── Empty ──────────────────────────────────────────────────────────────────
  empty:     { alignItems: 'center', paddingTop: 60, gap: 12 },
  emptyText: { fontFamily: FONTS.body, fontSize: 14, color: COLORS.muted2 },

  // ── Ad Card ────────────────────────────────────────────────────────────────
  card: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.xl,
    borderWidth: 1, borderColor: COLORS.border, overflow: 'hidden', marginBottom: 16,
  },
  cardActive:          { borderColor: 'rgba(0,230,118,0.25)' },
  topBadge: {
    backgroundColor: 'rgba(255,109,0,0.15)', borderBottomWidth: 1, borderBottomColor: 'rgba(255,109,0,0.3)',
    paddingHorizontal: 14, paddingVertical: 5,
  },
  topBadgeText:        { fontFamily: FONTS.bodyMedium, fontSize: 11, color: '#FF6D00' },
  cardMedia:           { width: '100%', height: 100 },
  cardMediaPlaceholder:{ width: '100%', height: 70, alignItems: 'center', justifyContent: 'center' },
  cardMediaVideo: {
    width: '100%', height: 90, backgroundColor: '#111',
    alignItems: 'center', justifyContent: 'center', flexDirection: 'row', gap: 10,
  },
  cardMediaVideoText:  { fontFamily: FONTS.bodyMedium, fontSize: 13, color: '#fff' },
  cardBody:            { padding: 14 },
  cardTopRow:          { flexDirection: 'row', alignItems: 'center', gap: 8, marginBottom: 8, flexWrap: 'wrap' },
  typeBadge: {
    borderRadius: RADIUS.full, paddingHorizontal: 10, paddingVertical: 3, borderWidth: 1,
  },
  typeBadgeText:   { fontFamily: FONTS.bodyMedium, fontSize: 11 },
  statusBadge:     { borderRadius: RADIUS.full, paddingHorizontal: 10, paddingVertical: 3, borderWidth: 1 },
  statusBadgeText: { fontFamily: FONTS.bodyMedium, fontSize: 11 },
  daysPill: {
    flexDirection: 'row', alignItems: 'center', gap: 3,
    borderRadius: RADIUS.full, paddingHorizontal: 8, paddingVertical: 3, borderWidth: 1,
  },
  daysPillText:    { fontFamily: FONTS.bodySemiBold, fontSize: 10 },
  cardTitle:       { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.text, marginBottom: 2 },
  cardSub:         { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2, marginBottom: 8 },
  metaRow:         { gap: 4, marginBottom: 6 },
  metaItem:        { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2 },
  dateText:        { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, marginBottom: 8 },
  rejectionBox: {
    backgroundColor: 'rgba(239,68,68,0.1)', borderRadius: RADIUS.md, padding: 10, marginBottom: 8,
    borderWidth: 1, borderColor: 'rgba(239,68,68,0.3)',
  },
  rejectionText:   { fontFamily: FONTS.body, fontSize: 12, color: '#EF4444' },
  metricsRow:      { flexDirection: 'row', gap: 8, marginBottom: 8, flexWrap: 'wrap' },
  metricChip: {
    flexDirection: 'row', alignItems: 'center', gap: 4,
    backgroundColor: COLORS.card2, borderRadius: RADIUS.full, paddingHorizontal: 10, paddingVertical: 4,
  },
  metricCtr:  { backgroundColor: 'rgba(0,230,118,0.1)', borderWidth: 1, borderColor: 'rgba(0,230,118,0.25)' },
  metricText: { fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.muted2 },
  actions: { flexDirection: 'row', gap: 8, flexWrap: 'wrap', marginTop: 4 },
  actionBtn: {
    flexDirection: 'row', alignItems: 'center', gap: 5,
    paddingHorizontal: 14, paddingVertical: 8, borderRadius: RADIUS.full,
    backgroundColor: COLORS.card2, borderWidth: 1, borderColor: COLORS.border,
  },
  actionBtnText: { fontFamily: FONTS.bodyMedium, fontSize: 12, color: COLORS.muted2 },
  actionApprove: { backgroundColor: COLORS.green, borderColor: COLORS.green },
  actionReject:  { backgroundColor: '#EF4444', borderColor: '#EF4444' },
  actionPause:   { backgroundColor: COLORS.card2, borderColor: COLORS.border },
  actionDelete:  { paddingHorizontal: 10, borderColor: 'rgba(239,68,68,0.4)' },
  autoActivateNote: {
    backgroundColor: 'rgba(0,230,118,0.08)', borderWidth: 1, borderColor: 'rgba(0,230,118,0.25)',
    borderRadius: RADIUS.md, paddingHorizontal: 12, paddingVertical: 8, marginBottom: 10,
  },
  autoActivateNoteText: { fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.green },
  incomeBar: {
    flexDirection: 'row', alignItems: 'center', gap: 6,
    backgroundColor: 'rgba(201,168,76,0.10)', borderWidth: 1, borderColor: 'rgba(201,168,76,0.3)',
    borderRadius: RADIUS.md, paddingHorizontal: 10, paddingVertical: 6, marginTop: 6,
  },
  incomeBarIcon:     { fontSize: 13 },
  incomeBarLabel:    { fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.muted2 },
  incomeBarAmount:   { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: '#C9A84C', flex: 1 },
  incomeBarPill:     { backgroundColor: 'rgba(0,230,118,0.12)', borderRadius: RADIUS.full, paddingHorizontal: 8, paddingVertical: 2 },
  incomeBarPillText: { fontFamily: FONTS.bodyMedium, fontSize: 10, color: COLORS.green },

  freeBadge: {
    backgroundColor: 'rgba(0,230,118,0.15)', borderRadius: RADIUS.full,
    paddingHorizontal: 8, paddingVertical: 3, borderWidth: 1, borderColor: 'rgba(0,230,118,0.45)',
  },
  freeBadgeText: { fontFamily: FONTS.bodySemiBold, fontSize: 10, color: COLORS.green },

  // ── View toggle ────────────────────────────────────────────────────────────
  viewToggle: {
    flexDirection: 'row', backgroundColor: COLORS.card2,
    borderRadius: RADIUS.full, borderWidth: 1, borderColor: COLORS.border, overflow: 'hidden',
  },
  viewToggleBtn:         { paddingHorizontal: 14, paddingVertical: 6 },
  viewToggleBtnActive:   { backgroundColor: COLORS.green },
  viewToggleBtnText:     { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2 },
  viewToggleBtnTextActive: { color: '#000' },

  // ── Groups view ────────────────────────────────────────────────────────────
  groupCard: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.xl,
    borderWidth: 1, borderColor: COLORS.border, padding: 14, marginBottom: 12,
  },
  groupCardHeader:  { marginBottom: 10 },
  groupCardName:    { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.text },
  groupCardCity:    { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, marginTop: 2 },
  groupCardActions: { flexDirection: 'row', gap: 8, flexWrap: 'wrap' },
  groupActBtn: {
    flexDirection: 'row', alignItems: 'center', gap: 4,
    paddingHorizontal: 12, paddingVertical: 7, borderRadius: RADIUS.full,
    backgroundColor: 'transparent', borderWidth: 1.5,
  },
  groupActBtnText: { fontFamily: FONTS.bodyMedium, fontSize: 12 },
  groupActBtnDaysPill: {
    borderRadius: RADIUS.full, paddingHorizontal: 6, paddingVertical: 2, marginLeft: 2,
  },
  groupActBtnDaysText: { fontFamily: FONTS.bodySemiBold, fontSize: 10 },

  // ── Modals ─────────────────────────────────────────────────────────────────
  overlay: { flex: 1, backgroundColor: 'rgba(0,0,0,0.6)', justifyContent: 'flex-end' },
  sheet: {
    backgroundColor: COLORS.card2, borderTopLeftRadius: 24, borderTopRightRadius: 24,
    padding: SPACING.xl, paddingBottom: 36,
  },
  sheetHandle: {
    width: 40, height: 4, borderRadius: 2, backgroundColor: COLORS.border,
    alignSelf: 'center', marginBottom: 18,
  },
  sheetTitle: { fontFamily: FONTS.title, fontSize: 18, color: COLORS.text, marginBottom: 4 },
  sheetSub:   { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2, marginBottom: 16 },
  sheetLabel: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2, marginBottom: 8 },
  sheetInput: {
    backgroundColor: COLORS.bg, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 14, paddingVertical: 12,
    fontFamily: FONTS.body, fontSize: 14, color: COLORS.text,
    minHeight: 44, marginBottom: 16,
  },
  sheetBtn:     { borderRadius: RADIUS.md, paddingVertical: 14, alignItems: 'center', justifyContent: 'center' },
  sheetBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 15 },

  previewSheet: {
    backgroundColor: COLORS.card2, borderRadius: 24,
    margin: SPACING.xl, padding: SPACING.xl,
  },
  previewImage: { width: '100%', height: 140, borderRadius: RADIUS.lg, marginVertical: 12 },
  previewRow: {
    flexDirection: 'row', justifyContent: 'space-between',
    paddingVertical: 6, borderBottomWidth: 1, borderBottomColor: COLORS.border,
  },
  previewLabel: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2 },
  previewVal:   { fontFamily: FONTS.body, fontSize: 13, color: COLORS.text, maxWidth: '60%', textAlign: 'right' },

  // ── SegmentedControl ───────────────────────────────────────────────────────
  segmentRow: {
    flexDirection: 'row', backgroundColor: COLORS.bg,
    borderRadius: RADIUS.lg, borderWidth: 1, borderColor: COLORS.border,
    marginBottom: 20, overflow: 'hidden',
  },
  segmentBtn: {
    flex: 1, paddingVertical: 10, alignItems: 'center', justifyContent: 'center',
  },
  segmentBtnActive: { backgroundColor: COLORS.green },
  segmentBtnText:   { fontFamily: FONTS.bodyMedium, fontSize: 12, color: COLORS.muted2 },
  segmentBtnTextActive: { color: '#000' },

  // ── Type chips con color ───────────────────────────────────────────────────
  chipRow: { flexDirection: 'row', gap: 8, flexWrap: 'wrap', marginBottom: 16 },
  typeChip: {
    flexDirection: 'row', alignItems: 'center', gap: 6,
    paddingHorizontal: 14, paddingVertical: 9,
    borderRadius: RADIUS.full, borderWidth: 1.5,
    backgroundColor: 'transparent',
  },
  typeChipText: { fontFamily: FONTS.bodyMedium, fontSize: 13 },

  // ── Group picker en modal ──────────────────────────────────────────────────
  groupPickerList: {
    borderRadius: RADIUS.lg, borderWidth: 1, borderColor: COLORS.border,
    backgroundColor: COLORS.bg, marginBottom: 16, overflow: 'hidden',
  },
  groupPickerItem: {
    paddingHorizontal: 14, paddingVertical: 12,
    borderBottomWidth: 1, borderBottomColor: COLORS.border,
  },
  groupPickerItemActive: { backgroundColor: 'rgba(0,230,118,0.08)' },
  groupPickerItemText:   { fontFamily: FONTS.bodyMedium, fontSize: 14, color: COLORS.text },
  groupPickerItemSub:    { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted2, marginTop: 2 },

  // ── Duration pills (reutilizados en ambos modales) ─────────────────────────
  freeTypePill: {
    paddingHorizontal: 12, paddingVertical: 7, borderRadius: RADIUS.full,
    backgroundColor: COLORS.card2, borderWidth: 1, borderColor: COLORS.border,
  },
  freeTypePillActive:     { backgroundColor: 'rgba(0,230,118,0.15)', borderColor: COLORS.green },
  freeTypePillText:       { fontFamily: FONTS.bodyMedium, fontSize: 12, color: COLORS.muted2 },
  freeTypePillTextActive: { color: COLORS.green },

  // ── Media del anuncio gratis (subida, no URL) ──────────────────────────────
  freeMediaPickRow: { flexDirection: 'row', gap: 10, marginBottom: 12 },
  freeMediaPickBtn: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 8,
    backgroundColor: COLORS.card, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border, paddingVertical: 14,
  },
  freeMediaPickText: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2 },
  freeMediaPreview: {
    height: 140, borderRadius: RADIUS.md, overflow: 'hidden',
    backgroundColor: COLORS.card, marginBottom: 12, position: 'relative',
  },
  freeMediaImg: { width: '100%', height: '100%' },
  freeMediaVideoBox: {
    flex: 1, backgroundColor: '#111',
    alignItems: 'center', justifyContent: 'center', gap: 6,
  },
  freeMediaVideoLabel: { fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.muted2, letterSpacing: 1 },
  freeMediaRemove: {
    position: 'absolute', top: 8, right: 8,
    width: 28, height: 28, borderRadius: 14,
    backgroundColor: 'rgba(0,0,0,0.65)', alignItems: 'center', justifyContent: 'center',
  },
  freeMediaRecrop: {
    position: 'absolute', bottom: 8, right: 8,
    flexDirection: 'row', alignItems: 'center', gap: 6,
    backgroundColor: 'rgba(0,0,0,0.7)', borderRadius: 8,
    paddingHorizontal: 10, paddingVertical: 6,
  },
  freeMediaRecropText: { fontFamily: FONTS.bodyMedium, fontSize: 11.5, color: '#fff' },
  previewPlayBtn: {
    position: 'absolute',
    top: '50%' as any, left: '50%' as any,
    marginTop: -26, marginLeft: -26,
    width: 52, height: 52, borderRadius: 26,
    backgroundColor: 'rgba(0,0,0,0.55)',
    alignItems: 'center', justifyContent: 'center',
  },
  freeMediaLoading: {
    ...StyleSheet.absoluteFill,
    backgroundColor: 'rgba(0,0,0,0.55)',
    alignItems: 'center', justifyContent: 'center', gap: 6,
  },
  freeMediaLoadingText: { fontFamily: FONTS.bodyMedium, fontSize: 12, color: '#fff' },
  uploadBarTrack: {
    width: '80%', height: 4, borderRadius: 2,
    backgroundColor: COLORS.border, overflow: 'hidden',
  },
  uploadBarFill: { height: 4, borderRadius: 2, backgroundColor: COLORS.green },

  // ── Trim de video (barra draggable estilo CapCut) ─────────────────────────
  trimBox: {
    backgroundColor: COLORS.bg, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    padding: 14, marginBottom: 16, gap: 10,
  },
  // Barra principal — toda la duración del video
  trimTrack: {
    height: 52, borderRadius: 8, overflow: 'hidden',
    backgroundColor: '#0a0a0a', position: 'relative',
  },
  // Zonas oscuras fuera de la selección
  trimOutside: {
    position: 'absolute', top: 0, bottom: 0,
    backgroundColor: 'rgba(0,0,0,0.68)',
  },
  // Zona verde seleccionada
  trimSelection: {
    position: 'absolute', top: 0, bottom: 0,
    borderTopWidth: 3, borderBottomWidth: 3,
    borderColor: COLORS.green,
    backgroundColor: 'rgba(0,230,118,0.12)',
  },
  // Contenedor posicionador del handle
  trimHandleWrap: {
    position: 'absolute', top: 0, bottom: 0,
    width: 20, marginLeft: -10,
    alignItems: 'center', justifyContent: 'center',
  },
  // Handle derecho — se alinea al otro lado
  trimHandleRight: { marginLeft: -10 },
  // El handle visual (barra vertical verde)
  trimHandle: {
    width: 4, height: 36,
    backgroundColor: COLORS.green,
    borderRadius: 3,
  },
  // Etiquetas de tiempo bajo la barra
  trimTimeRow: {
    flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center',
  },
  trimTimeLabel: { fontFamily: FONTS.bodyMedium, fontSize: 12, color: COLORS.green },
  trimTimeMid:   { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted2 },

  // Nota de targeting automático (grupo → estado)
  targetingNote: {
    backgroundColor: 'rgba(0,230,118,0.07)', borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.25)',
    padding: 10, marginBottom: 12,
  },
  targetingNoteText: { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2 },

  // Aviso de promo ya activa en el modal
  activePromoNote: {
    backgroundColor: 'rgba(239,68,68,0.08)', borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: 'rgba(239,68,68,0.3)',
    padding: 10, marginBottom: 12,
  },
  activePromoNoteText: { fontFamily: FONTS.body, fontSize: 12, color: '#EF4444' },
});
