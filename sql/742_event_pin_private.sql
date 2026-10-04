-- ═══════════════════════════════════════════════════════════════════════════
-- sql/742 — PIN privado por evento + RPCs de validacion y llegada
-- ═══════════════════════════════════════════════════════════════════════════
-- Requiere sql/740 aplicada (usa arrival_evidence, arrival_confirmed_by,
-- pin_validated_at).
--
-- PROPOSITO
--   1 evento = 1 PIN para el cliente, compartido para iniciar los servicios
--   de los proveedores de ese evento. El secreto queda PRIVADO: vive en una
--   tabla sin acceso directo para anon ni authenticated.
--
-- POR QUE NO events.event_pin (decision 1A del usuario)
--   events_group_select es
--       EXISTS (reservations r JOIN groups g
--                WHERE r.event_id = events.id AND g.owner_id = auth.uid())
--   asi que cualquier proveedor con una reservacion en el evento podria LEER
--   la fila completa del evento, PIN incluido. Y events_client_update
--   (client_id = auth.uid()) no restringe columnas, asi que el cliente
--   podria REESCRIBIR el PIN a un valor elegido.
--   Limitar intentos contra un secreto legible es teatro.
--
-- MODELO DE CONFIANZA
--   Un PIN correcto significa exactamente una cosa: el cliente entrego el
--   codigo para el inicio manual. NO significa GPS verificado, NI llegada,
--   NI pago autorizado, NI que quien lo conoce sea dueno de la reservacion.
--   Esas cuatro condiciones se comprueban aparte y siguen separadas.
--
-- ORDEN DE VALIDACION (el PIN nunca identifica la reservacion)
--   1. auth.uid() IS NOT NULL                          -> fail-closed
--   2. ownership de p_reservation_id                    -> reservation_group_if_owner
--   3. event_id se DERIVA server-side de esa reservacion
--   4. recien entonces se compara el PIN privado de ESE evento
--   Conocer un PIN no da acceso a otra reservacion ni a datos del evento.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- COMPATIBILIDAD — LEER, ES IMPORTANTE
-- ─────────────────────────────────────────────────────────────────────────────
--   Hoy el cliente ve sus 4 digitos en TicketScreen leyendo
--   reservations.arrival_code. (Esa pantalla solo esta registrada en los
--   stacks de admin y de cliente, nunca en el de grupo.) Mientras no haya
--   cambio de UI, el cliente NO puede ver el PIN nuevo.
--
--   Por eso la validacion acepta DOS codigos: el PIN privado del evento y,
--   como fallback, el arrival_code heredado de la reservacion. Sin esto, el
--   inicio manual se romperia para la app instalada.
--
--   CONSECUENCIA: mientras el fallback siga activo, la secrecia NO esta
--   realizada para eventos con event_id, porque arrival_code SI es legible
--   por el proveedor (reservations tiene authenticated=SELECT a nivel de
--   tabla y 4 politicas que le dan sus propias filas; no hay grant por
--   columna).
--
-- ╔═══════════════════════════════════════════════════════════════════════╗
-- ║  APLICAR ESTA MIGRACION DEJA EL SISTEMA EN **FASE A** DE TRANSICION.  ║
-- ║  NO declara cerrada la vulnerabilidad historica del PIN.              ║
-- ╚═══════════════════════════════════════════════════════════════════════╝
--
--   Lo que SI consigue Fase A:
--     * la infraestructura privada del PIN existe;
--     * se cierra el oraculo de validate_start_code (tres mensajes distintos
--       que filtraban la existencia de cualquier reserva, sin identidad y
--       sin rate limit);
--     * aparece rate limit con senal antifraude;
--     * queda registrado pin_validated_at como hecho propio.
--
--   Lo que NO consigue Fase A:
--     * el proveedor sigue pudiendo leer reservations.arrival_code.
--
--   La vulnerabilidad se cierra cuando se cumplan las TRES:
--     1. sale la actualizacion de cliente que usa client_get_event_pin
--        (requiere release de tienda: Daricefy NO tiene expo-updates, asi
--        que no hay canal OTA);
--     2. first_delivered_at indica que ESE evento ya recibio el PIN privado;
--     3. la validacion deja de aceptar arrival_code para ESE evento.
--
--   Reservaciones verdaderamente legacy con event_id IS NULL conservan su
--   mecanismo anterior de forma permanente.
--
--   FASE D es un cambio de UNA rama en group_validate_start_code, marcada
--   "FALLBACK LEGADO", y NO requiere release: se auto-gatea por evento con
--   first_delivered_at. La version de la app del PROVEEDOR es irrelevante
--   (mismo modal de 4 digitos, misma RPC, misma firma).
--
-- LO QUE ESTA MIGRACION NO HACE
--   * No toca release_half_on_arrival (ancla 1da363cc946cfef3df34d88c0f1c9f68).
--   * No toca release_group_earnings_atomic ni el gate de llegada.
--   * No toca payouts, comisiones, horas extra, Express, temporizador,
--     event_breaks, create_booking_with_event, 697/700.
--   * No toca reservations_group_update_safe (decision 2A).
--   * No revoca EXECUTE de ninguna funcion existente: blinda
--     validate_start_code POR DENTRO en lugar de quitarle el permiso, para no
--     repetir la ruptura de app instalada que dejo detenida a sql/697.
--   * No crea triggers sobre events: el PIN se crea de forma perezosa
--     (get-or-create) la primera vez que el cliente lo pide, asi no se toca
--     ninguna ruta de escritura existente.
--   * No impone orden entre llegada, PIN e inicio. Los dos arranques
--     automaticos siguen funcionando sin PIN.
--   * No genera PIN globalmente unico: la unicidad es por event_id (PK). Dos
--     eventos distintos pueden coincidir en 4 digitos sin consecuencia porque
--     la comparacion esta acotada al evento derivado de la reservacion. Al
--     ser PK, la generacion no puede colisionar ni necesita reintentos, lo
--     que elimina de raiz el defecto de generate_unique_arrival_code (que
--     tras 200 intentos puede devolver un duplicado en silencio).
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
  v_n   INT;
  v_md5 TEXT;
  r     RECORD;
