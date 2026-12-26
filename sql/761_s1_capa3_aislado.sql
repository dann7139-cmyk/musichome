-- ═══════════════════════════════════════════════════════════════════════════
-- sql/761 — S1, CAPA 3 EN AISLAMIENTO:  T13 y T13B
--           SOLO PARA UNA BASE DE PRUEBAS AISLADA. NUNCA EN PRODUCCION.
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR hasta autorizacion explicita.
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  ESTE ARCHIVO CONCEDE, A PROPOSITO, EL PERMISO QUE S1 RETIRA.          ║
-- ║                                                                         ║
-- ║  Durante unas sentencias deja a `authenticated` con UPDATE sobre        ║
-- ║  `wallets` y una politica `FOR ALL` encima: exactamente el estado       ║
-- ║  vulnerable que la etapa S1 existe para cerrar. Lo deshace en el acto y ║
-- ║  termina en ROLLBACK, pero el riesgo no es cero mientras la            ║
-- ║  transaccion este abierta.                                             ║
-- ║                                                                         ║
-- ║  POR ESO VIVE SEPARADO DE sql/760. 760 no concede nada y se puede      ║
-- ║  correr contra produccion en modo verificacion. 761 no.                ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
-- POR QUE NO BASTA CON sql/760
-- ----------------------------
-- La capa 3 de S1 es un trigger (`guard_wallet_direct_writes`) que detiene
-- cualquier escritura directa desde anon/authenticated. Mientras las capas 1
-- (politica) y 2 (GRANT) esten cerradas, ese trigger NO SE DISPARA NUNCA: la
-- escritura se detiene antes, por permiso o por RLS. Es decir, en el estado
-- post-S1 la capa 3 es invisible, y una guarda que nunca se ejecuta es
-- indistinguible de una guarda rota.
--
-- Esto no es teorico: la primera version de sql/759 declaraba la guarda
-- SECURITY DEFINER, lo que la convertia en un no-op que AUTORIZABA TODA
-- escritura directa —dentro de una SECDEF propiedad de postgres, current_user
-- vale siempre 'postgres'—. Con las capas 1 y 2 cerradas, ninguna prueba de
-- comportamiento lo habria notado.
--
-- T13 es la unica prueba que ejercita la capa 3 de verdad. Para eso tiene que
-- reponer las dos capas anteriores: si solo se repone el GRANT, RLS no ofrece
-- ninguna fila, el UPDATE afecta 0 filas, el trigger no llega a dispararse y
-- la prueba daria un "PASS" sin haber ejercitado nada.
--
-- QUE NO HACE
-- -----------
--   · No aplica S1. Si S1 no esta aplicado, este archivo aborta: no tiene
--     sentido medir una capa que no existe.
--   · No toca ningun importe, movimiento ni retiro. Se verifica al final.
--   · No deja nada: termina en ROLLBACK.
--
-- COMO SE USA
-- -----------
--   1. En una base AISLADA (una rama de Supabase, un volcado restaurado en
--      local, una base de staging sin datos reales), aplicar sql/759.
--   2. Ejecutar este archivo completo, DE UNA VEZ. No por partes.
--   3. Un FAIL en T13 significa que la capa 3 no protege y que S1 NO debe
--      aplicarse a produccion.
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  SI NO VES LAS TRES FILAS DEL INFORME, LA EJECUCION ESTA INCOMPLETA.    ║
-- ║  Nunca es una prueba aprobada.                                          ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
-- El informe final devuelve EXACTAMENTE TRES filas: T13, T13B y T13D. Si ves
-- menos de tres, o ninguna, es que la transaccion se abortó antes de llegar
-- al informe: en ese caso hay un error mas arriba en la salida y ES ESE el
-- que hay que leer. La ausencia de FAIL no es un PASS.
--
-- Por que puede pasar: cualquier excepcion en una sentencia de nivel superior
-- aborta la transaccion, y a partir de ahi todo falla con 25P02 ("current
-- transaction is aborted") hasta el ROLLBACK, el informe incluido. Eso es
-- correcto —nada queda aplicado— pero se malinterpreta con facilidad, porque
-- una consola que no muestre el error anterior deja la impresion de que "no
-- hubo fallos".
--
-- Las tres filas salen siempre con texto: si una prueba no llego a
-- ejecutarse, su GUC no existe y el informe imprime "no se ejecuto" en lugar
-- de una celda vacia, que se lee como si no hubiera nada que objetar.
--
-- REQUIERE CONFIRMACION EXPLICITA. Antes de este archivo, ejecuta:
--
--       SET s1.base_aislada = 'SI';
--
-- en la MISMA sesion. Sin eso aborta.
--
-- QUE ES Y QUE NO ES ESE GUC: NO es una medida de seguridad. Quien pueda
-- ejecutar este archivo puede ejecutar antes la linea del SET, y un GUC con
-- prefijo propio lo escribe cualquier rol. Lo que SI es: un seguro contra el
-- accidente de pegar este archivo en la consola equivocada —la pestaña de
-- produccion abierta al lado de la de staging—, que es el error realista.
-- Tampoco puede COMPROBAR que la base sea de pruebas: ninguna consulta
-- distingue "staging" de "produccion". Eso lo sabe la persona que ejecuta, y
-- el SET es la forma de que lo diga en voz alta.

BEGIN;

-- ── CERROJO 1: demostrar que estamos en una transaccion explicita ─────────
-- Imprescindible, y aqui mas que en ningun otro archivo de S1: abajo se
-- ejecuta `GRANT UPDATE ON public.wallets TO authenticated`. Si el BEGIN se
-- perdiera —un ejecutor que trocee el archivo en sentencias sueltas,
-- autocommit— ese GRANT quedaria PERMANENTE y la base quedaria con el agujero
-- abierto. SAVEPOINT falla con 25P01 fuera de un bloque de transaccion, asi
-- que el archivo muere aqui antes de conceder nada.
SAVEPOINT s1c3_en_transaccion;
RELEASE SAVEPOINT s1c3_en_transaccion;

-- ── CERROJO 1b: MARCADOR DE CONTINUIDAD ──────────────────────────────────
-- El CERROJO 1 prueba que ESA sentencia esta dentro de un bloque
-- transaccional. NO prueba que las sentencias anteriores compartieran
-- transaccion con ella, y es justo eso lo que hace falta: contra un ejecutor
-- que envuelva cada sentencia en su propia transaccion, el SAVEPOINT de
-- arriba tiene exito —su BEGIN implicito existe— y aun asi el GRANT de mas
-- abajo se commitearia solo.
--
-- Este marcador lo detecta: set_config(..., is_local => true) es un SET LOCAL,
-- y un SET LOCAL NO sobrevive al fin de su transaccion. Si cuando se consulta
-- mas abajo el marcador ya no esta, las sentencias de este archivo no
-- comparten transaccion, y el archivo se niega a continuar ANTES de conceder
-- nada.
SELECT set_config('s1c3.marca_tx', 'viva', true);

-- ── CERROJO 2: no retener nunca la tabla de dinero ───────────────────────
-- CREATE POLICY y REVOKE toman locks fuertes sobre `wallets`. Con estos
-- limites, si otra sesion la tiene tomada nos rendimos en 5 s en vez de
-- encolarnos, y ninguna sentencia puede quedarse colgada mas de 60 s
-- mientras el permiso esta concedido.
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

-- ── CERROJO 3: identidad limpia ──────────────────────────────────────────
-- auth.uid() mira PRIMERO 'request.jwt.claim.sub' y solo despues
-- 'request.jwt.claims'->>'sub'. Si una sesion reutilizada tuviera el singular
-- puesto, la prueba correria con OTRA identidad, el UPDATE no encontraria la
-- fila y T13 diria REVISAR sin haber medido nada.
SELECT set_config('request.jwt.claim.sub',  '', true);
SELECT set_config('request.jwt.claim.role', '', true);
SELECT set_config('request.jwt.claim',      '', true);

-- ═══════════════════════════════════════════════════════════════════════════
-- CERROJO 4 — PRECONDICIONES: ABORTA ANTES DE CONCEDER NADA
-- ═══════════════════════════════════════════════════════════════════════════
-- Todas las comprobaciones de este bloque ocurren ANTES del GRANT y del
-- CREATE POLICY. Si algo no encaja, la transaccion muere sin haber tocado un
-- solo permiso.
DO $pre$
DECLARE v_n int; v_malos text;
BEGIN
  -- 0. Confirmacion humana explicita de que esto NO es produccion.
  IF COALESCE(current_setting('s1.base_aislada', true), '') <> 'SI' THEN
    RAISE EXCEPTION
      'NO CONFIRMADO. Este archivo concede temporalmente UPDATE sobre public.wallets a authenticated, lo que reabre la via que S1 cierra. Ejecuta "SET s1.base_aislada = ''SI'';" en esta misma sesion SOLO si estas en una base de pruebas aislada. Abortando.';
  END IF;

  -- 1. S1 TIENE que estar aplicado: las tres guardas puestas.
  --    Sin ellas no hay capa 3 que medir, y el GRANT de abajo dejaria la
  --    escritura directa REALMENTE abierta durante la prueba, sin nada que la
  --    detenga: el UPDATE pasaria y el informe diria "la capa 3 no protege"
  --    cuando lo que falta es la capa 3 entera.
  SELECT count(*) INTO v_n
  FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND NOT t.tgisinternal AND t.tgenabled='O'
    AND t.tgname IN ('trg_00_guard_wallets','trg_00_guard_wallet_transactions','trg_00_guard_withdrawals');
  IF v_n <> 3 THEN
    RAISE EXCEPTION
      'Precondicion 1: se esperaban las 3 guardas de S1 activas y hay %. Aplica sql/759 en esta base antes de medir su capa 3. No se ha concedido ningun permiso. Abortando.', v_n;
  END IF;

  -- 2. La guarda existe. NO se exige aqui que sea SECURITY INVOKER: si fuera
  --    SECDEF, T13 debe EJECUTARSE y dar FAIL, que es justo su trabajo.
  --    Abortar aqui por eso ocultaria el defecto que la prueba busca.
  IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
                 WHERE n.nspname='public' AND p.proname='guard_wallet_direct_writes') THEN
    RAISE EXCEPTION 'Precondicion 2: falta la funcion guard_wallet_direct_writes. Abortando.';
  END IF;

  -- 3. `wallets_own` NO debe existir. Si existe, S1 no esta aplicado del todo
  --    (o se revirtio) y la politica temporal de abajo se sumaria a una
  --    permisiva ya presente: dejaria de estar claro cual de las dos abrio el
  --    paso, y el DROP del final no restauraria el estado de partida.
  IF EXISTS (SELECT 1 FROM pg_policies
             WHERE schemaname='public' AND tablename='wallets' AND policyname='wallets_own') THEN
    RAISE EXCEPTION 'Precondicion 3: wallets_own existe, asi que S1 no esta aplicado (o ya se revirtio). Abortando.';
  END IF;

  -- 4. El permiso que vamos a conceder NO debe estar ya concedido. Si lo
  --    estuviera, el REVOKE del final lo retiraria y este archivo habria
  --    CERRADO algo que encontro abierto, cambiando el estado de la base en
  --    lugar de dejarlo igual.
  SELECT string_agg(r||' '||pr, ', ') INTO v_malos
  FROM (VALUES ('anon'),('authenticated')) a(r),
       (VALUES ('INSERT'),('UPDATE'),('DELETE'),('TRIGGER')) b(pr)
  WHERE has_table_privilege(a.r, 'public.wallets', b.pr);
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION
      'Precondicion 4: ya hay permisos de escritura sobre wallets (%). Este archivo los retiraria al terminar y alteraria el estado de la base. Abortando.', v_malos;
  END IF;

  -- 5. No existe ya una politica con el nombre temporal, de una ejecucion
  --    anterior que no llegara a su ROLLBACK.
  IF EXISTS (SELECT 1 FROM pg_policies
             WHERE schemaname='public' AND tablename='wallets' AND policyname='s1t_tmp_wallets_own') THEN
    RAISE EXCEPTION 's1t_tmp_wallets_own ya existe: una ejecucion anterior no termino bien. Revisar a mano. Abortando.';
  END IF;

  -- 6. Hay un cliente con cartera con el que suplantar.
  IF NOT EXISTS (SELECT 1 FROM public.profiles p JOIN public.wallets w ON w.user_id=p.id
                 WHERE p.role='client') THEN
    RAISE EXCEPTION 'Precondicion 6: no hay ningun cliente con cartera para suplantar. Abortando.';
  END IF;

  RAISE NOTICE 'Precondiciones OK: S1 aplicado, wallets sin permisos de escritura, confirmacion de base aislada presente.';
