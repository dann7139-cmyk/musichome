-- sql/807 — Un solo lugar para los videos del perfil.
--
-- Había DOS sistemas en paralelo:
--   · el viejo: groups.promo_video, que se subía desde "Video promocional" en
--     editar información del grupo;
--   · el nuevo: la tabla group_videos, que alimenta "Mis videos del perfil"
--     y el muro.
--
-- Nunca se hablaron. El grupo "Daniel Rivera" tenía su video aprobado en el
-- campo viejo y 0 filas en la tabla nueva, así que en "Mis videos del perfil"
-- no le aparecía NADA y creía haberlo perdido (reportado 2026-12-26).
--
-- Los triggers se apagan a propósito durante la copia:
--   · el del límite reescribe status según quién inserta — como aquí inserta
--     el sistema y no el dueño, dejaría en 'pending' un video YA APROBADO, es
--     decir lo despublicaría;
--   · el de aviso mandaría notificaciones de "video nuevo por revisar" al
--     admin por videos que ya revisó hace meses.

BEGIN;

ALTER TABLE public.group_videos DISABLE TRIGGER trg_guard_group_videos_limit;
ALTER TABLE public.group_videos DISABLE TRIGGER trg_notify_group_video_pending;

INSERT INTO public.group_videos (group_id, url, status, position, created_at)
SELECT g.id, g.promo_video,
       COALESCE(NULLIF(g.video_status, 'none'), 'pending'),
       0, COALESCE(g.created_at, now())
  FROM public.groups g
 WHERE g.promo_video IS NOT NULL
   AND btrim(g.promo_video) <> ''
   AND NOT EXISTS (
     SELECT 1 FROM public.group_videos v
      WHERE v.group_id = g.id AND v.url = g.promo_video);

ALTER TABLE public.group_videos ENABLE TRIGGER trg_guard_group_videos_limit;
ALTER TABLE public.group_videos ENABLE TRIGGER trg_notify_group_video_pending;

UPDATE public.groups
   SET promo_video = NULL, video_status = 'none'
 WHERE promo_video IS NOT NULL;

COMMENT ON COLUMN public.groups.promo_video IS
 'OBSOLETO (sql/807): los videos del perfil viven en group_videos. No escribir aquí.';

COMMIT;
