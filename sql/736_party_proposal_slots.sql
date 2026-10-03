-- ═══════════════════════════════════════════════════════════════════════════
-- sql/736 — ARMA MI FIESTA: slots de servicio (prepara "Musica 1 / Musica 2")
-- ═══════════════════════════════════════════════════════════════════════════
-- Migracion ADITIVA sobre lo que dejo sql/734, que YA ESTA APLICADA y no se
-- toca. Dos cambios y nada mas:
--
--   1. columna  party_proposal_items.slot_no smallint NOT NULL DEFAULT 1
--   2. la identidad activa de un servicio pasa de
--         (proposal_id, category, COALESCE(genre,''))
--      a  (proposal_id, category, COALESCE(genre,''), slot_no)
--
-- ── POR QUE ────────────────────────────────────────────────────────────────
-- `(categoria, genero)` NO identifica un servicio: "Musica 1" y "Musica 2" son
-- dos servicios distintos del mismo tipo, igual que "Inflable 1" e "Inflable 2".
-- Con el indice de 734 un cliente no podria pedir dos grupos nortenos. Esta
-- migracion deja el modelo preparado SIN construir todavia esa UX: la app de
-- V1 siempre usa slot_no = 1, asi que el comportamiento observable no cambia.
--
-- Se elige `slot_no smallint` y no un `slot_key` de texto libre porque un
-- numero es ordenable, se genera con max(slot_no)+1 por categoria, y no invita
-- a cadenas arbitrarias que fragmentarian la identidad. El orden VISUAL sigue
-- siendo `position`; `slot_no` es identidad, no presentacion.
--
-- ── SEGURA TAMBIEN CON FILAS EXISTENTES ────────────────────────────────────
-- Hoy las tablas estan en 0/0, pero esta migracion NO depende de eso:
--   · `ADD COLUMN ... NOT NULL DEFAULT 1` da slot_no = 1 a toda fila que ya
--     exista (default rapido de PG11+, sin reescribir la tabla);
--   · ANTES de sustituir el indice se comprueba que no habria duplicados bajo
--     la identidad NUEVA — y ademas se verifica que no los hay bajo la VIEJA,
--     porque con todas las filas en slot_no = 1 las dos identidades son
--     equivalentes y cualquier diferencia significaria corrupcion previa;
--   · no se borra ni se reconstruye ningun item;
--   · no se toca `party_proposals`, ni `quotes`, ni `events`, ni el historial
--     (`replaced` / `removed` conservan su fila, su quote_id y su enlace).
-- Cualquier condicion inesperada ABORTA la transaccion completa.
--
-- El orden de reemplazo documentado en sql/734 sigue siendo valido tal cual:
-- el sustituto hereda el MISMO slot_no del item reemplazado.
--
-- ROLLBACK: sql/736_party_proposal_slots_ROLLBACK.sql
-- PRUEBAS : sql/737_party_proposal_slots_tests.sql
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

CREATE TEMP TABLE _b736 (k TEXT PRIMARY KEY, v TEXT) ON COMMIT DROP;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 0 — PREFLIGHT
-- ═══════════════════════════════════════════════════════════════════════════
DO $p0$
DECLARE
  v_n   INT;
  v_def TEXT;