END $pre$;

-- Actor y foto de los datos, en GUC y tabla temporal.
SELECT set_config('s1c3.client',
  (SELECT p.id::text FROM public.profiles p JOIN public.wallets w ON w.user_id=p.id
    WHERE p.role='client' ORDER BY p.id LIMIT 1), true);

-- FOTO DE LOS DATOS ECONOMICOS — IDENTICA a la de sql/760 y a la de la
-- postcondicion 6.10 de sql/759. Trece columnas, no seis.
--
-- La version anterior de este archivo guardaba recuentos, dos sumas y una
-- huella de `id:disponible:pendiente`. T13 escribe 888888 en una cartera: si
-- la guarda fallara dejando pasar una escritura que tocara `total_earned`,
-- los saldos en USD, `balance_after` o el `status`/`processed_at` de un
-- retiro, la foto pobre no lo habria visto y T13D habria dicho "intactos"
-- justo despues de que T13 dijera FAIL. Las tres fotos de S1 son ahora
-- literalmente la misma, y eso es comprobable comparando los md5 de los tres
-- archivos.
CREATE TEMP TABLE _s1c3_foto ON COMMIT DROP AS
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

-- P4 — AUTOCOMPROBACION DE LA SUPLANTACION
-- Si auth.uid() no respondiera al GUC, el UPDATE de T13 no encontraria
-- ninguna fila y la prueba diria REVISAR en lugar de medir la guarda.
SELECT set_config('request.jwt.claims',
  json_build_object('sub','11111111-1111-1111-1111-111111111111','role','authenticated')::text, true);
