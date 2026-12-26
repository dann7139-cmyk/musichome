-- ═══════════════════════════════════════════════════════════════════════════
-- sql/771 — REVOCAR DELETE SOBRE public.groups A anon Y authenticated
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
--   Tres condiciones se cumplen a la vez hoy en produccion:
--
--     1. GRANT DELETE sobre public.groups a anon Y a authenticated.
--     2. La politica groups_owner_all es FOR ALL con
--        USING (owner_id = auth.uid()), asi que cubre DELETE de forma
--        implicita. NO existe ninguna politica dedicada a DELETE.
--     3. reservations_group_id_fkey es ON DELETE CASCADE.
--
--   Resultado: DELETE /rest/v1/groups?id=eq.<grupo_propio> ES EJECUTABLE por el
--   dueno del grupo, y arrastra en cascada TODAS las reservas de ese grupo —
--   incluidas las de sus clientes, con sus pagos, reembolsos y disputas.
--
--   Alcance de esa cascada, medido el 2026-12-17: reservations + 18 tablas
--   hijas con CASCADE (entre ellas event_payouts, manual_refunds,
--   group_reservation_payments, group_payment_requests, payment_transactions,
--   payment_attempts, event_financial_summary, disputes, event_disputes) + 2
--   nietas (dispute_evidence, dispute_messages). Veintiuna tablas.
--
--   Lo unico que lo detiene hoy es accidental: una fila en wallet_transactions,
--   chargebacks, client_reviews, reviews, talent_reviews, group_gifts,
--   provider_refund_claims, event_requests.accepted_reservation_id o
--   payment_receipts. Una reserva aceptada y aun sin pagar no tiene ninguna de
--   las nueve: se borra limpiamente.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- POR QUE ESTA ES LA CORRECCION MINIMA
-- ─────────────────────────────────────────────────────────────────────────────
--   *** authenticated NO tiene UPDATE sobre groups, pero SI tiene DELETE. ***
--
--   Alguien ya endurecio esta tabla retirando el privilegio de modificacion, y
--   dejo en pie el mas destructivo. El orden de riesgo esta invertido: un
--   proveedor no puede cambiar el nombre de su grupo con un UPDATE directo,
--   pero si puede eliminarlo entero. Esta migracion no inventa una politica
--   nueva: termina un endurecimiento a medias.
--
--   Corolario verificado: las CUATRO politicas de UPDATE de groups
--   (group_owner_update, groups_owner_update, groups_update_owner,
--   admin_update_stripe_onboarding) son letra muerta para anon/authenticated,
--   porque RLS se evalua DESPUES del GRANT y el GRANT ya no esta.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- POR QUE SOLO DOS REVOKE (y no tres, como en sql/765)
-- ─────────────────────────────────────────────────────────────────────────────
--   Los unicos concesionarios de public.groups son anon, authenticated,
--   postgres y service_role. NO hay concesion a PUBLIC (no existe grantee
--   vacio en la ACL). Por eso aqui NO hace falta el
--   "REVOKE ... FROM PUBLIC" que si necesitaban las funciones de sql/765,
--   donde la ACL si mostraba el "=X/postgres".
--   La precondicion 2 lo comprueba en vez de darlo por supuesto.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- QUE NO HACE
-- ─────────────────────────────────────────────────────────────────────────────
--   * NO toca postgres ni service_role: conservan DELETE intacto.
--   * NO toca SELECT ni INSERT de anon/authenticated.
--   * NO toca ninguna politica RLS. groups_owner_all y groups_admin_all quedan
--     exactamente como estan; simplemente dejan de tener GRANT que habilitar
--     para el DELETE de esos dos roles.
--   * NO toca la FK reservations_group_id_fkey — eso es sql/772, archivo
--     aparte y deliberadamente independiente.
--   * NO toca la FK reservations_client_id_fkey -> auth.users (la otra mitad
--     del riesgo), que sigue siendo CASCADE y sigue pendiente.
--   * NO toca wallets, withdrawals, Storage, Stripe, Conekta ni los anticipos.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- OPERACIONES LEGITIMAS AFECTADAS: NINGUNA (verificado)
-- ─────────────────────────────────────────────────────────────────────────────
--   src/ ....................... 0 llamadas .delete() sobre groups
--                                (de 183 referencias a la tabla)
--   supabase/functions/ ........ 0
--   web/ ....................... 0
--   RPC de produccion .......... 0 funciones borran groups
--   Scripts manuales ........... sql/463_remove_demo_groups_before_beta.sql
--                                se ejecuta como postgres: NO afectado.
--
--   Si en el futuro el negocio necesita permitir la baja de un grupo, la via
--   correcta es una RPC administrativa SECDEF o la baja logica con la columna
--   is_active, que YA EXISTE y que la politica groups_select_active ya usa.
--   Reconceder este GRANT no es la via.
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
  v_txt TEXT;