BEGIN
  -- 0.a sql/734 tiene que estar aplicada
  IF to_regclass('public.party_proposal_items') IS NULL
     OR to_regclass('public.party_proposals') IS NULL
     OR to_regclass('public.v_party_proposal_progress') IS NULL THEN
    RAISE EXCEPTION 'sql/734 no esta aplicada: faltan sus objetos. Abortando.';
  END IF;

  -- 0.b la columna NO debe existir todavia (si existe, esto ya se aplico)
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema='public' AND table_name='party_proposal_items'
                AND column_name='slot_no') THEN
    RAISE EXCEPTION 'party_proposal_items.slot_no ya existe. sql/736 no se reaplica. Abortando.';
  END IF;

  -- 0.c el indice viejo debe existir y ser EXACTAMENTE el de 734
  SELECT indexdef INTO v_def FROM pg_indexes
   WHERE schemaname='public' AND indexname='ux_ppi_servicio_unico';
  IF v_def IS NULL THEN
    RAISE EXCEPTION 'No existe ux_ppi_servicio_unico. El esquema no es el que dejo 734. Abortando.';
  END IF;
  IF v_def LIKE '%slot_no%' THEN
    RAISE EXCEPTION 'ux_ppi_servicio_unico ya incluye slot_no. Abortando.';
  END IF;
  IF v_def NOT LIKE '%COALESCE(genre%' OR v_def NOT LIKE '%item_status%' THEN
    RAISE EXCEPTION 'ux_ppi_servicio_unico no tiene la definicion esperada de 734: %. Abortando.', v_def;
  END IF;

  -- 0.d NO HABRIA DUPLICADOS bajo la identidad NUEVA.
  --     Con todas las filas existentes en slot_no = 1 (el default), la
  --     identidad nueva es equivalente a la vieja, asi que esto tambien
  --     detecta corrupcion previa del indice de 734.
  SELECT count(*) INTO v_n FROM (
    SELECT proposal_id, category, COALESCE(genre,'') AS g, count(*) AS c
      FROM public.party_proposal_items
     WHERE item_status IN ('suggested','requested')
     GROUP BY proposal_id, category, COALESCE(genre,'')
    HAVING count(*) > 1
  ) d;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Hay % combinaciones (propuesta, categoria, genero) con mas de un item activo. Bajo la identidad nueva con slot_no=1 habria duplicados. Abortando sin tocar nada.', v_n;
  END IF;

  -- 0.e linea base de TODO lo que esta migracion no debe mover
  INSERT INTO _b736(k,v) VALUES
   ('items',        (SELECT count(*)::text FROM public.party_proposal_items)),
   ('items_activos',(SELECT count(*)::text FROM public.party_proposal_items
                      WHERE item_status IN ('suggested','requested'))),
   ('items_hist',   (SELECT count(*)::text FROM public.party_proposal_items
                      WHERE item_status IN ('replaced','removed'))),
   ('items_quote',  (SELECT count(*)::text FROM public.party_proposal_items
                      WHERE quote_id IS NOT NULL)),
   ('propuestas',   (SELECT count(*)::text FROM public.party_proposals)),
   ('quotes',       (SELECT count(*)::text FROM public.quotes)),
   ('eventos',      (SELECT count(*)::text FROM public.events)),
   ('checks',       (SELECT count(*)::text FROM pg_constraint
                      WHERE conrelid IN ('public.party_proposals'::regclass,
                                         'public.party_proposal_items'::regclass) AND contype='c')),
   ('politicas',    (SELECT count(*)::text FROM pg_policies WHERE schemaname='public'
                      AND tablename IN ('party_proposals','party_proposal_items'))),
   ('acl_anon',     (SELECT count(DISTINCT (table_name,privilege_type))::text
                      FROM information_schema.role_table_grants
                      WHERE table_schema='public' AND grantee='anon'
                        AND table_name IN ('party_proposals','party_proposal_items',
                                           'v_party_proposal_item_state','v_party_proposal_progress'))),
   ('acl_auth',     (SELECT count(DISTINCT (table_name,privilege_type))::text
                      FROM information_schema.role_table_grants
                      WHERE table_schema='public' AND grantee='authenticated'
                        AND table_name IN ('party_proposals','party_proposal_items',
                                           'v_party_proposal_item_state','v_party_proposal_progress'))),
   ('truncate',     (SELECT count(*)::text FROM information_schema.role_table_grants
                      WHERE table_schema='public' AND privilege_type='TRUNCATE'
                        AND grantee IN ('anon','authenticated'))),
   ('anon_writes',  (SELECT count(*)::text FROM information_schema.role_table_grants
                      WHERE table_schema='public' AND grantee='anon'
                        AND privilege_type IN ('INSERT','UPDATE','DELETE'))),
   ('sin_rls',      (SELECT count(*)::text FROM pg_class
                      WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity)),
   ('secdef_anon',  (SELECT count(*)::text FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
                      WHERE ns.nspname='public' AND p.prosecdef
                        AND has_function_privilege('anon', p.oid, 'EXECUTE')));

  IF (SELECT v FROM _b736 WHERE k='checks')    <> '13' THEN RAISE EXCEPTION 'Hay % CHECK y 734 dejo 13. Abortando.', (SELECT v FROM _b736 WHERE k='checks'); END IF;
  IF (SELECT v FROM _b736 WHERE k='politicas') <> '6'  THEN RAISE EXCEPTION 'Hay % politicas y 734 dejo 6. Abortando.', (SELECT v FROM _b736 WHERE k='politicas'); END IF;
  IF (SELECT v FROM _b736 WHERE k='acl_anon')  <> '0'  THEN RAISE EXCEPTION 'anon tiene % privilegios y debe tener 0. Abortando.', (SELECT v FROM _b736 WHERE k='acl_anon'); END IF;
  IF (SELECT v FROM _b736 WHERE k='truncate')  <> '0'  THEN RAISE EXCEPTION 'TRUNCATE anon/auth es % y debe ser 0. Abortando.', (SELECT v FROM _b736 WHERE k='truncate'); END IF;

  RAISE NOTICE 'PASO 0 OK — 734 aplicada, slot_no ausente, indice de 734 intacto, 0 duplicados bajo la identidad nueva, % items existentes',
    (SELECT v FROM _b736 WHERE k='items');