BEGIN
  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema='public' AND table_name='reservations'
     AND column_name IN ('arrival_evidence','arrival_confirmed_by','pin_validated_at','started_by','ended_by');
  IF v_n <> 5 THEN
    RAISE EXCEPTION 'sql/740 no esta aplicada (% de 5 columnas). Abortando.', v_n;
  END IF;

  IF to_regclass('public.event_access_codes') IS NOT NULL
     OR to_regclass('public.event_pin_attempts') IS NOT NULL THEN
    RAISE EXCEPTION 'event_access_codes o event_pin_attempts ya existen. sql/742 parece aplicada. Abortando.';
  END IF;

  IF to_regprocedure('public.reservation_group_if_owner(uuid)') IS NULL THEN
    RAISE EXCEPTION 'Falta reservation_group_if_owner. Abortando.';
  END IF;
  IF to_regprocedure('public.log_fraud_signal(uuid,text,jsonb)') IS NULL THEN
    RAISE EXCEPTION 'Falta log_fraud_signal. Abortando.';
  END IF;
  IF to_regclass('public.financial_audit_logs') IS NULL THEN
    RAISE EXCEPTION 'Falta financial_audit_logs. Abortando.';
  END IF;
  IF to_regclass('public.events') IS NULL THEN
    RAISE EXCEPTION 'Falta public.events. Abortando.';
  END IF;

  -- Todo el modelo de ownership se apoya en esta funcion: debe seguir siendo
  -- exactamente la version fail-closed que audite.
  SELECT md5(p.prosrc) INTO v_md5
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='reservation_group_if_owner' LIMIT 1;
  IF v_md5 <> '4eb78870e482b7d21d5530e75ef6ff36' THEN
    RAISE EXCEPTION
      'reservation_group_if_owner cambio (md5 %). Esta migracion depende de su forma fail-closed. Abortando.', v_md5;
  END IF;

  -- Anclas anti-drift: financieras, automaticos y las 3 que esta migracion
  -- va a reemplazar (si ya cambiaron, produccion no es la que analice).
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
      ('group_confirm_arrival',         '9815a981e6ee1ddac507b3a610679f24'),
      ('group_validate_start_code',     'd6036cea6335c15eacf7f43c30130eb0'),
      ('validate_start_code',           'f7a67ea3012728f173a6b4bb1619aa10')
    ) AS t(nombre, md5_esperado)
  LOOP
    SELECT md5(p.prosrc) INTO v_md5
      FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname=r.nombre LIMIT 1;
    IF v_md5 IS NULL THEN
      RAISE EXCEPTION 'La funcion % no existe. Abortando.', r.nombre;
    END IF;
    IF v_md5 <> r.md5_esperado THEN
      RAISE EXCEPTION
        'DRIFT: % tiene md5 % y esperaba %. Produccion cambio desde el analisis. Abortando.',
        r.nombre, v_md5, r.md5_esperado;
    END IF;
  END LOOP;

  PERFORM set_config('daricefy.b742_tablas',
    (SELECT count(*)::text FROM pg_class WHERE relnamespace='public'::regnamespace AND relkind='r'), true);
  PERFORM set_config('daricefy.b742_fin',
    (SELECT count(*)::text FROM public.financial_audit_logs), true);
  PERFORM set_config('daricefy.b742_wtx',
    (SELECT count(*)::text FROM public.wallet_transactions), true);
  PERFORM set_config('daricefy.b742_pol_res',
    (SELECT count(*)::text FROM pg_policy WHERE polrelid='public.reservations'::regclass), true);
  PERFORM set_config('daricefy.b742_pol_eve',
    (SELECT count(*)::text FROM pg_policy WHERE polrelid='public.events'::regclass), true);

  RAISE NOTICE 'PREFLIGHT OK — sql/740 presente, 17 anclas md5 verificadas';
END
$pre$;

-- ═══════════════════════════════════════════════════════════════════════════
-- 1. TABLA PRIVADA DEL PIN
-- ═══════════════════════════════════════════════════════════════════════════
CREATE TABLE public.event_access_codes (
  event_id          uuid PRIMARY KEY REFERENCES public.events(id) ON DELETE CASCADE,
  code              text        NOT NULL,
  created_at        timestamptz NOT NULL DEFAULT now(),
  rotated_at        timestamptz,
  first_delivered_at timestamptz,
  CONSTRAINT chk_eac_code_4_digitos CHECK (code ~ '^[0-9]{4}$')
);

COMMENT ON TABLE public.event_access_codes IS
  'PIN privado por evento (1 evento = 1 PIN). SECRETO: cero acceso directo '
  'para anon y authenticated; solo las funciones SECURITY DEFINER de sql/742 '
  'lo tocan. El cliente lo obtiene por client_get_event_pin; el proveedor '
  'NUNCA puede leerlo, solo presentar un candidato a group_validate_start_code. '
  'Unicidad por event_id (PK), NO global.';

COMMENT ON COLUMN public.event_access_codes.code IS
  '4 digitos. La longitud la fija la UI actual (4 cajas de un digito en '
  'EventTimerScreen), asi que el espacio es de 10000 y el rate limit de '
  'event_pin_attempts es la defensa real.';

COMMENT ON COLUMN public.event_access_codes.rotated_at IS
  'Ultima rotacion explicita. Cambiar la fecha del evento NO rota el PIN '
  '(decision 5 del usuario): nada en esta migracion escribe esta columna de '
  'forma automatica.';

COMMENT ON COLUMN public.event_access_codes.first_delivered_at IS
  'Primera vez que client_get_event_pin entrego este PIN al cliente. '
  'IDEMPOTENTE: la segunda, tercera o decima lectura NO cambia el timestamp. '
  'ES LA SENAL DE VERSION DE LA APP DEL CLIENTE, y por eso existe: una app '
  'cliente vieja nunca llama a client_get_event_pin, asi que esta columna se '
  'queda en NULL y el fallback arrival_code sigue aceptado para ese evento. '
  'En cuanto una app cliente nueva pide el PIN, este sello permite que la '
  'FASE D deje de aceptar arrival_code SOLO para ese evento, sin dia de corte '
  'y sin romper versiones instaladas. La version de la app del PROVEEDOR es '
  'irrelevante: teclea 4 digitos en el mismo modal y llama la misma RPC.';

-- ═══════════════════════════════════════════════════════════════════════════
-- 2. TABLA PRIVADA DE INTENTOS (rate limit)
-- ═══════════════════════════════════════════════════════════════════════════
-- Clave por reservation_id, NO por event_id. Deliberado: si el contador
-- fuera del evento, el proveedor A podria agotar intentos y dejar bloqueado
-- al proveedor B del mismo evento. Keyeado por reservacion, y comprobando
-- ownership ANTES de tocarlo, nadie puede quemar los intentos de otro.
CREATE TABLE public.event_pin_attempts (
  reservation_id   uuid PRIMARY KEY REFERENCES public.reservations(id) ON DELETE CASCADE,
  failed_count     integer     NOT NULL DEFAULT 0,
  window_start     timestamptz NOT NULL DEFAULT now(),
  last_attempt_at  timestamptz,
  locked_until     timestamptz,
  CONSTRAINT chk_epa_failed_count CHECK (failed_count >= 0)
);

COMMENT ON TABLE public.event_pin_attempts IS
  'Rate limit de validacion de PIN. PRIVADA: cero acceso directo para anon y '
  'authenticated. Clave por reservation_id (no por event_id) a proposito: un '
  'proveedor no puede agotar los intentos de otro proveedor del mismo evento, '
  'y el ownership se comprueba ANTES de tocar el contador, asi que un tercero '
  'no puede incrementarlo en absoluto.';

