-- ═══════════════════════════════════════════════════════════════════════════
-- sql/774 — LAS RESERVAS CON ANTICIPO NO PASAN POR LA LIBERACION AUTOMATICA
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR hasta autorizacion explicita.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- ESTE ARCHIVO SE REHIZO SOBRE EL CUERPO REAL DE PRODUCCION (2026-12-19)
-- ─────────────────────────────────────────────────────────────────────────────
--   La version anterior de sql/774 estaba copiada de sql/529 y habria PERDIDO
--   TRES protecciones que produccion ya tenia y que ese archivo no refleja:
--
--     1. GUARDA DE MONEDA. Produccion rechaza la liberacion si currency_code es
--        NULL o no es MXN/USD ('unsupported_currency'). La copia de sql/529
--        tenia `COALESCE(currency_code,'MXN')`, es decir trataba cualquier cosa
--        rara como pesos.
--     2. ANTICIPOS EN USD. Produccion resta los anticipos ya pagados mirando
--        `wallet_bucket_debited IN ('pending','pending_usd')`. La copia solo
--        miraba 'pending', asi que en USD habria liberado de mas.
--     3. CASE EXPLICITO POR MONEDA al mover el saldo, sin rama ELSE. La copia
--        usaba IF/ELSE, que manda a MXN todo lo que no sea USD.
--
--   El cuerpo que va aqui es el de produccion, verificado por md5
--   (5446941b2d5ed0526ae00b191ef00b52), con UNA sola insercion: la salida
--   temprana marcada [774]. Nada mas se toco.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LA FUGA QUE CIERRA
-- ─────────────────────────────────────────────────────────────────────────────
--   release_group_earnings_atomic admite payment_status='deposit_paid' en su
--   guarda de entrada y libera la ganancia COMPLETA del proveedor a
--   available_balance, que es lo unico retirable con el boton de cobro.
--
--   Hoy no causa dano porque no existe ninguna reserva con anticipo
--   (verificado en produccion: 0 filas). En cuanto sql/773 empiece a aprobar
--   anticipos, deja de ser inocuo: el proveedor podria retirar dinero que
--   Daricefy todavia no le transfirio, y el GREATEST(0, pending - x) de la
--   propia funcion absorbe el faltante SIN ERROR.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- EL CAMBIO: UNA SALIDA TEMPRANA
-- ─────────────────────────────────────────────────────────────────────────────
--   IF payment_provider = 'bank_transfer' AND deposit_amount < total_price
--   THEN RETURN skipped: 'deposit_manual_payout'
--
--   · El dinero del proveedor se queda en `pending_balance` = "te lo debemos".
--   · payout_status sigue en 'held', que es lo que exige
--     admin_register_group_payment(kind='advance'): el Admin transfiere y lo
--     registra con comprobante.
--   · Para TODA reserva que no sea un anticipo parcial no cambia nada. Son el
--     100% de las que existen hoy.
--   · Es un `skipped`, no un error: el cron lo trata igual que
--     'no_arrival_verification', que ya existe.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- COMO SE PROTEGE DE REPETIR EL MISMO ERROR
-- ─────────────────────────────────────────────────────────────────────────────
--   La precondicion 1.2 YA NO se conforma con anclas: exige el md5 EXACTO del
--   cuerpo vigente. Las anclas pasaron la vez anterior y aun asi el cuerpo era
--   otro, porque comprobaban que estuvieran ciertas frases, no que el texto
--   fuera el mismo. El md5 no admite esa ambiguedad.
--
--   SI LA PRECONDICION 1.2 ABORTA, NO LA FUERCES: significa que alguien
--   reescribio la funcion despues del 2026-12-19. Hay que volcar prosrc,
--   compararlo con este archivo y rehacerlo sobre ESE texto.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LO QUE NO HACE
-- ─────────────────────────────────────────────────────────────────────────────
--   · NO cambia firma, permisos ni propietario.
--   · NO toca ninguna otra funcion.
--   · NO modifica ningun importe (se verifica en postcondiciones).
--   · NO cobra nada: eso es sql/775.
--
-- CRITERIO DE PARO: cualquier RAISE EXCEPTION aborta TODO.
-- Rollback: sql/774_release_caps_to_collected_ROLLBACK.sql
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

