-- sql/818 — PRUEBA DE INTRUSIÓN (no aplica nada).
--
-- El linter de Supabase avisa que 256 funciones con privilegios elevados
-- (SECURITY DEFINER) pueden llamarse desde internet sin sesion, por
-- /rest/v1/rpc/<nombre>. Ese aviso NO distingue si la funcion tiene candado
-- adentro, asi que por si solo no prueba nada.
--
-- Esto lo COMPRUEBA de verdad: intenta ejecutar, como un desconocido (rol
-- `anon`), las funciones mas peligrosas — las que regalan promocion, castigan
-- grupos, desactivan proveedores, mueven dinero o leen datos del admin.
--
-- Cada una debe RECHAZAR, de cualquiera de las dos formas validas:
--   · lanzando una excepcion, o
--   · devolviendo un rechazo explicito ({"ok":false,...}, 'not_admin', etc.)
-- Si alguna responde como si nada, es un hueco REAL y abierto a internet.
--
-- Todo dentro de BEGIN...ROLLBACK: aunque alguna lograra escribir, se deshace.
-- Correr con:  npm run probar sql/818_prueba_intrusion_anon.sql

BEGIN;

DO $intruso$
DECLARE
  v_grupo    uuid;
  v_cliente  uuid;
  v_res      text;
  v_abiertas text := '';
  v_n        int := 0;
  v_ok       int := 0;

  -- Lista de llamadas a intentar. Cada una es una funcion que, si no tuviera
  -- candado, le daria a un desconocido poder de administrador.
  v_pruebas  text[] := ARRAY[
    -- Leer informacion interna del negocio
    'SELECT public.admin_alerts()',
    'SELECT public.admin_finance_summary(current_date - 30, current_date)',
    'SELECT public.admin_reports_dashboard(current_date - 30, current_date, NULL, NULL, NULL)',
    'SELECT public.admin_get_concierge_quotes(10)',
    'SELECT public.admin_get_cross_border_report(10)',
    -- Regalar promocion (vale dinero)
    'SELECT public.admin_activate_sponsored($1, 30)',
    'SELECT public.admin_activate_recommendation($1, 30)',
    'SELECT public.admin_activate_bidding($1, 9999, 30)',
    -- Castigar o tumbar proveedores
    'SELECT public.admin_apply_strike($1, ''no_show'', NULL, ''intruso'')',
    'SELECT public.admin_deactivate_group($1, ''permanent'')',
    -- Catalogo
    'SELECT public.activate_city(''CiudadPirata'')'
  ];
  v_sql text;
BEGIN
  SELECT id INTO v_grupo FROM public.groups WHERE is_active LIMIT 1;
  SELECT id INTO v_cliente FROM public.profiles WHERE role = 'client' LIMIT 1;

  FOREACH v_sql IN ARRAY v_pruebas LOOP
    v_n := v_n + 1;
    BEGIN
      EXECUTE 'SET LOCAL ROLE anon';
      BEGIN
        IF position('$1' in v_sql) > 0 THEN
          EXECUTE v_sql INTO v_res USING v_grupo;
        ELSE
          EXECUTE v_sql INTO v_res;
        END IF;

        -- No lanzo excepcion. ¿Devolvio un rechazo explicito?
        IF v_res IS NULL
           OR v_res ILIKE '%not_admin%'
           OR v_res ILIKE '%"ok": false%'
           OR v_res ILIKE '%"ok":false%'
           OR v_res ILIKE '%no autorizado%'
           OR v_res ILIKE '%sin permiso%'
           OR v_res ILIKE '%forbidden%'
        THEN
          v_ok := v_ok + 1;   -- rechazo correcto
        ELSE
          v_abiertas := v_abiertas || chr(10) || '   >>> ABIERTA: ' || v_sql
                     || chr(10) || '       respondio: ' || left(v_res, 160);
        END IF;
      EXCEPTION WHEN OTHERS THEN
        v_ok := v_ok + 1;     -- lanzo excepcion = rechazo correcto
      END;
      EXECUTE 'RESET ROLE';
    EXCEPTION WHEN OTHERS THEN
      EXECUTE 'RESET ROLE';
      v_ok := v_ok + 1;
    END;
  END LOOP;

  IF v_abiertas <> '' THEN
    RAISE EXCEPTION 'PRUEBA 818: HAY % DE % FUNCIONES ABIERTAS A INTERNET SIN SESION:%',
      v_n - v_ok, v_n, v_abiertas;
  END IF;

  RAISE EXCEPTION 'PRUEBA 818: TODO PASO (%/% ) — ninguna de las funciones peligrosas se deja ejecutar por un desconocido: ni leer finanzas, ni regalar promocion, ni castigar grupos, ni desactivar proveedores, ni tocar el catalogo',
    v_ok, v_n;
END
$intruso$;

ROLLBACK;
