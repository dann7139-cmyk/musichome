-- ═══════════════════════════════════════════════════════════════════════════
-- sql/758 ROLLBACK — quita la proteccion de la ruta de propuesta
-- ═══════════════════════════════════════════════════════════════════════════
--
-- JAMAS se ejecuta salvo emergencia deliberada.
--
-- ORDEN OBLIGATORIO: primero `client_accept_proposal` (que LEE el sello),
-- luego el trigger, y la columna al final.
--
-- QUE SE PIERDE: el registro de que una modalidad fue ofrecida al proponer.
-- Las reservas ya creadas NO se alteran: su `break_type` esta en su propia
-- fila y este rollback no las toca.
--
-- CONSECUENCIA QUE HAY QUE ACEPTAR: las solicitudes con modalidad ofrecida
-- volverian a resolverse con la preferencia VIGENTE del grupo al aceptar.

BEGIN;

-- ── 1. client_accept_proposal, EXACTAMENTE como estaba antes de sql/758 ───
-- Version con md5 362d4a3c884e2cd5e5a51128c5a7fc11 (3178 bytes).
CREATE OR REPLACE FUNCTION public.client_accept_proposal(
  p_request_id uuid,
  p_event_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public
AS $fn$
DECLARE
  v_req          RECORD;
  v_group        RECORD;
  v_client_total NUMERIC;
  v_group_price  NUMERIC;
  v_commission   NUMERIC;
  v_res_id       UUID;
  v_hours        INT;
  v_code         TEXT;
  v_resolved_event_id UUID;
  v_break_type   TEXT;
BEGIN
  SELECT * INTO v_req FROM public.event_requests WHERE id = p_request_id;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'request_not_found'); END IF;
  IF v_req.client_id <> auth.uid() THEN RETURN jsonb_build_object('ok', false, 'error', 'not_owner'); END IF;

  SELECT id INTO v_res_id FROM public.reservations WHERE event_request_id = p_request_id LIMIT 1;
  IF FOUND THEN
    RETURN jsonb_build_object('ok', true, 'reservation_id', v_res_id, 'already_created', true);
  END IF;

  IF v_req.status <> 'en_negociacion' THEN RETURN jsonb_build_object('ok', false, 'error', 'not_in_negotiation'); END IF;
  IF v_req.negotiating_group_id IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'no_group'); END IF;

  SELECT * INTO v_group FROM public.groups WHERE owner_id = v_req.negotiating_group_id LIMIT 1;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'group_not_found'); END IF;

  v_hours := COALESCE(v_req.hours, 1);
  v_client_total := COALESCE(
    (v_req.proposal_data->>'total_amount')::NUMERIC,
    (v_req.proposal_data->>'group_price')::NUMERIC,
    (v_req.proposal_data->>'total')::NUMERIC, 0);
  v_group_price := COALESCE(
    (v_req.proposal_data->>'group_price')::NUMERIC,
    (v_req.proposal_data->>'group_earnings')::NUMERIC,
    ROUND(v_client_total / 1.15), 0);
  v_commission := v_client_total - v_group_price;
  v_code := LPAD(FLOOR(RANDOM() * 10000)::TEXT, 4, '0');
  v_break_type := COALESCE(public.group_default_break_type(v_group.id), COALESCE(v_req.break_type, 'A'));

  IF p_event_id IS NOT NULL THEN
    v_resolved_event_id := public.resolve_shared_event_id(
      v_req.client_id, p_event_id, v_req.event_date,
      COALESCE((v_req.proposal_data->>'start_time'), v_req.event_time::TEXT, '20:00')::TIME,
      COALESCE(v_req.location_address, v_req.location_city, '')
    );
  ELSE
    v_resolved_event_id := NULL;
  END IF;

  INSERT INTO public.reservations (
    group_id, client_id, event_date, event_time, address, total_price, base_price,
    platform_commission, group_earnings, status, hours_count, event_request_id,
    break_type, arrival_code, event_id
  ) VALUES (
    v_group.id, v_req.client_id, v_req.event_date,
    COALESCE((v_req.proposal_data->>'start_time'), v_req.event_time::TEXT, '20:00')::TIME,
    COALESCE(v_req.location_address, v_req.location_city, ''),
    v_client_total, v_group_price, v_commission, v_group_price, 'accepted',
    v_hours, p_request_id, v_break_type, v_code, v_resolved_event_id
  )
  RETURNING id INTO v_res_id;

  UPDATE public.event_requests
  SET status = 'accepted', accepted_by_group_id = v_group.id, accepted_reservation_id = v_res_id
  WHERE id = p_request_id;

  RETURN jsonb_build_object('ok', true, 'reservation_id', v_res_id, 'arrival_code', v_code, 'event_id', v_resolved_event_id);
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('ok', false, 'error', SQLERRM);
END;
$fn$;

-- ── 2. El trigger y su funcion ────────────────────────────────────────────
DROP TRIGGER IF EXISTS trg_01_snapshot_request_break_type ON public.event_requests;
DROP FUNCTION IF EXISTS public.snapshot_request_break_type();

-- ── 3. El sello, al final ─────────────────────────────────────────────────
ALTER TABLE public.event_requests DROP COLUMN IF EXISTS break_type_offered_at;

DO $post$
DECLARE v_md5 text; v_src text;
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'public' AND table_name = 'event_requests'
               AND column_name = 'break_type_offered_at') THEN
    RAISE EXCEPTION 'break_type_offered_at sigue existiendo. Abortando.';
  END IF;

  SELECT p.prosrc, md5(p.prosrc) INTO v_src, v_md5
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'client_accept_proposal';

  IF v_src ~ 'break_type_offered_at' THEN
    RAISE EXCEPTION 'client_accept_proposal sigue consultando el sello. Abortando.';
  END IF;
  IF v_src !~ 'v_commission := v_client_total - v_group_price;' THEN
    RAISE EXCEPTION 'La restauracion perdio el calculo de la comision. Abortando.';
  END IF;
  IF v_md5 IS DISTINCT FROM '362d4a3c884e2cd5e5a51128c5a7fc11' THEN
    RAISE WARNING 'client_accept_proposal restaurada con md5 % (se esperaba 362d4a3c884e2cd5e5a51128c5a7fc11). Revisar a mano.', v_md5;
  END IF;
END $post$;

COMMIT;
