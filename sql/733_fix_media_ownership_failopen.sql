-- ═══════════════════════════════════════════════════════════════════════════
-- sql/733 — ETAPA 3.6E: cierra el guard fail-open de las 2 RPC de media
-- ═══════════════════════════════════════════════════════════════════════════
-- ALCANCE EXACTO Y CERRADO: dos funciones, ni una mas.
--   · public.update_group_photo(uuid,text)
--   · public.update_group_video(uuid,text)
-- No reutiliza sql/728 ni toca ninguna de las 20 funciones de 3.6C.
--
-- ── EL DEFECTO ─────────────────────────────────────────────────────────────
-- Las dos usan la MISMA forma fail-open que sql/722 corrigio en el catalogo
-- comercial — la tercera forma sintactica de la familia, la que el canario
-- 727/732 no veia porque solo buscaba `NOT IN` y `<>`:
--
--     SELECT role INTO v_caller_role FROM public.profiles WHERE id = auth.uid();
--     IF NOT (
--       v_group.owner_id = auth.uid()
--       OR v_caller_role = 'admin'
--       OR (v_caller_role = 'admin_ops' AND country_code_of(...) = admin_ops_country())
--     ) THEN
--       RETURN not_owner;
--     END IF;
--
-- Con `anon`, auth.uid() es NULL, no hay fila en profiles y v_caller_role
-- queda NULL, asi que los tres terminos son NULL:
--     NOT (NULL OR NULL OR NULL)  ->  NULL
-- y un IF sobre NULL **NO ENTRA**: el rechazo se salta y la ejecucion sigue
-- hasta el UPDATE de `groups`. El mismo agujero lo abre un `authenticated`
-- SIN fila en `profiles` o con `role` NULL que no sea el dueño.
--
-- Verificado que NO lo frena ninguna otra capa:
--   · Son SECURITY DEFINER de `postgres`, asi que RLS no aplica y los
--     privilegios por columna de sql/726 tampoco.
--   · El trigger `trg_00_guard_platform_columns` de 3.6B no lo detiene:
--     `photo_status`/`video_status` SI estan en su lista, pero el trigger
--     tiene rama de backend y estas funciones corren como postgres;
--     `profile_image`/`promo_video` no estan en su lista siquiera.
-- Efecto real: cualquiera puede reemplazar la foto de perfil y el video
-- promocional de cualquier grupo. No es dinero, pero es defacement.
--
-- ── NOTA PARA QUIEN AUDITE ESTO DESPUES ────────────────────────────────────
-- `public.admin_ops_country()` se llama SIN argumentos y eso es CORRECTO:
-- sql/627 la define como `admin_ops_country(p_uid uuid DEFAULT auth.uid())`.
-- `to_regprocedure('public.admin_ops_country()')` devuelve NULL porque
-- to_regprocedure NO considera los argumentos por defecto — exige
-- coincidencia exacta de tipos. No concluir de ahi que la funcion falta:
-- 44 funciones del esquema la llaman asi y todas resuelven bien.
-- Es la segunda trampa de to_regprocedure en este proyecto; la primera fue
-- que tampoco acepta nombres de parametro (abortó sql/730 v2).
--
-- ── EL ARREGLO (minimo, solo el guard) ─────────────────────────────────────
-- Mismo patron positivo que quedo en el catalogo con sql/722:
--   1. el rol va en el WHERE como LISTA BLANCA, asi que v_caller_role solo
--      puede ser 'admin', 'admin_ops' o NULL;
--   2. la autorizacion es una asignacion POSITIVA a un booleano;
--   3. el rechazo es `IS NOT TRUE`, que trata NULL como no autorizado.
-- El chequeo de dueño queda FUERA de la dependencia de `profiles`, igual que
-- en el catalogo: un propietario legitimo administra su grupo aunque su
-- perfil no exista o su `role` sea NULL.
--
-- NO se cambia nada de la logica de foto/video: ni las columnas que escribe,
-- ni el `v_status` (approved para admin/admin_ops, pending para el resto),
-- ni el EXECUTE defensivo de `photo_status`, ni los tipos de retorno
-- (update_group_photo devuelve jsonb y update_group_video devuelve json:
-- son distintos y se conservan tal cual).
--
-- ROLLBACK: sql/733_fix_media_ownership_failopen_ROLLBACK.sql
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