-- ═══════════════════════════════════════════════════════════════════════════
-- 3. BLINDAJE DE ACL — la trampa de default privileges
-- ═══════════════════════════════════════════════════════════════════════════
-- Verificado en vivo 2026-10-03: en el esquema public hay default ACL que
-- conceden a toda tabla nueva
--     postgres       -> anon=rxtm    authenticated=arwdDxtm
--     supabase_admin -> anon=arwdDxtm authenticated=arwdDxtm
-- O sea: SELECT para anon y TODO (TRUNCATE incluido) para authenticated, sin
-- que esta migracion conceda nada. Hay que revocarlo explicitamente o la
-- tabla del PIN nace legible. Ya nos paso en la ronda 3.6.
REVOKE ALL ON TABLE public.event_access_codes FROM PUBLIC;
REVOKE ALL ON TABLE public.event_access_codes FROM anon;
REVOKE ALL ON TABLE public.event_access_codes FROM authenticated;
REVOKE ALL ON TABLE public.event_pin_attempts FROM PUBLIC;
REVOKE ALL ON TABLE public.event_pin_attempts FROM anon;
REVOKE ALL ON TABLE public.event_pin_attempts FROM authenticated;

-- service_role se deja sin privilegios de tabla tambien: nada fuera de las
-- funciones SECURITY DEFINER necesita tocar estas dos tablas.
REVOKE ALL ON TABLE public.event_access_codes FROM service_role;
REVOKE ALL ON TABLE public.event_pin_attempts FROM service_role;

-- RLS activo para que el canario C7 (0 tablas sin RLS) siga en cero.
-- CERO politicas a proposito. NO se usa FORCE ROW LEVEL SECURITY: FORCE
-- aplicaria tambien al dueno de la tabla y romperia las funciones SECURITY
-- DEFINER, que corren como ese dueno. Con cero grants, anon/authenticated ni
-- llegan a evaluar RLS.
ALTER TABLE public.event_access_codes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.event_pin_attempts ENABLE ROW LEVEL SECURITY;

-- ═══════════════════════════════════════════════════════════════════════════
-- 4. HELPERS INTERNOS (no alcanzables por anon ni authenticated)
-- ═══════════════════════════════════════════════════════════════════════════
-- search_path = pg_catalog, public en todas: pg_catalog primero evita que un
-- objeto de public pueda sombrear una funcion built-in, y todas las
-- referencias van calificadas de todos modos.

-- Get-or-create del PIN de un evento. No comprueba permisos: sus dos unicos
-- llamadores (client_get_event_pin) ya verificaron ownership del evento.
CREATE OR REPLACE FUNCTION public._event_pin_ensure(p_event_id uuid)
RETURNS text
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_code text;
BEGIN
  IF p_event_id IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT c.code INTO v_code
    FROM public.event_access_codes c
   WHERE c.event_id = p_event_id;
  IF v_code IS NOT NULL THEN
    RETURN v_code;
  END IF;

  -- PK = event_id, asi que no hay colision posible y no hace falta bucle.
  v_code := lpad((floor(random() * 10000))::int::text, 4, '0');

  BEGIN
    INSERT INTO public.event_access_codes (event_id, code)
    VALUES (p_event_id, v_code)
    ON CONFLICT (event_id) DO NOTHING;
  EXCEPTION WHEN foreign_key_violation THEN
    -- el evento no existe: no se filtra el motivo al llamador
    RETURN NULL;
  END;

  -- Si otra sesion gano la carrera, se devuelve el PIN que quedo: un evento
  -- tiene un solo PIN y nunca cambia por accidente.
  SELECT c.code INTO v_code
    FROM public.event_access_codes c
   WHERE c.event_id = p_event_id;

  RETURN v_code;
END
$$;

