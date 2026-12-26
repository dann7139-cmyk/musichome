-- ═══════════════════════════════════════════════════════════════════════════
-- sql/759 — ETAPA S1: cierre de escritura directa en wallets,
--                     wallet_transactions y withdrawals
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR hasta autorizacion explicita.
--
-- QUE CIERRA
-- ----------
-- Hoy cualquier usuario autenticado puede hacer:
--     UPDATE wallets SET available_balance = 999999 WHERE user_id = auth.uid();
-- y a continuacion llamar a request_withdrawal(), que confia en esa columna,
-- crea un retiro en estado 'pending' y notifica a los administradores para que
-- hagan la transferencia SPEI.
--
-- La via existe por DOS capas abiertas a la vez:
--   1. GRANT  : anon y authenticated tienen INSERT/UPDATE/DELETE/TRIGGER sobre
--               las tres tablas (relacl = arwdxtm para ambos roles).
--   2. POLICY : `wallets_own` es cmd=ALL para {public} con
--               USING/WITH CHECK (user_id = auth.uid()), es decir acota la
--               FILA pero no las COLUMNAS.
--
-- En wallet_transactions y withdrawals la capa 2 ya esta cerrada (no existe
-- ninguna politica de escritura para anon/authenticated), asi que ahi el
-- GRANT abierto es exposicion latente, no explotable hoy. En `wallets` las
-- dos capas estan abiertas y la via es real.
--
-- POR QUE NO ROMPE NADA
-- ---------------------
-- Las funciones que escriben en estas tablas son TODAS SECURITY DEFINER y
-- TODAS propiedad de `postgres`, que tiene rolbypassrls=true y ademas es el
-- dueño de las tablas (relforcerowsecurity=false). Dentro de ellas
-- current_user es 'postgres', por lo que ni el REVOKE ni las politicas ni la
-- guarda nueva las afectan. Los dos cron de dinero
-- (release-eligible-payments, release-express-locks) corren con
-- username=postgres. La app no escribe NUNCA estas tablas de forma directa:
-- WithdrawScreen usa rpc('request_withdrawal'), WalletScreen usa
-- rpc('save_bank_account'), y todo el panel Admin (movil y web) usa
-- admin_withdrawals_queue / admin_complete_payout / admin_refund_withdrawal.
-- AdminWithdrawalsScreen, que era el unico camino directo, se elimino el
-- 2026-07-18 (ver navigation/AppNavigator.tsx:156).
--
-- CUANTAS SON ESAS FUNCIONES: no se da una cifra. Las versiones anteriores de
-- este archivo decian "33" en seis sitios, y esa cifra era una FOTO de un
-- barrido manual, no algo que este archivo compruebe. El numero cambia con
-- cada migracion que añade o reescribe una funcion de dinero, y escribirlo en
-- un comentario crea una falsa precision: nadie lo actualiza y acaba
-- contradiciendo al catalogo. El conjunto que importa es el que ENUMERA la
-- precondicion 1.3 en tiempo de ejecucion, y es ese el que gobierna si la
-- migracion procede o aborta. Si quieres el recuento del dia:
--   SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
--   WHERE p.prokind='f' AND p.prosecdef
--     AND p.prosrc ~* '(insert\s+into|update|delete\s+from|merge\s+into)[^;]*\m(wallets|wallet_transactions|withdrawals)\M';
--
-- Precedente en esta misma base: `group_payment_requests` ya tiene
-- anon=rxtm/authenticated=rxtm (solo lectura) y su flujo funciona porque
-- group_request_payment es SECDEF. S1 aplica ese mismo patron.
--
-- LO QUE ESTA MIGRACION NO HACE
-- -----------------------------
--   · NO toca ningun importe, movimiento ni retiro existente.
--   · NO modifica la logica economica de request_withdrawal (su md5 se
--     verifica al final como prueba de que sigue intacta).
--   · NO toca las politicas de SELECT, ni la publicacion de realtime, asi que
--     WalletScreen, WithdrawScreen y los paneles Admin siguen leyendo igual.
--   · NO toca group_wallets ni wallet_transactions_legacy (ver NOTA FINAL).

BEGIN;

-- Prueba de que esto corre DENTRO de un bloque de transaccion explicito.
-- SAVEPOINT falla con 25P01 fuera de uno, asi que si el BEGIN se perdiera por
-- el camino (un ejecutor que trocee el archivo, autocommit), este archivo
-- aborta aqui en lugar de dejar a medias el DROP POLICY o el REVOKE.
SAVEPOINT s1_en_transaccion;
RELEASE SAVEPOINT s1_en_transaccion;

-- Esta migracion toma locks fuertes sobre las tres tablas (ACCESS EXCLUSIVE
-- por DROP POLICY y por REVOKE; SHARE ROW EXCLUSIVE por CREATE TRIGGER), lo
-- que bloquea el acceso concurrente mientras dure. Con estos dos limites, si
-- otra sesion tiene la tabla tomada se rinde en 5 s en vez de encolarse, y
-- nunca puede quedarse colgada reteniendo las tablas de dinero.
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 0 — FOTO DE LOS DATOS ECONOMICOS (para probar que no cambian)
-- ═══════════════════════════════════════════════════════════════════════════
CREATE TEMP TABLE _s1_foto ON COMMIT DROP AS
SELECT
  (SELECT count(*)                       FROM public.wallets)              AS n_wallets,
  (SELECT COALESCE(sum(available_balance),0)     FROM public.wallets)       AS sum_disponible,
  (SELECT COALESCE(sum(pending_balance),0)       FROM public.wallets)       AS sum_pendiente,
  (SELECT COALESCE(sum(total_earned),0)          FROM public.wallets)       AS sum_ganado,
  (SELECT COALESCE(sum(available_balance_usd),0) FROM public.wallets)       AS sum_disponible_usd,
  (SELECT count(*)                       FROM public.wallet_transactions)   AS n_movs,
  (SELECT COALESCE(sum(amount),0)        FROM public.wallet_transactions)   AS sum_movs,
  (SELECT count(*)                       FROM public.withdrawals)           AS n_retiros,
  (SELECT COALESCE(sum(amount),0)        FROM public.withdrawals)           AS sum_retiros,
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
-- BLOQUE 1 — PRECONDICIONES: el mundo debe ser el que se auditó
-- ═══════════════════════════════════════════════════════════════════════════
DO $pre$
DECLARE
  v_n int;
  v_malos text;
  v_avisos text;
