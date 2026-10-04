-- ═══════════════════════════════════════════════════════════════════════════
-- sql/741 — PRUEBAS de sql/740 (columnas espejo de actor/evidencia)
-- ═══════════════════════════════════════════════════════════════════════════
-- Se ejecuta DESPUES de aplicar sql/740.
--
-- UNA transaccion que termina en ROLLBACK: no deja nada. Toda fila
-- sintetica que crea desaparece.
--
-- Reporta por RAISE EXCEPTION al final, asi que SALIR CON CODIGO 1 ES LO
-- NORMAL: el resumen viaja en el mensaje de la excepcion porque RAISE NOTICE
-- no sale por el CLI.
--
-- No usa datos reales para escribir: reutiliza ids de grupo/cliente que ya
-- existen solo para satisfacer las FK, y todo se revierte.
-- No mueve dinero. No llama a ninguna funcion financiera.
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

-- Intenta un DML y devuelve 'OK' o 'SQLSTATE | mensaje'. Sin esto, un
-- trigger inesperado aborta la prueba completa sin decir por que (leccion
-- de sql/737, que fallo tres veces por diagnosticar a ciegas).
CREATE FUNCTION pg_temp.intenta(p_sql text)
RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE || ' | ' || SQLERRM;
END $$;

DO $pruebas$
DECLARE
  v_n        INT;
  v_txt      TEXT;
  v_res      TEXT;
  v_grupo    UUID;
  v_cliente  UUID;
  v_rid      UUID := gen_random_uuid();
  v_wtx      BIGINT;
  v_fin      BIGINT;
  v_cola     BIGINT;
  r          RECORD;
