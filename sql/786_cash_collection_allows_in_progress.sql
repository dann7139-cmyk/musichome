-- sql/786 — permitir registrar el cobro en efectivo desde que el evento
-- EMPIEZA, no solo cuando termina.
--
-- Pedido real 2026-12-22: "¿qué pasaría si voy yo como dueño o mando a un
-- trabajador a cobrar, y me dan el pago antes? Como admin sí estaría bien
-- que apareciera el botón de 'ya me pagó' antes de que el evento termine."
--
-- register_event_cash_collection (sql/775) exigía event_ended_at IS NOT NULL
-- o status='completed'. Eso bloqueaba el caso real: el dinero a veces se
-- cobra al llegar o durante el evento, no solo al final. Se amplía a
-- event_started_at IS NOT NULL o status IN ('in_progress','completed') —
-- sigue bloqueado si el evento ni siquiera ha arrancado, que es la parte que
-- sí importa evitar (cobrar algo que podría cancelarse antes de suceder).

BEGIN;

DO $$
DECLARE
  v_src   text;
  v_nuevo text;
  v_viejo_md5 text;
  v_nuevo_md5 text;
BEGIN
  SELECT prosrc, md5(prosrc) INTO v_src, v_viejo_md5
  FROM pg_proc WHERE proname = 'register_event_cash_collection'
    AND pronamespace = 'public'::regnamespace;
  IF v_src IS NULL THEN
    RAISE EXCEPTION 'Precondicion: no existe register_event_cash_collection. Abortando.';
  END IF;
  IF v_src NOT LIKE '%IF NOT (v_res.event_ended_at IS NOT NULL OR v_res.status = ''completed'') THEN%' THEN
    RAISE EXCEPTION 'Precondicion: no se encontro el bloqueo exacto esperado. Abortando sin tocar nada.';
  END IF;

  v_nuevo := replace(v_src,
    'IF NOT (v_res.event_ended_at IS NOT NULL OR v_res.status = ''completed'') THEN
    RETURN jsonb_build_object(''ok'', false, ''error'', ''event_not_finished'',
      ''detalle'', ''El cobro en efectivo se registra cuando el evento termina.'');
  END IF;',
    'IF NOT (v_res.event_started_at IS NOT NULL OR v_res.status IN (''in_progress'',''completed'')) THEN
    RETURN jsonb_build_object(''ok'', false, ''error'', ''event_not_finished'',
      ''detalle'', ''El cobro en efectivo se registra desde que el evento empieza.'');
  END IF;'
  );
  IF v_nuevo = v_src THEN
    RAISE EXCEPTION 'El replace() no cambio nada — el texto no calzo exacto. Abortando.';
  END IF;

  EXECUTE format('CREATE OR REPLACE FUNCTION public.register_event_cash_collection(%s) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''public'' AS %L',
    pg_get_function_arguments('public.register_event_cash_collection'::regproc), v_nuevo);

  SELECT md5(prosrc) INTO v_nuevo_md5
  FROM pg_proc WHERE proname = 'register_event_cash_collection'
    AND pronamespace = 'public'::regnamespace;
  RAISE NOTICE 'md5 antes=% despues=%', v_viejo_md5, v_nuevo_md5;
  IF v_nuevo_md5 = v_viejo_md5 THEN
    RAISE EXCEPTION 'CREATE OR REPLACE no cambio el cuerpo. Abortando.';
  END IF;
END $$;

-- El flag que usa la tarjeta para mostrar el botón ("ya_termino") también
-- tiene que reflejar la regla nueva — si no, el RPC ya aceptaría el cobro
-- pero el botón seguiría escondido.
DO $$
DECLARE
  v_src   text;
  v_nuevo text;
  v_viejo_md5 text;
  v_nuevo_md5 text;
BEGIN
  SELECT prosrc, md5(prosrc) INTO v_src, v_viejo_md5
  FROM pg_proc WHERE proname = 'admin_get_pending_cash_collections'
    AND pronamespace = 'public'::regnamespace;
  IF v_src IS NULL THEN
    RAISE EXCEPTION 'Precondicion: no existe admin_get_pending_cash_collections. Abortando.';
  END IF;
  IF v_src NOT LIKE '%''ya_termino'',     (r.event_ended_at IS NOT NULL OR r.status = ''completed'')%' THEN
    RAISE EXCEPTION 'Precondicion: no se encontro el calculo exacto de ya_termino. Abortando sin tocar nada.';
  END IF;

  v_nuevo := replace(v_src,
    '''ya_termino'',     (r.event_ended_at IS NOT NULL OR r.status = ''completed'')',
    '''ya_termino'',     (r.event_started_at IS NOT NULL OR r.status IN (''in_progress'',''completed''))'
  );
  IF v_nuevo = v_src THEN
    RAISE EXCEPTION 'El replace() no cambio nada — el texto no calzo exacto. Abortando.';
  END IF;

  EXECUTE format('CREATE OR REPLACE FUNCTION public.admin_get_pending_cash_collections(%s) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''public'' AS %L',
    pg_get_function_arguments('public.admin_get_pending_cash_collections'::regproc), v_nuevo);

  SELECT md5(prosrc) INTO v_nuevo_md5
  FROM pg_proc WHERE proname = 'admin_get_pending_cash_collections'
    AND pronamespace = 'public'::regnamespace;
  RAISE NOTICE 'md5 antes=% despues=%', v_viejo_md5, v_nuevo_md5;
  IF v_nuevo_md5 = v_viejo_md5 THEN
    RAISE EXCEPTION 'CREATE OR REPLACE no cambio el cuerpo. Abortando.';
  END IF;
END $$;

COMMIT;
