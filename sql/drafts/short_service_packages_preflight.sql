-- Short service packages. Requires sql/51, 738, 752, 794 and 796.
-- Keep EXPO_PUBLIC_SHORT_PACKAGES unset until direct and party bookings pass.
-- No role, RLS, pricing or existing reservation changes.
BEGIN;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '15s';

-- Retain the current server functions, including all authorization checks.
-- Stop if their duration checks have changed rather than replacing them blindly.
DO $patch$
DECLARE
  target regprocedure;
  original text;
  search_for constant text := 'v_dur < 3 OR v_dur > 12';
  replacement constant text := $condition$v_dur < 1 OR v_dur > 12 OR
        (v_dur < 3 AND NOT coalesce(
          v_cat IN ('comida','renta','terraza','fotografos','espectaculo','luzSonido')
          AND nullif(btrim(v_srv #>> '{category_details,Paquete}'), '') IS NOT NULL
          AND nullif(v_srv #>> '{category_details,package_provider}', '') IS NOT NULL,
          false))$condition$;
BEGIN
  FOREACH target IN ARRAY ARRAY[
    'public.client_suggest_party(uuid,jsonb,text)'::regprocedure,
    'public.client_save_party_proposal(uuid,jsonb,timestamp with time zone,boolean)'::regprocedure
  ] LOOP
    original := pg_get_functiondef(target);
    IF array_length(string_to_array(original, search_for), 1) IS DISTINCT FROM 2 THEN
      RAISE EXCEPTION 'Unexpected duration validation in %', target;
    END IF;
    EXECUTE replace(replace(original, search_for, replacement),
      'duration_hours admite 3..12','duration_hours admite 3..12 o 1..2 con paquete');
  END LOOP;
END $patch$;

-- The client cannot qualify a band for short bookings by sending package fields.
CREATE FUNCTION public.check_short_service_booking() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog, public AS $guard$
BEGIN
  IF NEW.duration_hours IN (1,2) AND NOT EXISTS (
    SELECT 1 FROM public.groups g
    JOIN public.service_packages p ON p.group_id = g.id
    WHERE g.id = NEW.group_id
      AND public.genre_category_key(g.genre) IN
        ('comida','renta','terraza','fotografos','espectaculo','luzSonido')
      AND p.is_active AND p.slot <> 'express' AND p.price > 0
      AND split_part(p.includes_text, chr(10), 1) =
        'Duración del paquete: ' || NEW.duration_hours || ' h'
      AND EXISTS (
        SELECT 1 FROM jsonb_array_elements(NEW.package_options) AS opt
        WHERE opt->>'slot' = p.slot AND opt->>'name' = p.name
          AND (opt->>'price')::numeric = p.price
      )
  ) THEN
    RAISE EXCEPTION 'Short booking requires a matching active service package';
  END IF;
  RETURN NEW;
END $guard$;
CREATE TRIGGER validate_short_service_booking
BEFORE INSERT OR UPDATE OF group_id, duration_hours, package_options
ON public.quotes FOR EACH ROW EXECUTE FUNCTION public.check_short_service_booking();

ALTER TABLE public.quotes DROP CONSTRAINT quotes_duration_hours_check,
  ADD CONSTRAINT quotes_duration_hours_check CHECK (
    duration_hours BETWEEN 3 AND 12 OR
    (duration_hours IN (1,2) AND coalesce(preset_package_price,0) > 0
      AND nullif(btrim(preset_package_name),'') IS NOT NULL
      AND coalesce(jsonb_typeof(package_options) = 'array', false))
  );
SELECT count(*) AS changed_functions FROM pg_proc WHERE pronamespace='public'::regnamespace
 AND proname IN ('client_suggest_party','client_save_party_proposal')
 AND position('v_dur < 1 OR v_dur > 12' in prosrc)>0;
ROLLBACK;
