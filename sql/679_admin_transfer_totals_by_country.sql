-- ============================================================================
-- 679 — Resumen de transferencias por país + anticipo visible en cada retiro
-- ============================================================================
-- Petición real (2026-09-23): "hacer transferencias a cada trabajador por
-- estado... México, esto es lo que tengo que depositar y se lo tengo que dar
-- a mi trabajador para que transfiera al grupo, para llevar un orden y que si
-- les doy mucho no me roben y no tenga pérdidas... dividido los tres países".
-- Y: "en cada transferencia me va a aparecer si ya le había dado un adelanto
-- al grupo como anticipo".
--
-- Vía de pago CONFIRMADA por el usuario: el grupo pide su retiro y el
-- trabajador transfiere ese retiro. Por eso el total accionable son los
-- `withdrawals` pendientes (+ propinas), NO los saldos por evento
-- (admin_get_pending_group_payments) — esa es la misma plata antes de que la
-- pidan, sumarla inflaría el número que se le entrega al trabajador.
--
-- IMPORTANTE sobre el anticipo: admin_register_group_payment(kind='advance')
-- YA debita el bucket del wallet del grupo. Por eso aquí el anticipo se
-- EXPONE como información y NUNCA se resta del monto del retiro — restarlo
-- otra vez sería pagarle de menos al grupo.
--
-- Todo lo de este archivo es de SOLO LECTURA: no se toca ninguna función que
-- mueva dinero (admin_complete_payout, admin_register_group_payment,
-- request_withdrawal quedan intactas).
-- ============================================================================

BEGIN;

