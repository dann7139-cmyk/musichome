-- ═══════════════════════════════════════════════════════════════════════════
-- sql/775 — COBRO EN EFECTIVO DEL RESTO, Y QUIEN LO VA A COBRAR
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR hasta autorizacion explicita.
--
-- REQUIERE sql/773 y sql/774 YA APLICADOS.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- QUE HABILITA
-- ─────────────────────────────────────────────────────────────────────────────
--   1. Decidir, ANTES del evento, quien le cobra al cliente el resto en
--      efectivo: el proveedor (lo normal) o Daricefy, cuando el Admin va en
--      persona como representante.
--   2. Registrar ese cobro cuando el evento termina.
--
--   SOLO aplica a reservas pagadas con anticipo por transferencia. Las que se
--   pagan con tarjeta, meses, OXXO o SPEI se cobran al 100% por adelantado y
--   no tienen nada que cobrar en el evento: este flujo las rechaza.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- EL RESTO ES INTEGRO DEL GRUPO. AQUI NO SE REPARTE NADA.
-- ─────────────────────────────────────────────────────────────────────────────
--   La comision completa ya se cobro del anticipo en sql/773. De ahi sale, sin
--   cuentas raras, que lo que se cobre en el evento es TODO del grupo:
--
--       cliente paga 10,000 · grupo 8,000 · comision 2,000
--       anticipo 5,000 → Daricefy retiene 2,000, al grupo le tocan 3,000
--       resto    5,000 → los 5,000 son del grupo
--       total    grupo 8,000 · Daricefy 2,000
--
--   Se verifica en tiempo de ejecucion: el resto por cobrar tiene que coincidir
--   con lo que al grupo le falta por recibir. Si no coincide, se ABORTA en vez
--   de repartir mal (ver la comprobacion `v_falta_al_grupo`).
--
--   CONSECUENCIA IMPORTANTE: el grupo NUNCA le queda debiendo comision a
--   Daricefy, ni siquiera cuando es el quien cobra el efectivo. Por eso este
--   archivo no tiene cuentas por cobrar, y por eso el grupo nunca necesita ver
--   la comision.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LOS DOS CAMINOS
-- ─────────────────────────────────────────────────────────────────────────────
--   A) COBRA EL PROVEEDOR (lo normal)
--      Se queda con el efectivo, que es integramente suyo. No se le acredita
--      nada en la cartera porque ya lo tiene en la mano. No debe nada.
--
--   B) COBRA DARICEFY (el Admin fue al evento)
--      Daricefy tiene en la mano dinero que es del grupo. Se le acredita al
--      grupo en `pending_balance`, que significa "te lo debemos", y el Admin se
--      lo transfiere con su comprobante igual que el anticipo.
--
--   En ninguno de los dos casos entra un peso a la cartera de Daricefy: su
--   comision ya la cobro del anticipo.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- NADA SE LE PAGA AL GRUPO EN AUTOMATICO
-- ─────────────────────────────────────────────────────────────────────────────
--   Igual que en sql/773: se acredita en `pending_balance` (te lo debemos), no
--   en `available_balance` (retirable con el boton). El pago real lo hace el
--   Admin por transferencia con admin_register_group_payment(kind='advance'),
--   que ya existe y exige comprobante.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LO QUE NO HACE
-- ─────────────────────────────────────────────────────────────────────────────
--   · NO admite cobros parciales: el importe debe ser EXACTAMENTE el restante.
--   · NO toca Stripe, Conekta, webhooks ni Storage.
--   · NO toca withdrawals ni request_withdrawal.
--   · NO acredita nada en la cartera de Daricefy.
--   · NO modifica ningun importe existente (se verifica en postcondiciones).
--
-- CRITERIO DE PARO: cualquier RAISE EXCEPTION aborta TODO.
-- Rollback: sql/775_event_cash_collection_ROLLBACK.sql
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

SAVEPOINT s775_en_transaccion;
RELEASE SAVEPOINT s775_en_transaccion;

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 0 — FOTO
-- ═══════════════════════════════════════════════════════════════════════════
CREATE TEMP TABLE _s775_foto ON COMMIT DROP AS
SELECT
  (SELECT COALESCE(sum(pending_balance),0)   FROM public.group_wallets)       AS gw_pend,
  (SELECT COALESCE(sum(available_balance),0) FROM public.group_wallets)       AS gw_disp,
  (SELECT count(*)                           FROM public.wallet_transactions) AS n_movs,
  (SELECT COALESCE(sum(amount),0)            FROM public.wallet_transactions) AS sum_movs,
  (SELECT COALESCE(sum(available_balance),0) FROM public.wallets)             AS w_disp;

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 1 — PRECONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $pre$
DECLARE
  v_src text;
