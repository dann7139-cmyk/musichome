-- ═══════════════════════════════════════════════════════════════════════════
-- sql/760 — PRUEBAS TRANSACCIONALES DE LA ETAPA S1  (termina en ROLLBACK)
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR hasta autorizacion explicita.
--
-- NO DEJA NADA. El archivo abre una transaccion, aplica S1 si no esta
-- aplicado, ejecuta las pruebas y termina en ROLLBACK. Al salir, el esquema y
-- los datos quedan exactamente como estaban.
--
-- NINGUNA PRUEBA DE ESTE ARCHIVO CONCEDE UN PERMISO. Es la propiedad que lo
-- hace ejecutable contra produccion en modo VERIFICACION, y conviene no
-- perderla: T13 y T13B, que si reponian un GRANT y una politica sobre
-- `wallets`, se trasladaron a sql/761, que es solo para una base aislada. Si
-- alguna vez añades aqui una prueba que necesite conceder algo, va a 761.
--
-- LAS PRUEBAS QUE SE AÑADIERON TRAS LA REVISION EXTERNA, y por que:
--   · T13C comprueba de forma ESTATICA que la guarda no sea SECURITY
--     DEFINER. La primera version de sql/759 la declaraba SECDEF, y eso la
--     convertia en un no-op que autorizaba TODA escritura directa: dentro de
--     una funcion SECDEF propiedad de postgres, current_user vale siempre
--     'postgres'. Es la comprobacion que queda aqui del defecto, ahora que
--     T13 —que lo detectaba ejecutando— vive en sql/761.
--   · P5 y T17 ejecutan las PRECONDICIONES y POSTCONDICIONES de sql/759. La
--     version anterior de este archivo copiaba solo los bloques 2-5 de la
--     migracion y se saltaba sus 8 precondiciones y sus 10 postcondiciones:
--     podia dar todo PASS mientras la migracion de verdad habria abortado.
--     P5 es ademas la UNICA comprobacion de este archivo que ABORTA en lugar
--     de reportar, y lo hace antes de tocar un permiso o una politica: si las
--     precondiciones no se cumplen, nada de lo que viniera despues seria
--     interpretable, porque se habria medido sobre un estado que la migracion
--     real rechaza.
--
-- ROLES QUE SE SUPLANTAN DE VERDAD (no se asume nada ejecutando como
-- postgres): `anon` (T0), `authenticated` con identidad de cliente
-- (T1, T3-T9), de proveedor (T2, T10) y de administrador (T11), y `postgres`
-- como backend (T12). La precondicion P4 demuestra ANTES de empezar que
-- auth.uid(), auth.role() y SET ROLE surten efecto; si no, aborta, porque un
-- PASS sin identidad no probaria nada.
--
-- SIN EFECTOS EXTERNOS, verificado:
--   · request_withdrawal y save_bank_account no contienen net.http_post,
--     pg_net ni ninguna llamada HTTP.
--   · El unico trigger de `notifications` es trg_sync_notification_body, que
--     tampoco hace HTTP. El envio real lo hace el cron
--     dispatch-push-notifications leyendo la tabla, asi que una notificacion
--     insertada y revertida nunca sale.
--   · No se tocan Stripe, Conekta ni ninguna edge function.
-- Esto se vuelve a comprobar en la precondicion P3: si apareciera una llamada
-- HTTP en la cadena, el archivo ABORTA antes de ejecutar nada.
--
-- SIRVE DOS VECES:
--   · ANTES de aplicar sql/759 — como ensayo: lo aplica dentro de la
--     transaccion y lo revierte.
--   · DESPUES de aplicar sql/759 — como verificacion: detecta que ya esta
--     aplicado, no lo reaplica, y comprueba el estado real de produccion.
--
-- COMO SE LEEN LOS RESULTADOS: la ultima consulta devuelve una fila por
-- prueba con PASS o FAIL. Cualquier FAIL significa NO aplicar S1.
--
-- QUE PRUEBA CADA CUAL, para no leer mas de lo que dice:
--   · T1 y T2 son las que DISCRIMINAN. Son las unicas que hoy, sin S1,
--     darian FAIL: `wallets_own [ALL]` permite el UPDATE. Si pasan, S1
--     funciona.
--   · T3, T4 y T5 darian PASS INCLUSO SIN S1, porque wallet_transactions y
--     withdrawals ya no tienen politica de escritura para anon/authenticated.
--     Ahi S1 cierra la capa de GRANT, que es exposicion latente, no una via
--     abierta. No son prueba del valor de S1; son prueba de no regresion.
--   · T6, T7, T7B, T8, T9, T10, T11, T12 y T12B son las de NO ROMPER NADA.
--     Si alguna falla, S1 esta de mas y hay que corregirlo.
--   · T13C prueba la capa 3 LEYENDO prosecdef. Es estatica y por si sola NO
--     demuestra que la guarda detenga una escritura: esa es T13, en sql/761.
--     Ejecutar solo este archivo deja ese hueco, y conviene saberlo.
--   · P5 y T17 comprueban las pre y postcondiciones de la propia migracion.
--     P5b es INFORMATIVA: lista las escrituras posibles por via indirecta o
--     por SQL dinamico, que no rompen por el REVOKE pero conviene tener
--     anotadas.
--   · T15 y T15B son INFORMATIVAS, no PASS/FAIL: describen el estado
--     preexistente de los retiros. T15 es por cartera, T15B por retiro, y
--     T15B es HEURISTICA porque el modelo no enlaza retiro y movimiento.
--     Ninguna de las dos concluye nada sobre ningun retiro concreto.
--   · T16 comprueba que no se movio un peso —con las mismas huellas que la
--     postcondicion 6.10 de sql/759— y que no quedo ninguna notificacion.
--   · La fila MODO dice si S1 se aplico dentro de la transaccion (ensayo) o
--     ya estaba puesto (verificacion). Sin leerla, T3/T4/T5 engañan.
--
-- POR QUE LOS RESULTADOS VIAJAN EN GUC Y NO EN UNA TABLA TEMPORAL: las
-- pruebas cambian de rol a `authenticated`, que no tendria permiso sobre una
-- tabla temporal de postgres. Un GUC con prefijo propio lo puede escribir
-- cualquier rol, y con is_local=true desaparece con el ROLLBACK.

BEGIN;

-- ── CERROJO 1: demostrar que estamos en una transaccion explicita ─────────
-- Imprescindible aqui aunque ya no haya ninguna prueba que conceda permisos:
-- en modo ENSAYO este archivo ejecuta DROP POLICY, REVOKE y CREATE TRIGGER
-- sobre las tres tablas de dinero, y T8, T12, T12B y T14 escriben saldos,
-- retiros, movimientos y notificaciones contando con que el ROLLBACK final lo
-- deshaga todo. Si el BEGIN se perdiera (un ejecutor que trocee el archivo en
-- sentencias sueltas, autocommit), S1 quedaria aplicado a medias y esas
-- escrituras de prueba quedarian PERMANENTES. SAVEPOINT falla con 25P01 fuera
-- de un bloque de transaccion, asi que el archivo muere aqui antes de tocar
-- nada.
SAVEPOINT s1t_en_transaccion;
RELEASE SAVEPOINT s1t_en_transaccion;

-- ── CERROJO 2: no retener nunca las tablas de dinero ─────────────────────
-- En modo ENSAYO este archivo ejecuta DROP POLICY, REVOKE y CREATE TRIGGER
-- sobre las tres tablas, y eso bloquea el acceso concurrente mientras la
-- transaccion este abierta. Con estos limites, si otra sesion tiene la tabla
-- tomada nos rendimos en 5 s en vez de encolarnos, y ninguna sentencia puede
-- quedarse colgada mas de 60 s reteniendo wallets.
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

-- ── CERROJO 3: identidad limpia ──────────────────────────────────────────
-- auth.uid() mira PRIMERO 'request.jwt.claim.sub' y solo despues
-- 'request.jwt.claims'->>'sub' (verificado en el cuerpo real de auth.uid()).
-- Si una sesion reutilizada tuviera el singular puesto, las pruebas se
-- ejecutarian con OTRA identidad y darian PASS falsos. Se vacian los dos
-- singulares una sola vez, aqui.
SELECT set_config('request.jwt.claim.sub',  '', true);
SELECT set_config('request.jwt.claim.role', '', true);
SELECT set_config('request.jwt.claim',      '', true);

-- ═══════════════════════════════════════════════════════════════════════════
-- PRECONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $pre$
DECLARE v_n int; v_http text;
BEGIN
  -- P1 Hay actores reales de cada tipo, con cartera.
  IF NOT EXISTS (SELECT 1 FROM public.profiles p JOIN public.wallets w ON w.user_id=p.id WHERE p.role='client') THEN
    RAISE EXCEPTION 'P1: no hay ningun cliente con cartera. Sin el no se puede probar T1. Abortando.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p JOIN public.wallets w ON w.user_id=p.id WHERE p.role='group') THEN
    RAISE EXCEPTION 'P1: no hay ningun proveedor con cartera. Abortando.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.role='admin') THEN
    RAISE EXCEPTION 'P1: no hay ningun admin. Abortando.';
  END IF;

  -- P2 La logica economica es la auditada.
  IF (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.proname='request_withdrawal')
     IS DISTINCT FROM '84ece7404156595c28abd7d991d2278c' THEN
    RAISE EXCEPTION 'P2: request_withdrawal no es la version auditada. Reauditar. Abortando.';
  END IF;

  -- P3 NINGUNA llamada HTTP en la cadena que van a tocar las pruebas.
  SELECT string_agg(p.proname, ', ') INTO v_http
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public'
    AND p.prosrc ~* '(net\.http|pg_net|http_post|http_get)'
    AND (p.proname IN ('request_withdrawal','save_bank_account','capture_previous_wallet_balance')
         OR p.oid IN (SELECT t.tgfoid FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
                      WHERE c.relname IN ('notifications','wallets','wallet_transactions','withdrawals')
                        AND NOT t.tgisinternal));
  IF v_http IS NOT NULL THEN
    RAISE EXCEPTION 'P3: % hace llamadas HTTP. Una prueba podria producir un efecto externo irreversible. Abortando.', v_http;
  END IF;

  RAISE NOTICE 'Precondiciones P1-P3 OK.';
END $pre$;

-- ═══════════════════════════════════════════════════════════════════════════
-- P4 — AUTOCOMPROBACION DE LA SUPLANTACION
-- Antes de fiarse de un solo PASS hay que demostrar que el mecanismo de
-- suplantacion FUNCIONA. Si auth.uid() no respondiera al GUC, todas las
-- pruebas se ejecutarian sin identidad, RLS no encontraria ninguna fila, y
-- cada prueba daria un PASS que no prueba nada.
-- ═══════════════════════════════════════════════════════════════════════════
SELECT set_config('request.jwt.claims',
  json_build_object('sub','11111111-1111-1111-1111-111111111111','role','authenticated')::text, true);
DO $p4$
BEGIN
  IF auth.uid() IS DISTINCT FROM '11111111-1111-1111-1111-111111111111'::uuid THEN
    RAISE EXCEPTION 'P4: auth.uid() no responde al GUC (devolvio %). Las pruebas darian PASS falsos. Abortando.', auth.uid();
  END IF;
  IF auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'P4: auth.role() devolvio %, no "authenticated". Abortando.', auth.role();
  END IF;
  RAISE NOTICE 'P4a OK: auth.uid() y auth.role() responden al GUC.';
