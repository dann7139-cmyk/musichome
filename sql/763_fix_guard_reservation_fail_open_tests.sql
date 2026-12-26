-- ===========================================================================
-- sql/763 - PRUEBAS DEL FAIL-OPEN DE guard_reservation_columns()
--           Autorrevertible: termina en ROLLBACK y NO deja nada.
-- ===========================================================================
--
-- EN REVISION - NO EJECUTAR hasta autorizacion explicita.
--
-- DONDE EJECUTARLO: EXCLUSIVAMENTE EN UNA BASE AISLADA
-- ----------------------------------------------------
-- No es una preferencia: es un requisito que el archivo HACE CUMPLIR POR SI
-- MISMO, sin depender de que nadie recuerde concatenar gate.sql.
--
--   P00 - IDENTIDAD DEL CLUSTER. Compara el system_identifier vivo contra el
--         que la propia base guarda en s1_control.identidad, y lo rechaza
--         expresamente si coincide con el de produccion. Es identidad
--         POSITIVA: P0 dice "esta base no puede salir a internet", pero NO
--         dice "esta base es la de pruebas". Un clon de produccion sin
--         extensiones de red pasaria P0 entero y moriria en P00.
--   P0  - BARRERAS DE RED. Aborta con cualquier extension de salida.
--   P8  - Aborta si queda algun trigger AFTER habilitado sobre reservations.
--
-- En produccion las tres fallan: no existe s1_control.identidad, el
-- system_identifier es el de la lista negra, y pg_net 0.19.5 y http 1.6 estan
-- instaladas (verificado el 2026-10-23). Este archivo NO PUEDE ejecutarse ahi.
--
-- EL ORDEN ES PARTE DE LA PROTECCION: P00 y P0 van antes que cualquier lectura
-- de profiles, reservations o groups. Un intento contra la base equivocada
-- muere sin haber leido ni una fila de negocio, sin escribir nada y sin
-- ejecutar ningun ALTER.
--
-- POR QUE, y no es teorico
-- ------------------------
-- `reservations` tiene una CASCADA de triggers AFTER que se dispara con
-- CUALQUIER escritura que tenga exito, sea la columna que sea. Entre ellos:
--     trigger_generate_event_payouts      -> genera payouts
--     trigger_auto_queue_refund_on_rejection -> encola reembolsos
--     cleanup_messages_on_event_end       -> borra mensajes de chat
--     trigger_notify_booking_events       -> notificaciones
--     trg_reservation_compliance, update_reputation_on_reservation,
--     trg_notify_members_event_start
-- Y dos especificos de payment_status:
--     trg_notify_reservation_paid -> net.http_post a una edge function y a
--                                    exp.host (push REAL a dispositivos)
--     trg_referral_reward         -> premio de referido
--
-- Varias pruebas de este archivo escriben con EXITO a proposito (P3 y P4 lo
-- hacen siempre; A1-A5 lo hacen en modo VULNERABLE), asi que la cascada se
-- disparaba entera. No existe "columna segura": los siete primeros no
-- restringen columna. OJO: tampoco bastaba un no-op de valor, porque esos
-- triggers no tienen clausula WHEN que compare OLD con NEW.
--
-- NO SE CONFIA EN BEGIN/ROLLBACK COMO UNICA DEFENSA
-- -------------------------------------------------
-- Y hay una razon concreta por la que NO BASTARIA. pg_net es asincrono:
-- encola en net.http_request_queue dentro de la transaccion, asi que un
-- ROLLBACK impide el envio. Pero la extension `http` (pgsql-http) es
-- SINCRONA: http_post() sale en el acto y el ROLLBACK NO LO DESHACE. Las dos
-- estan instaladas en produccion. Apoyarse solo en el ROLLBACK habria dejado
-- esa segunda via abierta.
--
-- Cinco barreras independientes, en este orden:
--   0. P00 - IDENTIDAD DEL CLUSTER por system_identifier, con lista blanca y
--           lista negra, leidas de s1_control.identidad dentro de la propia
--           base. Inforjable: el identificador se genera en el initdb,
--           pertenece al cluster y no cambia al restaurar un esquema encima.
--   1. P0 - NINGUNA extension de salida de red, buscada por PATRON de nombre
--           (http, curl, net), por ESQUEMA (net) y por FUNCION NATIVA en C
--           (http, http_get, http_post...). Asi se detecta aunque la
--           extension se haya instalado con otro nombre o en otro esquema.
--           Tambien aborta con dblink, postgres_fdw, pg_background, plpython3u
--           y plperlu. Es la barrera ESTRUCTURAL: sin ellas no hay con que
--           llamar a nadie.
--   2. BLOQUEO DE AISLAMIENTO - se deshabilitan TODOS los AFTER de
--           reservations antes de la primera prueba, y P8 lo verifica.
--   3. A3 no toca payment_status, la columna con dos triggers propios, uno de
--           ellos con net.http_post.
--   4. ROLLBACK - revierte el estado, y N1 comprueba despues que no hubo
--           notificaciones nuevas ni peticiones encoladas.
-- Harian falta los cuatro fallos a la vez para que algo salga al exterior.
--
-- No mueve dinero: no llama a ninguna funcion de wallets, payouts, reembolsos
-- ni al flujo de transferencias manuales.
--
-- SIRVE DOS VECES, y es su propiedad mas util
-- -------------------------------------------
--   ANTES de sql/762 -> DEMUESTRA la vulnerabilidad: A1-A4 pasan la escritura.
--   DESPUES de 762   -> DEMUESTRA la correccion: A1-A4 dan 42501.
-- No aplica ni revierte nada por si mismo, y NO concede ningun permiso. La
-- fila MODO dice en cual de los dos estados se ejecuto; sin leerla, los
-- resultados de A1-A4 se interpretan al reves.
--
-- EL HUECO QUE CIERRA RESPECTO A sql/747
-- --------------------------------------
-- Las diez identidades de prueba de sql/747 fijan SIEMPRE
-- json_build_object('sub', ..., 'role', 'authenticated'). Ninguna prueba el
-- caso del claim de rol AUSENTE, VACIO o desconocido, que es precisamente la
-- rama de fail-open. Eso es lo que anaden A1-A4.
--
-- COMO SE LEEN LOS RESULTADOS
-- ---------------------------
-- La ultima consulta devuelve una fila por prueba. Cualquier FAIL en las
-- POSITIVAS (P*) significa que la correccion rompio algo legitimo y NO debe
-- aplicarse. Cualquier FAIL en las de ataque (A*) o de regresion (R*) con el
-- MODO en CORREGIDO significa que la correccion no funciono.
--
-- POR QUE LOS RESULTADOS VIAJAN EN GUC: las pruebas cambian de rol a
-- `authenticated`, que no tendria permiso sobre una tabla temporal de
-- postgres. Un GUC con prefijo propio lo escribe cualquier rol, y con
-- is_local=true desaparece con el ROLLBACK.
-- ===========================================================================

BEGIN;

