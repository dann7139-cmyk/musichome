-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK de sql/746 — 2C: guard de columnas de reservations
-- ═══════════════════════════════════════════════════════════════════════════
-- NO SE EJECUTA SALVO EMERGENCIA DELIBERADA.
--
-- ⚠️  ADVERTENCIA: revertir esta migracion REABRE LAS ESCRITURAS DIRECTAS
--     INSEGURAS sobre reservations. Concretamente vuelve a ser posible, para
--     el dueno del grupo y para el cliente, con un simple UPDATE:
--       * group_arrived_at  -> abrir el gate del pago sin GPS, sin PIN y sin
--                              haber estado en el lugar (autocertificacion)
--       * arrival_verified  -> otorgarse el override exclusivo de Admin
--       * payout_status     -> pasar de 'blocked' a 'held' y desbloquear un
--                              pago bloqueado por no-show o cancelacion
--       * status / event_ended_at -> simular un evento terminado
--       * arrival_evidence / arrival_confirmed_by / pin_validated_at ->
--                              falsificar evidencia y actor de llegada
--     Y vuelve a ser posible el INSERT directo de reservaciones con
--     payment_status='paid' sin haber pagado.
--
--     Es el bloqueo documentado desde 2026-09-27. Revertir es volver a el.
--
-- NO MODIFICA DATOS. Elimina unicamente los dos objetos que creo sql/746:
--     trigger  _00_guard_reservation_columns
--     funcion  guard_reservation_columns()
--
-- NO toca: politicas RLS, grants, columnas, los 14 BEFORE triggers previos,
-- Fase A, el PIN privado, arrival_code legacy, B->C->D, logica financiera,
-- comision, Stripe/Conekta, payouts, temporizador, Express, extra_hours,
-- event_breaks, notificaciones, 697/700, 738/739, ni los triggers redundantes
-- de comision.
--
-- No necesita freno de datos: sql/746 no escribe ni una fila. Lo que si
-- comprueba es que al terminar el esquema previo quede exactamente como estaba.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

-- ───────────────────────────────────────────────────────────────────────────
-- PREFLIGHT — linea base para demostrar que no se llevo nada mas
-- ───────────────────────────────────────────────────────────────────────────
DO $pre$
DECLARE
  v_n INT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger
                  WHERE tgrelid='public.reservations'::regclass
                    AND tgname='_00_guard_reservation_columns') THEN
    RAISE NOTICE '_00_guard_reservation_columns no existe: sql/746 no esta aplicada. Nada que revertir.';
  END IF;

  PERFORM set_config('daricefy.r746_pol',
    (SELECT count(*)::text FROM pg_policy WHERE polrelid='public.reservations'::regclass), true);
  PERFORM set_config('daricefy.r746_grants',
    (SELECT count(*)::text FROM information_schema.role_table_grants
      WHERE table_schema='public' AND table_name='reservations'), true);
  PERFORM set_config('daricefy.r746_cols',
    (SELECT count(*)::text FROM information_schema.columns
      WHERE table_schema='public' AND table_name='reservations'), true);
  PERFORM set_config('daricefy.r746_res',
    (SELECT count(*)::text FROM public.reservations), true);

  SELECT count(*) INTO v_n FROM pg_trigger
   WHERE tgrelid='public.reservations'::regclass AND NOT tgisinternal;
  PERFORM set_config('daricefy.r746_trg', v_n::text, true);

  RAISE NOTICE 'PREFLIGHT del rollback OK — % triggers, linea base registrada', v_n;
END
$pre$;

-- ───────────────────────────────────────────────────────────────────────────
-- REVERSION — unicamente los dos objetos de sql/746
-- ───────────────────────────────────────────────────────────────────────────
DROP TRIGGER IF EXISTS _00_guard_reservation_columns ON public.reservations;
DROP FUNCTION IF EXISTS public.guard_reservation_columns();

-- ───────────────────────────────────────────────────────────────────────────
-- POSTCONDICIONES
-- ───────────────────────────────────────────────────────────────────────────
DO $post$
DECLARE
  v_n     INT;
  v_falta TEXT;
  v_txt   TEXT;
  r       RECORD;
