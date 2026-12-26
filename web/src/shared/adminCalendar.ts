// ARCHIVO GENERADO — NO EDITAR A MANO.
// Fuente canonica: shared/adminCalendar.ts
// Regenerar con:   npm run sync:shared   (desde web/)
// El porque de la copia esta en web/scripts/sync-shared.mjs

// Both applications have their own installed Supabase SDK. Describe only
// the public, read-only query operations used by this feature.
interface Result { data: unknown; error: unknown }
interface ReadQuery extends PromiseLike<Result> {
  eq(column: string, value: string): ReadQuery;
  gt(column: string, value: string): ReadQuery;
  gte(column: string, value: string): ReadQuery;
  lt(column: string, value: string): ReadQuery;
  is(column: string, value: null): ReadQuery;
  order(column: string): ReadQuery;
  limit(size: number): ReadQuery;
  abortSignal(signal: AbortSignal): ReadQuery;
  maybeSingle(): PromiseLike<Result>;
}
interface CountResult { count: number | null; error: unknown }
interface CountQuery extends PromiseLike<CountResult> {
  gte(column: string, value: string): CountQuery;
  lt(column: string, value: string): CountQuery;
  is(column: string, value: null): CountQuery;
  abortSignal(signal: AbortSignal): CountQuery;
}
interface Reader {
  from(table: string): { select(columns: string, options?: { count: 'exact'; head: true }): unknown };
  rpc(name: 'admin_get_event_detail', params: { p_event_id: string }): {
    abortSignal(signal: AbortSignal): PromiseLike<Result>;
  };
}
function select(db: Reader, table: 'events' | 'reservations' | 'payment_receipts', fields: string) {
  return db.from(table).select(fields) as ReadQuery;
}
/**
 * Counting query: the server returns the number of matching rows and NO rows at
 * all. Used for the all-time tally, where transferring every historical row
 * just to measure its length would get slower every month.
 */
function countOnly(db: Reader, table: 'events' | 'reservations') {
  return db.from(table).select('id', { count: 'exact', head: true }) as CountQuery;
}
type OptionalText = string | null;
interface EventRow {
  id: string;
  name: OptionalText;
  event_date: string;
  event_time: OptionalText;
  end_time: OptionalText;
  event_type: OptionalText;
  event_municipio: OptionalText;
  event_estado: OptionalText;
  status: OptionalText;
  client: { full_name: OptionalText } | null;
}
interface Booking {
  id: string;
  group_id: OptionalText;
  event_id: OptionalText;
  event_country: OptionalText;
  event_city: OptionalText;
  quote: { event_estado: OptionalText; event_municipio: OptionalText; event_type: OptionalText } | null;
  status: OptionalText;
  payment_status: OptionalText;
}
interface LegacyRow extends Booking {
  client: EventRow['client'];
  event_date: string;
  event_time: OptionalText;
}
export interface CalendarEntry {
  id: string;
  kind: 'event' | 'reservation';
  name: OptionalText;
  date: string;
  time: OptionalText;
  end: OptionalText;
  type: OptionalText;
  city: OptionalText;
  region: OptionalText;
  country: OptionalText;
  status: OptionalText;
  client: OptionalText;
  bookings: Booking[];
}
export const filterKeys = ['country', 'region', 'city', 'type', 'status'] as const;
export type FilterKey = typeof filterKeys[number];
export type Filters = Partial<Record<FilterKey, string>>;
/**
 * Countries Daricefy operates in. The calendar's country switch lists these
 * ALWAYS — not only the ones that happen to have events in the month on
 * screen, which is what the generic filter options do. Asked for 2026-12-22:
 * the admin wants to stand on the US or Canada calendar to work those events,
 * and an empty month there is a valid answer, not a reason to hide the switch.
 */
