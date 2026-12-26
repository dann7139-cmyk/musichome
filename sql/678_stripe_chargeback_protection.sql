-- ============================================================================
-- 678 — Protección contra contracargos bancarios (Stripe charge.dispute.*)
-- ============================================================================
-- Petición real (2026-09-22): "que pasa si un cliente paga a meses pero le
-- pone que cargo no reconocido" — hoy NO existe ningún manejo de
-- contracargos (chargebacks) reales de banco. El webhook de Stripe solo
-- reacciona a reembolsos voluntarios (charge.refunded); el evento real de
-- contracargo (charge.dispute.created) nunca se procesa.
--
-- Reusa el MISMO mecanismo que ya existe en resolve_dispute() (sql/427) para
-- dejar al grupo con saldo deudor (negativo, se netea contra sus próximos
-- eventos) cuando el dinero ya se le había liberado — aquí conectado al
-- evento real de Stripe en vez de al sistema interno de disputas
-- cliente↔proveedor.
--
-- Alcance: solo Stripe (tarjeta/MSI). Conekta con tarjeta sigue bloqueado
-- ~90 días (src/screens/client/QuotePaymentScreen.tsx:281-290) — los
-- métodos Conekta activos hoy (SPEI/efectivo) no tienen contracargo real.
-- ============================================================================

BEGIN;

-- ── 1. Ampliar chk_wt_type con los 2 tipos nuevos ──────────────────────────
ALTER TABLE public.wallet_transactions DROP CONSTRAINT IF EXISTS chk_wt_type;
ALTER TABLE public.wallet_transactions ADD CONSTRAINT chk_wt_type
  CHECK (type = ANY (ARRAY[
    'credit_pending','credit_available','release_to_available','debit_payout',
    'refund_dispute','adjustment','event_earning','extra_hour','withdrawal',
    'commission','refund','platform_income','debit_refund','ad_income',
    'bid_income','recommendation_income','commission_correction',
    'manual_advance','final_settlement','gift_income','gift_payout',
    'chargeback_debit','chargeback_debit_reversed'
  ]));

-- ── 2. Tabla chargebacks — bitácora + idempotencia ─────────────────────────
CREATE TABLE IF NOT EXISTS public.chargebacks (
  id                uuid primary key default gen_random_uuid(),
  stripe_dispute_id text not null unique,
  payment_intent_id text not null,
  reservation_id    uuid references public.reservations(id),
  group_id          uuid references public.groups(id),
  amount            numeric(14,2) not null,
  currency          text not null,
  reason            text,
  status            text not null default 'created'
    check (status in ('created','won','lost','warning_closed')),
  wallet_reversed   numeric(14,2) not null default 0,
  event_cancelled   boolean not null default false,
  created_at        timestamptz not null default now(),
  resolved_at       timestamptz
);

COMMENT ON TABLE public.chargebacks IS
  'Contracargos bancarios reales (Stripe charge.dispute.*) — distinto de `disputes` (pleitos cliente↔proveedor). wallet_reversed es cuánto se le quitó al grupo, para poder regresárselo si Stripe resuelve status=won.';