BEGIN
  -- 1.1 sql/774 aplicado: sin el, la liberacion automatica le acreditaria al
  --     grupo dinero que Daricefy no ha transferido.
  SELECT p.prosrc INTO v_src
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname='public' AND p.proname='release_group_earnings_atomic'
  LIMIT 1;
  IF v_src IS NULL THEN
    RAISE EXCEPTION 'Precondicion 1.1a: no existe release_group_earnings_atomic. Abortando.';
  END IF;
  IF position('deposit_manual_payout' IN v_src) = 0 THEN
    RAISE EXCEPTION 'Precondicion 1.1b: falta aplicar sql/774 (la liberacion todavia no excluye las reservas con anticipo). Aplicarlo ANTES que este archivo. Abortando.';
  END IF;

  -- 1.2 sql/773 aplicado (de ahi salen las reservas con anticipo).
  IF to_regclass('public.deposit_payment_proofs') IS NULL THEN
    RAISE EXCEPTION 'Precondicion 1.2: falta aplicar sql/773. Abortando.';
  END IF;

  -- 1.3 Las tablas de este archivo no existen ya.
  IF to_regclass('public.event_cash_collections') IS NOT NULL
     OR to_regclass('public.event_remaining_plan') IS NOT NULL THEN
    RAISE EXCEPTION 'Precondicion 1.3: ya existe event_cash_collections o event_remaining_plan. Abortando.';
  END IF;

  -- 1.4 Tipos que se usan, ya validos (no se toca ningun CHECK).
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='public.wallet_transactions'::regclass AND conname='chk_wt_type'
       AND pg_get_constraintdef(oid) LIKE '%credit_pending%'
  ) THEN
    RAISE EXCEPTION 'Precondicion 1.4a: chk_wt_type no admite credit_pending. Abortando.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='public.notifications'::regclass AND conname='notifications_type_check'
       AND pg_get_constraintdef(oid) LIKE '%''payment''%'
       AND pg_get_constraintdef(oid) LIKE '%''admin_alert''%'
       AND pg_get_constraintdef(oid) LIKE '%''financial''%'
  ) THEN
    RAISE EXCEPTION 'Precondicion 1.4b: notifications.type no admite payment/admin_alert/financial. Abortando.';
  END IF;

  -- 1.5 Columnas que se leen.
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema='public' AND table_name='reservations' AND column_name='event_ended_at'
  ) THEN
    RAISE EXCEPTION 'Precondicion 1.5: falta reservations.event_ended_at. Abortando.';
  END IF;

  RAISE NOTICE 'Precondiciones 775 1.1-1.5 OK.';
END
$pre$;

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 2 — QUIEN VA A COBRAR EL RESTO
-- ═══════════════════════════════════════════════════════════════════════════
-- Sin fila = lo cobra el proveedor, que es lo normal. El Admin inserta una fila
-- con collector='admin' cuando va el al evento.
CREATE TABLE public.event_remaining_plan (
  reservation_id UUID PRIMARY KEY REFERENCES public.reservations(id) ON DELETE CASCADE,
  collector      TEXT NOT NULL,
  set_by         UUID NOT NULL REFERENCES public.profiles(id),
  set_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  note           TEXT,
  CONSTRAINT chk_erp_collector CHECK (collector IN ('group','admin'))
);

ALTER TABLE public.event_remaining_plan ENABLE ROW LEVEL SECURITY;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.event_remaining_plan FROM anon, authenticated;
GRANT SELECT ON public.event_remaining_plan TO authenticated;

CREATE POLICY erp_admin_read ON public.event_remaining_plan FOR SELECT
  USING (EXISTS (SELECT 1 FROM public.profiles p
                  WHERE p.id = auth.uid() AND p.role IN ('admin','admin_ops')));

-- El proveedor necesita saber si va a cobrar el o si va Daricefy.
CREATE POLICY erp_group_read ON public.event_remaining_plan FOR SELECT
  USING (EXISTS (SELECT 1 FROM public.reservations r
                 JOIN public.groups g ON g.id = r.group_id
                  WHERE r.id = reservation_id AND g.owner_id = auth.uid()));

