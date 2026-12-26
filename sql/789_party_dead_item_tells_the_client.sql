-- sql/789 — Arma mi fiesta: avisarle al cliente cuando un proveedor se cae.
--
-- Hallazgo de la auditoría del flujo (2026-12-22). El armado está bien hecho:
-- las respuestas se guardan en party_internal.answers y se publican en lote,
-- y el cliente YA tiene cómo recuperarse — PartyResultScreen muestra "Buscar
-- alternativas" para los servicios en 'rejected'/'expired'/'blocked_no_visa'
-- y client_party_replacement crea la cotización de reemplazo.
--
-- El hueco no es el mecanismo: es que nadie le avisa que entre a usarlo.
--
--   1. RECHAZO. group/QuoteDetailScreen rechaza con un UPDATE directo
--      (status='rejected'). No hay RPC ni trigger que notifique, así que el
--      cliente NO se entera de nada: su fiesta se queda en "verás los precios
--      cuando todos hayan cotizado" para siempre, y las respuestas que los
--      otros proveedores ya dieron se quedan guardadas sin publicarse.
--      process_party hace bien en no publicar (falta un servicio), pero el
--      cliente nunca sabe que le toca mover ficha.
--
--   2. EXPIRACIÓN. expire_stale_quotes sí notifica a los 3 días, pero con el
--      texto del flujo suelto ("puedes pedir cotización a otro grupo") y
--      mandando a `screen: 'Reservations'` — donde no hay nada que hacer con
--      una fiesta. El botón de reemplazo vive en PartyResult.
--
-- Se arregla con dos piezas, las dos aditivas:
--   A. Trigger nuevo: cuando una cotización DE UNA FIESTA abierta muere, se le
--      avisa al cliente y se le manda a PartyResult, que es donde puede elegir
--      el reemplazo. Una sola vez por cotización.
--   B. El aviso genérico de expiración se suprime para las cotizaciones de
--      fiesta, igual que ya se suprimía el de "te cotizaron" — reutilizando la
--      misma función suppress_single, que ya comprueba exactamente eso. Así el
--      cliente recibe un solo aviso y apunta a la pantalla correcta.
--
-- No mueve dinero ni toca el publicado en lote.

BEGIN;

CREATE OR REPLACE FUNCTION party_internal.notify_dead_item()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_event uuid;
  v_client uuid;
  v_category text;
BEGIN
  -- Solo fiestas ABIERTAS: si ya se publicó el lote (ready_notified_at) o el
  -- item ya fue reemplazado, este aviso no aplica.
  SELECT e.id, e.client_id, i.category
    INTO v_event, v_client, v_category
  FROM party_proposal_items i
  JOIN party_proposals p ON p.id = i.proposal_id
  JOIN events e ON e.id = p.event_id
  WHERE i.quote_id = NEW.id
    AND i.item_status = 'requested'
    AND p.status = 'requested'
    AND p.ready_notified_at IS NULL;

  IF v_event IS NULL OR v_client IS NULL THEN
    RETURN NULL;
  END IF;

  -- Una sola vez por cotización, aunque el status se mueva varias veces.
  IF EXISTS (
    SELECT 1 FROM notifications
    WHERE user_id = v_client AND data->>'party_dead_quote' = NEW.id::text
  ) THEN
    RETURN NULL;
  END IF;

  INSERT INTO notifications (user_id, type, title, body, data)
  VALUES (
    v_client,
    'system',
    'Un proveedor de tu fiesta no podrá',
    'Entra a tu fiesta y elige otro para ese servicio: te mostramos las alternativas disponibles.',
    jsonb_build_object(
      'screen', 'PartyResult',
      'event_id', v_event,
      'party_dead_quote', NEW.id,
      'category', v_category
    )
  );
  RETURN NULL;
END $$;

-- CREATE OR REPLACE TRIGGER (PG 14+) en vez de DROP + CREATE: no deja ventana
-- sin trigger y no necesita un DROP sobre produccion.
CREATE OR REPLACE TRIGGER zz_party_dead_item
AFTER UPDATE ON public.quotes
FOR EACH ROW
WHEN (NEW.status IN ('rejected', 'expired', 'blocked_no_visa')
      AND OLD.status IS DISTINCT FROM NEW.status)
EXECUTE FUNCTION party_internal.notify_dead_item();

-- B. El aviso genérico de expiración, para cotizaciones de fiesta, lo sustituye
--    el de arriba. suppress_single ya comprueba "esta cotización es de una
--    fiesta Y el destinatario es su cliente", así que solo hay que ampliarle el
--    disparador. El aviso al GRUPO no se toca: ahí user_id es el dueño, no el
--    cliente, y la condición de suppress_single no se cumple.
CREATE OR REPLACE TRIGGER party_single
BEFORE INSERT ON public.notifications
FOR EACH ROW
WHEN (NEW.type IN ('quote_received', 'quote_expired'))
EXECUTE FUNCTION party_internal.suppress_single();

COMMIT;
