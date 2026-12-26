// ARCHIVO GENERADO — NO EDITAR A MANO.
// Fuente canonica: shared/adminDeposits.ts
// Regenerar con:   npm run sync:shared   (desde web/)
// El porque de la copia esta en web/scripts/sync-shared.mjs

// Las dos RPC administrativas admiten hasta 200 pendientes, sin offset.
export const depositLimit = 200;
const pageSize = 5;

type DepositItem = {
  client_name?: string | null;
  group_name?: string | null;
  event_date?: string | null;
  folio?: string | null;
  transfer_reference?: string | null;
};

export function depositDate(raw?: string | null) {
  if (!raw) return '—';
  const date = new Date(/^\d{4}-\d{2}-\d{2}$/.test(raw) ? raw + 'T12:00:00' : raw);
  return Number.isNaN(date.getTime()) ? '—' :
    date.toLocaleDateString('es-MX', { day: '2-digit', month: 'short', year: 'numeric' });
}

function fold(text: string) {
  return text.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().trim();
}

export function depositPage<T extends DepositItem>(items: T[], query: string, requested: number) {
  const search = fold(query);
  const matches = !search ? items : items.filter(item => {
    const date = depositDate(item.event_date);
    const numeric = item.event_date?.slice(0, 10).split('-').reverse().join('/');
    const text = fold([item.client_name, item.group_name, item.folio, item.transfer_reference,
      date, numeric, item.event_date?.slice(0, 10)].join(' '));
    return search.split(/\s+/).every(word => text.includes(word));
  });
  const pages = Math.max(1, Math.ceil(matches.length / pageSize));
  const page = Math.min(pages, Math.max(1, requested));
  const start = (page - 1) * pageSize;
  return { rows: matches.slice(start, start + pageSize), page, pages, count: matches.length };
}

export function proofWarnings(item: {
  falta_ganancia_registrada?: boolean;
  cubre_el_minimo?: boolean;
  anticipo_cubre_comision?: boolean;
}) {
  const warnings: string[] = [];
  if (item.falta_ganancia_registrada) warnings.push('Falta la ganancia del proveedor. No se puede aprobar.');
  if (item.cubre_el_minimo === false) warnings.push('El importe declarado es menor al mínimo.');
  if (item.anticipo_cubre_comision === false && !item.falta_ganancia_registrada)
    warnings.push('El importe declarado no cubre la comisión.');
  return warnings;
}

// Vista previa para el administrador. El servidor determina el reparto al aprobar.
type ReviewTerms = {
  total_price: number;
  currency: string;
  mi_comision: number | null;
  minimo_requerido: number;
  falta_ganancia_registrada?: boolean;
  transfer_discount?: number;
};

export function reviewSummary(proof: ReviewTerms, input: string) {
  const cents = (value: unknown) => value == null || String(value).trim() === ''
    ? NaN : Math.round(Number(value) * 100);
  const total = cents(proof.total_price);
  const amount = /^\d+(?:\.\d{0,2})?$/.test(input.trim()) ? cents(input) : NaN;
  const fee = cents(proof.mi_comision);
  const minimum = cents(proof.minimo_requerido);
  const currency = proof.currency;
  const money = (n: number) => Number.isSafeInteger(n) && currency
    ? '$' + (n / 100).toLocaleString('es-MX', { minimumFractionDigits: 2, maximumFractionDigits: 2 }) + ' ' + currency
    : '—';
  const warning = !Number.isSafeInteger(total) || total <= 0 || !currency
    ? 'Faltan datos del total de la reserva.'
    : !Number.isSafeInteger(amount) || amount <= 0
    ? 'Escribe el importe con punto decimal y sin separadores de miles.'
    : amount > total ? 'El importe supera el total del evento.'
    : amount < minimum ? 'El importe es menor al mínimo de ' + money(minimum) + '.'
    : proof.falta_ganancia_registrada || !Number.isSafeInteger(fee) || fee < 0
    ? 'No hay un desglose válido para el proveedor.'
    : amount < fee ? 'El importe no cubre la comisión de Daricefy.' : '';
  const balance = total - amount;
  return {
    warning,
    event: [
      [proof.transfer_discount ? 'Total con descuento' : 'Total del evento', money(total)],
      ['Anticipo a revisar', money(amount)],
      ['Falta cobrar al cliente', warning ? '—' : money(balance)],
    ],
    split: warning ? [] : [
      ['Daricefy se queda con', money(fee)],
      ['Al proveedor le tocan', money(amount - fee)],
    ],
    next: warning ? '' : balance === 0
      ? 'Si apruebas, el cliente ya no deberá nada.'
      : 'Al aprobar, elige quién cobra el resto. Si vas tú, entrega todo ese efectivo al proveedor.',
  };
}

export function recentCashFirst<T extends { reservation_id: string }>(items: T[], id: string | null) {
  const index = id ? items.findIndex(item => item.reservation_id === id) : -1;
  return index > 0 ? [items[index], ...items.slice(0, index), ...items.slice(index + 1)] : items;
}