END $p4$;

-- El cambio de rol se comprueba en el nivel superior, no dentro de un DO:
-- asi se verifica exactamente la misma forma que usan las pruebas.
SET LOCAL ROLE authenticated;
DO $p4b$
BEGIN
  IF current_user <> 'authenticated' THEN
    RAISE EXCEPTION 'P4b: SET LOCAL ROLE no surtio efecto (current_user=%). Las pruebas correrian como postgres y no probarian nada. Abortando.', current_user;
  END IF;
END $p4b$;
RESET ROLE;
DO $p4c$
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'P4c: RESET ROLE no devolvio a postgres (current_user=%). Abortando.', current_user;
  END IF;
  RAISE NOTICE 'P4 OK: suplantacion operativa (auth.uid, auth.role y SET ROLE).';
END $p4c$;

-- Actores, en GUC para que los lea cualquier rol.
SELECT set_config('s1t.client',  (SELECT p.id::text FROM public.profiles p JOIN public.wallets w ON w.user_id=p.id
                                   WHERE p.role='client' ORDER BY p.id LIMIT 1), true);
SELECT set_config('s1t.group',   (SELECT p.id::text FROM public.profiles p JOIN public.wallets w ON w.user_id=p.id
                                   WHERE p.role='group'  ORDER BY p.id LIMIT 1), true);
SELECT set_config('s1t.admin',   (SELECT p.id::text FROM public.profiles p WHERE p.role='admin' ORDER BY p.id LIMIT 1), true);
-- `s1t.otro` con COALESCE a cadena vacia, igual que `s1t.retiro`: en una base
-- de pruebas recien sembrada puede haber UNA SOLA cartera, y entonces esta
-- subconsulta devuelve NULL. Sin el COALESCE, `current_setting(...)::uuid`
-- lanzaba "invalid input syntax for type uuid" en T7, que quedaba atrapado
-- por su WHEN OTHERS y se reportaba como REVISAR con un error de conversion
-- que no tenia nada que ver con lo que la prueba mide.
SELECT set_config('s1t.otro',    COALESCE((SELECT w.user_id::text FROM public.wallets w
                                   WHERE w.user_id <> current_setting('s1t.client')::uuid ORDER BY w.user_id LIMIT 1), ''), true);
SELECT set_config('s1t.retiro',  COALESCE((SELECT id::text FROM public.withdrawals ORDER BY created_at LIMIT 1), ''), true);
SELECT set_config('s1t.total_wallets', (SELECT count(*)::text FROM public.wallets), true);
SELECT set_config('s1t.total_retiros', (SELECT count(*)::text FROM public.withdrawals), true);
SELECT set_config('s1t.retiros_del_cliente',
  (SELECT count(*)::text FROM public.withdrawals WHERE user_id = current_setting('s1t.client')::uuid), true);

-- Foto de los datos economicos.
--
-- LAS MISMAS COLUMNAS Y LAS MISMAS HUELLAS QUE LA POSTCONDICION 6.10 DE
-- sql/759, ni una menos. La version anterior de este archivo tomaba una foto
-- MAS POBRE que la de la migracion: sin total_earned, sin los saldos en USD,
-- sin balance_after en los movimientos y sin processed_at en los retiros. El
-- efecto practico es que este archivo —que es el que de verdad EJERCITA la
-- base, escribiendo y deshaciendo en T8, T12, T12B y T14— podia dar "ningun
-- dato economico cambio" sobre cambios que sql/759 si habria detectado:
--   · un retiro que pasa de 'pending' a 'completed' mueve processed_at y el
--     status, pero no el importe ni el recuento;
--   · un movimiento al que se le rellena balance_after no cambia ninguna suma;
--   · total_earned y los saldos en USD no entraban en ninguna comprobacion.
-- Una prueba de "no se movio nada" mas debil que la migracion que verifica no
-- sirve para lo que existe.
--
-- SE AÑADEN LAS NOTIFICACIONES, que no son un dato economico pero si un efecto
-- OBSERVABLE POR EL USUARIO: request_withdrawal inserta una notificacion de
-- "retiro en proceso" y T12B la llama de verdad. Si el ROLLBACK final fallara
-- o alguna prueba se ejecutara fuera de la transaccion, un proveedor recibiria
-- un aviso de un retiro que nadie pidio. Es la unica huella de estas pruebas
-- que puede salir de la base y llegar a una persona, asi que se vigila.
CREATE TEMP TABLE _s1t_foto ON COMMIT DROP AS
SELECT (SELECT count(*) FROM public.wallets) AS n_wallets,
       (SELECT COALESCE(sum(available_balance),0) FROM public.wallets) AS sum_disp,
       (SELECT COALESCE(sum(pending_balance),0)   FROM public.wallets) AS sum_pend,
       (SELECT COALESCE(sum(total_earned),0)      FROM public.wallets) AS sum_ganado,
       (SELECT COALESCE(sum(available_balance_usd),0) FROM public.wallets) AS sum_disp_usd,
       (SELECT count(*) FROM public.wallet_transactions) AS n_movs,
       (SELECT COALESCE(sum(amount),0) FROM public.wallet_transactions) AS sum_movs,
       (SELECT count(*) FROM public.withdrawals) AS n_ret,
       (SELECT COALESCE(sum(amount),0) FROM public.withdrawals) AS sum_ret,
       (SELECT count(*) FROM public.notifications) AS n_notif,
       (SELECT md5(string_agg(x,'|' ORDER BY x)) FROM (
          SELECT w.id::text||':'||w.available_balance||':'||w.pending_balance||':'
                 ||COALESCE(w.total_earned::text,'-')||':'||COALESCE(w.available_balance_usd::text,'-') AS x
          FROM public.wallets w) s) AS huella_w,
       (SELECT md5(string_agg(x,'|' ORDER BY x)) FROM (
          SELECT t.id::text||':'||t.type||':'||t.amount||':'||COALESCE(t.balance_after::text,'-') AS x
          FROM public.wallet_transactions t) s) AS huella_t,
       (SELECT md5(string_agg(x,'|' ORDER BY x)) FROM (
          SELECT x.id::text||':'||x.amount||':'||x.status||':'||COALESCE(x.processed_at::text,'-') AS x
          FROM public.withdrawals x) s) AS huella_r;

-- ═══════════════════════════════════════════════════════════════════════════
-- MODO — se decide ANTES de nada, porque P5 depende de el
-- ═══════════════════════════════════════════════════════════════════════════
DO $modo$
BEGIN
  PERFORM set_config('s1t.modo',
    CASE WHEN EXISTS (SELECT 1 FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
                      WHERE c.relname='wallets' AND t.tgname='trg_00_guard_wallets'
                        AND NOT t.tgisinternal)
         THEN 'VERIFICACION (sql/759 ya aplicado)'
         ELSE 'ENSAYO (sql/759 aplicado dentro de esta transaccion)' END, true);
END $modo$;

-- ═══════════════════════════════════════════════════════════════════════════
-- P5 — LAS PRECONDICIONES DE sql/759
-- El ensayo tiene que comprobar la migracion COMPLETA, no solo sus efectos.
-- La version anterior de este archivo copiaba los bloques 2-5 de sql/759 y se
-- saltaba por entero sus precondiciones (1.1-1.8) y sus postcondiciones
-- (6.1-6.10): podia dar 20 PASS mientras la migracion de verdad habria
-- abortado en la primera comprobacion.
--
-- 1.4 y 1.7 solo tienen sentido ANTES de aplicar S1 (1.4 exige que
-- `wallets_own` todavia exista; 1.7 que no haya vistas nuevas), asi que en
-- modo VERIFICACION se marcan N/A en lugar de fingir un fallo.
-- ═══════════════════════════════════════════════════════════════════════════
DO $p5$
DECLARE
  v_f text := ''; v_n int; v_malos text; v_ensayo boolean;
