-- sql/800 — El cliente puede descartar la fiesta que dejó a medias.
--
-- Pedido 2026-12-26: «cuando un cliente está armando su fiesta, se sale y le
-- aparece como continuar con mi fiesta. Pero eso ya no lo puede quitar […]
-- por si ya no quiero continuar con esa fiesta que estaba modificando».
--
-- La tarjeta «Continuar mi fiesta» sale de buscarFiestaEnCurso(), que busca
-- una party_proposals con status <> 'closed' y al menos un servicio vivo
-- ('suggested' o 'requested'). No existía NINGUNA forma de cerrarla: las tres
-- funciones del flujo (guardar, pedir cotizaciones, reemplazar) solo avanzan.
-- Por eso la tarjeta se quedaba pegada para siempre.
--
-- Qué hace: cierra la propuesta y da de baja sus servicios sugeridos.
--
-- Qué NO hace, a propósito: si el cliente YA pidió cotizaciones y alguna sigue
-- viva, no cierra nada y lo dice. Cerrar por detrás dejaría a proveedores
-- contestando una fiesta que ya no existe — exactamente el tipo de callejón sin
-- salida que se corrigió en sql/789 y sql/790. Primero se cancelan esas
-- cotizaciones; entonces esto ya la deja descartar.

BEGIN;

CREATE OR REPLACE FUNCTION public.client_discard_party_proposal(p_event_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_uid        uuid := auth.uid();
  v_proposal   uuid;
  v_status     text;
  v_vivas      int;
  v_dadas_baja int;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'no_session');
  END IF;

  -- Dueño del evento. Sin esto cualquiera podría cerrar la fiesta de otro.
  IF NOT EXISTS (SELECT FROM public.events e
                  WHERE e.id = p_event_id AND e.client_id = v_uid) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_owner');
  END IF;

  SELECT pp.id, pp.status INTO v_proposal, v_status
    FROM public.party_proposals pp
   WHERE pp.event_id = p_event_id
     AND pp.status <> 'closed'
   ORDER BY pp.updated_at DESC
   LIMIT 1
     FOR UPDATE;

  -- Ya no hay nada que descartar: se contesta bien, no con un error. El
  -- usuario pudo tocar dos veces, o cerrarla desde otro teléfono.
  IF v_proposal IS NULL THEN
    RETURN jsonb_build_object('ok', true, 'already_closed', true);
  END IF;

  -- Cotizaciones de esta fiesta que un proveedor todavía puede contestar.
  SELECT count(*) INTO v_vivas
    FROM public.party_proposal_items ppi
    JOIN public.quotes q ON q.id = ppi.quote_id
   WHERE ppi.proposal_id = v_proposal
     AND ppi.item_status = 'requested'
     AND q.status IN ('pending', 'quoted');

  IF v_vivas > 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'quotes_live', 'count', v_vivas);
  END IF;

  UPDATE public.party_proposal_items
     SET item_status = 'removed',
         removed_at  = now()
   WHERE proposal_id = v_proposal
     AND item_status IN ('suggested', 'requested');
  GET DIAGNOSTICS v_dadas_baja = ROW_COUNT;

  UPDATE public.party_proposals
     SET status     = 'closed',
         updated_at = now()
   WHERE id = v_proposal;

  RETURN jsonb_build_object('ok', true, 'proposal', v_proposal, 'removed', v_dadas_baja);
END
$$;

COMMENT ON FUNCTION public.client_discard_party_proposal(uuid) IS
 'Cierra la propuesta de fiesta a medias del cliente para que deje de ofrecerse como "Continuar mi fiesta". Se niega si quedan cotizaciones vivas, para no dejar proveedores contestando al vacio. sql/800.';

REVOKE ALL ON FUNCTION public.client_discard_party_proposal(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.client_discard_party_proposal(uuid) TO authenticated;

COMMIT;
