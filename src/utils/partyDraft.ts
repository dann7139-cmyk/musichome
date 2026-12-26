// ─────────────────────────────────────────────────────────────────────────────
// partyDraft — guardar y recuperar la fiesta en curso ("Arma tu fiesta")
//
// Envuelve las DOS RPC de sql/748, aplicado en produccion el 2026-10-12:
//   · client_save_party_proposal(p_event_id, p_servicios, p_version,
//                                p_permitir_vaciar)
//   · client_get_party_proposal(p_event_id)
//
// Vive aparte de las pantallas porque el contrato lo comparten PartyNeeds
// (categorias, generos, slots, horas, preferencias) y PartyProposal (el
// proveedor elegido). Si cada pantalla lo interpretara a su manera, una
// acabaria pisando lo que guardo la otra.
//
// ── LA REGLA QUE NO SE PUEDE ROMPER ─────────────────────────────────────────
// El guardado es un UPSERT por (categoria, genero, slot_no) y escribe TODAS
// las columnas del servicio. Lo que no se manda, se borra:
//   · sin `group_id`         -> se suelta el proveedor elegido (y su snapshot)
//   · sin `category_details` -> las preferencias se quedan en {}
// Asi que QUIEN GUARDA MANDA EL ESTADO COMPLETO del servicio, nunca un
// fragmento. Por eso `guardarBorrador` exige `ServicioBorrador[]` entero y no
// admite parches parciales: no es comodidad, es lo que evita perder la
// eleccion del cliente al guardar desde otra pantalla.
//
// ── EL CONTROL DE VERSION ───────────────────────────────────────────────────
// El primer guardado de una fiesta va SIN version. Desde el segundo es
// OBLIGATORIA: si se omite, la RPC responde `version_requerida` y NO escribe.
// O sea que una pantalla que no conserve la `version` que devuelve el getter
// funciona la primera vez y falla siempre despues. `version` se guarda tal
// cual llega (texto ISO con microsegundos) y se reenvia sin tocarla.
//
// ── NUNCA SE VACIA SOLO ─────────────────────────────────────────────────────
// Un arreglo vacio con `permitirVaciar` en false lo rechaza la RPC con
// `vaciado_no_confirmado` y no borra nada. Aqui, ademas, `guardarBorrador` se
// niega a enviarlo salvo que quien llama pase `permitirVaciar: true` a
// proposito. Dos cerrojos para lo unico destructivo del flujo.
//
// ── NO ESCRIBE NADA MAS ─────────────────────────────────────────────────────
// Estas dos RPC no crean cotizaciones, reservas, pagos ni avisos — probado en
// las 39 pruebas de sql/749/750 (prueba 34: quotes, reservations y
// notifications no se mueven). Este modulo no llama a ninguna otra.
// ─────────────────────────────────────────────────────────────────────────────
import { supabase } from '../config/supabase';

// ── Tipos del contrato ──────────────────────────────────────────────────────

/** Un servicio tal como lo recibe `p_servicios`. */
export type ServicioBorrador = {
  categoria: string;
  genero: string | null;
  slot_no: number;
  /** null = el cliente todavia no eligio horas. La RPC lo acepta. */
  duration_hours: number | null;
  category_details: Record<string, string | string[]>;
  /** null = servicio sin proveedor elegido (un "hueco"). */
  group_id: string | null;
  /**
   * Hora de inicio de ESTE servicio, "HH:MM" (sql/752).
   *
   * Los tres estados son distintos y la RPC los distingue:
   *   · `undefined` -> la clave NO viaja: la hora guardada se CONSERVA
   *   · `null`      -> la clave viaja en null: la hora se BORRA
   *   · "20:00"     -> se guarda
   *
   * Es opcional a proposito. Asi, si alguna pantalla reenvia un payload que
   * no traia hora, el guardado no la borra por omision. Las pantallas nuevas
   * mandan siempre la clave, con su valor o con null explicito.
   */
  start_time?: string | null;
};

