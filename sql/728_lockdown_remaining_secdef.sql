-- ═══════════════════════════════════════════════════════════════════════════
-- sql/728 — ETAPA 3.6C (v2): cierra las 20 SECURITY DEFINER que escriben
--           sin mirar la identidad del llamador, y retira TRUNCATE de
--           anon / authenticated.
-- ═══════════════════════════════════════════════════════════════════════════
-- MANIFIESTO CERRADO EN 20 FUNCIONES. Es el conjunto exacto que devuelve el
-- selector [C4] de sql/732 contra produccion, descontadas sus 5 excepciones
-- declaradas (3 metricas publicas, submit_provider_application y
-- cancel_reservation, esta ultima ya cerrada por ACL en sql/730 PASO 3).
--
-- Las 20 comparten dos propiedades por construccion del selector: todas son
-- SECURITY DEFINER y todas ESCRIBEN. Ninguna es de solo lectura.
--
-- ── POR QUE EL INVENTARIO VIEJO DECIA 17 ───────────────────────────────────
-- 17 - 3 + 6 = 20.
--   -3 : las 3 metricas pasaron a ser excepciones declaradas del canario.
--   +6 : create_manual_refund, log_payment_event, run_daily_notification_engine,
--        send_city_notifications, send_client_city_notifications,
--        notify_seeding_followup.
-- El canario viejo (727) excluia toda funcion cuyo cuerpo mencionara
-- `role =`, `role IN`, `is_admin` o `auth.role()`. Las 14 originales no
-- mencionan `role`; estas 6 si. Corte 6/6 exacto. Pero su `role` NO autoriza
-- nada: elige DESTINATARIOS (`p.role = 'group'`) o se ATRIBUYE la accion
-- (`SELECT id INTO v_admin_id FROM profiles WHERE role = 'admin' LIMIT 1`).
-- Es el mismo error conceptual de 727: tomar la mencion de un chequeo de rol
-- como prueba de que el chequeo existe.
--
-- ── TRES FORMAS DE ACL, NO UNA (medido en produccion) ──────────────────────
--   A) 16 funciones : `=X/postgres` (PUBLIC) + anon=X + authenticated=X
--   B)  3 funciones : SOLO PUBLIC (run_daily_notification_engine,
--       send_city_notifications, send_client_city_notifications). `anon` llega
--       HEREDANDO de PUBLIC, sin grant propio.
--   C)  1 funcion   : create_manual_refund — SIN PUBLIC, con `anon=X` DIRECTO.
--       Un `REVOKE ... FROM PUBLIC` NO lo quitaria. Hay que nombrar `anon`.
-- El REVOKE uniforme `FROM PUBLIC, anon, authenticated` cubre las tres formas
-- (revocar un grant inexistente es un no-op, no un error).
--
-- ── UNA SOLA TRANSACCION ───────────────────────────────────────────────────
-- Todo 3.6C va entre un unico BEGIN y un unico COMMIT. En PostgreSQL
-- CREATE OR REPLACE FUNCTION, GRANT y REVOKE son transaccionales, asi que si
-- falla cualquier firma, md5, ancla, transformacion, ACL o postcondicion, se
-- revierte 3.6C COMPLETA y no queda estado parcial.
-- Nota operativa: por ser una sola transaccion, los cambios de ACL sobre ~127
-- objetos permanecen sin confirmar hasta el COMMIT y los locks de catalogo se
-- sostienen hasta el final. En esta base (17 grupos, 0 reservas, pre-
-- lanzamiento) el costo es irrelevante, y es el precio de la atomicidad.
--
-- ── PROTECCION CONTRA DRIFT ────────────────────────────────────────────────
-- Las 3 funciones cuyo CUERPO se transforma estan ancladas por md5 de
-- `prosrc` tomado de produccion DESPUES de 722/726/730. Si alguna cambio
-- desde la auditoria, el md5 no coincide y 728 aborta sin escribir nada.
-- Se fija md5(prosrc) y no md5(pg_get_functiondef) a proposito: prosrc es el
-- cuerpo auditado y no se mueve por un ALTER FUNCTION ... SET que no lo toque.
--
-- ── LO QUE ESTA MIGRACION NO TOCA (deuda separada, documentada) ────────────
-- De request_extra_hours_client se corrige SOLO la identidad. Quedan
-- INTACTOS y pendientes de decision aparte:
--   · que no valide `status` de la reserva (acepta completadas/canceladas)
--   · que no deduplique (N llamadas -> N filas)
--   · `client_confirmed_at = NOW()` puesto por la propia solicitud
--   · que confie en `p_total_cost` enviado por el cliente
--   · la comision del 3% (`ROUND(p_total_cost * 0.03, 2)`), frente al 20% de
--     admin_propose_extra_hours. El ancla va ANTES de ese calculo, asi que la
--     transformacion no lo altera.
-- Tampoco se toca: Express comercial (ranking, matching, limites, estados,
-- ventanas, categorias, seleccion de grupos), RLS, SELECT de anon sobre
-- reservations/manual_refunds, Stripe/Conekta, pagos/payouts/wallet,
-- SELECT/INSERT/UPDATE/DELETE de tablas, ni schema_migrations.
--
-- ROLLBACK: sql/728_lockdown_remaining_secdef_ROLLBACK.sql
-- PRUEBAS : sql/729_lockdown_remaining_tests.sql
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

