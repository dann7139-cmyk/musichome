// Solo en memoria. npm install --prefix <temporal> --ignore-scripts @electric-sql/pglite@0.6.3
const { PGlite } = require('@electric-sql/pglite')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const db = new PGlite()
const id = n => '00000000-0000-4000-8000-' + String(n).padStart(12,'0')
const file = name => fs.readFileSync(path.join(__dirname,'../sql/drafts',name+'.sql'),'utf8')
const runAs = async n => db.query("select set_config('test.actor',$1,false)",[id(n)])
async function call(fn,action,payload={}) {
  return (await db.query('select public.'+fn+'($1,$2::jsonb) as result',[action,JSON.stringify(payload)])).rows[0].result
}
const owner = (...args)=>call('team_owner',...args)
const worker = (...args)=>call('team_worker',...args)
async function test() {
 await db.exec(`
 create role anon; create role authenticated; create schema auth;
 create function auth.uid() returns uuid language sql as $$select current_setting('test.actor')::uuid$$;
 create table auth.users(id uuid primary key, email text, email_confirmed_at timestamptz);
 create table profiles(id uuid primary key,role text);
 create table groups(id uuid, name text); create table events(id uuid,event_estado text,event_municipio text);
 create table quotes(id uuid,event_estado text,event_municipio text);
 create table reservations(id uuid primary key,group_id uuid,event_id uuid,quote_id uuid,
   event_date date,event_time time,address text,event_country text,event_city text,total_price numeric,
   deposit_amount numeric,payment_status text default 'deposit_paid',currency_code text,event_ended_at timestamptz,status text,payment_provider text);
 create table event_remaining_plan(reservation_id uuid primary key,collector text);
 create table event_cash_collections(reservation_id uuid primary key);
 create function admin_set_remaining_collector(uuid,text,text) returns jsonb language plpgsql as $$
 begin insert into public.event_remaining_plan values($1,$2) on conflict(reservation_id) do update set collector=$2;
 return '{"ok":true}';end;$$;
 `)
 for(const n of [1,2,3,4,5]) {
  await db.query("insert into auth.users values($1,$2,now())",[id(n),n+'@example.org'])
  await db.query('insert into profiles values($1,$2)',[id(n),n===1||n===5?'admin':n===4?'admin_ops':'client'])
 }
 await db.exec(file('team_operations'))
 await runAs(1)
 await assert.rejects(owner('list'),/owner_required/)
 await db.query('insert into field_team.owner(uid) values($1)',[id(1)])
 await db.exec('set role authenticated')
 const today=(await owner('list')).today
 const start=new Date(Date.parse(today)-14*86400000).toISOString().slice(0,10)
 if (process.argv.includes('--web')) {
   await require('./teamBrowser.test.cjs')({db,runAs,call,id,start,owner})
   return
 }
 const person={email:'2@example.org',name:'Test MX',country:'MX',city:'Guadalajara',region:'Jalisco',rate:'2000',currency:'MXN',starts:start}
 const {code}=await owner('create',person)
 const roster=await owner('list')
 assert.deepEqual(roster.weeks.map(w=>w.status),['current','due','due'])
 const staff=roster.staff[0].id
 assert(!JSON.stringify(roster).includes('invite_hash'))
 const receipt={staff,week:start,rate:2000,currency:'MXN'}
 await assert.rejects(owner('paid',{...receipt,rate:999}),/week_unavailable/)
 await owner('paid',receipt)
 await assert.rejects(owner('paid',receipt),/week_unavailable/)
 assert.equal((await owner('list')).weeks[2].status,'paid')
 assert.equal((await owner('attention')).due,1)
 for (const n of [2,3,4,5]){
  await runAs(n)
  for(const action of ['list','assign','paid','stop','create','photo','invite','options'])
    await assert.rejects(owner(action),/owner_required/)
  await assert.rejects(db.query('select * from field_team.weeks'),/permission denied/)
 }
 await runAs(3);await assert.rejects(worker('join',{code}),/invalid_invite/)
 await runAs(1)
 const usa = await owner('create',{...person,name:'USA',country:'US',region:'Texas',city:'Austin',email:'3@example.org',currency:'USD',rate:'350.75'})
 const usd = (await owner('list')).staff.find(s=>s.currency==='USD')
 await runAs(3)
 await db.exec("reset role;update field_team.staff set expires=now()-interval '1 second' where currency='USD';set role authenticated")
 await assert.rejects(worker('join',{code:usa.code}),/invalid_invite/)
 await runAs(1)
 const reissue = await owner('invite',{staff:usd.id})
 await runAs(3)
 await assert.rejects(worker('join',{code:usa.code}),/invalid_invite/)
 await db.exec("reset role;update auth.users set email_confirmed_at=null where email='3@example.org';set role authenticated")
 await assert.rejects(worker('join',{code:reissue.code}),/verified_account_required/)
 await db.exec("reset role;update auth.users set email_confirmed_at=now() where email='3@example.org';set role authenticated")
 assert((await worker('join',{code:reissue.code})).linked)
 await runAs(2);assert((await worker('join',{code})).linked)
 await assert.rejects(worker('join',{code}),/invalid_invite/)
 await db.exec('reset role')
 const reservation=id(7)
 await db.query("insert into events values($1,'Jalisco','Guadalajara')",[id(6)])
 await db.query("insert into reservations(id,event_id,event_country,total_price,deposit_amount,currency_code,status,payment_provider) values($1,$2,'MX',9000,4500,'MXN','confirmed','bank_transfer')",[reservation,id(6)])
 await db.exec('set role authenticated')
 await runAs(1)
 await assert.rejects(owner('assign',{staff:usd.id,reservation}),/not_eligible/)
 await owner('assign',{staff,reservation})
 await assert.rejects(owner('assign',{staff,reservation}),/already_assigned/)
 await runAs(3);assert.equal((await worker('list')).jobs.length,0)
 await runAs(2);assert.equal((await worker('attention')).count,1)
 const job=(await worker('list')).jobs[0]
 assert.equal(Number(job.amount),4500)
 assert.deepEqual(Object.keys(job).sort(),['address','amount','currency','date','finished','id','provider','reported','time'])
 await assert.rejects(worker('report',{id:job.id}),/not_reportable/)
 await db.exec("reset role;update events set event_municipio='Zapopan';set role authenticated")
 assert.equal((await worker('list')).jobs.length,0)
 await runAs(1);assert.equal((await owner('options',{reservation})).options.length,0)
 await db.exec("reset role;update events set event_municipio='Guadalajara';update event_remaining_plan set collector='group';set role authenticated")
 await runAs(2);assert.equal((await worker('list')).jobs.length,0)
 await runAs(1);await owner('assign',{staff,reservation})
 await db.exec("reset role;update reservations set status='completed';set role authenticated")
 await runAs(2);const job2=(await worker('list')).jobs[0]
 await worker('report',{id:job2.id})
 await assert.rejects(worker('report',{id:job2.id}),/not_reportable/)
 await db.exec('reset role')
 assert.equal((await db.query('select * from event_cash_collections')).rows.length,0)
 await runAs(1);assert.equal((await owner('attention')).reports,1)
 await owner('stop',{staff})
 const history=(await owner('list')).weeks
 assert.equal(history.find(w=>w.staff_id===staff&&w.week_start===start).status,'paid')
 assert.equal(history.filter(w=>w.currency==='USD'&&w.status==='due').length,2)
 await runAs(2);assert.deepEqual(await worker('list'),{linked:false,jobs:[]})
 await db.exec(`
 reset role;
 alter table profiles add column admin_country_scope text, add column admin_can_manage_payouts boolean default false;
 create table deposit_payment_proofs(id int);
 create schema storage;
 create table storage.objects(bucket_id text);
 insert into storage.objects values ('deposit-proofs');
 grant usage on schema storage to authenticated;
 grant select on storage.objects to authenticated;
 alter table storage.objects enable row level security;
 create policy dp_admin_read on storage.objects for select using(true);
 create policy dpp_admin_read on deposit_payment_proofs for select using(true);
 create policy erp_admin_read on event_remaining_plan for select using(true);
 create policy ecc_admin_read on event_cash_collections for select using(true);
 `)
 const signatures=['admin_get_pending_deposit_proofs(integer)','admin_get_deposit_bank_details()',
  'admin_get_pending_cash_collections(integer)','admin_set_deposit_bank_details(text,text,text,text,numeric)',
  'admin_review_deposit_proof(uuid,text,numeric,text)','admin_set_remaining_collector(uuid,text,text)',
  'register_event_cash_collection(uuid,numeric,text,text)']
 for(const name of signatures) await db.exec('create or replace function public.'+name+
   ' returns jsonb language plpgsql security definer as $$\nBEGIN\n RETURN jsonb_build_object(\'ok\',true); END; $$;')
 await assert.rejects(db.exec(file('team_access_guards')),/verify_single_admin_owner/)
 await db.exec('rollback')
 await db.query("update profiles set role='client' where id=$1",[id(5)])
 await db.exec(file('team_access_guards'))
 await assert.rejects(db.query("update profiles set role='admin' where id=$1",[id(2)]),/privileged_profile/)
 await assert.rejects(db.query("update profiles set admin_can_manage_payouts=true where id=$1",[id(2)]),/privileged_profile/)
 await db.exec('set role authenticated')
 for(const n of [1,2,4]){
   await runAs(n)
   for(const name of signatures.slice(0,-1)){
     const rpc=name.replace(/integer|text|numeric|uuid/g,'null')
     const res=await db.query('select public.'+rpc+' as result')
     assert.equal(res.rows[0].result.ok,n===1)
   }
   assert.equal((await db.query('select * from storage.objects')).rows.length,n===1?1:0)
 }
 console.log('OK: owner, private weeks, membership, zone, assignment, reporting and revocation')
}
test().catch(e=>{ console.error(e.message,e.position,e.where);process.exitCode=1 }).finally(()=>db.close())
