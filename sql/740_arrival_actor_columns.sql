-- ═══════════════════════════════════════════════════════════════════════════
-- sql/740 — Columnas espejo de actor/evidencia en reservations
-- ═══════════════════════════════════════════════════════════════════════════
-- PROPOSITO
--   Agregar cinco columnas NULLABLE a public.reservations para poder
--   reconstruir el historial de un servicio:
--
--     en camino -> llegada -> PIN validado -> inicio -> fin -> duracion real
--
--   Las dos primeras etapas YA existen (group_en_route_at, group_arrived_at).
--   Esta migracion agrega lo que falta: quien y con que evidencia.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- ADVERTENCIA DE SEGURIDAD — LEER ANTES DE USAR ESTAS COLUMNAS
-- ─────────────────────────────────────────────────────────────────────────────
--   Estas cinco columnas son ESPEJO (denormalizacion) para producto y UI.
--   NO son evidencia autoritativa de autorizacion.
--
--   Razon concreta y verificada: la politica reservations_group_update_safe
--   es
--       EXISTS (SELECT 1 FROM groups
--                WHERE id = reservations.group_id AND owner_id = auth.uid())
--   y NO restringe columnas. Con authenticated=UPDATE a nivel de tabla, el
--   dueno de un grupo puede hacer UPDATE directo sobre cualquier columna de
--   SU PROPIA reservacion — incluidas estas cinco, group_arrived_at y
--   arrival_gps_verified. Es el mismo bloqueo documentado desde 2026-09-27
--   cuya correccion (sql/697) sigue detenida por falta de OTA.
--
--   Por eso el registro autoritativo de "quien hizo que" es
--   public.financial_audit_logs, que tiene RLS activo con una sola politica
--   (admin_read_fin_audit, de SELECT) y NINGUNA politica de INSERT: solo las
--   funciones SECURITY DEFINER pueden escribir ahi.
--
--   Esta migracion NO intenta arreglar reservations_group_update_safe.
--   Decision explicita del usuario (2A): no se toca en esta etapa.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LO QUE ESTA MIGRACION NO HACE
-- ─────────────────────────────────────────────────────────────────────────────
--   * No crea ni modifica NINGUNA funcion.
--   * No toca release_half_on_arrival, release_group_earnings_atomic,
--     payouts, comisiones, horas extra, Express, temporizador ni event_breaks.
--   * No toca el gate financiero
--       IF NOT (group_arrived_at IS NOT NULL OR COALESCE(arrival_verified,false))
--     que vive dentro de release_group_earnings_atomic.
--   * No cambia RLS, politicas ni grants de ninguna tabla.
--   * No impone ningun orden entre llegada / PIN / inicio. Hoy la BD no lo
--     impone (start_event no menciona group_arrived_at) y hay dos arranques
--     automaticos que no usan PIN. Se conserva tal cual.
--   * No crea indices: ninguna de las cinco columnas se usa para filtrar.
--
-- EFECTO ESPERADO
--   reservations pasa de N a N+5 columnas. 0 filas modificadas.
--   (Al momento de escribir esto, public.reservations tiene 0 filas.)
--
-- CRITERIO DE PARO
--   Cualquier RAISE EXCEPTION aborta la transaccion completa. Si eso pasa,
--   NO reintentar y NO reparar produccion a mano: reportar.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

-- ───────────────────────────────────────────────────────────────────────────
-- PREFLIGHT
-- ───────────────────────────────────────────────────────────────────────────
DO $pre$
DECLARE
  v_n      INT;
  v_filas  BIGINT;
  v_cols   INT;