-- ───────────────────────────────────────────────────────────────────────────
-- MANIFIESTO
-- ───────────────────────────────────────────────────────────────────────────
CREATE TEMP TABLE _m728 (
  n             INT  PRIMARY KEY,
  firma         TEXT NOT NULL,
  clasificacion TEXT NOT NULL,
  accion        TEXT NOT NULL CHECK (accion IN ('cuerpo+acl','acl')),
  mantiene_auth BOOLEAN NOT NULL,
  md5_orig      TEXT
) ON COMMIT DROP;

INSERT INTO _m728 (n, firma, clasificacion, accion, mantiene_auth, md5_orig) VALUES
 -- ── authenticated CON GUARD: la app las llama de verdad ──────────────────
 ( 1,'public.request_extra_hours_client(uuid,integer,numeric)',
      'authenticated con guard','cuerpo+acl', true,'b80e1836ebc4c62077724ad31e833c40'),
 ( 2,'public.dispatch_express_request(uuid)',
      'authenticated con guard','cuerpo+acl', true,'d52ef80b20f03cdf151aef974cbc8ca3'),
 ( 3,'public.complete_express_dispatch(uuid)',
      'authenticated con guard','cuerpo+acl', true,'497810e65c13ba032cc6ea14fdc79699'),
 -- ── backend / service_role: Edge Functions con SUPABASE_SERVICE_ROLE_KEY ─
 ( 4,'public.create_manual_refund(uuid,numeric,text,text,text,text,text)',
      'backend/internal (service_role)','acl', false, NULL),
 ( 5,'public.log_payment_event(text,text,uuid,text,numeric,numeric,text,integer,text,text,text,jsonb)',
      'backend/internal (service_role)','acl', false, NULL),
 ( 6,'public.run_daily_notification_engine()',
      'backend/internal (service_role)','acl', false, NULL),
 -- ── backend / internal: llamadas por cron, trigger u otra SECDEF ─────────
 ( 7,'public._send_wave(record,integer,integer,boolean)',
      'backend/internal (cron process-express-waves)','acl', false, NULL),
 ( 8,'public._notify_matching_wave(uuid,integer)',
      'backend/internal (cron smart-matching-queue)','acl', false, NULL),
 ( 9,'public._check_event_compliance(uuid)',
      'cron/trigger (trg_reservation_compliance)','acl', false, NULL),
 (10,'public.start_smart_matching(uuid)',
      'cron/trigger (trg_start_smart_matching)','acl', false, NULL),
 (11,'public.resolve_shared_event_id(uuid,uuid,date,time without time zone,text)',
      'backend/internal (4 SECDEF que ya atan client_id)','acl', false, NULL),
 (12,'public.refresh_state_demand_cache()',
      'backend/internal (get_dynamic_state_multiplier)','acl', false, NULL),
 (13,'public.send_city_notifications(text,text,text,text,jsonb)',
      'backend/internal (run_daily_notification_engine)','acl', false, NULL),
 (14,'public.send_client_city_notifications()',
      'backend/internal (run_daily_notification_engine)','acl', false, NULL),
 (15,'public.notify_express_groups(uuid,double precision,double precision,double precision)',
      'backend/internal (notify_express_gdl_groups)','acl', false, NULL),
 (16,'public.notify_new_city_groups(uuid)',
      'backend/internal (activate_city)','acl', false, NULL),
 -- ── dead / legacy: sin app, sin cron, sin trigger, sin otra funcion ──────
 (17,'public.notify_high_demand_groups(text)',          'dead/legacy','acl', false, NULL),
 (18,'public.notify_seeding_followup()',                'dead/legacy','acl', false, NULL),
 (19,'public.purge_group_location_history()',           'dead/legacy','acl', false, NULL),
 (20,'public.transition_city_statuses()',               'dead/legacy','acl', false, NULL);

CREATE TEMP TABLE _b728 (k TEXT PRIMARY KEY, v TEXT) ON COMMIT DROP;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 0 — PREFLIGHT: el manifiesto coincide con produccion, o no se escribe
-- ═══════════════════════════════════════════════════════════════════════════
DO $p0$
DECLARE
  r     RECORD;
  v_n   INT;
  v_md5 TEXT;
