-- sql/811 — La ciudad de un anuncio se comparaba LETRA POR LETRA.
--
-- `a.target_locations @> jsonb_build_array(p_city)` es contencion JSONB:
-- exacta, sensible a mayusculas, acentos y espacios. Si el anunciante escribe
-- "guadalajara" y el grupo tiene "Guadalajara", el anuncio NUNCA aparece — y
-- nadie se entera, porque no hay error: simplemente no sale.
--
-- No es hipotetico, pasaba con datos reales (2026-12-26):
--   · grupos activos con "Zapopan" (14) y "zapopan" (1) a la vez;
--   · 5 anuncios apuntando a ["guadalajara"] en minuscula, contra un grupo
--     cuya ciudad es "Guadalajara".
-- Y la ciudad se capturaba ESCRIBIENDOLA a mano en la pantalla de anuncios.
--
-- El estado ya se comparaba normalizado (normalize_state_name = lower+trim);
-- la ciudad no. Se le da el mismo trato y ademas se le quitan acentos
-- (Merida / Mérida).
--
-- OJO: quedan 3 funciones mas con la misma comparacion exacta, pero no
-- deciden si un anuncio se VE: check_city_ad_slots, get_city_demand_score y
-- get_demand_info (disponibilidad y demanda).

CREATE OR REPLACE FUNCTION public.normalize_city_name(p_city text)
RETURNS text LANGUAGE sql IMMUTABLE STRICT
SET search_path = pg_catalog, public, extensions
AS $function$
  SELECT lower(btrim(unaccent(p_city)));
$function$;

-- En get_profile_ads y get_active_banner_ads se reemplazo
--   a.target_locations @> jsonb_build_array(p_city)
-- por
--   EXISTS (SELECT 1 FROM jsonb_array_elements_text(a.target_locations) AS loc(v)
--            WHERE public.normalize_city_name(loc.v) = public.normalize_city_name(p_city))
-- mediante un parche verificado por md5 (ver migracion 811 en Supabase).
