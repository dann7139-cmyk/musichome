// ─────────────────────────────────────────────────────────────────────────────
// PartyProposalScreen — "Tu propuesta"
//
// Tercer paso de "Arma mi fiesta":
//   Home → Arma mi fiesta → PartyBuilder → PartyNeeds → [esta pantalla]
//
// Pinta la respuesta de `client_suggest_party` (sql/738) que PartyNeeds ya
// obtuvo. NO vuelve a llamar la RPC y NO guarda nada: recibe el objeto por
// parámetro de navegación. El reintento vive en PartyNeeds, que es donde está
// el formulario.
//
// ── ESTRICTAMENTE INFORMATIVA ───────────────────────────────────────────────
// No crea reservaciones, cotizaciones, contrataciones, pagos ni movimientos de
// cartera, y no toca el flujo tradicional de cotizaciones. La única acción es
// volver a editar las necesidades.
//
// ── NO SE INVENTA NADA ──────────────────────────────────────────────────────
// Cada dato se pinta sólo si el contrato lo trae:
//   · `price_from` NULL  -> "Por cotizar". JAMÁS 0 y jamás un precio estimado.
//   · `rating` es NULL salvo que `total_reviews > 0` -> "Sin reseñas aún".
//   · `agenda_horaria` es SIEMPRE 'no_evaluada' en V1: la pantalla NO puede
//     decir que el proveedor está libre a la hora del evento, sólo que la
//     FECHA es compatible. El motivo se muestra tal cual lo da la RPC.
//   · `cobertura_confirmada` false (coincidencia sólo por estado) -> se dice
//     "cobertura por confirmar", nunca "cubre tu municipio".
//
// ── MONEDA ──────────────────────────────────────────────────────────────────
// `groups.price_from` es un `numeric` SIN columna de moneda, y la RPC tampoco
// devuelve el país del proveedor. Así que el precio por proveedor se muestra
// como "Desde 1,200", sin símbolo ni código, con la nota de que la moneda está
// por confirmar. La ÚNICA moneda que se nombra es `estimado.moneda`, que la
// RPC sí provee — y el estimado se presenta como referencia, no como total.
// ─────────────────────────────────────────────────────────────────────────────
import {
  AlertTriangle,
  ArrowLeft,
  Check,
  ChevronDown,
  ChevronUp,
  Clock,
  Eye,
  Info,
  MapPin,
  Pencil,
  Star,
} from 'lucide-react-native';
import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  ActivityIndicator,
  Image,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  View,
} from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { useTranslation } from 'react-i18next';
import { COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import Button from '../../components/ui/Button';
import {
  PROVIDER_CATEGORIES,
  isStagePerformanceCategory,
} from '../../constants/providerCategories';
// Mismo cálculo y mismo formato de hora que PartyNeeds: una sola aritmética
// para las dos pantallas. Espejo de make_busy_range, SOLO para mostrar — no
// valida, no bloquea y no dice nada sobre la agenda del proveedor.
import { agendaDeServicio, hitoTexto } from '../../utils/serviceSchedule';
// Aviso de música vs descansos, compacto: aquí el servicio aún no tiene
// `break_type`, así que no se dan cifras.
import BreakSummary from '../../components/ui/BreakSummary';
// Guardado de la ELECCIÓN del cliente (sql/748). El contrato está en
// partyDraft.ts; aquí sólo se cambia el `group_id` de cada servicio.
import {
  cargarBorrador,
  guardarBorrador,
  idDeServicio,
  normalizarServicioBorrador,
  type Borrador,
  type FalloBorrador,
  type ProtegidoDetalle,
  type ServicioBorrador,
} from '../../utils/partyDraft';

// Los códigos de sql/748 que esta pantalla puede provocar al guardar una
// elección. `conflicto_de_version` no está: se resuelve preguntando, no con un
// mensaje. `proveedor_repetido` sí, porque el bloqueo de la interfaz impide
// llegar ahí, pero el servidor es la verdad y si contesta hay que decirlo.
const GUARDADO_ERROR_KEYS: Record<string, string> = {
  event_not_found:       'partyDraft.errors.eventNotFound',
  not_owner:             'partyDraft.errors.notOwner',
  proveedor_inexistente: 'partyDraft.errors.proveedorInexistente',
  proveedor_repetido:    'partyDraft.errors.proveedorRepetido',
  group_id_invalido:     'partyDraft.errors.proveedorInvalido',
  demasiados_servicios:  'partyDraft.errors.demasiadosServicios',
  vaciado_no_confirmado: 'partyDraft.errors.vaciadoNoConfirmado',
};

const claveDeFallo = (fallo: FalloBorrador): string => {
  if (fallo.tipo === 'transporte') {
    if (fallo.causa === 'sesion')   return 'partyDraft.errors.sesion';
    if (fallo.causa === 'servidor') return 'partyDraft.errors.servidor';
    return 'partyDraft.errors.red';
  }
  if (fallo.tipo === 'contrato') return 'partyDraft.errors.contrato';
  return GUARDADO_ERROR_KEYS[fallo.code] ?? 'partyDraft.errors.generic';
};

// Las etiquetas de i18n traen el emoji dentro ("🎵 Grupo musical"); se recorta
// igual que en PartyNeedsScreen para no duplicar el icono.
const LEADING_SYMBOLS = /^[^A-Za-zÁÉÍÓÚÜÑáéíóúüñ0-9]+/;
const cleanLabel = (s: string) => s.replace(LEADING_SYMBOLS, '');

// Los motivos de descarte que produce sql/738. La RPC además PASA TAL CUAL
// cualquier otro valor que devuelva `can_schedule`, así que hay un caso por
// defecto que muestra el código crudo en vez de ocultarlo.
const MOTIVO_KEYS: Record<string, string> = {
  inactivo_o_suspendido:           'partyProposal.reasons.inactivo',
  no_disponible:                   'partyProposal.reasons.noDisponible',
  categoria_o_genero_incompatible: 'partyProposal.reasons.incompatible',
  fuera_de_zona:                   'partyProposal.reasons.fueraDeZona',
  otro_pais_sin_visa:              'partyProposal.reasons.sinVisa',
  capacidad_insuficiente:          'partyProposal.reasons.capacidad',
  dia_bloqueado:                   'partyProposal.reasons.diaBloqueado',
  limite_diario:                   'partyProposal.reasons.limiteDiario',
};

// Las claves de `datos_faltantes` que emite la RPC.
const FALTANTE_KEYS: Record<string, string> = {
  price_from:     'partyProposal.missing.priceFrom',
  min_hours:      'partyProposal.missing.minHours',
  included_hours: 'partyProposal.missing.includedHours',
  capacidad:      'partyProposal.missing.capacidad',
  sin_resenas:    'partyProposal.missing.sinResenas',
};

type Candidato = {
  group_id?: string;
  nombre?: string;
  /** `groups.profile_image`. Puede faltar, venir nula o no ser una URL usable. */
  foto?: unknown;
  genero?: string | null;
  ciudad?: string | null;
  estado?: string | null;
  is_verified?: boolean;
  rating?: number | null;
  total_reviews?: number | null;
  match_ubicacion?: string | null;
  cobertura_confirmada?: boolean;
  price_from?: number | null;
  etiqueta_precio?: string;
  min_hours?: number | null;
  included_hours?: number | null;
  capacidad?: number | null;
  datos_faltantes?: unknown;
  avisos?: unknown;
};

type ServicioPropuesto = {
  categoria?: string;
  genero?: string | null;
  slot_no?: number;
  duration_hours?: number | null;
  estado?: string;
  mensaje?: string | null;
  sugerido?: Candidato | null;
  alternativas?: unknown;
  candidatos_totales?: number;
  descartados?: number;
  motivos_descarte?: Record<string, unknown> | null;
};

// Lectores defensivos: la pantalla nunca asume la forma de un campo.
const comoLista = (v: unknown): string[] =>
  Array.isArray(v) ? v.filter((x): x is string => typeof x === 'string') : [];

const comoCandidatos = (v: unknown): Candidato[] =>
  Array.isArray(v) ? v.filter((x): x is Candidato => !!x && typeof x === 'object') : [];

// Sólo se pinta una foto si el contrato trae una URL REALMENTE usable. Se
// exige `https://` a propósito: `http://` lo bloquea ATS en iOS y el navegador
// lo marca como contenido mixto, así que se degradaría a un hueco roto. Nada
// de fotos inventadas ni de rutas adivinadas: si no cumple, va el marcador.
const urlDeFoto = (v: unknown): string | null => {
  if (typeof v !== 'string') return null;
  const u = v.trim();
  return u.startsWith('https://') && u.length > 10 ? u : null;
};

// Marcador para proveedores sin foto: iniciales del nombre. Deriva del dato
// que sí existe, no inventa una imagen.
const iniciales = (nombre: string): string => {
  const partes = nombre
    // En la demo los nombres llevan el prefijo "DEMO ·"; no aporta iniciales.
    .replace(/^DEMO\s*·\s*/i, '')
    .split(/\s+/)
    .filter(p => /[A-Za-zÁÉÍÓÚÜÑáéíóúüñ0-9]/.test(p));
  if (partes.length === 0) return '—';
  const primera = partes[0][0] ?? '';
  const segunda = partes.length > 1 ? (partes[partes.length - 1][0] ?? '') : '';
  return (primera + segunda).toUpperCase();
};

/**
 * Valida el mapa `identidad de servicio -> group_id` que llega por navegación.
 * Lo que no sean dos cadenas no vacías se descarta: el peor caso es empezar
 * sin elección, nunca con una corrupta que luego se guardaría.
 */
function sembrarEleccion(v: unknown): Record<string, string> {
  if (!v || typeof v !== 'object' || Array.isArray(v)) return {};
  const out: Record<string, string> = {};
  for (const [k, val] of Object.entries(v as Record<string, unknown>)) {
    if (k !== '' && typeof val === 'string' && val !== '') out[k] = val;
  }
  return out;
}

export default function PartyProposalScreen({ navigation, route }: any) {
  const { t, i18n } = useTranslation();

  const propuesta = route?.params?.propuesta ?? null;

  const servicios: ServicioPropuesto[] = useMemo(
    () => (Array.isArray(propuesta?.servicios)
      ? propuesta.servicios.filter((x: unknown) => !!x && typeof x === 'object')
      : []),
    [propuesta]);

  const avisosGlobales = comoLista(propuesta?.avisos);
  const estimado       = propuesta?.estimado ?? null;

  // Resumen del evento: sólo las filas cuyo dato REALMENTE llega. Si falta
  // algo, la fila no se pinta — nunca un guion ni un "no disponible".
  const filasEvento = useMemo(() => {
    const ev = propuesta?.evento;
    if (!ev || typeof ev !== 'object') return [];
    const locale = i18n.language?.startsWith('en') ? 'en-US' : 'es-MX';
    const filas: { etiqueta: string; valor: string }[] = [];

    if (typeof ev.fecha === 'string' && ev.fecha) {
      // Mediodía fijo, como en PartyBuilder: evita que la zona horaria
      // desplace la fecha un día.
      const d = new Date(`${ev.fecha}T12:00:00`);
      if (!Number.isNaN(d.getTime())) {
        filas.push({
          etiqueta: t('partyProposal.summaryDate'),
          valor: d.toLocaleDateString(locale, { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' }),
        });
      }
    }

    // `events.event_time` llega como TIME de Postgres ("20:00:00"): se recorta
    // a HH:MM, y sólo si tiene esa forma.
    if (typeof ev.hora === 'string' && /^\d{2}:\d{2}/.test(ev.hora)) {
      filas.push({ etiqueta: t('partyProposal.summaryTime'), valor: ev.hora.slice(0, 5) });
    }

    const lugar = [ev.municipio, ev.estado]
      .filter((x: unknown) => typeof x === 'string' && x.trim() !== '')
      .join(', ');
    if (lugar) filas.push({ etiqueta: t('partyProposal.summaryPlace'), valor: lugar });

    if (typeof ev.invitados === 'number' && Number.isFinite(ev.invitados) && ev.invitados > 0) {
      filas.push({ etiqueta: t('partyProposal.summaryGuests'), valor: String(ev.invitados) });
    }

    return filas;
  }, [propuesta, i18n.language, t]);

  // clave de servicio -> alternativas desplegadas
  const [abierto, setAbierto] = useState<Record<string, boolean>>({});

  /**
   * Identidad de un servicio: la MISMA que usa el contrato —
   * (categoria, genero, slot_no). Es la de `sql/738` y la del índice
   * `ux_ppi_servicio_unico` de `sql/736`.
   *
   * Antes era `categoria|slot_no|índice`, que omitía el género y dependía de la
   * posición en el arreglo. Con dos servicios de la misma categoría y géneros
   * distintos —ambos en slot 1— sólo los distinguía el índice, así que la
   * elección se habría movido de sitio si el orden cambiara. Dos grupos del
   * MISMO género se distinguen por `slot_no` (1 y 2).
   */
  // Delega en `partyDraft.idDeServicio`: la identidad tiene que ser LA MISMA
  // que usa el guardado, o la elección se guardaría en otro servicio.
  const idDe = (sv: ServicioPropuesto) => idDeServicio(sv);

  /**
   * servicio -> `group_id` que el cliente eligió.
   *
   * Arranca VACÍO a propósito: el motor SUGIERE, el cliente ELIGE. Marcar el
   * sugerido como elegido de entrada sería decidir por él, igual que precargar
   * una duración. Y elegir NO es contratar: no se crea nada en la base.
   */
  // Se SIEMBRA con lo que el cliente ya había elegido y está guardado en la
  // base (lo trae PartyNeeds del getter). Volver a entrar ya no empieza de
  // cero: eso era justo lo que se perdía al cerrar la app.
  const [elegido, setElegido] = useState<Record<string, string>>(
    () => sembrarEleccion(route?.params?.eleccion),
  );

  // ── GUARDADO DE LA ELECCIÓN (sql/748) ─────────────────────────────────────
  const eventId: string | undefined = route?.params?.eventId;

  /**
   * El estado COMPLETO de cada servicio, tal como lo persistió PartyNeeds.
   *
   * Hace este viaje por una razón concreta: la respuesta del motor (sql/738)
   * NO trae `category_details`, y el guardado escribe todas las columnas. Si
   * esta pantalla armara el payload con lo que pinta, cada elección de
   * proveedor dejaría las preferencias del cliente en {}.
   *
   * Si el parámetro no llega (navegación vieja, enlace profundo), queda vacío
   * y el guardado se DESHABILITA: la pantalla sigue funcionando como antes,
   * informativa, en vez de guardar algo incompleto.
   */
  const serviciosBase: ServicioBorrador[] = useMemo(() => {
    const v = route?.params?.serviciosGuardados;
    if (!Array.isArray(v)) return [];
    return v
      .map(normalizarServicioBorrador)
      .filter((x): x is ServicioBorrador => x !== null);
  }, [route?.params?.serviciosGuardados]);

  const puedeGuardar = !!eventId && serviciosBase.length > 0;

  /**
   * Hora de inicio que el CLIENTE eligió para cada servicio, por identidad
   * (categoria|genero|slot_no).
   *
   * De dónde sale: la respuesta del motor (`ServicioPropuesto`) NO trae
   * `start_time` — sql/738 ni lo acepta ni lo devuelve. Pero el payload que
   * esta pantalla ya recibe para poder guardar (`serviciosGuardados`) SÍ lo
   * trae, porque es el mismo que PartyNeeds acaba de persistir con sql/752.
   * Así que no hace falta ningún dato nuevo ni tocar la RPC: basta cruzar las
   * dos listas por la identidad que YA comparten, la misma que usa
   * `idDeServicio` para guardar la elección.
   *
   * Si el parámetro no llega (navegación vieja, enlace profundo), el mapa
   * queda vacío y cada servicio cae a mostrar solo sus horas, como antes.
   */
  const horaPorServicio = useMemo(() => {
    const m = new Map<string, string | null>();
    for (const s of serviciosBase) m.set(idDeServicio(s), s.start_time ?? null);
    return m;
  }, [serviciosBase]);

  const [version, setVersion] = useState<string | null>(
    typeof route?.params?.version === 'string' ? route.params.version : null,
  );
  // Igual que en PartyNeeds: el autoguardado corre desde un `setTimeout`, así
  // que la versión tiene que leerse de un ref y no del estado capturado.
  const versionRef = useRef<string | null>(version);
  const aplicarVersion = (v: string | null) => {
    versionRef.current = v;
    setVersion(v);
  };

  const [estadoGuardado, setEstadoGuardado] =
    useState<'inactivo' | 'guardando' | 'guardado' | 'error'>('inactivo');
  const [falloGuardado, setFalloGuardado] = useState<FalloBorrador | null>(null);
  const [protegidos, setProtegidos] = useState<ProtegidoDetalle[]>([]);
  const [conflicto, setConflicto] = useState<Borrador | null>(null);

  // Proveedores que YA NO EXISTEN y que el cliente había elegido. Los detecta
  // el getter en PartyNeeds (group_id nulo + copia con datos) y viajan hasta
  // aquí, que es donde el cliente está mirando proveedores.
  const perdidos: { id: string; nombre: string | null }[] = useMemo(() => {
    const v = route?.params?.perdidos;
    if (!Array.isArray(v)) return [];
    return v
      .filter((x: unknown) => !!x && typeof x === 'object')
      .map((x: any) => ({
        id: typeof x.id === 'string' ? x.id : '',
        nombre: typeof x.nombre === 'string' ? x.nombre : null,
      }))
      .filter(x => x.id !== '');
  }, [route?.params?.perdidos]);

  const guardando = useRef(false);
  const temporizador = useRef<ReturnType<typeof setTimeout> | null>(null);
  // El primer render NO guarda: todavía no hay ningún cambio del cliente, y
  // guardar al entrar sólo gastaría una escritura idéntica a lo que ya hay.
  const primeraVez = useRef(true);

  /** El payload: los servicios guardados con el `group_id` que el cliente eligió. */
  const payload: ServicioBorrador[] = useMemo(
    () => serviciosBase.map(s => ({ ...s, group_id: elegido[idDeServicio(s)] ?? null })),
    [serviciosBase, elegido]);

  const guardarEleccion = async (): Promise<void> => {
    if (!eventId || !puedeGuardar || guardando.current) return;

    guardando.current = true;
    setEstadoGuardado('guardando');
    setFalloGuardado(null);
    try {
      const r = await guardarBorrador({
        eventId,
        servicios: payload,
        version: versionRef.current,
      });

      if (!r.ok) {
        if (r.fallo.tipo === 'rpc'
            && (r.fallo.code === 'conflicto_de_version' || r.fallo.code === 'version_requerida')) {
          // No se pisa el cambio del otro dispositivo: se recarga y se
          // pregunta. La elección del cliente sigue en pantalla mientras
          // decide, así que no se pierde.
          const recarga = await cargarBorrador(eventId);
          if (recarga.ok) {
            aplicarVersion(recarga.valor.version);
            setConflicto(recarga.valor);
            setEstadoGuardado('inactivo');
          } else {
            setEstadoGuardado('error');
            setFalloGuardado(recarga.fallo);
          }
          return;
        }
        setEstadoGuardado('error');
        setFalloGuardado(r.fallo);
        return;
      }

      aplicarVersion(r.valor.version);
      setProtegidos(r.valor.protegidosDetalle);
      setEstadoGuardado('guardado');
    } finally {
      guardando.current = false;
    }
  };

  // Autoguardado 900 ms después del último toque: cambiar de proveedor dos
  // veces seguidas es un guardado, no dos.
  useEffect(() => {
    if (!puedeGuardar) return;
    if (primeraVez.current) { primeraVez.current = false; return; }

    if (temporizador.current) clearTimeout(temporizador.current);
    temporizador.current = setTimeout(() => { void guardarEleccion(); }, 900);
    return () => { if (temporizador.current) clearTimeout(temporizador.current); };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [payload, puedeGuardar]);

  useEffect(() => () => {
    if (temporizador.current) clearTimeout(temporizador.current);
  }, []);

  /** «Usar lo que elegí aquí»: se guarda encima porque el cliente lo pidió. */
  const resolverConLoMio = async () => {
    setConflicto(null);
    await guardarEleccion();
  };

  /** «Usar lo guardado»: la elección de la pantalla se reemplaza por la de la base. */
  const resolverConLoGuardado = () => {
    if (conflicto) {
      const nueva: Record<string, string> = {};
      for (const s of conflicto.servicios) {
        if (s.group_id) nueva[idDeServicio(s)] = s.group_id;
      }
      setElegido(nueva);
      // Se marca como ya sincronizado: el siguiente render no debe disparar un
      // guardado por haber cambiado `elegido` desde aquí.
      primeraVez.current = true;
    }
    setConflicto(null);
    setEstadoGuardado('inactivo');
  };

  /** Si este proveedor ya está elegido en OTRO servicio de la misma fiesta. */
  const elegidoEnOtroServicio = (idServicio: string, groupId?: string) =>
    !!groupId && Object.entries(elegido).some(([k, g]) => k !== idServicio && g === groupId);

  const alternarEleccion = (idServicio: string, groupId?: string) => {
    if (!groupId) return;
    // Bloqueo pedido: mientras no exista validación real de compatibilidad
    // horaria, un proveedor no puede quedar elegido en dos servicios. El tope
    // real del backend es 2 eventos por día por grupo (sql/519) y el solape
    // horario NO está evaluado (`agenda_horaria: 'no_evaluada'`).
    if (elegidoEnOtroServicio(idServicio, groupId)) return;
    setElegido(prev => (prev[idServicio] === groupId
      // Volver a pulsar deselecciona: el cliente puede dejar un servicio sin
      // decidir, igual que puede dejar las horas sin elegir en la pantalla
      // anterior.
      ? Object.fromEntries(Object.entries(prev).filter(([k]) => k !== idServicio))
      : { ...prev, [idServicio]: groupId }));
  };

  const verPerfil = (groupId?: string) => {
    if (!groupId) return;
    // Se reutiliza el perfil REAL (GroupDetailScreen) pasando SÓLO el id: ese
    // camino ya existe y está documentado para el enlace profundo, y la propia
    // pantalla se trae el grupo completo. Así esta pantalla sigue sin tocar la
    // base. NO se pasa eventId: activaría el contexto de sql/585 ("agregar
    // proveedor a mi evento"), que puede ofrecer cotizar — fuera de esta fase.
    navigation.navigate('GroupDetail', { groupId });
  };

  const etiquetaCategoria = (key?: string) => {
    const cat = PROVIDER_CATEGORIES.find(c => c.key === key);
    return cat ? cleanLabel(t(cat.labelKey)) : (key ?? '—');
  };
  const emojiCategoria = (key?: string) =>
    PROVIDER_CATEGORIES.find(c => c.key === key)?.emoji ?? '•';

  const conOpciones = servicios.filter(sv => sv.estado === 'con_opciones').length;

  // ── Tarjeta de un proveedor ───────────────────────────────────────────────
  // `llave` la calcula quien llama a partir de la posición del servicio y del
  // candidato, para que sea estable entre renders. No se usa Math.random():
  // una clave inestable remonta la tarjeta en cada render.
  const renderCandidato = (
    c: Candidato,
    esSugerido: boolean,
    llave: string,
    idServicio: string,
  ) => {
    const estaElegido = !!c.group_id && elegido[idServicio] === c.group_id;
    const bloqueado   = !estaElegido && elegidoEnOtroServicio(idServicio, c.group_id);
    const resenas  = typeof c.total_reviews === 'number' && Number.isFinite(c.total_reviews)
      ? c.total_reviews
      : 0;
    // Una calificacion sólo se muestra si hay resenas que la respalden y el
    // valor cae en el rango real (0..5]. El contrato ya garantiza NULL sin
    // resenas; esto lo vuelve imposible de romper desde el otro lado.
    const rating   = typeof c.rating === 'number' && Number.isFinite(c.rating)
      && c.rating > 0 && c.rating <= 5 && resenas > 0
      ? c.rating
      : null;
    // Un precio sólo es mostrable si es un número finito MAYOR QUE CERO.
    // `price_from` es numeric sin restriccion: un 0 se pintaria como
    // "Desde 0", que es exactamente el precio inventado que no queremos.
    // 0, negativo, NaN o Infinity caen todos en "Por cotizar".
    const precio   = typeof c.price_from === 'number' && Number.isFinite(c.price_from)
      && c.price_from > 0
      ? c.price_from
      : null;
    const faltan   = comoLista(c.datos_faltantes);
    const avisos   = comoLista(c.avisos);
    const confirm  = c.cobertura_confirmada === true;
    const lugar    = [c.ciudad, c.estado].filter(Boolean).join(', ');
    const foto     = urlDeFoto(c.foto);
    const nombre   = c.nombre ?? t('partyProposal.providerNoName');

    return (
      <View
        key={llave}
        style={[
          s.prov,
          esSugerido && s.provSugerido,
          // El borde fuerte es para lo ELEGIDO por el cliente, no para lo que
          // sugiere el motor: la decision suya es la que debe destacar.
          estaElegido && s.provElegido,
          bloqueado && s.provBloqueado,
        ]}
      >
        <View style={s.provTop}>
          {/* Foto cuadrada si hay URL válida; si no, iniciales. Ninguna de las
              dos ramas inventa nada: o es la imagen del proveedor, o son sus
              propias iniciales. */}
          {foto ? (
            <Image
              source={{ uri: foto }}
              style={s.avatar}
              resizeMode="cover"
              accessibilityIgnoresInvertColors
              accessible={false}
            />
          ) : (
            <View style={[s.avatar, s.avatarVacio]}>
              <Text style={s.avatarTx}>{iniciales(nombre)}</Text>
            </View>
          )}

          <View style={s.provIdent}>
            <Text style={s.provNombre} numberOfLines={2}>{nombre}</Text>
            {!!c.genero && (
              <Text style={s.provGenero} numberOfLines={1}>{c.genero}</Text>
            )}
          </View>

          <View style={s.pills}>
            {/* Dos marcas DISTINTAS, nunca la misma: lo que propone Daricefy
                y lo que decidio el cliente. */}
            {estaElegido && (
              <View style={s.pillElegido}>
                <Check size={11} color={COLORS.bg} strokeWidth={3} />
                <Text style={s.pillElegidoTx}>{t('partyProposal.chosen')}</Text>
              </View>
            )}
            {esSugerido && !estaElegido && (
              <View style={s.pillSugerido}>
                <Text style={s.pillSugeridoTx}>{t('partyProposal.suggestedBadge')}</Text>
              </View>
            )}
            {c.is_verified === true && (
              <View style={s.pillVerif}>
                <Text style={s.pillVerifTx}>{t('partyProposal.verified')}</Text>
              </View>
            )}
          </View>
        </View>

        {!!lugar && (
          <View style={s.fila}>
            <MapPin size={13} color={COLORS.muted2} />
            <Text style={s.filaTx}>{lugar}</Text>
          </View>
        )}

        {/* Cobertura: sólo se afirma cuando la RPC la respalda. */}
        <View style={s.fila}>
          <Info size={13} color={confirm ? COLORS.green : COLORS.gold} />
          <Text style={[s.filaTx, { color: confirm ? COLORS.green : COLORS.gold }]}>
            {confirm
              ? t('partyProposal.coverageConfirmed')
              : t('partyProposal.coveragePending')}
          </Text>
        </View>

        {/* Reseñas: la calificación exige reseñas reales que la respalden. */}
        <View style={s.fila}>
          <Star size={13} color={rating !== null ? COLORS.gold : COLORS.muted} />
          <Text style={s.filaTx}>
            {rating !== null
              ? t('partyProposal.ratingWithReviews', { rating: rating.toFixed(1), count: resenas })
              : t('partyProposal.noReviews')}
          </Text>
        </View>

        {/* PRECIO — sin moneda inferida. Ver cabecera. */}
        <View style={s.precioCaja}>
          {precio !== null ? (
            <>
              <Text style={s.precio}>
                {t('partyProposal.priceFrom', { amount: precio.toLocaleString() })}
              </Text>
              <Text style={s.precioNota}>{t('partyProposal.currencyPending')}</Text>
            </>
          ) : (
            <Text style={s.precioPorCotizar}>{t('partyProposal.priceToQuote')}</Text>
          )}
        </View>

        {typeof c.min_hours === 'number' && (
          <View style={s.fila}>
            <Clock size={13} color={COLORS.muted2} />
            <Text style={s.filaTx}>
              {t('partyProposal.minHours', { count: c.min_hours })}
            </Text>
          </View>
        )}

        {/* Avisos que la propia RPC redactó. No se reescriben. */}
        {avisos.map((a, i) => (
          <View key={`av-${i}`} style={s.fila}>
            <AlertTriangle size={13} color={COLORS.gold} />
            <Text style={[s.filaTx, { color: COLORS.gold, flex: 1 }]}>{a}</Text>
          </View>
        ))}

        {faltan.length > 0 && (
          <Text style={s.faltanTx}>
            {t('partyProposal.missingData')}{' '}
            {faltan.map(f => t(FALTANTE_KEYS[f] ?? 'partyProposal.missing.other')).join(' · ')}
          </Text>
        )}

        {/* ── Acciones ──────────────────────────────────────────────────── */}
        <View style={s.acciones}>
          <Pressable
            style={s.accionSec}
            accessibilityRole="button"
            accessibilityLabel={`${t('partyProposal.viewProfile')}: ${nombre}`}
            onPress={() => verPerfil(c.group_id)}
          >
            <Eye size={14} color={COLORS.muted2} />
            <Text style={s.accionSecTx}>{t('partyProposal.viewProfile')}</Text>
          </Pressable>

          <Pressable
            style={[
              s.accionPri,
              estaElegido && s.accionPriActiva,
              bloqueado && s.accionPriBloqueada,
            ]}
            disabled={bloqueado}
            accessibilityRole="button"
            accessibilityState={{ selected: estaElegido, disabled: bloqueado }}
            accessibilityLabel={
              estaElegido
                ? `${t('partyProposal.chosen')}: ${nombre}`
                : `${t('partyProposal.choose')}: ${nombre}`
            }
            onPress={() => alternarEleccion(idServicio, c.group_id)}
          >
            <Text style={[s.accionPriTx, estaElegido && s.accionPriTxActiva]}>
              {estaElegido ? t('partyProposal.chosen') : t('partyProposal.choose')}
            </Text>
          </Pressable>
        </View>

        {/* Motivo del bloqueo, visible donde se produce. */}
        {bloqueado && <Text style={s.bloqueoTx}>{t('partyProposal.alreadyChosen')}</Text>}

        {/* La advertencia aparece justo donde el cliente acaba de decidir. */}
        {estaElegido && <Text style={s.elegidoNota}>{t('partyProposal.chosenNote')}</Text>}
      </View>
    );
  };

  // ── Un servicio de la propuesta ───────────────────────────────────────────
  const renderServicio = (sv: ServicioPropuesto) => {
    const id    = idDe(sv);
    const alts  = comoCandidatos(sv.alternativas);
    const horas = typeof sv.duration_hours === 'number' ? sv.duration_hours : null;

    // Si lo elegido es una ALTERNATIVA, la lista se despliega sola: el cliente
    // tiene que poder ver su decision sin acordarse de abrirla.
    const elegidoEnAlternativas = alts.some(a => !!a.group_id && elegido[id] === a.group_id);

    // La etiqueta y el indicador tienen que describir lo que el cliente ESTA
    // viendo, no solo el estado del desplegable: si la lista quedo abierta por
    // haber elegido una alternativa, decir «Ver 4 alternativas» seria mentira.
    const altsVisibles = !!abierto[id] || elegidoEnAlternativas;

    const motivos = sv.motivos_descarte && typeof sv.motivos_descarte === 'object'
      ? Object.entries(sv.motivos_descarte)
      : [];

    return (
      <View key={id} style={s.bloque}>
        <Text style={s.bloqueTitle}>
          {emojiCategoria(sv.categoria)}  {etiquetaCategoria(sv.categoria)}
          {sv.genero ? ` — ${sv.genero}` : ''}
        </Text>
        <Text style={s.bloqueSub}>
          {horas !== null
            ? t('partyProposal.forHours', { count: horas })
            : t('partyProposal.hoursPending')}
        </Text>

        {/* ── HORARIO QUE ELIGIÓ EL CLIENTE (Etapa A) ──────────────────────
            Solo informativo, y deliberadamente separado del aviso de agenda:
            arriba se dice que el horario dentro del día NO está comprobado
            (`agenda_horaria: 'no_evaluada'`, sin tocar). Esto de aquí es lo
            que el cliente PIDIÓ, no lo que el proveedor confirmó, y el texto
            lo dice con esas palabras.
            Si el servicio todavía no tiene hora propia, no se pinta nada: la
            línea de horas de arriba sigue siendo toda la información. */}
        {(() => {
          const hora   = horaPorServicio.get(id) ?? null;
          const agenda = agendaDeServicio(hora, horas);
          if (!agenda) return null;

          const diaSig = t('partyNeeds.scheduleNextDay');
          const diaAnt = t('partyNeeds.schedulePrevDay');
          const rango  = `${hitoTexto(agenda.inicio, diaSig, diaAnt)} – ${hitoTexto(agenda.fin, diaSig, diaAnt)}`;

          // Comida, renta, fotografía y terrazas: ventana de servicio. No se
          // les habla de escenario ni de montaje de tarima, y se dice que
          // pueden coincidir con la música.
          if (!isStagePerformanceCategory(sv.categoria)) {
            return (
              <View style={s.horario}>
                <View style={s.horarioFila}>
                  <Text style={s.horarioEtiqueta}>{t('partyProposal.scheduleYours')}</Text>
                  <Text style={s.horarioValor}>{rango}</Text>
                </View>
                <Text style={s.horarioNota}>{t('partyNeeds.scheduleServiceWindow', {
                  desde: hitoTexto(agenda.inicio, diaSig, diaAnt),
                  hasta: hitoTexto(agenda.fin, diaSig, diaAnt),
                })}</Text>
              </View>
            );
          }

          return (
            <View style={s.horario}>
              <View style={s.horarioFila}>
                <Text style={s.horarioEtiquetaFuerte}>
                  {t('partyNeeds.schedulePerformance')}
                </Text>
                <Text style={s.horarioValorFuerte}>{rango}</Text>
              </View>

              <View style={s.horarioFila}>
                <Text style={s.horarioEtiqueta}>{t('partyNeeds.scheduleSetup')}</Text>
                <Text style={s.horarioValor}>
                  {`≈ ${hitoTexto(agenda.montaje, diaSig, diaAnt)}`}
                </Text>
              </View>

              <View style={s.horarioFila}>
                <Text style={s.horarioEtiqueta}>{t('partyNeeds.scheduleTeardown')}</Text>
                <Text style={s.horarioValor}>
                  {`≈ ${hitoTexto(agenda.desmontaje, diaSig, diaAnt)}`}
                </Text>
              </View>

              <View style={s.horarioFila}>
                <Text style={s.horarioEtiqueta}>{t('partyNeeds.scheduleOccupies')}</Text>
                <Text style={s.horarioValor}>
                  {agenda.ocupaMinutosSueltos === 0
                    ? t('partyNeeds.scheduleOnlyHours', { horas: agenda.ocupaHoras })
                    : t('partyNeeds.scheduleHoursMinutes', {
                        horas: agenda.ocupaHoras,
                        minutos: agenda.ocupaMinutosSueltos,
                      })}
                </Text>
              </View>

              <Text style={s.horarioNota}>{t('partyProposal.scheduleEstimateNote')}</Text>
            </View>
          );
        })()}

        {/* ── AVISO DE DESCANSOS (T3) ──────────────────────────────────────
            Compacto y sin cifras: en la propuesta el servicio sigue sin
            `break_type` (nace con la cotización), así que dar minutos aquí
            sería inventar un acuerdo. Null para comida, renta, foto, Luz y
            Sonido, comediante y MC. */}
        <BreakSummary
          contractHours={horas}
          breakType={null}
          categoryKey={sv.categoria}
          compacto
        />

        {sv.estado === 'con_opciones' && sv.sugerido ? (
          <>
            {renderCandidato(sv.sugerido, true, `${id}-sugerido`, id)}

            {alts.length > 0 && (
              <>
                <Pressable
                  style={({ pressed }) => [
                    s.verMas,
                    altsVisibles && s.verMasAbierto,
                    pressed && s.verMasPulsado,
                  ]}
                  accessibilityRole="button"
                  accessibilityState={{ expanded: altsVisibles }}
                  onPress={() => setAbierto(p => ({ ...p, [id]: !p[id] }))}
                >
                  <Text style={s.verMasTx} numberOfLines={2}>
                    {t(
                      altsVisibles
                        ? 'partyProposal.alternativesHide'
                        : 'partyProposal.alternatives',
                      { count: alts.length },
                    )}
                  </Text>
                  {/* Indicador de expansion: circulo propio para que se lea
                      como control y no como un adorno del texto. */}
                  <View style={s.verMasIcono}>
                    {altsVisibles
                      ? <ChevronUp size={16} color={COLORS.green} />
                      : <ChevronDown size={16} color={COLORS.green} />}
                  </View>
                </Pressable>
                {altsVisibles &&
                  alts.map((a, j) => renderCandidato(a, false, `${id}-alt-${j}`, id))}
              </>
            )}
          </>
        ) : (
          <View style={s.vacio}>
            <Text style={s.vacioTx}>
              {/* El mensaje lo redacta la RPC; si faltara, se usa el nuestro. */}
              {sv.mensaje ?? (sv.estado === 'duracion_pendiente'
                ? t('partyProposal.statePendingDuration')
                : t('partyProposal.stateNoOption'))}
            </Text>

            {motivos.length > 0 && (
              <View style={s.motivos}>
                <Text style={s.motivosTitle}>{t('partyProposal.reasonsTitle')}</Text>
                {motivos.map(([k, n]) => (
                  <Text key={k} style={s.motivoLinea}>
                    ·  {t(MOTIVO_KEYS[k] ?? 'partyProposal.reasons.other')}
                    {MOTIVO_KEYS[k] ? '' : ` (${k})`}
                    {`  — ${String(n)}`}
                  </Text>
                ))}
              </View>
            )}
          </View>
        )}
      </View>
    );
  };

  // ── Respuesta ausente o inservible ────────────────────────────────────────
  if (!propuesta || servicios.length === 0) {
    return (
      <View style={s.root}>
        <SafeAreaView edges={['top']} style={s.header}>
          <Pressable style={s.backBtn} hitSlop={6} onPress={() => navigation.goBack()}>
            <ArrowLeft size={20} color={COLORS.text} />
          </Pressable>
          <View style={{ flex: 1 }}>
            <Text style={s.headerTitle}>{t('partyProposal.headerTitle')}</Text>
          </View>
        </SafeAreaView>
        <View style={s.scroll}>
          <Text style={s.lead}>{t('partyProposal.empty')}</Text>
          <Button label={t('partyProposal.editNeeds')} onPress={() => navigation.goBack()} />
        </View>
      </View>
    );
  }

  return (
    <View style={s.root}>
      <SafeAreaView edges={['top']} style={s.header}>
        <Pressable style={s.backBtn} hitSlop={6} onPress={() => navigation.goBack()}>
          <ArrowLeft size={20} color={COLORS.text} />
        </Pressable>
        <View style={{ flex: 1 }}>
          <Text style={s.headerTitle}>{t('partyProposal.headerTitle')}</Text>
          <Text style={s.headerSub}>
            {t('partyProposal.headerSub', { count: conOpciones, total: servicios.length })}
          </Text>
        </View>
      </SafeAreaView>

      <ScrollView contentContainerStyle={s.scroll}>
        <Text style={s.lead}>{t('partyProposal.lead')}</Text>

        {/* ── ESTADO DEL GUARDADO DE LA ELECCIÓN (sql/748) ────────────────── */}

        {/* CONFLICTO: decide el cliente, no la app. */}
        {conflicto && (
          <View style={s.conflicto}>
            <View style={s.conflictoTop}>
              <AlertTriangle size={15} color={COLORS.gold} />
              <Text style={s.conflictoTitulo}>{t('partyDraft.conflictTitle')}</Text>
            </View>
            <Text style={s.conflictoTx}>{t('partyDraft.conflictBodyChoice')}</Text>
            <View style={s.conflictoBotones}>
              <View style={s.conflictoBoton}>
                <Button
                  label={t('partyDraft.conflictKeepMine')}
                  onPress={() => { void resolverConLoMio(); }}
                  size="sm"
                />
              </View>
              <View style={s.conflictoBoton}>
                <Button
                  label={t('partyDraft.conflictKeepSaved')}
                  onPress={resolverConLoGuardado}
                  variant="outline"
                  size="sm"
                />
              </View>
            </View>
          </View>
        )}

        {/* Guardando / guardado / error. «Guardado» sólo con confirmación. */}
        {!conflicto && estadoGuardado !== 'inactivo' && (
          <View style={estadoGuardado === 'error' ? s.borradorError : s.borradorFila}>
            {estadoGuardado === 'guardando' && (
              <>
                <ActivityIndicator size="small" color={COLORS.muted2} />
                <Text style={s.borradorTx}>{t('partyDraft.savingChoice')}</Text>
              </>
            )}
            {estadoGuardado === 'guardado' && (
              <>
                <Check size={15} color={COLORS.green} />
                <Text style={s.borradorTx}>{t('partyDraft.savedChoice')}</Text>
              </>
            )}
            {estadoGuardado === 'error' && (
              <>
                <AlertTriangle size={15} color={COLORS.red} />
                <View style={{ flex: 1 }}>
                  <Text style={s.borradorErrorTx}>
                    {falloGuardado ? t(claveDeFallo(falloGuardado)) : t('partyDraft.errors.generic')}
                  </Text>
                  <Text style={s.borradorErrorNota}>{t('partyDraft.errorKeepsLocal')}</Text>
                </View>
                <Pressable
                  onPress={() => { void guardarEleccion(); }}
                  accessibilityRole="button"
                  hitSlop={6}
                >
                  <Text style={s.borradorReintentar}>{t('partyDraft.retry')}</Text>
                </Pressable>
              </>
            )}
          </View>
        )}

        {/* Ya cotizado: el cambio NO se aplicó y se dice exactamente cuál. */}
        {protegidos.length > 0 && (
          <View style={s.protegidos}>
            <View style={s.conflictoTop}>
              <Info size={15} color={COLORS.gold} />
              <Text style={s.conflictoTitulo}>
                {t('partyDraft.protectedTitle', { count: protegidos.length })}
              </Text>
            </View>
            {protegidos.map((p, i) => (
              <Text key={`prot-${p.item_id ?? i}`} style={s.protegidoLinea}>
                {`• ${etiquetaCategoria(p.categoria ?? undefined)}`}
                {p.genero ? ` · ${p.genero}` : ''}
                {typeof p.slot_no === 'number' && p.slot_no > 1 ? ` #${p.slot_no}` : ''}
              </Text>
            ))}
            <Text style={s.conflictoTx}>{t('partyDraft.protectedBody')}</Text>
          </View>
        )}

        {/* Proveedor elegido que ya no existe. No se borra en silencio. */}
        {perdidos.length > 0 && (
          <View style={s.bannerAviso}>
            <AlertTriangle size={15} color={COLORS.gold} />
            <Text style={s.bannerAvisoTx}>
              {perdidos
                .map(p => p.nombre
                  ? t('partyDraft.providerGoneNamed', { nombre: p.nombre })
                  : t('partyDraft.providerGone'))
                .join('\n')}
            </Text>
          </View>
        )}

        {/* ── Resumen del evento ───────────────────────────────────────────
            La RPC ya manda `evento` completo y esta pantalla lo ignoraba por
            entero. Era la causa de que el aviso del horario pareciera una
            contradicción: hablaba de una hora que falta mientras la hora
            general del evento estaba disponible y sin mostrar.
            Cada fila se pinta SÓLO si el dato llega. Nada se rellena. */}
        {filasEvento.length > 0 && (
          <View style={s.evento}>
            <Text style={s.eventoTitulo}>{t('partyProposal.summaryTitle')}</Text>
            {filasEvento.map(f => (
              <View key={f.etiqueta} style={s.eventoFila}>
                <Text style={s.eventoEtiqueta}>{f.etiqueta}</Text>
                <Text style={s.eventoValor} numberOfLines={2}>{f.valor}</Text>
              </View>
            ))}
          </View>
        )}

        {/* Avisos globales redactados por la RPC (ubicación aproximada, etc.) */}
        {avisosGlobales.map((a, i) => (
          <View key={`g-${i}`} style={s.bannerAviso}>
            <AlertTriangle size={15} color={COLORS.gold} />
            <Text style={s.bannerAvisoTx}>{a}</Text>
          </View>
        ))}

        {/* La agenda HORARIA no se evaluó en V1 y hay que decirlo.
            Se prefiere el texto de i18n: `agenda_horaria_motivo` es prosa de
            SQL, sin acentos y en lenguaje técnico ("Todavia no existe hora de
            inicio por servicio: solo se comprobo dia bloqueado y limite
            diario"), y leída en primera posición parecía un error que
            bloqueaba. `agenda_horaria_motivo` sigue llegando en la respuesta
            —útil para diagnosticar— pero ya no se pinta: el texto que ve el
            cliente dice lo mismo en su idioma y sin jerga. */}
        <View style={s.bannerInfo}>
          <Clock size={15} color={COLORS.muted2} />
          <Text style={s.bannerInfoTx}>{t('partyProposal.scheduleNotEvaluated')}</Text>
        </View>

        {servicios.map(sv => renderServicio(sv))}

        {/* ESTIMADO — referencia, nunca un total confirmado. */}
        {estimado && (
          <View style={s.estimado}>
            <Text style={s.estimadoTitle}>{t('partyProposal.estimateTitle')}</Text>

            {typeof estimado.desde_conocido === 'number' && estimado.desde_conocido > 0 ? (
              <Text style={s.estimadoMonto}>
                {estimado.desde_conocido.toLocaleString()}
                {typeof estimado.moneda === 'string' && estimado.moneda
                  ? ` ${estimado.moneda}`
                  : ''}
              </Text>
            ) : (
              <Text style={s.estimadoMonto}>{t('partyProposal.estimateNoPrices')}</Text>
            )}

            {typeof estimado.servicios_por_cotizar === 'number'
              && estimado.servicios_por_cotizar > 0 && (
              <Text style={s.estimadoLinea}>
                {t('partyProposal.estimatePendingQuotes', { count: estimado.servicios_por_cotizar })}
              </Text>
            )}

            {/* Advertencia obligatoria: la suma puede mezclar monedas distintas
                porque price_from no trae la suya. No es un total. */}
            <Text style={s.estimadoAviso}>{t('partyProposal.estimateMixedCurrency')}</Text>

            {typeof estimado.nota === 'string' && !!estimado.nota && (
              <Text style={s.estimadoLinea}>{estimado.nota}</Text>
            )}
          </View>
        )}

        {/* ── Qué sigue ───────────────────────────────────────────────────
            Dice sin rodeos que no se envió nada y que contratar desde aquí
            todavía no existe. Va al final, con el texto completo; la barra
            fija de abajo repite lo esencial sin tener que llegar hasta aquí. */}
        <View style={s.siguiente}>
          <Text style={s.siguienteTitulo}>{t('partyProposal.nextTitle')}</Text>
          {/* El texto cambia según la pantalla GUARDE o no. El de siempre
              decía sólo lo que no se puede hacer, y después de añadir el
              guardado se quedó corto: el cliente elegía un proveedor, su
              elección se guardaba de verdad, y el pie seguía hablando sólo de
              que no se puede cotizar. Ahora, cuando guarda, se le dice que su
              selección está a salvo y que el botón de cotizar llega después. */}
          <Text style={s.siguienteTx}>
            {puedeGuardar
              ? t('partyDraft.nextBodySaved')
              : t('partyProposal.nextBody')}
          </Text>
        </View>
      </ScrollView>

      {/* ── Barra fija ──────────────────────────────────────────────────────
          «Editar mis necesidades» estaba al final del scroll, después de los
          servicios y del estimado: con varios servicios había que bajar mucho
          para encontrarlo, y en el iPhone parecía que no existía ningún botón.
          Fijarlo abajo lo hace alcanzable siempre, y el recordatorio de que
          esto no contrata viaja con él. */}
      <SafeAreaView edges={['bottom']} style={s.barra}>
        <View style={s.soloInfo}>
          <Pencil size={13} color={COLORS.muted2} />
          {/* El texto cambió porque el comportamiento cambió: esta pantalla ya
              GUARDA la elección del cliente. Seguir diciendo "sólo
              informativa" sería mentirle. Lo que sigue sin existir es cotizar
              o contratar desde aquí, y eso es lo que dice el texto nuevo. */}
          <Text style={s.soloInfoTx}>
            {puedeGuardar
              ? t('partyDraft.savesChoiceOnly')
              : t('partyProposal.informativeOnly')}
          </Text>
        </View>
        <Button
          label={t('partyProposal.editNeeds')}
          onPress={() => navigation.goBack()}
          variant="outline"
        />
      </SafeAreaView>
    </View>
  );
}

const s = StyleSheet.create({
  root: { flex: 1, backgroundColor: COLORS.bg },

  header: {
    flexDirection: 'row', alignItems: 'center', gap: 12,
    paddingHorizontal: SPACING.lg, paddingBottom: 12,
  },
  backBtn: {
    width: 40, height: 40, borderRadius: RADIUS.md,
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
  },
  headerTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.text },
  headerSub:   { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, marginTop: 1 },

  scroll: { paddingHorizontal: SPACING.lg, paddingBottom: 48 },
  lead: {
    fontFamily: FONTS.body, fontSize: 13.5, color: COLORS.muted2,
    lineHeight: 19, marginBottom: 14,
  },

  bannerAviso: {
    flexDirection: 'row', alignItems: 'flex-start', gap: 8,
    backgroundColor: 'rgba(255,179,0,0.08)', borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: 'rgba(255,179,0,0.35)',
    padding: 12, marginBottom: 10,
  },
  bannerAvisoTx: {
    flex: 1, fontFamily: FONTS.body, fontSize: 12.5,
    color: COLORS.gold, lineHeight: 17,
  },
  bannerInfo: {
    flexDirection: 'row', alignItems: 'flex-start', gap: 8,
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    padding: 12, marginBottom: 14,
  },
  bannerInfoTx: {
    flex: 1, fontFamily: FONTS.body, fontSize: 12,
    color: COLORS.muted2, lineHeight: 17,
  },

  bloque: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    padding: 14, marginBottom: 14,
  },
  bloqueTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text },
  bloqueSub:   { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, marginTop: 2, marginBottom: 12 },

  // ── Horario elegido por el cliente (Etapa A) ──────────────────────────────
  // Va ANTES de las tarjetas de proveedor y con fondo propio, para que se lea
  // como un dato del servicio y no como un atributo del proveedor sugerido:
  // es lo que el cliente pidió, no lo que nadie confirmó. Sin borde verde a
  // propósito — el verde en esta pantalla significa «elegido».
  horario: {
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    paddingVertical: 10, paddingHorizontal: 12,
    marginTop: -4, marginBottom: 12,
  },
  horarioFila: {
    flexDirection: 'row', alignItems: 'center',
    justifyContent: 'space-between', gap: 10, paddingVertical: 2.5,
  },
  horarioEtiqueta: {
    fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, flexShrink: 1,
  },
  horarioEtiquetaFuerte: {
    fontFamily: FONTS.bodyMedium, fontSize: 12, color: COLORS.text, flexShrink: 1,
  },
  horarioValor: {
    fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, textAlign: 'right',
  },
  horarioValorFuerte: {
    fontFamily: FONTS.bodySemiBold, fontSize: 12.5, color: COLORS.text, textAlign: 'right',
  },
  horarioNota: {
    fontFamily: FONTS.body, fontSize: 10.5, color: COLORS.muted,
    marginTop: 8, lineHeight: 15,
  },

  prov: {
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    padding: 12, marginBottom: 8, gap: 5,
  },
  // Sugerido por el motor: marca SUAVE.
  provSugerido: { borderColor: 'rgba(0,230,118,0.3)' },
  // Elegido por el cliente: marca FUERTE. Su decision pesa mas que la sugerencia.
  provElegido: { borderColor: COLORS.green, borderWidth: 2, backgroundColor: 'rgba(0,230,118,0.08)' },
  provBloqueado: { opacity: 0.55 },

  pills: { flexDirection: 'row', alignItems: 'center', gap: 6, flexShrink: 0 },
  pillElegido: {
    flexDirection: 'row', alignItems: 'center', gap: 4,
    paddingHorizontal: 8, paddingVertical: 3, borderRadius: RADIUS.full,
    backgroundColor: COLORS.green,
  },
  pillElegidoTx: { fontFamily: FONTS.bodySemiBold, fontSize: 10, color: COLORS.bg },
  pillSugerido: {
    paddingHorizontal: 8, paddingVertical: 3, borderRadius: RADIUS.full,
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.35)',
  },
  pillSugeridoTx: { fontFamily: FONTS.bodySemiBold, fontSize: 10, color: COLORS.green },

  // Acciones de la tarjeta. Minimo tactil 44 en las dos.
  //
  // `flexWrap` + `flexBasis: 'auto'` en el principal es la clave del diseno
  // adaptable: con el texto de iOS en grande las dos etiquetas ya no caben en
  // una fila, y antes el que se comprimia era «Elegir este proveedor» porque
  // tenia `flex: 1` (base 0) mientras «Ver perfil» no podia encogerse
  // (`flexShrink` vale 0 por omision en React Native). Resultado: la etiqueta
  // principal se recortaba. Ahora cada boton mide por su contenido y, si no
  // caben juntos, el principal baja a su propia linea a todo lo ancho.
  acciones: {
    flexDirection: 'row', alignItems: 'center', flexWrap: 'wrap',
    gap: 8, marginTop: 10,
  },
  accionSec: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 6,
    minHeight: 44, paddingHorizontal: 12, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border, backgroundColor: COLORS.card,
    flexShrink: 1,
  },
  accionSecTx: {
    fontFamily: FONTS.bodyMedium, fontSize: 12.5, color: COLORS.muted2,
    flexShrink: 1,
  },
  accionPri: {
    flexGrow: 1, flexShrink: 1, flexBasis: 'auto', minWidth: 150,
    alignItems: 'center', justifyContent: 'center',
    minHeight: 44, paddingHorizontal: 12, paddingVertical: 8, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.green, backgroundColor: 'rgba(0,230,118,0.10)',
  },
  accionPriActiva: { backgroundColor: COLORS.green, borderColor: COLORS.green },
  accionPriBloqueada: { borderColor: COLORS.border, backgroundColor: COLORS.card2 },
  accionPriTx: {
    fontFamily: FONTS.bodySemiBold, fontSize: 12.5, color: COLORS.green,
    textAlign: 'center', flexShrink: 1,
  },
  accionPriTxActiva: { color: COLORS.bg },

  bloqueoTx: {
    fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.gold,
    marginTop: 8, lineHeight: 16,
  },
  elegidoNota: {
    fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.muted2,
    marginTop: 8, lineHeight: 16,
  },
  provTop: { flexDirection: 'row', alignItems: 'center', gap: 10 },

  // Avatar cuadrado de 52: proporción 1:1 fija, así una foto apaisada o
  // vertical se recorta con `cover` en vez de deformar la tarjeta.
  avatar: {
    width: 52, height: 52, borderRadius: RADIUS.md,
    backgroundColor: COLORS.card,
  },
  avatarVacio: {
    alignItems: 'center', justifyContent: 'center',
    borderWidth: 1, borderColor: 'rgba(0,230,118,0.25)',
  },
  avatarTx: { fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.green },

  provIdent: { flex: 1, gap: 2 },
  provNombre: { fontFamily: FONTS.bodySemiBold, fontSize: 13.5, color: COLORS.text, lineHeight: 18 },
  pillVerif: {
    paddingHorizontal: 8, paddingVertical: 3, borderRadius: RADIUS.full,
    backgroundColor: 'rgba(0,230,118,0.14)',
  },
  pillVerifTx: { fontFamily: FONTS.bodySemiBold, fontSize: 10, color: COLORS.green },
  provGenero: { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2 },

  fila:   { flexDirection: 'row', alignItems: 'center', gap: 6 },
  // `flex: 1` NO es decorativo: dentro de una fila, un Text de React Native
  // tiene flexShrink 0 por omisión y NO envuelve, así que "Cobertura en tu
  // municipio por confirmar" (45 caracteres en inglés) se recortaba en
  // pantallas pequeñas y con el texto del sistema ampliado. Justo la
  // advertencia que no puede quedar a medias.
  filaTx: { flex: 1, fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, lineHeight: 17 },

  precioCaja: { marginTop: 4, marginBottom: 2 },
  precio:     { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.text },
  precioNota: { fontFamily: FONTS.body, fontSize: 10.5, color: COLORS.muted, marginTop: 1 },
  precioPorCotizar: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.muted2 },

  faltanTx: {
    fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted,
    marginTop: 4, lineHeight: 16,
  },

  // Antes era texto gris con una flecha y nadie lo reconocia como un control:
  // las alternativas quedaban plegadas y parecia que la tarjeta no tenia mas
  // botones. Ahora es un boton con borde, fondo y su indicador de expansion.
  verMas: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    gap: 10, minHeight: 44,
    paddingVertical: 10, paddingHorizontal: 12, marginTop: 6, marginBottom: 2,
    borderRadius: RADIUS.md, borderWidth: 1, borderColor: COLORS.border,
    backgroundColor: COLORS.card,
  },
  // Abierto se marca con el borde verde del tema, igual que el resto de la
  // pantalla, para que se entienda que esta desplegado sin leer el texto.
  verMasAbierto: { borderColor: 'rgba(0,230,118,0.35)' },
  verMasPulsado: { backgroundColor: COLORS.card2 },
  // `flexShrink: 1` es obligatorio: «Ocultar las 4 alternativas» no entra en
  // una fila estrecha y en React Native el valor por omision es 0, asi que sin
  // esto el texto se recorta en vez de envolver.
  verMasTx: {
    fontFamily: FONTS.bodySemiBold, fontSize: 12.5, color: COLORS.text,
    flexShrink: 1,
  },
  verMasIcono: {
    width: 26, height: 26, borderRadius: RADIUS.full,
    alignItems: 'center', justifyContent: 'center', flexShrink: 0,
    backgroundColor: 'rgba(0,230,118,0.10)',
  },

  vacio: {
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border, padding: 12,
  },
  vacioTx: { fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.muted2, lineHeight: 18 },
  motivos: { marginTop: 10, gap: 2 },
  motivosTitle: { fontFamily: FONTS.bodyMedium, fontSize: 11.5, color: COLORS.muted, marginBottom: 2 },
  motivoLinea:  { fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.muted, lineHeight: 17 },

  estimado: {
    backgroundColor: COLORS.card2, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    padding: 14, marginTop: 4, gap: 4,
  },
  estimadoTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.text },
  estimadoMonto: { fontFamily: FONTS.bodySemiBold, fontSize: 20, color: COLORS.text, marginVertical: 2 },
  estimadoLinea: { fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.muted2, lineHeight: 17 },
  estimadoAviso: { fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.gold, lineHeight: 17 },

  // Resumen del evento
  evento: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    padding: 14, marginBottom: 14, gap: 8,
  },
  eventoTitulo: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.text },
  eventoFila: { flexDirection: 'row', alignItems: 'flex-start', gap: 10 },
  // Etiqueta de ancho fijo para que los valores queden alineados; el valor
  // lleva `flex: 1` y envuelve (en nativo un Text en fila no envuelve solo).
  eventoEtiqueta: {
    width: 104, fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, lineHeight: 17,
  },
  eventoValor: {
    flex: 1, fontFamily: FONTS.bodyMedium, fontSize: 12.5, color: COLORS.text, lineHeight: 17,
  },

  // Qué sigue
  siguiente: {
    backgroundColor: COLORS.card2, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    padding: 14, marginTop: 18, gap: 6,
  },
  siguienteTitulo: { fontFamily: FONTS.bodySemiBold, fontSize: 13.5, color: COLORS.text },
  siguienteTx: { fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.muted2, lineHeight: 18 },

  // Barra fija inferior
  barra: {
    paddingHorizontal: SPACING.lg, paddingTop: 10, gap: 8,
    backgroundColor: COLORS.card, borderTopWidth: 1, borderTopColor: COLORS.border,
  },
  soloInfo: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 6 },
  // Mismo motivo que `filaTx`: son 73 caracteres en español y 78 en inglés
  // dentro de una fila. Sin `flex: 1` no envuelve y se recorta en CUALQUIER
  // teléfono, y lo que se pierde es la leyenda de que no reserva ni cobra.
  soloInfoTx: {
    flex: 1,
    fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted2,
    textAlign: 'center', lineHeight: 16,
  },

  // ── Estado del guardado (sql/748) ─────────────────────────────────────────
  // Mismas medidas que los banners que ya tenía la pantalla, para que no
  // parezca una interfaz distinta pegada encima.
  borradorFila: {
    flexDirection: 'row', alignItems: 'center', gap: 8,
    paddingVertical: 10, paddingHorizontal: 12, marginBottom: 10,
    backgroundColor: COLORS.card, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
  },
  borradorTx: { flex: 1, fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.muted2 },

  borradorError: {
    flexDirection: 'row', alignItems: 'flex-start', gap: 8,
    paddingVertical: 10, paddingHorizontal: 12, marginBottom: 10,
    backgroundColor: COLORS.card, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.red,
  },
  borradorErrorTx:   { fontFamily: FONTS.bodyMedium, fontSize: 12.5, color: COLORS.text },
  borradorErrorNota: { fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.muted2, marginTop: 2 },
  borradorReintentar:{ fontFamily: FONTS.bodySemiBold, fontSize: 12.5, color: COLORS.green },

  conflicto: {
    marginBottom: 10, padding: 12,
    backgroundColor: COLORS.card, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.gold,
  },
  conflictoTop:    { flexDirection: 'row', alignItems: 'center', gap: 8 },
  conflictoTitulo: { flex: 1, fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.text },
  conflictoTx:     { fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.muted2, marginTop: 6, lineHeight: 18 },
  conflictoBotones:{ flexDirection: 'row', gap: 8, marginTop: 10 },
  conflictoBoton:  { flex: 1 },

  protegidos: {
    marginBottom: 10, padding: 12,
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
  },
  protegidoLinea: {
    fontFamily: FONTS.bodyMedium, fontSize: 12.5, color: COLORS.text, marginTop: 4,
  },
});