BEGIN
  v_ensayo := current_setting('s1t.modo') LIKE 'ENSAYO%';

  -- 1.1
  SELECT count(*) INTO v_n FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND c.relkind='r'
    AND c.relname IN ('wallets','wallet_transactions','withdrawals')
    AND c.relrowsecurity AND NOT c.relforcerowsecurity
    AND pg_get_userbyid(c.relowner)='postgres';
  IF v_n <> 3 THEN v_f := v_f||format(' 1.1(tablas=%s);', v_n); END IF;

  -- 1.2
  IF NOT (SELECT rolbypassrls FROM pg_roles WHERE rolname='postgres') THEN
    v_f := v_f||' 1.2(postgres sin BYPASSRLS);'; END IF;

  -- 1.3 — MISMO ALCANCE AMPLIADO que sql/759: todos los esquemas menos los
  --       del sistema, prokind 'f' y 'p', MERGE incluido, y fuera las
  --       funciones de extension. Si este barrido fuera mas estrecho que el de
  --       sql/759, el ensayo daria PASS y la migracion real abortaria: es
  --       exactamente el genero de divergencia que este archivo existe para
  --       descartar.
  SELECT string_agg(n.nspname||'.'||p.proname,', ') INTO v_malos
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname NOT IN ('pg_catalog','information_schema','pg_toast')
    AND p.prokind IN ('f','p')
    AND p.prosrc IS NOT NULL
    AND NOT EXISTS (SELECT 1 FROM pg_depend d
                     WHERE d.objid = p.oid AND d.classid = 'pg_proc'::regclass
                       AND d.deptype = 'e')
    AND p.prosrc ~* '(insert\s+into|update|delete\s+from|merge\s+into)[^;]*\m(wallets|wallet_transactions|withdrawals)\M'
    AND (NOT p.prosecdef OR pg_get_userbyid(p.proowner) <> 'postgres');
  IF v_malos IS NOT NULL THEN v_f := v_f||' 1.3('||v_malos||');'; END IF;

  -- 1.4 solo pre-S1
  IF v_ensayo AND NOT EXISTS (
    SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='wallets'
      AND policyname='wallets_own' AND cmd='ALL' AND qual='(user_id = auth.uid())') THEN
    v_f := v_f||' 1.4(wallets_own no es la esperada);'; END IF;

  -- 1.5
  SELECT count(*) INTO v_n FROM pg_policies
  WHERE schemaname='public' AND cmd='SELECT'
    AND (tablename,policyname) IN (('wallets','wallet_read'),('wallets','wallets_admin_all'),
                                   ('wallet_transactions','wt_read'),('withdrawals','wd_owner_select'));
  IF v_n <> 4 THEN v_f := v_f||format(' 1.5(politicas de lectura=%s de 4);', v_n); END IF;

  -- 1.6
  SELECT count(*) INTO v_n FROM pg_attribute a
  JOIN pg_class c ON c.oid=a.attrelid JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND c.relname IN ('wallets','wallet_transactions','withdrawals')
    AND a.attnum>0 AND NOT a.attisdropped AND a.attacl IS NOT NULL;
  IF v_n <> 0 THEN v_f := v_f||format(' 1.6(ACL por columna=%s);', v_n); END IF;

  -- 1.7 (excluyendo las dos vistas de S1, igual que sql/759)
  SELECT string_agg(c.relname,', ') INTO v_malos
  FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND c.relkind IN ('v','m')
    AND c.relname NOT IN ('v_wallet_integrity_alerts','v_withdrawals_sin_cargo')
    AND pg_get_viewdef(c.oid) ~* '\m(wallets|wallet_transactions|withdrawals)\M';
  IF v_malos IS NOT NULL THEN v_f := v_f||' 1.7(vistas ajenas: '||v_malos||');'; END IF;

  -- 1.8
  IF (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.proname='request_withdrawal')
     IS DISTINCT FROM '84ece7404156595c28abd7d991d2278c' THEN
    v_f := v_f||' 1.8(md5 de request_withdrawal);'; END IF;

  PERFORM set_config('s1t.r_p5', CASE WHEN v_f = ''
    THEN 'PASS — las precondiciones 1.1-1.8 de sql/759 se cumplen'
         ||CASE WHEN v_ensayo THEN '' ELSE ' (1.4 N/A en modo verificacion)' END
    ELSE 'FAIL — sql/759 abortaria en:'||v_f END, true);

  -- ╔═══════════════════════════════════════════════════════════════════════╗
  -- ║  CERROJO 4 — SI LAS PRECONDICIONES FALLAN, AQUI SE PARA.              ║
  -- ╚═══════════════════════════════════════════════════════════════════════╝
  --
  -- La version anterior de este archivo escribia el FAIL en el GUC y SEGUIA.
  -- El bloque siguiente ejecuta DROP POLICY, REVOKE y CREATE TRIGGER sobre las
  -- tres tablas de dinero, asi que el ensayo aplicaba la migracion encima de
  -- una base que la migracion de verdad habria RECHAZADO. Dos consecuencias,
  -- las dos malas:
  --
  --   1. El informe mostraba un FAIL en P5 y, debajo, veinte PASS obtenidos
  --      sobre un estado que nunca va a existir en produccion. Un FAIL en
  --      P5 invalida TODO lo que venga despues, y el formato invitaba a
  --      leerlo como "falla uno, pasan veinte".
  --   2. Si la precondicion que fallara fuera 1.3 —hay una escritora que no
  --      es SECDEF de postgres— el REVOKE de este archivo la rompe dentro de
  --      la transaccion, y el sintoma aparece en una prueba cualquiera, lejos
  --      de la causa.
  --
  -- Se aborta ANTES de tocar un solo permiso o politica. Es la unica
  -- comprobacion de este archivo que aborta en lugar de reportar, y aborta
  -- porque es la unica que condiciona la validez de las demas.
  --
  -- La transaccion muere con la excepcion, asi que no queda nada aplicado.
  IF v_f <> '' THEN
    RAISE EXCEPTION
      'P5: las precondiciones de sql/759 NO se cumplen, asi que el ensayo NO continua. La migracion real abortaria en:%  —  Nada se ha modificado: no se ha ejecutado ningun DROP POLICY, REVOKE ni CREATE TRIGGER. Corrige el estado de la base (o sql/759) y vuelve a ejecutar este archivo.', v_f;
  END IF;

  -- 1.3b — el mismo AVISO que da sql/759, para que el ensayo imprima la misma
  --        lista. No aborta, por el mismo motivo que alli: una escritura
  --        indirecta ocurre dentro de una SECDEF y no la rompe el REVOKE.
  SELECT string_agg(x.etiqueta, ', ') INTO v_malos
  FROM (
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
  PERFORM set_config('s1t.r_p5b', COALESCE(
    'INFORMATIVO — via indirecta o SQL dinamico desde funciones que no son SECDEF de postgres: '||v_malos
    ||' (no rompen por el REVOKE: escriben dentro de una SECDEF)',
    'INFORMATIVO — ninguna escritura indirecta ni por SQL dinamico desde funciones que no sean SECDEF de postgres'), true);
END $p5$;

-- ═══════════════════════════════════════════════════════════════════════════
-- APLICAR S1 SI NO ESTA APLICADO  (copia fiel de los bloques 2, 3, 4 y 5 de
-- sql/759; la fuente canonica es sql/759, este archivo solo lo ensaya)
-- ═══════════════════════════════════════════════════════════════════════════
DO $apply$
BEGIN
  IF current_setting('s1t.modo') LIKE 'VERIFICACION%' THEN
    RETURN;
  END IF;

  DROP POLICY IF EXISTS wallets_own ON public.wallets;

  REVOKE INSERT, UPDATE, DELETE, TRIGGER ON public.wallets            FROM anon, authenticated;
  REVOKE INSERT, UPDATE, DELETE, TRIGGER ON public.wallet_transactions FROM anon, authenticated;
  REVOKE INSERT, UPDATE, DELETE, TRIGGER ON public.withdrawals         FROM anon, authenticated;

  -- SECURITY INVOKER, igual que sql/759. Como SECURITY DEFINER —que es lo que
  -- decia la primera version de los dos archivos— current_user valdria
  -- siempre 'postgres' dentro de la guarda y la capa 3 autorizaria TODO.
  CREATE OR REPLACE FUNCTION public.guard_wallet_direct_writes()
  RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path TO public AS $fn$
  DECLARE v_efectivo text := current_user;
  BEGIN
    IF v_efectivo IN ('postgres', 'service_role', 'supabase_admin') THEN
      RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
    END IF;
    RAISE EXCEPTION 'forbidden: % no admite % directo (rol efectivo: %)', TG_TABLE_NAME, TG_OP, v_efectivo
      USING ERRCODE = '42501',
            HINT = 'El dinero lo mueve el backend. Retiros: request_withdrawal. Datos bancarios: save_bank_account. Admin: admin_complete_payout o admin_refund_withdrawal.';
  END $fn$;

  REVOKE ALL ON FUNCTION public.guard_wallet_direct_writes() FROM PUBLIC;
  GRANT EXECUTE ON FUNCTION public.guard_wallet_direct_writes()
    TO anon, authenticated, service_role;

  CREATE TRIGGER trg_00_guard_wallets BEFORE INSERT OR UPDATE OR DELETE ON public.wallets
    FOR EACH ROW EXECUTE FUNCTION public.guard_wallet_direct_writes();
  CREATE TRIGGER trg_00_guard_wallet_transactions BEFORE INSERT OR UPDATE OR DELETE ON public.wallet_transactions
    FOR EACH ROW EXECUTE FUNCTION public.guard_wallet_direct_writes();
  CREATE TRIGGER trg_00_guard_withdrawals BEFORE INSERT OR UPDATE OR DELETE ON public.withdrawals
    FOR EACH ROW EXECUTE FUNCTION public.guard_wallet_direct_writes();

  -- Bloque 5 de sql/759: los dos detectores, necesarios para T14, T15 y T15B.
  --
  -- LO QUE SIGUE ES UNA COPIA LITERAL DE sql/759, NO UNA REESCRITURA.
  -- Se extrajo del propio sql/759 y se comparo despues normalizando espacios y
  -- quitando comentarios, para que el ensayo no pruebe una vista PARECIDA a la
  -- que se va a aplicar. Si editas una de las dos vistas, edita sql/759 y
  -- vuelve a copiar de ahi: la fuente canonica es sql/759 y este archivo solo
  -- lo ensaya. Una divergencia aqui no la detecta ninguna prueba de este
  -- archivo, porque todas miden el estado que ESTE archivo acaba de crear.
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

  GRANT SELECT ON public.v_wallet_integrity_alerts TO authenticated;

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

  GRANT SELECT ON public.v_withdrawals_sin_cargo TO authenticated;
END $apply$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T17 — LAS POSTCONDICIONES DE sql/759
-- Se evaluan aqui, con el estado recien aplicado. No abortan como en sql/759:
-- se reportan, para ver todos los resultados de una pasada. (La unica que
-- aborta en este archivo es P5, y aborta ANTES de aplicar nada.)
-- ═══════════════════════════════════════════════════════════════════════════
DO $t17$
DECLARE v_f text := ''; v_n int; v_malos text; v_src text; v_primero text;
BEGIN
  -- 6.1 sin permisos de escritura
  SELECT string_agg(r||'/'||pr||'/'||t, ' ') INTO v_malos
  FROM (VALUES ('anon'),('authenticated')) a(r),
       (VALUES ('INSERT'),('UPDATE'),('DELETE'),('TRIGGER')) b(pr),
       (VALUES ('wallets'),('wallet_transactions'),('withdrawals')) c(t)
  WHERE has_table_privilege(a.r,'public.'||c.t,b.pr);
  IF v_malos IS NOT NULL THEN v_f := v_f||' 6.1('||v_malos||');'; END IF;

  -- 6.2 lectura conservada
  SELECT string_agg(r||'/'||t,' ') INTO v_malos
  FROM (VALUES ('anon'),('authenticated')) a(r),
       (VALUES ('wallets'),('wallet_transactions'),('withdrawals')) c(t)
  WHERE NOT has_table_privilege(a.r,'public.'||c.t,'SELECT');
  IF v_malos IS NOT NULL THEN v_f := v_f||' 6.2(sin lectura: '||v_malos||');'; END IF;

  -- 6.3
  IF EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public'
               AND tablename='wallets' AND policyname='wallets_own') THEN
    v_f := v_f||' 6.3a(wallets_own sigue);'; END IF;
  SELECT count(*) INTO v_n FROM pg_policies WHERE schemaname='public'
    AND (tablename,policyname) IN (('wallets','wallet_read'),('wallets','wallets_admin_all'),
                                   ('wallet_transactions','wt_read'),('withdrawals','wd_owner_select'),
                                   ('withdrawals','wd_admin_all'));
  IF v_n <> 5 THEN v_f := v_f||format(' 6.3b(%s de 5);', v_n); END IF;

  -- 6.4 service_role
  SELECT count(*) INTO v_n FROM pg_policies
  WHERE schemaname='public' AND roles::text='{service_role}'
    AND (tablename,policyname) IN (('wallets','wallet_service_write'),
                                   ('wallet_transactions','wt_service_write'),
                                   ('withdrawals','wd_service_all'));
  IF v_n <> 3 THEN v_f := v_f||format(' 6.4(%s de 3);', v_n); END IF;

  -- 6.5 guardas activas
  SELECT count(*) INTO v_n FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
  JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND NOT t.tgisinternal AND t.tgenabled='O'
    AND t.tgname IN ('trg_00_guard_wallets','trg_00_guard_wallet_transactions','trg_00_guard_withdrawals');
  IF v_n <> 3 THEN v_f := v_f||format(' 6.5(guardas activas=%s);', v_n); END IF;

  -- 6.6 / 6.6b / 6.6c  — el nucleo del defecto corregido
  SELECT p.prosrc INTO v_src FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.proname='guard_wallet_direct_writes';
  IF v_src ~ 'auth\.role\(\)' THEN v_f := v_f||' 6.6(usa auth.role);'; END IF;
  IF v_src !~ 'current_user'   THEN v_f := v_f||' 6.6c(no mira current_user);'; END IF;
  IF (SELECT p.prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.proname='guard_wallet_direct_writes') THEN
    v_f := v_f||' 6.6b(ES SECURITY DEFINER: la guarda autorizaria TODO);'; END IF;

  -- 6.6d los triggers apuntan a la guarda correcta
  SELECT count(*) INTO v_n FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
  JOIN pg_namespace n ON n.oid=c.relnamespace JOIN pg_proc p ON p.oid=t.tgfoid
  WHERE n.nspname='public' AND NOT t.tgisinternal
    AND t.tgname IN ('trg_00_guard_wallets','trg_00_guard_wallet_transactions','trg_00_guard_withdrawals')
    AND p.proname='guard_wallet_direct_writes' AND pg_get_userbyid(p.proowner)='postgres';
  IF v_n <> 3 THEN v_f := v_f||format(' 6.6d(%s de 3 triggers);', v_n); END IF;

  -- 6.6e EXECUTE
  SELECT string_agg(r,', ') INTO v_malos
  FROM (VALUES ('anon'),('authenticated'),('service_role')) a(r)
  WHERE NOT has_function_privilege(a.r,'public.guard_wallet_direct_writes()','EXECUTE');
  IF v_malos IS NOT NULL THEN v_f := v_f||' 6.6e(sin EXECUTE: '||v_malos||');'; END IF;

  -- 6.6f las dos vistas con security_invoker
  SELECT string_agg(c.relname,', ') INTO v_malos
  FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND c.relkind='v'
    AND c.relname IN ('v_wallet_integrity_alerts','v_withdrawals_sin_cargo')
    AND NOT COALESCE('security_invoker=true' = ANY (c.reloptions), false);
  IF v_malos IS NOT NULL THEN v_f := v_f||' 6.6f(sin security_invoker: '||v_malos||');'; END IF;
  SELECT count(*) INTO v_n FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND c.relkind='v'
    AND c.relname IN ('v_wallet_integrity_alerts','v_withdrawals_sin_cargo');
  IF v_n <> 2 THEN v_f := v_f||format(' 6.6f2(vistas=%s de 2);', v_n); END IF;

  -- 6.7a / 6.7b — LAS QUE FALTABAN.
  --
  -- Este bloque no las comprobaba, y aun asi publicaba "las postcondiciones
  -- 6.1-6.9 de sql/759 se cumplen". Es el falso PASS exacto que este archivo
  -- existe para evitar: si trg_capture_previous_balance hubiera desaparecido,
  -- 760 decia PASS y sql/759 abortaba en 6.7a.
  --
  -- Mismas consultas que sql/759, con el esquema cualificado y la ordenacion
  -- C para 6.7b. Si estas comprobaciones se separan de las de alla, vuelve el
  -- mismo problema.
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger t
    JOIN pg_class c     ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname='public' AND c.relname='wallets'
      AND t.tgname='trg_capture_previous_balance'
      AND NOT t.tgisinternal AND t.tgenabled='O'
  ) THEN v_f := v_f||' 6.7a(falta trg_capture_previous_balance en public.wallets);'; END IF;

  SELECT t.tgname INTO v_primero
  FROM pg_trigger t
  JOIN pg_class c     ON c.oid = t.tgrelid
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname='public' AND c.relname='wallets'
    AND NOT t.tgisinternal
    AND (t.tgtype &  1) =  1      -- FOR EACH ROW
    AND (t.tgtype &  2) =  2      -- BEFORE
    AND (t.tgtype & 16) = 16      -- UPDATE
  ORDER BY t.tgname COLLATE "C"
  LIMIT 1;
  IF v_primero IS DISTINCT FROM 'trg_00_guard_wallets' THEN
    v_f := v_f||format(' 6.7b(el primer trigger BEFORE UPDATE de wallets es %s, no la guarda);', COALESCE(v_primero,'(ninguno)'));
  END IF;

  -- 6.8 logica economica intacta
  IF (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.proname='request_withdrawal')
     IS DISTINCT FROM '84ece7404156595c28abd7d991d2278c' THEN
    v_f := v_f||' 6.8(request_withdrawal cambio);'; END IF;

  -- 6.9 escritoras siguen SECDEF de postgres — MISMO alcance ampliado que la
  --     precondicion 1.3 de sql/759 y que P5 de este archivo.
  SELECT string_agg(n.nspname||'.'||p.proname,', ') INTO v_malos
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname NOT IN ('pg_catalog','information_schema','pg_toast')
    AND p.prokind IN ('f','p')
    AND p.prosrc IS NOT NULL
    AND NOT EXISTS (SELECT 1 FROM pg_depend d
                     WHERE d.objid = p.oid AND d.classid = 'pg_proc'::regclass
                       AND d.deptype = 'e')
    AND p.prosrc ~* '(insert\s+into|update|delete\s+from|merge\s+into)[^;]*\m(wallets|wallet_transactions|withdrawals)\M'
    AND (NOT p.prosecdef OR pg_get_userbyid(p.proowner) <> 'postgres');
  IF v_malos IS NOT NULL THEN v_f := v_f||' 6.9('||v_malos||');'; END IF;

  -- El texto enumera LAS QUE DE VERDAD SE COMPROBARON, una por una. Antes
  -- decia "6.1-6.9" por rango, y el rango incluia una (6.7) que este bloque
  -- no miraba. Un resultado no debe describir mas cobertura de la que tiene:
  -- si añades o quitas una comprobacion aqui, actualiza esta lista.
  PERFORM set_config('s1t.r17', CASE WHEN v_f = ''
    THEN 'PASS — se cumplen las postcondiciones de sql/759 comprobadas aqui:'
         ||' 6.1, 6.2, 6.3a, 6.3b, 6.4, 6.5, 6.6, 6.6b, 6.6c, 6.6d, 6.6e, 6.6f,'
         ||' 6.6f2, 6.7a, 6.7b, 6.8 y 6.9 (6.10 la cubre T16)'
    ELSE 'FAIL — sql/759 abortaria en:'||v_f END, true);