CREATE TEMP TABLE _m733 (
  n        INT PRIMARY KEY,
  firma    TEXT NOT NULL,
  md5_orig TEXT NOT NULL,
  retorna  TEXT NOT NULL
) ON COMMIT DROP;

INSERT INTO _m733 (n, firma, md5_orig, retorna) VALUES
 (1,'public.update_group_photo(uuid,text)','6beb732eb2941a3772c136a84966f092','jsonb'),
 (2,'public.update_group_video(uuid,text)','1dfbabb0f087b9afe7da255ef199b57e','json');

CREATE TEMP TABLE _b733 (k TEXT PRIMARY KEY, v TEXT) ON COMMIT DROP;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 0 — PREFLIGHT: firma, owner, SECDEF, retorno y md5 anclado
-- ═══════════════════════════════════════════════════════════════════════════
DO $p0$
DECLARE
  r    RECORD;
  v_n  INT;
  v_m  TEXT;
BEGIN
  SELECT count(*) INTO v_n FROM _m733;
  IF v_n <> 2 THEN
    RAISE EXCEPTION 'El manifiesto de 3.6E tiene % filas, esperaba exactamente 2. Abortando.', v_n;
  END IF;

  FOR r IN SELECT * FROM _m733 ORDER BY n LOOP
    IF to_regprocedure(r.firma) IS NULL THEN
      RAISE EXCEPTION 'La firma % no existe. Abortando sin tocar nada.', r.firma;
    END IF;
    IF NOT (SELECT prosecdef FROM pg_proc WHERE oid = to_regprocedure(r.firma)) THEN
      RAISE EXCEPTION '% no es SECURITY DEFINER. Abortando.', r.firma;
    END IF;
    IF (SELECT proowner FROM pg_proc WHERE oid = to_regprocedure(r.firma)) <> 'postgres'::regrole THEN
      RAISE EXCEPTION '% no es de postgres. Abortando.', r.firma;
    END IF;
    IF (SELECT prorettype FROM pg_proc WHERE oid = to_regprocedure(r.firma))::regtype::text <> r.retorna THEN
      RAISE EXCEPTION '% devuelve % y el manifiesto dice %. Abortando.',
        r.firma, (SELECT prorettype FROM pg_proc WHERE oid = to_regprocedure(r.firma))::regtype::text, r.retorna;
    END IF;
    -- ANTI-DRIFT
    SELECT md5(prosrc) INTO v_m FROM pg_proc WHERE oid = to_regprocedure(r.firma);
    IF v_m IS DISTINCT FROM r.md5_orig THEN
      RAISE EXCEPTION 'DRIFT en %: md5 actual % != auditado %. El cuerpo cambio despues del analisis; 733 NO lo reescribe a ciegas. Abortando.',
        r.firma, v_m, r.md5_orig;
    END IF;
    -- hoy el defecto esta presente: es la premisa de esta migracion
    IF (SELECT prosrc FROM pg_proc WHERE oid = to_regprocedure(r.firma)) NOT LIKE '%IF NOT (%' THEN
      RAISE EXCEPTION '% ya no tiene el patron IF NOT (...): 3.6E no aplica. Abortando.', r.firma;
    END IF;
  END LOOP;

  -- linea base de TODO lo que 3.6E no debe mover (de 3.6A/B/C/D y 722)
  INSERT INTO _b733(k,v) VALUES
   ('guards_730',  (SELECT count(*)::text FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
                     WHERE ns.nspname='public' AND p.prosecdef
                       AND p.prosrc ~* 'AND role IN \([[:space:]]*''admin'
                       AND p.prosrc ~* 'IF[[:space:]]+v_[a-z_]+[[:space:]]+IS NULL[[:space:]]+THEN')),
   ('truncate',    (SELECT count(*)::text FROM information_schema.role_table_grants
                     WHERE table_schema='public' AND privilege_type='TRUNCATE'
                       AND grantee IN ('anon','authenticated'))),
   ('secdef_anon', (SELECT count(*)::text FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
                     WHERE ns.nspname='public' AND p.prosecdef
                       AND has_function_privilege('anon', p.oid, 'EXECUTE'))),
   ('cols_groups', (SELECT count(*)::text FROM information_schema.column_privileges
                     WHERE table_schema='public' AND table_name='groups'
                       AND privilege_type='UPDATE' AND grantee='authenticated')),
   ('trigger_36b', COALESCE((SELECT tgenabled::text FROM pg_trigger
                              WHERE tgrelid='public.groups'::regclass
                                AND tgname='trg_00_guard_platform_columns'),'AUSENTE')),
   ('md5_catalogo',(SELECT md5(prosrc) FROM pg_proc
                     WHERE oid = to_regprocedure('public.set_group_commercial_catalog(uuid,numeric,numeric,numeric,integer,numeric)'))),
   ('grupos',      (SELECT count(*)::text FROM public.groups)),
   ('wallet_n',    (SELECT count(*)::text FROM public.wallet_transactions)),
   ('wallet_sum',  (SELECT COALESCE(sum(amount),0)::text FROM public.wallet_transactions)),
   ('fotos_set',   (SELECT count(*)::text FROM public.groups WHERE profile_image IS NOT NULL)),
   ('videos_set',  (SELECT count(*)::text FROM public.groups WHERE promo_video IS NOT NULL));

  IF (SELECT v FROM _b733 WHERE k='guards_730') <> '54' THEN
    RAISE EXCEPTION 'Los guards fail-closed de 730 son % y no 54: la base no esta en el estado esperado. Abortando.',
      (SELECT v FROM _b733 WHERE k='guards_730');
  END IF;
  IF (SELECT v FROM _b733 WHERE k='trigger_36b') <> 'O' THEN
    RAISE EXCEPTION 'El trigger de 3.6B no esta habilitado. Abortando.';
  END IF;

  -- informativo: 3.6E es independiente del orden respecto a 728
  RAISE NOTICE 'PASO 0 OK — 2/2 firmas, owner postgres, SECDEF, retornos jsonb/json, md5 anclados. TRUNCATE=% (252 = 728 sin aplicar, 0 = 728 ya aplicada)',
    (SELECT v FROM _b733 WHERE k='truncate');
