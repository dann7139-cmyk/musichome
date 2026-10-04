-- ═══════════════════════════════════════════════════════════════════════════
-- sql/743 — PRUEBAS de sql/742 (PIN privado por evento)
-- ═══════════════════════════════════════════════════════════════════════════
-- Se ejecuta DESPUES de aplicar sql/740 y sql/742.
--
-- UNA transaccion que termina en ROLLBACK. No deja nada: ni eventos, ni
-- reservaciones, ni PIN, ni asientos de auditoria.
--
-- Reporta por RAISE EXCEPTION al final: SALIR CON CODIGO 1 ES LO NORMAL.
--
-- COMO SE SIMULAN SESIONES
--   auth.uid() es
--     coalesce(nullif(current_setting('request.jwt.claim.sub', true), ''),
--              (nullif(current_setting('request.jwt.claims', true),'')::jsonb->>'sub'))::uuid
--   asi que basta set_config('request.jwt.claims', ...) para actuar como un
--   usuario concreto. Verificado contra la definicion real de auth.uid().
--
-- NO se insertan perfiles: profiles.id tiene FK a auth.users, asi que se
-- REUTILIZAN perfiles y grupos existentes solo para satisfacer las FK. No se
-- usan datos reales para nada mas y todo se revierte.
--
-- NO mueve dinero. NO llama a ninguna funcion financiera.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

CREATE TEMP TABLE _r(n int GENERATED ALWAYS AS IDENTITY, ok bool, etiqueta text, detalle text)
  ON COMMIT DROP;

CREATE FUNCTION pg_temp.chk(p_ok bool, p_etiqueta text, p_detalle text DEFAULT '')
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO _r(ok, etiqueta, detalle) VALUES (COALESCE(p_ok,false), p_etiqueta, COALESCE(p_detalle,''));
END $$;

CREATE FUNCTION pg_temp.intenta(p_sql text)
RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE || ' | ' || SQLERRM;
END $$;

CREATE FUNCTION pg_temp.actua_como(p_uid uuid)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', p_uid::text, 'role', 'authenticated')::text, true);
END $$;

