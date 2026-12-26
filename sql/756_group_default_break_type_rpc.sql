-- ═══════════════════════════════════════════════════════════════════════════
-- sql/756 — Modalidad habitual de descansos: columna + RPC INDEPENDIENTE
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR. Entregada para autorizacion.
--
-- SUSTITUYE A sql/755, que quedo DESCARTADO. La diferencia: 755 extendia
-- `set_group_commercial_catalog`, que REEMPLAZA sus 6 campos de golpe — asi
-- que un proveedor que solo quisiera cambiar sus descansos habria borrado su
-- precio "desde", sus horas minimas, sus horas incluidas, su precio de hora
-- extra y su capacidad si la pantalla no los reenviaba. Y NINGUNA pantalla los
-- lee hoy. Esta version no puede hacer eso: escribe UNA columna.
--
-- ── QUE HACE ──────────────────────────────────────────────────────────────
--   1. `groups.default_break_type text NULL` + CHECK.
--   2. `set_group_default_break_type(uuid, text)`: una RPC nueva que escribe
--      SOLO esa columna.
--   3. `group_default_break_type` pasa a preferir lo declarado y, si no hay
--      nada, deduce por genero EXACTAMENTE como hoy.
--
-- ── QUE **NO** TOCA ───────────────────────────────────────────────────────
--   · `set_group_commercial_catalog`: ni su cuerpo ni su firma. La
--     postcondicion 5 lo comprueba con su md5
--     (02f6a9e86bcd7d79886c037078cfbc6d, 4265 bytes).
--   · `reservations`, `quotes`, `event_requests`: ni una fila.
--   · `event_break_boundaries` y las modalidades A/B/D: intactas
--     (md5 c2706c6a3ed1e3d679f4495061b77fe2).
--   · `admin_respond_quote`, `client_accept_quote`: nada. Eso es sql/757.
--   · Precios y pagos: la modalidad no mueve dinero
--     (BREAK_SURCHARGE_FIXED es A:0 B:0 D:0).
--
-- ── PERMISOS: NINGUN GRANT DE UPDATE, A PROPOSITO ─────────────────────────
--   `authenticated` tiene UPDATE sobre 40 de las 98 columnas de `groups`
--   (sql/726 lo bajo de 98 a 40 como endurecimiento). La columna nueva NO
--   entra: se escribe solo por esta RPC, que es SECURITY DEFINER y valida
--   permisos. Conceder UPDATE directo reabriria parte de la ronda 3.6B.
--   SELECT no hace falta concederlo: en `groups` es un grant de TABLA.
--
-- ── EL ORDEN IMPORTA ──────────────────────────────────────────────────────
--   La columna va ANTES de la funcion que la lee. Al reves, el CREATE OR
--   REPLACE de `group_default_break_type` fallaria por columna inexistente.
--
-- REQUISITO: sql/720 y sql/722 aplicados (lo estan).
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 0 — FOTO Y COMPUERTA DE VERSION
-- ═══════════════════════════════════════════════════════════════════════════
-- Si en produccion alguna de estas funciones ya no es la que audite, esta
-- migracion esta escrita contra una version vieja y NO debe aplicarse.
DO $gate$
DECLARE v_md5 text;
BEGIN
  SELECT md5(prosrc) INTO v_md5 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'group_default_break_type';
  IF v_md5 IS DISTINCT FROM 'd63186b8ea963986584019a6282b76b0' THEN
    RAISE EXCEPTION 'group_default_break_type no es la version auditada (md5=%). Abortando.', v_md5;
  END IF;

  SELECT md5(prosrc) INTO v_md5 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'set_group_commercial_catalog';
  IF v_md5 IS DISTINCT FROM '02f6a9e86bcd7d79886c037078cfbc6d' THEN
    RAISE EXCEPTION 'set_group_commercial_catalog cambio desde la auditoria (md5=%). Abortando.', v_md5;
  END IF;
END $gate$;

