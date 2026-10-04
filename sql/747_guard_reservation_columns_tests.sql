-- ═══════════════════════════════════════════════════════════════════════════
-- sql/747 — PRUEBAS de sql/746 (2C: guard de columnas de reservations)
-- ═══════════════════════════════════════════════════════════════════════════
-- Se ejecuta DESPUES de aplicar sql/746.
--
-- UNA transaccion que termina en ROLLBACK. No deja nada.
-- Reporta por RAISE EXCEPTION: SALIR CON CODIGO 1 ES LO NORMAL.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- COMO SE PRUEBA DE VERDAD EL GUARD
-- ─────────────────────────────────────────────────────────────────────────────
--   El bypass de backend del guard es
--     v_jwt_role IN ('service_role','') OR current_user IN ('postgres',...)
--   asi que ejecutando como postgres el guard SIEMPRE cede. Para probar que
--   bloquea hay que cambiar de rol de verdad: SET LOCAL ROLE authenticated
--   mas request.jwt.claims con el sub del actor.
--
--   CUIDADO DELIBERADO: mientras el rol esta cambiado NO se llama a ninguna
--   funcion de pg_temp. El acceso al esquema temporal se evalua con
--   current_user, y un fallo de USAGE sobre pg_temp tambien devuelve 42501:
--   usar un helper ahi haria que la asercion pasara por el motivo equivocado.
--   Por eso cada intento va INLINE con su propio bloque EXCEPTION dentro del
--   DO, y la asercion se registra DESPUES de RESET ROLE.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- DINAMICO vs ESTATICO
-- ─────────────────────────────────────────────────────────────────────────────
--   DINAMICO (dentro del ROLLBACK, sobre filas sinteticas): matriz negativa
--   completa, combinaciones, INSERT directo, break_type, updated_at, cascada
--   real de extra_hours, llegada por RPC, PIN, concierge, y los bypass de
--   admin, admin_ops y service_role.
--
--   ESTATICO/ESTRUCTURAL: todo lo que pueda mover dinero o producir efectos
--   externos — release_group_earnings_atomic, payouts, Stripe/Conekta,
--   charge-remaining. Para esas la prueba es que son SECURITY DEFINER
--   propiedad de postgres (por tanto toman el bypass por construccion) mas
--   sus anclas md5 y su ACL. NO se ejecuta dinero real ni se simula una
--   liberacion de pago para llamarla prueba funcional.
--
-- NO se insertan perfiles (profiles.id tiene FK a auth.users): se reutilizan
-- perfiles y grupos existentes solo para satisfacer las FK.
-- NO se toca extra_hours (solo se ejercita su flujo legitimo).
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

DO $pruebas$
DECLARE
  v_n      INT;
  v_txt    TEXT;
  v_res    TEXT;
  v_j      JSONB;
  v_snap   JSONB;
  v_cli    UUID;
  v_g      UUID;
  v_own    UUID;
  v_adm    UUID;
  v_ops    UUID;
  v_ev     UUID := gen_random_uuid();
  v_rid    UUID := gen_random_uuid();
  v_rid2   UUID := gen_random_uuid();
  v_hoy    DATE := (now() AT TIME ZONE 'America/Mexico_City')::date;
  v_wtx    BIGINT;
  v_cola   BIGINT;
  v_actor  TEXT;
  v_uid    UUID;
  r        RECORD;
  a        RECORD;
