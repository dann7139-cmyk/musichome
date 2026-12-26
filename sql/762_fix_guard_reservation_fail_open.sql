\set ON_ERROR_STOP on
\set ON_ERROR_ROLLBACK off
-- (D-2, 2026-11-03) Las dos lineas de arriba son DELIBERADAMENTE las dos
-- primeras del archivo, antes de todo comentario: asi ninguna insercion futura
-- en el encabezado puede quedar por delante de ellas y correr sin
-- ON_ERROR_STOP. El contrato completo y sus limitaciones estan mas abajo, en
-- la seccion "CONTRATO DE EJECUCION".
-- ===========================================================================
-- sql/762 - CORRIGE EL FAIL-OPEN DE guard_reservation_columns()
-- ===========================================================================
--
-- EN REVISION - NO EJECUTAR hasta autorizacion explicita.
--
-- CAMBIO MINIMO. Una sola decision cambia: la CAPA 1 del guard deja de leer el
-- claim de rol del JWT y pasa a depender SOLO de current_user. Nada mas.
--
--   NO toca la allowlist (break_type, updated_at).
--   NO toca el bypass de admin/admin_ops de la CAPA 2.
--   NO toca el rechazo de INSERT directo de la CAPA 3.
--   NO toca la comparacion OLD/NEW de la CAPA 4.
--   NO toca el nombre de la funcion, el trigger, la cabecera ni el search_path.
--   NO toca ninguna otra funcion, permiso, politica, tabla ni trigger.
--   NO revoca ni concede ningun permiso.
--   NO cambia ninguna regla de negocio, precio, comision ni payout.
--   NO toca group_payment_requests, group_reservation_payments ni el flujo de
--      transferencias manuales.
--
-- EL DEFECTO
-- ----------
-- sql/746 decidia el bypass de backend con DOS ramas unidas por OR: una leia
-- el claim de rol del JWT (pasado por un COALESCE a cadena vacia) y lo
-- comparaba contra una lista que INCLUIA la cadena vacia; la otra miraba
-- current_user. Resultado: un claim de rol ausente o vacio equivalia a
-- "backend autorizado", y el guard devolvia NEW sin revisar ni una columna.
--
-- Los literales de ese patron no se reproducen en este archivo a proposito:
-- la postcondicion los busca dentro del cuerpo de la funcion.
--
-- CONFIRMADO EN PRODUCCION el 2026-10-23: la funcion instalada contenia el
-- patron, y md5(prosrc) = 54a54a81b81e3b0b46617538e56f9834, identico byte a
-- byte al cuerpo de sql/746 en este repositorio.
--
-- POR QUE ESTE PATRON Y NO OTRO
-- -----------------------------
-- No se invento nada. sql/759 ya habia diagnosticado este mismo fail-open por
-- escrito, y su guard_wallet_direct_writes resuelve el bypass con current_user
-- a secas. Esta migracion lleva ese patron, ya presente en el proyecto, a
-- guard_reservation_columns.
--
-- current_user es el rol EFECTIVO de Postgres: no viaja en el token y quien
-- llama no lo puede influir. El claim de rol si.
--
-- QUE NO CIERRA, dicho en claro
-- -----------------------------
--   - El bypass de admin/admin_ops de la CAPA 2 sigue intacto. sql/746 lo
--     declara TEMPORAL; apretarlo es una etapa aparte y deliberada.
--   - El alcance por pais de admin_ops sigue sin aplicarse en el guard.
--   - reservations sigue con UPDATE de tabla para anon y authenticated y CERO
--     ACL por columna (verificado 2026-10-23): el guard sigue siendo la UNICA
--     capa de columna. La segunda capa es sql/697 y sigue pendiente.
--   - El mismo patron existe en OCHO funciones mas, siete de ellas de pago o
--     suscripcion. Este archivo NO las toca.
--
-- Pruebas:  sql/763 (autorrevertible, termina en ROLLBACK).
--
-- ROLLBACK DE EMERGENCIA                              (D-4, 2026-11-03)
-- ---------------------------------------------------------------------
--   Artefacto CORRECTO, y el unico valido para revertir sql/762:
--     s1-aislado/rollback_privado/guard_reservation_columns_PREVIO_20261026.sql
--     SHA-256 8605d624fed65631b9c8c9b7e02b62c03b0881891036607c5c377925469b343e
--
--   La referencia que ocupaba esta linea apuntaba a
--   "762_fix_guard_reservation_fail_open_ROLLBACK.sql", archivo que NO EXISTE
--   en ningun punto del arbol. Corregido por D-4.
--
--   ATENCION, y no se suaviza:
--     - Es un rollback DE EMERGENCIA. NO es un mecanismo rutinario de
--       reversion.
--     - RESTAURA EL CUERPO VULNERABLE anterior: REINTRODUCE EL FAIL-OPEN.
--     - Exige autorizacion INDEPENDIENTE del responsable de incidentes
--       designado. Sin ese responsable designado NO hay autoridad para
--       revertir.
--     - Si se ejecuta, abre un incidente de seguridad CON PLAZO, no un estado
--       estable.
--
--   *** PROHIBIDO como rollback de sql/762 ***
--     sql/746_guard_reservation_columns_ROLLBACK.sql
--     Hace DROP TRIGGER + DROP FUNCTION: ELIMINA el guard en lugar de
--     restaurar un cuerpo, y dejaria reservations con sus 126 columnas sin
--     NINGUNA capa de columna. Es el rollback de sql/746, que es otra cosa.
--     Y no se detendria por si solo: no comprueba que cuerpo esta instalado.
--
--   Este archivo NO reproduce el cuerpo vulnerable y NO incorpora ningun
--   mecanismo de ejecucion automatica del rollback, a proposito.
--
-- CONTRATO DE EJECUCION                               (D-2, 2026-11-03)
-- ---------------------------------------------------------------------
--   Disenado para psql, y SOLO para psql:
--
--     psql -X -v ON_ERROR_STOP=1 -v ON_ERROR_ROLLBACK=off \
--          -v destino=produccion  -f sql/762_fix_guard_reservation_fail_open.sql
--
--   -X es OBLIGATORIO: ignora ~/.psqlrc, que podria reintroducir
--   ON_ERROR_ROLLBACK=on por debajo sin que el operador lo sepa.
--
--   LIMITACION, dicha en claro: las instrucciones \set de abajo son del
--   CLIENTE psql. NO son controles efectivos en otro cliente SQL.
--     - Un cliente que ignore las instrucciones con barra invertida las
--       descarta EN SILENCIO, y con ellas la compuerta de destino, que
--       depende de :destino.
--     - El editor SQL de Supabase, los drivers que parten el archivo por ';'
--       y cualquier cliente con autocommit quedan FUERA del contrato.
--     - El agrupador en modo transaccion (puerto 6543) queda fuera: exigase
--       conexion DIRECTA o agrupador en modo sesion.
--     - ON_ERROR_STOP y ON_ERROR_ROLLBACK NO son legibles desde SQL: este
--       archivo no puede asertarlos. Solo los deja en el acta con \echo.
--       Su verificacion es HUMANA, sobre el acta.
--
--   CUADRANTE INSEGURO que el \set de abajo evita: con ON_ERROR_STOP=off (el
--   valor POR OMISION de psql) Y ON_ERROR_ROLLBACK=on, un RAISE de
--   precondicion revierte solo su propio bloque, la transaccion SOBREVIVE y
--   el COMMIT CONFIRMA. Es el unico de los cuatro cuadrantes en que las ocho
--   precondiciones no protegen nada.
-- ===========================================================================

