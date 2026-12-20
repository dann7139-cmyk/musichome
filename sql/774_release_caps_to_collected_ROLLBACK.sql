-- ═══════════════════════════════════════════════════════════════════════════
-- sql/774 ROLLBACK — devuelve la liberacion a su version previa EXACTA
-- ═══════════════════════════════════════════════════════════════════════════
--
-- JAMAS se ejecuta salvo emergencia deliberada.
--
-- ⚠️  REABRE UNA FUGA DE DINERO. Sin la salida temprana, una reserva con
--     anticipo vuelve a liberarle al proveedor su ganancia completa a
--     available_balance, de donde es retirable con el boton de cobro, aunque
--     Daricefy todavia no le haya transferido.
--
--     Por eso SE NIEGA A CORRER si existe alguna reserva viva con anticipo.
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  REQUIERE CONFIRMACION EXPLICITA. Antes de este archivo, ejecuta:        ║
-- ║      SET s774.rollback_confirmado = 'SI';                               ║
-- ║  en la MISMA sesion. Sin eso aborta.                                    ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
-- EL CUERPO QUE RESTAURA es el que estaba en produccion el 2026-12-19,
-- verificado por md5 (5446941b2d5ed0526ae00b191ef00b52). NO es el de sql/529: ese archivo tenia una version
-- vieja a la que le faltaban la guarda de moneda, los anticipos en USD y el
-- CASE explicito. Restaurar desde sql/529 habria borrado esas tres cosas.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

SAVEPOINT s774rb_en_transaccion;
RELEASE SAVEPOINT s774rb_en_transaccion;

DO $cerrojo$
DECLARE
  v_src text;
  v_n   int;
BEGIN
  IF COALESCE(current_setting('s774.rollback_confirmado', true), '') <> 'SI' THEN
    RAISE EXCEPTION 'Falta SET s774.rollback_confirmado = ''SI'' en esta misma sesion. Abortando.';
  END IF;

  SELECT p.prosrc INTO v_src
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.proname='release_group_earnings_atomic'
  LIMIT 1;
  IF v_src IS NULL THEN
    RAISE EXCEPTION 'No existe release_group_earnings_atomic. Abortando.';
  END IF;
  IF position('deposit_manual_payout' IN v_src) = 0 THEN
    RAISE EXCEPTION 'La funcion NO excluye los anticipos: sql/774 no esta aplicado. Nada que revertir. Abortando.';
  END IF;

  SELECT count(*) INTO v_n
  FROM public.reservations
  WHERE (payment_status = 'deposit_paid'
         OR COALESCE(payment_provider,'') = 'bank_transfer')
    AND deposit_amount IS NOT NULL
    AND COALESCE(total_price,0) > 0
    AND deposit_amount < total_price
    AND COALESCE(payout_status,'') NOT IN ('refunded');
  IF v_n > 0 THEN
    RAISE EXCEPTION
      'HAY % reserva(s) con anticipo. Quitar la exclusion ahora les liberaria la ganancia completa sin que el Admin la haya transferido. Resolverlas primero. Abortando.',
      v_n;
  END IF;

  RAISE NOTICE 'Cerrojo OK: 0 reservas con anticipo.';
END
$cerrojo$;

-- ── Cuerpo PREVIO EXACTO (md5 5446941b2d5ed0526ae00b191ef00b52) ──────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.release_group_earnings_atomic(
  p_reservation_id uuid,
  p_released_by    uuid DEFAULT NULL::uuid
)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_reservation RECORD;
  v_wallet      RECORD;
  v_total       NUMERIC;
  v_to_release  NUMERIC;
  v_actor_role  TEXT := 'system';
  v_currency    TEXT;
  v_ya_anticipado_pending NUMERIC;
