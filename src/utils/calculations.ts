// ── Tarifa de servicio (comisión plataforma) ──────────────────────────────────
//
// Modelo markup: el cliente paga grupoNeto × (1 + tasa); el grupo recibe 100%
// de su precio neto. La comisión es interna — nunca mostrar montos ni
// porcentajes en UI de cliente ni de grupo.
//
// LA FUENTE DE VERDAD ES `pricing_config` EN LA BASE, que define la tasa POR
// MONEDA y la app lee con usePricingConfig(). Esta constante es solo el
// respaldo para los caminos que todavía no reciben la moneda, y por eso tiene
// que ir al mismo valor que la política vigente: si se queda atrás, dos
// pantallas cotizan distinto lo mismo.
//
// 2026-12-21: baja de 0.20 a 0.15 junto con MXN y USD en la tabla, incluidas
// las horas extra, que hasta hoy seguían al 20% por tener el 1.20 en duro.

/** Markup de plataforma sobre el precio neto del grupo. Respaldo de `pricing_config`. */
export const SERVICE_FEE_RATE = 0.15;

// ── MSI (Meses Sin Intereses) ─────────────────────────────────────────────────
//
// Fee adicional que paga el cliente para financiar el costo de MSI a DARICEFY.
// El grupo siempre recibe su ganancia calculada sobre total_price (sin MSI fee).
// Tasas deben coincidir exactamente con PUBLIC_MSI_FEE_RATES en publicPricing.ts
// (comisión REAL de Stripe MSI México — corregido 2026-09-11):
//   3 MSI → +5%  |  6 MSI → +7.5%  |  9 MSI → +10%  |  12 MSI → +12.5%

/** @deprecated — usar publicPricing.ts PUBLIC_MSI_FEE_RATES para cálculos nuevos. */
export const MSI_FEE_RATE_PER_MONTH = 0.01;

export interface MsiOption {
  months: number;
  label: string;
  key: string;
  feeRate: number;
}

export const MSI_OPTIONS: MsiOption[] = [
  { months: 1,  label: '1 pago',  key: '1_pago',  feeRate: 0     },
  { months: 3,  label: '3 MSI',   key: '3_msi',   feeRate: 0.05  },
  { months: 6,  label: '6 MSI',   key: '6_msi',   feeRate: 0.075 },
  { months: 9,  label: '9 MSI',   key: '9_msi',   feeRate: 0.10  },
  { months: 12, label: '12 MSI',  key: '12_msi',  feeRate: 0.125 },
];

// Tasas MSI — espejo de PUBLIC_MSI_FEE_RATES (publicPricing.ts) para uso interno.
// Igualadas a la comisión REAL de Stripe MSI México (corregido 2026-09-11).
const _MSI_RATES: Record<number, number> = { 1: 0, 3: 0.05, 6: 0.075, 9: 0.10, 12: 0.125 };

/**
 * Calcula el cargo MSI adicional que paga el cliente.
 * @param baseAmount  total_price de la reserva (sin MSI fee)
 * @param months      número de meses (1 = sin MSI, sin cargo)
 */
export function calcMsiFee(baseAmount: number, months: number): number {
  if (months <= 1) return 0;
  return Math.round(baseAmount * (_MSI_RATES[months] ?? 0));
}

/** Monto mensual aproximado que paga el cliente con MSI. */
export function calcMonthlyMsi(baseAmount: number, months: number): number {
  if (months <= 1) return baseAmount;
  return Math.ceil((baseAmount + calcMsiFee(baseAmount, months)) / months);
}

/** Comisión de plataforma dado el precio total que paga el cliente.
 *  Modelo markup 20%: plataforma = clienteTotal − grupoNeto = clienteTotal − clienteTotal/1.20. */
export function calcServiceFee(clientTotal: number): number {
  return clientTotal - calcGroupEarnings(clientTotal);
}

/** Precio neto del grupo dado el precio total del cliente (grupo recibe 100% de su precio neto).
 *  `rate` permite invertir con la tasa de la moneda; sin ella usa el respaldo. */
