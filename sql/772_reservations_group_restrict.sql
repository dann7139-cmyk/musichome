-- ═══════════════════════════════════════════════════════════════════════════
-- sql/772 — reservations_group_id_fkey: DE ON DELETE CASCADE A ON DELETE RESTRICT
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR hasta autorizacion explicita.
--
-- Auditado en produccion el 2026-12-17 (proyecto sqgzyipqpewzbnfrtdqk,
-- system_identifier 7581440907192989109).
--
-- ─────────────────────────────────────────────────────────────────────────────
-- DEFINICION EXACTA INSTALADA HOY  (leida de pg_constraint, no deducida)
-- ─────────────────────────────────────────────────────────────────────────────
--   conname .................. reservations_group_id_fkey
--   definicion ............... FOREIGN KEY (group_id) REFERENCES groups(id)
--                              ON DELETE CASCADE
--   confdeltype .............. 'c'  (CASCADE)
--   confupdtype .............. 'a'  (NO ACTION)
--   confmatchtype ............ 's'  (MATCH SIMPLE)
--   convalidated ............. true
--   condeferrable ............ false
--   condeferred .............. false
--   indice de apoyo en destino groups_pkey
--   dependencias no normales . 4  (los disparadores RI internos de la propia
--                                  FK; es el numero esperado, no un objeto
--                                  externo que dependa de ella)
--
--   reservations.group_id es NULLABLE (verificado 2026-12-17).
--
-- ─────────────────────────────────────────────────────────────────────────────
-- EL PROBLEMA
-- ─────────────────────────────────────────────────────────────────────────────
--   Con CASCADE, borrar una fila de groups ELIMINA todas las reservas de ese
--   grupo. Medido el 2026-12-17, eso arrastra reservations + 18 tablas hijas
--   con CASCADE (event_payouts, manual_refunds, group_reservation_payments,
--   group_payment_requests, payment_transactions, payment_attempts,
--   event_financial_summary, disputes, event_disputes, extra_hours,
--   overtime_requests, event_breaks, event_pin_attempts,
--   reservation_member_confirmations, reservation_messages, reservation_items,
--   event_feedback, contact_violation_logs) + 2 nietas (dispute_evidence,
--   dispute_messages). Veintiuna tablas.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- POR QUE ESTE ARCHIVO ES INDEPENDIENTE DE sql/771
-- ─────────────────────────────────────────────────────────────────────────────
--   sql/771 cierra la via en la capa de PERMISOS (revoca el DELETE de
--   anon/authenticated). Este archivo la cierra en la capa de DATOS.
--
--   Son capas distintas a proposito. sql/771 deja de proteger en cuanto
--   alguien reconceda el GRANT o anada una politica de DELETE; esta FK sigue
--   protegiendo incluso entonces, y tambien frente a service_role, al panel de
--   Supabase y a un script manual descuidado.
--
--   Cualquiera de los dos puede aplicarse sin el otro. Ninguno presupone al
--   otro en sus precondiciones.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- POR QUE RESTRICT Y NO OTRA COSA
-- ─────────────────────────────────────────────────────────────────────────────
--   SET NULL ... DESCARTADO. group_id es nullable, asi que seria tecnicamente
--     posible, pero anular group_id PIERDE QUIEN PRESTO EL SERVICIO. Una
--     reserva sin proveedor no es reconstruible: no se sabe a quien se
--     contrato, ni a quien pagar, ni contra quien reclamar.
--
--   NO ACTION .. DESCARTADO. Es postergable con SET CONSTRAINTS si alguna vez
--     la FK se hiciera diferible. RESTRICT no se puede postergar nunca.
--     Con una FK no diferible la diferencia practica es nula HOY, pero RESTRICT
--     declara la intencion y la blinda ante un futuro ALTER ... DEFERRABLE.
--
--   CASCADE ... es el defecto que se corrige.
--
--   RESTRICT obliga a que la baja de un grupo con historial pase por una
--   decision explicita: reasignar, archivar, o usar la baja logica con la
--   columna is_active, que YA EXISTE en groups y que la politica
--   groups_select_active ya consume.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- *** PROCEDIMIENTO EN TRES PASOS — Y POR QUE ***
-- ─────────────────────────────────────────────────────────────────────────────
--   NO se asume que reservations este vacia al momento de aplicar. Hoy lo
--   esta, pero este archivo debe seguir siendo correcto cuando no lo este.
--
--   PASO 1  Precondiciones.            (transaccion propia, solo lectura)
--   PASO 2  DROP + ADD ... NOT VALID.  (UNA transaccion, OBLIGATORIAMENTE)
--   PASO 3  VALIDATE CONSTRAINT.       (fuera de la transaccion del paso 2)
--   PASO 4  Postcondiciones.           (transaccion propia, solo lectura)
--
--   POR QUE EL PASO 2 DEBE SER UNA SOLA TRANSACCION
--     Entre el DROP y el ADD NO HAY INTEGRIDAD REFERENCIAL. Si el ejecutor
--     partiera el archivo y confirmara el DROP por separado, quedaria una
--     ventana —de milisegundos o de minutos si algo falla— en la que una
--     reserva podria apuntar a un grupo inexistente. El BEGIN/COMMIT
--     explicito del paso 2 lo impide, y el SAVEPOINT de prueba aborta si el
--     ejecutor ignorara el BEGIN.
--
--   POR QUE NOT VALID Y LUEGO VALIDATE POR SEPARADO
--     ALTER TABLE ... ADD CONSTRAINT validando toma ACCESS EXCLUSIVE sobre
--     reservations durante TODO el escaneo de la tabla: con datos, eso
--     bloquea hasta los SELECT.
--     Con NOT VALID el ADD no escanea nada: la transaccion del paso 2 dura
--     milisegundos aunque la tabla sea grande.
--     Luego VALIDATE CONSTRAINT toma solo SHARE UPDATE EXCLUSIVE, que permite
--     SELECT **y tambien INSERT/UPDATE/DELETE** concurrentes mientras escanea.
--
--   POR QUE EL NOT VALID NO DEJA UN HUECO DE SEGURIDAD
--     NOT VALID significa "no revalides las filas YA existentes". La FK queda
--     ACTIVA desde el primer instante para toda operacion NUEVA. Y como la FK
--     anterior estaba validada (convalidated = true) y no se cambia ni la
--     columna ni la tabla referenciada, todas las filas existentes YA cumplen
--     la restriccion: el VALIDATE del paso 3 es una formalidad que debe pasar
--     sin incidencias. La precondicion 4 lo comprueba igualmente contando
--     huerfanos, en vez de confiar en que la FK anterior hizo su trabajo.
--
--   BLOQUEOS, EN CLARO
--     PASO 2: ACCESS EXCLUSIVE sobre reservations + SHARE ROW EXCLUSIVE sobre
--             groups. Breve (sin escaneo). Con lock_timeout = '5s' la
--             migracion se rinde y aborta entera en vez de encolarse.
--     PASO 3: SHARE UPDATE EXCLUSIVE sobre reservations. Permite lecturas Y
--             escrituras concurrentes. Puede tardar en proporcion al tamano
--             de la tabla. Entra en conflicto con VACUUM, ANALYZE,
--             CREATE INDEX CONCURRENTLY y otro ALTER TABLE.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- QUE NO HACE
-- ─────────────────────────────────────────────────────────────────────────────
--   * NO toca reservations_client_id_fkey -> auth.users, que sigue siendo
--     CASCADE. Borrar un usuario SIGUE destruyendo sus reservas. Es la otra
--     mitad del riesgo y necesita su propia verificacion, porque la app
--     depende de la desambiguacion !client_id de PostgREST que esa FK crea.
--   * NO toca ninguna de las otras 13 FK de reservations.
--   * NO toca permisos, politicas RLS, triggers ni funciones.
--   * NO toca los indices: los 6 que cubren group_id siguen igual.
--   * NO toca wallets, withdrawals, Storage, Stripe, Conekta ni los anticipos.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- EFECTO SOBRE OPERACIONES EXISTENTES
-- ─────────────────────────────────────────────────────────────────────────────
--   * La app no borra grupos en ningun punto (0 llamadas .delete() sobre
--     groups en src/, supabase/functions/ y web/). Sin impacto.
--   * sql/463_remove_demo_groups_before_beta.sql y los scripts de limpieza
--     FALLARAN con 23503 si el grupo tiene reservas. Es el comportamiento
--     deseado: antes borraban las reservas en silencio.
--   * Admin: si el panel llegara a necesitar borrar un grupo con historial,
--     requerira una via explicita. Hoy no existe tal funcion (verificado: 0
--     funciones en el esquema borran groups).
--
-- CRITERIO DE PARO
--   Cualquier RAISE EXCEPTION aborta su paso. Si falla el PASO 2, no se ha
--   cambiado nada. Si falla el PASO 3, ver la seccion "SI EL PASO 3 FALLA".
-- ═══════════════════════════════════════════════════════════════════════════


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 1 — PRECONDICIONES  (solo lectura)
-- ═══════════════════════════════════════════════════════════════════════════
DO $pre$
DECLARE
  v_def       TEXT;
  v_deltype   CHAR;
  v_valid     BOOLEAN;
  v_defer     BOOLEAN;
  v_huerfanos BIGINT;
  v_n         INT;