export const calendarCountries = ['MX', 'US', 'CA'] as const;
export const countryFlag: Record<string, string> = { MX: '🇲🇽', US: '🇺🇸', CA: '🇨🇦' };
export function dateKey(date: Date) {
  return [date.getFullYear(), String(date.getMonth() + 1).padStart(2, '0'), String(date.getDate()).padStart(2, '0')].join('-');
}
export function civilDate(key: string) {
  const [year, month, day] = key.split('-').map(Number);
  return new Date(year, month - 1, day || 1, 12);
}
export function moveMonth(key: string, delta: number) {
  const date = civilDate(key);
  return dateKey(new Date(date.getFullYear(), date.getMonth() + delta, 1));
}
export function monthCells(month: string) {
  const start = civilDate(month.slice(0, 7));
  const days = new Date(start.getFullYear(), start.getMonth() + 1, 0).getDate();
  return Array.from({ length: start.getDay() + days }, (_, i) =>
    i < start.getDay() ? null : dateKey(new Date(start.getFullYear(), start.getMonth(), i - start.getDay() + 1)));
}
function distinct(values: OptionalText[]) {
  return Array.from(new Set(values.map(value => value?.trim()).filter((v): v is string => !!v)));
}
function consensus(values: OptionalText[]) {
  const unique = distinct(values);
  return unique.length === 1 ? unique[0] : null;
}
export function makeEntries(events: EventRow[], linked: Booking[], legacy: LegacyRow[]): CalendarEntry[] {
  const byEvent = new Map<string, Booking[]>();
  for (const booking of linked) {
    if (!booking.event_id) continue;
    const rows = byEvent.get(booking.event_id) ?? [];
    rows.push(booking);
    byEvent.set(booking.event_id, rows);
  }
  const entries: CalendarEntry[] = events.map(event => {
    const bookings = byEvent.get(event.id) ?? [];
    return {
      kind: 'event', id: event.id, name: event.name, date: event.event_date,
      time: event.event_time, end: event.end_time, type: event.event_type || consensus(bookings.map(b => b.quote?.event_type ?? null)),
      city: event.event_municipio?.trim() || consensus(bookings.map(b => b.event_city || b.quote?.event_municipio || null)),
      region: event.event_estado?.trim() || consensus(bookings.map(b => b.quote?.event_estado ?? null)),
      country: consensus(bookings.map(b => b.event_country)), status: event.status,
      client: event.client?.full_name ?? null, bookings,
    };
  });
  for (const row of legacy) {
    entries.push({ kind: 'reservation', id: row.id, name: null, date: row.event_date,
      time: row.event_time, end: null, type: row.quote?.event_type ?? null, status: null,
      country: row.event_country?.trim() || null, region: row.quote?.event_estado?.trim() || null,
      city: row.event_city?.trim() || row.quote?.event_municipio?.trim() || null, client: row.client?.full_name ?? null, bookings: [row] });
  }
  return entries.sort((a, b) => a.date.localeCompare(b.date) ||
    Number(!a.time) - Number(!b.time) || (a.time ?? '').localeCompare(b.time ?? '') || a.id.localeCompare(b.id));
}

// Cursor on a unique indexed column. Continue even if the server's row cap
// is smaller than the requested page. Discard the whole month on any error.
async function pages<T extends { id: string }>(read: (after: string | null) =>
  PromiseLike<{ data: unknown; error: unknown }>, signal: AbortSignal): Promise<T[]> {
  const rows: T[] = [];
  let after: string | null = null;
  while (!signal.aborted) {
    const { data, error } = await read(after);
    if (error) throw error;
    const page = data as T[];
    if (!page.length) return rows;
    rows.push(...page);
    after = page[page.length - 1].id;
  }
  throw new Error('aborted');
}
const eventFields = 'id,name,event_date,event_time,end_time,event_type,event_municipio,event_estado,status,client:profiles!client_id(full_name)';
const reservationFields = 'id,event_id,group_id,event_country,event_city,status,payment_status';
const quoteFields = 'event_type,event_municipio,event_estado';
const bookingFields = reservationFields + ',quote:quotes!quote_id(' + quoteFields + ')';
export async function loadMonth(db: Reader, month: string, signal: AbortSignal) {
  const first = month.slice(0, 7) + '-01';
  const next = moveMonth(first, 1);
  const [events, linked, legacy] = await Promise.all([
    pages<EventRow>(after => {
      let q = select(db, 'events', eventFields).gte('event_date', first).lt('event_date', next);
      if (after) q = q.gt('id', after);
      return q.order('id').limit(500).abortSignal(signal);
    }, signal),
    pages<Booking>(after => {
      let q = select(db, 'reservations', bookingFields + ',events!event_id!inner(event_date)')
        .gte('events.event_date', first).lt('events.event_date', next);
      if (after) q = q.gt('id', after);
      return q.order('id').limit(500).abortSignal(signal);
    }, signal),
    pages<LegacyRow>(after => {
      let q = select(db, 'reservations', bookingFields + ',event_date,event_time,client:profiles!client_id(full_name)')
        .is('event_id', null).gte('event_date', first).lt('event_date', next);
      if (after) q = q.gt('id', after);
      return q.order('id').limit(500).abortSignal(signal);
    }, signal),
  ]);
  return makeEntries(events, linked, legacy);
}

