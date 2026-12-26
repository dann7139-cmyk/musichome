// Local fixture only. No network, credentials or real payment data.
// npm install --prefix .test-discount-db --no-save --ignore-scripts @electric-sql/pglite@0.6.3
const { PGlite } = require(require.resolve('@electric-sql/pglite', {
  paths: [require('node:path').resolve('.test-discount-db'), __dirname],
}));
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { randomUUID } = require('node:crypto');
const sql = file => readFileSync('sql/' + file + '.sql','utf8').replaceAll('\r','');

async function run(db) {
  const client = randomUUID(), admin = randomUUID(), group = randomUUID(), event = randomUUID();
  const first = randomUUID(), second = randomUUID();
  await db.exec(`
    CREATE SCHEMA auth;
    CREATE SCHEMA storage;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT current_setting('test.uid')::uuid $$;
    CREATE TABLE profiles(id uuid, role text, full_name text, created_at timestamp);
    CREATE TABLE groups(id uuid, owner_id uuid, name text);
    CREATE TABLE storage.objects(bucket_id text,name text);
    CREATE TABLE reservations(id uuid PRIMARY KEY, event_id uuid, client_id uuid, group_id uuid,
      currency_code text, status text, payment_status text, event_date date, created_at timestamp, folio text,
      total_price numeric, base_price numeric, group_earnings numeric, platform_commission numeric,
      service_fee_amount numeric, commission_amount numeric,
      payout_status text, held_at timestamp, deposit_amount numeric, payment_provider text,
      payment_method_type text,updated_at timestamp);
    CREATE FUNCTION calculate_commission() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      NEW.group_earnings:=COALESCE(NEW.base_price,ROUND(NEW.total_price/1.20,2));
      NEW.platform_commission:=ROUND(NEW.total_price-NEW.group_earnings,2);
      RETURN NEW;
    END $$;
    CREATE TRIGGER trg_calculate_commission BEFORE UPDATE OF total_price ON reservations
      FOR EACH ROW EXECUTE FUNCTION calculate_commission();
    CREATE TABLE deposit_payment_proofs(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
      reservation_id uuid, client_id uuid, declared_amount numeric, currency_code text, receipt_path text,
      transfer_reference text,transferred_at timestamp,client_note text,status text DEFAULT 'pending',
      created_at timestamp DEFAULT now(),reviewed_by uuid,reviewed_at timestamp,review_note text,confirmed_amount numeric);
    CREATE TABLE payment_config(key text,value text);
    CREATE TABLE financial_audit_logs(entity_type text,entity_id uuid,action text,actor_id uuid,actor_role text,amount numeric,notes text);
    CREATE TABLE notifications(user_id uuid,type text,title text,body text,data jsonb);
    CREATE TABLE wallets(user_id uuid PRIMARY KEY,available_balance numeric,pending_balance numeric,total_earned numeric,updated_at timestamp);
    CREATE TABLE group_wallets(id uuid DEFAULT gen_random_uuid(),group_id uuid,pending_balance numeric DEFAULT 0,pending_balance_usd numeric DEFAULT 0,total_earned numeric,updated_at timestamp);
    CREATE TABLE wallet_transactions(group_wallet_id uuid,group_id uuid,user_id uuid,type text,amount numeric,reservation_id uuid,description text,balance_after numeric,currency_code text);
    CREATE FUNCTION ensure_group_wallet(uuid) RETURNS void LANGUAGE sql AS $$ SELECT NULL::void $$;
    INSERT INTO group_wallets(group_id) VALUES ('${group}');
    INSERT INTO payment_config VALUES ('deposit_min_percent','50'),('deposit_bank_name','fixture'),('deposit_bank_clabe','fixture'),('deposit_bank_holder','fixture');
    INSERT INTO profiles VALUES ('${admin}','admin','Admin',now()), ('${client}','client','Cliente',now());
    INSERT INTO groups VALUES ('${group}',gen_random_uuid(),'Demo');
    INSERT INTO storage.objects VALUES ('deposit-proofs','${client}/fixture');
    INSERT INTO reservations(id,event_id,client_id,group_id,currency_code,status,payment_status,event_date,created_at,total_price,group_earnings,platform_commission)
      VALUES ${[first,second].map((id,i)=>`('${id}','${event}','${client}','${group}','MXN','accepted','unpaid',current_date,now()+interval '${i} hour',5000,4300,700)`).join(',')};
  `);
  const base = sql('773_deposit_transfer_proofs');
  for (const name of ['client_submit_deposit_proof','client_get_deposit_instructions','admin_get_pending_deposit_proofs','admin_review_deposit_proof']) {
    const start = base.indexOf('CREATE OR REPLACE FUNCTION public.' + name);
    await db.exec(base.slice(start,base.indexOf('$fn$;',start)+6));
  }
  for (const [file,tag] of [['778_deposit_flow_hardening','aviso'],['779_deposit_transfer_reference','instr'],['779_deposit_transfer_reference','cola']]) {
    const body = sql(file), marker = '$'+tag+'$';
    await db.exec(body.slice(body.indexOf('DO '+marker),body.indexOf(marker+';')+marker.length+1));
  }
  await db.exec(sql('event_transfer_discount_mxn'));
  const as = uid => db.exec(`SET test.uid='${uid}'`);
  const call = async code => (await db.query('SELECT '+code+' AS result')).rows[0].result;
  const info = id => call(`client_get_deposit_instructions('${id}')`);
  const submit = () => call(`client_submit_deposit_proof('${first}','${client}/fixture',2400,now(),NULL,'daricefy:transfer100')`);
  await as(admin);
  assert.equal((await info(first)).ok,false);
  await as(client);
  assert.equal((await info(first)).minimo,2500);
  await db.exec(`SET request.headers='{"x-daricefy-pricing":"transfer100"}'`);
  for (const change of ["currency_code='USD'", "event_id=NULL", "group_earnings=4950", "group_earnings=NULL", "status='cancelled'"]) {
    await db.exec(`BEGIN; UPDATE reservations SET ${change} WHERE id='${first}'`);
    assert.equal((await info(first)).transfer_discount,0);
    await db.exec('ROLLBACK');
  }
  assert.equal((await info(first)).minimo,2400);
  assert.equal((await info(second)).minimo,2500);
  const proof = await submit();
  assert.equal(proof.ok,true);
  assert.equal((await info(second)).transfer_discount,0);
  assert.equal(await call(`(SELECT total_price FROM reservations WHERE id='${first}')::int`),5000);
  await as(admin);
  const details = (await call('admin_get_pending_deposit_proofs(50)')).items[0];
  assert.deepEqual([details.total_price,details.mi_comision,details.le_doy,details.resto_por_cobrar],[4900,600,1800,2500]);
  assert.equal((await call(`admin_review_deposit_proof('${proof.proof_id}','reject',NULL,'fixture')`)).ok,true);
  await as(client);
  assert.equal((await info(first)).minimo,2400);
  const retry = await submit();
  await as(admin);
  const approve = amount => call(`admin_review_deposit_proof('${retry.proof_id}','approve',${amount})`);
  await db.exec(`BEGIN; UPDATE reservations SET total_price=5200 WHERE id='${first}'`);
  assert.equal((await approve(2400)).error,'transfer_terms_changed');
  await db.exec('ROLLBACK');
  assert.equal((await approve(2399)).ok,false);
  const result = await approve(2400);
  assert.deepEqual([result.remaining,result.platform_credited,result.group_credited],[2500,600,1800]);
  assert.equal((await approve(2400)).ok,false);
  await as(client);
  assert.equal((await info(second)).transfer_discount,0);
  assert.equal(await call(`(SELECT total_price FROM reservations WHERE id='${first}')::int`),4900);
  assert.equal(await call(`(SELECT group_earnings FROM reservations WHERE id='${first}')::int`),4300);
  assert.equal(await call(`(SELECT COUNT(*) FROM notifications WHERE body LIKE '%Ahorraste $100%' OR body LIKE '%cubrió los $100%')::int`),2);
  // The second booking still follows the unmodified approval path.
  const other = await call(`client_submit_deposit_proof('${second}','${client}/fixture',2500,now())`);
  assert.equal(other.ok,true);
  await as(admin);
  const regular = await call(`admin_review_deposit_proof('${other.proof_id}','approve',2500)`);
  assert.deepEqual([regular.remaining, regular.platform_credited, regular.group_credited], [2500,700,1800]);
  assert.equal(await call(`(SELECT total_price FROM reservations WHERE id='${second}')::int`),5000);
  assert.equal(await call(`(SELECT COUNT(*) FROM deposit_payment_proofs WHERE status='approved' AND discount_event_id IS NOT NULL)::int`),1);
  console.log('OK · total 4900, anticipo 2400, saldo 2500, proveedor 4300, Daricefy 600');
}
const db = new PGlite();
run(db).catch(e=>{ console.error(e.message,e.where); process.exitCode=1; }).finally(()=>db.close());