BEGIN
  -- ── 1. Las dos tablas existen ──────────────────────────────────────────
  IF to_regclass('public.reservations') IS NULL THEN
    RAISE EXCEPTION 'Falta public.reservations. Abortando.';
  END IF;
  IF to_regclass('public.groups') IS NULL THEN
    RAISE EXCEPTION 'Falta public.groups. Abortando.';
  END IF;

  -- ── 2. La FK es EXACTAMENTE la auditada ────────────────────────────────
  SELECT pg_get_constraintdef(con.oid), con.confdeltype, con.convalidated, con.condeferrable
    INTO v_def, v_deltype, v_valid, v_defer
    FROM pg_constraint con
   WHERE con.conrelid = to_regclass('public.reservations')
     AND con.conname  = 'reservations_group_id_fkey'
     AND con.contype  = 'f';

  IF v_def IS NULL THEN
    RAISE EXCEPTION 'No existe reservations_group_id_fkey. El esquema cambio. Abortando.';
  END IF;
  IF v_deltype = 'r' THEN
    RAISE EXCEPTION 'La FK YA es RESTRICT. sql/772 parece aplicada. Abortando.';
  END IF;
  IF v_deltype <> 'c' THEN
    RAISE EXCEPTION
      'La FK no es CASCADE (confdeltype=%): derivo de lo auditado. Reauditar antes de reemplazar. Abortando.', v_deltype;
  END IF;
  IF v_def <> 'FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE CASCADE' THEN
    RAISE EXCEPTION
      'La definicion es "%" y se audito "FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE CASCADE". Abortando.', v_def;
  END IF;
  IF NOT v_valid THEN
    RAISE EXCEPTION
      'La FK actual NO esta validada: podria haber filas que incumplen y el VALIDATE del paso 3 fallaria. Reauditar. Abortando.';
  END IF;
  IF v_defer THEN
    RAISE EXCEPTION
      'La FK actual es DIFERIBLE y se audito como no diferible. El reemplazo cambiaria su semantica. Abortando.';
  END IF;

  -- ── 3. group_id sigue siendo NULLABLE ──────────────────────────────────
  -- No lo necesita RESTRICT, pero si cambio la nulabilidad el esquema derivo.
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema='public' AND table_name='reservations'
       AND column_name='group_id' AND is_nullable='YES')
  THEN
    RAISE EXCEPTION 'reservations.group_id ya no es NULLABLE. El esquema cambio. Abortando.';
  END IF;

  -- ── 4. CERO HUERFANOS  (no se confia en la FK anterior: se comprueba) ──
  -- Si hubiera filas apuntando a un grupo inexistente, el VALIDATE del paso 3
  -- fallaria y quedariamos con la FK NOT VALID. Mejor detenerse aqui.
  SELECT count(*) INTO v_huerfanos
    FROM public.reservations r
   WHERE r.group_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.groups g WHERE g.id = r.group_id);
  IF v_huerfanos <> 0 THEN
    RAISE EXCEPTION
      'Hay % reservas con group_id inexistente. DETENERSE: decidir que hacer con ellas antes de imponer RESTRICT. Abortando.', v_huerfanos;
  END IF;

  -- ── 5. No existe ya otra constraint con el nombre de destino ───────────
  SELECT count(*) INTO v_n FROM pg_constraint
   WHERE conrelid = to_regclass('public.reservations')
     AND conname  = 'reservations_group_id_fkey';
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'Hay % constraints llamadas reservations_group_id_fkey y debe haber 1. Abortando.', v_n;
  END IF;

  -- ── 6. El indice de apoyo del destino sigue ahi ────────────────────────
  IF to_regclass('public.groups_pkey') IS NULL THEN
    RAISE EXCEPTION 'Falta groups_pkey: la FK no tendria indice unico al que apuntar. Abortando.';
  END IF;

  -- ── 7. Hay indice sobre reservations.group_id ──────────────────────────
  -- RESTRICT comprueba las filas referenciantes en CADA borrado de groups.
  -- Sin indice encabezado por group_id, ese chequeo seria un seq scan.
  -- Verificado el 2026-12-17: existen 6 indices que empiezan por group_id.
  SELECT count(*) INTO v_n
    FROM pg_index idx JOIN pg_class i ON i.oid = idx.indexrelid
   WHERE idx.indrelid = to_regclass('public.reservations')
     AND pg_get_indexdef(idx.indexrelid) ILIKE '%(group_id%';
  IF v_n = 0 THEN
    RAISE EXCEPTION
      'No hay ningun indice encabezado por group_id: RESTRICT haria un seq scan en cada borrado de groups. Abortando.';
  END IF;
  RAISE NOTICE 'Indices que encabezan group_id: % (el chequeo de RESTRICT sera indexado)', v_n;

  -- ── 8. Linea base ──────────────────────────────────────────────────────
  PERFORM set_config('daricefy.b772_fks',
    (SELECT count(*)::text FROM pg_constraint
      WHERE conrelid = to_regclass('public.reservations') AND contype='f'), true);
  PERFORM set_config('daricefy.b772_res',
    (SELECT count(*)::text FROM public.reservations), true);
  PERFORM set_config('daricefy.b772_grp',
    (SELECT count(*)::text FROM public.groups), true);
  PERFORM set_config('daricefy.b772_idx',
    (SELECT count(*)::text FROM pg_index WHERE indrelid = to_regclass('public.reservations')), true);

  RAISE NOTICE 'PREFLIGHT OK — FK es CASCADE validada y no diferible, 0 huerfanos, indices presentes';