const pending = new Set(['pending', 'pending_payment', 'pending_provider_confirmation', 'pending_group_confirmation']);
// Same contracted reservation states as client_get_event_dashboard (sql/692).
const booked = new Set([...Array.from(pending), 'accepted', 'confirmed', 'in_progress', 'completed']);
export function providerCount(entry: CalendarEntry) {
  return distinct(entry.bookings.filter(b => booked.has(b.status ?? '')).map(b => b.group_id)).length;
}
export function calendarView(entries: CalendarEntry[], filters: Filters, today: string) {
  const options = Object.fromEntries(filterKeys.map(k => [k, distinct(entries.map(e => e[k])).sort()])) as Record<FilterKey, string[]>;
  const days: Record<string, CalendarEntry[]> = {};
  const totals = { month: 0, today: 0, upcoming: 0, confirmed: 0, pending: 0, legacy: 0 };
  for (const entry of entries) {
    if (filterKeys.some(k => filters[k] && filters[k] !== entry[k])) continue;
    (days[entry.date] ??= []).push(entry);
    if (entry.kind === 'reservation') { totals.legacy++; continue; }
    totals.month++;
    if (entry.date === today) totals.today++;
    if (entry.date > today && entry.status !== 'cancelled' && entry.status !== 'completed') totals.upcoming++;
    if (entry.bookings.some(b => b.status === 'confirmed')) totals.confirmed++;
    if (entry.bookings.some(b => pending.has(b.status ?? ''))) totals.pending++;
  }
  return { days, totals, options };
}
export type Translate = (key: string, fallback?: string) => string;
export function fieldLabel(field: FilterKey | 'booking' | 'payment', value: string, t: Translate) {
  const prefix = { type: 'eventTypes', status: 'eventStatus', country: 'countries', booking: 'bookingStatus', payment: 'paymentStatus' };
  return field in prefix ? t(prefix[field as keyof typeof prefix] + '.' + value, value) : value;
}
export function entryTitle(entry: CalendarEntry, t: Translate) {
  if (entry.kind === 'reservation') return t('legacyTitle');
  return entry.name?.trim() || (entry.type ? fieldLabel('type', entry.type, t) : t('event'));
}
export function entryLines(entry: CalendarEntry, t: Translate, locale: string) {
  const country = entry.country && fieldLabel('country', entry.country, t);
  const states = (field: 'booking' | 'payment') => distinct(entry.bookings.map(b => field === 'booking' ? b.status : b.payment_status))
    .map(value => fieldLabel(field, value, t)).join(', ');
  const facts = [
    [t('client'), entry.client],
    [t('location'), [entry.city, entry.region, country].filter(Boolean).join(', ')],
    [t('status'), entry.status && fieldLabel('status', entry.status, t)],
    [t('providers'), String(providerCount(entry))],
    [t('bookings'), states('booking')], [t('payments'), states('payment')],
  ];
  const time = [entry.time?.slice(0, 5), entry.end && (entry.time ? entry.end.slice(0, 5) : t('end') + ' ' + entry.end.slice(0, 5))].filter(Boolean).join(' – ');
  return {
    when: [civilDate(entry.date).toLocaleDateString(locale), time].filter(Boolean).join(' · '),
    facts: facts.filter((f): f is [string, string] => !!f[1]),
  };
}

