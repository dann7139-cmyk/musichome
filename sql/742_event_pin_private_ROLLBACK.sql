-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK de sql/742 — PIN privado por evento
-- ═══════════════════════════════════════════════════════════════════════════
-- NO SE EJECUTA SALVO EMERGENCIA DELIBERADA.
--
-- ⚠️  ADVERTENCIA EXPLICITA: revertir esta migracion REABRE el oraculo de
--     validate_start_code (tres mensajes distintos que filtran la existencia
--     de cualquier reserva, sin comprobacion de identidad, sin rate limit) y
--     devuelve el PIN a reservations.arrival_code, que el proveedor puede
--     leer. Eso es lo que significa "rollback" aqui: restaurar el estado
--     anterior, vulnerabilidades incluidas.
--
-- FRENO: si ya existe cualquier PIN emitido, aborta. Borrar la tabla
-- invalidaria los codigos que los clientes ya tienen en la mano.
--
-- No toca sql/740 (las 5 columnas espejo se quedan; son inofensivas sin las
-- RPC). No toca release_half_on_arrival, payouts, comisiones ni nada
-- financiero.
--
-- NOTA SOBRE md5: los cuerpos restaurados son funcionalmente identicos a los
-- originales, pero su md5 puede diferir por el fin de linea del archivo
-- (el validate_start_code original tiene CRLF). Por eso las comprobaciones
-- de md5 al final son NOTICE informativos, no condiciones de abort.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

-- ───────────────────────────────────────────────────────────────────────────
-- FRENO
-- ───────────────────────────────────────────────────────────────────────────
DO $f$
DECLARE
  v_pins       INT;
  v_val        INT;
  v_entregados INT;
BEGIN
  IF to_regclass('public.event_access_codes') IS NULL THEN
    RAISE NOTICE 'event_access_codes no existe: sql/742 no esta aplicada. Nada que revertir.';
    RETURN;
  END IF;

  -- FRENO MAS SEVERO PRIMERO: PIN ya ENTREGADO al cliente.
  -- first_delivered_at no es un dato cualquiera: es la senal que gobierna la
  -- FASE D (dejar de aceptar arrival_code evento por evento). Destruirla
  -- perderia la unica evidencia de que la app del cliente ya es nueva, y
  -- haria retroceder la transicion sin que nadie se entere.
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema='public' AND table_name='event_access_codes'
                AND column_name='first_delivered_at') THEN
    EXECUTE 'SELECT count(*) FROM public.event_access_codes WHERE first_delivered_at IS NOT NULL'
      INTO v_entregados;
    IF v_entregados > 0 THEN
      RAISE EXCEPTION
        'FRENO: % eventos ya recibieron su PIN privado (first_delivered_at). Esos clientes tienen el PIN nuevo en la mano y esa marca gobierna la FASE D. Este rollback NO continua.', v_entregados;
    END IF;
  END IF;

  SELECT count(*) INTO v_pins FROM public.event_access_codes;
  IF v_pins > 0 THEN
    RAISE EXCEPTION
      'FRENO: hay % PIN emitidos. Borrarlos invalidaria codigos que los clientes ya tienen. Este rollback NO continua.', v_pins;
  END IF;

  -- Si ya hay PIN validados, revertir borraria la trazabilidad del hecho.
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema='public' AND table_name='reservations'
                AND column_name='pin_validated_at') THEN
    EXECUTE 'SELECT count(*) FROM public.reservations WHERE pin_validated_at IS NOT NULL' INTO v_val;
    IF v_val > 0 THEN
      RAISE EXCEPTION
        'FRENO: % reservaciones ya tienen pin_validated_at. Revertir dejaria funciones que no pueden explicar ese dato. Este rollback NO continua.', v_val;
    END IF;
  END IF;

  RAISE NOTICE 'FRENO OK — 0 PIN emitidos, 0 PIN validados';
END
$f$;

-- ───────────────────────────────────────────────────────────────────────────
-- 1. RESTAURAR LOS TRES CUERPOS ORIGINALES
-- ───────────────────────────────────────────────────────────────────────────