BEGIN
  -- 1.1 Las tres tablas existen, con RLS activo y sin FORCE.
  SELECT count(*) INTO v_n
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind = 'r'
    AND c.relname IN ('wallets','wallet_transactions','withdrawals')
    AND c.relrowsecurity AND NOT c.relforcerowsecurity
    AND pg_get_userbyid(c.relowner) = 'postgres';
  IF v_n <> 3 THEN
    RAISE EXCEPTION 'Precondicion 1.1: se esperaban 3 tablas con RLS activo, sin FORCE y propiedad de postgres; hay %. Abortando.', v_n;
  END IF;

  -- 1.2 `postgres` puede saltarse RLS. Si esto cambiara, el REVOKE si
  --     romperia las funciones SECDEF escritoras.
  IF NOT (SELECT rolbypassrls FROM pg_roles WHERE rolname = 'postgres') THEN
    RAISE EXCEPTION 'Precondicion 1.2: postgres ya no tiene BYPASSRLS. Las funciones SECDEF quedarian sujetas a RLS. Abortando.';
  END IF;

  -- 1.3 TODA funcion que escriba en estas tablas es SECDEF y de postgres.
  --     Si apareciera una que no lo sea, el REVOKE la rompe.
  --
  --     ALCANCE AMPLIADO respecto a la version anterior de este archivo, que
  --     mirando solo `nspname='public'` y `prokind='f'` tenia CUATRO puntos
  --     ciegos, cada uno capaz de dejar pasar una escritora que el REVOKE
  --     romperia en produccion:
  --       · OTROS ESQUEMAS. Una funcion en `app`, `api` o cualquier esquema
  --         propio puede escribir `public.wallets` igual de bien. Se barren
  --         todos los esquemas y solo se excluyen los del sistema y las
  --         funciones que pertenecen a una extension (pg_depend deptype='e'),
  --         que no son nuestras ni las vamos a reescribir.
  --       · PROCEDIMIENTOS. prokind='p' (CALL) tambien escribe. Ahora entran
  --         'f' y 'p'.
  --       · MERGE. Postgres 15+ lo admite y el regex no lo contemplaba, asi
  --         que una escritora por MERGE era invisible.
  --       · SQL DINAMICO. `EXECUTE format('UPDATE %I ...')` no encaja en
  --         ningun regex de texto fijo. No se puede resolver estaticamente,
  --         asi que no se finge: se AVISA (ver 1.3b).
  SELECT string_agg(n.nspname || '.' || p.proname
                    || ' (kind=' || p.prokind
                    || ', secdef=' || p.prosecdef
                    || ', owner=' || pg_get_userbyid(p.proowner) || ')', ', ')
    INTO v_malos
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname NOT IN ('pg_catalog','information_schema','pg_toast')
    AND p.prokind IN ('f','p')
    AND p.prosrc IS NOT NULL
    AND NOT EXISTS (SELECT 1 FROM pg_depend d
                     WHERE d.objid = p.oid AND d.classid = 'pg_proc'::regclass
                       AND d.deptype = 'e')
    AND p.prosrc ~* '(insert\s+into|update|delete\s+from|merge\s+into)[^;]*\m(wallets|wallet_transactions|withdrawals)\M'
    AND (NOT p.prosecdef OR pg_get_userbyid(p.proowner) <> 'postgres');
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Precondicion 1.3: hay funciones escritoras que NO son SECDEF de postgres: %. El REVOKE las romperia. Abortando.', v_malos;
  END IF;

  -- 1.3b SQL DINAMICO y LLAMADAS INDIRECTAS — AVISA, NO ABORTA.
  --      Por que no aborta, dicho en claro para que nadie lo "arregle"
  --      convirtiendolo en excepcion: ninguno de los dos casos rompe por el
  --      REVOKE.
  --        · Una llamada indirecta (F llama a W, que es SECDEF de postgres)
  --          escribe DENTRO de W, donde current_user ya es 'postgres'. Sigue
  --          funcionando y la guarda la deja pasar. Es superficie de
  --          CONFIANZA, no de rotura: cualquier funcion puede apoyarse en una
  --          SECDEF legitima para mover dinero sin ser ella misma SECDEF.
  --        · El SQL dinamico no es decidible leyendo el catalogo. Un aviso
  --          honesto vale mas que un regex que da falsa cobertura.
  --      Lo que se gana con el aviso: la lista queda IMPRESA en el log de la
  --      migracion, asi que si S1 rompiera algo se sabe de inmediato donde
  --      mirar, en lugar de empezar la busqueda a ciegas.
  SELECT string_agg(x.etiqueta, ', ') INTO v_avisos
  FROM (
    -- SQL dinamico que menciona alguna de las tres tablas
    SELECT DISTINCT n.nspname||'.'||p.proname||' (sql dinamico)' AS etiqueta
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname NOT IN ('pg_catalog','information_schema','pg_toast')
      AND p.prokind IN ('f','p') AND p.prosrc IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM pg_depend d
                       WHERE d.objid = p.oid AND d.classid = 'pg_proc'::regclass AND d.deptype = 'e')
      AND p.prosrc ~* '\mexecute\M'
      AND p.prosrc ~* '\m(wallets|wallet_transactions|withdrawals)\M'
      AND (NOT p.prosecdef OR pg_get_userbyid(p.proowner) <> 'postgres')
    UNION
    -- Llamadas indirectas: funciones NO SECDEF-de-postgres que invocan por
    -- nombre a una escritora directa. Se compara con strpos y no con un
    -- regex construido al vuelo, para que un nombre con caracteres raros no
    -- rompa la comprobacion.
    SELECT DISTINCT m.nspname||'.'||q.proname||' (llama a '||e.proname||')' AS etiqueta
    FROM pg_proc q JOIN pg_namespace m ON m.oid = q.pronamespace
    CROSS JOIN LATERAL (
      SELECT p2.oid, p2.proname
      FROM pg_proc p2 JOIN pg_namespace n2 ON n2.oid = p2.pronamespace
      WHERE n2.nspname NOT IN ('pg_catalog','information_schema','pg_toast')
        AND p2.prokind IN ('f','p') AND p2.prosrc IS NOT NULL
        AND p2.prosrc ~* '(insert\s+into|update|delete\s+from|merge\s+into)[^;]*\m(wallets|wallet_transactions|withdrawals)\M'
    ) e
    WHERE m.nspname NOT IN ('pg_catalog','information_schema','pg_toast')
      AND q.prokind IN ('f','p') AND q.prosrc IS NOT NULL
      AND q.oid <> e.oid
      AND NOT EXISTS (SELECT 1 FROM pg_depend d
                       WHERE d.objid = q.oid AND d.classid = 'pg_proc'::regclass AND d.deptype = 'e')
      AND strpos(lower(q.prosrc), lower(e.proname)||'(') > 0
      AND (NOT q.prosecdef OR pg_get_userbyid(q.proowner) <> 'postgres')
  ) x;
  IF v_avisos IS NOT NULL THEN
    RAISE WARNING 'Precondicion 1.3b (AVISO, no aborta): escrituras posibles por via indirecta o SQL dinamico, desde funciones que no son SECDEF de postgres: %. No rompen por el REVOKE (escriben dentro de una SECDEF), pero quedan anotadas.', v_avisos;
  END IF;

  -- 1.4 La politica que se va a retirar existe y es la esperada.
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname='public' AND tablename='wallets' AND policyname='wallets_own'
      AND cmd='ALL' AND qual='(user_id = auth.uid())'
  ) THEN
    RAISE EXCEPTION 'Precondicion 1.4: wallets_own no es la politica ALL esperada. Revisar a mano antes de continuar. Abortando.';
  END IF;

  -- 1.5 La lectura legitima sobrevive SIN crear politicas nuevas.
  --     wallet_read (propia) y wallets_admin_all (admin) deben existir ya.
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public'
                   AND tablename='wallets' AND policyname='wallet_read' AND cmd='SELECT') THEN
    RAISE EXCEPTION 'Precondicion 1.5a: falta wallet_read. Retirar wallets_own dejaria al usuario sin leer su cartera. Abortando.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public'
                   AND tablename='wallets' AND policyname='wallets_admin_all' AND cmd='SELECT') THEN
    RAISE EXCEPTION 'Precondicion 1.5b: falta wallets_admin_all. El panel Admin perderia la lectura global. Abortando.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public'
                   AND tablename='wallet_transactions' AND policyname='wt_read' AND cmd='SELECT') THEN
    RAISE EXCEPTION 'Precondicion 1.5c: falta wt_read. Se romperia WalletScreen y su suscripcion realtime. Abortando.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public'
                   AND tablename='withdrawals' AND policyname='wd_owner_select' AND cmd='SELECT') THEN
    RAISE EXCEPTION 'Precondicion 1.5d: falta wd_owner_select. Abortando.';
  END IF;

  -- 1.6 No hay ACL por columna: revocar a nivel tabla es suficiente.
  SELECT count(*) INTO v_n
  FROM pg_attribute a JOIN pg_class c ON c.oid=a.attrelid JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND c.relname IN ('wallets','wallet_transactions','withdrawals')
    AND a.attnum>0 AND NOT a.attisdropped AND a.attacl IS NOT NULL;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Precondicion 1.6: hay % ACL por columna. El REVOKE de tabla no las retira. Abortando.', v_n;
  END IF;

  -- 1.7 Ninguna vista AJENA depende de estas tablas (una vista sin
  --     security_invoker corre como su dueño y podria filtrar saldos o
  --     convertirse en una via de escritura).
  --     Se excluyen las dos vistas que crea este propio archivo: sin esa
  --     exclusion, la migracion abortaba al reaplicarse —y lo hacia con un
  --     mensaje que apuntaba al sitio equivocado.
  SELECT string_agg(c.relname, ', ') INTO v_malos
  FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND c.relkind IN ('v','m')
    AND c.relname NOT IN ('v_wallet_integrity_alerts','v_withdrawals_sin_cargo')
    AND pg_get_viewdef(c.oid) ~* '\m(wallets|wallet_transactions|withdrawals)\M';
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Precondicion 1.7: hay vistas ajenas sobre estas tablas: %. Revisar su security_invoker antes de continuar. Abortando.', v_malos;
  END IF;

  -- 1.8 La logica economica de request_withdrawal es la auditada.
  IF (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.proname='request_withdrawal')
     IS DISTINCT FROM '84ece7404156595c28abd7d991d2278c' THEN
    RAISE EXCEPTION 'Precondicion 1.8: request_withdrawal cambio desde la auditoria. Reauditar antes de continuar. Abortando.';
  END IF;

  RAISE NOTICE 'Precondiciones 1.1-1.8 OK.';