END
$p0$;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 1 — transformar SOLO el guard de las 2
-- ═══════════════════════════════════════════════════════════════════════════
-- Cuatro sustituciones de UNA SOLA LINEA por funcion, cada una exigida
-- EXACTAMENTE 1 vez (verificadas en produccion: 5/5 anclas unicas en ambas,
-- y los dos cuerpos son LF puro). Anclas de una linea para que un CRLF
-- futuro no pueda romper el anclaje.
--
--   A  DECLARE  : agrega v_permitido BOOLEAN
--   B  lookup   : mete la LISTA BLANCA en el WHERE
--   C  IF NOT ( : pasa a asignacion POSITIVA
--   D  ) THEN   : cierra la asignacion y rechaza con IS NOT TRUE
--
-- El resultado deja el guard asi:
--
--   SELECT p.role INTO v_caller_role
--     FROM public.profiles p
--    WHERE p.id = auth.uid()
--      AND p.role IN ('admin', 'admin_ops');
--   ...
--   v_permitido :=
--     v_group.owner_id = auth.uid()
--     OR v_caller_role = 'admin'
--     OR (v_caller_role = 'admin_ops' AND ... = public.admin_ops_country())
--   ;
--   IF v_permitido IS NOT TRUE THEN
--     RETURN ... 'not_owner';
--   END IF;
--
-- Tabla de verdad resultante (NULL solo puede venir del lookup):
--   dueño con perfil      -> TRUE  OR ...        = TRUE  -> PERMITIDO
--   dueño SIN perfil      -> TRUE  OR NULL ...   = TRUE  -> PERMITIDO  (clave)
--   dueño con role NULL   -> TRUE  OR NULL ...   = TRUE  -> PERMITIDO  (clave)
--   admin                 -> FALSE OR TRUE       = TRUE  -> PERMITIDO
--   admin_ops mismo pais  -> FALSE OR FALSE OR TRUE      -> PERMITIDO
--   admin_ops otro pais   -> FALSE OR FALSE OR FALSE = FALSE -> RECHAZADO
--   authenticated ajeno   -> FALSE OR NULL OR NULL = NULL -> RECHAZADO (IS NOT TRUE)
--   ajeno SIN perfil      -> FALSE OR NULL OR NULL = NULL -> RECHAZADO
--   ajeno con role NULL   -> FALSE OR NULL OR NULL = NULL -> RECHAZADO
--   anon (uid NULL)       -> NULL  OR NULL OR NULL = NULL -> RECHAZADO
-- Las 4 primeras filas son EXACTAMENTE el comportamiento legitimo que ya
-- pretendia el guard original. Lo unico que cambia son las 4 ultimas, que
-- antes se colaban por NULL.
DO $p1$
DECLARE
  r     RECORD;
  v_def TEXT;
  v_anc TEXT;
  v_n   INT;
  v_src TEXT;
