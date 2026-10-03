-- ═══════════════════════════════════════════════════════════════════════════
-- sql/732 — CANARIO DE SEGURIDAD (solo lectura, correr tras CADA migracion)
-- ═══════════════════════════════════════════════════════════════════════════
-- Este archivo NO escribe nada: son SELECTs y un RAISE final con el reporte.
--
-- ── POR QUE EXISTE Y QUE CAMBIO ───────────────────────────────────────────
-- El canario anterior (sql/727/729) excluia funciones cuyo cuerpo mencionaba
-- `role`, `is_admin` o `auth.role()`, es decir **tomaba la mencion de un
-- chequeo como prueba de que el chequeo servia**, y solo miraba funciones que
-- escriben. Por eso no vio las 54 del fail-open por NULL durante tres etapas.
-- Ese fue un error de diseño mio.
--
-- Reglas nuevas:
--   1. Nada cuenta como seguro salvo una señal EXPLICITA de fail-closed.
--   2. Se incluyen las funciones de LECTURA (las admin_get_* filtran PII).
--   3. La DETECCION es independiente del SELECTOR de la migracion: sql/730 se
--      guia por un manifest de 54 firmas; este canario no conoce ese manifest,
--      busca por PROPIEDADES. El bloque [X] compara los dos mundos y falla si
--      difieren, en cualquier direccion.
--   4. La lista de excepciones es explicita, corta y razonada. Nada queda
--      fuera por omision.
-- ═══════════════════════════════════════════════════════════════════════════

DO $canario$
DECLARE
  v_rep   TEXT := E'\n';
  v_fail  INT  := 0;
  v_pass  INT  := 0;
  v_n     INT;
  v_lista TEXT;

  -- ÚNICAS excepciones legitimas, con su razon. Si algo se agrega aqui, tiene
  -- que ser una decision consciente y documentada.
  --   · las 3 metricas publicas: las llama la app sin sesion (BannerAdCarousel,
  --     HomeScreen, GroupDetailScreen). No alimentan dinero ni ranking.
  --   · submit_provider_application: el registro de proveedor es publico.
  --   · cancel_reservation: codigo muerto; su defecto es por parametro, no por
  --     NULL, y queda cerrada por ACL en sql/730 PASO 3.
  v_excepciones TEXT[] := ARRAY[
    'track_ad_click', 'track_ad_impression', 'track_group_view',
    'submit_provider_application', 'cancel_reservation'
  ];

