-- ═══════════════════════════════════════════════════════════════════════════
-- sql/751 — Diagnostico y limpieza del ensayo sql/750
-- ═══════════════════════════════════════════════════════════════════════════
--
-- PARA QUE EXISTE
--   sql/750 termina en ROLLBACK, asi que en condiciones normales NO deja
--   nada. Pero hay un escenario en el que si podria dejar restos: que el
--   editor de SQL ejecute las sentencias en transacciones SEPARADAS en vez de
--   en una sola. En ese caso el ROLLBACK final solo desharia la ultima, y lo
--   anterior quedaria confirmado.
--
--   Este archivo sirve para COMPROBARLO y, si hiciera falta, limpiarlo.
--
-- ── SECCION A — DIAGNOSTICO (solo lectura, se puede correr siempre) ───────
--   Ejecuta la Seccion A despues del ensayo. Si TODO sale en 0, no hay nada
--   que hacer y la Seccion B no se toca.
--
-- ── SECCION B — LIMPIEZA (esta COMENTADA a proposito) ────────────────────
--   Solo se descomenta si la Seccion A encuentra restos. Borra UNICAMENTE lo
--   marcado como 'ZZ-PRUEBA-749', nunca datos reales.
-- ═══════════════════════════════════════════════════════════════════════════


-- ╔═══════════════════════════════════════════════════════════════════════╗
-- ║  SECCION A — DIAGNOSTICO.  Todo debe salir en 0.                       ║
-- ╚═══════════════════════════════════════════════════════════════════════╝
SELECT
  (SELECT count(*) FROM public.events
    WHERE address LIKE 'ZZ-PRUEBA-749%')                    AS eventos_de_prueba,
  (SELECT count(*) FROM public.quotes
    WHERE event_address LIKE 'ZZ-PRUEBA-749%')              AS cotizaciones_de_prueba,
  (SELECT count(*) FROM public.party_proposals)             AS propuestas_totales,
  (SELECT count(*) FROM public.party_proposal_items)        AS items_totales,
  (SELECT count(*) FROM pg_proc p
     JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN ('client_save_party_proposal',
                        'client_get_party_proposal'))       AS funciones_de_748,
  (SELECT count(*) FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'party_proposal_items'
      AND column_name = 'group_snapshot')                   AS columna_group_snapshot,
  -- Si el ensayo hubiera tocado un proveedor real, esto seria > 0.
  -- NO debe serlo: sql/750 no hace ni un UPDATE sobre groups.
  (SELECT count(*) FROM public.groups
    WHERE updated_at > now() - interval '30 minutes')       AS proveedores_tocados_30min,
  -- Avisos encolados en la ultima media hora. El ensayo no deberia generar
  -- ninguno, y los que hubiera serian de la actividad normal de la app.
  (SELECT count(*) FROM public.notifications
    WHERE created_at > now() - interval '30 minutes')       AS avisos_ultima_media_hora;


-- ╔═══════════════════════════════════════════════════════════════════════╗
-- ║  SECCION B — LIMPIEZA.  Descomentar SOLO si la Seccion A trajo restos. ║
-- ╚═══════════════════════════════════════════════════════════════════════╝
--
-- ORDEN OBLIGATORIO. No es arbitrario:
--   party_proposal_items.quote_id tiene FK ON DELETE RESTRICT, asi que no se
--   puede borrar la cotizacion de prueba mientras un item la referencie. Y
--   events -> party_proposals es ON DELETE CASCADE, asi que borrar el evento
--   se lleva la propuesta y sus items. Por eso: items, cotizacion, propuesta,
--   evento. Las funciones y la columna, al final.
--
-- BEGIN;
--
-- -- 1. Items de las propuestas de los eventos de prueba.
-- DELETE FROM public.party_proposal_items i
--  USING public.party_proposals pp, public.events e
--  WHERE i.proposal_id = pp.id
--    AND pp.event_id = e.id
--    AND e.address LIKE 'ZZ-PRUEBA-749%';
--
-- -- 2. La cotizacion de prueba (ya sin items que la retengan).
-- DELETE FROM public.quotes
--  WHERE event_address LIKE 'ZZ-PRUEBA-749%';
--
-- -- 3. Las propuestas de los eventos de prueba.
-- DELETE FROM public.party_proposals pp
--  USING public.events e
--  WHERE pp.event_id = e.id
--    AND e.address LIKE 'ZZ-PRUEBA-749%';
--
-- -- 4. Los eventos de prueba.
-- DELETE FROM public.events
--  WHERE address LIKE 'ZZ-PRUEBA-749%';
--
-- -- 5. Las funciones, SOLO si el ensayo las dejo creadas sin que se haya
-- --    autorizado aplicar sql/748.
-- DROP FUNCTION IF EXISTS public.client_save_party_proposal(uuid, jsonb, timestamptz, boolean);
-- DROP FUNCTION IF EXISTS public.client_get_party_proposal(uuid);
--
-- -- 6. La columna. OJO: solo si NO hay ninguna fila real con snapshot.
-- --    Si hubiera datos de clientes, NO se ejecuta esta linea.
-- DO $limpia$
-- BEGIN
--   IF (SELECT count(*) FROM public.party_proposal_items
--        WHERE group_snapshot IS NOT NULL) = 0 THEN
--     ALTER TABLE public.party_proposal_items DROP COLUMN IF EXISTS group_snapshot;
--     RAISE NOTICE 'group_snapshot eliminada (no habia datos).';
--   ELSE
--     RAISE NOTICE 'group_snapshot CONSERVADA: tiene datos de clientes.';
--   END IF;
-- END;
-- $limpia$;
--
-- -- 7. Comprobar que quedo limpio ANTES de confirmar.
-- SELECT
--   (SELECT count(*) FROM public.events WHERE address LIKE 'ZZ-PRUEBA-749%') AS eventos,
--   (SELECT count(*) FROM public.quotes WHERE event_address LIKE 'ZZ-PRUEBA-749%') AS cotizaciones,
--   (SELECT count(*) FROM public.party_proposals)      AS propuestas,
--   (SELECT count(*) FROM public.party_proposal_items) AS items;
--
-- -- Si los cuatro salen en 0:  COMMIT;
-- -- Si algo no cuadra:         ROLLBACK;
-- ═══════════════════════════════════════════════════════════════════════════
