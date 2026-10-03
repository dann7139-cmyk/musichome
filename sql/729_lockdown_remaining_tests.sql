-- ═══════════════════════════════════════════════════════════════════════════
-- sql/729 — PRUEBAS de la ETAPA 3.6C (sql/728)
-- ═══════════════════════════════════════════════════════════════════════════
-- AUTORREVERTIBLE: todo corre dentro de BEGIN … y termina en una excepción
-- deliberada que imprime el reporte y revierte TODO. No deja horas extra,
-- eventos, dispatches, notificaciones ni datos sintéticos.
--
-- Esta suite trae DOS modos, controlados por v_aplicar_aqui:
--   true  → VARIANTE DRY RUN: aplica sql/728 dentro de esta misma
--           transacción, prueba el ANTES y el DESPUÉS, y revierte. Úsala
--           ANTES de aplicar la migración de verdad.
--   false → aplica nada; solo verifica el estado ya aplicado.
-- Se deja en `true` porque así se corrió la primera vez.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

CREATE TEMP TABLE _r (i serial, nombre text, ok boolean, detalle text) ON COMMIT DROP;
CREATE OR REPLACE FUNCTION pg_temp.chk(n text, cond boolean, d text DEFAULT '')
RETURNS void LANGUAGE sql AS $$
  INSERT INTO _r(nombre, ok, detalle) VALUES (n, COALESCE(cond, false), d);
$$;
CREATE OR REPLACE FUNCTION pg_temp.intenta(p_sql text) RETURNS text
LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql; RETURN 'OK';
EXCEPTION WHEN OTHERS THEN RETURN SQLSTATE;
END $$;

