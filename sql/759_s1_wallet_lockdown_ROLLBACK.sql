-- ═══════════════════════════════════════════════════════════════════════════
-- sql/759 ROLLBACK — reabre la escritura directa de wallets,
--                    wallet_transactions y withdrawals
-- ═══════════════════════════════════════════════════════════════════════════
--
-- JAMAS se ejecuta salvo emergencia deliberada.
--
-- ⚠️  ESTE ROLLBACK REABRE UNA VULNERABILIDAD CRITICA. Al terminar, cualquier
--     usuario autenticado podra ejecutar de nuevo:
--         UPDATE wallets SET available_balance = 999999 WHERE user_id = auth.uid();
--     y despues request_withdrawal() creara un retiro 'pending' por ese
--     importe y notificara a los administradores para que transfieran.
--
--     Solo tiene sentido si S1 rompio una operacion legitima que no se detecto
--     en la auditoria. En ese caso: ejecutalo, anota QUE se rompio, y
--     corrige S1 en lugar de dejar la base abierta.
--
-- ORDEN: primero las guardas (capa 3), luego los GRANT (capa 2), luego la
-- politica (capa 1), y la vista al final. Al reves, una capa restaurada
-- quedaria bloqueada por otra que todavia no se ha retirado y el diagnostico
-- se volveria confuso.
--
-- QUE NO HACE: no altera ningun saldo, movimiento ni retiro. Se verifica.
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  REQUIERE CONFIRMACION EXPLICITA. Antes de este archivo, ejecuta:       ║
-- ║                                                                         ║
-- ║      SET s1.rollback_confirmado = 'SI';                                 ║
-- ║                                                                         ║
-- ║  en la MISMA sesion. Sin eso aborta.                                    ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
-- QUE ES Y QUE NO ES ESE GUC — importa no confundirse, porque confundirse
-- aqui lleva a confiar en una proteccion que no existe:
--
--   NO ES UNA MEDIDA DE SEGURIDAD. Cualquiera que pueda ejecutar este archivo
--   puede ejecutar antes la linea del SET; no hay privilegio que lo impida,
--   porque un GUC con prefijo propio lo escribe cualquier rol. Si quien corre
--   esto es hostil, el GUC no lo detiene ni un segundo. Tampoco protege de
--   nada a nivel de base: el que puede hacer GRANT sobre wallets ya puede
--   hacer lo que quiera sin pasar por este archivo.
--
--   LO QUE SI ES: un seguro contra el accidente. Evita el caso realista de
--   pegar el archivo equivocado en una consola de produccion —dos pestañas
--   abiertas, el historial de la terminal, un copiar/pegar de mas— y que la
--   base quede abierta sin que nadie se entere. Para eso sirve, y para eso es
--   suficiente.
--
--   LA PROTECCION DE VERDAD es quien tiene credenciales de postgres sobre esta
--   base. Si esa lista es mas larga de lo que deberia, este GUC no arregla
--   nada.

BEGIN;

-- Mismo cerrojo que sql/759: aqui se CONCEDEN permisos, asi que si el BEGIN
-- se perdiera el rollback podria quedar aplicado a medias (permisos repuestos
-- sin la politica, o al reves). SAVEPOINT falla con 25P01 fuera de un bloque
-- de transaccion y el archivo muere antes de tocar nada.
SAVEPOINT s1rb_en_transaccion;
RELEASE SAVEPOINT s1rb_en_transaccion;

SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