REVOKE ALL ON FUNCTION public._event_pin_ensure(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public._event_pin_ensure(uuid) FROM anon;
REVOKE ALL ON FUNCTION public._event_pin_ensure(uuid) FROM authenticated;

-- Registra un intento fallido y bloquea al llegar al tope. Solo se llama
-- DESPUES de haber verificado ownership, asi que un tercero no puede
-- incrementar el contador de nadie.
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
BEGIN
  INSERT INTO public.event_pin_attempts AS a
    (reservation_id, failed_count, window_start, last_attempt_at)
  VALUES (p_reservation_id, 1, now(), now())
  ON CONFLICT (reservation_id) DO UPDATE
    SET failed_count    = CASE WHEN a.window_start < now() - v_ventana THEN 1
                               ELSE a.failed_count + 1 END,
        window_start    = CASE WHEN a.window_start < now() - v_ventana THEN now()
                               ELSE a.window_start END,
        last_attempt_at = now()
  RETURNING a.failed_count INTO v_count;

  IF COALESCE(v_count, 0) >= v_max THEN
    UPDATE public.event_pin_attempts
       SET locked_until = now() + v_bloqueo
     WHERE reservation_id = p_reservation_id;

    -- Senal antifraude. log_fraud_signal escribe en fraud_signals, que tiene
    -- RLS con una sola politica de SELECT para admin: no la puede escribir
    -- nadie mas.
    IF p_uid IS NOT NULL THEN
      PERFORM public.log_fraud_signal(
        p_uid,
        'pin_brute_force',
        jsonb_build_object(
          'reservation_id', p_reservation_id,
          'failed_count',   v_count,
          'locked_minutes', 15));
    END IF;
  END IF;
END
$$;

REVOKE ALL ON FUNCTION public._pin_registra_fallo(uuid, uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public._pin_registra_fallo(uuid, uuid) FROM anon;
REVOKE ALL ON FUNCTION public._pin_registra_fallo(uuid, uuid) FROM authenticated;

-- ═══════════════════════════════════════════════════════════════════════════
-- 5. EL CLIENTE OBTIENE SU PIN (la unica lectura permitida del secreto)
-- ═══════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.client_get_event_pin(p_event_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid  uuid := auth.uid();
  v_ok   boolean;
  v_code text;
  -- Un unico error para todos los casos: no revela si el evento existe.
  v_err  jsonb := jsonb_build_object('ok', false, 'error', 'no_autorizado');
BEGIN
  IF v_uid IS NULL THEN
    RETURN v_err;
  END IF;

  -- Fail-closed: EXISTS(...) INTO boolean + IS NOT TRUE. Nunca NOT IN ni
  -- <> ni NOT (a OR b), que son las tres formas que fallaban abierto con
  -- operandos NULL en la ronda 3.6.
  SELECT EXISTS (
    SELECT 1 FROM public.events e
     WHERE e.id = p_event_id AND e.client_id = v_uid
  ) INTO v_ok;

  IF v_ok IS NOT TRUE THEN
    RETURN v_err;
  END IF;

  v_code := public._event_pin_ensure(p_event_id);
  IF v_code IS NULL THEN
    RETURN v_err;
  END IF;

  -- Sello de PRIMERA entrega, idempotente por el WHERE: la segunda, tercera
  -- o decima lectura no cambia el timestamp original. El filtro
  -- "first_delivered_at IS NULL" tambien serializa dos llamadas concurrentes
  -- (la segunda no encuentra fila que actualizar).
  -- Esto es lo que habilita la FASE D evento por evento.
  UPDATE public.event_access_codes
     SET first_delivered_at = now()
   WHERE event_id = p_event_id
     AND first_delivered_at IS NULL;

  RETURN jsonb_build_object('ok', true, 'pin', v_code);
END
$$;

-- service_role queda deliberadamente FUERA: esta funcion es fail-closed
-- sobre auth.uid(), que service_role no tiene, asi que el GRANT nunca
-- habria servido de nada y solo daba una impresion equivocada de acceso.
-- Verificado: service_role no es miembro de ningun rol, asi que no hereda
-- EXECUTE de authenticated. Si Admin alguna vez necesita consultar o rotar
-- un PIN, sera con una RPC propia, auditada y acotada por pais/rol.
REVOKE ALL ON FUNCTION public.client_get_event_pin(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.client_get_event_pin(uuid) FROM anon;
REVOKE ALL ON FUNCTION public.client_get_event_pin(uuid) FROM service_role;
GRANT EXECUTE ON FUNCTION public.client_get_event_pin(uuid) TO authenticated;

-- ═══════════════════════════════════════════════════════════════════════════
-- 6. VALIDACION DEL PIN POR EL PROVEEDOR
-- ═══════════════════════════════════════════════════════════════════════════
-- MISMA FIRMA que la version anterior: la app instalada sigue llamandola
-- igual y no hace falta cambio de UI.
--
-- Contrato con la app (EventTimerScreen.handleCodeSubmit): en el fallo lee
-- data.error y lo muestra tal cual, asi que el mensaje uniforme es texto
-- presentable. Ya NO se devuelve 'not_group_owner': distinguirlo le decia a
-- un atacante "esta reserva existe pero no es tuya", que es justamente el
-- oraculo que hay que cerrar (requisito 6).
CREATE OR REPLACE FUNCTION public.group_validate_start_code(p_reservation_id uuid, p_code text)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid     uuid := auth.uid();
  v_group   uuid;
  v_event   uuid;
  v_legacy  text;
  v_pin     text;
  v_code    text;
  v_lock    timestamptz;
  v_prev    timestamptz;
  v_match   text := NULL;
  -- Respuesta IDENTICA para: sin sesion, reservacion inexistente,
  -- reservacion ajena, codigo mal formado y codigo incorrecto.
  v_err     jsonb := jsonb_build_object('ok', false, 'error', 'Código inválido');
BEGIN
  -- ── 1. sesion (fail-closed) ───────────────────────────────────────────
  IF v_uid IS NULL THEN
    RETURN v_err;
  END IF;

  -- ── 2. OWNERSHIP ANTES DE TODO ────────────────────────────────────────
  -- reservation_group_if_owner exige auth.uid() IS NOT NULL AND
  -- g.owner_id = auth.uid(). Devuelve NULL si la reservacion no existe o no
  -- es del llamador: los dos casos dan la misma respuesta.
  -- Un tercero no llega ni al contador de intentos, asi que no puede
  -- bloquear a nadie ni aprender nada (requisitos 4, 11 y 12).
  v_group := public.reservation_group_if_owner(p_reservation_id);
  IF v_group IS NULL THEN
    RETURN v_err;
  END IF;

  -- ── 3. rate limit (solo alcanzable por el dueno de la reservacion) ────
  SELECT a.locked_until INTO v_lock
    FROM public.event_pin_attempts a
   WHERE a.reservation_id = p_reservation_id
   FOR UPDATE;

  IF v_lock IS NOT NULL AND v_lock > now() THEN
    RETURN jsonb_build_object('ok', false,
      'error', 'Demasiados intentos. Espera unos minutos e intenta de nuevo.');
  END IF;

  -- ── 4. normalizacion ──────────────────────────────────────────────────
  v_code := regexp_replace(COALESCE(p_code, ''), '[^0-9]', '', 'g');
  IF v_code !~ '^[0-9]{4}$' THEN
    PERFORM public._pin_registra_fallo(p_reservation_id, v_uid);
    RETURN v_err;
  END IF;

  -- ── 5. el evento se DERIVA server-side; el PIN jamas lo selecciona ────
  SELECT r.event_id, r.arrival_code, r.pin_validated_at
    INTO v_event, v_legacy, v_prev
    FROM public.reservations r
   WHERE r.id = p_reservation_id
   FOR UPDATE;

  -- ── 6. PIN privado de ESE evento (no se crea aqui: solo el cliente lo
  --       crea al pedirlo, asi un intento no materializa nada) ───────────
  IF v_event IS NOT NULL THEN
    SELECT c.code INTO v_pin
      FROM public.event_access_codes c
     WHERE c.event_id = v_event;
  END IF;

  -- ── 7. comparacion fail-closed ────────────────────────────────────────
  IF v_pin IS NOT NULL AND v_code = v_pin THEN
    v_match := 'event_pin';
  ELSIF v_legacy IS NOT NULL AND v_code = v_legacy THEN
    -- FALLBACK LEGADO — quitar esta rama cuando la UI del cliente muestre
    -- el PIN del evento. Es lo unico que mantiene vivo el inicio manual
    -- para la app instalada (y el unico mecanismo para reservaciones sin
    -- event_id, requisito 10).
    v_match := 'legacy';
  END IF;

  IF v_match IS NULL THEN
    PERFORM public._pin_registra_fallo(p_reservation_id, v_uid);
    RETURN v_err;
  END IF;

  -- ── 8. exito: IDEMPOTENTE ─────────────────────────────────────────────
  -- COALESCE conserva el primer timestamp: repetir un PIN correcto no
  -- reescribe pin_validated_at (requisito 13).
  --
  -- Validar el PIN NO es llegar (requisito 14): esta funcion no escribe
  -- ninguna columna de llegada, de verificacion de llegada, de GPS ni de
  -- pago. La postcondicion de sql/742 lo comprueba buscando esos nombres de
  -- columna dentro de este cuerpo, asi que no deben aparecer aqui NI EN
  -- COMENTARIOS. (Es la leccion de sql/733, que abortaba por su propio
  -- comentario.)
  UPDATE public.reservations
     SET pin_validated_at = COALESCE(pin_validated_at, now())
   WHERE id = p_reservation_id;

  DELETE FROM public.event_pin_attempts
   WHERE reservation_id = p_reservation_id;

  -- Registro autoritativo solo la primera vez.
  IF v_prev IS NULL THEN
    INSERT INTO public.financial_audit_logs
      (entity_type, entity_id, action, actor_id, actor_role, amount, notes)
    VALUES ('reservation', p_reservation_id, 'pin_validated', v_uid,
            COALESCE((SELECT pr.role FROM public.profiles pr WHERE pr.id = v_uid), 'group'),
            0,
            'PIN del evento validado para el inicio manual (origen: ' || v_match ||
            '). NO implica llegada, NI GPS verificado, NI pago autorizado.');
  END IF;

  RETURN jsonb_build_object('ok', true);
END
$$;

-- CREATE OR REPLACE conserva el ACL previo (authenticated=EXECUTE). Se
-- reafirma de todos modos y se cierra PUBLIC/anon explicitamente.
REVOKE ALL ON FUNCTION public.group_validate_start_code(uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.group_validate_start_code(uuid, text) FROM anon;
GRANT EXECUTE ON FUNCTION public.group_validate_start_code(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.group_validate_start_code(uuid, text) TO service_role;

-- ═══════════════════════════════════════════════════════════════════════════
-- 7. BLINDAJE DE validate_start_code (la primitiva insegura)
-- ═══════════════════════════════════════════════════════════════════════════
-- Antes: SECURITY DEFINER, authenticated=EXECUTE, SIN comprobacion de
-- identidad y con TRES mensajes distintos ('Reserva no encontrada',
-- 'Esta reserva no tiene codigo de inicio asignado', 'Codigo invalido') que
-- filtraban la existencia de cualquier reserva. Era un oraculo de 9000
-- combinaciones sin rate limit.
--
-- NO se le revoca EXECUTE: revocar es exactamente lo que dejo detenida a
-- sql/697 (rompe la app instalada sin OTA). Se blinda por dentro. La app no
-- la llama directamente: el unico llamador era group_validate_start_code.
-- validate_arrival_code NO se reanima.
CREATE OR REPLACE FUNCTION public.validate_start_code(p_reservation_id uuid, p_code text)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_err jsonb := jsonb_build_object('ok', false, 'error', 'Código inválido');
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN v_err;
  END IF;
  IF public.reservation_group_if_owner(p_reservation_id) IS NULL THEN
    RETURN v_err;
  END IF;
  -- Delega en la version con rate limit, PIN privado y errores uniformes.
  RETURN public.group_validate_start_code(p_reservation_id, p_code);
END
$$;

REVOKE ALL ON FUNCTION public.validate_start_code(uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.validate_start_code(uuid, text) FROM anon;
GRANT EXECUTE ON FUNCTION public.validate_start_code(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.validate_start_code(uuid, text) TO service_role;

-- ═══════════════════════════════════════════════════════════════════════════
-- 8. LLEGADA DEL PROVEEDOR — se conserva intacta, solo se sella la evidencia
-- ═══════════════════════════════════════════════════════════════════════════
-- release_half_on_arrival NO SE TOCA. Todos sus candados siguen dentro de
-- ella: umbral de 250 m, gps_required cuando el evento tiene coordenadas,
-- too_far, arrival_gps_verified=false + aviso a Admin cuando no hay
-- coordenadas, asiento de auditoria y notificacion al dueno del grupo.
-- Lo unico que cambia en el wrapper es que, DESPUES de que la primitiva
-- acepto la llegada, se sella la evidencia espejo.
CREATE OR REPLACE FUNCTION public.group_confirm_arrival(
  p_reservation_id uuid,
  p_lat double precision DEFAULT NULL::double precision,
  p_lng double precision DEFAULT NULL::double precision)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_group uuid;
  v_uid   uuid := auth.uid();
  v_res   jsonb;
BEGIN
  v_group := public.reservation_group_if_owner(p_reservation_id);
  IF v_group IS NULL THEN
    -- Se conserva 'not_group_owner' tal cual: la app lo traduce a
    -- "Esta reserva no es de tu grupo" y la llegada no es un secreto, asi
    -- que no es un oraculo de PIN.
    RETURN jsonb_build_object('ok', false, 'error', 'not_group_owner');
  END IF;

  v_res := public.release_half_on_arrival(p_reservation_id, p_lat, p_lng);

  -- Solo si la primitiva ACEPTO la llegada. COALESCE para no sobreescribir
  -- una evidencia ya sellada (idempotente).
  IF COALESCE((v_res->>'ok')::boolean, false) THEN
    UPDATE public.reservations
       SET arrival_evidence     = COALESCE(arrival_evidence, 'group_confirm'),
           arrival_confirmed_by = COALESCE(arrival_confirmed_by, v_uid)
     WHERE id = p_reservation_id;
  END IF;

  RETURN v_res;
END
$$;

REVOKE ALL ON FUNCTION public.group_confirm_arrival(uuid, double precision, double precision) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.group_confirm_arrival(uuid, double precision, double precision) FROM anon;
GRANT EXECUTE ON FUNCTION public.group_confirm_arrival(uuid, double precision, double precision) TO authenticated;
GRANT EXECUTE ON FUNCTION public.group_confirm_arrival(uuid, double precision, double precision) TO service_role;

-- ═══════════════════════════════════════════════════════════════════════════
-- 9. CONCIERGE SIN CUENTA — el cliente confirma la llegada
-- ═══════════════════════════════════════════════════════════════════════════
-- NO pasa por release_half_on_arrival: esa funcion exige GPS cuando el
-- evento tiene coordenadas (gps_required) y aqui no hay GPS del proveedor.
-- Usar el GPS del cliente seria fingir que la registro el proveedor.
--
-- DISCRIMINADOR CANONICO: g.concierge_mode IS TRUE
--
-- Auditado en produccion el 2026-10-03, y descarta owner_id IS NULL:
--   * 15 de 17 grupos tienen concierge_mode = true
--   * 0 tienen owner_id IS NULL  (admin_approve_provider_application SIEMPRE
--     inserta el grupo con owner_id, asi que esa condicion era imposible)
--   * los 15 concierge tienen cuenta y NINGUNO ha iniciado sesion jamas
--   * los 2 no-concierge si han iniciado sesion
--
-- concierge_mode es el discriminador que ya usa todo el flujo Admin:
--   admin_get_concierge_live_reservations  WHERE g.concierge_mode = true
--   admin_get_concierge_quotes             WHERE g.concierge_mode = true
--   admin_respond_quote                    IF NOT concierge_mode -> rechaza
--   notify_quote_request                    si es concierge, NO notifica al dueno
--
-- Y es confiable: esta en la lista de columnas protegidas de
-- guard_group_platform_columns (trigger trg_00_guard_platform_columns, activo
-- sobre groups), asi que un grupo no puede cambiarse su propio
-- concierge_mode. Es NOT NULL DEFAULT false, asi que IS NOT TRUE no puede
-- fallar abierto.
--
-- LAS TRES GUARDAS POR RESERVACION son proteccion adicional, NO una
-- definicion alternativa de concierge: si esa reservacion demuestra que el
-- proveedor esta operando con su propia app, el cliente ya no debe poder
-- usar la via concierge. Si algun dia un concierge pasa a autonomo,
-- concierge_mode cambia a false y eso SOLO ya cierra el camino: no
-- dependemos de las senales indirectas.
--
-- Esta migracion NO cambia concierge_mode de nadie ni implementa transiciones
-- concierge/autonomo.
CREATE OR REPLACE FUNCTION public.client_confirm_provider_arrival(p_reservation_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid        uuid := auth.uid();
  v_client     uuid;
  v_event      uuid;
  v_status     text;
  v_fecha      date;
  v_llegada    timestamptz;
  v_concierge  boolean;
  v_en_ruta    timestamptz;
  v_pin_val    timestamptz;
  v_autorizado boolean;
  v_hoy        date;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'no_autorizado');
  END IF;

  SELECT r.client_id, r.event_id, r.status, r.event_date, r.group_arrived_at,
         r.group_en_route_at, r.pin_validated_at, g.concierge_mode
    INTO v_client, v_event, v_status, v_fecha, v_llegada,
         v_en_ruta, v_pin_val, v_concierge
    FROM public.reservations r
    JOIN public.groups g ON g.id = r.group_id
   WHERE r.id = p_reservation_id
   FOR UPDATE OF r;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'no_autorizado');
  END IF;

  -- Fail-closed: cliente de la reservacion, o dueno del evento al que
  -- pertenece. Nunca sobre reservaciones de otro.
  SELECT (v_client = v_uid)
      OR (v_event IS NOT NULL AND EXISTS (
            SELECT 1 FROM public.events e
             WHERE e.id = v_event AND e.client_id = v_uid))
    INTO v_autorizado;

  IF v_autorizado IS NOT TRUE THEN
    RETURN jsonb_build_object('ok', false, 'error', 'no_autorizado');
  END IF;

  -- ── REQUISITO PRINCIPAL: el flag de plataforma ─────────────────────────
  -- Solo proveedores en modo concierge administrado. Un proveedor autonomo
  -- tiene su propia via (app + GPS + PIN) y NO debe recibir tambien la via
  -- de confirmacion por cliente. concierge_mode es NOT NULL DEFAULT false,
  -- asi que IS NOT TRUE es fail-closed.
  IF v_concierge IS NOT TRUE THEN
    RETURN jsonb_build_object('ok', false, 'error', 'proveedor_no_concierge');
  END IF;

  -- ── PROTECCION ADICIONAL POR RESERVACION ───────────────────────────────
  -- No redefine que es concierge: solo cierra la via del cliente cuando ESTA
  -- reservacion demuestra que el proveedor esta operando con su propia app.
  IF v_en_ruta IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'proveedor_operando_en_app',
                              'senal', 'en_ruta');
  END IF;
  IF v_pin_val IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'proveedor_operando_en_app',
                              'senal', 'pin_validado');
  END IF;

  -- Idempotente, y el cliente NO puede deshacer una llegada ya registrada:
  -- la llegada abre el gate del pago y revertirla seria extorsionable.
  IF v_llegada IS NOT NULL THEN
    RETURN jsonb_build_object('ok', true, 'skipped', true, 'reason', 'ya_registrada');
  END IF;

  IF v_status IS NULL OR v_status NOT IN ('confirmed', 'accepted', 'in_progress') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'estado_no_permite');
  END IF;

  -- Ventana: mismo pre-filtro de fecha LOCAL que usa auto_start_due_events,
  -- para no inventar logica de zona horaria nueva.
  v_hoy := (now() AT TIME ZONE 'America/Mexico_City')::date;
  IF v_fecha IS NULL OR v_fecha < v_hoy - 1 OR v_fecha > v_hoy THEN
    RETURN jsonb_build_object('ok', false, 'error', 'fuera_de_ventana');
  END IF;

  -- group_arrived_at es la llegada canonica (la leen 14 consumidores, y
  -- dejarla en NULL haria que mark_abandoned_reservations cancelara la
  -- reservacion como no_show_grupo con payout_status='blocked', que no tiene
  -- camino de regreso).
  -- NO se escribe arrival_verified: sigue siendo exclusivo de Admin.
  -- NO se inventan coordenadas.
  UPDATE public.reservations
     SET group_arrived_at     = now(),
         arrival_evidence     = 'client_confirm',
         arrival_confirmed_by = v_uid,
         arrival_gps_verified = false,
         updated_at           = now()
   WHERE id = p_reservation_id;

  INSERT INTO public.financial_audit_logs
    (entity_type, entity_id, action, actor_id, actor_role, amount, notes)
  VALUES ('reservation', p_reservation_id, 'arrival_marked_by_client', v_uid, 'client', 0,
          'El cliente confirmo la llegada de un concierge sin cuenta. Sin GPS: '
          'no se inventan coordenadas y arrival_gps_verified queda en false. '
          'NO se escribio arrival_verified (exclusivo de Admin). El dinero se '
          'libera al FINALIZAR por la cadena existente, sin cambios.');

  RETURN jsonb_build_object('ok', true, 'arrival_evidence', 'client_confirm');
END
$$;

REVOKE ALL ON FUNCTION public.client_confirm_provider_arrival(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.client_confirm_provider_arrival(uuid) FROM anon;
GRANT EXECUTE ON FUNCTION public.client_confirm_provider_arrival(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.client_confirm_provider_arrival(uuid) TO service_role;

-- ═══════════════════════════════════════════════════════════════════════════
-- POSTCONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $post$
DECLARE
  v_n     INT;
  v_txt   TEXT;
  v_esp   INT;
  r       RECORD;
BEGIN
  -- ── 1. Las dos tablas existen, con RLS y CERO politicas ───────────────
  IF to_regclass('public.event_access_codes') IS NULL
     OR to_regclass('public.event_pin_attempts') IS NULL THEN
    RAISE EXCEPTION 'Falta alguna de las dos tablas nuevas. Abortando.';
  END IF;

  FOR r IN SELECT unnest(ARRAY['event_access_codes','event_pin_attempts']) AS t
  LOOP
    IF NOT (SELECT relrowsecurity FROM pg_class
             WHERE oid = ('public.' || r.t)::regclass) THEN
      RAISE EXCEPTION '% quedo sin RLS. Abortando.', r.t;
    END IF;
    -- FORCE RLS romperia las funciones SECDEF (aplica al dueno): debe estar OFF
    IF (SELECT relforcerowsecurity FROM pg_class
         WHERE oid = ('public.' || r.t)::regclass) THEN
      RAISE EXCEPTION '% tiene FORCE RLS y romperia las funciones SECURITY DEFINER. Abortando.', r.t;
    END IF;
    SELECT count(*) INTO v_n FROM pg_policy
     WHERE polrelid = ('public.' || r.t)::regclass;
    IF v_n <> 0 THEN
      RAISE EXCEPTION '% tiene % politicas y debe tener 0. Abortando.', r.t, v_n;
    END IF;
  END LOOP;

  -- ── 2. CERO privilegios de tabla para anon y authenticated ────────────
  -- Esta es LA prueba de la trampa de default privileges.
  --
  -- Se usa has_table_privilege y NO information_schema: esa vista puede no
  -- reflejar privilegios heredados de PUBLIC, mientras has_table_privilege
  -- resuelve el privilegio EFECTIVO (directo + via PUBLIC + via herencia de
  -- roles). Es la unica comprobacion que de verdad cierra esta trampa.
  -- service_role incluido: aprobado service_role -> NADA. Nota: service_role
  -- tiene bypassrls=true, pero eso no le sirve de nada aqui porque el
  -- privilegio de TABLA se comprueba antes e independientemente de RLS.
  FOR r IN
    SELECT t.tabla, g.rol, p.priv
      FROM unnest(ARRAY['event_access_codes','event_pin_attempts']) AS t(tabla)
     CROSS JOIN unnest(ARRAY['anon','authenticated','service_role']) AS g(rol)
     CROSS JOIN unnest(ARRAY['SELECT','INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER']) AS p(priv)
  LOOP
    IF has_table_privilege(r.rol, ('public.' || r.tabla)::regclass, r.priv) THEN
      RAISE EXCEPTION
        'La tabla privada %.% quedo con % para %. Los default privileges se colaron. Abortando.',
        'public', r.tabla, r.priv, r.rol;
    END IF;
  END LOOP;

  -- Tampoco por columna (un grant por columna burlaria el chequeo de tabla)
  SELECT count(*) INTO v_n
    FROM information_schema.column_privileges
   WHERE table_schema='public'
     AND table_name IN ('event_access_codes','event_pin_attempts')
     AND grantee IN ('anon','authenticated','PUBLIC');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Hay % privilegios POR COLUMNA sobre las tablas del PIN. Abortando.', v_n;
  END IF;

  -- ── 3. Las 6 funciones existen con la firma esperada ──────────────────
  FOR r IN SELECT unnest(ARRAY[
      'public._event_pin_ensure(uuid)',
      'public._pin_registra_fallo(uuid,uuid)',
      'public.client_get_event_pin(uuid)',
      'public.group_validate_start_code(uuid,text)',
      'public.validate_start_code(uuid,text)',
      'public.group_confirm_arrival(uuid,double precision,double precision)',
      'public.client_confirm_provider_arrival(uuid)']) AS f
  LOOP
    IF to_regprocedure(r.f) IS NULL THEN
      RAISE EXCEPTION 'Falta la funcion %. Abortando.', r.f;
    END IF;
  END LOOP;

  -- ── 4. Todas SECURITY DEFINER y con search_path fijado ────────────────
  FOR r IN
    SELECT p.proname, p.prosecdef, COALESCE(array_to_string(p.proconfig, ','), '') AS cfg
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN ('_event_pin_ensure','_pin_registra_fallo','client_get_event_pin',
                         'group_validate_start_code','validate_start_code',
                         'group_confirm_arrival','client_confirm_provider_arrival')
  LOOP
    IF NOT r.prosecdef THEN
      RAISE EXCEPTION '% no quedo SECURITY DEFINER. Abortando.', r.proname;
    END IF;
    IF r.cfg NOT LIKE '%search_path=%' THEN
      RAISE EXCEPTION '% quedo sin search_path fijado. Abortando.', r.proname;
    END IF;
    IF r.cfg NOT LIKE '%pg_catalog%' THEN
      RAISE EXCEPTION
        '% tiene search_path sin pg_catalog delante (%). Abortando.', r.proname, r.cfg;
    END IF;
  END LOOP;

  -- ── 5. ACL de funciones (privilegio EFECTIVO, incluido lo heredado de
  --       PUBLIC: una funcion nueva nace con EXECUTE para PUBLIC) ────────
  FOR r IN
    SELECT f.firma, g.rol
      FROM unnest(ARRAY['public._event_pin_ensure(uuid)',
                        'public._pin_registra_fallo(uuid,uuid)']) AS f(firma)
     CROSS JOIN unnest(ARRAY['anon','authenticated']) AS g(rol)
  LOOP
    IF has_function_privilege(r.rol, r.firma, 'EXECUTE') THEN
      RAISE EXCEPTION
        'El helper interno % quedo ejecutable por %. Abortando.', r.firma, r.rol;
    END IF;
  END LOOP;

  -- anon no debe poder ejecutar NINGUNA de las RPC
  FOR r IN
    SELECT unnest(ARRAY['public.client_get_event_pin(uuid)',
                        'public.group_validate_start_code(uuid,text)',
                        'public.validate_start_code(uuid,text)',
                        'public.group_confirm_arrival(uuid,double precision,double precision)',
                        'public.client_confirm_provider_arrival(uuid)']) AS firma
  LOOP
    IF has_function_privilege('anon', r.firma, 'EXECUTE') THEN
      RAISE EXCEPTION 'anon puede ejecutar %. Abortando.', r.firma;
    END IF;
    -- y authenticated SI debe poder, o la app instalada se rompe
    IF NOT has_function_privilege('authenticated', r.firma, 'EXECUTE') THEN
      RAISE EXCEPTION
        'authenticated NO puede ejecutar %. La app instalada se romperia. Abortando.', r.firma;
    END IF;
  END LOOP;

  -- ── 6. La validacion del PIN NO escribe la llegada (requisito 14) ─────
  SELECT p.prosrc INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='group_validate_start_code' LIMIT 1;
  IF v_txt LIKE '%group_arrived_at%' THEN
    RAISE EXCEPTION
      'group_validate_start_code menciona group_arrived_at. Validar el PIN no es llegar. Abortando.';
  END IF;
  IF v_txt LIKE '%arrival_verified%' OR v_txt LIKE '%payout%' THEN
    RAISE EXCEPTION 'group_validate_start_code toca llegada verificada o payout. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%reservation_group_if_owner%' THEN
    RAISE EXCEPTION 'group_validate_start_code no comprueba ownership. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%COALESCE(pin_validated_at, now())%' THEN
    RAISE EXCEPTION 'group_validate_start_code no es idempotente en pin_validated_at. Abortando.';
  END IF;

  -- El error uniforme: un solo literal de error de codigo en todo el cuerpo
  SELECT count(*) INTO v_n FROM regexp_matches(v_txt, 'Código inválido', 'g');
  IF v_n <> 1 THEN
    RAISE EXCEPTION
      'Esperaba UN solo literal de error uniforme y hay %. Puede haber oraculo. Abortando.', v_n;
  END IF;
  IF v_txt LIKE '%not_group_owner%' THEN
    RAISE EXCEPTION
      'group_validate_start_code aun devuelve not_group_owner: es un oraculo de existencia. Abortando.';
  END IF;

  -- ── 7. El cliente nunca escribe GPS ni arrival_verified ───────────────
  SELECT p.prosrc INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='client_confirm_provider_arrival' LIMIT 1;
  IF v_txt LIKE '%arrival_lat%' OR v_txt LIKE '%arrival_lng%'
     OR v_txt LIKE '%arrival_distance_m%' THEN
    RAISE EXCEPTION 'client_confirm_provider_arrival inventa coordenadas. Abortando.';
  END IF;
  IF v_txt ~ 'SET[^;]*arrival_verified' THEN
    RAISE EXCEPTION 'client_confirm_provider_arrival escribe arrival_verified. Abortando.';
  END IF;
  IF v_txt LIKE '%release_half_on_arrival%' OR v_txt LIKE '%release_group_earnings%' THEN
    RAISE EXCEPTION 'client_confirm_provider_arrival llama a la cadena financiera. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%arrival_gps_verified = false%' THEN
    RAISE EXCEPTION 'client_confirm_provider_arrival no marca arrival_gps_verified=false. Abortando.';
  END IF;
  -- REQUISITO PRINCIPAL: el flag de plataforma. Se lee g.concierge_mode en
  -- el SELECT y se evalua fail-closed con IS NOT TRUE.
  IF v_txt NOT LIKE '%g.concierge_mode%' OR v_txt NOT LIKE '%v_concierge IS NOT TRUE%' THEN
    RAISE EXCEPTION
      'client_confirm_provider_arrival no exige concierge_mode como requisito principal. Abortando.';
  END IF;
  -- Y NO debe haber vuelto al discriminador descartado.
  IF v_txt LIKE '%owner_id%' THEN
    RAISE EXCEPTION
      'client_confirm_provider_arrival volvio a usar owner_id, que quedo descartado (0 de 17 grupos). Abortando.';
  END IF;
  -- Las tres guardas por reservacion
  IF v_txt NOT LIKE '%v_en_ruta IS NOT NULL%' THEN
    RAISE EXCEPTION 'Falta la guarda de group_en_route_at. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%v_pin_val IS NOT NULL%' THEN
    RAISE EXCEPTION 'Falta la guarda de pin_validated_at. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%v_llegada IS NOT NULL%' THEN
    RAISE EXCEPTION 'Falta la guarda de idempotencia de la llegada. Abortando.';
  END IF;
  -- Esta migracion NO cambia concierge_mode de nadie
  IF v_txt ~ 'SET[^;]*concierge_mode' THEN
    RAISE EXCEPTION 'client_confirm_provider_arrival escribe concierge_mode. Abortando.';
  END IF;

  -- ── 8. El wrapper de llegada conserva la primitiva ────────────────────
  SELECT p.prosrc INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='group_confirm_arrival' LIMIT 1;
  IF v_txt NOT LIKE '%release_half_on_arrival%' THEN
    RAISE EXCEPTION 'group_confirm_arrival dejo de delegar en release_half_on_arrival. Abortando.';
  END IF;
  IF v_txt LIKE '%250%' OR v_txt LIKE '%gps_required%' OR v_txt LIKE '%too_far%' THEN
    RAISE EXCEPTION
      'group_confirm_arrival reimplementa candados GPS que deben vivir en la primitiva. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%not_group_owner%' THEN
    RAISE EXCEPTION 'group_confirm_arrival perdio su contrato not_group_owner con la app. Abortando.';
  END IF;

  -- ── 9. NADA financiero cambio ─────────────────────────────────────────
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
      ('reservation_group_if_owner',    '4eb78870e482b7d21d5530e75ef6ff36')
    ) AS t(nombre, md5_esperado)
  LOOP
    SELECT md5(p.prosrc) INTO v_txt
      FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname=r.nombre LIMIT 1;
    IF v_txt IS DISTINCT FROM r.md5_esperado THEN
      RAISE EXCEPTION 'La funcion % cambio. sql/742 no debe tocarla. Abortando.', r.nombre;
    END IF;
  END LOOP;

  SELECT p.prosrc INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='release_group_earnings_atomic' LIMIT 1;
  IF v_txt NOT LIKE '%no_arrival_verification%' THEN
    RAISE EXCEPTION 'El gate de llegada desaparecio del motor de pagos. Abortando.';
  END IF;

  -- ── 10. No se tocaron politicas de reservations ni de events ──────────
  v_esp := current_setting('daricefy.b742_pol_res')::int;
  SELECT count(*) INTO v_n FROM pg_policy WHERE polrelid='public.reservations'::regclass;
  IF v_n <> v_esp THEN
    RAISE EXCEPTION 'Las politicas de reservations pasaron de % a %. Abortando.', v_esp, v_n;
  END IF;

  v_esp := current_setting('daricefy.b742_pol_eve')::int;
  SELECT count(*) INTO v_n FROM pg_policy WHERE polrelid='public.events'::regclass;
  IF v_n <> v_esp THEN
    RAISE EXCEPTION 'Las politicas de events pasaron de % a %. Abortando.', v_esp, v_n;
  END IF;

  -- ── 11. CANARIOS ──────────────────────────────────────────────────────
  SELECT count(*) INTO v_n
    FROM information_schema.role_table_grants
   WHERE table_schema='public' AND privilege_type='TRUNCATE'
     AND grantee IN ('anon','authenticated');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'C5: TRUNCATE anon/authenticated es % y debe ser 0. Abortando.', v_n;
  END IF;

  SELECT count(*) INTO v_n
    FROM pg_class
   WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'C7: hay % tablas sin RLS. Abortando.', v_n;
  END IF;

  v_esp := current_setting('daricefy.b742_tablas')::int;
  SELECT count(*) INTO v_n
    FROM pg_class WHERE relnamespace='public'::regnamespace AND relkind='r';
  IF v_n <> v_esp + 2 THEN
    RAISE EXCEPTION 'Esperaba % tablas (+2) y hay %. Abortando.', v_esp + 2, v_n;
  END IF;

  -- ── 12. No se movio dinero durante la migracion ───────────────────────
  IF (SELECT count(*) FROM public.wallet_transactions)
     <> current_setting('daricefy.b742_wtx')::bigint THEN
    RAISE EXCEPTION 'Cambio wallet_transactions durante la migracion. Abortando.';
  END IF;
  IF (SELECT count(*) FROM public.financial_audit_logs)
     <> current_setting('daricefy.b742_fin')::bigint THEN
    RAISE EXCEPTION 'Aparecieron asientos financieros durante la migracion. Abortando.';
  END IF;

  -- ── 13. El PIN nace vacio: nada se materializo solo ───────────────────
  SELECT count(*) INTO v_n FROM public.event_access_codes;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'event_access_codes nace con % filas y debe nacer vacia. Abortando.', v_n;
  END IF;

  -- ── 14. first_delivered_at: la senal que habilita la FASE D ───────────
  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema='public' AND table_name='event_access_codes'
     AND column_name='first_delivered_at'
     AND data_type='timestamp with time zone'
     AND is_nullable='YES' AND column_default IS NULL;
  IF v_n <> 1 THEN
    RAISE EXCEPTION
      'Falta first_delivered_at timestamptz nullable sin default en event_access_codes. Abortando.';
  END IF;

  SELECT p.prosrc INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='client_get_event_pin' LIMIT 1;
  IF v_txt NOT LIKE '%SET first_delivered_at = now()%' THEN
    RAISE EXCEPTION 'client_get_event_pin no sella first_delivered_at. Abortando.';
  END IF;
  -- Idempotencia: el sello SOLO se escribe cuando aun esta en NULL.
  IF v_txt NOT LIKE '%AND first_delivered_at IS NULL%' THEN
    RAISE EXCEPTION
      'El sello de first_delivered_at no es idempotente: falta el filtro IS NULL. Abortando.';
  END IF;
  -- Nadie mas debe escribirlo
  SELECT string_agg(p.proname, ', ' ORDER BY p.proname) INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.prosrc ~ 'SET first_delivered_at';
  IF v_txt IS DISTINCT FROM 'client_get_event_pin' THEN
    RAISE EXCEPTION
      'first_delivered_at lo escriben: %. Solo debe escribirlo client_get_event_pin. Abortando.', v_txt;
  END IF;

  -- ── 15. service_role NO puede ejecutar la lectura del PIN ─────────────
  -- Es fail-closed sobre auth.uid(), que service_role no tiene, asi que el
  -- GRANT era inutil y enganoso. Verificado: service_role no es miembro de
  -- ningun rol, asi que no hereda EXECUTE de authenticated.
  IF has_function_privilege('service_role', 'public.client_get_event_pin(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION
      'service_role puede ejecutar client_get_event_pin y no debe (minimo privilegio). Abortando.';
  END IF;

  RAISE NOTICE 'sql/742 OK — 2 tablas privadas, 7 funciones, ACL cerrada, nada financiero tocado';
END
$post$;

COMMIT;
