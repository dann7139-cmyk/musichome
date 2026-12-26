-- ROLLBACK de 679_admin_transfer_totals_by_country.sql
-- Restaura admin_withdrawals_queue a su forma anterior (sin columnas de
-- anticipo y con el bug de Canadá→MXN) y elimina el resumen por país.

BEGIN;

DROP FUNCTION IF EXISTS public.admin_transfer_totals_by_country();
DROP FUNCTION IF EXISTS public.admin_withdrawals_queue(integer);

CREATE FUNCTION public.admin_withdrawals_queue(p_limit integer DEFAULT 60)
RETURNS TABLE(
  id uuid, user_id uuid, owner_name text, owner_phone text, group_name text,
  country_code text, country text, state text, city text, currency text,
  expected_method text, amount numeric, status text,
  bank_clabe text, bank_name text, account_holder text,
  transfer_reference text, receipt_path text,
  created_at timestamp with time zone, processed_at timestamp with time zone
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
    CASE WHEN country_code_of(COALESCE(g.country, p.country)) = 'US' THEN 'USD' ELSE 'MXN' END,
    CASE WHEN country_code_of(COALESCE(g.country, p.country)) = 'US' THEN 'stripe_ach' ELSE 'spei' END,
    w.amount, w.status,
    w.bank_clabe, w.bank_name, w.account_holder,
    w.transfer_reference, w.receipt_path,
    w.created_at, w.processed_at
  FROM withdrawals w
  JOIN profiles p ON p.id = w.user_id
  LEFT JOIN groups g ON g.owner_id = w.user_id
  WHERE (v_caller_role = 'admin' OR country_code_of(COALESCE(g.country, p.country)) = admin_ops_country())
    AND NOT admin_is_country_muted(COALESCE(g.country, p.country))
  ORDER BY (w.status IN ('pending','processing')) DESC, w.created_at DESC
  LIMIT p_limit;
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_withdrawals_queue(integer) TO authenticated;

COMMIT;