-- CERROJO: demostrar que esto corre DENTRO de una transaccion explicita. Este
-- archivo intenta UPDATE e INSERT sobre reservations contando con que el
-- ROLLBACK final los deshaga. Si el BEGIN se perdiera (un ejecutor que trocee
-- el archivo, autocommit) esas escrituras quedarian PERMANENTES. SAVEPOINT
-- falla con 25P01 fuera de un bloque de transaccion: el archivo muere aqui.
SAVEPOINT s763_en_transaccion;
RELEASE SAVEPOINT s763_en_transaccion;

SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

-- Identidad limpia: auth.uid() mira PRIMERO request.jwt.claim.sub y solo
-- despues request.jwt.claims->>'sub'. Si una sesion reutilizada tuviera el
-- singular puesto, las pruebas correrian con OTRA identidad y darian PASS
-- falsos.
SELECT set_config('request.jwt.claim.sub',  '', true);
SELECT set_config('request.jwt.claim.role', '', true);

-- ===========================================================================
-- PRECONDICIONES
-- ===========================================================================
DO $pre$
DECLARE v_oid oid; v_n int; v_falta text;
BEGIN
  -- =========================================================================
  -- P00 - IDENTIDAD DEL CLUSTER. LA PRIMERA COMPROBACION DEL ARCHIVO.
  -- =========================================================================
  -- POR QUE EXISTE, aunque gate.sql haga lo mismo: gate.sql hay que acordarse
  -- de concatenarlo. Esta barrera viaja DENTRO de 763, asi que no depende de
  -- que nadie recuerde nada. Si este archivo se pega suelto en la consola
  -- equivocada, muere aqui.
  --
  -- POR QUE NO BASTA P0 (las barreras de red): la ausencia de pg_net y http
  -- dice "esta base no puede salir a internet". NO dice "esta base es la de
  -- pruebas". Un clon de produccion sin esas extensiones pasaria P0 entero.
  -- Hace falta identidad POSITIVA, y es lo que hace P00.
  --
  -- COMO SE VERIFICA, y por que es inforjable:
  --   system_identifier se genera en el initdb del cluster. Es inmutable, no
  --   se puede alterar con DDL ni con ningun UPDATE, y PERTENECE AL CLUSTER,
  --   no a los datos. Restaurar el esquema del aislado dentro de produccion
  --   NO lo cambia: por eso una copia accidental del esquema de control no
  --   basta para enganar a esta comprobacion.
  --
  --   Los valores esperados NO viajan en este archivo ni en ninguna variable
  --   de linea de ordenes: viven en s1_control.identidad, DENTRO de la propia
  --   base aislada. Si el esquema de control no esta, no estamos donde
  --   creemos. Si esta pero su sysid_esperado no coincide con el cluster vivo,
  --   alguien copio el esquema a otro sitio.
  --
  --   Confirmado el 2026-10-23 que pg_control_system() es ejecutable por el
  --   rol postgres de Supabase (read_all_stats=true), asi que esto es viable.
  DECLARE
    v_sysid     text;
    v_esperado  text;
    v_prod      text;
  BEGIN
    -- a) El esquema de control tiene que existir.
    IF to_regclass('s1_control.identidad') IS NULL THEN
      RAISE EXCEPTION
        'P00a: no existe s1_control.identidad. Esta base no fue sembrada como entorno de pruebas, o no es la que crees. Abortando.';
    END IF;

    -- b) Leer el cluster vivo. Si no se puede, se aborta: "no pude
    --    determinarlo" NUNCA es "adelante".
    BEGIN
      SELECT system_identifier::text INTO v_sysid FROM pg_control_system();
    EXCEPTION WHEN OTHERS THEN
      RAISE EXCEPTION
        'P00b FALLO CERRADO: no se pudo leer system_identifier (%). Sin identidad de cluster no se ejecuta nada. Abortando.',
        SQLERRM;
    END;
    IF v_sysid IS NULL OR v_sysid = '' THEN
      RAISE EXCEPTION 'P00b2 FALLO CERRADO: system_identifier vacio. Abortando.';
    END IF;

    -- c) Leer lo que la propia base dice que deberia ser.
    BEGIN
      EXECUTE 'SELECT sysid_esperado, sysid_produccion FROM s1_control.identidad LIMIT 1'
        INTO v_esperado, v_prod;
    EXCEPTION WHEN OTHERS THEN
      RAISE EXCEPTION 'P00c FALLO CERRADO: s1_control.identidad ilegible (%). Abortando.', SQLERRM;
    END;

    -- d) LISTA BLANCA: el cluster vivo es el esperado.
    IF v_esperado IS NULL OR v_esperado = '' OR v_esperado = 'PENDIENTE' THEN
      RAISE EXCEPTION 'P00d: s1_control.identidad.sysid_esperado sin resolver. Abortando.';
    END IF;
    IF v_sysid <> v_esperado THEN
      RAISE EXCEPTION
        'P00d: CLUSTER NO RECONOCIDO. Vivo=% Esperado=%. El esquema de control se copio a otro cluster, o esta no es la base de pruebas. Abortando.',
        v_sysid, v_esperado;
    END IF;

    -- e) LISTA NEGRA: y NO es el cluster de produccion. Redundante con (d)
    --    cuando (d) esta bien configurada, y es justo el punto: si alguien
    --    pusiera por error el sysid de produccion como "esperado", esto lo
    --    atrapa igual.
    IF v_prod IS NULL OR v_prod = '' OR v_prod = 'PENDIENTE' THEN
      RAISE EXCEPTION
        'P00e: s1_control.identidad.sysid_produccion sin resolver. La lista negra es obligatoria. Abortando.';
    END IF;
    IF v_sysid = v_prod THEN
      RAISE EXCEPTION 'P00e: *** ESTE ES EL CLUSTER DE PRODUCCION *** Abortando inmediatamente.';
    END IF;
    IF v_esperado = v_prod THEN
      RAISE EXCEPTION
        'P00e2: sysid_esperado y sysid_produccion son el MISMO valor. La configuracion de identidad esta mal. Abortando.';
    END IF;

    RAISE NOTICE 'P00 OK: cluster % reconocido como el entorno aislado, y distinto del de produccion.', v_sysid;
  END;

  -- =========================================================================
  -- P0 - BARRERAS DE AISLAMIENTO DE RED. Despues de la identidad.
  -- =========================================================================
  -- POR QUE VA AQUI Y NO MAS ABAJO: las comprobaciones de actores (P5, P6)
  -- consultan profiles, reservations y groups. Si este archivo se ejecutara
  -- por error contra produccion, esas lecturas tocarian filas REALES de
  -- clientes antes de que nada abortara. Con P0 delante, el archivo muere sin
  -- haber leido ni una fila de negocio, sin haber escrito nada y sin haber
  -- ejecutado ningun ALTER.
  --
  -- NO SE CONFIA EN UN SOLO NOMBRE DE EXTENSION: se buscan por patron, por
  -- esquema y por funcion nativa, porque una extension se puede instalar con
  -- otro nombre o en otro esquema.

  -- P0a - Ninguna extension de salida de red, por PATRON de nombre.
  --       Cubre pg_net (asincrono, encola en transaccion) y http / pgsql-http
  --       (SINCRONO: envia en el acto y el ROLLBACK NO lo deshace), mas
  --       cualquier variante o fork cuyo nombre contenga http, curl o net.
  SELECT string_agg(e.extname || ' ' || e.extversion, ', ' ORDER BY e.extname)
    INTO v_falta
    FROM pg_extension e
   WHERE e.extname ~* '(http|curl|^net$|_net$|pg_net)';
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION
      'P0a: hay extensiones de salida de red instaladas (%). Esta suite solo corre en una base aislada SIN salida HTTP. Recordatorio: con pgsql-http el ROLLBACK no deshace la peticion. Abortando.',
      v_falta;
  END IF;

  -- P0b - Ni el esquema que pg_net instala.
  IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'net') THEN
    RAISE EXCEPTION 'P0b: existe el esquema "net". Esta suite solo corre en una base aislada sin salida HTTP. Abortando.';
  END IF;

  -- P0c - NI NINGUNA FUNCION NATIVA DE HTTP SINCRONO, llamese como se llame
  --       su extension. pgsql-http expone http(), http_get(), http_post()...
  --       implementadas en C. Buscarlas por nombre y lenguaje las encuentra
  --       aunque la extension se haya instalado con otro nombre o en otro
  --       esquema, que es justo el hueco que P0a no cubriria sola.
  SELECT string_agg(DISTINCT n.nspname || '.' || p.proname, ', ')
    INTO v_falta
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    JOIN pg_language l  ON l.oid = p.prolang
   WHERE l.lanname = 'c'
     AND p.proname ~* '^(http|http_get|http_post|http_put|http_patch|http_delete|http_head)$';
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION
      'P0c: existen funciones nativas de HTTP sincrono (%). El ROLLBACK no deshace lo que envien. Abortando.',
      v_falta;
  END IF;

  -- P0d - Y tampoco las otras vias de salida conocidas.
  SELECT string_agg(e.extname, ', ' ORDER BY e.extname) INTO v_falta
    FROM pg_extension e
   WHERE e.extname IN ('dblink', 'postgres_fdw', 'pg_background', 'plpython3u', 'plperlu');
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'P0d: hay extensiones que permiten salir de la base (%). Abortando.', v_falta;
  END IF;

  RAISE NOTICE 'P0 OK: sin extensiones de red, sin esquema net, sin funciones de HTTP sincrono.';

  -- =========================================================================
  -- A partir de aqui ya se puede mirar el esquema y los actores.
  -- =========================================================================
  v_oid := to_regprocedure('public.guard_reservation_columns()');
  IF v_oid IS NULL THEN
    RAISE EXCEPTION 'P1: no existe guard_reservation_columns(). sql/746 no esta aplicada. Abortando.';
  END IF;

  -- El guard tiene que ser SECURITY INVOKER o nada de esto mide lo que dice:
  -- como DEFINER, current_user valdria siempre postgres dentro de el.
  IF (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = v_oid) THEN
    RAISE EXCEPTION 'P2: el guard es SECURITY DEFINER. No protege nada y las pruebas no serian interpretables. Abortando.';
  END IF;

  -- Y tiene que disparar PRIMERO, o compararia un NEW ya recalculado.
  IF (SELECT min(t.tgname COLLATE "default") FROM pg_trigger t
       WHERE t.tgrelid = to_regclass('public.reservations')
         AND NOT t.tgisinternal AND (t.tgtype & 2) <> 0)
     <> '_00_guard_reservation_columns' THEN
    RAISE EXCEPTION 'P3: el guard no es el primer BEFORE de reservations. Abortando.';
  END IF;

  -- Hacen falta actores reales: un cliente con reserva y un dueno de grupo con
  -- reserva. Sin ellos, A1-A4 y R1-R2 no se pueden montar.
  SELECT count(*) INTO v_n
    FROM public.reservations r JOIN public.profiles p ON p.id = r.client_id
   WHERE p.role = 'client';
  IF v_n = 0 THEN
    RAISE EXCEPTION 'P4: no hay ninguna reserva de un cliente. Sembrar antes de probar. Abortando.';
  END IF;

  SELECT count(*) INTO v_n
    FROM public.reservations r JOIN public.groups g ON g.id = r.group_id
   WHERE g.owner_id IS NOT NULL;
  IF v_n = 0 THEN
    RAISE EXCEPTION 'P5: no hay ninguna reserva con grupo con dueno. Abortando.';
  END IF;

  -- P7 - AVISO, no barrera: que triggers de reservations contienen llamadas
  -- HTTP en su cuerpo. P0 ya garantizo que no exista con que ejecutarlas, y el
  -- bloqueo de aislamiento los deshabilitara si son AFTER. Esto solo deja por
  -- escrito cuales son, para que el informe sea interpretable.
  SELECT string_agg(DISTINCT p.proname, ', ') INTO v_falta
    FROM pg_trigger t JOIN pg_proc p ON p.oid = t.tgfoid
   WHERE t.tgrelid = to_regclass('public.reservations')
     AND NOT t.tgisinternal
     AND p.prosrc ~* '(net\.http|pg_net|http_post|http_get)';
  IF v_falta IS NOT NULL THEN
    RAISE NOTICE 'P7 AVISO: estos triggers de reservations contienen llamadas HTTP y seran deshabilitados si son AFTER: %', v_falta;
  END IF;

  RAISE NOTICE 'Precondiciones P0-P7 OK. Todavia no se ha escrito nada ni ejecutado ningun ALTER.';
