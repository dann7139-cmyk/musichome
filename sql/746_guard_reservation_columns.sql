-- ═══════════════════════════════════════════════════════════════════════════
-- sql/746 — 2C: guard de columnas sensibles de reservations
-- ═══════════════════════════════════════════════════════════════════════════
-- Cierre de Fase A: commit cb477b51a0e6fadc6f2a97e33bc20246b9727d53
--
-- PROBLEMA QUE RESUELVE
--   reservations tiene authenticated=UPDATE/INSERT a nivel de tabla, grants en
--   las 126 columnas (ninguna proteccion por columna) y politicas RLS que no
--   restringen columnas:
--     UPDATE: reservations_group_update_safe (dueno del grupo),
--             client_update_own_reservations (cliente, SIN with-check),
--             reservations_client_reschedule (cliente),
--             reservations_admin_all (admin)
--     INSERT: "Clients can create reservations" y "Users can create
--             reservations" (roles=authenticated), res_insert_client,
--             reservations_client_insert, reservations_admin_all
--
--   Es decir: hoy el dueno del grupo Y el cliente pueden escribir cualquier
--   columna de sus propias reservaciones, y el cliente puede crear
--   reservaciones directamente. Eso permite falsificar por UPDATE directo:
--     group_arrived_at  -> abre el gate del pago sin GPS, sin PIN y sin estar
--     arrival_verified  -> se otorga el override exclusivo de Admin
--     payout_status     -> de 'blocked' a 'held' desbloquea un pago bloqueado
--     status/event_ended_at -> simula evento terminado
--     arrival_evidence / arrival_confirmed_by / pin_validated_at -> falsifica
--                          evidencia y actor (y ademas cierra la via del
--                          cliente para concierge, que usa pin_validated_at
--                          como una de sus tres guardas en sql/742)
--   Y por INSERT directo: fabricar una reservacion con payment_status='paid'
--   sin haber pagado, que la cadena de liberacion acreditaria a la wallet del
--   grupo con dinero nunca cobrado.
--
--   Es el bloqueo documentado desde 2026-09-27 cuya correccion por la via de
--   REVOKE (sql/697) sigue detenida por falta de OTA. Esta migracion NO revoca
--   nada: añade una capa guard.
--
-- INVARIANTE QUE PROTEGE
--   Las 5 columnas espejo de sql/740 (arrival_evidence, arrival_confirmed_by,
--   pin_validated_at, started_by, ended_by) son espejo operativo/UI y NO deben
--   convertirse en autoridad financiera. Este guard impide justamente que sean
--   falsificables. financial_audit_logs sigue siendo la evidencia financiera
--   autoritativa y esta migracion no la toca.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- POR QUE SECURITY INVOKER Y NO DEFINER  (si esto se equivoca, nace muerto)
-- ─────────────────────────────────────────────────────────────────────────────
--   El bypass de backend se apoya en current_user. Si la funcion fuera
--   SECURITY DEFINER propiedad de postgres, dentro de ella current_user seria
--   'postgres' SIEMPRE y el bypass daria true en todas las llamadas: el guard
--   no protegeria nada.
--   Verificado en produccion: guard_group_platform_columns (el precedente que
--   protege groups) es el UNICO de los cinco guard_* con prosecdef=false,
--   exactamente por esta razon. Los otros cuatro son DEFINER porque solo leen
--   otras tablas.
--   La postcondicion de este archivo aborta si queda DEFINER.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- POR QUE EL NOMBRE _00_ Y NO trg_00_  (requisito de SEGURIDAD, no estetica)
-- ─────────────────────────────────────────────────────────────────────────────
--   Los BEFORE de una tabla disparan en orden alfabetico segun la collation de
--   la base: aqui en_US.UTF-8. NUEVE de los 14 BEFORE actuales modifican NEW,
--   incluidas group_earnings, platform_commission y payout_status.
--   El guard tiene que comparar OLD contra el NEW ORIGINAL del cliente, asi que
--   DEBE disparar antes que todos ellos.
--   Con el nombre trg_00_... quedarian antes calculate_commission_on_reservation
--   y set_updated_at_reservations, y el guard veria un NEW ya mutado por el
--   propio sistema -> falso 42501 en cada UPDATE legitimo.
--   Orden real comprobado (15 nombres, el propuesto incluido):
--     _00_guard_reservation_columns < calculate_commission_on_reservation
--       < set_updated_at_reservations < trg_01_set_busy_range
--       < trg_02_enforce_group_availability < trg_arrival_code
--       < trg_block_payout_on_cancel < trg_calculate_commission
--       < trg_enforce_max_groups_per_event
--       < trg_enforce_max_groups_per_shared_event < trg_generate_folio
--       < trg_reject_contact_in_notes < trg_set_reservation_financials
--       < trigger_calculate_commission < trigger_snapshot_commission_rate
--   El preflight y la postcondicion lo comprueban programaticamente.
--
--   CONSECUENCIA DEL ORDEN: las columnas que mutan OTROS triggers despues de
--   que el guard paso NO necesitan permiso alguno. Por eso la allowlist es de
--   dos columnas y no de catorce.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- ALLOWLIST EXACTA: break_type, updated_at
-- ─────────────────────────────────────────────────────────────────────────────
--   break_type  — unico .update() de la app sobre reservations
--                 (src/screens/group/EventTimerScreen.tsx:3551).
--
--   updated_at  — NO es comodidad del cliente. recompute_range_on_extra
--                 (trigger de extra_hours, prosecdef=FALSE) ejecuta
--                   UPDATE reservations SET updated_at = NOW()
--                 con el rol del llamador. La app escribe extra_hours
--                 directamente como authenticated en cuatro puntos:
--                   src/screens/client/ClientExtraHoursScreen.tsx:211 (cliente)
--                   src/screens/group/EventTimerScreen.tsx:1517       (grupo)
--                   src/screens/group/ExtraHoursScreen.tsx:120        (grupo)
--                   src/screens/group/ExtraHoursScreen.tsx:162        (grupo)
--                 Sin updated_at en la allowlist, 2C romperia el flujo de
--                 horas extra en esos cuatro puntos. NO se toca extra_hours.
--                 Su autoridad es CERO: set_updated_at_reservations ejecuta
--                 NEW.updated_at = NOW() en todo UPDATE de todas formas, asi
--                 que enviarla consigue exactamente lo que el sistema hace solo.
--
--   Es ALLOWLIST, no denylist: cualquier columna que se agregue a reservations
--   en el futuro queda protegida automaticamente, sin tener que recordarla.
--
-- LO QUE ESTA MIGRACION NO HACE
--   * No revoca UPDATE ni INSERT de authenticated ni de anon.
--   * No crea grants por columna.
--   * No modifica ninguna politica RLS existente.
--   * No modifica NINGUNA funcion existente: ni las 4 rutas de INSERT, ni las
--     54 que actualizan reservations, ni recompute_range_on_extra, ni
--     extra_hours, ni los tres triggers redundantes de comision.
--   * No usa set_config, GUC ni bandera de bypass: innecesario, porque 53 de
--     las 54 funciones que actualizan reservations son SECDEF propiedad de
--     postgres y la excepcion queda cubierta por updated_at.
--   * No toca Fase A, el PIN privado, arrival_code legacy, B->C->D, logica
--     financiera, comision, Stripe/Conekta, payouts, temporizador, Express,
--     event_breaks, notificaciones, 697/700, 738/739.
--   * No protege DELETE (fuera de alcance por decision explicita). Auditado:
--     anon/authenticated tienen el grant de tabla, pero la unica politica que
--     cubre DELETE es reservations_admin_all (role='admin'), asi que cliente y
--     proveedor NO pueden borrar. Queda como deuda documentada.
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
  v_n        INT;
  v_md5      TEXT;
  v_falta    TEXT;
  v_primero  TEXT;
  r          RECORD;
  -- Los 14 BEFORE INSERT/UPDATE que deben existir ANTES de esta migracion.
  c_before   TEXT[] := ARRAY[
    'calculate_commission_on_reservation','set_updated_at_reservations',
    'trg_01_set_busy_range','trg_02_enforce_group_availability',
    'trg_arrival_code','trg_block_payout_on_cancel','trg_calculate_commission',
    'trg_enforce_max_groups_per_event','trg_enforce_max_groups_per_shared_event',
    'trg_generate_folio','trg_reject_contact_in_notes',
    'trg_set_reservation_financials','trigger_calculate_commission',
    'trigger_snapshot_commission_rate'];