export function calcGroupEarnings(clientTotal: number, rate: number = SERVICE_FEE_RATE): number {
  return Math.round(clientTotal / (1 + rate));
}

/** Etiqueta UI que siempre se debe mostrar en lugar de "comisión". */
export const LABEL_SERVICE_FEE = 'Tarifa de servicio';
export const LABEL_EVENT_BASE  = 'Subtotal evento';

// ── Express y ajustes por anticipación ────────────────────────────────────────

/**
 * @deprecated Express ahora tiene la misma tarifa que reservas programadas (10%).
 * El modo Express solo garantiza respuesta prioritaria, sin costo adicional.
 * Se mantiene en 0 para compatibilidad con código existente que lo referencia.
 */
export const EXPRESS_FEE_RATE = 0;

/**
 * Devuelve el número de días naturales entre hoy y la fecha del evento.
 * 0 = mismo día, 1 = mañana, etc.
 */
export function calcDaysUntilEvent(dateStr: string): number {
  const today = new Date();
  today.setHours(0, 0, 0, 0);
  const event = new Date(dateStr + 'T00:00:00');
  return Math.max(0, Math.floor((event.getTime() - today.getTime()) / 86_400_000));
}

export type AnticipationAdj = {
  multiplier: number;                         // fracción del precio base (+0.10, -0.05, etc.)
  amount: number;                             // en $ (calculado externamente)
  label: string;                              // texto para mostrar en UI
  reason: string;                             // explicación del porqué
  type: 'discount' | 'surcharge' | 'none';
};

/**
 * Calcula el ajuste por anticipación.
 * días = 0       → mismo día      → +20% recargo
 * días 1-2       → última hora    → +10% recargo
 * días 3-7       → normal         → sin ajuste
 * días 8-14      → con tiempo     → -3% descuento
 * días ≥ 15      → anticipado     → -5% descuento
 */
export function getAnticipationAdj(days: number, basePrice: number): AnticipationAdj {
  if (days === 0) return {
    multiplier: 0.20, amount: Math.round(basePrice * 0.20),
    label: 'Recargo mismo día (+20%)',
    reason: 'Reservar el mismo día requiere atención prioritaria del equipo.',
    type: 'surcharge',
  };
  if (days <= 2) return {
    multiplier: 0.10, amount: Math.round(basePrice * 0.10),
    label: 'Recargo última hora (+10%)',
    reason: 'Reservas en menos de 72h tienen disponibilidad limitada.',
    type: 'surcharge',
  };
  if (days >= 15) return {
    multiplier: -0.05, amount: Math.round(basePrice * 0.05),
    label: 'Descuento anticipación (-5%)',
    reason: 'Gracias por reservar con más de 2 semanas de antelación.',
    type: 'discount',
  };
  if (days >= 8) return {
    multiplier: -0.03, amount: Math.round(basePrice * 0.03),
    label: 'Descuento anticipación (-3%)',
    reason: 'Reservar con más de una semana de antelación.',
    type: 'discount',
  };
  return {
    multiplier: 0, amount: 0, label: '', reason: '', type: 'none',
  };
}

/** @deprecated Usar SERVICE_FEE_RATE (0.20). */
export const PLATFORM_FEE_RATE = 0.07;

/** @deprecated Comisión ahora es fija al 20% markup. */
export const COMMISSION_TIERS: Array<{ maxPrice: number; rate: number }> = [
  { maxPrice: Infinity, rate: SERVICE_FEE_RATE },
];

/** @deprecated Usar SERVICE_FEE_RATE (0.20) directamente. */
export function getCommissionRate(_basePrice: number): number {
  return SERVICE_FEE_RATE;
}

/** Precio que ve el cliente dado el neto del grupo. Sin `rate` usa el respaldo,
 *  que ya es la tasa vigente: antes tenía 1.20 en duro y por eso las horas
 *  extra se quedaron al 20% cuando el resto bajó. */
export function calcClientPrice(groupNet: number, rate: number = SERVICE_FEE_RATE): number {
  return round2(groupNet + round2(groupNet * rate));
}

/** Comisión de plataforma dado el precio neto del grupo. */
export function calcPlatformFee(groupNet: number): number {
  return Math.round(groupNet * SERVICE_FEE_RATE);
}

