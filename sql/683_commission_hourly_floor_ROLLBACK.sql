-- ============================================================================
-- ROLLBACK de 683 — NO CORRER salvo emergencia deliberada
-- ============================================================================
-- Devuelve calculate_final_price a la version de sql/510 (20% plano, sin piso
-- ni techo) y borra la configuracion de precios.
--
-- OJO ANTES DE CORRERLO:
--  * Si sql/684 ya esta aplicado, admin_respond_quote llama a la funcion con 6
--    argumentos y aqui se restaura la de 4 -> las cotizaciones del concierge
--    TRUENAN. Corre PRIMERO el rollback de 684.
--  * Las cotizaciones que ya se enviaron con piso NO se recalculan: el cliente
--    ya vio y acepto ese precio. Se quedan como estan, y esta bien: cambiar un
--    total ya aceptado seria peor que dejarlo.
--  * Se restaura la firma de 4 parametros SIN borrar la de 6. Postgres permite
--    ambas (son sobrecargas distintas); por eso se dropea explicitamente la de
--    6 para que no quede una llamada ambigua colgando.
-- ============================================================================

BEGIN;

DROP FUNCTION IF EXISTS public.calculate_final_price(numeric, boolean, text, text, numeric, text);

CREATE OR REPLACE FUNCTION public.calculate_final_price(
  p_base_price numeric,
  p_is_express boolean DEFAULT false,
  p_state      text    DEFAULT NULL::text,
  p_city       text    DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $fn$
DECLARE
  v_commission  NUMERIC(12,2);
  v_final       NUMERIC(12,2);
BEGIN
  IF p_base_price IS NULL OR p_base_price < 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_base_price');
  END IF;

  -- MODELO UNICO: markup 20% en TODA la app
  v_commission := ROUND(p_base_price * 0.20, 2);
  v_final      := p_base_price + v_commission;

  RETURN jsonb_build_object(
    'ok',                true,
    'base_price',        p_base_price,
    'commission_rate',   20,
    'commission_amount', v_commission,
    'final_price',       v_final,
    'group_earnings',    p_base_price,
    'multiplier',        1.0,
    'is_express',        COALESCE(p_is_express, false)
  );
END;
$fn$;

DROP FUNCTION IF EXISTS public.stripe_cost(numeric, text);
DROP TABLE IF EXISTS public.pricing_config;

COMMIT;