BEGIN
  SELECT * INTO v_reservation FROM reservations WHERE id = p_reservation_id FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'not_found'); END IF;

  IF v_reservation.payout_status = 'released' THEN
    RETURN jsonb_build_object('ok', true, 'skipped', true, 'reason', 'already_released');
  END IF;
  IF v_reservation.payout_status IN ('blocked','refunded') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'payout_blocked',
      'payout_status', v_reservation.payout_status);
  END IF;
  IF v_reservation.payment_status NOT IN ('paid','fully_paid','deposit_paid') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'payment_not_confirmed');
  END IF;
  IF EXISTS (
    SELECT 1 FROM disputes
    WHERE reservation_id = p_reservation_id AND status IN ('open','under_review')
  ) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'open_dispute_blocks_release');
  END IF;

  IF NOT (v_reservation.group_arrived_at IS NOT NULL OR COALESCE(v_reservation.arrival_verified, false)) THEN
    RETURN jsonb_build_object('ok', true, 'skipped', true, 'reason', 'no_arrival_verification');
  END IF;

  IF v_reservation.currency_code IS NULL OR v_reservation.currency_code NOT IN ('MXN','USD') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unsupported_currency', 'currency_code', v_reservation.currency_code);
  END IF;
  v_currency := v_reservation.currency_code;

  IF p_released_by IS NOT NULL THEN
    SELECT COALESCE(role,'unknown') INTO v_actor_role FROM profiles WHERE id = p_released_by;
  END IF;

  PERFORM ensure_group_wallet(v_reservation.group_id);
  SELECT * INTO v_wallet FROM group_wallets WHERE group_id = v_reservation.group_id FOR UPDATE;

  v_total := COALESCE(v_reservation.group_earnings,
               COALESCE(v_reservation.base_price,
                 ROUND(v_reservation.total_price * 0.9, 2)));
  v_to_release := CASE
    WHEN v_reservation.payout_status = 'half_released' THEN v_total - ROUND(v_total / 2, 2)
    ELSE v_total
  END;

  SELECT COALESCE(SUM(amount),0) INTO v_ya_anticipado_pending
  FROM group_reservation_payments
  WHERE reservation_id = p_reservation_id AND wallet_bucket_debited IN ('pending','pending_usd');

  v_to_release := GREATEST(0, v_to_release - v_ya_anticipado_pending);

  CASE v_currency
    WHEN 'MXN' THEN
      UPDATE group_wallets SET
        pending_balance   = GREATEST(0, pending_balance - v_to_release),
        available_balance = available_balance + v_to_release,
        updated_at        = NOW()
      WHERE id = v_wallet.id;
    WHEN 'USD' THEN
      UPDATE group_wallets SET
        pending_balance_usd   = GREATEST(0, pending_balance_usd - v_to_release),
        available_balance_usd = available_balance_usd + v_to_release,
        updated_at            = NOW()
      WHERE id = v_wallet.id;
  END CASE;

  UPDATE reservations SET
    payout_status = 'released', released_at = NOW(),
    released_by = p_released_by, wallet_released_at = NOW(), updated_at = NOW()
  WHERE id = p_reservation_id;

  IF v_to_release > 0 THEN
    INSERT INTO wallet_transactions
      (group_wallet_id, group_id, type, amount, reservation_id, description, balance_after, currency_code)
    VALUES (v_wallet.id, v_reservation.group_id, 'credit_available', v_to_release,
      p_reservation_id,
      CASE WHEN v_reservation.payout_status = 'half_released'
        THEN format('50%% final al terminar evento — reserva %s', p_reservation_id)
        ELSE format('Ganancias liberadas post-evento — reserva %s', p_reservation_id)
      END,
      CASE WHEN v_currency = 'USD'
        THEN v_wallet.available_balance_usd + v_to_release
        ELSE v_wallet.available_balance + v_to_release
      END,
      v_currency);
  END IF;

  INSERT INTO financial_audit_logs
    (entity_type, entity_id, action, actor_id, actor_role, amount, notes)
  VALUES ('reservation', p_reservation_id, 'release', p_released_by, v_actor_role, v_to_release,
    format('currency=%s payout_status_was=%s anticipado_pending=%s', v_currency, v_reservation.payout_status, v_ya_anticipado_pending));

  IF v_to_release > 0 THEN
    INSERT INTO notifications (user_id, type, title, body, data)
    SELECT g.owner_id, 'payout', '🎉 Ganancias liberadas',
      format('$%s %s disponibles en tu billetera.',
        to_char(v_to_release, 'FM999,999,990'), v_currency),
      jsonb_build_object('screen','Wallet','reservation_id',p_reservation_id)
    FROM groups g WHERE g.id = v_reservation.group_id;
  END IF;

  RETURN jsonb_build_object(
    'ok',            true,
    'released',      v_to_release,
    'currency',      v_currency,
    'payout_status', 'released'
  );
END;
$function$;

COMMENT ON FUNCTION public.release_group_earnings_atomic(uuid, uuid) IS NULL;

DO $post$
DECLARE v_src text; v_md5 text;
BEGIN
  SELECT p.prosrc, md5(p.prosrc) INTO v_src, v_md5
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.proname='release_group_earnings_atomic'
  LIMIT 1;

  IF position('deposit_manual_payout' IN v_src) > 0 THEN
    RAISE EXCEPTION 'Rollback: la exclusion sigue presente. Abortando.';
  END IF;
  -- La reversion tiene que dejar EXACTAMENTE el cuerpo previo, no uno parecido.
  IF v_md5 IS DISTINCT FROM '5446941b2d5ed0526ae00b191ef00b52' THEN
    RAISE EXCEPTION 'Rollback: el cuerpo restaurado (md5 %) no es el previo (md5 5446941b2d5ed0526ae00b191ef00b52). Abortando.', v_md5;
  END IF;

  RAISE WARNING 'sql/774 REVERTIDO. La liberacion vuelve a NO excluir los anticipos: NO aprobar ninguno mientras siga asi.';
END
$post$;

COMMIT;