CREATE TEMP TABLE _antes_756 ON COMMIT DROP AS
SELECT
  (SELECT count(*) FROM public.reservations) AS n_reservas,
  (SELECT count(*) FROM public.quotes)       AS n_quotes,
  (SELECT count(*) FROM public.groups)       AS n_grupos,
  (SELECT md5(coalesce(string_agg(
      r.id::text || coalesce(r.break_type, '-'), '|' ORDER BY r.id), 'vacio'))
     FROM public.reservations r)             AS huella_reservas,
  (SELECT md5(coalesce(string_agg(
      q.id::text || coalesce(q.break_type, '-'), '|' ORDER BY q.id), 'vacio'))
     FROM public.quotes q)                   AS huella_quotes,
  (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'set_group_commercial_catalog') AS md5_catalogo,
  (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'event_break_boundaries')       AS md5_boundaries,
  (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'client_accept_quote')          AS md5_accept;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 1 — LA COLUMNA
-- ═══════════════════════════════════════════════════════════════════════════
-- NULLABLE y SIN DEFAULT: NULL = "no declarada", que es el estado de los 17
-- grupos de hoy y lo que hace que la deduccion por genero siga igual.
ALTER TABLE public.groups
  ADD COLUMN IF NOT EXISTS default_break_type text;

DO $chk$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint con JOIN pg_class c ON c.oid = con.conrelid
    WHERE c.relname = 'groups' AND con.conname = 'chk_groups_default_break_type'
  ) THEN
    ALTER TABLE public.groups
      ADD CONSTRAINT chk_groups_default_break_type
      CHECK (default_break_type IS NULL OR default_break_type IN ('A', 'B', 'D'));
  END IF;
END $chk$;

COMMENT ON COLUMN public.groups.default_break_type IS
  'Modalidad HABITUAL de descansos declarada por el proveedor: A, B o D. '
  'NULL = no declarada; entonces group_default_break_type() la deduce del '
  'genero como siempre. Es una PREFERENCIA PARA CONTRATACIONES FUTURAS: las '
  'reservas guardan su copia en reservations.break_type y cambiar esto no las '
  'altera. Se escribe SOLO por set_group_default_break_type (sql/756); a '
  'authenticated no se le concede UPDATE directo.';


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 2 — LA RPC INDEPENDIENTE
-- ═══════════════════════════════════════════════════════════════════════════
-- Escribe UNA columna. No puede borrar nada comercial porque no las menciona.
CREATE OR REPLACE FUNCTION public.set_group_default_break_type(
  p_group_id   uuid,
  p_break_type text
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
  v_cat       TEXT;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_authenticated');
  END IF;

  SELECT g.id, g.owner_id, g.country INTO v_group
  FROM public.groups g WHERE g.id = p_group_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'group_not_found');
  END IF;

  -- Rol con LISTA BLANCA, igual que set_group_commercial_catalog: si el
  -- usuario no tiene fila en `profiles`, o su role es NULL, o no es
  -- administrativo, v_role queda NULL y no puede autorizar nada.
  SELECT p.role INTO v_role
  FROM public.profiles p
  WHERE p.id = v_uid
    AND p.role IN ('admin', 'admin_ops');

  -- Autorizacion POSITIVA, la misma regla de siempre: dueño del grupo, admin
  -- global, o admin_ops SOLO en su pais. El chequeo de dueño no depende de
  -- `profiles`, para que un dueño legitimo administre su grupo aunque su
  -- perfil no exista.
  v_permitido :=
       (v_group.owner_id = v_uid)
    OR (v_role = 'admin')
    OR (v_role = 'admin_ops'
        AND public.country_code_of(v_group.country) = public.admin_ops_country(v_uid));

  -- `IS NOT TRUE` y no `NOT (...)`: con tres terminos que pueden ser NULL,
  -- `NOT (false OR NULL OR NULL)` da NULL y un IF sobre NULL NO ENTRA, o sea
  -- que el rechazo se saltaria. Es la leccion de la ronda 3.6.
  IF v_permitido IS NOT TRUE THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_allowed');
  END IF;

  -- Los mismos 3 valores del CHECK de la columna y de quotes/reservations.
  -- NULL es legitimo y significa "retiro mi preferencia".
  IF p_break_type IS NOT NULL AND p_break_type NOT IN ('A', 'B', 'D') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_break_type');
  END IF;

  -- La categoria tiene que admitir descansos por tandas. Se usa
  -- `group_category_key`, que YA existe y es el espejo SQL de
  -- categoryKeyForGenre — no se reimplementa el mapeo de generos.
  --
  -- Los 4 valores son el espejo de BREAK_CAPABLE_CATEGORIES (JS). No hay un
  -- conjunto almacenado en SQL, asi que es un espejo CONSCIENTE: si uno de los
  -- dos cambia, hay que cambiar el otro. Quedan fuera a proposito:
  --   · luzSonido  -> es equipo, no actuacion: no descansa por tandas.
  --   · comediante y mc -> trabajan corrido (sql/622).
  --   · comida, renta, fotografos, terraza -> servicio continuo.
  v_cat := public.group_category_key(p_group_id);
  IF p_break_type IS NOT NULL
     AND (v_cat IS NULL OR v_cat NOT IN ('grupo', 'solista', 'dj', 'espectaculo')) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'category_has_no_breaks',
      'categoria', v_cat);
  END IF;

  -- UNA sola columna. Ni precios, ni capacidad, ni horas: no se mencionan.
  UPDATE public.groups g
  SET default_break_type = p_break_type
  WHERE g.id = p_group_id;

  RETURN jsonb_build_object(
    'ok',                 true,
    'group_id',           p_group_id,
    'default_break_type', p_break_type,
    'categoria',          v_cat);