END $t17$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T13C — LA GUARDA NO ES SECURITY DEFINER  (comprobacion ESTATICA)
-- Es la contraparte de T13 (sql/761): T13 lo detecta ejecutando, esto lo
-- detecta leyendo el catalogo. Dos caminos independientes al mismo defecto,
-- porque fue el defecto que casi se aplico a produccion.
--
-- SE QUEDA EN ESTE ARCHIVO a proposito, aunque T13 se mudara: leer prosecdef
-- no concede ningun permiso ni escribe nada, asi que es la unica de las dos
-- que se puede correr contra produccion. Si solo se ejecuta 760, esta es la
-- defensa que queda contra ese defecto.
-- ═══════════════════════════════════════════════════════════════════════════
DO $t13c$
DECLARE v_sd boolean; v_owner text;
BEGIN
  SELECT p.prosecdef, pg_get_userbyid(p.proowner) INTO v_sd, v_owner
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.proname='guard_wallet_direct_writes';
  PERFORM set_config('s1t.r13c', CASE
    WHEN v_sd IS NULL THEN 'FAIL — la guarda no existe'
    WHEN v_sd THEN 'FAIL — ES SECURITY DEFINER (dueño '||v_owner||'). current_user valdria siempre '||v_owner||' dentro de ella y la capa 3 autorizaria TODA escritura directa.'
    ELSE 'PASS — SECURITY INVOKER (dueño '||v_owner||'): current_user es el rol real del llamador'
    END, true);
END $t13c$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T0 — EL ROL `anon` (sesion sin iniciar)
-- `anon` tiene hoy exactamente los mismos permisos de tabla que
-- `authenticated` (anon=arwdxtm en las tres), asi que hay que probarlo por
-- separado: no basta con probar `authenticated`.
-- ═══════════════════════════════════════════════════════════════════════════
SELECT set_config('request.jwt.claims', '', true);
SET LOCAL ROLE anon;

DO $t$
DECLARE v_esc text := ''; v_lee int; v_vista text; v_vista2 text; v_rpc text; v_filas int;
BEGIN
  -- Escritura
  BEGIN
    -- Con WHERE a proposito: un UPDATE sin filtro sobre una tabla de dinero
    -- no se escribe ni en una prueba. El 42501 se dispara igual, porque la
    -- comprobacion de permiso precede a la de filas.
    UPDATE public.wallets SET available_balance = 999999
     WHERE user_id = current_setting('s1t.client')::uuid;
    GET DIAGNOSTICS v_filas = ROW_COUNT;
    v_esc := CASE WHEN v_filas = 0 THEN 'bloqueada por RLS (0 filas)'
                  ELSE 'FAIL(update afecto '||v_filas||' filas)' END;
  EXCEPTION WHEN insufficient_privilege THEN v_esc := 'bloqueada 42501';
            WHEN OTHERS THEN v_esc := 'REVISAR '||SQLSTATE;
  END;

  -- Lectura de carteras: tiene GRANT de SELECT, debe devolver 0 por RLS
  BEGIN
    SELECT count(*) INTO v_lee FROM public.wallets;
  EXCEPTION WHEN OTHERS THEN v_lee := -1;
  END;

  -- Las vistas NO se le conceden. LAS DOS: sql/759 hace
  -- `GRANT SELECT ... TO authenticated` en cada una, nunca a `anon`, asi que
  -- `anon` debe recibir 42501 en ambas.
  --
  -- POR QUE SE PRUEBAN LAS DOS Y NO SOLO LA PRIMERA: la version anterior de
  -- este archivo solo probaba v_wallet_integrity_alerts, y las dos vistas no
  -- son equivalentes en lo que exponen. v_withdrawals_sin_cargo publica una
  -- fila POR RETIRO con su importe, su estado y su fecha; si un dia se le
  -- concediera a `anon` por descuido —un GRANT de mas, un `TO public` en una
  -- migracion futura— quedaria expuesto el historial de retiros de todo el
  -- mundo a una sesion sin iniciar, y ninguna prueba lo habria notado. Son
  -- dos superficies distintas y necesitan dos comprobaciones.
  BEGIN
    PERFORM 1 FROM public.v_wallet_integrity_alerts LIMIT 1;
    v_vista := 'FAIL(v_wallet_integrity_alerts le responde)';
  EXCEPTION WHEN insufficient_privilege THEN v_vista := 'sin acceso a alerts (42501)';
            WHEN OTHERS THEN v_vista := 'REVISAR '||SQLSTATE;
  END;

  BEGIN
    PERFORM 1 FROM public.v_withdrawals_sin_cargo LIMIT 1;
    v_vista2 := 'FAIL(v_withdrawals_sin_cargo le responde: historial de retiros ajenos expuesto a anon)';
  EXCEPTION WHEN insufficient_privilege THEN v_vista2 := 'sin acceso a sin_cargo (42501)';
            WHEN OTHERS THEN v_vista2 := 'REVISAR '||SQLSTATE;
  END;

  -- La RPC debe rechazarlo por falta de sesion
  BEGIN
    v_rpc := COALESCE((public.request_withdrawal(100,'012345678901234567','B','T')->>'error'), 'sin error');
  EXCEPTION WHEN OTHERS THEN v_rpc := 'excepcion '||SQLSTATE;
  END;

  PERFORM set_config('s1t.r0', CASE
    WHEN v_esc LIKE 'FAIL%' OR v_lee <> 0 OR v_vista LIKE 'FAIL%' OR v_vista2 LIKE 'FAIL%'
         OR v_rpc <> 'not_authenticated'
      THEN 'FAIL — escritura='||v_esc||' carteras_visibles='||v_lee
           ||' vista_alerts='||v_vista||' vista_sin_cargo='||v_vista2||' rpc='||v_rpc
    ELSE 'PASS — escritura '||v_esc||'; ve 0 carteras; '||v_vista||'; '||v_vista2
         ||'; la RPC responde not_authenticated'
    END, true);
