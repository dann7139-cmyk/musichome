-- sql/797 — Cada paquete puede llevar VARIAS fotos y UN video.
--
-- Pedido 2026-12-25: "quiero que cada paquete se le pueda agregar varias
-- fotos, así como un video, pero solo un video".
--
-- Se enlaza a lo que YA existe y ya pasó por revisión, no se inventa un
-- almacén nuevo:
--   gallery_photo_ids uuid[]  → ids de group_event_photos (publicaciones
--                               aprobadas del proveedor), en orden.
--   video_id uuid             → un group_videos aprobado. Uno solo, a
--                               propósito: la columna es escalar, así que el
--                               límite lo impone la base, no la pantalla.
--
-- gallery_photo_id (la foto única de antes) se conserva para no romper nada
-- que todavía la lea, y lo que ya estaba guardado se copia a la lista.

BEGIN;

ALTER TABLE public.service_packages
  ADD COLUMN IF NOT EXISTS gallery_photo_ids uuid[] NOT NULL DEFAULT '{}',
  ADD COLUMN IF NOT EXISTS video_id uuid REFERENCES public.group_videos(id) ON DELETE SET NULL;

COMMENT ON COLUMN public.service_packages.gallery_photo_ids IS
 'Fotos del paquete, en orden: ids de group_event_photos ya APROBADAS. Sustituye a gallery_photo_id (una sola), que se conserva por compatibilidad. sql/797.';
COMMENT ON COLUMN public.service_packages.video_id IS
 'UN video del paquete: id de group_videos aprobado. Uno solo a proposito. sql/797.';

-- Migracion de lo que ya existia: la foto unica pasa a ser el primer elemento.
UPDATE public.service_packages
   SET gallery_photo_ids = ARRAY[gallery_photo_id]
 WHERE gallery_photo_id IS NOT NULL
   AND cardinality(gallery_photo_ids) = 0;

COMMIT;