export type ProveedorBorrador = {
  group_id: string | null;
  nombre: string | null;
  ciudad: string | null;
  estado: string | null;
  genero: string | null;
  /** false = existe pero no esta disponible ahora. No se borra la eleccion. */
  vigente: boolean;
  motivo_no_vigente: string | null;
};

export type ServicioRecuperado = ServicioBorrador & {
  /**
   * Al RECUPERAR siempre viene (a diferencia del payload de guardado, donde es
   * opcional): `null` significa que ese servicio hereda la hora del evento.
   */
  start_time: string | null;
  item_id: string | null;
  item_status: string | null;
  quote_id: string | null;
  position: number | null;
  /** Sin proveedor elegido. */
  hueco: boolean;
  /**
   * El proveedor que el cliente habia elegido YA NO EXISTE: la FK
   * ON DELETE SET NULL anulo `group_id` y quedo solo la copia. Distinto de
   * "lo solte yo", que deja los dos en null.
   */
  proveedor_perdido: boolean;
  /** Copia guardada al elegirlo. Es la unica evidencia si lo borraron. */
  proveedor_snapshot: ProveedorBorrador | null;
  /** Datos vivos del proveedor, solo si sigue elegido. */
  proveedor: ProveedorBorrador | null;
};

export type Borrador = {
  existe: boolean;
  proposalId: string | null;
  /** Hay que devolverla tal cual en el proximo guardado. */
  version: string | null;
  status: string | null;
  servicios: ServicioRecuperado[];
  evento: Record<string, unknown> | null;
  /** Servicios retirados que se conservan como historico. */
  historicos: number;
};

export type ProtegidoDetalle = {
  item_id: string | null;
  categoria: string | null;
  genero: string | null;
  slot_no: number | null;
  item_status: string | null;
  quote_id: string | null;
  motivo: string | null;
  /** true = venia en este envio y se descarto; false = vive fuera del envio. */
  en_payload: boolean;
};

export type GuardadoOk = {
  proposalId: string | null;
  version: string | null;
  status: string | null;
  nuevos: number;
  actualizados: number;
  retirados: number;
  protegidos: number;
  protegidosDetalle: ProtegidoDetalle[];
  vivos: number;
};

/**
 * Por que un fallo tipado y no un string: `conflicto_de_version` no es un
 * error que haya que mostrar y olvidar — trae la version buena, y la pantalla
 * la necesita para recargar y rehacer el cambio. Un mensaje plano la perderia.
 */
export type FalloBorrador =
  | { tipo: 'transporte'; causa: 'sesion' | 'red' | 'servidor' }
  | { tipo: 'contrato' }
  | {
      tipo: 'rpc';
      code: string;
      detalle: string | null;
      /** Presente en `conflicto_de_version` y en `version_requerida`. */
      versionActual: string | null;
      /** Presente en `vaciado_no_confirmado`. */
      serviciosActuales: number | null;
      proposalId: string | null;
    };

export type Resultado<T> = { ok: true; valor: T } | { ok: false; fallo: FalloBorrador };

// ── Identidad de un servicio ────────────────────────────────────────────────

/**
 * La MISMA identidad que usan el indice `ux_ppi_servicio_unico` (sql/736), el
 * motor de sugerencias (sql/738) y el UPSERT de sql/748. Se centraliza aqui
 * para que las dos pantallas no puedan calcularla distinto: si una omitiera el
 * genero, dos servicios de la misma categoria se confundirian entre si y la
 * eleccion del cliente saltaria de un servicio a otro.
 */
export const idDeServicio = (s: {
  categoria?: string | null;
  genero?: string | null;
  slot_no?: number | null;
}): string => `${s.categoria ?? '?'}|${s.genero ?? ''}|${s.slot_no ?? 1}`;

// ── Lectores defensivos ─────────────────────────────────────────────────────
// La respuesta llega por la red: nunca se asume su forma. Lo que no encaje se
// degrada a un valor seguro en vez de romper el render.

const comoTexto = (v: unknown): string | null =>
  typeof v === 'string' && v.trim() !== '' ? v : null;

