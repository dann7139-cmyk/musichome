-- sql/824 — CIERRE: el correo de los perfiles deja de ser legible por
-- cualquiera con cuenta.
--
-- MEDIDO (2026-12-27): haciendose pasar por un cliente cualquiera se leian
-- los 40 perfiles con 39 correos ajenos y 22 telefonos ajenos — el del dueño
-- incluido. Bastaba registrarse en la app.
--
-- Causa: la politica deja ver todas las filas (y DEBE, para mostrar nombres y
-- fotos en reseñas y cotizaciones) y el SELECT estaba concedido sobre la
-- TABLA COMPLETA.
--
-- POR QUE EN VARIOS PASOS: quitar el permiso de una columna rompe
-- `select('*')` — PostgREST devuelve 401 en cuanto UNA columna no es legible
-- (comprobado contra la API real, no supuesto). Se preparo el terreno con
-- sql/821-823 (my_profile, admin_list_users) y los 4 call sites.
--
-- EL TELEFONO SE QUEDA a proposito: lo leen pantallas legitimas (reserva
-- confirmada donde el grupo ya debe poder llamar, y las de admin). Necesita
-- su propio analisis; cerrarlo a ciegas romperia el producto.
--
-- ⚠️ FUTURO: una columna NUEVA de profiles NO queda legible automaticamente.
-- Es fail-closed (mas seguro), pero si una pantalla deja de ver un campo
-- recien agregado, la causa es esta: hay que concederlo aqui.

DO $cerrar$
DECLARE v_cols text;
BEGIN
  SELECT string_agg(quote_ident(column_name), ', ' ORDER BY ordinal_position)
    INTO v_cols FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'profiles'
     AND column_name <> 'email';
  IF v_cols IS NULL OR v_cols = '' THEN
    RAISE EXCEPTION 'No se pudieron listar las columnas de profiles';
  END IF;
  REVOKE SELECT ON public.profiles FROM anon, authenticated;
  EXECUTE format('GRANT SELECT (%s) ON public.profiles TO anon, authenticated', v_cols);
END
$cerrar$;