interface CreditedReceipt {
  id: string;
  reservation_id: string;
  amount_minor: number;
  currency: string;
  method: OptionalText;
}
interface DetailBooking extends LegacyRow {
  quote: (NonNullable<Booking['quote']> & NonNullable<Provider['quote']> & { preset_package_name?: OptionalText; duration_hours: number | null }) | null;
  address: OptionalText;
  notes: OptionalText;
  group: { name: OptionalText; genre: OptionalText } | null;
  total_price: number | null;
  currency_code: OptionalText;
  hours_count: number | null;
  msi_months: number | null;
  installment_months: number | null;
  payment_method_type: OptionalText;
  event_started_at: OptionalText;
  receipts?: CreditedReceipt[];
}
export interface Provider {
  reservation_id: string;
  group_name: OptionalText;
  genre: OptionalText;
  status: OptionalText;
  total_price: number | null;
  currency?: OptionalText;
  currency_code?: OptionalText;
  has_own_sound?: boolean;
  // Solo en los proveedores que todavía son cotización (reservation_id
  // 'quote-…'): si esa cotización pertenece a un "Arma mi fiesta" y si el grupo
  // lo maneja Daricefy (concierge), que es cuando el precio lo pone el Admin.
  // Pedido 2026-12-22: desde el calendario se debe ver y mover todo el evento.
  party?: boolean;
  concierge?: boolean;
  quote?: { status: OptionalText; needs_sound: OptionalText; needs_lighting: OptionalText; needs_stage: OptionalText; needs_led: OptionalText } | null;
  booking?: DetailBooking;
  // sql/780. Only present on bookings that are actually deposit-based; a card
  // or OXXO booking carries null here. Amounts are major units, unlike
  // payment_receipts.amount_minor. Supplied by admin_get_event_detail, which
  // refuses any caller that is not an administrator, so the commission is
  // never reachable by a provider.
  deposit?: {
    payment_status: OptionalText;
    deposit_amount: number | null;
    remaining: number | null;
    proof: { status: OptionalText; declared_amount: number | null; confirmed_amount: number | null; reviewed_at: OptionalText } | null;
    collector: OptionalText;
    cash_collected: number | null;
    collected_by_role: OptionalText;
    provider_total: number | null;
    my_commission: number | null;
    // sql/781. What the administrator owes this provider out of the deposit,
    // and what has already been registered as transferred to them. A null is
    // "unknown", never "zero": treating them alike would make an unregistered
    // event look settled.
    owed_from_deposit: number | null;
    transferred_to_group: number | null;
    last_transfer_at: OptionalText;
  } | null;
}
/**
 * sql/781 — How much Daricefy is still holding for this provider. Lives here,
 * not in SQL, so the arithmetic the administrator reads is covered by tests.
 * Returns null when either side is unknown, so the interface can stay quiet
 * instead of claiming a balance it cannot back.
 *
 * Counts the provider's share of the deposit PLUS any cash Daricefy itself
 * collected at the event, minus whatever has already been handed over. The
 * cash only counts when the administrator collected it: when the provider
 * collects, that money never passes through Daricefy, so adding it would
 * invent a debt. Before 2026-12-22 this only looked at the deposit, so once
 * an administrator collected the remaining cash the interface showed a zero
 * balance and offered no way to pay the provider that part.
 */
