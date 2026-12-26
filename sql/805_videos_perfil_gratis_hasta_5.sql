-- sql/805 — Los videos del perfil dejan de ser un beneficio de Plus.
--
-- Por que: de 18 grupos activos, los 18 tenian EXACTAMENTE 1 video — todos
-- toparon con el limite gratuito y ahi se quedaron. Plus tenia 3 suscripciones
-- en total. Cobrar por el video protegia un ingreso casi inexistente a costa
-- de que ningun perfil se viera bien, y lo que de verdad da dinero es la
-- comision del 15% de cada evento: un solo evento extra vale mas que todas las
-- suscripciones Plus juntas.
--
-- Queda tope de 5 (no ilimitado) a proposito: cada video se paga en
-- almacenamiento para siempre y cada uno pasa por revision del admin.

CREATE OR REPLACE FUNCTION public.guard_group_videos_limit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_count       INT;
  v_max         CONSTANT INT := 5;   -- igual para todos; Plus ya no influye
  v_caller_role TEXT;
BEGIN
  SELECT role INTO v_caller_role FROM public.profiles WHERE id = auth.uid();
  NEW.status := CASE WHEN v_caller_role IN ('admin', 'admin_ops') THEN 'approved' ELSE 'pending' END;

  SELECT COUNT(*) INTO v_count FROM group_videos
  WHERE group_id = NEW.group_id AND status <> 'rejected';

  IF v_count >= v_max THEN
    RAISE EXCEPTION 'Ya tienes % videos (el máximo es %). Elimina uno para subir otro.', v_count, v_max;
  END IF;

  RETURN NEW;
END;
$function$;