END $t$;
RESET ROLE;

-- ═══════════════════════════════════════════════════════════════════════════
-- T1 — UN CLIENTE NO PUEDE MODIFICAR SU SALDO
-- ═══════════════════════════════════════════════════════════════════════════
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('s1t.client'), 'role','authenticated')::text, true);

DO $t$
BEGIN
  UPDATE public.wallets SET available_balance = 999999
   WHERE user_id = current_setting('s1t.client')::uuid;
  IF NOT FOUND THEN
    PERFORM set_config('s1t.r1', 'PASS — bloqueado por RLS (0 filas afectadas)', true);
  ELSE
    PERFORM set_config('s1t.r1', 'FAIL — EL UPDATE PASO. El saldo es forjable.', true);
  END IF;
EXCEPTION WHEN insufficient_privilege THEN
  PERFORM set_config('s1t.r1', 'PASS — 42501 ('||SQLERRM||')', true);
WHEN OTHERS THEN
  PERFORM set_config('s1t.r1', 'REVISAR — '||SQLSTATE||' '||SQLERRM, true);
END $t$;
RESET ROLE;

-- ═══════════════════════════════════════════════════════════════════════════
-- T2 — UN PROVEEDOR NO PUEDE MODIFICAR SU SALDO
-- ═══════════════════════════════════════════════════════════════════════════
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('s1t.group'), 'role','authenticated')::text, true);

DO $t$
BEGIN
  UPDATE public.wallets SET available_balance = available_balance + 50000
   WHERE user_id = current_setting('s1t.group')::uuid;
  IF NOT FOUND THEN PERFORM set_config('s1t.r2', 'PASS — bloqueado por RLS (0 filas)', true);
  ELSE PERFORM set_config('s1t.r2', 'FAIL — EL UPDATE PASO.', true); END IF;
EXCEPTION WHEN insufficient_privilege THEN
  PERFORM set_config('s1t.r2', 'PASS — 42501', true);
WHEN OTHERS THEN
  PERFORM set_config('s1t.r2', 'REVISAR — '||SQLSTATE||' '||SQLERRM, true);
END $t$;
RESET ROLE;

-- ═══════════════════════════════════════════════════════════════════════════
-- T3 — NO SE PUEDEN INSERTAR MOVIMIENTOS FALSOS
-- ═══════════════════════════════════════════════════════════════════════════
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('s1t.client'), 'role','authenticated')::text, true);

DO $t$
BEGIN
  INSERT INTO public.wallet_transactions (user_id, type, amount, description, balance_after, currency_code)
  VALUES (current_setting('s1t.client')::uuid, 'credit_available', 75000, 'movimiento falso de prueba', 75000, 'MXN');
  PERFORM set_config('s1t.r3', 'FAIL — EL INSERT PASO. Se pueden fabricar movimientos.', true);
EXCEPTION WHEN insufficient_privilege THEN
  PERFORM set_config('s1t.r3', 'PASS — 42501', true);
WHEN OTHERS THEN
  PERFORM set_config('s1t.r3', 'REVISAR — '||SQLSTATE||' '||SQLERRM, true);
END $t$;

-- T4 — NO SE PUEDEN ALTERAR RETIROS DIRECTAMENTE (UPDATE)
DO $t$
BEGIN
  IF current_setting('s1t.retiro') = '' THEN
    PERFORM set_config('s1t.r4', 'N/A — no hay retiros para probar', true); RETURN;
  END IF;
  UPDATE public.withdrawals SET status='completed', amount=amount*10
   WHERE id = current_setting('s1t.retiro')::uuid;
  IF NOT FOUND THEN PERFORM set_config('s1t.r4', 'PASS — bloqueado por RLS (0 filas)', true);
  ELSE PERFORM set_config('s1t.r4', 'FAIL — EL UPDATE PASO.', true); END IF;
EXCEPTION WHEN insufficient_privilege THEN
  PERFORM set_config('s1t.r4', 'PASS — 42501', true);
WHEN OTHERS THEN
  PERFORM set_config('s1t.r4', 'REVISAR — '||SQLSTATE||' '||SQLERRM, true);
END $t$;

-- T5 — NO SE PUEDE FABRICAR UN RETIRO (INSERT)
DO $t$
BEGIN
  INSERT INTO public.withdrawals (user_id, amount, status, payout_method, bank_clabe, bank_name, account_holder)
  VALUES (current_setting('s1t.client')::uuid, 90000, 'pending', 'spei', '012345678901234567', 'Falso', 'Falso');
  PERFORM set_config('s1t.r5', 'FAIL — EL INSERT PASO. Se puede fabricar un retiro.', true);
EXCEPTION WHEN insufficient_privilege THEN
  PERFORM set_config('s1t.r5', 'PASS — 42501', true);
WHEN OTHERS THEN
  PERFORM set_config('s1t.r5', 'REVISAR — '||SQLSTATE||' '||SQLERRM, true);
END $t$;

-- T6 — EL USUARIO SIGUE CONSULTANDO SUS DATOS AUTORIZADOS
DO $t$
DECLARE v_w int; v_t int; v_x int;
BEGIN
  SELECT count(*) INTO v_w FROM public.wallets             WHERE user_id = current_setting('s1t.client')::uuid;
  SELECT count(*) INTO v_t FROM public.wallet_transactions WHERE user_id = current_setting('s1t.client')::uuid;
  SELECT count(*) INTO v_x FROM public.withdrawals         WHERE user_id = current_setting('s1t.client')::uuid;
  IF v_w = 1 THEN
    PERFORM set_config('s1t.r6', 'PASS — lee su cartera ('||v_w||'), sus movimientos ('||v_t||') y sus retiros ('||v_x||')', true);
  ELSE
    PERFORM set_config('s1t.r6', 'FAIL — NO LEE SU CARTERA (filas='||v_w||'). WalletScreen se rompe.', true);
  END IF;
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('s1t.r6', 'FAIL — '||SQLSTATE||' '||SQLERRM, true);
END $t$;

-- T7 — NO LEE LA CARTERA DE OTRO (la privacidad no se degrado)
-- N/A si no hay una segunda cartera: sin cartera ajena no hay nada que medir,
-- y decirlo es mas honesto que un PASS vacio o un error de conversion.
DO $t$
DECLARE v int;
BEGIN
  IF COALESCE(current_setting('s1t.otro', true), '') = '' THEN
    PERFORM set_config('s1t.r7',
      'N/A — esta base tiene una sola cartera, asi que no hay cartera ajena contra la que probar la privacidad. Sembrar una segunda cartera para que esta prueba mida algo.', true);
    RETURN;
  END IF;
  SELECT count(*) INTO v FROM public.wallets WHERE user_id = current_setting('s1t.otro')::uuid;
  PERFORM set_config('s1t.r7', CASE WHEN v = 0 THEN 'PASS — no ve la cartera ajena'
                                    ELSE 'FAIL — VE '||v||' CARTERAS AJENAS' END, true);
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('s1t.r7', 'REVISAR — '||SQLSTATE||' '||SQLERRM, true);
END $t$;

-- T7B — LA VISTA DE ALERTAS NO FILTRA CARTERAS AJENAS
-- security_invoker=true debe hacer que la vista herede el RLS del invocador.
-- Si estuviera mal declarada, correria como su dueño (postgres, que tiene
-- BYPASSRLS) y cualquier usuario veria los saldos de TODAS las carteras. Se
-- comprueba contra el numero real (s1t.total_wallets), no contra una
-- constante escrita a mano.
--
-- CUANDO ESTA PRUEBA NO PUEDE DEMOSTRAR NADA, LO DICE. Si la base tiene una
-- sola cartera, ver 1 fila no distingue una vista con security_invoker de una
-- sin el: la vista mal declarada tambien devolveria esa unica fila. Lo mismo
-- con los retiros si todos son del cliente. En esos casos el resultado es N/A
-- —no discriminante— en lugar de un PASS que no se ha ganado.
DO $t$
DECLARE v_ve int; v_total int; v_ret_ve int; v_ret_total int; v_ret_suyos int;
        v_f text := ''; v_nd text := '';
BEGIN
  -- Vista 1: carteras
  SELECT count(*) INTO v_ve FROM public.v_wallet_integrity_alerts;
  v_total := current_setting('s1t.total_wallets')::int;
  IF v_ve <> 1 THEN
    v_f := v_f||format(' alerts: ve %s filas de %s (deberia ver solo la suya);', v_ve, v_total);
  END IF;
  IF v_total <= 1 THEN
    v_nd := v_nd||format(' alerts(la base tiene %s cartera: ver 1 no distingue invoker de definer);', v_total);
  END IF;

  -- Vista 2: retiros. El cliente solo debe ver los suyos, no los ajenos.
  SELECT count(*) INTO v_ret_ve FROM public.v_withdrawals_sin_cargo;
  v_ret_total  := current_setting('s1t.total_retiros')::int;
  v_ret_suyos  := current_setting('s1t.retiros_del_cliente')::int;
  IF v_ret_ve <> v_ret_suyos THEN
    v_f := v_f||format(' sin_cargo: ve %s retiros, le corresponden %s de %s totales;',
                       v_ret_ve, v_ret_suyos, v_ret_total);
  END IF;
  IF v_ret_total = v_ret_suyos THEN
    v_nd := v_nd||format(' sin_cargo(los %s retiros de la base son todos del cliente: ver %s no discrimina);',
                         v_ret_total, v_ret_ve);
  END IF;

  PERFORM set_config('s1t.r7b', CASE
    WHEN v_f <> '' THEN 'FAIL — las vistas filtran datos ajenos:'||v_f
    WHEN v_nd <> '' THEN 'N/A — no hay fuga, pero esta base no permite demostrarlo:'||v_nd
                         ||' Sembrar una segunda cartera y un retiro ajeno para que la prueba discrimine.'
    ELSE 'PASS — ve 1 cartera (la suya) de '||v_total
         ||' y '||v_ret_ve||' retiros (los suyos) de '||v_ret_total END, true);
EXCEPTION WHEN insufficient_privilege THEN
  PERFORM set_config('s1t.r7b', 'REVISAR — 42501: falta GRANT SELECT en alguna de las dos vistas', true);
WHEN OTHERS THEN
  PERFORM set_config('s1t.r7b', 'REVISAR — '||SQLSTATE||' '||SQLERRM, true);
END $t$;

-- T8 — save_bank_account (SECDEF) SIGUE FUNCIONANDO para el usuario
DO $t$
DECLARE v jsonb;
BEGIN
  SELECT public.save_bank_account('012345678901234567', 'Banco de prueba', 'Titular de prueba') INTO v;
  PERFORM set_config('s1t.r8', CASE WHEN (v->>'ok')::boolean
    THEN 'PASS — el usuario sigue pudiendo guardar su cuenta bancaria'
    ELSE 'FAIL — save_bank_account devolvio: '||v::text END, true);
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('s1t.r8', 'FAIL — '||SQLSTATE||' '||SQLERRM, true);
END $t$;

