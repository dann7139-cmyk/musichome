-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK de sql/748 — guardar y recuperar la fiesta
-- ═══════════════════════════════════════════════════════════════════════════
-- NO SE EJECUTA SALVO EMERGENCIA DELIBERADA.
--
-- QUE DESHACE
--   Elimina las dos funciones que creo sql/748. Nada mas.
--
-- QUE **NO** DESHACE, A PROPOSITO
--   · NO borra ninguna fila de party_proposals ni de party_proposal_items.
--     Las fiestas que los clientes ya hayan guardado se quedan donde estan.
--     Borrarlas seria destruir datos del cliente para arreglar un problema de
--     codigo, y eso no se hace nunca.
--   · **NO elimina la columna `group_snapshot`**, aunque la creara sql/748.
--     Esa columna guarda la evidencia de a quien eligio el cliente, y es el
--     unico sitio donde queda si al proveedor lo borraron. Un DROP COLUMN la
--     perderia para siempre. La columna es nullable y no molesta a nadie si
--     se queda; si de verdad hubiera que quitarla, es una decision aparte y
--     deliberada, no parte de un rollback.
--   · NO toca las tablas, los indices, los CHECK ni las politicas RLS: sql/748
--     no creo ninguno de ellos (vienen de sql/736).
--   · NO toca la FK de group_id, que sql/748 tampoco modifico.
--   · NO toca cotizaciones, pagos, reservas ni notificaciones.
--
-- CONSECUENCIA DE EJECUTARLO
--   La app pierde la capacidad de guardar y de recuperar la fiesta. Si las
--   pantallas ya llaman a estas RPC, empezaran a recibir un error de funcion
--   inexistente (PGRST202 / 42883). Antes de ejecutarlo hay que dejar de
--   llamarlas desde la app, o aceptar que "Continuar mi fiesta" falle.
--
--   Los datos ya guardados siguen siendo legibles directamente por el dueño
--   del evento, porque las politicas de SELECT de sql/736 no dependen de estas
--   funciones.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

DROP FUNCTION IF EXISTS public.client_save_party_proposal(uuid, jsonb, timestamptz, boolean);
DROP FUNCTION IF EXISTS public.client_get_party_proposal(uuid);

-- Postcondiciones del rollback: comprobar que se fueron las funciones y que
-- NO se fue ningun dato.
DO $post$
DECLARE
  v_fn    int;
  v_prop  int;
  v_items int;
  v_idx   int;
BEGIN
  SELECT count(*) INTO v_fn
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND p.proname IN ('client_save_party_proposal', 'client_get_party_proposal');
  IF v_fn <> 0 THEN
    RAISE EXCEPTION 'Quedaron % funciones sin eliminar. Abortando.', v_fn;
  END IF;

  SELECT count(*) INTO v_prop  FROM public.party_proposals;
  SELECT count(*) INTO v_items FROM public.party_proposal_items;

  -- La columna de evidencia TIENE que seguir ahi: no es parte del rollback.
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='party_proposal_items'
      AND column_name='group_snapshot'
  ) THEN
    RAISE EXCEPTION 'El rollback no debe eliminar group_snapshot y ya no esta. Abortando.';
  END IF;

  SELECT count(*) INTO v_idx FROM pg_indexes
  WHERE schemaname = 'public'
    AND indexname IN ('ux_pp_event_viva', 'ux_ppi_servicio_unico', 'ux_ppi_quote');
  IF v_idx <> 3 THEN
    RAISE EXCEPTION 'El rollback no debe tocar indices y hay % de 3. Abortando.', v_idx;
  END IF;

  RAISE NOTICE 'ROLLBACK 748 OK — 2 funciones eliminadas; datos intactos: % propuestas, % items; 3 indices conservados.',
    v_prop, v_items;
END;
$post$;

COMMIT;
