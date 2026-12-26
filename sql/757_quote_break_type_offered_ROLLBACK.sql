-- ═══════════════════════════════════════════════════════════════════════════
-- sql/757 ROLLBACK — quita la proteccion de la modalidad ofrecida
-- ═══════════════════════════════════════════════════════════════════════════
--
-- JAMAS se ejecuta salvo emergencia deliberada.
--
-- ORDEN OBLIGATORIO: primero `client_accept_quote` (que LEE el sello), luego
-- el trigger, y la columna al final.
--
-- QUE SE PIERDE: el registro de que una modalidad fue ofrecida de verdad.
-- Las reservas ya creadas NO se alteran: su `break_type` esta guardado en su
-- propia fila y este rollback no las toca.
--
-- CONSECUENCIA QUE HAY QUE ACEPTAR: al volver `client_accept_quote` a su
-- version original, las cotizaciones que SI tenian modalidad ofrecida
-- volverian a resolverse con la preferencia VIGENTE del grupo al aceptar. Es
-- precisamente el agujero que 757 cerraba.

BEGIN;

-- ── 1. client_accept_quote, EXACTAMENTE como estaba antes de sql/757 ──────
-- Version con md5 eef4ed8cf4bd75553fad6ac681fe131f (3651 bytes).
CREATE OR REPLACE FUNCTION public.client_accept_quote(
  p_quote_id uuid,
  p_event_id uuid,
  p_msi_months integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public
AS $fn$
DECLARE
  v_quote RECORD; v_address TEXT; v_event_id UUID; v_event_time TIME;
  v_reservation_id UUID; v_currency TEXT; v_final_total NUMERIC; v_break_type TEXT;
BEGIN
  IF auth.uid() IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'not_authenticated'); END IF;
  SELECT * INTO v_quote FROM public.quotes WHERE id = p_quote_id;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'quote_not_found'); END IF;
  IF v_quote.client_id <> auth.uid() THEN RETURN jsonb_build_object('ok', false, 'error', 'not_owner'); END IF;
  IF v_quote.status = 'accepted' THEN
    SELECT id INTO v_reservation_id FROM public.reservations WHERE quote_id = p_quote_id LIMIT 1;
    IF v_reservation_id IS NOT NULL THEN
      RETURN jsonb_build_object('ok', true, 'reservation_id', v_reservation_id, 'event_id', v_quote.event_id, 'already_accepted', true);
    END IF;
  END IF;
  v_address := NULLIF(TRIM(BOTH ', ' FROM CONCAT_WS(', ', v_quote.event_address, v_quote.event_municipio, v_quote.event_estado)), '');
  v_event_time := COALESCE(v_quote.event_time, '20:00')::TIME;
  BEGIN
    v_event_id := public.resolve_shared_event_id(auth.uid(), COALESCE(v_quote.event_id, p_event_id), v_quote.event_date, v_event_time, COALESCE(v_address, ''));
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE 'event_group_limit_reached%' THEN RETURN jsonb_build_object('ok', false, 'error', 'event_group_limit_reached');
    ELSIF SQLERRM LIKE 'event_not_owned_by_client%' THEN RETURN jsonb_build_object('ok', false, 'error', 'event_not_owned_by_client');
    ELSIF SQLERRM LIKE 'event_not_found%' THEN RETURN jsonb_build_object('ok', false, 'error', 'event_not_found');
    ELSE RETURN jsonb_build_object('ok', false, 'error', SQLERRM);
    END IF;
  END;
  SELECT COALESCE(c.currency_code, 'MXN') INTO v_currency
  FROM public.groups g LEFT JOIN public.countries c ON c.id = g.country_id WHERE g.id = v_quote.group_id;
  v_final_total := public.apply_referral_client_discount(auth.uid(), v_quote.total_amount, v_quote.base_price, v_currency);
  v_break_type := public.group_default_break_type(v_quote.group_id);
  BEGIN
    INSERT INTO public.reservations (
      event_id, client_id, group_id, event_date, event_time, address,
      base_price, total_price, status, quote_id, notes, msi_months, break_type,
      is_gift, gift_recipient_name, gift_recipient_contact, gift_message,
      hours_count
    ) VALUES (
      v_event_id, auth.uid(), v_quote.group_id, v_quote.event_date, v_event_time, v_address,
      v_quote.base_price, v_final_total, 'accepted', v_quote.id, v_quote.comments,
      CASE WHEN COALESCE(p_msi_months, 1) > 1 THEN p_msi_months ELSE NULL END, v_break_type,
      v_quote.is_gift, v_quote.gift_recipient_name, v_quote.gift_recipient_contact, v_quote.gift_message,
      v_quote.duration_hours
    ) RETURNING id INTO v_reservation_id;
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE '%date_blocked%' OR SQLERRM LIKE '%date_taken%' THEN RETURN jsonb_build_object('ok', false, 'error', 'date_blocked');
    ELSIF SQLERRM LIKE '%daily_event_limit%' THEN RETURN jsonb_build_object('ok', false, 'error', 'daily_event_limit');
    ELSIF SQLERRM LIKE '%time_overlap%' THEN RETURN jsonb_build_object('ok', false, 'error', 'time_overlap');
    ELSIF SQLERRM LIKE '%event_group_limit_reached%' THEN RETURN jsonb_build_object('ok', false, 'error', 'event_group_limit_reached');
    ELSE RETURN jsonb_build_object('ok', false, 'error', SQLERRM);
    END IF;
  END;
  UPDATE public.quotes SET status = 'accepted' WHERE id = p_quote_id;
  RETURN jsonb_build_object('ok', true, 'reservation_id', v_reservation_id, 'event_id', v_event_id);
END;
$fn$;

-- ── 2. El trigger y su funcion ────────────────────────────────────────────
DROP TRIGGER IF EXISTS trg_01_snapshot_quote_break_type ON public.quotes;
DROP FUNCTION IF EXISTS public.snapshot_quote_break_type();

-- ── 3. El sello, al final ─────────────────────────────────────────────────
ALTER TABLE public.quotes DROP COLUMN IF EXISTS break_type_offered_at;

DO $post$
DECLARE v_md5 text; v_src text;
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'public' AND table_name = 'quotes'
               AND column_name = 'break_type_offered_at') THEN
    RAISE EXCEPTION 'break_type_offered_at sigue existiendo. Abortando.';
  END IF;

  SELECT p.prosrc, md5(p.prosrc) INTO v_src, v_md5
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'client_accept_quote';

  IF v_src ~ 'break_type_offered_at' THEN
    RAISE EXCEPTION 'client_accept_quote sigue consultando el sello. Abortando.';
  END IF;
  -- Y el dinero quedo como estaba.
  IF v_src !~ 'apply_referral_client_discount' OR v_src !~ 'hours_count' THEN
    RAISE EXCEPTION 'La restauracion perdio el descuento o hours_count. Abortando.';
  END IF;
  -- Debe coincidir con la version original, byte a byte.
  IF v_md5 IS DISTINCT FROM 'eef4ed8cf4bd75553fad6ac681fe131f' THEN
    RAISE WARNING 'client_accept_quote restaurada con md5 % (se esperaba eef4ed8cf4bd75553fad6ac681fe131f). Revisar a mano.', v_md5;
  END IF;
END $post$;

COMMIT;