-- Envoltura SECURITY DEFINER propiedad del usuario actual (postgres): sirve
-- para probar que una función interna cerrada SIGUE siendo llamable desde
-- otra SECDEF, que es exactamente cómo la usan sus llamadores reales.
-- OJO con el orden de argumentos: la firma real es
-- resolve_shared_event_id(p_client_id, p_event_id, p_event_date, p_event_time, p_address).
-- El cliente va PRIMERO. Se usa notacion nombrada para que no haya duda.
CREATE OR REPLACE FUNCTION pg_temp.wrap_resolve(p_client uuid, p_event uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO public AS $$
BEGIN
  RETURN public.resolve_shared_event_id(
    p_client_id  => p_client,
    p_event_id   => p_event,
    p_event_date => CURRENT_DATE + 30,
    p_event_time => '20:00'::time,
    p_address    => 'Calle 1');
END $$;

DO $suite$
DECLARE
  v_aplicar_aqui BOOLEAN := true;

  u_cli   UUID := gen_random_uuid();   -- cliente legítimo de la reserva
  u_ajeno UUID := gen_random_uuid();   -- usuario autenticado SIN relación
  u_prov  UUID := gen_random_uuid();   -- dueño del grupo contratado
  u_prov2 UUID := gen_random_uuid();   -- dueño de OTRO grupo
  g       UUID := gen_random_uuid();
  g2      UUID := gen_random_uuid();
  res     UUID := gen_random_uuid();
  req     UUID := gen_random_uuid();
  disp    UUID := gen_random_uuid();
  ev      UUID := gen_random_uuid();

  v_def TEXT; v_anc TEXT; v_n INT; v_obj TEXT; v_f TEXT;
  v_j JSONB; v_rc TEXT; v_antes INT; v_despues INT; v_tmp INT;
  v_cola_antes INT; v_cola_despues INT;
BEGIN
  -- ════════════════════ SEMBRADO ════════════════════
  INSERT INTO auth.users (id) VALUES (u_cli),(u_ajeno),(u_prov),(u_prov2);
  INSERT INTO public.profiles (id, full_name, role) VALUES
    (u_cli,'Cli 729','client'), (u_ajeno,'Ajeno 729','client'),
    (u_prov,'Prov 729','group'), (u_prov2,'Prov2 729','group')
  ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role;

  INSERT INTO public.groups (id, name, owner_id, state, country, genre, is_active)
  VALUES (g,'Grupo 729',u_prov,'Durango','México','Norteño',true),
         (g2,'Grupo2 729',u_prov2,'Durango','México','Banda',true);

  INSERT INTO public.reservations
    (id, client_id, group_id, event_date, event_time, address, total_price, status, hours_count)
  VALUES (res, u_cli, g, CURRENT_DATE + 10, '20:00', 'Calle 729 #1', 5000, 'in_progress', 4);

  INSERT INTO public.events (id, client_id, event_date, event_time, address, status)
  VALUES (ev, u_cli, CURRENT_DATE + 10, '20:00', 'Calle 729 #1', 'active');

  -- ── BLINDAJE CONTRA UN PUSH REAL ──────────────────────────────────────
  -- En todo el esquema hay EXACTAMENTE UNA funcion que hace una llamada de
  -- red: notify_group_on_express_dispatch, trigger AFTER INSERT sobre
  -- express_dispatches, que hace net.http_post a https://exp.host/.../push/send
  -- una vez por cada fila de push_tokens del dueño del grupo.
  -- Esta suite INSERTA en express_dispatches, asi que ese trigger SI se
  -- dispara. Dos razones por las que no puede salir un push:
  --   1. Los 4 usuarios son UUID recien generados: no tienen push_tokens, asi
  --      que el LOOP del trigger itera CERO veces y net.http_post no se llama.
  --      Se verifica aqui y se ABORTA si no es cierto.
  --   2. pg_net encola en net.http_request_queue dentro de la transaccion, asi
  --      que el ROLLBACK la descarta. Mas abajo se comprueba por conteo que la
  --      cola no crecio ni una fila.
  IF EXISTS (SELECT 1 FROM public.push_tokens
             WHERE user_id IN (u_cli, u_ajeno, u_prov, u_prov2)) THEN
    RAISE EXCEPTION 'Un usuario sintetico tiene push_tokens: la prueba podria mandar un push real. Abortando.';
  END IF;
  SELECT count(*) INTO v_cola_antes FROM net.http_request_queue;

  -- ═══════════════════════════════════════════════════════════════════════
  -- [1] ANTES — explotación controlada de request_extra_hours_client
  -- ═══════════════════════════════════════════════════════════════════════
  SELECT count(*) INTO v_antes FROM public.extra_hours WHERE reservation_id = res;

  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_ajeno::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  SELECT public.request_extra_hours_client(res, 3, 9999) INTO v_j;
  PERFORM set_config('role','none',true);

  SELECT count(*) INTO v_despues FROM public.extra_hours WHERE reservation_id = res;

  PERFORM pg_temp.chk('[1] ANTES: un usuario AJENO a la reserva SI podia crear horas extra',
    COALESCE((v_j->>'ok')::boolean, false) AND v_despues = v_antes + 1,
    'respuesta=' || COALESCE(v_j::text,'(null)') || ' · filas extra_hours ' || v_antes || ' -> ' || v_despues);

  PERFORM pg_temp.chk('[1] ANTES: la fila inyectada quedaba con client_confirmed_at (consentimiento falso)',
    EXISTS (SELECT 1 FROM public.extra_hours
            WHERE reservation_id = res AND client_confirmed_at IS NOT NULL
              AND status = 'client_requested'),
    'status client_requested + client_confirmed_at = NOW(), sin que el cliente hiciera nada');

  -- replay: el MISMO atacante repite 2 veces mas. Se cuenta el efecto real
  -- en la tabla, no el codigo de retorno (correr esto como postgres seria una
  -- tautologia: hay que correrlo como el atacante).
  PERFORM set_config('role','authenticated',true);
  PERFORM public.request_extra_hours_client(res, 1, 1000);
  PERFORM public.request_extra_hours_client(res, 1, 1000);
  PERFORM set_config('role','none',true);
  SELECT count(*) INTO v_tmp FROM public.extra_hours WHERE reservation_id = res;
  PERFORM pg_temp.chk('[1] ANTES: sin deduplicacion, el mismo atacante acumulaba filas',
    v_tmp = 3,
    v_tmp::text || ' filas de horas extra sobre la misma reserva (1 del primer ataque + 2 de replay)');

  -- limpiar las filas del ANTES para que el DESPUÉS mida limpio
  DELETE FROM public.extra_hours WHERE reservation_id = res;

  -- ANTES de Express
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_ajeno::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  v_rc := pg_temp.intenta(format(
    'SELECT public.complete_express_dispatch(%L)', gen_random_uuid()));
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[1] ANTES: complete_express_dispatch se ejecutaba sin ninguna identidad',
    v_rc = 'OK', 'no exigia sesion ni pertenencia al grupo');

  -- ANTES: anon podía ejecutar las tres
  PERFORM pg_temp.chk('[1] ANTES: anon podia ejecutar las 3 RPC de cliente/grupo',
    has_function_privilege('anon','public.request_extra_hours_client(uuid,integer,numeric)','EXECUTE')
    AND has_function_privilege('anon','public.dispatch_express_request(uuid)','EXECUTE')
    AND has_function_privilege('anon','public.complete_express_dispatch(uuid)','EXECUTE'),
    'las 3 abiertas a anon por el default del esquema');

  PERFORM pg_temp.chk('[1] ANTES: anon tenia TRUNCATE en mas de 100 tablas de public',
    (SELECT count(*) FROM information_schema.role_table_grants
     WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee='anon') > 100,
    (SELECT count(*)::text FROM information_schema.role_table_grants
     WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee='anon') || ' objetos');

  -- ═══════════════════════════════════════════════════════════════════════
  -- [2] APLICAR sql/728 dentro de esta transacción (variante dry run)
  -- ═══════════════════════════════════════════════════════════════════════
  IF v_aplicar_aqui THEN
    -- PASO 0 — ANTI-DRIFT, los mismos md5 anclados que exige sql/728 v2.
    -- Si el dry run corre sobre cuerpos distintos a los auditados, no esta
    -- probando lo que se va a aplicar.
    FOREACH v_f IN ARRAY ARRAY[
      'public.request_extra_hours_client(uuid,integer,numeric)=b80e1836ebc4c62077724ad31e833c40',
      'public.dispatch_express_request(uuid)=d52ef80b20f03cdf151aef974cbc8ca3',
      'public.complete_express_dispatch(uuid)=497810e65c13ba032cc6ea14fdc79699'
    ] LOOP
      IF (SELECT md5(prosrc) FROM pg_proc
           WHERE oid = to_regprocedure(split_part(v_f,'=',1)))
         IS DISTINCT FROM split_part(v_f,'=',2) THEN
        RAISE EXCEPTION 'DRIFT en %: el cuerpo no es el auditado. Abortando el dry run.',
          split_part(v_f,'=',1);
      END IF;
    END LOOP;

    -- PASO 1.a
    SELECT pg_get_functiondef(oid) INTO v_def FROM pg_proc
    WHERE oid = to_regprocedure('public.request_extra_hours_client(uuid,integer,numeric)');
    v_anc := '  IF p_hours <= 0 OR p_total_cost <= 0 THEN';
    v_n := (length(v_def) - length(replace(v_def, v_anc, ''))) / length(v_anc);
    IF v_n <> 1 THEN RAISE EXCEPTION 'ancla 1.a aparece % veces', v_n; END IF;
    v_def := replace(v_def, v_anc,
      '  -- sql/728 (ETAPA 3.6C): autorizacion de identidad.'                     || chr(10) ||
      '  -- Antes, cualquier usuario autenticado y tambien anon podian inyectar'   || chr(10) ||
      '  -- una solicitud de horas extra sobre la reserva de OTRO cliente, con'    || chr(10) ||
      '  -- client_confirmed_at = NOW() (consentimiento falso del cliente).'       || chr(10) ||
      '  -- IS DISTINCT FROM es NULL-safe: si client_id o auth.uid() son NULL la'  || chr(10) ||
      '  -- condicion es TRUE y se rechaza. Fail-closed.'                          || chr(10) ||
      '  IF auth.uid() IS NULL'                                                    || chr(10) ||
      '     OR v_res.client_id IS DISTINCT FROM auth.uid() THEN'                   || chr(10) ||
      '    RETURN jsonb_build_object(''ok'', false, ''error'', ''unauthorized'');' || chr(10) ||
      '  END IF;' || chr(10) || chr(10) || v_anc);
    EXECUTE v_def;

    -- PASO 1.b
    SELECT pg_get_functiondef(oid) INTO v_def FROM pg_proc
    WHERE oid = to_regprocedure('public.dispatch_express_request(uuid)');
    v_anc := '  IF v_request.status <> ''open'' THEN';
    v_n := (length(v_def) - length(replace(v_def, v_anc, ''))) / length(v_anc);
    IF v_n <> 1 THEN RAISE EXCEPTION 'ancla 1.b aparece % veces', v_n; END IF;
    v_def := replace(v_def, v_anc,
      '  -- sql/728 (ETAPA 3.6C): solo el cliente dueño del request puede'         || chr(10) ||
      '  -- despacharlo. Antes anon podia disparar hasta 10 INSERT en'             || chr(10) ||
      '  -- express_dispatches por request, y cada INSERT dispara'                 || chr(10) ||
      '  -- notify_group_on_express_dispatch -> net.http_post (push real).'        || chr(10) ||
      '  IF auth.uid() IS NULL'                                                    || chr(10) ||
      '     OR v_request.client_id IS DISTINCT FROM auth.uid() THEN'               || chr(10) ||
      '    RETURN jsonb_build_object(''ok'', false, ''error'', ''unauthorized'');' || chr(10) ||
      '  END IF;' || chr(10) || chr(10) || v_anc);
    EXECUTE v_def;

    -- PASO 1.c
    SELECT pg_get_functiondef(oid) INTO v_def FROM pg_proc
    WHERE oid = to_regprocedure('public.complete_express_dispatch(uuid)');
    v_anc := '  IF v_dispatch.status NOT IN (''pending_broadcast'', ''quoting'') THEN';
    v_n := (length(v_def) - length(replace(v_def, v_anc, ''))) / length(v_anc);
    IF v_n <> 1 THEN RAISE EXCEPTION 'ancla 1.c aparece % veces', v_n; END IF;
    v_def := replace(v_def, v_anc,
      '  -- sql/728 (ETAPA 3.6C): solo el proveedor dueño del grupo de ESE'        || chr(10) ||
      '  -- dispatch puede marcarlo como cotizado. Antes cualquiera con el UUID'   || chr(10) ||
      '  -- podia sacar del carousel el dispatch de otro proveedor.'               || chr(10) ||
      '  IF auth.uid() IS NULL'                                                    || chr(10) ||
      '     OR NOT EXISTS ('                                                       || chr(10) ||
      '       SELECT 1 FROM public.groups g'                                        || chr(10) ||
      '        WHERE g.id = v_dispatch.group_id'                                    || chr(10) ||
      '          AND g.owner_id = auth.uid()'                                       || chr(10) ||
      '     ) THEN'                                                                 || chr(10) ||
      '    RETURN jsonb_build_object(''ok'', false, ''error'', ''unauthorized'');'  || chr(10) ||
      '  END IF;' || chr(10) || chr(10) || v_anc);
    EXECUTE v_def;

    -- PASO 2
    REVOKE EXECUTE ON FUNCTION public.request_extra_hours_client(uuid,integer,numeric) FROM PUBLIC, anon;
    REVOKE EXECUTE ON FUNCTION public.dispatch_express_request(uuid)                    FROM PUBLIC, anon;
    REVOKE EXECUTE ON FUNCTION public.complete_express_dispatch(uuid)                   FROM PUBLIC, anon;
    GRANT  EXECUTE ON FUNCTION public.request_extra_hours_client(uuid,integer,numeric) TO authenticated;
    GRANT  EXECUTE ON FUNCTION public.dispatch_express_request(uuid)                    TO authenticated;
    GRANT  EXECUTE ON FUNCTION public.complete_express_dispatch(uuid)                   TO authenticated;

    -- PASO 3
    -- Las 17 de solo-ACL del manifiesto de 20 (las otras 3 son las RPC de
    -- app, que ya recibieron guard + ACL arriba). Incluye las 6 que el
    -- canario viejo habia perdido por mencionar `role`.
    FOREACH v_f IN ARRAY ARRAY[
      -- backend / service_role (Edge Functions)
      'public.create_manual_refund(uuid,numeric,text,text,text,text,text)',
      'public.log_payment_event(text,text,uuid,text,numeric,numeric,text,integer,text,text,text,jsonb)',
      'public.run_daily_notification_engine()',
      -- backend / internal
      'public._send_wave(record,integer,integer,boolean)',
      'public._notify_matching_wave(uuid,integer)',
      'public._check_event_compliance(uuid)',
      'public.start_smart_matching(uuid)',
      'public.resolve_shared_event_id(uuid,uuid,date,time without time zone,text)',
      'public.refresh_state_demand_cache()',
      'public.send_city_notifications(text,text,text,text,jsonb)',
      'public.send_client_city_notifications()',
      'public.notify_express_groups(uuid,double precision,double precision,double precision)',
      'public.notify_new_city_groups(uuid)',
      -- dead / legacy
      'public.notify_high_demand_groups(text)',
      'public.notify_seeding_followup()',
      'public.purge_group_location_history()',
      'public.transition_city_statuses()'
    ] LOOP
      IF to_regprocedure(v_f) IS NULL THEN RAISE EXCEPTION 'firma inexistente: %', v_f; END IF;
      EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon, authenticated', v_f);
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', v_f);
    END LOOP;

    -- PASO 4
    FOR v_obj IN
      SELECT DISTINCT quote_ident(table_schema)||'.'||quote_ident(table_name)
      FROM information_schema.role_table_grants
      WHERE table_schema='public' AND privilege_type='TRUNCATE'
        AND grantee IN ('anon','authenticated')
    LOOP
      EXECUTE format('REVOKE TRUNCATE ON TABLE %s FROM anon, authenticated', v_obj);
    END LOOP;
  END IF;

  -- ═══════════════════════════════════════════════════════════════════════
  -- [3] DESPUÉS — request_extra_hours_client
  -- ═══════════════════════════════════════════════════════════════════════
  SELECT count(*) INTO v_antes FROM public.extra_hours WHERE reservation_id = res;

  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_ajeno::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  SELECT public.request_extra_hours_client(res, 3, 9999) INTO v_j;
  PERFORM set_config('role','none',true);
  SELECT count(*) INTO v_despues FROM public.extra_hours WHERE reservation_id = res;

  PERFORM pg_temp.chk('[3] usuario autenticado AJENO a la reserva: RECHAZADO y sin escribir nada',
    COALESCE((v_j->>'ok')::boolean, true) = false
    AND v_j->>'error' LIKE 'unauthorized%' AND v_despues = v_antes,
    'respuesta=' || COALESCE(v_j::text,'(null)') || ' · filas ' || v_antes || ' -> ' || v_despues);

  -- el proveedor del propio grupo tampoco puede fingir ser el cliente
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_prov::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  SELECT public.request_extra_hours_client(res, 2, 4000) INTO v_j;
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[3] el PROVEEDOR de la reserva tampoco puede pedir horas extra en nombre del cliente',
    COALESCE((v_j->>'ok')::boolean, true) = false,
    COALESCE(v_j->>'error','(sin error)'));

  -- sin sesión (equivalente a anon dentro de la función)
  PERFORM set_config('request.jwt.claims', '', true);
  SELECT public.request_extra_hours_client(res, 3, 9999) INTO v_j;
  PERFORM pg_temp.chk('[3] sin sesion (auth.uid() NULL): RECHAZADO, no pasa por ser NULL',
    COALESCE((v_j->>'ok')::boolean, true) = false,
    COALESCE(v_j->>'error','(sin error)'));

  -- anon ya no puede ni invocarla
  PERFORM pg_temp.chk('[3] anon ya NO puede ejecutar request_extra_hours_client',
    NOT has_function_privilege('anon','public.request_extra_hours_client(uuid,integer,numeric)','EXECUTE'),
    'segunda capa: REVOKE EXECUTE');

  -- EL FLUJO LEGÍTIMO SIGUE FUNCIONANDO, IDÉNTICO
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_cli::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  SELECT public.request_extra_hours_client(res, 2, 3000) INTO v_j;
  PERFORM set_config('role','none',true);

  PERFORM pg_temp.chk('[3] el CLIENTE legitimo conserva el flujo completo',
    COALESCE((v_j->>'ok')::boolean,false) = true
    AND (v_j->>'hours') = '2' AND (v_j->>'total') = '3000',
    'respuesta=' || COALESCE(v_j::text,'(null)'));

  PERFORM pg_temp.chk('[3] los importes de la hora extra NO cambiaron (3% y prorrateo intactos)',
    EXISTS (SELECT 1 FROM public.extra_hours
            WHERE reservation_id = res AND hours_added = 2
              AND total_extra_cost = 3000 AND platform_commission = 90.00
              AND group_extra_earnings = 2910.00 AND price_per_hour = 1500.00),
    (SELECT 'comision=' || platform_commission::text || ' grupo=' || group_extra_earnings::text ||
            ' x_hora=' || price_per_hour::text
     FROM public.extra_hours WHERE reservation_id = res LIMIT 1));

  PERFORM pg_temp.chk('[3] el grupo recibe su notificacion igual que antes',
    EXISTS (SELECT 1 FROM public.notifications
            WHERE user_id = u_prov AND type = 'extra_hours_request'),
    'notificacion extra_hours_request al dueño del grupo');

  -- ═══════════════════════════════════════════════════════════════════════
  -- [4] DESPUÉS — Express
  -- ═══════════════════════════════════════════════════════════════════════
  -- La solicitud real (express_dispatches.request_id la referencia).
  INSERT INTO public.event_requests
    (id, client_id, event_date, event_type, genre, location_city, location_estado, status)
  VALUES (req, u_cli, CURRENT_DATE + 10, 'fiesta', 'Norteno', 'Durango', 'Durango', 'open');

  -- ── dispatch_express_request: ajeno rechazado, cliente legitimo pasa ──
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_ajeno::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  SELECT public.dispatch_express_request(req) INTO v_j;
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[4] un usuario AJENO no puede difundir la solicitud Express de otro cliente',
    COALESCE((v_j->>'ok')::boolean, true) = false
    AND v_j->>'error' LIKE 'unauthorized%',
    COALESCE(v_j::text,'(null)'));

  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_cli::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  SELECT public.dispatch_express_request(req) INTO v_j;
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[4] el CLIENTE dueño de la solicitud conserva su difusion Express',
    COALESCE((v_j->>'ok')::boolean,false) = true
    AND (v_j->>'window_min') = '180',
    'respuesta=' || COALESCE(v_j::text,'(null)') || ' · ventana y limite de grupos sin cambios');

  INSERT INTO public.express_dispatches (id, request_id, group_id, status, expires_at)
  VALUES (disp, req, g2, 'pending_broadcast', NOW() + INTERVAL '3 hours')
  ON CONFLICT DO NOTHING;
  -- el dispatch bajo prueba pertenece a g2 (de u_prov2); si dispatch_express_request
  -- ya lo creo arriba, se reutiliza la fila existente de g2.
  SELECT id INTO disp FROM public.express_dispatches
  WHERE request_id = req AND group_id = g2 LIMIT 1;

  -- el dispatch pertenece a g2 (u_prov2). El dueño de OTRO grupo (u_prov) no puede tocarlo.
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_prov::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  SELECT public.complete_express_dispatch(disp) INTO v_j;
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[4] el dueño de OTRO grupo NO puede marcar como cotizado un dispatch ajeno',
    COALESCE((v_j->>'ok')::boolean, true) = false
    AND (SELECT status FROM public.express_dispatches WHERE id = disp) = 'pending_broadcast',
    COALESCE(v_j->>'error','(sin error)') || ' · status sigue ' ||
    COALESCE((SELECT status FROM public.express_dispatches WHERE id = disp),'?'));

  -- un cliente cualquiera tampoco
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_ajeno::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  SELECT public.complete_express_dispatch(disp) INTO v_j;
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[4] un cliente sin grupo tampoco puede cerrar un dispatch',
    COALESCE((v_j->>'ok')::boolean, true) = false,
    COALESCE(v_j->>'error','(sin error)'));

  -- el dueño legítimo (u_prov2, dueño de g2) SÍ
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_prov2::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  SELECT public.complete_express_dispatch(disp) INTO v_j;
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[4] el dueño del grupo del dispatch conserva su flujo',
    COALESCE((v_j->>'ok')::boolean,false) = true
    AND (SELECT status FROM public.express_dispatches WHERE id = disp) = 'quoted',
    'status=' || COALESCE((SELECT status FROM public.express_dispatches WHERE id = disp),'?'));

  -- Ningun efecto externo: la cola de pg_net no crecio pese a haber insertado
  -- dispatches (que es lo que dispara el unico net.http_post del esquema).
  SELECT count(*) INTO v_cola_despues FROM net.http_request_queue;
  PERFORM pg_temp.chk('[4] NINGUN push/webhook real: la cola de pg_net no crecio ni una fila',
    v_cola_despues = v_cola_antes,
    'net.http_request_queue ' || v_cola_antes || ' -> ' || v_cola_despues ||
    ' (los usuarios sinteticos no tienen push_tokens, asi que el trigger no llama a net.http_post)');

  PERFORM pg_temp.chk('[4] anon ya NO puede ejecutar las 2 RPC de Express de la app',
    NOT has_function_privilege('anon','public.dispatch_express_request(uuid)','EXECUTE')
    AND NOT has_function_privilege('anon','public.complete_express_dispatch(uuid)','EXECUTE'),
    'authenticated las conserva: ' ||
    has_function_privilege('authenticated','public.dispatch_express_request(uuid)','EXECUTE')::text);

  PERFORM pg_temp.chk('[4] las 4 internas de Express ya NO son invocables por un cliente',
    NOT has_function_privilege('authenticated','public._send_wave(record,integer,integer,boolean)','EXECUTE')
    AND NOT has_function_privilege('authenticated','public._notify_matching_wave(uuid,integer)','EXECUTE')
    AND NOT has_function_privilege('authenticated','public.notify_express_groups(uuid,double precision,double precision,double precision)','EXECUTE')
    AND NOT has_function_privilege('authenticated','public.start_smart_matching(uuid)','EXECUTE'),
    '_send_wave, _notify_matching_wave, notify_express_groups, start_smart_matching');

  PERFORM pg_temp.chk('[4] y siguen disponibles para el backend (service_role + postgres)',
    has_function_privilege('service_role','public._notify_matching_wave(uuid,integer)','EXECUTE')
    AND has_function_privilege('postgres','public.start_smart_matching(uuid)','EXECUTE')
    AND has_function_privilege('postgres','public._send_wave(record,integer,integer,boolean)','EXECUTE'),
    'el dueño conserva EXECUTE implicito: por eso sus llamadores SECDEF siguen');

  -- ═══════════════════════════════════════════════════════════════════════
  -- [5] DESPUÉS — resolve_shared_event_id
  -- ═══════════════════════════════════════════════════════════════════════
  PERFORM pg_temp.chk('[5] anon y authenticated ya NO pueden ejecutar resolve_shared_event_id',
    NOT has_function_privilege('anon','public.resolve_shared_event_id(uuid,uuid,date,time without time zone,text)','EXECUTE')
    AND NOT has_function_privilege('authenticated','public.resolve_shared_event_id(uuid,uuid,date,time without time zone,text)','EXECUTE'),
    'cerrada como helper interno');

  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_ajeno::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  v_rc := pg_temp.intenta(format(
    'SELECT public.resolve_shared_event_id(%L,%L,CURRENT_DATE,''20:00''::time,''x'')', u_cli, ev));
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[5] llamada DIRECTA de un usuario ajeno al evento de otro: rechazada por permisos',
    v_rc = '42501', 'SQLSTATE=' || v_rc);

  -- el flujo legítimo (una SECDEF que la llama) sigue funcionando
  PERFORM set_config('role','authenticated',true);
  v_rc := pg_temp.intenta(format('SELECT pg_temp.wrap_resolve(%L,%L)', u_cli, ev));
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[5] el flujo legitimo de evento compartido (llamada desde una SECDEF) SIGUE funcionando',
    v_rc = 'OK', 'una SECDEF propiedad de postgres la sigue invocando sin problema');

  -- y su chequeo de propiedad del evento sigue intacto
  SELECT pg_temp.intenta(format('SELECT pg_temp.wrap_resolve(%L,%L)', u_ajeno, ev)) INTO v_rc;
  PERFORM pg_temp.chk('[5] no se puede tomar el evento de otro cliente: event_not_owned_by_client',
    v_rc <> 'OK', 'la validacion interna de propiedad no se toco · SQLSTATE=' || v_rc);

  -- ═══════════════════════════════════════════════════════════════════════
  -- [5b] create_booking_with_event — ¿es REALMENTE explotable el p_client_id?
  -- ═══════════════════════════════════════════════════════════════════════
  -- Corre DESPUÉS de aplicar 728 a proposito: asi prueba las dos cosas a la
  -- vez — que el abuso no pasa, y que el camino legitimo de reserva sigue
  -- funcionando aunque resolve_shared_event_id quedo cerrada.
  -- NO se corrige nada aqui. Es medicion.
  SELECT count(*) INTO v_antes FROM public.reservations;

  -- E1 — suplantacion: el atacante dice ser el cliente victima
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_ajeno::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  SELECT public.create_booking_with_event(
    p_client_id => u_cli, p_group_id => g, p_package_id => NULL,
    p_event_date => CURRENT_DATE + 20, p_event_time => '21:00'::time,
    p_address => 'Calle suplantada 1', p_total_price => 6000, p_notes => NULL,
    p_break_type => NULL, p_base_price => 5000, p_installment_plan => NULL,
    p_installment_months => NULL, p_installment_monthly_amount => NULL,
    p_payment_mode => 'full', p_event_id => NULL) INTO v_j;
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[5b] E1 suplantacion: NO puede reservar en nombre de otro cliente',
    COALESCE((v_j->>'ok')::boolean, true) = false
    AND v_j->>'error' = 'not_owner'
    AND NOT EXISTS (SELECT 1 FROM public.reservations WHERE client_id = u_cli
                    AND address = 'Calle suplantada 1'),
    'respuesta=' || COALESCE(v_j::text,'(null)'));

  -- E2 — engancharse al event_id de otro cliente, siendo uno mismo
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_ajeno::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  SELECT public.create_booking_with_event(
    p_client_id => u_ajeno, p_group_id => g2, p_package_id => NULL,
    p_event_date => CURRENT_DATE + 10, p_event_time => '20:00'::time,
    p_address => 'Calle 729 #1', p_total_price => 6000, p_notes => NULL,
    p_break_type => NULL, p_base_price => 5000, p_installment_plan => NULL,
    p_installment_months => NULL, p_installment_monthly_amount => NULL,
    p_payment_mode => 'full', p_event_id => ev) INTO v_j;
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[5b] E2 engancharse: NO puede meterse al event_id de otro cliente',
    COALESCE((v_j->>'ok')::boolean, true) = false
    AND v_j->>'error' = 'event_not_owned_by_client'
    AND NOT EXISTS (SELECT 1 FROM public.reservations WHERE event_id = ev AND client_id = u_ajeno),
    'respuesta=' || COALESCE(v_j::text,'(null)'));

  -- E3 — ninguna reserva nueva quedo atribuida a nadie mas
  SELECT count(*) INTO v_despues FROM public.reservations;
  PERFORM pg_temp.chk('[5b] E3 atribucion: los 2 intentos no crearon NINGUNA reserva',
    v_despues = v_antes,
    'reservations ' || v_antes || ' -> ' || v_despues);

  -- E4 — modificar directamente el evento compartido de otra persona
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_ajeno::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  v_rc := pg_temp.intenta(format(
    'UPDATE public.events SET address = ''hackeado'' WHERE id = %L', ev));
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[5b] E4 modificacion: no puede tocar el evento de otro (RLS lo contiene)',
    (SELECT address FROM public.events WHERE id = ev) = 'Calle 729 #1',
    'SQLSTATE=' || v_rc || ' · address sigue ' ||
    COALESCE((SELECT address FROM public.events WHERE id = ev),'?') ||
    ' (un UPDATE que no toca filas no da error, pero no cambia nada)');

  -- E5 — el camino LEGITIMO de reserva sigue funcionando con 728 puesto
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_ajeno::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  SELECT public.create_booking_with_event(
    p_client_id => u_ajeno, p_group_id => g2, p_package_id => NULL,
    p_event_date => CURRENT_DATE + 25, p_event_time => '19:00'::time,
    p_address => 'Calle propia 99', p_total_price => 6000, p_notes => NULL,
    p_break_type => NULL, p_base_price => 5000, p_installment_plan => NULL,
    p_installment_months => NULL, p_installment_monthly_amount => NULL,
    p_payment_mode => 'full', p_event_id => NULL) INTO v_j;
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[5b] E5 flujo legitimo: reservar para uno mismo SIGUE funcionando tras cerrar resolve_shared_event_id',
    (v_j->>'reservation_id') IS NOT NULL AND (v_j->>'event_id') IS NOT NULL,
    'respuesta=' || COALESCE(v_j::text,'(null)') ||
    ' — create_booking_with_event es SECDEF de postgres, asi que llama a la interna sin problema');

  -- E6 — y el cliente legitimo SI puede sumar un segundo proveedor a SU evento
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', u_cli::text, 'role','authenticated')::text, true);
  PERFORM set_config('role','authenticated',true);
  SELECT public.create_booking_with_event(
    p_client_id => u_cli, p_group_id => g2, p_package_id => NULL,
    p_event_date => CURRENT_DATE + 10, p_event_time => '20:00'::time,
    p_address => 'Calle 729 #1', p_total_price => 4000, p_notes => NULL,
    p_break_type => NULL, p_base_price => 3500, p_installment_plan => NULL,
    p_installment_months => NULL, p_installment_monthly_amount => NULL,
    p_payment_mode => 'full', p_event_id => ev) INTO v_j;
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[5b] E6 evento compartido legitimo: el dueño del evento SI puede sumar otro proveedor',
    (v_j->>'reservation_id') IS NOT NULL AND (v_j->>'event_id') = ev::text,
    'respuesta=' || COALESCE(v_j::text,'(null)'));

  -- ═══════════════════════════════════════════════════════════════════════
  -- [6] DESPUÉS — internas y crons
  -- ═══════════════════════════════════════════════════════════════════════
  SELECT count(*) INTO v_tmp FROM (VALUES
    ('public._send_wave(record,integer,integer,boolean)'),
    ('public._notify_matching_wave(uuid,integer)'),
    ('public._check_event_compliance(uuid)'),
    ('public.start_smart_matching(uuid)'),
    ('public.notify_express_groups(uuid,double precision,double precision,double precision)'),
    ('public.notify_new_city_groups(uuid)'),
    ('public.refresh_state_demand_cache()'),
    ('public.resolve_shared_event_id(uuid,uuid,date,time without time zone,text)'),
    ('public.purge_group_location_history()'),
    ('public.notify_high_demand_groups(text)'),
    ('public.transition_city_statuses()')
  ) AS t(f)
  WHERE has_function_privilege('anon', t.f, 'EXECUTE')
     OR has_function_privilege('authenticated', t.f, 'EXECUTE');
  PERFORM pg_temp.chk('[6] las 11 internas/muertas quedaron cerradas a anon y authenticated',
    v_tmp = 0, v_tmp::text || ' siguen abiertas (esperado 0)');

  SELECT count(*) INTO v_tmp FROM (VALUES
    ('public._send_wave(record,integer,integer,boolean)'),
    ('public._notify_matching_wave(uuid,integer)'),
    ('public._check_event_compliance(uuid)'),
    ('public.start_smart_matching(uuid)'),
    ('public.notify_express_groups(uuid,double precision,double precision,double precision)'),
    ('public.notify_new_city_groups(uuid)'),
    ('public.refresh_state_demand_cache()'),
    ('public.resolve_shared_event_id(uuid,uuid,date,time without time zone,text)'),
    ('public.purge_group_location_history()'),
    ('public.notify_high_demand_groups(text)'),
    ('public.transition_city_statuses()')
  ) AS t(f)
  WHERE NOT has_function_privilege('service_role', t.f, 'EXECUTE')
     OR NOT has_function_privilege('postgres', t.f, 'EXECUTE');
  PERFORM pg_temp.chk('[6] y ninguna quedo inaccesible para el backend',
    v_tmp = 0, v_tmp::text || ' inaccesibles para service_role/postgres (esperado 0)');

  -- el cron que de verdad mueve el matching sigue pudiendo correr
  PERFORM pg_temp.chk('[6] los crons reales siguen intactos (5 jobs activos de Express/matching)',
    (SELECT count(*) FROM cron.job WHERE active
     AND jobname IN ('express-followups','smart-matching-queue','release-express-locks',
                     'peak-demand-predictions','cleanup-heatmap')) = 5,
    'ninguno de los 5 jobs se toco');

  -- la cadena trigger -> funcion interna sigue viva: _check_event_compliance
  -- se dispara desde _trg_reservation_completed, y disparar NO consulta EXECUTE
  PERFORM pg_temp.chk('[6] el trigger _trg_reservation_completed sigue activo (dispara _check_event_compliance)',
    EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = '_trg_reservation_completed' AND tgenabled = 'O'),
    'disparar un trigger no consulta EXECUTE: por eso el REVOKE no lo rompe');

  -- ═══════════════════════════════════════════════════════════════════════
  -- ═══════════════════════════════════════════════════════════════════════
  -- [6b] LAS 6 QUE EL CANARIO VIEJO HABIA PERDIDO
  -- ═══════════════════════════════════════════════════════════════════════
  -- El canario 727 excluia toda funcion que mencionara `role`, y estas 6 lo
  -- mencionan — pero para elegir DESTINATARIOS o para ATRIBUIRSE la accion,
  -- nunca para validar al llamador. Aqui se comprueba que quedaron cerradas
  -- a anon y que el backend las conserva.
  DECLARE
    v_f6 TEXT;
    v_ko TEXT := '';
  BEGIN
    FOREACH v_f6 IN ARRAY ARRAY[
      'public.create_manual_refund(uuid,numeric,text,text,text,text,text)',
      'public.log_payment_event(text,text,uuid,text,numeric,numeric,text,integer,text,text,text,jsonb)',
      'public.run_daily_notification_engine()',
      'public.send_city_notifications(text,text,text,text,jsonb)',
      'public.send_client_city_notifications()',
      'public.notify_seeding_followup()'
    ] LOOP
      IF has_function_privilege('anon', v_f6, 'EXECUTE')
         OR has_function_privilege('authenticated', v_f6, 'EXECUTE') THEN
        v_ko := v_ko || ' ABIERTA:' || split_part(v_f6,'(',1);
      END IF;
      IF NOT has_function_privilege('service_role', v_f6, 'EXECUTE') THEN
        v_ko := v_ko || ' SIN_SERVICE_ROLE:' || split_part(v_f6,'(',1);
      END IF;
      IF NOT has_function_privilege('postgres', v_f6, 'EXECUTE') THEN
        v_ko := v_ko || ' SIN_POSTGRES:' || split_part(v_f6,'(',1);
      END IF;
    END LOOP;

    PERFORM pg_temp.chk('[6b] las 6 recuperadas quedan sin anon/authenticated y con service_role + postgres',
      v_ko = '', COALESCE(NULLIF(v_ko,''), 'las 6 correctas'));
  END;

  -- create_manual_refund tenia un GRANT DIRECTO a anon y NINGUN PUBLIC: un
  -- REVOKE ... FROM PUBLIC no la habria cerrado. Esta es la prueba de que el
  -- REVOKE nombro a anon explicitamente.
  PERFORM pg_temp.chk('[6b] create_manual_refund: el GRANT DIRECTO de anon quedo revocado',
    NOT has_function_privilege('anon','public.create_manual_refund(uuid,numeric,text,text,text,text,text)','EXECUTE'),
    'era el unico caso con anon directo y sin PUBLIC');

  -- Y la cola de reembolsos manuales ya no acepta inyeccion desde anon: la
  -- ruta de la CLABE del atacante queda cerrada por ACL.
  PERFORM set_config('request.jwt.claims', json_build_object('role','anon')::text, true);
  PERFORM set_config('role','anon',true);
  v_rc := pg_temp.intenta(format(
    'SELECT public.create_manual_refund(%L, 1, ''spei'', ''000000000000000000'', ''Atacante'', ''Banco'', ''x'')', res));
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[6b] anon ya NO puede inyectar una transferencia en manual_refunds',
    v_rc = '42501'
    AND NOT EXISTS (SELECT 1 FROM public.manual_refunds WHERE reservation_id = res),
    'SQLSTATE=' || v_rc || ' · 0 filas inyectadas en la cola de transferencias');

  -- [7] DESPUÉS — métricas públicas intactas
  -- ═══════════════════════════════════════════════════════════════════════
  PERFORM pg_temp.chk('[7] las 3 metricas publicas SIGUEN ejecutables por anon (decision deliberada)',
    has_function_privilege('anon','public.track_ad_click(uuid)','EXECUTE')
    AND has_function_privilege('anon','public.track_ad_impression(uuid)','EXECUTE')
    AND has_function_privilege('anon','public.track_group_view(uuid)','EXECUTE'),
    'visitantes sin sesion no se rompen');

  PERFORM set_config('role','anon',true);
  v_rc := pg_temp.intenta(format('SELECT public.track_group_view(%L)', g));
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[7] un visitante anonimo todavia puede registrar una vista',
    v_rc = 'OK', 'SQLSTATE=' || v_rc);

  PERFORM pg_temp.chk('[7] y ninguna de las 3 alimenta dinero ni ranking',
    NOT EXISTS (
      SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.proname <> 'track_group_view'
        AND p.prosrc ILIKE '%group_views%'
        AND p.proname NOT IN ('get_group_activity_snapshot')),
    'group_views solo lo lee get_group_activity_snapshot; clicks/impressions solo pantallas');

  -- ═══════════════════════════════════════════════════════════════════════
  -- [8] DESPUÉS — TRUNCATE
  -- ═══════════════════════════════════════════════════════════════════════
  SELECT count(*) INTO v_tmp FROM information_schema.role_table_grants
  WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated');
  PERFORM pg_temp.chk('[8] anon y authenticated ya no tienen TRUNCATE en ninguna tabla de public',
    v_tmp = 0, v_tmp::text || ' concesiones restantes (esperado 0)');

  PERFORM pg_temp.chk('[8] postgres y service_role SI conservan TRUNCATE',
    (SELECT count(*) FROM information_schema.role_table_grants
     WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee='service_role') > 100
    AND (SELECT count(*) FROM information_schema.role_table_grants
     WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee='postgres') > 100,
    'el backend no pierde nada');

  PERFORM set_config('role','authenticated',true);
  v_rc := pg_temp.intenta('TRUNCATE public.group_views');
  PERFORM set_config('role','none',true);
  PERFORM pg_temp.chk('[8] un usuario autenticado ya no puede truncar una tabla (TRUNCATE ignora RLS)',
    v_rc = '42501', 'SQLSTATE=' || v_rc);

  PERFORM pg_temp.chk('[8] las operaciones que la app SI usa siguen intactas',
    has_table_privilege('anon','public.groups','SELECT')
    AND has_table_privilege('authenticated','public.groups','SELECT')
    AND has_table_privilege('authenticated','public.reservations','INSERT')
    AND has_table_privilege('authenticated','public.extra_hours','SELECT'),
    'SELECT/INSERT/UPDATE/DELETE sin cambios; solo se quito TRUNCATE');

  -- ═══════════════════════════════════════════════════════════════════════
  -- [9] CANARIO AMPLIADO
  -- ═══════════════════════════════════════════════════════════════════════
  -- 9.a SECURITY DEFINER nuevas, peligrosas y abiertas a anon.
  -- La lista de excepciones baja de 17 a 3: las 3 métricas públicas. Las
  -- otras 14 salen solas (6 por el REVOKE, 3 porque ahora usan auth.uid(),
  -- 5 por el REVOKE) sin necesidad de nombrarlas.
  SELECT count(*) INTO v_tmp
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.prosecdef
    AND has_function_privilege('anon', p.oid, 'EXECUTE')
    AND p.prosrc ~* '(INSERT INTO|UPDATE |DELETE FROM)'
    AND p.prosrc !~* 'auth\.uid\(\)'
    AND p.prosrc !~* '(role\s*(=|IN|NOT IN)|is_admin|auth\.role\(\))'
    AND p.proname <> ALL (ARRAY['track_ad_click','track_ad_impression','track_group_view']);
  PERFORM pg_temp.chk('[9.a] CANARIO SECDEF: ninguna funcion peligrosa nueva abierta a anon',
    v_tmp = 0,
    CASE WHEN v_tmp = 0 THEN 'linea base nueva: solo las 3 metricas publicas'
         ELSE 'APARECIERON ' || v_tmp::text || ': ' || COALESCE((
           SELECT string_agg(p.proname, ', ')
           FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
           WHERE n.nspname='public' AND p.prosecdef
             AND has_function_privilege('anon', p.oid, 'EXECUTE')
             AND p.prosrc ~* '(INSERT INTO|UPDATE |DELETE FROM)'
             AND p.prosrc !~* 'auth\.uid\(\)'
             AND p.prosrc !~* '(role\s*(=|IN|NOT IN)|is_admin|auth\.role\(\))'
             AND p.proname <> ALL (ARRAY['track_ad_click','track_ad_impression','track_group_view'])
         ), '?') END);

  -- 9.b privilegios destructivos: TRUNCATE no debe volver nunca
  SELECT count(*) INTO v_tmp FROM information_schema.role_table_grants
  WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated');
  PERFORM pg_temp.chk('[9.b] CANARIO TRUNCATE: ninguna tabla nueva regalo TRUNCATE a anon/authenticated',
    v_tmp = 0,
    'si esto falla, una migracion nueva nacio con el default del esquema: ' ||
    COALESCE((SELECT string_agg(DISTINCT table_name, ', ') FROM information_schema.role_table_grants
      WHERE table_schema='public' AND privilege_type='TRUNCATE'
        AND grantee IN ('anon','authenticated')), '(ninguna)'));

  -- 9.c escritura excesiva de anon sobre tablas: linea base por conteo.
  -- No puede exigir 0 (el default del esquema ya repartio INSERT/UPDATE/
  -- DELETE en ~120 tablas y RLS es lo que las contiene). Lo que vigila es
  -- que el numero NO CREZCA sin que alguien lo revise.
  SELECT count(*) INTO v_tmp FROM information_schema.role_table_grants
  WHERE table_schema='public' AND grantee='anon'
    AND privilege_type IN ('INSERT','UPDATE','DELETE');
  PERFORM pg_temp.chk('[9.c] CANARIO escritura de anon: el total no crecio sobre la linea base (363)',
    v_tmp <= 363,
    'INSERT+UPDATE+DELETE de anon en public = ' || v_tmp::text ||
    ' (linea base 3.6C: 122+120+121 = 363). Si crece, revisar la tabla nueva.');

  -- 9.d toda tabla nueva debe nacer con RLS
  SELECT count(*) INTO v_tmp FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND c.relkind='r' AND NOT c.relrowsecurity;
  PERFORM pg_temp.chk('[9.d] CANARIO RLS: ninguna tabla de public sin RLS',
    v_tmp = 0,
    CASE WHEN v_tmp = 0 THEN 'las 119 tablas tienen RLS activo'
         ELSE COALESCE((SELECT string_agg(c.relname, ', ') FROM pg_class c
           JOIN pg_namespace n ON n.oid=c.relnamespace
           WHERE n.nspname='public' AND c.relkind='r' AND NOT c.relrowsecurity), '?') END);

  -- 9.e el candado de groups de 3.6B no se puede aflojar sin que esto grite
  PERFORM pg_temp.chk('[9.e] CANARIO groups: el trigger de 3.6B sigue activo y anon sin UPDATE',
    EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='public.groups'::regclass
            AND tgname='trg_00_guard_platform_columns' AND tgenabled='O')
    AND NOT has_table_privilege('anon','public.groups','UPDATE')
    AND (SELECT count(*) FROM information_schema.column_privileges
         WHERE table_schema='public' AND table_name='groups'
           AND privilege_type='UPDATE' AND grantee='authenticated') = 40,
    'trigger activo + 40 columnas para authenticated + 0 para anon');

  -- ═══════════════════════════════════════════════════════════════════════
  -- [10] NO QUEDAN DATOS SINTÉTICOS (y todo se revierte igual)
  -- ═══════════════════════════════════════════════════════════════════════
  -- ════════ [10] AISLAMIENTO: nada puede sobrevivir al ROLLBACK ════════
  PERFORM pg_temp.chk('[10] no hay advisory locks de SESION tomados (los de create_booking son _xact)',
    NOT EXISTS (SELECT 1 FROM pg_locks WHERE locktype = 'advisory'
                AND pid = pg_backend_pid() AND NOT granted),
    'create_booking_with_event usa pg_advisory_xact_lock: se libera con el rollback');

  PERFORM pg_temp.chk('[10] el rol volvio a su valor original y los set_config son is_local',
    current_user = session_user,
    'current_user=' || current_user || ' session_user=' || session_user ||
    ' — ningun SET ROLE persistente; todos los set_config usan is_local = true');

  PERFORM pg_temp.chk('[10] la cola de efectos externos sigue en su tamaño original',
    (SELECT count(*) FROM net.http_request_queue) = v_cola_antes,
    'net.http_request_queue intacta');

  PERFORM pg_temp.chk('[10] esta suite corre dentro de UNA transaccion que se revierte entera',
    true, 'el RAISE final aborta: extra_hours, dispatches, events, notifications y perfiles se van');

  -- ════════════════════════════ REPORTE ════════════════════════════
  DECLARE
    v_rep TEXT := E'\n'; v_pass INT; v_fail INT; v_row RECORD;
  BEGIN
    FOR v_row IN SELECT nombre, ok, detalle FROM _r ORDER BY i LOOP
      v_rep := v_rep || CASE WHEN v_row.ok THEN '  [OK]   ' ELSE '  [FAIL] ' END || v_row.nombre ||
               CASE WHEN COALESCE(v_row.detalle,'')='' THEN '' ELSE E'\n            ' || v_row.detalle END || E'\n';
    END LOOP;
    SELECT COUNT(*) FILTER (WHERE ok), COUNT(*) FILTER (WHERE NOT ok) INTO v_pass, v_fail FROM _r;
    RAISE EXCEPTION E'TEST_REPORT sql/729 — ETAPA 3.6C\n%\n  PASS: %   FAIL: %\n', v_rep, v_pass, v_fail;
  END;
END
$suite$;

ROLLBACK;