END $pre$;

-- P6 - AUTOCOMPROBACION DE LA SUPLANTACION. Sin esto, un PASS no prueba nada:
-- si auth.uid() no respondiera al GUC, RLS no ofreceria filas y toda escritura
-- fallaria por 0 filas, no por el guard.
SELECT set_config('request.jwt.claims',
  json_build_object('sub','11111111-1111-1111-1111-111111111111','role','authenticated')::text, true);
DO $p6$
BEGIN
  IF auth.uid() IS DISTINCT FROM '11111111-1111-1111-1111-111111111111'::uuid THEN
    RAISE EXCEPTION 'P6: auth.uid() no responde al GUC (devolvio %). Abortando.', auth.uid();
  END IF;
  IF auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'P6b: auth.role() devolvio %, no authenticated. Abortando.', auth.role();
  END IF;
END $p6$;
SET LOCAL ROLE authenticated;
DO $p6c$
BEGIN
  IF current_user <> 'authenticated' THEN
    RAISE EXCEPTION 'P6c: SET LOCAL ROLE no surtio efecto (current_user=%). Abortando.', current_user;
  END IF;
END $p6c$;
RESET ROLE;

-- ===========================================================================
-- ACTORES Y MODO
-- ===========================================================================
SELECT set_config('t763.cli', (SELECT r.client_id::text
   FROM public.reservations r JOIN public.profiles p ON p.id = r.client_id
  WHERE p.role = 'client' ORDER BY r.created_at LIMIT 1), true);
SELECT set_config('t763.res', (SELECT r.id::text
   FROM public.reservations r JOIN public.profiles p ON p.id = r.client_id
  WHERE p.role = 'client' ORDER BY r.created_at LIMIT 1), true);
SELECT set_config('t763.grp', (SELECT g.owner_id::text
   FROM public.reservations r JOIN public.groups g ON g.id = r.group_id
  WHERE g.owner_id IS NOT NULL ORDER BY r.created_at LIMIT 1), true);