BEGIN
  -- ── 1. La tabla existe y tiene RLS ─────────────────────────────────────
  IF to_regclass('public.groups') IS NULL THEN
    RAISE EXCEPTION 'Falta public.groups. Abortando.';
  END IF;
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = to_regclass('public.groups')) THEN
    RAISE EXCEPTION 'groups no tiene RLS habilitada. El esquema cambio. Abortando.';
  END IF;

  -- ── 2. La ACL es la auditada: NO hay concesion a PUBLIC ─────────────────
  -- Si apareciera un grantee vacio (PUBLIC), estos dos REVOKE no bastarian y
  -- el agujero seguiria abierto sin que nadie lo notara.
  SELECT count(*) INTO v_n
    FROM information_schema.role_table_grants
   WHERE table_schema='public' AND table_name='groups'
     AND grantee NOT IN ('anon','authenticated','postgres','service_role');
  IF v_n <> 0 THEN
    RAISE EXCEPTION
      'Hay % concesionarios inesperados sobre groups (posible PUBLIC). Dos REVOKE no bastarian. Reauditar. Abortando.', v_n;
  END IF;

  -- ── 3. El punto de partida es el auditado ──────────────────────────────
  IF NOT has_table_privilege('authenticated', 'public.groups', 'DELETE') THEN
    RAISE EXCEPTION
      'authenticated YA no tiene DELETE sobre groups. sql/771 parece aplicada, o alguien se adelanto. Abortando.';
  END IF;

  -- ── 4. La anomalia que justifica esta migracion sigue ahi ──────────────
  -- Se exige que UPDATE siga ausente: si alguien lo reconcedio, el analisis
  -- de riesgo cambio y hay que reauditar antes de tocar nada.
  IF has_table_privilege('authenticated', 'public.groups', 'UPDATE') THEN
    RAISE EXCEPTION
      'authenticated recupero UPDATE sobre groups. El cuadro de permisos ya no es el auditado. Reauditar. Abortando.';
  END IF;

  -- ── 5. La politica que habilita el DELETE sigue siendo la esperada ─────
  IF NOT EXISTS (
    SELECT 1 FROM pg_policy pol
     WHERE pol.polrelid = to_regclass('public.groups')
       AND pol.polname  = 'groups_owner_all'
       AND pol.polcmd   = '*')
  THEN
    RAISE EXCEPTION
      'groups_owner_all ya no existe o dejo de ser FOR ALL. El analisis no aplica. Abortando.';
  END IF;

  -- No debe existir una politica dedicada a DELETE: si alguien la creo, este
  -- archivo no es la correccion adecuada y hay que revisar el diseno.
  SELECT count(*) INTO v_n FROM pg_policy
   WHERE polrelid = to_regclass('public.groups') AND polcmd = 'd';
  IF v_n <> 0 THEN
    RAISE EXCEPTION
      'Aparecieron % politicas dedicadas a DELETE sobre groups. Revisar antes de revocar. Abortando.', v_n;
  END IF;

  -- ── 6. Ninguna funcion borra groups (verificado: 0 el 2026-12-17) ──────
  SELECT count(*) INTO v_n
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.prosrc ~* 'delete\s+from\s+(public\.)?groups\M';
  IF v_n <> 0 THEN
    RAISE EXCEPTION
      '% funciones borran groups. Revocar el GRANT no las afecta (son SECDEF) pero el analisis cambia. Abortando.', v_n;
  END IF;

  -- ── 7. Linea base ──────────────────────────────────────────────────────
  PERFORM set_config('daricefy.b771_pol',
    (SELECT count(*)::text FROM pg_policy WHERE polrelid='public.groups'::regclass), true);
  PERFORM set_config('daricefy.b771_grants',
    (SELECT count(*)::text FROM information_schema.role_table_grants
      WHERE table_schema='public' AND table_name='groups'), true);
  PERFORM set_config('daricefy.b771_rows',
    (SELECT count(*)::text FROM public.groups), true);

  RAISE NOTICE 'PREFLIGHT OK — sin concesion a PUBLIC, DELETE presente, UPDATE ausente, 0 funciones que borren groups';