SAVEPOINT s774_en_transaccion;
RELEASE SAVEPOINT s774_en_transaccion;

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 0 — FOTO DE LOS DATOS ECONOMICOS
-- ═══════════════════════════════════════════════════════════════════════════
CREATE TEMP TABLE _s774_foto ON COMMIT DROP AS
SELECT
  (SELECT COALESCE(sum(pending_balance),0)       FROM public.group_wallets) AS gw_pend,
  (SELECT COALESCE(sum(available_balance),0)     FROM public.group_wallets) AS gw_disp,
  (SELECT COALESCE(sum(pending_balance_usd),0)   FROM public.group_wallets) AS gw_pend_usd,
  (SELECT COALESCE(sum(available_balance_usd),0) FROM public.group_wallets) AS gw_disp_usd,
  (SELECT count(*)                               FROM public.wallet_transactions) AS n_movs,
  (SELECT COALESCE(sum(amount),0)                FROM public.wallet_transactions) AS sum_movs,
  (SELECT count(*) FROM public.reservations WHERE payout_status = 'released')     AS n_released;

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 1 — PRECONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $pre$
DECLARE
  v_src    text;
  v_md5    text;
  v_faltan text;
BEGIN
  -- 1.1 Existe, con la firma exacta, SECDEF y de postgres.
  IF to_regprocedure('public.release_group_earnings_atomic(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION 'Precondicion 1.1a: no existe release_group_earnings_atomic(uuid,uuid). Abortando.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname='public' AND p.proname='release_group_earnings_atomic'
       AND p.prosecdef AND pg_get_userbyid(p.proowner) = 'postgres'
  ) THEN
    RAISE EXCEPTION 'Precondicion 1.1b: dejo de ser SECURITY DEFINER de postgres. Abortando.';
  END IF;
  IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
       WHERE n.nspname='public' AND p.proname='release_group_earnings_atomic') <> 1 THEN
    RAISE EXCEPTION 'Precondicion 1.1c: hay mas de una version de la funcion. Abortando.';
  END IF;

  SELECT p.prosrc, md5(p.prosrc) INTO v_src, v_md5
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname='public' AND p.proname='release_group_earnings_atomic'
  LIMIT 1;

  RAISE NOTICE 'md5 del cuerpo VIGENTE: %', v_md5;

  -- 1.2 EL CUERPO ES EXACTAMENTE EL AUDITADO. md5, no anclas.
  --     Las anclas ya fallaron una vez: pasaron mientras el cuerpo real traia
  --     tres protecciones que la copia no tenia. El md5 cierra ese hueco.
  IF v_md5 IS DISTINCT FROM '5446941b2d5ed0526ae00b191ef00b52' THEN
    RAISE EXCEPTION
      'Precondicion 1.2: el cuerpo vigente (md5 %) NO es el auditado el 2026-12-19 (md5 5446941b2d5ed0526ae00b191ef00b52). Alguien lo reescribio. NO forzar: volcar prosrc, compararlo con este archivo y rehacerlo sobre ESE texto. Abortando.',
      v_md5;
  END IF;

  -- 1.3 Que no este ya parcheado (reaplicacion accidental).
  IF position('deposit_manual_payout' IN v_src) > 0 THEN
    RAISE EXCEPTION 'Precondicion 1.3: la funcion YA excluye los anticipos. Nada que hacer. Abortando.';
  END IF;

  -- 1.4 Las columnas que lee la salida temprana existen.
  SELECT string_agg(c.col, ', ') INTO v_faltan
  FROM (VALUES ('deposit_amount'),('total_price'),('payment_status'),
               ('payment_provider'),('group_earnings'),('base_price')) AS c(col)
  WHERE NOT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema='public' AND table_name='reservations' AND column_name=c.col);
  IF v_faltan IS NOT NULL THEN
    RAISE EXCEPTION 'Precondicion 1.4: faltan columnas en reservations: %. Abortando.', v_faltan;
  END IF;

  -- 1.5 deposit_amount numerica (si fuera boolean, la comparacion revienta).
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema='public' AND table_name='reservations'
       AND column_name='deposit_amount'
       AND data_type IN ('numeric','double precision','real','integer','bigint')
  ) THEN
    RAISE EXCEPTION 'Precondicion 1.5: reservations.deposit_amount no es numerica. Abortando.';
  END IF;

  -- 1.6 No debe haber ninguna reserva ya liberada con anticipo parcial: si la
  --     hubiera, la sobreacreditacion YA ocurrio y hay que revisarla a mano.
  IF EXISTS (
    SELECT 1 FROM public.reservations
     WHERE payout_status = 'released'
       AND (payment_status = 'deposit_paid'
            OR COALESCE(payment_provider,'') = 'bank_transfer')
       AND deposit_amount IS NOT NULL
       AND total_price > 0
       AND deposit_amount < total_price
  ) THEN
    RAISE EXCEPTION 'Precondicion 1.6: ya hay reservas liberadas con anticipo parcial. Revisarlas a mano antes de aplicar. Abortando.';
  END IF;

  RAISE NOTICE 'Precondiciones 774 1.1-1.6 OK.';