export function owedToProvider(p: Provider) {
  const d = p.deposit;
  if (!d || d.owed_from_deposit == null) return null;
  const cashHeld = d.collected_by_role === 'admin' ? (d.cash_collected ?? 0) : 0;
  return Math.round((d.owed_from_deposit + cashHeld - (d.transferred_to_group ?? 0)) * 100) / 100;
}
export interface CalendarDetail {
  entry: CalendarEntry;
  address: OptionalText;
  providers: Provider[];
  sound: { needs_review: boolean; max_needs_sound?: OptionalText; requested_by?: string[] } | null;
  receiptsUnavailable: boolean;
}
// A missing or inaccessible receipt never prevents an administrator from
// reading the schedule. An empty receipt list is not a zero payment.
async function attachReceipts(db: Reader, kind: CalendarEntry['kind'], id: string, bookings: DetailBooking[], signal: AbortSignal) {
  if (!bookings.length) return true;
  try {
    const receipts = await pages<CreditedReceipt>(after => {
      let q = select(db, 'payment_receipts', 'id,reservation_id,amount_minor,currency,method,reservation:reservations!reservation_id!inner(event_id)')
        .eq('money_state', 'credited').eq('settlement_status', 'credited');
      q = kind === 'event' ? q.eq('reservation.event_id', id) : q.eq('reservation_id', id).is('reservation.event_id', null);
      if (after) q = q.gt('id', after);
      return q.order('id').limit(500).abortSignal(signal);
    }, signal);
    const byId = new Map(bookings.map(b => [b.id, b]));
    for (const receipt of receipts) {
      const booking = byId.get(receipt.reservation_id);
      if (booking) (booking.receipts ??= []).push(receipt);
    }
    return true;
  } catch (error) {
    if (signal.aborted) throw error;
    return false;
  }
}
export async function loadDetail(db: Reader, kind: CalendarEntry['kind'], id: string, signal: AbortSignal): Promise<CalendarDetail | null> {
  // event_started_at: el cobro del efectivo se puede registrar desde que el
  // evento ARRANCA (sql/786), así que la interfaz necesita saberlo para no
  // ofrecer un botón que el servidor vaya a rechazar.
  const details = ',event_date,event_time,event_started_at,hours_count,address,notes,total_price,currency_code,payment_method_type,msi_months,installment_months,client:profiles!client_id(full_name),group:groups!group_id(name,genre)';
  const readBookings = (includePackage: boolean) => pages<DetailBooking>(after => {
    const quoteDetail = quoteFields + ',duration_hours,status,needs_sound,needs_lighting,needs_stage,needs_led' + (includePackage ? ',preset_package_name' : '');
    let q = select(db, 'reservations', reservationFields + ',quote:quotes!quote_id(' + quoteDetail + ')' + details);
    q = kind === 'event' ? q.eq('event_id', id) : q.eq('id', id).is('event_id', null);
    if (after) q = q.gt('id', after);
    return q.order('id').limit(500).abortSignal(signal);
  }, signal);
  // Older schemas have the quote and equipment fields but not the package snapshot (sql/676).
  const bookings = readBookings(true).catch(error => {
    if (error?.code === '42703' && error.message?.includes('preset_package_name')) return readBookings(false);
    throw error;
  });
  if (kind === 'reservation') {
    const [row] = await bookings;
    if (!row) return null;
    const available = await attachReceipts(db, kind, id, [row], signal);
    return { entry: makeEntries([], [], [row])[0], address: row.address, sound: null, receiptsUnavailable: !available, providers: [{
      reservation_id: row.id, group_name: row.group?.name ?? null, genre: row.group?.genre ?? null,
      status: row.status, total_price: row.total_price, currency: row.currency_code, booking: row, quote: row.quote,
    }] };
  }
  const [rpc, header, rows] = await Promise.all([
    db.rpc('admin_get_event_detail', { p_event_id: id }).abortSignal(signal),
    select(db, 'events', eventFields + ',address').eq('id', id).abortSignal(signal).maybeSingle(),
    bookings,
  ]);
  if (rpc.error || header.error) throw rpc.error ?? header.error;
  const payload = rpc.data as { ok?: boolean; error?: string; providers: Provider[]; sound_summary: CalendarDetail['sound'] } | null;
  if (payload?.error === 'not_found') return null;
  if (!payload?.ok) throw new Error('detail_unavailable');
  if (!header.data) return null;
  const event = header.data as unknown as EventRow & { address: OptionalText };
  const byId = new Map(rows.map(row => [row.id, row]));
  const available = await attachReceipts(db, kind, id, rows, signal);
  const detail: CalendarDetail = { entry: makeEntries([event], rows, [])[0], address: event.address, sound: payload.sound_summary, receiptsUnavailable: !available,
    providers: payload.providers.map(p => {
      const booking = byId.get(p.reservation_id);
      byId.delete(p.reservation_id);
      return { ...p, booking, quote: booking ? booking.quote : p.quote };
    }) };
  // The RPC joins groups. Preserve reservations whose group record is missing.
  byId.forEach(b => detail.providers.push({ reservation_id: b.id, group_name: b.group?.name ?? null,
    genre: b.group?.genre ?? null, status: b.status, total_price: b.total_price, currency: b.currency_code, booking: b, quote: b.quote }));
  return detail;
}
export interface EventTally {
  /** Everything ever, from the very first booking. */
  total: number;
  /** Already happened: their date is before today. */
  done: number;
  /** Still to be performed by the providers. */
  upcoming: number;
  /** Date of the very first one, or null when there is nothing yet. */
  firstDate: OptionalText;
}
/**
 * All-time tally, for the question the month view cannot answer: how many
 * events have there been since the beginning, how many are already done and
 * how many the providers still have to perform.
 *
 * Adds up the SAME two sources the month view does — canonical `events` plus
 * legacy reservations with no `event_id` — so the tally can never disagree
 * with the grid the administrator is looking at.
 *
 * Every query is a count with `head`, so the server answers with a number and
 * zero rows. Fetching the history just to measure its length would get slower
 * every month.
 */