BEGIN
  IF to_regclass('public.reservations') IS NULL THEN
    RAISE EXCEPTION 'Falta public.reservations. Abortando.';
  END IF;

  -- El guard no debe existir todavia
  IF EXISTS (SELECT 1 FROM pg_trigger
              WHERE tgrelid='public.reservations'::regclass
                AND tgname='_00_guard_reservation_columns') THEN
    RAISE EXCEPTION '_00_guard_reservation_columns ya existe. sql/746 parece aplicada. Abortando.';
  END IF;

  -- ── Los 14 BEFORE esperados estan, uno por uno ────────────────────────
  SELECT string_agg(x, ', ') INTO v_falta
    FROM unnest(c_before) AS x
   WHERE NOT EXISTS (SELECT 1 FROM pg_trigger t
                      WHERE t.tgrelid='public.reservations'::regclass
                        AND NOT t.tgisinternal AND t.tgname = x);
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'Faltan BEFORE triggers esperados: %. El esquema cambio. Abortando.', v_falta;
  END IF;

  SELECT count(*) INTO v_n FROM pg_trigger t
   WHERE t.tgrelid='public.reservations'::regclass AND NOT t.tgisinternal
     AND (t.tgtype & 2) <> 0;
  IF v_n <> 14 THEN
    RAISE EXCEPTION 'Esperaba 14 BEFORE triggers y hay %. Abortando.', v_n;
  END IF;

  -- ── El nombre propuesto quedaria PRIMERO ──────────────────────────────
  SELECT min(nombre COLLATE "default") INTO v_primero
    FROM (SELECT t.tgname AS nombre FROM pg_trigger t
           WHERE t.tgrelid='public.reservations'::regclass AND NOT t.tgisinternal
             AND (t.tgtype & 2) <> 0
          UNION ALL SELECT '_00_guard_reservation_columns') q;
  IF v_primero <> '_00_guard_reservation_columns' THEN
    RAISE EXCEPTION
      'El guard NO quedaria primero: el minimo seria "%". Sin eso compararia un NEW ya mutado. Abortando.', v_primero;
  END IF;

  -- ── Y antes de CADA trigger que muta NEW ──────────────────────────────
  SELECT string_agg(t.tgname, ', ' ORDER BY t.tgname) INTO v_falta
    FROM pg_trigger t JOIN pg_proc p ON p.oid = t.tgfoid
   WHERE t.tgrelid='public.reservations'::regclass AND NOT t.tgisinternal
     AND (t.tgtype & 2) <> 0
     AND p.prosrc ~ 'NEW\.[a-z_]+\s*:?='
     AND NOT ('_00_guard_reservation_columns' COLLATE "default" < t.tgname COLLATE "default");
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION
      'El guard quedaria DESPUES de estos triggers que mutan NEW: %. Abortando.', v_falta;
  END IF;

  -- ── Las 4 rutas legitimas de INSERT siguen tomando el bypass ──────────
  SELECT count(*) INTO v_n
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public'
     AND p.proname IN ('client_accept_quote','client_accept_proposal',
                       'create_booking_with_event','instant_accept_request')
     AND p.prosecdef AND pg_get_userbyid(p.proowner) = 'postgres';
  IF v_n <> 4 THEN
    RAISE EXCEPTION
      'Solo % de 4 rutas de INSERT son SECDEF de postgres. Rechazar el INSERT directo las romperia. Abortando.', v_n;
  END IF;

  -- ── recompute_range_on_extra sigue siendo NO-SECDEF (justifica updated_at)
  SELECT p.prosecdef::text INTO v_md5
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='recompute_range_on_extra' LIMIT 1;
  IF v_md5 IS NULL THEN
    RAISE EXCEPTION 'Falta recompute_range_on_extra. Abortando.';
  END IF;
  IF v_md5 <> 'false' THEN
    RAISE EXCEPTION
      'recompute_range_on_extra ya es SECURITY DEFINER: updated_at dejaria de ser necesaria en la allowlist. DETENERSE y revisar el diseño. Abortando.';
  END IF;

  -- ── El precedente sigue siendo INVOKER (el patron que se copia) ───────
  IF (SELECT p.prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
       WHERE n.nspname='public' AND p.proname='guard_group_platform_columns') THEN
    RAISE EXCEPTION 'guard_group_platform_columns ya es DEFINER: el patron cambio. Abortando.';
  END IF;

  -- ── Anclas anti-drift ─────────────────────────────────────────────────
  FOR r IN SELECT * FROM (VALUES
      ('release_group_earnings_atomic', '5446941b2d5ed0526ae00b191ef00b52'),
      ('release_half_on_arrival',       '1da363cc946cfef3df34d88c0f1c9f68'),
      ('reservation_group_if_owner',    '4eb78870e482b7d21d5530e75ef6ff36'),
      ('log_fraud_signal',              '1611fbd8ad69a36be615312d546c5aad'),
      ('group_validate_start_code',     'd6f853991dfd48ebef30c3cbc55c1942')
    ) AS t(nombre, md5_esperado)
  LOOP
    SELECT md5(p.prosrc) INTO v_md5
      FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname=r.nombre LIMIT 1;
    IF v_md5 IS DISTINCT FROM r.md5_esperado THEN
      RAISE EXCEPTION 'DRIFT en %: md5 %. Abortando.', r.nombre, COALESCE(v_md5,'(no existe)');
    END IF;
  END LOOP;

  -- Linea base
  PERFORM set_config('daricefy.b746_pol',
    (SELECT count(*)::text FROM pg_policy WHERE polrelid='public.reservations'::regclass), true);
  PERFORM set_config('daricefy.b746_grants',
    (SELECT count(*)::text FROM information_schema.role_table_grants
      WHERE table_schema='public' AND table_name='reservations'), true);
  PERFORM set_config('daricefy.b746_cols',
    (SELECT count(*)::text FROM information_schema.columns
      WHERE table_schema='public' AND table_name='reservations'), true);
  PERFORM set_config('daricefy.b746_trg',
    (SELECT count(*)::text FROM pg_trigger
      WHERE tgrelid='public.reservations'::regclass AND NOT tgisinternal), true);
  PERFORM set_config('daricefy.b746_res',
    (SELECT count(*)::text FROM public.reservations), true);

  RAISE NOTICE 'PREFLIGHT OK — 14 BEFORE presentes, el guard quedaria primero, 4 rutas SECDEF, 5 anclas';
