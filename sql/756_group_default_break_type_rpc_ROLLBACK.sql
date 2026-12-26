-- ═══════════════════════════════════════════════════════════════════════════
-- sql/756 ROLLBACK — retira la modalidad habitual de descansos
-- ═══════════════════════════════════════════════════════════════════════════
--
-- JAMAS se ejecuta salvo emergencia deliberada.
--
-- ORDEN OBLIGATORIO: primero la funcion que LEE la columna, luego la RPC que
-- la ESCRIBE, y la columna al final. Al reves, `group_default_break_type`
-- quedaria apuntando a una columna inexistente.
--
-- NO ejecutar si sql/757 esta aplicado: su trigger lee
-- `groups.default_break_type`. Primero el rollback de 757, luego este.
--
-- QUE SE PIERDE: las modalidades que los proveedores hubieran declarado.
-- Ninguna reserva ni cotizacion se altera: guardan su propia copia.

BEGIN;

-- Guarda: no dejar a 757 NI a 758 colgando de una columna que va a
-- desaparecer. Los dos triggers leen `groups.default_break_type`, asi que
-- retirarla antes de ellos los dejaria apuntando al vacio y cualquier UPDATE
-- sobre quotes o event_requests empezaria a fallar.
--
-- Tambien se comprueban las dos funciones que CONSULTAN los sellos: si siguen
-- leyendolos, retirar la columna las deja inconsistentes.
DO $gate$
DECLARE v_pendientes text[] := '{}';
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
    WHERE c.relname = 'quotes' AND t.tgname = 'trg_01_snapshot_quote_break_type'
      AND NOT t.tgisinternal
  ) THEN
    v_pendientes := array_append(v_pendientes, 'sql/757 (trigger en quotes)');
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
    WHERE c.relname = 'event_requests' AND t.tgname = 'trg_01_snapshot_request_break_type'
      AND NOT t.tgisinternal
  ) THEN
    v_pendientes := array_append(v_pendientes, 'sql/758 (trigger en event_requests)');
  END IF;

  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'quotes'
      AND column_name = 'break_type_offered_at'
  ) THEN
    v_pendientes := array_append(v_pendientes, 'sql/757 (columna en quotes)');
  END IF;

  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'event_requests'
      AND column_name = 'break_type_offered_at'
  ) THEN
    v_pendientes := array_append(v_pendientes, 'sql/758 (columna en event_requests)');
  END IF;

  IF array_length(v_pendientes, 1) > 0 THEN
    RAISE EXCEPTION
      'Hay migraciones que dependen de groups.default_break_type: %. El orden de retirada es 758 -> 757 -> 756. Abortando.',
      array_to_string(v_pendientes, ', ');
  END IF;
END $gate$;

-- ── 1. La deduccion por genero, tal como estaba antes de sql/756 ──────────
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

-- ── 2. La RPC independiente ───────────────────────────────────────────────
DROP FUNCTION IF EXISTS public.set_group_default_break_type(uuid, text);

-- ── 3. La columna, al final ───────────────────────────────────────────────
ALTER TABLE public.groups DROP CONSTRAINT IF EXISTS chk_groups_default_break_type;
ALTER TABLE public.groups DROP COLUMN IF EXISTS default_break_type;

DO $post$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'public' AND table_name = 'groups'
               AND column_name = 'default_break_type') THEN
    RAISE EXCEPTION 'default_break_type sigue existiendo. Abortando.';
  END IF;
  -- La funcion restaurada es la original: ya no menciona la columna.
  IF EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'public' AND p.proname = 'group_default_break_type'
               AND p.prosrc ~ 'default_break_type') THEN
    RAISE EXCEPTION 'group_default_break_type sigue leyendo la columna. Abortando.';
  END IF;
  -- Y el catalogo comercial nunca se toco: sigue con su firma de 6.
  IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'set_group_commercial_catalog') <> 1 THEN
    RAISE EXCEPTION 'set_group_commercial_catalog no quedo con 1 firma. Abortando.';
  END IF;
END $post$;

COMMIT;
