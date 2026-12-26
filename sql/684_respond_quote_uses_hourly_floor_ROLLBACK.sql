-- ============================================================================
-- ROLLBACK de 684 — NO CORRER salvo emergencia deliberada
-- ============================================================================
-- Devuelve admin_respond_quote a la version de sql/653: llama a
-- calculate_final_price con UN solo argumento (20% plano, sin piso) y vuelve a
-- guardar commission_pct = 20 fijo.
--
-- Este rollback es seguro de correr SOLO (sin tocar 683): la funcion de 683
-- sigue existiendo y acepta un solo argumento igual que antes, asi que al
-- dejar de pasarle las horas simplemente se apaga el piso. De hecho ESTE es el
-- rollback que hay que correr si solo se quiere apagar el piso sin desmontar
-- nada — correr tambien el de 683 no es necesario.
--
-- Las cotizaciones ya enviadas con piso NO se recalculan: el cliente ya vio y
-- acepto ese precio.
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

  v_group_total := p_base_price + COALESCE(p_travel_cost, 0);
  v_calc  := public.calculate_final_price(v_group_total);
  v_total := (v_calc->>'final_price')::numeric;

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
    commission_pct     = 20,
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

  RETURN jsonb_build_object('ok', true, 'total_amount', v_total, 'group_earnings', v_group_total);
END;
$fn$;

COMMIT;