\echo '--- sql/762 | contrato de ejecucion, para el acta ---'
\echo 'ON_ERROR_STOP     =' :ON_ERROR_STOP
\echo 'ON_ERROR_ROLLBACK =' :ON_ERROR_ROLLBACK

\if :{?destino}
\else
\echo '*** ABORTADO: falta -v destino=<produccion|laboratorio>. ***'
\quit
\endif

\echo 'destino declarado =' :destino

BEGIN;

-- Prueba de que esto corre DENTRO de una transaccion explicita. SAVEPOINT
-- falla con 25P01 fuera de una, asi que si el BEGIN se perdiera (un ejecutor
-- que trocee el archivo, autocommit) el archivo muere aqui en vez de dejar la
-- funcion reemplazada sin que sus postcondiciones se hayan comprobado.
SAVEPOINT s762_en_transaccion;
RELEASE SAVEPOINT s762_en_transaccion;

-- CREATE OR REPLACE FUNCTION toma ACCESS EXCLUSIVE sobre la funcion, que
-- dispara en CADA escritura de reservations. Con estos limites, si otra sesion
-- la tiene tomada nos rendimos en 5 s en vez de encolarnos.
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

-- ===========================================================================
-- D-1 - COMPUERTA DE DESTINO. SEIS BARRERAS.          (D-1, 2026-11-03)
-- ===========================================================================
-- Va DENTRO de la transaccion y ANTES de cualquier modificacion persistente:
-- el primer DDL de este archivo es el CREATE OR REPLACE FUNCTION de mas
-- abajo, y el COMMIT es la ultima sentencia. Un RAISE aqui aborta la
-- transaccion, y ni el DDL ni el COMMIT se alcanzan.
--
-- FALLA CERRADO:
--   - :destino sin definir .............. el archivo muere ANTES del BEGIN.
--   - :destino no reconocido ............ RAISE aqui.
--   - cualquier barrera que no coincida .. RAISE aqui.
--   - NO hay manejador EXCEPTION que trague. El unico que existe, el de la
--     lectura de pg_control_system(), RELANZA.
--
-- LAS SEIS BARRERAS, y que verifica cada una:
--   B1  system_identifier ... identificador del cluster, leido de
--                             pg_control_system(). Se exige la lista BLANCA
--                             del destino declarado Y la lista NEGRA del otro
--                             destino conocido.
--   B2  data_directory ...... ruta del directorio de datos del servidor.
--   B3  current_database() .. nombre de la base.
--   B4  port ................ puerto en el que escucha el servidor.
--   B5  inet_server_addr() .. extremo de red del servidor.
--   B6  centinela s1_control.identidad ... DEBE existir con exactamente 1
--                             fila en laboratorio, y DEBE estar AUSENTE en
--                             produccion.
--
-- :destino NO es una barrera tecnica. Es la CONFIRMACION OPERATIVA del
-- operador, y lo que selecciona que juego de valores se exige. Su valor no
-- procede del servidor: procede de quien teclea el comando. Acredita
-- INTENCION, no identidad.
--
-- *** LIMITACION SOBRE CLONES FISICOS - NO SE DECLARA RESUELTA ***
-- ----------------------------------------------------------------
-- system_identifier NO distingue produccion de un clon fisico suyo. Se
-- conserva IDENTICO en pg_basebackup, en una restauracion PITR, en una
-- replica de streaming, en una replica promovida y en cualquier copia del
-- directorio de datos. Solo initdb y pg_resetwal -f lo cambian.
--
-- B2, B3, B4 y B5 tampoco lo distinguen: un clon puede reproducir la ruta del
-- directorio de datos, el nombre de la base, el puerto y el extremo de red.
--
-- Por tanto, y sin suavizarlo: un clon fisico de produccion, NO en
-- recuperacion, alcanzable con credenciales de escritura e invocado con
-- :destino=produccion, es INDISTINGUIBLE de produccion para esta compuerta.
-- EL RIESGO DE CLON FISICO NO QUEDA RESUELTO POR INCORPORAR ESTA COMPUERTA.
--
-- CONTROLES OPERATIVOS NECESARIOS, fuera del alcance de este archivo:
--   1. Las credenciales de escritura de produccion NO se usan NUNCA contra un
--      clon. Un clon se abre con un rol de SOLO LECTURA, creado para el.
--      Es el unico control que de verdad mitiga este riesgo.
--   2. Rotar la contrasena del rol de escritura inmediatamente despues de
--      cualquier restauracion a un entorno que no sea produccion.
--   3. El clon nace con acceso de red restringido al unico host que lo
--      analiza, nunca abierto al mismo rango que produccion.
--   4. Separacion de credenciales por entorno en el gestor de secretos.
--   5. Procedimiento de restauracion escrito, con los controles 1 a 4 como
--      pasos obligatorios y casilla de verificacion firmada.
--   6. Ninguna restauracion permanece accesible mas tiempo del necesario:
--      ventana declarada y destruccion verificada.
--
-- NO ANADIDO A PROPOSITO: pg_is_in_recovery() = false descartaria replicas y
-- standbys EN recuperacion, pero NO una replica PROMOVIDA, que es el caso que
-- importa. La autorizacion es de SEIS barreras; anadir una septima requiere
-- una decision nueva.
-- ===========================================================================
DO $destino$
DECLARE
  v_destino    text := :'destino';
  v_sysid      text;
  v_datadir    text;
  v_db         text;
  v_port       text;
  v_addr       text;
  v_centinela  int;
  -- Identidades conocidas y auditadas. No se amplian sobre la marcha.
  k_sysid_prod text := '7581440907192989109';
  k_sysid_lab  text := '7699894214985087332';