ALTER TABLE public.chargebacks ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS chargebacks_admin_all ON public.chargebacks;
CREATE POLICY chargebacks_admin_all
  ON public.chargebacks FOR ALL
  USING (EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin'))
  WITH CHECK (EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin'));

-- ── 3. handle_chargeback_created ────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.handle_chargeback_created(
  p_stripe_dispute_id text,
  p_payment_intent_id text,
  p_amount            numeric,
  p_currency          text,
  p_reason            text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_res            RECORD;
  v_wallet         RECORD;
  v_currency       text;
  v_pending_total  numeric;
  v_liberado       numeric;
  v_pendiente      numeric;
  v_country        text;
  v_group_name     text;
  v_event_cancelled boolean := false;
BEGIN
  -- Idempotencia — Stripe puede reenviar el mismo webhook.
  IF EXISTS (SELECT 1 FROM chargebacks WHERE stripe_dispute_id = p_stripe_dispute_id) THEN
    RETURN jsonb_build_object('ok', true, 'already_processed', true);
  END IF;

  SELECT r.*, g.owner_id AS group_owner_id, g.country AS group_country, g.name AS group_name
    INTO v_res
    FROM reservations r
    JOIN groups g ON g.id = r.group_id
   WHERE r.mp_payment_id = p_payment_intent_id
   FOR UPDATE OF r;

  -- Sin match: el cargo no es de una reserva (anuncio, Plus, regalo, etc.)
  -- — fuera de alcance de reversión automática, pero se avisa a todos los
  -- admins para que lo busquen a mano en el Dashboard de Stripe.
  IF NOT FOUND THEN
    INSERT INTO chargebacks (stripe_dispute_id, payment_intent_id, amount, currency, reason)
    VALUES (p_stripe_dispute_id, p_payment_intent_id, p_amount, p_currency, p_reason);

    INSERT INTO notifications (user_id, type, title, body, data)
    SELECT p.id, 'fraud_alert',
      '🚨 Contracargo sin reserva asociada',
      format('Stripe reportó un contracargo de $%s %s (payment_intent %s) que no corresponde a ninguna reserva — revísalo directo en el Dashboard de Stripe.',
        p_amount, p_currency, p_payment_intent_id),
      jsonb_build_object('payment_intent_id', p_payment_intent_id, 'screen', 'AdminDisputes')
    FROM profiles p WHERE p.role = 'admin';

    RETURN jsonb_build_object('ok', true, 'matched', false);
  END IF;

  v_currency   := COALESCE(v_res.currency_code, 'MXN');
  v_country    := COALESCE(v_res.group_country, 'México');
  v_group_name := v_res.group_name;

  SELECT * INTO v_wallet FROM group_wallets WHERE group_id = v_res.group_id FOR UPDATE;

  -- Mismo cálculo exacto que resolve_dispute() (sql/427) para saber cuánto
  -- de este pago sigue "pending" vs. cuánto ya se liberó a available.
  SELECT COALESCE(SUM(amount),0) INTO v_pending_total
    FROM wallet_transactions WHERE reservation_id = v_res.id AND type = 'credit_pending';
  SELECT COALESCE(SUM(amount),0) INTO v_liberado
    FROM wallet_transactions WHERE reservation_id = v_res.id AND type = 'credit_available';
  v_pendiente := GREATEST(v_pending_total - v_liberado, 0);

  IF v_wallet.id IS NOT NULL AND (v_pendiente > 0 OR v_liberado > 0) THEN
    IF v_pendiente > 0 THEN
      IF v_currency = 'USD' THEN
        UPDATE group_wallets SET pending_balance_usd = GREATEST(0, pending_balance_usd - v_pendiente), updated_at = NOW()
          WHERE id = v_wallet.id;
      ELSE
        UPDATE group_wallets SET pending_balance = GREATEST(0, pending_balance - v_pendiente), updated_at = NOW()
          WHERE id = v_wallet.id;
      END IF;
      INSERT INTO wallet_transactions (group_wallet_id, group_id, type, amount, reservation_id, description, balance_after, currency_code)
      SELECT gw.id, gw.group_id, 'chargeback_debit', v_pendiente, v_res.id,
             'Contracargo bancario — parte pendiente',
             CASE WHEN v_currency = 'USD' THEN gw.pending_balance_usd ELSE gw.pending_balance END,
             v_currency
      FROM group_wallets gw WHERE gw.id = v_wallet.id;
    END IF;

    -- Sin clamp — puede dejar el saldo negativo (deuda que se netea contra
    -- futuros retiros, request_payout ya rechaza retiros si no alcanza).
    IF v_liberado > 0 THEN
      IF v_currency = 'USD' THEN
        UPDATE group_wallets SET available_balance_usd = available_balance_usd - v_liberado, updated_at = NOW()
          WHERE id = v_wallet.id;
      ELSE
        UPDATE group_wallets SET available_balance = available_balance - v_liberado, updated_at = NOW()
          WHERE id = v_wallet.id;
      END IF;
      INSERT INTO wallet_transactions (group_wallet_id, group_id, type, amount, reservation_id, description, balance_after, currency_code)
      SELECT gw.id, gw.group_id, 'chargeback_debit', v_liberado, v_res.id,
             'Contracargo bancario — monto ya liberado',
             CASE WHEN v_currency = 'USD' THEN gw.available_balance_usd ELSE gw.available_balance END,
             v_currency
      FROM group_wallets gw WHERE gw.id = v_wallet.id;
    END IF;

    UPDATE reservations SET payout_status = 'refunded', updated_at = NOW() WHERE id = v_res.id;
  END IF;

  -- Si el evento aún no ha pasado, se cancela — que el grupo no vaya a
  -- hacer un servicio que ya no se va a cobrar.
  IF v_res.status NOT IN ('cancelled','completed') THEN
    UPDATE reservations SET
      status            = 'cancelled',
      payout_status     = CASE WHEN v_wallet.id IS NOT NULL AND (v_pendiente > 0 OR v_liberado > 0) THEN 'refunded' ELSE 'blocked' END,
      cancelled_at      = NOW(),
      cancelled_by      = 'system',
      cancel_reason     = 'Contracargo bancario recibido de Stripe',
      cancellation_type = 'system_auto',
      updated_at        = NOW()
    WHERE id = v_res.id;
    v_event_cancelled := true;
  END IF;

  INSERT INTO financial_audit_logs (entity_type, entity_id, action, actor_id, actor_role, amount, notes)
  VALUES ('reservation', v_res.id, 'chargeback_received', NULL, 'system', v_pendiente + v_liberado,
    format('Contracargo Stripe %s — pendiente=%s liberado=%s cancelado=%s', p_stripe_dispute_id, v_pendiente, v_liberado, v_event_cancelled));

  -- Notificar al grupo — aviso neutral, nunca se menciona "contracargo" ni
  -- se culpa al cliente frente a él.
  INSERT INTO notifications (user_id, type, title, body, data)
  VALUES (
    v_res.group_owner_id,
    CASE WHEN v_event_cancelled THEN 'reservation' ELSE 'wallet' END,
    CASE WHEN v_event_cancelled THEN '❌ Evento cancelado' ELSE '⚠️ Ajuste en tu saldo' END,
    CASE WHEN v_event_cancelled
      THEN format('Hubo un problema con el pago de tu evento del %s — quedó cancelado. Contacta a soporte si tienes dudas.', v_res.event_date)
      ELSE format('Hubo un problema con el pago de tu evento del %s y se ajustó tu saldo. Contacta a soporte si tienes dudas.', v_res.event_date)
    END,
    jsonb_build_object('reservation_id', v_res.id, 'screen', 'GroupReservations')
  );

  -- Notificar a admins, filtrado por país — mismo criterio exacto que ya
  -- usan mark_abandoned_reservations/group_request_payment (sql/631).
  INSERT INTO notifications (user_id, type, title, body, data)
  SELECT p.id, 'fraud_alert',
    '🚨 Contracargo bancario recibido',
    format('%s — $%s %s. %s Revisa antes de transferirle a este grupo.',
      COALESCE(v_group_name, 'Un grupo'), v_pendiente + v_liberado, v_currency,
      CASE WHEN v_event_cancelled THEN 'El evento se canceló.' ELSE 'El evento ya había pasado; su saldo se ajustó.' END),
    jsonb_build_object('reservation_id', v_res.id, 'group_id', v_res.group_id, 'screen', 'AdminDisputes')
  FROM profiles p
  WHERE (p.role = 'admin' AND NOT (v_country = ANY(COALESCE(p.admin_muted_countries, '{}'))))
     OR (p.role = 'admin_ops' AND p.admin_country_scope = v_country);

  INSERT INTO chargebacks (
    stripe_dispute_id, payment_intent_id, reservation_id, group_id,
    amount, currency, reason, wallet_reversed, event_cancelled
  ) VALUES (
    p_stripe_dispute_id, p_payment_intent_id, v_res.id, v_res.group_id,
    p_amount, p_currency, p_reason, v_pendiente + v_liberado, v_event_cancelled
  );

  RETURN jsonb_build_object(
    'ok', true, 'matched', true, 'reservation_id', v_res.id,
    'wallet_reversed', v_pendiente + v_liberado, 'event_cancelled', v_event_cancelled
  );
END;
$$;

-- ── 4. handle_chargeback_closed ─────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.handle_chargeback_closed(
  p_stripe_dispute_id text,
  p_status            text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_cb       RECORD;
  v_res      RECORD;
  v_wallet   RECORD;
  v_currency text;
  v_country  text;
BEGIN
  SELECT * INTO v_cb FROM chargebacks WHERE stripe_dispute_id = p_stripe_dispute_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'chargeback_not_found');
  END IF;

  IF v_cb.status NOT IN ('created','warning_closed') THEN
    RETURN jsonb_build_object('ok', true, 'already_resolved', true);
  END IF;

  UPDATE chargebacks SET status = p_status, resolved_at = NOW() WHERE id = v_cb.id;

  -- Ganada (Stripe regresó el dinero) y ya se le había quitado al grupo:
  -- se le regresa exactamente lo mismo.
  IF p_status = 'won' AND v_cb.wallet_reversed > 0 AND v_cb.reservation_id IS NOT NULL THEN
    SELECT * INTO v_res FROM reservations WHERE id = v_cb.reservation_id;
    v_currency := COALESCE(v_res.currency_code, 'MXN');
    SELECT * INTO v_wallet FROM group_wallets WHERE group_id = v_cb.group_id FOR UPDATE;

    IF v_wallet.id IS NOT NULL THEN
      IF v_currency = 'USD' THEN
        UPDATE group_wallets SET available_balance_usd = available_balance_usd + v_cb.wallet_reversed, updated_at = NOW()
          WHERE id = v_wallet.id;
      ELSE
        UPDATE group_wallets SET available_balance = available_balance + v_cb.wallet_reversed, updated_at = NOW()
          WHERE id = v_wallet.id;
      END IF;

      INSERT INTO wallet_transactions (group_wallet_id, group_id, type, amount, reservation_id, description, balance_after, currency_code)
      SELECT gw.id, gw.group_id, 'chargeback_debit_reversed', v_cb.wallet_reversed, v_cb.reservation_id,
             'Contracargo ganado — se te regresa el monto',
             CASE WHEN v_currency = 'USD' THEN gw.available_balance_usd ELSE gw.available_balance END,
             v_currency
      FROM group_wallets gw WHERE gw.id = v_wallet.id;

      INSERT INTO notifications (user_id, type, title, body, data)
      SELECT g.owner_id, 'wallet', '✅ Contracargo resuelto a tu favor',
        format('Se te regresó $%s %s que se te había ajustado por un contracargo.', v_cb.wallet_reversed, v_currency),
        jsonb_build_object('reservation_id', v_cb.reservation_id, 'screen', 'GroupReservations')
      FROM groups g WHERE g.id = v_cb.group_id;
    END IF;
  END IF;

  SELECT COALESCE(g.country, 'México') INTO v_country FROM groups g WHERE g.id = v_cb.group_id;

  INSERT INTO notifications (user_id, type, title, body, data)
  SELECT p.id, 'fraud_alert',
    CASE p_status WHEN 'won' THEN '✅ Contracargo resuelto a tu favor' ELSE '❌ Contracargo perdido' END,
    format('El contracargo de $%s %s quedó %s.', v_cb.amount, v_cb.currency,
      CASE p_status WHEN 'won' THEN 'ganado' WHEN 'lost' THEN 'perdido (definitivo)' ELSE p_status END),
    jsonb_build_object('reservation_id', v_cb.reservation_id, 'screen', 'AdminDisputes')
  FROM profiles p
  WHERE (p.role = 'admin' AND NOT (v_country = ANY(COALESCE(p.admin_muted_countries, '{}'))))
     OR (p.role = 'admin_ops' AND p.admin_country_scope = v_country);

  RETURN jsonb_build_object('ok', true, 'status', p_status);
END;
$$;

-- ── 5. admin_get_chargebacks — lista para web (FinancesManager.tsx) y
--    mobile (DisputesScreen.tsx), mismo patrón de país que admin_manual_
--    refund_queue (admin ve todo salvo países muteados; admin_ops solo su
--    país asignado) ──────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.admin_get_chargebacks()
RETURNS TABLE(
  id uuid, reservation_id uuid, group_id uuid, group_name text, folio text,
  event_date date, country text, amount numeric, currency text, reason text,
  status text, wallet_reversed numeric, event_cancelled boolean,
  created_at timestamptz, resolved_at timestamptz
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_caller_role TEXT;
BEGIN
  SELECT role INTO v_caller_role FROM profiles WHERE profiles.id = auth.uid();
  IF v_caller_role NOT IN ('admin', 'admin_ops') THEN
    RAISE EXCEPTION 'Solo administradores';
  END IF;
  RETURN QUERY
  SELECT cb.id, cb.reservation_id, cb.group_id, g.name, r.folio,
         r.event_date, COALESCE(g.country, 'México'),
         cb.amount, cb.currency, cb.reason, cb.status,
         cb.wallet_reversed, cb.event_cancelled, cb.created_at, cb.resolved_at
  FROM chargebacks cb
  LEFT JOIN reservations r ON r.id = cb.reservation_id
  LEFT JOIN groups g ON g.id = cb.group_id
  WHERE (
    v_caller_role = 'admin' OR
    COALESCE(g.country, 'México') = admin_ops_country()
  )
  AND (g.id IS NULL OR NOT admin_is_country_muted(g.country))
  ORDER BY cb.created_at DESC;
END;
$$;
GRANT EXECUTE ON FUNCTION public.admin_get_chargebacks TO authenticated;

-- ── 6. Candado de seguridad — SOLO el webhook (service_role) puede llamar
--    a las 2 funciones de arriba. Por default Postgres deja a PUBLIC
--    (anon+authenticated en Supabase) ejecutar cualquier función SECURITY
--    DEFINER nueva, y estas dos no tienen NINGÚN chequeo de auth.uid() —
--    sin este REVOKE, cualquiera (sin sesión siquiera) podría llamarlas
--    directo vía /rest/v1/rpc/... y cancelar reservas o endeudar el
--    wallet de cualquier grupo a su antojo. service_role nunca se ve
--    afectado por GRANT/REVOKE — el webhook sigue funcionando igual.
REVOKE EXECUTE ON FUNCTION public.handle_chargeback_created(text, text, numeric, text, text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.handle_chargeback_closed(text, text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.admin_get_chargebacks() FROM PUBLIC, anon;

COMMIT;