-- El cliente necesita saber a quien le va a pagar en el evento.
CREATE POLICY erp_client_read ON public.event_remaining_plan FOR SELECT
  USING (EXISTS (SELECT 1 FROM public.reservations r
                  WHERE r.id = reservation_id AND r.client_id = auth.uid()));

COMMENT ON TABLE public.event_remaining_plan IS
  'sql/775. Quien cobra en efectivo el resto de una reserva con anticipo. Sin fila = lo cobra el proveedor. collector=admin cuando Daricefy va al evento. Lo escribe solo admin_set_remaining_collector.';

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 3 — EL COBRO REGISTRADO
-- ═══════════════════════════════════════════════════════════════════════════
CREATE TABLE public.event_cash_collections (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  reservation_id     UUID NOT NULL REFERENCES public.reservations(id) ON DELETE CASCADE,
  group_id           UUID NOT NULL REFERENCES public.groups(id) ON DELETE CASCADE,
  amount             NUMERIC NOT NULL,
  currency_code      TEXT    NOT NULL,
  collected_by_role  TEXT    NOT NULL,
  registered_by      UUID    NOT NULL REFERENCES public.profiles(id),
  credited_to_group  NUMERIC NOT NULL DEFAULT 0,
  note               TEXT,
  created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT chk_ecc_amount   CHECK (amount > 0),
  CONSTRAINT chk_ecc_role     CHECK (collected_by_role IN ('group','admin')),
  CONSTRAINT chk_ecc_currency CHECK (currency_code IN ('MXN','USD')),
  CONSTRAINT chk_ecc_credito  CHECK (credited_to_group >= 0),
  -- Solo se acredita a la cartera cuando cobro Daricefy. Si cobro el
  -- proveedor, ya tiene el dinero y acreditarle seria pagarle dos veces.
  CONSTRAINT chk_ecc_credito_rol CHECK (
    (collected_by_role = 'admin' AND credited_to_group = ROUND(amount, 2))
    OR (collected_by_role = 'group' AND credited_to_group = 0)
  )
);

-- El resto se cobra UNA sola vez.
CREATE UNIQUE INDEX uq_ecc_reservation ON public.event_cash_collections(reservation_id);
CREATE INDEX idx_ecc_group ON public.event_cash_collections(group_id);

ALTER TABLE public.event_cash_collections ENABLE ROW LEVEL SECURITY;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.event_cash_collections FROM anon, authenticated;
GRANT SELECT ON public.event_cash_collections TO authenticated;

CREATE POLICY ecc_admin_read ON public.event_cash_collections FOR SELECT
  USING (EXISTS (SELECT 1 FROM public.profiles p
                  WHERE p.id = auth.uid() AND p.role IN ('admin','admin_ops')));

CREATE POLICY ecc_group_read ON public.event_cash_collections FOR SELECT
  USING (EXISTS (SELECT 1 FROM public.groups g
                  WHERE g.id = group_id AND g.owner_id = auth.uid()));

CREATE POLICY ecc_client_read ON public.event_cash_collections FOR SELECT
  USING (EXISTS (SELECT 1 FROM public.reservations r
                  WHERE r.id = reservation_id AND r.client_id = auth.uid()));

