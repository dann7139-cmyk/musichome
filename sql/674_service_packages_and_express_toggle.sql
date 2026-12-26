-- ============================================================================
-- 674 — Paquetes de servicio (Barra de mixología) + toggle de Express por grupo
-- ============================================================================
-- Petición real (2026-09-22): Daniel quiere que los proveedores de "Barra de
-- mixología" (género dentro de la categoría `comida`, ver
-- src/constants/providerCategories.ts COMIDA_GENRES) puedan ofrecer hasta 3
-- paquetes fijos (nombre + qué incluye + precio + si incluye bebidas/alcohol o
-- es solo servicio) que el cliente vea en su perfil, más un 4o paquete
-- exclusivo para Express — que hoy solo existe para música. El admin también
-- puede crear/editar paquetes de cualquier grupo, y activar/desactivar por
-- grupo si participa en Express.
--
-- Nombre de tabla elegido para NO colisionar con `ad_packages`/`bid_packages`
-- (publicidad/pujas, dominio distinto) ni con la vieja `packages` de servicios
-- musicales, erradicada 2026-07-02 (ver memoria project_packages_eradicated).
--
-- genre_category_key() YA reconoce 'Barra de mixología' → 'comida' (se
-- corrigió en sql/673, verificado en vivo antes de escribir esta migración)
-- — no hace falta tocarlo aquí.
-- ============================================================================

BEGIN;

-- ── 1. Tabla service_packages ──────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.service_packages (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id        uuid NOT NULL REFERENCES public.groups(id) ON DELETE CASCADE,
  slot            text NOT NULL CHECK (slot IN ('package_1','package_2','package_3','express')),
  name            text,
  includes_text   text,
  includes_alcohol boolean NOT NULL DEFAULT true,
  price           numeric(10,2) CHECK (price IS NULL OR price >= 0),
  is_active       boolean NOT NULL DEFAULT true,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (group_id, slot)
);

COMMENT ON TABLE public.service_packages IS
  'Paquetes fijos de servicio (hoy solo Barra de mixología). slot=package_1..3 son programados; slot=express es exclusivo para solicitudes Express. includes_alcohol=false significa "solo servicio, el cliente pone las bebidas".';

DROP TRIGGER IF EXISTS set_updated_at_service_packages ON public.service_packages;
CREATE TRIGGER set_updated_at_service_packages
  BEFORE UPDATE ON public.service_packages
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ── 2. RLS — mirror exacto de las políticas reales de groups (verificado en
--    vivo con pg_policies antes de escribir esto: groups_owner_all /
--    groups_admin_all, ambas con USING y WITH CHECK simétricos) ────────────
ALTER TABLE public.service_packages ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS service_packages_select_active ON public.service_packages;
CREATE POLICY service_packages_select_active
  ON public.service_packages FOR SELECT
  USING (is_active = true);

DROP POLICY IF EXISTS service_packages_owner_all ON public.service_packages;
CREATE POLICY service_packages_owner_all
  ON public.service_packages FOR ALL
  USING (
    EXISTS (SELECT 1 FROM public.groups g WHERE g.id = service_packages.group_id AND g.owner_id = auth.uid())
  )
  WITH CHECK (
    EXISTS (SELECT 1 FROM public.groups g WHERE g.id = service_packages.group_id AND g.owner_id = auth.uid())
  );

DROP POLICY IF EXISTS service_packages_admin_all ON public.service_packages;
CREATE POLICY service_packages_admin_all
  ON public.service_packages FOR ALL
  USING (
    EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin')
  )
  WITH CHECK (
    EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin')
  );

-- ── 3. Toggle por grupo: ¿participa en Express? ────────────────────────────
-- Mismo patrón exacto que concierge_mode (sql/648). Default false: ningún
-- proveedor de comida empieza recibiendo Express sin que el admin lo prenda.
-- Es irrelevante para música (su elegibilidad Express nunca dependió de este
-- flag, ver punto 4).
ALTER TABLE public.groups
  ADD COLUMN IF NOT EXISTS express_enabled boolean NOT NULL DEFAULT false;

COMMENT ON COLUMN public.groups.express_enabled IS
  'Solo aplica a categorías no-música (comida/Barra de mixología). Si es false, el grupo no recibe solicitudes Express aunque su género coincida. Música ignora este flag por completo (ver dispatch_express_request).';

-- ── 4. dispatch_express_request(): gate condicional, aditivo ───────────────
-- Definición viva releída justo antes de escribir esto (pg_get_functiondef) —
-- se replica byte-idéntica salvo el único AND nuevo al final del WHERE.
CREATE OR REPLACE FUNCTION public.dispatch_express_request(p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_request         public.event_requests%ROWTYPE;
  v_group_row       RECORD;
  v_dispatched      int := 0;
  v_window_minutes  int := 180;
  v_max_groups      int := 10;
BEGIN
  SELECT * INTO v_request
  FROM public.event_requests
  WHERE id = p_request_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'request_not_found');
  END IF;

  IF v_request.status <> 'open' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'request_not_open', 'status', v_request.status);
  END IF;

  FOR v_group_row IN
    SELECT g.id AS group_id
    FROM public.groups g
    WHERE
      public.genre_matches(g.genre, v_request.genre)
      AND (
        lower(trim(g.city))  = lower(trim(v_request.location_city))
        OR lower(trim(g.state)) = lower(trim(v_request.location_estado))
      )
      AND g.is_active = true
      AND g.suspended_at IS NULL
      AND COALESCE(g.availability, 'available') = 'available'
      -- Nuevo (674): comida/Barra de mixología solo despacha si el admin
      -- activó express_enabled para ese grupo. Cualquier otra categoría
      -- (música, etc.) sigue exactamente igual que siempre — sin cambio.
      AND (
        public.genre_category_key(g.genre) IS DISTINCT FROM 'comida'
        OR g.express_enabled = true
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.express_dispatches ed
        WHERE ed.request_id = p_request_id
          AND ed.group_id   = g.id
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.group_unavailability gu
        WHERE gu.group_id = g.id
          AND gu.date = (NOW() AT TIME ZONE 'America/Mexico_City')::date
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.reservations r
        WHERE r.group_id = g.id
          AND r.status = 'in_progress'
      )
    ORDER BY
      (lower(trim(g.city)) = lower(trim(v_request.location_city))) DESC,
      g.is_verified DESC,
      g.rating DESC NULLS LAST
    LIMIT v_max_groups
  LOOP
    INSERT INTO public.express_dispatches (
      request_id, group_id, status, expires_at
    )
    VALUES (
      p_request_id,
      v_group_row.group_id,
      'pending_broadcast',
      NOW() + (v_window_minutes || ' minutes')::interval
    )
    ON CONFLICT DO NOTHING;

    v_dispatched := v_dispatched + 1;
  END LOOP;

  IF v_dispatched > 0 THEN
    UPDATE public.event_requests
    SET express_window_until = NOW() + (v_window_minutes || ' minutes')::interval
    WHERE id = p_request_id;
  END IF;

  RETURN jsonb_build_object(
    'ok',         true,
    'dispatched', v_dispatched,
    'request_id', p_request_id,
    'window_min', v_window_minutes
  );
END;
$function$;

COMMIT;