BEGIN
  -- 0.a conteos EXACTOS, nunca umbrales del tipo >= N
  SELECT count(*) INTO v_n FROM _m728;
  IF v_n <> 20 THEN
    RAISE EXCEPTION 'El manifiesto tiene % filas, esperaba exactamente 20. Abortando.', v_n;
  END IF;

  SELECT count(*) INTO v_n FROM _m728 WHERE accion = 'cuerpo+acl';
  IF v_n <> 3 THEN
    RAISE EXCEPTION 'Hay % marcadas cuerpo+acl, esperaba exactamente 3. Abortando.', v_n;
  END IF;

  SELECT count(*) INTO v_n FROM _m728 WHERE mantiene_auth;
  IF v_n <> 3 THEN
    RAISE EXCEPTION 'Hay % que conservan authenticated, esperaba exactamente 3. Abortando.', v_n;
  END IF;

  -- 0.b las 20 firmas resuelven y siguen siendo SECDEF.
  --     to_regprocedure exige SOLO TIPOS, nunca nombres de parametro: eso fue
  --     lo que abortó sql/730 v2 en su momento.
  FOR r IN SELECT * FROM _m728 ORDER BY n LOOP
    IF to_regprocedure(r.firma) IS NULL THEN
      RAISE EXCEPTION 'La firma % no existe en produccion. Abortando sin tocar nada.', r.firma;
    END IF;
    IF NOT (SELECT prosecdef FROM pg_proc WHERE oid = to_regprocedure(r.firma)) THEN
      RAISE EXCEPTION '% no es SECURITY DEFINER: el manifiesto no corresponde a esta base. Abortando.', r.firma;
    END IF;
  END LOOP;

  -- 0.c ANTI-DRIFT: las 3 que se transforman siguen siendo las auditadas
  FOR r IN SELECT * FROM _m728 WHERE accion = 'cuerpo+acl' ORDER BY n LOOP
    SELECT md5(prosrc) INTO v_md5 FROM pg_proc WHERE oid = to_regprocedure(r.firma);
    IF v_md5 IS DISTINCT FROM r.md5_orig THEN
      RAISE EXCEPTION 'DRIFT en %: md5 actual % != auditado %. El cuerpo cambio despues del analisis; 728 NO lo reescribe a ciegas. Abortando.',
        r.firma, v_md5, r.md5_orig;
    END IF;
  END LOOP;

  -- 0.d las 20 son hoy alcanzables por anon: es la premisa del manifiesto
  SELECT count(*) INTO v_n FROM _m728 m
   WHERE has_function_privilege('anon', m.firma, 'EXECUTE');
  IF v_n <> 20 THEN
    RAISE EXCEPTION 'Solo % de 20 son alcanzables por anon hoy. Produccion no coincide con el manifiesto. Abortando.', v_n;
  END IF;

  -- 0.e linea base, para medir el efecto exacto y detectar daño colateral
  INSERT INTO _b728(k,v) VALUES
   ('secdef_anon', (SELECT count(*)::text FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
                     WHERE ns.nspname='public' AND p.prosecdef
                       AND has_function_privilege('anon', p.oid, 'EXECUTE'))),
   ('truncate',    (SELECT count(*)::text FROM information_schema.role_table_grants
                     WHERE table_schema='public' AND privilege_type='TRUNCATE'
                       AND grantee IN ('anon','authenticated'))),
   ('guards_730',  (SELECT count(*)::text FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
                     WHERE ns.nspname='public' AND p.prosecdef
                       AND p.prosrc ~* 'AND role IN \([[:space:]]*''admin'
                       AND p.prosrc ~* 'IF[[:space:]]+v_[a-z_]+[[:space:]]+IS NULL[[:space:]]+THEN')),
   ('cols_groups', (SELECT count(*)::text FROM information_schema.column_privileges
                     WHERE table_schema='public' AND table_name='groups'
                       AND privilege_type='UPDATE' AND grantee='authenticated')),
   ('grupos',      (SELECT count(*)::text FROM public.groups)),
   ('wallet_n',    (SELECT count(*)::text FROM public.wallet_transactions)),
   ('wallet_sum',  (SELECT COALESCE(sum(amount),0)::text FROM public.wallet_transactions));

  IF (SELECT v FROM _b728 WHERE k='truncate') <> '252' THEN
    RAISE EXCEPTION 'TRUNCATE para anon/authenticated es %, esperaba la linea base 252. Abortando.',
      (SELECT v FROM _b728 WHERE k='truncate');
  END IF;
  IF (SELECT v FROM _b728 WHERE k='guards_730') <> '54' THEN
    RAISE EXCEPTION 'Los guards fail-closed de 730 son %, esperaba 54. Abortando.',
      (SELECT v FROM _b728 WHERE k='guards_730');
  END IF;

  RAISE NOTICE 'PASO 0 OK — 20/20 firmas, 3/3 md5 anclados, anon alcanza 20/20, TRUNCATE=252, guards 730=54';