COMMENT ON TABLE public.event_cash_collections IS
  'sql/775. Cobro en efectivo del resto de una reserva con anticipo, una fila por reserva. El importe es INTEGRO del grupo: la comision ya se cobro del anticipo en sql/773. credited_to_group > 0 solo cuando cobro Daricefy y por tanto le debe ese dinero al grupo.';

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 4 — RPC: "voy yo al evento" / "lo cobra el proveedor"
-- ═══════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.admin_set_remaining_collector(
  p_reservation_id UUID,
  p_collector      TEXT,
  p_note           TEXT DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $fn$
DECLARE
  v_uid      UUID := auth.uid();
  v_res      RECORD;
  v_restante NUMERIC;
  v_currency TEXT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles
                  WHERE id = v_uid AND role = 'admin') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_admin');
  END IF;
  IF p_collector NOT IN ('group','admin') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_collector');
  END IF;

  SELECT * INTO v_res FROM public.reservations WHERE id = p_reservation_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'reservation_not_found');
  END IF;
  IF COALESCE(v_res.payment_provider,'') <> 'bank_transfer'
     OR v_res.deposit_amount IS NULL
     OR COALESCE(v_res.total_price,0) <= 0
     OR v_res.deposit_amount >= v_res.total_price THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_a_deposit_reservation',
      'detalle', 'Solo las reservas pagadas con anticipo tienen resto por cobrar en el evento.');
  END IF;
  IF v_res.status IN ('cancelled','rejected') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'reservation_not_active');
  END IF;
  IF EXISTS (SELECT 1 FROM public.event_cash_collections
              WHERE reservation_id = p_reservation_id) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'already_collected',
      'detalle', 'Ese resto ya se cobro: ya no tiene sentido cambiar quien lo cobra.');
  END IF;

  v_restante := ROUND(v_res.total_price - v_res.deposit_amount, 2);
  v_currency := UPPER(COALESCE(v_res.currency_code,'MXN'));

  INSERT INTO public.event_remaining_plan (reservation_id, collector, set_by, note)
  VALUES (p_reservation_id, p_collector, v_uid, NULLIF(trim(COALESCE(p_note,'')), ''))
  ON CONFLICT (reservation_id) DO UPDATE
    SET collector = EXCLUDED.collector,
        set_by    = EXCLUDED.set_by,
        set_at    = NOW(),
        note      = EXCLUDED.note;

  INSERT INTO public.financial_audit_logs
    (entity_type, entity_id, action, actor_id, actor_role, amount, notes)
  VALUES ('reservation', p_reservation_id, 'remaining_collector_set',
          v_uid, 'admin', v_restante,
          format('cobra=%s restante=%s %s', p_collector, v_restante, v_currency));

  -- Al proveedor: que sepa si cobra el o si va Daricefy.
  INSERT INTO public.notifications (user_id, type, title, body, data)
  SELECT g.owner_id, 'payment',
         CASE WHEN p_collector = 'admin'
              THEN 'Daricefy cobrara el resto del evento'
              ELSE 'Tu cobras el resto del evento' END,
         CASE WHEN p_collector = 'admin'
              THEN format('En tu evento del %s va un representante de Daricefy a cobrarle al cliente. Despues te transferimos lo que te corresponde.',
                          v_res.event_date::TEXT)
              ELSE format('En tu evento del %s le cobras al cliente %s %s en efectivo al terminar. Ese dinero es tuyo completo.',
                          v_res.event_date::TEXT,
                          to_char(v_restante, 'FM999,999,990.00'), v_currency)
         END,
         jsonb_build_object('reservation_id', p_reservation_id,
                            'collector', p_collector, 'screen', 'Wallet')
  FROM public.groups g WHERE g.id = v_res.group_id AND g.owner_id IS NOT NULL;

  -- Al cliente: a quien le paga.
  INSERT INTO public.notifications (user_id, type, title, body, data)
  VALUES (v_res.client_id, 'financial',
          'Como pagas el resto de tu evento',
          format('Al terminar tu evento del %s pagas %s %s en efectivo %s.',
                 v_res.event_date::TEXT,
                 to_char(v_restante, 'FM999,999,990.00'), v_currency,
                 CASE WHEN p_collector = 'admin'
                      THEN 'a un representante de Daricefy'
                      ELSE 'al proveedor' END),
          jsonb_build_object('reservation_id', p_reservation_id,
                             'collector', p_collector, 'screen', 'Reservations'));

  RETURN jsonb_build_object('ok', true, 'reservation_id', p_reservation_id,
                            'collector', p_collector, 'restante', v_restante,
                            'currency', v_currency);
END
$fn$;

