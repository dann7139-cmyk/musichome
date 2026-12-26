-- sql/798 — Trabajadores de campo: alta, sueldo semanal y encargos de cobranza.
--
-- Origen: sql/drafts/team_operations.sql (Codex). Se aplica porque la app y la
-- web YA traen la pantalla (src/components/FieldTeam.tsx y shared/TeamPanel.tsx)
-- y no se veía nada: las funciones public.team_owner y public.team_worker no
-- existían en el servidor. Eso era todo lo que faltaba.
--
-- Qué hace: crea un esquema aparte (field_team) con el personal, sus semanas
-- pagadas y los encargos de cobranza, más dos funciones de entrada. Es ADITIVO:
-- no reescribe ninguna función de dinero ni toca ninguna política existente.
--
-- Cambios respecto del borrador, con su motivo:
--   1. field_team.end_assignment() ya no puede tumbar un movimiento de dinero.
--      Vivía como trigger sobre event_remaining_plan y event_cash_collections,
--      que son la ruta real del anticipo y del efectivo; si ese UPDATE fallara,
--      fallaba la cobranza entera por un apunte secundario. Ahora avisa y deja
--      pasar.
--   2. Se da de alta al dueño aquí mismo, con una comprobación que revienta si
--      hubiera más de una cuenta 'admin'. El borrador lo dejaba para hacerse a
--      mano fuera de la app, y sin esa fila team_owner contesta 'owner_required'
--      a todo: la pantalla seguiría sin verse.
--   3. CREATE SCHEMA IF NOT EXISTS, para poder reintentar.
--
-- NO se aplica sql/drafts/team_access_guards.sql: cambia dpp_admin_read,
-- erp_admin_read, ecc_admin_read y dp_admin_read de 'admin/admin_ops' a "solo
-- el dueño", y le inyecta el mismo candado a 7 funciones de dinero. Eso dejaría
-- sin comprobantes de anticipo, sin plan de cobranza y sin el bucket
-- deposit-proofs a las tres cuentas admin_ops (MX y US) que hoy trabajan con
-- eso. Los trabajadores son cuentas con rol 'client' y esas políticas ya les
-- niegan el paso, así que ese archivo no aporta nada que no esté cubierto.

BEGIN;

CREATE SCHEMA IF NOT EXISTS field_team;
REVOKE ALL ON SCHEMA field_team FROM PUBLIC, anon, authenticated;

CREATE TABLE field_team.owner (
  singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
  uid uuid NOT NULL UNIQUE REFERENCES auth.users(id)
);
CREATE TABLE field_team.staff (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email text NOT NULL CHECK (email = lower(btrim(email)) AND length(email) <= 254 AND email ~ '^[^ @]+@[^ @]+[.][^ @]+$'),
  name text NOT NULL CHECK(length(name) BETWEEN 2 AND 90),
  photo text CHECK(length(photo) <= 120000 AND photo ~ '^data:image/jpeg;base64,/9j/[A-Za-z0-9+/=]+$'),
  country text NOT NULL CHECK(country IN ('MX','US','CA')),
  region text NOT NULL CHECK(length(region) BETWEEN 2 AND 80),
  city text NOT NULL CHECK(length(city) BETWEEN 2 AND 80),
  account uuid REFERENCES auth.users(id),
  invite_hash bytea UNIQUE,
  expires timestamptz,
  starts date NOT NULL,
  stopped date,
  rate numeric(12,2) NOT NULL CHECK(rate > 0 AND rate < 100000000),
  currency text NOT NULL CHECK(currency IN ('MXN','USD','CAD')),
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX staff_current_email ON field_team.staff(email) WHERE stopped IS NULL;
CREATE UNIQUE INDEX staff_current_account ON field_team.staff(account) WHERE stopped IS NULL;
CREATE TABLE field_team.weeks (
  staff_id uuid NOT NULL REFERENCES field_team.staff,
  week_start date NOT NULL,
  amount numeric(12,2) NOT NULL,
  currency text NOT NULL,
  recorded_by uuid NOT NULL REFERENCES auth.users(id),
  recorded_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(staff_id, week_start)
);
CREATE TABLE field_team.assignments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reservation_id uuid NOT NULL REFERENCES public.reservations,
  staff_id uuid NOT NULL REFERENCES field_team.staff,
  assigned_by uuid NOT NULL REFERENCES auth.users(id),
  assigned_at timestamptz NOT NULL DEFAULT now(),
  ended_at timestamptz,
  reported_at timestamptz
);
CREATE UNIQUE INDEX one_active_assignment ON field_team.assignments(reservation_id) WHERE ended_at IS NULL;
ALTER TABLE field_team.owner ENABLE ROW LEVEL SECURITY;
ALTER TABLE field_team.staff ENABLE ROW LEVEL SECURITY;
ALTER TABLE field_team.weeks ENABLE ROW LEVEL SECURITY;
ALTER TABLE field_team.assignments ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA field_team FROM PUBLIC, anon, authenticated;