-- FOTO DE LOS DATOS ECONOMICOS — con las MISMAS huellas que sql/759.
-- La version anterior guardaba solo recuentos y dos sumas, y eso deja pasar
-- cualquier cambio que no mueva el total: dos saldos intercambiados entre dos
-- carteras, un movimiento reetiquetado de 'refund' a 'debit_payout', un retiro
-- que pasa de 'pending' a 'completed', o cualquier edicion de total_earned o
-- de los saldos en USD. Un rollback que CONCEDE permisos de escritura sobre
-- las tablas de dinero es el ultimo sitio donde conviene una foto borrosa, asi
-- que aqui se usan las mismas huellas md5 que sql/759 y se añaden las mismas
-- columnas: pending, total_earned, USD, balance_after y processed_at.
CREATE TEMP TABLE _s1rb_foto ON COMMIT DROP AS
SELECT
  (SELECT count(*)                          FROM public.wallets)            AS n_wallets,
  (SELECT COALESCE(sum(available_balance),0) FROM public.wallets)           AS sum_disponible,
  (SELECT COALESCE(sum(pending_balance),0)   FROM public.wallets)           AS sum_pendiente,
  (SELECT COALESCE(sum(total_earned),0)      FROM public.wallets)           AS sum_ganado,
  (SELECT COALESCE(sum(available_balance_usd),0) FROM public.wallets)       AS sum_disponible_usd,
  (SELECT count(*)                          FROM public.wallet_transactions) AS n_movs,
  (SELECT COALESCE(sum(amount),0)           FROM public.wallet_transactions) AS sum_movs,
  (SELECT count(*)                          FROM public.withdrawals)        AS n_retiros,
  (SELECT COALESCE(sum(amount),0)           FROM public.withdrawals)        AS sum_retiros,
  (SELECT md5(string_agg(x, '|' ORDER BY x)) FROM (
     SELECT w.id::text||':'||w.available_balance||':'||w.pending_balance||':'
            ||COALESCE(w.total_earned::text,'-')||':'||COALESCE(w.available_balance_usd::text,'-') AS x
     FROM public.wallets w) s)                                             AS huella_wallets,
  (SELECT md5(string_agg(x, '|' ORDER BY x)) FROM (
     SELECT t.id::text||':'||t.type||':'||t.amount||':'||COALESCE(t.balance_after::text,'-') AS x
     FROM public.wallet_transactions t) s)                                 AS huella_movs,
  (SELECT md5(string_agg(x, '|' ORDER BY x)) FROM (
     SELECT x.id::text||':'||x.amount||':'||x.status||':'||COALESCE(x.processed_at::text,'-') AS x
     FROM public.withdrawals x) s)                                         AS huella_retiros;

-- ═══════════════════════════════════════════════════════════════════════════
-- CERROJO: el estado DEBE ser exactamente el que deja sql/759
-- ═══════════════════════════════════════════════════════════════════════════
-- La primera version de este cerrojo solo abortaba si (no hay guarda Y
-- wallets_own ya existe). Era demasiado laxo: con un estado a medias —por
-- ejemplo S1 aplicado solo en parte, o alguien que ya habia retocado los
-- permisos a mano— este archivo habria CONCEDIDO INSERT/UPDATE/DELETE sobre
-- las tres tablas de dinero encima de una base que nunca los tuvo asi.
--
-- Ahora se exige el estado post-S1 completo, y si algo no encaja se aborta
-- diciendo QUE no encaja, sin tocar un solo permiso.
DO $gate$
DECLARE
  v_fallos text[] := '{}';
  v_n      int;
  v_extra  text;
