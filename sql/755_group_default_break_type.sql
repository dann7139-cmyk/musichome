-- ═══════════════════════════════════════════════════════════════════════════
-- sql/755 — Modalidad HABITUAL de descansos por proveedor (Etapa A)
-- ═══════════════════════════════════════════════════════════════════════════
--
-- ╔═══════════════════════════════════════════════════════════════════════╗
-- ║  DESCARTADA — **NO EJECUTAR NUNCA**. Sustituida por sql/756.          ║
-- ║                                                                       ║
-- ║  POR QUE: extendia `set_group_commercial_catalog`, que REEMPLAZA sus   ║
-- ║  6 campos de golpe. Un proveedor que solo quisiera cambiar sus         ║
-- ║  descansos habria borrado su precio "desde", horas minimas, horas      ║
-- ║  incluidas, precio de hora extra y capacidad — porque NINGUNA pantalla ║
-- ║  lee esos 5 campos hoy y no habria podido reenviarlos.                 ║
-- ║                                                                       ║
-- ║  sql/756 usa una RPC independiente que escribe UNA columna y deja el   ║
-- ║  catalogo comercial intacto. Este archivo se conserva solo como        ║
-- ║  registro de la decision.                                             ║
-- ╚═══════════════════════════════════════════════════════════════════════╝
--
-- PROPOSITO (historico)
--   Que el proveedor declare UNA VEZ como trabaja sus descansos, para que el
--   cliente sepa cuanta musica recibe ANTES de contratar. Hoy no hay donde
--   guardarlo: `group_default_break_type()` lo DEDUCE del genero y devuelve
--   NULL para todos los musicos, asi que la modalidad solo se conoce el dia
--   del evento, cuando el grupo la elige en EventTimerScreen.
--
-- ── QUE **NO** CAMBIA (verificado antes de escribir esto) ─────────────────
--   · Las modalidades A, B y D: ni su duracion, ni su distribucion, ni su
--     reparto. `generateBreakSchedule` y `event_break_boundaries` NO se tocan.
--   · `reservations`, `quotes`, `event_requests`: ni una columna, ni un dato.
--   · Precios: `BREAK_SURCHARGE_FIXED` es A:0 B:0 D:0 — la modalidad no mueve
--     dinero, y esta migracion tampoco.
--   · El flujo de confirmacion del grupo al llegar al evento.
--   · La lista de generos de `group_default_break_type` se conserva LITERAL.
--
-- ── LA PROTECCION DE LAS CONTRATACIONES YA EXISTE, Y SE RESPETA ───────────
--   `reservations.break_type` es una COPIA, no una referencia:
--   `client_accept_quote` hace `v_break_type := group_default_break_type(...)`
--   y la ESCRIBE en la fila de la reserva. Por eso, si manana el grupo cambia
--   su preferencia, ninguna reserva ya creada se altera: su valor esta
--   guardado en su propia fila.
--
--   Esta migracion NO introduce ninguna lectura en vivo de la preferencia
--   desde una reserva existente, y NO actualiza ninguna reserva. La
--   postcondicion 6 lo DEMUESTRA comparando una huella tomada antes.
--
-- ── POR QUE LA RPC Y NO UN UPDATE DIRECTO ────────────────────────────────
--   `authenticated` tiene UPDATE sobre 40 de las 98 columnas de `groups`
--   (sql/726 lo bajo de 98 a 40 como endurecimiento). Las 5 del catalogo
--   comercial NO estan entre ellas: se escriben solo por
--   `set_group_commercial_catalog`, que es SECURITY DEFINER y valida permisos.
--
--   `default_break_type` entra por la MISMA puerta y NO se le concede UPDATE
--   directo. Asi la app no recupera superficie de escritura sobre `groups`,
--   que es justo lo que cerro la ronda 3.6B.
--   SELECT no hace falta concederlo: en `groups` es a nivel de TABLA, asi que
--   una columna nueva es legible automaticamente (98 de 98 columnas lo son).
--
-- ── POSTGREST: POR QUE **DROP + CREATE** Y NO `CREATE OR REPLACE` ────────
--   `CREATE OR REPLACE FUNCTION set_group_commercial_catalog(... , p_default_
--   break_type text DEFAULT NULL)` NO reemplaza nada: la firma es distinta,
--   asi que CREA UNA SEGUNDA funcion y deja viva la de 6 parametros.
--   PostgREST resuelve por el CONJUNTO DE NOMBRES del JSON, de modo que un
--   cuerpo con 6 claves seguiria llamando a la VIEJA — sin error, sin aviso, y
--   sin guardar la preferencia. Dos cuerpos divergentes que mantener.
--
--   Un DEFAULT, por si solo, NO garantiza compatibilidad.
--
--   Se puede hacer DROP sin romper a nadie porque **ninguna pantalla llama a
--   esta RPC hoy** (verificado: cero ocurrencias de
--   `set_group_commercial_catalog` en `src/`). Queda UNA sola firma, de 7
--   parametros, y cero ambiguedad.
--
--   El DROP borra los GRANT: hay que volver a concederlos. Lo hace el PASO 3.
--
-- ── REEMPLAZO COMPLETO: LA TRAMPA DE ESTA RPC ────────────────────────────
--   La funcion REEMPLAZA los 5 campos del catalogo (asi "vaciar" es mandar
--   NULL). El parametro nuevo se comporta IGUAL por coherencia, y eso tiene
--   una consecuencia que la pantalla debe respetar: **quien llame a esta RPC
--   tiene que mandar SIEMPRE los 7 valores**, o borrara los que omita.
--   No se usa el truco de "ausente != nulo" de sql/752: ahi existia porque
--   habia apps instaladas llamando a la RPC; aqui no hay ninguna.
--
-- REQUISITOS
--   sql/720 y sql/722 aplicados (lo estan): las 5 columnas del catalogo y la
--   version vigente de la RPC.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 0 — FOTO PARA DEMOSTRAR QUE NADA SE ALTERA
-- ═══════════════════════════════════════════════════════════════════════════
CREATE TEMP TABLE _antes_755 ON COMMIT DROP AS
SELECT
  (SELECT count(*) FROM public.reservations)                        AS n_reservas,
  (SELECT count(*) FROM public.quotes)                              AS n_quotes,
  (SELECT count(*) FROM public.groups)                              AS n_grupos,
  (SELECT md5(coalesce(string_agg(
      r.id::text || coalesce(r.break_type, '-') || coalesce(r.music_minutes::text, '-'),
      '|' ORDER BY r.id), 'vacio'))
     FROM public.reservations r)                                    AS huella_reservas,
  (SELECT md5(coalesce(string_agg(
      q.id::text || coalesce(q.break_type, '-'), '|' ORDER BY q.id), 'vacio'))
     FROM public.quotes q)                                          AS huella_quotes,
  (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'event_break_boundaries') AS md5_boundaries;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 1 — LA COLUMNA
