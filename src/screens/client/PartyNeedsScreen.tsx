import { packageMinimum, packageCategories } from '../../utils/servicePackages';
// ─────────────────────────────────────────────────────────────────────────────
// PartyNeedsScreen — "¿Qué necesitas para tu fiesta?"
//
// Segundo paso de "Arma mi fiesta". Viene DESPUÉS de PartyBuilderScreen, que
// se queda dedicado únicamente a los datos básicos del evento (tipo, fecha,
// ubicación, hora, invitados, presupuesto). Aquí el cliente elige QUÉ
// servicios necesita — nunca dentro de PartyBuilder.
//
// Flujo:  Home → Arma mi fiesta → PartyBuilder → [esta pantalla]
//         y en una etapa posterior → Propuesta → Cotizar mi fiesta
//
// ── Reutiliza, no reinventa ─────────────────────────────────────────────────
//   · PROVIDER_CATEGORIES — las 11 categorías REALES del catálogo. No se
//     inventa otro catálogo ni se oculta una categoría porque hoy tenga cero
//     proveedores: si está en el catálogo se puede seleccionar, y después el
//     generador podrá responder 'sin_opcion' para ella.
//   · CATEGORY_DETAIL_FIELDS — las preferencias que YA existen por categoría,
//     con el mismo filtro `askClient !== false` que usa QuoteFormScreen: los
//     campos que el proveedor configura en su perfil no se le preguntan al
//     cliente.
//   · El selector de género aparece solo si la categoría tiene más de uno,
//     igual que EventCategoryPickerScreen.
//   · Header de FORMULARIO y chips con el mismo vocabulario visual de
//     PartyBuilderScreen / QuoteFormScreen. Sin librerías nuevas.
//
// ── Lo que hace y lo que NO hace (Fase 1) ───────────────────────────────────
// SÍ llama a `client_suggest_party` (sql/738) en modo 'strict' y navega a
// PartyProposal con la respuesta. Esa RPC es READ-ONLY: no crea
// party_proposals ni party_proposal_items, no manda cotizaciones, no crea
// reservaciones, no cobra y no escribe NADA en la base — su cuerpo instalado
// no contiene una sola sentencia de DML, verificado en el catálogo.
//
// ── Varios servicios de la MISMA categoría ──────────────────────────────────
// `sel` se indexa por un id OPACO de servicio, no por categoría. Eso es lo que
// permite pedir dos grupos musicales (mismo género o distinto), o comida y
// snacks a la vez, cada uno con su género, sus horas y sus preferencias.
// `slot_no` se numera al construir el payload — ver el useMemo de `servicios`.
//
// ── Acordeón: un solo servicio configurándose a la vez ──────────────────────
// `grupo` tiene 52 géneros. Con todos los servicios expandidos a la vez, elegir
// música primero empujaba la configuración de los demás 60+ chips hacia abajo,
// y en un iPhone eso era inusable. Ahora:
//   · `abierta` guarda UN solo id de servicio. Que sea un único valor es
//     lo que garantiza "sólo uno abierto" por construcción, sin lógica de
//     cierre aparte.
//   · Agregar un servicio abre el suyo y cierra el anterior.
//   · El encabezado abre y cierra; la tarjeta cerrada resume categoría, género
//     y duración, y se pinta en ámbar si falta elegir horas.
//   · Cerrar NO borra nada: `sel` vive en la pantalla, no dentro de la tarjeta,
//     así que colapsar sólo deja de pintarla. Quitar un servicio borra
//     EXCLUSIVAMENTE su clave de `sel`.
//
// ── Duración: POR SERVICIO y sin valor por omisión ──────────────────────────
// sql/738 exige `duration_hours` entera de 3 a 12 para CADA servicio en modo
// 'strict', y se niega a asumir una duración o a heredarla del evento. Esta
// pantalla hace lo mismo: el selector arranca VACÍO y «Continuar» queda
// deshabilitado hasta que cada servicio elegido tenga sus horas. Así
// `duracion_requerida` es la red de seguridad del backend, no el camino
// normal de la interfaz.
// ─────────────────────────────────────────────────────────────────────────────
import {
  ArrowLeft,
  AlertTriangle,
  CalendarDays,
  Check,
  Clock,
  ChevronDown,
  ChevronRight,
  ChevronUp,
  Compass,
  Plus,
  X,
} from 'lucide-react-native';
import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  ActivityIndicator,
  Alert,
  KeyboardAvoidingView,
  Platform,
  Pressable,
  ScrollView,
  Text,
  TextInput,
  View,
  StyleSheet,
} from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { useTranslation } from 'react-i18next';
import { COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import { supabase } from '../../config/supabase';
import Button from '../../components/ui/Button';
// Mismo selector de hora que PartyBuilderScreen: la app se siente igual en
// los dos sitios y no se introduce otro control que mantener.
import TimePickerModal from '../../components/ui/TimePickerModal';
// Aviso de música vs descansos. En modo compacto no da cifras: en el armador
// el servicio todavía no tiene `break_type`.
import BreakSummary from '../../components/ui/BreakSummary';
import {
  PROVIDER_CATEGORIES,
  CATEGORY_DETAIL_FIELDS,
  isStagePerformanceCategory,
  type CategoryDetailField,
} from '../../constants/providerCategories';
// Desglose de montaje / presentacion / desmontaje. Aritmetica pura y solo para
// MOSTRAR: espejo de make_busy_range, no valida ni bloquea nada. Ver el
// encabezado de serviceSchedule.ts para por que los 30/45 min son estimaciones.
import { agendaDeServicio, hitoTexto } from '../../utils/serviceSchedule';
// Guardado y recuperacion de la fiesta (sql/748). El contrato vive en un solo
// sitio porque lo comparten esta pantalla y PartyProposal; ver el encabezado
// de partyDraft.ts para la regla de "quien guarda manda el estado completo".
import {
  cargarBorrador,
  diagnosticarTransporte,
  guardarBorrador,
  idDeServicio,
  type Borrador,
  type FalloBorrador,
  type ProtegidoDetalle,
  type ServicioBorrador,
} from '../../utils/partyDraft';

// Las etiquetas de i18n ya traen el emoji dentro ("🎵 Grupo musical"), pero
// `terraza` no lo trae. Se recorta el prefijo no alfanumérico y el emoji se
// pinta por separado desde PROVIDER_CATEGORIES, así las 11 tarjetas quedan
// con el icono en el mismo lugar. Sin escapes \p{...}: Hermes no los necesita.
const LEADING_SYMBOLS = /^[^A-Za-zÁÉÍÓÚÜÑáéíóúüñ0-9]+/;
const cleanLabel = (s: string) => s.replace(LEADING_SYMBOLS, '');

// Para el TÍTULO de la tarjeta se recorta el paréntesis de la etiqueta real:
// "Renta (mesas, sillas, brincolines, carpas)" son 42 caracteres que en un
// iPhone pequeño ocupan 3 líneas y estiran toda la fila de la cuadrícula. No
// es otro catálogo: se deriva de la misma etiqueta de PROVIDER_CATEGORIES, y
// el detalle completo sigue visible al seleccionarla (y en los géneros, donde
// "Renta de brincolines" aparece con su nombre entero).
const PARENTHETICAL = /\s*\([^)]*\)\s*$/;
const cardLabel = (s: string) => cleanLabel(s).replace(PARENTHETICAL, '');

/**
 * Hora de fin de un servicio: "HH:MM" + horas. Aritmética pura, con vuelta de
 * medianoche (una fiesta que empieza a las 23:00 y dura 3 h termina a las
 * 02:00). No se usa para validar nada en el servidor: es solo para decirle al
 * cliente a qué hora acaba cada cosa.
 */
const horaFin = (hora: string, horas: number): string => {
  const [h, m] = hora.split(':').map(Number);
  if (!Number.isFinite(h) || !Number.isFinite(m)) return hora;
  const total = (h * 60 + m + horas * 60) % (24 * 60);
  return `${String(Math.floor(total / 60)).padStart(2, '0')}:${String(total % 60).padStart(2, '0')}`;
};

// `hitoTexto` vive en serviceSchedule.ts: lo comparten esta pantalla y
// PartyProposal, y tener dos copias del formato sería la forma segura de que
// una dijera "(+1 día)" y la otra no.

// Topes REALES de sql/738, no inventados: rechaza más de 12 servicios con
// `demasiados_servicios`, y más de 4 con la misma (categoria, genero) con
// `demasiados_slots`. La interfaz los respeta para que el cliente nunca choque
// contra un error del backend.
const MAX_SERVICIOS = 12;
const MAX_POR_GENERO = 4;

// El rango que acepta sql/738: entero, 3..12, sin fracciones. Se genera desde
// los mismos dos números para que el chip y la validación no puedan separarse.
const HORAS_MIN = 3;
// Restore a short duration only for a package already assigned to this service.
function minimumForSavedService(category: string, details: any, groupId: unknown) {
  return groupId && packageCategories.includes(category) && details?.Paquete &&
    details.package_provider === groupId ? packageMinimum : HORAS_MIN;
}
const HORAS_MAX = 12;
const DURACIONES: number[] = Array.from(
  { length: HORAS_MAX - HORAS_MIN + 1 },
  (_, i) => HORAS_MIN + i,
);

// Los códigos de error que devuelve sql/738, mapeados a su clave de i18n.
// Se declaran los 18 aunque la interfaz no pueda provocar varios de ellos: si
// algún día cambia la pantalla, el mensaje ya existe en vez de caer al
// genérico. `partyNeeds.errors.generic` cubre cualquier código nuevo.
const ERROR_KEYS: Record<string, string> = {
  modo_invalido:             'partyNeeds.errors.modoInvalido',
  event_not_found:           'partyNeeds.errors.eventNotFound',
  not_owner:                 'partyNeeds.errors.notOwner',
  servicios_requeridos:      'partyNeeds.errors.serviciosRequeridos',
  servicio_invalido:         'partyNeeds.errors.servicioInvalido',
  demasiados_servicios:      'partyNeeds.errors.demasiadosServicios',
  payload_demasiado_grande:  'partyNeeds.errors.payloadGrande',
  ubicacion_requerida:       'partyNeeds.errors.ubicacionRequerida',
  categoria_requerida:       'partyNeeds.errors.categoriaRequerida',
  categoria_invalida:        'partyNeeds.errors.categoriaInvalida',
  genero_invalido:           'partyNeeds.errors.generoInvalido',
  slot_no_invalido:          'partyNeeds.errors.slotInvalido',
  category_details_invalido: 'partyNeeds.errors.detallesInvalidos',
  start_time_no_soportado:   'partyNeeds.errors.startTimeNoSoportado',
  duracion_invalida:         'partyNeeds.errors.duracionInvalida',
  duracion_requerida:        'partyNeeds.errors.duracionRequerida',
  servicio_duplicado:        'partyNeeds.errors.servicioDuplicado',
  demasiados_slots:          'partyNeeds.errors.demasiadosSlots',
};

// Distingue un fallo de AUTENTICACIÓN de uno de RED sin adivinar. Un 42501
// (permiso denegado) NO prueba por sí solo que la sesión venció: es cierto que
// `anon` no tiene EXECUTE sobre esta RPC, pero el mismo código puede llegar
// por otra causa. Así que se consulta la sesión, que es el único dato capaz de
// confirmarlo, y se devuelve una clave de i18n YA EXISTENTE:
//   · sin sesión, o con una ya expirada  -> notOwner (habla de sesión caducada)
//   · con sesión y respuesta del servidor (PostgrestError trae `code`)
//     -> el servidor sí contestó, la red no es el problema -> generic
//   · con sesión y sin `code` (el fetch nunca llegó) -> red
// El diagnóstico en sí se mudó a `partyDraft.diagnosticarTransporte`, porque
// PartyProposal necesita exactamente el mismo criterio y duplicarlo habría
// dejado dos versiones divergiendo. Aquí sólo se traduce el veredicto a las
// claves de i18n que esta pantalla ya usaba: el comportamiento no cambia.
async function claveDeFalloDeTransporte(
  err: { code?: unknown } | null | undefined,
): Promise<string> {
  const causa = await diagnosticarTransporte(err);
  if (causa === 'sesion')   return 'partyNeeds.errors.notOwner';
  if (causa === 'servidor') return 'partyNeeds.errors.generic';
  return 'partyNeeds.errors.red';
}

