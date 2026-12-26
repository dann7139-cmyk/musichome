-- After 773, 778 and 779. Only new clients send the pricing header.
-- No historical repricing. Pending proofs retain the terms shown on submission.
BEGIN;
ALTER TABLE public.deposit_payment_proofs
  ADD COLUMN discount_event_id uuid,
  ADD COLUMN discount_original numeric(14,2),
  ADD COLUMN discount_minimum numeric(14,2),
  ADD COLUMN discount_provider numeric(14,2),
  ADD CONSTRAINT deposit_discount_terms CHECK (
    (discount_event_id IS NULL AND discount_original IS NULL AND discount_minimum IS NULL AND discount_provider IS NULL)
    OR (discount_event_id IS NOT NULL AND currency_code = 'MXN'
      AND discount_provider IS NOT NULL AND discount_provider > 0
      AND discount_original IS NOT NULL AND discount_original >= discount_provider + 100
      AND discount_minimum IS NOT NULL AND discount_minimum > 0
      AND discount_minimum <= discount_original - 100));

-- A rejection releases the offer. A confirmed payment consumes it permanently.
CREATE UNIQUE INDEX deposit_discount_once_per_event
  ON public.deposit_payment_proofs(discount_event_id)
  WHERE discount_event_id IS NOT NULL AND status IN ('pending','approved');

-- Preserve signatures, privileges, bank verification and the existing ledger.
-- Stop if a newer function no longer has the expected integration points.
DO $install$
DECLARE
  src text;
  anchor text;