REVOKE ALL ON FUNCTION public.admin_set_remaining_collector(UUID,TEXT,TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_set_remaining_collector(UUID,TEXT,TEXT) TO authenticated;

COMMENT ON FUNCTION public.admin_set_remaining_collector(UUID,TEXT,TEXT) IS
  'sql/775. El Admin marca si el resto en efectivo lo cobra el proveedor (lo normal) o Daricefy porque va al evento. Avisa al proveedor y al cliente. Solo role=admin.';

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 5 — RPC: registrar el cobro en efectivo
-- ═══════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.register_event_cash_collection(
  p_reservation_id    UUID,
  p_amount            NUMERIC,
  p_collected_by_role TEXT DEFAULT NULL,
  p_note              TEXT DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $fn$
DECLARE
  v_uid          UUID := auth.uid();
  v_es_admin     BOOLEAN;
  v_es_owner     BOOLEAN;
  v_rol          TEXT;
  v_res          RECORD;
  v_group_id     UUID;
  v_currency     TEXT;
  v_monto        NUMERIC;
  v_restante     NUMERIC;
  v_grupo_total  NUMERIC;
  v_ya_del_grupo NUMERIC;
  v_falta        NUMERIC;
  v_wallet_id    UUID;
  v_acreditado   NUMERIC := 0;
  v_id           UUID;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_authenticated');
  END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_amount');
  END IF;
  v_monto := ROUND(p_amount, 2);

  SELECT group_id INTO v_group_id FROM public.reservations WHERE id = p_reservation_id;
  IF v_group_id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'reservation_not_found');
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext(v_group_id::text));

  SELECT * INTO v_res FROM public.reservations WHERE id = p_reservation_id FOR UPDATE;

  -- ── Quien registra y quien cobro ─────────────────────────────────────────
  v_es_admin := EXISTS (SELECT 1 FROM public.profiles WHERE id = v_uid AND role = 'admin');
  v_es_owner := EXISTS (SELECT 1 FROM public.groups g
                         WHERE g.id = v_group_id AND g.owner_id = v_uid);
  IF NOT v_es_admin AND NOT v_es_owner THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_authorized');
  END IF;

  -- El Admin puede registrar a nombre de cualquiera de los dos (es quien suele
  -- hacerlo). El proveedor solo puede registrar que cobro EL.
  IF v_es_admin THEN
    v_rol := COALESCE(NULLIF(trim(COALESCE(p_collected_by_role,'')), ''), 'admin');
    IF v_rol NOT IN ('group','admin') THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_collector');
    END IF;
  ELSE
    IF COALESCE(p_collected_by_role,'group') <> 'group' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'not_authorized',
        'detalle', 'El proveedor solo puede registrar que cobro el.');
    END IF;
    v_rol := 'group';
  END IF;

  -- ── Puertas ──────────────────────────────────────────────────────────────
  IF v_res.status IN ('cancelled','rejected') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'reservation_not_active',
                              'status', v_res.status);
  END IF;
  IF COALESCE(v_res.payout_status,'') IN ('blocked','refunded') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'payout_blocked',
                              'payout_status', v_res.payout_status);
  END IF;

  -- Solo reservas con anticipo. Se reconoce igual que en sql/774.
  IF COALESCE(v_res.payment_provider,'') <> 'bank_transfer'
     OR v_res.deposit_amount IS NULL
     OR COALESCE(v_res.total_price,0) <= 0
     OR v_res.deposit_amount >= v_res.total_price THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_a_deposit_reservation',
      'detalle', 'Solo se cobra en efectivo el resto de una reserva pagada con anticipo. Tarjeta, meses, OXXO y SPEI se pagan completos por adelantado.');
  END IF;

  IF NOT (v_res.event_ended_at IS NOT NULL OR v_res.status = 'completed') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'event_not_finished',
      'detalle', 'El cobro en efectivo se registra cuando el evento termina.');
  END IF;

  IF EXISTS (SELECT 1 FROM public.event_cash_collections
              WHERE reservation_id = p_reservation_id) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'already_collected');
  END IF;

  -- Importe EXACTO, sin parciales.
  v_restante := ROUND(v_res.total_price - v_res.deposit_amount, 2);
  IF v_monto <> v_restante THEN
    RETURN jsonb_build_object('ok', false, 'error', 'amount_must_equal_remaining',
                              'restante', v_restante, 'recibido', v_monto);
  END IF;

  v_currency := UPPER(COALESCE(v_res.currency_code, 'MXN'));
  IF v_currency NOT IN ('MXN','USD') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unsupported_currency',
                              'currency', v_currency);
  END IF;

  -- ── COMPROBACION DE COHERENCIA, no un reparto ────────────────────────────
  -- Lo que se cobra debe ser EXACTAMENTE lo que al grupo le falta por recibir.
  -- Si no cuadra, algo cambio en la reserva desde que se aprobo el anticipo y
  -- es mejor parar que acreditar una cifra equivocada.
  v_grupo_total := COALESCE(v_res.group_earnings, v_res.base_price);
  IF v_grupo_total IS NULL OR v_grupo_total <= 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'group_earnings_unknown');
  END IF;
  v_ya_del_grupo := ROUND(v_res.deposit_amount - (v_res.total_price - v_grupo_total), 2);
  v_falta        := ROUND(v_grupo_total - v_ya_del_grupo, 2);
  IF v_falta <> v_monto THEN
    RETURN jsonb_build_object('ok', false, 'error', 'split_mismatch',
      'le_falta_al_grupo', v_falta, 'resto_por_cobrar', v_monto,
      'detalle', 'El resto por cobrar no coincide con lo que le falta al proveedor. Revisar la reserva antes de registrar el cobro.');
  END IF;

  -- ── Camino B: cobro DARICEFY → le debemos al grupo ───────────────────────
  -- Se acredita en pending_balance ("te lo debemos"), NUNCA en
  -- available_balance: el pago lo hace el Admin por transferencia con
  -- comprobante, igual que el anticipo.
  IF v_rol = 'admin' THEN
    PERFORM public.ensure_group_wallet(v_group_id);
    SELECT id INTO v_wallet_id FROM public.group_wallets
     WHERE group_id = v_group_id FOR UPDATE;
    IF v_wallet_id IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'error', 'group_wallet_missing');
    END IF;

    IF v_currency = 'USD' THEN
      UPDATE public.group_wallets
         SET pending_balance_usd = COALESCE(pending_balance_usd,0) + v_monto,
             total_earned_usd    = COALESCE(total_earned_usd,0)    + v_monto,
             updated_at          = NOW()
       WHERE id = v_wallet_id;
    ELSE
      UPDATE public.group_wallets
         SET pending_balance = pending_balance + v_monto,
             total_earned    = COALESCE(total_earned,0) + v_monto,
             updated_at      = NOW()
       WHERE id = v_wallet_id;
    END IF;

    INSERT INTO public.wallet_transactions
      (group_wallet_id, group_id, type, amount, reservation_id, description,
       balance_after, currency_code)
    SELECT gw.id, gw.group_id, 'credit_pending', v_monto, p_reservation_id,
           format('Efectivo del evento cobrado por Daricefy, por transferirte — reserva %s', p_reservation_id),
           CASE WHEN v_currency = 'USD' THEN gw.pending_balance_usd ELSE gw.pending_balance END,
           v_currency
    FROM public.group_wallets gw WHERE gw.id = v_wallet_id;

    v_acreditado := v_monto;
  END IF;
  -- Camino A (cobro el proveedor): no se acredita nada, ya tiene el efectivo.

  INSERT INTO public.event_cash_collections
    (reservation_id, group_id, amount, currency_code, collected_by_role,
     registered_by, credited_to_group, note)
  VALUES
    (p_reservation_id, v_group_id, v_monto, v_currency, v_rol,
     v_uid, v_acreditado, NULLIF(trim(COALESCE(p_note,'')), ''))
  RETURNING id INTO v_id;

  -- La reserva queda saldada. sql/774 la sigue excluyendo de la liberacion
  -- automatica porque se reconoce por payment_provider, que no cambia aqui.
  UPDATE public.reservations
     SET payment_status = 'fully_paid',
         updated_at     = NOW()
   WHERE id = p_reservation_id;

  INSERT INTO public.financial_audit_logs
    (entity_type, entity_id, action, actor_id, actor_role, amount, notes)
  VALUES ('reservation', p_reservation_id, 'event_cash_collected',
          v_uid, CASE WHEN v_es_admin THEN 'admin' ELSE 'group' END, v_monto,
          format('cobro=%s efectivo=%s %s cobro_quien=%s acreditado_al_grupo=%s',
                 v_id, v_monto, v_currency, v_rol, v_acreditado));

  -- ── Avisos ───────────────────────────────────────────────────────────────
  IF v_rol = 'admin' THEN
    INSERT INTO public.notifications (user_id, type, title, body, data)
    SELECT g.owner_id, 'payment',
           'Cobramos el resto de tu evento',
           format('Daricefy cobro %s %s en efectivo al terminar tu evento. Ese dinero es tuyo completo y te lo transferimos.',
                  to_char(v_monto, 'FM999,999,990.00'), v_currency),
           jsonb_build_object('reservation_id', p_reservation_id,
                              'amount', v_monto, 'screen', 'Wallet')
    FROM public.groups g WHERE g.id = v_group_id AND g.owner_id IS NOT NULL;

    -- Al Admin le queda en su cola de pagos pendientes por transferir.
    INSERT INTO public.notifications (user_id, type, title, body, data)
    SELECT p.id, 'admin_alert',
           'Efectivo cobrado: falta transferir al proveedor',
           format('Cobraste %s %s en efectivo. Ese importe es del proveedor y queda pendiente de transferirle.',
                  to_char(v_monto, 'FM999,999,990.00'), v_currency),
           jsonb_build_object('screen','AdminFinancial','reservation_id',p_reservation_id)
    FROM public.profiles p WHERE p.role = 'admin';
  ELSE
    INSERT INTO public.notifications (user_id, type, title, body, data)
    SELECT g.owner_id, 'payment',
           'Cobro en efectivo registrado',
           format('Quedo registrado que cobraste %s %s al terminar el evento. Ese dinero es tuyo completo, no se descuenta nada.',
                  to_char(v_monto, 'FM999,999,990.00'), v_currency),
           jsonb_build_object('reservation_id', p_reservation_id, 'screen', 'Wallet')
    FROM public.groups g WHERE g.id = v_group_id AND g.owner_id IS NOT NULL;
  END IF;

  -- Al cliente: su evento quedo pagado por completo.
  INSERT INTO public.notifications (user_id, type, title, body, data)
  VALUES (v_res.client_id, 'financial', 'Evento pagado por completo',
          format('Registramos el pago de %s %s en efectivo. Tu evento queda saldado. Gracias.',
                 to_char(v_monto, 'FM999,999,990.00'), v_currency),
          jsonb_build_object('reservation_id', p_reservation_id, 'screen', 'Reservations'));

  RETURN jsonb_build_object(
    'ok', true, 'collection_id', v_id,
    'amount', v_monto, 'currency', v_currency,
    'collected_by_role', v_rol,
    'credited_to_group', v_acreditado);