BEGIN
  IF to_regclass('public.reservations') IS NULL THEN
    RAISE EXCEPTION 'public.reservations no existe. Abortando.';
  END IF;
  IF to_regclass('public.profiles') IS NULL THEN
    RAISE EXCEPTION 'public.profiles no existe y es el destino de las FK. Abortando.';
  END IF;

  -- Las cinco columnas no deben existir todavia. Si alguna existe, esta
  -- migracion ya corrio (o alguien la agrego a mano) y hay que decidir a
  -- conciencia, no re-aplicar a ciegas.
  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'reservations'
     AND column_name IN ('arrival_evidence','arrival_confirmed_by',
                         'pin_validated_at','started_by','ended_by');
  IF v_n <> 0 THEN
    RAISE EXCEPTION
      'Ya existen % de las 5 columnas nuevas en reservations. sql/740 parece aplicada. Abortando.', v_n;
  END IF;

  -- Las columnas en las que esta migracion se APOYA deben existir tal cual.
  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'reservations'
     AND column_name IN ('group_arrived_at','group_en_route_at','arrival_verified',
                         'arrival_gps_verified','event_started_at','event_ended_at',
                         'actual_duration_minutes','arrival_code');
  IF v_n <> 8 THEN
    RAISE EXCEPTION
      'Esperaba las 8 columnas preexistentes del historial y encontre %. El esquema cambio. Abortando.', v_n;
  END IF;

  -- Linea base que las postcondiciones volveran a medir.
  SELECT count(*) INTO v_filas FROM public.reservations;
  SELECT count(*) INTO v_cols
    FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'reservations';

  PERFORM set_config('daricefy.b740_filas', v_filas::text, true);
  PERFORM set_config('daricefy.b740_cols',  v_cols::text,  true);

  -- Linea base de los grants de la tabla: esta migracion NO debe moverlos.
  SELECT count(*) INTO v_n
    FROM information_schema.role_table_grants
   WHERE table_schema = 'public' AND table_name = 'reservations';
  PERFORM set_config('daricefy.b740_grants', v_n::text, true);

  RAISE NOTICE 'PREFLIGHT OK — reservations: % filas, % columnas, % grants',
    v_filas, v_cols, v_n;
END
$pre$;

-- ───────────────────────────────────────────────────────────────────────────
-- 1. LAS CINCO COLUMNAS
-- ───────────────────────────────────────────────────────────────────────────
-- Todas NULLABLE y SIN DEFAULT a proposito: ninguna fila existente se
-- reescribe, y NULL es un valor honesto que significa "no se registro" o
-- "se registro antes de esta migracion y el origen no se puede determinar".
ALTER TABLE public.reservations
  ADD COLUMN arrival_evidence     text,
  ADD COLUMN arrival_confirmed_by uuid,
  ADD COLUMN pin_validated_at     timestamptz,
  ADD COLUMN started_by           uuid,
  ADD COLUMN ended_by             uuid;

-- ───────────────────────────────────────────────────────────────────────────
-- 2. DOMINIO CERRADO DE arrival_evidence
-- ───────────────────────────────────────────────────────────────────────────
-- Tres valores, mas NULL. Deliberadamente NO incluye 'provider_pin':
-- el PIN se valida en el INICIO, por otra RPC, despues de la llegada y a
-- veces sin que haya llegada registrada. Nunca es evidencia de llegada.
--
-- Tampoco codifica el matiz de GPS: eso ya lo dicen arrival_gps_verified y
-- arrival_distance_m. Dos columnas diciendo lo mismo se desincronizan.
ALTER TABLE public.reservations
  ADD CONSTRAINT chk_res_arrival_evidence
  CHECK (arrival_evidence IS NULL
         OR arrival_evidence IN ('group_confirm','client_confirm','admin'));