END $pre$;

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 2 — CAPA 1: retirar la politica de escritura de `wallets`
-- ═══════════════════════════════════════════════════════════════════════════
-- `wallets_own` es cmd=ALL, asi que tambien concedia SELECT. Se puede retirar
-- sin crear nada nuevo porque la lectura ya la cubren DOS politicas que no se
-- tocan: `wallet_read` (la propia cartera) y `wallets_admin_all` (Admin ve
-- todas). Verificado en la precondicion 1.5.
--
-- NO se sustituye por una politica de escritura mas estrecha: no existe
-- ninguna escritura legitima del cliente sobre `wallets`. Los datos bancarios
-- se guardan con save_bank_account (SECDEF) y la cartera se crea con
-- create_wallet_for_new_profile (trigger SECDEF).
DROP POLICY IF EXISTS wallets_own ON public.wallets;

-- wallet_transactions y withdrawals NO necesitan cambio de politica: no tienen
-- ninguna politica de escritura para anon/authenticated. Se dejan intactas a
-- proposito, incluida `wd_admin_all`, para que el rollback sea trivial y para
-- no alterar la lectura global del Admin.

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 3 — CAPA 2: retirar los GRANT de escritura
-- ═══════════════════════════════════════════════════════════════════════════
-- Estado actual de las tres: anon=arwdxtm, authenticated=arwdxtm
--   a=INSERT  r=SELECT  w=UPDATE  d=DELETE  x=REFERENCES  t=TRIGGER  m=MAINTAIN
-- Se retiran a, w, d y t. Se CONSERVAN r (la lectura legitima), x y m.
--
-- Se incluye TRIGGER porque es una via real de escalada: con TRIGGER sobre la
-- tabla, un rol puede colgar una funcion de trigger ya existente y hacer que
-- se ejecute con cada escritura. No requiere CREATE en el esquema (anon y
-- authenticated no lo tienen, verificado: has_schema_privilege = false).
-- Ningun codigo de la app hace DDL, asi que retirarlo no afecta a nada.
--
-- Se revoca tambien a `anon`, que hoy tiene exactamente los mismos permisos
-- que `authenticated` sobre las tres tablas.
REVOKE INSERT, UPDATE, DELETE, TRIGGER ON public.wallets              FROM anon, authenticated;
REVOKE INSERT, UPDATE, DELETE, TRIGGER ON public.wallet_transactions   FROM anon, authenticated;
REVOKE INSERT, UPDATE, DELETE, TRIGGER ON public.withdrawals           FROM anon, authenticated;

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 4 — CAPA 3: guarda en el propio motor
-- ═══════════════════════════════════════════════════════════════════════════
-- Redundante hoy respecto a los bloques 2 y 3, y es justo el punto: si alguien
-- vuelve a conceder un GRANT o añade una politica permisiva en el futuro, esta
-- capa sigue cerrada. Es el mismo planteamiento de guard_reservation_columns
-- (sql/694), con una diferencia deliberada:
--
--   guard_reservation_columns decide con
--       v_jwt_role IN ('service_role', '')  OR  current_user IN (...)
--   El '' trata el claim vacio como backend: es una forma fail-open. Aqui se
--   usa SOLO `current_user`, que no es un claim del JWT sino el rol efectivo
--   de Postgres, y por tanto no lo puede influir quien llama:
--       · peticion normal de PostgREST ....... current_user = 'authenticated'
--       · peticion con service_role key ...... current_user = 'service_role'
--       · dentro de una SECDEF de postgres ... current_user = 'postgres'
--       · cron (username=postgres) ........... current_user = 'postgres'
--   Las funciones escritoras caen en el tercer caso.
--
-- NO hay capa de bypass para admin, a diferencia de guard_reservation_columns.
-- Motivo: en `wallets` y `wallet_transactions` el Admin solo tiene SELECT hoy,
-- asi que un bypass le CONCEDERIA algo nuevo; y en `withdrawals` su politica
-- `wd_admin_all` queda sin efecto para escritura por el REVOKE del bloque 3,
-- que alcanza a cualquier usuario del rol `authenticated`, Admin incluido. El
-- Admin conserva toda su capacidad a traves de sus RPC SECDEF:
-- admin_complete_payout, admin_refund_withdrawal y admin_withdrawals_queue.
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  ESTA FUNCION NO PUEDE SER *SECURITY DEFINER*. NUNCA.                   ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
-- La primera version de este archivo la declaro SECURITY DEFINER y eso la
-- convertia en un NO-OP QUE AUTORIZABA TODO. El manual de PostgreSQL lo dice
-- sin ambiguedad sobre current_user: "cambia durante la ejecucion de
-- funciones con el atributo SECURITY DEFINER". Siendo SECDEF propiedad de
-- postgres, dentro de ella current_user valia SIEMPRE 'postgres', viniera la
-- escritura de donde viniera: v_backend salia verdadero y la guarda devolvia
-- NEW para cualquiera.
--
-- SECURITY INVOKER hereda el usuario EFECTIVO del llamador, y por eso
-- discrimina bien. Los cuatro casos:
--
--   origen de la escritura           session_user     current_user  -> guarda
--   ------------------------------   --------------   ------------  ---------
--   cliente escribe directo          authenticator    authenticated BLOQUEA
--   anon escribe directo             authenticator    anon          BLOQUEA
--   cliente llama a una RPC SECDEF   authenticator    postgres      permite
--   cron / service_role              postgres / —     postgres /
--                                                     service_role  permite
--
-- Es decir: la sustitucion que hace SECURITY DEFINER ocurre EXACTAMENTE donde
-- la queremos —dentro de las RPC legitimas— y solo ahi.
--
-- Precedente de la casa, verificado en el catalogo: guard_reservation_columns
-- (sql/694, en produccion) y guard_group_platform_columns son las dos
-- SECURITY INVOKER (prosecdef = false). Las guardas que SI son SECDEF en esta
-- base —guard_quote_spam, guard_cross_border_quote, guard_event_request_spam—
-- lo son con motivo: consultan otras tablas y necesitan privilegio de
-- lectura, no identifican al llamador.
--
-- LO QUE NO SE PUEDE HACER EN TIEMPO DE EJECUCION, y conviene saberlo: no
-- existe ninguna señal que distinga "guarda mal declarada como SECDEF" de
-- "RPC legitima". En ambos casos current_user='postgres' y
-- session_user='authenticator'. session_user no sirve porque SECURITY DEFINER
-- no lo altera, asi que vale 'authenticator' en los dos. La defensa es
-- ESTRUCTURAL y esta en cuatro sitios:
--   1. aqui, con SECURITY INVOKER declarado de forma explicita;
--   2. en la postcondicion 6.6b, que ABORTA la migracion si es SECDEF;
--   3. en sql/761 T13, que falla si una escritura directa pasa con el GRANT
--      y la politica repuestos a proposito. Vive en 761 y NO en 760 porque
--      para medir la capa 3 hay que reabrir las capas 1 y 2 unas sentencias,
--      y eso no se hace contra produccion: 761 es solo para una base aislada;
--   4. en sql/760 T13C, que comprueba prosecdef de forma estatica. Esta si
--      corre contra produccion, porque solo LEE el catalogo.
--
-- CONFIANZA QUE SI ASUME, dicha en claro: la guarda trata como legitima
-- CUALQUIER funcion SECURITY DEFINER propiedad de postgres que escriba en
-- estas tablas. Ese conjunto no es infinito ni desconocido: la precondicion
-- 1.3 lo ENUMERA en tiempo de ejecucion, y junto con la postcondicion 6.9
-- aborta si aparece una escritora que no sea SECDEF de postgres.
CREATE OR REPLACE FUNCTION public.guard_wallet_direct_writes()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER          -- EXPLICITO. Ver el bloque de arriba antes de tocarlo.
SET search_path TO public
AS $fn$
DECLARE
  v_efectivo text := current_user;
