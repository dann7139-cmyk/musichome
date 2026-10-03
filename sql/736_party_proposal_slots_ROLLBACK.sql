-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK de sql/736 — slots de servicio
-- ═══════════════════════════════════════════════════════════════════════════
-- NO SE EJECUTA SALVO EMERGENCIA DELIBERADA.
--
-- Devuelve la identidad activa a la de sql/734
-- (proposal_id, category, COALESCE(genre,'')) y quita la columna slot_no.
--
-- ── FRENO: ABORTA SI ALGUIEN YA USA slot_no > 1 ────────────────────────────
-- Volver al indice de 3 columnas DESTRUIRIA la distincion entre "Musica 1" y
-- "Musica 2": dos items que hoy conviven legitimamente pasarian a ser
-- duplicados. Por eso, si existe UNA sola fila con slot_no > 1, este rollback
-- se niega a continuar y no toca nada.
--
-- Son DOS comprobaciones distintas y las dos tienen que pasar:
--   1. ninguna fila con slot_no > 1 (ni activa ni en historial: un
--      'replaced'/'removed' con slot 2 es evidencia de que la funcionalidad
--      se uso de verdad y su historial importa);
--   2. el indice de 3 columnas se puede crear SIN conflicto sobre los datos
--      actuales. Es la prueba empirica de la 1: si fallara, habria duplicados.
--
-- NO borra items, NO toca party_proposals, NO toca quotes, NO toca events y
-- NO pierde historial.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

DO $r0$
DECLARE
  v_n     INT;
  v_items INT;
BEGIN
  IF to_regclass('public.party_proposal_items') IS NULL THEN
    RAISE EXCEPTION 'party_proposal_items no existe. Abortando.';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema='public' AND table_name='party_proposal_items'
                    AND column_name='slot_no') THEN
    RAISE NOTICE 'slot_no no existe: sql/736 no esta aplicada. Nada que revertir.';
    RETURN;
  END IF;

  SELECT count(*) INTO v_items FROM public.party_proposal_items;

  -- ── FRENO 1: ninguna fila usa slot_no > 1 ───────────────────────────────
  SELECT count(*) INTO v_n FROM public.party_proposal_items WHERE slot_no > 1;
  IF v_n > 0 THEN
    RAISE EXCEPTION
      'HAY % items con slot_no > 1 (de % en total). Revertir sql/736 destruiria la distincion entre servicios repetidos del mismo tipo ("Musica 1" vs "Musica 2") y los convertiria en duplicados. Este rollback NO continua. Si de verdad hay que revertir, primero hay que decidir que se hace con esos items — a mano y a conciencia.',
      v_n, v_items;
  END IF;

  -- ── FRENO 2: el indice viejo cabe sobre los datos actuales ──────────────
  -- Se crea con nombre temporal para comprobarlo de verdad, y se tira.
  BEGIN
    CREATE UNIQUE INDEX _rb736_prueba
      ON public.party_proposal_items (proposal_id, category, COALESCE(genre, ''))
      WHERE item_status IN ('suggested','requested');
    DROP INDEX public._rb736_prueba;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'El indice de 3 columnas de sql/734 NO cabe sobre los datos actuales: hay servicios activos que solo se distinguen por slot_no. Abortando sin tocar nada.';
  END;

  RAISE NOTICE 'Frenos OK — % items, ninguno con slot_no > 1, el indice de 734 cabe. Revirtiendo.', v_items;
END
$r0$;

-- Sustitucion inversa: primero el indice (asi nunca queda la tabla sin
-- identidad unica), despues la columna.
DROP INDEX IF EXISTS public.ux_ppi_servicio_unico;

CREATE UNIQUE INDEX ux_ppi_servicio_unico
  ON public.party_proposal_items (proposal_id, category, COALESCE(genre, ''))
  WHERE item_status IN ('suggested','requested');

ALTER TABLE public.party_proposal_items
  DROP CONSTRAINT IF EXISTS chk_ppi_slot_no;

ALTER TABLE public.party_proposal_items
  DROP COLUMN IF EXISTS slot_no;

DO $r1$
DECLARE
  v_n   INT;
  v_def TEXT;
BEGIN
  -- la columna y su CHECK se fueron
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema='public' AND table_name='party_proposal_items'
                AND column_name='slot_no') THEN
    RAISE EXCEPTION 'slot_no sigue existiendo. Abortando.';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_constraint
              WHERE conrelid='public.party_proposal_items'::regclass AND conname='chk_ppi_slot_no') THEN
    RAISE EXCEPTION 'chk_ppi_slot_no sigue existiendo. Abortando.';
  END IF;

  -- el indice volvio a ser el de 734
  SELECT indexdef INTO v_def FROM pg_indexes
   WHERE schemaname='public' AND indexname='ux_ppi_servicio_unico';
  IF v_def IS NULL OR v_def LIKE '%slot_no%'
     OR v_def NOT LIKE '%COALESCE(genre%' OR v_def NOT LIKE '%item_status%' THEN
    RAISE EXCEPTION 'El indice no volvio a la definicion de 734: %. Abortando.', COALESCE(v_def,'(ausente)');
  END IF;

  -- no quedo el indice de prueba
  IF EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public' AND indexname='_rb736_prueba') THEN
    RAISE EXCEPTION 'Quedo el indice temporal _rb736_prueba. Abortando.';
  END IF;

  -- 8 indices, 13 CHECK (los de 734), 6 politicas
  SELECT count(*) INTO v_n FROM pg_indexes
   WHERE schemaname='public' AND indexname IN
     ('ux_pp_event_viva','ix_pp_event','ix_pp_status','ix_ppi_proposal_pos',
      'ux_ppi_servicio_unico','ux_ppi_quote','ix_ppi_group','ix_ppi_huecos');
  IF v_n <> 8 THEN RAISE EXCEPTION 'Hay % de 8 indices. Abortando.', v_n; END IF;

  SELECT count(*) INTO v_n FROM pg_constraint
   WHERE conrelid IN ('public.party_proposals'::regclass,'public.party_proposal_items'::regclass)
     AND contype='c';
  IF v_n <> 13 THEN RAISE EXCEPTION 'Hay % CHECK y 734 dejo 13. Abortando.', v_n; END IF;

  SELECT count(*) INTO v_n FROM pg_policies WHERE schemaname='public'
   AND tablename IN ('party_proposals','party_proposal_items');
  IF v_n <> 6 THEN RAISE EXCEPTION 'Hay % politicas y 734 dejo 6. Abortando.', v_n; END IF;

  -- los canarios siguen igual
  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
   WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated');
  IF v_n <> 0 THEN RAISE EXCEPTION 'TRUNCATE anon/auth es % y debe ser 0. Abortando.', v_n; END IF;

  SELECT count(*) INTO v_n FROM pg_class
   WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity;
  IF v_n <> 0 THEN RAISE EXCEPTION 'Hay % tablas sin RLS. Abortando.', v_n; END IF;

  -- la FK del historial sigue diferible
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='public.party_proposal_items'::regclass
       AND contype='f' AND condeferrable AND condeferred
       AND conname ILIKE '%replaced_by_item_id%') THEN
    RAISE EXCEPTION 'La FK replaced_by_item_id dejo de ser diferible. Abortando.';
  END IF;

  RAISE NOTICE 'ROLLBACK OK — slot_no eliminado, identidad de 734 restaurada, 8 indices, 13 CHECK, 6 politicas, canarios intactos, 0 items perdidos';
END
$r1$;

COMMIT;