END
$pre$;

-- ═══════════════════════════════════════════════════════════════════════════
-- LA CORRECCION
-- ═══════════════════════════════════════════════════════════════════════════
-- Se revoca SOLO el privilegio DELETE, y SOLO a esos dos roles.
-- postgres y service_role NO se nombran: conservan DELETE a proposito, porque
-- son la via del backend, de los crons y de los scripts administrativos.
REVOKE DELETE ON TABLE public.groups FROM anon;
REVOKE DELETE ON TABLE public.groups FROM authenticated;

-- ───────────────────────────────────────────────────────────────────────────
-- POSTCONDICIONES
-- ───────────────────────────────────────────────────────────────────────────
DO $post$
DECLARE
  v_n   INT;
  v_txt TEXT;
  r     RECORD;
BEGIN
  -- ── 1. anon y authenticated ya NO pueden borrar ────────────────────────
  -- has_table_privilege es el chequeo EFECTIVO, no el literal de la ACL:
  -- devuelve true tambien si el privilegio llega por PUBLIC o por pertenencia
  -- a otro rol. Es exactamente la comprobacion de "ningun rol heredado
  -- conserva indirectamente DELETE" para estos dos.
  IF has_table_privilege('authenticated', 'public.groups', 'DELETE') THEN
    RAISE EXCEPTION 'authenticated conserva DELETE (directo o heredado). Abortando.';
  END IF;
  IF has_table_privilege('anon', 'public.groups', 'DELETE') THEN
    RAISE EXCEPTION 'anon conserva DELETE (directo o heredado). Abortando.';
  END IF;

  -- ── 2. NINGUN rol alcanzable desde PostgREST conserva DELETE ───────────
  -- Se recorren TODOS los roles del cluster y se exige que el conjunto de los
  -- que conservan DELETE efectivo no incluya a anon, authenticated, ni a
  -- ningun rol del que estos sean miembros.
  SELECT string_agg(r2.rolname, ', ' ORDER BY r2.rolname) INTO v_txt
    FROM pg_roles r2
   WHERE has_table_privilege(r2.oid, 'public.groups', 'DELETE')
     AND r2.rolname IN ('anon', 'authenticated', 'authenticator');
  IF v_txt IS NOT NULL THEN
    RAISE EXCEPTION
      'Estos roles de la API conservan DELETE sobre groups: %. Abortando.', v_txt;
  END IF;

  -- Y se deja constancia de la pertenencia a roles, para el acta.
  FOR r IN
    SELECT m.rolname AS miembro, g.rolname AS grupo
      FROM pg_auth_members am
      JOIN pg_roles m ON m.oid = am.member
      JOIN pg_roles g ON g.oid = am.roleid
     WHERE m.rolname IN ('anon','authenticated')
  LOOP
    RAISE NOTICE 'Pertenencia: % es miembro de % (comprobado que no aporta DELETE)', r.miembro, r.grupo;
  END LOOP;

  -- ── 3. service_role y postgres INTACTOS ────────────────────────────────
  IF NOT has_table_privilege('service_role', 'public.groups', 'DELETE') THEN
    RAISE EXCEPTION 'service_role perdio DELETE: el backend quedaria roto. Abortando.';
  END IF;
  IF NOT has_table_privilege('postgres', 'public.groups', 'DELETE') THEN
    RAISE EXCEPTION 'postgres perdio DELETE. Abortando.';
  END IF;

  -- ── 4. SELECT e INSERT de authenticated SIGUEN DISPONIBLES ─────────────
  -- Es lo que mantiene vivas la exploracion de grupos y el alta de proveedor.
  IF NOT has_table_privilege('authenticated', 'public.groups', 'SELECT') THEN
    RAISE EXCEPTION 'authenticated perdio SELECT sobre groups: se rompe el explorador. Abortando.';
  END IF;
  IF NOT has_table_privilege('authenticated', 'public.groups', 'INSERT') THEN
    RAISE EXCEPTION 'authenticated perdio INSERT sobre groups: se rompe el alta de proveedor. Abortando.';
  END IF;
  IF NOT has_table_privilege('anon', 'public.groups', 'SELECT') THEN
    RAISE EXCEPTION 'anon perdio SELECT sobre groups: se rompe el explorador publico. Abortando.';
  END IF;

  -- ── 5. UPDATE sigue ausente (no se reconcedio por accidente) ───────────
  IF has_table_privilege('authenticated', 'public.groups', 'UPDATE') THEN
    RAISE EXCEPTION 'Esta migracion concedio UPDATE por accidente. Abortando.';
  END IF;

  -- ── 6. NO se toco nada mas ─────────────────────────────────────────────
  SELECT count(*) INTO v_n FROM pg_policy WHERE polrelid='public.groups'::regclass;
  IF v_n <> current_setting('daricefy.b771_pol')::int THEN
    RAISE EXCEPTION 'Las politicas de groups pasaron de % a %. Abortando.',
      current_setting('daricefy.b771_pol'), v_n;
  END IF;

  -- Los grants bajan en 2 filas exactamente (DELETE de anon + de authenticated).
  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
   WHERE table_schema='public' AND table_name='groups';
  IF v_n <> current_setting('daricefy.b771_grants')::int - 2 THEN
    RAISE EXCEPTION
      'Los grants de groups pasaron de % a % y se esperaban % (dos menos). Abortando.',
      current_setting('daricefy.b771_grants'), v_n,
      current_setting('daricefy.b771_grants')::int - 2;
  END IF;

  IF (SELECT count(*) FROM public.groups) <> current_setting('daricefy.b771_rows')::bigint THEN
    RAISE EXCEPTION 'Cambio el numero de filas de groups. Abortando.';
  END IF;

  -- ── 7. Canarios ────────────────────────────────────────────────────────
  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
   WHERE table_schema='public' AND privilege_type='TRUNCATE'
     AND grantee IN ('anon','authenticated');
  IF v_n <> 0 THEN RAISE EXCEPTION 'C5: TRUNCATE anon/auth = %. Abortando.', v_n; END IF;

  SELECT count(*) INTO v_n FROM pg_class
   WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity;
  IF v_n <> 0 THEN RAISE EXCEPTION 'C7: % tablas sin RLS. Abortando.', v_n; END IF;

  RAISE NOTICE 'sql/771 OK — DELETE revocado a anon y authenticated; SELECT/INSERT, politicas y filas intactos';