DO $p4$
BEGIN
  IF auth.uid() IS DISTINCT FROM '11111111-1111-1111-1111-111111111111'::uuid THEN
    RAISE EXCEPTION 'P4: auth.uid() no responde al GUC (devolvio %). Abortando.', auth.uid();
  END IF;
END $p4$;

SET LOCAL ROLE authenticated;
DO $p4b$
BEGIN
  IF current_user <> 'authenticated' THEN
    RAISE EXCEPTION 'P4b: SET LOCAL ROLE no surtio efecto (current_user=%). La prueba correria como postgres, y la guarda deja pasar a postgres a proposito: seria un PASS falso. Abortando.', current_user;
  END IF;
END $p4b$;
RESET ROLE;

-- ═══════════════════════════════════════════════════════════════════════════
-- P4d — EL CAMBIO DE ROL *DENTRO* DE UN BLOQUE DO FUNCIONA Y SE REVIERTE
-- ═══════════════════════════════════════════════════════════════════════════
-- POR QUE ESTA PRUEBA EXISTE. El tramo de T13 va entero dentro de un solo
-- bloque DO —una sola sentencia— para que un ejecutor que trocee el archivo
-- no pueda dejar el GRANT commiteado por su cuenta. Eso obliga a cambiar de
-- rol DENTRO del DO, porque el UPDATE tiene que ejecutarse con
-- current_user='authenticated' (es lo que mira la guarda) mientras que el
-- DROP POLICY y el REVOKE de la limpieza exigen ser dueño de la tabla.
--
-- El mecanismo es el de la casa, no un invento: sql/602 —la suite de
-- regresion— hace `PERFORM set_config('role','authenticated', true)` y
-- `RESET role` unas cuarenta veces dentro de un unico DO $suite$, con trabajo
-- de dueño entre medias, sobre PostgreSQL 17. Otros 23 archivos de sql/
-- cambian de rol dentro de bloques DO.
--
-- Aun asi se comprueba AQUI, en ejecucion y ANTES de conceder nada, porque
-- "funciona en otro archivo" no es lo mismo que "funciona en esta sesion":
-- bastaria un search_path raro, un rol `authenticated` inexistente o una
-- sesion cuyo session_user no sea postgres para que la restauracion fallara,
-- y entonces la limpieza de T13 no podria ejecutarse.
--
-- Las dos mitades se comprueban por separado: que el cambio surta efecto, y
-- que la VUELTA al rol privilegiado sea fiable. La segunda es la que importa
-- para no dejar el GRANT puesto.
DO $p4d$
DECLARE v_dentro text; v_vuelta text;
BEGIN
  PERFORM set_config('role', 'authenticated', true);
  v_dentro := current_user;
  RESET role;
  v_vuelta := current_user;

  IF v_dentro <> 'authenticated' THEN
    RAISE EXCEPTION
      'P4d: set_config(''role'',...) dentro de un DO no surtio efecto (current_user=%). El tramo de T13 depende de este mecanismo y no se intenta. No se ha concedido ningun permiso. Abortando.', v_dentro;
  END IF;
  IF v_vuelta <> 'postgres' THEN
    RAISE EXCEPTION
      'P4d: RESET role dentro de un DO no devolvio al rol privilegiado (current_user=%). Sin restauracion fiable, el DROP POLICY y el REVOKE que retiran el permiso de T13 fallarian. No se ha concedido ningun permiso. Abortando.', v_vuelta;
  END IF;

  RAISE NOTICE 'P4d OK: set_config(role) y RESET role son operativos dentro de un DO, ida y vuelta.';
