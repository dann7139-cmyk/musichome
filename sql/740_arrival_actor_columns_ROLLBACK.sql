-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK de sql/740 — columnas espejo de actor/evidencia
-- ═══════════════════════════════════════════════════════════════════════════
-- NO SE EJECUTA SALVO EMERGENCIA DELIBERADA.
--
-- Quita las cinco columnas que agrego sql/740, sus tres FK y su CHECK.
--
-- FRENO: si YA existe cualquier fila con informacion real en esas columnas,
-- este rollback ABORTA en vez de destruirla. Borrar la columna borraria el
-- unico lugar de producto donde consta quien confirmo una llegada, quien
-- inicio o quien finalizo. (El registro autoritativo sigue en
-- financial_audit_logs, que este archivo no toca — pero eso no es excusa
-- para destruir el espejo sin que alguien lo decida a conciencia.)
--
-- No toca reservations_group_update_safe, ni funciones, ni grants, ni RLS,
-- ni financial_audit_logs, ni nada de sql/742.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

-- ───────────────────────────────────────────────────────────────────────────
-- FRENO 1 — ¿hay datos reales que se perderian?
-- ───────────────────────────────────────────────────────────────────────────
DO $f1$
DECLARE
  v_n     INT;
  v_datos BIGINT;
BEGIN
  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'reservations'
     AND column_name IN ('arrival_evidence','arrival_confirmed_by',
                         'pin_validated_at','started_by','ended_by');

  IF v_n = 0 THEN
    RAISE NOTICE 'Las 5 columnas no existen: sql/740 no esta aplicada. Nada que revertir.';
    RETURN;
  END IF;

  IF v_n <> 5 THEN
    RAISE EXCEPTION
      'Existen solo % de las 5 columnas. Estado inconsistente: decide a mano, no revierto a ciegas. Abortando.', v_n;
  END IF;

  EXECUTE $q$
    SELECT count(*) FROM public.reservations
     WHERE arrival_evidence     IS NOT NULL
        OR arrival_confirmed_by IS NOT NULL
        OR pin_validated_at     IS NOT NULL
        OR started_by           IS NOT NULL
        OR ended_by             IS NOT NULL
  $q$ INTO v_datos;

  IF v_datos > 0 THEN
    RAISE EXCEPTION
      'FRENO: % reservaciones ya tienen datos en las columnas nuevas. Este rollback NO continua porque destruiria ese historial. Si de verdad quieres perderlo, hay que decidirlo explicitamente.', v_datos;
  END IF;

  RAISE NOTICE 'FRENO 1 OK — las 5 columnas existen y estan completamente vacias (% filas con datos)', v_datos;
END
$f1$;

-- ───────────────────────────────────────────────────────────────────────────
-- FRENO 2 — nada mas debe depender de estas columnas
-- ───────────────────────────────────────────────────────────────────────────
-- Si alguna funcion o vista ya las lee, quitarlas la rompe. Mejor abortar.
DO $f2$
DECLARE
  v_dep text;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema='public' AND table_name='reservations'
       AND column_name='arrival_evidence'
  ) THEN
    RETURN;  -- ya no hay nada que revertir
  END IF;

  SELECT string_agg(DISTINCT p.proname, ', ' ORDER BY p.proname) INTO v_dep
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.prosrc ~ '(arrival_evidence|arrival_confirmed_by|pin_validated_at|started_by|ended_by)';
  IF v_dep IS NOT NULL THEN
    RAISE EXCEPTION
      'Estas funciones usan las columnas nuevas: %. Quitarlas las romperia. Abortando.', v_dep;
  END IF;

  SELECT string_agg(table_name, ', ') INTO v_dep
    FROM information_schema.views
   WHERE table_schema = 'public'
     AND view_definition ~ '(arrival_evidence|arrival_confirmed_by|pin_validated_at|started_by|ended_by)';
  IF v_dep IS NOT NULL THEN
    RAISE EXCEPTION 'Estas vistas usan las columnas nuevas: %. Abortando.', v_dep;
  END IF;

  RAISE NOTICE 'FRENO 2 OK — ninguna funcion ni vista depende de las 5 columnas';