END
$pre$;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 2 — SUSTITUCION ATOMICA   *** UNA SOLA TRANSACCION, OBLIGATORIO ***
-- ═══════════════════════════════════════════════════════════════════════════
BEGIN;

-- Prueba de que esto corre DENTRO de una transaccion explicita. SAVEPOINT
-- falla con 25P01 fuera de una, asi que si el ejecutor trocea el archivo o
-- usa autocommit, el paso muere AQUI, antes del DROP, en vez de dejar la
-- tabla sin integridad referencial. Mismo mecanismo que sql/762.
SAVEPOINT s772_en_transaccion;
RELEASE SAVEPOINT s772_en_transaccion;

SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

-- Se retira la CASCADE...
ALTER TABLE public.reservations
  DROP CONSTRAINT reservations_group_id_fkey;

-- ...y se repone con RESTRICT en la misma transaccion. NOT VALID para que el
-- ADD no escanee la tabla y el ACCESS EXCLUSIVE dure milisegundos. La FK queda
-- ACTIVA desde ya para toda operacion nueva; NOT VALID solo pospone la
-- revalidacion de las filas preexistentes al PASO 3.
ALTER TABLE public.reservations
  ADD CONSTRAINT reservations_group_id_fkey
  FOREIGN KEY (group_id) REFERENCES public.groups(id)
  ON DELETE RESTRICT
  NOT VALID;