-- ═══════════════════════════════════════════════════════════════════════════
-- NULLABLE y SIN DEFAULT: `NULL` significa "este proveedor no lo ha
-- declarado", que es el estado de los 17 grupos que existen hoy y el que hace
-- que `group_default_break_type` siga comportandose exactamente como ahora.
-- `ADD COLUMN` asi no reescribe la tabla.
ALTER TABLE public.groups
  ADD COLUMN IF NOT EXISTS default_break_type text;

-- Mismos valores que el CHECK de `quotes`/`reservations`, y misma convencion
-- de nombre que los CHECK del catalogo comercial (chk_groups_*).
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
  'Modalidad HABITUAL de descansos que declara el proveedor: A (15 min por '
  'hora entre tandas), B (un solo descanso de 15 min) o D (corrido). NULL = no '
  'declarada, y entonces group_default_break_type() la deduce del genero como '
  'siempre. Es una PREFERENCIA PARA CONTRATACIONES FUTURAS: las reservas ya '
  'creadas guardan su propia copia en reservations.break_type y cambiar esto '
  'no las altera. No se concede UPDATE directo a authenticated a proposito: se '
  'escribe solo por set_group_commercial_catalog (sql/755).';


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 2 — PERMISOS: DELIBERADAMENTE NINGUNO NUEVO
-- ═══════════════════════════════════════════════════════════════════════════
-- No hay GRANT aqui, y es intencional:
--   · UPDATE: no se concede. La columna se escribe solo por la RPC SECDEF,
--     igual que las otras 5 del catalogo. Conceder UPDATE directo reabriria
--     parte de lo que cerro sql/726.
--   · SELECT: no hace falta. En `groups` es un grant de TABLA para
--     authenticated, asi que la columna nueva ya es legible.
-- La postcondicion 3 comprueba las dos cosas.


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 3 — LA RPC DEL CATALOGO, CON UNA SOLA FIRMA
-- ═══════════════════════════════════════════════════════════════════════════
-- DROP de la firma de 6 y CREATE de la de 7, en ESTA transaccion. Ver la nota
-- de PostgREST del encabezado. Cero llamadores hoy, asi que no rompe nada.
DROP FUNCTION IF EXISTS public.set_group_commercial_catalog(
  uuid, numeric, numeric, numeric, integer, numeric);

