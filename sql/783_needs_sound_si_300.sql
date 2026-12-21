-- ═══════════════════════════════════════════════════════════════════════════
-- sql/783 — `si_300` DEJA DE SER UN VALOR QUE LA BASE RECHAZA
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EL DEFECTO
--   `chk_needs_sound` admitia hasta 'si_200', pero DOS pantallas ofrecen
--   'si_300' al cliente y lo escriben tal cual en `quotes.needs_sound`:
--     · QuoteFormScreen (el formulario normal de cotizacion) — linea 83 lo
--       ofrece, linea 551 lo escribe. Esto NO es nuevo del armador: lleva ahi
--       desde antes y cualquier cliente que eligiera "Si, 300+" en una
--       cotizacion normal reventaba contra el CHECK.
--     · PartyRequest (Arma mi fiesta) — misma lista.
--   Las claves i18n `soundOptions.si_300` existen en los dos idiomas y
--   QuoteFormScreen ya mapea si_300 -> 300 en su `capMap`, asi que el producto
--   SIEMPRE quiso ofrecerlo: lo que faltaba era el dominio en la base.
--
--   Por eso se AMPLIA el dominio en vez de quitar la opcion de dos pantallas.
--   Ampliar un CHECK es estrictamente mas permisivo: ninguna fila existente
--   puede violarlo.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LA PARTE QUE SE OLVIDA, Y QUE SERIA EL VERDADERO BUG
-- ─────────────────────────────────────────────────────────────────────────────
--   Ampliar el CHECK a secas habria dejado un hueco peor que el original:
--   SEIS funciones tratan 'si_200' como el tope del sonido, en dos patrones.
--
--   a) DISPARO DE REVISION — `needs_sound IN ('si_200','si')`
--      admin_alerts, admin_get_event_detail, admin_get_events_needing_review,
--      event_needs_admin_review y get_sound_coordination_partner.
--      Sin tocarlas, un evento que pide sonido para 300 personas dejaria de
--      marcarse para revision, justo el que mas la necesita.
--
--   b) ORDEN DE SEVERIDAD — `CASE needs_sound WHEN 'si_200' THEN 4 ...`
--      admin_get_event_detail, admin_get_events_needing_review y
--      client_get_event_sound_context usan ese CASE para quedarse con el
--      requerimiento MAS exigente del evento. Con si_300 fuera del CASE caia en
--      el ELSE 0, o sea que un evento con 300 y otro con 50 habria reportado
--      el de 50 como el mayor.
--
--   Se parchean las 6 con replace() sobre su propio prosrc, respetando el
--   lenguaje real de cada una: `event_needs_admin_review` es LANGUAGE sql, no
--   plpgsql, y reconstruirla como plpgsql la rompe (error 42601).
--   Tambien se conservan volatilidad, SECURITY DEFINER y search_path.
--
-- APLICADO EN PRODUCCION EL 2026-12-21.
--   Ensayo previo en transaccion revertida: 6 funciones parcheadas, 0 escapadas,
--   CHECK ampliado y `event_needs_admin_review` ejecutada sin error.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

SAVEPOINT s783_en_transaccion;
RELEASE SAVEPOINT s783_en_transaccion;

DO $pre$
DECLARE v_n INT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                  WHERE conrelid='public.quotes'::regclass AND conname='chk_needs_sound') THEN
    RAISE EXCEPTION 'Precondicion: no existe chk_needs_sound. Abortando.';
  END IF;
  IF (SELECT pg_get_constraintdef(oid) FROM pg_constraint
       WHERE conrelid='public.quotes'::regclass AND conname='chk_needs_sound') LIKE '%si_300%' THEN
    RAISE EXCEPTION 'Precondicion: el CHECK ya admite si_300. Nada que hacer. Abortando.';
  END IF;

  SELECT count(*) INTO v_n FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.prosrc LIKE '%si_200%';
  IF v_n <> 6 THEN
    RAISE EXCEPTION 'Precondicion: esperaba 6 funciones con si_200 y hay %. Reauditar. Abortando.', v_n;
  END IF;
