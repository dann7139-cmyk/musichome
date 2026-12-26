-- sql/806 — Anclar hasta 3 cosas arriba del muro (estilo TikTok).
--
-- OJO con el permiso: ni group_videos ni group_event_posts tienen política de
-- UPDATE para el dueño (solo para admin). Y NO conviene dársela: con un UPDATE
-- abierto el proveedor podría ponerle status='approved' a su propio video y
-- saltarse la revisión. Por eso el anclado va por esta función, que es lo
-- único que puede tocar.
--
-- El tope de 3 se cuenta SUMANDO las dos tablas: son un solo muro.

ALTER TABLE public.group_videos      ADD COLUMN IF NOT EXISTS pinned_at timestamptz;
ALTER TABLE public.group_event_posts ADD COLUMN IF NOT EXISTS pinned_at timestamptz;

CREATE INDEX IF NOT EXISTS idx_group_videos_pinned
  ON public.group_videos (group_id, pinned_at) WHERE pinned_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_group_event_posts_pinned
  ON public.group_event_posts (group_id, pinned_at) WHERE pinned_at IS NOT NULL;

CREATE OR REPLACE FUNCTION public.toggle_wall_pin(p_kind text, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_uid uuid := auth.uid(); v_group uuid; v_pinned timestamptz;
  v_total int; v_max CONSTANT int := 3;
BEGIN
  IF v_uid IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'No autorizado.'); END IF;
  IF p_kind NOT IN ('video','post') THEN RETURN jsonb_build_object('ok', false, 'error', 'Tipo inválido.'); END IF;

  IF p_kind = 'video' THEN
    SELECT group_id, pinned_at INTO v_group, v_pinned FROM public.group_videos WHERE id = p_id;
  ELSE
    SELECT group_id, pinned_at INTO v_group, v_pinned FROM public.group_event_posts WHERE id = p_id;
  END IF;
  IF v_group IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'No se encontró.'); END IF;

  IF NOT EXISTS (SELECT 1 FROM public.groups WHERE id = v_group AND owner_id = v_uid) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Sin permiso.');
  END IF;

  IF v_pinned IS NOT NULL THEN
    IF p_kind = 'video' THEN UPDATE public.group_videos SET pinned_at = NULL WHERE id = p_id;
    ELSE UPDATE public.group_event_posts SET pinned_at = NULL WHERE id = p_id; END IF;
    RETURN jsonb_build_object('ok', true, 'pinned', false);
  END IF;

  SELECT (SELECT count(*) FROM public.group_videos      WHERE group_id = v_group AND pinned_at IS NOT NULL)
       + (SELECT count(*) FROM public.group_event_posts WHERE group_id = v_group AND pinned_at IS NOT NULL)
    INTO v_total;
  IF v_total >= v_max THEN
    RETURN jsonb_build_object('ok', false,
      'error', format('Ya tienes %s anclados (el máximo). Desancla uno para fijar otro.', v_max));
  END IF;

  IF p_kind = 'video' THEN UPDATE public.group_videos SET pinned_at = now() WHERE id = p_id;
  ELSE UPDATE public.group_event_posts SET pinned_at = now() WHERE id = p_id; END IF;
  RETURN jsonb_build_object('ok', true, 'pinned', true, 'total', v_total + 1);
END;
$function$;

REVOKE ALL ON FUNCTION public.toggle_wall_pin(text, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.toggle_wall_pin(text, uuid) TO authenticated;