/** Costo, comisión y ganancia de horas extra.
 *  pricePerHour = precio neto del grupo por hora.
 *  `rate` toma la tasa de la moneda; sin ella usa el respaldo vigente. */
export function calcExtraHour(pricePerHour: number, hours: number, rate: number = SERVICE_FEE_RATE) {
  const groupNet      = pricePerHour * hours;
  const clientTotal   = Math.round(groupNet * (1 + rate));
  const commission    = clientTotal - groupNet;
  const groupEarnings = groupNet;
  return { totalExtra: groupNet, commission, groupEarnings, clientTotal };
}

/** @deprecated */
export const COMMISSION_PER_HOUR = 200;
/** @deprecated */
export function calcCommissionByHours(totalPrice: number, _durationHours: number) {
  const commission = Math.round(totalPrice * PLATFORM_FEE_RATE);
  const earnings   = totalPrice - commission;
  return { commission, earnings };
}
/** @deprecated */
export function calcCommission(totalPrice: number, commissionRate: number) {
  const commission = (totalPrice * commissionRate) / 100;
  const earnings = totalPrice - commission;
  return { commission, earnings };
}

export function isPaid(status: string | null | undefined): boolean {
  return status === 'paid' || status === 'deposit_paid' || status === 'fully_paid';
}

/**
 * Devuelve la hora actual en zona horaria America/Mexico_City.
 * Usar en lugar de `new Date()` para comparar con horarios de eventos.
 *
 * IMPORTANTE: el Date resultante tiene .getTime() ajustado para que la
 * aritmética de diferencias (diffMs) sea correcta contra eventDateTime
 * construido desde strings locales sin timezone explícita.
 */
/**
 * Reloj de pared de `ms` en la zona `timeZone`, como Date en la zona LOCAL del
 * aparato (mismos números de año/mes/día/hora, no el mismo instante).
 *
 * Antes esto se hacía con `new Date(d.toLocaleString('en-US', { timeZone }))`.
 * Se ve inocente y funciona en Chrome y en el simulador, pero el motor de JS
 * del celular (Hermes) NO sabe leer el texto que produce toLocaleString
 * ("12/22/2026, 2:30:00 PM"): devuelve Invalid Date. De ahí salía que en el
 * teléfono TODO evento se tomara como pasado (2026-12-22). formatToParts da
 * números, no texto que haya que volver a interpretar.
 */
function wallClockInZone(ms: number, timeZone: string): Date | null {
  try {
    const parts = new Intl.DateTimeFormat('en-US', {
      timeZone, year: 'numeric', month: '2-digit', day: '2-digit',
      hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: false,
    }).formatToParts(new Date(ms));
    const p: Record<string, string> = {};
    parts.forEach(part => { p[part.type] = part.value; });
    if (!p.year || !p.month || !p.day) return null;
    // hour12:false puede dar "24" por la medianoche en algunos motores.
    const hour = p.hour === '24' ? 0 : Number(p.hour ?? '0');
    const d = new Date(
      Number(p.year), Number(p.month) - 1, Number(p.day),
      hour, Number(p.minute ?? '0'), Number(p.second ?? '0'),
    );
    return isNaN(d.getTime()) ? null : d;
  } catch {
    // Sin Intl completo: se intenta el camino viejo antes de rendirse.
    const d = new Date(new Date(ms).toLocaleString('en-US', { timeZone }));
    return isNaN(d.getTime()) ? null : d;
  }
}

export function nowMexicoCity(): Date {
  return wallClockInZone(Date.now(), 'America/Mexico_City') ?? new Date();
}

