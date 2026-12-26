\set ON_ERROR_STOP on
\set ON_ERROR_ROLLBACK off
-- ===========================================================================
-- sql/764 ROLLBACK - ELIMINA LOS OBJETOS CREADOS POR sql/764
-- ===========================================================================
--
-- NO EJECUTAR salvo emergencia deliberada.
--
-- Deshace EXCLUSIVAMENTE lo que creo sql/764_subscription_tables.sql:
--
--     3 tablas:     subscription_receipts, subscription_incidents,
--                   subscription_service_map
--     5 funciones:  subscription_map_identity_guard,
--                   subscription_receipt_guard,
--                   subscription_incident_guard,
--                   subscription_no_truncate,
--                   subscription_touch_updated_at
--
-- Los 9 triggers, los 12 indices, las 3 politicas RLS, los 10 COMMENT y las
-- restricciones (claves primarias, CHECK, UNIQUE y las 5 claves foraneas: 2
-- internas y 3 hacia profiles) caen con sus tablas: no se enumeran uno a uno
-- porque DROP TABLE ya los elimina y enumerarlos solo abriria la puerta a
-- borrar de mas. El inventario esta aqui para que la simetria con sql/764 se
-- pueda verificar contando.
--
-- sql/764 no crea secuencias, tipos, vistas, buckets de almacenamiento ni
-- extensiones, y no concede ni un permiso, asi que este rollback no tiene
-- nada mas que eliminar ni nada que restaurar.
--
-- LO QUE ESTE ROLLBACK NO TOCA
-- ----------------------------
--   NO toca NINGUNA extension, y ya no hay nada que justificar al respecto:
--      desde D-24, sql/764 no crea ninguna. gen_random_uuid() es nativo de
--      PostgreSQL desde la version 13 y el proyecto exige 15 o superior
--      (sql/734:85-88 lo hace cumplir). Este rollback es por tanto
--      EXACTAMENTE simetrico con la migracion: elimina lo que ella creo, y
--      ella no creo ningun objeto compartido.
--      Si en alguna base pgcrypto estuviera instalada, es porque la instalo
--      otra cosa (sql/521:38, entre otras) y NO se toca: gen_random_uuid()
--      aparece en mas de 100 archivos de sql/, muchos como DEFAULT de clave
--      primaria. Una extension es un objeto compartido y su dueno no es la
--      migracion que la menciono.
--   NO toca payment_receipts, ni una columna, ni un indice, ni un trigger.
--   NO toca admin_pending_receipts() ni resolve_payment_receipt().
--   NO toca ninguna funcion de reservas.
--   NO toca Plus, ni Conekta, ni los retiros de grupos.
--   NO toca wallets, wallet_transactions ni idx_wt_reference_id.
--   NO toca las funciones de renovacion vigentes.
--   NO restaura ningun permiso: sql/764 no concedio ninguno.
--
-- SOBRE LA PERDIDA DE EVIDENCIA
-- -----------------------------
-- Este rollback SE NIEGA a correr si alguna de las tres tablas tiene filas.
-- No es una molestia: esas filas son evidencia financiera de cobros reales ya
-- hechos en Stripe, y DROP TABLE no dispara los triggers guardianes, asi que
-- se irian sin dejar rastro ni aviso.
--
-- Si de verdad hay que descartar esa evidencia, el camino es DELIBERADO y
-- queda escrito aqui: respaldar las filas fuera de la base, retirar a mano los
-- triggers guardianes (que son los que impiden DELETE), borrar las filas, y
-- solo entonces volver a correr este archivo. Tener que desmontar el guardian
-- a mano es exactamente la friccion que se busca.
--
-- POR QUE LAS PRECONDICIONES VAN DENTRO DE LA TRANSACCION
-- ------------------------------------------------------
-- Contar filas FUERA de la transaccion que elimina las tablas no sirve de
-- nada como garantia: entre el recuento y el DROP hay una ventana, y en esa
-- ventana el webhook puede insertar un recibo de un cobro real. El recuento
-- diria "cero filas" y el DROP se llevaria evidencia que ya existia.
--
-- Por eso el orden de este archivo es:
--
--   1. BEGIN
--   2. LOCK TABLE ... IN ACCESS EXCLUSIVE MODE NOWAIT, en las tres tablas que
--      existan, ANTES de contar nada
--   3. comprobaciones (dependencias y filas) con los bloqueos ya tomados
--   4. DROP de tablas y funciones
--   5. COMMIT
--
-- El recuento y el DROP quedan asi dentro de la misma transaccion Y bajo el
-- mismo bloqueo: nadie puede escribir, ni leer, en medio.
--
-- POR QUE ACCESS EXCLUSIVE Y POR QUE NOWAIT
-- -----------------------------------------
-- ACCESS EXCLUSIVE es el bloqueo mas fuerte y es EXACTAMENTE el que DROP TABLE
-- va a pedir de todos modos. Tomarlo al principio no agrega riesgo: lo quita,
-- porque adquiere en un orden fijo y conocido lo que si no se adquiriria a
-- mitad del trabajo. Y es el unico nivel que ademas excluye los SELECT, asi
-- que entre el recuento y el DROP no cabe ni una lectura inconsistente.
--
-- NOWAIT es deliberado, y la razon no es la prisa: una peticion de
-- ACCESS EXCLUSIVE que se queda esperando BLOQUEA DETRAS DE SI a todo el que
-- llegue despues, incluidos los lectores. Si alguien esta usando estas tablas,
-- esperar convertiria un rollback en una interrupcion de servicio. Con NOWAIT
-- el archivo falla en el acto, no elimina nada y dice quien esta usando la
-- tabla. Si en una emergencia se prefiere esperar, se quita la palabra NOWAIT
-- de forma consciente, sabiendo lo anterior.
--
-- QUE DEPENDENCIAS SE DETECTAN Y QUE NO
-- -------------------------------------
-- SE DETECTAN, por los catalogos (pg_depend), que es la fuente fiable:
--   - vistas y vistas materializadas que lean estas tablas
--   - claves foraneas de OTRAS tablas hacia estas
--   - triggers montados en OTRAS tablas que usen estas 5 funciones
--   - columnas generadas, DEFAULT y restricciones de otras tablas que las
--     referencien
--   - tipos, reglas y objetos de extension colgados de ellas
--   - cualquier otro dependiente catalogado: se informa con
--     pg_describe_object, asi que sale descrito aunque sea de una clase que
--     este archivo no haya previsto
--
-- NO SE DETECTAN DE FORMA FIABLE, y queda dicho sin adornos:
--   - el cuerpo de las funciones PL/pgSQL. PostgreSQL NO registra
--     dependencias de lo que una funcion plpgsql menciona en su cuerpo: se
--     resuelve al ejecutar, no al crear. Una funcion de sql/765 que escriba
--     estas tablas no deja NINGUNA fila en pg_depend.
--   - el SQL dinamico (EXECUTE format(...)), por la misma razon y con mas
--     motivo.
--   - lo que vive fuera de la base: edge functions, la aplicacion, clientes
--     de PostgREST, trabajos de pg_cron (su comando es texto).
--
-- Para el primer caso hay una comprobacion ADICIONAL y declaradamente
-- HEURISTICA: se busca el nombre de las tablas dentro de pg_proc.prosrc. Sirve
-- para el caso previsto (las funciones de sql/765 y sql/767, que las nombran
-- literalmente) y nada mas. No es una deteccion completa y no se presenta como
-- tal: una funcion que arme el nombre por concatenacion se le escapa.
--
-- La ultima barrera para todo lo anterior son los DROP SIN CASCADE. Si queda
-- cualquier dependencia catalogada que las comprobaciones no hayan previsto,
-- el DROP falla, la transaccion se aborta y no se elimina nada. Es la razon de
-- que no haya ni un CASCADE en este archivo, y no debe agregarse.
--
-- Las comprobaciones de dependencias son CONSERVADORAS a proposito: si alguna
-- clasifica como ajeno un objeto que en realidad es de las propias tablas, el
-- archivo se niega a correr y obliga a mirar. Un falso positivo cuesta una
-- revision; un falso negativo costaria evidencia financiera.
--
-- CONTRATO DE EJECUCION
-- ---------------------
--   - Transaccion UNICA que abarca precondiciones, DROP y postcondiciones: si
--     cualquier comprobacion falla, no se elimina absolutamente nada.
--   - Se ejecuta con psql o con un ejecutor que respete \set ON_ERROR_STOP.
--     Si se pega en un editor que ignore las meta-ordenes de psql, el BEGIN;
--     y el COMMIT; siguen haciendo el trabajo: un error dentro de la
--     transaccion la deja abortada y el COMMIT equivale a un ROLLBACK.
--   - Idempotente: si los objetos ya no existen, termina sin error. Las
--     tablas inexistentes no se bloquean ni se cuentan, y los DROP llevan
--     IF EXISTS.
--   - Se niega a correr si existe cualquier objeto POSTERIOR que dependa de
--     estas tablas (las funciones de sql/765 y siguientes). Primero se
--     revierte lo de arriba.
-- ===========================================================================

