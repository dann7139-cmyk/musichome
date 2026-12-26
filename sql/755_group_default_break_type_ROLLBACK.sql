-- ═══════════════════════════════════════════════════════════════════════════
-- sql/755 ROLLBACK — deshace la modalidad habitual de descansos
-- ═══════════════════════════════════════════════════════════════════════════
--
-- JAMAS se ejecuta salvo emergencia deliberada.
--
-- QUE DESHACE
--   1. `group_default_break_type` vuelve a deducir SOLO por genero.
--   2. `set_group_commercial_catalog` vuelve a su firma de 6 parametros.
--   3. Se retira `groups.default_break_type` y su CHECK.
--
-- ORDEN OBLIGATORIO: primero la funcion que LEE la columna, luego la RPC que
-- la ESCRIBE, y la columna al final. Invertirlo deja una funcion apuntando a
-- una columna que ya no existe.
--
-- QUE SE PIERDE: las modalidades que los proveedores hubieran declarado. No
-- afecta a ninguna reserva ni cotizacion: esas guardan su propia copia en
-- `reservations.break_type` / `quotes.break_type` y esta migracion nunca las
-- toco.

BEGIN;

-- ── 1. La deduccion por genero, tal como estaba antes de sql/755 ──────────
CREATE OR REPLACE FUNCTION public.group_default_break_type(p_group_id uuid)
RETURNS text
LANGUAGE sql
STABLE
AS $fn$
  SELECT CASE
    WHEN public.genre_in_list(g.genre, ARRAY[
      'Comediante', 'Comida', 'Barra de mixología', 'Snacks y botanas', 'Café y postres',
      'Maestro de Ceremonias',
      'Renta de brincolines', 'Inflables acuáticos',
      'Renta de mesas', 'Renta de sillas',
      'Fotografía', 'Drones', 'Cabina 360', 'Cabina fotográfica',
      'Terraza'
    ]) THEN 'D'
    ELSE NULL
  END
  FROM public.groups g WHERE g.id = p_group_id;
$fn$;

-- ── 2. La RPC con sus 6 parametros originales ─────────────────────────────
DROP FUNCTION IF EXISTS public.set_group_commercial_catalog(
  uuid, numeric, numeric, numeric, integer, numeric, text);

CREATE FUNCTION public.set_group_commercial_catalog(
  p_group_id         uuid,
  p_min_hours        numeric,
  p_included_hours   numeric,
  p_extra_hour_price numeric,
  p_capacity_max     integer,
  p_price_from       numeric
)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO public
AS $fn$
DECLARE
  v_uid       UUID := auth.uid();
  v_role      TEXT;
  v_group     RECORD;
  v_permitido BOOLEAN;
  v_avisos    TEXT[] := '{}';
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_authenticated');
  END IF;

  SELECT g.id, g.owner_id, g.country INTO v_group
  FROM public.groups g WHERE g.id = p_group_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'group_not_found');
  END IF;

  SELECT p.role INTO v_role
  FROM public.profiles p
  WHERE p.id = v_uid
    AND p.role IN ('admin', 'admin_ops');

  v_permitido :=
       (v_group.owner_id = v_uid)
    OR (v_role = 'admin')
    OR (v_role = 'admin_ops'
        AND public.country_code_of(v_group.country) = public.admin_ops_country(v_uid));

  IF v_permitido IS NOT TRUE THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_allowed');
  END IF;

  IF p_min_hours IS NOT NULL AND (p_min_hours <= 0 OR p_min_hours > 24) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_min_hours');
  END IF;
  IF p_included_hours IS NOT NULL AND (p_included_hours <= 0 OR p_included_hours > 24) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_included_hours');
  END IF;
  IF p_extra_hour_price IS NOT NULL AND p_extra_hour_price < 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_extra_hour_price');
  END IF;
  IF p_capacity_max IS NOT NULL AND (p_capacity_max <= 0 OR p_capacity_max > 100000) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_capacity_max');
  END IF;
  IF p_price_from IS NOT NULL AND (p_price_from < 0 OR p_price_from > 10000000) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_price_from');
  END IF;

  UPDATE public.groups g
  SET min_hours        = p_min_hours,
      included_hours   = p_included_hours,
      extra_hour_price = p_extra_hour_price,
      capacity_max     = p_capacity_max,
      price_from       = p_price_from
  WHERE g.id = p_group_id;

  IF p_min_hours IS NOT NULL AND p_included_hours IS NOT NULL
     AND p_included_hours < p_min_hours THEN
    v_avisos := array_append(v_avisos, 'included_lt_min');
  END IF;
  IF p_price_from IS NOT NULL AND p_included_hours IS NULL THEN
    v_avisos := array_append(v_avisos, 'price_without_included_hours');
  END IF;

  RETURN jsonb_build_object(
    'ok',               true,
    'group_id',         p_group_id,
    'min_hours',        p_min_hours,
    'included_hours',   p_included_hours,
    'extra_hour_price', p_extra_hour_price,
    'capacity_max',     p_capacity_max,
    'price_from',       p_price_from,
    'avisos',           to_jsonb(v_avisos));
END;
$fn$;

REVOKE ALL ON FUNCTION public.set_group_commercial_catalog(
  uuid, numeric, numeric, numeric, integer, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_group_commercial_catalog(
  uuid, numeric, numeric, numeric, integer, numeric) TO authenticated, service_role;

-- ── 3. La columna, al final ───────────────────────────────────────────────
ALTER TABLE public.groups DROP CONSTRAINT IF EXISTS chk_groups_default_break_type;
ALTER TABLE public.groups DROP COLUMN IF EXISTS default_break_type;

-- Comprobacion minima: una sola firma, de 6, y la columna fuera.
DO $post$
DECLARE v_n int;
BEGIN
  SELECT count(*) INTO v_n FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'set_group_commercial_catalog';
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'set_group_commercial_catalog quedo con % firmas. Abortando.', v_n;
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'public' AND table_name = 'groups'
               AND column_name = 'default_break_type') THEN
    RAISE EXCEPTION 'default_break_type sigue existiendo. Abortando.';
  END IF;
END $post$;

COMMIT;