BEGIN
  IF v_efectivo IN ('postgres', 'service_role', 'supabase_admin') THEN
    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
  END IF;

  RAISE EXCEPTION
    'forbidden: % no admite % directo (rol efectivo: %)', TG_TABLE_NAME, TG_OP, v_efectivo
    USING ERRCODE = '42501',
          HINT = 'El dinero lo mueve el backend. Retiros: request_withdrawal. Datos bancarios: save_bank_account. Admin: admin_complete_payout o admin_refund_withdrawal.';
END
$fn$;

COMMENT ON FUNCTION public.guard_wallet_direct_writes() IS
  'sql/759 (S1). Tercera capa: ninguna escritura directa desde anon/authenticated en wallets, wallet_transactions ni withdrawals. SECURITY INVOKER OBLIGATORIO: como SECURITY DEFINER, current_user seria siempre su dueño y la guarda autorizaria TODO. Discrimina por current_user, nunca por el claim de rol del JWT.';

-- EXECUTE explicito, como lo tienen guard_reservation_columns y
-- guard_group_platform_columns. Siendo SECURITY INVOKER, si PostgreSQL llegara
-- a comprobar el privilegio al disparar el trigger, sin estos GRANT el cliente
-- veria un "permission denied for function" en lugar del mensaje de la guarda:
-- seguiria bloqueado, pero con un error que no explica nada. No se depende del
-- EXECUTE que PUBLIC recibe por omision.
REVOKE ALL ON FUNCTION public.guard_wallet_direct_writes() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.guard_wallet_direct_writes()
  TO anon, authenticated, service_role;

-- Prefijo _00_ para que dispare ANTES que cualquier otro trigger. En
-- `wallets` eso lo deja por delante de trg_capture_previous_balance.
DROP TRIGGER IF EXISTS trg_00_guard_wallets ON public.wallets;
CREATE TRIGGER trg_00_guard_wallets
  BEFORE INSERT OR UPDATE OR DELETE ON public.wallets
  FOR EACH ROW EXECUTE FUNCTION public.guard_wallet_direct_writes();

DROP TRIGGER IF EXISTS trg_00_guard_wallet_transactions ON public.wallet_transactions;
CREATE TRIGGER trg_00_guard_wallet_transactions
  BEFORE INSERT OR UPDATE OR DELETE ON public.wallet_transactions
  FOR EACH ROW EXECUTE FUNCTION public.guard_wallet_direct_writes();

