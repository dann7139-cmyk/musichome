-- ============================================================================
-- 683 — Piso de ganancia por hora ("que me queden $250 libres por hora")
-- ============================================================================
-- Peticion real (2026-09-24): "Yo quiero ganar aunque sea $250 por hora libres.
-- O sea, si contrate tres horas, pues ya la aplicacion que lo calcule... Lo de
-- Stripe tambien. Para que a mi me queden libres."
--
-- EL PROBLEMA (con numeros reales del usuario): en una tocada de $3,000 por 3
-- horas el markup del 20% deja $600 brutos, pero Stripe se lleva $154 y quedan
-- $446 — o sea $149 por hora. El senor que consigue tocadas en su colonia se
-- lleva $200/hora EN EFECTIVO, sin terminal. Daricefy gana menos que el
-- haciendo muchisimo mas (cobro, MSI, garantia, contracargos, transferencias).
--
-- LA REGLA: la comision es el MAYOR entre
--    (a) el 20% de siempre, y
--    (b) lo necesario para que, YA DESCONTADO STRIPE, queden $250 limpios por
--        cada hora contratada,
-- y sobre todo eso un TECHO de 35% para que el cliente nunca vea un markup
-- absurdo en tocadas muy baratas.
--
-- QUE NO CAMBIA (verificado con pruebas):
--   * Todo evento con precio de grupo >= $5,027 (a 3h) sigue EXACTAMENTE en 20%.
--     Los grupos reales de hoy cotizan $9,000-$15,000: no se mueve ni un peso.
--   * El markup nunca baja de 20% ni sube de 35%, en ningun caso.
--   * El grupo sigue recibiendo el 100% de su precio neto. Esto solo cambia lo
--     que se le carga ENCIMA al cliente, nunca lo que cobra el grupo.
--
-- EL PISO ES OPT-IN, Y ESO ES A PROPOSITO
-- `p_duration_hours` es un parametro NUEVO con DEFAULT NULL. Sin el, la funcion
-- se comporta byte por byte como hoy (20% puro). Esto NO es por comodidad: hay
-- codigo en produccion que invierte el markup dividiendo entre 1.20 para
-- recuperar el neto del grupo —
--     * admin_propose_extra_hours:             ROUND(v_client_total / 1.20)
--     * admin_get_concierge_live_reservations: ROUND(overtime_Xh_price / 1.20)
--     * ExtraHoursScreen / QuoteDetailScreen (JS): overtime_Xh_price / 1.20
-- Un MAX() NO se puede invertir dividiendo. Si el piso se aplicara a las horas
-- extra, esas inversiones devolverian un neto equivocado y se le pagaria mal al
-- grupo. Por eso las horas extra, los paquetes y todo lo invertible siguen en
-- 20% puro: solo la cotizacion principal pasa las horas.
--
-- La formula de Stripe NO es estimada: esta verificada contra el estado de
-- cuenta real del usuario — un cargo de MXN 30.00 pago MXN 4.73, y
-- (30 * 0.036 + 3) * 1.16 = 4.7328.
--
-- Espejo exacto de calcQuotePricing() en src/utils/calculations.ts (el grupo
-- cotiza desde JS escribiendo quotes.total_amount directo, sin pasar por el
-- servidor, asi que las dos implementaciones TIENEN que dar el mismo numero).
-- ============================================================================

BEGIN;

