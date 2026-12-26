// ─────────────────────────────────────────────────────────────────────────────
// MapAddressPicker — selector de dirección compartido por Express
// (GuidedRequestScreen), cotizaciones (QuoteFormScreen) y "Arma tu fiesta"
// (PartyBuilderScreen).
//
// ── Por qué el mapa salía NEGRO (corregido 2026-10-11) ──────────────────────
// Este componente forzaba `provider={PROVIDER_GOOGLE}` sin mirar la
// plataforma. En iOS eso obliga a usar el SDK de Google Maps, que en el
// dispositivo del usuario no renderiza: el `MapView` quedaba sin un solo tile
// y lo que se veía era el fondo del contenedor, que además era `#000` puro.
// No era el estilo (EARTH_STYLE es azul marino CON calles) ni la región
// (DEFAULT_REGION es CDMX con delta válido).
//
// Dos sitios del proyecto ya habían llegado a la misma conclusión por su
// cuenta: AdminMapScreen usa `Platform.OS === 'android' ? PROVIDER_GOOGLE :
// undefined`, y RequestZoneMap documenta el incidente ("Lote M", 2026-07-04):
// añadir PROVIDER_GOOGLE "rompió el render del mapa en el dispositivo del
// usuario". Aquí se aplica el mismo patrón.
//
// CONSECUENCIA ACEPTADA: Apple Maps ignora `customMapStyle`, así que en iOS el
// mapa es el oscuro de Apple en vez del azul de EARTH_STYLE. `userInterfaceStyle`
// sí lo respeta. Los colores difieren entre iPhone y Android — la misma
// decisión de producto que ya se tomó en RequestZoneMap.
// ─────────────────────────────────────────────────────────────────────────────
import * as Location from 'expo-location';
import { MapPin, Navigation, PencilLine, Search, X } from 'lucide-react-native';
import React, { useCallback, useEffect, useRef, useState } from 'react';
import {
  ActivityIndicator,
  FlatList,
  Keyboard,
  Modal,
  Platform,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  View,
} from 'react-native';
import MapView, { PROVIDER_GOOGLE, Region } from 'react-native-maps';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { useTranslation } from 'react-i18next';
import { supabase } from '../../config/supabase';
import { COLORS, FONTS, RADIUS } from '../../config/theme';
import { EARTH_STYLE } from '../../constants/mapStyle';

export interface AddressResult {
  address: string;
  city: string;
  municipio: string;
  estado: string;
  /**
   * `null` cuando la dirección se escribió a mano y NO se pudo geolocalizar.
   *
   * Se amplió de `number` a `number | null` a propósito: inventar unas
   * coordenadas (el centro del mapa, la ciudad por omisión) sería hacer pasar
   * por ubicada una dirección que nadie ubicó. Es seguro para los tres
   * consumidores — PartyBuilderScreen ni las lee, y QuoteFormScreen y
   * GuidedRequestScreen ya guardan `number | null` — y para la base, donde
   * `latitude`/`longitude` son `DOUBLE PRECISION DEFAULT NULL`.
   */
  latitude: number | null;
  longitude: number | null;
}

interface Props {
  visible: boolean;
  onConfirm: (result: AddressResult) => void;
  onClose: () => void;
  initialLatitude?: number;
  initialLongitude?: number;
}

// Default center: Mexico City
const DEFAULT_REGION: Region = {
  latitude: 19.432608,
  longitude: -99.133209,
  latitudeDelta: 0.015,
  longitudeDelta: 0.015,
};