export async function loadTally(db: Reader, today: string, signal: AbortSignal): Promise<EventTally> {
  const [evAll, evDone, resAll, resDone, firstEv, firstRes] = await Promise.all([
    countOnly(db, 'events').abortSignal(signal),
    countOnly(db, 'events').lt('event_date', today).abortSignal(signal),
    countOnly(db, 'reservations').is('event_id', null).abortSignal(signal),
    countOnly(db, 'reservations').is('event_id', null).lt('event_date', today).abortSignal(signal),
    select(db, 'events', 'event_date').order('event_date').limit(1).abortSignal(signal),
    select(db, 'reservations', 'event_date').is('event_id', null).order('event_date').limit(1).abortSignal(signal),
  ]);
  for (const r of [evAll, evDone, resAll, resDone, firstEv, firstRes]) {
    if (r.error) throw r.error;
  }
  const total = (evAll.count ?? 0) + (resAll.count ?? 0);
  const done = (evDone.count ?? 0) + (resDone.count ?? 0);
  const earliest = [firstEv, firstRes]
    .flatMap(r => (Array.isArray(r.data) ? r.data : []) as { event_date: OptionalText }[])
    .map(row => row.event_date)
    .filter((d): d is string => !!d)
    .sort();
  return { total, done, upcoming: total - done, firstDate: earliest[0] ?? null };
}
function money(minor: number, currency: string, locale: string) {
  return (minor / 100).toLocaleString(locale, { minimumFractionDigits: 2, maximumFractionDigits: 2 }) + ' ' + currency;
}
export function detailLines(detail: CalendarDetail, t: Translate, locale: string) {
  const lines = entryLines(detail.entry, t, locale);
  const totals = new Map<string, number>();
  let incomplete = false;
  for (const p of detail.providers) {
    if (p.reservation_id.startsWith('quote-') || !booked.has(p.booking ? p.booking.status ?? '' : p.status ?? '')) continue;
    const b = p.booking;
    const cur = b?.currency_code?.trim().toUpperCase();
    const minor = b?.total_price == null ? NaN : Math.round(b.total_price * 100);
    if (!cur || !/^[A-Z]{3}$/.test(cur) || !Number.isSafeInteger(minor) || minor < 0) { incomplete = true; break; }
    const sum = (totals.get(cur) ?? 0) + minor;
    if (!Number.isSafeInteger(sum)) { incomplete = true; break; }
    totals.set(cur, sum);
  }
  if (incomplete) lines.facts.push([t('contractTotal'), t('incompleteTotal')]);
  else if (totals.size) lines.facts.push([t('contractTotal'), Array.from(totals.keys()).sort().map(cur => money(totals.get(cur)!, cur, locale)).join(' · ')]);
  if (detail.receiptsUnavailable) lines.facts.push([t('receipts'), t('receiptsUnavailable')]);
  return lines;
}
function bookingSchedule(b: DetailBooking, locale: string) {
  const start = b.event_time?.slice(0, 5);
  if (!b.event_date) return start;
  const date = civilDate(b.event_date);
  const label = date.toLocaleDateString(locale);
  if (!start) return label;
  const hours = b.hours_count ?? b.quote?.duration_hours;
  if (hours == null || !Number.isFinite(hours) || hours <= 0) return label + ' · ' + start;
  const [hour, minute] = start.split(':').map(Number);
  const end = hour * 60 + minute + Math.round(hours * 60);
  const endTime = [Math.floor(end / 60) % 24, end % 60].map(n => String(n).padStart(2, '0')).join(':');
  date.setDate(date.getDate() + Math.floor(end / 1440));
  return label + ' · ' + start + ' – ' + (end >= 1440 ? date.toLocaleDateString(locale) + ' · ' : '') + endTime;
}
/**
 * sql/780 — Whether the administrator may still change who collects the cash
 * left over on this booking. Mirrors every guard inside
 * admin_set_remaining_collector so no interface offers a button that the RPC
 * is going to refuse:
 *   · only a real reservation, never a pending quote
 *   · only a deposit booking with something actually left to collect, which is
 *     what a positive `remaining` encodes
 *   · not once the cash has been collected, because by then it is history
 *   · not on a cancelled or rejected booking
 * Deliberately NOT a server round trip: it decides whether to draw a control.
 */