BEGIN
  FOR r IN SELECT * FROM _m733 ORDER BY n LOOP
    SELECT pg_get_functiondef(oid) INTO v_def FROM pg_proc WHERE oid = to_regprocedure(r.firma);

    -- ── A) DECLARE: v_permitido ──────────────────────────────────────────
    v_anc := '  v_status      TEXT;';
    v_n := (length(v_def) - length(replace(v_def, v_anc, ''))) / length(v_anc);
    IF v_n <> 1 THEN
      RAISE EXCEPTION '%: el ancla A aparece % veces, esperaba 1. Abortando 3.6E completa.', r.firma, v_n;
    END IF;
    v_def := replace(v_def, v_anc, v_anc || chr(10) || '  v_permitido   BOOLEAN;');

    -- ── B) lookup con lista blanca ───────────────────────────────────────
    -- Con la lista blanca, v_caller_role solo puede valer 'admin',
    -- 'admin_ops' o NULL. Eso NO altera el v_status de mas abajo: antes un
    -- rol 'group' daba FALSE en el CASE y ahora da NULL, y el CASE cae en el
    -- mismo ELSE 'pending'.
    v_anc := '  SELECT role INTO v_caller_role FROM public.profiles WHERE id = auth.uid();';
    v_n := (length(v_def) - length(replace(v_def, v_anc, ''))) / length(v_anc);
    IF v_n <> 1 THEN
      RAISE EXCEPTION '%: el ancla B aparece % veces, esperaba 1. Abortando 3.6E completa.', r.firma, v_n;
    END IF;
    v_def := replace(v_def, v_anc,
         '  -- sql/733 (ETAPA 3.6E): lista blanca en el WHERE. v_caller_role'  || chr(10)
      || '  -- solo puede ser ''admin'', ''admin_ops'' o NULL, nunca otro rol.' || chr(10)
      || '  SELECT p.role INTO v_caller_role'                                   || chr(10)
      || '    FROM public.profiles p'                                           || chr(10)
      || '   WHERE p.id = auth.uid()'                                           || chr(10)
      || '     AND p.role IN (''admin'', ''admin_ops'');');

    -- ── C) IF NOT ( -> asignacion positiva ───────────────────────────────
    v_anc := '  IF NOT (';
    v_n := (length(v_def) - length(replace(v_def, v_anc, ''))) / length(v_anc);
    IF v_n <> 1 THEN
      RAISE EXCEPTION '%: el ancla C aparece % veces, esperaba 1. Abortando 3.6E completa.', r.firma, v_n;
    END IF;
    v_def := replace(v_def, v_anc,
         '  -- sql/733 (ETAPA 3.6E): autorizacion POSITIVA. Antes el rechazo se'     || chr(10)
      || '  -- escribia como una negacion NOT(a OR b OR c) sobre terminos nullable:' || chr(10)
      || '  -- eso evalua a NULL, el condicional no entra y el rechazo se saltaba.'  || chr(10)
      || '  -- El chequeo de dueño sigue independiente de profiles: TRUE OR NULL = TRUE.' || chr(10)
      || '  v_permitido :=');

    -- ── D) ) THEN -> cierre + rechazo NULL-safe ──────────────────────────
    v_anc := '  ) THEN';
    v_n := (length(v_def) - length(replace(v_def, v_anc, ''))) / length(v_anc);
    IF v_n <> 1 THEN
      RAISE EXCEPTION '%: el ancla D aparece % veces, esperaba 1. Abortando 3.6E completa.', r.firma, v_n;
    END IF;
    v_def := replace(v_def, v_anc,
         '  ;'                                                                  || chr(10)
      || chr(10)
      || '  -- IS NOT TRUE trata NULL como NO autorizado. Es la misma'           || chr(10)
      || '  -- construccion con la que sql/722 cerro set_group_commercial_catalog.' || chr(10)
      || '  IF v_permitido IS NOT TRUE THEN');

    EXECUTE v_def;

    -- ── re-inspeccion del cuerpo ya desplegado ───────────────────────────
    SELECT prosrc INTO v_src FROM pg_proc WHERE oid = to_regprocedure(r.firma);
    IF COALESCE(v_src NOT LIKE '%v_permitido IS NOT TRUE%', true) THEN
      RAISE EXCEPTION '%: falta el rechazo IS NOT TRUE. Abortando.', r.firma;
    END IF;
    IF COALESCE(v_src NOT LIKE '%AND p.role IN (''admin'', ''admin_ops'')%', true) THEN
      RAISE EXCEPTION '%: falta la lista blanca en el WHERE. Abortando.', r.firma;
    END IF;
    IF COALESCE(v_src LIKE '%IF NOT (%', true) THEN
      RAISE EXCEPTION '%: conserva el patron fail-open IF NOT (...). Abortando.', r.firma;
    END IF;
    IF COALESCE(v_src NOT LIKE '%v_group.owner_id = auth.uid()%', true) THEN
      RAISE EXCEPTION '%: se perdio el chequeo de dueño. Abortando.', r.firma;
    END IF;
    IF COALESCE(v_src NOT LIKE '%v_status := CASE WHEN v_caller_role IN (''admin'', ''admin_ops'') THEN ''approved'' ELSE ''pending'' END;%', true) THEN
      RAISE EXCEPTION '%: cambio la logica de v_status (moderacion). Abortando.', r.firma;
    END IF;
  END LOOP;

  RAISE NOTICE 'PASO 1 OK — 2/2 guards convertidos a autorizacion positiva fail-closed';