CREATE FUNCTION public.set_group_commercial_catalog(
  p_group_id          uuid,
  p_min_hours         numeric,
  p_included_hours    numeric,
  p_extra_hour_price  numeric,
  p_capacity_max      integer,
  p_price_from        numeric,
  p_default_break_type text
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

  -- El rol se lee con LISTA BLANCA: solo los dos roles administrativos que esta
  -- autorizacion usa de verdad. Si el usuario no tiene fila en `profiles`, o su
  -- `role` es NULL, o su rol no es administrativo, `v_role` queda NULL y por
  -- construccion no puede autorizar nada.
  SELECT p.role INTO v_role
  FROM public.profiles p
  WHERE p.id = v_uid
    AND p.role IN ('admin', 'admin_ops');

  -- Autorizacion POSITIVA: una de las tres condiciones tiene que cumplirse
  -- expresamente. La regla legitima es la misma de siempre — dueño del grupo,
  -- admin global, o admin_ops SOLO en su pais — y el chequeo de dueño sigue
  -- siendo independiente de `profiles`.
  v_permitido :=
       (v_group.owner_id = v_uid)
    OR (v_role = 'admin')
    OR (v_role = 'admin_ops'
        AND public.country_code_of(v_group.country) = public.admin_ops_country(v_uid));

  -- `IS NOT TRUE` en vez de `NOT (...)`: con tres términos que pueden ser NULL,
  -- `NOT (false OR NULL OR NULL)` evalua a NULL y un IF sobre NULL NO ENTRA.
  IF v_permitido IS NOT TRUE THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_allowed');
  END IF;

  -- Validaciones explicitas: mismos limites que los CHECK, pero con un error
  -- que la app puede mostrar en vez de un 23514 crudo.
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
  -- price_from es un precio "desde", no una cotizacion: 0 no tiene sentido como
  -- gancho comercial pero tampoco hay razon para prohibirlo; solo se acota.
  IF p_price_from IS NOT NULL AND (p_price_from < 0 OR p_price_from > 10000000) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_price_from');
  END IF;
  -- sql/755 — la modalidad: los mismos 3 valores que el CHECK de la columna y
  -- que los de `quotes`/`reservations`. NULL es legitimo: "no la declaro".
  IF p_default_break_type IS NOT NULL
     AND p_default_break_type NOT IN ('A', 'B', 'D') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_default_break_type');
  END IF;

  -- Reemplazo completo de los 6 campos: asi "vaciar" un dato es simplemente
  -- mandarlo en NULL, que es un valor legitimo del catalogo. Quien llame tiene
  -- que mandar SIEMPRE los 7 parametros (ver el encabezado).
  UPDATE public.groups g
  SET min_hours          = p_min_hours,
      included_hours     = p_included_hours,
      extra_hour_price   = p_extra_hour_price,
      capacity_max       = p_capacity_max,
      price_from         = p_price_from,
      default_break_type = p_default_break_type
  WHERE g.id = p_group_id;

  -- Avisos NO bloqueantes (ver el encabezado de 720).
  IF p_min_hours IS NOT NULL AND p_included_hours IS NOT NULL
     AND p_included_hours < p_min_hours THEN
    v_avisos := array_append(v_avisos, 'included_lt_min');
  END IF;
  -- Un "desde" sin decir cuantas horas incluye es lo que hace que el cliente
  -- crea que ese precio le alcanza para todo su evento.
  IF p_price_from IS NOT NULL AND p_included_hours IS NULL THEN
    v_avisos := array_append(v_avisos, 'price_without_included_hours');
  END IF;

  RETURN jsonb_build_object(
    'ok',                 true,
    'group_id',           p_group_id,
    'min_hours',          p_min_hours,
    'included_hours',     p_included_hours,
    'extra_hour_price',   p_extra_hour_price,
    'capacity_max',       p_capacity_max,
    'price_from',         p_price_from,
    'default_break_type', p_default_break_type,
    'avisos',             to_jsonb(v_avisos));
END;
$fn$;

-- El DROP se llevo los GRANT: se reponen igual que los tenia.
REVOKE ALL ON FUNCTION public.set_group_commercial_catalog(
  uuid, numeric, numeric, numeric, integer, numeric, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_group_commercial_catalog(
  uuid, numeric, numeric, numeric, integer, numeric, text) TO authenticated, service_role;

COMMENT ON FUNCTION public.set_group_commercial_catalog(
  uuid, numeric, numeric, numeric, integer, numeric, text) IS
  'Catalogo comercial del proveedor + su modalidad habitual de descansos. '
  'Permiso: dueño del grupo, admin, o admin_ops en su pais. REEMPLAZA los 6 '
  'campos: quien llama manda SIEMPRE los 7 parametros o borra lo que omita. '
  'sql/755: una sola firma a proposito — un parametro con DEFAULT habria creado '
  'una segunda funcion y PostgREST habria seguido llamando a la vieja.';


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 4 — LA DEDUCCION POR GENERO SE CONSERVA COMO RESPALDO
-- ═══════════════════════════════════════════════════════════════════════════
-- Misma firma (uuid -> text), misma volatilidad, misma lista de generos
-- LITERAL. Lo unico que cambia: si el proveedor declaro su modalidad, esa
-- gana; si no (NULL), se deduce exactamente como hasta hoy.
--
-- Por que importa que la lista no cambie: es la que hace que comida, renta,
-- fotografia, comediante, MC y terraza reciban 'D' al aceptar una cotizacion,
-- y por tanto que a esas categorias NO se les abra el modal de descansos.
-- Añadir 'Sonido / Iluminacion' a esa lista es la Etapa E, no esta.
CREATE OR REPLACE FUNCTION public.group_default_break_type(p_group_id uuid)
RETURNS text
LANGUAGE sql
STABLE
AS $fn$
  SELECT COALESCE(
    -- sql/755: lo que el proveedor declaro, si lo declaro.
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
-- PASO 5 — POSTCONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $post$
DECLARE
  v_n     int;
  v_antes RECORD;
  v_txt   text;
BEGIN
  SELECT * INTO v_antes FROM _antes_755;

  -- 1. La columna: text, nullable, sin default.
  SELECT count(*) INTO v_n FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'groups'
    AND column_name = 'default_break_type'
    AND data_type = 'text' AND is_nullable = 'YES' AND column_default IS NULL;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'default_break_type no quedo como text nullable sin default. Abortando.';
  END IF;

  -- 2. Ningun grupo recibio una modalidad inventada.
  SELECT count(*) INTO v_n FROM public.groups WHERE default_break_type IS NOT NULL;
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% grupos recibieron una modalidad que nadie declaro. Abortando.', v_n;
  END IF;

  -- 3. Permisos: SELECT si (por tabla), UPDATE directo NO.
  IF NOT has_column_privilege('authenticated', 'public.groups', 'default_break_type', 'SELECT') THEN
    RAISE EXCEPTION 'authenticated no puede LEER default_break_type. Abortando.';
  END IF;
  IF has_column_privilege('authenticated', 'public.groups', 'default_break_type', 'UPDATE') THEN
    RAISE EXCEPTION 'authenticated puede ESCRIBIR default_break_type directo: eso reabre sql/726. Abortando.';
  END IF;

  -- 4. UNA sola firma de la RPC (lo que evita la ambiguedad de PostgREST).
  SELECT count(*) INTO v_n FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'set_group_commercial_catalog';
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'set_group_commercial_catalog quedo con % firmas; tiene que haber exactamente 1. Abortando.', v_n;
  END IF;

  -- 5. La RPC conserva SECDEF, search_path y permisos; anon sigue fuera.
  SELECT count(*) INTO v_n FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'set_group_commercial_catalog'
    AND p.prosecdef AND p.provolatile = 'v'
    AND p.proconfig @> ARRAY['search_path=public']
    AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
    AND has_function_privilege('authenticated', p.oid, 'EXECUTE');
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'La RPC no quedo SECDEF/VOLATILE/search_path/permisos como estaba. Abortando.';
  END IF;

  -- 6. LAS CONTRATACIONES NO SE TOCARON. Es el requisito duro de esta etapa.
  IF (SELECT count(*) FROM public.reservations) <> v_antes.n_reservas
     OR (SELECT count(*) FROM public.quotes)    <> v_antes.n_quotes
     OR (SELECT count(*) FROM public.groups)    <> v_antes.n_grupos THEN
    RAISE EXCEPTION 'Cambio el numero de reservas, cotizaciones o grupos. Abortando.';
  END IF;
  SELECT md5(coalesce(string_agg(
      r.id::text || coalesce(r.break_type, '-') || coalesce(r.music_minutes::text, '-'),
      '|' ORDER BY r.id), 'vacio'))
  INTO v_txt FROM public.reservations r;
  IF v_txt IS DISTINCT FROM v_antes.huella_reservas THEN
    RAISE EXCEPTION 'Se altero el break_type o music_minutes de alguna reserva. Abortando.';
  END IF;
  SELECT md5(coalesce(string_agg(
      q.id::text || coalesce(q.break_type, '-'), '|' ORDER BY q.id), 'vacio'))
  INTO v_txt FROM public.quotes q;
  IF v_txt IS DISTINCT FROM v_antes.huella_quotes THEN
    RAISE EXCEPTION 'Se altero el break_type de alguna cotizacion. Abortando.';
  END IF;

  -- 7. Las modalidades siguen intactas: `event_break_boundaries` sin un byte
  --    de cambio. Es la fuente de verdad del reparto de descansos.
  SELECT md5(prosrc) INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'event_break_boundaries';
  IF v_txt IS DISTINCT FROM v_antes.md5_boundaries THEN
    RAISE EXCEPTION 'event_break_boundaries cambio. Las modalidades NO se tocan. Abortando.';
  END IF;

  -- 8. El respaldo por genero sigue funcionando para quien no declaro nada:
  --    ningun grupo tiene preferencia (postcondicion 2), asi que toda la
  --    categoria de servicio continuo debe seguir devolviendo 'D'.
  SELECT count(*) INTO v_n FROM public.groups g
  WHERE public.genre_in_list(g.genre, ARRAY['Comida', 'Fotografía', 'Terraza',
          'Comediante', 'Maestro de Ceremonias', 'Renta de mesas'])
    AND public.group_default_break_type(g.id) IS DISTINCT FROM 'D';
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% grupos de servicio continuo dejaron de recibir D. Abortando.', v_n;
  END IF;

  RAISE NOTICE 'sql/755 OK — default_break_type nullable sin default; RPC con UNA firma de 7 parametros; deduccion por genero conservada; % reservas y % cotizaciones intactas.',
    v_antes.n_reservas, v_antes.n_quotes;
END;
$post$;

COMMIT;
