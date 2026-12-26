-- ═══════════════════════════════════════════════════════════════════════════
-- sql/765 — CONTENCION DE LAS RPC DE ANTICIPO
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR hasta autorizacion explicita.
--
-- Auditado en produccion el 2026-12-17 (proyecto sqgzyipqpewzbnfrtdqk,
-- system_identifier 7581440907192989109).
--
-- ─────────────────────────────────────────────────────────────────────────────
-- EL PROBLEMA
-- ─────────────────────────────────────────────────────────────────────────────
--   Tres RPC de anticipo estan expuestas con EXECUTE a PUBLIC, anon,
--   authenticated y service_role, y NINGUNA verifica un pago real:
--
--     simulate_deposit_paid(uuid)
--       Unica guarda: client_id = auth.uid(). Pone payment_status='deposit_paid'
--       Y status='confirmed', notifica al grupo y a sus integrantes, y revela
--       la direccion exacta del evento ("Ya puedes ver la direccion exacta").
--       No exige ningun estado previo.
--
--     client_confirm_deposit_paid(uuid)
--       Mismo efecto sobre payment_status, algo mas acotado (exige
--       status IN ('accepted','confirmed') y payment_status NULL o
--       'deposit_pending'). Tampoco verifica pago.
--
--     client_mark_deposit_pending(uuid)
--       Solo marca intencion de pago ('deposit_pending'). Mucho menos grave,
--       pero igual de expuesta y tampoco la llama nadie.
--
--   PostgREST no necesita que la app llame a una funcion para exponerla: con
--   EXECUTE a PUBLIC, POST /rest/v1/rpc/simulate_deposit_paid responde hoy a
--   cualquier usuario autenticado. La ausencia de un boton en la UI NO es un
--   control de acceso.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- PROCEDENCIA DE simulate_deposit_paid — LA EVIDENCIA DECISIVA
-- ─────────────────────────────────────────────────────────────────────────────
--   Su origen es sql/77_simulate_payment_rpc.sql, cuya cabecera dice:
--       "RPC para simular pago en desarrollo/pruebas (sin MercadoPago).
--        NO usar en produccion."
--   ...y cuya linea 29 es GRANT EXECUTE ... TO authenticated.
--
--   Ademas DERIVO de ese archivo: el cuerpo instalado son 2069 bytes frente a
--   los ~400 del original, y la transicion se ensancho de status='pending' a
--   status IN ('pending','accepted'). Alguien la amplio DENTRO de produccion
--   (notificaciones, revelacion de direccion) y la volvio a aplicar. No es un
--   residuo olvidado: es un simulador que crecio en produccion.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- EL MODELO CORRECTO YA EXISTE EN EL ESQUEMA
-- ─────────────────────────────────────────────────────────────────────────────
--   Solo TRES funciones escriben payment_status='deposit_paid':
--
--     client_confirm_deposit_paid  PUBLIC+anon+auth+service_role   NO verifica
--     simulate_deposit_paid        PUBLIC+anon+auth+service_role   NO verifica
--     mp_credit_pending_earnings   postgres + service_role         SI verifica
--
--   mp_credit_pending_earnings es la via legitima (webhook de MercadoPago) y ya
--   tiene la forma correcta. Esta migracion NO inventa un patron nuevo: IGUALA
--   las otras dos a esa.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- POR QUE REVOKE Y NO RLS NI EL GUARD DE COLUMNAS
-- ─────────────────────────────────────────────────────────────────────────────
--   Las tres son SECURITY DEFINER propiedad de postgres. Por tanto:
--     * RLS NO se les aplica.
--     * _00_guard_reservation_columns las deja pasar por su CAPA 1, porque
--       dentro de ellas current_user es 'postgres'. Eso es correcto por diseno
--       del guard y no se cambia aqui.
--   El unico control efectivo es la ACL DE EJECUCION. Por eso esta migracion
--   actua sobre permisos de funcion y sobre nada mas.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- POR QUE DOS REVOKE POR FUNCION (detalle que decide si esto sirve o no)
-- ─────────────────────────────────────────────────────────────────────────────
--   La ACL actual de las dos client_* es:
--     =X/postgres | postgres=X/postgres | anon=X/postgres |
--     authenticated=X/postgres | service_role=X/postgres
--
--   El "=X/postgres" (grantee vacio) ES la concesion a PUBLIC. Hay DOS
--   concesiones solapadas. Revocar solo a anon/authenticated NO CIERRA NADA,
--   porque la de PUBLIC los seguiria cubriendo. Hay que revocar ambas.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LO QUE ESTA MIGRACION NO HACE
-- ─────────────────────────────────────────────────────────────────────────────
--   * No toca mp_credit_pending_earnings ni confirm_reservation_payment.
--   * No toca el webhook de MercadoPago, Stripe ni Conekta.
--   * No toca Storage ni el bucket payment-evidence.
--   * No toca ninguna politica RLS, ningun trigger, ninguna tabla.
--   * No toca guard_reservation_columns (eso es sql/762, archivo aparte).
--   * No implementa el flujo de anticipos. Solo cierra lo que esta abierto.
--   * No toca los bloques A, B1, B2, B4 ni AdminCalendar.
--
-- VERIFICADO EN PRODUCCION 2026-12-17:
--   * 0 funciones de la base referencian a las tres (pg_proc.prosrc).
--   * 0 triggers las ejecutan.
--   * 0 dependencias en pg_depend con deptype <> 'n'.
--   * 0 llamadas en src/ (grep) y 0 en supabase/functions/ (grep).
--
-- CRITERIO DE PARO
--   Cualquier RAISE EXCEPTION aborta TODO. No reintentar, no reparar a mano.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