END
$p1$;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 2 — ACL: fuera PUBLIC y anon; authenticated SE CONSERVA
-- ═══════════════════════════════════════════════════════════════════════════
-- authenticated se conserva porque la app las llama DIRECTAMENTE y cerrarlo
-- romperia el flujo normal del proveedor:
--   · src/utils/uploadGroupImage.ts:29   -> rpc('update_group_photo')
--   · src/utils/uploadGroupVideo.ts:89   -> rpc('update_group_video')
--   · web/src/app/dashboard/admin/page.tsx:446 -> rpc('update_group_photo')
-- El panel web del Admin usa la anon key CON sesion, o sea que tambien llega
-- como `authenticated`: por eso el guard del cuerpo es la defensa real y el
-- ACL es solo la segunda capa.
DO $p2$
DECLARE
  r RECORD;
BEGIN
  FOR r IN SELECT * FROM _m733 ORDER BY n LOOP
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon', r.firma);
    EXECUTE format('GRANT  EXECUTE ON FUNCTION %s TO authenticated, service_role', r.firma);
  END LOOP;

  RAISE NOTICE 'PASO 2 OK — PUBLIC y anon revocados; authenticated y service_role conservados';
END
$p2$;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 3 — POSTCONDICIONES: si algo no cuadra, 3.6E revierte completa
-- ═══════════════════════════════════════════════════════════════════════════
DO $p3$
DECLARE
  r     RECORD;
  v_n   INT;
  v_src TEXT;
  v_m   TEXT;