BEGIN;

-- ===========================================================================
-- PRECONDICIONES - DENTRO de la transaccion y DESPUES de los bloqueos
-- ===========================================================================
DO $pre$
DECLARE
  -- El orden de bloqueo es el MISMO que el orden de los DROP, y es un orden
  -- fijo: asi dos ejecuciones de este archivo no pueden entrelazarse en un
  -- abrazo mortal.
  v_orden   text[] := ARRAY['subscription_receipts',
                            'subscription_incidents',
                            'subscription_service_map'];
  v_t       text;
  v_n       bigint;
  v_total   bigint := 0;
  v_detalle text   := '';
  v_dep     text;
  v_oids    oid[];
  v_fnoids  oid[];
BEGIN
  -- -------------------------------------------------------------------------
  -- 0. BLOQUEOS PRIMERO. Antes de contar, antes de comprobar, antes de todo.
  --    ACCESS EXCLUSIVE es el mismo bloqueo que pedira DROP TABLE y el unico
  --    que tambien excluye lecturas. NOWAIT para no bloquear a los demas
  --    detras de nuestra peticion (ver el encabezado).
  -- -------------------------------------------------------------------------
  BEGIN
    FOREACH v_t IN ARRAY v_orden LOOP
      IF to_regclass('public.' || v_t) IS NOT NULL THEN
        EXECUTE format('LOCK TABLE public.%I IN ACCESS EXCLUSIVE MODE NOWAIT', v_t);
      END IF;
    END LOOP;
  EXCEPTION WHEN lock_not_available THEN
    RAISE EXCEPTION 'Pre 0: no se pudo bloquear public.% en ACCESS EXCLUSIVE sin esperar: alguien la esta usando ahora mismo. NO se elimino nada. Averigua quien (pg_stat_activity, pg_locks), espera a que termine y vuelve a intentarlo. Abortando.', v_t;
  END;

  -- Identidades resueltas UNA vez, ya bajo bloqueo. Si una tabla o funcion no
  -- existe, su hueco simplemente no entra en el arreglo: de ahi viene el
  -- comportamiento idempotente.
  SELECT COALESCE(array_agg(o), '{}'::oid[]) INTO v_oids FROM (
    SELECT to_regclass('public.subscription_receipts')::oid      AS o
    UNION ALL SELECT to_regclass('public.subscription_incidents')::oid
    UNION ALL SELECT to_regclass('public.subscription_service_map')::oid
  ) s WHERE s.o IS NOT NULL;

  SELECT COALESCE(array_agg(o), '{}'::oid[]) INTO v_fnoids FROM (
    SELECT to_regprocedure('public.subscription_map_identity_guard()')::oid AS o
    UNION ALL SELECT to_regprocedure('public.subscription_receipt_guard()')::oid
    UNION ALL SELECT to_regprocedure('public.subscription_incident_guard()')::oid
    UNION ALL SELECT to_regprocedure('public.subscription_no_truncate()')::oid
    UNION ALL SELECT to_regprocedure('public.subscription_touch_updated_at()')::oid
  ) s WHERE s.o IS NOT NULL;

  IF cardinality(v_oids) = 0 AND cardinality(v_fnoids) = 0 THEN
    RAISE NOTICE 'Pre: no queda ningun objeto de sql/764. Nada que revertir.';
  END IF;

  -- -------------------------------------------------------------------------
  -- 1. DEPENDENCIAS CATALOGADAS sobre las TABLAS.
  --    Se pregunta a pg_depend, que es la fuente fiable, y NO a nombres de
  --    tabla ni a textos. Se excluyen los dependientes que son de las propias
  --    tablas y que caeran con ellas: su tipo compuesto, sus indices, sus
  --    restricciones, sus triggers, sus politicas y sus DEFAULT.
  --    Lo que sobreviva a esa exclusion es AJENO y bloquea el rollback.
  -- -------------------------------------------------------------------------
  WITH mios AS (
    SELECT unnest(v_oids) AS reloid
  ),
  propios AS (
    SELECT 'pg_class'::regclass::oid AS classid, m.reloid AS objid FROM mios m
    UNION ALL
    SELECT 'pg_class'::regclass::oid, i.indexrelid
      FROM pg_index i JOIN mios m ON m.reloid = i.indrelid
    UNION ALL
    SELECT 'pg_constraint'::regclass::oid, c.oid
      FROM pg_constraint c JOIN mios m ON m.reloid = c.conrelid
    UNION ALL
    SELECT 'pg_trigger'::regclass::oid, t.oid
      FROM pg_trigger t JOIN mios m ON m.reloid = t.tgrelid
    UNION ALL
    SELECT 'pg_policy'::regclass::oid, pol.oid
      FROM pg_policy pol JOIN mios m ON m.reloid = pol.polrelid
    UNION ALL
    SELECT 'pg_attrdef'::regclass::oid, ad.oid
      FROM pg_attrdef ad JOIN mios m ON m.reloid = ad.adrelid
    UNION ALL
    SELECT 'pg_type'::regclass::oid, ty.oid
      FROM pg_type ty JOIN mios m ON m.reloid = ty.typrelid
  )
  -- pg_describe_object da una descripcion legible de CUALQUIER clase de
  -- objeto, incluidas las que este archivo no previo. Por eso el informe sirve
  -- aunque aparezca algo inesperado.
  SELECT string_agg(DISTINCT pg_describe_object(d.classid, d.objid, d.objsubid), ' | ')
    INTO v_dep
    FROM pg_depend d
    JOIN mios m ON m.reloid = d.refobjid
   WHERE d.refclassid = 'pg_class'::regclass
     AND d.deptype IN ('n', 'a', 'i')
     AND NOT EXISTS (SELECT 1 FROM propios p
                      WHERE p.classid = d.classid AND p.objid = d.objid);

  IF v_dep IS NOT NULL THEN
    RAISE EXCEPTION 'Pre 1: hay objetos AJENOS que dependen de las tablas a eliminar: %. NO se elimino nada. Revierte primero lo que los creo. Abortando.', v_dep;
  END IF;

  -- -------------------------------------------------------------------------
  -- 2. DEPENDENCIAS CATALOGADAS sobre las FUNCIONES.
  --    Caso real que esto atrapa: alguien monto subscription_touch_updated_at
  --    en OTRA tabla. Si se eliminara la funcion, ese trigger quedaria roto.
  --    Se excluyen solo los triggers de nuestras propias tres tablas.
  -- -------------------------------------------------------------------------
  SELECT string_agg(DISTINCT pg_describe_object(d.classid, d.objid, d.objsubid), ' | ')
    INTO v_dep
    FROM pg_depend d
   WHERE d.refclassid = 'pg_proc'::regclass
     AND d.refobjid = ANY (v_fnoids)
     AND d.deptype IN ('n', 'a', 'i')
     AND NOT (d.classid = 'pg_trigger'::regclass
              AND EXISTS (SELECT 1 FROM pg_trigger t
                           WHERE t.oid = d.objid AND t.tgrelid = ANY (v_oids)));

  IF v_dep IS NOT NULL THEN
    RAISE EXCEPTION 'Pre 2: hay objetos AJENOS que dependen de las 5 funciones a eliminar: %. NO se elimino nada. Abortando.', v_dep;
  END IF;

  -- -------------------------------------------------------------------------
  -- 3. COMPROBACION HEURISTICA, no catalogada, y asi se declara.
  --    PostgreSQL NO registra dependencias del cuerpo de una funcion plpgsql:
  --    se resuelve al ejecutar, no al crear. Las funciones de sql/765 y
  --    sql/767 no dejan NI UNA fila en pg_depend. Esta busqueda de texto
  --    cubre ese caso concreto porque nombran las tablas literalmente, y NO
  --    es una deteccion completa: una funcion que arme el nombre por
  --    concatenacion se le escapa. La barrera final para eso son los DROP sin
  --    CASCADE.
  -- -------------------------------------------------------------------------
  SELECT string_agg(p.proname, ', ' ORDER BY p.proname) INTO v_dep
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.prosrc ~ 'subscription_(receipts|incidents|service_map)'
     AND p.proname NOT IN ('subscription_map_identity_guard', 'subscription_receipt_guard',
                           'subscription_incident_guard', 'subscription_no_truncate',
                           'subscription_touch_updated_at');
  IF v_dep IS NOT NULL THEN
    RAISE EXCEPTION 'Pre 3: estas funciones mencionan las tablas a eliminar en su cuerpo: %. Revierte sql/765 y siguientes ANTES de este archivo. NO se elimino nada. Abortando.', v_dep;
  END IF;

  -- -------------------------------------------------------------------------
  -- 4. LAS TABLAS DEBEN ESTAR VACIAS.
  --    Este recuento vale como garantia PORQUE se hace despues del bloqueo y
  --    en la misma transaccion que el DROP: nadie puede insertar entre esta
  --    linea y la eliminacion. Hecho fuera de la transaccion no garantizaria
  --    nada.
  -- -------------------------------------------------------------------------
  FOREACH v_t IN ARRAY v_orden LOOP
    IF to_regclass('public.' || v_t) IS NOT NULL THEN
      EXECUTE format('SELECT count(*) FROM public.%I', v_t) INTO v_n;
      v_total := v_total + v_n;
      IF v_n > 0 THEN
        v_detalle := v_detalle || format('%s: %s filas. ', v_t, v_n);
      END IF;
    END IF;
  END LOOP;

  IF v_total > 0 THEN
    RAISE EXCEPTION 'Pre 4: hay % filas de evidencia financiera. %Este rollback NO las borra. Respaldalas fuera de la base, retira a mano los triggers guardianes, borra las filas de forma deliberada y vuelve a correr este archivo. NO se elimino nada. Abortando.',
      v_total, v_detalle;
  END IF;

  -- -------------------------------------------------------------------------
  -- 5. CENSO DE EXTENSIONES por FIRMA ESTRUCTURADA, para que la postcondicion
  --    3 pueda comprobar que NINGUNA cambio durante este rollback.
  --
  --    Se guarda nombre, version y esquema de cada una en un jsonb, NO un
  --    conteo y NO una cadena con separadores. Las dos alternativas estaban
  --    mal:
  --
  --    Un CONTEO no es una identidad y dejaba cuatro huecos reales: un
  --    INTERCAMBIO (se elimina una y se crea otra) no cambia el total; un
  --    ALTER EXTENSION ... UPDATE tampoco; y un ALTER EXTENSION ... SET
  --    SCHEMA tampoco, siendo justamente el que podria romper la resolucion
  --    de gen_random_uuid() en funciones con search_path fijado.
  --
  --    Una CADENA concatenada con separadores seria ambigua: si un nombre,
  --    una version o un esquema contuviera el separador, dos censos distintos
  --    podrian producir el mismo texto. jsonb_build_array delimita cada campo
  --    por estructura, no por caracteres, y jsonb normaliza su
  --    representacion, asi que la comparacion es determinista. El ORDER BY
  --    extname la hace total: pg_extension tiene unicidad por extname.
  --
  --    La comparacion detecta ALTAS, BAJAS, INTERCAMBIOS, CAMBIOS DE VERSION
  --    y MOVIMIENTOS DE ESQUEMA, porque la igualdad de arreglos jsonb es
  --    elemento a elemento y sensible al orden.
  --
  --    Lo que sigue sin cubrir, dicho sin adornos: lo que haga OTRA SESION
  --    (pg_extension se lee en nuestro snapshot, y en READ COMMITTED una
  --    creacion ajena ya confirmada provocaria un aborto espurio atribuido a
  --    este archivo; el desenlace es el seguro, no se elimina nada), los
  --    objetos de DENTRO de una extension, y un DROP EXTENSION que alguien
  --    colocara ANTES de este censo editando el archivo.
  --
  --    Se guarda en una variable de configuracion con is_local = true, es
  --    decir LOCAL A ESTA TRANSACCION: desaparece sola al terminar, no toca
  --    ninguna tabla y no deja rastro en la base. Es la unica forma de que el
  --    bloque de postcondiciones conozca el estado ANTERIOR sin escribir
  --    datos en ningun sitio.
  -- -------------------------------------------------------------------------
  PERFORM set_config('rollback764.ext_firma',
    COALESCE((SELECT jsonb_agg(jsonb_build_array(e.extname, e.extversion, n.nspname)
                               ORDER BY e.extname)
                FROM pg_extension e
                JOIN pg_namespace n ON n.oid = e.extnamespace), '[]'::jsonb)::text,
    true);
  PERFORM set_config('rollback764.pgcrypto',
                     CASE WHEN EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pgcrypto')
                          THEN 'si' ELSE 'no' END, true);

  RAISE NOTICE 'Precondiciones 0-5 OK. Bloqueos tomados, sin dependencias ajenas, tablas vacias, % extensiones censadas por firma.',
    (SELECT count(*) FROM pg_extension);