DROP TRIGGER IF EXISTS trg_00_guard_withdrawals ON public.withdrawals;
CREATE TRIGGER trg_00_guard_withdrawals
  BEFORE INSERT OR UPDATE OR DELETE ON public.withdrawals
  FOR EACH ROW EXECUTE FUNCTION public.guard_wallet_direct_writes();

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 5 — DETECTOR DE ANOMALIAS
--            ESTO NO ES UNA CONCILIACION CONTABLE. Ver los limites abajo.
-- ═══════════════════════════════════════════════════════════════════════════
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  LIMITES, ANTES QUE NADA. No uses estas vistas para cerrar libros.      ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
--  · NO recalculan el saldo correcto de nadie. No se puede: ver abajo.
--  · NO hay ningun enlace real entre un retiro y su movimiento. Verificado:
--    `wallet_transactions` no tiene clave ajena a `withdrawals`, su columna
--    `payout_request_id` esta en NULL en las 15 filas que existen, y NINGUNA
--    funcion la escribe. request_withdrawal inserta el retiro y el movimiento
--    sin referenciarlos entre si. Asi que emparejarlos solo puede ser
--    HEURISTICO, y lo es: por (user_id, importe, cercania temporal).
--  · Las carteras de proveedores quedan FUERA del alcance aritmetico: parte
--    de su flujo vive en `group_wallets`, que estas vistas no leen.
--  · Un resultado sin alertas NO demuestra que la contabilidad cuadre. Solo
--    dice que no se violo ninguno de los invariantes comprobados.
--
-- Lo que SI hacen: marcar situaciones que son imposibles con cualquier
-- convenio de signos, y no modificar ni un importe.
--
-- Por que no recalcula: hoy hay 15 movimientos en total, de 3 tipos, TODOS
-- positivos. No existe ni un solo movimiento de cargo, asi que el convenio de
-- signos no se puede deducir de los datos. Del codigo se extraen al menos 13
-- valores distintos de `type` y algunos son ambiguos de entrada:
-- `credit_pending` acredita pending_balance y no available_balance, y
-- `commission` significa ingreso en la cartera de la plataforma pero el corte
-- de la plataforma cuando va asociado a un grupo. Sumar con un signo
-- inventado produciria un "descuadre" falso y eso es peor que no conciliar.
--
-- En su lugar se comprueban invariantes que se cumplen con CUALQUIER convenio
-- de signos, y por tanto no pueden dar un falso positivo por esa via:
--
--   A. saldo > 0 y CERO movimientos  → saldo sin respaldo.
--   B. saldo > suma de |importes| de todos sus movimientos → imposible, por
--      mucho que todos fueran abonos: el saldo supera el total jamas
--      registrado.
--   C. MAS retiros que movimientos 'debit_payout' → al menos un retiro sin
--      cargo. La primera version de esta vista preguntaba si el usuario tenia
--      CERO movimientos de cargo, y con eso tres retiros respaldados por un
--      solo cargo no levantaban ninguna alerta. Ahora se comparan los
--      RECUENTOS. Aun asi, C es por CARTERA, no por retiro: dice "a este
--      usuario le falta algun cargo", no cual. Para eso esta la segunda
--      vista, v_withdrawals_sin_cargo.
--   C2. suma de retiros VIGENTES distinta de la suma NETA de cargos →
--      desajuste de importe aunque los recuentos coincidan (p. ej. un cargo de
--      10 frente a un retiro de 1000).
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  C Y C2 TIENEN QUE CONTAR LA MISMA HISTORIA. Antes no lo hacian.        ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
-- El ciclo de vida real de un retiro rechazado, verificado en el codigo de las
-- dos funciones que lo producen:
--   1. `request_withdrawal` crea el retiro e inserta UN 'debit_payout'.
--   2. `admin_refund_withdrawal` (sql/88) pone status='rejected', devuelve el
--      importe al saldo e inserta UN 'refund' por el mismo importe. NO borra
--      ni revierte el 'debit_payout': el cargo original sigue en la tabla.
--
-- De ahi se sigue que:
--   · POR RECUENTO (C): todo retiro, rechazado o no, dejo su cargo. Asi que
--     lo correcto es comparar TODOS los retiros contra TODOS los cargos, que
--     es lo que C hace. Un rechazado no desequilibra el recuento.
--   · POR IMPORTE (C2): aqui estaba el fallo. C2 comparaba
--     `total_retirado_vigente` —que EXCLUYE los rechazados— contra
--     `total_cargado` —que los INCLUYE—. Las dos mitades hablaban de
--     conjuntos distintos, asi que CADA retiro rechazado y reembolsado
--     levantaba una alerta C2 para siempre, sin que nada estuviera mal. En una
--     base donde rechazar un retiro es una operacion NORMAL del Admin, eso
--     convierte la alerta en ruido permanente y, peor, entrena a ignorarla.
--     Ahora C2 compara los retiros vigentes contra el cargo NETO
--     (cargos − reembolsos), que es la magnitud homologa.
--
-- El reembolso se identifica por `type='refund'` Y por mencion a "retiro
-- rechazado" en la descripcion, que es lo que escribe sql/88. El filtro de
-- descripcion no es cosmetico: `refund` se usa tambien para devoluciones al
-- CLIENTE por cancelacion de evento, que no tienen nada que ver con un retiro
-- y no deben netearse contra los cargos. Si alguien cambia ese texto en
-- sql/88, C2 volvera a dar falsos positivos: queda dicho aqui a proposito.
--
--   D. movimientos con balance_after NULL → INFORMATIVO, no alerta.
--      Se degrado a proposito. balance_after es una columna de conveniencia y
--      hay funciones escritoras legitimas que insertan sin rellenarla, asi que
--      un valor NULL no demuestra ninguna anomalia: es un hueco en el rastro,
--      que es util para decidir por donde auditar, pero no una conclusion.
--      Mantenerlo como "alerta" lo ponia al mismo nivel que un saldo forjado y
--      eso devalua las alertas que si significan algo. La columna se llama
--      ahora `info_d_rastro_incompleto` para que el nombre no prometa mas de
--      lo que mide.
--
-- Un saldo forjado cae en A o en B de inmediato: inflar available_balance no
-- genera movimiento alguno.
--
-- security_invoker=true: la vista hereda el RLS de las tablas, asi que cada
-- usuario solo ve su propia cartera y el Admin las ve todas. No concede nada
-- que el invocador no tuviera ya.
-- DOS CUIDADOS QUE LA PRIMERA VERSION DE ESTA VISTA NO TENIA:
--
--   1. ATRIBUCION POR GRUPO. Hay 9 funciones que registran el movimiento con
--      `group_id` y dejan `user_id` en NULL (hoy existe ya 1 fila asi).
--      Filtrar por user_id IS NOT NULL dejaba esos movimientos fuera del
--      techo y producia una alerta falsa en cuanto un proveedor cobrara. Aqui
--      se atribuyen por user_id O por los grupos que el usuario posee.
--      Depender de `groups` es seguro bajo security_invoker: tiene
--      groups_select_all con USING=true, asi que RLS no esconde filas y la
--      atribucion no queda incompleta.
--
--   2. ALCANCE. El dinero de un proveedor NO vive solo aqui:
--      release_group_earnings_atomic no escribe public.wallets, y existe
--      group_wallets con su propio saldo. Para un dueño de grupo,
--      available_balance = 0 es NORMAL y comparar su saldo contra sus
--      movimientos no significa nada. Por eso las alertas A y B se emiten
--      SOLO para quien no posee grupos, y la columna `alcance` lo dice en
--      claro. Las alertas C y D no hacen aritmetica de saldo y aplican a
--      todos.
CREATE OR REPLACE VIEW public.v_wallet_integrity_alerts
WITH (security_invoker = true) AS
WITH mov AS (
  SELECT w.user_id,
         count(t.id)                                        AS n_movs,
         COALESCE(sum(abs(t.amount)), 0)                    AS techo_abs,
         count(t.id) FILTER (WHERE t.balance_after IS NULL) AS sin_balance_after,
         count(t.id) FILTER (WHERE t.type = 'debit_payout') AS n_debit_payout,
         COALESCE(sum(t.amount) FILTER (WHERE t.type = 'debit_payout'), 0) AS total_cargado,
         -- Reembolsos de retiro rechazado, los que escribe sql/88. El filtro
         -- de descripcion excluye a proposito los 'refund' de cancelacion de
         -- evento, que no netean contra un cargo de retiro.
         count(t.id) FILTER (WHERE t.type = 'refund'
                               AND t.description ILIKE '%retiro rechazado%') AS n_reembolsos_retiro,
         COALESCE(sum(t.amount) FILTER (WHERE t.type = 'refund'
                               AND t.description ILIKE '%retiro rechazado%'), 0) AS total_reembolsado,
         max(t.created_at)                                  AS ultimo_mov
  FROM public.wallets w
  LEFT JOIN public.wallet_transactions t
         ON t.user_id = w.user_id
         OR t.group_id IN (SELECT g.id FROM public.groups g WHERE g.owner_id = w.user_id)
  GROUP BY w.user_id
),
ret AS (
  SELECT user_id,
         count(*)                                                   AS n_retiros,
         count(*) FILTER (WHERE status IN ('pending','processing'))  AS n_retiros_abiertos,
         count(*) FILTER (WHERE status = 'rejected')                 AS n_retiros_rechazados,
         COALESCE(sum(amount), 0)                                   AS total_retirado,
         COALESCE(sum(amount) FILTER (WHERE status <> 'rejected'), 0) AS total_retirado_vigente
  FROM public.withdrawals
  GROUP BY user_id
),
flujo AS (
  SELECT w.user_id,
         EXISTS (SELECT 1 FROM public.groups g WHERE g.owner_id = w.user_id) AS es_owner_grupo
  FROM public.wallets w
)
SELECT
  w.user_id,
  w.available_balance,
  w.pending_balance,
  w.total_earned,
  COALESCE(m.n_movs, 0)                AS movimientos,
  COALESCE(m.techo_abs, 0)             AS techo_abs_movimientos,
  m.ultimo_mov,
  COALESCE(r.n_retiros, 0)             AS retiros,
  COALESCE(r.n_retiros_abiertos, 0)    AS retiros_abiertos,
  COALESCE(m.n_debit_payout, 0)        AS movimientos_de_cargo,
  COALESCE(r.n_retiros_rechazados, 0)  AS retiros_rechazados,
  COALESCE(r.total_retirado_vigente,0) AS total_retirado_vigente,
  COALESCE(m.total_cargado, 0)         AS total_cargado,
  COALESCE(m.total_reembolsado, 0)     AS total_reembolsado,
  COALESCE(m.total_cargado, 0) - COALESCE(m.total_reembolsado, 0) AS total_cargado_neto,
  COALESCE(m.sin_balance_after, 0)     AS movs_sin_balance_after,
  CASE WHEN f.es_owner_grupo
       THEN 'parcial — parte del flujo de un proveedor vive en group_wallets'
       ELSE 'alertas A y B aplicables' END  AS alcance,
  -- A — saldo sin ningun respaldo
  (NOT f.es_owner_grupo AND w.available_balance > 0 AND COALESCE(m.n_movs, 0) = 0)  AS alerta_a_saldo_sin_movimientos,
  -- B — saldo por encima del total jamas registrado (vale con cualquier signo)
  (NOT f.es_owner_grupo AND w.available_balance > COALESCE(m.techo_abs, 0))         AS alerta_b_saldo_sobre_techo,
  -- C — por RECUENTO: hay mas retiros que cargos. Dice que a esta cartera le
  --     falta algun cargo, NO cual. El detalle por retiro esta en
  --     v_withdrawals_sin_cargo.
  (COALESCE(r.n_retiros, 0) > COALESCE(m.n_debit_payout, 0))                        AS alerta_c_mas_retiros_que_cargos,
  -- C2 — por IMPORTE: los recuentos pueden coincidir y los importes no.
  --      Retiros VIGENTES contra cargo NETO (cargos − reembolsos de retiro
  --      rechazado). Las dos mitades tienen que hablar del mismo conjunto: ver
  --      el bloque "C Y C2 TIENEN QUE CONTAR LA MISMA HISTORIA" arriba.
  (COALESCE(r.n_retiros, 0) > 0
     AND COALESCE(r.total_retirado_vigente, 0)
         IS DISTINCT FROM (COALESCE(m.total_cargado, 0) - COALESCE(m.total_reembolsado, 0)))
                                                                                    AS alerta_c2_importe_descuadrado,
  -- D — INFORMATIVO, no alerta. Un hueco en el rastro no es una anomalia:
  --     hay escritoras legitimas que no rellenan balance_after.
  (COALESCE(m.sin_balance_after, 0) > 0)                                            AS info_d_rastro_incompleto
FROM public.wallets w
LEFT JOIN mov   m ON m.user_id = w.user_id
LEFT JOIN ret   r ON r.user_id = w.user_id
JOIN      flujo f ON f.user_id = w.user_id;

COMMENT ON VIEW public.v_wallet_integrity_alerts IS
  'sql/759 (S1). DETECTOR DE ANOMALIAS POR CARTERA — NO es una conciliacion contable. No recalcula saldos, no modifica importes, y la ausencia de alertas NO demuestra que la contabilidad cuadre. Las alertas A y B no aplican a dueños de grupo (parte de su flujo vive en group_wallets). C compara recuentos (todo retiro deja cargo, tambien el rechazado) y C2 compara importes vigentes contra el cargo NETO de reembolsos: un retiro rechazado y reembolsado por admin_refund_withdrawal NO debe levantar alerta. info_d_rastro_incompleto es INFORMATIVA, no una anomalia. Para el detalle por retiro usar v_withdrawals_sin_cargo; para group_wallets y reservas existe check_wallet_integrity (sql/210), que esta vista NO reemplaza. Hereda RLS (security_invoker).';

GRANT SELECT ON public.v_wallet_integrity_alerts TO authenticated;