/**
 * IMPLEMENTACIÓN CANÓNICA del instante de un evento en el frontend.
 * Parsea event_date + event_time (de la DB) como hora local del evento
 * (America/Mexico_City por default, o la zona que traiga reservations.event_tz)
 * y retorna el instante ABSOLUTO correcto en cualquier dispositivo/zona
 * (comparable con Date.now() / new Date(), NO con nowMexicoCity()).
 * Espejo del parse de los crons SQL:
 *   (date||'T'||HH:MM)::TIMESTAMP AT TIME ZONE COALESCE(event_tz, 'America/Mexico_City')
 *
 * Retorna null ante cualquier input inválido — nunca lanza ni devuelve Invalid Date.
 *
 * @param eventDate  'YYYY-MM-DD'
 * @param eventTime  'HH:MM' o 'HH:MM:SS'
 * @param timeZone   zona IANA del evento (reservations.event_tz); default America/Mexico_City
 */
export function parseEventDateMX(
  eventDate: string | null | undefined,
  eventTime: string | null | undefined,
  timeZone?: string | null,
): Date | null {
  if (!eventDate || !eventTime) return null;
  const hhmm = eventTime.substring(0, 5);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(eventDate) || !/^\d{2}:\d{2}$/.test(hhmm)) return null;
  const tz = timeZone || 'America/Mexico_City';
  // Mismo truco de offset ya usado abajo (comparar el mismo instante
  // formateado en dos zonas), pero anclado en la FECHA DEL EVENTO en vez de
  // "ahora" — así no falla cerca de un cambio de horario de verano en zonas
  // que sí lo tienen (México ya no, pero EE. UU./Canadá sí).
  const naiveMs = new Date(`${eventDate}T${hhmm}:00`).getTime();
  if (isNaN(naiveMs)) return null;
  const zoned = wallClockInZone(naiveMs, tz);
  if (!zoned) return null;
  const offsetMs = naiveMs - zoned.getTime();
  const result = new Date(naiveMs + offsetMs);
  return isNaN(result.getTime()) ? null : result;
}