CREATE FUNCTION pg_temp.sin_sesion()
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('request.jwt.claims', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
END $$;

DO $pruebas$
DECLARE
  v_n     INT;
  v_txt   TEXT;
  v_res   TEXT;
  v_j     JSONB;
  v_j2    JSONB;
  v_j3    JSONB;
  v_pin   TEXT;
  v_pin2  TEXT;
  -- actores
  v_cli1  UUID; v_cli2 UUID;
  v_gA    UUID; v_gB UUID; v_gD UUID; v_gE UUID;
  -- Instantanea de las columnas de llegada ANTES de validar el PIN, para
  -- demostrar que validarlo no modifica NINGUNA de ellas (comparacion
  -- antes/despues, mas fuerte que afirmar valores absolutos).
  v_snap  JSONB;
  v_oA    UUID; v_oB UUID;
  -- objetos
  v_ev1   UUID := gen_random_uuid();
  v_ev2   UUID := gen_random_uuid();
  v_rA    UUID := gen_random_uuid();
  v_rB    UUID := gen_random_uuid();
  v_rL    UUID := gen_random_uuid();
  v_rD    UUID := gen_random_uuid();
  v_hoy   DATE := (now() AT TIME ZONE 'America/Mexico_City')::date;
  -- lineas base
  v_wtx   BIGINT; v_fin BIGINT; v_cola BIGINT;
  v_ts1   TIMESTAMPTZ;
  v_fd    TIMESTAMPTZ;
  r       RECORD;
BEGIN
  SELECT count(*) INTO v_wtx  FROM public.wallet_transactions;
  SELECT count(*) INTO v_fin  FROM public.financial_audit_logs;
  SELECT count(*) INTO v_cola FROM net.http_request_queue;

  -- ════════════════════════════════════════════════════════════════════════
  -- A. LA TABLA DEL PIN ES PRIVADA  (requisitos 1 y 2 + default privileges)
  -- ════════════════════════════════════════════════════════════════════════
  -- service_role incluido: aprobado service_role -> NADA. Tiene
  -- bypassrls=true, pero el privilegio de TABLA se comprueba aparte de RLS,
  -- asi que sin grants no puede leer nada.
  FOR r IN
    SELECT t.tabla, g.rol, p.priv
      FROM unnest(ARRAY['event_access_codes','event_pin_attempts']) AS t(tabla)
     CROSS JOIN unnest(ARRAY['anon','authenticated','service_role']) AS g(rol)
     CROSS JOIN unnest(ARRAY['SELECT','INSERT','UPDATE','DELETE','TRUNCATE']) AS p(priv)
  LOOP
    PERFORM pg_temp.chk(
      NOT has_table_privilege(r.rol, ('public.' || r.tabla)::regclass, r.priv),
      format('%s NO tiene %s sobre %s', r.rol, r.priv, r.tabla));
  END LOOP;

  PERFORM pg_temp.chk(
    (SELECT count(*) FROM information_schema.column_privileges
      WHERE table_schema='public' AND table_name IN ('event_access_codes','event_pin_attempts')
        AND grantee IN ('anon','authenticated','PUBLIC')) = 0,
    'tampoco hay privilegios POR COLUMNA sobre las tablas del PIN');

  -- Prueba real cambiando de rol, no solo leyendo el catalogo.
  -- OJO con el orden: mientras el rol es authenticated NO se puede escribir
  -- la tabla temporal de resultados (es de postgres), asi que se captura el
  -- resultado, se restaura el rol, y SOLO DESPUES se registra la asercion.
  v_txt := pg_temp.intenta('SET LOCAL ROLE authenticated');
  IF v_txt = 'OK' THEN
    v_res := pg_temp.intenta('SELECT code FROM public.event_access_codes LIMIT 1');
    v_txt := pg_temp.intenta('SELECT 1 FROM public.event_pin_attempts LIMIT 1');
    PERFORM pg_temp.intenta('RESET ROLE');
    PERFORM pg_temp.chk(v_res LIKE '42501%',
      'como authenticated REAL, SELECT de event_access_codes da permiso denegado', v_res);
    PERFORM pg_temp.chk(v_txt LIKE '42501%',
      'como authenticated REAL, SELECT de event_pin_attempts da permiso denegado', v_txt);
  ELSE
    PERFORM pg_temp.intenta('RESET ROLE');
    PERFORM pg_temp.chk(false, 'se puede probar SET ROLE authenticated', v_txt);
  END IF;

  PERFORM pg_temp.chk(
    (SELECT relrowsecurity FROM pg_class WHERE oid='public.event_access_codes'::regclass)
    AND NOT (SELECT relforcerowsecurity FROM pg_class WHERE oid='public.event_access_codes'::regclass),
    'event_access_codes: RLS activo y FORCE apagado (FORCE romperia las SECDEF)');

  PERFORM pg_temp.chk(
    (SELECT count(*) FROM pg_policy WHERE polrelid='public.event_access_codes'::regclass) = 0,
    'event_access_codes tiene CERO politicas (nadie con acceso directo ve nada)');

  -- ════════════════════════════════════════════════════════════════════════
  -- B. search_path y SECURITY DEFINER de toda RPC nueva
  -- ════════════════════════════════════════════════════════════════════════
  FOR r IN
    SELECT p.proname, p.prosecdef, COALESCE(array_to_string(p.proconfig, ','), '') AS cfg
      FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public'
       AND p.proname IN ('_event_pin_ensure','_pin_registra_fallo','client_get_event_pin',
                         'group_validate_start_code','validate_start_code',
                         'group_confirm_arrival','client_confirm_provider_arrival')
  LOOP
    PERFORM pg_temp.chk(r.prosecdef, r.proname || ' es SECURITY DEFINER');
    PERFORM pg_temp.chk(r.cfg LIKE 'search_path=pg_catalog%',
      r.proname || ' tiene search_path con pg_catalog primero', r.cfg);
  END LOOP;

  -- Solo dos funciones pueden tocar la tabla del PIN, y solo una devuelve el
  -- codigo. Si apareciera una tercera, seria una via de lectura nueva.
  SELECT string_agg(p.proname, ',' ORDER BY p.proname) INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.prosrc LIKE '%event_access_codes%';
  PERFORM pg_temp.chk(v_txt = '_event_pin_ensure,client_get_event_pin,group_validate_start_code',
    'solo 3 funciones mencionan event_access_codes', COALESCE(v_txt,'(ninguna)'));

  SELECT p.prosrc INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='group_validate_start_code' LIMIT 1;
  PERFORM pg_temp.chk(v_txt NOT LIKE '%''pin''%',
    'group_validate_start_code NUNCA devuelve el PIN en su respuesta');
  PERFORM pg_temp.chk(v_txt NOT LIKE '%group_arrived_at%',
    'requisito 14: validar el PIN no menciona group_arrived_at');

  -- ════════════════════════════════════════════════════════════════════════
  -- C. DATOS SINTETICOS
  -- ════════════════════════════════════════════════════════════════════════
  SELECT id INTO v_cli1 FROM public.profiles WHERE role='client' ORDER BY id LIMIT 1;
  SELECT id INTO v_cli2 FROM public.profiles WHERE role='client' AND id <> v_cli1 ORDER BY id LIMIT 1;
  SELECT id, owner_id INTO v_gA, v_oA FROM public.groups WHERE owner_id IS NOT NULL ORDER BY id LIMIT 1;
  SELECT id, owner_id INTO v_gB, v_oB FROM public.groups
   WHERE owner_id IS NOT NULL AND id <> v_gA AND owner_id <> v_oA ORDER BY id LIMIT 1;
  SELECT id INTO v_gD FROM public.groups
   WHERE owner_id IS NOT NULL AND id NOT IN (v_gA, v_gB) ORDER BY id LIMIT 1;
  -- CUARTO grupo, exclusivo para el caso concierge. En la corrida anterior
  -- reutilice v_gD para la reservacion legado Y para la del concierge, las
  -- dos hoy a las 19:00, y enforce_group_availability las rechazo con
  -- time_overlap (correctamente: el candado de disponibilidad funciona).
  -- Un grupo propio elimina la colision de raiz.
  SELECT id INTO v_gE FROM public.groups
   WHERE owner_id IS NOT NULL AND id NOT IN (v_gA, v_gB, v_gD) ORDER BY id LIMIT 1;

  IF v_cli1 IS NULL OR v_cli2 IS NULL OR v_gA IS NULL OR v_gB IS NULL
     OR v_gD IS NULL OR v_gE IS NULL THEN
    PERFORM pg_temp.chk(false, 'hay 2 clientes y 4 grupos distintos para las pruebas',
      format('cli1=%s cli2=%s gA=%s gB=%s gD=%s gE=%s', v_cli1, v_cli2, v_gA, v_gB, v_gD, v_gE));
  ELSE
    -- Dos eventos del MISMO cliente; el segundo aisla el caso concierge para
    -- no topar con max_providers_per_event().
    v_res := pg_temp.intenta(format($f$
      INSERT INTO public.events (id, client_id, event_date, event_time, address)
      VALUES (%L, %L, %L, '19:00', 'Prueba 743 evento 1'),
             (%L, %L, %L, '19:00', 'Prueba 743 evento 2')
    $f$, v_ev1, v_cli1, v_hoy, v_ev2, v_cli1, v_hoy));
    PERFORM pg_temp.chk(v_res = 'OK', 'se crean los 2 eventos sinteticos', v_res);

    -- Reservaciones A y B en el MISMO evento, grupos distintos
    v_res := pg_temp.intenta(format($f$
      INSERT INTO public.reservations
        (id, event_id, group_id, client_id, event_date, event_time, address, total_price,
         status, payment_status, payout_status, currency_code, payment_mode, payment_provider,
         arrival_code)
      VALUES (%L, %L, %L, %L, %L, '19:00', 'Prueba 743 A', 1000,
              'confirmed','paid','held','MXN','full','stripe','1111'),
             (%L, %L, %L, %L, %L, '19:00', 'Prueba 743 B', 1000,
              'confirmed','paid','held','MXN','full','stripe','2222')
    $f$, v_rA, v_ev1, v_gA, v_cli1, v_hoy,
         v_rB, v_ev1, v_gB, v_cli1, v_hoy));
    PERFORM pg_temp.chk(v_res = 'OK', 'se crean 2 reservaciones en el mismo evento', v_res);

    -- Reservacion LEGADO: sin event_id (requisito 10)
    v_res := pg_temp.intenta(format($f$
      INSERT INTO public.reservations
        (id, group_id, client_id, event_date, event_time, address, total_price,
         status, payment_status, payout_status, currency_code, payment_mode, payment_provider,
         arrival_code)
      VALUES (%L, %L, %L, %L, '19:00', 'Prueba 743 legado', 1000,
              'confirmed','paid','held','MXN','full','stripe','3333')
    $f$, v_rL, v_gD, v_cli1, v_hoy));
    PERFORM pg_temp.chk(v_res = 'OK', 'se crea la reservacion legado sin event_id', v_res);
  END IF;

  -- ════════════════════════════════════════════════════════════════════════
  -- D. EL CLIENTE OBTIENE SU PIN  (requisitos 6 y 7)
  -- ════════════════════════════════════════════════════════════════════════
  IF v_cli1 IS NOT NULL THEN
    -- 7. cliente dueno SI puede
    PERFORM pg_temp.actua_como(v_cli1);
    v_j := public.client_get_event_pin(v_ev1);
    PERFORM pg_temp.chk(COALESCE((v_j->>'ok')::boolean,false),
      'requisito 7: el cliente dueno obtiene su PIN', v_j::text);
    v_pin := v_j->>'pin';
    PERFORM pg_temp.chk(v_pin ~ '^[0-9]{4}$', 'el PIN son 4 digitos', COALESCE(v_pin,'(null)'));

    -- first_delivered_at: se sella en la PRIMERA entrega
    SELECT first_delivered_at INTO v_fd FROM public.event_access_codes WHERE event_id = v_ev1;
    PERFORM pg_temp.chk(v_fd IS NOT NULL,
      'first_delivered_at se sella en la primera entrega del PIN', COALESCE(v_fd::text,'(null)'));

    -- idempotente: el mismo PIN siempre
    v_j2 := public.client_get_event_pin(v_ev1);
    PERFORM pg_temp.chk(v_j2->>'pin' = v_pin, 'pedir el PIN dos veces devuelve el MISMO',
      COALESCE(v_j2->>'pin','(null)'));

    -- ... y la segunda/tercera lectura NO cambia el timestamp original
    PERFORM public.client_get_event_pin(v_ev1);
    PERFORM pg_temp.chk(
      (SELECT first_delivered_at FROM public.event_access_codes WHERE event_id = v_ev1) = v_fd,
      'first_delivered_at se establece UNA SOLA VEZ (3 lecturas, mismo timestamp)');

    PERFORM pg_temp.chk(
      (SELECT count(*) FROM public.event_access_codes WHERE event_id = v_ev1) = 1,
      'un evento = exactamente 1 PIN (requisito 4, garantizado por la PK)');

    -- El evento 2 nunca se pidio: su PIN no existe y por tanto nada entregado.
    -- Es la base de la FASE D: sin entrega, el fallback legado sigue vivo.
    PERFORM pg_temp.chk(
      (SELECT count(*) FROM public.event_access_codes WHERE event_id = v_ev2) = 0,
      'un evento cuyo PIN nadie pidio no tiene fila: el fallback legado sigue aplicando');

    -- Solo client_get_event_pin escribe el sello
    SELECT string_agg(p.proname, ',' ORDER BY p.proname) INTO v_txt
      FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.prosrc ~ 'SET first_delivered_at';
    PERFORM pg_temp.chk(v_txt = 'client_get_event_pin',
      'solo client_get_event_pin escribe first_delivered_at', COALESCE(v_txt,'(nadie)'));

    -- ACL: service_role NO puede leer el PIN (minimo privilegio aprobado)
    PERFORM pg_temp.chk(
      NOT has_function_privilege('service_role', 'public.client_get_event_pin(uuid)', 'EXECUTE'),
      'service_role NO puede ejecutar client_get_event_pin');

    -- 6. cliente de OTRO evento no puede
    PERFORM pg_temp.actua_como(v_cli2);
    v_j := public.client_get_event_pin(v_ev1);
    PERFORM pg_temp.chk((v_j->>'ok')::boolean IS NOT TRUE,
      'requisito 6: un cliente ajeno NO puede leer el PIN', v_j::text);
    PERFORM pg_temp.chk(v_j->>'pin' IS NULL, 'y la respuesta no trae el PIN', v_j::text);

    -- 3. el PROVEEDOR dueno tampoco, por ninguna RPC de lectura
    PERFORM pg_temp.actua_como(v_oA);
    v_j := public.client_get_event_pin(v_ev1);
    PERFORM pg_temp.chk((v_j->>'ok')::boolean IS NOT TRUE,
      'requisito 3: el proveedor propietario NO obtiene el PIN', v_j::text);

    -- sin sesion tampoco
    PERFORM pg_temp.sin_sesion();
    v_j := public.client_get_event_pin(v_ev1);
    PERFORM pg_temp.chk((v_j->>'ok')::boolean IS NOT TRUE,
      'sin sesion no se obtiene el PIN (fail-closed)', v_j::text);
  END IF;

  -- ════════════════════════════════════════════════════════════════════════
  -- E. VALIDACION POR EL PROVEEDOR  (requisitos 11, 13, 14)
  -- ════════════════════════════════════════════════════════════════════════
  IF v_pin IS NOT NULL THEN
    -- Instantanea de TODAS las columnas de llegada antes de tocar el PIN.
    SELECT to_jsonb(x) INTO v_snap FROM (
      SELECT group_arrived_at, group_en_route_at, arrival_gps_verified, arrival_verified,
             arrival_evidence, arrival_confirmed_by, arrival_lat, arrival_lng,
             arrival_distance_m, payout_status
        FROM public.reservations WHERE id = v_rA) x;
    -- En una fila nueva, arrival_verified NO es NULL: la columna tiene
    -- DEFAULT false. Esa fue la expectativa equivocada de la corrida
    -- anterior; la aserción no se relaja, se corrige.
    PERFORM pg_temp.chk((v_snap->>'arrival_verified') = 'false',
      'linea base: una reservacion nueva nace con arrival_verified = false (tiene DEFAULT)',
      COALESCE(v_snap->>'arrival_verified','(null)'));

    -- El PIN correcto, por su dueno
    PERFORM pg_temp.actua_como(v_oA);
    v_j := public.group_validate_start_code(v_rA, v_pin);
    PERFORM pg_temp.chk(COALESCE((v_j->>'ok')::boolean,false),
      'el proveedor dueno valida el PIN del evento', v_j::text);

    SELECT pin_validated_at INTO v_ts1 FROM public.reservations WHERE id = v_rA;
    PERFORM pg_temp.chk(v_ts1 IS NOT NULL, 'se escribio pin_validated_at');

    -- 14. validar el PIN NO MODIFICA ninguna columna de llegada.
    -- Comparacion antes/despues: mas fuerte que afirmar valores absolutos,
    -- porque detecta cualquier escritura, incluso una que coincidiera con
    -- el valor previo de otra columna.
    PERFORM pg_temp.chk(
      (SELECT to_jsonb(x) FROM (
         SELECT group_arrived_at, group_en_route_at, arrival_gps_verified, arrival_verified,
                arrival_evidence, arrival_confirmed_by, arrival_lat, arrival_lng,
                arrival_distance_m, payout_status
           FROM public.reservations WHERE id = v_rA) x) = v_snap,
      'requisito 14: validar el PIN no modifico NINGUNA columna de llegada/GPS/evidencia/payout');

    -- Y en valores absolutos, para que quede explicito en el reporte
    SELECT count(*) INTO v_n FROM public.reservations
     WHERE id = v_rA AND group_arrived_at IS NULL
       AND arrival_gps_verified IS NULL AND arrival_verified = false
       AND arrival_evidence IS NULL AND arrival_confirmed_by IS NULL;
    PERFORM pg_temp.chk(v_n = 1,
      'requisito 14: tras validar el PIN sigue sin llegada, sin GPS, sin evidencia y arrival_verified=false',
      v_n::text);

    -- El gate del pago sigue cerrado
    SELECT count(*) INTO v_n FROM public.reservations
     WHERE id = v_rA AND NOT (group_arrived_at IS NOT NULL OR COALESCE(arrival_verified,false));
    PERFORM pg_temp.chk(v_n = 1, 'con PIN validado, el gate de pago sigue CERRADO', v_n::text);

    -- 13. idempotencia
    PERFORM pg_sleep(0);
    v_j := public.group_validate_start_code(v_rA, v_pin);
    PERFORM pg_temp.chk(COALESCE((v_j->>'ok')::boolean,false),
      'requisito 13: repetir el PIN correcto vuelve a dar ok', v_j::text);
    SELECT count(*) INTO v_n FROM public.reservations
     WHERE id = v_rA AND pin_validated_at = v_ts1;
    PERFORM pg_temp.chk(v_n = 1,
      'requisito 13: repetirlo NO cambia el timestamp original', v_n::text);

    -- un solo asiento de auditoria por reservacion
    SELECT count(*) INTO v_n FROM public.financial_audit_logs
     WHERE entity_id = v_rA AND action = 'pin_validated';
    PERFORM pg_temp.chk(v_n = 1, 'solo UN asiento pin_validated aunque se repita', v_n::text);

    -- ── 5 y 11. AISLAMIENTO Y ORACULO ─────────────────────────────────────
    -- 5. el proveedor B, del MISMO evento y con el PIN correcto, no puede
    --    tocar la reservacion de A
    PERFORM pg_temp.actua_como(v_oB);
    v_j := public.group_validate_start_code(v_rA, v_pin);
    PERFORM pg_temp.chk((v_j->>'ok')::boolean IS NOT TRUE,
      'requisito 5: el proveedor B con PIN correcto NO valida la reserva de A', v_j::text);

    -- pero SI puede con la suya, con el MISMO PIN del evento
    v_j2 := public.group_validate_start_code(v_rB, v_pin);
    PERFORM pg_temp.chk(COALESCE((v_j2->>'ok')::boolean,false),
      'el mismo PIN del evento sirve para la reserva propia de B', v_j2::text);

    -- y lo de A quedo intacto
    SELECT count(*) INTO v_n FROM public.reservations
     WHERE id = v_rA AND pin_validated_at = v_ts1;
    PERFORM pg_temp.chk(v_n = 1, 'la accion de B no altero la reservacion de A', v_n::text);

    -- 11. tres fracasos distintos, respuesta IDENTICA byte a byte
    PERFORM pg_temp.actua_como(v_oA);
    v_j  := public.group_validate_start_code(gen_random_uuid(), v_pin);   -- inexistente
    v_j2 := public.group_validate_start_code(v_rB, v_pin);                -- ajena, PIN correcto
    v_j3 := public.group_validate_start_code(v_rA, '0000');               -- propia, PIN incorrecto
    PERFORM pg_temp.chk(v_j = v_j2 AND v_j2 = v_j3,
      'requisito 11: inexistente / ajena / PIN incorrecto dan la MISMA respuesta',
      v_j::text || ' | ' || v_j2::text || ' | ' || v_j3::text);
    PERFORM pg_temp.chk((v_j->>'ok')::boolean IS NOT TRUE AND v_j->>'error' IS NOT NULL,
      'y es un fallo con mensaje presentable para la app', v_j::text);

    -- 4. proveedor AJENO al evento con PIN correcto: nada
    IF v_gD IS NOT NULL THEN
      SELECT owner_id INTO v_txt FROM public.groups WHERE id = v_gD;
      PERFORM pg_temp.actua_como(v_txt::uuid);
      v_j := public.group_validate_start_code(v_rA, v_pin);
      PERFORM pg_temp.chk((v_j->>'ok')::boolean IS NOT TRUE,
        'requisito 4: proveedor ajeno con PIN correcto no consigue NADA', v_j::text);
    END IF;

    -- ── 8. CAMBIAR LA FECHA NO CAMBIA EL PIN ──────────────────────────────
    v_res := pg_temp.intenta(format(
      'UPDATE public.events SET event_date = %L WHERE id = %L', v_hoy + 7, v_ev1));
    SELECT code INTO v_pin2 FROM public.event_access_codes WHERE event_id = v_ev1;
    PERFORM pg_temp.chk(v_pin2 = v_pin,
      'requisito 8: cambiar la fecha del evento CONSERVA el PIN', COALESCE(v_pin2,'(null)'));
    PERFORM pg_temp.chk(
      (SELECT rotated_at FROM public.event_access_codes WHERE event_id = v_ev1) IS NULL,
      'y no marca rotated_at: nada rota el PIN automaticamente');

    -- ── 9. REEMPLAZAR PROVEEDOR CONSERVA EL PIN DEL EVENTO ────────────────
    -- Se saca al proveedor B con status='expired' y NO con 'cancelled': una
    -- cancelacion disparara block_payout_on_cancel (payout_status='blocked')
    -- y el encolado automatico de reembolso, que son efectos financieros que
    -- estas pruebas no deben producir. 'expired' saca la reserva del evento
    -- sin tocar dinero, que es lo que esta prueba necesita.
    v_res := pg_temp.intenta(format(
      $f$UPDATE public.reservations SET status = 'expired' WHERE id = %L$f$, v_rB));
    SELECT code INTO v_pin2 FROM public.event_access_codes WHERE event_id = v_ev1;
    PERFORM pg_temp.chk(v_pin2 = v_pin,
      'requisito 9: sacar/reemplazar un proveedor del evento CONSERVA el PIN',
      COALESCE(v_pin2,'(null)') || ' / ' || v_res);
    PERFORM pg_temp.chk(
      (SELECT payout_status FROM public.reservations WHERE id = v_rB) = 'held',
      'y el payout de ese proveedor no se bloqueo por la prueba');

    -- ── 12. RATE LIMIT SIN DoS CRUZADO ────────────────────────────────────
    -- 5 fallos del dueno de A
    PERFORM pg_temp.actua_como(v_oA);
    FOR v_n IN 1..5 LOOP
      PERFORM public.group_validate_start_code(v_rA, '0001');
    END LOOP;
    v_j := public.group_validate_start_code(v_rA, '0001');
    PERFORM pg_temp.chk(v_j->>'error' LIKE 'Demasiados intentos%',
      'requisito 5 del PIN: tras 5 fallos el intento queda bloqueado', v_j::text);

    PERFORM pg_temp.chk(
      (SELECT locked_until > now() FROM public.event_pin_attempts WHERE reservation_id = v_rA),
      'el bloqueo quedo registrado en la tabla privada de intentos');

    -- el contador es POR RESERVACION: la de B no se toco
    PERFORM pg_temp.chk(
      (SELECT count(*) FROM public.event_pin_attempts WHERE reservation_id = v_rB) = 0,
      'requisito 12: los fallos de A no crearon contador para B');

    -- y un tercero no puede quemar intentos de A (no pasa el ownership)
    IF v_gD IS NOT NULL THEN
      SELECT owner_id INTO v_txt FROM public.groups WHERE id = v_gD;
      PERFORM pg_temp.actua_como(v_txt::uuid);
      SELECT failed_count INTO v_n FROM public.event_pin_attempts WHERE reservation_id = v_rA;
      PERFORM public.group_validate_start_code(v_rA, '0002');
      PERFORM pg_temp.chk(
        (SELECT failed_count FROM public.event_pin_attempts WHERE reservation_id = v_rA) = v_n,
        'requisito 12: un tercero NO puede incrementar el contador de A',
        v_n::text);
    END IF;

    -- se registro senal antifraude al bloquear
    PERFORM pg_temp.chk(
      (SELECT count(*) FROM public.fraud_signals
        WHERE signal_type = 'pin_brute_force'
          AND metadata->>'reservation_id' = v_rA::text) >= 1,
      'el bloqueo dejo fraud_signal pin_brute_force');
  END IF;

  -- ════════════════════════════════════════════════════════════════════════
  -- F. FALLBACK LEGADO SIN event_id  (requisito 10)
  -- ════════════════════════════════════════════════════════════════════════
  IF v_rL IS NOT NULL AND v_gD IS NOT NULL THEN
    SELECT owner_id INTO v_txt FROM public.groups WHERE id = v_gD;
    PERFORM pg_temp.actua_como(v_txt::uuid);
    v_j := public.group_validate_start_code(v_rL, '3333');
    PERFORM pg_temp.chk(COALESCE((v_j->>'ok')::boolean,false),
      'requisito 10: la reservacion sin event_id valida con su arrival_code', v_j::text);
    PERFORM pg_temp.chk(
      (SELECT pin_validated_at IS NOT NULL FROM public.reservations WHERE id = v_rL),
      'y tambien registra pin_validated_at');
    PERFORM pg_temp.chk(
      (SELECT group_arrived_at IS NULL FROM public.reservations WHERE id = v_rL),
      'sin escribir llegada');

    v_j := public.group_validate_start_code(v_rL, '9999');
    PERFORM pg_temp.chk((v_j->>'ok')::boolean IS NOT TRUE,
      'y un codigo incorrecto en la legado tambien falla', v_j::text);
  END IF;

  -- ════════════════════════════════════════════════════════════════════════
  -- G. CONCIERGE SIN CUENTA  (requisito 16)
  -- ════════════════════════════════════════════════════════════════════════
  IF v_gE IS NOT NULL AND v_cli1 IS NOT NULL THEN
    -- Grupo EXCLUSIVO (v_gE) y horario distinto (09:00) para no chocar con
    -- ninguna otra reservacion sintetica: la corrida anterior fallo aqui con
    -- time_overlap porque reutilice v_gD a las 19:00.
    v_res := pg_temp.intenta(format($f$
      INSERT INTO public.reservations
        (id, event_id, group_id, client_id, event_date, event_time, address, total_price,
         status, payment_status, payout_status, currency_code, payment_mode, payment_provider)
      VALUES (%L, %L, %L, %L, %L, '09:00', 'Prueba 743 concierge', 1000,
              'confirmed','paid','held','MXN','full','stripe')
    $f$, v_rD, v_ev2, v_gE, v_cli1, v_hoy));
    PERFORM pg_temp.chk(v_res = 'OK', 'se crea la reservacion del concierge', v_res);

    IF v_res = 'OK' THEN
      -- ── PRUEBA CENTRAL: el flag de plataforma es el REQUISITO PRINCIPAL ─
      -- Un grupo con concierge_mode=false NUNCA debe recibir client_confirm,
      -- AUNQUE las tres guardas por reservacion esten todas en NULL.
      -- (El guard trg_00_guard_platform_columns deja pasar este UPDATE porque
      -- current_user = 'postgres' => v_backend = true. Un dueno de grupo
      -- autenticado NO podria hacerlo.)
      PERFORM pg_temp.sin_sesion();
      v_res := pg_temp.intenta(format(
        'UPDATE public.groups SET concierge_mode = false WHERE id = %L', v_gE));
      PERFORM pg_temp.chk(v_res = 'OK', 'se puede poner concierge_mode=false para la prueba', v_res);

      SELECT count(*) INTO v_n FROM public.reservations
       WHERE id = v_rD AND group_en_route_at IS NULL
         AND pin_validated_at IS NULL AND group_arrived_at IS NULL;
      PERFORM pg_temp.chk(v_n = 1,
        'la reservacion de control tiene las 3 guardas en NULL', v_n::text);

      PERFORM pg_temp.actua_como(v_cli1);
      v_j := public.client_confirm_provider_arrival(v_rD);
      PERFORM pg_temp.chk(v_j->>'error' = 'proveedor_no_concierge',
        'REQUISITO PRINCIPAL: concierge_mode=false se RECHAZA aunque las 3 guardas esten en NULL',
        v_j::text);
      PERFORM pg_temp.chk(
        (SELECT group_arrived_at IS NULL FROM public.reservations WHERE id = v_rD),
        'y no escribio ninguna llegada');

      -- Ahora se convierte en concierge administrado (el modelo real)
      PERFORM pg_temp.sin_sesion();
      v_res := pg_temp.intenta(format(
        'UPDATE public.groups SET concierge_mode = true WHERE id = %L', v_gE));
      IF v_res <> 'OK' THEN
        PERFORM pg_temp.chk(false, 'se puede poner concierge_mode=true para la prueba', v_res);
      ELSE
        -- El dueno sigue existiendo: concierge NO significa "sin owner_id".
        PERFORM pg_temp.chk(
          (SELECT owner_id IS NOT NULL FROM public.groups WHERE id = v_gE),
          'el concierge conserva owner_id (owner_id IS NULL quedo descartado)');
        -- cliente ajeno no puede
        PERFORM pg_temp.actua_como(v_cli2);
        v_j := public.client_confirm_provider_arrival(v_rD);
        PERFORM pg_temp.chk(v_j->>'error' = 'no_autorizado',
          'un cliente ajeno NO puede confirmar la llegada', v_j::text);

        -- sin sesion tampoco
        PERFORM pg_temp.sin_sesion();
        v_j := public.client_confirm_provider_arrival(v_rD);
        PERFORM pg_temp.chk(v_j->>'error' = 'no_autorizado',
          'sin sesion tampoco (fail-closed)', v_j::text);

        -- el cliente dueno SI
        PERFORM pg_temp.actua_como(v_cli1);
        v_j := public.client_confirm_provider_arrival(v_rD);
        PERFORM pg_temp.chk(COALESCE((v_j->>'ok')::boolean,false),
          'el cliente dueno confirma la llegada del concierge sin cuenta', v_j::text);

        -- arrival_verified tiene DEFAULT false: la expectativa correcta es
        -- que SIGA en false, no que sea NULL. Lo que importa es que el
        -- cliente NO la haya puesto en true: sigue siendo exclusiva de Admin.
        SELECT count(*) INTO v_n FROM public.reservations
         WHERE id = v_rD
           AND group_arrived_at IS NOT NULL
           AND arrival_evidence = 'client_confirm'
           AND arrival_confirmed_by = v_cli1
           AND arrival_gps_verified = false
           AND arrival_verified = false
           AND arrival_lat IS NULL AND arrival_lng IS NULL
           AND arrival_distance_m IS NULL;
        PERFORM pg_temp.chk(v_n = 1,
          'requisito 16: evidencia client_confirm, GPS=false, sin coordenadas inventadas, arrival_verified sigue false',
          v_n::text);

        -- Explicito y por separado, porque es la frontera con lo financiero:
        -- arrival_verified es el override de Admin y el cliente NO debe tocarlo.
        PERFORM pg_temp.chk(
          (SELECT arrival_verified IS FALSE FROM public.reservations WHERE id = v_rD),
          'arrival_verified permanece false: el cliente no puede dar la verificacion de Admin');

        -- Confirmar llegada NO mueve dinero
        PERFORM pg_temp.chk(
          (SELECT count(*) FROM public.wallet_transactions) = v_wtx,
          'confirmar la llegada del concierge NO movio dinero');
        PERFORM pg_temp.chk(
          (SELECT payout_status FROM public.reservations WHERE id = v_rD) = 'held',
          'y el payout sigue en held (el gate se abre, pero nada se libera aqui)');

        -- idempotente y no reversible por el cliente
        v_j := public.client_confirm_provider_arrival(v_rD);
        PERFORM pg_temp.chk(COALESCE((v_j->>'skipped')::boolean,false),
          'repetirlo es idempotente (skipped)', v_j::text);

        -- asiento autoritativo
        PERFORM pg_temp.chk(
          (SELECT count(*) FROM public.financial_audit_logs
            WHERE entity_id = v_rD AND action = 'arrival_marked_by_client'
              AND actor_id = v_cli1 AND actor_role = 'client' AND amount = 0) = 1,
          'quedo el asiento autoritativo en financial_audit_logs con actor real');

        -- ── El falso no_show queda evitado ────────────────────────────────
        -- Predicado exacto de mark_abandoned_reservations (cron cada 30 min):
        -- antes de confirmar, esta fila calificaba; despues, no.
        SELECT count(*) INTO v_n
          FROM public.reservations res
          LEFT JOIN public.quotes qte ON qte.id = res.quote_id
         WHERE res.id = v_rD
           AND res.status IN ('confirmed','accepted')
           AND res.payment_status IN ('paid','deposit_paid','fully_paid')
           AND res.group_arrived_at IS NULL;
        PERFORM pg_temp.chk(v_n = 0,
          'la llegada confirmada por el cliente SACA la fila del predicado de no_show_grupo',
          v_n::text);

        PERFORM pg_temp.chk(
          (SELECT payout_status FROM public.reservations WHERE id = v_rD) = 'held',
          'y el payout sigue en held: no se bloqueo ni se libero nada');

        -- ── PROTECCION POR RESERVACION: el proveedor esta operando en la app
        -- Guarda 1: ya compartio trayecto
        PERFORM pg_temp.intenta(format(
          $g$UPDATE public.reservations
                SET group_arrived_at = NULL, arrival_evidence = NULL,
                    arrival_confirmed_by = NULL, arrival_gps_verified = NULL,
                    group_en_route_at = now()
              WHERE id = %L$g$, v_rD));
        PERFORM pg_temp.actua_como(v_cli1);
        v_j := public.client_confirm_provider_arrival(v_rD);
        PERFORM pg_temp.chk(v_j->>'error' = 'proveedor_operando_en_app'
                            AND v_j->>'senal' = 'en_ruta',
          'concierge con group_en_route_at presente: el cliente queda RECHAZADO', v_j::text);
        PERFORM pg_temp.chk(
          (SELECT group_arrived_at IS NULL FROM public.reservations WHERE id = v_rD),
          'y no escribio llegada');

        -- Guarda 2: ya valido el PIN
        PERFORM pg_temp.intenta(format(
          $g$UPDATE public.reservations
                SET group_en_route_at = NULL, pin_validated_at = now()
              WHERE id = %L$g$, v_rD));
        v_j := public.client_confirm_provider_arrival(v_rD);
        PERFORM pg_temp.chk(v_j->>'error' = 'proveedor_operando_en_app'
                            AND v_j->>'senal' = 'pin_validado',
          'concierge con pin_validated_at presente: el cliente queda RECHAZADO', v_j::text);

        -- Sin señales propias vuelve a estar permitido
        PERFORM pg_temp.intenta(format(
          'UPDATE public.reservations SET pin_validated_at = NULL WHERE id = %L', v_rD));
        v_j := public.client_confirm_provider_arrival(v_rD);
        PERFORM pg_temp.chk(COALESCE((v_j->>'ok')::boolean,false),
          'sin actividad propia del proveedor, el cliente vuelve a poder confirmar', v_j::text);

        -- fuera de ventana
        v_res := pg_temp.intenta(format(
          'UPDATE public.reservations SET group_arrived_at = NULL, arrival_evidence = NULL, event_date = %L WHERE id = %L',
          v_hoy + 30, v_rD));
        IF v_res = 'OK' THEN
          v_j := public.client_confirm_provider_arrival(v_rD);
          PERFORM pg_temp.chk(v_j->>'error' = 'fuera_de_ventana',
            'un evento lejano queda fuera de ventana', v_j::text);
        END IF;
      END IF;
    END IF;
  END IF;

  -- ════════════════════════════════════════════════════════════════════════
  -- H. NADA FINANCIERO SE TOCO  (requisito 17)
  -- ════════════════════════════════════════════════════════════════════════
  PERFORM pg_temp.sin_sesion();

  FOR r IN SELECT * FROM (VALUES
      ('release_group_earnings_atomic', '5446941b2d5ed0526ae00b191ef00b52'),
      ('release_half_on_arrival',       '1da363cc946cfef3df34d88c0f1c9f68'),
      ('calculate_final_price',         '37e3c7bfc9844cc533f6340fed38e206'),
      ('start_event',                   '391570c4f26c2b473fb116586c903c5a'),
      ('complete_event',                '08f66e5791fd93f5c23552da932aa100'),
      ('mark_abandoned_reservations',   'f0b19e158e4069599874df38182b3dd6'),
      ('auto_finalize_stuck_events',    'a5a6c9537f84a0c6ac52445f8ca1bfb2'),
      ('auto_start_due_events',         '31169ad0dd3adc3e4dac9a4433971ffa'),
      ('reservation_group_if_owner',    '4eb78870e482b7d21d5530e75ef6ff36'),
      ('generate_unique_arrival_code',  '965feca27a889753e541195c104e7842'),
      ('trg_fn_set_arrival_code',       '55ed357f2ceaa26146e9c0ca2596bd72'),
      ('group_update_transit',          '2bf57a2e7d15cccf41e16730c5b05582')
    ) AS t(nombre, md5_esperado)
  LOOP
    SELECT md5(p.prosrc) INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname=r.nombre LIMIT 1;
    PERFORM pg_temp.chk(v_txt = r.md5_esperado, 'intacta: ' || r.nombre, COALESCE(v_txt,'(no existe)'));
  END LOOP;

  PERFORM pg_temp.chk((SELECT count(*) FROM public.wallet_transactions) = v_wtx,
    'requisito 17: NO se movio dinero (wallet_transactions)');
  PERFORM pg_temp.chk((SELECT count(*) FROM net.http_request_queue) = v_cola,
    'requisito 17: cero efectos externos (net.http_request_queue)');

  -- Los unicos asientos nuevos deben ser los de PIN y llegada por cliente.
  SELECT count(*) INTO v_n FROM public.financial_audit_logs
   WHERE created_at > now() - interval '5 minutes'
     AND action NOT IN ('pin_validated','arrival_marked_by_client');
  PERFORM pg_temp.chk(v_n = 0,
    'requisito 17: ningun asiento financiero inesperado', v_n::text);

  SELECT count(*) INTO v_n FROM public.financial_audit_logs
   WHERE created_at > now() - interval '5 minutes' AND amount <> 0;
  PERFORM pg_temp.chk(v_n = 0, 'requisito 17: todos los asientos nuevos tienen amount = 0', v_n::text);

  -- Canarios
  PERFORM pg_temp.chk(
    (SELECT count(*) FROM information_schema.role_table_grants
      WHERE table_schema='public' AND privilege_type='TRUNCATE'
        AND grantee IN ('anon','authenticated')) = 0,
    'canario C5: TRUNCATE anon/authenticated = 0');
  PERFORM pg_temp.chk(
    (SELECT count(*) FROM pg_class
      WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity) = 0,
    'canario C7: 0 tablas sin RLS');
END
$pruebas$;

-- ───────────────────────────────────────────────────────────────────────────
-- RESUMEN
-- ───────────────────────────────────────────────────────────────────────────
DO $resumen$
DECLARE
  v_total INT; v_pass INT; v_fail INT; v_det TEXT;
BEGIN
  SELECT count(*), count(*) FILTER (WHERE ok), count(*) FILTER (WHERE NOT ok)
    INTO v_total, v_pass, v_fail FROM _r;

  SELECT string_agg('  #' || n || ' ' || etiqueta || CASE WHEN detalle <> '' THEN '  [' || detalle || ']' ELSE '' END,
                    E'\n' ORDER BY n)
    INTO v_det FROM _r WHERE NOT ok;

  RAISE EXCEPTION E'\n═══ sql/743 — PRUEBAS DEL PIN PRIVADO ═══\nTOTAL %   PASS %   FAIL %\n%',
    v_total, v_pass, v_fail,
    COALESCE(E'\nFALLOS:\n' || v_det, E'\nTODO VERDE\n');
END
$resumen$;

ROLLBACK;