-- ───────────────────────────────────────────────────────────────────────────
-- 3. INTEGRIDAD REFERENCIAL DE LOS ACTORES
-- ───────────────────────────────────────────────────────────────────────────
-- uuid con FK, siguiendo el patron de released_by (uuid) y NO el de
-- cancelled_by (text, el precedente malo). ON DELETE SET NULL para que
-- borrar un perfil no bloquee nada: el registro autoritativo del actor es
-- financial_audit_logs.actor_id, no estas columnas.
ALTER TABLE public.reservations
  ADD CONSTRAINT fk_res_arrival_confirmed_by
    FOREIGN KEY (arrival_confirmed_by) REFERENCES public.profiles(id) ON DELETE SET NULL,
  ADD CONSTRAINT fk_res_started_by
    FOREIGN KEY (started_by)           REFERENCES public.profiles(id) ON DELETE SET NULL,
  ADD CONSTRAINT fk_res_ended_by
    FOREIGN KEY (ended_by)             REFERENCES public.profiles(id) ON DELETE SET NULL;

-- ───────────────────────────────────────────────────────────────────────────
-- 4. COMENTARIOS — la advertencia queda EN LA BASE, no solo en este archivo
-- ───────────────────────────────────────────────────────────────────────────
COMMENT ON COLUMN public.reservations.arrival_evidence IS
  'ESPEJO para producto/UI. NO es evidencia de autorizacion: el dueno del grupo '
  'puede escribirla por UPDATE directo (reservations_group_update_safe no '
  'restringe columnas). Valores: group_confirm (el proveedor marco su llegada '
  'via group_confirm_arrival), client_confirm (el cliente confirmo la llegada '
  'de un concierge sin cuenta), admin (correccion de Admin), NULL (origen no '
  'determinable). NO existe provider_pin: el PIN pertenece al inicio, no a la '
  'llegada. El matiz GPS lo dan arrival_gps_verified y arrival_distance_m. '
  'Registro autoritativo: financial_audit_logs.';

COMMENT ON COLUMN public.reservations.arrival_confirmed_by IS
  'ESPEJO para producto/UI: quien registro la llegada. NO es evidencia de '
  'autorizacion (ver arrival_evidence). Registro autoritativo: '
  'financial_audit_logs.actor_id + actor_role.';

COMMENT ON COLUMN public.reservations.pin_validated_at IS
  'ESPEJO para producto/UI: cuando se valido correctamente el PIN del evento '
  'para el inicio manual. Se escribe UNA sola vez (idempotente). '
  'PIN validado NO significa llegada, NI GPS verificado, NI pago autorizado. '
  'Son hechos separados y la BD no impone orden entre ellos. '
  'NO es evidencia de autorizacion. Autoritativo: financial_audit_logs.';

COMMENT ON COLUMN public.reservations.started_by IS
  'ESPEJO para producto/UI: quien inicio el servicio. NULL significa que lo '
  'inicio un mecanismo automatico (cron auto_start_due_events o el auto-inicio '
  'de la pantalla), que no tienen auth.uid(). NO es evidencia de autorizacion.';

COMMENT ON COLUMN public.reservations.ended_by IS
  'ESPEJO para producto/UI: quien finalizo el servicio. NULL significa cierre '
  'automatico (auto_finalize_stuck_events). NO es evidencia de autorizacion.';

-- ───────────────────────────────────────────────────────────────────────────
-- POSTCONDICIONES
-- ───────────────────────────────────────────────────────────────────────────
DO $post$
DECLARE
  v_n       INT;
  v_filas   BIGINT;
  v_cols    INT;
  v_esp_f   BIGINT := current_setting('daricefy.b740_filas')::bigint;
  v_esp_c   INT    := current_setting('daricefy.b740_cols')::int;
  v_esp_g   INT    := current_setting('daricefy.b740_grants')::int;
  v_txt     TEXT;
  r         RECORD;
