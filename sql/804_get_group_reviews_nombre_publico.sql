-- sql/804 — Las reseñas del perfil público salían TODAS como "Cliente".
--
-- get_group_reviews era SECURITY INVOKER, asi que para un visitante sin sesion
-- la RLS de `profiles` tapaba al autor y el COALESCE caia siempre en 'Cliente'.
-- Comprobado como anon: 5 de 5 reseñas sin nombre.
--
-- Pasa a SECURITY DEFINER para poder leer el nombre, pero devuelve SOLO EL
-- NOMBRE DE PILA, nunca el apellido ni el correo ni nada mas. Es lo que hace
-- cualquier sitio de reseñas y evita publicar el nombre completo de un cliente
-- en una pagina abierta. Una cuenta dada de baja vuelve a ser 'Cliente'.

CREATE OR REPLACE FUNCTION public.get_group_reviews(p_group_id uuid, p_limit integer)
RETURNS TABLE(id uuid, rating integer, comment text, created_at timestamp with time zone,
              client_name text, client_avatar text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
BEGIN
  RETURN QUERY
  SELECT rv.id, rv.rating, rv.comment, rv.created_at,
    COALESCE(NULLIF(split_part(btrim(p.full_name), ' ', 1), ''), 'Cliente')::TEXT AS client_name,
    CASE WHEN p.deleted_at IS NULL THEN p.avatar_url ELSE NULL END::TEXT AS client_avatar
  FROM public.reviews rv
  LEFT JOIN public.profiles p ON p.id = rv.client_id AND p.deleted_at IS NULL
  WHERE rv.group_id = p_group_id
  ORDER BY rv.created_at DESC
  LIMIT p_limit;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_group_reviews(uuid,integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_group_reviews(uuid,integer) TO anon, authenticated;