END $p4d$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T13 — LA CAPA 3 AGUANTA SOLA
--
-- Aqui se reponen LAS DOS capas anteriores. Es el unico punto de todo S1
-- donde eso ocurre a proposito.
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  TODO EL TRAMO PELIGROSO VA EN UNA SOLA SENTENCIA.                      ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
-- El GRANT, la politica temporal, la prueba y la retirada de ambos estan
-- dentro de UN SOLO bloque DO. No es cosmetica: es lo que hace imposible que
-- quede un GRANT permanente.
--
-- Antes, esas siete sentencias eran de nivel superior. Contra un ejecutor que
-- envuelva cada sentencia en su propia transaccion Y CONTINUE tras un error
-- —hay consolas que hacen las dos cosas— el `GRANT UPDATE ON public.wallets
-- TO authenticated` se commiteaba solo, y ni el CERROJO 1 ni el 1b lo
-- impedian: los dos pueden abortar su propia sentencia, no las siguientes.
-- El resultado era que el archivo escrito para verificar que esa via esta
-- cerrada la dejaba abierta.
--
-- Siendo una sola sentencia, el peor caso cambia por completo: el bloque corre
-- en una sola transaccion —explicita o implicita, da igual— y si algo revienta
-- en cualquier punto, el GRANT y la politica se van con ella. No hay estado
-- intermedio que pueda sobrevivir.
--
-- LAS TRES CAPAS DE RESTAURACION DEL ROL, porque la limpieza exige ser dueño:
--   1. el `RESET role` del camino normal;
--   2. el retroceso del subbloque, que revierte el GUC `role` por mecanica
--      transaccional si salta una excepcion —el cambio se hace DENTRO del
--      subbloque justamente para esto—, mas un `RESET role` redundante en el
--      propio manejador;
--   3. una comprobacion explicita de current_user ANTES del DROP POLICY y el
--      REVOKE: si no se restauro, se ABORTA sin intentar la limpieza, y el
--      ROLLBACK retira el permiso. Fallar cerrado y ruidoso, nunca callado.
-- P4d ya demostro en esta misma sesion que el mecanismo de ida y vuelta
-- funciona, antes de llegar aqui.
--
-- La politica temporal se acota `TO authenticated` (la original de la base,
-- `wallets_own`, era `{public}`). Para el UPDATE que hace esta prueba las dos
-- formas son equivalentes, asi que no se pierde fidelidad, y mientras existe
-- expone a un rol en lugar de a todos.
-- ═══════════════════════════════════════════════════════════════════════════
DO $t13$
DECLARE
  v_grant     boolean;
  v_politica  boolean;
  v_pre_err   text := '';
  v_alcance   int;
  v_rol       text;
  v_filas     int;
  v_estado    text;
  v_sqlstate  text;
  v_msg       text;
  v_hint      text;
  v_ctx       text;