// Los códigos de error de sql/748 (guardado), mapeados a i18n. `version_requerida`
// y `conflicto_de_version` NO se tratan como mensajes y punto: traen la versión
// buena y la pantalla se recarga con ella, así que no aparecen aquí.
const GUARDADO_ERROR_KEYS: Record<string, string> = {
  event_not_found:       'partyDraft.errors.eventNotFound',
  not_owner:             'partyDraft.errors.notOwner',
  servicios_invalidos:   'partyDraft.errors.serviciosInvalidos',
  demasiados_servicios:  'partyDraft.errors.demasiadosServicios',
  demasiados_slots:      'partyDraft.errors.demasiadosSlots',
  categoria_requerida:   'partyDraft.errors.categoriaRequerida',
  slot_no_invalido:      'partyDraft.errors.slotInvalido',
  duracion_invalida:     'partyDraft.errors.duracionInvalida',
  duracion_fuera_de_rango: 'partyDraft.errors.duracionFueraDeRango',
  detalles_invalidos:    'partyDraft.errors.detallesInvalidos',
  group_id_invalido:     'partyDraft.errors.proveedorInvalido',
  proveedor_inexistente: 'partyDraft.errors.proveedorInexistente',
  proveedor_repetido:    'partyDraft.errors.proveedorRepetido',
  servicio_duplicado:    'partyDraft.errors.servicioDuplicado',
  vaciado_no_confirmado: 'partyDraft.errors.vaciadoNoConfirmado',
};

/** Clave de i18n para cualquier fallo de guardado o de recuperación. */
export function claveDeFalloDeBorrador(fallo: FalloBorrador): string {
  if (fallo.tipo === 'transporte') {
    if (fallo.causa === 'sesion')   return 'partyDraft.errors.sesion';
    if (fallo.causa === 'servidor') return 'partyDraft.errors.servidor';
    return 'partyDraft.errors.red';
  }
  if (fallo.tipo === 'contrato') return 'partyDraft.errors.contrato';
  return GUARDADO_ERROR_KEYS[fallo.code] ?? 'partyDraft.errors.generic';
}

// Valida lo que vuelve por parámetros de navegación en vez de confiar en él.
// Un parámetro puede llegar con cualquier forma (una recarga, un enlace
// profundo, una versión vieja de la pantalla), y sembrar el estado con basura
// rompería el payload de la RPC. Lo que no encaje se descarta en silencio: el
// peor caso es empezar con la selección vacía, nunca con una corrupta.
function sembrarSeleccion(v: unknown): Record<string, Servicio> {
  if (!v || typeof v !== 'object' || Array.isArray(v)) return {};
  const out: Record<string, Servicio> = {};

  for (const [clave, bruto] of Object.entries(v as Record<string, unknown>)) {
    if (!bruto || typeof bruto !== 'object' || Array.isArray(bruto)) continue;
    const s = bruto as Record<string, unknown>;

    // FORMATO NUEVO: la categoría viaja DENTRO del objeto y la clave es un id
    // opaco. FORMATO VIEJO (antes de permitir varios por categoría): la clave
    // ERA la categoría y el objeto no la llevaba. Se acepta el viejo y se
    // migra, para no perder una selección a medio viaje por el cambio de
    // formato. Cualquier otra forma se descarta.
    const categoria = typeof s.categoria === 'string' ? s.categoria : clave;
    const cat = PROVIDER_CATEGORIES.find(c => c.key === categoria);
    if (!cat) continue;

    const genero = typeof s.genero === 'string' && cat.genres.includes(s.genero) ? s.genero : null;

    // La duración se revalida contra el mismo rango 3..12 entero. Nunca se
    // acepta un número que la RPC rechazaría.
    const h = s.horas;
    const horas = typeof h === 'number' && Number.isInteger(h) && h >= HORAS_MIN && h <= HORAS_MAX
      ? h
      : null;

    // La hora se revalida con la misma forma que acepta la RPC ("HH:MM").
    // Lo que no encaje se descarta: el peor caso es quedarse sin hora, nunca
    // con una corrupta que luego se guardaría.
    const hb = typeof s.hora === 'string' ? s.hora.trim() : '';
    const hora = /^([01]\d|2[0-3]):[0-5]\d$/.test(hb) ? hb : null;

    const detalles: Record<string, string | string[]> = {};
    if (s.detalles && typeof s.detalles === 'object' && !Array.isArray(s.detalles)) {
      for (const [campo, valor] of Object.entries(s.detalles as Record<string, unknown>)) {
        if (typeof valor === 'string') detalles[campo] = valor;
        else if (Array.isArray(valor)) {
          detalles[campo] = valor.filter((x): x is string => typeof x === 'string');
        }
      }
    }

    out[clave] = { categoria, genero, horas, hora, detalles };
  }

  // Nunca se siembra por encima del tope del backend.
  const claves = Object.keys(out).slice(0, MAX_SERVICIOS);
  const recortado: Record<string, Servicio> = {};
  for (const k of claves) recortado[k] = out[k];
  return recortado;
}

/**
 * Un SERVICIO de la fiesta. Antes `sel` se indexaba por categoría, así que
 * sólo cabía uno por categoría: era la razón de que al elegir «Comida» ya no
 * se pudiera añadir «Snacks y botanas».
 *
 * Ahora la clave de `sel` es un id OPACO y la categoría viaja dentro. El id es
 * opaco a propósito: si la clave fuera `categoria|genero|slot`, cambiar el
 * género obligaría a re-indexar la entrada y arrastraría con ella la tarjeta
 * abierta y su posición de scroll.
 *
 * `slot_no` NO se guarda: se calcula al construir el payload, numerando 1..N
 * dentro de cada grupo (categoría, género). Así es imposible que queden dos
 * servicios con la misma identidad, que es justo lo que el índice
 * `ux_ppi_servicio_unico` de sql/736 y la validación de sql/738 exigen.
 */
type Servicio = {
  categoria: string;
  genero: string | null;
  // null = el cliente todavía no eligió horas. NUNCA se rellena con un valor
  // por omisión: inventar una duración es justo lo que sql/738 prohíbe.
  horas: number | null;
  /**
   * Hora de inicio de ESTE servicio, "HH:MM" (sql/752).
   *
   * null = hereda la hora del evento, que es como se comportaba la app antes
   * de que existieran los horarios individuales. Tampoco se rellena sola:
   * inventarle una hora a un servicio sería decidir por el cliente.
   */
  hora: string | null;
  detalles: Record<string, string | string[]>;
};