-- ── 1. Resumen por país ─────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.admin_transfer_totals_by_country()
RETURNS TABLE(
  country_code       text,
  country            text,
  currency           text,
  retiros_count      integer,
  retiros_amount     numeric,
  propinas_count     integer,
  propinas_amount    numeric,
  total_a_transferir numeric,
  anticipos_30d      numeric,
  transferido_30d    numeric,
  is_muted           boolean
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_role        TEXT;
  v_can_payouts BOOLEAN;
  v_ops_country TEXT;
BEGIN
  SELECT p.role, COALESCE(p.admin_can_manage_payouts, true)
    INTO v_role, v_can_payouts
  FROM profiles p WHERE p.id = auth.uid();

  IF v_role NOT IN ('admin', 'admin_ops') THEN
    RAISE EXCEPTION 'Solo administradores';
  END IF;

  -- admin_ops sin permiso de dinero: no ve ningún total (la pestaña de Pagos
  -- ya viene bloqueada para él en la UI, esto es el candado del lado del servidor).
  IF v_role = 'admin_ops' AND NOT v_can_payouts THEN
    RETURN;
  END IF;

  v_ops_country := CASE WHEN v_role = 'admin_ops' THEN admin_ops_country() ELSE NULL END;

  RETURN QUERY
  WITH paises(cc, nombre, moneda) AS (
    VALUES ('MX', 'México',         'MXN'),
           ('US', 'Estados Unidos', 'USD'),
           ('CA', 'Canadá',         'CAD')
  )
  SELECT
    pa.cc,
    pa.nombre,
    pa.moneda,
    COALESCE(ret.n, 0)::integer,
    COALESCE(ret.monto, 0)::numeric,
    COALESCE(pro.n, 0)::integer,
    COALESCE(pro.monto, 0)::numeric,
    (COALESCE(ret.monto, 0) + COALESCE(pro.monto, 0))::numeric,
    COALESCE(ant.monto, 0)::numeric,
    COALESCE(hecho.monto, 0)::numeric,
    -- El mute nunca esconde dinero: solo se marca. Ocultar lo que se debe es
    -- justo lo que causaría las pérdidas que este resumen busca evitar.
    COALESCE(admin_is_country_muted(pa.nombre), false)
  FROM paises pa

  -- Retiros pendientes (lo que el trabajador tiene que transferir).
  -- El país se saca con una subconsulta escalar (LIMIT 1) y NO con un JOIN a
  -- `groups`: si un dueño llegara a tener 2 grupos, un JOIN multiplicaría la
  -- fila y contaría el mismo retiro dos veces — en dinero eso es pagar doble.
  LEFT JOIN LATERAL (
    SELECT count(*) AS n, SUM(w.amount) AS monto
    FROM withdrawals w
    JOIN profiles pr ON pr.id = w.user_id
    WHERE w.status IN ('pending', 'processing')
      AND country_code_of(COALESCE(
            (SELECT g.country FROM groups g WHERE g.owner_id = w.user_id ORDER BY g.created_at LIMIT 1),
            pr.country)) = pa.cc
  ) ret ON true

  -- Propinas pendientes — se exigen de la MISMA moneda del país para no
  -- mezclar monedas en un mismo total (regla del proyecto). Una fila con
  -- moneda distinta seguiría apareciendo en la lista de detalle de abajo,
  -- así que no se esconde nada.
  LEFT JOIN LATERAL (
    SELECT count(*) AS n, SUM(gp.amount) AS monto
    FROM group_gift_payout_requests gp
    JOIN groups g2 ON g2.id = gp.group_id
    WHERE gp.status = 'pending'
      AND country_code_of(g2.country) = pa.cc
      AND gp.currency_code = pa.moneda
  ) pro ON true

  -- Anticipos ya entregados (30 días) — informativo, NO se resta de nada
  LEFT JOIN LATERAL (
    SELECT SUM(grp.amount) AS monto
    FROM group_reservation_payments grp
    JOIN groups g3 ON g3.id = grp.group_id
    JOIN reservations r ON r.id = grp.reservation_id
    WHERE grp.kind = 'advance'
      AND grp.created_at >= now() - interval '30 days'
      AND country_code_of(g3.country) = pa.cc
      AND COALESCE(r.currency_code, 'MXN') = pa.moneda
  ) ant ON true

  -- Ya transferido (30 días) — para cuadrar contra lo que le diste al trabajador
  LEFT JOIN LATERAL (
    SELECT SUM(w2.amount) AS monto
    FROM withdrawals w2
    JOIN profiles pr2 ON pr2.id = w2.user_id
    WHERE w2.status = 'completed'
      AND COALESCE(w2.processed_at, w2.created_at) >= now() - interval '30 days'
      AND country_code_of(COALESCE(
            (SELECT g.country FROM groups g WHERE g.owner_id = w2.user_id ORDER BY g.created_at LIMIT 1),
            pr2.country)) = pa.cc
  ) hecho ON true

  WHERE v_ops_country IS NULL OR pa.cc = v_ops_country
  ORDER BY pa.cc;
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_transfer_totals_by_country() TO authenticated;
REVOKE EXECUTE ON FUNCTION public.admin_transfer_totals_by_country() FROM PUBLIC, anon;

-- ── 2. admin_withdrawals_queue: Canadá en CAD + anticipo visible ───────────
-- Cambia la forma del RETURNS TABLE (2 columnas nuevas), así que toca
-- DROP + CREATE. Los consumidores actuales (app y web) leen por nombre de
-- columna, así que las columnas nuevas no rompen nada existente.
DROP FUNCTION IF EXISTS public.admin_withdrawals_queue(integer);

CREATE FUNCTION public.admin_withdrawals_queue(p_limit integer DEFAULT 60)
RETURNS TABLE(
  id uuid, user_id uuid, owner_name text, owner_phone text, group_name text,
  country_code text, country text, state text, city text, currency text,
  expected_method text, amount numeric, status text,
  bank_clabe text, bank_name text, account_holder text,
  transfer_reference text, receipt_path text,
  created_at timestamp with time zone, processed_at timestamp with time zone,
  anticipos_total numeric, anticipos_ultimo_at timestamp with time zone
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
  SELECT
    w.id, w.user_id,
    p.full_name, p.phone,
    g.name,
    country_code_of(COALESCE(g.country, p.country)),
    COALESCE(g.country, p.country, 'México'),
    COALESCE(g.state,  p.state),
    COALESCE(g.city,   p.city),
    -- Canadá ya no cae a MXN (bug real corregido 2026-09-23)
    CASE country_code_of(COALESCE(g.country, p.country))
      WHEN 'US' THEN 'USD'
      WHEN 'CA' THEN 'CAD'
      ELSE 'MXN'
    END,
    CASE WHEN country_code_of(COALESCE(g.country, p.country)) = 'US' THEN 'stripe_ach' ELSE 'spei' END,
    w.amount, w.status,
    w.bank_clabe, w.bank_name, w.account_holder,
    w.transfer_reference, w.receipt_path,
    w.created_at, w.processed_at,
    -- Anticipos ya entregados a ESE grupo. Es solo aviso: el anticipo ya se
    -- descontó del wallet cuando se registró, restarlo aquí pagaría de menos.
    COALESCE(ant.total, 0)::numeric,
    ant.ultimo
  FROM withdrawals w
  JOIN profiles p ON p.id = w.user_id
  -- LATERAL con LIMIT 1 en vez de JOIN directo: con un JOIN, un dueño con 2
  -- grupos haría aparecer el MISMO retiro dos veces en la cola y el admin
  -- podría transferirlo dos veces. Hoy nadie tiene 2 grupos, pero esto lo
  -- deja inmune si llega a pasar.
  LEFT JOIN LATERAL (
    SELECT * FROM groups g0 WHERE g0.owner_id = w.user_id ORDER BY g0.created_at LIMIT 1
  ) g ON true
  LEFT JOIN LATERAL (
    SELECT SUM(grp.amount) AS total, MAX(grp.created_at) AS ultimo
    FROM group_reservation_payments grp
    WHERE grp.group_id = g.id AND grp.kind = 'advance'
  ) ant ON true
  WHERE (v_caller_role = 'admin' OR country_code_of(COALESCE(g.country, p.country)) = admin_ops_country())
    AND NOT admin_is_country_muted(COALESCE(g.country, p.country))
  ORDER BY (w.status IN ('pending','processing')) DESC, w.created_at DESC
  LIMIT p_limit;
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_withdrawals_queue(integer) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.admin_withdrawals_queue(integer) FROM PUBLIC, anon;

COMMIT;