END
$p0$;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 1 — GUARDS DE IDENTIDAD en las 3 RPC que la app si llama
-- ═══════════════════════════════════════════════════════════════════════════
-- Tecnica a prueba de transcripcion, la misma que funciono en sql/730: se lee
-- el cuerpo real con pg_get_functiondef, se sustituye UN fragmento de UNA
-- sola linea (asi el CRLF del cuerpo frente al LF del encabezado no puede
-- romper el ancla — 2 de estas 3 tienen CRLF), se exige que el fragmento
-- aparezca EXACTAMENTE 1 vez, y despues se vuelve a leer prosrc.
--
-- Las 3 devuelven jsonb y ya rechazan con {ok:false, error:'...'}. El guard
-- usa ESE contrato y no RAISE, por dos razones: 1) tienen un
-- `EXCEPTION WHEN OTHERS` que convertiria un RAISE en {ok:false} igual;
-- 2) el llamador legitimo nunca llega al guard, asi que ningun flujo real
-- de la app cambia de comportamiento.
DO $p1$
DECLARE
  v_def TEXT;
  v_anc TEXT;
  v_n   INT;
  v_src TEXT;
BEGIN
  -- ════ 1.a request_extra_hours_client — solo el cliente de ESA reserva ════
  -- En este punto v_res ya esta cargado (SELECT r.*, g.owner_id ... JOIN) y el
  -- NOT FOUND ya se manejo, asi que el guard puede leer v_res.client_id.
  SELECT pg_get_functiondef(oid) INTO v_def FROM pg_proc
   WHERE oid = to_regprocedure('public.request_extra_hours_client(uuid,integer,numeric)');

  v_anc := '  IF p_hours <= 0 OR p_total_cost <= 0 THEN';
  v_n := (length(v_def) - length(replace(v_def, v_anc, ''))) / length(v_anc);
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'request_extra_hours_client: el ancla aparece % veces, esperaba 1. Abortando 3.6C completa.', v_n;
  END IF;

  v_def := replace(v_def, v_anc,
      '  -- sql/728 (ETAPA 3.6C): autorizacion de identidad.'                     || chr(10)
   || '  -- Antes, cualquier usuario autenticado y tambien anon podian inyectar'   || chr(10)
   || '  -- una solicitud de horas extra sobre la reserva de OTRO cliente, con'    || chr(10)
   || '  -- client_confirmed_at = NOW() (consentimiento falso del cliente).'       || chr(10)
   || '  -- IS DISTINCT FROM es NULL-safe: si client_id o auth.uid() son NULL la'  || chr(10)
   || '  -- condicion es TRUE y se rechaza. Fail-closed.'                          || chr(10)
   || '  IF auth.uid() IS NULL'                                                    || chr(10)
   || '     OR v_res.client_id IS DISTINCT FROM auth.uid() THEN'                   || chr(10)
   || '    RETURN jsonb_build_object(''ok'', false, ''error'', ''unauthorized'');' || chr(10)
   || '  END IF;'                                                                  || chr(10)
   || chr(10)
   || v_anc);

  EXECUTE v_def;

  SELECT prosrc INTO v_src FROM pg_proc
   WHERE oid = to_regprocedure('public.request_extra_hours_client(uuid,integer,numeric)');
  IF COALESCE(v_src NOT LIKE '%v_res.client_id IS DISTINCT FROM auth.uid()%', true) THEN
    RAISE EXCEPTION 'request_extra_hours_client: el guard no quedo en el cuerpo. Abortando.';
  END IF;
  -- la comision del 3% NO se toca: es deuda separada, no seguridad
  IF COALESCE(v_src NOT LIKE '%ROUND(p_total_cost * 0.03, 2)%', true) THEN
    RAISE EXCEPTION 'request_extra_hours_client: se altero el calculo de comision. Abortando.';
  END IF;

  -- ════ 1.b dispatch_express_request — solo el cliente dueño del request ════
  -- El guard va DESPUES del SELECT ... FOR UPDATE y del NOT FOUND, y ANTES de
  -- la puerta de status, o sea completamente fuera del FOR ... LOOP que elige
  -- grupos. Ranking, matching, limites, ventanas y categorias quedan intactos.
  SELECT pg_get_functiondef(oid) INTO v_def FROM pg_proc
   WHERE oid = to_regprocedure('public.dispatch_express_request(uuid)');

  v_anc := '  IF v_request.status <> ''open'' THEN';
  v_n := (length(v_def) - length(replace(v_def, v_anc, ''))) / length(v_anc);
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'dispatch_express_request: el ancla aparece % veces, esperaba 1. Abortando 3.6C completa.', v_n;
  END IF;

  v_def := replace(v_def, v_anc,
      '  -- sql/728 (ETAPA 3.6C): solo el cliente dueño del request puede'         || chr(10)
   || '  -- despacharlo. Antes anon podia disparar hasta 10 INSERT en'             || chr(10)
   || '  -- express_dispatches por request, y cada INSERT dispara'                 || chr(10)
   || '  -- notify_group_on_express_dispatch -> net.http_post (push real).'        || chr(10)
   || '  IF auth.uid() IS NULL'                                                    || chr(10)
   || '     OR v_request.client_id IS DISTINCT FROM auth.uid() THEN'               || chr(10)
   || '    RETURN jsonb_build_object(''ok'', false, ''error'', ''unauthorized'');' || chr(10)
   || '  END IF;'                                                                  || chr(10)
   || chr(10)
   || v_anc);

  EXECUTE v_def;

  SELECT prosrc INTO v_src FROM pg_proc
   WHERE oid = to_regprocedure('public.dispatch_express_request(uuid)');
  IF COALESCE(v_src NOT LIKE '%v_request.client_id IS DISTINCT FROM auth.uid()%', true) THEN
    RAISE EXCEPTION 'dispatch_express_request: el guard no quedo en el cuerpo. Abortando.';
  END IF;
  -- la logica comercial de Express sigue entera
  IF COALESCE(v_src NOT LIKE '%v_max_groups      int := 10;%', true)
     OR COALESCE(v_src NOT LIKE '%v_window_minutes  int := 180;%', true)
     OR COALESCE(v_src NOT LIKE '%genre_matches%', true)
     OR COALESCE(v_src NOT LIKE '%IS DISTINCT FROM ''terraza''%', true) THEN
    RAISE EXCEPTION 'dispatch_express_request: se altero la logica comercial de Express. Abortando.';
  END IF;

  -- ════ 1.c complete_express_dispatch — solo el proveedor dueño del grupo ════
  -- EXISTS nunca devuelve NULL, asi que el rechazo es fail-closed por
  -- construccion, sin depender de ninguna variable nullable.
  SELECT pg_get_functiondef(oid) INTO v_def FROM pg_proc
   WHERE oid = to_regprocedure('public.complete_express_dispatch(uuid)');

  v_anc := '  IF v_dispatch.status NOT IN (''pending_broadcast'', ''quoting'') THEN';
  v_n := (length(v_def) - length(replace(v_def, v_anc, ''))) / length(v_anc);
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'complete_express_dispatch: el ancla aparece % veces, esperaba 1. Abortando 3.6C completa.', v_n;
  END IF;

  v_def := replace(v_def, v_anc,
      '  -- sql/728 (ETAPA 3.6C): solo el proveedor dueño del grupo de ESE'        || chr(10)
   || '  -- dispatch puede marcarlo como cotizado. Antes cualquiera con el UUID'   || chr(10)
   || '  -- podia sacar del carousel el dispatch de otro proveedor.'               || chr(10)
   || '  IF auth.uid() IS NULL'                                                    || chr(10)
   || '     OR NOT EXISTS ('                                                       || chr(10)
   || '       SELECT 1 FROM public.groups g'                                        || chr(10)
   || '        WHERE g.id = v_dispatch.group_id'                                    || chr(10)
   || '          AND g.owner_id = auth.uid()'                                       || chr(10)
   || '     ) THEN'                                                                 || chr(10)
   || '    RETURN jsonb_build_object(''ok'', false, ''error'', ''unauthorized'');'  || chr(10)
   || '  END IF;'                                                                   || chr(10)
   || chr(10)
   || v_anc);

  EXECUTE v_def;

  SELECT prosrc INTO v_src FROM pg_proc
   WHERE oid = to_regprocedure('public.complete_express_dispatch(uuid)');
  IF COALESCE(v_src NOT LIKE '%AND g.owner_id = auth.uid()%', true) THEN
    RAISE EXCEPTION 'complete_express_dispatch: el guard no quedo en el cuerpo. Abortando.';
  END IF;
  -- la puerta de status y el skipped idempotente siguen intactos
  IF COALESCE(v_src NOT LIKE '%''skipped'', true%', true) THEN
    RAISE EXCEPTION 'complete_express_dispatch: se altero la puerta de status. Abortando.';
  END IF;

  RAISE NOTICE 'PASO 1 OK — 3/3 guards de identidad insertados y verificados en el cuerpo';