END
$f2$;

-- ───────────────────────────────────────────────────────────────────────────
-- REVERSION
-- ───────────────────────────────────────────────────────────────────────────
ALTER TABLE public.reservations DROP CONSTRAINT IF EXISTS fk_res_arrival_confirmed_by;
ALTER TABLE public.reservations DROP CONSTRAINT IF EXISTS fk_res_started_by;
ALTER TABLE public.reservations DROP CONSTRAINT IF EXISTS fk_res_ended_by;
ALTER TABLE public.reservations DROP CONSTRAINT IF EXISTS chk_res_arrival_evidence;

ALTER TABLE public.reservations
  DROP COLUMN IF EXISTS arrival_evidence,
  DROP COLUMN IF EXISTS arrival_confirmed_by,
  DROP COLUMN IF EXISTS pin_validated_at,
  DROP COLUMN IF EXISTS started_by,
  DROP COLUMN IF EXISTS ended_by;

-- ───────────────────────────────────────────────────────────────────────────
-- POSTCONDICIONES DEL ROLLBACK
-- ───────────────────────────────────────────────────────────────────────────
DO $post$
DECLARE
  v_n   INT;
  v_txt TEXT;
  r     RECORD;
BEGIN
  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema='public' AND table_name='reservations'
     AND column_name IN ('arrival_evidence','arrival_confirmed_by',
                         'pin_validated_at','started_by','ended_by');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Quedaron % de las 5 columnas. Abortando.', v_n;
  END IF;

  SELECT count(*) INTO v_n
    FROM pg_constraint
   WHERE conrelid = 'public.reservations'::regclass
     AND conname IN ('fk_res_arrival_confirmed_by','fk_res_started_by',
                     'fk_res_ended_by','chk_res_arrival_evidence');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Quedaron % constraints de sql/740. Abortando.', v_n;
  END IF;

  -- Las columnas PREEXISTENTES del historial siguen ahi: el rollback no
  -- debe haberse llevado nada que no fuera suyo.
  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema='public' AND table_name='reservations'
     AND column_name IN ('group_arrived_at','group_en_route_at','arrival_verified',
                         'arrival_gps_verified','event_started_at','event_ended_at',
                         'actual_duration_minutes','arrival_code');
  IF v_n <> 8 THEN
    RAISE EXCEPTION
      'Desaparecio alguna columna preexistente del historial (% de 8). Esto no deberia poder pasar. Abortando.', v_n;
  END IF;

  -- Ninguna funcion cambio
  FOR r IN
    SELECT * FROM (VALUES
      ('release_group_earnings_atomic', '5446941b2d5ed0526ae00b191ef00b52'),
      ('release_half_on_arrival',       '1da363cc946cfef3df34d88c0f1c9f68'),
      ('group_confirm_arrival',         '9815a981e6ee1ddac507b3a610679f24'),
      ('mark_abandoned_reservations',   'f0b19e158e4069599874df38182b3dd6'),
      ('start_event',                   '391570c4f26c2b473fb116586c903c5a')
    ) AS t(nombre, md5_esperado)
  LOOP
    SELECT md5(p.prosrc) INTO v_txt
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname='public' AND p.proname = r.nombre LIMIT 1;
    IF v_txt IS DISTINCT FROM r.md5_esperado THEN
      RAISE EXCEPTION 'La funcion % cambio durante el rollback. Abortando.', r.nombre;
    END IF;
  END LOOP;

  -- Canarios
  SELECT count(*) INTO v_n
    FROM information_schema.role_table_grants
   WHERE table_schema='public' AND privilege_type='TRUNCATE'
     AND grantee IN ('anon','authenticated');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'C5: TRUNCATE anon/auth es % y debe ser 0. Abortando.', v_n;
  END IF;

  SELECT count(*) INTO v_n
    FROM pg_class
   WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'C7: hay % tablas sin RLS. Abortando.', v_n;
  END IF;

  RAISE NOTICE 'ROLLBACK de sql/740 OK — 5 columnas, 3 FK y 1 CHECK eliminados; nada mas tocado';
END
$post$;

COMMIT;