BEGIN
  -- Linea base de efectos que NINGUNA prueba debe producir.
  SELECT count(*) INTO v_wtx  FROM public.wallet_transactions;
  SELECT count(*) INTO v_fin  FROM public.financial_audit_logs;
  SELECT count(*) INTO v_cola FROM net.http_request_queue;

  -- ════════════════════════════════════════════════════════════════════════
  -- BLOQUE 1 — ESQUEMA (no necesita datos)
  -- ════════════════════════════════════════════════════════════════════════
  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema='public' AND table_name='reservations'
     AND column_name IN ('arrival_evidence','arrival_confirmed_by',
                         'pin_validated_at','started_by','ended_by');
  PERFORM pg_temp.chk(v_n = 5, 'las 5 columnas existen', v_n::text || '/5');

  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema='public' AND table_name='reservations'
     AND column_name IN ('arrival_evidence','arrival_confirmed_by',
                         'pin_validated_at','started_by','ended_by')
     AND is_nullable='YES';
  PERFORM pg_temp.chk(v_n = 5, 'las 5 son NULLABLE', v_n::text || '/5');

  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema='public' AND table_name='reservations'
     AND column_name IN ('arrival_evidence','arrival_confirmed_by',
                         'pin_validated_at','started_by','ended_by')
     AND column_default IS NOT NULL;
  PERFORM pg_temp.chk(v_n = 0, 'ninguna tiene DEFAULT (no se reescribe ninguna fila)', v_n::text);

  FOR r IN SELECT * FROM (VALUES
      ('arrival_evidence','text'),
      ('arrival_confirmed_by','uuid'),
      ('pin_validated_at','timestamp with time zone'),
      ('started_by','uuid'),
      ('ended_by','uuid')) AS t(c, tipo)
  LOOP
    SELECT data_type INTO v_txt FROM information_schema.columns
     WHERE table_schema='public' AND table_name='reservations' AND column_name = r.c;
    PERFORM pg_temp.chk(v_txt = r.tipo, 'tipo de ' || r.c, COALESCE(v_txt,'(no existe)'));
  END LOOP;

  -- Las columnas preexistentes del historial siguen intactas
  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema='public' AND table_name='reservations'
     AND column_name IN ('group_arrived_at','group_en_route_at','arrival_verified',
                         'arrival_gps_verified','arrival_distance_m','event_started_at',
                         'event_ended_at','actual_duration_minutes','arrival_code');
  PERFORM pg_temp.chk(v_n = 9, 'las 9 columnas preexistentes del historial siguen ahi', v_n::text || '/9');

  -- ════════════════════════════════════════════════════════════════════════
  -- BLOQUE 2 — CHECK, FK y COMENTARIOS
  -- ════════════════════════════════════════════════════════════════════════
  SELECT pg_get_constraintdef(c.oid) INTO v_txt
    FROM pg_constraint c
   WHERE c.conrelid='public.reservations'::regclass AND c.conname='chk_res_arrival_evidence';
  PERFORM pg_temp.chk(v_txt IS NOT NULL, 'existe chk_res_arrival_evidence');
  PERFORM pg_temp.chk(COALESCE(v_txt,'') NOT LIKE '%provider_pin%',
    'el CHECK NO acepta provider_pin (el PIN no es evidencia de llegada)');

  SELECT count(*) INTO v_n
    FROM pg_constraint c
   WHERE c.conrelid='public.reservations'::regclass AND c.contype='f'
     AND c.conname IN ('fk_res_arrival_confirmed_by','fk_res_started_by','fk_res_ended_by')
     AND pg_get_constraintdef(c.oid) LIKE '%profiles(id)%';
  PERFORM pg_temp.chk(v_n = 3, 'las 3 FK apuntan a profiles(id)', v_n::text || '/3');

  SELECT count(*) INTO v_n
    FROM pg_constraint c
   WHERE c.conrelid='public.reservations'::regclass AND c.contype='f'
     AND c.conname IN ('fk_res_arrival_confirmed_by','fk_res_started_by','fk_res_ended_by')
     AND pg_get_constraintdef(c.oid) LIKE '%ON DELETE SET NULL%';
  PERFORM pg_temp.chk(v_n = 3, 'las 3 FK son ON DELETE SET NULL', v_n::text || '/3');

  SELECT count(*) INTO v_n
    FROM pg_attribute a
   WHERE a.attrelid='public.reservations'::regclass
     AND a.attname IN ('arrival_evidence','arrival_confirmed_by',
                       'pin_validated_at','started_by','ended_by')
     AND COALESCE(col_description('public.reservations'::regclass, a.attnum),'') LIKE '%ESPEJO%';
  PERFORM pg_temp.chk(v_n = 5, 'las 5 llevan comentario que dice ESPEJO', v_n::text || '/5');

  SELECT count(*) INTO v_n
    FROM pg_attribute a
   WHERE a.attrelid='public.reservations'::regclass
     AND a.attname IN ('arrival_evidence','arrival_confirmed_by',
                       'pin_validated_at','started_by','ended_by')
     AND COALESCE(col_description('public.reservations'::regclass, a.attnum),'')
         LIKE '%NO es evidencia de autorizacion%';
  PERFORM pg_temp.chk(v_n = 5, 'las 5 advierten que NO son evidencia de autorizacion', v_n::text || '/5');

  SELECT COALESCE(col_description('public.reservations'::regclass, a.attnum),'') INTO v_txt
    FROM pg_attribute a
   WHERE a.attrelid='public.reservations'::regclass AND a.attname='pin_validated_at';
  PERFORM pg_temp.chk(v_txt LIKE '%NO significa llegada%',
    'el comentario de pin_validated_at aclara que PIN != llegada');

  SELECT COALESCE(col_description('public.reservations'::regclass, a.attnum),'') INTO v_txt
    FROM pg_attribute a
   WHERE a.attrelid='public.reservations'::regclass AND a.attname='started_by';
  PERFORM pg_temp.chk(v_txt LIKE '%NULL%automatic%' OR v_txt LIKE '%NULL significa%',
    'el comentario de started_by documenta que NULL = automatico');

  -- ════════════════════════════════════════════════════════════════════════
  -- BLOQUE 3 — COMPORTAMIENTO con una reservacion sintetica
  -- ════════════════════════════════════════════════════════════════════════
  -- Se reutilizan ids existentes SOLO para satisfacer las FK. Todo se
  -- revierte al final. status='expired' a proposito: no esta en
  -- estados_que_ocupan(), asi que enforce_group_availability sale temprano,
  -- y no es 'rejected' ni 'completed', que disparan reembolso/reputacion.
  SELECT id INTO v_grupo   FROM public.groups   ORDER BY created_at LIMIT 1;
  SELECT id INTO v_cliente FROM public.profiles WHERE role='client' ORDER BY id LIMIT 1;

  IF v_grupo IS NULL OR v_cliente IS NULL THEN
    PERFORM pg_temp.chk(false, 'hay un grupo y un cliente para las pruebas de comportamiento',
      'grupo=' || COALESCE(v_grupo::text,'NULL') || ' cliente=' || COALESCE(v_cliente::text,'NULL'));
  ELSE
    v_res := pg_temp.intenta(format($f$
      INSERT INTO public.reservations
        (id, group_id, client_id, event_date, event_time, address, total_price,
         status, payment_status, payout_status, currency_code, payment_mode, payment_provider)
      VALUES (%L, %L, %L, (CURRENT_DATE + 400), '18:00', 'Prueba 741 — sin direccion real', 1000,
              'expired', 'unpaid', 'held', 'MXN', 'full', 'stripe')
    $f$, v_rid, v_grupo, v_cliente));
    PERFORM pg_temp.chk(v_res = 'OK', 'se puede crear la reservacion sintetica', v_res);

    IF v_res = 'OK' THEN
      -- ── El CHECK acepta los 3 valores validos y NULL ──────────────────
      FOR r IN SELECT * FROM (VALUES ('group_confirm'),('client_confirm'),('admin')) AS t(v)
      LOOP
        v_res := pg_temp.intenta(format(
          'UPDATE public.reservations SET arrival_evidence = %L WHERE id = %L', r.v, v_rid));
        PERFORM pg_temp.chk(v_res = 'OK', 'el CHECK acepta ' || r.v, v_res);
      END LOOP;

      v_res := pg_temp.intenta(format(
        'UPDATE public.reservations SET arrival_evidence = NULL WHERE id = %L', v_rid));
      PERFORM pg_temp.chk(v_res = 'OK', 'el CHECK acepta NULL (origen no determinable)', v_res);

      -- ── El CHECK rechaza lo que no esta en la lista ────────────────────
      v_res := pg_temp.intenta(format(
        'UPDATE public.reservations SET arrival_evidence = %L WHERE id = %L', 'provider_pin', v_rid));
      PERFORM pg_temp.chk(v_res LIKE '23514%', 'el CHECK RECHAZA provider_pin', v_res);

      v_res := pg_temp.intenta(format(
        'UPDATE public.reservations SET arrival_evidence = %L WHERE id = %L', 'cualquier_cosa', v_rid));
      PERFORM pg_temp.chk(v_res LIKE '23514%', 'el CHECK RECHAZA un valor arbitrario', v_res);

      v_res := pg_temp.intenta(format(
        'UPDATE public.reservations SET arrival_evidence = %L WHERE id = %L', 'GROUP_CONFIRM', v_rid));
      PERFORM pg_temp.chk(v_res LIKE '23514%', 'el CHECK es sensible a mayusculas (lista cerrada real)', v_res);

      -- ── Las FK rechazan un actor inexistente ───────────────────────────
      v_res := pg_temp.intenta(format(
        'UPDATE public.reservations SET arrival_confirmed_by = %L WHERE id = %L',
        gen_random_uuid(), v_rid));
      PERFORM pg_temp.chk(v_res LIKE '23503%', 'la FK rechaza un arrival_confirmed_by inexistente', v_res);

      v_res := pg_temp.intenta(format(
        'UPDATE public.reservations SET started_by = %L WHERE id = %L', gen_random_uuid(), v_rid));
      PERFORM pg_temp.chk(v_res LIKE '23503%', 'la FK rechaza un started_by inexistente', v_res);

      -- ── Y aceptan un actor real ────────────────────────────────────────
      v_res := pg_temp.intenta(format(
        'UPDATE public.reservations SET arrival_confirmed_by = %L, started_by = %L, ended_by = %L WHERE id = %L',
        v_cliente, v_cliente, v_cliente, v_rid));
      PERFORM pg_temp.chk(v_res = 'OK', 'las 3 FK aceptan un perfil existente', v_res);

      -- ── pin_validated_at es INDEPENDIENTE de la llegada ────────────────
      v_res := pg_temp.intenta(format(
        'UPDATE public.reservations SET pin_validated_at = now() WHERE id = %L', v_rid));
      PERFORM pg_temp.chk(v_res = 'OK', 'pin_validated_at acepta un timestamp', v_res);

      SELECT count(*) INTO v_n FROM public.reservations
       WHERE id = v_rid AND pin_validated_at IS NOT NULL AND group_arrived_at IS NULL;
      PERFORM pg_temp.chk(v_n = 1,
        'escribir pin_validated_at NO escribe group_arrived_at (hechos separados)', v_n::text);

      -- ── started_by/ended_by en NULL = automatico, y es un estado valido ─
      v_res := pg_temp.intenta(format(
        'UPDATE public.reservations SET started_by = NULL, ended_by = NULL WHERE id = %L', v_rid));
      PERFORM pg_temp.chk(v_res = 'OK', 'started_by/ended_by admiten NULL (= inicio/fin automatico)', v_res);

      -- ── El gate financiero sigue cerrado para esta fila ────────────────
      SELECT count(*) INTO v_n FROM public.reservations
       WHERE id = v_rid
         AND NOT (group_arrived_at IS NOT NULL OR COALESCE(arrival_verified, false));
      PERFORM pg_temp.chk(v_n = 1,
        'con llegada sin registrar, el gate de pago sigue cerrado aunque el PIN este validado', v_n::text);
    END IF;
  END IF;

  -- ════════════════════════════════════════════════════════════════════════
  -- BLOQUE 4 — NADA MAS CAMBIO
  -- ════════════════════════════════════════════════════════════════════════
  FOR r IN SELECT * FROM (VALUES
      ('release_group_earnings_atomic', '5446941b2d5ed0526ae00b191ef00b52'),
      ('release_half_on_arrival',       '1da363cc946cfef3df34d88c0f1c9f68'),
      ('calculate_final_price',         '37e3c7bfc9844cc533f6340fed38e206'),
      ('start_event',                   '391570c4f26c2b473fb116586c903c5a'),
      ('complete_event',                '08f66e5791fd93f5c23552da932aa100'),
      ('client_confirm_event_complete', 'e44098f6d21a11ab9801d00d87881d53'),
      ('mark_abandoned_reservations',   'f0b19e158e4069599874df38182b3dd6'),
      ('auto_finalize_stuck_events',    'a5a6c9537f84a0c6ac52445f8ca1bfb2'),
      ('auto_start_due_events',         '31169ad0dd3adc3e4dac9a4433971ffa'),
      ('generate_unique_arrival_code',  '965feca27a889753e541195c104e7842'),
      ('trg_fn_set_arrival_code',       '55ed357f2ceaa26146e9c0ca2596bd72'),
      ('group_update_transit',          '2bf57a2e7d15cccf41e16730c5b05582'),
      ('block_payout_on_cancel',        '37d072de7744fb608794715f0174e411'),
      ('group_confirm_arrival',         '9815a981e6ee1ddac507b3a610679f24')
    ) AS t(nombre, md5_esperado)
  LOOP
    SELECT md5(p.prosrc) INTO v_txt
      FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname=r.nombre LIMIT 1;
    PERFORM pg_temp.chk(v_txt = r.md5_esperado, 'intacta: ' || r.nombre, COALESCE(v_txt,'(no existe)'));
  END LOOP;

  PERFORM pg_temp.chk(
    (SELECT relrowsecurity FROM pg_class WHERE oid='public.reservations'::regclass),
    'reservations conserva RLS');

  SELECT count(*) INTO v_n
    FROM information_schema.role_table_grants
   WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated');
  PERFORM pg_temp.chk(v_n = 0, 'canario C5: TRUNCATE anon/authenticated = 0', v_n::text);

  SELECT count(*) INTO v_n
    FROM pg_class WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity;
  PERFORM pg_temp.chk(v_n = 0, 'canario C7: 0 tablas sin RLS', v_n::text);

  -- financial_audit_logs sigue sin politica de INSERT: es el registro
  -- autoritativo precisamente porque authenticated no puede escribirlo.
  SELECT count(*) INTO v_n FROM pg_policy
   WHERE polrelid='public.financial_audit_logs'::regclass AND polcmd IN ('a','*');
  PERFORM pg_temp.chk(v_n = 0,
    'financial_audit_logs sigue SIN politica de INSERT (solo SECDEF escribe)', v_n::text);

  -- ════════════════════════════════════════════════════════════════════════
  -- BLOQUE 5 — CERO EFECTOS
  -- ════════════════════════════════════════════════════════════════════════
  PERFORM pg_temp.chk((SELECT count(*) FROM public.wallet_transactions) = v_wtx,
    'no se movio dinero (wallet_transactions)');
  PERFORM pg_temp.chk((SELECT count(*) FROM public.financial_audit_logs) = v_fin,
    'no se escribio ningun asiento financiero');
  PERFORM pg_temp.chk((SELECT count(*) FROM net.http_request_queue) = v_cola,
    'cero efectos externos (net.http_request_queue)');
END
$pruebas$;

-- ───────────────────────────────────────────────────────────────────────────
-- RESUMEN
-- ───────────────────────────────────────────────────────────────────────────
DO $resumen$
DECLARE
  v_total INT;
  v_pass  INT;
  v_fail  INT;
  v_det   TEXT;
BEGIN
  SELECT count(*), count(*) FILTER (WHERE ok), count(*) FILTER (WHERE NOT ok)
    INTO v_total, v_pass, v_fail FROM _r;

  SELECT string_agg('  #' || n || ' ' || etiqueta || CASE WHEN detalle <> '' THEN '  [' || detalle || ']' ELSE '' END,
                    E'\n' ORDER BY n)
    INTO v_det FROM _r WHERE NOT ok;

  RAISE EXCEPTION E'\n═══ sql/741 — PRUEBAS DE sql/740 ═══\nTOTAL %   PASS %   FAIL %\n%',
    v_total, v_pass, v_fail,
    COALESCE(E'\nFALLOS:\n' || v_det, E'\nTODO VERDE\n');
END
$resumen$;

ROLLBACK;