BEGIN
  -- Lectura de pg_control_system(): el UNICO manejador EXCEPTION de esta
  -- compuerta, y RELANZA. No traga el error.
  BEGIN
    SELECT system_identifier::text INTO v_sysid FROM pg_control_system();
  EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION
      'D-1/B1: no se pudo leer pg_control_system() (%). Sin identificador de cluster no se continua. Abortando.',
      SQLERRM;
  END;

  v_datadir := current_setting('data_directory');
  v_db      := current_database();
  v_port    := current_setting('port');
  v_addr    := coalesce(host(inet_server_addr()), '');

  IF v_destino = 'produccion' THEN

    IF v_sysid = k_sysid_lab THEN
      RAISE EXCEPTION 'D-1/B1: se declaro PRODUCCION pero el cluster es el LABORATORIO (sysid %). Abortando.', v_sysid;
    END IF;
    IF v_sysid <> k_sysid_prod THEN
      RAISE EXCEPTION 'D-1/B1: sysid % no es el de produccion y no es un cluster conocido. Abortando.', v_sysid;
    END IF;
    IF v_datadir <> '/var/lib/postgresql/data' THEN
      RAISE EXCEPTION 'D-1/B2: data_directory es "%" y se esperaba "/var/lib/postgresql/data". Abortando.', v_datadir;
    END IF;
    IF v_db <> 'postgres' THEN
      RAISE EXCEPTION 'D-1/B3: la base es "%" y se esperaba "postgres". Abortando.', v_db;
    END IF;
    IF v_port <> '5432' THEN
      RAISE EXCEPTION 'D-1/B4: el puerto es "%" y se esperaba "5432" (conexion DIRECTA o agrupador en modo sesion, nunca el agrupador en modo transaccion). Abortando.', v_port;
    END IF;
    IF v_addr = '127.0.0.1' THEN
      RAISE EXCEPTION 'D-1/B5: el servidor escucha en 127.0.0.1: es una instancia local, no produccion. Abortando.';
    END IF;
    IF to_regclass('s1_control.identidad') IS NOT NULL THEN
      RAISE EXCEPTION 'D-1/B6: existe s1_control.identidad, que es el centinela del LABORATORIO. Este no es produccion. Abortando.';
    END IF;

  ELSIF v_destino = 'laboratorio' THEN

    IF v_sysid = k_sysid_prod THEN
      RAISE EXCEPTION 'D-1/B1: *** se declaro LABORATORIO pero el cluster es PRODUCCION (sysid %). ABORTANDO. ***', v_sysid;
    END IF;
    IF v_sysid <> k_sysid_lab THEN
      RAISE EXCEPTION 'D-1/B1: sysid % no es el del laboratorio y no es un cluster conocido. Abortando.', v_sysid;
    END IF;
    IF v_datadir <> 'C:/pgdata-s1' THEN
      RAISE EXCEPTION 'D-1/B2: data_directory es "%" y se esperaba "C:/pgdata-s1". Podria ser un ensayo de recuperacion. Abortando.', v_datadir;
    END IF;
    IF v_db <> 'postgres' THEN
      RAISE EXCEPTION 'D-1/B3: la base es "%" y se esperaba "postgres". Abortando.', v_db;
    END IF;
    IF v_port <> '5433' THEN
      RAISE EXCEPTION 'D-1/B4: el puerto es "%" y se esperaba "5433". Abortando.', v_port;
    END IF;
    IF v_addr <> '127.0.0.1' THEN
      RAISE EXCEPTION 'D-1/B5: el servidor escucha en "%" y se esperaba 127.0.0.1. Abortando.', v_addr;
    END IF;
    IF to_regclass('s1_control.identidad') IS NULL THEN
      RAISE EXCEPTION 'D-1/B6: falta el centinela s1_control.identidad del laboratorio. Abortando.';
    END IF;
    SELECT count(*) INTO v_centinela FROM s1_control.identidad;
    IF v_centinela <> 1 THEN
      RAISE EXCEPTION 'D-1/B6: s1_control.identidad tiene % filas y se esperaba exactamente 1. Abortando.', v_centinela;
    END IF;

  ELSE
    RAISE EXCEPTION
      'D-1: destino declarado "%" no reconocido. Valores admitidos: produccion, laboratorio. Abortando.',
      v_destino;
  END IF;

  RAISE NOTICE 'D-1 OK - seis barreras superadas para destino "%".', v_destino;
  RAISE NOTICE 'D-1 AVISO - esto NO descarta un clon fisico de produccion. Ver la nota de clones de este archivo.';