BEGIN
  -- 0. Confirmacion humana explicita.
  IF COALESCE(current_setting('s1.rollback_confirmado', true), '') <> 'SI' THEN
    RAISE EXCEPTION
      'ROLLBACK NO CONFIRMADO. Este archivo reabre una vulnerabilidad critica. Ejecuta "SET s1.rollback_confirmado = ''SI'';" en esta misma sesion si de verdad quieres revertir S1. Abortando.';
  END IF;

  -- 1. Las tres guardas de S1 deben estar puestas.
  SELECT count(*) INTO v_n
  FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND NOT t.tgisinternal
    AND t.tgname IN ('trg_00_guard_wallets','trg_00_guard_wallet_transactions','trg_00_guard_withdrawals');
  IF v_n <> 3 THEN
    v_fallos := array_append(v_fallos, format('se esperaban las 3 guardas de S1 y hay %s', v_n));
  END IF;

  -- 2. Y su funcion debe existir, y ser SECURITY INVOKER como la dejo S1.
  --    Si fuera SECDEF, el estado no es el que dejo sql/759 y no se sabe que
  --    mas se ha tocado: mejor abortar que reabrir permisos a ciegas.
  IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
                 WHERE n.nspname='public' AND p.proname='guard_wallet_direct_writes') THEN
    v_fallos := array_append(v_fallos, 'falta la funcion guard_wallet_direct_writes');
  ELSIF (SELECT p.prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
         WHERE n.nspname='public' AND p.proname='guard_wallet_direct_writes') THEN
    v_fallos := array_append(v_fallos, 'guard_wallet_direct_writes es SECURITY DEFINER: no es el estado que deja sql/759');
  END IF;

  -- 3. wallets_own NO debe existir: si existe, S1 ya se revirtio (o nunca se
  --    aplico) y volver a crearla duplicaria la politica.
  IF EXISTS (SELECT 1 FROM pg_policies
             WHERE schemaname='public' AND tablename='wallets' AND policyname='wallets_own') THEN
    v_fallos := array_append(v_fallos, 'wallets_own YA existe: S1 no esta aplicado o ya se revirtio');
  END IF;

  -- 4. Los permisos deben estar efectivamente retirados. Si alguno ya esta
  --    concedido, el estado no es post-S1 y este archivo concederia de mas.
  SELECT string_agg(r||' '||pr||' en '||t, ', ') INTO v_extra
  FROM (VALUES ('anon'),('authenticated')) a(r),
       (VALUES ('INSERT'),('UPDATE'),('DELETE'),('TRIGGER')) b(pr),
       (VALUES ('wallets'),('wallet_transactions'),('withdrawals')) c(t)
  WHERE has_table_privilege(a.r, 'public.'||c.t, b.pr);
  IF v_extra IS NOT NULL THEN
    v_fallos := array_append(v_fallos, 'ya hay permisos de escritura concedidos: '||v_extra);
  END IF;

  -- 5. Las politicas que S1 NO debia tocar siguen ahi. Si falta alguna, la
  --    base no esta donde S1 la dejo y restaurar encima empeora el
  --    diagnostico.
  SELECT count(*) INTO v_n FROM pg_policies
  WHERE schemaname='public'
    AND (tablename,policyname) IN (('wallets','wallet_read'),('wallets','wallets_admin_all'),
                                   ('wallets','wallet_service_write'),
                                   ('wallet_transactions','wt_read'),('wallet_transactions','wt_service_write'),
                                   ('withdrawals','wd_owner_select'),('withdrawals','wd_admin_all'),
                                   ('withdrawals','wd_service_all'));
  IF v_n <> 8 THEN
    v_fallos := array_append(v_fallos, format('se esperaban las 8 politicas intactas y hay %s', v_n));
  END IF;

  -- 6. RLS sigue activo en las tres. Reponer permisos sin RLS seria abrir las
  --    tablas enteras a cualquier usuario, no volver al estado previo.
  SELECT count(*) INTO v_n
  FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND c.relname IN ('wallets','wallet_transactions','withdrawals')
    AND c.relrowsecurity;
  IF v_n <> 3 THEN
    v_fallos := array_append(v_fallos, format('RLS activo en %s de 3 tablas: NO se reponen permisos sin RLS', v_n));
  END IF;

  IF array_length(v_fallos, 1) > 0 THEN
    RAISE EXCEPTION
      'El estado de la base NO es el que deja sql/759, asi que este rollback NO se aplica. Motivos: %. No se ha tocado ningun permiso. Revisa a mano antes de insistir.',
      array_to_string(v_fallos, ' | ');
  END IF;

  -- Aviso que no aborta: la logica economica cambio por otra via.
  IF (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.proname='request_withdrawal')
     IS DISTINCT FROM '84ece7404156595c28abd7d991d2278c' THEN
    RAISE WARNING 'request_withdrawal no tiene el md5 auditado. Ni S1 ni este rollback la tocan: alguien mas la cambio. Continuando con el rollback.';
  END IF;

  RAISE NOTICE 'Cerrojo OK: el estado es post-S1 y la reversion esta confirmada.';
END $gate$;

-- ── 1. Las guardas (capa 3) ───────────────────────────────────────────────
DROP TRIGGER IF EXISTS trg_00_guard_withdrawals          ON public.withdrawals;
DROP TRIGGER IF EXISTS trg_00_guard_wallet_transactions  ON public.wallet_transactions;
DROP TRIGGER IF EXISTS trg_00_guard_wallets              ON public.wallets;
DROP FUNCTION IF EXISTS public.guard_wallet_direct_writes();

-- ── 2. Los GRANT (capa 2), exactamente los que habia ──────────────────────
-- Estado previo a sql/759, verificado en relacl:
--   anon=arwdxtm/postgres  y  authenticated=arwdxtm/postgres
-- en las tres tablas. S1 retiro a (INSERT), w (UPDATE), d (DELETE) y
-- t (TRIGGER); conservo r (SELECT), x (REFERENCES) y m (MAINTAIN). Se
-- reponen exactamente los cuatro retirados, ni uno mas.
GRANT INSERT, UPDATE, DELETE, TRIGGER ON public.wallets             TO anon, authenticated;
GRANT INSERT, UPDATE, DELETE, TRIGGER ON public.wallet_transactions TO anon, authenticated;
GRANT INSERT, UPDATE, DELETE, TRIGGER ON public.withdrawals         TO anon, authenticated;

-- ── 3. La politica (capa 1), tal como estaba ──────────────────────────────
-- Original: cmd=ALL, roles={public} (es decir, sin clausula TO),
-- USING (user_id = auth.uid()), WITH CHECK (user_id = auth.uid()).
DROP POLICY IF EXISTS wallets_own ON public.wallets;
CREATE POLICY wallets_own ON public.wallets
  FOR ALL
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