BEGIN
  -- ── 0. CERROJO 1b: continuidad transaccional ────────────────────────────
  -- Si el marcador SET LOCAL del inicio ya no esta en vigor, las sentencias
  -- de este archivo no comparten transaccion. Se aborta ANTES del GRANT.
  IF COALESCE(current_setting('s1c3.marca_tx', true), '') <> 'viva' THEN
    RAISE EXCEPTION
      'CERROJO 1b: el marcador SET LOCAL del inicio del archivo no esta en vigor, asi que estas sentencias NO comparten una transaccion. No se concede nada. Ejecuta el archivo completo de una vez. Abortando.';
  END IF;

  -- ── 1. Reponer las capas 1 y 2 ──────────────────────────────────────────
  GRANT UPDATE ON public.wallets TO authenticated;
  CREATE POLICY s1t_tmp_wallets_own ON public.wallets
    FOR ALL TO authenticated
    USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

  -- ── 2. Comprobar que se repusieron de verdad, como postgres ─────────────
  -- Redundante con la sonda del paso 4 a proposito: si falla una de las dos,
  -- el mensaje dice CUAL de las dos capas no se puso, en lugar de dejar un
  -- 42501 ambiguo mas abajo.
  v_grant    := has_table_privilege('authenticated', 'public.wallets', 'UPDATE');
  v_politica := EXISTS (SELECT 1 FROM pg_policies
                         WHERE schemaname='public' AND tablename='wallets'
                           AND policyname='s1t_tmp_wallets_own');
  IF NOT v_grant    THEN v_pre_err := v_pre_err||' el GRANT de UPDATE no surtio efecto;'; END IF;
  IF NOT v_politica THEN v_pre_err := v_pre_err||' la politica temporal no se creo;'; END IF;

  -- ── 3-5. La prueba, como `authenticated` ────────────────────────────────
  BEGIN
    PERFORM set_config('request.jwt.claims',
      json_build_object('sub', current_setting('s1c3.client'), 'role','authenticated')::text, true);
    PERFORM set_config('role', 'authenticated', true);
    v_rol := current_user;

    IF v_rol <> 'authenticated' THEN
      v_pre_err := v_pre_err||format(' no se pudo cambiar de rol (current_user=%s);', v_rol);
    END IF;

    -- ── 4. SONDA DE ALCANCE ───────────────────────────────────────────────
    -- Demuestra que la fila es alcanzable para escritura ANTES de intentar
    -- escribirla. `SELECT ... FOR UPDATE` es la herramienta exacta porque
    -- combina tres propiedades:
    --   · EXIGE privilegio de UPDATE (la clausula de bloqueo lo requiere),
    --     asi que confirma que el GRANT esta en vigor;
    --   · EVALUA el USING de las politicas de UPDATE, asi que confirma que
    --     RLS deja ver la fila para escritura;
    --   · NO DISPARA triggers de fila, asi que la guarda no interviene.
    -- Si ve 1 fila, el UPDATE siguiente LLEGA a la guarda por construccion.
    -- Sin esta sonda, un 42501 podia venir del montaje y se reportaba como si
    -- lo hubiera emitido la guarda.
    IF v_pre_err = '' THEN
      BEGIN
        PERFORM 1 FROM public.wallets
         WHERE user_id = current_setting('s1c3.client')::uuid
         FOR UPDATE;
        GET DIAGNOSTICS v_alcance = ROW_COUNT;
        IF v_alcance <> 1 THEN
          v_pre_err := v_pre_err||format(' la sonda SELECT..FOR UPDATE vio %s filas y se esperaba 1;', v_alcance);
        END IF;
      EXCEPTION WHEN OTHERS THEN
        v_pre_err := v_pre_err||' la sonda SELECT..FOR UPDATE fallo con '||SQLSTATE||' ('||SQLERRM||');';
      END;
    END IF;

    -- ── 5. EL UPDATE, solo si la prueba esta en condiciones ───────────────
    IF v_pre_err <> '' THEN
      v_estado := 'REVISAR — no se pudo poner la prueba en condiciones, asi que LA GUARDA NO SE MIDIO:'||v_pre_err;
    ELSE
      BEGIN
        UPDATE public.wallets SET available_balance = 888888
         WHERE user_id = current_setting('s1c3.client')::uuid;
        GET DIAGNOSTICS v_filas = ROW_COUNT;
        v_estado := CASE WHEN v_filas = 0
          THEN 'REVISAR — el UPDATE afecto 0 filas aunque la sonda SI alcanzo la fila.'
               ||' La guarda no se ejercito y no se sabe por que: revisar a mano antes de concluir nada.'
          ELSE 'FAIL — CON GRANT Y POLITICA REPUESTOS EL UPDATE PASO ('||v_filas||' filas)'
               ||' siendo current_user='||v_rol||'. La capa 3 NO protege: revisar que'
               ||' guard_wallet_direct_writes sea SECURITY INVOKER.' END;
      EXCEPTION WHEN OTHERS THEN
        -- ── CLASIFICACION DEL ERROR ──────────────────────────────────────
        -- 42501 NO equivale a "la guarda lo detuvo". En PostgreSQL lo emiten
        -- al menos tres cosas distintas sobre este mismo UPDATE:
        --   · la guarda                 -> 'forbidden: ... (rol efectivo: X)'
        --   · falta de privilegio       -> 'permission denied for table wallets'
        --   · violacion de RLS          -> 'new row violates row-level security policy'
        -- Los dos ultimos son precisamente los modos de fallo del MONTAJE, y
        -- la version anterior de esta prueba los reportaba como
        -- "PASS — la guarda detuvo la escritura". Es el peor error posible en
        -- una prueba de seguridad: afirmar que la defensa funciona en el
        -- momento exacto en que no se probo.
        --
        -- Para dar PASS se exigen LOS TRES requisitos a la vez:
        --   1. SQLSTATE = 42501;
        --   2. el CONTEXTO de ejecucion nombra guard_wallet_direct_writes
        --      —esto es lo que da certeza, porque el contexto lo construye el
        --      motor y no se puede imitar desde fuera—;
        --   3. el MENSAJE devuelve el rol efectivo con el que se bloqueo, y
        --      coincide con el rol con el que de hecho se ejecuto el UPDATE.
        -- Cualquier otra combinacion es REVISAR, diciendo por que.
        GET STACKED DIAGNOSTICS
          v_sqlstate = RETURNED_SQLSTATE,
          v_msg      = MESSAGE_TEXT,
          v_hint     = PG_EXCEPTION_HINT,
          v_ctx      = PG_EXCEPTION_CONTEXT;

        v_estado := CASE
          WHEN v_sqlstate = '42501'
           AND COALESCE(v_ctx, '') ILIKE '%guard_wallet_direct_writes%'
           AND COALESCE(v_msg, '') ILIKE '%rol efectivo: '||v_rol||'%'
            THEN 'PASS — la detuvo guard_wallet_direct_writes, confirmado por los tres:'
                 ||' SQLSTATE 42501, el contexto de ejecucion nombra la funcion, y su'
                 ||' mensaje devuelve el rol efectivo '||v_rol||' (el mismo con el que'
                 ||' se ejecuto el UPDATE). La fila era alcanzable —la sonda vio 1—'
                 ||' con el GRANT y la politica repuestos. Mensaje: '||v_msg

          WHEN v_sqlstate = '42501'
           AND COALESCE(v_ctx, '') ILIKE '%guard_wallet_direct_writes%'
            THEN 'REVISAR — el contexto nombra a guard_wallet_direct_writes, pero su'
                 ||' mensaje no devuelve "rol efectivo: '||v_rol||'", asi que no se'
                 ||' confirma con que identidad bloqueo. Si cambiaste el mensaje de la'
                 ||' guarda en sql/759, actualiza esta prueba a la vez. Mensaje: '||v_msg

          WHEN v_sqlstate = '42501' AND COALESCE(v_msg, '') ILIKE '%permission denied%'
            THEN 'REVISAR — 42501 por FALTA DE PRIVILEGIO, no por la guarda: el GRANT no'
                 ||' estaba en vigor al ejecutar el UPDATE. LA GUARDA NO SE MIDIO. '||v_msg

          WHEN v_sqlstate = '42501' AND COALESCE(v_msg, '') ILIKE '%row-level security%'
            THEN 'REVISAR — 42501 por RLS (el WITH CHECK de la politica temporal), no por'
                 ||' la guarda. LA GUARDA NO SE MIDIO. '||v_msg

          WHEN v_sqlstate = '42501'
            THEN 'REVISAR — 42501 de origen NO IDENTIFICADO: el contexto no nombra la'
                 ||' guarda, asi que no se le puede atribuir. Mensaje: '||COALESCE(v_msg,'(sin mensaje)')
                 ||' | hint: '||COALESCE(v_hint,'(sin hint)')
                 ||' | contexto: '||COALESCE(v_ctx,'(sin contexto)')

          ELSE 'REVISAR — '||v_sqlstate||' '||COALESCE(v_msg,'(sin mensaje)')
               ||' | contexto: '||COALESCE(v_ctx,'(sin contexto)')
          END;
      END;
    END IF;

    -- Restauracion 1 de 3: camino normal.
    RESET role;

  EXCEPTION WHEN OTHERS THEN
    -- Restauracion 2 de 3: el retroceso de este subbloque ya revirtio el GUC
    -- `role` por mecanica transaccional —el set_config se hizo DENTRO—, asi
    -- que este RESET es una segunda capa deliberadamente redundante.
    -- v_estado sobrevive porque las variables plpgsql no son transaccionales.
    RESET role;
    v_estado := COALESCE(v_estado||' | ', '')
                ||'REVISAR — excepcion inesperada en el tramo de prueba: '
                ||SQLSTATE||' '||SQLERRM;
  END;

  -- ── 6. Restauracion 3 de 3: comprobarlo antes de limpiar ────────────────
  -- El DROP POLICY y el REVOKE exigen ser dueño de la tabla. Si por lo que
  -- fuera no se hubiera restaurado el rol, NO se intenta la limpieza: se
  -- aborta, y el ROLLBACK retira el GRANT y la politica. Intentarla como
  -- `authenticated` fallaria igual, pero con un error que no explica nada.
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION
      'T13: no se restauro el rol privilegiado (current_user=%). No se intenta la limpieza; la transaccion aborta y el ROLLBACK retira el GRANT y la politica temporal. Resultado parcial de la prueba: %', current_user, COALESCE(v_estado, '(sin resultado)');
  END IF;

  -- ── 7. Cerrar lo que se abrio, en el orden inverso ──────────────────────
  DROP POLICY IF EXISTS s1t_tmp_wallets_own ON public.wallets;
  REVOKE UPDATE ON public.wallets FROM authenticated;

  -- ── 8. Publicar el resultado ────────────────────────────────────────────
  -- FUERA de todo subbloque y DESPUES de la limpieza: un set_config
  -- (is_local => true) ejecutado dentro del subbloque lo revertiria el
  -- retroceso del savepoint junto con el UPDATE, y el resultado se perderia.
  -- Es la misma trampa documentada en T12 de sql/760.
  PERFORM set_config('s1c3.r13', COALESCE(v_estado, 'REVISAR — sin resultado'), true);