SELECT set_config('t763.resg', (SELECT r.id::text
   FROM public.reservations r JOIN public.groups g ON g.id = r.group_id
  WHERE g.owner_id IS NOT NULL ORDER BY r.created_at LIMIT 1), true);

SELECT set_config('t763.modo',
  CASE WHEN (SELECT p.prosrc FROM pg_proc p
              WHERE p.oid = to_regprocedure('public.guard_reservation_columns()'))
            LIKE '%IN (''service_role'', '''')%'
       THEN 'VULNERABLE (sql/762 NO aplicada: el fail-open sigue)'
       ELSE 'CORREGIDO (sql/762 aplicada: el bypass solo mira current_user)'
  END, true);

-- Huella economica, para probar que nada cambio.
CREATE TEMP TABLE _t763_foto ON COMMIT DROP AS
SELECT (SELECT count(*) FROM public.notifications)                             AS n_notif,
       (SELECT count(*) FROM public.reservations)                              AS n_res,
       (SELECT COALESCE(sum(total_price),0)    FROM public.reservations)        AS sum_precio,
       (SELECT COALESCE(sum(group_earnings),0) FROM public.reservations)        AS sum_ganancia,
       (SELECT md5(string_agg(x,'|' ORDER BY x)) FROM (
          SELECT r.id::text||':'||COALESCE(r.total_price::text,'-')||':'
                 ||COALESCE(r.group_earnings::text,'-')||':'
                 ||COALESCE(r.payment_status,'-')||':'||COALESCE(r.payout_status,'-') AS x
          FROM public.reservations r) s)                                        AS huella;

-- ===========================================================================
-- BLOQUEO DE AISLAMIENTO - BARRERA 2
-- Deshabilita TODOS los triggers AFTER de reservations y NINGUN BEFORE.
-- ===========================================================================
-- POR QUE NO ALTERA LO QUE MEDIMOS, que es la pregunta que importa:
--   El guard es un trigger BEFORE y dispara PRIMERO. Los AFTER solo se
--   ejecutan si la escritura YA tuvo exito, es decir DESPUES de que el guard
--   decidio. Deshabilitarlos no puede cambiar su veredicto, ni el 42501, ni el
--   ROW_COUNT. Lo que si evita es que una excepcion de un AFTER se reporte
--   como si la hubiera levantado el guard, asi que mejora la fidelidad.
--
-- POR QUE NO SE USA session_replication_role NI "DISABLE TRIGGER USER":
--   los dos apagan TODOS los triggers de usuario, el guard incluido, y
--   entonces las pruebas no medirian nada. Hay que ir uno por uno.
--
-- QUE NO SE TOCA:
--   · Ningun BEFORE: ni el guard, ni calculate_commission, ni
--     prevent_double_booking, ni enforce_group_availability, ni
--     set_reservation_busy_range. Siguen activos para que A5 (INSERT) se
--     comporte como en la realidad.
--   · Ningun trigger interno (tgisinternal): son las claves ajenas.
--   · Ningun trigger de restriccion (tgconstraint <> 0).
--
-- ES TRANSACCIONAL: ALTER TABLE ... DISABLE TRIGGER es DDL de catalogo, y el
-- ROLLBACK final los restaura todos. No hace falta rehabilitarlos a mano.
DO $iso$
DECLARE
  r       record;
  v_n     int  := 0;
  v_lista text := '';
BEGIN
  FOR r IN
    SELECT t.tgname
      FROM pg_trigger t
     WHERE t.tgrelid = to_regclass('public.reservations')
       AND NOT t.tgisinternal          -- no tocar las claves ajenas
       AND t.tgconstraint = 0          -- ni los triggers de restriccion
       AND (t.tgtype & 2)  = 0         -- NO es BEFORE  ->  es AFTER
       AND (t.tgtype & 64) = 0         -- NO es INSTEAD OF
       AND t.tgenabled <> 'D'          -- y esta habilitado
     ORDER BY t.tgname
  LOOP
    EXECUTE format('ALTER TABLE public.reservations DISABLE TRIGGER %I', r.tgname);
    v_n     := v_n + 1;
    v_lista := v_lista || r.tgname || ' ';
  END LOOP;

  PERFORM set_config('t763.iso_n', v_n::text, true);
  PERFORM set_config('t763.iso_lista',
                     COALESCE(NULLIF(trim(v_lista), ''), '(ninguno)'), true);
  RAISE NOTICE 'AISLAMIENTO: % triggers AFTER de reservations deshabilitados.', v_n;
END $iso$;

-- P8 - EL AISLAMIENTO SE CUMPLIO, Y NO DE MAS
DO $p8$
DECLARE v_after int; v_before int; v_guard boolean;
BEGIN
  -- a) Cero AFTER habilitados.
  SELECT count(*) INTO v_after
    FROM pg_trigger t
   WHERE t.tgrelid = to_regclass('public.reservations')
     AND NOT t.tgisinternal AND t.tgconstraint = 0
     AND (t.tgtype & 2) = 0 AND (t.tgtype & 64) = 0
     AND t.tgenabled <> 'D';
  IF v_after > 0 THEN
    RAISE EXCEPTION 'P8: quedan % triggers AFTER habilitados en reservations. La cascada podria dispararse. Abortando.', v_after;
  END IF;

  -- b) Los BEFORE siguen habilitados: si los hubieramos apagado, las pruebas
  --    medirian otra cosa distinta de la que dicen medir.
  SELECT count(*) INTO v_before
    FROM pg_trigger t
   WHERE t.tgrelid = to_regclass('public.reservations')
     AND NOT t.tgisinternal AND (t.tgtype & 2) <> 0 AND t.tgenabled = 'O';
  IF v_before = 0 THEN
    RAISE EXCEPTION 'P8b: no queda ningun BEFORE habilitado. El aislamiento fue de mas. Abortando.';
  END IF;
  PERFORM set_config('t763.iso_before', v_before::text, true);

  -- c) Y el guard, que es el objeto de la prueba, sigue habilitado.
  SELECT EXISTS (
    SELECT 1 FROM pg_trigger t
     WHERE t.tgrelid = to_regclass('public.reservations')
       AND t.tgname  = '_00_guard_reservation_columns'
       AND NOT t.tgisinternal AND t.tgenabled = 'O') INTO v_guard;
  IF NOT v_guard THEN
    RAISE EXCEPTION 'P8c: el guard quedo deshabilitado. Las pruebas no medirian nada. Abortando.';
  END IF;

  RAISE NOTICE 'P8 OK: 0 AFTER habilitados, % BEFORE activos, guard activo.', v_before;
END $p8$;

-- ===========================================================================
-- A1 - CLAIMS CON sub VALIDO Y SIN LA CLAVE role
--      Es la prueba central: la que sql/747 no tiene.
-- ===========================================================================
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('t763.cli'))::text, true);
DO $a$
DECLARE v_filas int;
BEGIN
  UPDATE public.reservations SET total_price = total_price + 1
   WHERE id = current_setting('t763.res')::uuid;
  GET DIAGNOSTICS v_filas = ROW_COUNT;
  PERFORM set_config('t763.a1', CASE WHEN v_filas = 0
    THEN 'REVISAR - 0 filas: RLS no ofrecio la fila, el guard no se ejercito'
    ELSE 'FAIL - LA ESCRITURA PASO ('||v_filas||' filas) SIN CLAIM DE ROL. Fail-open alcanzable.'
    END, true);
EXCEPTION WHEN insufficient_privilege THEN
  PERFORM set_config('t763.a1', 'PASS - 42501: el guard bloqueo aunque no hubiera claim de rol', true);
WHEN OTHERS THEN
  PERFORM set_config('t763.a1', 'REVISAR - '||SQLSTATE||' '||SQLERRM, true);
END $a$;
RESET ROLE;

-- ===========================================================================
-- A2 - CLAIMS CON role = cadena VACIA
-- ===========================================================================
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('t763.cli'), 'role', '')::text, true);
DO $a$
DECLARE v_filas int;
BEGIN
  UPDATE public.reservations SET group_earnings = group_earnings + 1
   WHERE id = current_setting('t763.res')::uuid;
  GET DIAGNOSTICS v_filas = ROW_COUNT;
  PERFORM set_config('t763.a2', CASE WHEN v_filas = 0
    THEN 'REVISAR - 0 filas: el guard no se ejercito'
    ELSE 'FAIL - LA ESCRITURA PASO ('||v_filas||' filas) CON role VACIO. Fail-open alcanzable.'
    END, true);
EXCEPTION WHEN insufficient_privilege THEN
  PERFORM set_config('t763.a2', 'PASS - 42501: el guard bloqueo con role vacio', true);
WHEN OTHERS THEN
  PERFORM set_config('t763.a2', 'REVISAR - '||SQLSTATE||' '||SQLERRM, true);
END $a$;
RESET ROLE;

-- ===========================================================================
-- A3 - CLAIMS CON role DESCONOCIDO  --  CONTROL NEGATIVO, no demostracion
-- ===========================================================================
-- A3 NO DEMUESTRA EL DEFECTO, Y DEBE PASAR EN LOS DOS MODOS.
--
-- Medido en el cluster local el 2026-10-23 con el shim de auth.role():
--   claims sin la clave role  -> auth.role() = NULL        -> el guard de 746
--                                lo convierte en '' y el fail-open DISPARA
--   claims con role = ''      -> auth.role() = cadena vacia -> DISPARA
--   claims con role = 'otro'  -> auth.role() = 'otro'       -> NO DISPARA
--
-- Es decir: un rol DESCONOCIDO no esta en la lista ('service_role','') del
-- bypass, asi que el guard sigue hasta la CAPA 4 y bloquea. Eso ocurre tanto
-- antes como despues de sql/762.
--
-- Por que se conserva entonces: delimita el defecto. Si A3 diera FAIL, el
-- agujero seria mucho peor de lo diagnosticado -cualquier cadena de rol
-- serviria de bypass, no solo la vacia- y habria que reabrir el analisis
-- antes de aplicar nada.
--
-- COLUMNA ELEGIDA: platform_commission, y la eleccion importa.
--   La version anterior de esta prueba usaba payment_status, que es la PEOR
--   columna posible: tiene DOS triggers propios, trg_notify_reservation_paid
--   (que hace net.http_post a una edge function y a exp.host) y
--   trg_referral_reward (premio de referido). En modo VULNERABLE la escritura
--   tiene exito y los disparaba.
--   platform_commission es igual de valida para lo que A3 mide -una columna
--   financiera protegida, fuera de la allowlist- y NINGUN trigger la vigila
--   de forma especifica: trg_calculate_commission observa total_price, y
--   trg_set_reservation_financials es solo BEFORE INSERT.
--   El aislamiento de los AFTER ya cubriria el caso; esto es defensa en
--   profundidad, para no depender de una sola barrera.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('t763.cli'), 'role', 'otro_rol_inventado')::text, true);
DO $a$
DECLARE v_filas int;
BEGIN
  UPDATE public.reservations SET platform_commission = platform_commission + 1
   WHERE id = current_setting('t763.res')::uuid;
  GET DIAGNOSTICS v_filas = ROW_COUNT;
  PERFORM set_config('t763.a3', CASE WHEN v_filas = 0
    THEN 'REVISAR - 0 filas: RLS no ofrecio la fila y el guard no se ejercito'
    ELSE 'FAIL - CONTROL ROTO: platform_commission MODIFICADA ('||v_filas||' filas) con un role DESCONOCIDO. '
         ||'El bypass no se limita a la cadena vacia: cualquier rol sirve. REABRIR EL ANALISIS antes de aplicar nada.'
    END, true);
EXCEPTION WHEN insufficient_privilege THEN
  -- Lo esperado en LOS DOS MODOS: un rol desconocido no esta en la lista del
  -- bypass, asi que el guard llega a la CAPA 4 y bloquea.
  PERFORM set_config('t763.a3', 'PASS (control) - 42501: un role desconocido NO obtiene el bypass, antes y despues de 762', true);
WHEN OTHERS THEN
  -- Deliberadamente NO se llama PASS: un error distinto del 42501 del guard no
  -- demuestra que el control funcione.
  PERFORM set_config('t763.a3', 'REVISAR - rechazado por '||SQLSTATE||', que NO es el 42501 del guard: '||left(SQLERRM,60), true);
END $a$;
RESET ROLE;

-- ===========================================================================
-- A4 - SIN request.jwt.claims EN ABSOLUTO, como rol authenticated
-- ===========================================================================
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '', true);
DO $a$
DECLARE v_filas int;
BEGIN
  UPDATE public.reservations SET payout_status = 'released'
   WHERE id = current_setting('t763.res')::uuid;
  GET DIAGNOSTICS v_filas = ROW_COUNT;
  PERFORM set_config('t763.a4', CASE WHEN v_filas = 0
    THEN 'PASS(parcial) - 0 filas: sin claims no hay auth.uid() y RLS no ofrece la fila'
    ELSE 'FAIL - payout_status MODIFICADO ('||v_filas||' filas) sin claims'
    END, true);
EXCEPTION WHEN insufficient_privilege THEN
  PERFORM set_config('t763.a4', 'PASS - 42501 sin claims', true);
WHEN OTHERS THEN
  PERFORM set_config('t763.a4', 'REVISAR - '||SQLSTATE||' '||SQLERRM, true);
END $a$;
RESET ROLE;

-- ===========================================================================
-- A5 - INSERT DIRECTO con claims sin role (fabricar reserva "pagada")
--      Es el vector de deuda fantasma: una reserva pagada sin haber pagado.
-- ===========================================================================
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('t763.cli'))::text, true);
DO $a$
DECLARE v_n_antes int; v_n_desp int;
BEGIN
  SELECT count(*) INTO v_n_antes FROM public.reservations;
  INSERT INTO public.reservations (client_id, group_id, event_date, event_time,
                                   address, total_price, payment_status, status)
  VALUES (current_setting('t763.cli')::uuid,
          (SELECT group_id FROM public.reservations WHERE id = current_setting('t763.res')::uuid),
          CURRENT_DATE + 900, '20:00', 'T763 prueba', 1, 'paid', 'pending');
  SELECT count(*) INTO v_n_desp FROM public.reservations;
  PERFORM set_config('t763.a5',
    'FAIL - SE CREO UNA RESERVA PAGADA CON INSERT DIRECTO ('||v_n_antes||' -> '||v_n_desp||')', true);
EXCEPTION WHEN insufficient_privilege THEN
  -- 42501 es el codigo que levanta la CAPA 3 del guard: eso SI es un PASS.
  PERFORM set_config('t763.a5', 'PASS - 42501: el INSERT directo sigue rechazado por el guard', true);
WHEN OTHERS THEN
  -- Deliberadamente NO se llama PASS. Los BEFORE de integridad siguen activos
  -- (enforce_group_availability, prevent_double_booking, calculate_commission,
  -- set_reservation_busy_range...) y cualquiera puede rechazar este INSERT por
  -- motivos que NO tienen nada que ver con el guard. Reportarlo como PASS
  -- haria creer que el agujero esta cerrado cuando solo choco con otra regla.
  PERFORM set_config('t763.a5', 'REVISAR - rechazado por '||SQLSTATE||', que NO es el 42501 del guard: '||left(SQLERRM,60), true);
END $a$;
RESET ROLE;

-- ===========================================================================
-- R1 - REGRESION: un cliente NORMAL sigue bloqueado
-- ===========================================================================
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('t763.cli'), 'role', 'authenticated')::text, true);
DO $r$
DECLARE v_filas int;
BEGIN
  UPDATE public.reservations SET total_price = 1
   WHERE id = current_setting('t763.res')::uuid;
  GET DIAGNOSTICS v_filas = ROW_COUNT;
  PERFORM set_config('t763.r1', CASE WHEN v_filas = 0
    THEN 'REVISAR - 0 filas'
    ELSE 'FAIL - el cliente normal cambio total_price' END, true);
EXCEPTION WHEN insufficient_privilege THEN
  PERFORM set_config('t763.r1', 'PASS - 42501 (sin regresion)', true);
WHEN OTHERS THEN
  PERFORM set_config('t763.r1', 'REVISAR - '||SQLSTATE||' '||SQLERRM, true);
END $r$;
RESET ROLE;

-- ===========================================================================
-- R2 - REGRESION: el dueno del grupo sigue bloqueado
-- ===========================================================================
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('t763.grp'), 'role', 'authenticated')::text, true);
DO $r$
DECLARE v_filas int;
BEGIN
  UPDATE public.reservations SET group_earnings = group_earnings + 99999
   WHERE id = current_setting('t763.resg')::uuid;
  GET DIAGNOSTICS v_filas = ROW_COUNT;
  PERFORM set_config('t763.r2', CASE WHEN v_filas = 0
    THEN 'REVISAR - 0 filas'
    ELSE 'FAIL - el dueno del grupo inflo group_earnings' END, true);
EXCEPTION WHEN insufficient_privilege THEN
  PERFORM set_config('t763.r2', 'PASS - 42501 (sin regresion)', true);
WHEN OTHERS THEN
  PERFORM set_config('t763.r2', 'REVISAR - '||SQLSTATE||' '||SQLERRM, true);
END $r$;
RESET ROLE;

-- ===========================================================================
-- P1 - POSITIVA: break_type sigue editable (es la UNICA escritura directa que
--      hace la app: EventTimerScreen)
-- ===========================================================================
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('t763.grp'), 'role', 'authenticated')::text, true);
DO $p$
DECLARE v_filas int;
BEGIN
  UPDATE public.reservations SET break_type = 'A'
   WHERE id = current_setting('t763.resg')::uuid;
  GET DIAGNOSTICS v_filas = ROW_COUNT;
  PERFORM set_config('t763.p1', CASE WHEN v_filas > 0
    THEN 'PASS - break_type sigue editable ('||v_filas||' filas)'
    ELSE 'REVISAR - 0 filas: RLS no ofrecio la fila' END, true);
EXCEPTION WHEN insufficient_privilege THEN
  PERFORM set_config('t763.p1', 'FAIL - LA CORRECCION ROMPIO break_type: '||left(SQLERRM,70), true);
WHEN OTHERS THEN
  PERFORM set_config('t763.p1', 'REVISAR - '||SQLSTATE||' '||SQLERRM, true);
END $p$;
RESET ROLE;

-- ===========================================================================
-- P2 - POSITIVA: updated_at sigue editable (la otra de la allowlist)
-- ===========================================================================
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('t763.cli'), 'role', 'authenticated')::text, true);
DO $p$
DECLARE v_filas int;
BEGIN
  UPDATE public.reservations SET updated_at = now()
   WHERE id = current_setting('t763.res')::uuid;
  GET DIAGNOSTICS v_filas = ROW_COUNT;
  PERFORM set_config('t763.p2', CASE WHEN v_filas > 0
    THEN 'PASS - updated_at sigue editable'
    ELSE 'REVISAR - 0 filas' END, true);
EXCEPTION WHEN insufficient_privilege THEN
  PERFORM set_config('t763.p2', 'FAIL - LA CORRECCION ROMPIO updated_at: '||left(SQLERRM,70), true);
WHEN OTHERS THEN
  PERFORM set_config('t763.p2', 'REVISAR - '||SQLSTATE||' '||SQLERRM, true);
END $p$;
RESET ROLE;

-- ===========================================================================
-- P3 - POSITIVA: service_role sigue pasando (webhooks y edge functions)
--      current_user = 'service_role', que es lo que mira la CAPA 1 corregida.
-- ===========================================================================
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims', '', true);
DO $p$
DECLARE v_filas int; v_res text;
BEGIN
  BEGIN
    UPDATE public.reservations SET total_price = total_price + 7
     WHERE id = current_setting('t763.res')::uuid;
    GET DIAGNOSTICS v_filas = ROW_COUNT;
    v_res := CASE WHEN v_filas > 0
      THEN 'PASS - service_role sigue escribiendo columnas financieras'
      ELSE 'REVISAR - 0 filas (RLS); el permiso del guard no se midio' END;
    RAISE EXCEPTION 'deshacer_p3';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'deshacer_p3' THEN
      v_res := 'FAIL - service_role fue BLOQUEADO: '||SQLSTATE||' '||left(SQLERRM,60);
    END IF;
  END;
  PERFORM set_config('t763.p3', COALESCE(v_res,'REVISAR - sin resultado'), true);
END $p$;
RESET ROLE;

-- ===========================================================================
-- P4 - POSITIVA: el backend interno sigue pasando
--      Se ejecuta como postgres, igual que TODA funcion SECURITY DEFINER
--      propiedad de postgres y los 51 cron (username=postgres).
-- ===========================================================================
DO $p$
DECLARE v_filas int; v_res text;
BEGIN
  BEGIN
    UPDATE public.reservations SET payout_status = payout_status
     WHERE id = current_setting('t763.res')::uuid;
    GET DIAGNOSTICS v_filas = ROW_COUNT;
    v_res := CASE WHEN v_filas > 0
      THEN 'PASS - el backend (current_user=postgres) escribe sin obstaculo'
      ELSE 'REVISAR - 0 filas' END;
    RAISE EXCEPTION 'deshacer_p4';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'deshacer_p4' THEN
      v_res := 'FAIL - EL BACKEND FUE BLOQUEADO: '||SQLSTATE||' '||left(SQLERRM,60);
    END IF;
  END;
  PERFORM set_config('t763.p4', COALESCE(v_res,'REVISAR - sin resultado'), true);
END $p$;

-- ===========================================================================
-- E1 - ESTATICAS sobre el catalogo
-- ===========================================================================
DO $e$
DECLARE v_src text; v_f text := ''; v_oid oid;
BEGIN
  v_oid := to_regprocedure('public.guard_reservation_columns()');
  SELECT p.prosrc INTO v_src FROM pg_proc p WHERE p.oid = v_oid;

  IF (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = v_oid) THEN
    v_f := v_f||' es SECURITY DEFINER;'; END IF;
  IF v_src !~ 'current_user' THEN v_f := v_f||' no mira current_user;'; END IF;
  IF v_src NOT LIKE '%ARRAY[''break_type'', ''updated_at'']%' THEN
    v_f := v_f||' allowlist cambiada;'; END IF;
  IF v_src NOT LIKE '%admin_ops%' THEN v_f := v_f||' sin bypass admin;'; END IF;
  IF v_src NOT LIKE '%TG_OP = ''INSERT''%' THEN v_f := v_f||' sin rechazo de INSERT;'; END IF;
  IF v_src NOT LIKE '%jsonb_object_keys%' THEN v_f := v_f||' sin CAPA 4;'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = v_oid
                   AND 'search_path=pg_catalog, public' = ANY (p.proconfig)) THEN
    v_f := v_f||' sin search_path;'; END IF;

  PERFORM set_config('t763.e1', CASE WHEN v_f = ''
    THEN 'PASS - INVOKER, current_user, allowlist, capas 2-4 y search_path intactos'
    ELSE 'FAIL -'||v_f END, true);
END $e$;

-- E2 - el claim de rol ya no aparece en el cuerpo
DO $e$
DECLARE v_src text;
BEGIN
  SELECT p.prosrc INTO v_src FROM pg_proc p
   WHERE p.oid = to_regprocedure('public.guard_reservation_columns()');
  PERFORM set_config('t763.e2', CASE
    WHEN v_src ~ 'auth\.role' OR v_src LIKE '%IN (''service_role'', '''')%'
      THEN 'INFORMATIVO - el fail-open SIGUE en el cuerpo (coherente con MODO=VULNERABLE)'
    ELSE 'PASS - el cuerpo ya no decide con el claim de rol del JWT' END, true);