const comoEntero = (v: unknown): number | null =>
  typeof v === 'number' && Number.isInteger(v) ? v : null;

const comoBool = (v: unknown): boolean => v === true;

/**
 * Normaliza una hora a "HH:MM".
 *
 * Postgres devuelve un `time` como "20:00:00" (y a veces con fracciones), pero
 * el selector y la pantalla trabajan con "HH:MM". Se recorta en vez de
 * reformatear para no mover la hora por un error de zona: no hay conversion,
 * solo se toman las dos primeras partes.
 */
const comoHora = (v: unknown): string | null => {
  if (typeof v !== 'string') return null;
  const m = v.trim().match(/^(\d{1,2}):(\d{2})/);
  if (!m) return null;
  const h = Number(m[1]);
  const min = Number(m[2]);
  if (!Number.isInteger(h) || h < 0 || h > 23) return null;
  if (!Number.isInteger(min) || min < 0 || min > 59) return null;
  return `${String(h).padStart(2, '0')}:${m[2]}`;
};

const comoDetalles = (v: unknown): Record<string, string | string[]> => {
  if (!v || typeof v !== 'object' || Array.isArray(v)) return {};
  const out: Record<string, string | string[]> = {};
  for (const [k, val] of Object.entries(v as Record<string, unknown>)) {
    if (typeof val === 'string') out[k] = val;
    else if (Array.isArray(val)) out[k] = val.filter((x): x is string => typeof x === 'string');
  }
  return out;
};

const comoProveedor = (v: unknown): ProveedorBorrador | null => {
  if (!v || typeof v !== 'object' || Array.isArray(v)) return null;
  const p = v as Record<string, unknown>;
  return {
    group_id:          comoTexto(p.group_id),
    nombre:            comoTexto(p.nombre),
    ciudad:            comoTexto(p.ciudad),
    estado:            comoTexto(p.estado),
    genero:            comoTexto(p.genero),
    // FAIL-CLOSED: solo un `true` explicito afirma que esta disponible. Un
    // campo ausente o nulo NO se lee como vigente.
    vigente:           comoBool(p.vigente),
    motivo_no_vigente: comoTexto(p.motivo_no_vigente),
  };
};

const comoProtegidos = (v: unknown): ProtegidoDetalle[] => {
  if (!Array.isArray(v)) return [];
  return v
    .filter((x): x is Record<string, unknown> => !!x && typeof x === 'object' && !Array.isArray(x))
    .map(p => ({
      item_id:     comoTexto(p.item_id),
      categoria:   comoTexto(p.categoria),
      genero:      comoTexto(p.genero),
      slot_no:     comoEntero(p.slot_no),
      item_status: comoTexto(p.item_status),
      quote_id:    comoTexto(p.quote_id),
      motivo:      comoTexto(p.motivo),
      en_payload:  comoBool(p.en_payload),
    }));
};

/**
 * Valida un servicio que llega por PARÁMETRO DE NAVEGACIÓN.
 *
 * No es paranoia: un parámetro puede venir de un enlace profundo, de una
 * recarga en caliente o de una versión anterior de la pantalla. Y aquí el
 * precio de aceptar basura es alto, porque este objeto se reenvía al guardado
 * y el guardado escribe TODAS las columnas: un `category_details` corrupto
 * dejaría las preferencias del cliente en {}.
 */
export const normalizarServicioBorrador = (v: unknown): ServicioBorrador | null => {
  if (!v || typeof v !== 'object' || Array.isArray(v)) return null;
  const s = v as Record<string, unknown>;
  const categoria = comoTexto(s.categoria);
  if (!categoria) return null;
  const slot = comoEntero(s.slot_no);
  const base: ServicioBorrador = {
    categoria,
    genero:           comoTexto(s.genero),
    slot_no:          slot !== null && slot >= 1 ? slot : 1,
    duration_hours:   comoEntero(s.duration_hours),
    category_details: comoDetalles(s.category_details),
    group_id:         comoTexto(s.group_id),
  };
  // La clave de la hora SOLO se incluye si venia. Si no venia, se deja fuera
  // para que el guardado conserve la que ya estaba (ver el tipo).
  if ('start_time' in s) base.start_time = comoHora(s.start_time);
  return base;
};