BEGIN
  -- ── 1. Las cinco columnas existen, nullable, sin default ───────────────
  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'reservations'
     AND column_name IN ('arrival_evidence','arrival_confirmed_by',
                         'pin_validated_at','started_by','ended_by');
  IF v_n <> 5 THEN
    RAISE EXCEPTION 'Esperaba 5 columnas nuevas y hay %. Abortando.', v_n;
  END IF;

  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'reservations'
     AND column_name IN ('arrival_evidence','arrival_confirmed_by',
                         'pin_validated_at','started_by','ended_by')
     AND (is_nullable <> 'YES' OR column_default IS NOT NULL);
  IF v_n <> 0 THEN
    RAISE EXCEPTION
      '% columnas nuevas quedaron NOT NULL o con DEFAULT. Deben ser nullable y sin default. Abortando.', v_n;
  END IF;

  -- ── 2. Tipos exactos ───────────────────────────────────────────────────
  FOR r IN
    SELECT column_name, data_type FROM information_schema.columns
     WHERE table_schema='public' AND table_name='reservations'
       AND column_name IN ('arrival_evidence','arrival_confirmed_by',
                           'pin_validated_at','started_by','ended_by')
  LOOP
    IF (r.column_name = 'arrival_evidence'     AND r.data_type <> 'text')
    OR (r.column_name = 'arrival_confirmed_by' AND r.data_type <> 'uuid')
    OR (r.column_name = 'pin_validated_at'     AND r.data_type <> 'timestamp with time zone')
    OR (r.column_name = 'started_by'           AND r.data_type <> 'uuid')
    OR (r.column_name = 'ended_by'             AND r.data_type <> 'uuid') THEN
      RAISE EXCEPTION 'Tipo incorrecto en %: %. Abortando.', r.column_name, r.data_type;
    END IF;
  END LOOP;

  -- ── 3. El CHECK existe y acepta exactamente los 3 valores + NULL ───────
  SELECT pg_get_constraintdef(c.oid) INTO v_txt
    FROM pg_constraint c
   WHERE c.conrelid = 'public.reservations'::regclass
     AND c.conname  = 'chk_res_arrival_evidence';
  IF v_txt IS NULL THEN
    RAISE EXCEPTION 'Falta chk_res_arrival_evidence. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%group_confirm%'
     OR v_txt NOT LIKE '%client_confirm%'
     OR v_txt NOT LIKE '%admin%' THEN
    RAISE EXCEPTION 'chk_res_arrival_evidence no cubre los 3 valores: %. Abortando.', v_txt;
  END IF;
  -- 'provider_pin' NO debe aparecer: el PIN no es evidencia de llegada.
  IF v_txt LIKE '%provider_pin%' THEN
    RAISE EXCEPTION 'chk_res_arrival_evidence acepta provider_pin y no debe. Abortando.';
  END IF;

  -- ── 4. Las 3 FK existen y apuntan a profiles ───────────────────────────
  SELECT count(*) INTO v_n
    FROM pg_constraint c
   WHERE c.conrelid = 'public.reservations'::regclass
     AND c.contype  = 'f'
     AND c.conname IN ('fk_res_arrival_confirmed_by','fk_res_started_by','fk_res_ended_by')
     AND pg_get_constraintdef(c.oid) LIKE '%profiles(id)%';
  IF v_n <> 3 THEN
    RAISE EXCEPTION 'Esperaba 3 FK nuevas a profiles(id) y hay %. Abortando.', v_n;
  END IF;

  -- ── 5. Los 5 comentarios existen y traen la advertencia ────────────────
  FOR r IN
    SELECT a.attname,
           col_description('public.reservations'::regclass, a.attnum) AS d
      FROM pg_attribute a
     WHERE a.attrelid = 'public.reservations'::regclass
       AND a.attname IN ('arrival_evidence','arrival_confirmed_by',
                         'pin_validated_at','started_by','ended_by')
  LOOP
    IF r.d IS NULL OR r.d = '' THEN
      RAISE EXCEPTION 'La columna % quedo sin comentario. Abortando.', r.attname;
    END IF;
    IF r.d NOT LIKE '%ESPEJO%' OR r.d NOT LIKE '%NO es evidencia de autorizacion%' THEN
      RAISE EXCEPTION
        'El comentario de % no advierte que es espejo y no evidencia. Abortando.', r.attname;
    END IF;
  END LOOP;

  -- ── 6. Ninguna fila se toco y no aparecio/desaparecio otra columna ─────
  SELECT count(*) INTO v_filas FROM public.reservations;
  IF v_filas <> v_esp_f THEN
    RAISE EXCEPTION 'reservations tenia % filas y ahora %. Abortando.', v_esp_f, v_filas;
  END IF;

  SELECT count(*) INTO v_cols
    FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'reservations';
  IF v_cols <> v_esp_c + 5 THEN
    RAISE EXCEPTION
      'reservations tenia % columnas, esperaba % y tiene %. Abortando.', v_esp_c, v_esp_c + 5, v_cols;
  END IF;

  -- ── 7. NO se movieron los grants de la tabla ────────────────────────────
  -- Las columnas nuevas heredan los grants de tabla (es lo que permite que
  -- la app siga funcionando sin OTA). Lo que se verifica es que esta
  -- migracion no haya AGREGADO ni QUITADO ningun grant.
  SELECT count(*) INTO v_n
    FROM information_schema.role_table_grants
   WHERE table_schema = 'public' AND table_name = 'reservations';
  IF v_n <> v_esp_g THEN
    RAISE EXCEPTION 'Los grants de reservations pasaron de % a %. Abortando.', v_esp_g, v_n;
  END IF;

  -- ── 8. NINGUNA funcion cambio — anclas md5 medidas 2026-10-03 ──────────
  -- Esta migracion no crea ni altera funciones. Si alguna de estas cambio,
  -- algo mas se colo en la transaccion.
  FOR r IN
    SELECT * FROM (VALUES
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
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public' AND p.proname = r.nombre
     LIMIT 1;
    IF v_txt IS NULL THEN
      RAISE EXCEPTION 'La funcion % desaparecio. Abortando.', r.nombre;
    END IF;
    IF v_txt <> r.md5_esperado THEN
      RAISE EXCEPTION
        'La funcion % cambio (md5 % != %). sql/740 no debe tocar funciones. Abortando.',
        r.nombre, v_txt, r.md5_esperado;
    END IF;
  END LOOP;

  -- ── 9. El gate financiero sigue intacto, literalmente ──────────────────
  SELECT p.prosrc INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'release_group_earnings_atomic'
   LIMIT 1;
  IF v_txt NOT LIKE '%no_arrival_verification%' THEN
    RAISE EXCEPTION 'El gate de llegada desaparecio de release_group_earnings_atomic. Abortando.';
  END IF;

  -- ── 10. CANARIOS de la ronda de seguridad 3.6 ──────────────────────────
  SELECT count(*) INTO v_n
    FROM information_schema.role_table_grants
   WHERE table_schema = 'public' AND privilege_type = 'TRUNCATE'
     AND grantee IN ('anon','authenticated');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'C5: TRUNCATE para anon/authenticated es % y debe ser 0. Abortando.', v_n;
  END IF;

  SELECT count(*) INTO v_n
    FROM pg_class
   WHERE relnamespace = 'public'::regnamespace AND relkind = 'r' AND NOT relrowsecurity;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'C7: hay % tablas sin RLS y deben ser 0. Abortando.', v_n;
  END IF;

  -- RLS de reservations intacto
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.reservations'::regclass) THEN
    RAISE EXCEPTION 'reservations quedo sin RLS. Abortando.';
  END IF;

  -- ── 11. No se movio dinero ni se encolo nada externo ───────────────────
  -- Esta migracion es DDL pura; estas dos solo confirman que nada se colo.
  SELECT count(*) INTO v_n FROM public.financial_audit_logs
   WHERE created_at > now() - interval '1 minute';
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Aparecieron % asientos financieros durante la migracion. Abortando.', v_n;
  END IF;

  RAISE NOTICE 'sql/740 OK — 5 columnas espejo, 1 CHECK, 3 FK, 5 comentarios; 0 filas y 0 funciones tocadas';
END
$post$;

COMMIT;