export default function PartyNeedsScreen({ navigation, route }: any) {
  const { t } = useTranslation();

  // Contexto que viene de PartyBuilder. Se conserva intacto para poder
  // pasárselo a EventCategoryPicker en la salida secundaria.
  const eventId: string | undefined      = route?.params?.eventId;
  const eventDate: string | undefined    = route?.params?.eventDate;
  const eventAddress: string | undefined = route?.params?.eventAddress;

  // categoría -> selección. Ausente = no seleccionada.
  //
  // Se siembra desde `seleccionInicial`, que es lo que esta pantalla le entregó
  // a PartyBuilder al ir a editar los datos del evento. Hace ese viaje porque
  // React Navigation SACA esta pantalla de la pila al regresar, así que su
  // estado no sobrevive por sí solo. El objeto es JSON plano y serializable.
  const [sel, setSel] = useState<Record<string, Servicio>>(
    () => sembrarSeleccion(route?.params?.seleccionInicial),
  );
  const [cargando, setCargando] = useState(false);

  // ── Oferta REAL por categoría (sql/816) ──────────────────────────────────
  // Antes se podían pedir las 11 categorías aunque no hubiera ni un
  // proveedor: el cliente mandaba su solicitud, esperaba y nunca le llegaba
  // nada. Y como la fiesta no se publica hasta que TODOS respondan, una sola
  // categoría vacía dejaba colgada la fiesta entera (2026-12-27).
  //
  // No hay lista cableada: se CUENTA lo que existe. El día que se den de alta
  // fotógrafos, la categoría se habilita sola.
  const [oferta, setOferta] = useState<Record<string, { en_la_zona: number; en_el_pais: number }> | null>(null);
  const [interesEnviado, setInteresEnviado] = useState<Record<string, boolean>>({});

  useEffect(() => {
    let vivo = true;
    (async () => {
      let estado: string | null = null;
      if (eventId) {
        const { data } = await supabase.from('events')
          .select('event_estado').eq('id', eventId).maybeSingle();
        estado = (data as any)?.event_estado ?? null;
      }
      const { data, error } = await supabase.rpc('party_categories_available', {
        p_state: estado, p_country: null,
      });
      // Si falla, `oferta` se queda en null y TODO se muestra habilitado: ante
      // la duda, nunca bloquear al cliente por un fallo de red.
      if (vivo && !error && data) setOferta(data as any);
    })();
    return () => { vivo = false; };
  }, [eventId]);

  /** Cuántos proveedores hay para esta categoría, sumando sus géneros. */
  const ofertaDe = (generos: string[]) => {
    if (!oferta) return null;
    return generos.reduce(
      (acc, g) => ({
        zona: acc.zona + (oferta[g]?.en_la_zona ?? 0),
        pais: acc.pais + (oferta[g]?.en_el_pais ?? 0),
      }),
      { zona: 0, pais: 0 },
    );
  };

  /** Categoría sin nadie: en vez de una solicitud muerta, se anota el interés. */
  const avisarmeDe = async (cat: { key: string; labelKey: string; genres: string[] }) => {
    const nombre = cleanLabel(t(cat.labelKey));
    if (interesEnviado[cat.key]) return;
    const { data } = await supabase.rpc('request_category_interest', {
      p_category_label: nombre, p_genres: cat.genres,
      p_city: null, p_state: null,
    });
    setInteresEnviado(prev => ({ ...prev, [cat.key]: true }));
    Alert.alert(
      'Te avisamos',
      (data as any)?.ok === false
        ? 'Ya habías pedido esta categoría. Te avisamos en cuanto haya.'
        : `Todavía no tenemos ${nombre} en tu zona. Quedó anotado y te avisamos en cuanto haya.`,
    );
  };

  // Contador para los ids opacos de servicio. Arranca por encima de lo que ya
  // venga sembrado para no reutilizar una clave viva.
  const siguienteId = useRef(1);

  // Candado SÍNCRONO contra toques duplicados. `cargando` es estado: dos
  // toques dentro del mismo frame leen ambos `false`, porque React todavía no
  // confirmó el re-render que deshabilita el botón. Un ref cambia al instante.
  // Se libera en `finally`, así que una excepción no lo deja trabado.
  const enVuelo = useRef(false);

  // Categoría cuyo formulario está desplegado. Un único valor = un solo
  // servicio abierto a la vez, sin tener que cerrar el anterior a mano.
  const [abierta, setAbierta] = useState<string | null>(null);

  // ── GUARDADO EN SUPABASE (sql/748) ────────────────────────────────────────
  // `version` es el seguro contra que dos dispositivos se pisen: llega del
  // getter o del guardado anterior y se reenvía tal cual. Desde el SEGUNDO
  // guardado es obligatoria.
  // Vive en un ref y NO en estado, por dos razones: no se pinta en ninguna
  // parte, y el autoguardado corre desde un `setTimeout` que habría capturado
  // el valor del render en que se programó — usar ese valor viejo provocaría
  // un `conflicto_de_version` contra nosotros mismos. El ref siempre tiene la
  // última.
  const versionRef = useRef<string | null>(null);
  const aplicarVersion = (v: string | null) => {
    versionRef.current = v;
  };

  // Hasta que la carga termine NO se guarda nada. Sin este candado, el
  // autoguardado podría disparar con `sel` todavía vacío y retirar los
  // servicios que el cliente tenía guardados: el bug exacto contra el que
  // sql/748 puso el seguro de vaciado.
  const [cargandoBorrador, setCargandoBorrador] = useState<boolean>(!!eventId);
  const borradorListo = useRef(false);

  // Se recuperó algo? Se dice al cliente en vez de que aparezcan servicios
  // "por arte de magia".
  const [recuperado, setRecuperado] = useState<number>(0);

  // La hora del EVENTO, que es la que heredan los servicios sin hora propia.
  // Viene del getter (`evento.hora`), no se inventa: si no se pudo leer, la
  // pantalla lo dice en vez de mostrar una hora falsa.
  const [horaEvento, setHoraEvento] = useState<string | null>(null);
  const [partyType, setPartyType] = useState<string>();

  /**
   * identidad de servicio -> `group_id` que el cliente ya había elegido.
   *
   * Vive aquí porque el proveedor se elige en PartyProposal, pero el guardado
   * escribe TODAS las columnas del servicio: si esta pantalla guardara sin
   * `group_id`, soltaría al proveedor que el cliente ya había elegido. Así que
   * se conserva y se reenvía en cada guardado.
   */
  const [eleccion, setEleccion] = useState<Record<string, string>>({});

  /**
   * Servicios cuyo proveedor DESAPARECIÓ (lo borraron): la FK ON DELETE SET
   * NULL anuló `group_id` y sólo queda la copia. No se borra la selección del
   * cliente en silencio: se le dice a quién había elegido.
   */
  const [perdidos, setPerdidos] = useState<{ id: string; nombre: string | null }[]>([]);

  /** Elegidos que siguen existiendo pero ya no están disponibles. */
  const [noVigentes, setNoVigentes] = useState<{ id: string; nombre: string | null; motivo: string | null }[]>([]);

  const [estadoGuardado, setEstadoGuardado] =
    useState<'inactivo' | 'guardando' | 'guardado' | 'error'>('inactivo');
  const [falloGuardado, setFalloGuardado] = useState<FalloBorrador | null>(null);

  // Protegidos: servicios ya cotizados que el guardado NO pudo modificar. Se
  // muestran en vez de fingir que el cambio se guardó.
  const [protegidos, setProtegidos] = useState<ProtegidoDetalle[]>([]);

  // El cliente quitó todos sus servicios y hay fiesta guardada: vaciar exige
  // que lo confirme. Nunca se manda `p_permitir_vaciar` por iniciativa propia.
  const [vaciadoPendiente, setVaciadoPendiente] = useState<number>(0);

  /**
   * La fiesta cambió en otro dispositivo mientras este cliente editaba.
   *
   * Se guarda el borrador recargado y se le PREGUNTA qué quiere conservar.
   * Reintentar automáticamente con la versión nueva habría sido cómodo, pero
   * es exactamente "sobrescribir en silencio el cambio del otro dispositivo",
   * que es lo que no debe pasar. Mientras hay conflicto, lo que el cliente
   * tiene en pantalla NO se toca: nada se pierde esperando su decisión.
   */
  const [conflicto, setConflicto] = useState<Borrador | null>(null);

  // Candado de guardado en vuelo + marca de cambios sin guardar. El temporizador
  // del autoguardado se guarda para poder cancelarlo al desmontar.
  const guardando = useRef(false);
  const sucio = useRef(false);
  const temporizador = useRef<ReturnType<typeof setTimeout> | null>(null);

  // Sembrar la pantalla desde la base CAMBIA `sel`, y eso dispararía el
  // autoguardado para volver a escribir exactamente lo que acabamos de leer:
  // una escritura inútil que además haría avanzar la `version`. Se salta ese
  // primer disparo. Cualquier cambio posterior del cliente sí se guarda.
  const omitirProximoAutoguardado = useRef(false);

  // Desplazamiento suave hacia la tarjeta que se acaba de abrir.
  const scrollRef = useRef<React.ComponentRef<typeof ScrollView>>(null);
  const scrollPendiente = useRef<string | null>(null);

  const elegidas = useMemo(() => Object.keys(sel), [sel]);
  const total    = elegidas.length;

  // No se puede desplazar en el mismo gesto: la tarjeta aún no se expandió, así
  // que su altura y su `y` van a cambiar. Se deja pedido y lo ejecuta el
  // onLayout que dispara la relayout.
  const pedirScroll = (key: string) => { scrollPendiente.current = key; };

  const alLayoutBloque = (key: string, y: number) => {
    if (scrollPendiente.current !== key) return;
    // Se consume el pedido ANTES de desplazar: así un onLayout posterior de la
    // misma tarjeta no vuelve a mover la vista y no hay saltos.
    scrollPendiente.current = null;
    // `y` es relativa al contenido del ScrollView, que es lo que scrollTo
    // espera. El margen deja ver el encabezado completo.
    scrollRef.current?.scrollTo({ y: Math.max(0, y - 12), animated: true });
  };

  // Cuántos servicios comparten ya una (categoría, género) concreta.
  const cuantosConGenero = (categoria: string, genero: string | null) =>
    Object.values(sel).filter(s => s.categoria === categoria && s.genero === genero).length;

  /**
   * AÑADE un servicio de esta categoría. Nunca borra.
   *
   * Tocar la cuadrícula ya no alterna: **suma**. Es lo que permite pedir dos
   * grupos musicales, o comida y snacks a la vez. Quitar sigue viviendo sólo
   * en la X de cada tarjeta, el único gesto destructivo de la pantalla, y
   * abrir una tarjeta existente se hace tocando su encabezado.
   */
  const agregarServicio = (categoria: string, generos: string[]) => {
    if (Object.keys(sel).length >= MAX_SERVICIOS) {
      Alert.alert(
        t('partyNeeds.errors.title'),
        t('partyNeeds.limitTotal', { max: MAX_SERVICIOS }),
      );
      return;
    }

    // Con un solo género no hay nada que preguntar: se asume ese. Con varios,
    // arranca sin género (null) y el cliente lo elige dentro de la tarjeta.
    const genero = generos.length === 1 ? generos[0] : null;

    if (cuantosConGenero(categoria, genero) >= MAX_POR_GENERO) {
      Alert.alert(
        t('partyNeeds.errors.title'),
        t('partyNeeds.limitPerGenre', { max: MAX_POR_GENERO }),
      );
      return;
    }

    const id = `srv-${siguienteId.current}`;
    siguienteId.current += 1;

    setSel(prev => ({
      ...prev,
      // Las horas y la hora de inicio SIEMPRE arrancan sin elegir.
      [id]: { categoria, genero, horas: null, hora: null, detalles: {} },
    }));
    setAbierta(id);
    pedirScroll(id);
  };

  // Abre o cierra una tarjeta desde su encabezado. No toca `sel`, así que las
  // selecciones se conservan intactas al colapsar.
  const alternarBloque = (key: string) => {
    const abrir = abierta !== key;
    setAbierta(abrir ? key : null);
    if (abrir) pedirScroll(key);
  };

  // Quita un servicio. Borra SÓLO su clave; los demás no se tocan.
  const quitarServicio = (key: string) => {
    setSel(prev => {
      const next = { ...prev };
      delete next[key];
      return next;
    });
    setAbierta(prev => (prev === key ? null : prev));
  };

  const setHoras = (key: string, horas: number) => {
    setSel(prev => (prev[key]
      // Volver a tocar el mismo chip lo deselecciona: el cliente puede dejarlo
      // sin elegir, y entonces «Continuar» se vuelve a deshabilitar.
      ? { ...prev, [key]: { ...prev[key], horas: prev[key].horas === horas ? null : horas } }
      : prev));
  };

  // ── Hora de inicio de un servicio (sql/752) ───────────────────────────────
  // `null` significa "hereda la hora del evento". Se puede quitar, y entonces
  // vuelve a heredarla: no se fuerza al cliente a decidir servicio por
  // servicio si no quiere.
  const setHora = (key: string, hora: string | null) => {
    setSel(prev => (prev[key] ? { ...prev, [key]: { ...prev[key], hora } } : prev));
  };

  // Qué tarjeta tiene el selector de hora abierto. Un solo valor: el modal es
  // uno y se reutiliza, igual que hace PartyBuilder con el suyo.
  const [horaAbierta, setHoraAbierta] = useState<string | null>(null);

  const setGenero = (key: string, genero: string) => {
    const actual = sel[key];
    if (!actual || actual.genero === genero) return;

    // Cambiar de género mueve el servicio a otro grupo (categoría, género), y
    // ese grupo tiene su propio tope de 4. Sin esta comprobación el cliente
    // podría formar un 5º y chocar con `demasiados_slots` del backend.
    if (cuantosConGenero(actual.categoria, genero) >= MAX_POR_GENERO) {
      Alert.alert(
        t('partyNeeds.errors.title'),
        t('partyNeeds.limitPerGenre', { max: MAX_POR_GENERO }),
      );
      return;
    }
    setSel(prev => (prev[key] ? { ...prev, [key]: { ...prev[key], genero } } : prev));
  };

  const setDetalle = (key: string, campo: string, valor: string | string[]) => {
    setSel(prev =>
      prev[key]
        ? { ...prev, [key]: { ...prev[key], detalles: { ...prev[key].detalles, [campo]: valor } } }
        : prev);
  };

  const toggleMulti = (key: string, campo: string, opcion: string) => {
    setSel(prev => {
      if (!prev[key]) return prev;
      const actual = prev[key].detalles[campo];
      const lista  = Array.isArray(actual) ? actual : [];
      const nueva  = lista.includes(opcion)
        ? lista.filter(x => x !== opcion)
        : [...lista, opcion];
      return { ...prev, [key]: { ...prev[key], detalles: { ...prev[key].detalles, [campo]: nueva } } };
    });
  };

  // El payload EXACTO del contrato de sql/738, verificado contra la función
  // instalada. Es exactamente lo que se envía, derivado del mismo `sel` que
  // pintan las tarjetas: lo que el cliente ve es lo que se consulta.
  //   · `start_time` NO se envía: la RPC lo rechaza si trae valor
  //     (start_time_no_soportado). El horario por servicio es otra etapa.
  //   · `genero` puede ser null y la RPC lo normaliza; entonces filtra por
  //     categoría en vez de por género, que es el comportamiento correcto.
  //   · `slot_no` se NUMERA aquí, 1..N dentro de cada grupo (categoría,
  //     género). No se guarda en el estado: derivarlo garantiza que no haya
  //     dos servicios con la misma identidad (categoria, genero, slot_no),
  //     que es lo que exigen el índice `ux_ppi_servicio_unico` de sql/736 y
  //     la validación `servicio_duplicado` de sql/738.
  const servicios = useMemo(() => {
    const usados = new Map<string, number>();
    return elegidas.map(key => {
      const s = sel[key];
      const grupo = `${s.categoria}|${s.genero ?? ''}`;
      const slot = (usados.get(grupo) ?? 0) + 1;
      usados.set(grupo, slot);
      return {
        categoria:        s.categoria,
        genero:           s.genero,
        slot_no:          slot,
        duration_hours:   s.horas,
        category_details: s.detalles,
        // sql/752 — la hora viaja en ESTA lista para que el `slot_no` se
        // derive UNA sola vez. sql/738 no la admite, así que se quita justo
        // en su llamada; duplicar aquí la numeración de slots sería la forma
        // segura de que las dos listas acabaran hablando de servicios
        // distintos.
        start_time:       s.hora,
      };
    });
  }, [elegidas, sel]);

  // Cuántos servicios elegidos siguen sin horas. Mientras sea > 0 no se llama
  // la RPC: en modo 'strict' sólo provocaría `duracion_requerida`, y el
  // cliente merece enterarse antes de tocar el botón, no después.
  const faltanHoras = useMemo(
    () => elegidas.filter(key => sel[key].horas === null).length,
    [elegidas, sel]);

  const listo = total > 0 && faltanHoras === 0;

  // ── EL PAYLOAD DE sql/748 ─────────────────────────────────────────────────
  // `servicios` (arriba) es el contrato de sql/738 y NO lleva proveedor. El
  // guardado sí lo lleva, porque escribe todas las columnas del servicio: si
  // se omitiera, soltaría al proveedor que el cliente eligió en la pantalla
  // siguiente. Ver la regla en el encabezado de partyDraft.ts.
  const serviciosParaGuardar: ServicioBorrador[] = useMemo(
    () => servicios.map(sv => ({
      categoria:        sv.categoria,
      genero:           sv.genero,
      slot_no:          sv.slot_no,
      duration_hours:   sv.duration_hours,
      category_details: sv.category_details,
      group_id:         eleccion[idDeServicio(sv)] ?? null,
      // sql/752 — la clave viaja SIEMPRE (con hora o con null explícito):
      // esta pantalla es la versión nueva y sabe lo que quiere. El «ausente
      // conserva» de la RPC existe para apps viejas, no para esta.
      start_time:       sv.start_time,
    })),
    [servicios, eleccion]);

  // Cuántos servicios hay GUARDADOS ahora mismo en la base. Es lo que permite
  // saber si quitar todo significa "vaciar una fiesta que existe" (y entonces
  // hay que pedir confirmación) o simplemente "no he elegido nada todavía".
  const vivosGuardados = useRef(0);

  /**
   * Lee del borrador SÓLO la elección de proveedor y los avisos, sin tocar los
   * servicios de la pantalla.
   *
   * Hace falta por un caso concreto y fácil de pasar por alto: al ir a «Editar
   * datos del evento» y volver, esta pantalla se REMONTA y recibe sus servicios
   * por parámetro de navegación — pero no la elección de proveedor, que se hace
   * en la pantalla siguiente. Si `eleccion` quedara vacía, el primer
   * autoguardado mandaría `group_id: null` en todos los servicios y soltaría a
   * los proveedores que el cliente ya había elegido. Esto lo impide.
   */
  const leerEleccionYAvisos = (b: Borrador) => {
    const nuevaEleccion: Record<string, string> = {};
    const nuevosPerdidos: { id: string; nombre: string | null }[] = [];
    const nuevosNoVigentes: { id: string; nombre: string | null; motivo: string | null }[] = [];

    for (const s of b.servicios) {
      const id = idDeServicio(s);
      if (s.group_id) nuevaEleccion[id] = s.group_id;
      if (s.proveedor_perdido) {
        nuevosPerdidos.push({ id, nombre: s.proveedor_snapshot?.nombre ?? null });
      } else if (s.proveedor && !s.proveedor.vigente) {
        nuevosNoVigentes.push({
          id,
          nombre: s.proveedor.nombre,
          motivo: s.proveedor.motivo_no_vigente,
        });
      }
    }

    setEleccion(nuevaEleccion);
    setPerdidos(nuevosPerdidos);
    setNoVigentes(nuevosNoVigentes);
    vivosGuardados.current = b.servicios.length;
  };

  /** Reemplaza la selección local por la que está guardada en la base. */
  const sembrarDesdeBorrador = (b: Borrador) => {
    const ordenados = [...b.servicios].sort(
      (a, z) => (a.position ?? 0) - (z.position ?? 0));

    const nuevo: Record<string, Servicio> = {};

    let n = siguienteId.current;
    for (const s of ordenados.slice(0, MAX_SERVICIOS)) {
      // Una categoría que ya no está en el catálogo no se puede pintar ni
      // volver a enviar. Se omite del formulario, pero NO se borra de la base:
      // simplemente esta pantalla no la reenvía... y como el guardado retira
      // lo que no viaja, eso la retiraría. Así que se avisa y no se guarda
      // nada hasta que el cliente toque algo.
      const cat = PROVIDER_CATEGORIES.find(c => c.key === s.categoria);
      if (!cat) continue;

      const genero = s.genero && cat.genres.includes(s.genero) ? s.genero : null;
      // Se revalida contra el mismo rango 3..12: nunca se siembra una duración
      // que la RPC rechazaría al volver a guardar.
      const horas =
        s.duration_hours !== null &&
        Number.isInteger(s.duration_hours) &&
        s.duration_hours >= minimumForSavedService(s.categoria, s.category_details, s.group_id) &&
        s.duration_hours <= HORAS_MAX
          ? s.duration_hours
          : null;

      // Mismo formato de id opaco que usa `agregar` (`srv-N`), y se avanza el
      // contador: así una clave sembrada no puede chocar con una creada
      // después por el cliente.
      nuevo[`srv-${n}`] = {
        categoria: s.categoria,
        genero,
        horas,
        // sql/752 — la hora guardada vuelve tal cual. null = hereda la del
        // evento, que es lo que tienen las fiestas creadas antes de esta etapa.
        hora: s.start_time,
        detalles: s.category_details,
      };
      n += 1;
    }
    siguienteId.current = n;

    // La elección y los avisos salen de la misma lectura: una sola fuente.
    leerEleccionYAvisos(b);

    omitirProximoAutoguardado.current = true;
    setSel(nuevo);
    setRecuperado(Object.keys(nuevo).length);
    sucio.current = false;
  };

  /**
   * Lee lo guardado y, si la pantalla está vacía, lo siembra.
   *
   * Si falla NO se habilita el autoguardado: guardar sin saber qué hay ya en
   * la base podría retirar servicios del cliente, y guardar sin la `version`
   * chocaría con `version_requerida`. Es preferible no guardar que perder algo.
   */
  const cargarYSembrar = async (): Promise<void> => {
    if (!eventId) return;

    // El `await` va PRIMERO a propósito: así ningún setState ocurre de forma
    // síncrona dentro del cuerpo del efecto que llama aquí (regla
    // react-hooks/set-state-in-effect). El estado inicial de
    // `cargandoBorrador` ya es `!!eventId`, así que al entrar no hay nada que
    // marcar; el botón de reintentar sí lo marca, pero eso es un gesto del
    // cliente, no un efecto.
    const r = await cargarBorrador(eventId);
    if (!r.ok) {
      setCargandoBorrador(false);
      setEstadoGuardado('error');
      setFalloGuardado(r.fallo);
      return;
    }

    if (r.valor.status === 'requested') {
      navigation.replace('PartyResult', { eventId });
      return;
    }
    if (typeof r.valor.evento?.tipo === 'string') setPartyType(r.valor.evento.tipo);
    aplicarVersion(r.valor.version);
    // La hora del evento se guarda para poder decir "hereda las 20:00" en vez
    // de un texto vago. Si el contrato no la trae, se queda en null y la
    // pantalla lo dice así.
    {
      const he = r.valor.evento?.hora;
      setHoraEvento(
        typeof he === 'string' && /^\d{1,2}:\d{2}/.test(he) ? he.slice(0, 5) : null,
      );
    }
    // Si esta pantalla YA tiene servicios, vienen de este mismo viaje (el
    // cliente fue a editar los datos del evento y volvió). Lo de la pantalla
    // es más nuevo que lo de la base, así que no se sobreescribe.
    if (r.valor.existe && r.valor.servicios.length > 0 && Object.keys(sel).length === 0) {
      sembrarDesdeBorrador(r.valor);
    } else {
      // La pantalla conserva SUS servicios (vienen del viaje de ida y vuelta a
      // «Editar datos del evento»), pero la elección de proveedor sólo existe
      // en la base: hay que traerla o el siguiente guardado la soltaría.
      leerEleccionYAvisos(r.valor);
    }
    borradorListo.current = true;
    setCargandoBorrador(false);
    setEstadoGuardado('inactivo');
  };

  // ── Recuperar al entrar ───────────────────────────────────────────────────
  // Es lo que hace que cerrar la app por completo y volver no pierda nada.
  useEffect(() => {
    if (!eventId) {
      // Sin evento no hay nada que recuperar ni que guardar. `cargandoBorrador`
      // ya arrancó en false en ese caso, así que no hay estado que tocar aquí.
      borradorListo.current = true;
      return;
    }
    // Recuperar al entrar es exactamente el caso que la regla permite:
    // sincronizar con un sistema externo (la base). Los setState ocurren
    // DESPUÉS del await, en el callback de la promesa, no en el cuerpo del
    // efecto — pero el análisis es estático y no puede verlo.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    void cargarYSembrar();
    // Sólo depende del evento: `sel` se consulta al vuelo a propósito, para que
    // un cambio de selección no vuelva a disparar la carga.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [eventId]);

  /**
   * Guarda en Supabase. `ok` es true SÓLO si la base lo confirmó; si falla,
   * devuelve el fallo (o `conflicto: true`) para que quien llamó decida qué
   * decirle al cliente, en vez de leer un estado que todavía no se actualizó.
   *
   * Un conflicto de versión NO se resuelve solo: se recarga lo guardado y se
   * le pregunta al cliente, porque reintentar con la versión nueva sería
   * exactamente "sobrescribir en silencio el cambio de otro dispositivo".
   */
  const guardarAhora = async (
    opciones?: { permitirVaciar?: boolean },
  ): Promise<{ ok: boolean; fallo?: FalloBorrador; conflicto?: boolean }> => {
    if (!eventId || !borradorListo.current || guardando.current) return { ok: false };

    const permitirVaciar = opciones?.permitirVaciar === true;
    const payload = serviciosParaGuardar;
    if (payload.length === 0 && !permitirVaciar) return { ok: false };

    guardando.current = true;
    setEstadoGuardado('guardando');
    setFalloGuardado(null);
    try {
      const r = await guardarBorrador({
        eventId,
        servicios: payload,
        version: versionRef.current,
        permitirVaciar,
      });

      if (!r.ok) {
        if (r.fallo.tipo === 'rpc'
            && (r.fallo.code === 'conflicto_de_version' || r.fallo.code === 'version_requerida')) {
          const recarga = await cargarBorrador(eventId);
          if (recarga.ok) {
            aplicarVersion(recarga.valor.version);
            setConflicto(recarga.valor);
            setEstadoGuardado('inactivo');
            return { ok: false, conflicto: true };
          }
          setEstadoGuardado('error');
          setFalloGuardado(recarga.fallo);
          return { ok: false, fallo: recarga.fallo };
        }
        setEstadoGuardado('error');
        setFalloGuardado(r.fallo);
        return { ok: false, fallo: r.fallo };
      }

      // Confirmado por la base. Sólo AQUÍ se dice "guardado".
      aplicarVersion(r.valor.version);
      setProtegidos(r.valor.protegidosDetalle);
      vivosGuardados.current = r.valor.vivos;
      sucio.current = false;
      setEstadoGuardado('guardado');
      setVaciadoPendiente(0);
      return { ok: true };
    } finally {
      guardando.current = false;
    }
  };

  // ── Resolver un conflicto entre dispositivos ─────────────────────────────
  // Las dos salidas son explícitas y las elige el cliente. No hay una tercera
  // que decida la app por él.

  /** «Usar lo que tengo aquí»: se guarda encima, porque él lo pidió. */
  const resolverConLoMio = async () => {
    setConflicto(null);
    await guardarAhora();
  };

  /** «Usar lo guardado»: la pantalla se reemplaza por lo que hay en la base. */
  const resolverConLoGuardado = () => {
    if (conflicto) sembrarDesdeBorrador(conflicto);
    setConflicto(null);
    sucio.current = false;
    setEstadoGuardado('inactivo');
  };

  /**
   * Vaciar la fiesta guardada. Es la ÚNICA llamada con
   * `p_permitir_vaciar: true` en toda la app, y sólo se llega aquí desde un
   * botón que el cliente pulsa después de leer cuántos servicios va a perder.
   */
  const confirmarVaciado = () => {
    const cuantos = vaciadoPendiente;
    Alert.alert(
      t('partyDraft.emptyConfirmTitle'),
      t('partyDraft.emptyConfirmBody', { count: cuantos }),
      [
        { text: t('partyDraft.emptyCancel'), style: 'cancel' },
        {
          text: t('partyDraft.emptyConfirm'),
          style: 'destructive',
          onPress: () => { void guardarAhora({ permitirVaciar: true }); },
        },
      ],
    );
  };

  // ── Autoguardado con retardo ──────────────────────────────────────────────
  // 1.2 s después del último cambio. Así elegir género, horas y tres
  // preferencias seguidas es UN guardado y no cinco.
  useEffect(() => {
    if (!eventId || !borradorListo.current) return;

    // Quitar TODO no se autoguarda nunca: vaciar es destructivo y exige que el
    // cliente lo confirme (punto 7 del encargo y el seguro de sql/748).
    if (serviciosParaGuardar.length === 0) {
      setVaciadoPendiente(vivosGuardados.current > 0 ? vivosGuardados.current : 0);
      return;
    }
    setVaciadoPendiente(0);

    // Este cambio vino de sembrar desde la base, no del cliente: no hay nada
    // nuevo que guardar.
    if (omitirProximoAutoguardado.current) {
      omitirProximoAutoguardado.current = false;
      return;
    }

    sucio.current = true;
    if (temporizador.current) clearTimeout(temporizador.current);
    temporizador.current = setTimeout(() => { void guardarAhora(); }, 1200);

    return () => {
      if (temporizador.current) clearTimeout(temporizador.current);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [serviciosParaGuardar, eventId]);

  // Al desmontar se cancela el temporizador pendiente. No se dispara un
  // guardado de despedida: una pantalla que se desmonta puede tener el estado
  // a medias, y guardar eso es justo el accidente que el seguro de vaciado
  // existe para impedir.
  useEffect(() => () => {
    if (temporizador.current) clearTimeout(temporizador.current);
  }, []);

  const continuar = async () => {
    // El candado SÍNCRONO va primero: en un doble toque dentro del mismo
    // frame, `cargando` todavía valdría false y entrarían las dos llamadas.
    if (enVuelo.current || !listo) return;

    // El evento canónico es obligatorio: sql/738 autoriza comparando
    // events.client_id con auth.uid(), así que sin eventId no hay nada que
    // consultar. No se crea un evento aquí ni se inventa un identificador.
    if (!eventId) {
      Alert.alert(t('partyNeeds.errors.title'), t('partyNeeds.errors.sinEvento'));
      return;
    }

    enVuelo.current = true;
    setCargando(true);
    try {
      // ── Guardar ANTES de consultar ────────────────────────────────────────
      // Primero se persiste y sólo después se pide la propuesta: si el motor
      // falla o la pantalla se cierra en medio, lo que el cliente configuró ya
      // está a salvo. Si el guardado no se confirma, NO se avanza: avanzar
      // dejaría a PartyProposal con una `version` que no existe, y cada
      // elección de proveedor chocaría contra `conflicto_de_version`.
      if (temporizador.current) clearTimeout(temporizador.current);
      // Se guarda SIEMPRE, no sólo si hay cambios sin guardar: así la `version`
      // que viaja a PartyProposal está recién confirmada y lo que hay en la
      // base es exactamente el payload que esa pantalla va a reenviar. Una
      // escritura de más es mucho más barata que una elección perdida.
      if (borradorListo.current) {
        const guardado = await guardarAhora();
        if (!guardado.ok) {
          // `guardarAhora` ya dejó el estado en 'error' o abrió el conflicto,
          // y la selección sigue intacta en pantalla. No se pierde nada.
          if (guardado.fallo) {
            Alert.alert(
              t('partyNeeds.errors.title'),
              t(claveDeFalloDeBorrador(guardado.fallo)),
            );
          }
          return;
        }
      }

      const { data, error } = await supabase.rpc('client_suggest_party', {
        p_event_id:  eventId,
        // sql/738 RECHAZA `start_time` con `start_time_no_soportado`, así que
        // se quita aquí. El motor de sugerencias sigue recibiendo exactamente
        // el contrato que verificó su propia auditoría.
        p_servicios: servicios.map(({ start_time, ...resto }) => resto),
        p_mode:      'strict',
      });

      // Falló el transporte. Sesión vencida y falla de red se diagnostican
      // por separado en vez de culpar siempre a la conexión.
      if (error) {
        Alert.alert(
          t('partyNeeds.errors.title'),
          t(await claveDeFalloDeTransporte(error)),
        );
        return;
      }

      // El contrato SIEMPRE devuelve un objeto con `ok`. Cualquier otra forma
      // (null, arreglo, escalar) se trata como respuesta inválida en vez de
      // intentar renderizarla y arriesgar una pantalla con datos a medias.
      if (!data || typeof data !== 'object' || Array.isArray(data) || !('ok' in data)) {
        Alert.alert(t('partyNeeds.errors.title'), t('partyNeeds.errors.respuestaInvalida'));
        return;
      }

      if (data.ok !== true) {
        const code = typeof data.error === 'string' ? data.error : '';
        Alert.alert(
          t('partyNeeds.errors.title'),
          t(ERROR_KEYS[code] ?? 'partyNeeds.errors.generic'),
        );
        return;
      }

      // `servicios` tiene que ser un arreglo para que la propuesta tenga algo
      // que pintar. Si no lo es, el contrato no es el que se verificó.
      if (!Array.isArray(data.servicios)) {
        Alert.alert(t('partyNeeds.errors.title'), t('partyNeeds.errors.respuestaInvalida'));
        return;
      }

      // El botón vuelve a estar activo al regresar, así que el reintento es
      // simplemente tocarlo otra vez: no se cachea ninguna respuesta.
      navigation.navigate('PartyProposal', {
        partyType,
        propuesta: data,
        eventId,
        eventDate,
        eventAddress,
        // ── Lo que PartyProposal necesita para poder GUARDAR ───────────────
        // La respuesta del motor NO trae `category_details`, así que si esa
        // pantalla guardara a partir de ella borraría las preferencias del
        // cliente. Se le entrega el payload exacto que esta pantalla acaba de
        // persistir, y ella sólo le cambia el `group_id`.
        serviciosGuardados: serviciosParaGuardar,
        version: versionRef.current,
        eleccion,
        // Proveedores que ya no existen: se avisa allí también, donde el
        // cliente está mirando proveedores.
        perdidos,
      });
    } catch (e) {
      // supabase-js normalmente DEVUELVE el error en vez de lanzarlo, pero un
      // fallo de fetch puede propagarse. Se diagnostica igual que arriba en
      // lugar de dejar una promesa rechazada sin atender.
      Alert.alert(
        t('partyNeeds.errors.title'),
        t(await claveDeFalloDeTransporte(e as { code?: unknown })),
      );
    } finally {
      // Se libera SIEMPRE: con éxito, con error controlado y con excepción.
      enVuelo.current = false;
      setCargando(false);
    }
  };

  // Regresa a los datos del evento SIN perder los servicios ya configurados.
  //
  // `popTo` y no `navigate`: en React Navigation 7 (verificado en
  // StackRouter.js) `navigate` sólo reutiliza una ruta existente si el destino
  // es la ruta actual o si se pasa `pop`. En cualquier otro caso EMPUJA una
  // nueva, así que `navigate('PartyBuilder')` dejaría dos PartyBuilder en la
  // pila. `popTo` vuelve a la instancia que ya está ahí —con sus 11 campos
  // intactos, porque nunca se desmontó— y le entrega la selección para que
  // pueda devolvérnosla al avanzar otra vez.
  const volverAEditarEvento = () => {
    const rutas = navigation.getState?.()?.routes ?? [];
    const hayBuilder = rutas.some((r: { name?: string }) => r?.name === 'PartyBuilder');

    if (hayBuilder && typeof navigation.popTo === 'function') {
      navigation.popTo('PartyBuilder', { seleccion: sel }, { merge: true });
      return;
    }
    // Si no hay un PartyBuilder debajo (se entró por otra ruta), el regreso
    // normal. Se pierde la selección, pero no se deja al usuario atrapado.
    navigation.goBack();
  };

  const explorarSolo = () => {
    // Salida secundaria: el flujo tradicional sigue intacto y recibe el mismo
    // contexto que recibía antes desde PartyBuilder.
    navigation.navigate('EventCategoryPicker', { eventId, eventDate, eventAddress });
  };

  // ── Preferencias de una categoría, en versión simple ──────────────────────
  // `key` es el id del SERVICIO; la categoría se saca de él. Antes la clave de
  // `sel` ERA la categoría y esto funcionaba por coincidencia: ahora hay que
  // resolverla, o un servicio no vería sus propias preferencias.
  const renderDetalles = (key: string) => {
    const categoria = sel[key]?.categoria;
    if (!categoria) return null;
    const campos: CategoryDetailField[] = (CATEGORY_DETAIL_FIELDS[categoria] ?? [])
      // Mismo criterio que QuoteFormScreen: askClient:false lo configura el
      // proveedor en su perfil y al cliente no se le pregunta.
      .filter(f => f.askClient !== false);
    if (campos.length === 0) return null;

    return (
      <View style={s.detalles}>
        {campos.map(campo => {
          const valor = sel[key].detalles[campo.key];

          if (campo.type === 'chips' || campo.type === 'multiChips') {
            const multi = campo.type === 'multiChips';
            const lista = Array.isArray(valor) ? valor : [];
            return (
              <View key={campo.key} style={s.campo}>
                <Text style={s.campoLabel}>{t(campo.labelKey)}</Text>
                <View style={s.chipGrid}>
                  {(campo.options ?? []).map(op => {
                    const activo = multi ? lista.includes(op.key) : valor === op.key;
                    return (
                      <Pressable
                        key={op.key}
                        style={[s.chip, activo && s.chipActive]}
                        accessibilityRole={multi ? 'checkbox' : 'radio'}
                        accessibilityState={{ checked: activo }}
                        onPress={() => (multi
                          ? toggleMulti(key, campo.key, op.key)
                          : setDetalle(key, campo.key, valor === op.key ? '' : op.key))}
                      >
                        <Text style={[s.chipText, activo && s.chipTextActive]}>{t(op.labelKey)}</Text>
                      </Pressable>
                    );
                  })}
                </View>
              </View>
            );
          }

          return (
            <View key={campo.key} style={s.campo}>
              <Text style={s.campoLabel}>{t(campo.labelKey)}</Text>
              <TextInput
                style={s.input}
                value={typeof valor === 'string' ? valor : ''}
                onChangeText={v => setDetalle(key, campo.key, v)}
                placeholder={campo.placeholderKey ? t(campo.placeholderKey) : undefined}
                placeholderTextColor={COLORS.muted}
                keyboardType={campo.type === 'number' ? 'number-pad' : 'default'}
                multiline={campo.type === 'text'}
              />
            </View>
          );
        })}
      </View>
    );
  };

  return (
    <View style={s.root}>
      <SafeAreaView edges={['top']} style={s.header}>
        {/* La flecha hace lo mismo que «Editar datos del evento»: regresar
            conservando los servicios. Antes hacía `goBack()` y, con el
            `replace` de PartyBuilder, acababa en Home perdiéndolo todo. */}
        <Pressable
          style={s.backBtn}
          hitSlop={6}
          accessibilityRole="button"
          accessibilityLabel={t('partyNeeds.editEventData')}
          onPress={volverAEditarEvento}
        >
          <ArrowLeft size={20} color={COLORS.text} />
        </Pressable>
        <View style={{ flex: 1 }}>
          <Text style={s.headerTitle}>{t('partyNeeds.headerTitle')}</Text>
          <Text style={s.headerSub}>
            {total === 0
              ? t('partyNeeds.headerSubEmpty')
              : t('partyNeeds.headerSubCount', { count: total })}
          </Text>
        </View>
      </SafeAreaView>

      <KeyboardAvoidingView style={{ flex: 1 }} behavior={Platform.OS === 'ios' ? 'padding' : undefined}>
        <ScrollView
          ref={scrollRef}
          contentContainerStyle={s.scroll}
          keyboardShouldPersistTaps="handled"
        >
          <Text style={s.lead}>{t('partyNeeds.lead')}</Text>

          {/* ── ESTADO DE LA FIESTA GUARDADA (sql/748) ─────────────────────
              Todo lo de aquí es informativo salvo dos acciones explícitas:
              resolver un conflicto y vaciar. Nada se decide por el cliente. */}

          {/* Cargando lo guardado. Hasta que esto termina no se guarda nada. */}
          {cargandoBorrador && (
            <View style={s.borradorFila}>
              <ActivityIndicator size="small" color={COLORS.muted2} />
              <Text style={s.borradorTx}>{t('partyDraft.loading')}</Text>
            </View>
          )}

          {/* Se recuperó la fiesta: se dice, para que los servicios no
              aparezcan sin explicación. */}
          {!cargandoBorrador && recuperado > 0 && !conflicto && (
            <View style={s.borradorOk}>
              <Check size={15} color={COLORS.green} />
              <Text style={s.borradorOkTx}>
                {t('partyDraft.restored', { count: recuperado })}
              </Text>
            </View>
          )}

          {/* CONFLICTO ENTRE DISPOSITIVOS. Las dos salidas las elige él. */}
          {conflicto && (
            <View style={s.conflicto}>
              <View style={s.conflictoTop}>
                <AlertTriangle size={15} color={COLORS.gold} />
                <Text style={s.conflictoTitulo}>{t('partyDraft.conflictTitle')}</Text>
              </View>
              <Text style={s.conflictoTx}>
                {t('partyDraft.conflictBody', { count: conflicto.servicios.length })}
              </Text>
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

          {/* Guardando / guardado / error. «Guardado» sólo aparece cuando
              Supabase lo confirmó: nunca por optimismo. */}
          {!cargandoBorrador && !conflicto && estadoGuardado !== 'inactivo' && (
            <View style={estadoGuardado === 'error' ? s.borradorError : s.borradorFila}>
              {estadoGuardado === 'guardando' && (
                <>
                  <ActivityIndicator size="small" color={COLORS.muted2} />
                  <Text style={s.borradorTx}>{t('partyDraft.saving')}</Text>
                </>
              )}
              {estadoGuardado === 'guardado' && (
                <>
                  <Check size={15} color={COLORS.green} />
                  <Text style={s.borradorTx}>{t('partyDraft.saved')}</Text>
                </>
              )}
              {estadoGuardado === 'error' && (
                <>
                  <AlertTriangle size={15} color={COLORS.red} />
                  <View style={{ flex: 1 }}>
                    <Text style={s.borradorErrorTx}>
                      {falloGuardado ? t(claveDeFalloDeBorrador(falloGuardado)) : t('partyDraft.errors.generic')}
                    </Text>
                    {/* Lo que el cliente lleva NO se ha perdido: sigue en
                        pantalla y se reintenta sin volver a elegir nada. */}
                    <Text style={s.borradorErrorNota}>{t('partyDraft.errorKeepsLocal')}</Text>
                  </View>
                  <Pressable
                    onPress={() => {
                      // Si nunca se pudo leer lo guardado hay que releer antes
                      // de poder guardar; si ya se leyó, basta reintentar.
                      if (borradorListo.current) {
                        void guardarAhora();
                      } else {
                        setCargandoBorrador(true);
                        setFalloGuardado(null);
                        void cargarYSembrar();
                      }
                    }}
                    accessibilityRole="button"
                    hitSlop={6}
                  >
                    <Text style={s.borradorReintentar}>{t('partyDraft.retry')}</Text>
                  </Pressable>
                </>
              )}
            </View>
          )}

          {/* Proveedor que DESAPARECIÓ: la elección no se borra en silencio. */}
          {perdidos.length > 0 && (
            <View style={s.avisoProv}>
              <AlertTriangle size={15} color={COLORS.gold} />
              <Text style={s.avisoProvTx}>
                {perdidos
                  .map(p => p.nombre
                    ? t('partyDraft.providerGoneNamed', { nombre: p.nombre })
                    : t('partyDraft.providerGone'))
                  .join('\n')}
              </Text>
            </View>
          )}

          {/* Proveedor que sigue existiendo pero ya no está disponible. */}
          {noVigentes.length > 0 && (
            <View style={s.avisoProv}>
              <AlertTriangle size={15} color={COLORS.gold} />
              <Text style={s.avisoProvTx}>
                {noVigentes
                  .map(p => t('partyDraft.providerUnavailable', {
                    nombre: p.nombre ?? t('partyDraft.providerNoName'),
                  }))
                  .join('\n')}
              </Text>
            </View>
          )}

          {/* Ya cotizado: el cambio no se pudo aplicar y se dice cuál. */}
          {protegidos.length > 0 && (
            <View style={s.avisoProv}>
              <AlertTriangle size={15} color={COLORS.gold} />
              <Text style={s.avisoProvTx}>
                {t('partyDraft.protectedTitle', { count: protegidos.length })}
              </Text>
            </View>
          )}

          {/* VACIAR — la única acción destructiva, y exige confirmación. */}
          {vaciadoPendiente > 0 && (
            <View style={s.vaciar}>
              <Text style={s.vaciarTx}>
                {t('partyDraft.emptyPending', { count: vaciadoPendiente })}
              </Text>
              <Button
                label={t('partyDraft.emptyAction')}
                onPress={confirmarVaciado}
                variant="danger"
                size="sm"
              />
            </View>
          )}

          <View style={s.grid}>
            {PROVIDER_CATEGORIES.map(cat => {
              // Cuántos servicios de esta categoría lleva ya la fiesta.
              const cuantos = Object.values(sel).filter(x => x.categoria === cat.key).length;
              const activa = cuantos > 0;
              const nombre = cleanLabel(t(cat.labelKey));
              // Sin un solo proveedor en el país: no se ofrece como si
              // existiera. Tocarla anota el interés (sql/816) en vez de
              // mandar una solicitud que nadie va a contestar — y que ademas
              // dejaria colgada la fiesta entera, porque no se publica hasta
              // que TODOS respondan.
              const o = ofertaDe(cat.genres);
              const vacia = o !== null && o.pais === 0;
              return (
                <Pressable
                  key={cat.key}
                  style={({ pressed }) => [s.cat, activa && s.catActive, pressed && s.catPressed]}
                  // "button" y no "checkbox": tocar SUMA un servicio, nunca
                  // desmarca. Anunciarlo como casilla prometería un
                  // comportamiento que no existe.
                  accessibilityRole="button"
                  accessibilityState={{ selected: activa }}
                  accessibilityLabel={
                    activa ? `${nombre}. ${t('partyNeeds.addAnother')}` : nombre
                  }
                  onPress={() => (vacia ? avisarmeDe(cat) : agregarServicio(cat.key, cat.genres))}
                >
                  <View style={[s.catTop, vacia && { opacity: 0.45 }]}>
                    <Text style={s.catEmoji}>{cat.emoji}</Text>
                    {activa && (
                      <View style={s.catCheck}>
                        {/* Con uno, la marca. Con varios, cuántos van: así se
                            ve de un golpe que hay 2 comidas o 3 músicas. */}
                        {cuantos > 1
                          ? <Text style={s.catCount}>{cuantos}</Text>
                          : <Check size={11} color={COLORS.bg} strokeWidth={3} />}
                      </View>
                    )}
                  </View>
                  <Text style={[s.catLabel, activa && s.catLabelActive, vacia && { opacity: 0.45 }]}>
                    {cardLabel(t(cat.labelKey))}
                  </Text>
                  {vacia && (
                    <Text style={s.catPronto}>
                      {interesEnviado[cat.key] ? 'te avisamos' : 'pronto'}
                    </Text>
                  )}
                </Pressable>
              );
            })}
          </View>

          {/* Detalle de cada categoría elegida: SU duración (obligatoria),
              género (si hay más de uno) y sus preferencias reales. Aparece
              debajo de la cuadrícula para no reordenarla mientras el cliente
              va eligiendo.

              A diferencia de la versión anterior, este bloque se pinta para
              TODA categoría elegida: la duración es por servicio y siempre hay
              que preguntarla, aunque la categoría no tenga géneros ni campos. */}
          {elegidas.map(key => {
            const srv = sel[key];
            const cat = PROVIDER_CATEGORIES.find(c => c.key === srv.categoria);
            if (!cat) return null;

            const horas         = srv.horas;
            const expandida     = abierta === key;
            const variosGeneros = cat.genres.length > 1;
            const nombreCat     = cleanLabel(t(cat.labelKey));

            // Con varios servicios de la misma categoría hay que poder
            // distinguir las tarjetas: se numeran dentro de su categoría.
            const deEstaCat  = elegidas.filter(k => sel[k].categoria === srv.categoria);
            const nEnCat     = deEstaCat.indexOf(key) + 1;
            const mostrarNum = deEstaCat.length > 1;
            // `horas === null` en vez de una variable booleana: así TypeScript
            // estrecha el tipo en la rama donde se interpola el número.
            const incompleta    = horas === null;

            return (
              <View
                key={key}
                style={[
                  s.bloque,
                  expandida && s.bloqueAbierto,
                  !expandida && incompleta && s.bloqueIncompleto,
                ]}
                onLayout={e => alLayoutBloque(key, e.nativeEvent.layout.y)}
              >
                {/* Encabezado: abre y cierra. No modifica ninguna selección. */}
                <View style={s.cab}>
                  <Pressable
                    style={s.cabToque}
                    accessibilityRole="button"
                    accessibilityState={{ expanded: expandida }}
                    accessibilityLabel={
                      expandida ? nombreCat : `${nombreCat}. ${t('partyNeeds.tapToConfigure')}`
                    }
                    onPress={() => alternarBloque(key)}
                  >
                    <Text style={s.cabEmoji}>{cat.emoji}</Text>
                    <View style={{ flex: 1 }}>
                      <Text style={s.cabTitulo} numberOfLines={2}>
                        {nombreCat}
                        {mostrarNum ? `  ·  ${t('partyNeeds.serviceIndex', { n: nEnCat })}` : ''}
                      </Text>
                      {/* Resumen siempre visible: género elegido y duración.
                          El género sólo se nombra cuando la categoría tiene
                          MÁS DE UNO: con uno solo se asignó automáticamente y
                          repite lo que ya dice el título ("Comediante ·
                          Comediante", "DJ · DJ"). */}
                      <Text
                        style={[s.cabResumen, incompleta && s.cabResumenFalta]}
                        numberOfLines={2}
                      >
                        {variosGeneros && srv.genero ? `${srv.genero} · ` : ''}
                        {incompleta
                          ? t('partyNeeds.durationPending')
                          : t('partyNeeds.durationHours', { count: horas })}
                      </Text>
                    </View>
                    {expandida
                      ? <ChevronUp size={18} color={COLORS.muted2} />
                      : <ChevronDown size={18} color={incompleta ? COLORS.gold : COLORS.muted2} />}
                  </Pressable>

                  <Pressable
                    style={s.quitar}
                    hitSlop={6}
                    accessibilityRole="button"
                    accessibilityLabel={`${t('partyNeeds.removeService')}: ${nombreCat}`}
                    onPress={() => quitarServicio(key)}
                  >
                    <X size={16} color={COLORS.muted2} />
                  </Pressable>
                </View>

                {expandida && (
                  <View style={s.cuerpo}>
                    {/* Duración de ESTE servicio. Sin preselección: ver cabecera. */}
                    <View style={s.campo}>
                      <Text style={s.campoLabel}>{t('partyNeeds.durationLabel')}</Text>
                      <View style={s.chipGrid}>
                        {DURACIONES.map(h => {
                          const activo = horas === h;
                          return (
                            <Pressable
                              key={h}
                              style={[s.chipH, activo && s.chipActive]}
                              accessibilityRole="radio"
                              accessibilityState={{ checked: activo }}
                              accessibilityLabel={t('partyNeeds.durationHours', { count: h })}
                              onPress={() => setHoras(key, h)}
                            >
                              <Text style={[s.chipText, activo && s.chipTextActive]}>{h}</Text>
                            </Pressable>
                          );
                        })}
                      </View>
                      {incompleta && (
                        <Text style={s.campoAviso}>{t('partyNeeds.durationMissing')}</Text>
                      )}
                    </View>

                    {/* ── HORA DE INICIO DE ESTE SERVICIO (sql/752) ────────
                        Opcional a propósito: sin elegir, el servicio hereda la
                        hora del evento y la pantalla lo dice con esas
                        palabras. Elegirla es lo que permite dos grupos
                        seguidos, un descanso entre ellos o un comediante en
                        medio. Mismo control que PartyBuilder (TimePickerModal)
                        para que la app se sienta igual en los dos sitios. */}
                    <View style={s.campo}>
                      <Text style={s.campoLabel}>{t('partyNeeds.startTimeLabel')}</Text>
                      <View style={s.horaFila}>
                        <Pressable
                          style={[s.horaBtn, !!srv.hora && s.horaBtnActivo]}
                          accessibilityRole="button"
                          accessibilityLabel={srv.hora
                            ? t('partyNeeds.startTimeChange', { hora: srv.hora })
                            : t('partyNeeds.startTimePlaceholder')}
                          onPress={() => setHoraAbierta(key)}
                        >
                          <Clock size={15} color={srv.hora ? COLORS.green : COLORS.muted2} />
                          <Text style={[s.horaTx, !!srv.hora && s.horaTxActivo]}>
                            {srv.hora ?? t('partyNeeds.startTimePlaceholder')}
                          </Text>
                        </Pressable>
                        {!!srv.hora && (
                          <Pressable
                            style={s.horaQuitar}
                            hitSlop={6}
                            accessibilityRole="button"
                            accessibilityLabel={t('partyNeeds.startTimeClear')}
                            onPress={() => setHora(key, null)}
                          >
                            <X size={14} color={COLORS.muted2} />
                          </Pressable>
                        )}
                      </View>
                      {/* ── DESGLOSE DEL HORARIO (Etapa A) ───────────────────
                          Solo informativo. NO valida, NO bloquea y NO compara
                          este servicio con los demás: dos proveedores a la
                          misma hora siguen siendo legítimos. El montaje y el
                          desmontaje son ESTIMACIONES del sistema (espejo de
                          make_busy_range), nunca horarios que el proveedor
                          haya confirmado — de ahí el «≈» y la nota al pie. */}
                      {(() => {
                        if (!srv.hora) {
                          return (
                            <Text style={s.campoNota}>
                              {t('partyNeeds.startTimeInherits', {
                                hora: horaEvento ?? t('partyNeeds.startTimeEventUnknown'),
                              })}
                            </Text>
                          );
                        }
                        if (!horas) {
                          return (
                            <Text style={s.campoNota}>
                              {t('partyNeeds.startTimeNeedsDuration')}
                            </Text>
                          );
                        }

                        const agenda = agendaDeServicio(srv.hora, horas);
                        if (!agenda) {
                          // Hora con un formato que no se pudo leer: se cae al
                          // texto simple de siempre en vez de no decir nada.
                          return (
                            <Text style={s.campoNota}>
                              {t('partyNeeds.startTimeEnds', { hora: horaFin(srv.hora, horas) })}
                            </Text>
                          );
                        }

                        const diaSig = t('partyNeeds.scheduleNextDay');
                        const diaAnt = t('partyNeeds.schedulePrevDay');

                        // Comida, mobiliario, decoración, brincolines, foto y
                        // terrazas: ventana de servicio. Pueden coincidir con
                        // la música, así que no se les habla de escenario ni se
                        // les pinta montaje de tarima.
                        if (!isStagePerformanceCategory(srv.categoria)) {
                          return (
                            <Text style={s.campoNota}>
                              {t('partyNeeds.scheduleServiceWindow', {
                                desde: hitoTexto(agenda.inicio, diaSig, diaAnt),
                                hasta: hitoTexto(agenda.fin, diaSig, diaAnt),
                              })}
                            </Text>
                          );
                        }

                        return (
                          <View style={s.agenda}>
                            <Text style={s.agendaTitulo}>{t('partyNeeds.scheduleTitle')}</Text>

                            <View style={s.agendaFila}>
                              <Text style={s.agendaEtiqueta}>{t('partyNeeds.scheduleSetup')}</Text>
                              <Text style={s.agendaAprox}>
                                {`≈ ${hitoTexto(agenda.montaje, diaSig, diaAnt)}`}
                              </Text>
                            </View>

                            <View style={s.agendaFila}>
                              <Text style={s.agendaEtiquetaFuerte}>
                                {t('partyNeeds.schedulePerformance')}
                              </Text>
                              <Text style={s.agendaValorFuerte}>
                                {`${hitoTexto(agenda.inicio, diaSig, diaAnt)} – ${hitoTexto(agenda.fin, diaSig, diaAnt)}`}
                              </Text>
                            </View>

                            <View style={s.agendaFila}>
                              <Text style={s.agendaEtiqueta}>{t('partyNeeds.scheduleTeardown')}</Text>
                              <Text style={s.agendaAprox}>
                                {`≈ ${hitoTexto(agenda.desmontaje, diaSig, diaAnt)}`}
                              </Text>
                            </View>

                            <View style={s.agendaSep} />

                            <View style={s.agendaFila}>
                              <Text style={s.agendaEtiqueta}>{t('partyNeeds.scheduleOccupies')}</Text>
                              <Text style={s.agendaAprox}>
                                {agenda.ocupaMinutosSueltos === 0
                                  ? t('partyNeeds.scheduleOnlyHours', { horas: agenda.ocupaHoras })
                                  : t('partyNeeds.scheduleHoursMinutes', {
                                      horas: agenda.ocupaHoras,
                                      minutos: agenda.ocupaMinutosSueltos,
                                    })}
                              </Text>
                            </View>

                            {agenda.esEstimacion && (
                              <Text style={s.agendaNota}>
                                {t('partyNeeds.scheduleEstimateNote')}
                              </Text>
                            )}
                          </View>
                        );
                      })()}
                    </View>

                    {/* ── AVISO DE DESCANSOS (T3) ──────────────────────────
                        Modo compacto: aquí el servicio todavía NO tiene tipo
                        de descanso —`break_type` nace con la cotización— así
                        que no se puede dar ninguna cifra sin inventarla. Solo
                        se avisa de que parte del tiempo puede ser descanso y
                        que lo confirma el grupo al cotizar.
                        El componente devuelve null para comida, renta, foto,
                        Luz y Sonido, comediante y MC. */}
                    <BreakSummary
                      contractHours={horas}
                      breakType={null}
                      categoryKey={srv.categoria}
                      compacto
                    />

                    {variosGeneros && (
                      <View style={s.campo}>
                        <Text style={s.campoLabel}>{t('partyNeeds.genreLabel')}</Text>
                        <View style={s.chipGrid}>
                          {cat.genres.map(g => {
                            const activo = srv.genero === g;
                            return (
                              <Pressable
                                key={g}
                                style={[s.chip, activo && s.chipActive]}
                                accessibilityRole="radio"
                                accessibilityState={{ checked: activo }}
                                onPress={() => setGenero(key, g)}
                              >
                                <Text style={[s.chipText, activo && s.chipTextActive]}>{g}</Text>
                              </Pressable>
                            );
                          })}
                        </View>
                      </View>
                    )}

                    {renderDetalles(key)}

                    {/* Añadir otro servicio de la MISMA categoría, sin volver
                        a la cuadrícula: es el camino para pedir dos grupos
                        musicales, o comida y snacks. El nuevo nace con sus
                        propias horas y preferencias, y no toca este. */}
                    <Pressable
                      style={s.agregarOtro}
                      accessibilityRole="button"
                      accessibilityLabel={t('partyNeeds.addAnother')}
                      onPress={() => agregarServicio(srv.categoria, cat.genres)}
                    >
                      <Plus size={15} color={COLORS.green} />
                      <Text style={s.agregarOtroTx}>{t('partyNeeds.addAnother')}</Text>
                    </Pressable>
                  </View>
                )}
              </View>
            );
          })}

          {/* ── ¿Algo más? — agregar OTRA categoría sin subir hasta arriba ──
              Pedido real (2026-12-27): "eliges un norteño y luego te tienes
              que subir hasta arriba para elegir el otro proveedor de otra
              categoría; ahí es donde está más confuso". El botón de más
              arriba solo repite la MISMA categoría; este salta a cualquier
              otra, aquí abajo, donde el cliente ya está parado.

              Las categorías sin un solo proveedor NO se ofrecen como si
              existieran: se marcan y tocarlas anota el interés (sql/816), en
              vez de mandar una solicitud que nadie va a contestar. */}
          {Object.keys(sel).length > 0 && (
            <View style={s.masServicios}>
              <Text style={s.masServiciosTitulo}>¿Algo más para tu fiesta?</Text>
              <View style={s.masServiciosFila}>
                {PROVIDER_CATEGORIES.map(cat => {
                  const o = ofertaDe(cat.genres);
                  const vacia = o !== null && o.pais === 0;
                  const yaPedida = interesEnviado[cat.key];
                  return (
                    <Pressable
                      key={'mas-' + cat.key}
                      style={[s.masChip, vacia && s.masChipVacio]}
                      accessibilityRole="button"
                      accessibilityLabel={
                        vacia
                          ? `${cleanLabel(t(cat.labelKey))}. Todavía no hay en tu zona, toca para que te avisemos.`
                          : `Agregar ${cleanLabel(t(cat.labelKey))}`
                      }
                      onPress={() => (vacia ? avisarmeDe(cat) : agregarServicio(cat.key, cat.genres))}
                    >
                      <Text style={s.masChipTx}>
                        {cat.emoji} {cardLabel(t(cat.labelKey))}
                        {vacia ? (yaPedida ? ' · te avisamos' : ' · pronto') : ''}
                      </Text>
                    </Pressable>
                  );
                })}
              </View>
            </View>
          )}

          {/* El bloque "Tu fiesta hasta ahora" se eliminó: desde el acordeón,
              cada tarjeta cerrada ya muestra su categoría, su género y sus
              horas, así que repetirlo al final sólo añadía desplazamiento.
              `servicios` sigue construyéndose arriba porque es el payload. */}
          <View style={s.antesDelBoton} />

          <Button
            label={t('partyNeeds.continue')}
            onPress={continuar}
            loading={cargando}
            disabled={!listo}
          />
          <Text style={s.footerNote}>
            {faltanHoras > 0
              ? t('partyNeeds.blockedByDuration', { count: faltanHoras })
              : t('partyNeeds.continueNote')}
          </Text>

          {/* Volver a los datos del evento sin perder los servicios. */}
          <Pressable
            style={s.alterna}
            onPress={volverAEditarEvento}
            accessibilityRole="button"
            accessibilityLabel={t('partyNeeds.editEventData')}
          >
            <CalendarDays size={16} color={COLORS.muted2} />
            <Text style={s.alternaTx}>{t('partyNeeds.editEventData')}</Text>
            <ChevronRight size={16} color={COLORS.muted2} />
          </Pressable>

          {/* Salida secundaria — el flujo tradicional sigue disponible */}
          <Pressable style={s.alterna} onPress={explorarSolo} accessibilityRole="button">
            <Compass size={16} color={COLORS.muted2} />
            <Text style={s.alternaTx}>{t('partyNeeds.exploreAlone')}</Text>
            <ChevronRight size={16} color={COLORS.muted2} />
          </Pressable>
        </ScrollView>
      </KeyboardAvoidingView>

      {/* Un solo selector de hora, reutilizado por la tarjeta que lo abrió.
          `horaAbierta` guarda la clave del servicio, así que el modal no
          necesita saber nada más. */}
      <TimePickerModal
        visible={horaAbierta !== null}
        value={(horaAbierta && sel[horaAbierta]?.hora) || horaEvento || '20:00'}
        title={t('partyNeeds.startTimeLabel')}
        onConfirm={hora => {
          if (horaAbierta) setHora(horaAbierta, hora);
          setHoraAbierta(null);
        }}
        onClose={() => setHoraAbierta(null)}
      />
    </View>
  );
}

const s = StyleSheet.create({
  root: { flex: 1, backgroundColor: COLORS.bg },

  // Header de FORMULARIO (theme.ts): botón de regreso enmarcado, título a la
  // izquierda bodySemiBold 16 + subtítulo 12.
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
    lineHeight: 19, marginBottom: 18,
  },

  // Cuadrícula de categorías — se adapta sola: en iPhone pequeño caben 2 por
  // fila, en grande 3, sin medir el ancho de pantalla.
  grid: { flexDirection: 'row', flexWrap: 'wrap', gap: 10, marginBottom: 6 },
  cat: {
    minWidth: 96, flexGrow: 1, flexBasis: '30%',
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 12, paddingTop: 10, paddingBottom: 12,
  },
  catActive:  { backgroundColor: 'rgba(0,230,118,0.10)', borderColor: COLORS.green },
  catPressed: { opacity: 0.6, transform: [{ scale: 0.98 }] },
  catTop: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    minHeight: 24, marginBottom: 6,
  },
  catEmoji: { fontSize: 20 },
  catCheck: {
    width: 18, height: 18, borderRadius: 9, backgroundColor: COLORS.green,
    alignItems: 'center', justifyContent: 'center',
  },
  // Contador de servicios de la categoria, en el mismo circulo que la marca.
  catCount: { fontFamily: FONTS.bodySemiBold, fontSize: 11, color: COLORS.bg, lineHeight: 14 },
  catLabel:       { fontFamily: FONTS.bodyMedium, fontSize: 12.5, color: COLORS.muted2, lineHeight: 16 },
  catLabelActive: { fontFamily: FONTS.bodySemiBold, color: COLORS.green },

  // Tarjeta de servicio (acordeón)
  bloque: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 14, paddingVertical: 10, marginTop: 10,
  },
  bloqueAbierto:    { borderColor: COLORS.green, backgroundColor: 'rgba(0,230,118,0.05)' },
  bloqueIncompleto: { borderColor: 'rgba(255,179,0,0.45)' },

  // Encabezado: zona de toque amplia + botón de quitar separado, para que
  // "abrir" y "quitar" no compitan por el mismo pixel.
  cab:      { flexDirection: 'row', alignItems: 'center', gap: 4 },
  cabToque: {
    flex: 1, flexDirection: 'row', alignItems: 'center', gap: 10,
    minHeight: 44, paddingVertical: 2,
  },
  cabEmoji:  { fontSize: 20 },
  cabTitulo: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text, lineHeight: 19 },
  cabResumen: {
    fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.muted2,
    marginTop: 2, lineHeight: 16,
  },
  cabResumenFalta: { color: COLORS.gold },
  // 44x44: el mínimo táctil recomendado, también con el texto ampliado.
  quitar: { width: 44, height: 44, alignItems: 'center', justifyContent: 'center' },

  cuerpo:   { marginTop: 14 },
  // Area tactil de 44 y texto con flex: en nativo un Text en fila no envuelve.
  agregarOtro: {
    flexDirection: 'row', alignItems: 'center', gap: 8,
    minHeight: 44, paddingVertical: 10, paddingHorizontal: 12,
    borderRadius: RADIUS.md, borderWidth: 1,
    borderColor: 'rgba(0,230,118,0.35)', backgroundColor: 'rgba(0,230,118,0.06)',
    marginTop: 4,
  },
  catPronto: { fontFamily: FONTS.body, fontSize: 9.5, color: COLORS.muted2, marginTop: 2 },
  masServicios: { marginTop: 18, gap: 10 },
  masServiciosTitulo: {
    fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text,
  },
  masServiciosFila: { flexDirection: 'row', flexWrap: 'wrap', gap: 8 },
  masChip: {
    paddingVertical: 9, paddingHorizontal: 12, borderRadius: RADIUS.full,
    borderWidth: 1, borderColor: COLORS.border, backgroundColor: COLORS.card,
  },
  masChipVacio: { opacity: 0.45 },
  masChipTx: { fontFamily: FONTS.bodyMedium, fontSize: 12.5, color: COLORS.text },
  agregarOtroTx: {
    flex: 1, fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.green, lineHeight: 18,
  },
  detalles: { gap: 0 },
  campo:       { marginBottom: 14 },
  campoLabel:  { fontFamily: FONTS.bodyMedium, fontSize: 12.5, color: COLORS.muted2, marginBottom: 8 },

  // Chips — mismo vocabulario que PartyBuilderScreen / QuoteFormScreen
  chipGrid: { flexDirection: 'row', gap: 8, flexWrap: 'wrap' },
  chip: {
    paddingHorizontal: 14, paddingVertical: 9, borderRadius: RADIUS.full,
    backgroundColor: COLORS.card2, borderWidth: 1, borderColor: COLORS.border,
  },
  chipActive:     { backgroundColor: 'rgba(0,230,118,0.12)', borderColor: COLORS.green },
  chipText:       { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2 },
  chipTextActive: { color: COLORS.green },

  // Chip de horas: 10 opciones (3..12) en una sola rejilla. Cuadrado y con
  // minWidth en vez de width fija para que "12" no se recorte cuando el
  // sistema está en tamaño de letra grande.
  chipH: {
    minWidth: 44, paddingHorizontal: 10, paddingVertical: 9,
    borderRadius: RADIUS.full, alignItems: 'center',
    backgroundColor: COLORS.card2, borderWidth: 1, borderColor: COLORS.border,
  },
  campoAviso: {
    fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.gold,
    marginTop: 8, lineHeight: 16,
  },
  // Nota neutra (no es un aviso): explica qué pasa si no se elige hora.
  campoNota: {
    fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.muted2,
    marginTop: 8, lineHeight: 16,
  },

  // ── Hora de inicio por servicio (sql/752) ─────────────────────────────────
  // Mismo vocabulario visual que la fila de hora de PartyBuilderScreen:
  // recuadro card2 con borde, icono a la izquierda, y verde cuando hay valor.
  horaFila: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  horaBtn: {
    flex: 1, flexDirection: 'row', alignItems: 'center', gap: 8,
    paddingVertical: 11, paddingHorizontal: 12,
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
  },
  horaBtnActivo: { borderColor: COLORS.green, backgroundColor: COLORS.greenMuted },
  horaTx:       { fontFamily: FONTS.bodyMedium, fontSize: 13.5, color: COLORS.muted2 },
  horaTxActivo: { color: COLORS.text },
  horaQuitar: {
    width: 34, height: 34, borderRadius: RADIUS.md,
    alignItems: 'center', justifyContent: 'center',
    backgroundColor: COLORS.card2, borderWidth: 1, borderColor: COLORS.border,
  },

  // ── Desglose del horario de una presentación (Etapa A) ────────────────────
  // Recuadro discreto DENTRO del campo, no una tarjeta nueva: es información
  // de apoyo, no un bloque al mismo nivel que los datos que el cliente elige.
  // La presentación va en texto fuerte y el montaje/desmontaje en muted, para
  // que de un vistazo se vea qué eligió él y qué estima Daricefy.
  agenda: {
    marginTop: 10, padding: 12,
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
  },
  agendaTitulo: {
    fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.muted,
    letterSpacing: 0.4, textTransform: 'uppercase', marginBottom: 10,
  },
  agendaFila: {
    flexDirection: 'row', alignItems: 'center',
    justifyContent: 'space-between', gap: 10, paddingVertical: 3,
  },
  agendaEtiqueta: {
    fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.muted2, flexShrink: 1,
  },
  agendaEtiquetaFuerte: {
    fontFamily: FONTS.bodyMedium, fontSize: 12.5, color: COLORS.text, flexShrink: 1,
  },
  agendaAprox: {
    fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.muted2, textAlign: 'right',
  },
  agendaValorFuerte: {
    fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.green, textAlign: 'right',
  },
  agendaSep: {
    height: 1, backgroundColor: COLORS.border, marginVertical: 8,
  },
  agendaNota: {
    fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted,
    marginTop: 10, lineHeight: 15.5,
  },

  input: {
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 14, paddingVertical: 11, minHeight: 44,
    fontFamily: FONTS.body, fontSize: 14, color: COLORS.text,
    textAlignVertical: 'top',
  },

  // El botón necesita aire respecto de la última tarjeta del acordeón, que es
  // el espacio que antes aportaba el bloque de resumen ya eliminado.
  antesDelBoton: { height: 18 },

  footerNote: {
    fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted,
    marginTop: 10, textAlign: 'center', lineHeight: 16,
  },

  alterna: {
    flexDirection: 'row', alignItems: 'center', gap: 8,
    marginTop: 22, paddingVertical: 14, paddingHorizontal: 14,
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
  },
  alternaTx: { flex: 1, fontFamily: FONTS.bodyMedium, fontSize: 13.5, color: COLORS.text },

  // ── Estado de la fiesta guardada (sql/748) ────────────────────────────────
  // Mismo vocabulario visual que el resto: tarjeta card, borde border, textos
  // 12.5-13. Nada llamativo: es estado, no una acción.
  borradorFila: {
    flexDirection: 'row', alignItems: 'center', gap: 8,
    paddingVertical: 10, paddingHorizontal: 12, marginBottom: 10,
    backgroundColor: COLORS.card, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
  },
  borradorTx: { flex: 1, fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.muted2 },

  borradorOk: {
    flexDirection: 'row', alignItems: 'center', gap: 8,
    paddingVertical: 10, paddingHorizontal: 12, marginBottom: 10,
    backgroundColor: COLORS.greenMuted, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.greenGlow,
  },
  borradorOkTx: { flex: 1, fontFamily: FONTS.bodyMedium, fontSize: 12.5, color: COLORS.text },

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
  conflictoTx:     { fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.muted2, marginTop: 6 },
  conflictoBotones:{ flexDirection: 'row', gap: 8, marginTop: 10 },
  conflictoBoton:  { flex: 1 },

  avisoProv: {
    flexDirection: 'row', alignItems: 'flex-start', gap: 8,
    paddingVertical: 10, paddingHorizontal: 12, marginBottom: 10,
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
  },
  avisoProvTx: { flex: 1, fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.text, lineHeight: 18 },

  vaciar: {
    marginBottom: 10, padding: 12, gap: 10,
    backgroundColor: COLORS.card, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.red,
  },
  vaciarTx: { fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.text, lineHeight: 18 },
});