const comoServicioRecuperado = (v: unknown): ServicioRecuperado | null => {
  if (!v || typeof v !== 'object' || Array.isArray(v)) return null;
  const s = v as Record<string, unknown>;
  const categoria = comoTexto(s.categoria);
  // Sin categoria el servicio no es identificable y no se puede reenviar: se
  // descarta en vez de guardarlo mal despues.
  if (!categoria) return null;
  return {
    categoria,
    genero:             comoTexto(s.genero),
    slot_no:            comoEntero(s.slot_no) ?? 1,
    duration_hours:     comoEntero(s.duration_hours),
    // sql/752 — null significa "hereda la hora del evento".
    start_time:         comoHora(s.start_time),
    category_details:   comoDetalles(s.category_details),
    group_id:           comoTexto(s.group_id),
    item_id:            comoTexto(s.item_id),
    item_status:        comoTexto(s.item_status),
    quote_id:           comoTexto(s.quote_id),
    position:           comoEntero(s.position),
    hueco:              comoBool(s.hueco),
    proveedor_perdido:  comoBool(s.proveedor_perdido),
    proveedor_snapshot: comoProveedor(s.proveedor_snapshot),
    proveedor:          comoProveedor(s.proveedor),
  };
};

// ── Diagnostico de transporte ───────────────────────────────────────────────

/**
 * Distingue sesion vencida, red caida y error del servidor sin adivinar.
 *
 * Un 42501 (permiso denegado) NO prueba por si solo que la sesion expiro:
 * `anon` no tiene EXECUTE sobre estas RPC, pero el mismo codigo puede llegar
 * por otra causa. Asi que se consulta la sesion, que es el unico dato capaz de
 * confirmarlo:
 *   · sin sesion viva                      -> 'sesion'
 *   · con sesion y el error trae `code`    -> el servidor contesto -> 'servidor'
 *   · con sesion y sin `code`              -> el fetch nunca llego  -> 'red'
 */
export async function diagnosticarTransporte(
  err: { code?: unknown } | null | undefined,
): Promise<'sesion' | 'red' | 'servidor'> {
  let sesionViva = false;
  try {
    const { data } = await supabase.auth.getSession();
    const ses = data?.session ?? null;
    // `expires_at` viene en segundos. Si no viene, no se asume que expiro.
    const expiraMs = typeof ses?.expires_at === 'number' ? ses.expires_at * 1000 : null;
    sesionViva = !!ses && (expiraMs === null || expiraMs > Date.now());
  } catch {
    sesionViva = false;
  }

  if (!sesionViva) return 'sesion';
  if (err && typeof err === 'object' && 'code' in err && !!err.code) return 'servidor';
  return 'red';
}

const falloDeTransporte = async (err: unknown): Promise<FalloBorrador> => ({
  tipo: 'transporte',
  causa: await diagnosticarTransporte(err as { code?: unknown }),
});

/** Convierte un `{ok:false, error:...}` de la RPC en un fallo tipado. */
const falloDeRpc = (data: Record<string, unknown>): FalloBorrador => ({
  tipo: 'rpc',
  code: comoTexto(data.error) ?? 'desconocido',
  detalle: comoTexto(data.detalle),
  // `version_actual` viaja en conflicto_de_version y en version_requerida: es
  // lo que permite recargar y rehacer el cambio en vez de perderlo.
  versionActual: comoTexto(data.version_actual),
  serviciosActuales: comoEntero(data.servicios_actuales),
  proposalId: comoTexto(data.proposal_id),
});

// ── Recuperar ───────────────────────────────────────────────────────────────

/**
 * Trae la fiesta guardada de un evento propio. `existe:false` NO es un error:
 * es una fiesta que nunca se guardo, y es justo lo que la pantalla necesita
 * para no ofrecer "Continuar mi fiesta" cuando no hay nada que continuar.
 */