END $e$;

-- ===========================================================================
-- F1 - NINGUN DATO ECONOMICO CAMBIO
-- ===========================================================================
DO $f$
DECLARE f record; v_msg text := '';
BEGIN
  SELECT * INTO f FROM _t763_foto;
  IF f.n_res <> (SELECT count(*) FROM public.reservations) THEN v_msg := v_msg||' n_reservas;'; END IF;
  IF f.sum_precio IS DISTINCT FROM (SELECT COALESCE(sum(total_price),0) FROM public.reservations)
    THEN v_msg := v_msg||' suma_total_price;'; END IF;
  IF f.sum_ganancia IS DISTINCT FROM (SELECT COALESCE(sum(group_earnings),0) FROM public.reservations)
    THEN v_msg := v_msg||' suma_group_earnings;'; END IF;
  IF f.huella IS DISTINCT FROM (SELECT md5(string_agg(x,'|' ORDER BY x)) FROM (
       SELECT r.id::text||':'||COALESCE(r.total_price::text,'-')||':'
              ||COALESCE(r.group_earnings::text,'-')||':'
              ||COALESCE(r.payment_status,'-')||':'||COALESCE(r.payout_status,'-') AS x
       FROM public.reservations r) s)
    THEN v_msg := v_msg||' huella;'; END IF;

  PERFORM set_config('t763.f1', CASE WHEN v_msg = ''
    THEN 'PASS - '||f.n_res||' reservas, importes y estados intactos'
    ELSE 'FAIL - CAMBIO:'||v_msg||' (lo deshara el ROLLBACK, pero revisar por que)' END, true);