export default function MapAddressPicker({
  visible,
  onConfirm,
  onClose,
  initialLatitude,
  initialLongitude,
}: Props) {
  const { t } = useTranslation();
  const insets = useSafeAreaInsets();
  const mapRef = useRef<MapView>(null);

  // ── Disponibilidad del mapa ───────────────────────────────────────────────
  // `mapaListo` lo confirma el propio MapView con onMapReady. El temporizador
  // NO declara un fallo: sólo, pasados unos segundos sin señal, ofrece la vía
  // manual. Si el mapa termina de cargar después, onMapReady retira el aviso.
  // Así un mapa lento nunca queda marcado como roto.
  const ESPERA_AVISO_MS = 8000;
  const [avisoVisible, setAvisoVisible] = useState(false);
  const [modoManual, setModoManual] = useState(false);
  const avisoTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  // En un `ref` y no en estado: el temporizador tiene que leer el valor VIVO.
  // Con una variable de estado leería la capturada al armarse, que siempre es
  // `false`, y eso es justo el falso negativo que hay que evitar.
  const mapaListoRef = useRef(false);

  // ── Canonizar el estado ───────────────────────────────────────────────────
  //
  // POR QUÉ: `Location.reverseGeocodeAsync` devuelve el estado ABREVIADO en
  // iOS para México — "Jal." en vez de "Jalisco". Los proveedores, en cambio,
  // tienen "Jalisco" en `groups.state`. `client_suggest_party` compara con
  // igualdad exacta tras lower/trim, así que "jal." nunca empata con
  // "jalisco": 15 grupos de Jalisco quedaban FUERA de un evento en Jalisco.
  // Y como ningún proveedor tiene `service_cities`, el respaldo estatal es el
  // único camino cuando el grupo no está en el municipio exacto.
  //
  // CÓMO: contra la tabla `states` real y acotando por país, nunca con una
  // tabla de equivalencias inventada. Si la coincidencia no es ÚNICA, se
  // conserva el valor original: no se adivina.
  //
  // DEUDA CONOCIDA: este algoritmo es el MISMO que ya usa
  // src/screens/auth/LocationRequestScreen.tsx (ver su paso 6, que documenta
  // "tolerates full name, ISO code, or abbreviation"). Está duplicado porque
  // esta fase sólo autoriza este archivo; lo natural sería extraerlo a
  // src/utils/ y que las dos pantallas lo compartan.
  const limpiar = (s: string) =>
    s.toLowerCase().trim().replace(/[^a-z0-9áéíóúüñ]/gi, '').toLowerCase();

  // Caché por código de país: arrastrar el mapa dispara muchos geocodificados
  // y no hay que reconsultar el catálogo en cada uno.
  const estadosPorPais = useRef<Record<string, { name: string; code: string }[]>>({});

  const estadosDe = useCallback(async (iso: string) => {
    const cache = estadosPorPais.current[iso];
    if (cache) return cache;

    // `countries` tiene filas DUPLICADAS por país (México ×2, España ×2), y
    // sólo una lleva los estados — el mismo motivo por el que sql/685 usa
    // LIMIT 1. Se busca por CÓDIGO ISO y activo, no por nombre, y se queda la
    // fila que sí tiene catálogo.
    const { data: paises } = await supabase
      .from('countries')
      .select('id')
      .eq('code', iso)
      .eq('is_active', true);

    for (const p of paises ?? []) {
      const { data: sts } = await supabase
        .from('states')
        .select('name, code')
        .eq('country_id', p.id);
      if (sts && sts.length > 0) {
        estadosPorPais.current[iso] = sts as { name: string; code: string }[];
        return estadosPorPais.current[iso];
      }
    }

    estadosPorPais.current[iso] = [];
    return estadosPorPais.current[iso];
  }, []);

  const canonizarEstado = useCallback(async (detectado: string, iso: string | null) => {
    const d = limpiar(detectado);
    // Sin estado detectado o sin país no se toca nada: acotar por país es lo
    // que evita confundir un estado de México con uno de Estados Unidos.
    if (!d || !iso) return detectado;

    try {
      const lista = await estadosDe(iso);
      const coincidencias = lista.filter(s => {
        const nombre = limpiar(s.name);
        const codigo = limpiar(s.code ?? '');
        const corto  = limpiar((s.code ?? '').split('-')[1] ?? '');
        return nombre === d || (!!codigo && codigo === d) || (!!corto && corto === d);
      });
      // INEQUÍVOCA = exactamente una. Con 0 o con 2+, se conserva el original.
      return coincidencias.length === 1 ? coincidencias[0].name : detectado;
    } catch {
      // Si el catálogo no se puede leer, el valor original sigue siendo válido.
      return detectado;
    }
  }, [estadosDe]);

  const [mAddress, setMAddress] = useState('');
  const [mMunicipio, setMMunicipio] = useState('');
  const [mEstado, setMEstado] = useState('');

  // Center coords tracked from onRegionChangeComplete
  const centerRef = useRef({ lat: DEFAULT_REGION.latitude, lng: DEFAULT_REGION.longitude });

  // ── Origen de la cámara y decisión del cliente ────────────────────────────
  //
  // POR QUÉ: `initialRegion` es una región de respaldo (CDMX). Antes, el mapa
  // nacía ahí, se geocodificaba ese centro y el panel mostraba una dirección
  // de CDMX que el cliente nunca eligió; y el GPS llegaba tarde con un
  // `animateToRegion` que, si el mapa aún no existía, se perdía. Resultado:
  // un evento en Jalisco abriendo —y confirmando— en Ciudad de México.
  //
  // Tres marcas resuelven las tres partes del problema:

  /** El cliente ACTUÓ: arrastró el mapa, eligió un resultado o entró al modo
   *  manual. Desde ese momento ninguna respuesta tardía del GPS mueve la
   *  cámara: la ubicación la decide él, no el dispositivo. */
  const decidido = useRef(false);

  /** Lo que se ve corresponde a un lugar REAL (GPS, gesto o búsqueda).
   *  Mientras sea `false` NO se geocodifica el centro, para no presentar la
   *  región de respaldo como si fuera la dirección del cliente. */
  const origenReal = useRef(false);

  /** Movimiento de cámara en espera de que el mapa avise que está listo. */
  const camaraPendiente = useRef<Region | null>(null);

  /** Animaciones propias en vuelo. `animateToRegion` también dispara
   *  `onRegionChangeComplete`, así que sin esto un movimiento nuestro se
   *  confundiría con un gesto del cliente en las plataformas que no informan
   *  `isGesture`. */
  const movimientosPropios = useRef(0);

  /** Mueve la cámara, o lo deja pendiente si el mapa todavía no está listo.
   *  Único camino para mover el mapa desde código. */
  const moverCamara = useCallback((r: Region, ms = 600) => {
    centerRef.current = { lat: r.latitude, lng: r.longitude };
    if (!mapaListoRef.current) {
      camaraPendiente.current = r;
      return;
    }
    movimientosPropios.current += 1;
    mapRef.current?.animateToRegion(r, ms);
    // Se libera DESPUÉS de que termine la animación: el
    // `onRegionChangeComplete` que provoca llega al final, no al principio.
    setTimeout(() => {
      movimientosPropios.current = Math.max(0, movimientosPropios.current - 1);
    }, ms + 500);
  }, []);

  const [detectedAddress,   setDetectedAddress]   = useState('');
  const [detectedCity,      setDetectedCity]      = useState('');
  const [detectedMunicipio, setDetectedMunicipio] = useState('');
  const [detectedEstado,    setDetectedEstado]    = useState('');
  const [isGeocoding,       setIsGeocoding]       = useState(false);

  const [searchText,    setSearchText]    = useState('');
  const [searchResults, setSearchResults] = useState<any[]>([]);
  const [isSearching,   setIsSearching]   = useState(false);
  const [showResults,   setShowResults]   = useState(false);

  const geocodeTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const searchTimer  = useRef<ReturnType<typeof setTimeout> | null>(null);

  // Arma el aviso al abrir y lo desarma al cerrar. Se re-evalúa en cada
  // apertura: un intento fallido no condena los siguientes.
  useEffect(() => {
    if (!visible) return;

    const id = setTimeout(() => {
      // Sólo si el mapa NO ha avisado de que está listo. Se consulta el ref,
      // así que el dato es el del momento en que vence el plazo.
      if (!mapaListoRef.current) setAvisoVisible(true);
    }, ESPERA_AVISO_MS);
    avisoTimer.current = id;

    // Al cerrar —o al reabrir— el panel vuelve a su estado inicial. Va en la
    // limpieza y no en el cuerpo del efecto para no provocar renders en
    // cascada al montar.
    return () => {
      clearTimeout(id);
      mapaListoRef.current = false;
      // Cada apertura arranca sin decisión previa ni origen real, y sin
      // movimientos heredados de la apertura anterior.
      decidido.current = false;
      origenReal.current = false;
      camaraPendiente.current = null;
      movimientosPropios.current = 0;
      setAvisoVisible(false);
      setModoManual(false);
    };
  }, [visible]);

  const onMapReady = useCallback(() => {
    // [A1-MAPA] REGISTRO TEMPORAL DE DIAGNOSTICO — RETIRAR DESPUES.
    // Sin coordenadas, sin direcciones, sin datos de GPS: solo plataforma y
    // banderas. Autorizado el 2026-10-31 (paso A1).
    console.log('[A1-MAPA] onMapReady', {
      plataforma: Platform.OS,
      habiaMovimientoPendiente: camaraPendiente.current !== null,
      movimientosPropios: movimientosPropios.current,
    });
    mapaListoRef.current = true;
    if (avisoTimer.current) clearTimeout(avisoTimer.current);
    // El mapa cargó: se retira el aviso aunque ya se hubiera mostrado.
    setAvisoVisible(false);

    // Aquí se aplica el movimiento que llegó antes de que el mapa existiera.
    // Esta es la corrección del requisito 3: antes se llamaba
    // `animateToRegion` sin esperar y la cámara se quedaba en la región de
    // respaldo porque no había mapa que recibiera la orden.
    const pendiente = camaraPendiente.current;
    if (pendiente) {
      camaraPendiente.current = null;
      movimientosPropios.current += 1;
      mapRef.current?.animateToRegion(pendiente, 450);
      setTimeout(() => {
        movimientosPropios.current = Math.max(0, movimientosPropios.current - 1);
      }, 950);
    }
  }, []);


  // ── Reverse geocode center of map ─────────────────────────────────────────
  // Una generación por llamada: si el cliente arrastra otra vez mientras se
  // resuelve el estado, el resultado viejo ya no sobrescribe al nuevo. Hace
  // falta porque canonizarEstado añade un `await` después del geocodificado.
  const geoGen = useRef(0);

  const doReverseGeocode = useCallback(async (lat: number, lng: number) => {
    const gen = ++geoGen.current;
    setIsGeocoding(true);
    setDetectedAddress('');
    try {
      const [geo] = await Location.reverseGeocodeAsync({ latitude: lat, longitude: lng });
      if (geo && geoGen.current === gen) {
        const streetParts = [geo.street, geo.streetNumber].filter(Boolean);
        const street = streetParts.join(' ');
        const colony = (geo as any).sublocality ?? (geo as any).neighborhood ?? '';
        const full = [street, colony].filter(Boolean).join(', ');
        setDetectedAddress(full || geo.name || '');
        setDetectedCity(geo.city ?? geo.subregion ?? '');
        setDetectedMunicipio(geo.subregion ?? geo.district ?? geo.city ?? '');

        // El estado crudo se pinta ya, para no retrasar lo que el cliente ve.
        const crudo = geo.region ?? '';
        setDetectedEstado(crudo);

        // Y se intenta canonizar. `isoCountryCode` es 'MX' / 'US'; sin él no
        // se arriesga nada. Dirección, municipio y coordenadas NO se tocan.
        const iso = typeof geo.isoCountryCode === 'string'
          ? geo.isoCountryCode.trim().toUpperCase()
          : null;
        const canon = await canonizarEstado(crudo, iso);
        if (geoGen.current === gen && canon !== crudo) setDetectedEstado(canon);
      }
    } catch (_) {}
    if (geoGen.current === gen) setIsGeocoding(false);
  }, [canonizarEstado]);

  // ── GPS: centrar en la ubicación REAL del dispositivo ─────────────────────
  // Va después de `doReverseGeocode` a propósito, para poder declararlo como
  // dependencia de verdad en lugar de capturarlo con un arreglo vacío.
  const aplicarPosicion = useCallback((lat: number, lng: number) => {
    origenReal.current = true;
    moverCamara({ latitude: lat, longitude: lng, latitudeDelta: 0.01, longitudeDelta: 0.01 }, 600);
    doReverseGeocode(lat, lng);
  }, [moverCamara, doReverseGeocode]);

  const goToUserLocation = useCallback(async () => {
    try {
      // Se REUTILIZA el permiso que ya existe: AuthContext lo pide al entrar
      // para completar estado y país del perfil. Sólo se pregunta cuando
      // todavía se puede, para no volver a interrumpir a quien ya dijo que no.
      const previo = await Location.getForegroundPermissionsAsync();
      let estado = previo.status;
      if (estado !== 'granted') {
        if (!previo.canAskAgain) return;        // ya dijo que no: vía manual
        estado = (await Location.requestForegroundPermissionsAsync()).status;
      }
      // Permiso denegado: NO se centra en ningún sitio inventado. El cliente
      // sigue pudiendo buscar por texto, arrastrar el mapa o escribir la
      // dirección a mano.
      if (estado !== 'granted') return;

      // 1) Última posición conocida: es INMEDIATA. Evita que el mapa se quede
      //    en la región de respaldo los segundos que tarda el GPS en fijar.
      //    Puede no existir (dispositivo recién encendido): entonces se
      //    espera a la posición actual, sin inventar nada.
      try {
        // `maxAge` es imprescindible: sin él, la última posición conocida
        // puede ser de hace días y de OTRA ciudad —si el cliente viajó—, y se
        // pintaría como su dirección actual el tiempo que tarde el GPS. Dos
        // minutos sólo cubre el hueco de arranque del sensor.
        const ultima = await Location.getLastKnownPositionAsync({ maxAge: 2 * 60 * 1000 });
        if (ultima && !decidido.current) {
          aplicarPosicion(ultima.coords.latitude, ultima.coords.longitude);
        }
      } catch { /* sin última posición reciente: se espera a la actual */ }

      // 2) Posición actual: más precisa, pero puede tardar varios segundos.
      const pos = await Location.getCurrentPositionAsync({ accuracy: Location.Accuracy.Balanced });

      // Requisito 4: si el cliente ya eligió mientras el GPS resolvía, su
      // elección manda y esta respuesta se descarta.
      if (decidido.current) return;
      aplicarPosicion(pos.coords.latitude, pos.coords.longitude);
    } catch {
      // Sin GPS no se presenta una ubicación falsa: se deja la vía manual.
    }
  }, [aplicarPosicion]);

  // ── On open: move to initial coords or user GPS ──────────────────────────
  useEffect(() => {
    if (!visible) return;

    // Las dos ramas se agendan al ciclo siguiente: ambas terminan llamando
    // setState (el geocodificado), y hacerlo en el mismo tirón del efecto
    // provoca renders en cascada. De paso, el mapa arranca sin competencia.
    const id = setTimeout(() => {
      if (initialLatitude && initialLongitude) {
        // El evento YA tiene ubicación: se conserva tal cual y el GPS no
        // interviene. `decidido` la blinda contra cualquier respuesta tardía.
        // Es el caso de GuidedRequest y QuoteForm, que siempre las pasan.
        decidido.current   = true;
        origenReal.current = true;
        moverCamara(
          { latitude: initialLatitude, longitude: initialLongitude, latitudeDelta: 0.01, longitudeDelta: 0.01 },
          400,
        );
        doReverseGeocode(initialLatitude, initialLongitude);
      } else {
        void goToUserLocation();
      }
    }, 0);
    return () => clearTimeout(id);
  }, [visible]);

  // ── Map drag ended ────────────────────────────────────────────────────────
  const onRegionChangeComplete = useCallback((r: Region, detalles?: { isGesture?: boolean }) => {
    centerRef.current = { lat: r.latitude, lng: r.longitude };

    // ¿Lo movió el cliente o lo movimos nosotros? La plataforma lo dice en
    // `details.isGesture`; donde no llegue, se deduce del contador de
    // animaciones propias en vuelo.
    const esGesto = typeof detalles?.isGesture === 'boolean'
      ? detalles.isGesture
      : movimientosPropios.current === 0;

    // [A1-MAPA] REGISTRO TEMPORAL DE DIAGNOSTICO — RETIRAR DESPUES.
    // Sin coordenadas, sin direcciones, sin datos de GPS. Se lee ANTES de que
    // la función toque `decidido`/`origenReal`, para ver su estado de entrada.
    // Autorizado el 2026-10-31 (paso A1).
    console.log('[A1-MAPA] onRegionChangeComplete', {
      plataforma:         Platform.OS,
      isGestureRecibido:  typeof detalles?.isGesture === 'boolean' ? detalles.isGesture : 'no lo manda la plataforma',
      esGestoDeducido:    esGesto,
      movimientosPropios: movimientosPropios.current,
      decidido:           decidido.current,
      origenReal:         origenReal.current,
    });

    if (esGesto) {
      decidido.current  = true;   // su elección queda blindada ante el GPS
      origenReal.current = true;  // y lo que se ve ya es un lugar que eligió
    }

    // Mientras no haya origen real no se geocodifica. Geocodificar la región
    // de respaldo llenaría el panel con una dirección de CDMX que el cliente
    // nunca eligió, y `canConfirm` la dejaría confirmar.
    if (!origenReal.current) return;

    if (geocodeTimer.current) clearTimeout(geocodeTimer.current);
    geocodeTimer.current = setTimeout(() => {
      doReverseGeocode(r.latitude, r.longitude);
    }, 450);
  }, [doReverseGeocode]);

  // ── Nominatim search ──────────────────────────────────────────────────────
  const handleSearch = useCallback((text: string) => {
    setSearchText(text);
    setShowResults(false);
    if (searchTimer.current) clearTimeout(searchTimer.current);
    if (text.trim().length < 3) { setSearchResults([]); return; }
    searchTimer.current = setTimeout(async () => {
      setIsSearching(true);
      try {
        const url =
          `https://nominatim.openstreetmap.org/search?q=${encodeURIComponent(text)}` +
          `&format=json&limit=5&countrycodes=mx&addressdetails=1`;
        const res  = await fetch(url, {
          headers: { 'Accept-Language': 'es', 'User-Agent': 'MusicHomeApp/1.0' },
        });
        const data = await res.json();
        setSearchResults(data);
        setShowResults(true);
      } catch (_) {}
      setIsSearching(false);
    }, 650);
  }, []);

  const selectSearchResult = useCallback((item: any) => {
    const lat = parseFloat(item.lat);
    const lng = parseFloat(item.lon);
    // Elegir un resultado de búsqueda es una decisión explícita del cliente:
    // el GPS ya no puede moverlo de ahí.
    decidido.current   = true;
    origenReal.current = true;
    moverCamara({ latitude: lat, longitude: lng, latitudeDelta: 0.01, longitudeDelta: 0.01 }, 600);
    setSearchText(item.display_name?.split(',')[0] ?? '');
    setShowResults(false);
    Keyboard.dismiss();
    doReverseGeocode(lat, lng);
  }, [moverCamara, doReverseGeocode]);

  // ── Confirm ───────────────────────────────────────────────────────────────
  const handleConfirm = () => {
    onConfirm({
      address:   detectedAddress,
      city:      detectedCity,
      municipio: detectedMunicipio,
      estado:    detectedEstado,
      latitude:  centerRef.current.lat,
      longitude: centerRef.current.lng,
    });
  };

  // Confirmación de la vía MANUAL. Devuelve las coordenadas en `null` porque
  // nadie ubicó este punto: no se envía el centro del mapa ni la ciudad por
  // omisión disfrazados de ubicación elegida por el cliente.
  const handleConfirmManual = () => {
    const dir = mAddress.trim();
    if (dir.length < 3) return;
    onConfirm({
      address:   dir,
      city:      mMunicipio.trim(),
      municipio: mMunicipio.trim(),
      estado:    mEstado.trim(),
      latitude:  null,
      longitude: null,
    });
  };

  const canConfirm = !!detectedAddress && !isGeocoding;
  const canConfirmManual = mAddress.trim().length >= 3;

  // ── Render ────────────────────────────────────────────────────────────────
  return (
    <Modal visible={visible} animationType="slide" statusBarTranslucent hardwareAccelerated>
      <View style={s.container}>

        {/* ── Map ── */}
        <MapView
          ref={mapRef}
          style={StyleSheet.absoluteFill}
          // iOS: proveedor nativo de la plataforma (Apple Maps). Android:
          // Google Maps. Ver la cabecera del archivo para el motivo.
          provider={Platform.OS === 'android' ? PROVIDER_GOOGLE : undefined}
          customMapStyle={EARTH_STYLE}
          userInterfaceStyle="dark"
          initialRegion={DEFAULT_REGION}
          onMapReady={onMapReady}
          onRegionChangeComplete={onRegionChangeComplete}
          showsUserLocation
          showsMyLocationButton={false}
          showsCompass={false}
        />

        {/* ── Fixed center pin — contorno blanco para contrastar sobre el mapa oscuro ── */}
        <View style={s.pinWrapper} pointerEvents="none">
          <MapPin size={44} color="#ffffff" fill="#E53935" strokeWidth={1.5} />
          <View style={s.pinDot} />
        </View>

        {/* ── Top bar ── */}
        <View style={[s.topBar, { top: insets.top + 8 }]}>
          <Pressable style={s.closeBtn} onPress={onClose}>
            <X size={20} color={COLORS.text} />
          </Pressable>

          <View style={s.searchBox}>
            <Search size={15} color={COLORS.muted2} />
            <TextInput
              style={s.searchInput}
              placeholder={t('mapPicker.searchPlaceholder')}
              placeholderTextColor={COLORS.muted}
              value={searchText}
              onChangeText={handleSearch}
              returnKeyType="search"
              onSubmitEditing={() => searchResults[0] && selectSearchResult(searchResults[0])}
            />
            {isSearching
              ? <ActivityIndicator size="small" color={COLORS.green} />
              : searchText.length > 0 && (
                <Pressable onPress={() => { setSearchText(''); setSearchResults([]); setShowResults(false); }}>
                  <X size={14} color={COLORS.muted} />
                </Pressable>
              )
            }
          </View>
        </View>

        {/* ── Search results ── */}
        {showResults && searchResults.length > 0 && (
          <View style={[s.resultsBox, { top: insets.top + 72 }]}>
            <FlatList
              data={searchResults}
              keyExtractor={(_, i) => String(i)}
              keyboardShouldPersistTaps="handled"
              renderItem={({ item }) => (
                <Pressable style={s.resultItem} onPress={() => selectSearchResult(item)}>
                  <MapPin size={13} color={COLORS.green} style={{ marginTop: 2 }} />
                  <Text style={s.resultText} numberOfLines={2}>{item.display_name}</Text>
                </Pressable>
              )}
            />
          </View>
        )}

        {/* ── My location button ── */}
        <Pressable style={[s.myLocBtn, { bottom: 196 }]} onPress={goToUserLocation}>
          <Navigation size={20} color={COLORS.green} />
        </Pressable>

        {/* ── Aviso: el mapa no ha dado señal ──────────────────────────────
            Pregunta, no sentencia. El mapa sigue vivo y manipulable debajo, y
            si carga después, onMapReady retira este aviso. */}
        {avisoVisible && !modoManual && (
          <View style={[s.aviso, { top: insets.top + 72 }]}>
            <Text style={s.avisoTitulo}>{t('mapPicker.unavailableTitle')}</Text>
            <Text style={s.avisoTx}>{t('mapPicker.unavailableBody')}</Text>
          </View>
        )}

        {/* ── Bottom card ── */}
        {modoManual ? (
          <View style={[s.bottomCard, { paddingBottom: insets.bottom + 12 }]}>
            <View style={s.cardHandle} />
            <ScrollView keyboardShouldPersistTaps="handled" style={s.manualScroll}>
              <Text style={s.manualTitulo}>{t('mapPicker.manualTitle')}</Text>

              <TextInput
                style={s.manualInput}
                value={mAddress}
                onChangeText={setMAddress}
                placeholder={t('mapPicker.manualAddress')}
                placeholderTextColor={COLORS.muted}
                autoCorrect={false}
              />
              <TextInput
                style={s.manualInput}
                value={mMunicipio}
                onChangeText={setMMunicipio}
                placeholder={t('mapPicker.manualMunicipio')}
                placeholderTextColor={COLORS.muted}
              />
              <TextInput
                style={s.manualInput}
                value={mEstado}
                onChangeText={setMEstado}
                placeholder={t('mapPicker.manualEstado')}
                placeholderTextColor={COLORS.muted}
              />

              {/* Se declara la consecuencia: sin coordenadas. */}
              <Text style={s.manualNota}>{t('mapPicker.manualNote')}</Text>
            </ScrollView>

            <Pressable
              style={[s.confirmBtn, !canConfirmManual && s.confirmBtnDisabled]}
              onPress={handleConfirmManual}
              disabled={!canConfirmManual}
            >
              <Text style={s.confirmBtnText}>{t('mapPicker.manualConfirm')}</Text>
            </Pressable>

            <Pressable style={s.manualBtn} onPress={() => setModoManual(false)}>
              <Text style={s.manualBtnText}>{t('mapPicker.backToMap')}</Text>
            </Pressable>
          </View>
        ) : (
          <View style={[s.bottomCard, { paddingBottom: insets.bottom + 12 }]}>
            <View style={s.cardHandle} />

            {isGeocoding ? (
              <View style={s.geocodingRow}>
                <ActivityIndicator size="small" color={COLORS.green} />
                <Text style={s.geocodingText}>{t('mapPicker.detecting')}</Text>
              </View>
            ) : (
              <View style={s.addressRow}>
                <MapPin size={18} color={COLORS.green} style={{ marginTop: 2, flexShrink: 0 }} />
                <View style={{ flex: 1 }}>
                  <Text style={s.addressText} numberOfLines={2}>
                    {detectedAddress || t('mapPicker.moveMapHint')}
                  </Text>
                  {(detectedMunicipio || detectedEstado) ? (
                    <Text style={s.addressSub}>
                      {[detectedMunicipio, detectedEstado].filter(Boolean).join(', ')}
                    </Text>
                  ) : null}
                </View>
              </View>
            )}

            <Pressable
              style={[s.confirmBtn, !canConfirm && s.confirmBtnDisabled]}
              onPress={handleConfirm}
              disabled={!canConfirm}
            >
              <Text style={s.confirmBtnText}>{t('mapPicker.confirm')}</Text>
            </Pressable>

            {/* Antes esto hacía `onClose()`: prometía escribir la dirección a
                mano y lo único que hacía era cerrar el modal, dejando al
                cliente sin dirección y sin poder avanzar. Ahora abre de verdad
                el formulario manual. */}
            <Pressable
              style={s.manualBtn}
              onPress={() => {
                // Escribir la dirección a mano también es una decisión suya:
                // un GPS tardío no debe reaparecer por detrás del formulario.
                decidido.current = true;
                setModoManual(true);
              }}
              accessibilityRole="button"
            >
              <PencilLine size={14} color={COLORS.muted2} />
              <Text style={s.manualBtnText}>{t('mapPicker.manualToggle')}</Text>
            </Pressable>
          </View>
        )}

      </View>
    </Modal>
  );
}

