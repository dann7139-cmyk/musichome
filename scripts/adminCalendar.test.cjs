const test = require('node:test');
const assert = require('node:assert/strict');
const { calendarView, civilDate, dateKey, detailLines, entryLines, loadDetail, loadMonth, makeEntries,
  monthCells, moveMonth, providerCount, providerLines, canChangeCollector, loadTally, owedToProvider } = require('../shared/adminCalendar.ts');

const event = {
  id: 'a', name: 'Boda', event_date: '2026-12-18', event_time: '18:00:00', end_time: '01:00:00',
  event_estado: 'Jalisco', event_municipio: null, status: 'active', event_type: 'boda', client: null,
};
const booking = { id: '1', event_id: 'a', group_id: 'g1', event_country: 'MX', event_city: 'Guadalajara',
  status: 'confirmed', payment_status: 'deposit_pending', quote: null };
const legacy = { ...booking, id: 'legacy', event_id: null, event_date: event.event_date, event_time: null, client: null };
const signal = () => new AbortController().signal;
const tr = (key, fallback) => fallback ?? key;

test('civil dates, midnight, leap year and December to January', () => {
  assert.equal(dateKey(civilDate('2024-02-29')), '2024-02-29');
  assert.equal(monthCells('2024-02').filter(Boolean).length, 29);
  assert.equal(monthCells('2025-02').filter(Boolean).length, 28);
  assert.equal(monthCells('2026-11')[0], '2026-11-01');
  assert.equal(moveMonth('2026-12-31', 1), '2027-01-01');
  assert.equal(moveMonth('2027-01-31', -1), '2026-12-01');
  for (const timezone of ['America/Mexico_City', 'America/Los_Angeles', 'UTC']) {
    const old = process.env.TZ;
    try {
      process.env.TZ = timezone;
      for (const day of ['2026-03-08', '2026-11-01', '2027-01-01']) assert.equal(dateKey(civilDate(day)), day);
    } finally {
      if (old) process.env.TZ = old;
      else delete process.env.TZ;
    }
  }
});

test('one canonical event, distinct providers and independent legacy bookings', () => {
  const rows = Array.from({ length: 5 }, (_, i) => ({ ...booking, id: String(i), group_id: 'g' + i }));
  rows.push({ ...booking, id: 'repeat' }, { ...booking, id: 'pending', group_id: 'g1', status: 'pending_payment' },
    { ...booking, id: 'cancelled', group_id: 'cancelled', status: 'cancelled' });
  const entries = makeEntries([event, { ...event, id: 'b', event_time: '09:00:00' }], rows,
    [legacy, { ...legacy, id: 'legacy2' }]);
  assert.deepEqual(entries.map(e => e.id), ['b', 'a', 'legacy', 'legacy2']);
  assert.equal(providerCount(entries[1]), 5);
  const { totals } = calendarView(entries, {}, event.event_date);
  assert.deepEqual(totals, { month: 2, today: 2, confirmed: 1, pending: 1, upcoming: 0, legacy: 2 });
  const filtered = calendarView(entries, { country: 'MX', type: 'boda', region: 'Jalisco', city: 'Guadalajara', status: 'active' }, '2026-12-17');
  assert.deepEqual(filtered.days[event.event_date].map(x => x.id), ['a']);
  assert.equal(filtered.totals.upcoming, 1);
  assert.equal(calendarView(entries, { country: 'CA' }, event.event_date).totals.month, 0);
});

test('conflicting countries, quote snapshots, unknown values and overnight end time', () => {
  const [e] = makeEntries([event], [booking, { ...booking, id: '2', event_country: 'US' }], []);
  assert.equal(e.country, null);
  const lines = entryLines(e, tr, 'es-MX');
  assert.match(lines.when, /18:00 – 01:00/);
  assert.deepEqual(lines.facts.find(([k]) => k === 'payments'), ['payments', 'deposit_pending']);
  assert.ok(!lines.facts.some(([k]) => k === 'client'));
  const facts = providerLines({ total_price: null, reservation_id: 'quote-1', status: 'quoted', group_name: null, genre: null }, tr, 'en-US');
  assert.deepEqual(facts, [['quote', 'quoted']]);
  assert.equal(makeEntries([], [], [{ ...legacy, quote: { event_type: 'boda', event_estado: 'Jalisco' } }])[0].type, 'boda');
});