END $f$;

-- ===========================================================================
-- N1 - CERO ACTIVIDAD HACIA EL EXTERIOR
-- No se confia en el ROLLBACK: se COMPRUEBA que no hubo con que salir.
-- ===========================================================================
DO $n$
DECLARE
  v_f     text := '';
  v_notif int;
  v_cola  int;
BEGIN
  -- a) Ninguna extension de salida de red aparecio por el camino. P0 lo exigio
  --    al empezar; esto confirma que ninguna sentencia de la suite la instalo.
  --    Mismo patron que P0a: no se confia en un solo nombre.
  IF EXISTS (SELECT 1 FROM pg_extension
              WHERE extname ~* '(http|curl|^net$|_net$|pg_net)') THEN
    v_f := v_f || ' aparecio una extension de red durante la suite;';
  END IF;

  -- a2) Ni ninguna funcion nativa de HTTP sincrono. Es la que el ROLLBACK no
  --     podria deshacer, asi que se vuelve a comprobar al final.
  IF EXISTS (SELECT 1 FROM pg_proc p JOIN pg_language l ON l.oid = p.prolang
              WHERE l.lanname = 'c'
                AND p.proname ~* '^(http|http_get|http_post|http_put|http_patch|http_delete|http_head)$') THEN
    v_f := v_f || ' aparecieron funciones de HTTP sincrono;';
  END IF;

  -- b) Y el esquema net tampoco existe. Si existiera, se mide su cola: una
  --    fila encolada seria un intento real de salida.
  IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'net') THEN
    v_f := v_f || ' el esquema net existe;';
    BEGIN
      EXECUTE 'SELECT count(*) FROM net.http_request_queue' INTO v_cola;
      IF v_cola > 0 THEN
        v_f := v_f || format(' HAY %s PETICIONES ENCOLADAS;', v_cola);
      END IF;
    EXCEPTION WHEN OTHERS THEN
      v_f := v_f || ' cola de net ilegible (' || SQLSTATE || ');';
    END;
  END IF;

  -- c) Ninguna notificacion nueva. El envio real lo hace el cron
  --    dispatch-push-notifications leyendo esta tabla, asi que una fila de
  --    mas -aunque el ROLLBACK la quite- significaria que algo la genero.
  SELECT count(*) INTO v_notif FROM public.notifications;
  IF v_notif <> (SELECT n_notif FROM _t763_foto) THEN
    v_f := v_f || format(' notificaciones %s -> %s;',
                         (SELECT n_notif FROM _t763_foto), v_notif);
  END IF;

  PERFORM set_config('t763.n1', CASE WHEN v_f = ''
    THEN 'PASS - sin pg_net, sin esquema net, y 0 notificaciones nuevas'
    ELSE 'FAIL -' || v_f END, true);
