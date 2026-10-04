-- ═══════════════════════════════════════════════════════════════════════════
-- sql/745 — PRUEBAS de sql/744 (senal antifraude pin_brute_force)
-- ═══════════════════════════════════════════════════════════════════════════
-- Se ejecuta DESPUES de aplicar sql/740, sql/742 y sql/744.
--
-- UNA transaccion que termina en ROLLBACK. No deja nada.
-- Reporta por RAISE EXCEPTION: SALIR CON CODIGO 1 ES LO NORMAL.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LIMITE HONESTO SOBRE CONCURRENCIA — LEER
-- ─────────────────────────────────────────────────────────────────────────────
--   Una transaccion SQL no puede ejecutar dos sesiones simultaneas. Verificado
--   en produccion: dblink, pg_background y postgres_fdw NO estan instalados
--   (dblink y postgres_fdw estarian disponibles, pero instalar una extension
--   es ampliar el alcance y conectar requeriria credenciales).
--
--   Por lo tanto este archivo NO afirma haber probado concurrencia real.
--   Lo que SI demuestra es el MECANISMO DE EXCLUSION del que depende la
--   seguridad concurrente: el predicado
--       UPDATE ... WHERE signal_emitted_at IS NULL RETURNING ...
--   afecta 1 fila la primera vez y 0 filas la segunda. En PostgreSQL, bajo
--   READ COMMITTED, una transaccion concurrente se bloquea en el lock de
--   fila de ese UPDATE, vuelve a evaluar el predicado cuando se libera, lo
--   encuentra falso y afecta 0 filas. Es decir: la exclusion la garantiza el
--   motor, y lo que hay que probar es que el codigo se apoya en ese predicado
--   y no en aritmetica del contador. Eso es lo que se prueba aqui.
--
--   Para una prueba de concurrencia REAL hacen falta dos sesiones que
--   escriban en produccion sin rollback. Queda propuesta como paso manual
--   separado y explicitamente autorizable, NO incluida aqui.
--
--   Las aserciones de esta seccion estan etiquetadas 'MECANISMO' y nunca
--   'concurrente', para que no se confundan.
-- ─────────────────────────────────────────────────────────────────────────────
--
-- NO se insertan perfiles (profiles.id tiene FK a auth.users): se reutilizan
-- perfiles y grupos existentes solo para satisfacer las FK.
-- NO mueve dinero. NO llama a ninguna funcion financiera.
-- NO toca log_fraud_signal ni el comportamiento de chat_phone_bypass.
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
  v_n      INT;
  v_txt    TEXT;
  v_res    TEXT;
  v_j      JSONB;
  v_meta   JSONB;
  v_cli    UUID;
  v_cli2   UUID;
  v_g      UUID;
  v_own    UUID;
  v_ev     UUID := gen_random_uuid();
  v_rid    UUID := gen_random_uuid();
  v_hoy    DATE := (now() AT TIME ZONE 'America/Mexico_City')::date;
  v_pin    TEXT;
  v_mal    TEXT;
  v_sello1 TIMESTAMPTZ;
  v_wtx    BIGINT;
  v_cola   BIGINT;
  v_fraud0 BIGINT;
  v_i      INT;
  r        RECORD;