// Exercise URL construction and response decoding in both installed SDKs.
// Every request is served in memory. No Supabase environment or token is used.
for (const directory of ['..', '../web']) {
  const { createClient } = require(require.resolve('@supabase/supabase-js', { paths: [require('node:path').resolve(__dirname, directory)] }));
  const client = (fetch) => createClient('https://calendar.invalid', 'test-only', {
    auth: { autoRefreshToken: false, persistSession: false }, global: { fetch },
  });
  test(directory + ' paginates a month above the server cap and scopes linked bookings to parent dates', async () => {
    const events = Array.from({ length: 1003 }, (_, i) => ({ ...event, id: String(i).padStart(4, '0') }));
    const db = client(async (input, options) => {
      assert.equal(options.method, 'GET');
      const url = new URL(input);
      const params = url.searchParams;
      const linked = params.get('select').includes('!inner');
      const dateColumn = linked ? 'events.event_date' : 'event_date';
      assert.deepEqual(params.getAll(dateColumn), ['gte.2026-12-01', 'lt.2027-01-01']);
      assert.equal(params.get('order'), 'id.asc');
      const table = url.pathname.split('/').pop();
      if (table === 'reservations' && !linked) assert.equal(params.get('event_id'), 'is.null');
      const records = table === 'events' ? events : linked ? [{ ...booking, event_id: '0001' }] : [legacy];
      const after = params.get('id')?.slice(3) ?? '';
      return Response.json(records.filter(row => row.id > after).slice(0, 73));
    });
    const entries = await loadMonth(db, '2026-12', signal());
    assert.equal(entries.length, 1004);
    assert.equal(calendarView(entries, {}, event.event_date).totals.month, 1003);
    assert.equal(providerCount(entries.find(e => e.id === '0001')), 1);
  });
  test(directory + ' preserves errors, distinguishes missing detail, handles legacy quote schemas', async () => {
    const denied = client(async () => Response.json({ message: 'denied' }, { status: 403 }));
    await assert.rejects(loadMonth(denied, '2026-12', signal()));
    const missing = client(async input => Response.json(String(input).includes('/rpc/') ? { ok: false, error: 'not_found' } : []));
    assert.equal(await loadDetail(missing, 'event', 'deleted', signal()), null);
    const older = client(async input => {
      if (new URL(input).pathname.endsWith('/payment_receipts')) return Response.json({ message: 'denied' }, { status: 403 });
      const params = new URL(input).searchParams;
      assert.equal(params.get('event_id'), 'is.null');
      if (params.get('select').includes('preset_package_name')) {
        return Response.json({ code: '42703', message: 'column preset_package_name does not exist' }, { status: 400 });
      }
      return Response.json(params.getAll('id').length > 1 ? [] : [legacy]);
    });
    const detail = await loadDetail(older, 'reservation', 'legacy', signal());
    assert.equal(detail.entry.id, 'legacy');
    assert.equal(detail.providers.length, 1);
    assert.equal(detail.receiptsUnavailable, true);
  });
  test(directory + ' tallies both sources all time and never counts rows it did not fetch', async () => {
    // A counting query answers with zero rows: the number travels in the
    // content-range header. Mock it the same way the server does.
    const counted = [];
    const counts = { 'events|all': 18, 'events|past': 17, 'reservations|all': 4, 'reservations|past': 1 };
    const db = client(async (input, options) => {
      const url = new URL(input), params = url.searchParams;
      const table = url.pathname.split('/').pop();
      if (options.method === 'HEAD') {
        const past = params.has('event_date');
        if (table === 'reservations') assert.equal(params.get('event_id'), 'is.null');
        if (past) assert.equal(params.get('event_date'), 'lt.2026-12-21');
        counted.push(table + '|' + (past ? 'past' : 'all'));
        const n = counts[table + '|' + (past ? 'past' : 'all')];
        return new Response(null, { status: 200, headers: { 'content-range': '0-0/' + n } });
      }
      // The two "first ever" probes ask for a single oldest row.
      assert.equal(params.get('order'), 'event_date.asc');
      assert.equal(params.get('limit'), '1');
      return Response.json(table === 'events' ? [{ event_date: '2026-07-13' }] : [{ event_date: '2025-11-02' }]);
    });

    const tally = await loadTally(db, '2026-12-21', signal());
    assert.deepEqual(tally, { total: 22, done: 18, upcoming: 4, firstDate: '2025-11-02' });
    assert.deepEqual(counted.sort(), ['events|all', 'events|past', 'reservations|all', 'reservations|past']);

    // A failing count must not be read as a zero: an administrator would take
    // "0 events ever" as fact.
    const broken = client(async (input, options) =>
      options.method === 'HEAD'
        ? new Response(null, { status: 403 })
        : Response.json([{ event_date: '2026-01-01' }]));
    await assert.rejects(loadTally(broken, '2026-12-21', signal()));
  });
  test(directory + ' reads receipts only for the selected event and preserves unlisted reservations', async () => {
    const reads = [];
    const row = { ...legacy, event_id: event.id, id: 'unlisted', currency_code: 'USD', total_price: 100,
      status: 'confirmed', payment_status: 'paid', hours_count: 3.5, event_time: '23:30', msi_months: 3 };
    const db = client(async (input, options) => {
      const url = new URL(input), params = url.searchParams;
      const table = url.pathname.split('/').pop();
      reads.push([table, options.method]);
      if (table === 'admin_get_event_detail') return Response.json({ ok: true, providers: [], sound_summary: null });
      if (table === 'events') return Response.json([event]);
      if (table === 'reservations') {
        assert.equal(params.get('event_id'), 'eq.a');
        return Response.json(params.has('id') ? [] : [row]);
      }
      assert.equal(table, 'payment_receipts');
      assert.equal(params.get('reservation.event_id'), 'eq.a');
      assert.equal(params.get('money_state'), 'eq.credited');
      assert.equal(params.get('settlement_status'), 'eq.credited');
      return Response.json(params.has('id') ? [] : [{ id: 'receipt', reservation_id: row.id, currency: 'USD', amount_minor: 10000, method: 'card' }]);
    });
    const d = await loadDetail(db, 'event', event.id, signal());
    assert.equal(d.receiptsUnavailable, false);
    assert.equal(d.providers.length, 1);
    const facts = Object.fromEntries(providerLines(d.providers[0], tr, 'en-US'));
    assert.equal(facts.scheduledService, '12/18/2026 · 23:30 – 12/19/2026 · 03:00');
    assert.equal(facts.paymentMethod, 'card');
    assert.equal(facts.installments, '3');
    assert.equal(facts.creditedReceipt, '100.00 USD');
    assert.equal(facts.bookingDue, '0.00 USD');
    assert.equal(Object.fromEntries(detailLines(d, tr, 'en-US').facts).contractTotal, '100.00 USD');
    assert.ok(reads.every(([table, method]) => table === 'admin_get_event_detail' || method === 'GET'));
  });
}

