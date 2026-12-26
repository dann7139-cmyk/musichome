const test = require('node:test');
const assert = require('node:assert/strict');
const ts = require('typescript');
const source = require('node:fs').readFileSync(require.resolve('../src/utils/groupStats.ts'), 'utf8');
const stats = {};
new Function('exports', ts.transpile(source, { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }))(stats);

const now = new Date(2026, 0, 12);
const booking = {
  status: 'confirmed', payment_status: 'fully_paid', currency_code: 'MXN',
  group_earnings: '1000.25', event_date: '2026-01-01', hours_count: 2,
};
const read = (...changes) => stats.groupRevenue(changes.map(c => ({...booking, ...c})), now);

test('monthly amounts use the local event date and separate years', () => {
  const [mx] = read({}, {event_date:'2025-12-31'}, {event_date:'2025-01-01'}, {event_date:'2026-02-01'}).currencies;
  assert.equal(mx.current, 1000.25);
  assert.equal(mx.chart.length, 6);
  assert.equal(mx.chart[4].value, 1000.25);
  assert.equal(mx.amount, 4001);
});
test('no deposit, pending payment or cancelled reservation contributes a full payment', () => {
  const result = read({payment_status:'deposit_paid'}, {payment_status:'pending'}, {status:'cancelled'}, {payment_status:'refunded'});
  assert.equal(result.deposits, 1);
  assert.deepEqual(result.currencies, []);
});
test('no conversion or assumed currency', () => {
  const result = read({}, {currency_code:'USD'}, {currency_code:null}, {group_earnings:null});
  assert.equal(result.omitted, 2);
  assert.deepEqual(result.currencies.map(i => [i.code,i.amount]), [['MXN',1000.25], ['USD',1000.25]]);
});
test('hourly average uses contracted hours and needs complete durations', () => {
  assert.equal(read({}, {payment_status:'paid', hours_count:3}).currencies[0].perHour, 400.1);
  assert.equal(read({}, {hours_count:null}).currencies[0].perHour, null);
  assert.deepEqual(read().currencies, []);
});
