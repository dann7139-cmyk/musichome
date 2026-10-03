-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK de sql/734 — ARMA MI FIESTA · ETAPA 1
-- ═══════════════════════════════════════════════════════════════════════════
-- NO SE EJECUTA SALVO EMERGENCIA DELIBERADA.
--
-- Elimina los 4 objetos que creo sql/734 y NADA MAS. Como sql/734 solo CREA
-- objetos nuevos (no altera ninguna tabla existente, no concede nada sobre
-- objetos preexistentes y no escribe una sola fila), el rollback es un DROP
-- limpio: no hay nada que "restaurar".
--
-- ── PROTECCION CONTRA PERDIDA DE DATOS ─────────────────────────────────────
-- Si ya hay propuestas reales, este script ABORTA en vez de borrarlas en
-- silencio. Para forzarlo hay que poner `v_forzar := true` a conciencia,
-- entendiendo que se pierden las propuestas y sus renglones.
-- Las COTIZACIONES NO se pierden nunca: viven en `quotes`, que este rollback
-- no toca. Lo unico que se perderia es el agrupamiento (que servicio iba con
-- que proveedor dentro de la propuesta).
--
-- `events` tampoco se toca: nunca fue modificada por sql/734.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

DO $r1$
DECLARE
  -- ponlo en true SOLO si aceptas perder las propuestas existentes
  v_forzar     BOOLEAN := false;
  v_propuestas INT := 0;
  v_items      INT := 0;
  v_con_quote  INT := 0;
BEGIN
  IF to_regclass('public.party_proposals') IS NULL THEN
    RAISE NOTICE 'party_proposals no existe: sql/734 no esta aplicada. Nada que revertir.';
    RETURN;
  END IF;

  EXECUTE 'SELECT count(*) FROM public.party_proposals'      INTO v_propuestas;
  EXECUTE 'SELECT count(*) FROM public.party_proposal_items' INTO v_items;
  EXECUTE 'SELECT count(*) FROM public.party_proposal_items WHERE quote_id IS NOT NULL' INTO v_con_quote;

  IF (v_propuestas > 0 OR v_items > 0) AND NOT v_forzar THEN
    RAISE EXCEPTION
      'Hay % propuestas y % renglones (% ya enlazados a una cotizacion). Este rollback los borraria. Si de verdad quieres continuar, pon v_forzar := true. Las cotizaciones en `quotes` NO se pierden en ningun caso.',
      v_propuestas, v_items, v_con_quote;
  END IF;

  RAISE NOTICE 'Revirtiendo sql/734 — % propuestas y % renglones seran eliminados', v_propuestas, v_items;
END
$r1$;

-- Las vistas primero: dependen de las tablas.
DROP VIEW IF EXISTS public.v_party_proposal_progress;
DROP VIEW IF EXISTS public.v_party_proposal_item_state;

-- Los items antes que las propuestas (FK). CASCADE no hace falta: no hay
-- ningun otro objeto del esquema que dependa de estas tablas — sql/734 es la
-- unica cosa que las menciona.
DROP TABLE IF EXISTS public.party_proposal_items;
DROP TABLE IF EXISTS public.party_proposals;

DO $r2$
DECLARE
  v_n INT;
BEGIN
  -- los 4 objetos se fueron
  IF to_regclass('public.party_proposals') IS NOT NULL
     OR to_regclass('public.party_proposal_items') IS NOT NULL
     OR to_regclass('public.v_party_proposal_item_state') IS NOT NULL
     OR to_regclass('public.v_party_proposal_progress') IS NOT NULL THEN
    RAISE EXCEPTION 'Quedo algun objeto de sql/734 sin eliminar. Abortando.';
  END IF;

  -- no quedaron politicas ni indices huerfanos con esos nombres
  SELECT count(*) INTO v_n FROM pg_policies
   WHERE schemaname='public' AND tablename IN ('party_proposals','party_proposal_items');
  IF v_n <> 0 THEN RAISE EXCEPTION 'Quedan % politicas huerfanas. Abortando.', v_n; END IF;

  SELECT count(*) INTO v_n FROM pg_indexes
   WHERE schemaname='public' AND indexname IN
     ('ux_pp_event_viva','ix_pp_event','ix_pp_status','ix_ppi_proposal_pos',
      'ux_ppi_servicio_unico','ux_ppi_quote','ix_ppi_group','ix_ppi_huecos');
  IF v_n <> 0 THEN RAISE EXCEPTION 'Quedan % indices huerfanos. Abortando.', v_n; END IF;

  -- NADA mas se movio: los canarios de la ronda de seguridad siguen igual
  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
   WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated');
  IF v_n <> 0 THEN RAISE EXCEPTION 'TRUNCATE para anon/authenticated es % y debe ser 0. Abortando.', v_n; END IF;

  SELECT count(*) INTO v_n FROM pg_class
   WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity;
  IF v_n <> 0 THEN RAISE EXCEPTION 'Hay % tablas sin RLS y debe ser 0. Abortando.', v_n; END IF;

  -- events y quotes intactas (nunca fueron tocadas)
  IF to_regclass('public.events') IS NULL OR to_regclass('public.quotes') IS NULL THEN
    RAISE EXCEPTION 'events o quotes desaparecieron. Esto no deberia poder pasar. Abortando.';
  END IF;

  RAISE NOTICE 'ROLLBACK OK — 4 objetos eliminados, 0 politicas/indices huerfanos, TRUNCATE=0, RLS intacto, events y quotes sin tocar';
END
$r2$;

COMMIT;