-- Comprobacion intermedia: la sustitucion ocurrio y es RESTRICT.
DO $mid$
DECLARE v_deltype CHAR; v_n INT;
BEGIN
  SELECT con.confdeltype INTO v_deltype FROM pg_constraint con
   WHERE con.conrelid = to_regclass('public.reservations')
     AND con.conname  = 'reservations_group_id_fkey' AND con.contype='f';
  IF v_deltype IS NULL THEN
    RAISE EXCEPTION 'PASO 2: la FK no quedo creada. Abortando.';
  END IF;
  IF v_deltype <> 'r' THEN
    RAISE EXCEPTION 'PASO 2: la FK quedo con confdeltype="%" y debe ser "r" (RESTRICT). Abortando.', v_deltype;
  END IF;

  -- El numero total de FK de reservations no cambia: se sustituyo una por una.
  SELECT count(*) INTO v_n FROM pg_constraint
   WHERE conrelid = to_regclass('public.reservations') AND contype='f';
  IF v_n <> current_setting('daricefy.b772_fks')::int THEN
    RAISE EXCEPTION
      'PASO 2: reservations tenia % claves foraneas y ahora tiene %. Abortando.',
      current_setting('daricefy.b772_fks'), v_n;
  END IF;

  RAISE NOTICE 'PASO 2 OK — FK sustituida por RESTRICT (NOT VALID). Ejecutar ahora el PASO 3.';