END
$post$;

COMMIT;

-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK — DOCUMENTADO AQUI, NO EJECUTABLE
-- ═══════════════════════════════════════════════════════════════════════════
-- Comentado a proposito. El archivo sql/771_..._ROLLBACK.sql NO esta
-- autorizado; esto queda por escrito junto al cambio.
--
-- *** QUE SIGNIFICA REVERTIR ESTO, SIN SUAVIZARLO ***
-- ---------------------------------------------------------------------------
--   Reconceder DELETE a authenticated REABRE la via por la que el dueno de un
--   grupo destruye las reservas de SUS CLIENTES, junto con los pagos,
--   reembolsos, disputas y pruebas de disputa asociados: veintiuna tablas.
--
--   No es un permiso de comodidad. Es el privilegio mas destructivo de la
--   tabla, sobre un rol alcanzable desde la API publica, en un esquema donde
--   la FK que propaga el dano es ON DELETE CASCADE.
--
--   NO reconceder "mientras se investiga". Si algo se rompe tras aplicar
--   sql/771, lo correcto es identificar QUE operacion legitima dependia del
--   DELETE —esta migracion verifico que no hay ninguna— y darle una via
--   propia: una RPC administrativa SECDEF, o la baja logica con is_active.
--
--   Revertir es, como maximo, una medida de emergencia con plazo, no un
--   estado estable, y exige dejar constancia de por que se hizo.
--
-- ---------------------------------------------------------------------------
-- BEGIN;
--   GRANT DELETE ON TABLE public.groups TO anon;
--   GRANT DELETE ON TABLE public.groups TO authenticated;
--
--   DO $rb$
--   BEGIN
--     IF NOT has_table_privilege('authenticated', 'public.groups', 'DELETE') THEN
--       RAISE EXCEPTION 'ROLLBACK incompleto: authenticated no recupero DELETE. Abortando.';
--     END IF;
--     IF NOT has_table_privilege('anon', 'public.groups', 'DELETE') THEN
--       RAISE EXCEPTION 'ROLLBACK incompleto: anon no recupero DELETE. Abortando.';
--     END IF;
--     RAISE WARNING '*** sql/771 REVERTIDO: el dueno de un grupo vuelve a poder destruir las reservas de sus clientes en cascada (21 tablas). INCIDENTE DE SEGURIDAD ABIERTO CON PLAZO, no un estado estable. ***';
--   END $rb$;
-- COMMIT;
-- ═══════════════════════════════════════════════════════════════════════════