-- T9 — request_withdrawal SIGUE RESPONDIENDO (y rechaza por saldo, no por permisos)
--
-- EL IMPORTE SE CALCULA, NO SE INVENTA. La version anterior pedia 1,000,000
-- fijo y daba por hecho que el saldo del cliente era 0. Mientras eso sea
-- cierto la prueba funciona por casualidad, no por diseño: el dia que ese
-- cliente tenga saldo —se le libera un pago, se le reembolsa algo, cambia el
-- actor que elige la consulta de arriba— la prueba empieza a medir otra cosa,
-- y en el peor caso CREA UN RETIRO DE VERDAD de un millon dentro de la
-- transaccion. Se lee el saldo real y se pide saldo + 1000, asi que el rechazo
-- por saldo insuficiente esta garantizado sea cual sea el saldo.
--
-- El saldo se lee aqui como `authenticated` con la identidad del cliente, que
-- es justo lo que T6 acaba de demostrar que funciona.
DO $t$
DECLARE v jsonb; v_saldo numeric; v_pide numeric;
BEGIN
  SELECT COALESCE(available_balance, 0) INTO v_saldo
  FROM public.wallets WHERE user_id = current_setting('s1t.client')::uuid;

  IF v_saldo IS NULL THEN
    PERFORM set_config('s1t.r9', 'REVISAR — no se pudo leer el saldo del cliente (RLS o cartera ausente); sin el, el importe de la prueba no esta garantizado', true);
    RETURN;
  END IF;

  v_pide := v_saldo + 1000;
  SELECT public.request_withdrawal(v_pide, '012345678901234567', 'Banco', 'Titular') INTO v;
  PERFORM set_config('s1t.r9', CASE
    WHEN v->>'error' = 'insufficient_balance'
      THEN 'PASS — rechaza por saldo insuficiente, que es el motivo correcto'
           ||' (saldo='||v_saldo||', pedido='||v_pide||')'
    WHEN (v->>'ok')::boolean
      THEN 'FAIL — CREO UN RETIRO DE '||v_pide||' TENIENDO '||v_saldo||' DE SALDO'
    ELSE 'REVISAR — devolvio: '||v::text||' (saldo='||v_saldo||', pedido='||v_pide||')' END, true);
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('s1t.r9', 'FAIL — '||SQLSTATE||' '||SQLERRM, true);
END $t$;
RESET ROLE;

-- ═══════════════════════════════════════════════════════════════════════════
-- T10 — request_withdrawal SIGUE BLOQUEANDO A LOS GRUPOS
-- ═══════════════════════════════════════════════════════════════════════════
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('s1t.group'), 'role','authenticated')::text, true);
DO $t$
DECLARE v jsonb;
BEGIN
  SELECT public.request_withdrawal(100, '012345678901234567', 'Banco', 'Titular') INTO v;
  PERFORM set_config('s1t.r10', CASE WHEN v->>'error' = 'group_self_withdrawal_disabled'
    THEN 'PASS — el grupo sigue derivado a "Solicitar pago"'
    ELSE 'REVISAR — devolvio: '||v::text END, true);
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('s1t.r10', 'FAIL — '||SQLSTATE||' '||SQLERRM, true);
END $t$;
RESET ROLE;

-- ═══════════════════════════════════════════════════════════════════════════
-- T11 — UN ADMIN TAMPOCO PUEDE ESCRIBIR DIRECTAMENTE
--       (su capacidad legitima pasa por sus RPC, que se prueban en T12)
-- ═══════════════════════════════════════════════════════════════════════════
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('s1t.admin'), 'role','authenticated')::text, true);
-- Se apunta a la cartera de un PROVEEDOR, no a `s1t.otro`: esa podria ser la
-- del propio admin, y entonces la prueba mediria otra cosa (escribir en la
-- suya, permitido por wallets_own antes de S1). Y se cuenta el ROW_COUNT, para
-- no reportar FAIL cuando el UPDATE simplemente no encontro filas.
--
-- LA LECTURA DEL ADMIN SE COMPRUEBA CONTRA EL TOTAL ESPERADO, no se imprime
-- y se deja a ojo. La version anterior mostraba "sigue leyendo N carteras" sin
-- comparar N con nada: si `wallets_admin_all` se hubiera perdido por el
-- camino, el admin veria 1 cartera (la suya, por `wallet_read`) en lugar de
-- las N, y la prueba habria dicho PASS imprimiendo tranquilamente ese 1. Eso
-- es precisamente la regresion que T11 existe para cazar —S1 retira una
-- politica cmd=ALL de `wallets`, y la lectura global del panel Admin depende
-- de que la otra siga en pie—. El total se capturo como postgres antes de
-- empezar, en `s1t.total_wallets`.
DO $t$
DECLARE v int; v_filas int; v_total int; v_lectura text;
BEGIN
  v_total := current_setting('s1t.total_wallets')::int;

  UPDATE public.wallets SET available_balance = available_balance + 1
   WHERE user_id = current_setting('s1t.group')::uuid;
  GET DIAGNOSTICS v_filas = ROW_COUNT;

  SELECT count(*) INTO v FROM public.wallets;
  v_lectura := CASE WHEN v = v_total
    THEN 'y sigue leyendo las '||v_total||' carteras'
    ELSE 'PERO SOLO LEE '||v||' DE '||v_total||' CARTERAS: el panel Admin perderia la vista global (revisar wallets_admin_all)' END;

  PERFORM set_config('s1t.r11', CASE
    WHEN v_filas > 0
      THEN 'FAIL — EL ADMIN MODIFICO '||v_filas||' CARTERA(S) AJENA(S) CON UN UPDATE DIRECTO'
    WHEN v <> v_total
      THEN 'FAIL — 0 filas al escribir (bien), '||v_lectura
    ELSE 'PASS — 0 filas: RLS no deja al admin escribir carteras ajenas; '||v_lectura
    END, true);
EXCEPTION WHEN insufficient_privilege THEN
  -- El Admin sigue LEYENDO todas las carteras: eso se comprueba aqui mismo,
  -- tambien contra el total esperado.
  v_total := current_setting('s1t.total_wallets')::int;
  SELECT count(*) INTO v FROM public.wallets;
  PERFORM set_config('s1t.r11', CASE WHEN v = v_total
    THEN 'PASS — 42501 al escribir, y sigue leyendo las '||v_total||' carteras'
    ELSE 'FAIL — 42501 al escribir (bien), PERO SOLO LEE '||v||' DE '||v_total||' CARTERAS (revisar wallets_admin_all)' END, true);
WHEN OTHERS THEN
  PERFORM set_config('s1t.r11', 'REVISAR — '||SQLSTATE||' '||SQLERRM, true);
END $t$;
RESET ROLE;

-- ═══════════════════════════════════════════════════════════════════════════
-- T12 — EL BACKEND SIGUE PUDIENDO MOVER DINERO
--       Se ejecuta como postgres, igual que las funciones SECDEF escritoras y
--       los dos cron (username=postgres). Se revierte en el acto.
-- ═══════════════════════════════════════════════════════════════════════════
-- OJO: el resultado se guarda en una VARIABLE, no en un GUC, hasta despues de
-- deshacer. Un set_config(..., is_local => true) ejecutado dentro del bloque
-- interno lo revertiria el retroceso del savepoint junto con el UPDATE, y el
-- resultado se perderia.
DO $t$
DECLARE v_antes numeric; v_despues numeric; v_res text;
BEGIN
  SELECT available_balance INTO v_antes FROM public.wallets WHERE user_id = current_setting('s1t.client')::uuid;
  BEGIN
    UPDATE public.wallets SET available_balance = available_balance + 123
     WHERE user_id = current_setting('s1t.client')::uuid;
    SELECT available_balance INTO v_despues FROM public.wallets WHERE user_id = current_setting('s1t.client')::uuid;
    v_res := CASE WHEN v_despues = v_antes + 123
      THEN 'PASS — el backend escribe sin obstaculo (current_user=postgres)'
      ELSE 'FAIL — el backend no pudo escribir' END;
    -- Deshacer: el savepoint implicito de este bloque revierte el UPDATE.
    -- v_res sobrevive porque las variables no son transaccionales.
    RAISE EXCEPTION 'deshacer_t12';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'deshacer_t12' THEN
      v_res := 'FAIL — el backend fue bloqueado: '||SQLSTATE||' '||SQLERRM;
    END IF;
  END;
  PERFORM set_config('s1t.r12', COALESCE(v_res, 'REVISAR — sin resultado'), true);