END
$mid$;

COMMIT;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 3 — VALIDACION   *** FUERA DE LA TRANSACCION DEL PASO 2 ***
-- ═══════════════════════════════════════════════════════════════════════════
-- Toma SHARE UPDATE EXCLUSIVE sobre reservations: permite SELECT y tambien
-- INSERT/UPDATE/DELETE concurrentes mientras escanea. Con la tabla vacia es
-- instantaneo; con datos, tarda en proporcion a su tamano.
--
-- Debe pasar sin incidencias: la precondicion 4 ya conto cero huerfanos.
ALTER TABLE public.reservations
  VALIDATE CONSTRAINT reservations_group_id_fkey;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 4 — POSTCONDICIONES  (solo lectura)
-- ═══════════════════════════════════════════════════════════════════════════
DO $post$
DECLARE
  v_def     TEXT;
  v_deltype CHAR;
  v_updtype CHAR;
  v_valid   BOOLEAN;
  v_defer   BOOLEAN;
  v_match   CHAR;
  v_n       INT;
BEGIN
  SELECT pg_get_constraintdef(con.oid), con.confdeltype, con.confupdtype,
         con.convalidated, con.condeferrable, con.confmatchtype
    INTO v_def, v_deltype, v_updtype, v_valid, v_defer, v_match
    FROM pg_constraint con
   WHERE con.conrelid = to_regclass('public.reservations')
     AND con.conname  = 'reservations_group_id_fkey'
     AND con.contype  = 'f';

  -- ── 1. Existe, es RESTRICT y esta VALIDADA ─────────────────────────────
  IF v_def IS NULL THEN
    RAISE EXCEPTION 'Post 1: la FK desaparecio. Abortando.';
  END IF;
  IF v_deltype <> 'r' THEN
    RAISE EXCEPTION 'Post 1b: confdeltype = "%" y debe ser "r" (RESTRICT). Abortando.', v_deltype;
  END IF;
  IF NOT v_valid THEN
    RAISE EXCEPTION
      'Post 1c: la FK quedo NOT VALID. El PASO 3 no se ejecuto o fallo. Ejecutar: ALTER TABLE public.reservations VALIDATE CONSTRAINT reservations_group_id_fkey; Abortando.';
  END IF;
  IF v_def <> 'FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE RESTRICT' THEN
    RAISE EXCEPTION 'Post 1d: la definicion quedo en "%". Abortando.', v_def;
  END IF;

  -- ── 2. El resto de atributos se conservaron ────────────────────────────
  IF v_updtype <> 'a' THEN
    RAISE EXCEPTION 'Post 2: ON UPDATE cambio a "%" y debia seguir en NO ACTION. Abortando.', v_updtype;
  END IF;
  IF v_defer THEN
    RAISE EXCEPTION 'Post 2b: la FK quedo DIFERIBLE y debia seguir no diferible. Abortando.';
  END IF;
  IF v_match <> 's' THEN
    RAISE EXCEPTION 'Post 2c: confmatchtype cambio a "%" y debia seguir en MATCH SIMPLE. Abortando.', v_match;
  END IF;

  -- ── 3. Ya NO queda ninguna FK de reservations hacia groups en CASCADE ──
  SELECT count(*) INTO v_n FROM pg_constraint con
   WHERE con.conrelid  = to_regclass('public.reservations')
     AND con.confrelid = to_regclass('public.groups')
     AND con.contype   = 'f'
     AND con.confdeltype = 'c';
  IF v_n <> 0 THEN
    RAISE EXCEPTION
      'Post 3: siguen existiendo % FK de reservations hacia groups en CASCADE. Abortando.', v_n;
  END IF;

  -- ── 4. No se perdio ni se anadio ninguna otra FK ───────────────────────
  SELECT count(*) INTO v_n FROM pg_constraint
   WHERE conrelid = to_regclass('public.reservations') AND contype='f';
  IF v_n <> current_setting('daricefy.b772_fks')::int THEN
    RAISE EXCEPTION 'Post 4: reservations tenia % FK y ahora tiene %. Abortando.',
      current_setting('daricefy.b772_fks'), v_n;
  END IF;

  -- Las otras FK criticas siguen con su accion original (no se tocaron).
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = to_regclass('public.reservations')
       AND conname = 'reservations_quote_id_fkey' AND confdeltype = 'n')
  THEN
    RAISE EXCEPTION 'Post 4b: reservations_quote_id_fkey dejo de ser SET NULL. Abortando.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = to_regclass('public.reservations')
       AND conname = 'fk_reservations_client_profile' AND confdeltype = 'n')
  THEN
    RAISE EXCEPTION 'Post 4c: fk_reservations_client_profile dejo de ser SET NULL. Abortando.';
  END IF;

  -- ── 5. Los indices no se tocaron ───────────────────────────────────────
  SELECT count(*) INTO v_n FROM pg_index WHERE indrelid = to_regclass('public.reservations');
  IF v_n <> current_setting('daricefy.b772_idx')::int THEN
    RAISE EXCEPTION 'Post 5: los indices de reservations pasaron de % a %. Abortando.',
      current_setting('daricefy.b772_idx'), v_n;
  END IF;

  -- ── 6. NINGUN dato se movio ────────────────────────────────────────────
  IF (SELECT count(*) FROM public.reservations) <> current_setting('daricefy.b772_res')::bigint THEN
    RAISE EXCEPTION 'Post 6: cambio el numero de filas de reservations. Abortando.';
  END IF;
  IF (SELECT count(*) FROM public.groups) <> current_setting('daricefy.b772_grp')::bigint THEN
    RAISE EXCEPTION 'Post 6b: cambio el numero de filas de groups. Abortando.';
  END IF;

  RAISE NOTICE 'sql/772 OK — reservations_group_id_fkey es RESTRICT y esta VALIDADA; borrar un grupo con reservas ahora falla con 23503';
