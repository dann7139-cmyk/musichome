-- ============================================================================
-- 675 — Fix: notify_group_on_express_dispatch() rompía TODO despacho Express
-- ============================================================================
-- Hallazgo real durante pruebas de sql/674 (paquetes Barra de mixología): al
-- probar dispatch_express_request() en sandbox, el INSERT en
-- express_dispatches fallaba con "COALESCE types text and time without time
-- zone cannot be matched" — un error de tipos ESTÁTICO (no depende de si
-- event_time es NULL), reproducible con
-- SELECT COALESCE('19:00'::text, '20:00'::time); en cualquier momento.
--
-- `event_requests.event_time` es TEXT (confirmado en information_schema),
-- pero el trigger lo comparaba con un literal ::time sin castear. Esto
-- significa que CUALQUIER inserción en express_dispatches — música incluida,
-- no solo Barra de mixología — fallaba y tumbaba dispatch_express_request()
-- completo. No se había notado en producción porque event_requests está
-- vacía hoy (limpieza pre-lanzamiento 2026-09-11) — nunca se había vuelto a
-- ejercer este camino con datos reales desde entonces.
--
-- Fix: castear r.event_time a time explícitamente antes del COALESCE. Los
-- clientes reales siempre mandan 'HH:MM' (TimePickerModal), así que el cast
-- es seguro; el resto de la función queda byte-idéntico.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.notify_group_on_express_dispatch()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_owner_id    uuid;
  v_genre       text;
  v_city        text;
  v_notif_id    uuid;
  v_push_title  text;
  v_push_body   text;
  v_when        text;
  v_event_ts    timestamp;
  v_now_mx      timestamp;
  v_mins        numeric;
  v_tok         RECORD;
BEGIN
  IF NEW.status <> 'pending_broadcast' THEN
    RETURN NEW;
  END IF;

  SELECT g.owner_id, g.genre, g.city
    INTO v_owner_id, v_genre, v_city
    FROM public.groups g
   WHERE g.id = NEW.group_id;

  IF v_owner_id IS NULL THEN
    RETURN NEW;
  END IF;

  -- ⏱ Cuándo es el evento (hora local de México)
  -- Fix (675): event_time es TEXT, se castea a time antes del COALESCE.
  SELECT (r.event_date::timestamp + COALESCE(r.event_time::time, '20:00'::time))
    INTO v_event_ts
    FROM public.event_requests r
   WHERE r.id = NEW.request_id;

  v_now_mx := (NOW() AT TIME ZONE 'America/Mexico_City');
  v_when   := NULL;

  IF v_event_ts IS NOT NULL THEN
    v_mins := EXTRACT(EPOCH FROM (v_event_ts - v_now_mx)) / 60.0;
    IF v_mins <= 0 THEN
      v_when := '¡es AHORA!';
    ELSIF v_mins <= 120 THEN
      v_when := '¡tocarías en ~' || GREATEST(ROUND(v_mins), 10)::int || ' min!';
    ELSIF v_event_ts::date = v_now_mx::date THEN
      v_when := 'HOY ' || TRIM(to_char(v_event_ts, 'HH12:MI am'))
                || ' (en ~' || ROUND(v_mins / 60.0)::int || 'h)';
    ELSIF v_event_ts::date = v_now_mx::date + 1 THEN
      v_when := 'mañana ' || TRIM(to_char(v_event_ts, 'HH12:MI am'));
    ELSE
      v_when := 'el ' || to_char(v_event_ts, 'DD/MM') || ' a las '
                || TRIM(to_char(v_event_ts, 'HH12:MI am'));
    END IF;
  END IF;

  v_push_title := '⚡ Solicitud Express para ti';
  v_push_body  := 'Solicitud de ' || COALESCE(v_genre, 'música') ||
                  ' en ' || COALESCE(v_city, 'tu zona') ||
                  COALESCE(' — ' || v_when, '') ||
                  ' ¡Responde rápido!';

  INSERT INTO public.notifications (user_id, type, title, body, data, push_sent_at)
  VALUES (
    v_owner_id,
    'express_dispatch',
    v_push_title,
    v_push_body,
    jsonb_build_object(
      'type',       'express_dispatch',
      'dispatchId', NEW.id::TEXT,
      'screen',     'IncomingExpress'
    ),
    NOW()
  )
  RETURNING id INTO v_notif_id;

  FOR v_tok IN
    SELECT token FROM public.push_tokens WHERE user_id = v_owner_id
  LOOP
    PERFORM net.http_post(
      url     := 'https://exp.host/--/api/v2/push/send',
      headers := '{"Content-Type":"application/json","Accept":"application/json","Accept-Encoding":"gzip, deflate"}'::jsonb,
      body    := jsonb_build_object(
        'to',       v_tok.token,
        'title',    v_push_title,
        'body',     v_push_body,
        'data',     jsonb_build_object(
          'type',       'express_dispatch',
          'dispatchId', NEW.id::TEXT,
          'screen',     'IncomingExpress'
        ),
        'sound',      'default',
        'priority',   'high',
        'channelId',  'default'
      )
    );
  END LOOP;

  RETURN NEW;
END;
$function$;

COMMIT;