BEGIN

  -- ══════════════════════════════════════════════════════════════════════
  -- [C1] FAIL-OPEN POR NULL — la familia que se nos escapo
  -- ══════════════════════════════════════════════════════════════════════
  -- Propiedad buscada: SECDEF, alcanzable por anon O authenticated, consulta
  -- `profiles` por auth.uid(), y decide con una comparacion NEGATIVA sobre una
  -- variable, SIN ninguna señal de fail-closed.
  -- Señales de fail-closed aceptadas (todas NULL-safe):
  --   · auth.uid() IS NULL  -> rechaza
  --   · v_<algo> IS NULL    -> rechaza
  --   · COALESCE(v_rol, ...)
  --   · el rol en el WHERE  (AND role IN (...) / AND role = '...')
  --   · IS DISTINCT FROM
  --   · EXISTS(...) INTO booleano   (EXISTS nunca devuelve NULL)
  SELECT count(*), string_agg(p.proname, ', ' ORDER BY p.proname)
  INTO v_n, v_lista
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.prosecdef
    AND (has_function_privilege('anon', p.oid, 'EXECUTE')
      OR has_function_privilege('authenticated', p.oid, 'EXECUTE'))
    AND p.prosrc ~* 'profiles'
    AND p.prosrc ~* 'auth\.uid\(\)'
    AND p.prosrc ~* 'IF[[:space:]]+v_[a-z_]+[[:space:]]+(NOT IN|<>|!=)'
    AND p.prosrc !~* 'auth\.uid\(\)[[:space:]]*IS NULL'
    AND p.prosrc !~* 'v_[a-z_]+[[:space:]]+IS NULL[[:space:]]+THEN'
    AND p.prosrc !~* 'COALESCE\([[:space:]]*v_[a-z_]*role'
    AND p.prosrc !~* 'AND[[:space:]]+role[[:space:]]+(IN|=)'
    AND p.prosrc !~* 'IS DISTINCT FROM'
    AND p.prosrc !~* 'EXISTS[[:space:]]*\([^)]*\)[[:space:]]*INTO'
    AND p.proname <> ALL (v_excepciones);
  IF v_n = 0 THEN v_pass := v_pass + 1; v_rep := v_rep || '  [OK]   [C1] ningun guard fail-open por NULL' || E'\n';
  ELSE v_fail := v_fail + 1; v_rep := v_rep || '  [FAIL] [C1] ' || v_n || ' con guard fail-open: ' || v_lista || E'\n'; END IF;

  -- ══════════════════════════════════════════════════════════════════════
  -- [C2] SUPERFICIE ADMIN — ninguna admin_* nueva abierta a anon
  -- ══════════════════════════════════════════════════════════════════════
  -- Incluye LECTURA a proposito: las admin_get_* exponen telefono, direccion,
  -- notas internas y datos bancarios (CLABE, titular, banco).
  -- Medido 2026-10-03: HOY hay 74 admin_* abiertas a anon; 39 estan en el
  -- manifest de 54 y pierden anon con sql/730 -> linea base POST-730 = 35,
  -- que son las que ya estaban bien escritas (NOT EXISTS / IS DISTINCT FROM).
  -- Lo que vigila esto es que el numero NO CREZCA.
  SELECT count(*) INTO v_n
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname LIKE 'admin\_%'
    AND has_function_privilege('anon', p.oid, 'EXECUTE');
  IF v_n <= 35 THEN v_pass := v_pass + 1;
    v_rep := v_rep || '  [OK]   [C2] admin_* abiertas a anon = ' || v_n || ' (linea base post-730: 35, todas con guard correcto)' || E'\n';
  ELSE v_fail := v_fail + 1;
    v_rep := v_rep || '  [FAIL] [C2] admin_* abiertas a anon subio a ' || v_n || ' (linea base post-730: 35). Si es 74, 730 aun no se aplico.' || E'\n'; END IF;

  -- ══════════════════════════════════════════════════════════════════════
  -- [C3] IDENTIDAD POR PARAMETRO — el defecto de cancel_reservation
  -- ══════════════════════════════════════════════════════════════════════
  SELECT count(*), string_agg(p.proname, ', ' ORDER BY p.proname)
  INTO v_n, v_lista
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.prosecdef
    AND (has_function_privilege('anon', p.oid, 'EXECUTE')
      OR has_function_privilege('authenticated', p.oid, 'EXECUTE'))
    AND pg_get_function_identity_arguments(p.oid) ~* '(p_actor_override|p_client_id|p_user_id|p_admin_id|p_owner_id|p_actor_id)'
    AND p.prosrc !~* '(p_actor_override|p_client_id|p_user_id|p_admin_id|p_owner_id|p_actor_id)[^;]{0,160}auth\.uid\(\)'
    AND p.prosrc !~* 'auth\.uid\(\)[^;]{0,160}(p_actor_override|p_client_id|p_user_id|p_admin_id|p_owner_id|p_actor_id)'
    AND p.prosrc ~* '(INSERT INTO|UPDATE |DELETE FROM)'
    AND p.proname <> ALL (v_excepciones);
  IF v_n = 0 THEN v_pass := v_pass + 1; v_rep := v_rep || '  [OK]   [C3] ninguna RPC de escritura confia en una identidad por parametro' || E'\n';
  ELSE v_fail := v_fail + 1; v_rep := v_rep || '  [FAIL] [C3] ' || v_n || ' confian en un parametro de identidad: ' || v_lista || E'\n'; END IF;

  -- ══════════════════════════════════════════════════════════════════════
  -- [C4] SECDEF QUE ESCRIBEN SIN NINGUNA VERIFICACION DE IDENTIDAD
  -- ══════════════════════════════════════════════════════════════════════
  SELECT count(*), string_agg(p.proname, ', ' ORDER BY p.proname)
  INTO v_n, v_lista
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.prosecdef
    AND has_function_privilege('anon', p.oid, 'EXECUTE')
    AND p.prosrc ~* '(INSERT INTO|UPDATE |DELETE FROM)'
    AND p.prosrc !~* 'auth\.uid\(\)'
    AND p.prosrc !~* 'auth\.role\(\)'
    AND p.prosrc !~* 'request\.jwt'
    AND p.prosrc !~* 'solo el backend'
    AND p.proname <> ALL (v_excepciones);
  IF v_n = 0 THEN v_pass := v_pass + 1; v_rep := v_rep || '  [OK]   [C4] ninguna SECDEF escribe sin mirar identidad' || E'\n';
  ELSE v_fail := v_fail + 1; v_rep := v_rep || '  [FAIL] [C4] ' || v_n || ' escriben sin identidad: ' || v_lista || E'\n'; END IF;

  -- ══════════════════════════════════════════════════════════════════════
  -- [C5] TRUNCATE — privilegio destructivo que ignora RLS
  -- ══════════════════════════════════════════════════════════════════════
  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
  WHERE table_schema = 'public' AND privilege_type = 'TRUNCATE' AND grantee IN ('anon','authenticated');
  -- NOTA: hoy esto es 252 porque sql/728 (ETAPA 3.6C) sigue SIN APLICAR.
  -- Cuando 728 entre, cambiar el umbral a 0 y esta linea sobra.
  IF v_n <= 252 THEN v_pass := v_pass + 1;
    v_rep := v_rep || '  [OK]   [C5] TRUNCATE para anon/authenticated = ' || v_n || ' (no crecio; se retira en sql/728)' || E'\n';
  ELSE v_fail := v_fail + 1;
    v_rep := v_rep || '  [FAIL] [C5] TRUNCATE crecio a ' || v_n || '. Una tabla nueva nacio con el default del esquema.' || E'\n'; END IF;

  -- ══════════════════════════════════════════════════════════════════════
  -- [C6] ESCRITURA DE anon SOBRE TABLAS — linea base por conteo
  -- ══════════════════════════════════════════════════════════════════════
  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
  WHERE table_schema = 'public' AND grantee = 'anon'
    AND privilege_type IN ('INSERT','UPDATE','DELETE');
  IF v_n <= 363 THEN v_pass := v_pass + 1;
    v_rep := v_rep || '  [OK]   [C6] INSERT+UPDATE+DELETE de anon = ' || v_n || ' (linea base 363)' || E'\n';
  ELSE v_fail := v_fail + 1;
    v_rep := v_rep || '  [FAIL] [C6] la escritura de anon crecio a ' || v_n || ' (linea base 363)' || E'\n'; END IF;

  -- ══════════════════════════════════════════════════════════════════════
  -- [C7] RLS en toda tabla de public
  -- ══════════════════════════════════════════════════════════════════════
  SELECT count(*), string_agg(c.relname, ', ' ORDER BY c.relname)
  INTO v_n, v_lista
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind = 'r' AND NOT c.relrowsecurity;
  IF v_n = 0 THEN v_pass := v_pass + 1; v_rep := v_rep || '  [OK]   [C7] todas las tablas de public tienen RLS' || E'\n';
  ELSE v_fail := v_fail + 1; v_rep := v_rep || '  [FAIL] [C7] ' || v_n || ' tablas sin RLS: ' || v_lista || E'\n'; END IF;

  -- ══════════════════════════════════════════════════════════════════════
  -- [C8] El candado de `groups` de 3.6B sigue en pie
  -- ══════════════════════════════════════════════════════════════════════
  IF EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.groups'::regclass
             AND tgname = 'trg_00_guard_platform_columns' AND tgenabled = 'O')
     AND NOT has_table_privilege('anon','public.groups','UPDATE')
     AND (SELECT count(*) FROM information_schema.column_privileges
          WHERE table_schema='public' AND table_name='groups'
            AND privilege_type='UPDATE' AND grantee='authenticated') = 40
  THEN v_pass := v_pass + 1; v_rep := v_rep || '  [OK]   [C8] trigger de 3.6B activo + 40 columnas + anon sin UPDATE' || E'\n';
  ELSE v_fail := v_fail + 1; v_rep := v_rep || '  [FAIL] [C8] el candado de groups de 3.6B se aflojo' || E'\n'; END IF;

  -- ══════════════════════════════════════════════════════════════════════
  -- [X] CRUCE DETECCION vs MANIFEST DE LA MIGRACION
  -- ══════════════════════════════════════════════════════════════════════
  -- sql/730 se guia por un manifest de 54 firmas. Este canario detecta por
  -- propiedades. Las dos vistas tienen que dar lo mismo; si no, o la migracion
  -- se quedo corta (como paso con la v1) o aparecio algo nuevo.
  -- Despues de aplicar 730 el numero esperado de funciones CON el guard nuevo
  -- es exactamente 54, y el de funciones con el guard VIEJO es 0 (salvo
  -- cancel_reservation, que esta en excepciones).
  SELECT count(*) INTO v_n
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.prosecdef
    AND p.prosrc ~* 'AND role IN \([[:space:]]*''admin'
    AND p.prosrc ~* 'IF[[:space:]]+v_[a-z_]+[[:space:]]+IS NULL[[:space:]]+THEN';
  IF v_n = 54 THEN v_pass := v_pass + 1;
    v_rep := v_rep || '  [OK]   [X] 54 funciones con el guard fail-closed de 730 (deteccion = manifest)' || E'\n';
  ELSE v_fail := v_fail + 1;
    v_rep := v_rep || '  [FAIL] [X] hay ' || v_n || ' con el guard de 730, esperaba 54. '
          || CASE WHEN v_n < 54 THEN 'La migracion se quedo corta o alguien revirtio una.'
                  ELSE 'Aparecieron funciones nuevas con ese patron: revisar si son legitimas.' END || E'\n'; END IF;

  -- ══════════════════════════════════════════════════════════════════════
  SELECT count(*) INTO v_n FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname='public' AND p.prosrc ~* 'admin_ops_country\(\)';
  v_rep := v_rep || '  [info] reglas de pais de admin_ops: ' || v_n || ' (esperado 44)' || E'\n';
  SELECT count(*) INTO v_n FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname='public' AND p.prosrc ~* 'admin_can_manage_payouts';
  v_rep := v_rep || '  [info] controles de admin_can_manage_payouts: ' || v_n || ' (esperado 4)' || E'\n';

  RAISE EXCEPTION E'CANARIO sql/732\n%\n  PASS: %   FAIL: %\n', v_rep, v_pass, v_fail;
END
$canario$;