END
$post$;


-- ═══════════════════════════════════════════════════════════════════════════
-- SI EL PASO 3 FALLA
-- ═══════════════════════════════════════════════════════════════════════════
-- El PASO 2 ya esta confirmado: la FK existe, es RESTRICT y YA PROTEGE toda
-- operacion nueva. Lo unico pendiente seria la revalidacion de filas antiguas.
-- NO revertir por esto. Opciones, en orden:
--   1. Reintentar el PASO 3 en un momento de menor actividad.
--   2. Si falla por 23503, hay huerfanos que la precondicion 4 no vio (porque
--      aparecieron entre el paso 1 y el 3). Localizarlos en solo lectura:
--        SELECT count(*) FROM public.reservations r
--         WHERE r.group_id IS NOT NULL
--           AND NOT EXISTS (SELECT 1 FROM public.groups g WHERE g.id = r.group_id);
--      y decidir que hacer con ellos ANTES de reintentar. No borrarlos sin
--      analisis: son reservas reales.
-- Dejar la FK en NOT VALID es un estado degradado aceptable a corto plazo,
-- pero NO definitivo: hay que cerrarlo.


-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK — DOCUMENTADO AQUI, NO EJECUTABLE
-- ═══════════════════════════════════════════════════════════════════════════
-- Comentado a proposito. El archivo sql/772_..._ROLLBACK.sql NO esta
-- autorizado.
--
-- *** QUE SIGNIFICA REVERTIR ESTO ***
--   Volver a CASCADE REABRE la destruccion en cadena: borrar un grupo vuelve a
--   eliminar las reservas de sus clientes y las 20 tablas que cuelgan de ellas,
--   incluidos pagos, reembolsos, disputas y pruebas de disputa.
--
--   Si tras aplicar sql/772 algo falla con 23503, eso NO es un defecto de esta
--   migracion: es la proteccion funcionando. La respuesta correcta es dar a esa
--   operacion una via propia (baja logica con is_active, o una RPC
--   administrativa que reasigne o archive), no devolver la cascada.
--
-- BEGIN;
--   SAVEPOINT s772_rb_en_transaccion;
--   RELEASE SAVEPOINT s772_rb_en_transaccion;
--   SET LOCAL lock_timeout = '5s';
--   ALTER TABLE public.reservations
--     DROP CONSTRAINT reservations_group_id_fkey;
--   ALTER TABLE public.reservations
--     ADD CONSTRAINT reservations_group_id_fkey
--     FOREIGN KEY (group_id) REFERENCES public.groups(id)
--     ON DELETE CASCADE
--     NOT VALID;
--   DO $rb$
--   BEGIN
--     IF NOT EXISTS (SELECT 1 FROM pg_constraint
--                     WHERE conrelid = to_regclass('public.reservations')
--                       AND conname = 'reservations_group_id_fkey'
--                       AND confdeltype = 'c') THEN
--       RAISE EXCEPTION 'ROLLBACK incompleto: la FK no volvio a CASCADE. Abortando.';
--     END IF;
--     RAISE WARNING '*** sql/772 REVERTIDO: borrar un grupo vuelve a destruir en cascada las reservas de sus clientes y 20 tablas asociadas, pagos y disputas incluidos. INCIDENTE ABIERTO CON PLAZO. ***';
--   END $rb$;
-- COMMIT;
-- -- Y despues, fuera de la transaccion:
-- -- ALTER TABLE public.reservations VALIDATE CONSTRAINT reservations_group_id_fkey;
-- ═══════════════════════════════════════════════════════════════════════════

