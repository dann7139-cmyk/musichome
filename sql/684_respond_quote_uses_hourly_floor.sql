-- ============================================================================
-- 684 — La cotizacion del concierge usa el piso por hora
-- ============================================================================
-- sql/683 dejo el motor puesto pero INERTE: mientras nadie le pase las horas,
-- calculate_final_price se comporta igual que siempre (20% plano). Este archivo
-- es el que lo enciende, y solo para la cotizacion principal.
--
-- UN SOLO CAMBIO DE FONDO respecto a sql/653:
--   antes:  calculate_final_price(v_group_total)
--   ahora:  calculate_final_price(v_group_total, false, NULL, NULL,
--                                 v_quote.duration_hours, v_moneda)
--
-- LAS HORAS EXTRA SE QUEDAN EN 20% PURO, A PROPOSITO. Sus tres llamadas siguen
-- sin pasar horas. La razon no es pereza: admin_propose_extra_hours recupera el
-- neto del grupo con ROUND(v_client_total / 1.20), y admin_get_concierge_live_
-- reservations hace lo mismo con overtime_Xh_price. Un MAX() no se invierte
-- dividiendo — si el piso tocara las horas extra, esas dos funciones le
-- pagarian mal al grupo. Mientras overtime siga en 20% exacto, /1.20 es exacto.
--
-- Ademas se corrige algo que ya estaba mal desde antes: commission_pct se
-- guardaba SIEMPRE como 20 aunque el monto fuera otro. Ahora guarda el
-- porcentaje real que se cobro, para que los reportes no mientan.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.admin_respond_quote(
  p_quote_id uuid,
  p_base_price numeric,
  p_travel_cost numeric DEFAULT 0,
  p_overtime_1h_price numeric DEFAULT NULL,
  p_overtime_2h_price numeric DEFAULT NULL,
  p_overtime_3h_price numeric DEFAULT NULL,
  p_notes text DEFAULT NULL::text
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $fn$
DECLARE
  v_caller_role TEXT;
  v_quote       RECORD;
  v_group       RECORD;
  v_calc        JSONB;
  v_group_total NUMERIC;
  v_total       NUMERIC;
  v_ot1         NUMERIC;
  v_ot2         NUMERIC;
  v_ot3         NUMERIC;
  v_member_id   UUID;
  v_moneda      TEXT;
  v_horas       NUMERIC;
BEGIN
  SELECT role INTO v_caller_role FROM public.profiles WHERE id = auth.uid();
  IF v_caller_role NOT IN ('admin', 'admin_ops') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_admin');
  END IF;

  IF p_base_price IS NULL OR p_base_price <= 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_base_price');
  END IF;

  SELECT * INTO v_quote FROM public.quotes WHERE id = p_quote_id FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'quote_not_found'); END IF;
  IF v_quote.status <> 'pending' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'quote_not_pending', 'status', v_quote.status);
  END IF;

  SELECT id, owner_id, name, country, concierge_mode INTO v_group
  FROM public.groups WHERE id = v_quote.group_id;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'group_not_found'); END IF;

  IF NOT v_group.concierge_mode THEN
    RETURN jsonb_build_object('ok', false, 'error', 'group_not_in_concierge_mode');
  END IF;

  IF v_caller_role = 'admin_ops'
     AND public.country_code_of(v_group.country) <> public.admin_ops_country() THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_admin');
  END IF;

  -- El markup aplica sobre base+traslado combinados — mismo criterio que usa el
  -- grupo mismo al responder su propia cotizacion en GroupQuoteDetailScreen.
  v_group_total := p_base_price + COALESCE(p_travel_cost, 0);

  v_moneda := CASE public.country_code_of(v_group.country)
                WHEN 'US' THEN 'USD'
                WHEN 'CA' THEN 'CAD'
                ELSE 'MXN'
              END;

  -- Horas contratadas: es lo que define el piso. Si la cotizacion no las trae
  -- (categorias de tarifa fija: comida, renta, terraza) se usan 3, que es el
  -- mismo default que ya usa FLAT_RATE_DEFAULT_HOURS en la app y el minimo de
  -- contratacion real del usuario ("lo minimo son 3 horas").
  v_horas := COALESCE(NULLIF(v_quote.duration_hours, 0), 3);

  v_calc  := public.calculate_final_price(v_group_total, false, NULL, NULL, v_horas, v_moneda);
  v_total := (v_calc->>'final_price')::numeric;

  -- Horas extra: SIN horas -> 20% puro -> invertible con /1.20. Ver cabecera.
  IF p_overtime_1h_price IS NOT NULL AND p_overtime_1h_price > 0 THEN
    v_ot1 := (public.calculate_final_price(p_overtime_1h_price)->>'final_price')::numeric;
  END IF;
  IF p_overtime_2h_price IS NOT NULL AND p_overtime_2h_price > 0 THEN
    v_ot2 := (public.calculate_final_price(p_overtime_2h_price)->>'final_price')::numeric;
  END IF;
  IF p_overtime_3h_price IS NOT NULL AND p_overtime_3h_price > 0 THEN
    v_ot3 := (public.calculate_final_price(p_overtime_3h_price)->>'final_price')::numeric;
  END IF;

  UPDATE public.quotes SET
    status             = 'quoted',
    base_price         = p_base_price,
    travel_cost        = COALESCE(p_travel_cost, 0),
    commission_amount  = (v_calc->>'commission_amount')::numeric,
    -- Antes estaba clavado en 20 aunque el monto fuera otro. Ahora es el real.
    commission_pct     = (v_calc->>'commission_rate')::numeric,
    total_amount       = v_total,
    group_earnings     = v_group_total,
    overtime_1h_price  = COALESCE(v_ot1, overtime_1h_price),
    overtime_2h_price  = COALESCE(v_ot2, overtime_2h_price),
    overtime_3h_price  = COALESCE(v_ot3, overtime_3h_price),
    group_notes        = p_notes,
    updated_at         = NOW()
  WHERE id = p_quote_id;

  INSERT INTO public.notifications (user_id, type, title, body, data)
  VALUES (
    v_quote.client_id, 'quote_received',
    '📋 Recibiste una cotización',
    format('%s respondió tu solicitud. Total: $%s.', v_group.name, to_char(v_total, 'FM999,999,990.00')),
    jsonb_build_object('quote_id', p_quote_id)
  );

  FOR v_member_id IN
    SELECT ji.invited_user_id FROM public.job_invitations ji
    WHERE ji.group_id = v_group.id AND ji.invitation_type = 'membership' AND ji.status = 'accepted'
  LOOP
    INSERT INTO public.notifications (user_id, type, title, body, data)
    VALUES (v_member_id, 'quote_sent_to_client', '📋 Se envió una cotización',
      format('Se le envió una cotización de $%s al cliente.', to_char(v_total, 'FM999,999,990.00')),
      jsonb_build_object('quote_id', p_quote_id));
  END LOOP;

  RETURN jsonb_build_object(
    'ok', true,
    'total_amount',    v_total,
    'group_earnings',  v_group_total,
    -- Nuevos: para que la pantalla del admin pueda mostrar lo que de verdad le
    -- queda limpio, sin recalcularlo por su cuenta.
    'commission',      (v_calc->>'commission_amount')::numeric,
    'stripe_fee',      (v_calc->>'stripe_fee')::numeric,
    'net_to_platform', (v_calc->>'net_to_platform')::numeric,
    'net_per_hour',    (v_calc->>'net_per_hour')::numeric,
    'floor_applied',   (v_calc->>'floor_applied')::boolean,
    'capped_by_max',   (v_calc->>'capped_by_max')::boolean
  );
END;
$fn$;

COMMIT;