END
$pre$;

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 2 — LA FUNCION
-- ═══════════════════════════════════════════════════════════════════════════
-- Cuerpo IDENTICO al de produccion (md5 5446941b2d5ed0526ae00b191ef00b52) salvo el bloque marcado [774].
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

  -- ── [774] ANTICIPO: no se libera solo. Salida ANTES de tocar nada ────────
  -- A Daricefy le llega el dinero al banco y Daricefy le transfiere al grupo a
  -- mano, con comprobante (admin_register_group_payment kind='advance'). Si
  -- esto liberara, el dinero caeria en available_balance y el grupo podria
  -- pedir el retiro de algo que todavia no se le transfiere.
  -- Se deja payout_status='held' a proposito: es lo que exige ese flujo. El
  -- importe sigue visible en pending_balance como "te lo debemos".
  --
  -- SE RECONOCE POR payment_provider='bank_transfer', NO por payment_status:
  -- al cobrarse el resto en efectivo la reserva pasa a 'fully_paid', y una
  -- condicion sobre payment_status dejaria de aplicar justo ahi, con el cron
  -- liberando acto seguido dinero que el proveedor ya cobro en mano.
  -- payment_provider lo escribe sql/773 al aprobar y no vuelve a cambiar.
  -- Ningun otro flujo usa ese valor: tarjeta y meses son 'stripe', OXXO y SPEI
  -- son 'conekta'.
  IF COALESCE(v_reservation.payment_provider,'') = 'bank_transfer'
     AND v_reservation.deposit_amount IS NOT NULL
     AND COALESCE(v_reservation.total_price, 0) > 0
     AND v_reservation.deposit_amount < v_reservation.total_price THEN
    RETURN jsonb_build_object('ok', true, 'skipped', true,
      'reason', 'deposit_manual_payout',
      'detalle', 'Reserva con anticipo: el pago al proveedor lo hace el Admin por transferencia, no la liberacion automatica.');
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

COMMENT ON FUNCTION public.release_group_earnings_atomic(uuid, uuid) IS
  'Libera al proveedor sus ganancias al terminar el evento. sql/774 le agrego UNA salida temprana: las reservas con anticipo por transferencia (payment_provider=bank_transfer y deposit_amount < total_price) NO pasan por la liberacion automatica, porque a esas el Admin les paga por transferencia con comprobante. Se reconoce por payment_provider y no por payment_status, que cambia a fully_paid al cobrarse el efectivo. Para el resto de reservas el comportamiento es identico al previo.';

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 3 — POSTCONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $post$
DECLARE
  v_src text;
  v_f   record;
  v_faltan text;