BEGIN
  FOR r IN SELECT * FROM _m733 ORDER BY n LOOP
    SELECT md5(prosrc), prosrc INTO v_m, v_src FROM pg_proc WHERE oid = to_regprocedure(r.firma);

    -- 3.a el cuerpo cambio y quedo fail-closed
    IF v_m = r.md5_orig THEN
      RAISE EXCEPTION '% conserva el md5 original: la transformacion no se aplico. Abortando.', r.firma;
    END IF;
    IF COALESCE(v_src NOT LIKE '%sql/733 (ETAPA 3.6E)%', true) THEN
      RAISE EXCEPTION '% no lleva la marca de sql/733. Abortando.', r.firma;
    END IF;
    IF COALESCE(v_src NOT LIKE '%v_permitido IS NOT TRUE%', true)
       OR COALESCE(v_src LIKE '%IF NOT (%', true) THEN
      RAISE EXCEPTION '% no quedo fail-closed. Abortando.', r.firma;
    END IF;

    -- 3.b el rechazo precede a cualquier escritura (comprobacion POR POSICION)
    IF position('v_permitido IS NOT TRUE' in v_src) = 0
       OR position('v_permitido IS NOT TRUE' in v_src) > position('UPDATE public.groups' in v_src) THEN
      RAISE EXCEPTION '%: el rechazo no precede al UPDATE de groups. Abortando.', r.firma;
    END IF;

    -- 3.c contrato intacto: SECDEF, dueño y tipo de retorno
    IF NOT (SELECT prosecdef FROM pg_proc WHERE oid = to_regprocedure(r.firma)) THEN
      RAISE EXCEPTION '% dejo de ser SECURITY DEFINER. Abortando.', r.firma;
    END IF;
    IF (SELECT proowner FROM pg_proc WHERE oid = to_regprocedure(r.firma)) <> 'postgres'::regrole THEN
      RAISE EXCEPTION '% cambio de dueño. Abortando.', r.firma;
    END IF;
    IF (SELECT prorettype FROM pg_proc WHERE oid = to_regprocedure(r.firma))::regtype::text <> r.retorna THEN
      RAISE EXCEPTION '% cambio su tipo de retorno (%): rompe el contrato con la app. Abortando.', r.firma, r.retorna;
    END IF;

    -- 3.d ACL
    IF has_function_privilege('anon', r.firma, 'EXECUTE') THEN
      RAISE EXCEPTION '% sigue siendo ejecutable por anon. Abortando.', r.firma;
    END IF;
    IF NOT has_function_privilege('authenticated', r.firma, 'EXECUTE') THEN
      RAISE EXCEPTION '% perdio authenticated: romperia la subida de media del proveedor. Abortando.', r.firma;
    END IF;
    IF NOT has_function_privilege('service_role', r.firma, 'EXECUTE')
       OR NOT has_function_privilege('postgres', r.firma, 'EXECUTE') THEN
      RAISE EXCEPTION '% quedo inaccesible para el backend. Abortando.', r.firma;
    END IF;
  END LOOP;

  -- 3.e la logica de foto/video NO cambio: columnas y moderacion
  SELECT prosrc INTO v_src FROM pg_proc WHERE oid = to_regprocedure('public.update_group_photo(uuid,text)');
  IF COALESCE(v_src NOT LIKE '%SET profile_image = p_photo_url%', true)
     OR COALESCE(v_src NOT LIKE '%UPDATE public.groups SET photo_status = $2 WHERE id = $1%', true) THEN
    RAISE EXCEPTION 'update_group_photo: cambio la escritura de foto o de photo_status. Abortando.';
  END IF;

  SELECT prosrc INTO v_src FROM pg_proc WHERE oid = to_regprocedure('public.update_group_video(uuid,text)');
  IF COALESCE(v_src NOT LIKE '%promo_video  = p_video_url%', true)
     OR COALESCE(v_src NOT LIKE '%video_status = v_status%', true) THEN
    RAISE EXCEPTION 'update_group_video: cambio la escritura de video o de video_status. Abortando.';
  END IF;

  -- 3.f el canario C1 ya no las ve (la tercera forma desaparecio de ambas)
  SELECT count(*) INTO v_n FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
   WHERE ns.nspname='public' AND p.proname IN ('update_group_photo','update_group_video')
     AND p.prosrc ~* 'IF[[:space:]]+NOT[[:space:]]*\(';
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Quedan % de las 2 con el patron IF NOT (...). Abortando.', v_n;
  END IF;

  -- 3.g el efecto es de EXACTAMENTE 2 funciones: nada mas perdio anon
  IF (SELECT v::int FROM _b733 WHERE k='secdef_anon')
     - (SELECT count(*) FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
         WHERE ns.nspname='public' AND p.prosecdef AND has_function_privilege('anon', p.oid, 'EXECUTE'))
     <> 2 THEN
    RAISE EXCEPTION 'El delta de SECDEF alcanzables por anon no es 2: hubo daño colateral. Abortando.';
  END IF;

  -- 3.h NADA de 3.6A/B/C/D ni de 722 se movio (comparado con la linea base
  --     de PASO 0, asi que es independiente de si 728 ya estaba aplicada)
  IF (SELECT count(*)::text FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
       WHERE ns.nspname='public' AND p.prosecdef
         AND p.prosrc ~* 'AND role IN \([[:space:]]*''admin'
         AND p.prosrc ~* 'IF[[:space:]]+v_[a-z_]+[[:space:]]+IS NULL[[:space:]]+THEN')
     <> (SELECT v FROM _b733 WHERE k='guards_730') THEN
    RAISE EXCEPTION 'Los guards de 730 cambiaron. Abortando.';
  END IF;
  IF (SELECT count(*)::text FROM information_schema.role_table_grants
       WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated'))
     <> (SELECT v FROM _b733 WHERE k='truncate') THEN
    RAISE EXCEPTION 'El estado de TRUNCATE cambio: 3.6E no debe tocarlo. Abortando.';
  END IF;
  IF (SELECT count(*)::text FROM information_schema.column_privileges
       WHERE table_schema='public' AND table_name='groups'
         AND privilege_type='UPDATE' AND grantee='authenticated')
     <> (SELECT v FROM _b733 WHERE k='cols_groups') THEN
    RAISE EXCEPTION 'Las columnas UPDATE de groups cambiaron. Abortando.';
  END IF;
  IF COALESCE((SELECT tgenabled::text FROM pg_trigger
                WHERE tgrelid='public.groups'::regclass
                  AND tgname='trg_00_guard_platform_columns'),'AUSENTE')
     <> (SELECT v FROM _b733 WHERE k='trigger_36b') THEN
    RAISE EXCEPTION 'El trigger de 3.6B cambio de estado. Abortando.';
  END IF;
  IF (SELECT md5(prosrc) FROM pg_proc
       WHERE oid = to_regprocedure('public.set_group_commercial_catalog(uuid,numeric,numeric,numeric,integer,numeric)'))
     <> (SELECT v FROM _b733 WHERE k='md5_catalogo') THEN
    RAISE EXCEPTION 'El catalogo de 722 cambio de md5. Abortando.';
  END IF;

  -- canarios financieros, con su md5 original
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.calculate_final_price(numeric,boolean,text,text,numeric,text)'))
       <> '37e3c7bfc9844cc533f6340fed38e206'
     OR (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.calculate_commission()'))
       <> 'aae27e71c8d0cb5489bb83bbac9ea703'
     OR (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.confirm_reservation_payment_v2(text,text,text,uuid,bigint,text,text,bigint,text,jsonb)'))
       <> 'c32015cff0ec4d87db6326eed906f74b'
     OR (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.cancel_reservation(uuid,text,uuid)'))
       <> '2cf5f464de0d68628260abc24c7ba646' THEN
    RAISE EXCEPTION 'Un canario financiero cambio de md5. Abortando.';
  END IF;

  -- las excepciones deliberadas siguen abiertas
  IF NOT has_function_privilege('anon',
       'public.submit_provider_application(text,text,text,integer,numeric,text,text,text,text,numeric,numeric,integer,numeric)',
       'EXECUTE') THEN
    RAISE EXCEPTION 'submit_provider_application perdio su anon deliberado. Abortando.';
  END IF;

  -- 3.i los datos reales no se movieron, ni las fotos/videos ya guardados
  IF (SELECT count(*)::text FROM public.groups) <> (SELECT v FROM _b733 WHERE k='grupos')
     OR (SELECT count(*)::text FROM public.wallet_transactions) <> (SELECT v FROM _b733 WHERE k='wallet_n')
     OR (SELECT COALESCE(sum(amount),0)::text FROM public.wallet_transactions) <> (SELECT v FROM _b733 WHERE k='wallet_sum')
     OR (SELECT count(*)::text FROM public.groups WHERE profile_image IS NOT NULL) <> (SELECT v FROM _b733 WHERE k='fotos_set')
     OR (SELECT count(*)::text FROM public.groups WHERE promo_video IS NOT NULL) <> (SELECT v FROM _b733 WHERE k='videos_set') THEN
    RAISE EXCEPTION 'Los datos reales cambiaron durante la migracion. Abortando.';
  END IF;

  RAISE NOTICE 'PASO 3 OK — 2/2 fail-closed, sin anon, con authenticated; foto/video intactos; 722/724/726/728/730 y datos sin cambios';
END
$p3$;

COMMIT;