-- ── Segunda vista: RETIRO POR RETIRO ─────────────────────────────────────
-- Responde a lo que la alerta C no puede responder: CUAL retiro no tiene
-- cargo. El emparejamiento es HEURISTICO y hay que leerlo como tal, porque
-- no existe enlace en el modelo de datos (no hay clave ajena y
-- payout_request_id nunca se escribe). request_withdrawal inserta el retiro y
-- su movimiento en la MISMA transaccion, asi que created_at coincide; se
-- admite un margen de un minuto por si alguna ruta los separa.
--
-- `coincidencias` se publica a proposito: si un usuario tiene dos retiros del
-- mismo importe el mismo minuto, los dos emparejan con los mismos cargos y el
-- numero lo delata. Un 0 es la señal fuerte; un 2 o mas pide mirar a mano.
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  ATRIBUCION: LAS DOS VISTAS TIENEN QUE BUSCAR EN EL MISMO SITIO.       ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
-- La version anterior emparejaba SOLO por `t.user_id = x.user_id`, mientras
-- que la alerta C de la otra vista atribuye por `user_id` O por los grupos que
-- el usuario posee. Esa asimetria hacia que las dos vistas pudieran
-- CONTRADECIRSE sobre el mismo retiro: C decia "esta cartera cuadra" porque
-- encontraba el cargo por group_id, y esta vista decia "retiro sin cargo"
-- porque solo miraba user_id. Hay funciones escritoras que registran el
-- movimiento con `group_id` dejando `user_id` en NULL, asi que el caso no es
-- teorico. Ahora las dos usan la MISMA atribucion.
--
-- Depender de `groups` es seguro bajo security_invoker: groups_select_all
-- tiene USING=true, asi que RLS no esconde filas y la atribucion no queda
-- incompleta para el invocador.
--
-- El cargo se cuenta una sola vez, en un LATERAL, en lugar de repetir la misma
-- subconsulta dos veces: duplicarla invitaba a que una copia se corrigiera y
-- la otra no, y entonces `coincidencias` y `sin_cargo_aparente` dejarian de
-- ser consistentes entre si.
CREATE OR REPLACE VIEW public.v_withdrawals_sin_cargo
WITH (security_invoker = true) AS
SELECT
  x.id            AS withdrawal_id,
  x.user_id,
  x.amount,
  x.status,
  x.created_at,
  c.coincidencias,
  (c.coincidencias = 0) AS sin_cargo_aparente
FROM public.withdrawals x
CROSS JOIN LATERAL (
  SELECT count(*) AS coincidencias
  FROM public.wallet_transactions t
  WHERE (t.user_id = x.user_id
         OR t.group_id IN (SELECT g.id FROM public.groups g WHERE g.owner_id = x.user_id))
    AND t.type   = 'debit_payout'
    AND t.amount = x.amount
    AND t.created_at BETWEEN x.created_at - interval '1 minute'
                         AND x.created_at + interval '1 minute'
) c;

COMMENT ON VIEW public.v_withdrawals_sin_cargo IS
  'sql/759 (S1). Un retiro por fila, con un emparejamiento HEURISTICO contra wallet_transactions por (titular, importe, +/-1 minuto), donde titular = user_id del movimiento O un grupo que el usuario posee: la MISMA atribucion que usa la alerta C de v_wallet_integrity_alerts, para que las dos vistas no se contradigan. Es heuristico porque el modelo no enlaza retiro y movimiento: no hay clave ajena y payout_request_id nunca se escribe. sin_cargo_aparente = true pide revision manual, NO es una conclusion ni una prueba de fraude. Hereda RLS (security_invoker).';

GRANT SELECT ON public.v_withdrawals_sin_cargo TO authenticated;

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 6 — POSTCONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $post$
DECLARE
  v_n int;
  v_f record;
  v_malos text;
  v_primero text;