END
$p1$;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 2 — ACL de las 20, firma por firma
-- ═══════════════════════════════════════════════════════════════════════════
-- Lista EXPLICITA desde el manifiesto. Ninguna regla masiva, ningun
-- `REVOKE ... ON ALL FUNCTIONS IN SCHEMA` a ciegas.
--
-- El REVOKE nombra PUBLIC, anon Y authenticated para cubrir las tres formas
-- de ACL medidas en produccion. En particular create_manual_refund tiene un
-- GRANT DIRECTO a anon y NO tiene PUBLIC: revocar solo PUBLIC no la cerraria.
--
-- postgres conserva EXECUTE siempre (es el dueño), que es justamente lo que
-- mantiene vivos a los llamadores SECDEF, los triggers y los crons: al entrar
-- en una SECURITY DEFINER de postgres, `current_user` pasa a ser postgres, y
-- disparar un trigger no verifica EXECUTE.
DO $p2$
DECLARE
  r RECORD;
BEGIN
  FOR r IN SELECT * FROM _m728 ORDER BY n LOOP
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon, authenticated', r.firma);
    -- service_role explicito: es el rol de las Edge Functions y del backend
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', r.firma);
    -- las 3 RPC de la app conservan authenticated: la app las llama de verdad
    IF r.mantiene_auth THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', r.firma);
    END IF;
  END LOOP;

  RAISE NOTICE 'PASO 2 OK — ACL aplicada a las 20 (3 conservan authenticated)';