END
$pre$;

-- ═══════════════════════════════════════════════════════════════════════════
-- EL GUARD
-- ═══════════════════════════════════════════════════════════════════════════
-- SECURITY INVOKER a proposito (ver cabecera). NO lleva SECURITY DEFINER.
CREATE OR REPLACE FUNCTION public.guard_reservation_columns()
RETURNS trigger
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog, public
AS $$
DECLARE
  -- ALLOWLIST EXACTA. Ampliarla es un cambio deliberado, no un descuido.
  v_permitidas text[] := ARRAY['break_type', 'updated_at'];
  v_jwt_role   text   := COALESCE(auth.role(), '');
  v_uid        uuid   := auth.uid();
  v_backend    boolean;
  v_admin      boolean;
  v_old        jsonb;
  v_new        jsonb;
  v_col        text;
BEGIN
  -- ── CAPA 1: backend ──────────────────────────────────────────────────
  -- Identica, literal, a guard_group_platform_columns: no se introduce una
  -- segunda interpretacion de roles. Cubre postgres, service_role,
  -- supabase_admin y TODA funcion SECURITY DEFINER propiedad de postgres
  -- (53 de las 54 que actualizan reservations, y las 4 que insertan),
  -- porque dentro de ellas current_user es 'postgres'.
  v_backend := v_jwt_role IN ('service_role', '')
            OR current_user IN ('postgres', 'service_role', 'supabase_admin');
  IF v_backend THEN
    RETURN NEW;
  END IF;

  -- ── CAPA 2: admin / admin_ops  —  BYPASS TEMPORAL ────────────────────
  -- DECISION TEMPORAL DE COMPATIBILIDAD, no una garantia de que Admin deba
  -- tener escritura arbitraria para siempre. Se conserva porque no se puede
  -- descartar un flujo del panel Admin no detectado (la app entera tiene un
  -- solo .update() sobre reservations, asi que probablemente sea innecesario)
  -- y porque Admin ya tiene vias propias: admin_force_start_event,
  -- admin_force_complete_event, admin_verify_arrival_and_release,
  -- admin_release_reservation, admin_block_unverified_payout.
  -- Apretar esto es una etapa posterior y deliberada.
  --
  -- Convencion existente: el mismo EXISTS inline sobre profiles con
  -- role IN ('admin','admin_ops') que usa guard_group_platform_columns y
  -- otras 57 funciones.
  -- Deliberadamente NO se usa el helper booleano de un solo rol que existe en
  -- el esquema: su cuerpo es role = 'admin' SIN admin_ops, y usarlo excluiria
  -- silenciosamente a admin_ops. Su nombre se omite en este comentario a
  -- proposito, porque la postcondicion de sql/746 lo busca dentro de este
  -- cuerpo para garantizar que no se cuele. (Leccion de sql/733 y sql/742:
  -- un comentario puede abortar su propia migracion.)
  -- El alcance por pais de admin_ops NO se aplica aqui: tampoco lo aplica
  -- guard_group_platform_columns, y ese control ya vive dentro de las RPC
  -- admin_* via country_code_of(g.country) = admin_ops_country().
  v_admin := v_uid IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.profiles p
     WHERE p.id = v_uid AND p.role IN ('admin', 'admin_ops'));
  IF v_admin THEN
    RETURN NEW;
  END IF;

  -- ── CAPA 3: INSERT directo, rechazado por completo ───────────────────
  -- No se limpian ni neutralizan columnas: total_price y address son NOT NULL,
  -- asi que neutralizar produciria una fila invalida. Y no existe ruta
  -- legitima de INSERT directo: las 4 son SECDEF de postgres (verificado en
  -- el preflight) y el unico INSERT directo del codigo esta en un
  -- BookingScreen que nadie importa.
  IF TG_OP = 'INSERT' THEN
    RAISE EXCEPTION
      'forbidden: no se pueden crear reservaciones con un INSERT directo'
      USING ERRCODE = '42501',
            HINT = 'Las reservaciones se crean con client_accept_quote, client_accept_proposal, create_booking_with_event o instant_accept_request.';
  END IF;

  -- ── CAPA 4: UPDATE contra la allowlist ───────────────────────────────
  -- Se compara OLD contra el NEW ORIGINAL recibido por el trigger. Como este
  -- trigger dispara PRIMERO (nombre _00_), ningun otro trigger ha mutado NEW
  -- todavia: lo que se ve aqui es exactamente lo que envio el cliente.
  v_old := to_jsonb(OLD);
  v_new := to_jsonb(NEW);

  FOR v_col IN SELECT k FROM jsonb_object_keys(v_new) AS k
  LOOP
    IF NOT (v_col = ANY (v_permitidas))
       AND (v_old -> v_col) IS DISTINCT FROM (v_new -> v_col) THEN
      -- Se aborta el statement COMPLETO: la presencia de una columna
      -- permitida no sirve para colar una sensible en el mismo UPDATE.
      RAISE EXCEPTION
        'forbidden: "%" de reservations no se modifica con un UPDATE directo', v_col
        USING ERRCODE = '42501',
              HINT = 'Ese dato lo controla el backend. Usa la RPC correspondiente (llegada, PIN, inicio, fin, cancelacion, reprogramacion o pagos).';
    END IF;
  END LOOP;

  RETURN NEW;