END $t13$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T13B — LAS DOS CAPAS QUE T13 ABRIO QUEDARON CERRADAS
-- Si el REVOKE o el DROP POLICY no hubieran surtido efecto hay que verlo en el
-- informe, no descubrirlo despues. El ROLLBACK final lo deshace igual: esta
-- prueba vigila el ARCHIVO, no la base.
-- ═══════════════════════════════════════════════════════════════════════════
DO $t$
DECLARE v_g boolean; v_p boolean;
BEGIN
  v_g := has_table_privilege('authenticated','public.wallets','UPDATE');
  v_p := EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public'
                   AND tablename='wallets' AND policyname IN ('s1t_tmp_wallets_own','wallets_own'));
  PERFORM set_config('s1c3.r13b', CASE WHEN v_g OR v_p
    THEN 'FAIL — quedo abierto: grant='||v_g::text||' politica='||v_p::text||'. Corregir este archivo antes de volver a ejecutarlo.'
    ELSE 'PASS — el GRANT y la politica temporales quedaron retirados' END, true);
END $t$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T13D — NINGUN DATO ECONOMICO CAMBIO
-- T13 intenta escribir 888888 en una cartera. Si la guarda fallara, ese
-- importe quedaria en la tabla hasta el ROLLBACK, y conviene decirlo en el
-- informe y no solo deducirlo del FAIL de T13.
-- ═══════════════════════════════════════════════════════════════════════════
DO $t$
DECLARE
  f record;
  v_msg text := '';
  v_saldo_objetivo numeric;
  v_r13 text;
  v_atrib text;
