-- ============================================================================
-- 680 — Bloquear al cliente cuando llega un contracargo suyo
-- ============================================================================
-- Petición real (2026-09-23): "las disputas pueden entrar porque a la mejor
-- clonan la tarjeta de una persona... y el que robó eso se registra como
-- cliente en mi app, pero si tiene disputa ¿se le bloquea o algo?... a mí una
-- vez me hicieron esa con mi cuenta de Mercado Libre... cada vez que me meto
-- dice que pague lo que debo".
--
-- Hallazgo: HOY no pasa absolutamente nada con el cliente. `profiles` no tiene
-- ningún campo de bloqueo, y `fraud_signals` solo se escribe — nadie la lee
-- para impedir nada. El contracargo (sql/678) cancela el evento y le revierte
-- el dinero al proveedor, pero el defraudador podía volver a reservar al día
-- siguiente con otra tarjeta robada.
--
-- Decisión del usuario: bloqueo AUTOMÁTICO, y él desbloquea con un toque.
-- ============================================================================

BEGIN;

-- ── 1. Campos de bloqueo en el perfil ───────────────────────────────────────
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS blocked_at     timestamptz,
  ADD COLUMN IF NOT EXISTS blocked_reason text,
  ADD COLUMN IF NOT EXISTS blocked_by     uuid;

COMMENT ON COLUMN public.profiles.blocked_at IS
  'Si tiene fecha, el usuario no puede crear cotizaciones ni solicitudes Express (ver guard_quote_spam / guard_event_request_spam). Lo pone solo handle_chargeback_created o un admin.';

-- Guardar a qué cliente pertenece cada contracargo (para el historial)
ALTER TABLE public.chargebacks
  ADD COLUMN IF NOT EXISTS client_id uuid REFERENCES public.profiles(id);

-- ── 2. Guardas: rechazar a un cliente bloqueado ─────────────────────────────
-- Se conserva TAL CUAL la lógica de spam que ya existía; solo se antepone el
-- candado de bloqueo.
CREATE OR REPLACE FUNCTION public.guard_quote_spam()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_same_group INT;
  v_today      INT;
  v_blocked    timestamptz;
BEGIN
  IF NEW.client_id IS NULL THEN RETURN NEW; END IF;

  -- Candado nuevo (sql/680): cuenta bloqueada por contracargo.
  SELECT blocked_at INTO v_blocked FROM profiles WHERE id = NEW.client_id;
  IF v_blocked IS NOT NULL THEN
    RAISE EXCEPTION 'Tu cuenta está suspendida por un cargo reclamado. Escríbenos a soporte para aclararlo.';
  END IF;

  -- Máx 3 cotizaciones pendientes al MISMO grupo
  SELECT COUNT(*) INTO v_same_group FROM quotes
  WHERE client_id = NEW.client_id AND group_id = NEW.group_id AND status = 'pending';
  IF v_same_group >= 3 THEN
    RAISE EXCEPTION 'Ya tienes % cotizaciones pendientes con este grupo. Espera su respuesta antes de enviar otra.', v_same_group;
  END IF;

  -- Máx 15 cotizaciones en 24 horas → señal de fraude al exceder
  SELECT COUNT(*) INTO v_today FROM quotes
  WHERE client_id = NEW.client_id AND created_at > NOW() - INTERVAL '24 hours';
  IF v_today >= 15 THEN
    INSERT INTO fraud_signals (user_id, signal_type, severity, description, metadata)
    VALUES (NEW.client_id, 'quote_spam', 'medium',
      'Intentó enviar más de 15 cotizaciones en 24h',
      jsonb_build_object('count_24h', v_today));
    RAISE EXCEPTION 'Alcanzaste el límite de cotizaciones por hoy. Intenta de nuevo mañana.';
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.guard_event_request_spam()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_active  INT;
  v_today   INT;
  v_blocked timestamptz;