export async function cargarBorrador(eventId: string): Promise<Resultado<Borrador>> {
  try {
    const { data, error } = await supabase.rpc('client_get_party_proposal', {
      p_event_id: eventId,
    });

    if (error) return { ok: false, fallo: await falloDeTransporte(error) };

    if (!data || typeof data !== 'object' || Array.isArray(data) || !('ok' in data)) {
      return { ok: false, fallo: { tipo: 'contrato' } };
    }

    const d = data as Record<string, unknown>;
    if (d.ok !== true) return { ok: false, fallo: falloDeRpc(d) };

    const existe = comoBool(d.existe);
    const servicios = Array.isArray(d.servicios)
      ? d.servicios
          .map(comoServicioRecuperado)
          .filter((x): x is ServicioRecuperado => x !== null)
      : [];

    return {
      ok: true,
      valor: {
        existe,
        proposalId: comoTexto(d.proposal_id),
        version:    comoTexto(d.version),
        status:     comoTexto(d.status),
        servicios,
        evento: d.evento && typeof d.evento === 'object' && !Array.isArray(d.evento)
          ? (d.evento as Record<string, unknown>)
          : null,
        historicos: comoEntero(d.historicos) ?? 0,
      },
    };
  } catch (e) {
    return { ok: false, fallo: await falloDeTransporte(e) };
  }
}

// ── Guardar ─────────────────────────────────────────────────────────────────

export type ArgsGuardar = {
  eventId: string;
  /** El estado COMPLETO de cada servicio. Ver la regla del encabezado. */
  servicios: ServicioBorrador[];
  /** La `version` que devolvio el getter o el guardado anterior. */
  version: string | null;
  /** Solo true cuando el cliente confirmo que quiere vaciar su fiesta. */
  permitirVaciar?: boolean;
};

export async function guardarBorrador(args: ArgsGuardar): Promise<Resultado<GuardadoOk>> {
  const { eventId, servicios, version, permitirVaciar = false } = args;

  // Cerrojo propio, ADEMAS del de la RPC: un arreglo vacio sin confirmacion
  // explicita no sale ni de aqui. Es el unico camino por el que la app podria
  // borrarle la fiesta al cliente por un bug (un guardado que se dispare antes
  // de cargar el estado, o un debounce al desmontar la pantalla).
  if (servicios.length === 0 && !permitirVaciar) {
    return {
      ok: false,
      fallo: {
        tipo: 'rpc',
        code: 'vaciado_no_confirmado',
        detalle: null,
        versionActual: version,
        serviciosActuales: null,
        proposalId: null,
      },
    };
  }

  try {
    const { data, error } = await supabase.rpc('client_save_party_proposal', {
      p_event_id:  eventId,
      p_servicios: servicios,
      // Se manda SIEMPRE, tambien cuando es null: null significa "es la
      // primera vez". Omitir el parametro dejaria que el DEFAULT decidiera, y
      // es mejor que la intencion viaje explicita.
      p_version:   version,
      p_permitir_vaciar: permitirVaciar,
    });

    if (error) return { ok: false, fallo: await falloDeTransporte(error) };

    if (!data || typeof data !== 'object' || Array.isArray(data) || !('ok' in data)) {
      return { ok: false, fallo: { tipo: 'contrato' } };
    }

    const d = data as Record<string, unknown>;
    if (d.ok !== true) return { ok: false, fallo: falloDeRpc(d) };

    return {
      ok: true,
      valor: {
        proposalId:        comoTexto(d.proposal_id),
        version:           comoTexto(d.version),
        status:            comoTexto(d.status),
        nuevos:            comoEntero(d.nuevos) ?? 0,
        actualizados:      comoEntero(d.actualizados) ?? 0,
        retirados:         comoEntero(d.retirados) ?? 0,
        protegidos:        comoEntero(d.protegidos) ?? 0,
        protegidosDetalle: comoProtegidos(d.protegidos_detalle),
        vivos:             comoEntero(d.vivos) ?? 0,
      },
    };
  } catch (e) {
    return { ok: false, fallo: await falloDeTransporte(e) };
  }
}