BEGIN
  -- 6.1 anon y authenticated ya no pueden escribir en ninguna de las tres.
  SELECT string_agg(r||' '||pr||' en '||t, ', ') INTO v_malos
  FROM (VALUES ('anon'),('authenticated')) a(r),
       (VALUES ('INSERT'),('UPDATE'),('DELETE'),('TRIGGER')) b(pr),
       (VALUES ('wallets'),('wallet_transactions'),('withdrawals')) c(t)
  WHERE has_table_privilege(a.r, 'public.'||c.t, b.pr);
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Postcondicion 6.1: quedan permisos de escritura: %. Abortando.', v_malos;
  END IF;

  -- 6.2 La LECTURA legitima sigue concedida (requisito explicito de S1).
  SELECT string_agg(r||' no puede leer '||t, ', ') INTO v_malos
  FROM (VALUES ('anon'),('authenticated')) a(r),
       (VALUES ('wallets'),('wallet_transactions'),('withdrawals')) c(t)
  WHERE NOT has_table_privilege(a.r, 'public.'||c.t, 'SELECT');
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Postcondicion 6.2: se perdio la lectura: %. Abortando.', v_malos;
  END IF;

  -- 6.3 wallets_own retirada; las tres politicas de lectura intactas.
  IF EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='wallets' AND policyname='wallets_own') THEN
    RAISE EXCEPTION 'Postcondicion 6.3a: wallets_own sigue existiendo. Abortando.';
  END IF;
  SELECT count(*) INTO v_n FROM pg_policies
  WHERE schemaname='public'
    AND (tablename,policyname) IN (('wallets','wallet_read'),('wallets','wallets_admin_all'),
                                   ('wallet_transactions','wt_read'),('withdrawals','wd_owner_select'),
                                   ('withdrawals','wd_admin_all'));
  IF v_n <> 5 THEN
    RAISE EXCEPTION 'Postcondicion 6.3b: se esperaban 5 politicas de lectura intactas, hay %. Abortando.', v_n;
  END IF;

  -- 6.4 Las politicas de service_role siguen en pie (webhooks y edge functions).
  SELECT count(*) INTO v_n FROM pg_policies
  WHERE schemaname='public' AND roles::text = '{service_role}'
    AND (tablename,policyname) IN (('wallets','wallet_service_write'),
                                   ('wallet_transactions','wt_service_write'),
                                   ('withdrawals','wd_service_all'));
  IF v_n <> 3 THEN
    RAISE EXCEPTION 'Postcondicion 6.4: faltan politicas de service_role (hay %). Abortando.', v_n;
  END IF;

  -- 6.5 Las tres guardas existen y estan activas.
  SELECT count(*) INTO v_n
  FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND NOT t.tgisinternal AND t.tgenabled = 'O'
    AND t.tgname IN ('trg_00_guard_wallets','trg_00_guard_wallet_transactions','trg_00_guard_withdrawals');
  IF v_n <> 3 THEN
    RAISE EXCEPTION 'Postcondicion 6.5: se esperaban 3 guardas activas, hay %. Abortando.', v_n;
  END IF;

  -- 6.6 La guarda NO usa el claim de rol del JWT (no se cuela el fail-open).
  IF (SELECT prosrc FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.proname='guard_wallet_direct_writes') ~ 'auth\.role\(\)' THEN
    RAISE EXCEPTION 'Postcondicion 6.6: la guarda decide con auth.role(), que es forjable por claim. Abortando.';
  END IF;

  -- 6.6b LA GUARDA NO ES SECURITY DEFINER.
  --      Esta es la postcondicion que habria abortado la primera version de
  --      este archivo. Siendo SECDEF propiedad de postgres, dentro de la
  --      guarda current_user valdria siempre 'postgres' y la capa 3 seria un
  --      no-op que autoriza TODAS las escrituras directas.
  IF (SELECT p.prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.proname='guard_wallet_direct_writes') THEN
    RAISE EXCEPTION 'Postcondicion 6.6b: guard_wallet_direct_writes es SECURITY DEFINER. Dentro de ella current_user seria siempre su dueño y la guarda autorizaria TODO. Debe ser SECURITY INVOKER. Abortando.';
  END IF;

  -- 6.6c La guarda decide por current_user y no por session_user.
  --      session_user NO lo altera SECURITY DEFINER, asi que vale
  --      'authenticator' tanto en una escritura directa del cliente como
  --      dentro de una RPC legitima: no discrimina y usarlo seria un fallo.
  IF (SELECT prosrc FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.proname='guard_wallet_direct_writes') !~ 'current_user' THEN
    RAISE EXCEPTION 'Postcondicion 6.6c: la guarda ya no mira current_user. Abortando.';
  END IF;

  -- 6.6d Los tres triggers apuntan a ESA funcion y no a otra.
  SELECT count(*) INTO v_n
  FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace
  JOIN pg_proc p ON p.oid = t.tgfoid
  WHERE n.nspname='public' AND NOT t.tgisinternal
    AND t.tgname IN ('trg_00_guard_wallets','trg_00_guard_wallet_transactions','trg_00_guard_withdrawals')
    AND p.proname = 'guard_wallet_direct_writes'
    AND pg_get_userbyid(p.proowner) = 'postgres';
  IF v_n <> 3 THEN
    RAISE EXCEPTION 'Postcondicion 6.6d: solo % de los 3 triggers apuntan a guard_wallet_direct_writes propiedad de postgres. Abortando.', v_n;
  END IF;

  -- 6.6e anon, authenticated y service_role pueden EJECUTAR la guarda, para
  --      que el cliente reciba el mensaje de la guarda y no un
  --      "permission denied for function" que no explica nada.
  SELECT string_agg(r, ', ') INTO v_malos
  FROM (VALUES ('anon'),('authenticated'),('service_role')) a(r)
  WHERE NOT has_function_privilege(a.r, 'public.guard_wallet_direct_writes()', 'EXECUTE');
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Postcondicion 6.6e: % no pueden ejecutar la guarda. Abortando.', v_malos;
  END IF;

  -- 6.6f Las dos vistas existen y heredan RLS. Sin security_invoker correrian
  --      como su dueño (postgres, con BYPASSRLS) y cualquier usuario
  --      autenticado veria los saldos y los retiros de todos.
  SELECT string_agg(c.relname, ', ') INTO v_malos
  FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND c.relkind='v'
    AND c.relname IN ('v_wallet_integrity_alerts','v_withdrawals_sin_cargo')
    AND NOT COALESCE('security_invoker=true' = ANY (c.reloptions), false);
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Postcondicion 6.6f: % no tienen security_invoker=true y filtrarian datos ajenos. Abortando.', v_malos;
  END IF;
  SELECT count(*) INTO v_n FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND c.relkind='v'
    AND c.relname IN ('v_wallet_integrity_alerts','v_withdrawals_sin_cargo');
  IF v_n <> 2 THEN
    RAISE EXCEPTION 'Postcondicion 6.6f2: se esperaban las 2 vistas, hay %. Abortando.', v_n;
  END IF;

  -- 6.7a trg_capture_previous_balance sigue vivo.
  --      CUALIFICADO POR ESQUEMA: la version anterior filtraba solo por
  --      c.relname='wallets', asi que una tabla `wallets` de CUALQUIER otro
  --      esquema que tuviera ese trigger satisfacia la comprobacion. El resto
  --      del archivo si cualifica por nspname='public'.
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger t
    JOIN pg_class c     ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = 'wallets'
      AND t.tgname = 'trg_capture_previous_balance'
      AND NOT t.tgisinternal
      AND t.tgenabled = 'O'
  ) THEN
    RAISE EXCEPTION 'Postcondicion 6.7a: desaparecio trg_capture_previous_balance de public.wallets. Abortando.';
  END IF;

  -- 6.7b La guarda dispara ANTES que cualquier otro trigger de fila de
  --      `wallets`. Ahora se comprueba CONTRA EL CATALOGO.
  --
  --      La version anterior era:
  --          IF 'trg_00_guard_wallets' > 'trg_capture_previous_balance' THEN
  --      es decir, la comparacion de dos LITERALES. Una expresion constante:
  --      no leia la base, no verificaba nada, y lo unico que podia hacer era
  --      abortar la migracion sin motivo si la ordenacion de la base pusiera
  --      los digitos despues de las letras.
  --
  --      LA GARANTIA QUE DA POSTGRESQL, que es lo que aqui se comprueba: los
  --      triggers de la misma clase sobre el mismo evento se disparan en
  --      ORDEN ALFABETICO POR NOMBRE. Esa comparacion la hace el motor con
  --      strcmp —ordenacion C—, no con la del idioma de la base, asi que la
  --      consulta usa COLLATE "C" para reproducirla exactamente. De ahi el
  --      prefijo `_00_` del nombre de la guarda.
  --
  --      Los bits de tgtype seleccionan los triggers que de verdad compiten
  --      con la guarda, y solo esos: ROW (1), BEFORE (2) y UPDATE (16). Un
  --      trigger AFTER, o de sentencia, no interviene en este orden.
  SELECT t.tgname INTO v_primero
  FROM pg_trigger t
  JOIN pg_class c     ON c.oid = t.tgrelid
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relname = 'wallets'
    AND NOT t.tgisinternal
    AND (t.tgtype &  1) =  1      -- FOR EACH ROW
    AND (t.tgtype &  2) =  2      -- BEFORE
    AND (t.tgtype & 16) = 16      -- UPDATE
  ORDER BY t.tgname COLLATE "C"
  LIMIT 1;
  IF v_primero IS DISTINCT FROM 'trg_00_guard_wallets' THEN
    RAISE EXCEPTION 'Postcondicion 6.7b: el primer trigger BEFORE UPDATE FOR EACH ROW de public.wallets es %, no trg_00_guard_wallets, asi que la guarda no dispararia primero. Abortando.', COALESCE(v_primero, '(ninguno)');
  END IF;

  -- 6.8 La logica economica de request_withdrawal sigue intacta, byte a byte.
  IF (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.proname='request_withdrawal')
     IS DISTINCT FROM '84ece7404156595c28abd7d991d2278c' THEN
    RAISE EXCEPTION 'Postcondicion 6.8: request_withdrawal cambio. S1 no debe tocar su logica economica. Abortando.';
  END IF;

  -- 6.9 Las funciones escritoras siguen siendo SECDEF de postgres.
  --     MISMO ALCANCE que la precondicion 1.3 (todos los esquemas menos los
  --     del sistema, 'f' y 'p', MERGE incluido, extensiones excluidas). Si
  --     este barrido fuera mas estrecho que el de 1.3, la postcondicion
  --     aprobaria un estado que la precondicion habria rechazado.
  SELECT string_agg(n.nspname||'.'||p.proname, ', ') INTO v_malos
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname NOT IN ('pg_catalog','information_schema','pg_toast')
    AND p.prokind IN ('f','p')
    AND p.prosrc IS NOT NULL
    AND NOT EXISTS (SELECT 1 FROM pg_depend d
                     WHERE d.objid = p.oid AND d.classid = 'pg_proc'::regclass
                       AND d.deptype = 'e')
    AND p.prosrc ~* '(insert\s+into|update|delete\s+from|merge\s+into)[^;]*\m(wallets|wallet_transactions|withdrawals)\M'
    AND (NOT p.prosecdef OR pg_get_userbyid(p.proowner) <> 'postgres');
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Postcondicion 6.9: % dejaron de ser SECDEF de postgres. Abortando.', v_malos;
  END IF;

  -- 6.10 NINGUN DATO ECONOMICO CAMBIO. Esta migracion es solo DDL/DCL.
  SELECT * INTO v_f FROM _s1_foto;
  IF v_f.n_wallets <> (SELECT count(*) FROM public.wallets)
     OR v_f.sum_disponible     IS DISTINCT FROM (SELECT COALESCE(sum(available_balance),0)     FROM public.wallets)
     OR v_f.sum_pendiente      IS DISTINCT FROM (SELECT COALESCE(sum(pending_balance),0)       FROM public.wallets)
     OR v_f.sum_ganado         IS DISTINCT FROM (SELECT COALESCE(sum(total_earned),0)          FROM public.wallets)
     OR v_f.sum_disponible_usd IS DISTINCT FROM (SELECT COALESCE(sum(available_balance_usd),0) FROM public.wallets)
     OR v_f.huella_wallets     IS DISTINCT FROM (SELECT md5(string_agg(x,'|' ORDER BY x)) FROM (
          SELECT w.id::text||':'||w.available_balance||':'||w.pending_balance||':'
                 ||COALESCE(w.total_earned::text,'-')||':'||COALESCE(w.available_balance_usd::text,'-') AS x
          FROM public.wallets w) s) THEN
    RAISE EXCEPTION 'Postcondicion 6.10a: cambio algun saldo. Abortando.';
  END IF;
  IF v_f.n_movs <> (SELECT count(*) FROM public.wallet_transactions)
     OR v_f.sum_movs     IS DISTINCT FROM (SELECT COALESCE(sum(amount),0) FROM public.wallet_transactions)
     OR v_f.huella_movs  IS DISTINCT FROM (SELECT md5(string_agg(x,'|' ORDER BY x)) FROM (
          SELECT t.id::text||':'||t.type||':'||t.amount||':'||COALESCE(t.balance_after::text,'-') AS x
          FROM public.wallet_transactions t) s) THEN
    RAISE EXCEPTION 'Postcondicion 6.10b: cambio algun movimiento. Abortando.';
  END IF;
  IF v_f.n_retiros <> (SELECT count(*) FROM public.withdrawals)
     OR v_f.sum_retiros    IS DISTINCT FROM (SELECT COALESCE(sum(amount),0) FROM public.withdrawals)
     OR v_f.huella_retiros IS DISTINCT FROM (SELECT md5(string_agg(x,'|' ORDER BY x)) FROM (
          SELECT x.id::text||':'||x.amount||':'||x.status||':'||COALESCE(x.processed_at::text,'-') AS x
          FROM public.withdrawals x) s) THEN
    RAISE EXCEPTION 'Postcondicion 6.10c: cambio algun retiro. Abortando.';
  END IF;

  RAISE NOTICE 'Postcondiciones 6.1-6.10 OK. Carteras=%, disponible=%, movimientos=%, retiros=%. Sin cambios en datos.',
    v_f.n_wallets, v_f.sum_disponible, v_f.n_movs, v_f.n_retiros;