BEGIN
  SELECT p.prosrc INTO v_src
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname='public' AND p.proname='release_group_earnings_atomic'
  LIMIT 1;

  -- 3.1 La salida temprana quedo dentro.
  IF position('deposit_manual_payout' IN v_src) = 0 THEN
    RAISE EXCEPTION 'Postcondicion 3.1: la exclusion de anticipos no quedo. Abortando.';
  END IF;

  -- 3.2 NO se perdio ninguna proteccion. Se enumeran TODAS las que se
  --     descubrieron al comparar contra produccion, para que una reescritura
  --     futura tampoco pueda tirarlas.
  SELECT string_agg(a.ancla, ', ') INTO v_faltan
  FROM (VALUES
      ('v_ya_anticipado_pending'),
      ('group_reservation_payments'),
      ('no_arrival_verification'),
      ('open_dispute_blocks_release'),
      ('half_released'),
      ('wallet_released_at'),
      ('total_price * 0.9'),
      ('unsupported_currency'),              -- guarda de moneda
      ('pending_usd'),                        -- anticipos en USD
      ('CASE v_currency')                     -- CASE explicito, sin ELSE a MXN
    ) AS a(ancla)
  WHERE position(a.ancla IN v_src) = 0;
  IF v_faltan IS NOT NULL THEN
    RAISE EXCEPTION 'Postcondicion 3.2: la reescritura PERDIO estas protecciones: %. Abortando.', v_faltan;
  END IF;

  -- 3.3 Firma, SECDEF y propietario intactos; una sola version.
  IF to_regprocedure('public.release_group_earnings_atomic(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION 'Postcondicion 3.3a: cambio la firma. Abortando.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname='public' AND p.proname='release_group_earnings_atomic'
       AND p.prosecdef AND pg_get_userbyid(p.proowner) = 'postgres'
  ) THEN
    RAISE EXCEPTION 'Postcondicion 3.3b: dejo de ser SECURITY DEFINER de postgres. Abortando.';
  END IF;
  IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
       WHERE n.nspname='public' AND p.proname='release_group_earnings_atomic') <> 1 THEN
    RAISE EXCEPTION 'Postcondicion 3.3c: hay mas de una version. Abortando.';
  END IF;

  -- 3.4 NINGUN DATO ECONOMICO CAMBIO: esto solo reemplaza codigo.
  SELECT * INTO v_f FROM _s774_foto;
  IF v_f.gw_pend     IS DISTINCT FROM (SELECT COALESCE(sum(pending_balance),0)       FROM public.group_wallets)
     OR v_f.gw_disp     IS DISTINCT FROM (SELECT COALESCE(sum(available_balance),0)     FROM public.group_wallets)
     OR v_f.gw_pend_usd IS DISTINCT FROM (SELECT COALESCE(sum(pending_balance_usd),0)   FROM public.group_wallets)
     OR v_f.gw_disp_usd IS DISTINCT FROM (SELECT COALESCE(sum(available_balance_usd),0) FROM public.group_wallets)
     OR v_f.n_movs      <> (SELECT count(*) FROM public.wallet_transactions)
     OR v_f.sum_movs    IS DISTINCT FROM (SELECT COALESCE(sum(amount),0) FROM public.wallet_transactions)
     OR v_f.n_released  <> (SELECT count(*) FROM public.reservations WHERE payout_status='released') THEN
    RAISE EXCEPTION 'Postcondicion 3.4: cambio algun dato economico. Abortando.';
  END IF;

  RAISE NOTICE 'sql/774 OK — salida temprana aplicada, 10 protecciones conservadas, sin mover dinero.';
END
$post$;

COMMIT;

-- ═══════════════════════════════════════════════════════════════════════════
-- DESPUES DE APLICAR
-- ═══════════════════════════════════════════════════════════════════════════
-- 1. Anotar el md5 nuevo:
--      SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
--       WHERE n.nspname='public' AND p.proname='release_group_earnings_atomic';
--
-- 2. Comprobar que las reservas normales no cambian de comportamiento:
--      SELECT count(*) FROM reservations
--       WHERE payment_status IN ('paid','fully_paid') AND payout_status='held';
--
-- 3. Correr sql/602 antes y despues, exigiendo el mismo numero de PASS.
-- ═══════════════════════════════════════════════════════════════════════════
