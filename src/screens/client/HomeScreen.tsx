import DaricefyWordmark from '../../components/DaricefyWordmark';
import { LinearGradient } from 'expo-linear-gradient';
import * as Location from 'expo-location';
import * as WebBrowser from 'expo-web-browser';
import VideoPlayer from '../../components/ui/VideoPlayer';
import { Bell, ChevronLeft, ChevronRight, MapPin, Navigation, PartyPopper, Search, Star, TrendingUp, Volume2, VolumeX, X, Zap } from 'lucide-react-native';
import { useIsFocused } from '@react-navigation/native';
import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  AccessibilityInfo,
  Easing,
  ActivityIndicator,
  Alert,
  Animated,
  AppState,
  Dimensions,
  FlatList,
  Image,
  Modal,
  PanResponder,
  Pressable,
  RefreshControl,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  View,
} from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { supabase } from '../../config/supabase';
// «Continuar mi fiesta» (Fase 3): busca el borrador guardado del cliente.
import { buscarFiestaEnCurso, descartarFiestaEnCurso, type FiestaEnCurso } from '../../utils/partyDraft';
import { COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import { ARMA_MI_FIESTA_VISIBLE } from '../../config/features';
import Particles from '../../components/ui/Particles';
import LevelBadge from '../../components/ui/LevelBadge';
import VerifiedBadge from '../../components/ui/VerifiedBadge';
import AccountSwitcher from '../../components/ui/AccountSwitcher';
import { useTranslation } from 'react-i18next';
import FieldTeam from '../../components/FieldTeam';
import { useAuth } from '../../context/AuthContext';
import { getSafeCity, normalizeCity } from '../../utils/cityUtils';
import { stateToCountry } from '../../utils/locationUtils';
import { useBackgroundLocation } from '../../hooks/useBackgroundLocation';
import LocationBanner from '../../components/ui/LocationBanner';
import { reviveClientProposals } from '../../context/ClientProposalContext';
import { PROVIDER_CATEGORIES, CATEGORY_DETAIL_FIELDS, genreMatches, isMusicianGenre } from '../../constants/providerCategories';

interface Promotion {
  id: string;
  title: string;
  subtitle: string | null;
  tag: string;
  button_text: string;
  link_type: 'none' | 'group' | 'talent';
  link_id: string | null;
  media_url: string | null;
  media_type: 'none' | 'image' | 'video';
  media_offset: number | null;
  duration_seconds: number | null;
  video_start_seconds: number | null;
}

const { width } = Dimensions.get('window');
// Petición real (2026-09-03): "está más reducido... que esté un poco más
// casi a la orilla" (bajado primero a 16) — "lo puedes hacer un poco más
// a la orilla también" (segunda vuelta, bajado a 14) — margen de pantalla
// del Explorador, antes SPACING.xl (24px cada lado). Local a esta
// pantalla, no se toca el token global SPACING.xl (eso afectaría TODAS
// las demás pantallas de la app).
const H_PAD = 14;
const CARD_W = width - H_PAD * 2;
const FEAT_W = Math.round(width * 0.46);   // tarjetas del carrusel (con peek del siguiente)
const FEAT_H = Math.round(FEAT_W * 0.92);




// NON_MUSICIAN_GENRES y PROVIDER_CATEGORIES ahora vienen de
// src/constants/providerCategories.ts (2026-09-03) — misma lista que usa
// "agregar otro proveedor", para que Explorador nunca vuelva a mostrar
// categorías distintas. CATEGORY_ICONS ya no hace falta: los chips ahora
// muestran el emoji + label de PROVIDER_CATEGORIES, no el `type` de la
// tabla `categories`.

// 🎁 Selector de regalo: País → todos sus estados. El filtro de grupos es por
// estado (los nombres no chocan entre MX y US), así que basta con el estado.
const GIFT_COUNTRIES = ['México', 'Estados Unidos', 'Canadá'] as const;
const GIFT_STATES: Record<string, string[]> = {
  'México': [
    'Aguascalientes', 'Baja California', 'Baja California Sur', 'Campeche',
    'Chiapas', 'Chihuahua', 'Ciudad de México', 'Coahuila', 'Colima', 'Durango',
    'Estado de México', 'Guanajuato', 'Guerrero', 'Hidalgo', 'Jalisco',
    'Michoacán', 'Morelos', 'Nayarit', 'Nuevo León', 'Oaxaca', 'Puebla',
    'Querétaro', 'Quintana Roo', 'San Luis Potosí', 'Sinaloa', 'Sonora',
    'Tabasco', 'Tamaulipas', 'Tlaxcala', 'Veracruz', 'Yucatán', 'Zacatecas',
  ],
  'Estados Unidos': [
    'Alabama', 'Alaska', 'Arizona', 'Arkansas', 'California', 'Colorado',
    'Connecticut', 'Delaware', 'Florida', 'Georgia', 'Hawaii', 'Idaho',
    'Illinois', 'Indiana', 'Iowa', 'Kansas', 'Kentucky', 'Louisiana', 'Maine',
    'Maryland', 'Massachusetts', 'Michigan', 'Minnesota', 'Mississippi',
    'Missouri', 'Montana', 'Nebraska', 'Nevada', 'New Hampshire', 'New Jersey',
    'New Mexico', 'New York', 'North Carolina', 'North Dakota', 'Ohio',
    'Oklahoma', 'Oregon', 'Pennsylvania', 'Rhode Island', 'South Carolina',
    'South Dakota', 'Tennessee', 'Texas', 'Utah', 'Vermont', 'Virginia',
    'Washington', 'West Virginia', 'Wisconsin', 'Wyoming',
  ],
  'Canadá': [
    'Alberta', 'British Columbia', 'Manitoba', 'New Brunswick',
    'Newfoundland and Labrador', 'Northwest Territories', 'Nova Scotia',
    'Nunavut', 'Ontario', 'Prince Edward Island', 'Quebec',
    'Saskatchewan', 'Yukon',
  ],
};

// Acabados exclusivos de Explorar. Las capas decorativas no reciben toques.
const MotionOff = React.createContext(true);
const AnimatedPressable = Animated.createAnimatedComponent(Pressable);
type SurfaceProps = Omit<React.ComponentProps<typeof Pressable>, 'style'> & {
  style?: import('react-native').StyleProp<import('react-native').ViewStyle>;
  compression?: number;
};

function Surface({ style, compression = 0.979, ...props }: SurfaceProps) {
  const reduced = React.useContext(MotionOff);
  const [scale] = useState(() => new Animated.Value(1));
  const move = (down: boolean) => {
    if (reduced) { scale.setValue(1); return; }
    Animated.timing(scale, {
      toValue: down ? compression : 1, duration: down ? 88 : 165,
      easing: Easing.out(Easing.cubic), useNativeDriver: true, isInteraction: false,
    }).start();
  };
  return (
    <AnimatedPressable {...props} onPressIn={() => move(true)} onPressOut={() => move(false)}
      style={[style, { transform: [{ scale }] }]} />
  );
}

function CoverEntrance({ id, children }: { id: string; children: React.ReactNode }) {
  const reduced = React.useContext(MotionOff);
  const [reveal] = useState(() => new Animated.Value(1));
  useEffect(() => {
    if (reduced) { reveal.setValue(1); return; }
    reveal.setValue(0);
    const motion = Animated.timing(reveal, {
      toValue: 1, duration: 210, easing: Easing.out(Easing.cubic),
      useNativeDriver: true, isInteraction: false,
    });
    motion.start();
    return () => motion.stop();
  }, [id, reduced, reveal]);
  return <Animated.View pointerEvents="none" style={{
    opacity: reveal.interpolate({ inputRange: [0, 1], outputRange: [0.83, 1] }),
    transform: [{ scale: reveal.interpolate({ inputRange: [0, 1], outputRange: [0.968, 1] }) }],
  }}>{children}</Animated.View>;
}

export default function HomeScreen({ navigation, route }: any) {
  const { t, i18n } = useTranslation();
  // `user` se usa para la tarjeta «Continuar mi fiesta»: la consulta depende de
  // que la sesión ya esté restaurada, así que su id entra en las dependencias
  // del efecto en vez de leerse una sola vez al montar.
  const { detectedCity, safeState, safeCountry, detectedState: gpsState, user } = useAuth();
  useBackgroundLocation(); // GPS en vivo — actualiza client_locations en background
  const hour = new Date().getHours();
  const greeting = hour < 12
    ? t('home.greeting_morning')
    : hour < 19
    ? t('home.greeting_afternoon')
    : t('home.greeting_evening');
  const [groups, setGroups] = useState<any[]>([]);
  const [filtered, setFiltered] = useState<any[]>([]);
  // 2026-09-03 — antes se leían de la tabla `categories` en vivo (raíces
  // desordenadas/duplicadas, "Comida" ni existía como fila) — ahora usa
  // PROVIDER_CATEGORIES, la MISMA lista que "agregar otro proveedor"
  // (src/constants/providerCategories.ts), para que nunca se desincronicen.
  // selectedCategoryId guarda el `key` de PROVIDER_CATEGORIES, no un uuid.
  const [selectedCategoryId, setSelectedCategoryId] = useState<string | null>(null);
  // 2026-09-16 — petición real: "cuando le aprieto a grupos musicales no
  // salen todas los géneros como sale en la web". El chip de categoría ya
  // filtraba por TODOS los géneros de golpe (grupo=58 géneros mezclados);
  // esta es la lista de géneros DENTRO de la categoría activa (Banda,
  // Mariachi, Sierreño...), igual que el <select> agrupado de la web.
  // null = "todos los de la categoría" (comportamiento de siempre).
  const [selectedGenre, setSelectedGenre] = useState<string | null>(null);
  // 2026-09-05 — sub-filtros dentro de una categoría (ej. Renta: qué
  // renta) usando category_details. Keyed por field.key, valores = chips
  // prendidos de ese campo. Se limpia cada vez que cambia la categoría.
  const [categoryFilterSelections, setCategoryFilterSelections] = useState<Record<string, string[]>>({});
  // 2026-09-05 — valores que los proveedores de esta categoría ya usaron
  // en su propio perfil (sql/624 get_category_field_values) — se ofrecen
  // como filtro extra en cuanto existan, sin que nadie los dé de alta a mano.
  const [communityFilterValues, setCommunityFilterValues] = useState<Record<string, string[]>>({});
  // sql/585 (Fase 1) — contexto de "agregar otro proveedor a mi evento":
  // llega vía route.params desde EventCategoryPickerScreen. presetGenres es
  // un filtro EXACTO (nombres reales de categories.name), independiente del
  // sistema de chips por categoría raíz — no lo reemplaza, solo tiene prioridad
  // cuando está presente.
  const [eventCtx, setEventCtx] = useState<{ eventId: string; eventDate: string | null; eventAddress: string | null } | null>(null);
  const [presetGenres, setPresetGenres] = useState<string[] | null>(null);
  const [presetCategoryLabel, setPresetCategoryLabel] = useState<string | null>(null);
  const [search, setSearch] = useState('');
  // sql/605 — petición real (2026-09-03): cuando una categoría (Payasos,
  // Comida, etc.) no tiene proveedores todavía, botón "avísame" que crea
  // un lead para el admin (con el teléfono del cliente) en vez de dejar
  // al cliente en una pantalla vacía sin nada que hacer.
  const [interestSentFor, setInterestSentFor] = useState<string | null>(null);
  const [sendingInterest, setSendingInterest] = useState(false);
  const [profile, setProfile] = useState<any>(null);
  const [locationMode, setLocationMode] = useState<'home' | 'here'>('home');
  // [Corregido 2026-09-13] El banner de "pareces estar en otro estado" se
  // quedaba pegado en pantalla para siempre — su condición de visibilidad
  // nunca revisaba si el usuario ya había elegido "Aquí"/"mi casa", solo
  // comparaba profile.state vs GPS (que no cambian al presionar el botón).
  // Los botones sí funcionaban (recargaban con el filtro correcto), pero
  // parecía que "no hacían nada" porque el aviso nunca desaparecía.
  const [locationBannerDismissed, setLocationBannerDismissed] = useState(false);
  // 🎁 Modo regalo: explorar grupos de otra ciudad para regalar (o contratar a distancia).
  // Todo va detrás de giftMode → cuando está apagado, el Home queda idéntico.
  const [giftMode,    setGiftMode]    = useState(false);
  const [giftState,   setGiftState]   = useState<string | null>(null);
  const [giftCity,    setGiftCity]    = useState<string | null>(null);
  // País del estado explorado. Lo fija pickGiftState desde citySelCountry, que
  // el usuario ya eligió en la pestaña del selector ANTES de tocar el estado,
  // así que no hace falta consultar nada para resolverlo.
  const [giftCountry, setGiftCountry] = useState<string | null>(null);
  const [citySelOpen,    setCitySelOpen]    = useState(false);
  const [citySelCountry, setCitySelCountry] = useState<string>('México');
  const [groupHasActiveAds, setGroupHasActiveAds] = useState(false);
  const [nearbyCity, setNearbyCity] = useState<string | null>(null);
  // Estado (región) detectado junto con la ciudad — se usa como red de
  // seguridad cuando en la ciudad exacta del cliente no hay NINGÚN grupo
  // (ver el filtro de "cerca de mí" más abajo).
  const [nearbyState,   setNearbyState]   = useState<string | null>(null);
  const [nearbyWidened, setNearbyWidened] = useState(false);
  const [locationLoading, setLocationLoading] = useState(false);
  const [unreadCount, setUnreadCount] = useState(0);
  const [liveEvent, setLiveEvent] = useState<any>(null);
  const [pendingPayment, setPendingPayment] = useState<any>(null);
  const [paymentFailed, setPaymentFailed] = useState<any>(null);
  const [pendingQuotes, setPendingQuotes] = useState<any[]>([]);
  const [myOpenRequests, setMyOpenRequests] = useState<any[]>([]);
  const [promotions, setPromotions] = useState<Promotion[]>([]);
  const [bannerAds, setBannerAds] = useState<any[]>([]);
  const [currentAdIndex, setCurrentAdIndex] = useState(0);
  const [bannerImgError, setBannerImgError] = useState(false);
  const [adMuted, setAdMuted] = useState(false);
  const isFocused = useIsFocused();
  const [sponsoredGroupIds, setSponsoredGroupIds] = useState<Set<string>>(new Set());
  const [cityDemand, setCityDemand] = useState<any>(null);
  const [topRecs,          setTopRecs]          = useState<any[]>([]);
  const [refreshing, setRefreshing] = useState(false);
  const [demandVisible, setDemandVisible] = useState(true);

  // ── «Continuar mi fiesta» (Fase 3, sql/748) ───────────────────────────────
  // `null` = no hay nada que continuar, y entonces la tarjeta NO se pinta. Se
  // relee al volver el foco porque el cliente puede acabar de guardar algo en
  // el propio flujo de armar la fiesta.
  const [fiestaEnCurso, setFiestaEnCurso] = useState<FiestaEnCurso | null>(null);
  const [descartandoFiesta, setDescartandoFiesta] = useState(false);
  // Contador que fuerza una relectura: lo incrementa el regreso del segundo
  // plano. Es un número y no un booleano para que dos regresos seguidos
  // disparen dos relecturas.
  const [relecturaFiesta, setRelecturaFiesta] = useState(0);

  const demandShown     = useRef(false);
  const [reduceMotion, setReduceMotion] = useState(true);
  const focusLight = useRef(new Animated.Value(0)).current;
  const paintFocus = (active: boolean) => {
    if (reduceMotion) { focusLight.setValue(active ? 1 : 0); return; }
    Animated.timing(focusLight, { toValue: active ? 1 : 0, duration: 165,
      useNativeDriver: true, isInteraction: false }).start();
  };
  useEffect(() => {
    let mounted = true;
    AccessibilityInfo.isReduceMotionEnabled().then(value => { if (mounted) setReduceMotion(value); }).catch(() => {});
    const listener = AccessibilityInfo.addEventListener('reduceMotionChanged', setReduceMotion);
    return () => { mounted = false; listener.remove(); };
  }, []);
  const headerOpacity   = useRef(new Animated.Value(0)).current;
  const adFade          = useRef(new Animated.Value(1)).current;
  const demandFade      = useRef(new Animated.Value(1)).current;

  useEffect(() => {
    fetchData();
    fetchPromotions();
    Animated.timing(headerOpacity, { toValue: 1, duration: 500, useNativeDriver: true }).start();
  }, []);

  // ── Hay una fiesta guardada que continuar? ────────────────────────────────
  // Lectura directa de `party_proposals`, acotada por las políticas RLS del
  // dueño del evento (sql/736). No crea nada y no toca ningún otro flujo.
  //
  // ── POR QUE NO BASTABA UNA SOLA LECTURA AL MONTAR ────────────────────────
  // La primera versión consultaba una vez, con `[isFocused]` como única
  // dependencia, y si esa consulta no devolvía nada la tarjeta se quedaba
  // oculta PARA SIEMPRE: mientras el cliente siguiera en el Home, `isFocused`
  // nunca vuelve a cambiar, así que no había segundo intento. Eso explicaba el
  // síntoma exacto: al volver del flujo de la fiesta (cambio de foco) la
  // tarjeta aparecía, y al abrir la app en frío no.
  //
  // Ahora se relee en los cuatro momentos en que la respuesta puede cambiar:
  //   · al montar y al recuperar el foco      -> `isFocused`
  //   · cuando la sesión queda restaurada     -> `user?.id`
  //   · al volver la app del segundo plano    -> `relecturaFiesta`
  //   · y si la consulta falla, se REINTENTA (3 intentos) en vez de concluir
  //     que no hay fiesta. Un fallo de red no es un "no tienes nada".
  useEffect(() => {
    // Sin sesión no se consulta: RLS devolvería vacío y eso se leería como
    // "no hay fiesta guardada", que es una conclusión falsa.
    if (!isFocused || !user?.id) return;

    let vivo = true;
    let espera: ReturnType<typeof setTimeout> | null = null;

    (async () => {
      for (let intento = 1; intento <= 3 && vivo; intento += 1) {
        const r = await buscarFiestaEnCurso();
        if (!vivo) return;

        if (r.ok) {
          setFiestaEnCurso(r.valor);
          return;
        }

        // Diagnóstico: con esto se ve en el log de Metro POR QUÉ falló, en vez
        // de quedarnos con una tarjeta ausente y ninguna pista.
        console.warn(
          `[ContinuarFiesta] intento ${intento}/3 falló:`,
          JSON.stringify(r.fallo),
        );

        if (intento < 3) {
          await new Promise<void>(seguir => { espera = setTimeout(seguir, 700 * intento); });
        }
      }
      // Tres fallos seguidos: no se promete continuar algo que no se pudo
      // leer. La tarjeta no se pinta, pero tampoco se borra nada.
      if (vivo) setFiestaEnCurso(null);
    })();

    return () => {
      vivo = false;
      if (espera) clearTimeout(espera);
    };
  }, [isFocused, user?.id, relecturaFiesta]);

  // Volver del segundo plano cuenta como volver a entrar: iOS puede conservar
  // la app suspendida, y entonces no hay montaje ni cambio de foco que dispare
  // la relectura.
  useEffect(() => {
    const sub = AppState.addEventListener('change', estado => {
      if (estado === 'active') setRelecturaFiesta(n => n + 1);
    });
    return () => sub.remove();
  }, []);

  // sql/585 (Fase 1) — llega desde EventCategoryPickerScreen (o directo desde
  // BookingScreen "agregar otro proveedor"). Puramente aditivo: si no hay
  // params, eventCtx/presetGenres quedan null y el Home se comporta idéntico
  // a como se comportaba antes de esta fase.
  useEffect(() => {
    const p = route?.params;
    if (p?.eventId) {
      setEventCtx({ eventId: p.eventId, eventDate: p.eventDate ?? null, eventAddress: p.eventAddress ?? null });
    }
    if (p?.categoryGenres) {
      setPresetGenres(p.categoryGenres);
      setPresetCategoryLabel(p.categoryLabel ?? null);
      setSelectedCategoryId(null);
    }
    // Hallazgo real de auditoría (2026-09-04): React Navigation FUSIONA
    // params nuevos con los existentes en vez de reemplazarlos — sin este
    // setParams, eventId/categoryGenres quedarían pegados en route.params
    // para siempre después del primer uso, y el banner "Agregando a tu
    // evento" reaparecería en cualquier visita normal futura a Explorar
    // (incluso sin venir de "agregar otro proveedor"). Se limpian los
    // params ya consumidos, dejando el estado local (eventCtx/presetGenres)
    // como única fuente de verdad durante esta sesión de pantalla.
    if (p?.eventId || p?.categoryGenres) {
      navigation.setParams({ eventId: undefined, eventDate: undefined, eventAddress: undefined, categoryGenres: undefined, categoryLabel: undefined });
    }
  }, [route?.params?.eventId, route?.params?.categoryGenres, route?.params?.categoryLabel]);

  const clearPresetCategory = () => { setPresetGenres(null); setPresetCategoryLabel(null); };
  // Mismo hallazgo: sin esto, el banner de evento nunca se podía cerrar —
  // quedaba visible el resto de la sesión de la app una vez usado.
  const clearEventCtx = () => { setEventCtx(null); clearPresetCategory(); };

  // sql/605 — categoría activa (chip normal o preset de "agregar otro
  // proveedor"), null si se está viendo "Todos" o buscando por texto.
  // Se usa para decidir cuándo mostrar el botón "avísame" en resultados
  // vacíos, y qué mandar a la fila de interés.
  const activeCategoryContext = (): { label: string; genres: string[] } | null => {
    if (presetGenres && presetCategoryLabel) return { label: presetCategoryLabel, genres: presetGenres };
    if (selectedCategoryId) {
      const cat = PROVIDER_CATEGORIES.find(c => c.key === selectedCategoryId);
      if (cat) {
        if (selectedGenre) return { label: selectedGenre, genres: [selectedGenre] };
        return { label: t(cat.labelKey), genres: cat.genres };
      }
    }
    return null;
  };

  const handleRequestCategoryInterest = async () => {
    const ctx = activeCategoryContext();
    if (!ctx || sendingInterest) return;
    setSendingInterest(true);
    try {
      const activeState = giftMode && giftState ? giftState : (locationMode === 'here' && gpsState ? gpsState : safeState);
      const { data, error } = await supabase.rpc('request_category_interest', {
        p_category_label: ctx.label,
        p_genres: ctx.genres,
        p_city: nearbyCity ?? null,
        p_state: activeState ?? null,
      });
      if (!error && (data as any)?.ok) {
        setInterestSentFor(ctx.label);
      } else {
        Alert.alert(t('common.error'), t('home.interestErrorBody'));
      }
    } catch {
      Alert.alert(t('common.error'), t('home.interestErrorBody'));
    } finally {
      setSendingInterest(false);
    }
  };

  useEffect(() => {
    const unsubscribe = navigation.addListener('focus', () => {
      fetchUnreadCount();
      fetchData();
    });
    return unsubscribe;
  }, [navigation]);

  // Re-cargar grupos cuando el usuario cambia entre "Aquí" y "Mi casa"
  const locationModeInitialized = useRef(false);
  useEffect(() => {
    if (!locationModeInitialized.current) { locationModeInitialized.current = true; return; }
    fetchData();
  }, [locationMode]);

  // 🎁 Re-cargar grupos al cambiar la ciudad del modo regalo
  const giftInitialized = useRef(false);
  useEffect(() => {
    if (!giftInitialized.current) { giftInitialized.current = true; return; }
    fetchData();
  }, [giftMode, giftState, giftCountry]);

  const openGiftCitySelector = () => setCitySelOpen(true);

  const pickGiftState = (stateName: string) => {
    setGiftState(stateName);
    setGiftCity(stateName);
    setGiftCountry(citySelCountry);
    setGiftMode(true);
    setCitySelOpen(false);
  };
  const exitGiftMode = () => {
    setGiftMode(false);
    setGiftState(null);
    setGiftCity(null);
    setGiftCountry(null);
  };

  // Registrar impresión cada vez que cambia el anuncio visible (fire-and-forget)
  useEffect(() => {
    if (bannerAds.length === 0) return;
    const ad = bannerAds[currentAdIndex];
    if (ad?.id) supabase.rpc('track_ad_impression', { p_ad_id: ad.id }).then(() => {});
  }, [currentAdIndex, bannerAds.length]);

  // Carousel automático para imágenes — 5 s por defecto (o duration_seconds).
  // Videos: no hay timer aquí; el carousel avanza vía onEnd del VideoPlayer
  // cuando el video termina de reproducirse completamente.
  useEffect(() => {
    const list: any[] = bannerAds.length > 0 ? bannerAds : promotions;
    const total = list.length;
    if (total <= 1) return;
    const current = list[currentAdIndex % total];
    if (current?.media_type === 'video') return;
    const secs = current?.duration_seconds ?? 5;
    const timer = setTimeout(() => {
      Animated.timing(adFade, { toValue: 0, duration: 280, useNativeDriver: true }).start(() => {
        setCurrentAdIndex(prev => (prev + 1) % total);
        setBannerImgError(false);
        Animated.timing(adFade, { toValue: 1, duration: 280, useNativeDriver: true }).start();
      });
    }, secs * 1000);
    return () => clearTimeout(timer);
  }, [bannerAds.length, promotions.length, currentAdIndex]);



  // Realtime: cuando el evento pasa a completed, quitar el banner del home
  useEffect(() => {
    const sub = supabase
      .channel('home-live-event')
      .on('postgres_changes', {
        event: 'UPDATE',
        schema: 'public',
        table: 'reservations',
      }, (payload: any) => {
        const upd = payload.new;
        if (upd.status === 'completed' || upd.status === 'cancelled') {
          setLiveEvent((prev: any) => prev?.id === upd.id ? null : prev);
          // Si el cobro final falló, mostrar banner urgente sin refetch completo
          if (upd.status === 'completed' && upd.payment_status === 'remaining_pending') {
            fetchData();
          }
        } else if (upd.status === 'in_progress') {
          if (!liveEvent) fetchData();
        }
      })
      .subscribe();
    return () => { supabase.removeChannel(sub); };
  }, [liveEvent]);

  // 2026-09-05 — al cambiar de categoría, los sub-filtros de la categoría
  // anterior (ej. "Brincolines" de Renta) no deben quedarse pegados al
  // entrar a Comida.
  useEffect(() => {
    setCategoryFilterSelections({});
    setSelectedGenre(null);
  }, [selectedCategoryId]);

  // 2026-09-05 — trae, por cada campo chips/multiChips de la categoría
  // elegida, los valores que otros proveedores ya usaron (sql/624).
  useEffect(() => {
    const fields = (selectedCategoryId ? CATEGORY_DETAIL_FIELDS[selectedCategoryId] : null) ?? [];
    const chipFields = fields.filter(f => f.type === 'chips' || f.type === 'multiChips');
    if (chipFields.length === 0) { setCommunityFilterValues({}); return; }
    let cancelled = false;
    (async () => {
      const entries = await Promise.all(chipFields.map(async field => {
        const { data } = await supabase.rpc('get_category_field_values', { p_category_key: selectedCategoryId, p_field_key: field.key });
        return [field.key, (data ?? []).map((r: any) => r.value)] as [string, string[]];
      }));
      if (!cancelled) setCommunityFilterValues(Object.fromEntries(entries));
    })();
    return () => { cancelled = true; };
  }, [selectedCategoryId]);

  useEffect(() => {
    let result = groups;
    if (presetGenres) {
      // Filtro de categoría real (sql/585, "agregar otro proveedor") — nombre
      // exacto de groups.genre, tiene prioridad sobre el chip raíz. Un grupo
      // puede tocar más de un estilo ("Norteño/Sierreño") — genreMatches
      // revisa cada uno por separado (petición real 2026-09-20).
      result = result.filter(g => presetGenres.some(pg => genreMatches(g.genre, pg)));
    } else if (selectedCategoryId) {
      // 2026-09-03 — mismas categorías que "agregar otro proveedor"
      // (PROVIDER_CATEGORIES), ya no se leen de la tabla `categories`.
      const cat = PROVIDER_CATEGORIES.find(c => c.key === selectedCategoryId);
      if (cat) {
        // 2026-09-16 — dentro del chip de categoría, un género específico
        // (Sierreño, Banda...) filtra exacto; sin elegir uno, se comporta
        // como siempre (todos los géneros de la categoría).
        if (selectedGenre) result = result.filter(g => genreMatches(g.genre, selectedGenre));
        else result = result.filter(g => cat.genres.some(cg => genreMatches(g.genre, cg)));
      }
    }
    // 2026-09-05 — sub-filtros por category_details ("qué tiene" el
    // proveedor: items_needed de Renta, tipo de show de Payasos, etc.).
    // Mismo campo = OR (Brincolines + Toro mecánico = cualquiera de los
    // dos); campos distintos = AND (debe cumplir ambos).
    const activeFilterEntries = Object.entries(categoryFilterSelections).filter(([, vals]) => vals.length > 0);
    if (activeFilterEntries.length > 0) {
      result = result.filter(g => activeFilterEntries.every(([fieldKey, vals]) => {
        const gv = g.category_details?.[fieldKey];
        if (Array.isArray(gv)) return vals.some(v => gv.includes(v));
        return vals.includes(gv);
      }));
    }
    if (search) result = result.filter(g =>
      g.name?.toLowerCase().includes(search.toLowerCase()) ||
      g.city?.toLowerCase().includes(search.toLowerCase())
    );
    // ── "Cerca de mi ubicación" ────────────────────────────────────────────
    // Bugs reales encontrados al auditar esto (2026-09-23):
    //  1. Comparaba con .includes() — "León" hacía match con "Nuevo León", y
    //     al revés un cliente en "Guadalajara" NO hacía match con los 14
    //     grupos de "Zapopan" (pegado, mismo metro) → pantalla vacía.
    //  2. Ningún grupo tiene latitud/longitud en la BD (0 de 17), así que
    //     ordenar por distancia real todavía no es posible — el match por
    //     ciudad es lo único con datos reales hoy.
    // Arreglo: comparación por nombre NORMALIZADO (sin acentos/mayúsculas,
    // igualdad exacta, no substring) y, si en su ciudad no hay nada, se
    // amplía a todo su estado en vez de dejarlo sin resultados.
    // OJO: normalizeCity(null) devuelve 'guadalajara' por diseño, así que
    // aquí se usa `norm` (cadena vacía si no hay dato) para que un grupo sin
    // ciudad no se cuele como si fuera de Guadalajara.
    let widened = false;
    if (nearbyCity) {
      const norm = (v: string | null | undefined) => (v ? normalizeCity(v) : '');
      const targetCity = norm(nearbyCity);
      const inCity = result.filter(g => {
        if (targetCity && norm(g.city) === targetCity) return true;
        return Array.isArray(g.service_cities)
          && g.service_cities.some((sc: string) => norm(sc) === targetCity);
      });

      const targetState = norm(nearbyState);
      if (inCity.length === 0 && targetState) {
        result = result.filter(g => norm(g.state) === targetState);
        widened = result.length > 0;
      } else {
        result = inCity;
      }
    }
    setNearbyWidened(widened);
    setFiltered(result);
  }, [groups, selectedCategoryId, selectedGenre, presetGenres, search, nearbyCity, nearbyState, categoryFilterSelections]);

  const onRefresh = async () => {
    setRefreshing(true);
    await Promise.all([fetchData(), fetchPromotions()]);
    setRefreshing(false);
  };

  // Quitar la fiesta a medias (sql/800). Antes no había forma: la tarjeta
  // «Continuar mi fiesta» se quedaba ofreciéndose para siempre y estorbaba
  // para empezar una nueva (reportado 2026-12-26).
  const descartarFiesta = () => {
    if (!fiestaEnCurso || descartandoFiesta) return;
    const queFiesta = fiestaEnCurso.nombre?.trim() || 'esta fiesta';
    Alert.alert(
      'Quitar esta fiesta',
      `Dejarás de ver "${queFiesta}" aquí y no podrás retomarla. Siempre puedes empezar otra con Arma mi fiesta.`,
      [
        { text: 'Mejor no', style: 'cancel' },
        {
          text: 'Quitar',
          style: 'destructive',
          onPress: async () => {
            setDescartandoFiesta(true);
            const r = await descartarFiestaEnCurso(fiestaEnCurso.eventId);
            setDescartandoFiesta(false);
            if (!r.ok) {
              Alert.alert('No se pudo quitar', 'Revisa tu conexión y vuelve a intentar.');
              return;
            }
            if (!r.valor.descartada) {
              // El servidor se negó a propósito: hay proveedores esperando.
              Alert.alert(
                'Primero cancela las cotizaciones',
                r.valor.cotizacionesVivas === 1
                  ? 'Hay 1 proveedor que todavía puede responderte. Entra a la fiesta y cancélala para poder quitarla.'
                  : `Hay ${r.valor.cotizacionesVivas} proveedores que todavía pueden responderte. Entra a la fiesta y cancélalas para poder quitarla.`,
              );
              return;
            }
            setFiestaEnCurso(null);
          },
        },
      ],
    );
  };

  // Explorador: el orden importa más que las consultas. Esto pedía 13 cosas
  // UNA TRAS OTRA, y cada una es un viaje al servidor; medido el 2026-12-26, la
  // base contesta en ~1 ms, así que la espera era pura ida y vuelta (en datos
  // móviles, segundos). Ahora va por tandas: lo que no depende de nada arranca
  // de inmediato y lo demás viaja junto. Las consultas no cambian ni una letra,
  // solo CUÁNDO se lanzan.
  const fetchData = async () => {
    let userCity: string | null = null;
    // Estado del usuario: viene del contexto (persiste entre sesiones)
    const detectedState = safeState;
    // Si el usuario eligió ver grupos "aquí" (viajando), usa el GPS; si no, su estado de perfil.
    const activeGroupState = giftMode && giftState
      ? giftState
      : (locationMode === 'here' && gpsState ? gpsState : safeState);
    // 🎁 En modo regalo filtramos SOLO por estado (omitimos país) → sirve MX y US.
    const activeGroupCountry = giftMode ? null : safeCountry;

    // Tanda 0 — la lista de proveedores y los recomendados son lo PRINCIPAL de
    // esta pantalla y no dependen ni de la sesión ni del perfil: ambos van con
    // p_city en null y solo miran estado/país, que vienen del contexto. Se
    // lanzan antes que nada para que viajen mientras se resuelve la sesión.
    const groupParams: Record<string, any> = { p_city: null, p_limit: 80 };
    if (activeGroupState)   groupParams.p_state   = activeGroupState;
    if (activeGroupCountry) groupParams.p_country = activeGroupCountry.toLowerCase();
    const gruposEnVuelo = supabase.rpc('get_groups_ranked_by_city', groupParams);

    const recParams: Record<string, any> = { p_city: null, p_limit: 20 };
    if (activeGroupState)   recParams.p_state   = activeGroupState;
    if (activeGroupCountry) recParams.p_country = activeGroupCountry.toLowerCase();
    const recomendadosEnVuelo = supabase.rpc('get_active_recommendations', recParams);

    const { data: sessionData } = await supabase.auth.getSession();
    if (sessionData.session) {
      const uid = sessionData.session.user.id;
      // Tanda 1 — todo lo del usuario depende solo de su id, nada depende de
      // lo anterior. Seis viajes que antes iban en fila, ahora en paralelo.
      const [profR, liveR, pendPayR, failedPayR, quotesR, myReqR] = await Promise.all([
        // `my_profile()` y no select('*'): el correo de los demas se
        // oculta a nivel de permisos (sql/820-821) y un select('*')
        // fallaria entero. Esta funcion devuelve el MISMO objeto, pero
        // solo el del dueno de la sesion.
        supabase.rpc('my_profile'),
        supabase
          .from('reservations')
          .select('*, group:groups(id, name, genre, city, profile_image, owner_id), quote:quotes(duration_hours, overtime_1h_price, overtime_2h_price, overtime_3h_price)')
          .eq('client_id', uid)
          .eq('status', 'in_progress')
          .limit(1)
          .maybeSingle(),
        // Reserva aceptada/pendiente sin pago (incluye 'accepted' que es el estado post-cotización)
        supabase
          .from('reservations')
          .select('*, group:groups(id, name, profile_image)')
          .eq('client_id', uid)
          .in('status', ['accepted', 'confirmed', 'pending_payment'])
          .not('payment_status', 'in', '("paid","deposit_paid","fully_paid")')
          .order('event_date', { ascending: true })
          .limit(1)
          .maybeSingle(),
        // Evento completado pero el cobro del 50% final falló (tarjeta declinada / sin método)
        supabase
          .from('reservations')
          .select('*, group:groups(name)')
          .eq('client_id', uid)
          .eq('status', 'completed')
          .eq('payment_status', 'remaining_pending')
          .order('event_date', { ascending: false })
          .limit(1)
          .maybeSingle(),
        // Todas las cotizaciones pendientes o con respuesta del grupo
        supabase
          .from('quotes')
          .select('*, group:groups(name)')
          .eq('client_id', uid)
          .in('status', ['pending', 'quoted'])
          .order('updated_at', { ascending: false }),
        // Solicitudes express/programadas enviadas y aún abiertas
        supabase
          .from('event_requests')
          .select('id, request_type, event_type, genre, created_at, expires_at')
          .eq('client_id', uid)
          .eq('status', 'open')
          .gt('expires_at', new Date().toISOString())
          .order('created_at', { ascending: false }),
      ]);

      const prof = profR.data;
      setProfile(prof);
      userCity = getSafeCity((prof as any)?.city, detectedCity);
      fetchUnreadCount();
      setLiveEvent(liveR.data);
      setPendingPayment(pendPayR.data);
      setPaymentFailed(failedPayR.data);
      setPendingQuotes(quotesR.data ?? []);
      setMyOpenRequests(myReqR.data ?? []);

      // Tanda 2 — las dos que SÍ necesitaban saber la ciudad del perfil o el
      // rol. También juntas: ninguna depende de la otra.
      const [demandR, hasAdsR] = await Promise.all([
        userCity
          ? supabase.rpc('get_city_demand_score', { p_city: userCity })
          : Promise.resolve({ data: null }),
        // Si es grupo, verificar si tiene anuncios activos (RPC ligera — solo boolean)
        (prof as any)?.role === 'group'
          ? supabase.rpc('has_active_ads')
          : Promise.resolve({ data: null }),
      ]);
      if ((demandR.data as any)?.ok) setCityDemand(demandR.data);
      if ((prof as any)?.role === 'group') setGroupHasActiveAds(hasAdsR.data === true);
    }
    // Anuncios banner: se filtran por la ubicación que el usuario ESTÁ VIENDO.
    // En modo «Otra ciudad» van el estado y el país elegidos; fuera de él,
    // los del perfil, exactamente como antes.
    //   · giftCountry viene de citySelCountry y ya trae el formato que guarda
    //     advertisements.target_country ('México' / 'Estados Unidos' / 'Canadá').
    //   · p_city va en null al explorar: giftCity guarda el NOMBRE DEL ESTADO,
    //     no una ciudad, así que mandarlo como p_city sería incorrecto.
    // p_state solo se pasa si está disponible (requiere SQL 175 en DB)
    const adState   = giftMode && giftState ? giftState : detectedState;
    const adCountry = giftMode ? giftCountry : safeCountry;
    const bannerParams: Record<string, any> = { p_city: giftMode ? null : userCity };
    if (adState)   bannerParams.p_state   = adState;
    if (adCountry) bannerParams.p_country = adCountry.toLowerCase();

    // Grupos patrocinados
    const sponParams: Record<string, any> = { p_city: userCity };
    if (activeGroupState)   sponParams.p_state   = activeGroupState;
    if (activeGroupCountry) sponParams.p_country = activeGroupCountry.toLowerCase();

    // Tanda 3 — anuncios y patrocinados necesitan la ciudad del perfil, pero
    // no se necesitan entre sí: juntos.
    const [adsR, sponR] = await Promise.all([
      supabase.rpc('get_active_banner_ads', bannerParams),
      supabase.rpc('get_sponsored_group_ids', sponParams),
    ]);

    const adsData = adsR.data;
    if (adsData && (adsData as any[]).length > 0) {
      const paid = (adsData as any[]).filter((a: any) => !a.is_free);
      const free = (adsData as any[]).filter((a: any) => a.is_free);
      // Paid always first; all free ads follow (admin creates them deliberately)
      setBannerAds([...paid, ...free]);
      setCurrentAdIndex(0);
    } else {
      // Sin anuncios activos → limpiar cualquier anuncio previo (evita foto fantasma)
      setBannerAds([]);
    }

    const sponSet = new Set<string>((sponR.data ?? []).map((s: any) => s.group_id));
    setSponsoredGroupIds(sponSet);

    // Grupos rankeados por estado (arquitectura País → Estado).
    // p_city=null + p_state=safeState → todos los grupos del estado + nacionales.
    // Esta petición salió al principio de fetchData: aquí solo se recoge, así
    // que a estas alturas lo normal es que ya esté contestada.
    let rawGroups: any[] = [];
    const { data: stateData } = await gruposEnVuelo;
    if (stateData && (stateData as any[]).length > 0) {
      rawGroups = stateData as any[];
    } else if (giftMode) {
      // 🎁 En regalo respetamos el estado elegido aunque no tenga grupos (SIN fallback a todos)
      rawGroups = [];
    } else {
      // Fallback (flujo normal): sin estado — filtra solo por país
      const fallbackParams: Record<string, any> = { p_city: null, p_limit: 80 };
      if (activeGroupCountry) fallbackParams.p_country = activeGroupCountry.toLowerCase();
      const { data: allData } = await supabase.rpc('get_groups_ranked_by_city', fallbackParams);
      rawGroups = (allData as any[]) ?? [];
    }
    // El RPC filtra por estado y país en DB; grupos con state/country=null son nacionales y siempre se incluyen.
    // En regalo actualizamos siempre (aunque venga vacío) para limpiar la lista al cambiar de estado.
    if (rawGroups.length > 0 || giftMode) {
      // 2026-09-05 — category_details no lo regresa get_groups_ranked_by_city
      // (RPC de ranking, no se toca); se pide aparte y se mezcla, mismo
      // patrón que sponSet arriba. Necesario para los sub-filtros de
      // Explorador (Renta: qué renta, Payasos: tipo de show, etc.).
      const catDetailsMap = new Map<string, any>();
      if (rawGroups.length > 0) {
        const { data: catData } = await supabase
          .from('groups')
          .select('id, category_details')
          .in('id', rawGroups.map(g => g.id));
        (catData ?? []).forEach((row: any) => catDetailsMap.set(row.id, row.category_details));
      }
      const scored = rawGroups.map(g => ({
        ...g,
        is_sponsored: sponSet.has(g.id),
        category_details: catDetailsMap.get(g.id) ?? {},
      }));
      setGroups(scored);
      setFiltered(scored);
    }

    // Grupos que pagaron para aparecer como recomendados (hasta 20)
    // get_active_recommendations devuelve: id, name, city, genre, rating,
    // profile_image, is_verified (actualizado en 170_ad_monetization_ordering.sql)
    // Igual que los grupos: salió al principio, aquí solo se recoge.
    const { data: recTop } = await recomendadosEnVuelo;
    const paid = recTop
      ? recTop.map((r: any) => ({
          id:            r.id            ?? r.group_id,
          name:          r.name          ?? r.group_name,
          city:          r.city,
          genre:         r.genre,
          rating:        r.rating,
          profile_image: r.profile_image,
          is_verified:   r.is_verified,
          price_from:    r.price_from    ?? null,
          _is_recommended: true,
        }))
      : [];
    setTopRecs(paid);
  };

  const fetchUnreadCount = async () => {
    const { data: sessionData } = await supabase.auth.getSession();
    if (!sessionData.session) return;
    const { count } = await supabase
      .from('notifications')
      .select('*', { count: 'exact', head: true })
      .eq('user_id', sessionData.session.user.id)
      .eq('is_read', false);
    setUnreadCount(count ?? 0);
  };

  const handleNearby = async () => {
    if (nearbyCity) { setNearbyCity(null); setNearbyState(null); return; }
    setLocationLoading(true);
    try {
      const { status } = await Location.requestForegroundPermissionsAsync();
      if (status !== 'granted') { setLocationLoading(false); return; }
      const loc = await Location.getCurrentPositionAsync({ accuracy: Location.Accuracy.Balanced });
      const [place] = await Location.reverseGeocodeAsync({
        latitude: loc.coords.latitude,
        longitude: loc.coords.longitude,
      });
      setNearbyCity(place?.city ?? place?.subregion ?? null);
      // `region` es el estado (Jalisco, Washington…) — sin esto, un cliente
      // cuya ciudad exacta no tiene grupos se quedaba con la lista vacía.
      setNearbyState(place?.region ?? null);
    } catch { /* silent */ }
    setLocationLoading(false);
  };

  const fetchPromotions = async () => {
    const now = new Date().toISOString();
    const { data } = await supabase
      .from('promotions')
      .select('id, title, subtitle, tag, button_text, link_type, link_id, media_url, media_type, media_offset, duration_seconds, video_start_seconds')
      .eq('is_active', true)
      .or(`starts_at.is.null,starts_at.lte.${now}`)
      .or(`ends_at.is.null,ends_at.gte.${now}`)
      .order('order_index', { ascending: true });
    if (data) setPromotions(data as Promotion[]);
  };

  const handlePromoBannerPress = (promo: Promotion) => {
    if (promo.link_type === 'group' && promo.link_id) {
      const grp = groups.find(g => g.id === promo.link_id);
      if (grp) { navigation.navigate('GroupDetail', { group: grp }); return; }
    }
    if (promo.link_type === 'talent' && promo.link_id) {
      return;
    }
    // Sin link específico: llevar a paquetes de publicidad
    navigation.navigate('AdvertisingPackages');
  };

  const openAdDestination = (ad: any) => {
    if (ad.link_type === 'group' && ad.link_id) {
      const grp = groups.find((g: any) => g.id === ad.link_id);
      if (grp) { navigation.navigate('GroupDetail', { group: grp }); return; }
      supabase.from('groups').select('*').eq('id', ad.link_id).single()
        .then(({ data }) => { if (data) navigation.navigate('GroupDetail', { group: data }); });
      return;
    }
    if (ad.link_type === 'video' && ad.youtube_url) {
      WebBrowser.openBrowserAsync(ad.youtube_url, {
        dismissButtonStyle: 'close',
        presentationStyle: WebBrowser.WebBrowserPresentationStyle.PAGE_SHEET,
      });
      return;
    }
    // Enlace externo del botón (anuncios gratis del admin y futuros con link_url)
    if (ad.link_type === 'url' && ad.link_url) {
      WebBrowser.openBrowserAsync(ad.link_url, {
        dismissButtonStyle: 'close',
        presentationStyle: WebBrowser.WebBrowserPresentationStyle.PAGE_SHEET,
      });
      return;
    }
  };

  // Press del banner completo — registra clic y navega
  const handleAdPress = (ad: any) => {
    if (ad?.id) supabase.rpc('track_ad_click', { p_ad_id: ad.id }).then(() => {});
    openAdDestination(ad);
  };

  // Press del botón CTA — registra clic y navega
  const handleAdCtaPress = (ad: any) => {
    if (ad?.id) supabase.rpc('track_ad_click', { p_ad_id: ad.id }).then(() => {});
    openAdDestination(ad);
  };

  // ── Bid rank map: position of each group among active bids (1 = highest) ──
  const bidRankMap = useMemo(() => {
    const now = Date.now();
    const active = filtered
      .filter(g => (g.bid_amount ?? 0) > 0 && g.bid_ends_at && new Date(g.bid_ends_at).getTime() > now)
      .sort((a, b) => (b.bid_amount ?? 0) - (a.bid_amount ?? 0));
    return new Map<string, number>(active.map((g, i) => [g.id, i + 1]));
  }, [filtered]);

  // ── Anti-saturation: interleave organic groups so max 2 promoted in a row ──
  const interleave = (list: any[]) => {
    const now = Date.now();
    const isBidActive = (g: any) =>
      (g.bid_amount ?? 0) > 0 && g.bid_ends_at && new Date(g.bid_ends_at).getTime() > now;
    const isPromoted = (g: any) => isBidActive(g) || (g.boost_score ?? 0) > 0;

    const promoted: any[] = [];
    const organic: any[] = [];
    for (const g of list) {
      if (isPromoted(g)) promoted.push(g);
      else organic.push(g);
    }

    const result: any[] = [];
    let pi = 0, oi = 0;
    let streak = 0;
    while (pi < promoted.length || oi < organic.length) {
      if (pi < promoted.length && streak < 2) {
        result.push(promoted[pi++]);
        streak++;
      } else if (oi < organic.length) {
        result.push(organic[oi++]);
        streak = 0;
      } else {
        result.push(promoted[pi++]);
      }
    }
    return result;
  };

  const interleavedGroups = useMemo(() => {
    // Petición real (2026-09-03): "que salga todo... pero primero los
    // músicos" — en la vista "Todos los grupos" (sin filtro de categoría),
    // los grupos musicales/solista/DJ/luz-sonido van primero, y el resto
    // (Comediante, Payasos, Comida, Renta, Fotógrafos) después — cada
    // bloque conserva su propio intercalado de pagado/orgánico, así que
    // un anuncio pagado de un Comida no compite por posición contra un
    // grupo musical orgánico. Constante NON_MUSICIAN_GENRES a nivel de
    // módulo (arriba) — la reutiliza también el deck de Destacados abajo.
    const musicians: any[] = [];
    const others: any[] = [];
    for (const g of filtered) {
      (isMusicianGenre(g.genre) ? musicians : others).push(g);
    }
    return [...interleave(musicians), ...interleave(others)];
  }, [filtered]);

  return (
    <MotionOff.Provider value={reduceMotion}>
    <View style={styles.container}>
      <LinearGradient pointerEvents="none" colors={['#09120F', '#060908', COLORS.bg]}
        locations={[0, 0.52, 1]} style={styles.ambient} />
      <Particles />
      <SafeAreaView edges={['top']} style={{ flex: 1 }}>
        {/* HEADER */}
        <Animated.View style={[styles.header, { opacity: headerOpacity }]}>
          <View>
            <DaricefyWordmark width={104} color="#F4F7F6" />
          </View>
          <View style={{ flexDirection: 'row', gap: 8 }}>
            {/* 🔀 Cambiar rápido a otra cuenta ya guardada (petición real
                2026-09-18: "irme rápido a la cuenta del cliente de Lala"). */}
            <AccountSwitcher />
            <Surface style={styles.iconBtn} onPress={() => navigation.navigate('Notifications')}>
              <Bell size={18} color={COLORS.muted2} />
              {unreadCount > 0 && (
                <View style={styles.notifDot}>
                  <Text style={styles.notifDotText}>{unreadCount > 99 ? '99+' : unreadCount}</Text>
                </View>
              )}
            </Surface>
          </View>
        </Animated.View>

        {/* LIVE EVENT BANNER */}
        {liveEvent && (
          <Pressable
            style={styles.liveBanner}
            onPress={() => navigation.navigate('EventTimer', { reservation: liveEvent, readOnly: true, userRole: 'client' })}
          >
            <LinearGradient
              colors={['rgba(0,230,118,0.15)', 'rgba(0,200,83,0.05)']}
              style={StyleSheet.absoluteFill}
              start={{ x: 0, y: 0 }} end={{ x: 1, y: 1 }}
            />
            <View style={styles.liveDot} />
            <View style={{ flex: 1 }}>
              <Text style={styles.liveBannerTitle}>Evento en curso</Text>
              <Text style={styles.liveBannerGroup}>{liveEvent.group?.name ?? 'Tu grupo'}</Text>
            </View>
            <View style={styles.liveBannerBtn}>
              <Text style={styles.liveBannerBtnText}>Ver en vivo</Text>
              <ChevronRight size={13} color={COLORS.bg} />
            </View>
          </Pressable>
        )}

        {/* PAGO FALLIDO POST-EVENTO — cobro del 50% declinado */}
        {paymentFailed && !liveEvent && (
          <Pressable
            style={styles.failedChargeBanner}
            onPress={() => navigation.navigate('ClientReservations')}
          >
            <LinearGradient
              colors={['rgba(239,83,80,0.20)', 'rgba(239,83,80,0.05)']}
              style={StyleSheet.absoluteFill}
              start={{ x: 0, y: 0 }} end={{ x: 1, y: 1 }}
            />
            <Text style={styles.failedChargeIcon}>💳</Text>
            <View style={{ flex: 1 }}>
              <Text style={styles.failedChargeTitle}>Pago pendiente del evento</Text>
              <Text style={styles.failedChargeGroup}>
                {paymentFailed.group?.name ?? 'Tu evento'} · El cobro del saldo final no pudo procesarse
              </Text>
            </View>
            <View style={styles.failedChargeBtn}>
              <Text style={styles.failedChargeBtnText}>Resolver →</Text>
            </View>
          </Pressable>
        )}

        {/* PENDING PAYMENT BANNER */}
        {pendingPayment && !liveEvent && (
          <Pressable
            style={styles.payBanner}
            onPress={() => navigation.navigate('QuotePayment', { reservation: pendingPayment })}
          >
            <LinearGradient
              colors={['rgba(255,152,0,0.18)', 'rgba(255,152,0,0.05)']}
              style={StyleSheet.absoluteFill}
              start={{ x: 0, y: 0 }} end={{ x: 1, y: 1 }}
            />
            <Text style={styles.payBannerIcon}>⚡</Text>
            <View style={{ flex: 1 }}>
              <Text style={styles.payBannerTitle}>Pago pendiente</Text>
              <Text style={styles.payBannerGroup}>
                {pendingPayment.group?.name ?? 'Tu reserva'} · {pendingPayment.event_date}
              </Text>
            </View>
            <View style={styles.payBannerBtn}>
              <Text style={styles.payBannerBtnText}>Pagar →</Text>
            </View>
          </Pressable>
        )}

        {/* QUOTE BANNER — acumulativo */}
        {pendingQuotes.length > 0 && !liveEvent && (() => {
          const first = pendingQuotes[0];
          const count = pendingQuotes.length;
          const hasResponse = pendingQuotes.some(q => q.status === 'quoted');
          const title = hasResponse ? '¡Cotización recibida!' : 'Cotización en espera';
          // Hallazgo real con captura (2026-09-03): con 2+ solicitudes SIEMPRE
          // decía "han cotizado" (pasado, como si el proveedor ya hubiera
          // respondido) aunque ninguna tuviera status='quoted' todavía — es
          // decir, el título decía "en espera" pero el texto de abajo decía
          // lo contrario. Ahora el texto también distingue si de verdad ya
          // respondieron o siguen en espera, igual que ya hacía el título.
          const groupText = count === 1
            ? `${first.group?.name ?? 'Grupo'} · ${first.duration_hours}h`
            : hasResponse
              ? `${first.group?.name ?? 'Grupo'} y ${count - 1} más han cotizado`
              : `${first.group?.name ?? 'Grupo'} y ${count - 1} más — esperando respuesta`;
          // Con respuesta → abrir el CARRUSEL tipo Uber (2026-07-11); sin
          // respuesta aún → detalle/lista como antes.
          const onPress = hasResponse
            ? () => { void reviveClientProposals(); }
            : count === 1
              ? () => navigation.navigate('ClientQuoteDetail', { quoteId: first.id })
              // Hallazgo real (2026-09-03): ReservationsScreen solo reconoce
              // initialTab === 'pendientes' (ver línea `const initialTab =
              // route?.params?.initialTab === 'pendientes' ? ...`) — 'quotes'
              // no calzaba con nada y caía siempre al tab por defecto
              // ("eventos"), aunque las cotizaciones en espera viven en
              // "pendientes". "Ver todas" mandaba al lugar equivocado.
              : () => navigation.navigate('ClientReservations', { initialTab: 'pendientes' });
          return (
            <Pressable style={styles.quoteBanner} onPress={onPress}>
              <LinearGradient
                colors={['rgba(66,133,244,0.18)', 'rgba(66,133,244,0.05)']}
                style={StyleSheet.absoluteFill}
                start={{ x: 0, y: 0 }} end={{ x: 1, y: 1 }}
              />
              <Text style={styles.quoteBannerIcon}>{hasResponse ? '📋' : '⏳'}</Text>
              <View style={{ flex: 1 }}>
                <Text style={styles.quoteBannerTitle}>{title}</Text>
                <Text style={styles.quoteBannerGroup}>{groupText}</Text>
              </View>
              <View style={styles.quoteBannerBtn}>
                <Text style={styles.quoteBannerBtnText}>{count > 1 ? 'Ver todas →' : 'Ver →'}</Text>
              </View>
            </Pressable>
          );
        })()}

        {/* MIS SOLICITUDES ENVIADAS — aún esperando propuestas */}
        {myOpenRequests.length > 0 && !liveEvent && (() => {
          const first = myOpenRequests[0];
          const count = myOpenRequests.length;
          const typeLabel = first.request_type === 'express' ? 'Express' : 'Programada';
          const subText = count === 1
            ? `Solicitud ${typeLabel} · Esperando propuestas de grupos`
            : `${count} solicitudes activas · Esperando propuestas`;
          return (
            <Pressable
              style={styles.myRequestBanner}
              onPress={() => navigation.navigate('OpenRequest', { tab: 'mine' })}
            >
              <LinearGradient
                colors={['rgba(255,107,53,0.18)', 'rgba(255,107,53,0.05)']}
                style={StyleSheet.absoluteFill}
                start={{ x: 0, y: 0 }} end={{ x: 1, y: 1 }}
              />
              <Text style={styles.myRequestBannerIcon}>📡</Text>
              <View style={{ flex: 1 }}>
                <Text style={styles.myRequestBannerTitle}>
                  {count === 1 ? '¡Tu solicitud está activa!' : `¡${count} solicitudes activas!`}
                </Text>
                <Text style={styles.myRequestBannerSub}>{subText}</Text>
              </View>
              <View style={styles.myRequestBannerBtn}>
                <Text style={styles.myRequestBannerBtnText}>Ver →</Text>
              </View>
            </Pressable>
          );
        })()}

        <ScrollView
          showsVerticalScrollIndicator={false}
          contentContainerStyle={styles.listContent}
          refreshControl={<RefreshControl refreshing={refreshing} onRefresh={onRefresh} tintColor={COLORS.green} />}
        >

          {user?.id && isFocused && <FieldTeam key={user.id} mode="worker" attentionOnly revision={refreshing} />}
          {/* BUSCADOR */}
          <View style={styles.searchRow}>
            <View style={styles.searchWrapper}>
              <Animated.View pointerEvents="none" style={[styles.focusLight, { opacity: focusLight }]} />
              <Search size={17} strokeWidth={1.8} color="#AABAB4" style={{ marginRight: 10 }} />
              <TextInput
                style={styles.searchInput}
                placeholder={t('home.search_placeholder')}
                onFocus={() => paintFocus(true)} onBlur={() => paintFocus(false)}
                placeholderTextColor="#98A7A1"
                value={search}
                onChangeText={setSearch}
              />
              {search.length > 0 && (
                <Pressable onPress={() => setSearch('')}>
                  <X size={16} color={COLORS.muted} />
                </Pressable>
              )}
            </View>
            <Surface
              style={[styles.locationBtn, nearbyCity && styles.locationBtnActive]}
              onPress={handleNearby}
            >
              {locationLoading
                ? <ActivityIndicator size="small" color={COLORS.green} />
                : <Navigation size={18} color={nearbyCity ? COLORS.green : COLORS.muted2} />
              }
            </Surface>
          </View>
          {nearbyCity && (
            <View style={styles.nearbyChip}>
              <MapPin size={13} color={COLORS.green} />
              <Text style={styles.nearbyText}>
                {t('home.section_near')} · {nearbyWidened && nearbyState ? nearbyState : nearbyCity}
              </Text>
              <Pressable onPress={() => { setNearbyCity(null); setNearbyState(null); }}>
                <X size={13} color={COLORS.muted2} />
              </Pressable>
            </View>
          )}

          {/* BANNER UBICACIÓN — solo si el usuario está viajando fuera de su estado
              Y todavía no ha elegido "Aquí"/"mi casa" en esta visita. */}
          {!locationBannerDismissed && profile?.state && gpsState && profile.state.toLowerCase() !== gpsState.toLowerCase() && (
            <LocationBanner
              profileState={profile.state}
              detectedState={gpsState}
              onUseHere={() => { setLocationMode('here'); setLocationBannerDismissed(true); }}
              onUseHome={() => { setLocationMode('home'); setLocationBannerDismissed(true); }}
            />
          )}

          {/* ✨ ARMA MI FIESTA — entrada principal (petición real 2026-10-05).
              Va DESPUÉS del bloque de búsqueda/ubicación y ANTES de la fila de
              Express + Otra ciudad, y a propósito NO es un tercer botón dentro
              de esa fila: es una función mayor de Daricefy, no una variante de
              "empezar". Banner horizontal para que se note sin empujar la
              lista de proveedores hacia abajo. El CTA de Reservas se conserva
              como entrada secundaria. */}
          {/* ── CONTINUAR MI FIESTA (Fase 3, sql/748) ──────────────────────
              Sólo aparece cuando existe un borrador PERSISTIDO con al menos un
              servicio vivo: `buscarFiestaEnCurso` devuelve null en cualquier
              otro caso y esto no se pinta. Va ARRIBA de «Arma mi fiesta»
              porque retomar lo empezado es la acción más probable; el botón de
              empezar una nueva se conserva intacto debajo.
              Entra por PartyNeeds, que es quien recupera el borrador del
              getter: así no se crea un evento nuevo ni se duplica nada. */}
          {ARMA_MI_FIESTA_VISIBLE && !giftMode && !search && fiestaEnCurso && (
            <Pressable
              style={({ pressed }) => [styles.partyCta, pressed && styles.actionCardPressed]}
              onPress={() => navigation.navigate('PartyNeeds', {
                eventId:      fiestaEnCurso.eventId,
                eventDate:    fiestaEnCurso.fecha ?? undefined,
                eventAddress: fiestaEnCurso.direccion ?? undefined,
              })}
              accessibilityRole="button"
              accessibilityLabel={t('home.resumePartyTitle')}
              accessibilityHint={t('home.resumePartySub', {
                count: fiestaEnCurso.servicios,
              })}
            >
              <View style={styles.partyCtaIcon}>
                <PartyPopper size={20} color={COLORS.green} />
              </View>
              <View style={styles.partyCtaBody}>
                <View style={styles.partyCtaTitleRow}>
                  <Text style={styles.partyCtaTitle}>{t('home.resumePartyTitle')}</Text>
                  <View style={styles.partyCtaChip}>
                    <Text style={styles.partyCtaChipTx}>
                      {t('home.resumePartyBadge', { count: fiestaEnCurso.servicios })}
                    </Text>
                  </View>
                </View>
                {/* Se dice qué fiesta es, con lo que REALMENTE hay guardado.
                    Nada de rellenar: si el evento no tiene nombre ni lugar, se
                    muestra sólo el conteo de servicios. */}
                <Text style={styles.partyCtaSub} numberOfLines={2}>
                  {[
                    fiestaEnCurso.nombre,
                    [fiestaEnCurso.municipio, fiestaEnCurso.estado].filter(Boolean).join(', ') || null,
                    fiestaEnCurso.huecos > 0
                      ? t('home.resumePartyGaps', { count: fiestaEnCurso.huecos })
                      : t('home.resumePartyComplete'),
                  ].filter(Boolean).join(' · ')}
                </Text>
              </View>
              <ChevronRight size={18} color={COLORS.green} />
            </Pressable>
          )}

          {/* Quitar la fiesta a medias. Va FUERA de la tarjeta, no dentro:
              anidar un botón en un Pressable que ya navega hace que un toque
              torpe abra la fiesta en vez de quitarla. */}
          {ARMA_MI_FIESTA_VISIBLE && !giftMode && !search && fiestaEnCurso && (
            <Pressable
              onPress={descartarFiesta}
              disabled={descartandoFiesta}
              hitSlop={8}
              accessibilityRole="button"
              accessibilityLabel="Quitar esta fiesta"
              style={{ alignSelf: 'flex-start', paddingVertical: 10, paddingHorizontal: 4, marginTop: -6, marginBottom: 6, minHeight: 44, justifyContent: 'center', opacity: descartandoFiesta ? 0.5 : 1 }}
            >
              <Text style={{ fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2, textDecorationLine: 'underline' }}>
                {descartandoFiesta ? 'Quitando…' : 'No seguir con esta fiesta'}
              </Text>
            </Pressable>
          )}

          {ARMA_MI_FIESTA_VISIBLE && !giftMode && !search && (
            <Pressable
              style={({ pressed }) => [styles.partyCta, pressed && styles.actionCardPressed]}
              onPress={() => navigation.navigate('PartyBuilder')}
              accessibilityRole="button"
              accessibilityLabel={t('home.buildPartyTitle')}
              accessibilityHint={t('home.buildPartySub')}
            >
              <View style={styles.partyCtaIcon}>
                <PartyPopper size={20} color={COLORS.green} />
              </View>
              <View style={styles.partyCtaBody}>
                <View style={styles.partyCtaTitleRow}>
                  <Text style={styles.partyCtaTitle}>{t('home.buildPartyTitle')}</Text>
                  <View style={styles.partyCtaChip}>
                    <Text style={styles.partyCtaChipTx}>{t('home.buildPartyBadge')}</Text>
                  </View>
                </View>
                <Text style={styles.partyCtaSub}>{t('home.buildPartySub')}</Text>
              </View>
              <ChevronRight size={18} color={COLORS.green} />
            </Pressable>
          )}

          {/* ⚡ Express + 🌎 Otra ciudad — dos formas de empezar.
              Petición real 2026-09-22: "Otra ciudad" es para TODAS las
              categorías (cualquiera puede cotizar de otro lado), así que ya
              NO depende de selectedCategoryId. "Express" sí depende de la
              categoría — hoy solo música (grupo) y, desde esta sesión,
              también Barra de mixología (sql/674) y Luz y Sonido (petición
              real 2026-09-22) reciben Express; el resto de comida/renta/
              fotógrafos/etc. no, así que no se les muestra la tarjeta para
              no ofrecer algo que no pueden usar. */}
          {!giftMode && !search && (() => {
            const showExpress =
              !selectedCategoryId ||
              selectedCategoryId === 'grupo' ||
              selectedCategoryId === 'luzSonido' ||
              (selectedCategoryId === 'comida' && selectedGenre === 'Barra de mixología');
            return (
              <View style={styles.actionRow}>
                {showExpress && (
                  <Surface
                    style={[styles.actionCard, styles.actionCardExpress]}
                    onPress={() => navigation.navigate('GuidedRequest')}
                  >
                    <LinearGradient pointerEvents="none" colors={['#2B251B', '#191916', '#111413']} start={{ x: 1, y: 0 }} end={{ x: 0.15, y: 1 }} style={StyleSheet.absoluteFill} />
                    <View style={styles.actionTitleRow}>
                      <Text style={styles.actionTitle}>Express</Text>
                      <View style={styles.actionChipGold}>
                        <Zap size={10} color={COLORS.gold} />
                        <Text style={styles.actionChipGoldTx}>HOY</Text>
                      </View>
                    </View>
                    <Text style={styles.actionSub}>Recibe propuestas de grupos hoy mismo</Text>
                    <View style={styles.actionCta}>
                      <Text style={[styles.actionCtaTx, { color: '#F5D89B' }]}>Solicitar</Text>
                      <ChevronRight size={15} color="#F5D89B" />
                    </View>
                  </Surface>
                )}

                <Surface
                  style={[styles.actionCard, styles.actionCardCity]}
                  onPress={openGiftCitySelector}
                >
                  <LinearGradient pointerEvents="none" colors={['#103329', '#11211C', '#101614']} start={{ x: 1, y: 0 }} end={{ x: 0.15, y: 1 }} style={StyleSheet.absoluteFill} />
                  <View style={styles.actionTitleRow}>
                    <Text style={styles.actionTitle}>Otra ciudad</Text>
                    <Text style={styles.actionEmoji}>🌎</Text>
                  </View>
                  <Text style={styles.actionSub}>Explora o regala en otro estado</Text>
                  <View style={styles.actionCta}>
                    <Text style={[styles.actionCtaTx, { color: '#73EDB3' }]}>Explorar</Text>
                    <ChevronRight size={15} color="#73EDB3" />
                  </View>
                </Surface>
              </View>
            );
          })()}
          {giftMode && (
            <View style={styles.giftBanner}>
              <Text style={styles.giftEntryEmoji}>🌎</Text>
              <View style={{ flex: 1 }}>
                <Text style={styles.giftBannerTitle}>Explorando {giftCity ?? giftState}</Text>
                <Text style={styles.giftBannerSub}>Grupos disponibles en esta ciudad</Text>
              </View>
              <Pressable onPress={openGiftCitySelector} hitSlop={8}>
                <Text style={styles.giftBannerAction}>Cambiar</Text>
              </Pressable>
              <Pressable onPress={exitGiftMode} hitSlop={8} style={{ marginLeft: 12 }}>
                <X size={16} color={COLORS.muted2} />
              </Pressable>
            </View>
          )}


          {/* 🎁 Selector de país/estado (modo regalo) */}
          <Modal visible={citySelOpen} transparent animationType="slide" onRequestClose={() => setCitySelOpen(false)}>
            <Pressable style={styles.citySelBackdrop} onPress={() => setCitySelOpen(false)} />
            <View style={styles.citySelSheet}>
              <View style={styles.citySelHead}>
                <Text style={styles.citySelTitle}>¿En qué estado es el regalo?</Text>
                <Pressable onPress={() => setCitySelOpen(false)} hitSlop={8}>
                  <X size={20} color={COLORS.muted2} />
                </Pressable>
              </View>
              <Text style={styles.citySelHint}>Elige país y estado; verás los grupos disponibles ahí.</Text>
              <View style={styles.countryTabs}>
                {GIFT_COUNTRIES.map(co => (
                  <Pressable
                    key={co}
                    style={[styles.countryTab, citySelCountry === co && styles.countryTabActive]}
                    onPress={() => setCitySelCountry(co)}
                  >
                    <Text style={[styles.countryTabText, citySelCountry === co && styles.countryTabTextActive]}>
                      {co}
                    </Text>
                  </Pressable>
                ))}
              </View>
              <ScrollView style={{ maxHeight: 340 }} keyboardShouldPersistTaps="handled">
                {(GIFT_STATES[citySelCountry] ?? []).map((st, i) => (
                  <Pressable key={`${st}-${i}`} style={styles.cityRow} onPress={() => pickGiftState(st)}>
                    <MapPin size={15} color={COLORS.green} />
                    <Text style={styles.cityRowText}>{st}</Text>
                  </Pressable>
                ))}
              </ScrollView>
            </View>
          </Modal>

          {/* DESTACADOS · RECOMENDADOS · DESTACADOS — carruseles del estado del
              cliente. Petición real (2026-09-03): "cuando cambio de
              categorías se quitan porque solo aparecen los de los grupos...
              cada proveedor si paga aparecerá en su categoría" — antes
              dependía de `!selectedCategoryId` y usaba `groups` (sin
              filtrar), así que al elegir una categoría (Comida, Payasos,
              etc.) esta fila desaparecía por completo — un Comida que
              pagara por patrocinio/boost nunca se veía destacado dentro de
              su propia categoría, solo en "Todos". Ahora usa `filtered`
              (ya trae aplicado el chip de categoría O el preset de
              "agregar otro proveedor") y también escala `topRecs` (pagado,
              sql/170) al mismo filtro de genre — así si el cliente entra a
              Comida, ve destacados/recomendados SOLO de Comida.
              2026-09-03 (aclaración del mismo pedido): en "Todos" (sin
              categoría) esta fila muestra SOLO músicos — el resto de
              categorías ya tiene su propio Destacados/Recomendados al
              entrar a esa categoría específica, no hace falta mezclarlos
              aquí también. El grid de abajo ("Todos los grupos") sigue
              mostrando TODAS las categorías, eso no cambia. */}
          {!search && !nearbyCity && (() => {
            const activeGenres = presetGenres ?? (selectedCategoryId ? (selectedGenre ? [selectedGenre] : (PROVIDER_CATEGORIES.find(c => c.key === selectedCategoryId)?.genres ?? null)) : null);
            const real = filtered.filter((g: any) => !g._is_mock && (activeGenres || isMusicianGenre(g.genre)));

            const sponsored = real.filter((g: any) => g.is_sponsored || (g.boost_score ?? 0) > 0);
            const recReal   = topRecs.filter((r: any) =>
              !!r.id && (activeGenres ? activeGenres.some((t: string) => genreMatches(r.genre, t)) : isMusicianGenre(r.genre))
            );

            // 2026-09-17 — bug real reportado: "hay unos que he agregado y
            // se ponen como en recomendados o destacados, quítalos porque
            // yo no los he puesto". Antes, si no había al menos 3 grupos
            // REALMENTE patrocinados/recomendados, se rellenaba Destacados
            // y Recomendados con cualquier grupo del estado ordenado por
            // calificación — un grupo recién dado de alta podía terminar
            // en "Destacado" sin que nadie pagara ni lo eligiera. Ahora
            // Destacados/Recomendados SOLO muestran patrocinio/recomendación
            // real, aunque eso signifique menos de 3 (o ninguno — la
            // columna simplemente no aparece, ver `.filter` de abajo).
            //
            // 2026-09-23 — petición real: "quiero que lo de populares lo
            // quites... destacados - recomendados - destacados, para tener
            // más ingresos, pero que no salgan los mismos grupos en los dos
            // destacados, solo en un lado". Populares se va (era el único
            // bloque que NO generaba ingreso: solo mejor calificados) y
            // Destacados ocupa las dos columnas de los lados. El reparto es
            // alternado (par → izquierda, impar → derecha) sobre UNA sola
            // lista, así que un grupo cae en exactamente una columna, nunca
            // en las dos.
            const destacados = sponsored.slice(0, 20);
            const destIzq = destacados.filter((_: any, i: number) => i % 2 === 0);
            const destDer = destacados.filter((_: any, i: number) => i % 2 === 1);
            const destIds = new Set(destacados.map((g: any) => g.id));
            const recomendados = recReal.filter((r: any) => !destIds.has(r.id)).slice(0, 20);

            const destStyle = { color: '#F4D894', border: '#826A3C', grad: ['#41341E', '#241E14', '#352B19'] };

            // 💚 Recomendados va AL CENTRO, flanqueado por los dos Destacados
            const sections = [
              { key: 'dest1', label: t('home.section_featured'),        ...destStyle, items: destIzq },
              { key: 'reco',  label: t('home.section_recommendations'), color: '#69F2B1', border: '#276B4E', grad: ['#10392A', '#0C2119', '#123524'], items: recomendados },
              { key: 'dest2', label: t('home.section_featured'),        ...destStyle, items: destDer },
            ].filter(s => s.items.length > 0);

            if (sections.length === 0) return null;

            // Hallazgo real con captura (2026-09-03): "sigue grande" — el
            // ancho de columna se dividía entre `sections.length` (cuántas
            // de las 3 traían datos), así que con una sola categoría con 1
            // solo grupo (ej. DJ), al haber solo 1 sección con datos, esa
            // columna se estiraba a TODO el ancho de pantalla. El tamaño de
            // tarjeta debe ser fijo (como si siempre hubiera 3 columnas),
            // no repartirse entre las que de casualidad tengan contenido.
            const deckGap = 10;
            const colW = Math.floor((width - H_PAD * 2 - deckGap * 2) / 3);

            return (
              <View style={styles.deckRow}>
                {sections.map(sec => (
                  <View key={sec.key} style={{ width: colW, alignItems: 'center' }}>
                    <LinearGradient
                      colors={sec.grad as any}
                      start={{ x: 0, y: 0 }}
                      end={{ x: 1, y: 1 }}
                      style={[styles.deckLabelChip, { borderColor: sec.border }]}
                    >
                      <Text style={[styles.deckLabel, { color: sec.color }]} numberOfLines={1} adjustsFontSizeToFit minimumFontScale={0.8}>{sec.label}</Text>
                    </LinearGradient>
                    <MiniDeck
                      items={sec.items}
                      navigation={navigation}
                      isGift={giftMode}
                      variant={sec.key}
                      colWidth={colW}
                    />
                  </View>
                ))}
              </View>
            );
          })()}

          {/* PUBLICIDAD — Carousel automático */}
          {(() => {
            // Prioridad: anuncios pagados (bannerAds) > promotions legacy
            const ads = bannerAds.length > 0 ? bannerAds : promotions;
            const isNewAds = bannerAds.length > 0;
            const total = ads.length;
            if (total === 0) return null;
            const safeIndex = currentAdIndex % total;
            const item = ads[safeIndex] as any;
            return (
              <View style={{ marginBottom: 20 }}>
                <Animated.View style={{ opacity: adFade }}>
                  <Pressable
                    style={styles.promoBanner}
                    onPress={() => isNewAds ? handleAdPress(item) : handlePromoBannerPress(item)}
                  >
                    <View style={styles.promoBannerInner}>
                      {/* Imagen/video de fondo a pantalla completa */}
                      {item.media_type === 'video' && item.media_url ? (
                        <VideoPlayer
                          uri={item.media_url}
                          style={styles.promoBannerBg}
                          contentFit="cover"
                          startTime={item.video_start_seconds ?? 0}
                          // 2026-09-17 — bug real: "el video jala pero
                          // después ya no se reproduce". autoPlay era
                          // literal `true`, así que solo se aplicaba UNA
                          // vez al montar — si el sistema operativo pausaba
                          // el video al salir de foco (llamada, cambiar de
                          // pantalla, apagar pantalla), nada lo volvía a
                          // mandar a reproducir al regresar. Atado a
                          // isFocused reusa el mismo mecanismo que ya
                          // existe en VideoPlayer para pausar/reanudar
                          // cuando el prop autoPlay cambia después del montaje.
                          autoPlay={isFocused}
                          muted={adMuted || !isFocused}
                          loop={total <= 1}
                          onEnd={total > 1 ? () => {
                            Animated.timing(adFade, { toValue: 0, duration: 280, useNativeDriver: true }).start(() => {
                              setCurrentAdIndex(prev => (prev + 1) % total);
                              setBannerImgError(false);
                              Animated.timing(adFade, { toValue: 1, duration: 280, useNativeDriver: true }).start();
                            });
                          } : undefined}
                        />
                      ) : item.media_url && !bannerImgError ? (
                        <Image
                          source={{ uri: item.media_url }}
                          style={styles.promoBannerBg}
                          resizeMode="cover"
                          onError={() => setBannerImgError(true)}
                        />
                      ) : (
                        <LinearGradient
                          colors={['#0d1f0d', '#030a03']}
                          style={styles.promoBannerBg}
                        />
                      )}
                      {/* Gradiente solo en la franja inferior para legibilidad del texto */}
                      <LinearGradient
                        pointerEvents="none" colors={['rgba(0,0,0,0.17)', 'transparent', 'rgba(4,9,8,0.46)', 'rgba(3,7,6,0.96)']}
                        locations={[0, 0.38, 0.68, 1]}
                        style={styles.promoBannerGrad}
                      />
                      {/* Chip "ANUNCIO" en la esquina superior izquierda */}
                      <View style={styles.promoBannerTagChip}>
                        <Text style={styles.promoBannerTagText}>ANUNCIO</Text>
                      </View>
                      {/* Botón silenciar — solo en anuncios de video */}
                      {item.media_type === 'video' && item.media_url && (
                        <Pressable
                          style={styles.promoBannerMute}
                          onPress={() => setAdMuted(m => !m)}
                          hitSlop={8}
                        >
                          {adMuted
                            ? <VolumeX size={15} color="#fff" />
                            : <Volume2 size={15} color="#fff" />}
                        </Pressable>
                      )}
                      {/* Título, subtítulo y botón (opcional) en la parte inferior */}
                      <View style={styles.promoBannerOverlay}>
                        <View style={{ flex: 1 }}>
                          <Text style={styles.promoBannerTitle} numberOfLines={1}>{item.title}</Text>
                          {item.subtitle ? (
                            <Text style={styles.promoBannerSub} numberOfLines={1}>{item.subtitle}</Text>
                          ) : null}
                        </View>
                        {!!item.button_text && (
                          <Surface
                            style={styles.promoBannerBtn}
                            onPress={() => isNewAds ? handleAdCtaPress(item) : navigation.navigate('AdvertisingPackages')}
                          >
                            <LinearGradient pointerEvents="none" colors={['#78FAC0', '#32E994']} style={StyleSheet.absoluteFill} />
                            <Text style={styles.promoBannerBtnText}>{item.button_text} →</Text>
                          </Surface>
                        )}
                      </View>
                    </View>
                  </Pressable>
                </Animated.View>
                {/* Dots del carousel */}
                {total > 1 && (
                  <View style={styles.carouselDots}>
                    {ads.map((_: any, i: number) => (
                      <Pressable
                        key={i}
                        onPress={() => {
                          Animated.timing(adFade, { toValue: 0, duration: 200, useNativeDriver: true }).start(() => {
                            setCurrentAdIndex(i);
                            Animated.timing(adFade, { toValue: 1, duration: 200, useNativeDriver: true }).start();
                          });
                        }}
                      >
                        <View style={[styles.carouselDot, i === safeIndex && styles.carouselDotActive]} />
                      </Pressable>
                    ))}
                  </View>
                )}
              </View>
            );
          })()}


          {/* sql/585 (Fase 1) — banner "agregando a mi evento existente".
              Solo aparece si se llegó con eventId (desde EventCategoryPicker
              o "agregar otro proveedor"); en el uso normal del Home no se
              muestra nada de esto. */}
          {!!eventCtx && (
            <View style={styles.eventCtxBanner}>
              <View style={{ flexDirection: 'row', alignItems: 'flex-start', justifyContent: 'space-between', gap: 8 }}>
                <Text style={[styles.eventCtxBannerText, { flex: 1 }]}>
                  {t('home.eventCtxBanner', {
                    date: eventCtx.eventDate
                      ? new Date(eventCtx.eventDate + 'T12:00:00').toLocaleDateString(i18n.language?.startsWith('en') ? 'en-US' : 'es-MX', { day: 'numeric', month: 'long' })
                      : '—',
                    address: eventCtx.eventAddress ?? '',
                  })}
                </Text>
                {/* Hallazgo de auditoría: sin esto, el banner no se podía
                    cerrar y quedaba pegado en cualquier visita futura al
                    explorador, aunque el cliente ya no estuviera agregando
                    un proveedor. */}
                <Pressable onPress={clearEventCtx} hitSlop={8}>
                  <X size={16} color={COLORS.green} />
                </Pressable>
              </View>
              {!!presetCategoryLabel && (
                <View style={styles.eventCtxChipRow}>
                  <Text style={styles.eventCtxCategoryChip}>{presetCategoryLabel}</Text>
                  <Pressable onPress={clearPresetCategory} hitSlop={8}>
                    <Text style={styles.eventCtxClear}>{t('home.eventCtxClearFilter')}</Text>
                  </Pressable>
                </View>
              )}
            </View>
          )}

          {/* HEADER — SECCIÓN PROGRAMADA */}
          <View style={styles.scheduledHeader}>
            <Text style={styles.scheduledTag}>FECHA PROGRAMADA</Text>
            <Text style={styles.scheduledTitle}>Reserva tu grupo</Text>
          </View>

          {/* CATEGORÍAS */}
          <ScrollView
            horizontal
            showsHorizontalScrollIndicator={false}
            contentContainerStyle={styles.genreList}
            style={{ marginBottom: 18 }}
          >
            <Surface
              style={[styles.genreChip, selectedCategoryId === null && styles.genreChipActive]}
              onPress={() => setSelectedCategoryId(null)}
            >
              <Text style={[styles.genreText, selectedCategoryId === null && styles.genreTextActive]}>{t('common.all')}</Text>
            </Surface>
            {PROVIDER_CATEGORIES.map((cat) => (
              <Surface
                key={cat.key}
                style={[styles.genreChip, selectedCategoryId === cat.key && styles.genreChipActive]}
                onPress={() => setSelectedCategoryId(cat.key)}
              >
                <Text style={[styles.genreText, selectedCategoryId === cat.key && styles.genreTextActive]}>
                  {t(cat.labelKey)}
                </Text>
              </Surface>
            ))}
          </ScrollView>

          {/* GÉNEROS de la categoría activa — 2026-09-16, petición real:
              "cuando le aprieto a grupos musicales no salen todas los
              géneros como sale en la web". Mismo criterio que el <select>
              agrupado de la web: elegir la categoría no filtra ya con
              TODOS sus géneros mezclados, primero deja elegir uno exacto
              (o "Todos los géneros" para el comportamiento de siempre). */}
          {selectedCategoryId && !presetGenres && (() => {
            const cat = PROVIDER_CATEGORIES.find(c => c.key === selectedCategoryId);
            // Petición real 2026-09-22: en Luz y Sonido no se quiere el
            // selector de género (Sonido profesional/Proyectores/etc.) — el
            // cliente entra directo a ver TODOS los proveedores de la
            // categoría y elige el que sea, sin filtrar por subtipo primero.
            if (!cat || cat.genres.length <= 1 || cat.key === 'luzSonido') return null;
            return (
              <ScrollView
                horizontal
                showsHorizontalScrollIndicator={false}
                contentContainerStyle={styles.genreList}
                style={{ marginTop: -8, marginBottom: 18 }}
              >
                <Surface
                  style={[styles.genreChip, selectedGenre === null && styles.genreChipActive]}
                  onPress={() => setSelectedGenre(null)}
                >
                  <Text style={[styles.genreText, selectedGenre === null && styles.genreTextActive]}>
                    {t('common.allGenres')}
                  </Text>
                </Surface>
                {cat.genres.map((g) => (
                  <Surface
                    key={g}
                    style={[styles.genreChip, selectedGenre === g && styles.genreChipActive]}
                    onPress={() => setSelectedGenre(g)}
                  >
                    <Text style={[styles.genreText, selectedGenre === g && styles.genreTextActive]}>{g}</Text>
                  </Surface>
                ))}
              </ScrollView>
            );
          })()}

          {/* SUB-FILTROS de la categoría activa — "qué tiene" el proveedor
              (category_details, sql/623). Solo aparece en categorías con
              campos chips/multiChips (Comida/Renta/Payasos/Fotógrafos);
              música (Banda/DJ/etc.) no tiene, así que no cambia nada ahí.
              2026-09-05 — petición real: "que pueda filtrar como en
              Amazon" dentro de Renta (brincolines, toro mecánico...). */}
          {selectedCategoryId && !presetGenres && (() => {
            const fields = (CATEGORY_DETAIL_FIELDS[selectedCategoryId] ?? [])
              .filter(f => f.type === 'chips' || f.type === 'multiChips');
            if (fields.length === 0) return null;
            return (
              <View style={{ marginBottom: 14 }}>
                {fields.map(field => (
                  <View key={field.key} style={{ marginBottom: 10 }}>
                    <Text style={styles.subFilterLabel}>{t(field.labelKey)}</Text>
                    <ScrollView
                      horizontal
                      showsHorizontalScrollIndicator={false}
                      contentContainerStyle={styles.genreList}
                    >
                      {field.options?.map(opt => {
                        const selected = (categoryFilterSelections[field.key] ?? []).includes(opt.key);
                        return (
                          <Surface
                            key={opt.key}
                            style={[styles.subFilterChip, selected && styles.genreChipActive]}
                            onPress={() => setCategoryFilterSelections(prev => {
                              const cur = prev[field.key] ?? [];
                              const next = cur.includes(opt.key) ? cur.filter(k => k !== opt.key) : [...cur, opt.key];
                              return { ...prev, [field.key]: next };
                            })}
                          >
                            <Text style={[styles.genreText, selected && styles.genreTextActive]}>
                              {t(opt.labelKey)}
                            </Text>
                          </Surface>
                        );
                      })}
                      {/* Lo que otros proveedores ya escribieron y aún no
                          está en la lista fija (sql/624) — mismo chip,
                          sin traducir (es texto libre). */}
                      {(communityFilterValues[field.key] ?? [])
                        .filter(v => !field.options?.some(o => o.key === v))
                        .map(v => {
                          const selected = (categoryFilterSelections[field.key] ?? []).includes(v);
                          return (
                            <Surface
                              key={v}
                              style={[styles.subFilterChip, selected && styles.genreChipActive]}
                              onPress={() => setCategoryFilterSelections(prev => {
                                const cur = prev[field.key] ?? [];
                                const next = cur.includes(v) ? cur.filter(k => k !== v) : [...cur, v];
                                return { ...prev, [field.key]: next };
                              })}
                            >
                              <Text style={[styles.genreText, selected && styles.genreTextActive]}>{v}</Text>
                            </Surface>
                          );
                        })}
                    </ScrollView>
                  </View>
                ))}
              </View>
            );
          })()}

          {/* TODOS LOS GRUPOS — grid 3 columnas */}
          <View style={styles.groupsHeader}>
            <Text style={styles.sectionLabel}>
              {!nearbyCity
                ? 'Todos los grupos'
                : nearbyWidened && nearbyState
                  ? `Sin grupos en ${nearbyCity} — mostrando ${nearbyState}`
                  : `Grupos en ${nearbyCity}`}
            </Text>
            <View style={styles.countChip}>
              <Text style={styles.countChipText}>{interleavedGroups.length}</Text>
            </View>
          </View>

          {interleavedGroups.length === 0 ? (() => {
            const ctx = !search ? activeCategoryContext() : null;
            const alreadySent = !!ctx && interestSentFor === ctx.label;
            return (
              <View style={styles.empty}>
                <Text style={styles.emptyEmoji}>🔍</Text>
                <Text style={styles.emptyText}>
                  {ctx ? t('home.noProvidersYet', { category: ctx.label }) : t('common.no_results')}
                </Text>
                <Text style={styles.emptySub}>
                  {ctx ? t('home.noProvidersYetSub') : t('common.try_again')}
                </Text>
                {ctx && (
                  alreadySent ? (
                    <View style={styles.interestSentPill}>
                      <Bell size={13} color={COLORS.green} />
                      <Text style={styles.interestSentText}>{t('home.interestSent')}</Text>
                    </View>
                  ) : (
                    <Pressable
                      style={[styles.interestBtn, sendingInterest && { opacity: 0.6 }]}
                      onPress={handleRequestCategoryInterest}
                      disabled={sendingInterest}
                    >
                      {sendingInterest
                        ? <ActivityIndicator size="small" color={COLORS.bg} />
                        : <Bell size={14} color={COLORS.bg} />}
                      <Text style={styles.interestBtnText}>{t('home.notifyMe')}</Text>
                    </Pressable>
                  )
                )}
              </View>
            );
          })() : (() => {
            // Bug real: las tarjetas están dimensionadas para GRID_COLS=5
            // (petición 2026-09-18, "que se vean más chicas"), pero este
            // bloque seguía armando filas de a 4 — sobraba el ancho de una
            // 5ta columna en TODAS las filas, no solo en la última.
            // Reporte real: "a la derecha está vacío, cabe otra fila".
            const rows: React.ReactNode[] = [];
            for (let i = 0; i < interleavedGroups.length; i += GRID_COLS) {
              const rowGroups = interleavedGroups.slice(i, i + GRID_COLS);
              const isFull = rowGroups.length === GRID_COLS;
              rows.push(
                <View
                  key={`row-${i}`}
                  style={[styles.gridRow, !isFull && { justifyContent: 'center' }]}
                >
                  {rowGroups.map((group, ri) => (
                    <GroupGridCard
                      key={group.id}
                      isGift={giftMode}
                      group={group}
                      index={i + ri}
                      navigation={navigation}
                      bidRank={bidRankMap.get(group.id) ?? null}
                      eventCtx={eventCtx}
                    />
                  ))}
                </View>
              );
            }
            return <>{rows}</>;
          })()}
        </ScrollView>
      </SafeAreaView>

    </View>
    </MotionOff.Provider>
  );
}

// ── Mini baraja (1 al frente opaca + 2 atrás asomando por los lados) ─────────
function MiniDeck({ items, navigation, isGift, variant, colWidth }: any) {
  const [idx, setIdx] = useState(0);
  const pausedUntil = useRef(0);
  const n = items.length;

  useEffect(() => {
    if (n <= 1) return;
    const t = setInterval(() => {
      if (Date.now() < pausedUntil.current) return;
      setIdx(i => (i + 1) % n);
    }, 2200);
    return () => clearInterval(t);
  }, [n]);

  const go = (d: number) => { pausedUntil.current = Date.now() + 6000; setIdx(i => (i + d + n) % n); };
  const goRef = useRef(go);
  goRef.current = go;

  // Deslizar con el dedo (izq/der). Solo captura el gesto si es horizontal → no roba los taps.
  const pan = useRef(
    PanResponder.create({
      onMoveShouldSetPanResponder: (_, g) => Math.abs(g.dx) > 10 && Math.abs(g.dx) > Math.abs(g.dy) * 1.4,
      onPanResponderGrant: () => { pausedUntil.current = Date.now() + 6000; },
      onPanResponderRelease: (_, g) => {
        if (g.dx > 20) goRef.current(-1);        // arrastrar a la derecha → regresa
        else if (g.dx < -20) goRef.current(1);   // a la izquierda → avanza
      },
    })
  ).current;

  if (n === 0) return null;

  // Petición real (2026-09-03): "quiero que esté el mismo tamaño como
  // aparecen los demás" — el Destacado ya no se agranda (0.92 vs 0.80),
  // las 3 columnas usan el mismo tamaño de tarjeta. Se distingue solo por
  // su marco dorado con brillo (ver estilos más abajo), no por tamaño.
  const scale = 0.80;
  const cardW = Math.round(colWidth * scale);
  const cardH = Math.round(cardW * 1.32);
  const peek  = Math.round(cardW * 0.22);   // asoman poco → no invaden la columna vecina
  const leftC = Math.round((colWidth - cardW) / 2);

  const front = items[idx % n];
  const prev  = items[(idx - 1 + n) % n];
  const next  = items[(idx + 1) % n];

  return (
    <View
      {...pan.panHandlers}
      style={{ width: colWidth, height: cardH + 12, justifyContent: 'center', alignItems: 'center' }}
    >
      {/* Detrás izquierda */}
      {n > 1 && (
        <Pressable
          onPress={() => go(-1)}
          style={{ position: 'absolute', top: 6, left: leftC, zIndex: 1, opacity: 0.5, transform: [{ translateX: -peek }, { scale: 0.8 }] }}
        >
          <DeckCard group={prev} w={cardW} h={cardH} variant={variant} />
        </Pressable>
      )}
      {/* Detrás derecha */}
      {n > 2 && (
        <Pressable
          onPress={() => go(1)}
          style={{ position: 'absolute', top: 6, left: leftC, zIndex: 1, opacity: 0.5, transform: [{ translateX: peek }, { scale: 0.8 }] }}
        >
          <DeckCard group={next} w={cardW} h={cardH} variant={variant} />
        </Pressable>
      )}
      {/* Al frente (opaca, arriba de todo) */}
      <Surface
        onPress={() => navigation && !front._is_mock && navigation.navigate('GroupDetail', { group: front, isGift })}
        style={{ zIndex: 3 }}
      >
        <CoverEntrance id={front.id}>
          <DeckCard group={front} w={cardW} h={cardH} variant={variant} />
        </CoverEntrance>
      </Surface>
      {/* Flechitas — indican que se puede deslizar */}
      {n > 1 && (
        <>
          <Pressable onPress={() => go(-1)} hitSlop={6} style={[styles.deckArrow, { left: 0 }]}>
            <View pointerEvents="none" style={styles.deckHandle}><ChevronLeft size={12} strokeWidth={2.2} color="#F8FAF9" /></View>
          </Pressable>
          <Pressable onPress={() => go(1)} hitSlop={6} style={[styles.deckArrow, { right: 0 }]}>
            <View pointerEvents="none" style={styles.deckHandle}><ChevronRight size={12} strokeWidth={2.2} color="#F8FAF9" /></View>
          </Pressable>
        </>
      )}
    </View>
  );
}

function DeckCard({ group, w, h, variant }: any) {
  // 📸 Fotos limpias (pedido 2026-07-17): nada encima de la imagen —
  // la columna ya dice Destacados/Recomendados arriba.
  // El Destacado se distingue por su marco dorado con brillo.
  return (
    <View style={[styles.deckCard, variant === 'dest' && styles.deckCardDest, { width: w, height: h }]}>
      {group.profile_image ? (
        <Image source={{ uri: group.profile_image }} style={styles.featImage} resizeMode="cover" />
      ) : (
        <View style={[styles.featImage, styles.featImagePlaceholder]}>
          <Text style={{ fontSize: 26, color: COLORS.muted }}>♪</Text>
        </View>
      )}
      <LinearGradient
        pointerEvents="none" colors={['transparent', 'rgba(5,7,8,0.24)', 'rgba(3,6,5,0.95)']}
        locations={[0.35, 0.6, 1]}
        style={styles.featGradient}
      />
      {group.is_verified && (
        <VerifiedBadge
          size={16}
          style={{ position: 'absolute', top: 6, right: 6 }}
          tier={group.is_plus_active ? 'plus' : 'free'}
        />
      )}
      <View pointerEvents="none" style={[styles.portraitRim, variant === 'reco' ? styles.rimMint : styles.rimGold]} />
      <View style={styles.deckOverlay}>
        <Text style={styles.deckName} numberOfLines={1}>{group.name}</Text>
        <View style={styles.deckMeta}>
          <Star size={9} color={COLORS.gold} fill={COLORS.gold} />
          <Text style={styles.deckRating}>{group.rating?.toFixed(1) ?? '5.0'}</Text>
        </View>
      </View>
    </View>
  );
}

// ── Grid card (5 columnas) ──────────────────────────────────────────────────
// 2026-09-18 — petición real: "quiero que en el explorador los grupos se
// vean más chicos". Antes 4 columnas; con 5 cada tarjeta ocupa menos
// espacio — todo lo demás (imagen, texto, badges) ya usa GRID_W/GRID_IMG
// calculados, así que se achica solo, sin tocar tamaños fijos.

const GRID_COLS = 5;
const GRID_GAP  = 6;
const GRID_W    = (width - H_PAD * 2 - GRID_GAP * (GRID_COLS - 1)) / GRID_COLS;
const GRID_IMG  = Math.round(GRID_W * 0.78);

function GroupGridCard({ group, index, navigation, bidRank, isGift = false, eventCtx }: any) {
  const fade = useRef(new Animated.Value(0)).current;
  useEffect(() => {
    Animated.timing(fade, { toValue: 1, duration: 300, delay: (index % 9) * 40, useNativeDriver: true }).start();
  }, []);

  const now = Date.now();
  const isBidActive = (group.bid_amount ?? 0) > 0 && group.bid_ends_at && new Date(group.bid_ends_at).getTime() > now;
  const isPromoted  = isBidActive || (group.boost_score ?? 0) > 0;
  const badgeLabel  = isBidActive && bidRank
    ? bidRank <= 3 ? '🔥 Top 3' : bidRank <= 5 ? '🔥 Top 5' : '🔥'
    : isPromoted ? '🔥' : group.is_sponsored ? '⭐' : null;
  const badgeColor  = isBidActive ? '#AC450D' : '#7A5B20';

  return (
    <Animated.View style={[styles.gridCell, { opacity: fade }]}>
      <Surface
        style={[styles.gridCard, group.admin_highlight && styles.gridCardHighlight]}
        onPress={() => navigation.navigate('GroupDetail', {
          group, isGift,
          ...(eventCtx ? { eventId: eventCtx.eventId, eventDate: eventCtx.eventDate, eventAddress: eventCtx.eventAddress } : {}),
        })}
      >
        {/* Foto */}
        <View style={styles.gridImgBox}>
          {group.profile_image && (group.photo_status === 'approved' || !group.photo_status || group.photo_status === 'none')
            ? <Image source={{ uri: group.profile_image }} style={styles.gridImg} resizeMode="cover" />
            : <View style={[styles.gridImg, styles.gridImgPlaceholder]}>
                <Text style={{ fontSize: 18, color: COLORS.muted }}>♪</Text>
              </View>
          }
          {badgeLabel && (
            <View style={[styles.gridBadge, { backgroundColor: badgeColor }]}>
              <Text style={styles.gridBadgeText}>{badgeLabel}</Text>
            </View>
          )}
          {group.is_verified && (
            <VerifiedBadge
              size={15}
              style={{ position: 'absolute', top: 3, right: 3 }}
              tier={group.is_plus_active ? 'plus' : 'free'}
            />
          )}
        </View>
        {/* Info */}
        <View style={styles.gridInfo}>
          <Text style={styles.gridName} numberOfLines={1}>{group.name}</Text>
          <View style={styles.gridMeta}>
            <Star size={9} color={COLORS.gold} fill={COLORS.gold} />
            <Text style={styles.gridRating}>{group.rating?.toFixed(1) ?? '4.8'}</Text>
            <Text style={styles.gridDot}>·</Text>
            <Text style={styles.gridCity} numberOfLines={1}>{group.city ?? '—'}</Text>
          </View>
        </View>
      </Surface>
    </Animated.View>
  );
}

// ── Full-width group card ───────────────────────────────────────────────────

function GroupCard({ group, index, navigation, bidRank }: any) {
  const fadeAnim  = useRef(new Animated.Value(0)).current;
  const slideAnim = useRef(new Animated.Value(24)).current;

  useEffect(() => {
    Animated.parallel([
      Animated.timing(fadeAnim,  { toValue: 1, duration: 380, delay: index * 70, useNativeDriver: true }),
      Animated.timing(slideAnim, { toValue: 0, duration: 380, delay: index * 70, useNativeDriver: true }),
    ]).start();
  }, []);

  // Señales de urgencia basadas en datos reales del servidor
  const lastBookedHoursAgo = group.last_booked_at
    ? Math.floor((Date.now() - new Date(group.last_booked_at).getTime()) / 3_600_000)
    : null;
  const showLastBooked = lastBookedHoursAgo !== null && lastBookedHoursAgo < 24;
  const showUrgency    = group.is_high_demand || showLastBooked;

  return (
    <Animated.View style={{ opacity: fadeAnim, transform: [{ translateY: slideAnim }], marginBottom: 10 }}>
      <Pressable
        style={styles.card}
        onPress={() => navigation.navigate('GroupDetail', { group })}
      >
        {group.profile_image && (group.photo_status === 'approved' || !group.photo_status || group.photo_status === 'none') ? (
          <Image source={{ uri: group.profile_image }} style={styles.cardImage} />
        ) : (
          <View style={[styles.cardImage, styles.cardImagePlaceholder]}>
            <Text style={{ fontSize: 52, color: COLORS.muted }}>♪</Text>
          </View>
        )}
        <LinearGradient
          colors={['transparent', 'rgba(4,4,4,0.97)']}
          style={styles.gradient}
        />
        {((group.boost_score ?? 0) > 0 ||
          ((group.bid_amount ?? 0) > 0 && group.bid_ends_at && new Date(group.bid_ends_at).getTime() > Date.now())
        ) && (() => {
          const isBid = (group.bid_amount ?? 0) > 0 && group.bid_ends_at && new Date(group.bid_ends_at).getTime() > Date.now();
          let label = '🔥 Promocionado';
          let extra = {};
          if (isBid && bidRank) {
            if (bidRank <= 3)  { label = '🔥 Top 3';  extra = styles.boostedBadgeTop3; }
            else if (bidRank <= 5)  { label = '🔥 Top 5';  extra = styles.boostedBadgeTop5; }
            else if (bidRank <= 10) { label = '🔥 Top 10'; }
          }
          return (
            <View style={[styles.boostedBadge, extra]}>
              <Text style={styles.boostedBadgeText}>{label}</Text>
            </View>
          );
        })()}
        {(group.recent_completions ?? 0) > 0 && (
          <View style={[styles.hotBadge, ((group.boost_score ?? 0) > 0 || (group.bid_amount ?? 0) > 0) && { top: 42 }]}>
            <Text style={styles.hotBadgeText}>🔥 {group.recent_completions} este mes</Text>
          </View>
        )}
        <View style={styles.cardContent}>
          <View style={styles.cardTitleRow}>
            <Text style={styles.cardTitle} numberOfLines={1}>{group.name}</Text>
            {group.is_verified && (
              <VerifiedBadge size={18} tier={group.is_plus_active ? 'plus' : 'free'} />
            )}
          </View>
          {group.nivel && <LevelBadge nivel={group.nivel} size="sm" />}
          <View style={styles.cardMeta}>
            <View style={styles.metaItem}>
              <Star size={13} color={COLORS.gold} fill={COLORS.gold} />
              <Text style={styles.metaText}>{group.rating?.toFixed(1) ?? '4.8'}</Text>
            </View>
            <View style={styles.metaItem}>
              <MapPin size={13} color={COLORS.muted2} />
              <Text style={styles.metaText}>{group.city ?? 'Sin ciudad'}</Text>
            </View>
            {Array.isArray(group.service_cities) && group.service_cities.length > 0 && (
              <View style={styles.serviceCitiesChip}>
                <Text style={styles.serviceCitiesText} numberOfLines={1}>
                  +{group.service_cities.length} ciudad{group.service_cities.length > 1 ? 'es' : ''}
                </Text>
              </View>
            )}
          </View>

          {/* ── Señales de urgencia (solo si hay datos reales) ── */}
          {showUrgency && (
            <View style={styles.urgencyRow}>
              {group.is_high_demand && (
                <View style={styles.urgencyChipRed}>
                  <Text style={styles.urgencyChipText}>🔥 Alta demanda</Text>
                </View>
              )}
              {showLastBooked && (
                <View style={styles.urgencyChipAmber}>
                  <Text style={styles.urgencyChipText}>
                    ✅ {lastBookedHoursAgo === 0 ? 'Reservado hace menos de 1 h' : `Reservado hace ${lastBookedHoursAgo} h`}
                  </Text>
                </View>
              )}
            </View>
          )}

          <View style={styles.cardVerPerfilRow}>
            <View style={styles.cardVerPerfilBtn}>
              <Text style={styles.cardVerPerfilText}>Ver perfil →</Text>
            </View>
          </View>
        </View>
      </Pressable>
    </Animated.View>
  );
}

// ── Styles ──────────────────────────────────────────────────────────────────

const styles = StyleSheet.create({
  ambient: { position: 'absolute', top: 0, left: 0, right: 0, height: 294 },
  focusLight: { position: 'absolute', top: 0, left: 0, right: 0, bottom: 0, borderWidth: 1, borderColor: '#46C891', borderRadius: 11 },
  portraitRim: { position: 'absolute', top: 0, left: 0, right: 0, bottom: 0, borderWidth: 1, borderRadius: 13, borderColor: 'rgba(255,255,255,0.15)' },
  rimMint: { borderColor: 'rgba(77,209,156,0.46)', borderTopColor: '#87F1C9', borderBottomColor: 'rgba(77,209,156,0.29)' },
  rimGold: { borderColor: 'rgba(240,192,101,0.60)', borderTopColor: '#FFE4AE', borderBottomColor: 'rgba(240,192,101,0.36)' },
  container: { flex: 1, backgroundColor: COLORS.bg },

  eventCtxBanner: {
    backgroundColor: 'rgba(0,230,118,0.08)', borderWidth: 1, borderColor: 'rgba(0,230,118,0.25)',
    borderRadius: RADIUS.lg, padding: 12, marginHorizontal: H_PAD, marginBottom: 14, gap: 8,
  },
  eventCtxBannerText: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.green, lineHeight: 18 },
  eventCtxChipRow: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between' },
  eventCtxCategoryChip: {
    fontFamily: FONTS.bodySemiBold, fontSize: 12, color: COLORS.text,
    backgroundColor: COLORS.card2, borderRadius: RADIUS.full, paddingHorizontal: 10, paddingVertical: 4,
  },
  eventCtxClear: { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, textDecorationLine: 'underline' },

  // Header
  header: {
    flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center',
    paddingHorizontal: H_PAD, paddingTop: 6, paddingBottom: 6,
  },
  // Petición real (2026-09-03): "lo de Daricefy sí déjalo, pero un poco
  // más chico" — bajado de 22 a 18.
  subGreeting: { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2, marginTop: 2 },
  headerActions: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  iconBtn: { borderTopColor: '#35433E',
    width: 38, height: 38, borderRadius: 10,
    backgroundColor: '#111714', borderWidth: 1, borderColor: '#293530',
    alignItems: 'center', justifyContent: 'center',
  },
  notifDot: {
    position: 'absolute', top: 5, right: 5,
    minWidth: 16, height: 16, borderRadius: 8,
    backgroundColor: '#58F4AE', borderWidth: 1.5, borderColor: COLORS.bg,
    alignItems: 'center', justifyContent: 'center', paddingHorizontal: 3,
  },
  notifDotText: { fontFamily: FONTS.bodySemiBold, fontSize: 9, color: COLORS.bg },
  avatarBtn: {
    width: 38, height: 38, borderRadius: 19,
    backgroundColor: COLORS.greenMuted, borderWidth: 1.5, borderColor: COLORS.green,
    alignItems: 'center', justifyContent: 'center',
  },
  avatarLetter: { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.green },

  // Live banner
  liveBanner: {
    flexDirection: 'row', alignItems: 'center', gap: 12,
    marginHorizontal: H_PAD, marginBottom: 12,
    backgroundColor: COLORS.card, borderRadius: RADIUS.xl,
    borderWidth: 1.5, borderColor: '#327C57',
    padding: 14, overflow: 'hidden',
  },
  liveDot: { width: 9, height: 9, borderRadius: 5, backgroundColor: COLORS.red },
  liveBannerTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.green, marginBottom: 2 },
  liveBannerGroup: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.text },
  liveBannerBtn: {
    flexDirection: 'row', alignItems: 'center', gap: 4,
    backgroundColor: COLORS.green, borderRadius: RADIUS.md,
    paddingHorizontal: 12, paddingVertical: 8,
  },
  liveBannerBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 12, color: COLORS.bg },

  // Pending payment banner
  payBanner: {
    flexDirection: 'row', alignItems: 'center', gap: 12,
    marginHorizontal: H_PAD, marginBottom: 12,
    backgroundColor: COLORS.card, borderRadius: RADIUS.xl,
    borderWidth: 1.5, borderColor: '#895523',
    padding: 14, overflow: 'hidden',
  },
  payBannerIcon: { fontSize: 22 },
  payBannerTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.orange, marginBottom: 2 },
  payBannerGroup: { fontFamily: FONTS.bodyMedium, fontSize: 12, color: '#C1CBC7' },
  payBannerBtn: {
    backgroundColor: COLORS.orange, borderRadius: RADIUS.md,
    paddingHorizontal: 14, paddingVertical: 8,
  },
  payBannerBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 12, color: '#000' },

  // Quote banner
  quoteBanner: {
    flexDirection: 'row', alignItems: 'center', gap: 12,
    marginHorizontal: H_PAD, marginBottom: 10,
    borderRadius: RADIUS.xl, overflow: 'hidden',
    borderWidth: 1, borderColor: 'rgba(66,133,244,0.35)',
    paddingHorizontal: 16, paddingVertical: 12,
  },
  quoteBannerIcon:    { fontSize: 22 },
  quoteBannerTitle:   { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: '#90BBFF' },
  quoteBannerGroup:   { fontFamily: FONTS.body, fontSize: 11, color: '#C1CBC7', marginTop: 1 },
  quoteBannerBtn: {
    paddingHorizontal: 10, paddingVertical: 6,
    borderRadius: RADIUS.md, backgroundColor: 'rgba(66,133,244,0.18)',
  },
  quoteBannerBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 12, color: '#90BBFF' },

  // My open requests banner
  myRequestBanner: {
    flexDirection: 'row', alignItems: 'center', gap: 12,
    marginHorizontal: H_PAD, marginBottom: 10,
    borderRadius: RADIUS.xl, overflow: 'hidden',
    borderWidth: 1.5, borderColor: '#85422B',
    paddingHorizontal: 16, paddingVertical: 12,
  },
  myRequestBannerIcon:  { fontSize: 22 },
  myRequestBannerTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: '#FF6B35', marginBottom: 2 },
  myRequestBannerSub:   { fontFamily: FONTS.body, fontSize: 11, color: '#C1CBC7' },
  myRequestBannerBtn: {
    paddingHorizontal: 10, paddingVertical: 6,
    borderRadius: RADIUS.md, backgroundColor: 'rgba(255,107,53,0.18)',
  },
  myRequestBannerBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 12, color: '#FF6B35' },

  // Solicitar ahora banner
  // ── Botón Propuestas (hero) ──
  expressCtaBtn: {
    flexDirection: 'row', alignItems: 'center', gap: 10,
    marginHorizontal: H_PAD, marginBottom: 10,
    backgroundColor: 'rgba(0,230,118,0.11)',
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.45)',
    borderRadius: RADIUS.lg,
    paddingHorizontal: 14, paddingVertical: 12,
  },
  expressCtaIcon: {
    width: 38, height: 38, borderRadius: 12,
    backgroundColor: COLORS.greenMuted,
    borderWidth: 1, borderColor: COLORS.green,
    alignItems: 'center', justifyContent: 'center',
    flexShrink: 0,
  },
  expressCtaTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text, flex: 1 },
  expressCtaSub:   { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted2, marginTop: 2 },

  // ── Botón Mapa ──
  groupsMapBanner: {
    flexDirection: 'row', alignItems: 'center', gap: 12,
    marginHorizontal: H_PAD, marginBottom: 12,
    backgroundColor: COLORS.card,
    borderWidth: 1, borderColor: COLORS.border,
    borderRadius: 18, padding: 13,
    elevation: 2,
    shadowColor: '#000', shadowOffset: { width: 0, height: 1 }, shadowOpacity: 0.06, shadowRadius: 4,
  },
  groupsMapIconBox: {
    width: 40, height: 40, borderRadius: 12,
    backgroundColor: 'rgba(66,133,244,0.12)',
    borderWidth: 1, borderColor: 'rgba(66,133,244,0.25)',
    alignItems: 'center', justifyContent: 'center',
  },
  groupsMapTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text },
  groupsMapSub:   { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted, marginTop: 2 },
  groupsMapArrow: { fontFamily: FONTS.title, fontSize: 24, color: COLORS.muted },

  // Search
  searchRow: {
    flexDirection: 'row', alignItems: 'center', gap: 10,
    marginBottom: 10,
  },
  searchWrapper: { borderTopColor: '#35433E',
    flex: 1, flexDirection: 'row', alignItems: 'center',
    backgroundColor: '#111714', borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: '#293530', paddingHorizontal: 14,
  },
  searchInput: {
    flex: 1, paddingVertical: 13,
    fontFamily: FONTS.body, fontSize: 14, color: '#F1F6F4',
  },
  locationBtn: { borderTopColor: '#35433E',
    width: 46, height: 46, borderRadius: RADIUS.md,
    backgroundColor: '#111714', borderWidth: 1, borderColor: '#293530',
    alignItems: 'center', justifyContent: 'center',
  },
  locationBtnActive: { borderTopColor: '#46CB90', borderColor: '#288963', backgroundColor: '#103426' },
  nearbyChip: {
    flexDirection: 'row', alignItems: 'center', gap: 6,
    marginBottom: 10,
    backgroundColor: COLORS.greenMuted, borderRadius: RADIUS.full,
    borderWidth: 1, borderColor: COLORS.green,
    paddingHorizontal: 14, paddingVertical: 7, alignSelf: 'flex-start',
  },
  nearbyText: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.green, flex: 1 },

  // 🎁 Regalar evento / modo regalo
  giftEntry: {
    flexDirection: 'row', alignItems: 'center', gap: 12,
    marginHorizontal: H_PAD, marginBottom: 14,
    backgroundColor: 'rgba(0,230,118,0.06)', borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.25)',
    paddingHorizontal: 16, paddingVertical: 13,
  },
  giftEntryEmoji: { fontSize: 22 },
  giftEntryTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.text },
  giftEntrySub:   { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, marginTop: 1, flexShrink: 1 },
  giftEntrySubRow:    { flexDirection: 'row', alignItems: 'center', gap: 5, marginTop: 1 },
  giftEntryGiftEmoji: { fontSize: 14 },

  // ── ✨ Arma mi fiesta — entrada principal ──
  // Mismos tokens que las tarjetas de acción de abajo (card, RADIUS.lg,
  // border, H_PAD) pero en banda horizontal y con el acento verde de la app,
  // para que lea como función destacada sin inventar otro sistema visual.
  // Sin minHeight: lo define el contenido, así escala con Dynamic Type.
  partyCta: {
    flexDirection: 'row', alignItems: 'center', gap: 12,
    marginHorizontal: H_PAD, marginBottom: 14,
    backgroundColor: 'rgba(0,230,118,0.07)', borderRadius: RADIUS.lg,
    borderWidth: 1.2, borderColor: 'rgba(0,230,118,0.45)',
    paddingHorizontal: 14, paddingVertical: 13,
  },
  partyCtaIcon: {
    width: 40, height: 40, borderRadius: RADIUS.md,
    backgroundColor: COLORS.greenMuted,
    alignItems: 'center', justifyContent: 'center',
  },
  partyCtaBody: { flex: 1 },
  partyCtaTitleRow: { flexDirection: 'row', alignItems: 'center', gap: 8, flexWrap: 'wrap' },
  partyCtaTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.text },
  partyCtaChip: {
    backgroundColor: COLORS.greenMuted, borderRadius: RADIUS.full,
    paddingHorizontal: 7, paddingVertical: 2,
  },
  partyCtaChipTx: { fontFamily: FONTS.bodySemiBold, fontSize: 9, color: COLORS.green, letterSpacing: 1 },
  partyCtaSub: {
    fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.muted2,
    marginTop: 3, lineHeight: 15,
  },

  // ── ⚡/🌎 Tarjetas de acción (Express + Otra ciudad) ──
  actionRow: { flexDirection: 'row', gap: 10, marginHorizontal: H_PAD, marginBottom: 14 },
  actionCard: { overflow: 'hidden',
    flex: 1, backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border, padding: 14, minHeight: 96,
  },
  actionCardExpress: { borderTopColor: '#635438', borderColor: '#493F2D', backgroundColor: 'rgba(255,255,255,0.03)' },
  actionCardCity:    { borderTopColor: '#366550', borderColor: '#25483B', backgroundColor: 'rgba(255,255,255,0.03)' },
  actionCardPressed: { opacity: 0.6, transform: [{ scale: 0.98 }] },
  actionCardTop: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', marginBottom: 10, minHeight: 22 },
  actionTitleRow: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', gap: 6, marginBottom: 6, minHeight: 22 },
  actionCta: { flexDirection: 'row', alignItems: 'center', gap: 3, marginTop: 6 },
  actionCtaTx: { fontFamily: FONTS.bodySemiBold, fontSize: 12, color: '#DDF6E9' },
  actionChipGold: {
    flexDirection: 'row', alignItems: 'center', gap: 4,
    backgroundColor: '#463718', borderRadius: RADIUS.full,
    paddingHorizontal: width < 350 ? 5 : 8, paddingVertical: 3,
  },
  actionChipGoldTx: { fontFamily: FONTS.bodySemiBold, fontSize: 9, color: '#FFDC88', letterSpacing: 1 },
  actionEmoji:      { lineHeight: 27, fontSize: 20 },
  actionTitle: { flexShrink: 1, letterSpacing: -0.28, fontFamily: FONTS.bodySemiBold, fontSize: width < 350 ? 13.5 : 15, color: '#FAFCFB' },
  actionSub:   { fontFamily: FONTS.body, fontSize: 11.5, color: '#B0B9B5', marginTop: 2, lineHeight: 15 },
  giftBanner: {
    flexDirection: 'row', alignItems: 'center', gap: 12,
    marginHorizontal: H_PAD, marginBottom: 14,
    backgroundColor: '#0F251D', borderRadius: RADIUS.lg,
    borderWidth: 1.5, borderColor: '#275A43',
    paddingHorizontal: 16, paddingVertical: 12,
  },
  giftBannerTitle:  { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.green },
  giftBannerSub:    { fontFamily: FONTS.body, fontSize: 11.5, color: '#B1C8BC', marginTop: 1 },
  giftBannerAction: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.green },

  // 🎁 Selector de ciudad
  citySelBackdrop: { flex: 1, backgroundColor: 'rgba(0,0,0,0.55)' },
  citySelSheet: { borderTopColor: '#35433E',
    position: 'absolute', left: 0, right: 0, bottom: 0,
    backgroundColor: '#111714', borderTopLeftRadius: 22, borderTopRightRadius: 22,
    borderWidth: 1, borderColor: '#293530',
    paddingHorizontal: SPACING.xl, paddingTop: 18, paddingBottom: 34,
  },
  citySelHead:  { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between' },
  citySelTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 17, color: COLORS.text, flex: 1 },
  citySelHint:  { fontFamily: FONTS.body, fontSize: 13, color: '#ADBCB5', marginTop: 4, marginBottom: 12 },
  countryTabs:  { flexDirection: 'row', gap: 8, marginBottom: 6 },
  countryTab: { borderTopColor: '#35433E',
    flex: 1, alignItems: 'center', paddingVertical: 10, borderRadius: RADIUS.md,
    backgroundColor: '#111714', borderWidth: 1, borderColor: '#293530',
  },
  countryTabActive: { borderTopColor: '#4ABC83', backgroundColor: '#0D3022', borderColor: '#2A9865' },
  countryTabText:       { fontFamily: FONTS.bodyMedium, fontSize: 14, color: COLORS.muted2 },
  countryTabTextActive: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.green },
  cityRow: {
    flexDirection: 'row', alignItems: 'center', gap: 10,
    paddingVertical: 13, borderBottomWidth: 1, borderBottomColor: COLORS.border,
  },
  cityRowText: { fontFamily: FONTS.bodyMedium, fontSize: 15, color: COLORS.text },

  listContent: { paddingHorizontal: H_PAD, paddingBottom: 32 },

  // Promo banner — imagen dominante con texto sobrepuesto
  promoBanner: { boxShadow: '0px 5px 14px rgba(0,0,0,0.26)', borderTopColor: '#9A916F',
    borderRadius: RADIUS.xl, overflow: 'hidden',
    borderWidth: 1, borderColor: '#564F40', marginBottom: 20,
  },
  promoBannerInner: { height: 132, position: 'relative' },
  promoBannerMute: {
    position: 'absolute', top: 8, right: 8,
    width: 30, height: 30, borderRadius: 15,
    alignItems: 'center', justifyContent: 'center',
    backgroundColor: 'rgba(5,12,10,0.74)',
    borderWidth: 1, borderColor: 'rgba(255,255,255,0.15)',
  },
  promoBannerBg: {
    position: 'absolute', top: 0, left: 0, right: 0, bottom: 0,
    width: '100%', height: '100%',
  },
  promoBannerGrad: {
    position: 'absolute', top: 0, left: 0, right: 0, bottom: 0,
  },
  promoBannerTagChip: {
    position: 'absolute', top: 8, left: 8,
    backgroundColor: 'rgba(7,13,12,0.78)',
    borderRadius: RADIUS.full, paddingHorizontal: 7, paddingVertical: 3,
    borderWidth: 1, borderColor: 'rgba(255,255,255,0.32)',
  },
  promoBannerTagText: {
    fontFamily: FONTS.bodySemiBold, fontSize: 8,
    color: '#F8F9F8', letterSpacing: 1.15,
  },
  promoBannerOverlay: {
    position: 'absolute', bottom: 0, left: 0, right: 0,
    flexDirection: 'row', alignItems: 'flex-end', gap: 8,
    paddingHorizontal: SPACING.md, paddingBottom: 11,
  },
  promoBannerTitle: { letterSpacing: -0.2,
    fontFamily: FONTS.bodySemiBold, fontSize: 13.5, color: '#fff', marginBottom: 2,
    textShadowColor: 'rgba(0,0,0,0.6)', textShadowOffset: { width: 0, height: 1 }, textShadowRadius: 4,
  },
  promoBannerSub: {
    fontFamily: FONTS.body, fontSize: 11, color: '#DBE2DF',
    textShadowColor: 'rgba(0,0,0,0.5)', textShadowOffset: { width: 0, height: 1 }, textShadowRadius: 3,
  },
  promoBannerBtn: { overflow: 'hidden',
    paddingHorizontal: 8, paddingVertical: 4,
    borderRadius: RADIUS.sm, backgroundColor: COLORS.green, flexShrink: 0,
  },
  promoBannerBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 10.5, color: '#062419' },

  // Sections
  sectionRow: {
    flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', marginBottom: 12,
  },
  sectionRowLeft: { flexDirection: 'row', alignItems: 'center', gap: 6 },
  sectionLabel: { letterSpacing: -0.25, fontFamily: FONTS.bodySemiBold, fontSize: 15, color: '#F0F6F2' },
  sectionCount: { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2 },

  // Event type quick actions
  eventTypeList: { gap: 10, paddingRight: H_PAD },
  eventTypeChip: {
    alignItems: 'center', gap: 6,
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
    borderRadius: RADIUS.lg, paddingHorizontal: 14, paddingVertical: 10,
  },
  eventTypeEmoji: { fontSize: 22 },
  eventTypeLabel: { fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.muted2 },

  // Featured horizontal
  featuredList: { gap: 12, paddingLeft: H_PAD, paddingRight: H_PAD },
  featCard: {
    width: FEAT_W, height: FEAT_H,
    borderRadius: RADIUS.xl, overflow: 'hidden', position: 'relative',
    backgroundColor: COLORS.card2, borderWidth: 1, borderColor: COLORS.border,
  },
  featImage: { ...StyleSheet.absoluteFill, width: '100%', height: '100%' },
  featImagePlaceholder: { backgroundColor: COLORS.card2, alignItems: 'center', justifyContent: 'center' },
  featGradient: { position: 'absolute', left: 0, right: 0, bottom: 0, height: '80%' },
  featBadgePill: {
    position: 'absolute', top: 8, left: 8,
    borderRadius: RADIUS.full, paddingHorizontal: 8, paddingVertical: 3,
  },
  featBadgePillTx: { fontFamily: FONTS.bodySemiBold, fontSize: 8, color: '#000', letterSpacing: 0.6 },

  // ── Mini baraja (3 columnas: Destacados · Recomendados · Destacados) ──
  deckRow: { flexDirection: 'row', justifyContent: 'center', gap: 10, paddingHorizontal: H_PAD, marginBottom: 24 },
  deckLabelChip: {
    alignSelf: 'center', maxWidth: '100%', marginBottom: 11,
    paddingHorizontal: width < 350 ? 5 : 8, paddingVertical: 4.5,
    borderRadius: RADIUS.full, borderWidth: 1,
  },
  deckLabel: { fontFamily: FONTS.bodySemiBold, fontSize: 9.5, letterSpacing: 0.1, textAlign: 'center' },
  deckHandle: { alignItems: 'center', justifyContent: 'center', width: 17, height: 17, borderRadius: 9,
    backgroundColor: 'rgba(8,12,11,0.78)', borderWidth: 0.7, borderColor: 'rgba(255,255,255,0.30)' },
  deckArrow: {
    position: 'absolute', top: 0, bottom: 0, width: 22,
    alignItems: 'center', justifyContent: 'center', zIndex: 5,
  },
  deckCard: { boxShadow: '0px 4px 9px rgba(0,0,0,0.30)',
    borderRadius: RADIUS.lg, overflow: 'hidden', position: 'relative',
    backgroundColor: '#181C1A', borderWidth: 1, borderColor: '#332E27',
  },
  // 💎 Destacado: marco dorado con brillo — se nota que es el premium
  deckCardDest: { boxShadow: '0px 3px 10px rgba(228,173,77,0.14)',
    borderWidth: 1.5, borderColor: 'rgba(230,194,90,0.85)',
    shadowColor: '#E6C25A', shadowOpacity: 0.45, shadowRadius: 10,
    shadowOffset: { width: 0, height: 3 }, elevation: 8,
  },
  deckBadge: { position: 'absolute', top: 5, left: 5, borderRadius: RADIUS.full, paddingHorizontal: 5, paddingVertical: 2 },
  deckBadgeTx: { fontFamily: FONTS.bodySemiBold, fontSize: 6.5, color: '#000', letterSpacing: 0.4 },
  deckPopEmoji: {
    position: 'absolute', top: 4, left: 5, fontSize: 13,
    textShadowColor: 'rgba(0,0,0,0.8)', textShadowOffset: { width: 0, height: 1 }, textShadowRadius: 3,
  },
  deckOverlay: { position: 'absolute', left: 0, right: 0, bottom: 0, paddingHorizontal: 6, paddingBottom: 6, paddingTop: 14 },
  deckName: { letterSpacing: -0.12, fontFamily: FONTS.bodySemiBold, fontSize: 10.25, color: '#fff', lineHeight: 12,
    textShadowColor: 'rgba(0,0,0,0.7)', textShadowOffset: { width: 0, height: 1 }, textShadowRadius: 3 },
  deckMeta: { flexDirection: 'row', alignItems: 'center', gap: 2, marginTop: 1 },
  deckRating: { fontFamily: FONTS.bodySemiBold, fontSize: 8.5, color: '#FFE1A0' },
  featOverlay: { position: 'absolute', left: 0, right: 0, bottom: 0, paddingHorizontal: 11, paddingBottom: 11, paddingTop: 20 },
  featSponsored: {
    position: 'absolute', top: 4, left: 4,
    backgroundColor: '#C9A84C', paddingHorizontal: 5, paddingVertical: 2,
    borderRadius: RADIUS.full,
  },
  featSponsoredText: { fontFamily: FONTS.bodySemiBold, fontSize: 8, color: '#000' },
  featBoosted: {
    position: 'absolute', top: 4, left: 4,
    backgroundColor: '#7C3AED', paddingHorizontal: 5, paddingVertical: 2,
    borderRadius: RADIUS.full,
  },
  featBoostedText: { fontFamily: FONTS.bodySemiBold, fontSize: 8, color: '#fff' },
  featMockBadge: {
    position: 'absolute', top: 4, left: 4,
    backgroundColor: 'rgba(0,0,0,0.55)', paddingHorizontal: 5, paddingVertical: 2,
    borderRadius: RADIUS.full,
  },
  featMockBadgeText: { fontFamily: FONTS.bodySemiBold, fontSize: 8, color: '#fff' },
  featContent: { padding: 5 },
  featNameRow: { flexDirection: 'row', alignItems: 'center', gap: 4, marginBottom: 3 },
  featVerifiedBadge: {
    width: 12, height: 12, borderRadius: 6,
    backgroundColor: 'rgba(66,133,244,0.25)',
    borderWidth: 1, borderColor: 'rgba(66,133,244,0.5)',
    alignItems: 'center', justifyContent: 'center',
    flexShrink: 0,
  },
  featGenre: {
    alignSelf: 'flex-start',
    backgroundColor: COLORS.greenMuted, paddingHorizontal: 5, paddingVertical: 1,
    borderRadius: RADIUS.full, marginBottom: 2,
  },
  featGenreText: { fontFamily: FONTS.bodyMedium, fontSize: 8, color: COLORS.green },
  featName: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: '#fff', lineHeight: 17, flex: 1,
    textShadowColor: 'rgba(0,0,0,0.6)', textShadowOffset: { width: 0, height: 1 }, textShadowRadius: 4 },
  featMeta: { flexDirection: 'row', alignItems: 'center', gap: 3 },
  featRating: { fontFamily: FONTS.bodySemiBold, fontSize: 11, color: COLORS.gold },
  featDot: { fontFamily: FONTS.body, fontSize: 11, color: 'rgba(255,255,255,0.6)' },
  featCity: { fontFamily: FONTS.body, fontSize: 10.5, color: 'rgba(255,255,255,0.8)', flex: 1 },
  featPrice:       { fontFamily: FONTS.bodySemiBold, fontSize: 9, color: COLORS.green, marginTop: 2 },
  featPriceStrike: { textDecorationLine: 'line-through', color: COLORS.muted, fontSize: 8, marginTop: 1 },
  featPriceSurge:  { color: '#FF6D00', marginTop: 0 },

  // Category chips
  genreList: { gap: 8, flexDirection: 'row', paddingRight: H_PAD },
  genreChip: { borderTopColor: '#35433E',
    paddingHorizontal: 16, paddingVertical: 8, borderRadius: RADIUS.full,
    backgroundColor: '#111714', borderWidth: 1, borderColor: '#293530',
  },
  genreChipActive: { borderTopColor: '#4ABC83', backgroundColor: '#0D3022', borderColor: '#2A9865' },
  genreText: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: '#B4BFBA' },
  genreTextActive: { fontFamily: FONTS.bodySemiBold, color: '#6AF5AE' },
  subFilterLabel: {
    fontFamily: FONTS.body, fontSize: 12, color: '#ACBAB4',
    marginBottom: 6, marginLeft: 2,
  },
  subFilterChip: { borderTopColor: '#35433E',
    paddingHorizontal: 13, paddingVertical: 7, borderRadius: RADIUS.full,
    backgroundColor: '#111714', borderWidth: 1, borderColor: '#293530',
  },

  // Groups header
  groupsHeader: { flexDirection: 'row', alignItems: 'center', gap: 10, marginBottom: 14 },
  countChip: { borderTopColor: '#35433E',
    backgroundColor: '#111714', borderRadius: RADIUS.full,
    borderWidth: 1, borderColor: '#293530',
    paddingHorizontal: 10, paddingVertical: 3,
  },
  countChipText: { fontFamily: FONTS.bodyMedium, fontSize: 12, color: '#C5D8CD' },

  // Grid 4 columnas
  gridRow:  { flexDirection: 'row', gap: GRID_GAP, marginBottom: GRID_GAP },
  gridCell: { width: GRID_W },
  gridCard: {
    width: GRID_W, borderRadius: 11, overflow: 'hidden',
    backgroundColor: '#141917', borderWidth: 1, borderColor: '#2E3733',
  },
  // ✨ sql/665 — "brillo de marco" manual (interruptor de admin, nada que
  // ver con patrocinio/boost). Petición real: "el puro marco" — mismo
  // criterio visual que deckCardDest (marco + resplandor), solo el borde.
  gridCardHighlight: {
    borderWidth: 1.5, borderColor: 'rgba(0,230,118,0.85)',
    shadowColor: COLORS.green, shadowOpacity: 0.55, shadowRadius: 8,
    shadowOffset: { width: 0, height: 0 }, elevation: 8,
  },
  gridImgBox:         { width: GRID_W, height: GRID_IMG, position: 'relative' },
  gridImg:            { width: '100%', height: '100%' },
  gridImgPlaceholder: { backgroundColor: '#1D2924', alignItems: 'center', justifyContent: 'center' },
  gridBadge: { borderColor: 'rgba(255,229,179,0.52)', borderWidth: 0.5,
    position: 'absolute', top: 3, left: 3,
    paddingHorizontal: width < 350 ? 1.5 : 3, paddingVertical: 1, borderRadius: RADIUS.full,
  },
  gridBadgeText: { fontFamily: FONTS.bodySemiBold, fontSize: width < 350 ? 6.75 : 7, color: '#FFF8E8' },
  gridVerified: {
    position: 'absolute', top: 3, right: 3,
    width: 13, height: 13, borderRadius: 7,
    backgroundColor: 'rgba(66,133,244,0.3)', borderWidth: 1, borderColor: 'rgba(66,133,244,0.6)',
    alignItems: 'center', justifyContent: 'center',
  },
  gridInfo:   { padding: 4 },
  gridName:   { letterSpacing: -0.12, fontFamily: FONTS.bodySemiBold, fontSize: 10, color: '#F6F8F7', marginBottom: 1 },
  gridMeta:   { flexDirection: 'row', alignItems: 'center', gap: 2, flexWrap: 'nowrap' },
  gridRating: { fontFamily: FONTS.bodyMedium, fontSize: 8, color: '#F3D492' },
  gridDot:    { fontFamily: FONTS.body, fontSize: 8, color: COLORS.muted },
  gridCity:   { fontFamily: FONTS.body, fontSize: 8, color: '#B3BDB9', flex: 1 },
  gridPrice:  { fontFamily: FONTS.bodyMedium, fontSize: 8, color: COLORS.green, marginTop: 1 },

  // Card
  card: {
    width: CARD_W, height: 185,
    borderRadius: RADIUS.xl, overflow: 'hidden',
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
  },
  cardImage: { width: '100%', height: '100%', position: 'absolute' },
  cardImagePlaceholder: { backgroundColor: COLORS.card2, alignItems: 'center', justifyContent: 'center' },
  gradient: { position: 'absolute', left: 0, right: 0, bottom: 0, height: '70%' },
  verifiedBadge: {
    position: 'absolute', top: 10, right: 10,
    backgroundColor: 'rgba(66,133,244,0.85)',
    paddingHorizontal: 8, paddingVertical: 3, borderRadius: RADIUS.full,
  },
  verifiedText: { fontFamily: FONTS.bodyMedium, fontSize: 10, color: '#fff' },
  cardContent: { position: 'absolute', bottom: 0, left: 0, right: 0, padding: 12 },
  genreTag: {
    alignSelf: 'flex-start',
    backgroundColor: COLORS.greenMuted, paddingHorizontal: 8, paddingVertical: 2,
    borderRadius: RADIUS.full, marginBottom: 4,
  },
  genreTagText: { fontFamily: FONTS.bodyMedium, fontSize: 10, color: COLORS.green },
  cardTitleRow: { flexDirection: 'row', alignItems: 'center', gap: 5, marginBottom: 4 },
  cardVerifiedBadge: {
    width: 16, height: 16, borderRadius: 8,
    backgroundColor: 'rgba(66,133,244,0.25)',
    borderWidth: 1, borderColor: 'rgba(66,133,244,0.5)',
    alignItems: 'center', justifyContent: 'center', flexShrink: 0,
  },
  cardTitle: { fontFamily: FONTS.title, fontSize: 17, color: COLORS.text, flex: 1 },
  cardMeta: { flexDirection: 'row', alignItems: 'center', gap: 8, flexWrap: 'wrap' },
  metaItem: { flexDirection: 'row', alignItems: 'center', gap: 4 },
  metaText: { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2 },
  serviceCitiesChip: {
    backgroundColor: 'rgba(0,230,118,0.10)',
    borderRadius: 6,
    paddingHorizontal: 6,
    paddingVertical: 2,
  },
  serviceCitiesText: {
    fontFamily: FONTS.bodyMedium,
    fontSize: 11,
    color: COLORS.green,
  },
  priceTag: {
    marginLeft: 'auto' as any,
    backgroundColor: COLORS.greenMuted, paddingHorizontal: 10, paddingVertical: 4,
    borderRadius: RADIUS.full,
  },
  priceText: { fontFamily: FONTS.bodySemiBold, fontSize: 12, color: COLORS.green },
  boostedBadge: {
    position: 'absolute', top: 12, left: 12,
    backgroundColor: '#7C3AED',
    paddingHorizontal: 10, paddingVertical: 4, borderRadius: RADIUS.full,
  },
  boostedBadgeTop3: { backgroundColor: '#DC2626' },
  boostedBadgeTop5: { backgroundColor: '#EA580C' },
  boostedBadgeText: { fontFamily: FONTS.bodyMedium, fontSize: 11, color: '#fff' },
  hotBadge: {
    position: 'absolute', top: 12, left: 12,
    backgroundColor: 'rgba(255,80,0,0.85)',
    paddingHorizontal: 9, paddingVertical: 3,
    borderRadius: RADIUS.full,
  },
  hotBadgeText: { fontFamily: FONTS.bodyMedium, fontSize: 10, color: '#fff' },
  // Urgency signals
  urgencyRow: { flexDirection: 'row', flexWrap: 'wrap', gap: 6, marginTop: 8, marginBottom: 2 },
  urgencyChipRed: {
    flexDirection: 'row', alignItems: 'center',
    backgroundColor: 'rgba(239,68,68,0.12)',
    borderWidth: 1, borderColor: 'rgba(239,68,68,0.35)',
    borderRadius: RADIUS.full,
    paddingHorizontal: 10, paddingVertical: 4,
  },
  urgencyChipAmber: {
    flexDirection: 'row', alignItems: 'center',
    backgroundColor: 'rgba(245,158,11,0.12)',
    borderWidth: 1, borderColor: 'rgba(245,158,11,0.35)',
    borderRadius: RADIUS.full,
    paddingHorizontal: 10, paddingVertical: 4,
  },
  urgencyChipText: { fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.text },

  cardVerPerfilRow: { flexDirection: 'row', marginTop: 10 },
  cardVerPerfilBtn: {
    backgroundColor: 'rgba(0,230,118,0.12)',
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.35)',
    borderRadius: RADIUS.full,
    paddingHorizontal: 14, paddingVertical: 6,
  },
  cardVerPerfilText: { fontFamily: FONTS.bodyMedium, fontSize: 12, color: COLORS.green },

  // Contact modal
  contactOverlay: { flex: 1, backgroundColor: 'rgba(0,0,0,0.6)', justifyContent: 'flex-end' },
  contactSheet: {
    backgroundColor: COLORS.card2, borderTopLeftRadius: 24, borderTopRightRadius: 24,
    padding: SPACING.xl, paddingBottom: 36,
  },
  contactHandle: {
    width: 40, height: 4, borderRadius: 2, backgroundColor: COLORS.border,
    alignSelf: 'center', marginBottom: 20,
  },
  contactTitle: { fontFamily: FONTS.title, fontSize: 18, color: COLORS.text, marginBottom: 4 },
  contactSub: { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted2, marginBottom: 18 },
  contactLabel: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2, marginBottom: 6 },
  contactInput: {
    backgroundColor: COLORS.bg, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 14, paddingVertical: 12,
    fontFamily: FONTS.body, fontSize: 14, color: COLORS.text, marginBottom: 14,
  },
  contactTextArea: { height: 100, textAlignVertical: 'top', paddingTop: 12 },
  contactSendBtn: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 10,
    backgroundColor: COLORS.green, borderRadius: RADIUS.md, paddingVertical: 14, marginTop: 4,
  },
  contactSendText: { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.bg },

  // Empty
  empty: { alignItems: 'center', paddingTop: 60, paddingBottom: 40 },
  emptyEmoji: { fontSize: 42, marginBottom: 14 },
  emptyText: { fontFamily: FONTS.bodySemiBold, color: COLORS.muted2, fontSize: 16, marginBottom: 6 },
  emptySub: { fontFamily: FONTS.body, color: '#A6B5AF', fontSize: 13, textAlign: 'center', paddingHorizontal: 24 },
  interestBtn: {
    flexDirection: 'row', alignItems: 'center', gap: 8, marginTop: 18,
    backgroundColor: COLORS.green, borderRadius: RADIUS.full, paddingVertical: 11, paddingHorizontal: 22,
  },
  interestBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.bg },
  interestSentPill: {
    flexDirection: 'row', alignItems: 'center', gap: 6, marginTop: 18,
    backgroundColor: COLORS.greenMuted, borderRadius: RADIUS.full, paddingVertical: 10, paddingHorizontal: 18,
  },
  interestSentText: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.green },

  // Recent completions indicators
  featCompletions: {
    fontFamily: FONTS.body, fontSize: 10, color: COLORS.green,
    marginTop: 2, marginBottom: 1,
  },
  completionsBadge: {
    flexDirection: 'row', alignItems: 'center', gap: 4,
    marginTop: 6, alignSelf: 'flex-start',
    backgroundColor: 'rgba(0,230,118,0.08)', borderRadius: 6,
    paddingHorizontal: 7, paddingVertical: 3,
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.2)',
  },
  completionsBadgeText: {
    fontFamily: FONTS.body, fontSize: 11, color: COLORS.green,
  },

  // ── Past groups ("Reserva nuevamente") ──
  pastGroupCard: {
    width: 130, backgroundColor: COLORS.card,
    borderRadius: RADIUS.lg, borderWidth: 1, borderColor: COLORS.border,
    overflow: 'hidden',
  },
  pastGroupImg: { width: '100%', height: 80 },
  pastGroupImgPlaceholder: { backgroundColor: COLORS.card2, alignItems: 'center', justifyContent: 'center' },
  pastGroupInfo: { padding: 10, gap: 2 },
  pastGroupName: { fontFamily: FONTS.bodySemiBold, fontSize: 12, color: COLORS.text, lineHeight: 17 },
  pastGroupGenre: { fontFamily: FONTS.body, fontSize: 10, color: COLORS.green },
  pastGroupMeta: { flexDirection: 'row', alignItems: 'center', gap: 8, marginTop: 4 },
  pastGroupTimes: { fontFamily: FONTS.bodyMedium, fontSize: 10, color: COLORS.muted2 },
  pastGroupRating: { fontFamily: FONTS.bodyMedium, fontSize: 10, color: COLORS.gold },

  // Carousel dots
  carouselDots: {
    flexDirection: 'row', justifyContent: 'center', alignItems: 'center',
    gap: 6, marginTop: 10,
  },
  carouselDot: {
    width: 6, height: 6, borderRadius: 3,
    backgroundColor: '#44524D',
  },
  carouselDotActive: {
    width: 18, backgroundColor: COLORS.green,
  },

  featRecommended: {
    position: 'absolute', top: 6, left: 6,
    backgroundColor: COLORS.green,
    paddingHorizontal: 7, paddingVertical: 3,
    borderRadius: RADIUS.full,
  },
  featRecommendedText: { fontFamily: FONTS.bodySemiBold, fontSize: 9, color: '#000' },

  // ── Promo slot card (espacio sin anuncios) ──────────────────────────────
  promoSlotCard: {
    marginHorizontal: 16, marginBottom: 20,
    borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.green + '30',
    overflow: 'hidden',
  },
  promoSlotGradient: {
    padding: 18, gap: 6,
  },
  promoSlotBadge: {
    alignSelf: 'flex-start',
    backgroundColor: COLORS.green + '20',
    borderRadius: 6, borderWidth: 1, borderColor: COLORS.green + '50',
    paddingHorizontal: 8, paddingVertical: 3,
    marginBottom: 4,
  },
  promoSlotBadgeText: {
    fontFamily: FONTS.bodySemiBold, fontSize: 9,
    color: COLORS.green, letterSpacing: 1,
  },
  promoSlotTitle: {
    fontFamily: FONTS.title, fontSize: 17, color: '#fff',
  },
  promoSlotSub: {
    fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted,
  },
  promoSlotBtn: {
    marginTop: 10, alignSelf: 'flex-start',
    backgroundColor: COLORS.green, borderRadius: RADIUS.md,
    paddingHorizontal: 16, paddingVertical: 9,
  },
  promoSlotBtnText: {
    fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.bg,
  },

  // ── Demanda ciudad ─────────────────────────────────────────────────────────
  demandBanner: {
    flexDirection: 'row', alignItems: 'center', gap: 12,
    marginHorizontal: H_PAD, marginBottom: 12,
    backgroundColor: 'rgba(0,230,118,0.07)', borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.3)',
    paddingHorizontal: 14, paddingVertical: 12,
  },
  demandBannerHot: {
    backgroundColor: 'rgba(255,109,0,0.08)',
    borderColor: 'rgba(255,109,0,0.35)',
  },
  demandBannerTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.text, marginBottom: 2 },
  demandBannerSub:   { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, lineHeight: 17 },

  // ── Compact promo block (group sin ads activos, tras 3er grupo) ──────────────
  compactPromoBlock: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    marginHorizontal: H_PAD, marginBottom: 10,
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.25)',
    paddingHorizontal: 14, paddingVertical: 12,
  },
  compactPromoText: {
    fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.text, flex: 1,
  },
  compactPromoBtn: {
    backgroundColor: COLORS.green, borderRadius: RADIUS.md,
    paddingHorizontal: 12, paddingVertical: 7, marginLeft: 10,
  },
  compactPromoBtnText: {
    fontFamily: FONTS.bodySemiBold, fontSize: 12, color: COLORS.bg,
  },

  // Banner: pago fallido post-evento (50% restante declinado)
  failedChargeBanner: {
    flexDirection: 'row', alignItems: 'center', gap: 10,
    marginHorizontal: H_PAD, marginBottom: 10,
    borderRadius: RADIUS.lg, overflow: 'hidden',
    borderWidth: 1, borderColor: '#803B40',
    paddingHorizontal: 14, paddingVertical: 12,
  },
  failedChargeIcon: { fontSize: 22 },
  failedChargeTitle: {
    fontFamily: FONTS.bodySemiBold, fontSize: 14,
    color: '#EF5350', marginBottom: 2,
  },
  failedChargeGroup: {
    fontFamily: FONTS.body, fontSize: 12,
    color: COLORS.muted2, lineHeight: 17,
  },
  failedChargeBtn: {
    backgroundColor: '#EF5350', borderRadius: RADIUS.md,
    paddingHorizontal: 12, paddingVertical: 7,
  },
  failedChargeBtnText: {
    fontFamily: FONTS.bodySemiBold, fontSize: 12, color: '#fff',
  },

  // ── Chip "EXPRÉS · PARA HOY" ──────────────────────────────────────────────
  expressSectionChip: {
    flexDirection: 'row', alignItems: 'center', gap: 5,
    alignSelf: 'flex-start',
    backgroundColor: 'rgba(255,179,0,0.10)',
    borderWidth: 1, borderColor: 'rgba(255,179,0,0.35)',
    borderRadius: RADIUS.full, paddingHorizontal: 10, paddingVertical: 4,
  },
  expressSectionChipText: {
    fontFamily: FONTS.bodySemiBold, fontSize: 10,
    color: COLORS.gold, letterSpacing: 1.2,
  },

  // ── Header sección programada ─────────────────────────────────────────────
  scheduledHeader: { marginBottom: 14 },
  scheduledTag: {
    fontFamily: FONTS.bodySemiBold, fontSize: 10,
    color: '#E3C381', letterSpacing: 1.65, marginBottom: 6,
  },
  scheduledTitle: { letterSpacing: -0.27,
    fontFamily: FONTS.title, fontSize: 17,
    color: '#F3F6F4', marginBottom: 3,
  },
  scheduledSub: {
    fontFamily: FONTS.body, fontSize: 13,
    color: COLORS.gold,
    opacity: 0.75,
  },

});
