-- ═══════════════════════════════════════════════════════════════════════════
-- sql/782 — LA COMISION DEL SERVIDOR DEJA DE TENER EL 20% EN DURO
-- ═══════════════════════════════════════════════════════════════════════════
--
-- CONTEXTO
--   La tasa bajo a 15% en `pricing_config` (MXN desde antes, USD el 2026-12-21).
--   `calculate_final_price` SI lee esa tabla y cotiza bien. Pero otras funciones
--   tenian `1.20` escrito a mano y nunca leyeron la tabla, asi que al bajar la
--   tasa quedaron desincronizadas con lo que se cotiza.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- EL DEFECTO, MEDIDO EN PRODUCCION (transaccion revertida)
-- ─────────────────────────────────────────────────────────────────────────────
--   Reserva creada como la crea client_accept_quote, que inserta SOLO
--   base_price y total_price y deja que los triggers rellenen el resto.
--   Con base 10,000 y total 11,500 (el 15%):
--
--     group_earnings           10000.00   correcto
--     platform_commission       1500.00   correcto
--     service_fee_amount        1916.67   MAL, debia ser 1500.00
--     client_available_balance  9583.33   MAL, debia ser 10000.00
--
--   Los dos errores son el mismo: 11,500 / 1.20 en vez de usar el neto real.
--   Consecuencias: el panel financiero lee `service_fee_amount` para "Tu
--   Comision", asi que REPORTABA 416.67 de mas por evento; y
--   `client_available_balance` es el saldo del cliente para horas extra, que
--   quedaba 416.67 CORTO.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LAS TRES FUNCIONES
-- ─────────────────────────────────────────────────────────────────────────────
--   1. set_reservation_financials (trigger BEFORE INSERT)
--      Deducia el neto invirtiendo el total. Ahora lo TOMA de group_earnings o
--      base_price, que es un dato, no algo que haya que adivinar. Solo si no
--      hay ninguno de los dos deduce, y entonces con la tasa REAL de la moneda.
--
--   2. calculate_commission (trigger BEFORE INSERT, corre ANTES que la otra)
--      Su `COALESCE(base_price, total/1.20)` era el que dejaba group_earnings
--      mal cuando base_price viene NULL. Misma correccion.
--
--   3. admin_propose_extra_hours
--      Aqui el 1.20 NO era un respaldo: era la cuenta principal. Las horas
--      extra se cobraban al 20% mientras el evento iba al 15%, dos tasas en una
--      misma contratacion. Ahora toma la tasa de la moneda de la reserva.
--
--   El respaldo de ultimo recurso es 0.15, no 0.20: si un dia falta la fila de
--   la moneda, mas vale cobrar de menos que de mas.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LO QUE NO SE TOCA
-- ─────────────────────────────────────────────────────────────────────────────
--   · _apply_confirmed_credit tambien tiene `COALESCE(base_price, total/1.20)`,
--     pero ahi base_price SIEMPRE viene de una reserva ya existente que paso
--     por los triggers de arriba, asi que el respaldo no se alcanza en el flujo
--     real. Queda anotado y sin cambiar para no tocar una funcion que mueve
--     carteras en el mismo archivo que corrige otra cosa.
--   · Las funciones de reporte (admin_finance_summary, admin_reports_dashboard,
--     group_performance_dashboard y demas) tambien tienen 1.20 como respaldo de
--     lectura. No deciden dinero, solo lo presentan; se revisan aparte.
--   · CAD sigue en 20% a proposito: el usuario pidio 15% para Mexico y Estados
--     Unidos, no para Canada.
--
-- APLICADO EN PRODUCCION EL 2026-12-21.
--   set_reservation_financials  md5 previo 3b66ebdd24ba6c73c91e1bb3564794cf
--                               md5 nuevo  b267a923216736202be395c8f571a3a0
--   calculate_commission        md5 previo aae27e71c8d0cb5489bb83bbac9ea703
--                               md5 nuevo  bc864f743f7716b6970cc3b3b76f51fc
--   admin_propose_extra_hours   md5 previo 0d8b063ef7536293315b37e4bf8e7b1a
--                               md5 nuevo  0f1a3f842e26f830aae77e7587648a67
--
-- PROBADO ANTES DE APLICAR, en transaccion revertida, con tres escenarios:
--   con base_price en MXN, sin base_price en MXN y sin base_price en USD.
--   Los tres devolvieron neto, comision, tarifa y saldo CUADRADOS al 15%.
--   Un cuarto caso en CAD confirmo que esa moneda sigue al 20%.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