BEGIN
  SELECT count(*) INTO v_wtx    FROM public.wallet_transactions;
  SELECT count(*) INTO v_cola   FROM net.http_request_queue;
  SELECT count(*) INTO v_fraud0 FROM public.fraud_signals;

  -- ════════════════════════════════════════════════════════════════════════
  -- A. ESQUEMA Y ACL DE sql/744
  -- ════════════════════════════════════════════════════════════════════════
  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema='public' AND table_name='event_pin_attempts'
     AND column_name='signal_emitted_at'
     AND data_type='timestamp with time zone' AND is_nullable='YES'
     AND column_default IS NULL;
  PERFORM pg_temp.chk(v_n = 1, 'signal_emitted_at existe: timestamptz, nullable, sin default', v_n::text);

  PERFORM pg_temp.chk(
    NOT has_function_privilege('anon','public._pin_registra_fallo(uuid,uuid)','EXECUTE')
    AND NOT has_function_privilege('authenticated','public._pin_registra_fallo(uuid,uuid)','EXECUTE'),
    '_pin_registra_fallo sigue SIN EXECUTE para anon y authenticated');

  SELECT COALESCE(array_to_string(p.proconfig,','),'') INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='_pin_registra_fallo';
  PERFORM pg_temp.chk(v_txt LIKE 'search_path=pg_catalog%',
    '_pin_registra_fallo conserva search_path con pg_catalog primero', v_txt);
  PERFORM pg_temp.chk(
    (SELECT p.prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.proname='_pin_registra_fallo'),
    '_pin_registra_fallo sigue SECURITY DEFINER');

  PERFORM pg_temp.chk(
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.proname='_pin_registra_fallo') = 1,
    'hay exactamente 1 version de _pin_registra_fallo (firma sin cambios)');

  SELECT p.prosrc INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='_pin_registra_fallo';
  PERFORM pg_temp.chk(v_txt NOT LIKE '%log_fraud_signal%',
    'ya NO pasa por log_fraud_signal (deteccion server-side)');
  PERFORM pg_temp.chk(v_txt LIKE '%AND signal_emitted_at IS NULL%',
    'la exclusion vive en el predicado, no en la aritmetica del contador');
  PERFORM pg_temp.chk(v_txt NOT LIKE '%p_code%' AND v_txt NOT LIKE '%event_access_codes%',
    'el cuerpo NUNCA toca el PIN ni su tabla');
  PERFORM pg_temp.chk(v_txt NOT LIKE '%client_id%',
    'el cuerpo no toca datos del cliente');

  -- ════════════════════════════════════════════════════════════════════════
  -- B. NO REGRESION: log_fraud_signal y chat_phone_bypass intactos
  -- ════════════════════════════════════════════════════════════════════════
  SELECT md5(p.prosrc) INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='log_fraud_signal' LIMIT 1;
  PERFORM pg_temp.chk(v_txt = '1611fbd8ad69a36be615312d546c5aad',
    'log_fraud_signal conserva su md5 exacto', COALESCE(v_txt,'(no existe)'));

  SELECT p.prosrc INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='log_fraud_signal' LIMIT 1;
  PERFORM pg_temp.chk(v_txt LIKE '%ARRAY[''chat_phone_bypass'']%',
    'su allowlist sigue siendo exactamente chat_phone_bypass');
  PERFORM pg_temp.chk(v_txt NOT LIKE '%pin_brute_force%',
    'NO se amplio la allowlist con pin_brute_force');
  PERFORM pg_temp.chk(
    has_function_privilege('authenticated','public.log_fraud_signal(uuid,text,jsonb)','EXECUTE')
    AND NOT has_function_privilege('anon','public.log_fraud_signal(uuid,text,jsonb)','EXECUTE'),
    'su ACL sigue igual: authenticated si, anon no (ChatScreen sigue funcionando)');

  PERFORM pg_temp.chk(
    (SELECT count(*) FROM pg_policy
      WHERE polrelid='public.fraud_signals'::regclass AND polcmd IN ('a','*')) = 0,
    'fraud_signals sigue SIN politica de INSERT (solo SECDEF escribe)');
  PERFORM pg_temp.chk(
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid='public.fraud_signals'::regclass AND contype='c') = 0,
    'no se agrego CHECK global a signal_type (deuda separada)');

  -- ════════════════════════════════════════════════════════════════════════
  -- C. DATOS SINTETICOS
  -- ════════════════════════════════════════════════════════════════════════
  SELECT id INTO v_cli  FROM public.profiles WHERE role='client' ORDER BY id LIMIT 1;
  SELECT id INTO v_cli2 FROM public.profiles WHERE role='client' AND id <> v_cli ORDER BY id LIMIT 1;
  SELECT id, owner_id INTO v_g, v_own FROM public.groups WHERE owner_id IS NOT NULL ORDER BY id LIMIT 1;

  IF v_cli IS NULL OR v_g IS NULL OR v_own IS NULL THEN
    PERFORM pg_temp.chk(false, 'hay cliente y grupo con dueno para las pruebas',
      format('cli=%s g=%s own=%s', v_cli, v_g, v_own));
  ELSE
    v_res := pg_temp.intenta(format($f$
      INSERT INTO public.events (id, client_id, event_date, event_time, address)
      VALUES (%L, %L, %L, '14:00', 'Prueba 745')
    $f$, v_ev, v_cli, v_hoy));
    PERFORM pg_temp.chk(v_res = 'OK', 'se crea el evento sintetico', v_res);

    -- arrival_code fijado a un valor conocido para que el "codigo incorrecto"
    -- no pueda coincidir por azar con el fallback legado.
    v_res := pg_temp.intenta(format($f$
      INSERT INTO public.reservations
        (id, event_id, group_id, client_id, event_date, event_time, address, total_price,
         status, payment_status, payout_status, currency_code, payment_mode, payment_provider,
         arrival_code)
      VALUES (%L, %L, %L, %L, %L, '14:00', 'Prueba 745', 1000,
              'confirmed','paid','held','MXN','full','stripe','1234')
    $f$, v_rid, v_ev, v_g, v_cli, v_hoy));
    PERFORM pg_temp.chk(v_res = 'OK', 'se crea la reservacion sintetica', v_res);

    IF v_res = 'OK' THEN
      -- El cliente materializa el PIN del evento
      PERFORM pg_temp.actua_como(v_cli);
      v_j := public.client_get_event_pin(v_ev);
      v_pin := v_j->>'pin';
      PERFORM pg_temp.chk(v_pin ~ '^[0-9]{4}$', 'el cliente obtiene el PIN del evento',
        COALESCE(v_pin,'(null)'));

      -- Codigo incorrecto garantizado: distinto del PIN y del arrival_code
      v_mal := '0000';
      IF v_mal = v_pin OR v_mal = '1234' THEN v_mal := '9999'; END IF;
      IF v_mal = v_pin THEN v_mal := '8888'; END IF;
      PERFORM pg_temp.chk(v_mal <> v_pin AND v_mal <> '1234',
        'el codigo de prueba es incorrecto de verdad', v_mal);

      -- ══════════════════════════════════════════════════════════════════
      -- D. EPISODIO 1: 5 fallos -> bloqueo + EXACTAMENTE 1 senal
      -- ══════════════════════════════════════════════════════════════════
      PERFORM pg_temp.actua_como(v_own);
      FOR v_i IN 1..4 LOOP
        PERFORM public.group_validate_start_code(v_rid, v_mal);
      END LOOP;

      SELECT failed_count INTO v_n FROM public.event_pin_attempts WHERE reservation_id = v_rid;
      PERFORM pg_temp.chk(v_n = 4, 'tras 4 fallos el contador va en 4', v_n::text);
      PERFORM pg_temp.chk(
        (SELECT locked_until IS NULL FROM public.event_pin_attempts WHERE reservation_id = v_rid),
        'con 4 fallos todavia NO hay bloqueo');
      PERFORM pg_temp.chk(
        (SELECT signal_emitted_at IS NULL FROM public.event_pin_attempts WHERE reservation_id = v_rid),
        'y la llave de idempotencia sigue en NULL');
      PERFORM pg_temp.chk(
        (SELECT count(*) FROM public.fraud_signals WHERE signal_type='pin_brute_force') = 0,
        'con 4 fallos NO hay ninguna senal todavia');

      -- 5o fallo: cruza el umbral
      v_j := public.group_validate_start_code(v_rid, v_mal);
      PERFORM pg_temp.chk((v_j->>'ok')::boolean IS NOT TRUE, 'el 5o fallo sigue rechazando', v_j::text);

      SELECT failed_count, signal_emitted_at INTO v_n, v_sello1
        FROM public.event_pin_attempts WHERE reservation_id = v_rid;
      PERFORM pg_temp.chk(v_n = 5, 'el contador llego a 5', v_n::text);
      PERFORM pg_temp.chk(
        (SELECT locked_until > now() FROM public.event_pin_attempts WHERE reservation_id = v_rid),
        'el bloqueo quedo activo');
      PERFORM pg_temp.chk(v_sello1 IS NOT NULL,
        'la llave de idempotencia quedo sellada', COALESCE(v_sello1::text,'(null)'));

      SELECT count(*) INTO v_n FROM public.fraud_signals WHERE signal_type='pin_brute_force';
      PERFORM pg_temp.chk(v_n = 1, 'EXACTAMENTE 1 senal pin_brute_force: ni 0 ni 2+', v_n::text);

      -- Contenido de la senal
      SELECT user_id, severity, metadata, description
        INTO v_txt, v_res, v_meta, v_pin  -- v_pin se reutiliza como description
        FROM public.fraud_signals WHERE signal_type='pin_brute_force' LIMIT 1;
      PERFORM pg_temp.chk(v_txt::uuid = v_own,
        'atribuida al PROVEEDOR autenticado que hizo los intentos', v_txt);
      PERFORM pg_temp.chk(v_txt::uuid <> v_cli, 'y NO al cliente');
      PERFORM pg_temp.chk(v_res = 'medium', 'severity = medium (consistente con los otros spam)', v_res);
      PERFORM pg_temp.chk(v_pin LIKE '%PIN de inicio%',
        'description especifica de intentos repetidos del PIN de inicio');

      PERFORM pg_temp.chk(
        (SELECT count(*) FROM jsonb_object_keys(v_meta)) = 4
        AND v_meta ? 'reservation_id' AND v_meta ? 'group_id'
        AND v_meta ? 'failed_count'   AND v_meta ? 'locked_minutes',
        'metadata tiene exactamente las 4 claves acordadas',
        (SELECT string_agg(k,',' ORDER BY k) FROM jsonb_object_keys(v_meta) k));
      PERFORM pg_temp.chk(v_meta->>'reservation_id' = v_rid::text
                          AND v_meta->>'group_id' = v_g::text
                          AND v_meta->>'failed_count' = '5',
        'metadata trae los valores correctos', v_meta::text);

      -- El PIN NUNCA aparece en la senal
      PERFORM pg_temp.chk(v_meta::text NOT LIKE '%' || v_mal || '%',
        'la metadata NO contiene el PIN candidato');
      PERFORM pg_temp.chk(
        NOT EXISTS (SELECT 1 FROM public.fraud_signals f, public.event_access_codes c
                     WHERE f.signal_type='pin_brute_force' AND c.event_id = v_ev
                       AND f.metadata::text LIKE '%' || c.code || '%'),
        'la metadata NO contiene el PIN correcto');
      PERFORM pg_temp.chk(v_meta::text NOT LIKE '%' || v_cli::text || '%',
        'la metadata NO contiene informacion del cliente');

      -- ══════════════════════════════════════════════════════════════════
      -- E. INTENTOS 6, 7, 8 DURANTE EL BLOQUEO: siguen 1 sola senal
      -- ══════════════════════════════════════════════════════════════════
      FOR v_i IN 6..8 LOOP
        v_j := public.group_validate_start_code(v_rid, v_mal);
        PERFORM pg_temp.chk(v_j->>'error' LIKE 'Demasiados intentos%',
          format('intento %s durante el bloqueo sigue rechazado', v_i), v_j::text);
      END LOOP;

      SELECT count(*) INTO v_n FROM public.fraud_signals WHERE signal_type='pin_brute_force';
      PERFORM pg_temp.chk(v_n = 1,
        'tras los intentos 6-8 sigue habiendo EXACTAMENTE 1 senal', v_n::text);
      PERFORM pg_temp.chk(
        (SELECT signal_emitted_at FROM public.event_pin_attempts WHERE reservation_id = v_rid) = v_sello1,
        'y la llave conserva su timestamp original');
      PERFORM pg_temp.chk(
        (SELECT failed_count FROM public.event_pin_attempts WHERE reservation_id = v_rid) = 5,
        'el contador no avanzo: los intentos bloqueados ni llegan al contador');

      -- ══════════════════════════════════════════════════════════════════
      -- F. MECANISMO DE EXCLUSION  (NO es concurrencia real: ver cabecera)
      -- ══════════════════════════════════════════════════════════════════
      -- Se ejecuta el MISMO predicado del que depende la seguridad
      -- concurrente y se cuenta cuantas filas afecta. Un UPDATE no puede ir
      -- en una subconsulta FROM (...) en PostgreSQL, asi que se mide con
      -- GET DIAGNOSTICS ROW_COUNT, que es exactamente lo que decide si esta
      -- transaccion "gano" la transicion.
      UPDATE public.event_pin_attempts
         SET signal_emitted_at = now()
       WHERE reservation_id = v_rid AND signal_emitted_at IS NULL;
      GET DIAGNOSTICS v_n = ROW_COUNT;
      PERFORM pg_temp.chk(v_n = 0,
        'MECANISMO: con la llave ya sellada, el UPDATE de transicion afecta 0 filas', v_n::text);

      -- Y con la llave en NULL, el mismo UPDATE vuelve a afectar exactamente 1
      UPDATE public.event_pin_attempts
         SET signal_emitted_at = NULL
       WHERE reservation_id = v_rid;
      UPDATE public.event_pin_attempts
         SET signal_emitted_at = now()
       WHERE reservation_id = v_rid AND signal_emitted_at IS NULL;
      GET DIAGNOSTICS v_n = ROW_COUNT;
      PERFORM pg_temp.chk(v_n = 1,
        'MECANISMO: con la llave en NULL, el mismo UPDATE afecta exactamente 1 fila', v_n::text);

      -- ══════════════════════════════════════════════════════════════════
      -- G. EXPIRACION -> EPISODIO 2 con su propia senal legitima
      -- ══════════════════════════════════════════════════════════════════
      -- Se envejece la fila (manipulacion de PRUEBA, no de produccion) para
      -- simular que pasaron mas de 15 minutos.
      v_res := pg_temp.intenta(format($f$
        UPDATE public.event_pin_attempts
           SET window_start = now() - interval '20 minutes',
               locked_until = now() - interval '1 minute'
         WHERE reservation_id = %L
      $f$, v_rid));
      PERFORM pg_temp.chk(v_res = 'OK', 'se envejece la ventana para simular expiracion', v_res);

      -- Primer fallo del episodio 2: reinicia contador Y la llave
      PERFORM public.group_validate_start_code(v_rid, v_mal);
      SELECT failed_count, signal_emitted_at INTO v_n, v_sello1
        FROM public.event_pin_attempts WHERE reservation_id = v_rid;
      PERFORM pg_temp.chk(v_n = 1,
        'al expirar la ventana, el primer fallo nuevo reinicia el contador a 1', v_n::text);
      PERFORM pg_temp.chk(v_sello1 IS NULL,
        'y signal_emitted_at vuelve a NULL: episodio nuevo');
      PERFORM pg_temp.chk(
        (SELECT count(*) FROM public.fraud_signals WHERE signal_type='pin_brute_force') = 1,
        'reiniciar el episodio NO crea senal por si mismo', v_n::text);

      -- 4 fallos mas para volver a cruzar el umbral
      FOR v_i IN 2..5 LOOP
        PERFORM public.group_validate_start_code(v_rid, v_mal);
      END LOOP;

      SELECT count(*) INTO v_n FROM public.fraud_signals WHERE signal_type='pin_brute_force';
      PERFORM pg_temp.chk(v_n = 2,
        'EPISODIO 2: se emite una SEGUNDA senal legitima (total 2)', v_n::text);
      PERFORM pg_temp.chk(
        (SELECT count(DISTINCT signal_emitted_at) FROM public.event_pin_attempts
          WHERE reservation_id = v_rid) = 1,
        'la llave del episodio 2 tiene su propio timestamp');

      -- ══════════════════════════════════════════════════════════════════
      -- H. PIN CORRECTO: elimina la fila, como ya hacia sql/742
      -- ══════════════════════════════════════════════════════════════════
      -- Se levanta el bloqueo para poder probar el acierto.
      PERFORM pg_temp.intenta(format(
        'UPDATE public.event_pin_attempts SET locked_until = NULL WHERE reservation_id = %L', v_rid));
      SELECT code INTO v_txt FROM public.event_access_codes WHERE event_id = v_ev;
      v_j := public.group_validate_start_code(v_rid, v_txt);
      PERFORM pg_temp.chk(COALESCE((v_j->>'ok')::boolean,false),
        'el PIN correcto valida', v_j::text);
      PERFORM pg_temp.chk(
        (SELECT count(*) FROM public.event_pin_attempts WHERE reservation_id = v_rid) = 0,
        'acertar el PIN ELIMINA la fila de intentos (comportamiento de sql/742)');
      PERFORM pg_temp.chk(
        (SELECT count(*) FROM public.fraud_signals WHERE signal_type='pin_brute_force') = 2,
        'acertar el PIN no borra ni agrega senales (siguen 2)');

      -- Un ataque posterior arranca un episodio nuevo desde cero
      PERFORM public.group_validate_start_code(v_rid, v_mal);
      PERFORM pg_temp.chk(
        (SELECT failed_count = 1 AND signal_emitted_at IS NULL
           FROM public.event_pin_attempts WHERE reservation_id = v_rid),
        'tras acertar, un ataque nuevo empieza en 1 con la llave en NULL');

      -- ══════════════════════════════════════════════════════════════════
      -- I. FAIL-CLOSED de la atribucion
      -- ══════════════════════════════════════════════════════════════════
      -- Sin sesion, _pin_registra_fallo debe contar y bloquear pero NO emitir.
      PERFORM pg_temp.intenta(format($f$
        UPDATE public.event_pin_attempts
           SET failed_count = 4, window_start = now(), locked_until = NULL,
               signal_emitted_at = NULL
         WHERE reservation_id = %L$f$, v_rid));
      SELECT count(*) INTO v_n FROM public.fraud_signals WHERE signal_type='pin_brute_force';
      PERFORM pg_temp.sin_sesion();
      PERFORM public._pin_registra_fallo(v_rid, NULL);
      PERFORM pg_temp.chk(
        (SELECT count(*) FROM public.fraud_signals WHERE signal_type='pin_brute_force') = v_n,
        'sin sesion autenticada NO se emite senal (fail-closed)');
      PERFORM pg_temp.chk(
        (SELECT locked_until > now() FROM public.event_pin_attempts WHERE reservation_id = v_rid),
        'pero el bloqueo SI se aplica: el rate limit no depende de la atribucion');
      -- Y la llave NO se consume: si se sellara antes de comprobar identidad,
      -- un intento legitimo posterior del mismo episodio ya no podria emitir.
      PERFORM pg_temp.chk(
        (SELECT signal_emitted_at IS NULL FROM public.event_pin_attempts WHERE reservation_id = v_rid),
        'y la llave de idempotencia NO se consume cuando falla la atribucion');

      -- p_uid que no coincide con auth.uid(): tampoco emite
      PERFORM pg_temp.intenta(format($f$
        UPDATE public.event_pin_attempts
           SET failed_count = 4, window_start = now(), locked_until = NULL,
               signal_emitted_at = NULL
         WHERE reservation_id = %L$f$, v_rid));
      PERFORM pg_temp.actua_como(v_own);
      PERFORM public._pin_registra_fallo(v_rid, v_cli);   -- p_uid ajeno
      PERFORM pg_temp.chk(
        (SELECT count(*) FROM public.fraud_signals WHERE signal_type='pin_brute_force') = v_n,
        'con p_uid distinto de auth.uid() NO se emite senal (comprobacion cruzada)');

      -- Contexto autenticado que NO es dueno del grupo: tampoco emite
      IF v_cli2 IS NOT NULL THEN
        PERFORM pg_temp.intenta(format($f$
          UPDATE public.event_pin_attempts
             SET failed_count = 4, window_start = now(), locked_until = NULL,
                 signal_emitted_at = NULL
           WHERE reservation_id = %L$f$, v_rid));
        PERFORM pg_temp.actua_como(v_cli2);
        PERFORM public._pin_registra_fallo(v_rid, v_cli2);
        PERFORM pg_temp.chk(
          (SELECT count(*) FROM public.fraud_signals WHERE signal_type='pin_brute_force') = v_n,
          'un contexto que no es dueno de la reservacion NO emite senal (ownership derivado)');
      END IF;
    END IF;
  END IF;

  -- ════════════════════════════════════════════════════════════════════════
  -- J. NO REGRESION GLOBAL
  -- ════════════════════════════════════════════════════════════════════════
  PERFORM pg_temp.sin_sesion();

  FOR r IN SELECT * FROM (VALUES
      ('release_group_earnings_atomic', '5446941b2d5ed0526ae00b191ef00b52'),
      ('release_half_on_arrival',       '1da363cc946cfef3df34d88c0f1c9f68'),
      ('reservation_group_if_owner',    '4eb78870e482b7d21d5530e75ef6ff36'),
      ('group_validate_start_code',     'd6f853991dfd48ebef30c3cbc55c1942'),
      ('log_fraud_signal',              '1611fbd8ad69a36be615312d546c5aad'),
      ('group_confirm_arrival',         NULL)
    ) AS t(nombre, md5_esperado)
  LOOP
    IF r.md5_esperado IS NULL THEN CONTINUE; END IF;
    SELECT md5(p.prosrc) INTO v_txt
      FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname=r.nombre LIMIT 1;
    PERFORM pg_temp.chk(v_txt = r.md5_esperado, 'intacta: ' || r.nombre, COALESCE(v_txt,'(no existe)'));
  END LOOP;

  -- sql/740 intacta
  PERFORM pg_temp.chk(
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema='public' AND table_name='reservations'
        AND column_name IN ('arrival_evidence','arrival_confirmed_by','pin_validated_at',
                            'started_by','ended_by')) = 5,
    'sql/740 intacta: las 5 columnas espejo siguen ahi');

  -- ACL de las tablas privadas del PIN
  FOR r IN
    SELECT t.tabla, g.rol, p.priv
      FROM unnest(ARRAY['event_access_codes','event_pin_attempts']) AS t(tabla)
     CROSS JOIN unnest(ARRAY['anon','authenticated','service_role']) AS g(rol)
     CROSS JOIN unnest(ARRAY['SELECT','INSERT','UPDATE','DELETE','TRUNCATE']) AS p(priv)
  LOOP
    PERFORM pg_temp.chk(
      NOT has_table_privilege(r.rol, ('public.' || r.tabla)::regclass, r.priv),
      format('%s sigue sin %s sobre %s', r.rol, r.priv, r.tabla));
  END LOOP;

  PERFORM pg_temp.chk(
    (SELECT count(*) FROM information_schema.role_table_grants
      WHERE table_schema='public' AND privilege_type='TRUNCATE'
        AND grantee IN ('anon','authenticated')) = 0,
    'canario C5: TRUNCATE anon/authenticated = 0');
  PERFORM pg_temp.chk(
    (SELECT count(*) FROM pg_class
      WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity) = 0,
    'canario C7: 0 tablas sin RLS');

  -- ════════════════════════════════════════════════════════════════════════
  -- K. CERO EFECTOS
  -- ════════════════════════════════════════════════════════════════════════
  PERFORM pg_temp.chk((SELECT count(*) FROM public.wallet_transactions) = v_wtx,
    'NO se movio dinero (wallet_transactions)');
  PERFORM pg_temp.chk((SELECT count(*) FROM net.http_request_queue) = v_cola,
    'cero solicitudes externas (net.http_request_queue)');
  PERFORM pg_temp.chk(
    (SELECT count(*) FROM public.financial_audit_logs
      WHERE created_at > now() - interval '5 minutes' AND amount <> 0) = 0,
    'ningun asiento financiero con monto distinto de 0');
  -- Las unicas senales nuevas deben ser las 2 de pin_brute_force del episodio
  -- 1 y 2; ninguna de otro tipo.
  PERFORM pg_temp.chk(
    (SELECT count(*) FROM public.fraud_signals
      WHERE created_at > now() - interval '5 minutes'
        AND signal_type <> 'pin_brute_force') = 0,
    'no se creo ninguna senal de otro tipo (chat_phone_bypass intacto)');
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

  RAISE EXCEPTION E'\n═══ sql/745 — PRUEBAS DE pin_brute_force ═══\nTOTAL %   PASS %   FAIL %\n%',
    v_total, v_pass, v_fail,
    COALESCE(E'\nFALLOS:\n' || v_det, E'\nTODO VERDE\n');
END
$resumen$;

ROLLBACK;
