-- sql/817 — PRUEBA (no aplica nada) del temporizador y los recordatorios.
--
-- Comprueba de punta a punta lo corregido en sql/812 y sql/813, simulando
-- eventos reales a distintas horas y revisando que los avisos salgan — y,
-- mas importante, que NO salgan cuando no deben.
--
-- Todo corre dentro de BEGIN...ROLLBACK: no modifica nada de la base real.
-- Correr con:  npx supabase db query --linked --file sql/817_...sql
-- Termina lanzando 'PRUEBA 817: TODO PASO' — esa excepcion ES el exito.

BEGIN;

DO $prueba$
DECLARE
  v_cliente  uuid;
  v_grupo    uuid;
  v_dueno    uuid;
  v_res      uuid;
  v_n        int;
  v_ts       timestamptz;
BEGIN
  SELECT id INTO v_cliente FROM public.profiles WHERE role = 'client' LIMIT 1;
  SELECT g.id, g.owner_id INTO v_grupo, v_dueno
    FROM public.groups g WHERE g.is_active AND g.owner_id IS NOT NULL LIMIT 1;

  -- ════════════════════════════════════════════════════════════════
  -- 1. EVENTO DE NOCHE — el caso que estaba roto (sql/812)
  --    Evento dentro de 2 h. El aviso de 2 h DEBE salir.
  -- ════════════════════════════════════════════════════════════════
  v_ts := now() + interval '120 minutes';
  INSERT INTO public.reservations
    (id, client_id, group_id, event_date, event_time, address, total_price,
     status, hours_count, quote_id, event_tz, currency_code)
  VALUES (gen_random_uuid(), v_cliente, v_grupo,
          (v_ts AT TIME ZONE 'America/Mexico_City')::date,
          (to_char(v_ts AT TIME ZONE 'America/Mexico_City', 'HH24:MI'))::time,
          'Dir prueba 817', 5000, 'confirmed', 3, NULL,
          'America/Mexico_City', 'MXN')
  RETURNING id INTO v_res;

  PERFORM public.send_event_reminders_2h();

  SELECT count(*) INTO v_n FROM public.notifications
   WHERE data->>'reservation_id' = v_res::text AND type = 'event_reminder_2h';
  ASSERT v_n >= 1,
    '[1] El aviso de 2 h NO salio para un evento de noche — sql/812 no sirvio';

  -- ════════════════════════════════════════════════════════════════
  -- 2. NO SE REPITE — correrlo otra vez no debe duplicar el aviso
  -- ════════════════════════════════════════════════════════════════
  PERFORM public.send_event_reminders_2h();
  SELECT count(*) INTO v_n FROM public.notifications
   WHERE data->>'reservation_id' = v_res::text AND type = 'event_reminder_2h';
  ASSERT v_n <= 2,   -- uno al cliente y uno al dueño, no mas
    '[2] El aviso de 2 h se duplico al correr el cron otra vez';

  -- ════════════════════════════════════════════════════════════════
  -- 3. AVISO DE 1 HORA
  -- ════════════════════════════════════════════════════════════════
  v_ts := now() + interval '60 minutes';
  UPDATE public.reservations
     SET event_date = (v_ts AT TIME ZONE 'America/Mexico_City')::date,
         event_time = (to_char(v_ts AT TIME ZONE 'America/Mexico_City', 'HH24:MI'))::time
   WHERE id = v_res;

  PERFORM public.send_event_reminders();
  SELECT count(*) INTO v_n FROM public.notifications
   WHERE data->>'reservation_id' = v_res::text AND type = 'event_reminder_1h';
  ASSERT v_n >= 1, '[3] El aviso de 1 h NO salio';

  -- ════════════════════════════════════════════════════════════════
  -- 4. AVISO DE 15 MINUTOS
  -- ════════════════════════════════════════════════════════════════
  v_ts := now() + interval '15 minutes';
  UPDATE public.reservations
     SET event_date = (v_ts AT TIME ZONE 'America/Mexico_City')::date,
         event_time = (to_char(v_ts AT TIME ZONE 'America/Mexico_City', 'HH24:MI'))::time
   WHERE id = v_res;

  PERFORM public.send_event_reminders();
  SELECT count(*) INTO v_n FROM public.notifications
   WHERE data->>'reservation_id' = v_res::text AND type = 'event_reminder_15m';
  ASSERT v_n >= 1, '[4] El aviso de 15 min NO salio';

  -- ════════════════════════════════════════════════════════════════
  -- 5. EL TEMPORIZADOR NO ARRANCA ANTES DE TIEMPO
  --    Evento dentro de 1 h y el grupo YA marco llegada: NO debe iniciar.
  -- ════════════════════════════════════════════════════════════════
  v_ts := now() + interval '60 minutes';
  UPDATE public.reservations
     SET event_date = (v_ts AT TIME ZONE 'America/Mexico_City')::date,
         event_time = (to_char(v_ts AT TIME ZONE 'America/Mexico_City', 'HH24:MI'))::time,
         group_arrived_at = now(), event_started_at = NULL, status = 'confirmed'
   WHERE id = v_res;

  PERFORM public.auto_start_due_events();
  SELECT count(*) INTO v_n FROM public.reservations
   WHERE id = v_res AND event_started_at IS NOT NULL;
  ASSERT v_n = 0,
    '[5] GRAVE: el evento ARRANCO SOLO una hora ANTES de su horario';

  -- ════════════════════════════════════════════════════════════════
  -- 6. TAMPOCO ARRANCA SI EL GRUPO NO MARCO LLEGADA
  --    Hora ya pasada (+20 min) pero sin llegada: NO debe iniciar.
  -- ════════════════════════════════════════════════════════════════
  v_ts := now() - interval '20 minutes';
  UPDATE public.reservations
     SET event_date = (v_ts AT TIME ZONE 'America/Mexico_City')::date,
         event_time = (to_char(v_ts AT TIME ZONE 'America/Mexico_City', 'HH24:MI'))::time,
         group_arrived_at = NULL, event_started_at = NULL
   WHERE id = v_res;

  PERFORM public.auto_start_due_events();
  SELECT count(*) INTO v_n FROM public.reservations
   WHERE id = v_res AND event_started_at IS NOT NULL;
  ASSERT v_n = 0,
    '[6] El evento arranco sin que el grupo marcara llegada';

  -- ════════════════════════════════════════════════════════════════
  -- 7. SI ARRANCA cuando toca: llegada marcada y pasaron +10 min
  -- ════════════════════════════════════════════════════════════════
  UPDATE public.reservations SET group_arrived_at = now() - interval '30 minutes'
   WHERE id = v_res;

  PERFORM public.auto_start_due_events();
  SELECT count(*) INTO v_n FROM public.reservations
   WHERE id = v_res AND event_started_at IS NOT NULL AND status = 'in_progress';
  ASSERT v_n = 1,
    '[7] El evento NO arranco aunque el grupo llego y la hora ya paso';

  -- ════════════════════════════════════════════════════════════════
  -- 8. ZONA HORARIA (sql/813) — el mismo reloj, pero en TIJUANA.
  --    Un evento a las 20:00 de Tijuana son las 22:00 de CDMX. Con el
  --    error viejo, a las 20:00 de CDMX el sistema ya lo creia pasado y
  --    podia arrancarlo DOS HORAS ANTES. Aqui se pone el evento 1 h en el
  --    futuro REAL de Tijuana: no debe arrancar.
  -- ════════════════════════════════════════════════════════════════
  v_ts := now() + interval '60 minutes';
  UPDATE public.reservations
     SET event_tz   = 'America/Tijuana',
         event_date = (v_ts AT TIME ZONE 'America/Tijuana')::date,
         event_time = (to_char(v_ts AT TIME ZONE 'America/Tijuana', 'HH24:MI'))::time,
         group_arrived_at = now(), event_started_at = NULL, status = 'confirmed'
   WHERE id = v_res;

  PERFORM public.auto_start_due_events();
  SELECT count(*) INTO v_n FROM public.reservations
   WHERE id = v_res AND event_started_at IS NOT NULL;
  ASSERT v_n = 0,
    '[8] GRAVE: un evento de TIJUANA arranco antes de tiempo — sql/813 no sirvio';

  -- ════════════════════════════════════════════════════════════════
  -- 9. DESCANSOS — la matematica de tandas sobre un evento en curso
  -- ════════════════════════════════════════════════════════════════
  UPDATE public.reservations
     SET event_tz = 'America/Mexico_City', status = 'in_progress',
         event_started_at = now() - interval '44 minutes',
         break_type = 'A', hours_count = 3
   WHERE id = v_res;

  -- A las 44 min, el primer descanso (min 45) esta a 1 minuto: debe avisar
  PERFORM public.notify_break_transitions();
  SELECT count(*) INTO v_n FROM public.notifications
   WHERE data->>'reservation_id' = v_res::text AND type = 'break_starting_soon';
  ASSERT v_n >= 1,
    '[9] No aviso que el descanso estaba por empezar (tipo A, minuto 45)';

  RAISE EXCEPTION 'PRUEBA 817: TODO PASO (9/9) — aviso de 2h/1h/15min en eventos de noche, sin duplicados, el temporizador NO arranca antes de hora ni sin llegada, SI arranca cuando toca, un evento de Tijuana respeta su propia zona, y los descansos avisan a tiempo';
END
$prueba$;

ROLLBACK;