BEGIN
  SELECT pg_get_functiondef(oid) INTO STRICT src FROM pg_proc
    WHERE pronamespace='public'::regnamespace AND proname='client_get_deposit_instructions';
  anchor := 'SELECT id INTO v_pend FROM public.deposit_payment_proofs';
  IF strpos(src,anchor)=0 OR strpos(src,'v_res.client_id IS DISTINCT FROM v_uid')=0
    OR strpos(src,'ROUND(v_res.total_price * v_pct / 100.0, 2)')=0 THEN
    RAISE EXCEPTION 'Check instruction version';
  END IF;
  src := replace(src, 'DECLARE', 'DECLARE v_offer boolean; v_due numeric;');
  src := replace(src, 'ROUND(v_res.total_price * v_pct / 100.0, 2)', 'v_due');
  src := replace(src, anchor, $body$
    v_due := ROUND(v_res.total_price * v_pct / 100.0, 2);
    -- The earliest eligible booking anchors the discount before any provider
    -- is paid. An event without an authoritative ID cannot be deduplicated.
    SELECT EXISTS (
      SELECT 1 FROM public.reservations r
      WHERE r.id=p_reservation_id AND r.client_id=v_uid AND r.event_id IS NOT NULL
        AND (NULLIF(current_setting('request.headers',true),'')::jsonb->>'x-daricefy-pricing')='transfer100'
        AND r.currency_code='MXN' AND v_due>100 AND v_due<=r.total_price
        AND v_due >= r.total_price - COALESCE(r.group_earnings,r.base_price)
        AND NOT EXISTS (SELECT 1 FROM public.deposit_payment_proofs p
          WHERE p.discount_event_id=r.event_id AND p.status IN ('pending','approved'))
        AND r.id=(
          SELECT b.id FROM public.reservations b
          WHERE b.event_id=r.event_id AND b.client_id=v_uid AND b.currency_code='MXN'
            AND b.status NOT IN ('cancelled','rejected','expired','completed')
            AND COALESCE(b.payment_status,'unpaid') IN ('unpaid','pending','pending_payment','payment_failed')
            AND COALESCE(b.group_earnings,b.base_price)>0
            AND (b.base_price IS NULL OR b.group_earnings IS NULL OR b.base_price=b.group_earnings)
            AND b.total_price-COALESCE(b.group_earnings,b.base_price)>=100
            AND ROUND(b.total_price*v_pct/100,2)>100
            AND ROUND(b.total_price*v_pct/100,2)>=b.total_price-COALESCE(b.group_earnings,b.base_price)
          ORDER BY b.created_at,b.id LIMIT 1)
    ) INTO v_offer;
    IF v_offer THEN v_due := v_due-100; END IF;
  $body$ || anchor);
  anchor := '''total_price'',       v_res.total_price,';
  IF strpos(src,anchor)=0 THEN RAISE EXCEPTION 'Check transfer totals'; END IF;
  src := replace(src,anchor,anchor || $body$
    'transfer_discount', CASE WHEN v_offer THEN 100 ELSE 0 END,
    'transfer_total', v_res.total_price - CASE WHEN v_offer THEN 100 ELSE 0 END,
  $body$);
  EXECUTE src;

  SELECT pg_get_functiondef(oid) INTO STRICT src FROM pg_proc
    WHERE pronamespace='public'::regnamespace AND proname='client_submit_deposit_proof';
  anchor := 'INSERT INTO public.deposit_payment_proofs';
  IF strpos(src,anchor)=0 OR strpos(src,'RETURNING id INTO v_proof_id;')=0
    OR strpos(src,'v_res.client_id IS DISTINCT FROM v_uid')=0 THEN
    RAISE EXCEPTION 'Check proof submission version';
  END IF;
  src := replace(src,'DECLARE','DECLARE v_terms jsonb; v_locked public.reservations%ROWTYPE;');
  src := replace(src,anchor,$body$
    SELECT * INTO STRICT v_locked FROM public.reservations WHERE id=p_reservation_id FOR UPDATE;
    IF v_locked.client_id IS DISTINCT FROM v_uid OR v_locked.status IS DISTINCT FROM v_res.status
      OR v_locked.total_price IS DISTINCT FROM v_res.total_price
      OR v_locked.payment_status IS DISTINCT FROM v_res.payment_status THEN
      RETURN jsonb_build_object('ok',false,'error','transfer_terms_changed');
    END IF;
    v_terms := public.client_get_deposit_instructions(p_reservation_id);
    IF (v_terms->>'transfer_discount')::numeric=100 AND p_note='daricefy:transfer100' THEN
      IF ROUND(p_declared_amount,2) > (v_terms->>'transfer_total')::numeric THEN
        RETURN jsonb_build_object('ok',false,'error','amount_above_total');
      END IF;
    ELSIF p_note='daricefy:transfer100' THEN
      RETURN jsonb_build_object('ok',false,'error','transfer_terms_changed');
    END IF;
  $body$ || anchor);
  anchor := 'RETURNING id INTO v_proof_id;';
  src := replace(src,anchor,anchor || $body$
    IF (v_terms->>'transfer_discount')::numeric=100 AND p_note='daricefy:transfer100' THEN
      UPDATE public.deposit_payment_proofs SET
        discount_event_id=v_locked.event_id, discount_original=v_locked.total_price,
        discount_minimum=(v_terms->>'minimo')::numeric,
        discount_provider=COALESCE(v_locked.group_earnings,v_locked.base_price),
        client_note=CASE WHEN p_note='daricefy:transfer100' THEN NULL ELSE client_note END
        WHERE id=v_proof_id;
    END IF;
  $body$);
  EXECUTE src;

  SELECT pg_get_functiondef(oid) INTO STRICT src FROM pg_proc
    WHERE pronamespace='public'::regnamespace AND proname='admin_get_pending_deposit_proofs';
  anchor := 'ROUND(r.total_price * v_min_pct / 100.0, 2)';
  IF strpos(src,anchor)=0 OR strpos(src,'''mi_comision''')=0 THEN
    RAISE EXCEPTION 'Check pending proof breakdown';
  END IF;
  src := replace(src,anchor,'COALESCE(d.discount_minimum,ROUND(r.total_price * v_min_pct / 100.0, 2))');
  src := replace(src,'r.total_price','COALESCE(d.discount_original-100,r.total_price)');
  src := replace(src,'''mi_comision'',',$body$
    'transfer_discount',CASE WHEN d.discount_event_id IS NULL THEN 0 ELSE 100 END,
    'original_total',r.total_price,
    'mi_comision',$body$);
  EXECUTE src;

  SELECT pg_get_functiondef(oid) INTO STRICT src FROM pg_proc
    WHERE pronamespace='public'::regnamespace AND proname='admin_review_deposit_proof';
  anchor := 'IF v_monto > v_res.total_price THEN';
  IF strpos(src,anchor)=0 OR strpos(src,'SELECT * INTO v_proof FROM public.deposit_payment_proofs WHERE id = p_proof_id;')=0
    OR strpos(src,'v_minimo  := ROUND(v_res.total_price * v_min_pct / 100.0, 2);')=0
    OR strpos(src,'deposit_amount      = v_monto,')=0 THEN
    RAISE EXCEPTION 'Check approval version';
  END IF;
  src := replace(src,'SELECT * INTO v_proof FROM public.deposit_payment_proofs WHERE id = p_proof_id;',
    'SELECT * INTO v_proof FROM public.deposit_payment_proofs WHERE id = p_proof_id FOR UPDATE;');
  src := replace(src,anchor,$body$
    IF v_proof.discount_event_id IS NOT NULL THEN
      IF v_res.event_id IS DISTINCT FROM v_proof.discount_event_id
        OR v_res.client_id IS DISTINCT FROM v_proof.client_id
        OR v_res.payment_status IS DISTINCT FROM 'deposit_pending'
        OR v_res.total_price IS DISTINCT FROM v_proof.discount_original
        OR COALESCE(v_res.group_earnings,v_res.base_price) IS DISTINCT FROM v_proof.discount_provider
        OR v_res.currency_code IS DISTINCT FROM 'MXN' THEN
        RETURN jsonb_build_object('ok',false,'error','transfer_terms_changed');
      END IF;
      v_res.total_price := v_proof.discount_original-100;
    END IF;
  $body$ || anchor);
  src := replace(src,'v_minimo  := ROUND(v_res.total_price * v_min_pct / 100.0, 2);',
    'v_minimo := COALESCE(v_proof.discount_minimum,ROUND(v_res.total_price * v_min_pct / 100.0, 2));');
  -- Updating total_price fires calculate_commission. Only do so for a
  -- discounted proof, providing the original group amount to its base_price
  -- fallback. Leave the approval of all other proofs completely unchanged.
  anchor := 'UPDATE public.reservations' || chr(10) || '     SET status              = CASE';
  src := replace(src,chr(13)||chr(10),chr(10));
  IF strpos(src,anchor)=0 THEN RAISE EXCEPTION 'Check deposit settlement'; END IF;
  src := replace(src,anchor,$body$
    IF v_proof.discount_event_id IS NOT NULL THEN
      UPDATE public.reservations SET total_price=v_res.total_price,
        base_price=COALESCE(base_price,v_grupo_total), group_earnings=v_grupo_total,
        platform_commission=v_comision, service_fee_amount=v_comision, commission_amount=v_comision
      WHERE id=v_proof.reservation_id AND (base_price IS NULL OR base_price=v_grupo_total);
      IF NOT FOUND OR NOT EXISTS (
        SELECT 1 FROM public.reservations WHERE id=v_proof.reservation_id
          AND group_earnings=v_grupo_total AND total_price=v_res.total_price
          AND platform_commission=v_comision AND service_fee_amount=v_comision AND commission_amount=v_comision
      ) THEN RAISE EXCEPTION 'Transfer discount totals changed'; END IF;
    END IF;
  $body$ || anchor);
  anchor := 'END,' || chr(10) || '         jsonb_build_object(''reservation_id'', v_proof.reservation_id,';
  src := replace(src,chr(13)||chr(10),chr(10));
  IF strpos(src,anchor)=0 THEN RAISE EXCEPTION 'Check approval notification'; END IF;
  src := replace(src,anchor,$body$END || CASE WHEN v_proof.discount_event_id IS NOT NULL
           THEN ' Daricefy cubrió los $100 MXN de descuento. Tu pago acordado se mantiene completo.'
           ELSE '' $body$ || anchor);
  anchor := 'END,' || chr(10) || '          jsonb_build_object(''screen'', ''Reservations'',';
  IF strpos(src,anchor)=0 THEN RAISE EXCEPTION 'Check client notification'; END IF;
  src := replace(src,anchor,$body$END || CASE WHEN v_proof.discount_event_id IS NOT NULL
           THEN format(' Ahorraste $100 MXN. Total con descuento: %s MXN.',v_res.total_price)
           ELSE '' $body$ || anchor);
  EXECUTE src;
END $install$;
COMMIT;
