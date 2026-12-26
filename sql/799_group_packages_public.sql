-- sql/799 — Los paquetes de un proveedor, con precio al cliente ya calculado,
-- para el perfil público de la web.
--
-- Pedido 2026-12-26: "en la web revisa web/src/app/grupos/[id]/page.tsx y
-- adapta los perfiles para que coincidan con el diseño móvil" — y el diseño
-- móvil muestra los paquetes con sus fotos, su video y SU PRECIO.
--
-- Por qué hace falta una función y no basta una consulta desde la web:
-- el perfil público lo ve cualquiera sin iniciar sesión, y `pricing_config`
-- (donde vive la comisión) solo la puede leer `authenticated`. Abrirla a
-- `anon` dejaría la comisión de Daricefy a la vista de cualquiera, que es
-- justo lo que nunca debe pasar. Aquí se devuelve el PRECIO FINAL y la tasa
-- nunca sale del servidor.
--
-- El cálculo copia letra por letra a calcClientPrice() de la app
-- (src/utils/calculations.ts): neto + redondeo2(neto * tasa), y luego
-- redondeo2. Si se hiciera neto*(1+tasa) de un golpe, habría centavos de
-- diferencia entre lo que enseña el teléfono y lo que enseña la web.
--
-- La tasa se lee de `pricing_config` por moneda, nunca en duro: es por moneda
-- (15% MXN/USD, 20% CAD) y ya costó caro tenerla escrita a mano en 19
-- funciones.
--
-- Solo salen paquetes activos, fotos de publicaciones APROBADAS y un video
-- APROBADO: nada que no haya pasado por revisión.

BEGIN;

CREATE OR REPLACE FUNCTION public.group_packages_public(p_group_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
WITH g AS (
  SELECT CASE upper(coalesce(nullif(btrim(country_code), ''), 'MX'))
           WHEN 'US' THEN 'USD'
           WHEN 'CA' THEN 'CAD'
           ELSE 'MXN'
         END AS cur
    FROM public.groups
   WHERE id = p_group_id
     AND is_active IS TRUE
),
r AS (
  SELECT g.cur,
         coalesce((SELECT pc.markup_rate
                     FROM public.pricing_config pc
                    WHERE pc.currency_code = g.cur), 0)::numeric AS markup
    FROM g
),
p AS (
  SELECT sp.slot, sp.name, sp.includes_text, sp.includes_alcohol, sp.price, sp.video_id,
         CASE WHEN cardinality(sp.gallery_photo_ids) > 0 THEN sp.gallery_photo_ids
              WHEN sp.gallery_photo_id IS NOT NULL THEN ARRAY[sp.gallery_photo_id]
              ELSE '{}'::uuid[] END AS photo_ids
    FROM public.service_packages sp
   WHERE sp.group_id = p_group_id
     AND sp.is_active IS TRUE
     AND sp.slot <> 'express'
)
SELECT coalesce(jsonb_agg(
         jsonb_build_object(
           'slot',             p.slot,
           'name',             p.name,
           'includes_text',    p.includes_text,
           'includes_alcohol', p.includes_alcohol,
           'currency',         r.cur,
           'price',            CASE WHEN p.price IS NULL THEN NULL
                                    ELSE round(p.price + round(p.price * r.markup, 2), 2) END,
           'photos', coalesce((
               SELECT jsonb_agg(f.url ORDER BY k.ord)
                 FROM unnest(p.photo_ids) WITH ORDINALITY AS k(pid, ord)
                 JOIN public.group_event_photos f ON f.id = k.pid
                 JOIN public.group_event_posts po ON po.id = f.post_id
                WHERE po.group_id = p_group_id
                  AND po.status = 'approved'
             ), '[]'::jsonb),
           'video', (SELECT v.url
                       FROM public.group_videos v
                      WHERE v.id = p.video_id
                        AND v.group_id = p_group_id
                        AND v.status = 'approved')
         ) ORDER BY p.slot), '[]'::jsonb)
  FROM p CROSS JOIN r;
$$;

COMMENT ON FUNCTION public.group_packages_public(uuid) IS
 'Paquetes activos de un proveedor para el perfil publico, con el precio al cliente ya calculado. Existe para no abrir pricing_config a anon: la comision nunca sale del servidor. sql/799.';

REVOKE ALL ON FUNCTION public.group_packages_public(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.group_packages_public(uuid) TO anon, authenticated;

COMMIT;
