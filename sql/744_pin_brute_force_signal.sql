-- ═══════════════════════════════════════════════════════════════════════════
-- sql/744 — Senal antifraude pin_brute_force (deteccion server-side)
-- ═══════════════════════════════════════════════════════════════════════════
-- Requiere sql/740 y sql/742 aplicadas.
--
-- PROBLEMA QUE RESUELVE
--   sql/742 dejo el rate limit del PIN funcionando (el bloqueo se registra y
--   el intento siguiente se rechaza), pero la senal antifraude quedo INERTE:
--   _pin_registra_fallo llamaba a log_fraud_signal, que tiene una lista
--   blanca de un solo tipo ('chat_phone_bypass') y devuelve
--   'invalid_signal_type' sin escribir nada. La llamada iba con PERFORM, asi
--   que el error se descartaba en silencio. sql/743 lo detecto (asercion #92).
--
-- POR QUE INSERT DIRECTO Y NO AMPLIAR LA ALLOWLIST
--   Auditado en produccion el 2026-10-03:
--     * log_fraud_signal NO es la puerta central del antifraude: de los 6
--       tipos de senal existentes, CINCO se escriben con INSERT directo
--       (express_spam, quote_spam, dispute_spam, chargeback, content_report).
--       log_fraud_signal es la puerta de las senales AUTO-REPORTADAS POR LA
--       APP, y su unico caller de app es ChatScreen.
--     * authenticated TIENE EXECUTE sobre log_fraud_signal y la funcion no
--       tiene rate limit interno. Meter 'pin_brute_force' en su allowlist
--       permitiria que cualquier usuario autenticado insertara senales
--       pin_brute_force ilimitadas sobre si mismo, con metadata arbitraria:
--       envenenaria justamente la senal que sirve para detectar ataques al
--       PIN, porque las falsas serian indistinguibles de las reales.
--     * log_fraud_signal tiene 'low' y una description sobre CHAT cableadas
--       en duro. Una senal de fuerza bruta quedaria mal clasificada y con
--       texto falso. Parametrizarlo exigiria tocar el comportamiento de
--       chat_phone_bypass.
--     * _pin_registra_fallo NO es ejecutable por anon ni authenticated
--       (verificado), asi que esta via no agrega superficie de abuso.
--
--   Una fuerza bruta de PIN es una deteccion del SERVIDOR, igual que
--   guard_quote_spam. El INSERT directo es la convencion ya establecida.
--
-- LO QUE ESTA MIGRACION NO HACE
--   * NO toca log_fraud_signal: ni su cuerpo, ni su allowlist, ni su ACL, ni
--     su search_path. Ancla md5 1611fbd8ad69a36be615312d546c5aad.
--   * NO cambia el comportamiento de chat_phone_bypass.
--   * NO agrega CHECK global a fraud_signals.signal_type.
--   * NO construye dashboard ni notificacion: fraud_signals hoy es REGISTRO,
--     no alerta operativa (cero consumidores: ningun trigger, cron, Edge
--     Function, funcion SQL ni pantalla la lee).
--   * NO amplia la superficie EXECUTE de _pin_registra_fallo.
--   * NO cambia la firma de _pin_registra_fallo: su contrato con
--     group_validate_start_code queda identico.
--   * NO toca release_half_on_arrival, release_group_earnings_atomic,
--     payouts, comisiones, horas extra, Express, temporizador, event_breaks,
--     create_booking_with_event, 697/700, 738/739.
--   * NO edita 740, 741, 742, 743 ni el rollback de 742.
--
-- CRITERIO DE PARO
--   Cualquier RAISE EXCEPTION aborta todo. No reintentar, no reparar a mano.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

-- ───────────────────────────────────────────────────────────────────────────
-- PREFLIGHT
-- ───────────────────────────────────────────────────────────────────────────
DO $pre$
DECLARE
  v_md5 TEXT;
  v_n   INT;
  r     RECORD;
BEGIN
  IF to_regclass('public.event_pin_attempts') IS NULL THEN
    RAISE EXCEPTION 'Falta event_pin_attempts: sql/742 no esta aplicada. Abortando.';
  END IF;
  IF to_regprocedure('public._pin_registra_fallo(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION 'Falta _pin_registra_fallo(uuid,uuid). Abortando.';
  END IF;
  IF to_regprocedure('public.reservation_group_if_owner(uuid)') IS NULL THEN
    RAISE EXCEPTION 'Falta reservation_group_if_owner. Abortando.';
  END IF;
  IF to_regclass('public.fraud_signals') IS NULL THEN
    RAISE EXCEPTION 'Falta fraud_signals. Abortando.';
  END IF;

  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema='public' AND table_name='event_pin_attempts'
                AND column_name='signal_emitted_at') THEN
    RAISE EXCEPTION 'signal_emitted_at ya existe. sql/744 parece aplicada. Abortando.';
  END IF;

  -- Anclas: si algo de esto cambio, produccion no es la que audite.
  FOR r IN SELECT * FROM (VALUES
      ('log_fraud_signal',              '1611fbd8ad69a36be615312d546c5aad'),
      ('_pin_registra_fallo',           '48d405cfe7956821870278d95590416d'),
      ('group_validate_start_code',     'd6f853991dfd48ebef30c3cbc55c1942'),
      ('reservation_group_if_owner',    '4eb78870e482b7d21d5530e75ef6ff36'),
      ('release_group_earnings_atomic', '5446941b2d5ed0526ae00b191ef00b52'),
      ('release_half_on_arrival',       '1da363cc946cfef3df34d88c0f1c9f68'),
      ('guard_quote_spam',              NULL)
    ) AS t(nombre, md5_esperado)
  LOOP
    IF r.md5_esperado IS NULL THEN CONTINUE; END IF;
    SELECT md5(p.prosrc) INTO v_md5
      FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname=r.nombre LIMIT 1;
    IF v_md5 IS NULL THEN
      RAISE EXCEPTION 'La funcion % no existe. Abortando.', r.nombre;
    END IF;
    IF v_md5 <> r.md5_esperado THEN
      RAISE EXCEPTION 'DRIFT: % tiene md5 % y esperaba %. Abortando.', r.nombre, v_md5, r.md5_esperado;
    END IF;
  END LOOP;

  -- La allowlist de log_fraud_signal debe seguir siendo exactamente una.
  SELECT p.prosrc INTO v_md5
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='log_fraud_signal' LIMIT 1;
  IF v_md5 NOT LIKE '%ARRAY[''chat_phone_bypass'']%' THEN
    RAISE EXCEPTION 'La allowlist de log_fraud_signal no es la esperada. Abortando.';
  END IF;

  -- fraud_signals sin politica de INSERT: por eso es confiable.
  SELECT count(*) INTO v_n FROM pg_policy
   WHERE polrelid='public.fraud_signals'::regclass AND polcmd IN ('a','*');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'fraud_signals gano % politicas de INSERT. Abortando.', v_n;
  END IF;

  PERFORM set_config('daricefy.b744_fraud',
    (SELECT count(*)::text FROM public.fraud_signals), true);
  PERFORM set_config('daricefy.b744_wtx',
    (SELECT count(*)::text FROM public.wallet_transactions), true);
  PERFORM set_config('daricefy.b744_attempts',
    (SELECT count(*)::text FROM public.event_pin_attempts), true);

  RAISE NOTICE 'PREFLIGHT OK — 6 anclas md5 verificadas, allowlist intacta';
END
$pre$;

-- ═══════════════════════════════════════════════════════════════════════════
-- 1. LA LLAVE DE IDEMPOTENCIA DEL EPISODIO
-- ═══════════════════════════════════════════════════════════════════════════
ALTER TABLE public.event_pin_attempts
  ADD COLUMN signal_emitted_at timestamptz;

COMMENT ON COLUMN public.event_pin_attempts.signal_emitted_at IS
  'Llave de idempotencia del EPISODIO de bloqueo: marca que este episodio ya '
  'produjo su senal antifraude pin_brute_force. '
  'Se sella con una transicion atomica NULL -> timestamp '
  '(UPDATE ... WHERE signal_emitted_at IS NULL): solo la transaccion que gana '
  'esa transicion inserta la senal, asi que intentos concurrentes o '
  'posteriores del mismo episodio no generan senales adicionales. '
  'Vuelve a NULL cuando la ventana de 15 minutos caduca y el contador se '
  'reinicia, para que un episodio NUEVO si pueda producir una senal '
  'legitima. Si el PIN se acierta, group_validate_start_code elimina la fila '
  'completa y el siguiente ataque arranca de cero. '
  'NO se apoya en failed_count = 5: la aritmetica del contador no es la '
  'garantia de exclusion, el predicado IS NULL si lo es.';

-- ═══════════════════════════════════════════════════════════════════════════
-- 2. _pin_registra_fallo — MISMA FIRMA, senal real, defensa en profundidad
-- ═══════════════════════════════════════════════════════════════════════════
-- El contrato con group_validate_start_code no cambia: (uuid, uuid) -> void.
--
-- DEFENSA EN PROFUNDIDAD (frontera con el caller)
--   group_validate_start_code ya comprueba ownership fail-closed antes de
--   llamar aqui. Esa frontera SE MANTIENE, pero esta funcion deja de confiar
--   en p_uid como fuente de identidad:
--     * la identidad se DERIVA de auth.uid();
--     * el ownership se DERIVA de reservation_group_if_owner(p_reservation_id),
--       que es fail-closed y ademas devuelve el group_id que necesita la
--       metadata — una sola llamada prueba identidad y da el dato;
--     * p_uid se conserva solo como comprobacion cruzada: si no coincide con
--       auth.uid(), NO se emite senal (mismo principio 'not_self' que usa
--       log_fraud_signal).
--   El contador y el bloqueo se aplican SIEMPRE, incluso si la senal se
--   omite: el rate limit nunca depende de la atribucion.
CREATE OR REPLACE FUNCTION public._pin_registra_fallo(p_reservation_id uuid, p_uid uuid)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_max      integer  := 5;
  v_ventana  interval := interval '15 minutes';
  v_bloqueo  interval := interval '15 minutes';
  v_count    integer;
  v_sello    timestamptz;
  v_uid      uuid;
  v_group    uuid;
BEGIN
  -- ── Contador con ventana deslizante ───────────────────────────────────
  -- Al reiniciarse la ventana, signal_emitted_at vuelve a NULL: episodio
  -- nuevo, senal nueva posible.
  INSERT INTO public.event_pin_attempts AS a
    (reservation_id, failed_count, window_start, last_attempt_at)
  VALUES (p_reservation_id, 1, now(), now())
  ON CONFLICT (reservation_id) DO UPDATE
    SET failed_count      = CASE WHEN a.window_start < now() - v_ventana THEN 1
                                 ELSE a.failed_count + 1 END,
        window_start      = CASE WHEN a.window_start < now() - v_ventana THEN now()
                                 ELSE a.window_start END,
        signal_emitted_at = CASE WHEN a.window_start < now() - v_ventana THEN NULL
                                 ELSE a.signal_emitted_at END,
        last_attempt_at   = now()
  RETURNING a.failed_count INTO v_count;

  IF COALESCE(v_count, 0) < v_max THEN
    RETURN;
  END IF;

  -- ── 1. El bloqueo se aplica SIEMPRE al cruzar el umbral ───────────────
  UPDATE public.event_pin_attempts
     SET locked_until = now() + v_bloqueo
   WHERE reservation_id = p_reservation_id;

  -- ── 2. Identidad y ownership DERIVADOS, no recibidos ──────────────────
  -- ORDEN DELIBERADO: esto va ANTES de sellar la llave. Si se sellara
  -- primero, un fallo de atribucion consumiria el episodio sin haber emitido
  -- ninguna senal, y un intento legitimo posterior del MISMO episodio ya no
  -- podria emitirla. La llave solo se consume cuando la senal va a escribirse
  -- de verdad.
  v_uid := auth.uid();
  IF v_uid IS NULL THEN
    RETURN;   -- bloqueo aplicado, pero sin sesion no hay a quien atribuir
  END IF;
  IF p_uid IS DISTINCT FROM v_uid THEN
    RETURN;   -- comprobacion cruzada: nadie registra a nombre de otro
  END IF;

  v_group := public.reservation_group_if_owner(p_reservation_id);
  IF v_group IS NULL THEN
    RETURN;   -- fail-closed: el contexto autenticado no es el dueno
  END IF;

  -- ── 3. Transicion atomica de la llave de idempotencia ─────────────────
  -- Este UPDATE toma el lock de la fila. Una transaccion concurrente espera,
  -- vuelve a evaluar el predicado, lo encuentra falso y afecta 0 filas: su
  -- v_sello queda NULL y no emite senal. Exactamente una gana.
  UPDATE public.event_pin_attempts
     SET signal_emitted_at = now()
   WHERE reservation_id = p_reservation_id
     AND signal_emitted_at IS NULL
  RETURNING signal_emitted_at INTO v_sello;

  IF v_sello IS NULL THEN
    RETURN;   -- este episodio ya emitio su senal
  END IF;

  -- ── 4. INSERT directo, como las otras 5 detecciones del servidor ──────
  -- Metadata minima y deliberada. NUNCA se registra el PIN correcto ni el
  -- candidato, ni datos del cliente.
  INSERT INTO public.fraud_signals (user_id, signal_type, severity, description, metadata)
  VALUES (
    v_uid,
    'pin_brute_force',
    'medium',
    'Intentos repetidos del PIN de inicio: se alcanzo el limite de 5 fallos '
      'en 15 minutos y la reservacion quedo bloqueada 15 minutos',
    jsonb_build_object(
      'reservation_id', p_reservation_id,
      'group_id',       v_group,
      'failed_count',   v_count,
      'locked_minutes', 15));
END
$$;

-- No se amplia la superficie EXECUTE: se reafirma la que dejo sql/742.
REVOKE ALL ON FUNCTION public._pin_registra_fallo(uuid, uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public._pin_registra_fallo(uuid, uuid) FROM anon;
REVOKE ALL ON FUNCTION public._pin_registra_fallo(uuid, uuid) FROM authenticated;

-- ═══════════════════════════════════════════════════════════════════════════
-- POSTCONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $post$
DECLARE
  v_n   INT;
  v_txt TEXT;
  r     RECORD;
BEGIN
  -- ── 1. La columna, nullable y sin default ─────────────────────────────
  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema='public' AND table_name='event_pin_attempts'
     AND column_name='signal_emitted_at'
     AND data_type='timestamp with time zone'
     AND is_nullable='YES' AND column_default IS NULL;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'signal_emitted_at no quedo timestamptz nullable sin default. Abortando.';
  END IF;

  IF COALESCE(col_description('public.event_pin_attempts'::regclass,
       (SELECT attnum FROM pg_attribute WHERE attrelid='public.event_pin_attempts'::regclass
         AND attname='signal_emitted_at')), '') NOT LIKE '%idempotencia%' THEN
    RAISE EXCEPTION 'signal_emitted_at quedo sin comentario explicativo. Abortando.';
  END IF;

  -- ── 2. La firma NO cambio ─────────────────────────────────────────────
  IF to_regprocedure('public._pin_registra_fallo(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION 'Cambio la firma de _pin_registra_fallo. Abortando.';
  END IF;
  SELECT count(*) INTO v_n
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='_pin_registra_fallo';
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'Hay % versiones de _pin_registra_fallo y debe haber 1. Abortando.', v_n;
  END IF;

  -- ── 3. Sigue SECDEF con search_path seguro ────────────────────────────
  SELECT COALESCE(array_to_string(p.proconfig, ','), '') INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='_pin_registra_fallo';
  IF v_txt NOT LIKE 'search_path=pg_catalog%' THEN
    RAISE EXCEPTION '_pin_registra_fallo quedo con search_path %. Abortando.', v_txt;
  END IF;
  IF NOT (SELECT p.prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
           WHERE n.nspname='public' AND p.proname='_pin_registra_fallo') THEN
    RAISE EXCEPTION '_pin_registra_fallo dejo de ser SECURITY DEFINER. Abortando.';
  END IF;

  -- ── 4. Sigue inalcanzable para la app ─────────────────────────────────
  IF has_function_privilege('anon','public._pin_registra_fallo(uuid,uuid)','EXECUTE')
     OR has_function_privilege('authenticated','public._pin_registra_fallo(uuid,uuid)','EXECUTE') THEN
    RAISE EXCEPTION '_pin_registra_fallo quedo ejecutable por la app. Abortando.';
  END IF;

  -- ── 5. El cuerpo tiene lo que debe y no tiene lo que no debe ──────────
  SELECT p.prosrc INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='_pin_registra_fallo';

  IF v_txt NOT LIKE '%AND signal_emitted_at IS NULL%' THEN
    RAISE EXCEPTION 'Falta el predicado de idempotencia (WHERE signal_emitted_at IS NULL). Abortando.';
  END IF;
  IF v_txt NOT LIKE '%RETURNING signal_emitted_at INTO v_sello%' THEN
    RAISE EXCEPTION 'La transicion no se comprueba por RETURNING. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%reservation_group_if_owner%' THEN
    RAISE EXCEPTION 'No deriva el ownership del contexto autenticado. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%p_uid IS DISTINCT FROM v_uid%' THEN
    RAISE EXCEPTION 'Falta la comprobacion cruzada de identidad. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%''pin_brute_force''%' OR v_txt NOT LIKE '%''medium''%' THEN
    RAISE EXCEPTION 'La senal no es pin_brute_force/medium. Abortando.';
  END IF;
  -- Ya NO pasa por log_fraud_signal
  IF v_txt LIKE '%log_fraud_signal%' THEN
    RAISE EXCEPTION '_pin_registra_fallo sigue llamando a log_fraud_signal. Abortando.';
  END IF;
  -- El PIN jamas se registra
  IF v_txt LIKE '%p_code%' OR v_txt LIKE '%event_access_codes%' THEN
    RAISE EXCEPTION 'El cuerpo toca el PIN o su tabla: no debe registrarlo nunca. Abortando.';
  END IF;
  -- Ni datos del cliente
  IF v_txt LIKE '%client_id%' THEN
    RAISE EXCEPTION 'El cuerpo toca client_id: metadata minima, sin datos del cliente. Abortando.';
  END IF;

  -- ── 6. log_fraud_signal INTACTA: cuerpo, allowlist y ACL ──────────────
  SELECT md5(p.prosrc) INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='log_fraud_signal' LIMIT 1;
  IF v_txt <> '1611fbd8ad69a36be615312d546c5aad' THEN
    RAISE EXCEPTION 'log_fraud_signal cambio (md5 %). No debe tocarse. Abortando.', v_txt;
  END IF;
  IF NOT has_function_privilege('authenticated','public.log_fraud_signal(uuid,text,jsonb)','EXECUTE') THEN
    RAISE EXCEPTION 'log_fraud_signal perdio EXECUTE para authenticated: rompe ChatScreen. Abortando.';
  END IF;
  IF has_function_privilege('anon','public.log_fraud_signal(uuid,text,jsonb)','EXECUTE') THEN
    RAISE EXCEPTION 'log_fraud_signal gano EXECUTE para anon. Abortando.';
  END IF;

  -- ── 7. fraud_signals: sin politica de INSERT y sin CHECK nuevo ────────
  SELECT count(*) INTO v_n FROM pg_policy
   WHERE polrelid='public.fraud_signals'::regclass AND polcmd IN ('a','*');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'fraud_signals gano politica de INSERT. Abortando.';
  END IF;
  SELECT count(*) INTO v_n FROM pg_constraint
   WHERE conrelid='public.fraud_signals'::regclass AND contype='c';
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Aparecio un CHECK en fraud_signals y esta etapa no debe agregarlo. Abortando.';
  END IF;

  -- ── 8. Nada financiero cambio ─────────────────────────────────────────
  FOR r IN SELECT * FROM (VALUES
      ('release_group_earnings_atomic', '5446941b2d5ed0526ae00b191ef00b52'),
      ('release_half_on_arrival',       '1da363cc946cfef3df34d88c0f1c9f68'),
      ('reservation_group_if_owner',    '4eb78870e482b7d21d5530e75ef6ff36'),
      ('group_validate_start_code',     'd6f853991dfd48ebef30c3cbc55c1942')
    ) AS t(nombre, md5_esperado)
  LOOP
    SELECT md5(p.prosrc) INTO v_txt
      FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname=r.nombre LIMIT 1;
    IF v_txt IS DISTINCT FROM r.md5_esperado THEN
      RAISE EXCEPTION 'La funcion % cambio. sql/744 no debe tocarla. Abortando.', r.nombre;
    END IF;
  END LOOP;

  -- ── 9. Las tablas privadas del PIN siguen cerradas ────────────────────
  FOR r IN
    SELECT t.tabla, g.rol
      FROM unnest(ARRAY['event_access_codes','event_pin_attempts']) AS t(tabla)
     CROSS JOIN unnest(ARRAY['anon','authenticated','service_role']) AS g(rol)
  LOOP
    IF has_table_privilege(r.rol, ('public.' || r.tabla)::regclass, 'SELECT') THEN
      RAISE EXCEPTION 'La tabla % quedo legible por %. Abortando.', r.tabla, r.rol;
    END IF;
  END LOOP;

  -- ── 10. Canarios y cero efectos ───────────────────────────────────────
  SELECT count(*) INTO v_n
    FROM information_schema.role_table_grants
   WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated');
  IF v_n <> 0 THEN RAISE EXCEPTION 'C5: TRUNCATE anon/auth = %. Abortando.', v_n; END IF;

  SELECT count(*) INTO v_n FROM pg_class
   WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity;
  IF v_n <> 0 THEN RAISE EXCEPTION 'C7: % tablas sin RLS. Abortando.', v_n; END IF;

  IF (SELECT count(*) FROM public.fraud_signals) <> current_setting('daricefy.b744_fraud')::bigint THEN
    RAISE EXCEPTION 'Aparecieron senales durante la migracion. Abortando.';
  END IF;
  IF (SELECT count(*) FROM public.wallet_transactions) <> current_setting('daricefy.b744_wtx')::bigint THEN
    RAISE EXCEPTION 'Cambio wallet_transactions. Abortando.';
  END IF;
  IF (SELECT count(*) FROM public.event_pin_attempts) <> current_setting('daricefy.b744_attempts')::bigint THEN
    RAISE EXCEPTION 'Cambiaron las filas de event_pin_attempts. Abortando.';
  END IF;

  RAISE NOTICE 'sql/744 OK — llave de idempotencia + senal server-side; log_fraud_signal intacta';
END
$post$;

COMMIT;