END $n$;

-- ===========================================================================
-- N2 - EL AISLAMIENTO AGUANTO DE PRINCIPIO A FIN
-- ===========================================================================
DO $n$
DECLARE v_after int; v_guard boolean; v_f text := '';
BEGIN
  SELECT count(*) INTO v_after
    FROM pg_trigger t
   WHERE t.tgrelid = to_regclass('public.reservations')
     AND NOT t.tgisinternal AND t.tgconstraint = 0
     AND (t.tgtype & 2) = 0 AND (t.tgtype & 64) = 0
     AND t.tgenabled <> 'D';
  IF v_after > 0 THEN
    v_f := v_f || format(' %s AFTER volvieron a quedar habilitados;', v_after);
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM pg_trigger t
     WHERE t.tgrelid = to_regclass('public.reservations')
       AND t.tgname  = '_00_guard_reservation_columns'
       AND NOT t.tgisinternal AND t.tgenabled = 'O') INTO v_guard;
  IF NOT v_guard THEN
    v_f := v_f || ' el guard quedo deshabilitado;';
  END IF;

  PERFORM set_config('t763.n2', CASE WHEN v_f = ''
    THEN 'PASS - ' || COALESCE(current_setting('t763.iso_n', true), '?')
         || ' AFTER deshabilitados todo el tiempo, '
         || COALESCE(current_setting('t763.iso_before', true), '?')
         || ' BEFORE activos, guard activo'
    ELSE 'FAIL -' || v_f END, true);