// ── Hay una fiesta que continuar? (para HomeScreen) ─────────────────────────

export type FiestaEnCurso = {
  eventId: string;
  proposalId: string;
  /** `events.name`, si lo tiene. */
  nombre: string | null;
  fecha: string | null;
  municipio: string | null;
  estado: string | null;
  direccion: string | null;
  /** Servicios vivos. Siempre >= 1: sin ellos no hay nada que continuar. */
  servicios: number;
  /** Cuantos siguen sin proveedor elegido. */
  huecos: number;
  actualizado: string | null;
};

const VIVOS = ['suggested', 'requested'];

/**
 * Busca la fiesta guardada mas reciente del cliente que haya iniciado sesion.
 *
 * Lectura DIRECTA de las tablas, no una RPC nueva: `pp_select_dueno` y
 * `ppi_select_dueno` (sql/736) ya dejan al dueno del evento leer su propia
 * propuesta, asi que RLS es lo que acota el resultado — no un filtro de esta
 * funcion. No se inventa ninguna migracion para esto.
 *
 * Devuelve `null` cuando no hay nada que continuar, que es distinto de un
 * fallo: con `null` la tarjeta simplemente no se pinta.
 */
export async function buscarFiestaEnCurso(): Promise<Resultado<FiestaEnCurso | null>> {
  try {
    // ── 1. Las propuestas vivas del cliente ──────────────────────────────
    // TRES consultas planas en vez de un `select` con recursos embebidos.
    //
    // POR QUE SE CAMBIO: la version anterior pedia
    // `events!inner(...), party_proposal_items(...)` en una sola llamada. Eso
    // junta en una sola pieza la sintaxis de embebido de PostgREST, la
    // resolucion de la FK y la aplicacion de RLS sobre la tabla embebida — y
    // con `!inner`, si la fila embebida no es visible, la fila PRINCIPAL
    // desaparece sin ningun error. Era la unica parte del flujo que no se
    // podia probar sin una sesion de cliente real, y el sintoma (la tarjeta
    // no aparecia al arrancar en frio) apuntaba justo ahi.
    //
    // Tres consultas simples cuestan dos viajes mas, y solo cuando hay algo
    // que continuar, pero cada una es trivialmente correcta y falla de forma
    // visible.
    const prop = await supabase
      .from('party_proposals')
      .select('id, event_id, status, updated_at')
      .neq('status', 'closed')
      .order('updated_at', { ascending: false })
      .limit(10);

    if (prop.error) return { ok: false, fallo: await falloDeTransporte(prop.error) };
    if (!Array.isArray(prop.data)) return { ok: false, fallo: { tipo: 'contrato' } };
    if (prop.data.length === 0) return { ok: true, valor: null };

    const propuestas = prop.data
      .map(f => (f && typeof f === 'object' ? (f as Record<string, unknown>) : null))
      .filter((f): f is Record<string, unknown> => f !== null)
      .map(f => ({
        proposalId: comoTexto(f.id),
        eventId:    comoTexto(f.event_id),
        actualizado: comoTexto(f.updated_at),
      }))
      .filter((p): p is { proposalId: string; eventId: string; actualizado: string | null } =>
        !!p.proposalId && !!p.eventId);

    if (propuestas.length === 0) return { ok: true, valor: null };

    // ── 2. Sus servicios vivos ───────────────────────────────────────────
    const items = await supabase
      .from('party_proposal_items')
      .select('proposal_id, item_status, group_id')
      .in('proposal_id', propuestas.map(p => p.proposalId))
      .in('item_status', VIVOS);

    if (items.error) return { ok: false, fallo: await falloDeTransporte(items.error) };
    if (!Array.isArray(items.data)) return { ok: false, fallo: { tipo: 'contrato' } };

    const porPropuesta = new Map<string, { vivos: number; huecos: number }>();
    for (const bruto of items.data) {
      if (!bruto || typeof bruto !== 'object') continue;
      const it = bruto as Record<string, unknown>;
      const pid = comoTexto(it.proposal_id);
      if (!pid) continue;
      const acc = porPropuesta.get(pid) ?? { vivos: 0, huecos: 0 };
      acc.vivos += 1;
      if (!comoTexto(it.group_id)) acc.huecos += 1;
      porPropuesta.set(pid, acc);
    }

    // La primera (ya vienen ordenadas por fecha de cambio) que tenga al menos
    // un servicio vivo. Una propuesta sin servicios vivos existe pero no hay
    // nada que retomar, asi que se salta en vez de ofrecer una fiesta vacia.
    const elegida = propuestas.find(p => (porPropuesta.get(p.proposalId)?.vivos ?? 0) > 0);
    if (!elegida) return { ok: true, valor: null };

    const cuenta = porPropuesta.get(elegida.proposalId) ?? { vivos: 0, huecos: 0 };

    // ── 3. El evento, para poder decir QUE fiesta es ─────────────────────
    // Si esta consulta falla NO se tira todo: la tarjeta puede pintarse con el
    // conteo de servicios y sin el nombre. Perder el titulo es mucho menos
    // grave que no ofrecer continuar una fiesta que si existe.
    let ev: Record<string, unknown> | null = null;
    const evento = await supabase
      .from('events')
      .select('id, name, event_date, address, event_municipio, event_estado')
      .eq('id', elegida.eventId)
      .limit(1);
    if (!evento.error && Array.isArray(evento.data) && evento.data[0]
        && typeof evento.data[0] === 'object') {
      ev = evento.data[0] as Record<string, unknown>;
    }

    return {
      ok: true,
      valor: {
        eventId:     elegida.eventId,
        proposalId:  elegida.proposalId,
        nombre:      ev ? comoTexto(ev.name) : null,
        fecha:       ev ? comoTexto(ev.event_date) : null,
        municipio:   ev ? comoTexto(ev.event_municipio) : null,
        estado:      ev ? comoTexto(ev.event_estado) : null,
        direccion:   ev ? comoTexto(ev.address) : null,
        servicios:   cuenta.vivos,
        huecos:      cuenta.huecos,
        actualizado: elegida.actualizado,
      },
    };
  } catch (e) {
    return { ok: false, fallo: await falloDeTransporte(e) };
  }
}