-- ───────────────────────────────────────────────────────────────────────────
-- PRECONDICIONES
-- ───────────────────────────────────────────────────────────────────────────
DO $pre$
DECLARE
  v_n   INT;
  v_md5 TEXT;
  r     RECORD;
BEGIN
  -- ── 1. Las tres existen, con el cuerpo EXACTO auditado el 2026-12-17 ──
  FOR r IN SELECT * FROM (VALUES
      ('simulate_deposit_paid',        'd09968469fbc3473081900c6b0a52391'),
      ('client_confirm_deposit_paid',  '3a4ece09eb1c84330a03e10f75b785c2'),
      ('client_mark_deposit_pending',  '16775cfb8bb58216ad3eb9cbb5b3bfa2')
    ) AS t(nombre, md5_esperado)
  LOOP
    SELECT md5(p.prosrc) INTO v_md5
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public' AND p.proname = r.nombre
     LIMIT 1;
    IF v_md5 IS DISTINCT FROM r.md5_esperado THEN
      RAISE EXCEPTION
        'DRIFT en %: md5 % (esperado %). El cuerpo cambio desde la auditoria. Reauditar antes de contener. Abortando.',
        r.nombre, COALESCE(v_md5, '(no existe)'), r.md5_esperado;
    END IF;
  END LOOP;

  -- ── 2. Siguen siendo SECDEF de postgres (si no, el analisis no aplica) ──
  SELECT count(*) INTO v_n
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.proname IN ('simulate_deposit_paid','client_confirm_deposit_paid',
                       'client_mark_deposit_pending')
     AND p.prosecdef AND pg_get_userbyid(p.proowner) = 'postgres';
  IF v_n <> 3 THEN
    RAISE EXCEPTION
      'Solo % de 3 siguen siendo SECDEF de postgres. El analisis de exposicion cambio. Abortando.', v_n;
  END IF;

  -- ── 3. NADA en la base depende de ellas (verificado: 0 el 2026-12-17) ──
  SELECT count(*) INTO v_n
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.proname NOT IN ('simulate_deposit_paid','client_confirm_deposit_paid',
                           'client_mark_deposit_pending')
     AND (p.prosrc ILIKE '%simulate_deposit_paid%'
       OR p.prosrc ILIKE '%client_confirm_deposit_paid%'
       OR p.prosrc ILIKE '%client_mark_deposit_pending%');
  IF v_n <> 0 THEN
    RAISE EXCEPTION
      '% funciones de la base las referencian. Revisar antes de contener. Abortando.', v_n;
  END IF;

  SELECT count(*) INTO v_n
    FROM pg_trigger t JOIN pg_proc p ON p.oid = t.tgfoid
    JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.proname IN ('simulate_deposit_paid','client_confirm_deposit_paid',
                       'client_mark_deposit_pending');
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% triggers las ejecutan. Abortando.', v_n;
  END IF;

  SELECT count(*) INTO v_n
    FROM pg_depend d
   WHERE d.refobjid IN (
           SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
            WHERE n.nspname = 'public'
              AND p.proname IN ('simulate_deposit_paid','client_confirm_deposit_paid',
                                'client_mark_deposit_pending'))
     AND d.deptype <> 'n';
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% dependencias en pg_depend. El DROP no es seguro. Abortando.', v_n;
  END IF;

  -- ── 4. La via LEGITIMA sigue intacta y sigue cerrada al cliente ────────
  IF to_regprocedure('public.mp_credit_pending_earnings(uuid,text,numeric)') IS NULL THEN
    RAISE EXCEPTION
      'Falta mp_credit_pending_earnings: es la via legitima de confirmacion. Abortando.';
  END IF;
  IF has_function_privilege('authenticated',
       'public.mp_credit_pending_earnings(uuid,text,numeric)', 'EXECUTE')
  OR has_function_privilege('anon',
       'public.mp_credit_pending_earnings(uuid,text,numeric)', 'EXECUTE') THEN
    RAISE EXCEPTION
      'mp_credit_pending_earnings quedo expuesta a anon/authenticated. Eso es un hallazgo nuevo, no lo que esta migracion contiene. Abortando.';
  END IF;

  -- ── 5. Linea base para las postcondiciones ─────────────────────────────
  PERFORM set_config('daricefy.b765_res',
    (SELECT count(*)::text FROM public.reservations), true);
  PERFORM set_config('daricefy.b765_dep',
    (SELECT count(*)::text FROM public.reservations
      WHERE payment_status IN ('deposit_pending','deposit_paid')), true);

  RAISE NOTICE 'PREFLIGHT OK — 3 cuerpos auditados, 0 dependencias, via legitima intacta y cerrada';
