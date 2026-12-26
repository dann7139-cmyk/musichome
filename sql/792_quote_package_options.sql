-- sql/792 — El proveedor de paquetes responde con TODOS sus paquetes y un
-- recargo por distancia; el cliente elige cuál quiere.
--
-- Pedido real 2026-12-22, repetido tres veces hasta quedar claro: "no quiero
-- que elija de uno por uno. Al poner el precio de traslado se sumará a todos
-- los paquetes, o sea 200 más a cada paquete". Antes el proveedor tenía que
-- escoger UN paquete y mandar un solo precio — el cliente no podía comparar.
--
-- Cómo queda:
--   · quotes.package_options guarda la INSTANTÁNEA de los paquetes al momento
--     de responder: [{"slot","name","base","surcharge"}]. Es instantánea a
--     propósito: si el proveedor luego edita sus paquetes, una cotización ya
--     enviada no cambia de precio a espaldas del cliente.
--   · La cotización sigue naciendo con un total real (el del paquete más
--     barato), NO con total en blanco. Así ninguna pantalla que ya existe se
--     encuentra una cotización 'quoted' sin importe — ese era el riesgo grande
--     de este cambio y se evita por diseño.
--   · Cuando el cliente elige, client_pick_quote_package RECALCULA en el
--     servidor (base del paquete + recargo → calculate_final_price) y reescribe
--     importe, comisión y ganancia. El teléfono nunca manda precios: manda el
--     slot y el servidor hace la cuenta.
--
-- NULL en package_options = cotización de precio único, exactamente como hoy.

BEGIN;

ALTER TABLE public.quotes ADD COLUMN IF NOT EXISTS package_options jsonb;

COMMENT ON COLUMN public.quotes.package_options IS
 'Opciones de paquete enviadas por un proveedor de tarifa fija (comida/renta/terraza). Instantanea al momento de responder: [{"slot","name","base","surcharge"}]. El cliente elige una con client_pick_quote_package y esa fija base_price/total_amount. NULL = cotizacion de precio unico, como siempre.';

CREATE OR REPLACE FUNCTION public.client_pick_quote_package(
  p_quote_id uuid,
  p_slot     text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_uid      uuid := auth.uid();
  v_quote    quotes;
  v_group    groups;
  v_opcion   jsonb;
  v_base     numeric;
  v_recargo  numeric;
  v_moneda   text;
  v_precio   jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_authenticated');
  END IF;

  SELECT * INTO v_quote FROM quotes WHERE id = p_quote_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found');
  END IF;

  -- Solo su dueño. Fail-closed: ni admin ni proveedor eligen por el cliente.
  IF v_quote.client_id IS DISTINCT FROM v_uid THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_owner');
  END IF;

  -- Solo mientras está cotizada y sin aceptar: después ya hay reserva y pago
  -- de por medio, y cambiar el importe ahí sería mover dinero ya comprometido.
  IF v_quote.status IS DISTINCT FROM 'quoted' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'quote_not_open', 'status', v_quote.status);
  END IF;

  IF v_quote.package_options IS NULL
     OR jsonb_typeof(v_quote.package_options) <> 'array' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'no_options');
  END IF;

  -- En "Arma mi fiesta" el cliente YA eligió paquete antes de pedir y los
  -- precios se publican en lote: no se toca por aquí.
  IF EXISTS (SELECT 1 FROM party_proposal_items i WHERE i.quote_id = p_quote_id) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'party_quote');
  END IF;

  SELECT opt INTO v_opcion
  FROM jsonb_array_elements(v_quote.package_options) opt
  WHERE opt->>'slot' = p_slot
  LIMIT 1;
  IF v_opcion IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'slot_not_found', 'slot', p_slot);
  END IF;

  v_base    := COALESCE((v_opcion->>'base')::numeric, 0);
  v_recargo := COALESCE((v_opcion->>'surcharge')::numeric, 0);
  IF v_base <= 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_option_price');
  END IF;
  IF v_recargo < 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_surcharge');
  END IF;

  SELECT * INTO v_group FROM groups WHERE id = v_quote.group_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'group_not_found');
  END IF;

  v_moneda := CASE country_code_of(v_group.country)
                WHEN 'US' THEN 'USD'
                WHEN 'CA' THEN 'CAD'
                ELSE 'MXN'
              END;

  -- La comisión se calcula sobre paquete + recargo, igual que ya lo hace el
  -- proveedor al responder y admin_respond_quote ("el markup aplica sobre
  -- base+traslado combinados"). El recargo no se escapa de la comisión.
  v_precio := calculate_final_price(
    v_base + v_recargo, false,
    v_quote.event_estado, v_quote.event_municipio,
    COALESCE(v_quote.duration_hours, 3), v_moneda
  );
  IF COALESCE((v_precio->>'ok')::boolean, false) IS NOT TRUE THEN
    RETURN jsonb_build_object('ok', false, 'error', 'pricing_failed', 'detalle', v_precio);
  END IF;

  UPDATE quotes SET
    base_price          = v_base,
    travel_cost         = v_recargo,
    price_per_hour      = v_base,
    total_amount        = (v_precio->>'final_price')::numeric,
    commission_amount   = (v_precio->>'commission_amount')::numeric,
    commission_pct      = (v_precio->>'commission_rate')::numeric,
    group_earnings      = (v_precio->>'group_earnings')::numeric,
    preset_package_name = v_opcion->>'name',
    updated_at          = now()
  WHERE id = p_quote_id;

  INSERT INTO financial_audit_logs
    (entity_type, entity_id, action, actor_id, actor_role, amount, notes)
  VALUES ('quote', p_quote_id, 'client_picked_package', v_uid, 'client',
          (v_precio->>'final_price')::numeric,
          format('slot=%s paquete=%s base=%s recargo=%s', p_slot,
                 v_opcion->>'name', v_base, v_recargo));

  RETURN jsonb_build_object(
    'ok', true,
    'slot', p_slot,
    'name', v_opcion->>'name',
    'base', v_base,
    'surcharge', v_recargo,
    'total_amount', (v_precio->>'final_price')::numeric,
    'currency', v_moneda
  );
END $$;

REVOKE ALL ON FUNCTION public.client_pick_quote_package(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.client_pick_quote_package(uuid, text) TO authenticated;

COMMIT;