test('contract totals separate currencies, exclude quotes and cancellations, flag missing prices', () => {
  const contract = (id, price, currency, status = 'confirmed') => ({ reservation_id: id, booking:
    { ...legacy, status, id, total_price: price, currency_code: currency }, status });
  const detail = { entry: makeEntries([event], [], [])[0], providers: [
    contract('1', 0.1, 'USD'), contract('2', 0.2, 'USD'), contract('3', 200, 'MXN'),
    contract('4', 500, 'USD', 'cancelled'), { reservation_id: 'quote-only', status: 'quoted', total_price: 900 },
  ] };
  const total = () => Object.fromEntries(detailLines(detail, tr, 'en-US').facts).contractTotal;
  assert.equal(total(), '200.00 MXN · 0.30 USD');
  detail.providers.push(contract('5', null, 'USD'));
  assert.equal(total(), 'incompleteTotal');
  detail.providers.pop();
  detail.providers.push(contract('6', 100, null));
  assert.equal(total(), 'incompleteTotal');
});

// sql/780 — the deposit block the administrator reads in the event detail.
test('deposit block: verified amount wins, nulls print nothing, absence hides every line', () => {
  const withDeposit = (deposit) => Object.fromEntries(providerLines(
    { reservation_id: '1', booking: { ...legacy, total_price: 10000, currency_code: 'MXN' }, deposit },
    tr, 'en-US'));

  // sql/781 — what is still owed to the provider out of the deposit.
  // 10,000 total with a 5,000 deposit and a 2,000 commission leaves 3,000 for
  // the provider, which is the split the business actually uses.
  const owedBase = { owed_from_deposit: 3000, transferred_to_group: null, last_transfer_at: null };
  const owed = (over) => owedToProvider({ reservation_id: '1', deposit: { ...owedBase, ...over } });
  assert.equal(owed({}), 3000);                                            // nada transferido aun
  assert.equal(owed({ transferred_to_group: 1000 }), 2000);                // abonado a medias
  assert.equal(owed({ transferred_to_group: 3000 }), 0);                   // saldado
  assert.equal(owed({ transferred_to_group: 3500 }), -500);                // de mas: se ve, no se esconde
  assert.equal(owed({ owed_from_deposit: null }), null);                   // no se sabe, no es cero
  assert.equal(owedToProvider({ reservation_id: '1' }), null);             // sin anticipo
  // Centavos: la resta no debe arrastrar binario (0.1 + 0.2 y familia).
  assert.equal(owed({ owed_from_deposit: 3000.1, transferred_to_group: 1000.2 }), 1999.9);

  // Approved, collected by Daricefy: the six lines carry real figures.
  const full = withDeposit({
    payment_status: 'deposit_paid', deposit_amount: 5000, remaining: 5000,
    proof: { status: 'approved', declared_amount: 5000, confirmed_amount: 5000, reviewed_at: '2026-12-20T00:00:00Z' },
    collector: 'admin', cash_collected: 5000, collected_by_role: 'admin',
    provider_total: 8000, my_commission: 2000,
  });
  assert.equal(full.deposit, 'approved · 5,000 MXN');
  assert.equal(full.depositRemaining, '5,000 MXN');
  assert.equal(full.depositCollector, 'admin');
  assert.equal(full.depositCash, '5,000 MXN · admin');
  assert.equal(full.depositProviderTotal, '8,000 MXN');
  assert.equal(full.depositCommission, '2,000 MXN');

  // Pending: only the client's declared figure exists. Nothing is verified
  // yet, so no cash line and no confirmed amount may be implied.
  const pending = withDeposit({
    payment_status: 'deposit_pending', deposit_amount: null, remaining: null,
    proof: { status: 'pending', declared_amount: 4800, confirmed_amount: null, reviewed_at: null },
    collector: 'group', cash_collected: null, collected_by_role: null,
    provider_total: 8000, my_commission: 2000,
  });
  assert.equal(pending.deposit, 'pending · 4,800 MXN');
  assert.ok(!('depositRemaining' in pending), 'a null remaining must not print a zero');
  assert.ok(!('depositCash' in pending), 'nothing was collected yet');
  assert.equal(pending.depositCollector, 'group');

  // Rejected: the attempt stays visible even though sql/773 returns the
  // reservation to unpaid, so the administrator can see it was tried.
  assert.equal(withDeposit({
    payment_status: 'unpaid', deposit_amount: null, remaining: null,
    proof: { status: 'rejected', declared_amount: 3000, confirmed_amount: null, reviewed_at: '2026-12-20T00:00:00Z' },
    collector: 'group', cash_collected: null, collected_by_role: null,
    provider_total: null, my_commission: null,
  }).deposit, 'rejected · 3,000 MXN');

  // Without a registered provider earning there is no commission to state:
  // the line disappears instead of claiming zero.
  const sinGanancia = withDeposit({
    payment_status: 'deposit_paid', deposit_amount: 5000, remaining: 5000,
    proof: { status: 'approved', declared_amount: 5000, confirmed_amount: 5000, reviewed_at: null },
    collector: 'group', cash_collected: null, collected_by_role: null,
    provider_total: null, my_commission: null,
  });
  assert.ok(!('depositCommission' in sinGanancia));
  assert.ok(!('depositProviderTotal' in sinGanancia));

  // A card or OXXO booking carries no deposit at all: not one line shows up.
  const ninguno = withDeposit(null);
  for (const k of ['deposit', 'depositRemaining', 'depositCollector', 'depositCash',
                   'depositProviderTotal', 'depositCommission']) {
    assert.ok(!(k in ninguno), k + ' must not appear without a deposit');
  }
});