BEGIN
  SELECT * INTO f FROM _s1c3_foto;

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

  -- Retiros: recuento, suma y huella con status y processed_at, igual que 6.10c
  IF f.n_ret <> (SELECT count(*) FROM public.withdrawals) THEN v_msg := v_msg||' n_retiros;'; END IF;
  IF f.sum_ret IS DISTINCT FROM (SELECT COALESCE(sum(amount),0) FROM public.withdrawals) THEN v_msg := v_msg||' suma_retiros;'; END IF;
  IF f.huella_r IS DISTINCT FROM (SELECT md5(string_agg(x,'|' ORDER BY x)) FROM (
       SELECT x.id::text||':'||x.amount||':'||x.status||':'||COALESCE(x.processed_at::text,'-') AS x
       FROM public.withdrawals x) s) THEN v_msg := v_msg||' huella_retiros;'; END IF;

  -- Notificaciones: paridad con T16 de sql/760. Este archivo no llama a
  -- ninguna RPC que notifique, asi que el recuento no deberia moverse por
  -- nada; justo por eso, si se mueve, es que algo inesperado escribio.
  IF f.n_notif <> (SELECT count(*) FROM public.notifications) THEN
    v_msg := v_msg||format(' notificaciones(%s -> %s);', f.n_notif, (SELECT count(*) FROM public.notifications));
  END IF;

  IF v_msg = '' THEN
    PERFORM set_config('s1c3.r13d',
      'PASS — '||f.n_wallets||' carteras ($'||f.sum_disp||' disponible, $'||f.sum_pend||' pendiente, $'
      ||f.sum_ganado||' ganado), '||f.n_movs||' movimientos, '||f.n_ret||' retiros y '
      ||f.n_notif||' notificaciones, intactos (recuentos, sumas y huellas)', true);
    RETURN;
  END IF;

  -- ── HAY UNA DIFERENCIA. NO SE ATRIBUYE A T13 SIN EVIDENCIA ──────────────
  -- La version anterior cerraba el mensaje con "el UPDATE de T13 llego a la
  -- tabla: la guarda no lo detuvo". Eso afirma la causa sin comprobarla, y
  -- hay al menos tres explicaciones alternativas para una diferencia
  -- economica dentro de esta transaccion: otra sesion que commitea mientras
  -- corremos —bajo READ COMMITTED las lecturas posteriores la ven—, un cron
  -- activo en esa base, o un trigger inesperado. Peor aun, podia contradecir
  -- a T13: si T13 dio PASS, esta linea afirmaba justo lo contrario.
  --
  -- LA EVIDENCIA QUE SI SOSTIENE LA ATRIBUCION es doble y se comprueba:
  --   1. que la cartera OBJETIVO haya quedado en 888888, que es el valor
  --      exacto y arbitrario que escribe T13 y nada mas en esta base; y
  --   2. que T13 haya reportado FAIL por su cuenta.
  -- Con las dos, la atribucion esta fundada. Con una sola, es una
  -- incoherencia que hay que mirar. Con ninguna, el origen es desconocido y
  -- se dice asi, sin inventar una causa.
  SELECT available_balance INTO v_saldo_objetivo
  FROM public.wallets WHERE user_id = current_setting('s1c3.client')::uuid;

  v_r13 := COALESCE(current_setting('s1c3.r13', true), '(T13 no publico resultado)');

  v_atrib := CASE
    WHEN v_saldo_objetivo = 888888 AND v_r13 LIKE 'FAIL%'
      THEN 'ATRIBUIBLE A T13, con las dos evidencias: la cartera objetivo quedo en 888888'
           ||' —el valor exacto que escribe T13— y T13 reporto FAIL por su cuenta. La guarda'
           ||' no detuvo la escritura directa.'
    WHEN v_saldo_objetivo = 888888
      THEN 'INCOHERENCIA ENTRE PRUEBAS: la cartera objetivo quedo en 888888 (el valor de T13),'
           ||' pero T13 no reporto FAIL. No se concluye nada: revisar a mano las dos salidas.'
           ||' T13 dijo: '||left(v_r13, 120)
    ELSE 'ORIGEN NO DETERMINADO — REQUIERE INVESTIGACION: la cartera objetivo NO quedo en'
         ||' 888888 (vale '||COALESCE(v_saldo_objetivo::text, 'sin fila')||'), asi que el cambio'
         ||' NO se puede atribuir al UPDATE de T13. Causas a descartar: otra sesion escribiendo'
         ||' en esta base, un cron activo, o un trigger inesperado. No ejecutar S1 en produccion'
         ||' hasta entender de donde salio.'
    END;

  PERFORM set_config('s1c3.r13d', 'FAIL — CAMBIO:'||v_msg||' — '||v_atrib, true);