END
$destino$;

-- ===========================================================================
-- PRECONDICIONES - el mundo debe ser el que se audito
-- ===========================================================================
DO $pre$
DECLARE
  v_oid     oid;
  v_md5     text;
  v_src     text;
  v_n       int;
  v_primero text;
  v_falta   text;
BEGIN
  -- 1. La funcion existe.
  v_oid := to_regprocedure('public.guard_reservation_columns()');
  IF v_oid IS NULL THEN
    RAISE EXCEPTION 'Pre 1: no existe guard_reservation_columns(). sql/746 no esta aplicada. Abortando.';
  END IF;

  SELECT p.prosrc, md5(p.prosrc) INTO v_src, v_md5 FROM pg_proc p WHERE p.oid = v_oid;

  -- 2. Es EXACTAMENTE la version auditada. Si ya esta corregida se dice una
  --    cosa; si derivo por otra via, otra. Nunca se reemplaza a ciegas.
  IF v_md5 <> '54a54a81b81e3b0b46617538e56f9834' THEN
    IF v_src !~ 'auth\.role' AND v_src NOT LIKE '%IN (''service_role'', '''')%' THEN
      RAISE EXCEPTION 'Pre 2: el cuerpo ya no tiene el fail-open (md5=%). sql/762 parece aplicada. Abortando.', v_md5;
    ELSE
      RAISE EXCEPTION 'Pre 2: md5 inesperado (%). El cuerpo derivo de lo auditado. Reauditar antes de reemplazar. Abortando.', v_md5;
    END IF;
  END IF;

  -- 3. Es SECURITY INVOKER. Si fuera DEFINER, current_user valdria siempre su
  --    dueno dentro de ella y el guard no protegeria nada: no se reemplaza
  --    sobre un estado asi sin entender antes como llego.
  IF (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = v_oid) THEN
    RAISE EXCEPTION 'Pre 3: la funcion es SECURITY DEFINER. No es el estado que deja sql/746. Abortando.';
  END IF;

  -- 4. Exactamente UN trigger la usa, y es el de sql/746, habilitado.
  SELECT count(*) INTO v_n FROM pg_trigger t WHERE NOT t.tgisinternal AND t.tgfoid = v_oid;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'Pre 4: la usan % triggers y se esperaba 1. Abortando.', v_n;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger t
     WHERE t.tgrelid = to_regclass('public.reservations')
       AND t.tgname  = '_00_guard_reservation_columns'
       AND NOT t.tgisinternal AND t.tgenabled = 'O') THEN
    RAISE EXCEPTION 'Pre 4b: falta _00_guard_reservation_columns habilitado en reservations. Abortando.';
  END IF;

  -- 5. El guard es el PRIMER BEFORE y precede a todo trigger que muta NEW.
  --    Este archivo no cambia el nombre, asi que el orden no deberia moverse;
  --    se comprueba igual, porque si ya estuviera mal el guard compararia un
  --    NEW ya recalculado y corregir la CAPA 1 no serviria de nada.
  SELECT min(t.tgname COLLATE "default") INTO v_primero
    FROM pg_trigger t
   WHERE t.tgrelid = to_regclass('public.reservations')
     AND NOT t.tgisinternal AND (t.tgtype & 2) <> 0;
  IF v_primero <> '_00_guard_reservation_columns' THEN
    RAISE EXCEPTION 'Pre 5: el primer BEFORE de reservations es "%" y debe ser el guard. Abortando.', v_primero;
  END IF;

  SELECT string_agg(t.tgname, ', ' ORDER BY t.tgname) INTO v_falta
    FROM pg_trigger t JOIN pg_proc p ON p.oid = t.tgfoid
   WHERE t.tgrelid = to_regclass('public.reservations')
     AND NOT t.tgisinternal AND (t.tgtype & 2) <> 0
     AND t.tgname <> '_00_guard_reservation_columns'
     AND p.prosrc ~ 'NEW\.[a-z_]+\s*:?='
     AND NOT ('_00_guard_reservation_columns' COLLATE "default" < t.tgname COLLATE "default");
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'Pre 5b: estos triggers que mutan NEW disparan ANTES del guard: %. Abortando.', v_falta;
  END IF;

  -- 6. Ninguna otra funcion la referencia: nadie mas depende de su forma.
  SELECT string_agg(p.proname, ', ') INTO v_falta
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.prokind = 'f'
     AND p.oid <> v_oid AND p.prosrc LIKE '%guard_reservation_columns%';
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'Pre 6: otras funciones la referencian: %. Revisar antes de reemplazar. Abortando.', v_falta;
  END IF;

  -- 7. NADA LEGITIMO DEPENDE DE LA RAMA QUE SE RETIRA. Toda escritora de
  --    reservations debe ser SECDEF propiedad de postgres -y por tanto llegar
  --    con current_user='postgres'- salvo las dos conocidas, ambas de postgres.
  SELECT string_agg(p.proname, ', ' ORDER BY p.proname) INTO v_falta
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.prokind = 'f'
     AND p.prosrc ~* '(insert\s+into|update|delete\s+from)[^;]*\mreservations\M'
     AND (NOT p.prosecdef OR pg_get_userbyid(p.proowner) <> 'postgres')
     AND p.proname NOT IN ('guard_reservation_columns', 'recompute_range_on_extra');
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'Pre 7: escritoras de reservations que NO son SECDEF de postgres y no estaban auditadas: %. Podrian depender del bypass retirado. Abortando.', v_falta;
  END IF;

  -- 8. Ningun cron corre con otro usuario: todos llegan como postgres.
  SELECT string_agg(DISTINCT j.username, ', ') INTO v_falta
    FROM cron.job j WHERE j.username <> 'postgres';
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'Pre 8: hay cron con username distinto de postgres (%). Podrian depender del bypass retirado. Abortando.', v_falta;
  END IF;

  RAISE NOTICE 'Precondiciones 1-8 OK. Se reemplaza SOLO la CAPA 1 del guard.';
END $pre$;

-- ===========================================================================
-- LA CORRECCION  (cuerpo extraido de sql/746, con una sola decision cambiada)
-- ===========================================================================
CREATE OR REPLACE FUNCTION public.guard_reservation_columns()
RETURNS trigger
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog, public
AS $$
DECLARE
  -- ALLOWLIST EXACTA. Ampliarla es un cambio deliberado, no un descuido.
  v_permitidas text[] := ARRAY['break_type', 'updated_at'];
  v_uid        uuid   := auth.uid();
  v_backend    boolean;
  v_admin      boolean;
  v_old        jsonb;
  v_new        jsonb;
  v_col        text;
BEGIN
  -- CAPA 1: backend  (CORREGIDA por sql/762)
  -- Decide SOLO por current_user, el rol EFECTIVO de Postgres, que no viaja
  -- en el token y por tanto quien llama no lo puede influir.
  --     peticion normal de PostgREST ....... current_user = 'authenticated'
  --     peticion con service_role key ...... current_user = 'service_role'
  --     dentro de una SECDEF de postgres ... current_user = 'postgres'
  --     cron (username=postgres) ........... current_user = 'postgres'
  -- Cubre igual que antes a toda funcion SECURITY DEFINER propiedad de
  -- postgres, porque dentro de ellas current_user es 'postgres'.
  --
  -- QUE SE RETIRO Y POR QUE. sql/746 anadia una segunda rama que leia el
  -- claim de rol del JWT y trataba la cadena VACIA como backend autorizado:
  -- un claim de rol ausente o vacio obtenia el bypass completo sin revisar
  -- ninguna columna. Es un fail-open, y sql/759 ya lo habia diagnosticado por
  -- escrito; su guard_wallet_direct_writes usa exactamente el patron que se
  -- adopta aqui. Los nombres literales de esa funcion de claim y de la cadena
  -- retirada se OMITEN a proposito en este comentario: la postcondicion de
  -- sql/762 los busca dentro de este cuerpo, y escribirlos abortaria la
  -- propia migracion. Misma leccion que sql/733 y sql/742.
  --
  -- NADA LEGITIMO DEPENDIA DE LA RAMA RETIRADA. Verificado en produccion el
  -- 2026-10-23: los 51 cron corren con username=postgres, y de las escritoras
  -- de reservations que NO son SECURITY DEFINER propiedad de postgres solo hay
  -- dos, ambas propiedad de postgres (este guard y recompute_range_on_extra).
  -- Toda ruta legitima llega con current_user en postgres, service_role o
  -- supabase_admin.
  v_backend := current_user IN ('postgres', 'service_role', 'supabase_admin');
  IF v_backend THEN
    RETURN NEW;
  END IF;

  -- ── CAPA 2: admin / admin_ops  —  BYPASS TEMPORAL ────────────────────
  -- DECISION TEMPORAL DE COMPATIBILIDAD, no una garantia de que Admin deba
  -- tener escritura arbitraria para siempre. Se conserva porque no se puede
  -- descartar un flujo del panel Admin no detectado (la app entera tiene un
  -- solo .update() sobre reservations, asi que probablemente sea innecesario)
  -- y porque Admin ya tiene vias propias: admin_force_start_event,
  -- admin_force_complete_event, admin_verify_arrival_and_release,
  -- admin_release_reservation, admin_block_unverified_payout.
  -- Apretar esto es una etapa posterior y deliberada.
  --
  -- Convencion existente: el mismo EXISTS inline sobre profiles con
  -- role IN ('admin','admin_ops') que usa guard_group_platform_columns y
  -- otras 57 funciones.
  -- Deliberadamente NO se usa el helper booleano de un solo rol que existe en
  -- el esquema: su cuerpo es role = 'admin' SIN admin_ops, y usarlo excluiria
  -- silenciosamente a admin_ops. Su nombre se omite en este comentario a
  -- proposito, porque la postcondicion de sql/746 lo busca dentro de este
  -- cuerpo para garantizar que no se cuele. (Leccion de sql/733 y sql/742:
  -- un comentario puede abortar su propia migracion.)
  -- El alcance por pais de admin_ops NO se aplica aqui: tampoco lo aplica
  -- guard_group_platform_columns, y ese control ya vive dentro de las RPC
  -- admin_* via country_code_of(g.country) = admin_ops_country().
  v_admin := v_uid IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.profiles p
     WHERE p.id = v_uid AND p.role IN ('admin', 'admin_ops'));
  IF v_admin THEN
    RETURN NEW;
  END IF;

  -- ── CAPA 3: INSERT directo, rechazado por completo ───────────────────
  -- No se limpian ni neutralizan columnas: total_price y address son NOT NULL,
  -- asi que neutralizar produciria una fila invalida. Y no existe ruta
  -- legitima de INSERT directo: las 4 son SECDEF de postgres (verificado en
  -- el preflight) y el unico INSERT directo del codigo esta en un
  -- BookingScreen que nadie importa.
  IF TG_OP = 'INSERT' THEN
    RAISE EXCEPTION
      'forbidden: no se pueden crear reservaciones con un INSERT directo'
      USING ERRCODE = '42501',
            HINT = 'Las reservaciones se crean con client_accept_quote, client_accept_proposal, create_booking_with_event o instant_accept_request.';
  END IF;

  -- ── CAPA 4: UPDATE contra la allowlist ───────────────────────────────
  -- Se compara OLD contra el NEW ORIGINAL recibido por el trigger. Como este
  -- trigger dispara PRIMERO (nombre _00_), ningun otro trigger ha mutado NEW
  -- todavia: lo que se ve aqui es exactamente lo que envio el cliente.
  v_old := to_jsonb(OLD);
  v_new := to_jsonb(NEW);

  FOR v_col IN SELECT k FROM jsonb_object_keys(v_new) AS k
  LOOP
    IF NOT (v_col = ANY (v_permitidas))
       AND (v_old -> v_col) IS DISTINCT FROM (v_new -> v_col) THEN
      -- Se aborta el statement COMPLETO: la presencia de una columna
      -- permitida no sirve para colar una sensible en el mismo UPDATE.
      RAISE EXCEPTION
        'forbidden: "%" de reservations no se modifica con un UPDATE directo', v_col
        USING ERRCODE = '42501',
              HINT = 'Ese dato lo controla el backend. Usa la RPC correspondiente (llegada, PIN, inicio, fin, cancelacion, reprogramacion o pagos).';
    END IF;
  END LOOP;

  RETURN NEW;
END
$$;

COMMENT ON FUNCTION public.guard_reservation_columns() IS
  '2C + sql/762: impide que un usuario autenticado normal escriba directamente '
  'columnas sensibles de reservations. ALLOWLIST: break_type, updated_at. '
  'SECURITY INVOKER a proposito: su bypass depende de current_user, y como '
  'DEFINER current_user seria siempre postgres y el guard no protegeria nada. '
  'Debe disparar PRIMERO (trigger _00_...) para comparar OLD contra el NEW '
  'original del cliente. sql/762 retiro del bypass la rama que leia el claim de '
  'rol del JWT y trataba la cadena vacia como backend (fail-open): ahora decide '
  'SOLO por current_user. El bypass de admin/admin_ops sigue siendo TEMPORAL. '
  'Esta capa NO sustituye un REVOKE por columna (sql/697).';

-- ===========================================================================
-- POSTCONDICIONES
-- Deliberadamente por PROPIEDADES y no por md5: el md5 del cuerpo depende de
-- como lo envie el ejecutor (saltos de linea), asi que fijar un md5 esperado
-- aqui crearia un fallo espurio segun la herramienta que se use. Lo que
-- importa son estas propiedades, y se comprueban todas.
-- ===========================================================================
DO $post$
DECLARE
  v_oid     oid;
  v_src     text;
  v_n       int;
  v_primero text;
  v_falta   text;
BEGIN
  v_oid := to_regprocedure('public.guard_reservation_columns()');
  IF v_oid IS NULL THEN
    RAISE EXCEPTION 'Post 1: la funcion desaparecio. Abortando.';
  END IF;
  SELECT p.prosrc INTO v_src FROM pg_proc p WHERE p.oid = v_oid;

  -- 2. EL DEFECTO SE FUE: el cuerpo ya no menciona la funcion de claim de rol.
  IF v_src ~ 'auth\.role' THEN
    RAISE EXCEPTION 'Post 2: el cuerpo sigue mencionando el claim de rol del JWT. El fail-open puede seguir. Abortando.';
  END IF;

  -- 3. Ni queda la lista que incluia la cadena vacia.
  IF v_src LIKE '%IN (''service_role'', '''')%' THEN
    RAISE EXCEPTION 'Post 3: sigue presente la lista con la cadena vacia. Abortando.';
  END IF;

  -- 4. Decide por current_user.
  IF v_src !~ 'current_user' THEN
    RAISE EXCEPTION 'Post 4: el guard ya no mira current_user y no podria distinguir al backend. Abortando.';
  END IF;

  -- 5. SIGUE SIENDO SECURITY INVOKER. Si quedara DEFINER, current_user seria
  --    siempre postgres dentro de la funcion y el guard autorizaria TODO.
  IF (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = v_oid) THEN
    RAISE EXCEPTION 'Post 5: quedo SECURITY DEFINER. El guard autorizaria TODA escritura directa. Abortando.';
  END IF;

  -- 6 a 9. Las otras tres capas y la allowlist, intactas.
  IF v_src NOT LIKE '%ARRAY[''break_type'', ''updated_at'']%' THEN
    RAISE EXCEPTION 'Post 6: la allowlist cambio. Abortando.';
  END IF;
  IF v_src NOT LIKE '%admin_ops%' THEN
    RAISE EXCEPTION 'Post 7: desaparecio el bypass de admin/admin_ops. Abortando.';
  END IF;
  IF v_src NOT LIKE '%TG_OP = ''INSERT''%' THEN
    RAISE EXCEPTION 'Post 8: desaparecio el rechazo de INSERT directo. Abortando.';
  END IF;
  IF v_src NOT LIKE '%jsonb_object_keys%' THEN
    RAISE EXCEPTION 'Post 9: desaparecio la comparacion OLD/NEW de la CAPA 4. Abortando.';
  END IF;

  -- 10. El search_path sigue fijado: sin el, el guard seria vulnerable a
  --     secuestro de esquema.
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p
     WHERE p.oid = v_oid
       AND 'search_path=pg_catalog, public' = ANY (p.proconfig)) THEN
    RAISE EXCEPTION 'Post 10: se perdio SET search_path = pg_catalog, public. Abortando.';
  END IF;

  -- 11. El trigger sigue, habilitado, BEFORE, cubriendo INSERT y UPDATE, y
  --     apuntando a ESTA funcion.
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger t
     WHERE t.tgrelid = to_regclass('public.reservations')
       AND t.tgname  = '_00_guard_reservation_columns'
       AND NOT t.tgisinternal AND t.tgenabled = 'O'
       AND (t.tgtype & 2) <> 0 AND (t.tgtype & 4) <> 0 AND (t.tgtype & 16) <> 0
       AND t.tgfoid = v_oid) THEN
    RAISE EXCEPTION 'Post 11: el trigger no quedo habilitado como BEFORE INSERT OR UPDATE sobre esta funcion. Abortando.';
  END IF;

  SELECT count(*) INTO v_n FROM pg_trigger t WHERE NOT t.tgisinternal AND t.tgfoid = v_oid;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'Post 11b: la usan % triggers y se esperaba 1. Abortando.', v_n;
  END IF;

  -- 12. Sigue siendo el primer BEFORE, y nadie que mute NEW lo precede.
  SELECT min(t.tgname COLLATE "default") INTO v_primero
    FROM pg_trigger t
   WHERE t.tgrelid = to_regclass('public.reservations')
     AND NOT t.tgisinternal AND (t.tgtype & 2) <> 0;
  IF v_primero <> '_00_guard_reservation_columns' THEN
    RAISE EXCEPTION 'Post 12: el primer BEFORE quedo en "%". Abortando.', v_primero;
  END IF;

  SELECT string_agg(t.tgname, ', ' ORDER BY t.tgname) INTO v_falta
    FROM pg_trigger t JOIN pg_proc p ON p.oid = t.tgfoid
   WHERE t.tgrelid = to_regclass('public.reservations')
     AND NOT t.tgisinternal AND (t.tgtype & 2) <> 0
     AND t.tgname <> '_00_guard_reservation_columns'
     AND p.prosrc ~ 'NEW\.[a-z_]+\s*:?='
     AND NOT ('_00_guard_reservation_columns' COLLATE "default" < t.tgname COLLATE "default");
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'Post 12b: ahora mutan NEW antes del guard: %. Abortando.', v_falta;
  END IF;

  RAISE NOTICE 'Postcondiciones 1-12 OK. CAPA 1 corregida; capas 2, 3 y 4 intactas.';
