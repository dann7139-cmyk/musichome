-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK de sql/744 — senal antifraude pin_brute_force
-- ═══════════════════════════════════════════════════════════════════════════
-- NO SE EJECUTA SALVO EMERGENCIA DELIBERADA.
--
-- ⚠️  ADVERTENCIA: revertir esta migracion VUELVE A DEJAR INERTE la senal
--     antifraude del PIN. El rate limit seguira funcionando (el bloqueo se
--     aplica y el intento siguiente se rechaza), pero una fuerza bruta
--     dejara de dejar rastro en fraud_signals, porque el cuerpo restaurado
--     llama a log_fraud_signal, cuya allowlist no incluye 'pin_brute_force'
--     y devuelve invalid_signal_type en silencio. Eso es exactamente el
--     defecto que sql/743 detecto en su asercion #92.
--
-- NO toca log_fraud_signal, ni su allowlist, ni su ACL.
-- NO toca sql/740 ni sql/742. NO toca event_access_codes.
-- NO borra ninguna fila de fraud_signals: las senales ya emitidas se quedan.
-- NO toca nada financiero.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- FRENOS (dos, explicitos)
-- ─────────────────────────────────────────────────────────────────────────────
--   FRENO 1 — signal_emitted_at con datos.
--     Si alguna fila ya tiene la llave sellada, hay un episodio de bloqueo
--     vivo que YA emitio su senal. Quitar la columna borraria esa marca y el
--     siguiente fallo del mismo episodio volveria a emitir, duplicando la
--     senal. Aborta.
--
--   FRENO 2 — senales pin_brute_force ya existentes.
--     Si fraud_signals ya tiene senales de este tipo, hubo episodios reales.
--     Revertir dejaria esas filas en la tabla sin ninguna funcion capaz de
--     producirlas ni de explicarlas, y sin la llave de correlacion. Es
--     perdida de trazabilidad silenciosa. Aborta.
--
--   Los dos frenos se pueden revisar antes con:
--     SELECT count(*) FROM public.event_pin_attempts WHERE signal_emitted_at IS NOT NULL;
--     SELECT count(*) FROM public.fraud_signals WHERE signal_type = 'pin_brute_force';
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

DO $frenos$
DECLARE
  v_sellados INT;
  v_senales  INT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema='public' AND table_name='event_pin_attempts'
                    AND column_name='signal_emitted_at') THEN
    RAISE NOTICE 'signal_emitted_at no existe: sql/744 no esta aplicada. Nada que revertir.';
    RETURN;
  END IF;

  -- FRENO 1
  EXECUTE 'SELECT count(*) FROM public.event_pin_attempts WHERE signal_emitted_at IS NOT NULL'
    INTO v_sellados;
  IF v_sellados > 0 THEN
    RAISE EXCEPTION
      'FRENO 1: % episodios de bloqueo tienen la llave signal_emitted_at sellada. Quitar la columna haria que el siguiente fallo del mismo episodio volviera a emitir senal (duplicado). Este rollback NO continua.', v_sellados;
  END IF;

  -- FRENO 2
  SELECT count(*) INTO v_senales
    FROM public.fraud_signals WHERE signal_type = 'pin_brute_force';
  IF v_senales > 0 THEN
    RAISE EXCEPTION
      'FRENO 2: fraud_signals ya tiene % senales pin_brute_force, es decir hubo episodios reales. Revertir dejaria esas filas sin funcion capaz de producirlas ni llave de correlacion. Este rollback NO continua.', v_senales;
  END IF;

  RAISE NOTICE 'FRENOS OK — 0 llaves selladas, 0 senales pin_brute_force emitidas';
END
$frenos$;

-- ───────────────────────────────────────────────────────────────────────────
-- RESTAURAR EL CUERPO ANTERIOR (md5 48d405cfe7956821870278d95590416d)
-- ───────────────────────────────────────────────────────────────────────────
-- ⚠️ Esta version llama a log_fraud_signal, que RECHAZA 'pin_brute_force'.
--    La senal queda inerte otra vez, a proposito: es el estado anterior.
CREATE OR REPLACE FUNCTION public._pin_registra_fallo(p_reservation_id uuid, p_uid uuid)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_max      integer  := 5;
  v_ventana  interval := interval '15 minutes';
  v_bloqueo  interval := interval '15 minutes';
  v_count    integer;
BEGIN
  INSERT INTO public.event_pin_attempts AS a
    (reservation_id, failed_count, window_start, last_attempt_at)
  VALUES (p_reservation_id, 1, now(), now())
  ON CONFLICT (reservation_id) DO UPDATE
    SET failed_count    = CASE WHEN a.window_start < now() - v_ventana THEN 1
                               ELSE a.failed_count + 1 END,
        window_start    = CASE WHEN a.window_start < now() - v_ventana THEN now()
                               ELSE a.window_start END,
        last_attempt_at = now()
  RETURNING a.failed_count INTO v_count;

  IF COALESCE(v_count, 0) >= v_max THEN
    UPDATE public.event_pin_attempts
       SET locked_until = now() + v_bloqueo
     WHERE reservation_id = p_reservation_id;

    IF p_uid IS NOT NULL THEN
      PERFORM public.log_fraud_signal(
        p_uid,
        'pin_brute_force',
        jsonb_build_object(
          'reservation_id', p_reservation_id,
          'failed_count',   v_count,
          'locked_minutes', 15));
    END IF;
  END IF;