/**
 * Descarta la fiesta a medias para que deje de ofrecerse como «Continuar mi
 * fiesta» (sql/800).
 *
 * Existe porque no habia forma de quitar esa tarjeta: las tres funciones del
 * flujo solo avanzan, asi que un borrador abandonado se quedaba ofreciendose
 * para siempre y estorbaba para empezar una fiesta nueva (reportado
 * 2026-12-26).
 *
 * Devuelve `false` en `valor.descartada` cuando el servidor se niega porque
 * todavia hay cotizaciones vivas; en ese caso `cotizacionesVivas` dice cuantas.
 * No es un fallo: es una respuesta legitima que la pantalla debe explicar.
 */
export async function descartarFiestaEnCurso(
  eventId: string,
): Promise<Resultado<{ descartada: boolean; cotizacionesVivas: number }>> {
  try {
    const { data, error } = await supabase.rpc('client_discard_party_proposal', {
      p_event_id: eventId,
    });
    if (error) return { ok: false, fallo: await falloDeTransporte(error) };
    if (!data || typeof data !== 'object') return { ok: false, fallo: { tipo: 'contrato' } };

    const r = data as Record<string, unknown>;
    if (r.ok === true) return { ok: true, valor: { descartada: true, cotizacionesVivas: 0 } };
    if (r.error === 'quotes_live') {
      const n = Number(r.count);
      return {
        ok: true,
        valor: { descartada: false, cotizacionesVivas: Number.isFinite(n) ? n : 1 },
      };
    }
    return {
      ok: false,
      fallo: {
        tipo: 'rpc',
        code: String(r.error ?? 'desconocido'),
        detalle: null,
        versionActual: null,
        serviciosActuales: null,
        proposalId: null,
      },
    };
  } catch (e) {
    return { ok: false, fallo: await falloDeTransporte(e) };
  }
}