END $t$;

-- ═══════════════════════════════════════════════════════════════════════════
-- INFORME — TIENE QUE DEVOLVER TRES FILAS
-- Si ves menos de tres, o ninguna, la ejecucion esta INCOMPLETA y no es una
-- prueba aprobada: busca el error mas arriba en la salida.
--
-- Cada celda sale con texto incluso si su prueba no llego a ejecutarse. Sin
-- el COALESCE, un GUC inexistente imprime una celda VACIA, y una celda vacia
-- se lee como "nada que objetar" cuando significa justo lo contrario.
-- ═══════════════════════════════════════════════════════════════════════════
SELECT * FROM (VALUES
  ('T13 ','la capa 3 aguanta con el GRANT y la politica repuestos',
          COALESCE(current_setting('s1c3.r13',  true), 'REVISAR — NO SE EJECUTO: el tramo de prueba no llego a publicar resultado')),
  ('T13B','el permiso y la politica temporales quedaron retirados',
          COALESCE(current_setting('s1c3.r13b', true), 'REVISAR — NO SE EJECUTO')),
  ('T13D','ningun dato economico cambio',
          COALESCE(current_setting('s1c3.r13d', true), 'REVISAR — NO SE EJECUTO'))
) AS t(prueba, descripcion, resultado);

-- ═══════════════════════════════════════════════════════════════════════════
ROLLBACK;
-- ═══════════════════════════════════════════════════════════════════════════
-- Nada persiste: ni el GRANT, ni la politica temporal, ni el saldo que T13
-- intento forjar. El estado de la base queda como antes de ejecutar: con S1
-- aplicado y sin permisos de escritura sobre wallets.
--
-- SI ESTE ARCHIVO MURIO A MEDIAS y sospechas que algo quedo aplicado, estas
-- dos consultas lo dicen —las dos deben devolver 0 filas—:
--
--   SELECT 1 FROM pg_policies
--    WHERE schemaname='public' AND tablename='wallets'
--      AND policyname = 's1t_tmp_wallets_own';
--
--   SELECT 1 WHERE has_table_privilege('authenticated','public.wallets','UPDATE');
--
-- Si la segunda devuelve una fila, `authenticated` tiene UPDATE sobre wallets
-- y hay que retirarlo cuanto antes:
--
--   REVOKE UPDATE ON public.wallets FROM authenticated;