// currencyCode es opcional a propósito — no rompe los 6 call-sites existentes
// que aún no lo pasan. Cuando SÍ está disponible (reservations.currency_code
// es la fuente de verdad), nunca dejar un "$" ambiguo: MXN se identifica como
// "MXN", USD como "US$...USD" — nunca solo el símbolo.
export function formatCurrency(amount: number, currencyCode?: 'MXN' | 'USD', symbol = '$') {
  const numFmt = amount.toLocaleString('es-MX', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  if (currencyCode === 'USD') return `US$${numFmt} USD`;
  if (currencyCode === 'MXN') return `${symbol}${numFmt} MXN`;
  return `${symbol}${numFmt}`;
}

export function breakTypeLabel(type: string): string {
  const map: Record<string, string> = {
    A: '15 min cada hora',
    B: '15 min único (a la mitad)',
    D: 'Sin descanso (3h exactas)',
  };
  return map[type] ?? type;
}

/** Recargo fijo en $ según tipo de descanso */
export const BREAK_SURCHARGE_FIXED: Record<string, number> = {
  A: 0,
  B: 0,
  D: 0,
};

/** Precio ajustado sumando el recargo fijo */
export function calcBreakAdjustedPrice(basePrice: number, breakType: string): number {
  const extra = BREAK_SURCHARGE_FIXED[breakType] ?? 0;
  return basePrice + extra;
}

export function totalEventSeconds(durationHours: number, _breakType: string): number {
  const baseSeconds = durationHours * 3600;
  // Los descansos no cuentan como tiempo de música, no se agregan
  return baseSeconds;
}

// ── Horario de descansos ────────────────────────────────────────────────

export type ScheduleSegment = {
  type: 'music' | 'break';
  fromMin: number;   // minutos desde el inicio
  toMin: number;
  fromTime: string;  // "8:00 PM"
  toTime: string;
  isExtra?: boolean;
};

function formatClock(date: Date): string {
  let h = date.getHours();
  const m = date.getMinutes();
  const ampm = h >= 12 ? 'PM' : 'AM';
  if (h === 0) h = 12;
  else if (h > 12) h -= 12;
  return `${h}:${String(m).padStart(2, '0')} ${ampm}`;
}

/**
 * Genera el horario de segmentos (música / descanso) para el evento.
 * @param startTime - Hora de inicio real del evento
 * @param contractHours - Horas contratadas (ej: 3)
 * @param breakType - Tipo de descanso: A, B, D
 */
export function generateBreakSchedule(
  startTime: Date,
  contractHours: number,
  breakType: string,
  extraHours: number = 0,
): ScheduleSegment[] {
  const segments: ScheduleSegment[] = [];
  let cursor = 0; // minutos desde inicio

  const addSeg = (type: 'music' | 'break', durationMin: number, isExtra = false) => {
    const from = new Date(startTime.getTime() + cursor * 60000);
    const to = new Date(startTime.getTime() + (cursor + durationMin) * 60000);
    segments.push({
      type,
      fromMin: cursor,
      toMin: cursor + durationMin,
      fromTime: formatClock(from),
      toTime: formatClock(to),
      ...(isExtra ? { isExtra: true } : {}),
    });
    cursor += durationMin;
  };

  switch (breakType) {
    case 'A':
      // 15 min descanso por hora, pero la última hora NO lleva descanso (el evento termina)
      for (let i = 0; i < contractHours; i++) {
        addSeg('music', 45);
        if (i < contractHours - 1) {
          addSeg('break', 15);
        }
      }
      break;

    case 'B':
      // Un descanso de 15 min a la mitad
      {
        const halfMusic = (contractHours * 60 - 15) / 2;
        addSeg('music', halfMusic);
        addSeg('break', 15);
        addSeg('music', halfMusic);
      }
      break;

    case 'D':
    default:
      // Sin descanso
      addSeg('music', contractHours * 60);
      break;
  }

  // Horas extra: siempre 15 min descanso + 60 min música por cada hora extra
  for (let i = 0; i < extraHours; i++) {
    addSeg('break', 15, true);  // descanso antes de hora extra
    addSeg('music', 60, true);  // la hora extra
  }

  return segments;
}

/**
 * Cuánta MÚSICA, cuánto DESCANSO y cuánto reloj suma un contrato.
 *
 * ── POR QUÉ EXISTE ────────────────────────────────────────────────────────
 * Son tres números distintos y es facilísimo equivocarse al calcularlos a
 * mano. Pasó de verdad: el texto de `BREAK_OPTIONS` en EventTimerScreen usa
 * `60h − 15(h−1)` para la música del tipo A, que da 15 min MÁS de los que el
 * grupo toca en realidad (para 3 h dice 2 h 30 cuando son 2 h 15).
 *
 * Por eso esto NO recalcula nada: SUMA los segmentos que produce
 * `generateBreakSchedule`, que es la misma distribución que el servidor
 * genera con `event_break_boundaries` (verificado segmento a segmento). Un
 * texto que use esta función no puede contradecir al motor.
 *
 * La fecha de inicio da igual para las duraciones, así que se usa una fija.
 *
 * Tipo A, 3 h contratadas → música 135, descanso 30 (2 pausas), total 165.
 * Tipo B, 3 h contratadas → música 165, descanso 15 (1 pausa),  total 180.
 * Tipo D, 3 h contratadas → música 180, descanso 0,              total 180.
 */
export interface ResumenDescansos {
  /** Minutos que el grupo realmente toca. */
  musicaMin: number;
  /** Minutos de descanso sumados. */
  descansoMin: number;
  /** Cuántas pausas son. */
  numDescansos: number;
  /** Minutos de reloj, de la primera nota a la última. */
  totalMin: number;
}

export function resumirDescansos(
  contractHours: number,
  breakType: string,
  extraHours: number = 0,
): ResumenDescansos | null {
  if (!Number.isFinite(contractHours) || contractHours <= 0) return null;

  const segs = generateBreakSchedule(
    new Date(2000, 0, 1, 12, 0, 0), // fecha irrelevante: solo se miden duraciones
    contractHours,
    breakType,
    extraHours,
  );
  if (segs.length === 0) return null;

  let musicaMin = 0;
  let descansoMin = 0;
  let numDescansos = 0;
  for (const sg of segs) {
    const dur = sg.toMin - sg.fromMin;
    if (sg.type === 'break') {
      descansoMin += dur;
      numDescansos += 1;
    } else {
      musicaMin += dur;
    }
  }

  return {
    musicaMin,
    descansoMin,
    numDescansos,
    totalMin: segs[segs.length - 1].toMin,
  };
}

// ─────────────────────────────────────────────────────────────────────────────
// PISO POR HORA — "quiero ganar aunque sea $250 por hora libres"
// ─────────────────────────────────────────────────────────────────────────────
//
// Petición real (2026-09-24): "Yo quiero ganar aunque sea $250 por hora libres.
// O sea, si contraté tres horas, pues ya la aplicación que lo calcule... Lo de
// Stripe también. Para que a mí me queden libres."
//
// QUÉ RESUELVE: el markup del 20% se queda corto en eventos baratos. En una
// tocada de $3,000 por 3 horas, el 20% son $600 brutos — pero después de que
// Stripe se lleva lo suyo quedan ~$446, o sea ~$149 por hora. El señor que
// consigue tocadas en su colonia se lleva $200/hora en efectivo, sin pagar
// terminal. O sea que hoy Daricefy gana MENOS que él haciendo mucho más.
//
// CÓMO FUNCIONA: la comisión es el MAYOR de dos cosas
//   1. el 20% de siempre (no cambia nada para eventos de precio normal), o
//   2. lo que haga falta cobrar para que, YA DESCONTADO STRIPE, queden
//      $250 limpios por cada hora contratada.
//
// El punto donde se cruzan (3 horas) es ~$5,027 de precio del grupo: arriba de
// eso manda el 20% y esto no toca nada; abajo, entra el piso. Los grupos reales
// de hoy ($9,000–$15,000) no se ven afectados en absoluto.
//
// EL PISO NO APLICA A: horas extra, paquetes, ni nada que se invierta después
// con `/1.20` (admin_propose_extra_hours, ExtraHoursScreen, etc.). Un MAX() no
// se puede invertir dividiendo, así que esos caminos siguen en 20% puro — por
// eso `calcClientPrice()` se queda exactamente como estaba y esto es una
// función aparte que hay que pedir a propósito.

/** Costo real de Stripe. NO es estimado: verificado contra el estado de cuenta
 *  del usuario — un cargo de MXN 30.00 pago MXN 4.73 de comision, y
 *  (30 x 0.036 + 3) x 1.16 = 4.7328. */
export const STRIPE_COST: Record<string, { pct: number; fixed: number; tax: number }> = {
  MXN: { pct: 0.036, fixed: 3,    tax: 0.16 },
  USD: { pct: 0.029, fixed: 0.30, tax: 0    },
  CAD: { pct: 0.029, fixed: 0.30, tax: 0    },
};

export interface PricingConfig {
  stripePct: number;
  stripeFixed: number;
  stripeTax: number;
  hourlyFloorNet: number;  // lo que debe quedar LIMPIO por hora contratada
  markupRate: number;      // el markup de siempre
  maxMarkupRate: number;   // techo: lo maximo que el cliente ve encima
}

// Estos son los valores vivos, pero la fuente de verdad es la tabla
// `pricing_config` de la BD (sql/683) — la app la lee con usePricingConfig().
export const PRICING_DEFAULTS: Record<string, PricingConfig> = {
  MXN: { stripePct: 0.036, stripeFixed: 3,    stripeTax: 0.16, hourlyFloorNet: 0, markupRate: 0.15, maxMarkupRate: 0.15 },
  USD: { stripePct: 0.029, stripeFixed: 0.30, stripeTax: 0,    hourlyFloorNet: 0,   markupRate: 0.15, maxMarkupRate: 0.15 },
  CAD: { stripePct: 0.029, stripeFixed: 0.30, stripeTax: 0,    hourlyFloorNet: 0,   markupRate: 0.20, maxMarkupRate: 0.35 },
};

/**
 * Config de respaldo = EL COMPORTAMIENTO DE HOY (20% plano, sin piso).
 *
 * Es a proposito y es lo que hace seguro este cambio: el grupo escribe
 * quotes.total_amount directo desde JS, sin pasar por el servidor. Si la app
 * se recargara ANTES de correr sql/683, con el piso en duro cotizaria distinto
 * que el concierge — dos precios para lo mismo. Con este respaldo, mientras la
 * tabla `pricing_config` no exista la app cobra exactamente como siempre, y el
 * piso se enciende solo cuando el SQL ya esta puesto. No importa el orden.
 */
export const PRICING_FALLBACK: PricingConfig = {
  stripePct: 0.036, stripeFixed: 3, stripeTax: 0.16,
  hourlyFloorNet: 0, markupRate: 0.20, maxMarkupRate: 0.35,
};

/**
 * Redondea a 2 decimales IGUAL que ROUND(numeric, 2) de Postgres.
 *
 * `Math.round(n * 100) / 100` NO sirve aqui: en coma flotante
 * 619.425 * 100 = 61942.499999999993, asi que redondea a 619.42 mientras
 * Postgres —que usa decimal exacto— da 619.43. Salio en la prueba real contra
 * la base: 232 de 234 casos coincidian y 2 diferian por un centavo.
 * `toPrecision(15)` quita el ruido del flotante antes de redondear.
 */
export function round2(n: number): number {
  if (!Number.isFinite(n)) return n;
  const signo = n < 0 ? -1 : 1;
  return signo * Math.round(Number((Math.abs(n) * 100).toPrecision(15))) / 100;
}

/** Lo que Stripe cobra por mover `total`. */
export function stripeCost(total: number, cfg: PricingConfig = PRICING_FALLBACK): number {
  return (total * cfg.stripePct + cfg.stripeFixed) * (1 + cfg.stripeTax);
}

export interface QuotePricing {
  groupNet: number;       // lo que recibe el grupo — nunca cambia
  commission: number;     // lo que se le carga encima al cliente
  clientTotal: number;    // lo que paga el cliente
  stripeFee: number;      // lo que se lleva Stripe del total
  netToPlatform: number;  // lo que le queda LIMPIO a Daricefy
  netPerHour: number;     // ...dividido entre las horas contratadas
  floorApplied: boolean;  // true = mando el piso, false = mando el markup
  cappedByMax: boolean;   // true = el techo recorto el piso
  effectiveRate: number;  // comision / groupNet
}

/**
 * Precio al cliente con el piso por hora aplicado.
 *
 * @param groupNet  lo que pide el grupo (base + traslado), su ganancia integra
 * @param hours     horas contratadas — el piso es por hora
 * @param cfg       config de la BD; sin ella se comporta como hoy (20% plano)
 */
export function calcQuotePricing(
  groupNet: number,
  hours: number,
  cfg: PricingConfig = PRICING_FALLBACK,
): QuotePricing {
  const hrs = hours > 0 ? hours : 1;
  const r2  = round2;

  // fee(T) = k*T + f, donde T = groupNet + comision
  const k = cfg.stripePct   * (1 + cfg.stripeTax);
  const f = cfg.stripeFixed * (1 + cfg.stripeTax);

  const c20 = r2(groupNet * cfg.markupRate);

  // Comision minima para que queden `piso x horas` limpios:
  //   neto = C - k*(groupNet + C) - f  =>  C = (objetivo + k*groupNet + f) / (1 - k)
  const objetivo = cfg.hourlyFloorNet * hrs;
  const cPiso    = objetivo > 0 ? r2((objetivo + k * groupNet + f) / (1 - k)) : 0;

  // El piso sube la comision, pero el techo manda. El markup de siempre
  // siempre cabe bajo el techo, asi que esto jamas puede dejar la comision por
  // debajo de lo que se cobra hoy.
  const techo      = r2(groupNet * cfg.maxMarkupRate);
  const deseada    = Math.max(c20, cPiso);
  const commission = Math.min(deseada, Math.max(techo, c20));

  const clientTotal = r2(groupNet + commission);
  const stripeFee   = r2(stripeCost(clientTotal, cfg));
  const net         = r2(commission - stripeFee);

  return {
    groupNet,
    commission,
    clientTotal,
    stripeFee,
    netToPlatform: net,
    netPerHour:    r2(net / hrs),
    floorApplied:  commission > c20,
    cappedByMax:   deseada > commission,
    effectiveRate: groupNet > 0 ? commission / groupNet : 0,
  };
}
