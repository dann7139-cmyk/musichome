-- sql/821 + 822 + 823 — Piezas para poder ocultar el correo ajeno sin romper
-- la app. Ver sql/824 para el cierre y el porque completo.
--
-- my_profile()       -> tu propio perfil COMPLETO (tu correo incluido).
--                       Lo usan las 3 pantallas que leian su propio perfil
--                       con select('*'), que es justo lo que se rompe al
--                       quitar el permiso de una columna.
-- admin_list_users() -> la lista de usuarios CON correo, solo para
--                       admin/admin_ops. La usa el panel de la web.
--
-- sql/823 corrigio el tipo de created_at (es `timestamp` SIN zona, no
-- timestamptz): la funcion entera fallaba. Lo detecto la PRUEBA al
-- ejecutarla; leyendo el codigo no se veia.

CREATE OR REPLACE FUNCTION public.my_profile()
RETURNS public.profiles
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
  SELECT * FROM public.profiles WHERE id = auth.uid();
$function$;

REVOKE ALL ON FUNCTION public.my_profile() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.my_profile() TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_list_users(p_limit integer DEFAULT 200)
RETURNS TABLE(id uuid, full_name text, email text, role text, city text,
              created_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
     WHERE profiles.id = auth.uid() AND profiles.role IN ('admin', 'admin_ops')
  ) THEN
    RAISE EXCEPTION 'forbidden: solo administradores' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT p.id, p.full_name, p.email, p.role, p.city,
         (p.created_at AT TIME ZONE 'UTC')::timestamptz
    FROM public.profiles p
   ORDER BY p.created_at DESC
   LIMIT GREATEST(COALESCE(p_limit, 200), 1);
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_list_users(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_list_users(integer) TO authenticated;