END
$$;

COMMENT ON FUNCTION public.guard_reservation_columns() IS
  '2C: impide que un usuario autenticado normal escriba directamente columnas '
  'sensibles de reservations. ALLOWLIST: break_type, updated_at. '
  'SECURITY INVOKER a proposito: su bypass depende de current_user, y como '
  'DEFINER current_user seria siempre postgres y el guard no protegeria nada. '
  'Debe disparar PRIMERO (trigger _00_...) para comparar OLD contra el NEW '
  'original del cliente y no contra el que mutan los otros 9 triggers. '
  'El bypass de admin/admin_ops es TEMPORAL por compatibilidad. '
  'Esta capa NO sustituye un REVOKE por columna; es la primera capa.';

CREATE TRIGGER _00_guard_reservation_columns
  BEFORE INSERT OR UPDATE ON public.reservations
  FOR EACH ROW EXECUTE FUNCTION public.guard_reservation_columns();

-- ═══════════════════════════════════════════════════════════════════════════
-- POSTCONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $post$
DECLARE
  v_n       INT;
  v_txt     TEXT;
  v_primero TEXT;
  v_falta   TEXT;
  r         RECORD;
BEGIN
  -- ── 1. El trigger existe, con el nombre exacto y el timing correcto ───
  SELECT count(*) INTO v_n FROM pg_trigger
   WHERE tgrelid='public.reservations'::regclass
     AND tgname='_00_guard_reservation_columns' AND NOT tgisinternal;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'No quedo el trigger _00_guard_reservation_columns. Abortando.';
  END IF;

  SELECT pg_get_triggerdef(t.oid) INTO v_txt FROM pg_trigger t
   WHERE t.tgrelid='public.reservations'::regclass
     AND t.tgname='_00_guard_reservation_columns';
  IF v_txt NOT LIKE '%BEFORE INSERT OR UPDATE%' THEN
    RAISE EXCEPTION 'El trigger no es BEFORE INSERT OR UPDATE: %. Abortando.', v_txt;
  END IF;
  IF v_txt NOT LIKE '%FOR EACH ROW%' THEN
    RAISE EXCEPTION 'El trigger no es FOR EACH ROW. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%guard_reservation_columns()%' THEN
    RAISE EXCEPTION 'El trigger no ejecuta guard_reservation_columns(). Abortando.';
  END IF;

  -- ── 2. LA CONDICION DE ORDEN (requisito de seguridad) ────────────────
  -- Reutilizable tal cual en el canario sql/732.
  SELECT min(t.tgname COLLATE "default") INTO v_primero
    FROM pg_trigger t
   WHERE t.tgrelid='public.reservations'::regclass AND NOT t.tgisinternal
     AND (t.tgtype & 2) <> 0;
  IF v_primero <> '_00_guard_reservation_columns' THEN
    RAISE EXCEPTION
      'ORDEN: el primer BEFORE de reservations es "%" y debe ser el guard. Abortando.', v_primero;
  END IF;

  SELECT string_agg(t.tgname, ', ' ORDER BY t.tgname) INTO v_falta
    FROM pg_trigger t JOIN pg_proc p ON p.oid=t.tgfoid
   WHERE t.tgrelid='public.reservations'::regclass AND NOT t.tgisinternal
     AND (t.tgtype & 2) <> 0
     AND t.tgname <> '_00_guard_reservation_columns'
     AND p.prosrc ~ 'NEW\.[a-z_]+\s*:?='
     AND NOT ('_00_guard_reservation_columns' COLLATE "default" < t.tgname COLLATE "default");
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'ORDEN: el guard quedo DESPUES de %. Abortando.', v_falta;
  END IF;

  -- ── 3. Ningun trigger existente desaparecio ni se reemplazo ──────────
  SELECT count(*) INTO v_n FROM pg_trigger
   WHERE tgrelid='public.reservations'::regclass AND NOT tgisinternal;
  IF v_n <> current_setting('daricefy.b746_trg')::int + 1 THEN
    RAISE EXCEPTION
      'reservations tenia % triggers, esperaba % y tiene %. Abortando.',
      current_setting('daricefy.b746_trg'), current_setting('daricefy.b746_trg')::int + 1, v_n;
  END IF;

  SELECT count(*) INTO v_n FROM pg_trigger t
   WHERE t.tgrelid='public.reservations'::regclass AND NOT t.tgisinternal
     AND (t.tgtype & 2) <> 0;
  IF v_n <> 15 THEN
    RAISE EXCEPTION 'Esperaba 15 BEFORE (14 + el guard) y hay %. Abortando.', v_n;
  END IF;

  SELECT string_agg(x, ', ') INTO v_falta
    FROM unnest(ARRAY[
      'calculate_commission_on_reservation','set_updated_at_reservations',
      'trg_01_set_busy_range','trg_02_enforce_group_availability',
      'trg_arrival_code','trg_block_payout_on_cancel','trg_calculate_commission',
      'trg_enforce_max_groups_per_event','trg_enforce_max_groups_per_shared_event',
      'trg_generate_folio','trg_reject_contact_in_notes',
      'trg_set_reservation_financials','trigger_calculate_commission',
      'trigger_snapshot_commission_rate']) AS x
   WHERE NOT EXISTS (SELECT 1 FROM pg_trigger t
                      WHERE t.tgrelid='public.reservations'::regclass
                        AND NOT t.tgisinternal AND t.tgname = x);
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'Desaparecieron BEFORE triggers: %. Abortando.', v_falta;
  END IF;

  -- Todos habilitados
  SELECT count(*) INTO v_n FROM pg_trigger
   WHERE tgrelid='public.reservations'::regclass AND NOT tgisinternal AND tgenabled <> 'O';
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Hay % triggers deshabilitados en reservations. Abortando.', v_n;
  END IF;

  -- ── 4. La funcion es INVOKER, no DEFINER (si no, nace muerta) ────────
  IF (SELECT p.prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
       WHERE n.nspname='public' AND p.proname='guard_reservation_columns') THEN
    RAISE EXCEPTION
      'guard_reservation_columns quedo SECURITY DEFINER: current_user seria siempre postgres y el guard no protegeria nada. Abortando.';
  END IF;

  SELECT COALESCE(array_to_string(p.proconfig,','),'') INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='guard_reservation_columns';
  IF v_txt NOT LIKE 'search_path=pg_catalog%' THEN
    RAISE EXCEPTION 'search_path del guard quedo en "%". Abortando.', v_txt;
  END IF;

  -- ── 5. El cuerpo: allowlist exacta, sin GUC, sin denylist ────────────
  SELECT p.prosrc INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='guard_reservation_columns';

  IF v_txt NOT LIKE '%ARRAY[''break_type'', ''updated_at'']%' THEN
    RAISE EXCEPTION 'La allowlist no es exactamente break_type + updated_at. Abortando.';
  END IF;
  IF v_txt LIKE '%set_config%' OR v_txt LIKE '%current_setting%' THEN
    RAISE EXCEPTION 'El guard usa GUC/bandera de sesion y no debe. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%v_jwt_role IN (''service_role'', '''')%' THEN
    RAISE EXCEPTION 'Falta el bypass de backend por rol JWT. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%current_user IN (''postgres'', ''service_role'', ''supabase_admin'')%' THEN
    RAISE EXCEPTION 'Falta el bypass de backend por current_user. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%role IN (''admin'', ''admin_ops'')%' THEN
    RAISE EXCEPTION 'Falta el bypass de admin/admin_ops con la convencion existente. Abortando.';
  END IF;
  IF v_txt LIKE '%is_admin()%' THEN
    RAISE EXCEPTION 'El guard usa is_admin(), que excluye admin_ops. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%42501%' THEN
    RAISE EXCEPTION 'El guard no aborta con ERRCODE 42501. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%TG_OP = ''INSERT''%' THEN
    RAISE EXCEPTION 'El guard no cubre INSERT. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%IS DISTINCT FROM%' THEN
    RAISE EXCEPTION 'La comparacion OLD/NEW no es IS DISTINCT FROM. Abortando.';
  END IF;

  -- ── 6. NO se tocaron ACL ni politicas ────────────────────────────────
  SELECT count(*) INTO v_n FROM pg_policy WHERE polrelid='public.reservations'::regclass;
  IF v_n <> current_setting('daricefy.b746_pol')::int THEN
    RAISE EXCEPTION 'Las politicas de reservations pasaron de % a %. Abortando.',
      current_setting('daricefy.b746_pol'), v_n;
  END IF;

  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
   WHERE table_schema='public' AND table_name='reservations';
  IF v_n <> current_setting('daricefy.b746_grants')::int THEN
    RAISE EXCEPTION 'Los grants de reservations pasaron de % a %. Abortando.',
      current_setting('daricefy.b746_grants'), v_n;
  END IF;

  SELECT count(*) INTO v_n FROM information_schema.columns
   WHERE table_schema='public' AND table_name='reservations';
  IF v_n <> current_setting('daricefy.b746_cols')::int THEN
    RAISE EXCEPTION 'Cambio el numero de columnas de reservations. Abortando.';
  END IF;

  IF (SELECT count(*) FROM public.reservations) <> current_setting('daricefy.b746_res')::bigint THEN
    RAISE EXCEPTION 'Cambio el numero de filas de reservations. Abortando.';
  END IF;

  -- ── 7. Las 4 rutas de INSERT y recompute_range_on_extra intactas ─────
  SELECT count(*) INTO v_n
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public'
     AND p.proname IN ('client_accept_quote','client_accept_proposal',
                       'create_booking_with_event','instant_accept_request')
     AND p.prosecdef AND pg_get_userbyid(p.proowner)='postgres';
  IF v_n <> 4 THEN
    RAISE EXCEPTION 'Las 4 rutas de INSERT dejaron de tomar el bypass. Abortando.';
  END IF;

  IF (SELECT p.prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
       WHERE n.nspname='public' AND p.proname='recompute_range_on_extra') THEN
    RAISE EXCEPTION 'recompute_range_on_extra cambio a DEFINER. Abortando.';
  END IF;

  -- ── 8. Nada financiero cambio ────────────────────────────────────────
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
    IF v_txt IS DISTINCT FROM r.md5_esperado THEN
      RAISE EXCEPTION 'La funcion % cambio. sql/746 no debe tocarla. Abortando.', r.nombre;
    END IF;
  END LOOP;

  -- ── 9. Canarios ──────────────────────────────────────────────────────
  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
   WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated');
  IF v_n <> 0 THEN RAISE EXCEPTION 'C5: TRUNCATE anon/auth = %. Abortando.', v_n; END IF;

  SELECT count(*) INTO v_n FROM pg_class
   WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity;
  IF v_n <> 0 THEN RAISE EXCEPTION 'C7: % tablas sin RLS. Abortando.', v_n; END IF;

  RAISE NOTICE 'sql/746 OK — guard INVOKER instalado y PRIMERO; allowlist = break_type, updated_at';
END
$post$;

COMMIT;
