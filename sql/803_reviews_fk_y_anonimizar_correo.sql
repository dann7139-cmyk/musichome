-- sql/803 — Dos arreglos que salieron al revisar «no se puede borrar la cuenta».
--
-- ════════════════════════════════════════════════════════════════════
-- A) `reviews` tenía DOS foráneas sobre la misma columna
-- ════════════════════════════════════════════════════════════════════
-- `fk_reviews_client_profile` (ON DELETE SET NULL) y `reviews_client_id_fkey`
-- (sin acción), las dos sobre reviews.client_id → profiles.id.
--
-- Qué rompía DE VERDAD: PostgREST no puede resolver un embed cuando hay dos
-- relaciones posibles, así que `profiles!client_id` fallaba y **las reseñas no
-- se veían en el perfil del proveedor** (visto en consola el 2026-12-26:
-- "Could not embed because more than one relationship was found").
--
-- Además se contradecían: una decía «deja la reseña anónima» y la otra «no
-- dejes borrar el perfil». Ganaba la segunda, anulando la intención de la
-- primera.
--
-- Se dejan en UNA sola, conservando el NOMBRE que ya usan la app y la web
-- (`reviews_client_id_fkey`) y el COMPORTAMIENTO correcto (SET NULL): si algún
-- día se borra el perfil, la reseña sobrevive sin autor en vez de bloquear.
-- client_id acepta NULL, así que SET NULL es válido.
--
-- ════════════════════════════════════════════════════════════════════
-- B) La baja de cuenta no borraba el correo
-- ════════════════════════════════════════════════════════════════════
-- `request_account_deletion` (sql/482) anonimiza full_name, phone y avatar_url
-- — pero NO `email`, que es el dato más identificativo de todos. Y mientras
-- tanto le dice al usuario «tus datos personales fueron eliminados».
--
-- Se parchea de forma quirúrgica (buscar y reemplazar sobre el cuerpo real,
-- con md5 antes y después) en vez de reescribir la función entera: así no se
-- pierde ninguna de las guardas de eventos activos y saldo pendiente.

BEGIN;

-- ── A ───────────────────────────────────────────────────────────────
ALTER TABLE public.reviews DROP CONSTRAINT IF EXISTS fk_reviews_client_profile;
ALTER TABLE public.reviews DROP CONSTRAINT IF EXISTS reviews_client_id_fkey;

ALTER TABLE public.reviews
  ADD CONSTRAINT reviews_client_id_fkey
  FOREIGN KEY (client_id) REFERENCES public.profiles(id) ON DELETE SET NULL;

-- ── B ───────────────────────────────────────────────────────────────
DO $patch$
DECLARE
  def   text;
  nuevo text;
BEGIN
  def := pg_get_functiondef('public.request_account_deletion()'::regprocedure);

  IF md5(def) <> '79a04814773d67c264e9c9aa0d6908cc' THEN
    RAISE EXCEPTION 'request_account_deletion cambio desde que se reviso (md5 %). Revisar a mano antes de parchear.', md5(def);
  END IF;

  nuevo := regexp_replace(def, '(phone\s*=\s*NULL,)', E'\\1\n    email      = NULL,');

  IF nuevo = def THEN
    RAISE EXCEPTION 'No se encontro el renglon de phone = NULL; nada que parchear.';
  END IF;

  EXECUTE nuevo;
END
$patch$;

COMMIT;