END $post$;

COMMIT;

-- ===========================================================================
-- DESPUES DE APLICAR
-- ===========================================================================
-- 1. Correr sql/763 (autorrevertible) y exigir CERO FAIL.
--
-- 2. Sigue PENDIENTE la segunda capa: sql/697 (REVOKE por columna). Mientras
--    no se aplique, este guard es la UNICA defensa de columna de reservations:
--    anon y authenticated conservan UPDATE de tabla sobre las 126 columnas y
--    hay CERO ACL por columna (verificado en produccion 2026-10-23).
--
-- 3. Sigue PENDIENTE el mismo patron en OCHO funciones mas:
--      guard_group_platform_columns  -> sql/764
--      activate_plus, deactivate_plus, mark_ad_payment, confirm_bid_payment,
--      confirm_gift_payment, confirm_recommendation_payment,
--      renew_recommendation_subscription, renew_sponsored_subscription
--    Las siete de pago/suscripcion piden su propio diagnostico ANTES de
--    tocarlas: todavia no se sabe si usan el patron como puerta de
--    autorizacion o como rama inocua, y la diferencia cambia la gravedad.
--
-- 4. El flujo de transferencias manuales no se toca en ningun punto:
--    group_request_payment y admin_register_group_payment son SECDEF de
--    postgres y siguen pasando por la CAPA 1 con current_user='postgres'.
-- ===========================================================================
