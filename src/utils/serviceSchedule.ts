/**
 * Agenda de UN servicio dentro de la fiesta: a qué hora monta, a qué hora se
 * presenta, a qué hora desmonta y cuánto tiempo ocupa el espacio en total.
 *
 * ── ESTO ES SOLO PARA MOSTRAR ─────────────────────────────────────────────
 * Aritmética pura, sin red ni estado. NO valida nada, NO bloquea nada y NO
 * decide disponibilidad. La autoridad sigue siendo el servidor:
 * `make_busy_range` calcula el rango real y `can_schedule` decide si un
 * proveedor puede. Este archivo existe para que el cliente VEA lo que el
 * servidor ya hace, porque hoy el montaje y el desmontaje son invisibles en
 * la interfaz y eso le hace creer que el hueco que deja entre dos grupos es
 * más grande de lo que es.
 *
 * ── LOS 30 Y 45 MINUTOS SON ESPEJO DE sql (make_busy_range) ───────────────
 *   lower = (fecha + hora) - 30 min
 *   upper = (fecha + hora) + horas + (extras * 75 min) + 45 min
 *
 * Y son ESTIMACIONES DEL SISTEMA, no compromisos del proveedor:
 *   · están escritos a mano dentro de `make_busy_range`, iguales para todos;
 *   · `groups.setup_minutes` existe (un proveedor tiene 60) pero NINGUNA
 *     funcion de la base lo lee todavia, asi que no se usa aqui: leerlo
 *     daria a entender que el motor lo respeta, y no lo respeta.
 * Por eso quien muestre estos valores TIENE que decir que son aproximados.
 * `esEstimacion` viaja en el resultado justo para eso.
 *
 * Si algún día `make_busy_range` cambia esos minutos, hay que cambiarlos aquí
 * también: son dos copias del mismo número y no hay forma de atarlas desde el
 * cliente. Es un espejo consciente, no un descuido.
 *
 * ── LO QUE NO MODELA (a propósito, es la Etapa A) ─────────────────────────
 *   · `break_type`: un contrato de 3 h tipo 'A' (45' toca / 15' descansa)
 *     termina de tocar a los 165 min, no a los 180. `make_busy_range` también
 *     lo ignora y reserva 180, así que esta vista coincide con el servidor.
 *     Alinear las dos cosas es trabajo de otra etapa.
 *   · Las horas extra (`extras`), que se piden durante el evento.
 */

/** Minutos de montaje que `make_busy_range` añade ANTES de la hora de inicio. */
export const MONTAJE_ESTIMADO_MIN = 30;

/** Minutos de desmontaje que `make_busy_range` añade DESPUÉS del final. */
export const DESMONTAJE_ESTIMADO_MIN = 45;

/** Un hito del horario: la hora en "HH:MM" y en qué día cae. */
export interface HitoHorario {
  /** "HH:MM" en 24 h. */
  hora: string;
  /**
   * Día relativo al de la fiesta: 0 el mismo día, 1 el siguiente (un grupo
   * que toca de 23:30 a 02:30 desmonta al día siguiente), -1 el anterior (un
   * servicio que empieza a las 00:15 monta el día previo).
   */
  dia: number;
}

export interface AgendaServicio {
  /** Cuándo empieza a montar (hora de inicio − montaje estimado). */
  montaje: HitoHorario;
  /** Cuándo empieza la presentación: lo que el cliente eligió. */
  inicio: HitoHorario;
  /** Cuándo termina la presentación: inicio + duración. */
  fin: HitoHorario;
  /** Cuándo queda libre el espacio (fin + desmontaje estimado). */
  desmontaje: HitoHorario;
  /** Minutos que el espacio queda ocupado, de montaje a desmontaje. */
  ocupaMinutos: number;
  /** Parte entera de horas de `ocupaMinutos`. */
  ocupaHoras: number;
  /** Minutos sueltos de `ocupaMinutos` (0..59). */
  ocupaMinutosSueltos: number;
  /**
   * Siempre `true` hoy: el montaje y el desmontaje los pone el sistema, no el
   * proveedor. Viaja en el resultado para que la interfaz no pueda olvidarse
   * de decirlo, y para que el día en que un proveedor sí los declare baste
   * con cambiarlo aquí.
   */
  esEstimacion: boolean;
}

/**
 * Un hito con su día, listo para pintar: "23:45", o "03:15 (+1 día)" cuando
 * cae en otro día. Hay que decirlo o el cliente lee 03:15 como si fuera antes
 * de su propia fiesta.
 *
 * Los sufijos llegan ya traducidos: este módulo no conoce i18n, y así la
 * MISMA función sirve a las dos pantallas que muestran horarios sin que
 * ninguna tenga que reimplementar el formato.
 */
export function hitoTexto(
  hito: HitoHorario,
  sufijoDiaSiguiente: string,
  sufijoDiaAnterior: string,
): string {
  if (hito.dia === 0) return hito.hora;
  return `${hito.hora} ${hito.dia > 0 ? sufijoDiaSiguiente : sufijoDiaAnterior}`;
}

const MIN_POR_DIA = 24 * 60;

/** "HH:MM" → minutos desde medianoche. `null` si no es una hora válida. */
function aMinutos(hora: string): number | null {
  const partes = hora.split(':');
  if (partes.length < 2) return null;
  const h = Number(partes[0]);
  const m = Number(partes[1]);
  if (!Number.isInteger(h) || !Number.isInteger(m)) return null;
  if (h < 0 || h > 23 || m < 0 || m > 59) return null;
  return h * 60 + m;
}

/**
 * Minutos (que pueden ser negativos o pasar de 1440) → hito con su día.
 * Se usa `Math.floor` a propósito: con -15 min da día -1 y 23:45, que es lo
 * correcto. Un `%` pelado daría un negativo y pintaría "-1:45".
 */
function aHito(minutos: number): HitoHorario {
  const dia = Math.floor(minutos / MIN_POR_DIA);
  const delDia = minutos - dia * MIN_POR_DIA;
  const hh = String(Math.floor(delDia / 60)).padStart(2, '0');
  const mm = String(delDia % 60).padStart(2, '0');
  return { hora: `${hh}:${mm}`, dia };
}

/**
 * Calcula la agenda de un servicio.
 *
 * @param hora  hora de inicio elegida por el cliente, "HH:MM".
 * @param horas duración de la presentación en horas.
 * @returns `null` si falta el dato o no es válido — quien llama decide qué
 *          mostrar en ese caso, aquí no se inventa una hora.
 */
export function agendaDeServicio(
  hora: string | null | undefined,
  horas: number | null | undefined,
): AgendaServicio | null {
  if (!hora || horas == null) return null;
  if (!Number.isFinite(horas) || horas <= 0) return null;

  const inicioMin = aMinutos(hora);
  if (inicioMin === null) return null;

  const finMin        = inicioMin + Math.round(horas * 60);
  const montajeMin    = inicioMin - MONTAJE_ESTIMADO_MIN;
  const desmontajeMin = finMin + DESMONTAJE_ESTIMADO_MIN;
  const ocupaMinutos  = desmontajeMin - montajeMin;

  return {
    montaje:    aHito(montajeMin),
    inicio:     aHito(inicioMin),
    fin:        aHito(finMin),
    desmontaje: aHito(desmontajeMin),
    ocupaMinutos,
    ocupaHoras:          Math.floor(ocupaMinutos / 60),
    ocupaMinutosSueltos: ocupaMinutos % 60,
    esEstimacion: true,
  };
}