BEGIN
  IF NEW.client_id IS NULL THEN RETURN NEW; END IF;

  -- Candado nuevo (sql/680): cuenta bloqueada por contracargo.
  SELECT blocked_at INTO v_blocked FROM profiles WHERE id = NEW.client_id;
  IF v_blocked IS NOT NULL THEN
    RAISE EXCEPTION 'Tu cuenta está suspendida por un cargo reclamado. Escríbenos a soporte para aclararlo.';
  END IF;

  -- Máx 2 solicitudes activas a la vez
  SELECT COUNT(*) INTO v_active FROM event_requests
  WHERE client_id = NEW.client_id AND status IN ('open', 'en_negociacion');
  IF v_active >= 2 THEN
    RAISE EXCEPTION 'Ya tienes % solicitudes activas. Espera a que un grupo responda o cancélalas antes de crear otra.', v_active;
  END IF;

  -- Máx 5 en 24 horas → señal de fraude al exceder
  SELECT COUNT(*) INTO v_today FROM event_requests
  WHERE client_id = NEW.client_id AND created_at > NOW() - INTERVAL '24 hours';
  IF v_today >= 5 THEN
    INSERT INTO fraud_signals (user_id, signal_type, severity, description, metadata)
    VALUES (NEW.client_id, 'express_spam', 'medium',
      'Intentó crear más de 5 solicitudes express en 24h',
      jsonb_build_object('count_24h', v_today));
    RAISE EXCEPTION 'Alcanzaste el límite de solicitudes por hoy. Intenta de nuevo mañana o contáctanos desde Soporte.';
  END IF;

  RETURN NEW;
END;
$$;

-- ── 3. Bloqueo automático al recibir el contracargo ─────────────────────────
-- Se reemplaza handle_chargeback_created (sql/678) agregando SOLO el bloqueo
-- del cliente y el registro de client_id. Todo lo demás queda igual.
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
  v_client_blocked  boolean := false;
