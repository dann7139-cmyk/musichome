-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK de sql/733 — ETAPA 3.6E
-- ═══════════════════════════════════════════════════════════════════════════
-- NO SE EJECUTA SALVO EMERGENCIA DELIBERADA.
--
-- ── DECISION DE DISEÑO: ESTE ROLLBACK **NO** REABRE anon ───────────────────
-- Restaura UNICAMENTE los dos cuerpos a su version byte-a-byte previa a 733.
-- NO revierte el ACL, y es a proposito:
--   · El ACL original era `PUBLIC + anon + authenticated + service_role`.
--     Devolver el grant a PUBLIC reabre `anon` por herencia, o sea que
--     "revertir el ACL" y "reabrir el agujero" son la misma accion.
--   · Ningun llamador legitimo necesita anon: la app llama estas dos RPC
--     SIEMPRE como `authenticated` (uploadGroupImage.ts, uploadGroupVideo.ts
--     y el panel web del Admin, que usa la anon key CON sesion). Por eso
--     dejar el ACL cerrado no rompe nada.
-- Conclusion: si hay que revertir, se revierte el guard; el cierre de anon
-- se queda. Si de verdad hiciera falta reabrir anon, hay que hacerlo a mano
-- y a conciencia; la sentencia esta abajo COMENTADA, no ejecutable.
--
-- Garantia: los 2 cuerpos se restauran byte a byte o la transaccion aborta.
-- La comprobacion es por md5 de `prosrc` contra el valor auditado, asi que si
-- la reconstruccion no fuera exacta, no se confirma nada.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

DO $r1$
DECLARE
  r      RECORD;
  v_def  TEXT;
  v_nue  TEXT;
  v_vie  TEXT;
  v_n    INT;
  v_md5  TEXT;