END
$p2$;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 3 — retirar TRUNCATE de anon y authenticated en todo `public`
-- ═══════════════════════════════════════════════════════════════════════════
-- TRUNCATE ignora RLS por completo y ningun llamador real lo necesita.
-- Hoy son 252 concesiones: 125 para anon y 127 para authenticated (los 2
-- extra son `event_requests` y `pricing_config`; el conjunto de anon es
-- subconjunto estricto del de authenticated). Vienen del default del
-- esquema (`arwdDxtm`), no de una migracion descuidada.
--
-- Solo se toca TRUNCATE. SELECT / INSERT / UPDATE / DELETE y RLS quedan
-- exactamente como estan. postgres y service_role conservan el privilegio.
DO $p3$
DECLARE
  v_obj TEXT;
  v_n   INT := 0;
BEGIN
  FOR v_obj IN
    SELECT DISTINCT quote_ident(table_schema) || '.' || quote_ident(table_name)
      FROM information_schema.role_table_grants
     WHERE table_schema = 'public' AND privilege_type = 'TRUNCATE'
       AND grantee IN ('anon','authenticated')
  LOOP
    EXECUTE format('REVOKE TRUNCATE ON TABLE %s FROM anon, authenticated', v_obj);
    v_n := v_n + 1;
  END LOOP;

  RAISE NOTICE 'PASO 3 OK — TRUNCATE retirado de anon/authenticated en % objetos', v_n;
END
$p3$;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 4 — POSTCONDICIONES: si algo no cuadra, se revierte 3.6C COMPLETA
-- ═══════════════════════════════════════════════════════════════════════════
DO $p4$
DECLARE
  r       RECORD;
  v_n     INT;
  v_md5   TEXT;
  v_src   TEXT;
  v_antes INT;