END
$pre$;

-- ═══════════════════════════════════════════════════════════════════════════
-- 1. EL SIMULADOR SE ELIMINA
-- ═══════════════════════════════════════════════════════════════════════════
-- Sin CASCADE A PROPOSITO: si algo dependiera de ella, esto debe FALLAR en vez
-- de arrastrar objetos por delante. El preflight ya comprobo que no hay nada.
DROP FUNCTION public.simulate_deposit_paid(uuid);

-- ═══════════════════════════════════════════════════════════════════════════
-- 2. LAS DOS client_* SE IGUALAN A mp_credit_pending_earnings
-- ═══════════════════════════════════════════════════════════════════════════
-- DOS revocaciones por funcion. Ver la cabecera: revocar solo a
-- anon/authenticated NO cierra nada, porque la concesion a PUBLIC
-- (el "=X/postgres" de la ACL) los seguiria cubriendo.
--
-- postgres y service_role NO se nombran: conservan EXECUTE a proposito, porque
-- service_role es la via del webhook y postgres es el dueno.

REVOKE ALL ON FUNCTION public.client_confirm_deposit_paid(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.client_confirm_deposit_paid(uuid) FROM anon;
REVOKE ALL ON FUNCTION public.client_confirm_deposit_paid(uuid) FROM authenticated;

REVOKE ALL ON FUNCTION public.client_mark_deposit_pending(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.client_mark_deposit_pending(uuid) FROM anon;
REVOKE ALL ON FUNCTION public.client_mark_deposit_pending(uuid) FROM authenticated;

COMMENT ON FUNCTION public.client_confirm_deposit_paid(uuid) IS
  'sql/765: CONTENIDA. Ponia payment_status=deposit_paid SIN verificar ningun '
  'pago real, y estaba expuesta a PUBLIC/anon/authenticated via PostgREST. '
  'EXECUTE revocado; queda solo postgres+service_role, la misma forma que '
  'mp_credit_pending_earnings, que SI verifica la pasarela. '
  'NO reconceder EXECUTE a authenticated sin anadir verificacion de pago real.';

COMMENT ON FUNCTION public.client_mark_deposit_pending(uuid) IS
  'sql/765: CONTENIDA junto a client_confirm_deposit_paid. Solo marca intencion '
  'de pago (deposit_pending), no confirma nada, pero se cierra por simetria y '
  'porque ninguna parte de la app ni de las Edge Functions la llama.';

-- ───────────────────────────────────────────────────────────────────────────
-- POSTCONDICIONES
-- ───────────────────────────────────────────────────────────────────────────
DO $post$
DECLARE
  v_n INT;
  r   RECORD;
BEGIN
  -- ── 1. El simulador ya no existe ───────────────────────────────────────
  IF to_regprocedure('public.simulate_deposit_paid(uuid)') IS NOT NULL THEN
    RAISE EXCEPTION 'simulate_deposit_paid sigue existiendo. Abortando.';
  END IF;

  -- ── 2. Las dos client_* SIGUEN EXISTIENDO (se revocan, no se eliminan) ─
  FOR r IN SELECT unnest(ARRAY['client_confirm_deposit_paid',
                               'client_mark_deposit_pending']) AS nombre
  LOOP
    IF to_regprocedure('public.' || r.nombre || '(uuid)') IS NULL THEN
      RAISE EXCEPTION
        '% desaparecio: debia REVOCARSE, no eliminarse. Abortando.', r.nombre;
    END IF;

    -- Ni PUBLIC, ni anon, ni authenticated conservan EXECUTE.
    -- has_function_privilege es el chequeo EFECTIVO: devuelve true tambien si
    -- el privilegio llega por PUBLIC o por pertenencia a un rol.
    IF has_function_privilege('authenticated', 'public.' || r.nombre || '(uuid)', 'EXECUTE') THEN
      RAISE EXCEPTION '% sigue ejecutable por authenticated. Abortando.', r.nombre;
    END IF;
    IF has_function_privilege('anon', 'public.' || r.nombre || '(uuid)', 'EXECUTE') THEN
      RAISE EXCEPTION '% sigue ejecutable por anon. Abortando.', r.nombre;
    END IF;

    -- service_role SI debe conservarlo: es la via del webhook.
    IF NOT has_function_privilege('service_role', 'public.' || r.nombre || '(uuid)', 'EXECUTE') THEN
      RAISE EXCEPTION '% perdio EXECUTE de service_role. Abortando.', r.nombre;
    END IF;
  END LOOP;

  -- ── 3. Ya NO queda ninguna via expuesta que ponga deposit_paid ─────────
  SELECT count(*) INTO v_n
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.prosrc ~* 'payment_status\s*=\s*''deposit_paid'''
     AND (has_function_privilege('authenticated', p.oid, 'EXECUTE')
       OR has_function_privilege('anon', p.oid, 'EXECUTE'));
  IF v_n <> 0 THEN
    RAISE EXCEPTION
      '% funciones ponen deposit_paid y siguen expuestas a anon/authenticated. Abortando.', v_n;
  END IF;

  -- ── 4. La via legitima sigue intacta ───────────────────────────────────
  IF NOT has_function_privilege('service_role',
       'public.mp_credit_pending_earnings(uuid,text,numeric)', 'EXECUTE') THEN
    RAISE EXCEPTION
      'mp_credit_pending_earnings perdio EXECUTE de service_role: el webhook quedaria roto. Abortando.';
  END IF;

  -- ── 5. NINGUN DATO se movio ────────────────────────────────────────────
  IF (SELECT count(*) FROM public.reservations) <> current_setting('daricefy.b765_res')::bigint THEN
    RAISE EXCEPTION 'Cambio el numero de filas de reservations. Abortando.';
  END IF;
  IF (SELECT count(*) FROM public.reservations
       WHERE payment_status IN ('deposit_pending','deposit_paid'))
     <> current_setting('daricefy.b765_dep')::bigint THEN
    RAISE EXCEPTION 'Cambiaron las reservas en estado de anticipo. Abortando.';
  END IF;

  RAISE NOTICE 'sql/765 OK — simulador eliminado, 2 RPC contenidas, 0 vias expuestas, 0 datos movidos';
END
$post$;

COMMIT;

-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK — DOCUMENTADO AQUI, NO EJECUTABLE
-- ═══════════════════════════════════════════════════════════════════════════
-- Este bloque esta COMENTADO a proposito. El archivo
-- sql/765_deposit_rpc_containment_ROLLBACK.sql todavia NO esta autorizado.
-- Se documenta aqui para que la asimetria quede por escrito junto al cambio.
--
-- *** ASIMETRIA: sql/765 ES PARCIALMENTE IRREVERSIBLE ***
-- ---------------------------------------------------------------------------
--   REVERSIBLE      Las dos revocaciones. La ACL se reconstruye byte a byte:
--                   el "=X/postgres" se restaura con GRANT ... TO PUBLIC, y
--                   las explicitas con GRANT ... TO anon, authenticated.
--                   postgres y service_role nunca se tocaron.
--
--   NO REVERSIBLE   El DROP de simulate_deposit_paid. Y NO SE RECREA.
--                   Un rollback que reinstala un simulador de pagos no es una
--                   reversion: es reabrir el agujero. Su cuerpo original esta
--                   en sql/77_simulate_payment_rpc.sql, y recrearlo tiene que
--                   ser una decision explicita, documentada y con
--                   destino=laboratorio. NUNCA como efecto de un rollback.
--
--   Si tras aplicar sql/765 apareciera un consumidor desconocido de
--   simulate_deposit_paid, recuperarlo exige una migracion NUEVA, no este
--   rollback. El preflight verifico 0 referencias en la base, 0 en src/ y 0 en
--   supabase/functions/, pero NO puede verificar binarios antiguos ya
--   instalados. Ese riesgo residual se acepta de forma consciente: un 404
--   PGRST202 es preferible a un exito silencioso que confirma un anticipo sin
--   pago.
--
-- ---------------------------------------------------------------------------
-- BEGIN;
--
-- GRANT EXECUTE ON FUNCTION public.client_confirm_deposit_paid(uuid) TO PUBLIC;
-- GRANT EXECUTE ON FUNCTION public.client_confirm_deposit_paid(uuid) TO anon;
-- GRANT EXECUTE ON FUNCTION public.client_confirm_deposit_paid(uuid) TO authenticated;
--
-- GRANT EXECUTE ON FUNCTION public.client_mark_deposit_pending(uuid) TO PUBLIC;
-- GRANT EXECUTE ON FUNCTION public.client_mark_deposit_pending(uuid) TO anon;
-- GRANT EXECUTE ON FUNCTION public.client_mark_deposit_pending(uuid) TO authenticated;
--
-- COMMENT ON FUNCTION public.client_confirm_deposit_paid(uuid) IS NULL;
-- COMMENT ON FUNCTION public.client_mark_deposit_pending(uuid) IS NULL;
--
-- -- ASERCIONES DE ACL: la reversion restauro EXACTAMENTE los permisos previos.
-- DO $rb$
-- DECLARE r RECORD;
-- BEGIN
--   IF to_regprocedure('public.simulate_deposit_paid(uuid)') IS NOT NULL THEN
--     RAISE EXCEPTION
--       'simulate_deposit_paid existe: este rollback NO debe recrearla. Revisar quien la recreo. Abortando.';
--   END IF;
--
--   FOR r IN SELECT unnest(ARRAY['client_confirm_deposit_paid',
--                                'client_mark_deposit_pending']) AS nombre
--   LOOP
--     IF NOT has_function_privilege('anon', 'public.'||r.nombre||'(uuid)', 'EXECUTE') THEN
--       RAISE EXCEPTION 'ROLLBACK incompleto: % no recupero EXECUTE de anon. Abortando.', r.nombre;
--     END IF;
--     IF NOT has_function_privilege('authenticated', 'public.'||r.nombre||'(uuid)', 'EXECUTE') THEN
--       RAISE EXCEPTION 'ROLLBACK incompleto: % no recupero EXECUTE de authenticated. Abortando.', r.nombre;
--     END IF;
--     IF NOT has_function_privilege('service_role', 'public.'||r.nombre||'(uuid)', 'EXECUTE') THEN
--       RAISE EXCEPTION 'ROLLBACK rompio service_role en %. Abortando.', r.nombre;
--     END IF;
--   END LOOP;
--
--   RAISE WARNING '*** sql/765 REVERTIDO: las dos RPC vuelven a confirmar anticipos SIN verificar pago. Esto abre un INCIDENTE DE SEGURIDAD CON PLAZO, no un estado estable. ***';
-- END $rb$;
--
-- COMMIT;
-- ═══════════════════════════════════════════════════════════════════════════

-- ═══════════════════════════════════════════════════════════════════════════
-- DESPUES DE APLICAR
-- ═══════════════════════════════════════════════════════════════════════════
-- 1. Verificacion en produccion (solo lectura):
--
--      SELECT p.proname,
--             has_function_privilege('anon',          p.oid,'EXECUTE') AS anon,
--             has_function_privilege('authenticated', p.oid,'EXECUTE') AS auth,
--             has_function_privilege('service_role',  p.oid,'EXECUTE') AS srv
--        FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
--       WHERE n.nspname='public'
--         AND p.proname IN ('client_confirm_deposit_paid','client_mark_deposit_pending',
--                           'simulate_deposit_paid','mp_credit_pending_earnings')
--       ORDER BY 1;
--
--    Esperado: TRES filas (no cuatro: el simulador ya no existe), con
--    anon=false y auth=false en las dos client_*, y srv=true en las tres.
--
-- 2. Correr sql/602 antes y despues, exigiendo el mismo numero de PASS.
--
-- 3. Esta migracion NO implementa el flujo de anticipos. Lo unico que hace es
--    cerrar lo que estaba abierto. El flujo nuevo es una fase posterior, y
--    cuando se escriba debe nacer con EXECUTE revocado de PUBLIC: en
--    PostgreSQL toda funcion nueva nace con EXECUTE para PUBLIC por omision,
--    que es exactamente como llegaron aqui estas tres.
-- ═══════════════════════════════════════════════════════════════════════════
