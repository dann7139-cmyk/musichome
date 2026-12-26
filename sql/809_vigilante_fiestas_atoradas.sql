-- sql/809 + 810 — Avisar cuando una fiesta se queda atorada sin publicarse.
-- (810 añadió el seguro de "fiesta sin proveedores"; aquí va ya incluido.)
--
-- El problema: party_internal.process_party puede rendirse en silencio.
--   · Si la moneda del proveedor no cuadra, lanza 'party_currency', y
--     process_queue lo atrapa como simple advertencia.
--   · Si el total sale NULL (por ejemplo, un grupo sin pais asignado, que
--     se cae del cruce con la tabla de paises), hace `return` sin mas.
-- En los dos casos: el cliente NUNCA recibe su cotizacion, el sistema
-- reintenta cada minuto para siempre y NADIE se entera.
--
-- Pasó de verdad: "Conjunto Inquebrantable" estaba activo sin pais (sql/808).
--
-- Este vigilante no toca la logica de publicacion (delicada, mueve dinero):
-- solo MIRA y avisa, una sola vez por fiesta.
--
-- Cron: */30 * * * *  (jobname 'watch-stuck-parties')

ALTER TABLE public.party_proposals
  ADD COLUMN IF NOT EXISTS stuck_notified_at timestamptz;

CREATE OR REPLACE FUNCTION public.watch_stuck_parties()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE v_fiesta record; v_avisadas int := 0;
BEGIN
  FOR v_fiesta IN
    SELECT pp.id, pp.event_id, e.event_date,
           (SELECT count(*) FROM public.party_proposal_items i
             WHERE i.proposal_id = pp.id AND i.item_status = 'requested') AS proveedores
      FROM public.party_proposals pp
      JOIN public.events e ON e.id = pp.event_id
     WHERE pp.status = 'requested'
       AND pp.ready_notified_at IS NULL
       AND pp.stuck_notified_at IS NULL
       AND e.event_date >= current_date
       AND pp.requested_at <= now() - interval '2 hours'
       -- Tiene proveedores de verdad (si no, lo de abajo se cumple por vacio
       -- y saldria una alarma falsa; una alarma falsa enseña a ignorarlas)
       AND EXISTS (SELECT 1 FROM public.party_proposal_items i
                    WHERE i.proposal_id = pp.id AND i.item_status = 'requested')
       -- La firma del atoro: NADIE sigue pendiente y aun asi no se publica
       AND NOT EXISTS (
         SELECT 1 FROM public.party_proposal_items i
           JOIN public.quotes q ON q.id = i.quote_id
          WHERE i.proposal_id = pp.id AND i.item_status = 'requested'
            AND q.status = 'pending')
  LOOP
    INSERT INTO public.notifications (user_id, type, title, body, data)
    SELECT p.id, 'admin_alert',
           'Arma mi fiesta · Cotizacion atorada',
           format('Los %s proveedores ya respondieron pero la cotizacion del evento del %s no se publica. '
               || 'Suele ser un grupo sin pais asignado o con moneda que no cuadra. Revisalo a mano.',
               v_fiesta.proveedores, v_fiesta.event_date),
           jsonb_build_object('screen','Notifications','event_id',v_fiesta.event_id,
                              'proposal_id',v_fiesta.id,'party_stuck',true)
      FROM public.profiles p WHERE p.role = 'admin';

    UPDATE public.party_proposals SET stuck_notified_at = now() WHERE id = v_fiesta.id;
    v_avisadas := v_avisadas + 1;
  END LOOP;
  RETURN v_avisadas;
END;
$function$;

REVOKE ALL ON FUNCTION public.watch_stuck_parties() FROM PUBLIC;

-- SELECT cron.schedule('watch-stuck-parties','*/30 * * * *',
--                      $$SELECT public.watch_stuck_parties();$$);