END
$p0$;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 1 — la columna
-- ═══════════════════════════════════════════════════════════════════════════
-- NOT NULL DEFAULT 1 da slot_no = 1 a toda fila existente. En PG11+ es un
-- default rapido: no reescribe la tabla y no toca ninguna fila una por una.
ALTER TABLE public.party_proposal_items
  ADD COLUMN slot_no smallint NOT NULL DEFAULT 1;

ALTER TABLE public.party_proposal_items
  ADD CONSTRAINT chk_ppi_slot_no CHECK (slot_no >= 1);

COMMENT ON COLUMN public.party_proposal_items.slot_no IS
  'sql/736 — numero de slot del servicio dentro de su categoria: "Musica 1", "Musica 2", "Inflable 1". La identidad ACTIVA de un servicio es (proposal_id, category, COALESCE(genre,''''), slot_no). DEFAULT 1 y la app de V1 siempre usa 1, asi que el comportamiento no cambia hasta que exista la UX de servicios repetidos. El orden visual es `position`, no esto. Un sustituto HEREDA el slot_no del item que reemplaza.';


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 2 — verificar las filas existentes ANTES de tocar el indice
-- ═══════════════════════════════════════════════════════════════════════════
DO $p2$
DECLARE
  v_n INT;
BEGIN
  -- 2.a toda fila existente quedo en slot_no = 1
  SELECT count(*) INTO v_n FROM public.party_proposal_items WHERE slot_no <> 1;
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% filas quedaron con slot_no <> 1 y el default es 1. Abortando.', v_n;
  END IF;
  SELECT count(*) INTO v_n FROM public.party_proposal_items WHERE slot_no IS NULL;
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% filas con slot_no NULL, y la columna es NOT NULL. Abortando.', v_n;
  END IF;

  -- 2.b no se perdio ni se gano ninguna fila
  IF (SELECT count(*)::text FROM public.party_proposal_items) <> (SELECT v FROM _b736 WHERE k='items') THEN
    RAISE EXCEPTION 'El numero de items cambio al agregar la columna. Abortando.';
  END IF;

  -- 2.c duplicados bajo la identidad NUEVA, ahora con la columna real
  SELECT count(*) INTO v_n FROM (
    SELECT proposal_id, category, COALESCE(genre,'') AS g, slot_no, count(*) AS c
      FROM public.party_proposal_items
     WHERE item_status IN ('suggested','requested')
     GROUP BY proposal_id, category, COALESCE(genre,''), slot_no
    HAVING count(*) > 1
  ) d;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Hay % duplicados bajo (propuesta, categoria, genero, slot). No se puede crear el indice unico. Abortando.', v_n;
  END IF;

  RAISE NOTICE 'PASO 2 OK — todas las filas en slot_no=1, sin duplicados bajo la identidad nueva';
END
$p2$;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 3 — sustituir el indice de identidad
-- ═══════════════════════════════════════════════════════════════════════════
-- Mismo nombre y mismo predicado parcial que en 734: el historial
-- (replaced/removed) sigue fuera del indice, asi que reemplazar y volver a
-- intentar no choca, y el orden de reemplazo de 734 no cambia.
DROP INDEX public.ux_ppi_servicio_unico;

CREATE UNIQUE INDEX ux_ppi_servicio_unico
  ON public.party_proposal_items (proposal_id, category, COALESCE(genre, ''), slot_no)
  WHERE item_status IN ('suggested','requested');


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 4 — POSTCONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $p4$
DECLARE
  v_n   INT;
  v_def TEXT;
BEGIN
  -- 4.a la columna quedo como se diseño
  SELECT count(*) INTO v_n FROM information_schema.columns
   WHERE table_schema='public' AND table_name='party_proposal_items'
     AND column_name='slot_no' AND data_type='smallint'
     AND is_nullable='NO'
     -- tolerante al formato: PG puede reportar '1' o '1::smallint'
     AND column_default IS NOT NULL AND column_default LIKE '1%';
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'slot_no no quedo smallint NOT NULL DEFAULT 1. Abortando.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                  WHERE conrelid='public.party_proposal_items'::regclass
                    AND conname='chk_ppi_slot_no' AND contype='c') THEN
    RAISE EXCEPTION 'Falta chk_ppi_slot_no. Abortando.';
  END IF;

  -- 4.b el indice nuevo incluye slot_no y conserva el predicado parcial
  SELECT indexdef INTO v_def FROM pg_indexes
   WHERE schemaname='public' AND indexname='ux_ppi_servicio_unico';
  IF v_def IS NULL THEN
    RAISE EXCEPTION 'ux_ppi_servicio_unico no existe tras la sustitucion. Abortando.';
  END IF;
  IF v_def NOT LIKE '%slot_no%' THEN
    RAISE EXCEPTION 'El indice nuevo no incluye slot_no: %. Abortando.', v_def;
  END IF;
  IF v_def NOT LIKE '%UNIQUE%'
     OR v_def NOT LIKE '%COALESCE(genre%'
     OR v_def NOT LIKE '%item_status%' THEN
    RAISE EXCEPTION 'El indice nuevo perdio UNIQUE, el COALESCE del genero o el predicado parcial: %. Abortando.', v_def;
  END IF;

  -- 4.c siguen siendo 8 indices y ahora 14 CHECK (13 + slot_no)
  SELECT count(*) INTO v_n FROM pg_indexes
   WHERE schemaname='public' AND indexname IN
     ('ux_pp_event_viva','ix_pp_event','ix_pp_status','ix_ppi_proposal_pos',
      'ux_ppi_servicio_unico','ux_ppi_quote','ix_ppi_group','ix_ppi_huecos');
  IF v_n <> 8 THEN RAISE EXCEPTION 'Hay % de 8 indices. Abortando.', v_n; END IF;

  SELECT count(*) INTO v_n FROM pg_constraint
   WHERE conrelid IN ('public.party_proposals'::regclass,'public.party_proposal_items'::regclass)
     AND contype='c';
  IF v_n <> 14 THEN RAISE EXCEPTION 'Hay % CHECK y esperaba 14 (los 13 de 734 + slot_no). Abortando.', v_n; END IF;

  -- 4.d NADA de 734 se movio: datos, historial, politicas, RLS, ACL
  IF (SELECT count(*)::text FROM public.party_proposal_items) <> (SELECT v FROM _b736 WHERE k='items')
     OR (SELECT count(*)::text FROM public.party_proposal_items WHERE item_status IN ('suggested','requested')) <> (SELECT v FROM _b736 WHERE k='items_activos')
     OR (SELECT count(*)::text FROM public.party_proposal_items WHERE item_status IN ('replaced','removed')) <> (SELECT v FROM _b736 WHERE k='items_hist')
     OR (SELECT count(*)::text FROM public.party_proposal_items WHERE quote_id IS NOT NULL) <> (SELECT v FROM _b736 WHERE k='items_quote') THEN
    RAISE EXCEPTION 'Cambiaron los items, su historial o sus enlaces a quotes. Abortando.';
  END IF;
  IF (SELECT count(*)::text FROM public.party_proposals) <> (SELECT v FROM _b736 WHERE k='propuestas')
     OR (SELECT count(*)::text FROM public.quotes) <> (SELECT v FROM _b736 WHERE k='quotes')
     OR (SELECT count(*)::text FROM public.events) <> (SELECT v FROM _b736 WHERE k='eventos') THEN
    RAISE EXCEPTION 'Cambiaron propuestas, quotes o events. sql/736 no debe tocarlos. Abortando.';
  END IF;

  IF (SELECT count(*)::text FROM pg_policies WHERE schemaname='public'
       AND tablename IN ('party_proposals','party_proposal_items')) <> (SELECT v FROM _b736 WHERE k='politicas') THEN
    RAISE EXCEPTION 'Cambio el numero de politicas. Abortando.';
  END IF;
  IF (SELECT count(*) FROM pg_policies WHERE schemaname='public'
       AND tablename IN ('party_proposals','party_proposal_items') AND cmd <> 'SELECT') <> 0 THEN
    RAISE EXCEPTION 'Aparecio una politica de escritura. Abortando.';
  END IF;
  IF (SELECT count(*) FROM pg_class WHERE relnamespace='public'::regnamespace
       AND relname IN ('party_proposals','party_proposal_items') AND relrowsecurity) <> 2 THEN
    RAISE EXCEPTION 'Alguna tabla perdio RLS. Abortando.';
  END IF;

  -- 4.e ACL: la columna nueva NO reabre nada
  IF (SELECT count(DISTINCT (table_name,privilege_type))::text FROM information_schema.role_table_grants
       WHERE table_schema='public' AND grantee='anon'
         AND table_name IN ('party_proposals','party_proposal_items',
                            'v_party_proposal_item_state','v_party_proposal_progress'))
     <> (SELECT v FROM _b736 WHERE k='acl_anon') THEN
    RAISE EXCEPTION 'anon gano privilegios. Abortando.';
  END IF;
  IF (SELECT count(DISTINCT (table_name,privilege_type))::text FROM information_schema.role_table_grants
       WHERE table_schema='public' AND grantee='authenticated'
         AND table_name IN ('party_proposals','party_proposal_items',
                            'v_party_proposal_item_state','v_party_proposal_progress'))
     <> (SELECT v FROM _b736 WHERE k='acl_auth') THEN
    RAISE EXCEPTION 'Cambiaron los privilegios de authenticated. Abortando.';
  END IF;
  IF (SELECT count(*) FROM information_schema.role_table_grants
       WHERE table_schema='public' AND grantee='authenticated' AND privilege_type <> 'SELECT'
         AND table_name IN ('party_proposals','party_proposal_items',
                            'v_party_proposal_item_state','v_party_proposal_progress')) <> 0 THEN
    RAISE EXCEPTION 'authenticated gano escritura o TRUNCATE. Abortando.';
  END IF;

  -- 4.f los canarios de la ronda de seguridad
  IF (SELECT count(*)::text FROM information_schema.role_table_grants
       WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated'))
     <> (SELECT v FROM _b736 WHERE k='truncate') THEN
    RAISE EXCEPTION 'TRUNCATE para anon/authenticated cambio. Abortando.';
  END IF;
  IF (SELECT count(*)::text FROM information_schema.role_table_grants
       WHERE table_schema='public' AND grantee='anon' AND privilege_type IN ('INSERT','UPDATE','DELETE'))
     <> (SELECT v FROM _b736 WHERE k='anon_writes') THEN
    RAISE EXCEPTION 'Las escrituras de anon cambiaron. Abortando.';
  END IF;
  IF (SELECT count(*)::text FROM pg_class
       WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity)
     <> (SELECT v FROM _b736 WHERE k='sin_rls') THEN
    RAISE EXCEPTION 'Aparecio una tabla sin RLS. Abortando.';
  END IF;
  IF (SELECT count(*)::text FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
       WHERE ns.nspname='public' AND p.prosecdef AND has_function_privilege('anon', p.oid,'EXECUTE'))
     <> (SELECT v FROM _b736 WHERE k='secdef_anon') THEN
    RAISE EXCEPTION 'Cambio la superficie SECDEF alcanzable por anon. Abortando.';
  END IF;

  -- 4.g la FK del historial sigue diferible (el reemplazo depende de eso)
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='public.party_proposal_items'::regclass
       AND contype='f' AND condeferrable AND condeferred
       AND conname ILIKE '%replaced_by_item_id%') THEN
    RAISE EXCEPTION 'La FK replaced_by_item_id dejo de ser diferible. Abortando.';
  END IF;

  RAISE NOTICE 'PASO 4 OK — slot_no smallint NOT NULL DEFAULT 1, indice de identidad con slot_no, 8 indices, 14 CHECK, 6 politicas solo SELECT, ACL y canarios intactos, 0 filas perdidas';
END
$p4$;

COMMIT;