END
$pre$;

-- ── 1. Ampliar el dominio ───────────────────────────────────────────────────
ALTER TABLE public.quotes DROP CONSTRAINT chk_needs_sound;
ALTER TABLE public.quotes ADD CONSTRAINT chk_needs_sound CHECK (
  needs_sound IS NULL OR needs_sound = ANY (ARRAY[
    'no_group_brings','si_50','si_100','si_200','si_300','si','no','ya_tengo'])
);

-- ── 2. Que si_300 dispare revision y ordene POR ENCIMA de si_200 ────────────
DO $s$
DECLARE r RECORD; v_new TEXT; v_n INT := 0;
BEGIN
  FOR r IN
    SELECT p.proname, p.prosrc, l.lanname,
           pg_get_function_arguments(p.oid) AS args_def,
           pg_get_function_result(p.oid)    AS ret,
           p.prosecdef,
           CASE p.provolatile WHEN 'i' THEN ' IMMUTABLE' WHEN 's' THEN ' STABLE' ELSE '' END AS vol,
           COALESCE((SELECT ' SET search_path TO ' || string_agg(quote_ident(split_part(c,'=',2)), ', ')
                       FROM unnest(p.proconfig) c WHERE c LIKE 'search\_path=%'), '') AS sp
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      JOIN pg_language  l ON l.oid = p.prolang
     WHERE n.nspname = 'public' AND p.prosrc LIKE '%si_200%'
  LOOP
    v_new := r.prosrc;
    v_new := replace(v_new, '''si_200'', ''si''', '''si_300'', ''si_200'', ''si''');
    v_new := replace(v_new, '''si_200'',''si''',  '''si_300'',''si_200'',''si''');
    v_new := replace(v_new,
      'WHEN ''si_200'' THEN 4 WHEN ''si_100'' THEN 3 WHEN ''si_50'' THEN 2 WHEN ''si'' THEN 1 ELSE 0 END',
      'WHEN ''si_300'' THEN 5 WHEN ''si_200'' THEN 4 WHEN ''si_100'' THEN 3 WHEN ''si_50'' THEN 2 WHEN ''si'' THEN 1 ELSE 0 END');

    IF v_new = r.prosrc THEN
      RAISE EXCEPTION 'No cambio nada en %: el patron no coincide. Abortando.', r.proname;
    END IF;

    EXECUTE format('CREATE OR REPLACE FUNCTION public.%I(%s) RETURNS %s LANGUAGE %s%s%s%s AS %L',
      r.proname, r.args_def, r.ret, r.lanname, r.vol,
      CASE WHEN r.prosecdef THEN ' SECURITY DEFINER' ELSE '' END, r.sp, v_new);
    v_n := v_n + 1;
  END LOOP;

  IF v_n <> 6 THEN
    RAISE EXCEPTION 'Esperaba parchear 6 y parchee %. Abortando.', v_n;
  END IF;
END
$s$;

-- ── VERIFICACION ────────────────────────────────────────────────────────────
DO $post$
DECLARE v_mal INT;
BEGIN
  IF (SELECT pg_get_constraintdef(oid) FROM pg_constraint
       WHERE conrelid='public.quotes'::regclass AND conname='chk_needs_sound') NOT LIKE '%si_300%' THEN
    RAISE EXCEPTION 'Verificacion: el CHECK no quedo ampliado. Abortando.';
  END IF;

  SELECT count(*) INTO v_mal FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.prosrc LIKE '%si_200%' AND p.prosrc NOT LIKE '%si_300%';
  IF v_mal > 0 THEN
    RAISE EXCEPTION 'Verificacion: a % funcion(es) se le escapo si_300. Abortando.', v_mal;
  END IF;

  -- La de LANGUAGE sql tiene que seguir ejecutandose: si se reconstruyo con el
  -- lenguaje equivocado, esto revienta con 42601 aqui y no en produccion.
  PERFORM public.event_needs_admin_review(gen_random_uuid());

  RAISE NOTICE 'sql/783 OK.';
END
$post$;

COMMIT;