BEGIN
  FOR r IN
    SELECT * FROM (VALUES
      (1,'public.update_group_photo(uuid,text)','6beb732eb2941a3772c136a84966f092'),
      (2,'public.update_group_video(uuid,text)','1dfbabb0f087b9afe7da255ef199b57e')
    ) AS t(n, firma, md5_orig) ORDER BY n
  LOOP
    IF to_regprocedure(r.firma) IS NULL THEN
      RAISE EXCEPTION 'La firma % no existe. Abortando sin restaurar nada.', r.firma;
    END IF;

    SELECT pg_get_functiondef(oid) INTO v_def FROM pg_proc WHERE oid = to_regprocedure(r.firma);

    -- ── revierte D) el cierre + rechazo NULL-safe ────────────────────────
    v_nue := '  ;'                                                                  || chr(10)
          || chr(10)
          || '  -- IS NOT TRUE trata NULL como NO autorizado. Es la misma'           || chr(10)
          || '  -- construccion con la que sql/722 cerro set_group_commercial_catalog.' || chr(10)
          || '  IF v_permitido IS NOT TRUE THEN';
    v_vie := '  ) THEN';
    v_n := (length(v_def) - length(replace(v_def, v_nue, ''))) / length(v_nue);
    IF v_n <> 1 THEN
      RAISE EXCEPTION '%: el bloque D de 733 aparece % veces, esperaba 1. El cuerpo no es el que dejo 733. Abortando.', r.firma, v_n;
    END IF;
    v_def := replace(v_def, v_nue, v_vie);

    -- ── revierte C) la asignacion positiva ───────────────────────────────
    v_nue := '  -- sql/733 (ETAPA 3.6E): autorizacion POSITIVA. Antes el rechazo se'     || chr(10)
          || '  -- escribia como una negacion NOT(a OR b OR c) sobre terminos nullable:' || chr(10)
          || '  -- eso evalua a NULL, el condicional no entra y el rechazo se saltaba.'  || chr(10)
          || '  -- El chequeo de dueño sigue independiente de profiles: TRUE OR NULL = TRUE.' || chr(10)
          || '  v_permitido :=';
    v_vie := '  IF NOT (';
    v_n := (length(v_def) - length(replace(v_def, v_nue, ''))) / length(v_nue);
    IF v_n <> 1 THEN
      RAISE EXCEPTION '%: el bloque C de 733 aparece % veces, esperaba 1. Abortando.', r.firma, v_n;
    END IF;
    v_def := replace(v_def, v_nue, v_vie);

    -- ── revierte B) la lista blanca del lookup ───────────────────────────
    v_nue := '  -- sql/733 (ETAPA 3.6E): lista blanca en el WHERE. v_caller_role'   || chr(10)
          || '  -- solo puede ser ''admin'', ''admin_ops'' o NULL, nunca otro rol.' || chr(10)
          || '  SELECT p.role INTO v_caller_role'                                   || chr(10)
          || '    FROM public.profiles p'                                           || chr(10)
          || '   WHERE p.id = auth.uid()'                                           || chr(10)
          || '     AND p.role IN (''admin'', ''admin_ops'');';
    v_vie := '  SELECT role INTO v_caller_role FROM public.profiles WHERE id = auth.uid();';
    v_n := (length(v_def) - length(replace(v_def, v_nue, ''))) / length(v_nue);
    IF v_n <> 1 THEN
      RAISE EXCEPTION '%: el bloque B de 733 aparece % veces, esperaba 1. Abortando.', r.firma, v_n;
    END IF;
    v_def := replace(v_def, v_nue, v_vie);

    -- ── revierte A) la declaracion de v_permitido ────────────────────────
    v_nue := '  v_status      TEXT;' || chr(10) || '  v_permitido   BOOLEAN;';
    v_vie := '  v_status      TEXT;';
    v_n := (length(v_def) - length(replace(v_def, v_nue, ''))) / length(v_nue);
    IF v_n <> 1 THEN
      RAISE EXCEPTION '%: el bloque A de 733 aparece % veces, esperaba 1. Abortando.', r.firma, v_n;
    END IF;
    v_def := replace(v_def, v_nue, v_vie);

    EXECUTE v_def;

    -- ── byte a byte, o no se confirma ────────────────────────────────────
    SELECT md5(prosrc) INTO v_md5 FROM pg_proc WHERE oid = to_regprocedure(r.firma);
    IF v_md5 <> r.md5_orig THEN
      RAISE EXCEPTION '%: md5 restaurado % != original %. No quedo byte a byte. Abortando.',
        r.firma, v_md5, r.md5_orig;
    END IF;
  END LOOP;

  -- El ACL se queda CERRADO. Se verifica explicitamente para que nadie
  -- piense que este rollback lo reabrio sin querer.
  IF has_function_privilege('anon','public.update_group_photo(uuid,text)','EXECUTE')
     OR has_function_privilege('anon','public.update_group_video(uuid,text)','EXECUTE') THEN
    RAISE EXCEPTION 'anon volvio a tener EXECUTE: este rollback NO debe reabrirlo. Abortando.';
  END IF;
  IF NOT has_function_privilege('authenticated','public.update_group_photo(uuid,text)','EXECUTE')
     OR NOT has_function_privilege('authenticated','public.update_group_video(uuid,text)','EXECUTE') THEN
    RAISE EXCEPTION 'authenticated no tiene EXECUTE: la subida de media del proveedor quedaria rota. Abortando.';
  END IF;

  RAISE NOTICE 'R1 OK — los 2 cuerpos restaurados byte a byte (md5 originales verificados). El ACL sigue cerrado a anon, a proposito.';
END
$r1$;

COMMIT;


-- ───────────────────────────────────────────────────────────────────────────
-- REAPERTURA DE anon — DELIBERADAMENTE NO EJECUTABLE
-- ───────────────────────────────────────────────────────────────────────────
-- Esto reabre el agujero que cerro 3.6E. No hay ningun llamador legitimo que
-- lo necesite. Si algun dia hiciera falta, descomentar a conciencia y dejar
-- constancia de por que.
--
--   GRANT EXECUTE ON FUNCTION public.update_group_photo(uuid,text) TO PUBLIC, anon;
--   GRANT EXECUTE ON FUNCTION public.update_group_video(uuid,text) TO PUBLIC, anon;
-- ───────────────────────────────────────────────────────────────────────────