-- ═══════════════════════════════════════════════════════════════════════════
-- DESPUES DE APLICAR
-- ═══════════════════════════════════════════════════════════════════════════
-- 1. Verificacion en produccion (solo lectura):
--
--      SELECT r.rolname,
--             has_table_privilege(r.oid,'public.groups','SELECT') AS sel,
--             has_table_privilege(r.oid,'public.groups','INSERT') AS ins,
--             has_table_privilege(r.oid,'public.groups','UPDATE') AS upd,
--             has_table_privilege(r.oid,'public.groups','DELETE') AS del
--        FROM pg_roles r
--       WHERE r.rolname IN ('anon','authenticated','authenticator','service_role','postgres')
--       ORDER BY 1;
--
--    Esperado: anon y authenticated con del=false y sel=true;
--              service_role y postgres con del=true.
--
-- 2. Comprobacion funcional MINIMA desde la app, en este orden:
--      a) un cliente abre el explorador de grupos           (SELECT)
--      b) un proveedor completa el alta de su grupo         (INSERT)
--    Si alguna falla, REVERTIR y reauditar.
--
-- 3. Correr sql/602 antes y despues, exigiendo el mismo numero de PASS.
--
-- 4. SIGUE PENDIENTE, y es la otra mitad del mismo riesgo:
--      * sql/772 — reservations_group_id_fkey a ON DELETE RESTRICT, que
--        protege en la capa de datos aunque alguien reconceda este GRANT.
--      * reservations_client_id_fkey -> auth.users sigue siendo CASCADE:
--        borrar un usuario sigue destruyendo sus reservas. Imprescindible
--        resolverlo ANTES de implementar cualquier baja de cuenta.
-- ═══════════════════════════════════════════════════════════════════════════