BEGIN
  -- ── 4.a ninguna de las 20 es alcanzable por anon; service_role y postgres si
  FOR r IN SELECT * FROM _m728 ORDER BY n LOOP
    IF has_function_privilege('anon', r.firma, 'EXECUTE') THEN
      RAISE EXCEPTION '% sigue siendo ejecutable por anon. Abortando.', r.firma;
    END IF;
    IF NOT has_function_privilege('service_role', r.firma, 'EXECUTE') THEN
      RAISE EXCEPTION '% quedo inaccesible para service_role: romperia el backend. Abortando.', r.firma;
    END IF;
    IF NOT has_function_privilege('postgres', r.firma, 'EXECUTE') THEN
      RAISE EXCEPTION '% quedo inaccesible para postgres: romperia sus llamadores SECDEF, triggers y crons. Abortando.', r.firma;
    END IF;
    -- authenticated solo donde el manifiesto lo exige
    IF has_function_privilege('authenticated', r.firma, 'EXECUTE') <> r.mantiene_auth THEN
      RAISE EXCEPTION '% tiene authenticated=% y el manifiesto dice %. Abortando.',
        r.firma, has_function_privilege('authenticated', r.firma, 'EXECUTE'), r.mantiene_auth;
    END IF;
  END LOOP;

  -- ── 4.b conteos exactos de la ACL
  SELECT count(*) INTO v_n FROM _m728 m
   WHERE has_function_privilege('authenticated', m.firma, 'EXECUTE');
  IF v_n <> 3 THEN
    RAISE EXCEPTION 'Quedaron % con authenticated, esperaba exactamente 3. Abortando.', v_n;
  END IF;

  -- ── 4.c el efecto es EXACTAMENTE de 20 funciones, ni una de mas
  v_antes := (SELECT v::int FROM _b728 WHERE k='secdef_anon');
  SELECT count(*) INTO v_n FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
   WHERE ns.nspname='public' AND p.prosecdef
     AND has_function_privilege('anon', p.oid, 'EXECUTE');
  IF v_antes - v_n <> 20 THEN
    RAISE EXCEPTION 'Las SECDEF alcanzables por anon bajaron de % a % (delta %), esperaba exactamente 20. Hubo daño colateral. Abortando.',
      v_antes, v_n, v_antes - v_n;
  END IF;

  -- ── 4.d los guards nuevos existen y el cuerpo ya no es el auditado
  FOR r IN SELECT * FROM _m728 WHERE accion='cuerpo+acl' ORDER BY n LOOP
    SELECT md5(prosrc), prosrc INTO v_md5, v_src
      FROM pg_proc WHERE oid = to_regprocedure(r.firma);
    IF v_md5 = r.md5_orig THEN
      RAISE EXCEPTION '% conserva el md5 original %: la transformacion no se aplico. Abortando.', r.firma, r.md5_orig;
    END IF;
    IF COALESCE(v_src NOT LIKE '%sql/728 (ETAPA 3.6C)%', true) THEN
      RAISE EXCEPTION '% no lleva la marca de sql/728. Abortando.', r.firma;
    END IF;
    IF COALESCE(v_src NOT LIKE '%auth.uid() IS NULL%', true) THEN
      RAISE EXCEPTION '% no exige auth.uid(). Abortando.', r.firma;
    END IF;
    IF COALESCE(v_src NOT LIKE '%''unauthorized''%', true) THEN
      RAISE EXCEPTION '% no devuelve unauthorized. Abortando.', r.firma;
    END IF;
    -- sigue siendo SECDEF, sigue devolviendo jsonb y sigue siendo de postgres
    IF NOT (SELECT prosecdef FROM pg_proc WHERE oid = to_regprocedure(r.firma)) THEN
      RAISE EXCEPTION '% dejo de ser SECURITY DEFINER. Abortando.', r.firma;
    END IF;
    IF (SELECT prorettype FROM pg_proc WHERE oid = to_regprocedure(r.firma)) <> 'jsonb'::regtype THEN
      RAISE EXCEPTION '% dejo de devolver jsonb: cambiaria el contrato con la app. Abortando.', r.firma;
    END IF;
    IF (SELECT proowner FROM pg_proc WHERE oid = to_regprocedure(r.firma)) <> 'postgres'::regrole THEN
      RAISE EXCEPTION '% cambio de dueño. Abortando.', r.firma;
    END IF;
  END LOOP;

  -- ── 4.e el fragmento inseguro esperado ya no permanece: ninguna de las 3
  --        llega a su puerta de status sin haber pasado por el guard. Se
  --        comprueba por POSICION, que es lo que de verdad importa.
  SELECT prosrc INTO v_src FROM pg_proc
   WHERE oid = to_regprocedure('public.request_extra_hours_client(uuid,integer,numeric)');
  IF position('auth.uid() IS NULL' in v_src) = 0
     OR position('auth.uid() IS NULL' in v_src) > position('INSERT INTO public.extra_hours' in v_src) THEN
    RAISE EXCEPTION 'request_extra_hours_client: el guard no precede al INSERT en extra_hours. Abortando.';
  END IF;

  SELECT prosrc INTO v_src FROM pg_proc
   WHERE oid = to_regprocedure('public.dispatch_express_request(uuid)');
  IF position('auth.uid() IS NULL' in v_src) = 0
     OR position('auth.uid() IS NULL' in v_src) > position('INSERT INTO public.express_dispatches' in v_src) THEN
    RAISE EXCEPTION 'dispatch_express_request: el guard no precede al INSERT en express_dispatches. Abortando.';
  END IF;

  SELECT prosrc INTO v_src FROM pg_proc
   WHERE oid = to_regprocedure('public.complete_express_dispatch(uuid)');
  IF position('auth.uid() IS NULL' in v_src) = 0
     OR position('auth.uid() IS NULL' in v_src) > position('UPDATE public.express_dispatches' in v_src) THEN
    RAISE EXCEPTION 'complete_express_dispatch: el guard no precede al UPDATE de express_dispatches. Abortando.';
  END IF;

  -- ── 4.f TRUNCATE en 0 para anon/authenticated, conservado para el backend
  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
   WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Quedan % concesiones de TRUNCATE para anon/authenticated, esperaba 0. Abortando.', v_n;
  END IF;
  IF NOT has_table_privilege('service_role','public.groups','TRUNCATE')
     OR NOT has_table_privilege('postgres','public.groups','TRUNCATE') THEN
    RAISE EXCEPTION 'postgres o service_role perdieron TRUNCATE. Abortando.';
  END IF;

  -- ── 4.g nada mas se movio: 730, 3.6B, las excepciones y el dinero
  SELECT count(*) INTO v_n FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
   WHERE ns.nspname='public' AND p.prosecdef
     AND p.prosrc ~* 'AND role IN \([[:space:]]*''admin'
     AND p.prosrc ~* 'IF[[:space:]]+v_[a-z_]+[[:space:]]+IS NULL[[:space:]]+THEN';
  IF v_n <> 54 THEN
    RAISE EXCEPTION 'Los guards fail-closed de 730 son % y no 54. Abortando.', v_n;
  END IF;

  IF NOT has_function_privilege('anon',
       'public.submit_provider_application(text,text,text,integer,numeric,text,text,text,text,numeric,numeric,integer,numeric)',
       'EXECUTE') THEN
    RAISE EXCEPTION 'submit_provider_application perdio el acceso anon deliberado (registro publico). Abortando.';
  END IF;
  FOR r IN SELECT unnest(ARRAY['public.track_ad_click(uuid)',
                               'public.track_ad_impression(uuid)',
                               'public.track_group_view(uuid)']) AS f LOOP
    IF NOT has_function_privilege('anon', r.f, 'EXECUTE') THEN
      RAISE EXCEPTION '% perdio el acceso anon deliberado (metrica publica). Abortando.', r.f;
    END IF;
  END LOOP;

  IF COALESCE((SELECT tgenabled::text FROM pg_trigger
                WHERE tgrelid='public.groups'::regclass
                  AND tgname='trg_00_guard_platform_columns'), 'AUSENTE') <> 'O' THEN
    RAISE EXCEPTION 'El trigger de 3.6B no esta habilitado. Abortando.';
  END IF;
  SELECT count(*) INTO v_n FROM information_schema.column_privileges
   WHERE table_schema='public' AND table_name='groups'
     AND privilege_type='UPDATE' AND grantee='authenticated';
  IF v_n::text <> (SELECT v FROM _b728 WHERE k='cols_groups') OR v_n <> 40 THEN
    RAISE EXCEPTION 'Las columnas UPDATE de groups para authenticated son % y no 40. Abortando.', v_n;
  END IF;

  -- canarios financieros: md5 original, byte a byte
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.calculate_final_price(numeric,boolean,text,text,numeric,text)'))
       <> '37e3c7bfc9844cc533f6340fed38e206'
     OR (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.calculate_commission()'))
       <> 'aae27e71c8d0cb5489bb83bbac9ea703'
     OR (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.confirm_reservation_payment_v2(text,text,text,uuid,bigint,text,text,bigint,text,jsonb)'))
       <> 'c32015cff0ec4d87db6326eed906f74b'
     OR (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.cancel_reservation(uuid,text,uuid)'))
       <> '2cf5f464de0d68628260abc24c7ba646' THEN
    RAISE EXCEPTION 'Un canario financiero cambio de md5. Abortando.';
  END IF;

  -- ── 4.h los datos reales no se movieron
  IF (SELECT count(*)::text FROM public.groups) <> (SELECT v FROM _b728 WHERE k='grupos')
     OR (SELECT count(*)::text FROM public.wallet_transactions) <> (SELECT v FROM _b728 WHERE k='wallet_n')
     OR (SELECT COALESCE(sum(amount),0)::text FROM public.wallet_transactions) <> (SELECT v FROM _b728 WHERE k='wallet_sum') THEN
    RAISE EXCEPTION 'Los datos reales cambiaron durante la migracion. Abortando.';
  END IF;

  RAISE NOTICE 'PASO 4 OK — 20/20 sin anon, 3/3 con authenticated y guard, TRUNCATE=0, delta anon=20, 730/3.6B/finanzas/datos intactos';
END
$p4$;

COMMIT;


-- ═══════════════════════════════════════════════════════════════════════════
-- DEUDA ABIERTA DESPUES DE 3.6C (no es seguridad; requiere decision aparte)
-- ═══════════════════════════════════════════════════════════════════════════
-- 1. request_extra_hours_client: sin validacion de `status` de la reserva
--    (acepta completadas y canceladas), sin deduplicacion (N llamadas -> N
--    filas), `client_confirmed_at = NOW()` puesto por la propia solicitud, y
--    `p_total_cost` recibido del cliente sin verificar contra la reserva.
-- 2. extra_hours tiene DOS regimenes de comision: request_extra_hours_client y
--    confirm_extra_hour_stripe_payment usan 3%; admin_propose_extra_hours usa
--    20%. Puede ser deliberado o una fuga: es decision de producto/finanzas.
-- 3. anon conserva SELECT sobre `reservations` y `manual_refunds` (filtrado por
--    RLS). Fuera del alcance de 3.6C, que es solo EXECUTE y TRUNCATE.
-- 4. Los defaults de `supabase_admin` siguen sin poder cerrarse (42501). El
--    canario sql/732 es la unica defensa contra objetos nuevos que nazcan
--    abiertos: correrlo despues de CADA migracion.
-- ═══════════════════════════════════════════════════════════════════════════