SAVEPOINT s782_en_transaccion;
RELEASE SAVEPOINT s782_en_transaccion;

DO $pre$
DECLARE v_mal TEXT;
BEGIN
  IF to_regclass('public.pricing_config') IS NULL THEN
    RAISE EXCEPTION 'Precondicion: no existe pricing_config. Abortando.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.pricing_config WHERE currency_code = 'MXN') THEN
    RAISE EXCEPTION 'Precondicion: pricing_config no tiene fila de MXN. Abortando.';
  END IF;

  SELECT string_agg(x.proname || '=' || x.md5, ', ') INTO v_mal
    FROM (
      SELECT p.proname, md5(p.prosrc) AS md5
        FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public'
         AND p.proname IN ('set_reservation_financials','calculate_commission','admin_propose_extra_hours')
    ) x
   WHERE (x.proname, x.md5) NOT IN (
      ('set_reservation_financials','3b66ebdd24ba6c73c91e1bb3564794cf'),
      ('calculate_commission',      'aae27e71c8d0cb5489bb83bbac9ea703'),
      ('admin_propose_extra_hours', '0d8b063ef7536293315b37e4bf8e7b1a')
   );
  IF v_mal IS NOT NULL THEN
    RAISE EXCEPTION 'Precondicion: md5 inesperado en %. Alguien las cambio. Reauditar. Abortando.', v_mal;
  END IF;
END
$pre$;

-- ── 1. calculate_commission ─────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.calculate_commission()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER AS $fn$
DECLARE
  v_base NUMERIC;
  v_rate NUMERIC;
BEGIN
  -- base_price = precio neto del grupo (100%). Es el dato bueno.
  v_base := NULLIF(NEW.base_price, 0);

  IF v_base IS NULL THEN
    -- Ultimo recurso: deducirlo del total con la tasa REAL de la moneda.
    -- Antes habia 1.20 en duro, asi que al bajar la comision a 15% esta rama
    -- le dejaba al grupo 9,583.33 de 11,500 en vez de 10,000.
    SELECT pc.markup_rate INTO v_rate
      FROM public.pricing_config pc
     WHERE pc.currency_code = UPPER(COALESCE(NEW.currency_code, 'MXN'));
    v_base := ROUND(NEW.total_price / (1 + COALESCE(v_rate, 0.15)), 2);
  END IF;

  NEW.platform_commission := ROUND(NEW.total_price - v_base, 2);
  NEW.group_earnings      := v_base;
  RETURN NEW;
END;
$fn$;

-- ── 2. set_reservation_financials ───────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.set_reservation_financials()
RETURNS trigger LANGUAGE plpgsql AS $fn$
DECLARE
  v_fee      NUMERIC;
  v_earnings NUMERIC;
  v_rate     NUMERIC;
BEGIN
  -- El neto del grupo NO se adivina: lo trae base_price, y calculate_commission
  -- ya lo copio a group_earnings antes que este trigger. Invertir total_price
  -- con una tasa en duro era justo lo que rompia al bajar la comision.
  v_earnings := COALESCE(NULLIF(NEW.group_earnings, 0), NULLIF(NEW.base_price, 0));

  IF v_earnings IS NULL THEN
    SELECT pc.markup_rate INTO v_rate
      FROM public.pricing_config pc
     WHERE pc.currency_code = UPPER(COALESCE(NEW.currency_code, 'MXN'));
    v_earnings := ROUND(NEW.total_price / (1 + COALESCE(v_rate, 0.15)), 2);
  END IF;

  v_fee := ROUND(NEW.total_price - v_earnings, 2);

  IF NEW.service_fee_amount IS NULL THEN
    NEW.service_fee_amount := v_fee;
  END IF;
  IF NEW.platform_commission IS NULL OR NEW.platform_commission = 0 THEN
    NEW.platform_commission := NEW.service_fee_amount;
  END IF;
  IF NEW.group_earnings IS NULL OR NEW.group_earnings = 0 THEN
    NEW.group_earnings := v_earnings;
  END IF;
  -- Saldo del cliente para horas extra (= precio neto del grupo)
  IF NEW.client_available_balance IS NULL THEN
    NEW.client_available_balance := v_earnings;
  END IF;

  RETURN NEW;
