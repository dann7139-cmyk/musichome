-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK de sql/738 v2 — generador read-only de "Arma mi fiesta"
-- ═══════════════════════════════════════════════════════════════════════════
-- NO SE EJECUTA SALVO EMERGENCIA DELIBERADA.
--
-- Revertir esto NO reabre ningun agujero de seguridad: client_suggest_party es
-- READ-ONLY, no escribe nada y no mueve dinero. Lo unico que se pierde es la
-- capacidad de generar propuestas; "Arma mi fiesta" vuelve a quedarse en la
-- seleccion de servicios (PartyNeedsScreen) y el cliente sigue teniendo la ruta
-- tradicional "Explorar por mi cuenta" -> EventCategoryPicker -> QuoteForm,
-- que nunca dependio de esta funcion.
--
-- NO MODIFICA DATOS. Elimina unicamente el objeto que creo sql/738:
--     funcion  client_suggest_party(uuid, jsonb, text)
--
-- NO toca: sql/734 (party_proposals, party_proposal_items, sus 6 politicas y
-- sus 2 vistas), sql/736 (slot_no y su indice de identidad), can_schedule,
-- genre_matches, genre_category_key, genre_category_key_exact, tz_for_event,
-- la funcion de rango ocupado, events, groups, quotes, reservations, el guard
-- _00_guard_reservation_columns, Fase A/B del PIN, logica financiera,
-- comision, Stripe/Conekta, payouts, temporizador, Express, extra_hours,
-- event_breaks, notificaciones, ni 697/700.
--
-- No necesita freno de datos: sql/738 no escribe ni una fila.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

-- ───────────────────────────────────────────────────────────────────────────
-- PREFLIGHT — linea base para demostrar que no se lleva nada mas
-- ───────────────────────────────────────────────────────────────────────────
DO $pre$
BEGIN
  IF to_regprocedure('public.client_suggest_party(uuid,jsonb,text)') IS NULL THEN
    RAISE NOTICE 'client_suggest_party(uuid,jsonb,text) no existe: sql/738 no esta aplicada. Nada que revertir.';
  END IF;

  PERFORM set_config('daricefy.r738_pp',
    (SELECT count(*)::text FROM public.party_proposals), true);
  PERFORM set_config('daricefy.r738_ppi',
    (SELECT count(*)::text FROM public.party_proposal_items), true);
  PERFORM set_config('daricefy.r738_pol',
    (SELECT count(*)::text FROM pg_policy
      WHERE polrelid IN ('public.party_proposals'::regclass,
                         'public.party_proposal_items'::regclass)), true);
  PERFORM set_config('daricefy.r738_idx',
    (SELECT count(*)::text FROM pg_indexes
      WHERE schemaname='public'
        AND tablename IN ('party_proposals','party_proposal_items')), true);

  RAISE NOTICE 'PREFLIGHT del rollback OK — linea base registrada';
END
$pre$;

-- ───────────────────────────────────────────────────────────────────────────
-- REVERSION — unicamente el objeto de sql/738
-- ───────────────────────────────────────────────────────────────────────────
DROP FUNCTION IF EXISTS public.client_suggest_party(uuid, jsonb, text);

-- ───────────────────────────────────────────────────────────────────────────
-- POSTCONDICIONES
-- ───────────────────────────────────────────────────────────────────────────
DO $post$
DECLARE v_n INT;
BEGIN
  -- 1. el objeto se fue
  IF to_regprocedure('public.client_suggest_party(uuid,jsonb,text)') IS NOT NULL THEN
    RAISE EXCEPTION 'Quedo la funcion client_suggest_party. Abortando.';
  END IF;

  -- 2. y NADA MAS se fue: las dependencias que 738 solo LEIA siguen vivas
  IF to_regprocedure('public.can_schedule(uuid,date,tstzrange,uuid)') IS NULL
     OR to_regprocedure('public.genre_matches(text,text)') IS NULL
     OR to_regprocedure('public.genre_category_key(text)') IS NULL
     OR to_regprocedure('public.genre_category_key_exact(text)') IS NULL
     OR to_regprocedure('public.tz_for_event(text,text)') IS NULL THEN
    RAISE EXCEPTION 'El rollback se llevo una dependencia ajena. Abortando.';
  END IF;

  -- 3. sql/734 y sql/736 intactos
  IF to_regclass('public.party_proposals') IS NULL
     OR to_regclass('public.party_proposal_items') IS NULL THEN
    RAISE EXCEPTION 'Desaparecio una tabla de sql/734. Abortando.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema='public' AND table_name='party_proposal_items'
                    AND column_name='slot_no') THEN
    RAISE EXCEPTION 'Desaparecio slot_no (sql/736). Abortando.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_indexes
                  WHERE schemaname='public' AND indexname='ux_ppi_servicio_unico') THEN
    RAISE EXCEPTION 'Desaparecio el indice de identidad de sql/736. Abortando.';
  END IF;

  SELECT count(*) INTO v_n FROM pg_policy
   WHERE polrelid IN ('public.party_proposals'::regclass,
                      'public.party_proposal_items'::regclass);
  IF v_n <> current_setting('daricefy.r738_pol')::int THEN
    RAISE EXCEPTION 'Cambiaron las politicas de party_proposals/items. Abortando.';
  END IF;

  SELECT count(*) INTO v_n FROM pg_indexes
   WHERE schemaname='public' AND tablename IN ('party_proposals','party_proposal_items');
  IF v_n <> current_setting('daricefy.r738_idx')::int THEN
    RAISE EXCEPTION 'Cambiaron los indices de party_proposals/items. Abortando.';
  END IF;

  -- 4. CERO datos tocados
  IF (SELECT count(*) FROM public.party_proposals) <> current_setting('daricefy.r738_pp')::bigint
     OR (SELECT count(*) FROM public.party_proposal_items) <> current_setting('daricefy.r738_ppi')::bigint THEN
    RAISE EXCEPTION 'Cambiaron las filas: este rollback NO debe tocar datos. Abortando.';
  END IF;

  -- 5. canarios
  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
   WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated');
  IF v_n <> 0 THEN RAISE EXCEPTION 'C5: TRUNCATE anon/auth = %. Abortando.', v_n; END IF;

  SELECT count(*) INTO v_n FROM pg_class
   WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity;
  IF v_n <> 0 THEN RAISE EXCEPTION 'C7: % tablas sin RLS. Abortando.', v_n; END IF;

  RAISE NOTICE 'ROLLBACK de sql/738 OK — generador eliminado; 734, 736 y todas las dependencias intactas; cero datos tocados';
END
$post$;

COMMIT;