// ─── Styles ──────────────────────────────────────────────────────────────────

const s = StyleSheet.create({
  // El fondo del tema, no `#000` puro. Esto NO es el arreglo del mapa negro
  // —el arreglo es el proveedor de la línea del MapView— pero un negro
  // absoluto hacía indistinguible "mapa sin cargar" de "pantalla rota".
  container: { flex: 1, backgroundColor: COLORS.bg },

  // Pin centered on map
  pinWrapper: {
    position: 'absolute',
    top: '50%',
    left: '50%',
    marginTop: -52,   // pin height (44) + dot (6) + gap (2)
    marginLeft: -22,  // half of pin width (44)
    alignItems: 'center',
  },
  pinDot: {
    width: 8, height: 8, borderRadius: 4,
    backgroundColor: 'rgba(229,57,53,0.5)',
    marginTop: 2,
  },

  // Top bar
  topBar: {
    position: 'absolute',
    left: 12, right: 12,
    flexDirection: 'row',
    alignItems: 'center',
    gap: 10,
  },
  closeBtn: {
    width: 42, height: 42, borderRadius: 21,
    backgroundColor: COLORS.card,
    alignItems: 'center', justifyContent: 'center',
    borderWidth: 1, borderColor: COLORS.border,
  },
  searchBox: {
    flex: 1, flexDirection: 'row', alignItems: 'center', gap: 8,
    backgroundColor: COLORS.card,
    borderRadius: 24, borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 14, height: 42,
  },
  searchInput: {
    flex: 1,
    fontFamily: FONTS.body,
    fontSize: 14,
    color: COLORS.text,
  },

  // Search results
  resultsBox: {
    position: 'absolute',
    left: 64, right: 12,
    backgroundColor: COLORS.card,
    borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    maxHeight: 220,
    overflow: 'hidden',
  },
  resultItem: {
    flexDirection: 'row', alignItems: 'flex-start', gap: 8,
    paddingHorizontal: 14, paddingVertical: 11,
    borderBottomWidth: 1, borderBottomColor: COLORS.border,
  },
  resultText: {
    flex: 1,
    fontFamily: FONTS.body, fontSize: 13, color: COLORS.text, lineHeight: 18,
  },

  // My location button — oscuro, consistente con el tema
  myLocBtn: {
    position: 'absolute',
    right: 16,
    width: 46, height: 46, borderRadius: 23,
    backgroundColor: COLORS.card,
    borderWidth: 1, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
    shadowColor: '#000', shadowOffset: { width: 0, height: 2 },
    shadowOpacity: 0.25, shadowRadius: 4,
    elevation: 5,
  },

  // Bottom card
  bottomCard: {
    position: 'absolute',
    bottom: 0, left: 0, right: 0,
    backgroundColor: COLORS.card,
    borderTopLeftRadius: 24, borderTopRightRadius: 24,
    borderTopWidth: 1, borderTopColor: COLORS.border,
    paddingTop: 8, paddingHorizontal: 20,
  },
  cardHandle: {
    width: 36, height: 4, borderRadius: 2,
    backgroundColor: COLORS.border,
    alignSelf: 'center', marginBottom: 16,
  },

  geocodingRow: {
    flexDirection: 'row', alignItems: 'center', gap: 10,
    paddingVertical: 10, marginBottom: 8,
  },
  geocodingText: { fontFamily: FONTS.body, fontSize: 14, color: COLORS.muted },

  addressRow: {
    flexDirection: 'row', alignItems: 'flex-start', gap: 10,
    marginBottom: 16,
  },
  addressText: {
    fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text, lineHeight: 20,
  },
  addressSub: {
    fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, marginTop: 3,
  },

  confirmBtn: {
    backgroundColor: COLORS.green,
    borderRadius: RADIUS.lg,
    paddingVertical: 15,
    alignItems: 'center',
    marginBottom: 10,
  },
  confirmBtnDisabled: { backgroundColor: COLORS.border },
  confirmBtnText: {
    fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.bg,
  },

  manualBtn: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'center',
    gap: 6, paddingVertical: 10, minHeight: 44,
  },
  manualBtnText: {
    fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2,
  },

  // Aviso flotante cuando el mapa no ha dado señal. No tapa el mapa entero:
  // se puede seguir arrastrando por debajo si termina de cargar.
  aviso: {
    position: 'absolute', left: 12, right: 12,
    backgroundColor: COLORS.card,
    borderWidth: 1, borderColor: 'rgba(255,179,0,0.4)',
    borderRadius: RADIUS.lg, padding: 14, gap: 6,
  },
  avisoTitulo: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.gold },
  avisoTx: { fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.muted2, lineHeight: 18 },

  // Formulario manual
  manualScroll: { maxHeight: 260 },
  manualTitulo: {
    fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.text,
    marginBottom: 12,
  },
  manualInput: {
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 14, paddingVertical: 11, minHeight: 46,
    fontFamily: FONTS.body, fontSize: 14, color: COLORS.text,
    marginBottom: 10,
  },
  manualNota: {
    fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.gold,
    lineHeight: 16, marginTop: 2, marginBottom: 12,
  },
});