END $post$;

COMMIT;

-- ═══════════════════════════════════════════════════════════════════════════
-- NOTA FINAL — hallazgos fuera del alcance de S1, documentados sin tocar
-- ═══════════════════════════════════════════════════════════════════════════
--
-- 1. RETIRO 'pending' DE $1,500 SIN RESPALDO — SIN CLASIFICAR. PENDIENTE DE
--    REVISION INDEPENDIENTE. No se concluye si es legitimo o fraudulento, y
--    esta migracion no lo toca ni lo reclasifica.
--
--    Las versiones anteriores de este archivo lo daban por resuelto: "es dato
--    sembrado, no un exploit". Esa frase se retira. La evidencia disponible es
--    COMPATIBLE con un script de siembra, pero tambien con otras
--    explicaciones, y nada de lo que se ha mirado la distingue. Afirmar que es
--    benigno cierra la investigacion de la unica anomalia financiera real que
--    encontro esta auditoria, y lo hace justo sobre el caso que mas conviene
--    verificar.
--
--    HECHOS COMPROBADOS (esto es lo que se sabe):
--      · El perfil, la cartera y el retiro se crearon en el MISMO microsegundo
--        (2026-09-16 21:07:38.406216).
--      · bank_linked_at es NULL: save_bank_account nunca se llamo. Pero el
--        retiro trae una CLABE de 18 digitos y banco 'BBVA'.
--      · El usuario tiene role='group' y posee 0 grupos.
--      · Su cartera esta en 0.00 de disponible, pendiente y ganado.
--      · group_payment_requests esta vacia.
--      · No existe ningun movimiento 'debit_payout' que empareje con el.
--
--    LO QUE ESOS HECHOS NO ESTABLECEN:
--      · Una insercion en una sola transaccion puede venir de un script de
--        siembra, de una migracion antigua, de una restauracion parcial o de
--        una escritura directa hecha a traves de la via que S1 esta cerrando
--        —que estaba abierta en esa fecha—. La marca de tiempo no distingue
--        entre esas causas.
--      · Que el saldo este en 0.00 es consistente tanto con "nunca hubo
--        dinero" como con "el saldo se inflo, se pidio el retiro y se dejo en
--        0". La columna previous_balance de ESA cartera no se ha examinado.
--      · No se ha revisado ningun registro de auditoria ni de acceso de esa
--        fecha. Sin eso, no hay forma de cerrar el caso en ningun sentido.
--
--    QUE HACE FALTA PARA RESOLVERLO, y es trabajo de una persona, no de esta
--    migracion: contrastar la fecha contra financial_audit_logs y los logs de
--    la API, revisar previous_balance de esa cartera, y confirmar con quien
--    administraba la base ese dia si hubo siembra o restauracion.
--
--    RIESGO OPERATIVO, independiente de como se resuelva lo anterior: sigue en
--    'pending', asi que aparece en admin_withdrawals_queue y un administrador
--    podria transferir $1,500 reales contra el. Ese riesgo existe hoy, y no lo
--    elimina ninguna conclusion sobre su origen. S1 no lo cambia: lo señalan
--    la alerta C y v_withdrawals_sin_cargo, que es exactamente lo que deben
--    hacer —señalarlo para que alguien lo mire, no decidir por nadie—.
--
-- 1b. admin_complete_payout NO ENCUENTRA EL MOVIMIENTO DE ESTE TIPO DE
--    RETIRO. Problema PREEXISTENTE, anterior a S1 y fuera de su alcance, pero
--    relevante porque toca el mismo retiro de la nota 1. En su version vigente
--    (sql/660:448) la funcion actualiza la descripcion del movimiento con:
--        JOIN groups g ON g.id = wt.group_id WHERE g.owner_id = v_wd.user_id
--    es decir, localiza el cargo SOLO por la via de grupo. Para un titular que
--    no posee ningun grupo —el caso de la nota 1, y el de cualquier cliente—
--    la subconsulta no devuelve nada y el UPDATE afecta 0 filas: el retiro se
--    marca 'completed' y se notifica al usuario, pero su movimiento se queda
--    con la descripcion de "solicitado". No pierde dinero ni rompe nada; deja
--    el rastro incoherente, y es una de las razones por las que conviene que
--    las dos vistas de deteccion atribuyan por user_id Y por grupo.
--    NO se corrige aqui: es logica economica y S1 no la toca.
--
-- 1c. YA EXISTE check_wallet_integrity (sql/210:90), y estas vistas NO la
--    reemplazan. Cubre justo lo que ellas declaran fuera de alcance:
--    group_wallets con saldo negativo, reservas pagadas sin credito en
--    cartera, liberaciones con payout_status inconsistente, doble credito por
--    reserva y available_balance > total_earned. Es SECURITY DEFINER y
--    devuelve filas, no booleanos. Para una revision financiera completa hay
--    que ejecutar las dos cosas: check_wallet_integrity para el flujo de
--    proveedor y reservas, y estas vistas para wallets/withdrawals. Ninguna de
--    las dos, ni juntas, son una conciliacion contable.
--
-- 2. EXECUTE PARA PUBLIC. request_withdrawal, save_bank_account y
--    group_request_payment tienen '=X/postgres' en su proacl, es decir EXECUTE
--    concedido a PUBLIC. No es explotable hoy porque las tres empiezan
--    comprobando auth.uid() IS NULL, pero es una superficie fail-open.
--    admin_complete_payout y admin_refund_withdrawal ya NO lo tienen, asi que
--    el patron correcto existe. Retirarlo es una etapa aparte: toca el
--    perimetro de EXECUTE, no las tablas, y conviene hacerlo con el mismo
--    barrido que la ronda 3.6.
--
-- 3. TABLAS HERMANAS AUN ABIERTAS, con anon=arwdxtm y authenticated=arwdxtm:
--    group_wallets (1 fila, $18.00), wallet_transactions_legacy (0 filas) y
--    event_payouts. No entran en S1 para no mezclar alcances.
--
-- 4. previous_balance = 5931.20 EN LA CARTERA DEL ADMIN, con
--    available_balance = total_earned = 4099.00. Es una columna informativa
--    (sql/638) y no participa en ningun calculo, pero sugiere que el saldo
--    bajo desde 5931.20 en algun momento. No se toca.
--
-- 5. LIMITES DE request_withdrawal. Su autorizacion y su control de
--    concurrencia son correctos (ver el informe adjunto), pero NO tiene
--    importe minimo, ni maximo, ni ventana de enfriamiento, ni validacion de
--    la CLABE recibida, ni comprobacion de que esa CLABE sea la que el usuario
--    guardo con save_bank_account. Son cambios de logica economica y quedan
--    fuera de S1 a proposito.