// sql/780 — the gate that decides whether the calendar draws the collector
// buttons at all. It must refuse every case the RPC refuses, or the
// administrator gets a button that fails.
test('collector picker only appears where the RPC would accept the change', () => {
  const base = {
    payment_status: 'deposit_paid', deposit_amount: 5000, remaining: 5000,
    proof: { status: 'approved', declared_amount: 5000, confirmed_amount: 5000, reviewed_at: null },
    collector: 'group', cash_collected: null, collected_by_role: null,
    provider_total: 8000, my_commission: 2000,
  };
  const prov = (over = {}, deposit = base) => ({
    reservation_id: '1', status: 'confirmed', group_name: null, genre: null, total_price: 10000,
    deposit, ...over,
  });

  assert.equal(canChangeCollector(prov()), true);

  // No deposit at all: card, OXXO or SPEI paid the whole event. The absent
  // key is built by hand on purpose — passing undefined through the helper
  // would hit its default parameter and silently restore the deposit.
  assert.equal(canChangeCollector(prov({}, null)), false);
  assert.equal(canChangeCollector({ reservation_id: '1', status: 'confirmed', group_name: null, genre: null, total_price: 10000 }), false);

  // Nothing left to collect.
  assert.equal(canChangeCollector(prov({}, { ...base, remaining: 0 })), false);
  assert.equal(canChangeCollector(prov({}, { ...base, remaining: null })), false);

  // Already collected: by then it is history, not a decision.
  assert.equal(canChangeCollector(prov({}, { ...base, cash_collected: 5000 })), false);
  assert.equal(canChangeCollector(prov({}, { ...base, cash_collected: 0 })), false);

  // A pending quote has no reservation to attach the plan to.
  assert.equal(canChangeCollector(prov({ reservation_id: 'quote-9' })), false);

  // Dead bookings.
  for (const status of ['cancelled', 'rejected']) {
    assert.equal(canChangeCollector(prov({ status })), false, status);
  }
  // The booking row wins over the provider summary when both are present.
  assert.equal(canChangeCollector({ ...prov(), booking: { ...legacy, status: 'cancelled' } }), false);
  assert.equal(canChangeCollector({ ...prov(), booking: { ...legacy, status: 'confirmed' } }), true);
});

test('ambiguous states, absent receipts and other currencies never produce a balance', () => {
  for (const [status, currency, receipts] of [
    ['deposit_pending', 'MXN', []], ['deposit_paid', 'MXN', []], ['paid', 'MXN', []],
    ['paid', 'USD', [{ currency: 'MXN', amount_minor: 4200 }]],
    ['paid', 'MXN', [{ currency: 'MXN', amount_minor: 4000 }]],
    ['refunded', 'MXN', [{ currency: 'MXN', amount_minor: 4200 }]],
  ]) {
    const p = { reservation_id: '1', booking: { ...legacy, total_price: 42, payment_status: status, currency_code: currency, receipts } };
    assert.ok(!Object.fromEntries(providerLines(p, tr, 'es-MX')).bookingDue);
  }
});