-- ═══════════════════════════════════════════════════════════════════════════
-- DESPUES DE APLICAR
-- ═══════════════════════════════════════════════════════════════════════════
-- 1. Verificacion en produccion (solo lectura):
--
--      SELECT con.conname,
--             pg_get_constraintdef(con.oid) AS definicion,
--             con.confdeltype, con.convalidated, con.condeferrable
--        FROM pg_constraint con
--       WHERE con.conrelid = to_regclass('public.reservations')
--         AND con.conname  = 'reservations_group_id_fkey';
--
--    Esperado: ON DELETE RESTRICT, confdeltype='r', convalidated=true,
--              condeferrable=false.
--
-- 2. Correr sql/602 antes y despues, exigiendo el mismo numero de PASS.
--
-- 3. SIGUE PENDIENTE la otra mitad del riesgo:
--      reservations_client_id_fkey -> auth.users(id) ON DELETE CASCADE.
--    Borrar un usuario sigue destruyendo sus reservas. Resolverlo ANTES de
--    implementar cualquier baja de cuenta, y con verificacion propia: la app
--    usa la pista !client_id de PostgREST precisamente por la ambiguedad que
--    esa FK duplicada crea (ReservationsScreen.tsx:206).
-- ═══════════════════════════════════════════════════════════════════════════