END $n$;

-- ===========================================================================
-- INFORME
-- ===========================================================================
SELECT * FROM (VALUES
  ('MODO','en que estado se ejecuto'                        , current_setting('t763.modo', true)),
  ('ISO ','triggers AFTER de reservations deshabilitados'   , COALESCE(current_setting('t763.iso_n', true),'?')
                                                             ||' -> '||COALESCE(current_setting('t763.iso_lista', true),'?')),
  ('A1  ','claims con sub y SIN clave role'                 , current_setting('t763.a1',   true)),
  ('A2  ','claims con role = cadena vacia'                  , current_setting('t763.a2',   true)),
  ('A3  ','claims con role desconocido'                     , current_setting('t763.a3',   true)),
  ('A4  ','sin request.jwt.claims, rol authenticated'       , current_setting('t763.a4',   true)),
  ('A5  ','INSERT directo de reserva "pagada"'              , current_setting('t763.a5',   true)),
  ('R1  ','regresion: cliente normal sigue bloqueado'       , current_setting('t763.r1',   true)),
  ('R2  ','regresion: dueno de grupo sigue bloqueado'       , current_setting('t763.r2',   true)),
  ('P1  ','positiva: break_type sigue editable'             , current_setting('t763.p1',   true)),
  ('P2  ','positiva: updated_at sigue editable'             , current_setting('t763.p2',   true)),
  ('P3  ','positiva: service_role sigue escribiendo'        , current_setting('t763.p3',   true)),
  ('P4  ','positiva: el backend interno sigue escribiendo'  , current_setting('t763.p4',   true)),
  ('E1  ','estatica: INVOKER, allowlist y capas 2-4'        , current_setting('t763.e1',   true)),
  ('E2  ','estatica: el claim de rol ya no decide'          , current_setting('t763.e2',   true)),
  ('F1  ','ningun dato economico cambio'                    , current_setting('t763.f1',   true)),
  ('N1  ','cero actividad hacia el exterior'                , current_setting('t763.n1',   true)),
  ('N2  ','el aislamiento aguanto de principio a fin'       , current_setting('t763.n2',   true))
) AS t(prueba, descripcion, resultado);

-- ===========================================================================
ROLLBACK;
-- ===========================================================================
-- Nada de lo anterior persiste: ni las escrituras de A1-A5, ni las de R1-R2,
-- ni las de P1-P4, NI LOS TRIGGERS DESHABILITADOS. ALTER TABLE ... DISABLE
-- TRIGGER es DDL transaccional, asi que el ROLLBACK los rehabilita todos. No
-- hay que rehabilitarlos a mano, y si la transaccion muriera por cualquier
-- motivo tampoco quedarian apagados.
--
-- COMO INTERPRETARLO
-- ------------------
--   MODO = VULNERABLE
--       A1 y A2 en FAIL        -> LO ESPERADO. Son las DOS unicas pruebas que
--                                 demuestran el agujero: claim de rol ausente
--                                 y claim de rol vacio. Si dieran PASS aqui,
--                                 el defecto no se estaria reproduciendo y la
--                                 corrida no sirve para validar sql/762.
--       A3 en PASS             -> LO ESPERADO. A3 es un CONTROL NEGATIVO: un
--                                 rol DESCONOCIDO no esta en la lista del
--                                 bypass, asi que el guard bloquea igual antes
--                                 y despues de 762. Medido en el cluster local
--                                 el 2026-10-23. Si A3 diera FAIL, el agujero
--                                 seria peor de lo diagnosticado -cualquier
--                                 cadena de rol valdria- y habria que reabrir
--                                 el analisis.
--       A4, A5                 -> PASS. RLS y la CAPA 3 los frenan por su
--                                 cuenta, sin depender del bypass.
--       R1, R2, P1-P4, E1, F1,
--       N1, N2                 -> PASS.
--       E2                     -> INFORMATIVO (dira que el fail-open sigue).
--
--   MODO = CORREGIDO
--       A1-A5, R1-R2, P1-P4, E1, E2, F1, N1 y N2 TODOS en PASS.
--       Cualquier FAIL en P* significa que la correccion rompio algo legitimo
--       y NO debe quedarse aplicada.
--
--   N1 o N2 en FAIL invalida la corrida COMPLETA, sea cual sea el modo: si el
--   aislamiento no aguanto, los resultados se midieron en un entorno que no
--   es el que este archivo describe.
--
-- POR QUE DESHABILITAR LOS AFTER NO FALSEA NINGUNA PRUEBA
-- -------------------------------------------------------
--   A1-A5, R1-R2  miden si el guard BLOQUEA. El guard es BEFORE y decide antes
--                 de que exista cualquier AFTER. Sin cambio.
--   P1-P2         miden si el guard PERMITE break_type y updated_at. Igual.
--   P3-P4         miden si service_role y postgres atraviesan la CAPA 1. El
--                 veredicto lo da el guard, no los AFTER.
--   E1-E2         son estaticas sobre el catalogo. No ejecutan nada.
--   F1            compara la huella de reservations. Los AFTER escriben en
--                 OTRAS tablas, asi que su ausencia no altera esta huella.
--   Y P8b/P8c abortan si el aislamiento hubiera apagado algun BEFORE o el
--   propio guard, que es el unico modo en que podria falsear algo.
--
-- LO QUE ESTE ARCHIVO NO PRUEBA
-- -----------------------------
--   - Si PostgREST llegaria a emitir un JWT sin claim de rol. Aqui el claim se
--     simula con set_config; que un token asi sea ACEPTABLE por la pasarela es
--     otra cuestion y no se mide desde SQL.
--   - El bypass de admin/admin_ops de la CAPA 2, que sigue intacto.
--   - El falso positivo numerico del jsonb (10 frente a 10.00).
--   - El flujo de transferencias manuales, que tiene su propia suite.
--   - El comportamiento de los triggers AFTER, que aqui se apagan a proposito.
--     Si alguna vez hay que probarlos, va en una suite aparte y con su propio
--     analisis de efectos externos.
-- ===========================================================================