END
$fn$;

REVOKE ALL ON FUNCTION public.register_event_cash_collection(UUID,NUMERIC,TEXT,TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_event_cash_collection(UUID,NUMERIC,TEXT,TEXT)
  TO authenticated;

COMMENT ON FUNCTION public.register_event_cash_collection(UUID,NUMERIC,TEXT,TEXT) IS
  'sql/775. Registra el cobro EN EFECTIVO del resto de una reserva con anticipo, al terminar el evento. El importe es INTEGRO del proveedor: la comision ya se cobro del anticipo. Si cobro Daricefy, se le acredita al proveedor en pending_balance (te lo debemos) y el Admin se lo transfiere con comprobante; si cobro el proveedor, no se acredita nada porque ya lo tiene. Exige importe exactamente igual al restante.';

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 6 — RPC: cola del Admin (solo lectura)
-- ═══════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.admin_get_pending_cash_collections(
  p_limit INT DEFAULT 50
) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $fn$
DECLARE
  v_items JSONB;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles
                  WHERE id = auth.uid() AND role IN ('admin','admin_ops')) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_admin');
  END IF;

  SELECT COALESCE(jsonb_agg(x ORDER BY x->>'event_date'), '[]'::jsonb) INTO v_items
  FROM (
    SELECT jsonb_build_object(
             'reservation_id', r.id,
             'group_id',       r.group_id,
             'group_name',     g.name,
             'client_name',    p.full_name,
             'event_date',     r.event_date,
             'total_price',    r.total_price,
             'deposit_amount', r.deposit_amount,
             'restante',       ROUND(r.total_price - r.deposit_amount, 2),
             'currency',       UPPER(COALESCE(r.currency_code,'MXN')),
             'collector',      COALESCE(pl.collector, 'group'),
             'event_ended_at', r.event_ended_at,
             'ya_termino',     (r.event_ended_at IS NOT NULL OR r.status = 'completed')
           ) AS x
    FROM public.reservations r
    LEFT JOIN public.groups   g  ON g.id = r.group_id
    LEFT JOIN public.profiles p  ON p.id = r.client_id
    LEFT JOIN public.event_remaining_plan pl ON pl.reservation_id = r.id
    WHERE COALESCE(r.payment_provider,'') = 'bank_transfer'
      AND r.deposit_amount IS NOT NULL
      AND COALESCE(r.total_price,0) > 0
      AND r.deposit_amount < r.total_price
      AND r.status NOT IN ('cancelled','rejected')
      AND NOT EXISTS (SELECT 1 FROM public.event_cash_collections c
                       WHERE c.reservation_id = r.id)
    ORDER BY r.event_date
    LIMIT GREATEST(1, LEAST(COALESCE(p_limit, 50), 200))
  ) s;

  RETURN jsonb_build_object('ok', true, 'items', v_items);