BEGIN
  -- ── 1. Los dos objetos se fueron ─────────────────────────────────────
  IF EXISTS (SELECT 1 FROM pg_trigger
              WHERE tgrelid='public.reservations'::regclass
                AND tgname='_00_guard_reservation_columns') THEN
    RAISE EXCEPTION 'Quedo el trigger _00_guard_reservation_columns. Abortando.';
  END IF;
  IF to_regprocedure('public.guard_reservation_columns()') IS NOT NULL THEN
    RAISE EXCEPTION 'Quedo la funcion guard_reservation_columns(). Abortando.';
  END IF;

  -- ── 2. Y NADA MAS se fue: los 14 BEFORE previos siguen, uno por uno ──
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
    RAISE EXCEPTION 'El rollback se llevo BEFORE triggers ajenos: %. Abortando.', v_falta;
  END IF;

  SELECT count(*) INTO v_n FROM pg_trigger t
   WHERE t.tgrelid='public.reservations'::regclass AND NOT t.tgisinternal
     AND (t.tgtype & 2) <> 0;
  IF v_n <> 14 THEN
    RAISE EXCEPTION 'Esperaba volver a 14 BEFORE y hay %. Abortando.', v_n;
  END IF;

  IF (SELECT count(*) FROM pg_trigger
       WHERE tgrelid='public.reservations'::regclass AND NOT tgisinternal)
     <> current_setting('daricefy.r746_trg')::int - 1 THEN
    RAISE EXCEPTION 'El total de triggers no bajo exactamente en 1. Abortando.';
  END IF;

  SELECT count(*) INTO v_n FROM pg_trigger
   WHERE tgrelid='public.reservations'::regclass AND NOT tgisinternal AND tgenabled <> 'O';
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Quedaron % triggers deshabilitados. Abortando.', v_n;
  END IF;

  -- ── 3. Politicas, grants, columnas y filas sin tocar ─────────────────
  SELECT count(*) INTO v_n FROM pg_policy WHERE polrelid='public.reservations'::regclass;
  IF v_n <> current_setting('daricefy.r746_pol')::int THEN
    RAISE EXCEPTION 'Cambiaron las politicas de reservations. Abortando.';
  END IF;

  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
   WHERE table_schema='public' AND table_name='reservations';
  IF v_n <> current_setting('daricefy.r746_grants')::int THEN
    RAISE EXCEPTION 'Cambiaron los grants de reservations. Abortando.';
  END IF;

  SELECT count(*) INTO v_n FROM information_schema.columns
   WHERE table_schema='public' AND table_name='reservations';
  IF v_n <> current_setting('daricefy.r746_cols')::int THEN
    RAISE EXCEPTION 'Cambio el numero de columnas de reservations. Abortando.';
  END IF;

  IF (SELECT count(*) FROM public.reservations) <> current_setting('daricefy.r746_res')::bigint THEN
    RAISE EXCEPTION 'Cambiaron las filas de reservations: este rollback NO debe tocar datos. Abortando.';
  END IF;

  -- ── 4. Fase A y lo financiero intactos ───────────────────────────────
  SELECT count(*) INTO v_n FROM information_schema.columns
   WHERE table_schema='public' AND table_name='reservations'
     AND column_name IN ('arrival_evidence','arrival_confirmed_by','pin_validated_at',
                         'started_by','ended_by');
  IF v_n <> 5 THEN
    RAISE EXCEPTION 'Este rollback no debe tocar sql/740 y hay % de 5 columnas. Abortando.', v_n;
  END IF;

  IF to_regclass('public.event_access_codes') IS NULL
     OR to_regclass('public.event_pin_attempts') IS NULL THEN
    RAISE EXCEPTION 'Desaparecio una tabla de sql/742. Abortando.';
  END IF;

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
      RAISE EXCEPTION 'La funcion % cambio durante el rollback. Abortando.', r.nombre;
    END IF;
  END LOOP;

  -- El precedente de groups sigue en pie: este rollback no lo toca
  IF NOT EXISTS (SELECT 1 FROM pg_trigger
                  WHERE tgrelid='public.groups'::regclass
                    AND tgname='trg_00_guard_platform_columns') THEN
    RAISE EXCEPTION 'Desaparecio el guard de groups. Abortando.';
  END IF;

  -- ── 5. Canarios ──────────────────────────────────────────────────────
  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
   WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated');
  IF v_n <> 0 THEN RAISE EXCEPTION 'C5: TRUNCATE anon/auth = %. Abortando.', v_n; END IF;

  SELECT count(*) INTO v_n FROM pg_class
   WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity;
  IF v_n <> 0 THEN RAISE EXCEPTION 'C7: % tablas sin RLS. Abortando.', v_n; END IF;

  RAISE NOTICE 'ROLLBACK de sql/746 OK — guard eliminado; escrituras directas inseguras REABIERTAS';
END
$post$;

COMMIT;