BEGIN
  IF EXISTS (SELECT 1 FROM chargebacks WHERE stripe_dispute_id = p_stripe_dispute_id) THEN
    RETURN jsonb_build_object('ok', true, 'already_processed', true);
  END IF;

  SELECT r.*, g.owner_id AS group_owner_id, g.country AS group_country, g.name AS group_name
    INTO v_res
    FROM reservations r
    JOIN groups g ON g.id = r.group_id
   WHERE r.mp_payment_id = p_payment_intent_id
   FOR UPDATE OF r;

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

  -- ── NUEVO (sql/680): bloquear al cliente ──────────────────────────────────
  -- Solo si no estaba ya bloqueado, para no pisar un bloqueo manual previo ni
  -- borrar su motivo original.
  IF v_res.client_id IS NOT NULL THEN
    UPDATE profiles
    SET blocked_at     = NOW(),
        blocked_reason = format('Contracargo bancario (%s) por $%s %s', p_stripe_dispute_id, p_amount, p_currency),
        blocked_by     = NULL   -- NULL = lo puso el sistema, no un admin
    WHERE id = v_res.client_id AND blocked_at IS NULL;
    v_client_blocked := FOUND;

    IF v_client_blocked THEN
      INSERT INTO fraud_signals (user_id, signal_type, severity, description, metadata)
      VALUES (v_res.client_id, 'chargeback', 'high',
        'Cuenta bloqueada automáticamente por contracargo bancario',
        jsonb_build_object('stripe_dispute_id', p_stripe_dispute_id,
                           'reservation_id', v_res.id, 'amount', p_amount, 'currency', p_currency));
    END IF;
  END IF;

  INSERT INTO financial_audit_logs (entity_type, entity_id, action, actor_id, actor_role, amount, notes)
  VALUES ('reservation', v_res.id, 'chargeback_received', NULL, 'system', v_pendiente + v_liberado,
    format('Contracargo Stripe %s — pendiente=%s liberado=%s cancelado=%s cliente_bloqueado=%s',
           p_stripe_dispute_id, v_pendiente, v_liberado, v_event_cancelled, v_client_blocked));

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

  INSERT INTO notifications (user_id, type, title, body, data)
  SELECT p.id, 'fraud_alert',
    '🚨 Contracargo bancario recibido',
    format('%s — $%s %s. %s%s Revisa antes de transferirle a este grupo.',
      COALESCE(v_group_name, 'Un grupo'), v_pendiente + v_liberado, v_currency,
      CASE WHEN v_event_cancelled THEN 'El evento se canceló.' ELSE 'El evento ya había pasado; su saldo se ajustó.' END,
      CASE WHEN v_client_blocked THEN ' El cliente quedó bloqueado.' ELSE '' END),
    jsonb_build_object('reservation_id', v_res.id, 'group_id', v_res.group_id,
                       'client_id', v_res.client_id, 'screen', 'AdminDisputes')
  FROM profiles p
  WHERE (p.role = 'admin' AND NOT (v_country = ANY(COALESCE(p.admin_muted_countries, '{}'))))
     OR (p.role = 'admin_ops' AND p.admin_country_scope = v_country);

  INSERT INTO chargebacks (
    stripe_dispute_id, payment_intent_id, reservation_id, group_id, client_id,
    amount, currency, reason, wallet_reversed, event_cancelled
  ) VALUES (
    p_stripe_dispute_id, p_payment_intent_id, v_res.id, v_res.group_id, v_res.client_id,
    p_amount, p_currency, p_reason, v_pendiente + v_liberado, v_event_cancelled
  );

  RETURN jsonb_build_object(
    'ok', true, 'matched', true, 'reservation_id', v_res.id,
    'wallet_reversed', v_pendiente + v_liberado, 'event_cancelled', v_event_cancelled,
    'client_blocked', v_client_blocked
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.handle_chargeback_created(text, text, numeric, text, text) FROM PUBLIC, anon, authenticated;

-- ── 4. Desbloquear / bloquear a mano desde el panel ─────────────────────────
CREATE OR REPLACE FUNCTION public.admin_set_client_blocked(
  p_client_id uuid,
  p_blocked   boolean,
  p_reason    text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_role TEXT;
BEGIN
  SELECT role INTO v_role FROM profiles WHERE id = auth.uid();
  IF v_role NOT IN ('admin', 'admin_ops') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_admin');
  END IF;

  IF p_blocked THEN
    UPDATE profiles
    SET blocked_at = NOW(),
        blocked_reason = COALESCE(p_reason, 'Bloqueado por un administrador'),
        blocked_by = auth.uid()
    WHERE id = p_client_id;
  ELSE
    UPDATE profiles
    SET blocked_at = NULL, blocked_reason = NULL, blocked_by = NULL
    WHERE id = p_client_id;
  END IF;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'client_not_found');
  END IF;

  INSERT INTO financial_audit_logs (entity_type, entity_id, action, actor_id, actor_role, notes)
  VALUES ('profile', p_client_id, CASE WHEN p_blocked THEN 'client_blocked' ELSE 'client_unblocked' END,
          auth.uid(), v_role, COALESCE(p_reason, ''));

  RETURN jsonb_build_object('ok', true, 'blocked', p_blocked);
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_set_client_blocked(uuid, boolean, text) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.admin_set_client_blocked(uuid, boolean, text) FROM PUBLIC, anon;

-- ── 5. La lista de contracargos ahora dice si el cliente está bloqueado ─────
DROP FUNCTION IF EXISTS public.admin_get_chargebacks();

CREATE FUNCTION public.admin_get_chargebacks()
RETURNS TABLE(
  id uuid, reservation_id uuid, group_id uuid, group_name text, folio text,
  event_date date, country text, amount numeric, currency text, reason text,
  status text, wallet_reversed numeric, event_cancelled boolean,
  created_at timestamptz, resolved_at timestamptz,
  client_id uuid, client_name text, client_blocked boolean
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
         cb.wallet_reversed, cb.event_cancelled, cb.created_at, cb.resolved_at,
         cb.client_id, cl.full_name, (cl.blocked_at IS NOT NULL)
  FROM chargebacks cb
  LEFT JOIN reservations r ON r.id = cb.reservation_id
  LEFT JOIN groups g ON g.id = cb.group_id
  LEFT JOIN profiles cl ON cl.id = cb.client_id
  WHERE (
    v_caller_role = 'admin' OR
    COALESCE(g.country, 'México') = admin_ops_country()
  )
  AND (g.id IS NULL OR NOT admin_is_country_muted(g.country))
  ORDER BY cb.created_at DESC;
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_get_chargebacks() TO authenticated;
REVOKE EXECUTE ON FUNCTION public.admin_get_chargebacks() FROM PUBLIC, anon;

COMMIT;
