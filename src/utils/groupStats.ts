export type GroupBooking = {
  status: string | null;
  payment_status: string | null;
  currency_code: string | null;
  group_earnings: number | string | null;
  event_date: string | null;
  event_city?: string | null;
  event_time?: string | null;
  hours_count?: number | string | null;
};

export const localDay = (date: Date) => [
  date.getFullYear(), String(date.getMonth() + 1).padStart(2, '0'), String(date.getDate()).padStart(2, '0'),
].join('-');

// Amounts assigned to the group on fully paid reservations, grouped by
// service date. Neither a deposit nor a payout is a full client payment.
export function groupRevenue(rows: GroupBooking[], now: Date) {
  const months = Array.from({ length: 6 }, (_, i) => {
    const d = new Date(now.getFullYear(), now.getMonth() - 5 + i, 1);
    return { key: localDay(d).slice(0, 7), label: d.toLocaleDateString('es-MX', { month: 'short' }).replace('.', '') };
  });
  const byCurrency = new Map<string, { cents: number; count: number; hours: number; durations: number; monthly: number[] }>();
  let omitted = 0;
  let deposits = 0;
  for (const row of rows) {
    if (['cancelled', 'rejected', 'expired'].includes(row.status ?? '')) continue;
    if (row.payment_status === 'deposit_paid') deposits++;
    if (!['paid', 'fully_paid'].includes(row.payment_status ?? '')) continue;
    const code = row.currency_code?.trim().toUpperCase();
    const amount = Number(row.group_earnings);
    if (!code || !/^[A-Z]{3}$/.test(code) || !String(row.group_earnings ?? '').trim() ||
      !Number.isFinite(amount) || amount < 0 || !row.event_date) {
      omitted++;
      continue;
    }
    const item = byCurrency.get(code) ?? { cents: 0, count: 0, hours: 0, durations: 0, monthly: months.map(() => 0) };
    const cents = Math.round(amount * 100);
    item.cents += cents;
    item.count++;
    const duration = Number(row.hours_count);
    if (duration > 0 && Number.isFinite(duration)) { item.hours += duration; item.durations++; }
    const index = months.findIndex(m => m.key === row.event_date?.slice(0, 7));
    if (index >= 0) item.monthly[index] += cents;
    byCurrency.set(code, item);
  }
  const currencies = Array.from(byCurrency, ([code, item]) => ({
    code, count: item.count, amount: item.cents / 100, current: item.monthly[5] / 100,
    perBooking: item.cents / 100 / item.count,
    perHour: item.durations === item.count ? item.cents / 100 / item.hours : null,
    chart: months.map((month, i) => ({ ...month, value: item.monthly[i] / 100 })),
  })).sort((a, b) => a.code.localeCompare(b.code));
  return { currencies, omitted, deposits };
}

export const groupMoney = (amount: number, code: string) =>
  amount.toLocaleString('es-MX', { maximumFractionDigits: 2 }) + ' ' + code;