CREATE FUNCTION field_team.is_owner() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog AS $$
 SELECT EXISTS (SELECT FROM field_team.owner o JOIN public.profiles p ON p.id=o.uid
                WHERE o.uid=auth.uid() AND p.role='admin')
$$;

-- Un cambio desde Calendario, Finanzas u otra pantalla retira el encargo
-- anterior. Cuelga de dos tablas por las que pasa dinero de verdad, así que un
-- fallo aquí NO puede abortar la operación de arriba: se avisa y se sigue. Lo
-- peor que pasa entonces es que un encargo se quede marcado como vigente, que
-- se arregla desde la pantalla; lo otro sería perder un cobro.
CREATE FUNCTION field_team.end_assignment() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog AS $$
BEGIN
  BEGIN
    UPDATE field_team.assignments SET ended_at=now()
    WHERE reservation_id=CASE WHEN TG_OP='DELETE' THEN OLD.reservation_id ELSE NEW.reservation_id END
      AND ended_at IS NULL;
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'field_team.end_assignment no pudo cerrar el encargo: %', SQLERRM;
  END;
  RETURN NULL;
END $$;
CREATE TRIGGER team_reset AFTER INSERT OR UPDATE OR DELETE ON public.event_remaining_plan
FOR EACH ROW EXECUTE FUNCTION field_team.end_assignment();
CREATE TRIGGER team_close AFTER INSERT ON public.event_cash_collections
FOR EACH ROW EXECUTE FUNCTION field_team.end_assignment();

-- Sin una zona completa y sin saldo vigente no se ofrece el encargo.
CREATE VIEW field_team.pending AS
 SELECT r.id, r.event_date, r.event_time, r.address, g.name AS provider,
   upper(trim(r.event_country)) AS country,
   trim(coalesce(nullif(trim(e.event_estado),''), q.event_estado)) AS region,
   trim(coalesce(nullif(trim(e.event_municipio),''),nullif(trim(r.event_city),''),q.event_municipio)) AS city,
   round(r.total_price-r.deposit_amount,2) AS balance, upper(r.currency_code) AS currency,
   (r.event_ended_at IS NOT NULL OR r.status='completed') AS finished
 FROM public.reservations r
 LEFT JOIN public.groups g ON g.id=r.group_id
 LEFT JOIN public.events e ON e.id=r.event_id
 LEFT JOIN public.quotes q ON q.id=r.quote_id
 WHERE r.payment_provider='bank_transfer' AND r.deposit_amount>0
   AND r.total_price>r.deposit_amount AND r.status IN ('confirmed','in_progress','completed')
   AND r.currency_code IS NOT NULL AND r.payment_status='deposit_paid'
   AND NOT EXISTS (SELECT FROM public.event_cash_collections c WHERE c.reservation_id=r.id);

CREATE VIEW field_team.eligible AS
 SELECT p.*,s.id AS staff_id,s.account FROM field_team.pending p
 JOIN field_team.staff s ON s.country=p.country AND lower(s.region)=lower(p.region)
   AND lower(s.city)=lower(p.city) AND s.stopped IS NULL
   AND s.starts<=(now() AT TIME ZONE 'America/Mexico_City')::date
 JOIN auth.users u ON u.id=s.account AND u.email_confirmed_at IS NOT NULL AND lower(u.email)=s.email
 JOIN public.profiles f ON f.id=u.id AND f.role='client';

CREATE VIEW field_team.active AS
 SELECT a.id,a.reported_at,a.assigned_at,p.id AS reservation_id,p.staff_id,p.account,p.event_date,p.event_time,p.address,p.provider,p.balance,p.currency,p.finished FROM field_team.assignments a
 JOIN field_team.eligible p ON p.id=a.reservation_id AND p.staff_id=a.staff_id
 JOIN public.event_remaining_plan plan ON plan.reservation_id=p.id AND plan.collector='admin'
 WHERE a.ended_at IS NULL;