-- ── 4. Las dos vistas de deteccion, al final ──────────────────────────────
-- Son solo lectura y no participan en ningun flujo, pero se retiran para
-- dejar el esquema exactamente como estaba antes de S1.
DROP VIEW IF EXISTS public.v_withdrawals_sin_cargo;
DROP VIEW IF EXISTS public.v_wallet_integrity_alerts;

DO $post$
DECLARE v_f record; v_n int; v_falta text;
BEGIN
  -- 4.1 Los permisos volvieron. LOS QUE HABIA, Y NI UNO MAS.
  --     La version anterior solo comprobaba PRESENCIA: con eso, un rollback
  --     que hubiera concedido de mas pasaba la verificacion sin una queja. Un
  --     archivo cuyo unico trabajo es devolver permisos sobre las tablas de
  --     dinero tiene que demostrar las dos mitades.
  SELECT string_agg(r||' sin '||pr||' en '||t, ', ') INTO v_falta
  FROM (VALUES ('anon'),('authenticated')) a(r),
       (VALUES ('SELECT'),('INSERT'),('UPDATE'),('DELETE'),('TRIGGER')) b(pr),
       (VALUES ('wallets'),('wallet_transactions'),('withdrawals')) c(t)
  WHERE NOT has_table_privilege(a.r, 'public.'||c.t, b.pr);
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'Rollback 4.1a: no se restauraron todos los permisos: %. Abortando.', v_falta;
  END IF;

  -- 4.1b NINGUN PRIVILEGIO DE MAS. El estado previo a S1, verificado en
  --      relacl, era anon=arwdxtm y authenticated=arwdxtm en las tres tablas:
  --      a,r,w,d,x,t,m. Lo que NO estaba es TRUNCATE (D), y es justo el que no
  --      debe aparecer: con TRUNCATE, un rol puede vaciar wallets o
  --      withdrawals de una sentencia, sin pasar por RLS —TRUNCATE no evalua
  --      politicas por fila— y sin dejar un solo registro de que filas habia.
  --      Es mas destructivo que el DELETE que este archivo si repone.
  --      La ronda 3.6 ya retiro TRUNCATE a anon en toda la base; este rollback
  --      no es el sitio por donde debe volver a entrar.
  SELECT string_agg(r||' recupero TRUNCATE en '||t, ', ') INTO v_falta
  FROM (VALUES ('anon'),('authenticated')) a(r),
       (VALUES ('wallets'),('wallet_transactions'),('withdrawals')) c(t)
  WHERE has_table_privilege(a.r, 'public.'||c.t, 'TRUNCATE');
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'Rollback 4.1b: se concedieron privilegios que el estado previo a S1 NO tenia: %. El rollback debe devolver exactamente los 4 que S1 retiro. Abortando.', v_falta;
  END IF;

  -- 4.1c Tampoco se toco el perimetro de PUBLIC. Si el rollback hubiera
  --      concedido a PUBLIC en lugar de a los dos roles nombrados, el alcance
  --      seria mucho mayor que el original y 4.1a no lo notaria: has_table_
  --      privilege devuelve true igual, porque PUBLIC alcanza a anon y a
  --      authenticated por herencia.
  SELECT string_agg(c.relname, ', ') INTO v_falta
  FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public'
    AND c.relname IN ('wallets','wallet_transactions','withdrawals')
    AND array_to_string(COALESCE(c.relacl, '{}'), ',') ~ '(^|,)=[a-zA-Z]*[awdD]';
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'Rollback 4.1c: hay privilegios de escritura concedidos a PUBLIC en %. El estado previo a S1 no los tenia. Abortando.', v_falta;
  END IF;

  -- 4.2 La politica volvio, con su forma original.
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname='public' AND tablename='wallets' AND policyname='wallets_own'
      AND cmd='ALL' AND roles::text='{public}'
      AND qual='(user_id = auth.uid())' AND with_check='(user_id = auth.uid())'
  ) THEN
    RAISE EXCEPTION 'Rollback 4.2: wallets_own no quedo con su forma original. Revisar a mano. Abortando.';
  END IF;

  -- 4.3 No queda rastro de S1.
  SELECT count(*) INTO v_n
  FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND NOT t.tgisinternal
    AND t.tgname IN ('trg_00_guard_wallets','trg_00_guard_wallet_transactions','trg_00_guard_withdrawals');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Rollback 4.3: siguen % guardas. Abortando.', v_n;
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
             WHERE n.nspname='public' AND p.proname='guard_wallet_direct_writes') THEN
    RAISE EXCEPTION 'Rollback 4.3b: guard_wallet_direct_writes sigue existiendo. Abortando.';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
             WHERE n.nspname='public' AND c.relkind='v'
               AND c.relname IN ('v_wallet_integrity_alerts','v_withdrawals_sin_cargo')) THEN
    RAISE EXCEPTION 'Rollback 4.3c: alguna vista de S1 sigue existiendo. Abortando.';
  END IF;

  -- 4.4 Lo que S1 no debia tocar sigue sin tocar.
  SELECT count(*) INTO v_n FROM pg_policies
  WHERE schemaname='public'
    AND (tablename,policyname) IN (('wallets','wallet_read'),('wallets','wallets_admin_all'),
                                   ('wallets','wallet_service_write'),
                                   ('wallet_transactions','wt_read'),('wallet_transactions','wt_service_write'),
                                   ('withdrawals','wd_owner_select'),('withdrawals','wd_admin_all'),
                                   ('withdrawals','wd_service_all'));
  IF v_n <> 8 THEN
    RAISE EXCEPTION 'Rollback 4.4: se esperaban 8 politicas intactas, hay %. Abortando.', v_n;
  END IF;
  -- El md5 de request_withdrawal ya se avisa en el cerrojo, ANTES de tocar
  -- nada, que es donde sirve. No se repite aqui.

  -- 4.5 Ningun dato economico cambio. Mismas comprobaciones que la
  --     postcondicion 6.10 de sql/759: recuentos, sumas Y huellas md5, y se
  --     dice CUAL de las tres tablas cambio en lugar de un mensaje generico.
  SELECT * INTO v_f FROM _s1rb_foto;
  IF v_f.n_wallets  <> (SELECT count(*) FROM public.wallets)
     OR v_f.sum_disponible     IS DISTINCT FROM (SELECT COALESCE(sum(available_balance),0)     FROM public.wallets)
     OR v_f.sum_pendiente      IS DISTINCT FROM (SELECT COALESCE(sum(pending_balance),0)       FROM public.wallets)
     OR v_f.sum_ganado         IS DISTINCT FROM (SELECT COALESCE(sum(total_earned),0)          FROM public.wallets)
     OR v_f.sum_disponible_usd IS DISTINCT FROM (SELECT COALESCE(sum(available_balance_usd),0) FROM public.wallets)
     OR v_f.huella_wallets     IS DISTINCT FROM (SELECT md5(string_agg(x,'|' ORDER BY x)) FROM (
          SELECT w.id::text||':'||w.available_balance||':'||w.pending_balance||':'
                 ||COALESCE(w.total_earned::text,'-')||':'||COALESCE(w.available_balance_usd::text,'-') AS x
          FROM public.wallets w) s) THEN
    RAISE EXCEPTION 'Rollback 4.5a: cambio alguna cartera. Abortando.';
  END IF;
  IF v_f.n_movs <> (SELECT count(*) FROM public.wallet_transactions)
     OR v_f.sum_movs    IS DISTINCT FROM (SELECT COALESCE(sum(amount),0) FROM public.wallet_transactions)
     OR v_f.huella_movs IS DISTINCT FROM (SELECT md5(string_agg(x,'|' ORDER BY x)) FROM (
          SELECT t.id::text||':'||t.type||':'||t.amount||':'||COALESCE(t.balance_after::text,'-') AS x
          FROM public.wallet_transactions t) s) THEN
    RAISE EXCEPTION 'Rollback 4.5b: cambio algun movimiento. Abortando.';
  END IF;
  IF v_f.n_retiros <> (SELECT count(*) FROM public.withdrawals)
     OR v_f.sum_retiros      IS DISTINCT FROM (SELECT COALESCE(sum(amount),0) FROM public.withdrawals)
     OR v_f.huella_retiros   IS DISTINCT FROM (SELECT md5(string_agg(x,'|' ORDER BY x)) FROM (
          SELECT x.id::text||':'||x.amount||':'||x.status||':'||COALESCE(x.processed_at::text,'-') AS x
          FROM public.withdrawals x) s) THEN
    RAISE EXCEPTION 'Rollback 4.5c: cambio algun retiro. Abortando.';
  END IF;

  RAISE WARNING 'ROLLBACK DE S1 COMPLETADO. La escritura directa sobre wallets esta ABIERTA de nuevo: un usuario autenticado puede inflar su propio saldo y solicitar un retiro. Corrige S1 y vuelve a aplicarlo cuanto antes.';
END $post$;

COMMIT;