END $pre$;

-- Orden obligado por las claves foraneas: subscription_receipts apunta a
-- subscription_service_map, asi que el recibo cae primero. subscription_
-- incidents no apunta a nada (a proposito). El mapeo, con su clave foranea a
-- si mismo, cae al final. Es el mismo orden en que se tomaron los bloqueos.
--
-- SIN CASCADE, y es la ultima barrera: si quedara cualquier dependencia
-- catalogada que las precondiciones no previeron, esto falla, la transaccion
-- se aborta y no se elimina nada. No agregar CASCADE.
DROP TABLE IF EXISTS public.subscription_receipts;
DROP TABLE IF EXISTS public.subscription_incidents;
DROP TABLE IF EXISTS public.subscription_service_map;

-- Las funciones, despues de las tablas que las usaban como triggers.
-- Sin CASCADE: si algo las siguiera usando, es mejor que falle aqui.
DROP FUNCTION IF EXISTS public.subscription_map_identity_guard();
DROP FUNCTION IF EXISTS public.subscription_receipt_guard();
DROP FUNCTION IF EXISTS public.subscription_incident_guard();
DROP FUNCTION IF EXISTS public.subscription_no_truncate();
DROP FUNCTION IF EXISTS public.subscription_touch_updated_at();

-- ===========================================================================
-- POSTCONDICIONES - todavia dentro de la misma transaccion, antes del COMMIT
-- ===========================================================================
DO $post$
DECLARE
  v_t     text;
  v_firma jsonb;