-- Cada periodo empieza en el aniversario semanal de la fecha de alta.
CREATE VIEW field_team.payroll AS
 SELECT s.id AS staff_id, s.name, coalesce(w.currency,s.currency) AS currency,
   coalesce(w.amount,s.rate) AS rate, s.starts+7*i AS week_start,
   s.starts+7*i+6 AS week_end, w.recorded_at,
   CASE WHEN w.recorded_at IS NOT NULL THEN 'paid'
        WHEN s.starts+7*i+6 < today THEN 'due' ELSE 'current' END AS status
 FROM field_team.staff s
 CROSS JOIN (SELECT (now() AT TIME ZONE 'America/Mexico_City')::date AS today) clock
 CROSS JOIN LATERAL generate_series(0, (least(today,coalesce(s.stopped-1,today))-s.starts)/7) i
 LEFT JOIN field_team.weeks w ON w.staff_id=s.id AND w.week_start=s.starts+7*i
 WHERE s.starts+7*i<=today AND (s.stopped IS NULL OR s.starts+7*i+6<s.stopped OR w.recorded_at IS NOT NULL);

CREATE FUNCTION public.team_owner(action text, payload jsonb DEFAULT '{}')
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
  uid uuid:=auth.uid(); sid uuid:=(payload->>'staff')::uuid; rid uuid:=(payload->>'reservation')::uuid;
  person field_team.staff; code text; result jsonb; period date;
  today date:=(now() AT TIME ZONE 'America/Mexico_City')::date;
BEGIN
  IF NOT field_team.is_owner() THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501'; END IF;
  IF action='attention' THEN
    RETURN jsonb_build_object('due',(SELECT count(*) FROM field_team.payroll WHERE status='due'),
      'reports',(SELECT count(*) FROM field_team.active WHERE reported_at IS NOT NULL));
  ELSIF action='current' THEN
    RETURN jsonb_build_object('assigned',(SELECT jsonb_build_object('id',s.id,'name',s.name,'reported',a.reported_at)
      FROM field_team.active a JOIN field_team.staff s ON s.id=a.staff_id WHERE a.reservation_id=rid));
  ELSIF action='list' THEN
    RETURN jsonb_build_object('today',today,'staff',coalesce((
      SELECT jsonb_agg((to_jsonb(s)-'invite_hash'-'account'-'created_by') ||
        jsonb_build_object('linked',s.account IS NOT NULL) ORDER BY s.stopped NULLS FIRST,s.name)
      FROM field_team.staff s),'[]'::jsonb),
      'weeks',coalesce((SELECT jsonb_agg(to_jsonb(w) ORDER BY w.week_start DESC,w.name)
      FROM field_team.payroll w),'[]'::jsonb));
  ELSIF action='create' THEN
    IF NOT coalesce((payload->>'rate') ~ '^[0-9]{1,8}([.][0-9]{1,2})?$',false) THEN RAISE EXCEPTION 'invalid_rate'; END IF;
    IF (payload->>'starts')::date NOT BETWEEN today-366 AND today+366 THEN RAISE EXCEPTION 'invalid_start'; END IF;
    INSERT INTO field_team.staff(email,name,photo,country,region,city,starts,rate,currency,created_by)
    VALUES(lower(trim(payload->>'email')),trim(payload->>'name'),nullif(payload->>'photo',''),
      payload->>'country',trim(payload->>'region'),trim(payload->>'city'),(payload->>'starts')::date,
      (payload->>'rate')::numeric,payload->>'currency',uid) RETURNING id INTO sid;
  ELSIF action='options' THEN
    RETURN jsonb_build_object('area',(SELECT concat_ws(', ',city,region,country) FROM field_team.pending WHERE id=rid),
      'options',coalesce((SELECT jsonb_agg(jsonb_build_object('id',s.id,'name',s.name,'photo',s.photo) ORDER BY s.name)
      FROM field_team.eligible v JOIN field_team.staff s ON s.id=v.staff_id WHERE v.id=rid AND NOT v.finished),'[]'::jsonb),
      'assigned',(SELECT jsonb_build_object('id',s.id,'name',s.name,'photo',s.photo,'reported',a.reported_at)
        FROM field_team.active a JOIN field_team.staff s ON s.id=a.staff_id WHERE a.reservation_id=rid));
  END IF;
  SELECT * INTO person FROM field_team.staff WHERE id=sid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'unknown_staff'; END IF;
  IF action='paid' THEN
    period:=(payload->>'week')::date;
    INSERT INTO field_team.weeks(staff_id,week_start,amount,currency,recorded_by)
      SELECT staff_id,week_start,rate,currency,uid FROM field_team.payroll
      WHERE staff_id=sid AND week_start=period AND status IN ('current','due')
        AND rate=(payload->>'rate')::numeric AND currency=payload->>'currency'
      ON CONFLICT DO NOTHING;
    IF NOT FOUND THEN RAISE EXCEPTION 'week_unavailable'; END IF;
  ELSIF person.stopped IS NOT NULL THEN RAISE EXCEPTION 'staff_inactive';
  ELSIF action IN ('create','invite') AND person.account IS NULL THEN
    code:=replace(gen_random_uuid()::text,'-','');
    UPDATE field_team.staff SET invite_hash=sha256(convert_to(code,'UTF8')),expires=now()+interval '24 hours' WHERE id=sid;
    RETURN jsonb_build_object('code',code);
  ELSIF action='photo' THEN
    UPDATE field_team.staff SET photo=nullif(payload->>'photo','') WHERE id=sid;
  ELSIF action='stop' THEN
    UPDATE field_team.staff SET stopped=today,invite_hash=NULL WHERE id=sid;
    UPDATE field_team.assignments SET ended_at=now() WHERE staff_id=sid AND ended_at IS NULL;
  ELSIF action='assign' THEN
    PERFORM 1 FROM public.reservations WHERE id=rid FOR UPDATE;
    IF NOT EXISTS (SELECT FROM field_team.eligible WHERE id=rid AND staff_id=sid AND NOT finished)
      THEN RAISE EXCEPTION 'not_eligible'; END IF;
    IF EXISTS (SELECT FROM field_team.assignments WHERE reservation_id=rid AND ended_at IS NULL)
      THEN RAISE EXCEPTION 'already_assigned'; END IF;
    result:=public.admin_set_remaining_collector(rid,'admin',NULL);
    IF (result->>'ok')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'collector_failed'; END IF;
    INSERT INTO field_team.assignments(reservation_id,staff_id,assigned_by) VALUES(rid,sid,uid);
  ELSE RAISE EXCEPTION 'invalid_action'; END IF;
  RETURN jsonb_build_object('ok',true);