export function canChangeCollector(p: Provider) {
  const d = p.deposit;
  const status = p.booking ? p.booking.status : p.status;
  return !!d
    && !p.reservation_id.startsWith('quote-')
    && d.remaining != null && d.remaining > 0
    && d.cash_collected == null
    && !['cancelled', 'rejected'].includes(status ?? '');
}
/**
 * sql/786 — Whether the cash left over may be registered as collected now.
 * Everything canChangeCollector requires, plus the event having STARTED: the
 * money often changes hands on arrival or mid-event, not only once it ends,
 * but registering a collection for an event that has not begun would record
 * money for something that can still be cancelled. Mirrors the guards inside
 * register_event_cash_collection so no interface offers a refused button.
 */
export function canRegisterCash(p: Provider) {
  const status = p.booking ? p.booking.status : p.status;
  return canChangeCollector(p)
    && (!!p.booking?.event_started_at || ['in_progress', 'completed'].includes(status ?? ''));
}
/**
 * Id de la cotización detrás de un proveedor que todavía no es reserva. El
 * detalle del evento los entrega como 'quote-<uuid>' para no confundirlos con
 * una reserva real.
 */
export function quoteIdOf(p: Provider): string | null {
  return p.reservation_id.startsWith('quote-') ? p.reservation_id.slice(6) : null;
}
/**
 * ¿Le toca al Admin ponerle precio a este proveedor? Solo cuando el grupo lo
 * maneja Daricefy (concierge) y la cotización sigue sin responder: el proveedor
 * no tiene cuenta con la que contestar, así que si el Admin no la captura, el
 * cliente nunca ve nada — y en una fiesta además frena a todos los demás.
 */