END;
$fn$;

-- ── 3. admin_propose_extra_hours ────────────────────────────────────────────
-- Se parchea sobre su propio prosrc para no transcribir 2,651 caracteres de
-- validaciones de rol, pais y modo concierge que no tienen nada que ver.
DO $eh$
DECLARE
  v_src TEXT;
  v_new TEXT;
BEGIN
  SELECT p.prosrc INTO v_src FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'admin_propose_extra_hours';

  v_new := replace(v_src,
    E'  v_extra_id     UUID;\n',
    E'  v_extra_id     UUID;\n  v_rate         NUMERIC;\n');

  v_new := replace(v_new,
    E'  IF p_bundle_price_net IS NOT NULL AND p_bundle_price_net > 0 THEN\n    v_client_total := ROUND(p_bundle_price_net * 1.20, 2);',
    E'  -- sql/782. La tasa sale de pricing_config por la moneda de la reserva.\n'
 || E'  -- Antes habia 1.20 en duro y NO era un respaldo sino la cuenta principal:\n'
 || E'  -- las horas extra se cobraban al 20% mientras el evento iba al 15%.\n'
 || E'  SELECT pc.markup_rate INTO v_rate\n'
 || E'    FROM public.pricing_config pc\n'
 || E'   WHERE pc.currency_code = UPPER(COALESCE(v_res.currency_code, ''MXN''));\n'
 || E'  v_rate := COALESCE(v_rate, 0.15);\n\n'
 || E'  IF p_bundle_price_net IS NOT NULL AND p_bundle_price_net > 0 THEN\n'
 || E'    v_client_total := ROUND(p_bundle_price_net * (1 + v_rate), 2);');

  v_new := replace(v_new,
    E'    v_group_net := ROUND(v_client_total / 1.20);',
    E'    v_group_net := ROUND(v_client_total / (1 + v_rate));');

  IF v_new = v_src OR v_new ~ '1\.20' OR v_new NOT LIKE '%v_rate%' THEN
    RAISE EXCEPTION 'El parche de admin_propose_extra_hours no quedo. Abortando.';
  END IF;

  EXECUTE format(
    'CREATE OR REPLACE FUNCTION public.admin_propose_extra_hours('
    || 'p_reservation_id UUID, p_hours INTEGER, p_bundle_price_net NUMERIC DEFAULT NULL, p_notes TEXT DEFAULT NULL) '
    || 'RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER AS %L', v_new);
END
$eh$;

-- ── VERIFICACION ────────────────────────────────────────────────────────────
DO $post$
DECLARE v_src TEXT;
BEGIN
  FOR v_src IN
    SELECT p.prosrc FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname='public'
       AND p.proname IN ('set_reservation_financials','calculate_commission','admin_propose_extra_hours')
  LOOP
    IF v_src ~ '1\.20' THEN
      RAISE EXCEPTION 'Verificacion: quedo un 1.20 en duro. Abortando.';
    END IF;
    IF v_src NOT LIKE '%pricing_config%' THEN
      RAISE EXCEPTION 'Verificacion: alguna no lee pricing_config. Abortando.';
    END IF;
  END LOOP;

  -- admin_propose_extra_hours no puede haber perdido sus controles.
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname='admin_propose_extra_hours'
       AND p.prosrc LIKE '%not_admin%' AND p.prosrc LIKE '%concierge_mode%'
       AND p.prosecdef
  ) THEN
    RAISE EXCEPTION 'Verificacion: admin_propose_extra_hours perdio controles. Abortando.';
  END IF;

  RAISE NOTICE 'sql/782 OK.';
END
$post$;

COMMIT;