BEGIN
  -- 1. Se fue todo lo que creo sql/764.
  FOREACH v_t IN ARRAY ARRAY['subscription_service_map', 'subscription_receipts', 'subscription_incidents'] LOOP
    IF to_regclass('public.' || v_t) IS NOT NULL THEN
      RAISE EXCEPTION 'Post 1: sigue existiendo public.%. Abortando.', v_t;
    END IF;
  END LOOP;

  FOREACH v_t IN ARRAY ARRAY['public.subscription_map_identity_guard()',
                             'public.subscription_receipt_guard()',
                             'public.subscription_incident_guard()',
                             'public.subscription_no_truncate()',
                             'public.subscription_touch_updated_at()'] LOOP
    IF to_regprocedure(v_t) IS NOT NULL THEN
      RAISE EXCEPTION 'Post 1b: sigue existiendo %. Abortando.', v_t;
    END IF;
  END LOOP;

  -- 2. NO se fue nada de mas. Esto es la mitad del valor de este archivo.
  IF to_regclass('public.payment_receipts') IS NULL THEN
    RAISE EXCEPTION 'Post 2: desaparecio payment_receipts. Abortando.';
  END IF;
  IF to_regclass('public.wallets') IS NULL OR to_regclass('public.wallet_transactions') IS NULL THEN
    RAISE EXCEPTION 'Post 2b: desaparecio wallets o wallet_transactions. Abortando.';
  END IF;
  IF to_regclass('public.withdrawals') IS NULL OR to_regclass('public.group_wallets') IS NULL THEN
    RAISE EXCEPTION 'Post 2c: desaparecio withdrawals o group_wallets (retiros de grupos). Abortando.';
  END IF;
  IF to_regclass('public.advertisements') IS NULL THEN
    RAISE EXCEPTION 'Post 2d: desaparecio advertisements. Abortando.';
  END IF;

  -- 3. NINGUNA EXTENSION CAMBIO durante este rollback: ni desaparecio, ni
  --    aparecio, ni se intercambio, ni cambio de version, ni se movio de
  --    esquema.
  --
  --    La proteccion se conserva y ademas se refuerza dos veces. Antes se
  --    comprobaba "pgcrypto sigue instalada", lo que daba por supuesto que lo
  --    estaba; con D-24 sql/764 ya no la crea, asi que en una base donde nunca
  --    estuvo esa comprobacion habria abortado el rollback sin motivo. Y un
  --    conteo, que fue el primer reemplazo, no distingue un intercambio ni un
  --    cambio de version ni un cambio de esquema.
  --
  --    Lo que se compara ahora es la FIRMA ESTRUCTURADA completa (nombre,
  --    version y esquema de cada extension), tomada al empezar y recalculada
  --    aqui, dentro de la misma transaccion.
  IF current_setting('rollback764.ext_firma', true) IS NULL THEN
    RAISE EXCEPTION 'Post 3: no se registro el censo de extensiones en las precondiciones. No se puede garantizar que no cambio ninguna. Abortando.';
  END IF;
  v_firma := COALESCE((SELECT jsonb_agg(jsonb_build_array(e.extname, e.extversion, n.nspname)
                                        ORDER BY e.extname)
                         FROM pg_extension e
                         JOIN pg_namespace n ON n.oid = e.extnamespace), '[]'::jsonb);
  IF v_firma <> current_setting('rollback764.ext_firma')::jsonb THEN
    RAISE EXCEPTION 'Post 3: las extensiones CAMBIARON durante este rollback. Antes: %. Ahora: %. Este archivo NO debe crear, eliminar, actualizar ni mover ninguna: son objetos compartidos de toda la base. Abortando.',
      current_setting('rollback764.ext_firma'), v_firma::text;
  END IF;

  -- 3b. Y si pgcrypto estaba instalada, sigue estandolo: gen_random_uuid()
  --     aparece en mas de 100 archivos de sql/, muchos como DEFAULT de clave
  --     primaria. El censo de arriba ya lo cubre; esto lo deja nombrado.
  IF current_setting('rollback764.pgcrypto', true) = 'si'
     AND NOT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pgcrypto') THEN
    RAISE EXCEPTION 'Post 3b: pgcrypto estaba instalada al empezar y ya no esta. gen_random_uuid() dejaria de existir en toda la base. Abortando.';
  END IF;

  -- 4. Las funciones de renovacion vigentes y el guardian de reservas siguen
  --    donde estaban: este rollback no debe haberlos tocado.
  -- Por NOMBRE y no por firma completa: las firmas de estas funciones tienen
  -- parametros con DEFAULT y to_regprocedure los ignora, asi que fijar una
  -- firma aqui produciria un fallo espurio.
  IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                  WHERE n.nspname = 'public' AND p.proname = 'resolve_payment_receipt') THEN
    RAISE EXCEPTION 'Post 4: desaparecio resolve_payment_receipt. Abortando.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                  WHERE n.nspname = 'public' AND p.proname = 'admin_pending_receipts') THEN
    RAISE EXCEPTION 'Post 4b: desaparecio admin_pending_receipts. Abortando.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                  WHERE n.nspname = 'public' AND p.proname = 'renew_recommendation_subscription') THEN
    RAISE EXCEPTION 'Post 4c: desaparecio renew_recommendation_subscription. Abortando.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                  WHERE n.nspname = 'public' AND p.proname = 'renew_sponsored_subscription') THEN
    RAISE EXCEPTION 'Post 4d: desaparecio renew_sponsored_subscription. Abortando.';
  END IF;

  RAISE NOTICE 'Rollback de sql/764 completo. Se eliminaron 3 tablas y 5 funciones, y nada mas.';
END $post$;

COMMIT;

-- ===========================================================================
-- DESPUES DE REVERTIR
-- ===========================================================================
-- El sistema queda exactamente como antes de sql/764. Las renovaciones de
-- Destacados y Recomendados siguen con el defecto original sin corregir: el
-- credito dentro del ciclo FOR sobre administradores, el marcador de
-- idempotencia dentro del ciclo en la rama sponsored, y el ON CONFLICT contra
-- un indice parcial no inferible. Revertir esta fase no empeora nada, pero
-- tampoco arregla nada.
--
-- Los bloqueos ACCESS EXCLUSIVE se liberan en el COMMIT (o en el ROLLBACK si
-- algo fallo). No queda nada que soltar a mano.
-- ===========================================================================