END $$;

CREATE FUNCTION public.team_worker(action text, payload jsonb DEFAULT '{}')
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE uid uuid:=auth.uid(); mail text;
BEGIN
  SELECT lower(u.email) INTO mail FROM auth.users u JOIN public.profiles p ON p.id=u.id
   WHERE u.id=uid AND u.email_confirmed_at IS NOT NULL AND p.role='client';
  IF mail IS NULL THEN RAISE EXCEPTION 'verified_account_required' USING ERRCODE='42501'; END IF;
  IF action='attention' THEN
    RETURN jsonb_build_object('count',(SELECT count(*) FROM field_team.active WHERE account=uid AND reported_at IS NULL));
  ELSIF action='join' THEN
    UPDATE field_team.staff SET account=uid,invite_hash=NULL,expires=NULL
     WHERE email=mail AND account IS NULL AND stopped IS NULL AND expires>now()
       AND invite_hash=sha256(convert_to(trim(payload->>'code'),'UTF8'));
    IF NOT FOUND THEN RAISE EXCEPTION 'invalid_invite'; END IF;
  ELSIF action='report' THEN
    UPDATE field_team.assignments a SET reported_at=now()
      WHERE a.id=(payload->>'id')::uuid AND a.ended_at IS NULL AND a.reported_at IS NULL
       AND EXISTS (SELECT FROM field_team.active v WHERE v.id=a.id AND v.account=uid AND v.finished);
    IF NOT FOUND THEN RAISE EXCEPTION 'not_reportable'; END IF;
  ELSIF action<>'list' THEN RAISE EXCEPTION 'invalid_action'; END IF;
  RETURN jsonb_build_object('linked',EXISTS(SELECT FROM field_team.staff WHERE account=uid AND email=mail AND stopped IS NULL),
    'jobs', coalesce((SELECT jsonb_agg(jsonb_build_object('id',v.id,'date',v.event_date,
      'time',v.event_time,'address',v.address,'provider',v.provider,'amount',v.balance,
      'currency',v.currency,'finished',v.finished,'reported',v.reported_at) ORDER BY v.event_date)
      FROM field_team.active v WHERE v.account=uid),'[]'::jsonb));
END $$;

-- Alta del único dueño. Sin esta fila, team_owner contesta 'owner_required' a
-- todo y la pantalla de Trabajadores se queda vacía. Se toma la cuenta 'admin'
-- y se revienta si hubiera más de una, para no elegir la equivocada en
-- silencio (las cuentas admin_ops NO cuentan: el dueño es uno solo).
DO $alta$
DECLARE cuantos integer;
BEGIN
  SELECT count(*) INTO cuantos FROM public.profiles WHERE role='admin';
  IF cuantos <> 1 THEN
    RAISE EXCEPTION 'se esperaba exactamente una cuenta admin, hay %', cuantos;
  END IF;
  INSERT INTO field_team.owner(uid) SELECT id FROM public.profiles WHERE role='admin'
  ON CONFLICT DO NOTHING;
END
$alta$;

REVOKE ALL ON ALL TABLES IN SCHEMA field_team FROM PUBLIC, anon, authenticated;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA field_team FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.team_owner(text,jsonb),public.team_worker(text,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.team_owner(text,jsonb),public.team_worker(text,jsonb) TO authenticated;

COMMIT;