-- == 1. Costo real de Stripe por pais ========================================
CREATE TABLE IF NOT EXISTS public.pricing_config (
  currency_code    text PRIMARY KEY,
  stripe_pct       numeric(6,5)  NOT NULL,
  stripe_fixed     numeric(10,2) NOT NULL,
  stripe_tax       numeric(6,5)  NOT NULL DEFAULT 0,
  hourly_floor_net numeric(10,2) NOT NULL DEFAULT 0,
  markup_rate      numeric(6,5)  NOT NULL DEFAULT 0.20,
  max_markup_rate  numeric(6,5)  NOT NULL DEFAULT 0.35,
  updated_at       timestamptz   NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.pricing_config IS
  'Numeros del modelo de precio, en datos y no en codigo, para mover el piso sin migracion. OJO: src/utils/calculations.ts tiene los mismos valores en duro porque el grupo cotiza desde JS — si cambias algo aqui, cambialo alla tambien.';

INSERT INTO public.pricing_config
  (currency_code, stripe_pct, stripe_fixed, stripe_tax, hourly_floor_net, markup_rate, max_markup_rate)
VALUES
  -- Verificado contra el estado de cuenta: $30.00 -> $4.73 de comision
  ('MXN', 0.036, 3.00, 0.16, 250.00, 0.20, 0.35),
  -- Piso en 0 = 20% puro, sin cambios. No se inventa una cifra para una moneda
  -- que el usuario no ha decidido.
  ('USD', 0.029, 0.30, 0.00,   0.00, 0.20, 0.35),
  ('CAD', 0.029, 0.30, 0.00,   0.00, 0.20, 0.35)
ON CONFLICT (currency_code) DO NOTHING;

ALTER TABLE public.pricing_config ENABLE ROW LEVEL SECURITY;

-- Cualquiera autenticado puede LEERLA (la app necesita los numeros para la
-- vista previa); nadie puede escribirla desde la app — solo service_role.
DROP POLICY IF EXISTS pricing_config_read ON public.pricing_config;
CREATE POLICY pricing_config_read ON public.pricing_config
  FOR SELECT TO authenticated USING (true);

-- anon no la necesita (las pantallas de cotizacion estan detras de login) y la
-- estructura de comisiones no tiene por que ser publica. RLS ya lo bloqueaba
-- por falta de politica, pero se quita tambien el privilegio de tabla.
REVOKE ALL ON public.pricing_config FROM anon;
REVOKE INSERT, UPDATE, DELETE ON public.pricing_config FROM authenticated;
GRANT SELECT ON public.pricing_config TO authenticated;

-- == 2. Lo que se lleva Stripe de un cobro ===================================
CREATE OR REPLACE FUNCTION public.stripe_cost(p_total numeric, p_currency text DEFAULT 'MXN')
RETURNS numeric
LANGUAGE sql STABLE SET search_path = public
AS $fn$
  SELECT ROUND((p_total * c.stripe_pct + c.stripe_fixed) * (1 + c.stripe_tax), 2)
  FROM public.pricing_config c
  WHERE c.currency_code = COALESCE(p_currency, 'MXN');
$fn$;

COMMENT ON FUNCTION public.stripe_cost(numeric, text) IS
  'Costo real de Stripe, verificado: $30.00 MXN -> $4.73. No es estimacion.';

-- == 3. calculate_final_price con el piso opt-in =============================
-- Se agregan DOS parametros al final, ambos con default. Ninguna llamada
-- existente cambia de comportamiento.
--
-- OJO, ESTE DROP NO ES OPCIONAL: en Postgres, CREATE OR REPLACE con una firma
-- distinta NO reemplaza — crea una SEGUNDA sobrecarga. Quedarian conviviendo
-- calculate_final_price(numeric,boolean,text,text) y la de 6 parametros, y
-- entonces la llamada de siempre `calculate_final_price(1000)` encajaria en las
-- DOS: Postgres tira "function calculate_final_price(numeric) is not unique" y
-- se cae TODA cotizacion de la app. Exactamente el problema que sql/510 ya
-- habia arreglado una vez (por eso se llama "..._unique"). Se tiran todas las
-- sobrecargas primero, con el mismo patron defensivo de aquel archivo.
DO $drop$
DECLARE r RECORD;
BEGIN
  FOR r IN
    SELECT oid::regprocedure AS sig
    FROM pg_proc
    WHERE proname = 'calculate_final_price'
      AND pronamespace = 'public'::regnamespace
  LOOP
    EXECUTE format('DROP FUNCTION %s', r.sig);
    RAISE NOTICE '[683] Eliminada sobrecarga previa: %', r.sig;
  END LOOP;
END $drop$;

CREATE FUNCTION public.calculate_final_price(
  p_base_price     numeric,
  p_is_express     boolean DEFAULT false,
  p_state          text    DEFAULT NULL::text,
  p_city           text    DEFAULT NULL::text,
  p_duration_hours numeric DEFAULT NULL,
  p_currency       text    DEFAULT 'MXN'
)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $fn$
DECLARE
  v_cfg         RECORD;
  v_k           NUMERIC;   -- % de Stripe con impuesto
  v_f           NUMERIC;   -- cuota fija de Stripe con impuesto
  v_c20         NUMERIC;   -- el markup de siempre
  v_objetivo    NUMERIC;   -- lo que se quiere limpio
  v_piso        NUMERIC;   -- comision minima para lograrlo
  v_techo       NUMERIC;
  v_deseada     NUMERIC;
  v_commission  NUMERIC(12,2);
  v_final       NUMERIC(12,2);
  v_stripe      NUMERIC(12,2);
  v_neto        NUMERIC(12,2);
  v_horas       NUMERIC;
BEGIN
  IF p_base_price IS NULL OR p_base_price < 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_base_price');
  END IF;

  SELECT * INTO v_cfg FROM public.pricing_config
  WHERE currency_code = COALESCE(p_currency, 'MXN');
  IF NOT FOUND THEN
    SELECT * INTO v_cfg FROM public.pricing_config WHERE currency_code = 'MXN';
  END IF;

  v_k   := v_cfg.stripe_pct   * (1 + v_cfg.stripe_tax);
  v_f   := v_cfg.stripe_fixed * (1 + v_cfg.stripe_tax);
  v_c20 := ROUND(p_base_price * v_cfg.markup_rate, 2);

  -- Sin horas -> sin piso -> exactamente el comportamiento de siempre.
  v_horas    := CASE WHEN COALESCE(p_duration_hours, 0) > 0 THEN p_duration_hours ELSE 0 END;
  v_objetivo := v_cfg.hourly_floor_net * v_horas;

  IF v_objetivo > 0 THEN
    -- neto = C - k*(base + C) - f   ==>   C = (objetivo + k*base + f) / (1 - k)
    v_piso := ROUND((v_objetivo + v_k * p_base_price + v_f) / (1 - v_k), 2);
  ELSE
    v_piso := 0;
  END IF;

  -- El piso sube; el techo recorta. El 20% siempre cabe bajo el techo, asi que
  -- esto jamas puede dejar la comision por debajo de lo que se cobra hoy.
  v_techo      := ROUND(p_base_price * v_cfg.max_markup_rate, 2);
  v_deseada    := GREATEST(v_c20, v_piso);
  v_commission := LEAST(v_deseada, GREATEST(v_techo, v_c20));

  v_final  := p_base_price + v_commission;
  v_stripe := public.stripe_cost(v_final, COALESCE(p_currency, 'MXN'));
  v_neto   := v_commission - v_stripe;

  RETURN jsonb_build_object(
    'ok',                true,
    'base_price',        p_base_price,
    'commission_rate',   ROUND(CASE WHEN p_base_price > 0
                                    THEN v_commission / p_base_price * 100
                                    ELSE v_cfg.markup_rate * 100 END, 2),
    'commission_amount', v_commission,
    'final_price',       v_final,
    'group_earnings',    p_base_price,
    'multiplier',        1.0,
    'is_express',        COALESCE(p_is_express, false),
    -- Campos nuevos (nadie los leia antes, asi que no rompen nada)
    'stripe_fee',        v_stripe,
    'net_to_platform',   v_neto,
    'net_per_hour',      CASE WHEN v_horas > 0 THEN ROUND(v_neto / v_horas, 2) ELSE NULL END,
    'floor_applied',     v_commission > v_c20,
    'capped_by_max',     v_deseada > v_commission,
    'duration_hours',    NULLIF(v_horas, 0)
  );
END;
$fn$;

GRANT EXECUTE ON FUNCTION public.calculate_final_price(numeric, boolean, text, text, numeric, text) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.calculate_final_price(numeric, boolean, text, text, numeric, text) FROM PUBLIC, anon;

COMMIT;