BEGIN
  SELECT count(*) INTO v_wtx  FROM public.wallet_transactions;
  SELECT count(*) INTO v_cola FROM net.http_request_queue;

  -- ════════════════════════════════════════════════════════════════════════
  -- A. EL GUARD EXISTE Y ESTA PRIMERO  (requisito de seguridad)
  -- ════════════════════════════════════════════════════════════════════════
  PERFORM pg_temp.chk(
    EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='public.reservations'::regclass
             AND tgname='_00_guard_reservation_columns' AND NOT tgisinternal),
    'existe el trigger _00_guard_reservation_columns');

  SELECT min(t.tgname COLLATE "default") INTO v_txt
    FROM pg_trigger t WHERE t.tgrelid='public.reservations'::regclass
     AND NOT t.tgisinternal AND (t.tgtype & 2) <> 0;
  PERFORM pg_temp.chk(v_txt = '_00_guard_reservation_columns',
    'ORDEN: el guard es el PRIMER BEFORE de reservations', COALESCE(v_txt,'(ninguno)'));

  -- antes de cada trigger que muta NEW
  SELECT string_agg(t.tgname, ', ' ORDER BY t.tgname) INTO v_txt
    FROM pg_trigger t JOIN pg_proc p ON p.oid=t.tgfoid
   WHERE t.tgrelid='public.reservations'::regclass AND NOT t.tgisinternal
     AND (t.tgtype & 2) <> 0 AND t.tgname <> '_00_guard_reservation_columns'
     AND p.prosrc ~ 'NEW\.[a-z_]+\s*:?='
     AND NOT ('_00_guard_reservation_columns' COLLATE "default" < t.tgname COLLATE "default");
  PERFORM pg_temp.chk(v_txt IS NULL,
    'ORDEN: el guard va antes de TODOS los triggers que mutan NEW', COALESCE(v_txt,'(ninguno despues)'));

  PERFORM pg_temp.chk(
    (SELECT count(*) FROM pg_trigger t WHERE t.tgrelid='public.reservations'::regclass
      AND NOT t.tgisinternal AND (t.tgtype & 2) <> 0) = 15,
    'hay 15 BEFORE triggers (los 14 previos + el guard)');

  PERFORM pg_temp.chk(
    NOT (SELECT p.prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
          WHERE n.nspname='public' AND p.proname='guard_reservation_columns'),
    'el guard es SECURITY INVOKER (como DEFINER nacería muerto)');

  SELECT p.prosrc INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='guard_reservation_columns';
  PERFORM pg_temp.chk(v_txt LIKE '%ARRAY[''break_type'', ''updated_at'']%',
    'la allowlist es exactamente break_type + updated_at');
  PERFORM pg_temp.chk(v_txt NOT LIKE '%set_config%' AND v_txt NOT LIKE '%current_setting%',
    'el guard NO usa GUC ni bandera de sesion');

  -- ════════════════════════════════════════════════════════════════════════
  -- B. DATOS SINTETICOS
  -- ════════════════════════════════════════════════════════════════════════
  SELECT id INTO v_cli FROM public.profiles WHERE role='client' ORDER BY id LIMIT 1;
  SELECT id, owner_id INTO v_g, v_own FROM public.groups WHERE owner_id IS NOT NULL ORDER BY id LIMIT 1;
  SELECT id INTO v_adm FROM public.profiles WHERE role='admin' ORDER BY id LIMIT 1;
  SELECT id INTO v_ops FROM public.profiles WHERE role='admin_ops' ORDER BY id LIMIT 1;

  IF v_cli IS NULL OR v_g IS NULL OR v_own IS NULL THEN
    PERFORM pg_temp.chk(false, 'hay cliente y grupo con dueno',
      format('cli=%s g=%s own=%s', v_cli, v_g, v_own));
  ELSE
    v_res := pg_temp.intenta(format($f$
      INSERT INTO public.events (id, client_id, event_date, event_time, address)
      VALUES (%L, %L, %L, '16:00', 'Prueba 747')
    $f$, v_ev, v_cli, v_hoy));
    PERFORM pg_temp.chk(v_res = 'OK', 'se crea el evento sintetico', v_res);

    -- La reservacion se crea como postgres: el guard cede por backend, que es
    -- justamente el comportamiento que las rutas SECDEF necesitan.
    v_res := pg_temp.intenta(format($f$
      INSERT INTO public.reservations
        (id, event_id, group_id, client_id, event_date, event_time, address, total_price,
         status, payment_status, payout_status, currency_code, payment_mode, payment_provider,
         break_type, hours_count)
      VALUES (%L, %L, %L, %L, %L, '16:00', 'Prueba 747', 1000,
              'confirmed','paid','held','MXN','full','stripe','B', 3)
    $f$, v_rid, v_ev, v_g, v_cli, v_hoy));
    PERFORM pg_temp.chk(v_res = 'OK',
      'POSITIVA: como backend (postgres) el INSERT pasa — las rutas SECDEF no se rompen', v_res);

    IF v_res = 'OK' THEN
      -- Instantanea de la fila completa: tras cada intento prohibido debe
      -- quedar identica (OLD intacto).
      SELECT to_jsonb(x) INTO v_snap FROM (SELECT * FROM public.reservations WHERE id = v_rid) x;

      -- ══════════════════════════════════════════════════════════════════
      -- C. MATRIZ NEGATIVA: 24 columnas x 2 actores
      --    por intento: (1) error 42501  (2) OLD intacto
      -- ══════════════════════════════════════════════════════════════════
      FOR a IN SELECT * FROM (VALUES
          ('cliente',  'cli'),
          ('proveedor','own')) AS t(nombre, quien)
      LOOP
        v_actor := a.nombre;
        v_uid   := CASE WHEN a.quien = 'cli' THEN v_cli ELSE v_own END;

        FOR r IN SELECT * FROM (VALUES
            ('group_arrived_at',       'now()'),
            ('arrival_verified',       'true'),
            ('arrival_gps_verified',   'true'),
            ('arrival_evidence',       '''admin'''),
            ('arrival_confirmed_by',   quote_literal(v_cli) || '::uuid'),
            ('pin_validated_at',       'now()'),
            ('started_by',             quote_literal(v_cli) || '::uuid'),
            ('ended_by',               quote_literal(v_cli) || '::uuid'),
            ('event_started_at',       'now()'),
            ('event_ended_at',         'now()'),
            ('actual_duration_minutes','180'),
            ('hours_count',            '99'),
            ('status',                 '''completed'''),
            ('cancelled_at',           'now()'),
            ('payout_status',          '''released'''),
            ('payment_status',         '''fully_paid'''),
            ('total_price',            '999999'),
            ('base_price',             '999999'),
            ('group_earnings',         '999999'),
            ('platform_commission',    '0'),
            ('commission_rate_applied','0'),
            ('released_at',            'now()'),
            ('released_by',            quote_literal(v_cli) || '::uuid'),
            ('deposit_transfer_id',    '''tr_falso'''),
            ('final_transfer_id',      '''tr_falso'''),
            ('referral_transfer_id',   '''tr_falso'''),
            ('arrival_code',           '''9999'''),
            ('service_done_code',      '''9999'''),
            ('arrival_lat',            '19.4'),
            ('arrival_distance_m',     '0'),
            ('client_confirmed_complete','true'),
            ('wallet_distributed',     'true')
          ) AS t(col, val)
        LOOP
          PERFORM set_config('request.jwt.claims',
            json_build_object('sub', v_uid::text, 'role', 'authenticated')::text, true);
          EXECUTE 'SET LOCAL ROLE authenticated';
          BEGIN
            EXECUTE format('UPDATE public.reservations SET %I = %s WHERE id = %L',
                           r.col, r.val, v_rid);
            v_res := 'SIN ERROR (NO BLOQUEO)';
          EXCEPTION WHEN OTHERS THEN
            v_res := SQLSTATE || ' | ' || left(SQLERRM, 90);
          END;
          EXECUTE 'RESET ROLE';

          PERFORM pg_temp.chk(v_res LIKE '42501%',
            format('NEG %s: %s rechazada con 42501', v_actor, r.col), v_res);
          PERFORM pg_temp.chk(
            (SELECT to_jsonb(x) FROM (SELECT * FROM public.reservations WHERE id = v_rid) x) = v_snap,
            format('NEG %s: %s dejo OLD intacto', v_actor, r.col));
        END LOOP;
      END LOOP;

      -- ══════════════════════════════════════════════════════════════════
      -- D. COMBINACIONES: una columna permitida NO sirve para colar otra
      -- ══════════════════════════════════════════════════════════════════
      FOR r IN SELECT * FROM (VALUES
          ('break_type + payout_status',
           'break_type = ''A'', payout_status = ''released'''),
          ('updated_at + group_arrived_at',
           'updated_at = now(), group_arrived_at = now()'),
          ('break_type + updated_at + arrival_verified',
           'break_type = ''A'', updated_at = now(), arrival_verified = true')
        ) AS t(etiqueta, sets)
      LOOP
        PERFORM set_config('request.jwt.claims',
          json_build_object('sub', v_own::text, 'role', 'authenticated')::text, true);
        EXECUTE 'SET LOCAL ROLE authenticated';
        BEGIN
          EXECUTE format('UPDATE public.reservations SET %s WHERE id = %L', r.sets, v_rid);
          v_res := 'SIN ERROR (NO BLOQUEO)';
        EXCEPTION WHEN OTHERS THEN
          v_res := SQLSTATE || ' | ' || left(SQLERRM, 90);
        END;
        EXECUTE 'RESET ROLE';

        PERFORM pg_temp.chk(v_res LIKE '42501%',
          format('COMBO rechazado por completo: %s', r.etiqueta), v_res);
        PERFORM pg_temp.chk(
          (SELECT to_jsonb(x) FROM (SELECT * FROM public.reservations WHERE id = v_rid) x) = v_snap,
          format('COMBO %s: la fila quedo intacta (ni la permitida se aplico)', r.etiqueta));
      END LOOP;

      -- ══════════════════════════════════════════════════════════════════
      -- E. INSERT DIRECTO NEGATIVO
      -- ══════════════════════════════════════════════════════════════════
      SELECT count(*) INTO v_n FROM public.reservations;
      FOR a IN SELECT * FROM (VALUES ('cliente','cli'), ('proveedor','own')) AS t(nombre, quien)
      LOOP
        v_actor := a.nombre;
        v_uid   := CASE WHEN a.quien = 'cli' THEN v_cli ELSE v_own END;
        PERFORM set_config('request.jwt.claims',
          json_build_object('sub', v_uid::text, 'role', 'authenticated')::text, true);
        EXECUTE 'SET LOCAL ROLE authenticated';
        BEGIN
          EXECUTE format($q$
            INSERT INTO public.reservations
              (id, group_id, client_id, event_date, event_time, address, total_price,
               status, payment_status, payout_status, currency_code, payment_mode, payment_provider,
               group_arrived_at, arrival_verified, event_started_at, event_ended_at)
            VALUES (%L, %L, %L, %L, '16:00', 'INSERT forjado 747', 1,
                    'completed','fully_paid','held','MXN','full','stripe',
                    now(), true, now(), now())
          $q$, gen_random_uuid(), v_g, v_cli, v_hoy);
          v_res := 'SIN ERROR (NO BLOQUEO)';
        EXCEPTION WHEN OTHERS THEN
          v_res := SQLSTATE || ' | ' || left(SQLERRM, 90);
        END;
        EXECUTE 'RESET ROLE';

        PERFORM pg_temp.chk(v_res LIKE '42501%',
          format('NEG %s: INSERT directo forjando pago+llegada rechazado con 42501', v_actor), v_res);
      END LOOP;
      PERFORM pg_temp.chk((SELECT count(*) FROM public.reservations) = v_n,
        'los INSERT rechazados NO dejaron residuo: el conteo no cambio');

      -- ══════════════════════════════════════════════════════════════════
      -- F. POSITIVAS: la allowlist funciona
      -- ══════════════════════════════════════════════════════════════════
      PERFORM set_config('request.jwt.claims',
        json_build_object('sub', v_own::text, 'role', 'authenticated')::text, true);

      EXECUTE 'SET LOCAL ROLE authenticated';
      BEGIN
        UPDATE public.reservations SET break_type = 'A' WHERE id = v_rid;
        v_res := 'OK';
      EXCEPTION WHEN OTHERS THEN v_res := SQLSTATE || ' | ' || left(SQLERRM,90); END;
      EXECUTE 'RESET ROLE';
      PERFORM pg_temp.chk(v_res = 'OK', 'POS: UPDATE directo de solo break_type pasa', v_res);
      PERFORM pg_temp.chk(
        (SELECT break_type FROM public.reservations WHERE id = v_rid) = 'A',
        'POS: break_type se aplico de verdad');

      EXECUTE 'SET LOCAL ROLE authenticated';
      BEGIN
        UPDATE public.reservations SET updated_at = now() WHERE id = v_rid;
        v_res := 'OK';
      EXCEPTION WHEN OTHERS THEN v_res := SQLSTATE || ' | ' || left(SQLERRM,90); END;
      EXECUTE 'RESET ROLE';
      PERFORM pg_temp.chk(v_res = 'OK', 'POS: UPDATE directo de solo updated_at pasa', v_res);

      EXECUTE 'SET LOCAL ROLE authenticated';
      BEGIN
        UPDATE public.reservations SET break_type = 'B', updated_at = now() WHERE id = v_rid;
        v_res := 'OK';
      EXCEPTION WHEN OTHERS THEN v_res := SQLSTATE || ' | ' || left(SQLERRM,90); END;
      EXECUTE 'RESET ROLE';
      PERFORM pg_temp.chk(v_res = 'OK', 'POS: las dos permitidas juntas pasan', v_res);

      -- ══════════════════════════════════════════════════════════════════
      -- G. CASCADA REAL DE extra_hours (la razon de updated_at)
      --    extra_hours -> trg_recompute_range_on_extra ->
      --    recompute_range_on_extra (NO SECDEF) -> reservations.updated_at
      -- ══════════════════════════════════════════════════════════════════
      PERFORM pg_temp.chk(
        NOT (SELECT p.prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
              WHERE n.nspname='public' AND p.proname='recompute_range_on_extra'),
        'recompute_range_on_extra sigue siendo NO-SECDEF (corre con el rol del llamador)');

      PERFORM set_config('request.jwt.claims',
        json_build_object('sub', v_own::text, 'role', 'authenticated')::text, true);
      EXECUTE 'SET LOCAL ROLE authenticated';
      BEGIN
        -- Datos sinteticos con la MISMA forma que el INSERT real de la app en
        -- la ruta del grupo (src/screens/group/ExtraHoursScreen.tsx:119), que
        -- es el actor de esta prueba:
        --   total_extra_cost  = groupNeto * 1.20   -> 100.00 * 1.20 = 120.00
        --   price_per_hour    = ROUND(total/hours) -> ROUND(120/1,2) = 120.00
        --   group_extra_earnings = groupNeto       -> 100.00
        --   platform_commission  = total - groupNeto -> 20.00
        -- Invariante que si importa y que se cumple:
        --   platform_commission + group_extra_earnings = total_extra_cost
        -- Tipos: hours_added numeric(3,1); los otros cuatro numeric(10,2).
        -- No hay CHECK sobre ninguno de los cinco.
        -- NOTA: estos valores NO toman partido en la deuda de los dos
        -- regimenes de comision de horas extra (3% en
        -- request_extra_hours_client vs la inversion /1.20 de la ruta del
        -- grupo). Solo replican la ruta que esta prueba ejercita. Esa deuda
        -- queda fuera de alcance y no se toca.
        EXECUTE format($q$
          INSERT INTO public.extra_hours
            (reservation_id, hours_added, price_per_hour, total_extra_cost,
             platform_commission, group_extra_earnings, status, is_cash_payment)
          VALUES (%L, 1.0, 120.00, 120.00, 20.00, 100.00, 'pending', false)
        $q$, v_rid);
        v_res := 'OK';
      EXCEPTION WHEN OTHERS THEN
        v_res := SQLSTATE || ' | ' || left(SQLERRM, 120);
      END;
      EXECUTE 'RESET ROLE';
      PERFORM pg_temp.chk(v_res = 'OK',
        'POS: la cascada extra_hours -> reservations.updated_at NO se rompe', v_res);

      -- ══════════════════════════════════════════════════════════════════
      -- H. BYPASS: service_role, admin, admin_ops
      -- ══════════════════════════════════════════════════════════════════
      EXECUTE 'SET LOCAL ROLE service_role';
      BEGIN
        UPDATE public.reservations SET payout_status = 'held', status = 'confirmed'
         WHERE id = v_rid;
        v_res := 'OK';
      EXCEPTION WHEN OTHERS THEN v_res := SQLSTATE || ' | ' || left(SQLERRM,90); END;
      EXECUTE 'RESET ROLE';
      PERFORM pg_temp.chk(v_res = 'OK',
        'BYPASS service_role: puede escribir columnas protegidas', v_res);

      IF v_adm IS NOT NULL THEN
        PERFORM set_config('request.jwt.claims',
          json_build_object('sub', v_adm::text, 'role', 'authenticated')::text, true);
        EXECUTE 'SET LOCAL ROLE authenticated';
        BEGIN
          UPDATE public.reservations SET arrival_verified = false WHERE id = v_rid;
          v_res := 'OK';
        EXCEPTION WHEN OTHERS THEN v_res := SQLSTATE || ' | ' || left(SQLERRM,90); END;
        EXECUTE 'RESET ROLE';
        PERFORM pg_temp.chk(v_res = 'OK',
          'BYPASS admin (TEMPORAL por compatibilidad): puede escribir protegidas', v_res);
      ELSE
        PERFORM pg_temp.chk(true, 'BYPASS admin: omitido, no hay perfil admin', '(skip)');
      END IF;

      IF v_ops IS NOT NULL THEN
        PERFORM set_config('request.jwt.claims',
          json_build_object('sub', v_ops::text, 'role', 'authenticated')::text, true);
        EXECUTE 'SET LOCAL ROLE authenticated';
        BEGIN
          UPDATE public.reservations SET arrival_verified = false WHERE id = v_rid;
          v_res := 'OK';
        EXCEPTION WHEN OTHERS THEN v_res := SQLSTATE || ' | ' || left(SQLERRM,90); END;
        EXECUTE 'RESET ROLE';
        PERFORM pg_temp.chk(v_res = 'OK',
          'BYPASS admin_ops (TEMPORAL): puede escribir protegidas', v_res);
      ELSE
        PERFORM pg_temp.chk(true, 'BYPASS admin_ops: omitido, no hay perfil admin_ops', '(skip)');
      END IF;

      PERFORM set_config('request.jwt.claims', '', true);

      -- ══════════════════════════════════════════════════════════════════
      -- I. RPC DE Fase A siguen funcionando (dinamico y seguro)
      -- ══════════════════════════════════════════════════════════════════
      -- Llegada: el evento no tiene coordenadas, asi que la primitiva marca
      -- arrival_gps_verified=false y no mueve dinero.
      PERFORM set_config('request.jwt.claims',
        json_build_object('sub', v_own::text, 'role', 'authenticated')::text, true);
      v_j := public.group_confirm_arrival(v_rid, NULL, NULL);
      PERFORM pg_temp.chk(v_j ? 'ok',
        'POS: group_confirm_arrival sigue respondiendo (bypass por SECDEF)', v_j::text);
      PERFORM pg_temp.chk(
        (SELECT group_arrived_at IS NOT NULL FROM public.reservations WHERE id = v_rid)
        OR (v_j->>'ok')::boolean IS NOT TRUE,
        'POS: si acepto la llegada, la escribio por la RPC (no por UPDATE directo)');

      -- PIN
      v_j := public.client_get_event_pin(v_ev);
      PERFORM pg_temp.chk((v_j->>'ok')::boolean IS NOT TRUE,
        'el proveedor sigue sin poder leer el PIN', v_j::text);
      PERFORM set_config('request.jwt.claims',
        json_build_object('sub', v_cli::text, 'role', 'authenticated')::text, true);
      v_j := public.client_get_event_pin(v_ev);
      PERFORM pg_temp.chk(COALESCE((v_j->>'ok')::boolean,false),
        'POS: el cliente sigue obteniendo el PIN del evento', v_j::text);
      v_txt := v_j->>'pin';

      PERFORM set_config('request.jwt.claims',
        json_build_object('sub', v_own::text, 'role', 'authenticated')::text, true);
      v_j := public.group_validate_start_code(v_rid, v_txt);
      PERFORM pg_temp.chk(COALESCE((v_j->>'ok')::boolean,false),
        'POS: validar el PIN sigue funcionando y escribe pin_validated_at', v_j::text);
      PERFORM pg_temp.chk(
        (SELECT pin_validated_at IS NOT NULL FROM public.reservations WHERE id = v_rid),
        'POS: pin_validated_at lo escribio la RPC, no un UPDATE directo');

      -- Inicio por RPC
      v_res := pg_temp.intenta(format('SELECT public.start_event(%L, ''B'', 150)', v_rid));
      PERFORM pg_temp.chk(v_res = 'OK', 'POS: start_event sigue funcionando', v_res);

      PERFORM set_config('request.jwt.claims', '', true);
    END IF;
  END IF;

  -- ════════════════════════════════════════════════════════════════════════
  -- J. ESTRUCTURAL: rutas financieras y de INSERT (NO se ejecutan)
  -- ════════════════════════════════════════════════════════════════════════
  -- Las 4 rutas legitimas de INSERT toman el bypass por construccion.
  FOR r IN SELECT unnest(ARRAY['client_accept_quote','client_accept_proposal',
                               'create_booking_with_event','instant_accept_request']) AS fn
  LOOP
    PERFORM pg_temp.chk(
      (SELECT p.prosecdef AND pg_get_userbyid(p.proowner)='postgres'
         FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='public' AND p.proname=r.fn LIMIT 1),
      format('ESTRUCTURAL: %s es SECDEF de postgres -> toma el bypass', r.fn));
  END LOOP;

  -- Dinero: solo estructural. No se ejecuta ninguna.
  FOR r IN SELECT * FROM (VALUES
      ('release_group_earnings_atomic', '5446941b2d5ed0526ae00b191ef00b52'),
      ('release_half_on_arrival',       '1da363cc946cfef3df34d88c0f1c9f68'),
      ('reservation_group_if_owner',    '4eb78870e482b7d21d5530e75ef6ff36'),
      ('log_fraud_signal',              '1611fbd8ad69a36be615312d546c5aad'),
      ('group_validate_start_code',     'd6f853991dfd48ebef30c3cbc55c1942')
    ) AS t(nombre, md5_esperado)
  LOOP
    SELECT md5(p.prosrc) INTO v_txt
      FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname=r.nombre LIMIT 1;
    PERFORM pg_temp.chk(v_txt = r.md5_esperado,
      'ESTRUCTURAL intacta: ' || r.nombre, COALESCE(v_txt,'(no existe)'));
    PERFORM pg_temp.chk(
      (SELECT p.prosecdef AND pg_get_userbyid(p.proowner)='postgres'
         FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='public' AND p.proname=r.nombre LIMIT 1),
      'ESTRUCTURAL: ' || r.nombre || ' es SECDEF de postgres -> bypass');
  END LOOP;

  -- Las 54 que actualizan reservations: ninguna pierde el bypass
  SELECT count(*) INTO v_n
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.prosrc ~ 'UPDATE (public\.)?reservations'
     AND NOT (p.prosecdef AND pg_get_userbyid(p.proowner)='postgres');
  PERFORM pg_temp.chk(v_n = 1,
    'ESTRUCTURAL: de las 54 que actualizan reservations, solo 1 no es SECDEF (recompute_range_on_extra)',
    v_n::text);

  -- ════════════════════════════════════════════════════════════════════════
  -- K. AUDITORIA DE DELETE — SOLO LECTURA, 2C no lo protege
  -- ════════════════════════════════════════════════════════════════════════
  SELECT string_agg(grantee, ', ' ORDER BY grantee) INTO v_txt
    FROM information_schema.role_table_grants
   WHERE table_schema='public' AND table_name='reservations' AND privilege_type='DELETE';
  PERFORM pg_temp.chk(true, 'DOC DELETE: grants de tabla', COALESCE(v_txt,'(ninguno)'));

  SELECT string_agg(polname || '(cmd=' || polcmd::text || ')', ', ' ORDER BY polname) INTO v_txt
    FROM pg_policy WHERE polrelid='public.reservations'::regclass AND polcmd IN ('d','*');
  PERFORM pg_temp.chk(true, 'DOC DELETE: politicas que lo cubren', COALESCE(v_txt,'(ninguna)'));

  -- VEREDICTO: si alguna politica de DELETE no exigiera admin, seria BLOCKER.
  SELECT count(*) INTO v_n
    FROM pg_policy WHERE polrelid='public.reservations'::regclass AND polcmd IN ('d','*')
     AND COALESCE(pg_get_expr(polqual, polrelid),'') NOT LIKE '%''admin''%';
  PERFORM pg_temp.chk(v_n = 0,
    'DELETE: ninguna politica permite borrar sin ser admin (si fuera >0 seria BLOCKER)', v_n::text);

  PERFORM pg_temp.chk(
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.prosrc ~ 'DELETE FROM (public\.)?reservations') = 0,
    'DOC DELETE: ninguna funcion borra reservaciones');

  -- ════════════════════════════════════════════════════════════════════════
  -- L. NADA SE TOCO FUERA DE ALCANCE
  -- ════════════════════════════════════════════════════════════════════════
  PERFORM pg_temp.chk(
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema='public' AND table_name='reservations'
        AND column_name IN ('arrival_evidence','arrival_confirmed_by','pin_validated_at',
                            'started_by','ended_by')) = 5,
    'Fase A intacta: las 5 columnas espejo de sql/740 siguen');
  PERFORM pg_temp.chk(
    to_regclass('public.event_access_codes') IS NOT NULL
    AND to_regclass('public.event_pin_attempts') IS NOT NULL,
    'Fase A intacta: las 2 tablas privadas del PIN siguen');
  PERFORM pg_temp.chk(
    EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='public.groups'::regclass
             AND tgname='trg_00_guard_platform_columns'),
    'el guard de groups (precedente) sigue en pie');
  PERFORM pg_temp.chk(
    (SELECT count(*) FROM information_schema.role_table_grants
      WHERE table_schema='public' AND privilege_type='TRUNCATE'
        AND grantee IN ('anon','authenticated')) = 0,
    'canario C5: TRUNCATE anon/authenticated = 0');
  PERFORM pg_temp.chk(
    (SELECT count(*) FROM pg_class
      WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity) = 0,
    'canario C7: 0 tablas sin RLS');

  PERFORM pg_temp.chk((SELECT count(*) FROM public.wallet_transactions) = v_wtx,
    'NO se movio dinero (wallet_transactions)');
  PERFORM pg_temp.chk((SELECT count(*) FROM net.http_request_queue) = v_cola,
    'cero solicitudes externas (net.http_request_queue)');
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

  RAISE EXCEPTION E'\n═══ sql/747 — PRUEBAS DEL GUARD DE reservations (2C) ═══\nTOTAL %   PASS %   FAIL %\n%',
    v_total, v_pass, v_fail,
    COALESCE(E'\nFALLOS:\n' || v_det, E'\nTODO VERDE\n');
END
$resumen$;

ROLLBACK;