END
$fn$;

REVOKE ALL ON FUNCTION public.admin_get_pending_cash_collections(INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_get_pending_cash_collections(INT) TO authenticated;

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 7 — POSTCONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $post$
DECLARE
  v_f     record;
  v_malos text;
BEGIN
  IF to_regclass('public.event_cash_collections') IS NULL
     OR to_regclass('public.event_remaining_plan') IS NULL THEN
    RAISE EXCEPTION 'Postcondicion 7.1a: falta alguna de las dos tablas. Abortando.';
  END IF;
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.event_cash_collections'::regclass)
     OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.event_remaining_plan'::regclass) THEN
    RAISE EXCEPTION 'Postcondicion 7.1b: alguna tabla sin RLS. Abortando.';
  END IF;

  SELECT string_agg(a.r || ' ' || b.pr || ' en ' || c.t, ', ') INTO v_malos
  FROM (VALUES ('anon'),('authenticated')) a(r),
       (VALUES ('INSERT'),('UPDATE'),('DELETE')) b(pr),
       (VALUES ('event_cash_collections'),('event_remaining_plan')) c(t)
  WHERE has_table_privilege(a.r, 'public.'||c.t, b.pr);
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Postcondicion 7.1c: queda escritura directa: %. Abortando.', v_malos;
  END IF;

  -- 7.2 Las tres RPC existen, SECDEF de postgres, y anon no las ejecuta.
  SELECT string_agg(f.nombre, ', ') INTO v_malos
  FROM (VALUES
      ('public.register_event_cash_collection(uuid,numeric,text,text)'),
      ('public.admin_set_remaining_collector(uuid,text,text)'),
      ('public.admin_get_pending_cash_collections(integer)')
    ) AS f(nombre)
  WHERE to_regprocedure(f.nombre) IS NULL
     OR has_function_privilege('anon', f.nombre, 'EXECUTE');
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Postcondicion 7.2a: RPC faltante o expuesta a anon: %. Abortando.', v_malos;
  END IF;

  SELECT string_agg(p.proname, ', ') INTO v_malos
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public'
    AND p.proname IN ('register_event_cash_collection','admin_set_remaining_collector',
                      'admin_get_pending_cash_collections')
    AND (NOT p.prosecdef OR pg_get_userbyid(p.proowner) <> 'postgres');
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Postcondicion 7.2b: % no son SECDEF de postgres. Abortando.', v_malos;
  END IF;

  -- 7.3 El resto se cobra una sola vez por reserva.
  IF NOT EXISTS (SELECT 1 FROM pg_indexes
                  WHERE schemaname='public' AND tablename='event_cash_collections'
                    AND indexname='uq_ecc_reservation') THEN
    RAISE EXCEPTION 'Postcondicion 7.3: falta uq_ecc_reservation. Abortando.';
  END IF;

  -- 7.4 NINGUN DATO ECONOMICO CAMBIO.
  SELECT * INTO v_f FROM _s775_foto;
  IF v_f.gw_pend  IS DISTINCT FROM (SELECT COALESCE(sum(pending_balance),0)   FROM public.group_wallets)
     OR v_f.gw_disp  IS DISTINCT FROM (SELECT COALESCE(sum(available_balance),0) FROM public.group_wallets)
     OR v_f.n_movs   <> (SELECT count(*) FROM public.wallet_transactions)
     OR v_f.sum_movs IS DISTINCT FROM (SELECT COALESCE(sum(amount),0) FROM public.wallet_transactions)
     OR v_f.w_disp   IS DISTINCT FROM (SELECT COALESCE(sum(available_balance),0) FROM public.wallets) THEN
    RAISE EXCEPTION 'Postcondicion 7.4: cambio algun dato economico. Abortando.';
  END IF;

  RAISE NOTICE 'sql/775 OK — 2 tablas + 3 RPC, sin escritura directa, sin mover dinero.';
END
$post$;

COMMIT;

-- ═══════════════════════════════════════════════════════════════════════════
-- DESPUES DE APLICAR
-- ═══════════════════════════════════════════════════════════════════════════
-- 1. Permisos (solo lectura):
--      SELECT p.proname,
--             has_function_privilege('anon', p.oid,'EXECUTE')          AS anon,
--             has_function_privilege('authenticated', p.oid,'EXECUTE') AS auth
--        FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
--       WHERE n.nspname='public'
--         AND p.proname IN ('register_event_cash_collection',
--                           'admin_set_remaining_collector',
--                           'admin_get_pending_cash_collections');
--    Esperado: 3 filas, anon=false, auth=true.
--
-- 2. Correr sql/602 antes y despues, exigiendo el mismo numero de PASS.
--
-- 3. El pago al proveedor sigue siendo manual y con comprobante, por
--    admin_register_group_payment(kind='advance'), que ya existia. Este archivo
--    no paga nada: solo deja asentado el efectivo y, cuando lo cobro Daricefy,
--    registra en pending_balance lo que hay que transferirle.
-- ═══════════════════════════════════════════════════════════════════════════