export function needsAdminPrice(p: Provider) {
  return !!quoteIdOf(p) && p.concierge === true && (p.quote?.status ?? p.status) === 'pending';
}
export function providerLines(p: Provider, t: Translate, locale: string) {
  const q = p.quote;
  const equipment = [q?.needs_sound, q?.needs_lighting, q?.needs_stage, q?.needs_led]
    .filter(v => v && !['no', 'no_group_brings', 'ya_tengo'].includes(v))
    .map(v => t('equipment.' + v, v!)).join(', ');
  const cur = p.booking ? p.booking.currency_code : p.currency ?? p.currency_code;
  const b = p.booking;
  const price = b ? b.total_price : p.total_price;
  const amount = price == null ? '' : [Number(price).toLocaleString(locale), cur].filter(Boolean).join(' ');
  const receipts = (b?.receipts ?? []).filter(r => r.currency && Number.isSafeInteger(r.amount_minor) && r.amount_minor >= 0);
  const method = b?.payment_method_type || consensus(receipts.map(r => r.method));
  const months = b?.msi_months ?? b?.installment_months;
  const bookingStatus = b ? b.status : p.status;
  const [receipt] = receipts;
  const settled = b && booked.has(b.status ?? '') && ['paid', 'fully_paid'].includes(b.payment_status ?? '')
    && cur && receipts.length === 1 && receipt.currency === cur && receipt.amount_minor > 0
    && b.total_price != null && receipt.amount_minor === Math.round(b.total_price * 100);
  // sql/780 — Deposit block. Major units, so it never goes through money(),
  // which divides by 100 for credited receipts. A null amount prints nothing
  // instead of a fake zero, the same rule the rest of this file follows.
  const d = p.deposit;
  const mayor = (v: number | null | undefined) =>
    v == null ? '' : [Number(v).toLocaleString(locale), cur].filter(Boolean).join(' ');
  // What the administrator verified against the bank wins over what the client
  // declared: while the proof is pending there is no verified figure yet, and
  // showing the declared one as if it were confirmed would be a lie.
  const depositAmount = d?.proof?.confirmed_amount ?? d?.proof?.declared_amount ?? d?.deposit_amount;
  const proofStatus = d?.proof?.status;
  const depositValue = [
    proofStatus && t('depositProof.' + proofStatus, proofStatus),
    mayor(depositAmount),
  ].filter(Boolean).join(' · ');
  return [
    [t('service'), [p.booking?.quote?.preset_package_name, p.genre || p.booking?.group?.genre].filter(Boolean).join(' · ')],
    [t(p.reservation_id.startsWith('quote-') ? 'quote' : 'bookings'), bookingStatus && fieldLabel('booking', bookingStatus, t)],
    [t('quote'), !p.reservation_id.startsWith('quote-') && q?.status && fieldLabel('booking', q.status, t)],
    [t('scheduledService'), b && bookingSchedule(b, locale)],
    [t('amount'), amount],
    [t('payments'), p.booking?.payment_status && fieldLabel('payment', p.booking.payment_status, t)],
    // sql/780 — Deposit. Goes right after the payment status, which is where
    // the administrator is already looking, and only renders when there is a
    // real deposit behind it.
    [t('deposit'), depositValue],
    [t('depositRemaining'), d && mayor(d.remaining)],
    [t('depositCollector'), d?.collector && t('collector.' + d.collector, d.collector)],
    [t('depositCash'), d && d.cash_collected != null && [
      mayor(d.cash_collected),
      d.collected_by_role && t('collectedBy.' + d.collected_by_role, d.collected_by_role),
    ].filter(Boolean).join(' · ')],
    [t('depositProviderTotal'), d && mayor(d.provider_total)],
    [t('depositCommission'), d && mayor(d.my_commission)],
    // sql/781 — Lo que le toca al proveedor DE ESTE ANTICIPO, lo que ya se le
    // transfirió y lo que falta. El pendiente solo se nombra cuando de verdad
    // queda algo: un "faltan 0" se lee como una tarea abierta.
    [t('depositOwedToProvider'), d && mayor(d.owed_from_deposit)],
    [t('depositTransferred'), d && d.transferred_to_group != null && [
      mayor(d.transferred_to_group),
      d.last_transfer_at && civilDate(String(d.last_transfer_at).slice(0, 10)).toLocaleDateString(locale),
    ].filter(Boolean).join(' · ')],
    [t('depositStillOwed'), (() => { const n = owedToProvider(p); return n != null && n > 0 && mayor(n); })()],
    [t('paymentMethod'), method && t('methods.' + method, method)],
    [t('installments'), months && months > 1 && String(months)],
    ...receipts.map(r => [t('creditedReceipt'), money(r.amount_minor, r.currency, locale)]),
    [t('bookingDue'), settled && money(0, cur, locale)],
    [t('equipmentLabel'), [equipment, p.has_own_sound && t('ownSound')].filter(Boolean).join(' · ')],
    [t('notes'), p.booking?.notes],
  ].filter((f): f is [string, string] => !!f[1]);
}