END
$$;

REVOKE ALL ON FUNCTION public._pin_registra_fallo(uuid, uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public._pin_registra_fallo(uuid, uuid) FROM anon;
REVOKE ALL ON FUNCTION public._pin_registra_fallo(uuid, uuid) FROM authenticated;

-- ───────────────────────────────────────────────────────────────────────────
-- QUITAR LA COLUMNA
-- ───────────────────────────────────────────────────────────────────────────
ALTER TABLE public.event_pin_attempts DROP COLUMN IF EXISTS signal_emitted_at;

-- ───────────────────────────────────────────────────────────────────────────
-- POSTCONDICIONES DEL ROLLBACK
-- ───────────────────────────────────────────────────────────────────────────
DO $post$
DECLARE
  v_n   INT;
  v_txt TEXT;
  r     RECORD;
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema='public' AND table_name='event_pin_attempts'
                AND column_name='signal_emitted_at') THEN
    RAISE EXCEPTION 'signal_emitted_at sigue existiendo. Abortando.';
  END IF;

  -- La tabla conserva sus 5 columnas originales de sql/742
  SELECT count(*) INTO v_n
    FROM information_schema.columns
   WHERE table_schema='public' AND table_name='event_pin_attempts'
     AND column_name IN ('reservation_id','failed_count','window_start',
                         'last_attempt_at','locked_until');
  IF v_n <> 5 THEN
    RAISE EXCEPTION 'event_pin_attempts perdio columnas de sql/742 (% de 5). Abortando.', v_n;
  END IF;

  -- La funcion existe, con su firma, SECDEF y search_path
  IF to_regprocedure('public._pin_registra_fallo(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION 'Desaparecio _pin_registra_fallo. Abortando.';
  END IF;
  SELECT COALESCE(array_to_string(p.proconfig,','),'') INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='_pin_registra_fallo';
  IF v_txt NOT LIKE 'search_path=pg_catalog%' THEN
    RAISE EXCEPTION 'search_path quedo en %. Abortando.', v_txt;
  END IF;

  -- Sigue inalcanzable para la app
  IF has_function_privilege('anon','public._pin_registra_fallo(uuid,uuid)','EXECUTE')
     OR has_function_privilege('authenticated','public._pin_registra_fallo(uuid,uuid)','EXECUTE') THEN
    RAISE EXCEPTION '_pin_registra_fallo quedo ejecutable por la app. Abortando.';
  END IF;

  -- El cuerpo restaurado ya NO menciona la llave de idempotencia
  SELECT p.prosrc INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='_pin_registra_fallo';
  IF v_txt LIKE '%signal_emitted_at%' THEN
    RAISE EXCEPTION 'El cuerpo restaurado sigue usando signal_emitted_at. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%log_fraud_signal%' THEN
    RAISE EXCEPTION 'El cuerpo restaurado no volvio a la via de log_fraud_signal. Abortando.';
  END IF;

  -- log_fraud_signal intacta
  SELECT md5(p.prosrc) INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='log_fraud_signal' LIMIT 1;
  IF v_txt <> '1611fbd8ad69a36be615312d546c5aad' THEN
    RAISE EXCEPTION 'log_fraud_signal cambio durante el rollback. Abortando.';
  END IF;

  -- Nada financiero cambio
  FOR r IN SELECT * FROM (VALUES
      ('release_group_earnings_atomic', '5446941b2d5ed0526ae00b191ef00b52'),
      ('release_half_on_arrival',       '1da363cc946cfef3df34d88c0f1c9f68'),
      ('reservation_group_if_owner',    '4eb78870e482b7d21d5530e75ef6ff36'),
      ('group_validate_start_code',     'd6f853991dfd48ebef30c3cbc55c1942')
    ) AS t(nombre, md5_esperado)
  LOOP
    SELECT md5(p.prosrc) INTO v_txt
      FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname=r.nombre LIMIT 1;
    IF v_txt IS DISTINCT FROM r.md5_esperado THEN
      RAISE EXCEPTION 'La funcion % cambio durante el rollback. Abortando.', r.nombre;
    END IF;
  END LOOP;

  -- Tablas del PIN siguen cerradas y los canarios en pie
  FOR r IN
    SELECT t.tabla, g.rol
      FROM unnest(ARRAY['event_access_codes','event_pin_attempts']) AS t(tabla)
     CROSS JOIN unnest(ARRAY['anon','authenticated','service_role']) AS g(rol)
  LOOP
    IF has_table_privilege(r.rol, ('public.' || r.tabla)::regclass, 'SELECT') THEN
      RAISE EXCEPTION 'La tabla % quedo legible por %. Abortando.', r.tabla, r.rol;
    END IF;
  END LOOP;

  SELECT count(*) INTO v_n FROM pg_class
   WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity;
  IF v_n <> 0 THEN RAISE EXCEPTION 'C7: % tablas sin RLS. Abortando.', v_n; END IF;

  RAISE NOTICE 'ROLLBACK de sql/744 OK — columna quitada y cuerpo anterior restaurado (senal inerte otra vez)';
END
$post$;

COMMIT;