-- original md5 9815a981e6ee1ddac507b3a610679f24
CREATE OR REPLACE FUNCTION public.group_confirm_arrival(
  p_reservation_id uuid,
  p_lat double precision DEFAULT NULL::double precision,
  p_lng double precision DEFAULT NULL::double precision)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public
AS $$
DECLARE
  v_group UUID;
BEGIN
  v_group := public.reservation_group_if_owner(p_reservation_id);
  IF v_group IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_group_owner');
  END IF;
  RETURN public.release_half_on_arrival(p_reservation_id, p_lat, p_lng);
END;
$$;

-- original md5 d6036cea6335c15eacf7f43c30130eb0
CREATE OR REPLACE FUNCTION public.group_validate_start_code(p_reservation_id uuid, p_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public
AS $$
DECLARE
  v_group UUID;
BEGIN
  v_group := public.reservation_group_if_owner(p_reservation_id);
  IF v_group IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_group_owner');
  END IF;
  -- La comparación del código se delega tal cual: no se cambia el criterio.
  RETURN public.validate_start_code(p_reservation_id, p_code);
END;
$$;

-- original md5 f7a67ea3012728f173a6b4bb1619aa10
-- ⚠️ Esta version es la INSEGURA: sin comprobacion de identidad y con tres
--    mensajes distintos que filtran existencia. Se restaura a proposito.
CREATE OR REPLACE FUNCTION public.validate_start_code(p_reservation_id uuid, p_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public
AS $$
DECLARE
  v_stored_code TEXT;
BEGIN
  SELECT arrival_code
  INTO   v_stored_code
  FROM   reservations
  WHERE  id = p_reservation_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Reserva no encontrada');
  END IF;

  IF v_stored_code IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Esta reserva no tiene código de inicio asignado');
  END IF;

  IF v_stored_code <> p_code THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Código inválido');
  END IF;

  RETURN jsonb_build_object('ok', true);
END;
$$;

-- ───────────────────────────────────────────────────────────────────────────
-- 2. QUITAR LO QUE sql/742 CREO
-- ───────────────────────────────────────────────────────────────────────────
DROP FUNCTION IF EXISTS public.client_confirm_provider_arrival(uuid);
DROP FUNCTION IF EXISTS public.client_get_event_pin(uuid);
DROP FUNCTION IF EXISTS public._pin_registra_fallo(uuid, uuid);
DROP FUNCTION IF EXISTS public._event_pin_ensure(uuid);

DROP TABLE IF EXISTS public.event_pin_attempts;
DROP TABLE IF EXISTS public.event_access_codes;

-- ───────────────────────────────────────────────────────────────────────────
-- POSTCONDICIONES DEL ROLLBACK
-- ───────────────────────────────────────────────────────────────────────────
DO $post$
DECLARE
  v_n   INT;
  v_txt TEXT;
  r     RECORD;
BEGIN
  IF to_regclass('public.event_access_codes') IS NOT NULL
     OR to_regclass('public.event_pin_attempts') IS NOT NULL THEN
    RAISE EXCEPTION 'Quedo alguna tabla del PIN. Abortando.';
  END IF;

  FOR r IN SELECT unnest(ARRAY['public._event_pin_ensure(uuid)',
                               'public._pin_registra_fallo(uuid,uuid)',
                               'public.client_get_event_pin(uuid)',
                               'public.client_confirm_provider_arrival(uuid)']) AS f
  LOOP
    IF to_regprocedure(r.f) IS NOT NULL THEN
      RAISE EXCEPTION 'Quedo la funcion %. Abortando.', r.f;
    END IF;
  END LOOP;

  -- Las tres restauradas existen y la app las puede llamar
  FOR r IN SELECT unnest(ARRAY['public.group_confirm_arrival(uuid,double precision,double precision)',
                               'public.group_validate_start_code(uuid,text)',
                               'public.validate_start_code(uuid,text)']) AS f
  LOOP
    IF to_regprocedure(r.f) IS NULL THEN
      RAISE EXCEPTION 'Falta la funcion restaurada %. Abortando.', r.f;
    END IF;
    IF NOT has_function_privilege('authenticated', r.f, 'EXECUTE') THEN
      RAISE EXCEPTION 'authenticated no puede ejecutar % tras el rollback. Abortando.', r.f;
    END IF;
  END LOOP;

  -- La cadena original quedo reconectada
  SELECT p.prosrc INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='group_validate_start_code' LIMIT 1;
  IF v_txt NOT LIKE '%validate_start_code%' THEN
    RAISE EXCEPTION 'group_validate_start_code no volvio a delegar en la primitiva. Abortando.';
  END IF;

  SELECT p.prosrc INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='group_confirm_arrival' LIMIT 1;
  IF v_txt NOT LIKE '%release_half_on_arrival%' THEN
    RAISE EXCEPTION 'group_confirm_arrival no volvio a delegar en la primitiva. Abortando.';
  END IF;
  IF v_txt LIKE '%arrival_evidence%' THEN
    RAISE EXCEPTION 'group_confirm_arrival sigue sellando evidencia. Abortando.';
  END IF;

  -- Nada financiero cambio
  FOR r IN SELECT * FROM (VALUES
      ('release_group_earnings_atomic', '5446941b2d5ed0526ae00b191ef00b52'),
      ('release_half_on_arrival',       '1da363cc946cfef3df34d88c0f1c9f68'),
      ('reservation_group_if_owner',    '4eb78870e482b7d21d5530e75ef6ff36'),
      ('mark_abandoned_reservations',   'f0b19e158e4069599874df38182b3dd6')
    ) AS t(nombre, md5_esperado)
  LOOP
    SELECT md5(p.prosrc) INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname=r.nombre LIMIT 1;
    IF v_txt IS DISTINCT FROM r.md5_esperado THEN
      RAISE EXCEPTION 'La funcion % cambio durante el rollback. Abortando.', r.nombre;
    END IF;
  END LOOP;

  -- sql/740 intacta
  SELECT count(*) INTO v_n FROM information_schema.columns
   WHERE table_schema='public' AND table_name='reservations'
     AND column_name IN ('arrival_evidence','arrival_confirmed_by','pin_validated_at','started_by','ended_by');
  IF v_n <> 5 THEN
    RAISE EXCEPTION 'Este rollback no debe tocar sql/740 y hay % de 5 columnas. Abortando.', v_n;
  END IF;

  -- Canarios
  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
   WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated');
  IF v_n <> 0 THEN RAISE EXCEPTION 'C5: TRUNCATE anon/auth = %. Abortando.', v_n; END IF;

  SELECT count(*) INTO v_n FROM pg_class
   WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity;
  IF v_n <> 0 THEN RAISE EXCEPTION 'C7: % tablas sin RLS. Abortando.', v_n; END IF;

  -- md5 informativos de los cuerpos restaurados
  FOR r IN SELECT * FROM (VALUES
      ('group_confirm_arrival',     '9815a981e6ee1ddac507b3a610679f24'),
      ('group_validate_start_code', 'd6036cea6335c15eacf7f43c30130eb0'),
      ('validate_start_code',       'f7a67ea3012728f173a6b4bb1619aa10')
    ) AS t(nombre, md5_original)
  LOOP
    SELECT md5(p.prosrc) INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname=r.nombre LIMIT 1;
    IF v_txt = r.md5_original THEN
      RAISE NOTICE '% restaurada con md5 IDENTICO al original', r.nombre;
    ELSE
      RAISE NOTICE '% restaurada funcionalmente; md5 % != % (diferencia de fin de linea)',
        r.nombre, v_txt, r.md5_original;
    END IF;
  END LOOP;

  RAISE NOTICE 'ROLLBACK de sql/742 OK — 2 tablas y 4 funciones eliminadas, 3 cuerpos restaurados';
END
$post$;

COMMIT;