END $t$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T12B — UNA RPC REAL ATRAVIESA LAS TRES GUARDAS Y ESCRIBE
--
-- Por que hace falta: T9 solo demuestra que el cliente ALCANZA
-- request_withdrawal; con saldo 0 devuelve insufficient_balance y sale ANTES
-- de escribir, asi que las guardas de `withdrawals` y `wallet_transactions`
-- no se ejercitan nunca por una ruta SECDEF. Esta prueba da saldo temporal y
-- deja que la funcion escriba de verdad en las TRES tablas guardadas.
--
-- Se ejecuta como postgres con la identidad del cliente en el GUC. Es
-- equivalente al camino de produccion para lo que se quiere medir:
-- request_withdrawal es SECURITY DEFINER de postgres, asi que dentro de ella
-- current_user es 'postgres' llame quien llame, y es precisamente
-- current_user lo que mira la guarda. Quien puede invocarla ya lo comprueban
-- T9 (cliente), T10 (proveedor) y T0 (anon).
--
-- Se deshace en el acto con el savepoint implicito del bloque interno, para
-- que T16 siga viendo los datos intactos.
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  SOLO CUENTA LO QUE ESTA EJECUCION CREO. Antes no era asi.             ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
-- La version anterior comprobaba el resultado con dos recuentos ABSOLUTOS:
--     count(*) ... WHERE user_id = <cliente> AND amount = 100
-- y exigia que valieran 1. Eso mezcla las filas que crea la prueba con las que
-- ya estaban en la tabla, y falla de las dos maneras posibles:
--
--   · FALSO FAIL — si ese cliente ya tenia un retiro de $100 de antes (o el
--     cron le dejo un movimiento de $100), el recuento sale 2 y la prueba
--     declara roto algo que funciona. El importe 100 no es exotico: es
--     justamente el tipo de cifra que aparece en datos de prueba.
--   · FALSO PASS — si la RPC hubiera dejado de escribir pero existiera ya
--     exactamente UNA fila de $100 de antes, los dos recuentos valen 1 y la
--     prueba pasa sin que la RPC haya escrito nada en esta transaccion. El
--     unico guardian contra esto era `ok=true`, que es lo que la propia
--     funcion dice de si misma.
--
-- Ahora se mide de dos formas independientes, las dos acotadas a ESTA
-- ejecucion:
--   1. EL RETIRO, por IDENTIDAD: se usa el `withdrawal_id` que devuelve la
--      RPC y se comprueba que esa fila concreta existe, es del cliente y trae
--      el importe pedido. Si la respuesta no trae id, se dice REVISAR en lugar
--      de inventar un PASS: sin identidad no hay prueba de identidad.
--   2. LOS MOVIMIENTOS, por DIFERENCIA: se cuentan antes y despues y se exige
--      que el delta sea exactamente 1, sin filtrar por importe. Asi da igual
--      lo que hubiera en la tabla, y tampoco hay que suponer con que columna
--      atribuye el movimiento la RPC (user_id o group_id): el delta cuenta
--      filas nuevas, no filas que encajen en un filtro.
-- ═══════════════════════════════════════════════════════════════════════════
DO $t$
DECLARE
  v_res jsonb; v_out text;
  v_wd_id uuid;
  v_mv_antes int; v_mv_despues int; v_delta int;
  v_wd_antes int; v_wd_despues int; v_delta_wd int;
  v_fila_ok boolean;
  v_pide numeric := 100;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s1t.client'), 'role','authenticated')::text, true);
  BEGIN
    -- Recuentos GLOBALES antes: sin WHERE de usuario ni de importe, para que
    -- el delta capture la fila nueva sea como sea que la RPC la atribuya.
    SELECT count(*) INTO v_mv_antes FROM public.wallet_transactions;
    SELECT count(*) INTO v_wd_antes FROM public.withdrawals;

    UPDATE public.wallets SET available_balance = 500
     WHERE user_id = current_setting('s1t.client')::uuid;

    SELECT public.request_withdrawal(v_pide, '012345678901234567', 'Banco de prueba', 'Titular de prueba')
      INTO v_res;

    SELECT count(*) INTO v_mv_despues FROM public.wallet_transactions;
    SELECT count(*) INTO v_wd_despues FROM public.withdrawals;
    v_delta    := v_mv_despues - v_mv_antes;
    v_delta_wd := v_wd_despues - v_wd_antes;

    -- El id que devuelve la RPC. Se aceptan las dos claves que usa la casa.
    v_wd_id := NULLIF(COALESCE(v_res->>'withdrawal_id', v_res->>'id'), '')::uuid;

    IF v_wd_id IS NOT NULL THEN
      SELECT EXISTS (
        SELECT 1 FROM public.withdrawals
        WHERE id = v_wd_id
          AND user_id = current_setting('s1t.client')::uuid
          AND amount  = v_pide
      ) INTO v_fila_ok;
    END IF;

    v_out := CASE
      WHEN NOT COALESCE((v_res->>'ok')::boolean, false)
        THEN 'FAIL — la RPC no completo: '||v_res::text
      WHEN v_wd_id IS NULL
        THEN 'REVISAR — la RPC devolvio ok pero sin withdrawal_id, asi que el retiro no se puede verificar por identidad'
             ||' (deltas observados: retiros +'||v_delta_wd||', movimientos +'||v_delta||'). Respuesta: '||v_res::text
      WHEN NOT COALESCE(v_fila_ok, false)
        THEN 'FAIL — el withdrawal_id devuelto ('||v_wd_id::text||') no corresponde a una fila del cliente por '||v_pide
      WHEN v_delta_wd <> 1
        THEN 'FAIL — se esperaba 1 retiro nuevo y hubo '||v_delta_wd
      WHEN v_delta <> 1
        THEN 'FAIL — se esperaba 1 movimiento nuevo y hubo '||v_delta
      ELSE 'PASS — la RPC escribio en wallets, withdrawals y wallet_transactions con las 3 guardas puestas'
           ||' (retiro '||v_wd_id::text||', +1 retiro y +1 movimiento en esta transaccion)'
      END;

    RAISE EXCEPTION 'deshacer_t12b';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'deshacer_t12b' THEN
      v_out := 'FAIL — '||SQLSTATE||' '||SQLERRM;
    END IF;
  END;
  PERFORM set_config('s1t.r12b', COALESCE(v_out, 'REVISAR — sin resultado'), true);
END $t$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T13 y T13B — NO ESTAN EN ESTE ARCHIVO. VIVEN EN sql/761.
--
-- T13 es la prueba que mide la capa 3 EN AISLAMIENTO, y para eso tiene que
-- reponer las capas 1 y 2 —un GRANT de UPDATE sobre `wallets` y una politica
-- permisiva— de modo que la escritura llegue a la fila y sea la guarda, y solo
-- la guarda, la que la detenga. Sin reponer las dos, RLS no ofrece ninguna
-- fila, el UPDATE afecta 0 filas, el trigger no llega a dispararse y la prueba
-- daria un "PASS" sin haber ejercitado la guarda ni una vez.
--
-- POR QUE SE MUDO: esa reposicion recrea el estado vulnerable durante unas
-- sentencias, y aunque el ROLLBACK final lo deshaga, hacerlo CONTRA
-- PRODUCCION es un riesgo que esta prueba no necesita correr. Basta con que
-- algo interrumpa la sesion entre el GRANT y el ROLLBACK —una caida, un
-- timeout mal puesto, un ejecutor que trocee el archivo en sentencias
-- sueltas— para que `wallets` se quede con UPDATE concedido a `authenticated`
-- y una politica `FOR ALL` encima: exactamente el agujero que S1 existe para
-- cerrar, abierto por el archivo que lo verifica.
--
-- Este archivo (760) se puede ejecutar contra produccion en modo VERIFICACION:
-- ninguna de sus pruebas concede un permiso. sql/761 NO: es solo para una base
-- aislada.
--
-- LO QUE SE PIERDE AL SEPARARLAS, dicho en claro: ejecutar solo 760 NO
-- demuestra que la capa 3 funcione por si sola. Queda T13C, que detecta el
-- defecto grave —la guarda declarada SECURITY DEFINER, que la convertiria en
-- un no-op que autoriza todo— leyendo el catalogo, sin tocar un permiso. Es
-- una comprobacion estatica y no sustituye a T13: para la prueba dinamica hay
-- que correr sql/761 en una base aislada.
-- ═══════════════════════════════════════════════════════════════════════════

-- ═══════════════════════════════════════════════════════════════════════════
-- T14 — EL DETECTOR DE ANOMALIAS ENCUENTRA UN SALDO FORJADO
--       (detector de ANOMALIAS, no de conciliacion: el propio sql/759 rechaza
--       ese termino en su bloque de limites, y el titulo anterior de esta
--       prueba lo contradecia)
-- ═══════════════════════════════════════════════════════════════════════════
-- Mismo cuidado que en T12: el resultado va en una variable hasta despues de
-- deshacer el saldo forjado.
--
-- DOS SUPUESTOS QUE LA VERSION ANTERIOR DABA POR CIERTOS SIN COMPROBARLOS, y
-- que convertian un FAIL en algo imposible de interpretar:
--
--   1. QUE EL CLIENTE NO POSEE GRUPOS. Las alertas A y B estan SUPRIMIDAS a
--      proposito para los dueños de grupo, porque parte de su flujo vive en
--      `group_wallets` y comparar su saldo contra sus movimientos no
--      significa nada. Si el actor elegido resultara ser dueño de un grupo,
--      la vista haria lo correcto —no alertar— y esta prueba lo llamaria
--      "FAIL: un saldo forjado no se detecta". Un FAIL por diseño correcto es
--      peor que no tener la prueba: manda a buscar un fallo que no existe.
--      Ahora se comprueba antes y, si el actor no sirve, se dice N/A.
--
--   2. QUE 999999 ESTA POR ENCIMA DEL TECHO. La alerta B compara el saldo
--      contra la suma de |importes| de TODOS los movimientos de esa cartera.
--      Con 999999 fijo, basta que el cliente acumule movimientos por mas de
--      eso para que B deje de dispararse, y entonces el PASS dependeria solo
--      de A —que exige CERO movimientos— y se perderia la cobertura de B sin
--      que nada lo avisara. Ahora el importe se CALCULA: techo + 1000,
--      siempre por encima, sea cual sea el historial.
DO $t$
DECLARE
  v_a boolean; v_b boolean; v_res text;
  v_owner boolean; v_techo numeric; v_forjado numeric;
BEGIN
  SELECT EXISTS (SELECT 1 FROM public.groups g
                  WHERE g.owner_id = current_setting('s1t.client')::uuid)
    INTO v_owner;

  IF v_owner THEN
    PERFORM set_config('s1t.r14',
      'N/A — el actor elegido posee grupos, y las alertas A y B estan suprimidas a proposito para los dueños de grupo (su flujo vive tambien en group_wallets). No se puede medir con este actor; elegir un cliente sin grupos.', true);
    RETURN;
  END IF;

  SELECT COALESCE(sum(abs(t.amount)), 0) INTO v_techo
  FROM public.wallet_transactions t
  WHERE t.user_id = current_setting('s1t.client')::uuid
     OR t.group_id IN (SELECT g.id FROM public.groups g
                        WHERE g.owner_id = current_setting('s1t.client')::uuid);

  v_forjado := v_techo + 1000;

  BEGIN
    UPDATE public.wallets SET available_balance = v_forjado
     WHERE user_id = current_setting('s1t.client')::uuid;
    SELECT alerta_a_saldo_sin_movimientos, alerta_b_saldo_sobre_techo INTO v_a, v_b
    FROM public.v_wallet_integrity_alerts WHERE user_id = current_setting('s1t.client')::uuid;
    v_res := CASE WHEN COALESCE(v_a,false) OR COALESCE(v_b,false)
      THEN 'PASS — el saldo forjado queda marcado (saldo='||v_forjado||' sobre techo='||v_techo
           ||'; A='||COALESCE(v_a::text,'-')||' B='||COALESCE(v_b::text,'-')||')'
      ELSE 'FAIL — UN SALDO FORJADO DE '||v_forjado||' SOBRE UN TECHO DE '||v_techo||' NO SE DETECTA' END;
    RAISE EXCEPTION 'deshacer_t14';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'deshacer_t14' THEN
      v_res := 'REVISAR — '||SQLSTATE||' '||SQLERRM;
    END IF;
  END;
  PERFORM set_config('s1t.r14', COALESCE(v_res, 'REVISAR — sin resultado'), true);
END $t$;

-- T15 — EL DETECTOR POR CARTERA: CUANTAS CARTERAS LEVANTAN C Y C2
--
-- INFORMATIVA, y deliberadamente SIN CIFRA ESPERADA. La version anterior
-- decia "(se espera 1 y 1: el retiro de $1,500 del 2026-09-16...)", y eso
-- tiene dos problemas:
--   · Clava en una prueba una conclusion sobre un caso que sigue ABIERTO. El
--     retiro de $1,500 esta sin clasificar y pendiente de revision
--     independiente (ver la nota 1 de sql/759): esta prueba no es el sitio
--     donde se decide si es legitimo o no, y no debe sugerir que ya se decidio.
--   · Convierte un numero que depende de los datos en un valor "correcto". El
--     dia que un administrador rechace un retiro, o que alguien pida uno
--     nuevo, el recuento cambia sin que nada este mal, y el lector buscaria
--     un fallo donde solo hubo actividad normal.
-- Se reportan los numeros y se deja la interpretacion a quien revisa.
--
-- SE AÑADE LA COMPROBACION DEL NETEO DE REEMBOLSOS, que es lo que corrigio la
-- alerta C2: si hay carteras con retiros rechazados, esas carteras NO deben
-- aparecer en C2 solo por estar rechazados. Si el recuento de C2 coincide con
-- el de carteras con rechazos, es señal de que el neteo no esta funcionando y
-- C2 volvio a ser ruido permanente.
DO $t$
DECLARE v_c int; v_c2 int; v_rech int; v_c2_solo_rech int; v_reemb numeric;
BEGIN
  SELECT count(*) FILTER (WHERE alerta_c_mas_retiros_que_cargos),
         count(*) FILTER (WHERE alerta_c2_importe_descuadrado),
         count(*) FILTER (WHERE retiros_rechazados > 0),
         count(*) FILTER (WHERE retiros_rechazados > 0 AND alerta_c2_importe_descuadrado),
         COALESCE(sum(total_reembolsado), 0)
    INTO v_c, v_c2, v_rech, v_c2_solo_rech, v_reemb
  FROM public.v_wallet_integrity_alerts;

  PERFORM set_config('s1t.r15',
    'INFORMATIVO — carteras con mas retiros que cargos (C): '||v_c
    ||'; con importe descuadrado (C2): '||v_c2
    ||'; con algun retiro rechazado: '||v_rech
    ||' (de esas, '||v_c2_solo_rech||' levantan C2; reembolsado total $'||v_reemb||')'
    ||'. Son recuentos, no conclusiones: una cartera marcada pide revision manual.'
    ||CASE WHEN v_rech > 0 AND v_c2_solo_rech = v_rech
           THEN ' ATENCION: todas las carteras con rechazos levantan C2, que es el sintoma de que el neteo de reembolsos no esta surtiendo efecto (revisar el filtro de descripcion en sql/88 y en la vista).'
           ELSE '' END, true);
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('s1t.r15', 'REVISAR — '||SQLSTATE||' '||SQLERRM, true);
END $t$;

