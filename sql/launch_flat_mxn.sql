-- Lanzamiento MXN posterior a 683/684. Una sola operación atómica.
-- Reabrir la app tras activar para renovar la caché de precios.
DO $launch$
DECLARE
  src text;
  old_expr text;
  new_expr text;
  i integer;
BEGIN
  UPDATE public.pricing_config
     SET hourly_floor_net = 0, markup_rate = 0.15, max_markup_rate = 0.15
   WHERE currency_code = 'MXN'
     AND (markup_rate, hourly_floor_net, max_markup_rate) IN
         ((0.20,250,0.35),(0.20,0,0.20),(0.15,0,0.15));
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Revisar configuración MXN antes de cambiar la tarifa';
  END IF;

  -- Conservar las demás modificaciones y la firma desplegada. Fallar si
  -- cambió el cálculo esperado. Las horas extra se invierten con /1.20.
  SELECT pg_get_functiondef(p.oid) INTO STRICT src FROM pg_proc p
    WHERE p.pronamespace='public'::regnamespace AND p.proname='admin_respond_quote';
  FOR i IN 1..3 LOOP
    old_expr := format('(public.calculate_final_price(p_overtime_%sh_price)->>''final_price'')::numeric',i);
    new_expr := format('ROUND(p_overtime_%sh_price * 1.20, 2)',i);
    IF strpos(src,old_expr)=0 AND strpos(src,new_expr)=0 THEN
      RAISE EXCEPTION 'Revisar horas extra en admin_respond_quote';
    END IF;
    src := replace(src,old_expr,new_expr);
  END LOOP;
  EXECUTE src;

  SELECT pg_get_functiondef(p.oid) INTO STRICT src FROM pg_proc p
    WHERE p.pronamespace='public'::regnamespace AND p.proname='admin_propose_extra_hours';
  old_expr := '(public.calculate_final_price(p_bundle_price_net)->>''final_price'')::numeric';
  new_expr := 'ROUND(p_bundle_price_net * 1.20, 2)';
  IF strpos(src,old_expr)=0 AND strpos(src,new_expr)=0 THEN
    RAISE EXCEPTION 'Revisar tarifa de horas extra de conserjería';
  END IF;
  EXECUTE replace(src,old_expr,new_expr);

  SELECT pg_get_functiondef(p.oid) INTO STRICT src FROM pg_proc p
    WHERE p.pronamespace='public'::regnamespace AND p.proname='propose_event_request';
  old_expr := 'v_express_fee := ROUND(v_group_total * 0.20);';
  new_expr := $fee$v_express_fee := ROUND(v_group_total * CASE
    WHEN public.country_code_of(v_group.country) IN ('US','CA') THEN 0.20
    ELSE (SELECT markup_rate FROM public.pricing_config WHERE currency_code='MXN')
  END);$fee$;
  IF strpos(src,old_expr)=0 AND strpos(src,new_expr)=0 THEN
    RAISE EXCEPTION 'Revisar comisión en propose_event_request';
  END IF;
  EXECUTE replace(src,old_expr,new_expr);
  IF (public.calculate_final_price(2000,false,NULL,NULL,4,'MXN')->>'final_price')::numeric
      IS DISTINCT FROM 2300 THEN
    RAISE EXCEPTION 'Precio MXN inesperado';
  END IF;
END $launch$;