END;
$fn$;

REVOKE ALL ON FUNCTION public.set_group_default_break_type(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_group_default_break_type(uuid, text)
  TO authenticated, service_role;

COMMENT ON FUNCTION public.set_group_default_break_type(uuid, text) IS
  'Declara la modalidad habitual de descansos de un proveedor. Escribe SOLO '
  'groups.default_break_type. Permiso: dueño, admin, o admin_ops en su pais. '
  'NULL retira la preferencia. Rechaza categorias de servicio continuo. '
  'sql/756: deliberadamente separada de set_group_commercial_catalog, que '
  'reemplaza sus 6 campos de golpe y habria borrado datos comerciales.';


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 3 — LA DEDUCCION POR GENERO, CONSERVADA COMO RESPALDO
-- ═══════════════════════════════════════════════════════════════════════════
-- Misma firma, misma volatilidad (STABLE), misma lista de generos LITERAL.
-- Lo unico nuevo: si el proveedor declaro algo, eso gana.
--
-- Por que la lista no puede cambiar: es la que hace que comida, renta,
-- fotografia, comediante, MC y terraza reciban 'D' al aceptar una cotizacion,
-- y por tanto que a esas categorias NO se les abra el modal de descansos el
-- dia del evento. Añadir 'Sonido / Iluminacion' es otra etapa.
CREATE OR REPLACE FUNCTION public.group_default_break_type(p_group_id uuid)
RETURNS text
LANGUAGE sql
STABLE
AS $fn$
  SELECT COALESCE(
    -- sql/756: lo declarado por el proveedor, si lo declaro.
    g.default_break_type,
    -- Y si no, la deduccion por genero de siempre, sin un solo cambio.
    CASE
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
  )
  FROM public.groups g WHERE g.id = p_group_id;
$fn$;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 4 — POSTCONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $post$
DECLARE
  v_n     int;
  v_antes RECORD;
  v_txt   text;
BEGIN
  SELECT * INTO v_antes FROM _antes_756;

  -- 1. La columna: text, nullable, sin default.
  SELECT count(*) INTO v_n FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'groups'
    AND column_name = 'default_break_type'
    AND data_type = 'text' AND is_nullable = 'YES' AND column_default IS NULL;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'default_break_type no quedo como text nullable sin default. Abortando.';
  END IF;

  -- 2. Ningun grupo recibio una modalidad que nadie declaro.
  SELECT count(*) INTO v_n FROM public.groups WHERE default_break_type IS NOT NULL;
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% grupos recibieron una modalidad inventada. Abortando.', v_n;
  END IF;

  -- 3. Permisos: SELECT si, UPDATE directo NO.
  IF NOT has_column_privilege('authenticated', 'public.groups', 'default_break_type', 'SELECT') THEN
    RAISE EXCEPTION 'authenticated no puede LEER default_break_type. Abortando.';
  END IF;
  IF has_column_privilege('authenticated', 'public.groups', 'default_break_type', 'UPDATE') THEN
    RAISE EXCEPTION 'authenticated puede ESCRIBIR default_break_type directo: reabre sql/726. Abortando.';
  END IF;

  -- 4. La RPC nueva: UNA firma, SECDEF, search_path, anon fuera.
  SELECT count(*) INTO v_n FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'set_group_default_break_type';
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'set_group_default_break_type quedo con % firmas; debe haber 1. Abortando.', v_n;
  END IF;
  SELECT count(*) INTO v_n FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'set_group_default_break_type'
    AND p.prosecdef AND p.provolatile = 'v'
    AND p.proconfig @> ARRAY['search_path=public']
    AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
    AND has_function_privilege('authenticated', p.oid, 'EXECUTE');
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'set_group_default_break_type no quedo SECDEF/search_path/permisos. Abortando.';
  END IF;
  -- Y no escribe nada mas que su columna.
  SELECT p.prosrc INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'set_group_default_break_type';
  IF v_txt ~* '(min_hours|included_hours|extra_hour_price|capacity_max|price_from)' THEN
    RAISE EXCEPTION 'La RPC nueva menciona campos comerciales. Abortando.';
  END IF;
  IF v_txt ~* '(INSERT[[:space:]]+INTO|DELETE[[:space:]]+FROM|TRUNCATE)' THEN
    RAISE EXCEPTION 'La RPC nueva inserta o borra. Abortando.';
  END IF;

  -- 5. set_group_commercial_catalog INTACTA: mismo md5 y UNA firma de 6.
  SELECT md5(prosrc) INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'set_group_commercial_catalog';
  IF v_txt IS DISTINCT FROM v_antes.md5_catalogo THEN
    RAISE EXCEPTION 'set_group_commercial_catalog cambio. Debia quedar intacta. Abortando.';
  END IF;
  SELECT count(*) INTO v_n FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'set_group_commercial_catalog';
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'set_group_commercial_catalog quedo con % firmas. Abortando.', v_n;
  END IF;

  -- 6. Las contrataciones no se tocaron.
  IF (SELECT count(*) FROM public.reservations) <> v_antes.n_reservas
     OR (SELECT count(*) FROM public.quotes)    <> v_antes.n_quotes
     OR (SELECT count(*) FROM public.groups)    <> v_antes.n_grupos THEN
    RAISE EXCEPTION 'Cambio el numero de reservas, cotizaciones o grupos. Abortando.';
  END IF;
  SELECT md5(coalesce(string_agg(r.id::text || coalesce(r.break_type, '-'), '|' ORDER BY r.id), 'vacio'))
  INTO v_txt FROM public.reservations r;
  IF v_txt IS DISTINCT FROM v_antes.huella_reservas THEN
    RAISE EXCEPTION 'Se altero el break_type de alguna reserva. Abortando.';
  END IF;
  SELECT md5(coalesce(string_agg(q.id::text || coalesce(q.break_type, '-'), '|' ORDER BY q.id), 'vacio'))
  INTO v_txt FROM public.quotes q;
  IF v_txt IS DISTINCT FROM v_antes.huella_quotes THEN
    RAISE EXCEPTION 'Se altero el break_type de alguna cotizacion. Abortando.';
  END IF;

  -- 7. Modalidades y aceptacion de cotizaciones, sin tocar.
  SELECT md5(prosrc) INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'event_break_boundaries';
  IF v_txt IS DISTINCT FROM v_antes.md5_boundaries THEN
    RAISE EXCEPTION 'event_break_boundaries cambio. Las modalidades NO se tocan. Abortando.';
  END IF;
  SELECT md5(prosrc) INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'client_accept_quote';
  IF v_txt IS DISTINCT FROM v_antes.md5_accept THEN
    RAISE EXCEPTION 'client_accept_quote cambio. Eso es sql/757, no esta migracion. Abortando.';
  END IF;

  -- 8. El respaldo por genero sigue dando 'D' al servicio continuo. Ningun
  --    grupo declaro preferencia (postcondicion 2), asi que todos caen al
  --    CASE de siempre.
  SELECT count(*) INTO v_n FROM public.groups g
  WHERE public.genre_in_list(g.genre, ARRAY['Comida', 'Fotografía', 'Terraza',
          'Comediante', 'Maestro de Ceremonias', 'Renta de mesas'])
    AND public.group_default_break_type(g.id) IS DISTINCT FROM 'D';
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% grupos de servicio continuo dejaron de recibir D. Abortando.', v_n;
  END IF;

  RAISE NOTICE 'sql/756 OK — columna nullable, RPC independiente de 1 columna, catalogo comercial intacto, % reservas y % cotizaciones sin tocar.',
    v_antes.n_reservas, v_antes.n_quotes;
END;
$post$;

COMMIT;