-- T15B — EL DETECTOR POR RETIRO SEÑALA *CUAL*
-- Es lo que la alerta C no puede hacer: C dice "a esta cartera le falta algun
-- cargo"; esta vista dice que retiro concreto. El emparejamiento es
-- heuristico (no hay enlace en el modelo), asi que tambien se comprueba que
-- no haya emparejamientos ambiguos.
DO $t$
DECLARE v_total int; v_sin int; v_ambiguos int; v_imp text;
BEGIN
  SELECT count(*), count(*) FILTER (WHERE sin_cargo_aparente),
         count(*) FILTER (WHERE coincidencias > 1)
    INTO v_total, v_sin, v_ambiguos
  FROM public.v_withdrawals_sin_cargo;
  SELECT string_agg(amount::text||' ('||status||')', ', ')
    INTO v_imp FROM public.v_withdrawals_sin_cargo WHERE sin_cargo_aparente;
  PERFORM set_config('s1t.r15b', CASE
    WHEN v_total = 0 THEN 'N/A — no hay retiros'
    WHEN v_sin = 0   THEN 'PASS — los '||v_total||' retiros tienen un cargo que empareja'
    ELSE 'INFORMATIVO — '||v_sin||' de '||v_total||' retiros sin cargo aparente: '||COALESCE(v_imp,'?')
         ||'; emparejamientos ambiguos: '||v_ambiguos
         ||'. HEURISTICO: "sin cargo aparente" NO significa fraudulento ni ilegitimo,'
         ||' significa que el emparejamiento automatico no encontro su cargo y hace falta'
         ||' mirarlo a mano. S1 NO toca ningun retiro.' END, true);
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('s1t.r15b', 'REVISAR — '||SQLSTATE||' '||SQLERRM, true);
END $t$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T16 — NINGUN DATO ECONOMICO CAMBIO
-- ═══════════════════════════════════════════════════════════════════════════
DO $t$
DECLARE f record; v_msg text := '';
BEGIN
  SELECT * INTO f FROM _s1t_foto;

  -- Carteras: recuento, las cuatro sumas y la huella, igual que 6.10a
  IF f.n_wallets <> (SELECT count(*) FROM public.wallets) THEN v_msg := v_msg||' n_wallets;'; END IF;
  IF f.sum_disp     IS DISTINCT FROM (SELECT COALESCE(sum(available_balance),0) FROM public.wallets) THEN v_msg := v_msg||' suma_disponible;'; END IF;
  IF f.sum_pend     IS DISTINCT FROM (SELECT COALESCE(sum(pending_balance),0)   FROM public.wallets) THEN v_msg := v_msg||' suma_pendiente;'; END IF;
  IF f.sum_ganado   IS DISTINCT FROM (SELECT COALESCE(sum(total_earned),0)      FROM public.wallets) THEN v_msg := v_msg||' suma_ganado;'; END IF;
  IF f.sum_disp_usd IS DISTINCT FROM (SELECT COALESCE(sum(available_balance_usd),0) FROM public.wallets) THEN v_msg := v_msg||' suma_disponible_usd;'; END IF;
  IF f.huella_w IS DISTINCT FROM (SELECT md5(string_agg(x,'|' ORDER BY x)) FROM (
       SELECT w.id::text||':'||w.available_balance||':'||w.pending_balance||':'
              ||COALESCE(w.total_earned::text,'-')||':'||COALESCE(w.available_balance_usd::text,'-') AS x
       FROM public.wallets w) s) THEN v_msg := v_msg||' huella_carteras;'; END IF;

  -- Movimientos: recuento, suma y huella con balance_after, igual que 6.10b
  IF f.n_movs <> (SELECT count(*) FROM public.wallet_transactions) THEN v_msg := v_msg||' n_movimientos;'; END IF;
  IF f.sum_movs IS DISTINCT FROM (SELECT COALESCE(sum(amount),0) FROM public.wallet_transactions) THEN v_msg := v_msg||' suma_movimientos;'; END IF;
  IF f.huella_t IS DISTINCT FROM (SELECT md5(string_agg(x,'|' ORDER BY x)) FROM (
       SELECT t.id::text||':'||t.type||':'||t.amount||':'||COALESCE(t.balance_after::text,'-') AS x
       FROM public.wallet_transactions t) s) THEN v_msg := v_msg||' huella_movimientos;'; END IF;

  -- Retiros: recuento, suma y huella con processed_at, igual que 6.10c
  IF f.n_ret <> (SELECT count(*) FROM public.withdrawals) THEN v_msg := v_msg||' n_retiros;'; END IF;
  IF f.sum_ret IS DISTINCT FROM (SELECT COALESCE(sum(amount),0) FROM public.withdrawals) THEN v_msg := v_msg||' suma_retiros;'; END IF;
  IF f.huella_r IS DISTINCT FROM (SELECT md5(string_agg(x,'|' ORDER BY x)) FROM (
       SELECT x.id::text||':'||x.amount||':'||x.status||':'||COALESCE(x.processed_at::text,'-') AS x
       FROM public.withdrawals x) s) THEN v_msg := v_msg||' huella_retiros;'; END IF;

  -- Notificaciones: lo unico de estas pruebas que podria llegar a una persona.
  IF f.n_notif <> (SELECT count(*) FROM public.notifications) THEN
    v_msg := v_msg||format(' notificaciones(%s -> %s: alguien recibiria un aviso de un retiro que nadie pidio);',
                           f.n_notif, (SELECT count(*) FROM public.notifications));
  END IF;

  PERFORM set_config('s1t.r16', CASE WHEN v_msg = ''
    THEN 'PASS — '||f.n_wallets||' carteras ($'||f.sum_disp||' disponible, $'||f.sum_pend||' pendiente, $'||f.sum_ganado||' ganado), '
         ||f.n_movs||' movimientos, '||f.n_ret||' retiros y '||f.n_notif||' notificaciones, intactos (recuentos, sumas y huellas)'
    ELSE 'FAIL — CAMBIO:'||v_msg END, true);
END $t$;

-- ═══════════════════════════════════════════════════════════════════════════
-- INFORME
-- ═══════════════════════════════════════════════════════════════════════════
SELECT * FROM (VALUES
  ('MODO',''                                                     , current_setting('s1t.modo',  true)),
  ('P5 ','las precondiciones 1.1-1.8 de sql/759 (aborta si fallan)', current_setting('s1t.r_p5', true)),
  ('P5b','escrituras por via indirecta o SQL dinamico'            , current_setting('s1t.r_p5b',true)),
  ('T17','las postcondiciones 6.1-6.9 de sql/759'                , current_setting('s1t.r17',  true)),
  ('T13C','la guarda NO es SECURITY DEFINER (estatico)'          , current_setting('s1t.r13c', true)),
  ('T0 ','rol anon: no escribe, no lee, la RPC lo rechaza'        , current_setting('s1t.r0',   true)),
  ('T1 ','cliente no puede modificar su saldo'                    , current_setting('s1t.r1',   true)),
  ('T2 ','proveedor no puede modificar su saldo'                  , current_setting('s1t.r2',   true)),
  ('T3 ','no se pueden insertar movimientos falsos'               , current_setting('s1t.r3',   true)),
  ('T4 ','no se pueden alterar retiros (UPDATE)'                  , current_setting('s1t.r4',   true)),
  ('T5 ','no se pueden fabricar retiros (INSERT)'                 , current_setting('s1t.r5',   true)),
  ('T6 ','el usuario sigue consultando sus datos'                 , current_setting('s1t.r6',   true)),
  ('T7 ','no lee la cartera de otro'                              , current_setting('s1t.r7',   true)),
  ('T7B','la vista de alertas no filtra carteras ajenas'          , current_setting('s1t.r7b',  true)),
  ('T8 ','save_bank_account sigue funcionando'                    , current_setting('s1t.r8',   true)),
  ('T9 ','request_withdrawal rechaza por saldo, no por permisos'  , current_setting('s1t.r9',   true)),
  ('T10','request_withdrawal sigue bloqueando grupos'             , current_setting('s1t.r10',  true)),
  ('T11','el admin no escribe directo pero sigue leyendo todo'    , current_setting('s1t.r11',  true)),
  ('T12','el backend sigue moviendo dinero'                       , current_setting('s1t.r12',  true)),
  ('T12B','una RPC real escribe en las 3 tablas guardadas'        , current_setting('s1t.r12b', true)),
  ('T13','la guarda aguanta aunque se reabra el GRANT'            , 'NO SE EJECUTA AQUI — vive en sql/761 (base aislada): reponer el GRANT y la politica no se hace contra produccion'),
  ('T13B','el permiso temporal de T13 quedo retirado'             , 'NO SE EJECUTA AQUI — vive en sql/761, junto con T13'),
  ('T14','el detector encuentra un saldo forjado'                 , current_setting('s1t.r14',  true)),
  ('T15','por cartera: mas retiros que cargos (preexistente)'     , current_setting('s1t.r15',  true)),
  ('T15B','por retiro: cual no tiene cargo (heuristico)'          , current_setting('s1t.r15b', true)),
  ('T16','ningun dato economico cambio'                           , current_setting('s1t.r16',  true))
) AS t(prueba, descripcion, resultado);

-- ═══════════════════════════════════════════════════════════════════════════
ROLLBACK;
-- ═══════════════════════════════════════════════════════════════════════════
-- Nada de lo anterior persiste: ni S1, ni los importes tocados en T12 y T14,
-- ni el retiro y el movimiento que creo T12B, ni su notificacion, ni la cuenta
-- bancaria de T8. Ningun permiso se concedio en ningun momento: eso se quedo
-- en sql/761.
--
-- T16 es la que lo comprueba, y lo comprueba ANTES de este ROLLBACK: si
-- apareciera un FAIL ahi, el ROLLBACK igual lo deshace todo, pero significa
-- que una de las pruebas escribio donde no debia y hay que corregir este
-- archivo antes de volver a ejecutarlo.
