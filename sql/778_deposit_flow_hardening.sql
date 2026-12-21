-- ═══════════════════════════════════════════════════════════════════════════
-- sql/778 — CIERRE DE UN HUECO DE DINERO EN EL ANTICIPO + AVISO AL PROVEEDOR
-- ═══════════════════════════════════════════════════════════════════════════
--
-- Hallazgos de la auditoria del flujo de anticipo del 2026-12-20, con sql/773,
-- 774, 775 y 777 ya aplicados.
--
-- APLICADO EN PRODUCCION EL 2026-12-20, en dos transacciones (primero los
-- REVOKE, luego la funcion), con prueba funcional previa revertida.
--   client_submit_deposit_proof  md5 previo: f39cf87bef48c0fd64e17eaa9ed267aa
--                                md5 nuevo : 06a247b3ec7bcc880e0ab83b59f74fe0
--
-- PRUEBA FUNCIONAL (en transaccion revertida, con usuarios y grupo reales):
--   el cliente sube su comprobante -> RPC ok, reserva en deposit_pending,
--   1 comprobante creado, 1 aviso al Admin, 1 acuse al cliente y 1 aviso NUEVO
--   al dueno del grupo con la fecha real del evento. Verificado despues que no
--   quedo ninguna fila: 0 reservas, 0 comprobantes, 0 objetos en el bucket.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- HALLAZGO A (GRAVE, DINERO) — el cliente podia declararse pagado a si mismo
-- ─────────────────────────────────────────────────────────────────────────────
--   Existen en produccion dos RPC viejas del anticipo original que NINGUNA
--   version de la app ha llamado jamas (verificado con `git log -S` sobre todo
--   el historial del repositorio, en src/, web/, navigation/ y App.tsx: cero
--   commits). Las dos son SECURITY DEFINER y las dos estaban concedidas a
--   `anon` y `authenticated`:
--
--     client_confirm_deposit_paid(p_reservation_id uuid)
--       UPDATE reservations SET payment_status = 'deposit_paid'
--        WHERE id = ... AND client_id = auth.uid()
--          AND status IN ('accepted','confirmed')
--          AND (payment_status IS NULL OR payment_status = 'deposit_pending');
--
--     client_mark_deposit_pending(p_reservation_id uuid)
--       UPDATE reservations SET payment_status = 'deposit_pending' ...
--
--   POR QUE ES GRAVE. `client_confirm_deposit_paid` deja la reserva en
--   'deposit_paid' SIN dinero, SIN comprobante y SIN revision de nadie. Basta
--   que el propio cliente dueno de la reserva invoque el endpoint RPC con la
--   llave publicable. Y 'deposit_paid' no es un estado decorativo:
--
--     · `isPaid()` de la app lo cuenta como pagado, asi que el proveedor ve su
--       evento como cobrado.
--     · release_group_earnings_atomic ADMITE
--       payment_status IN ('paid','fully_paid','deposit_paid') y calcula el
--       importe con COALESCE(group_earnings, base_price), es decir **del precio
--       de la reserva, no del dinero realmente recibido**.
--     · La exclusion que puso sql/774 NO lo frena: esa se reconoce por
--       payment_provider = 'bank_transfer', y esta funcion vieja no toca
--       payment_provider.
--
--   Resultado: con la llegada verificada, al terminar el evento se le acredita
--   al proveedor la ganancia completa de un pago que nunca entro. El dinero
--   sale de la plataforma.
--
--   `client_mark_deposit_pending` es menos grave pero tambien sobra: deja la
--   reserva en 'deposit_pending' sin ningun comprobante, que es justo el estado
--   que sql/773 usa para decir "hay un comprobante esperando revision". Dos
--   significados para el mismo valor.
--
--   CORRECCION: se les revoca EXECUTE a `anon`, a `authenticated` y a PUBLIC.
--   NO se hace DROP a proposito: revocar es reversible de una linea, no toca
--   ninguna otra definicion y basta para cerrar el acceso. Como ninguna version
--   publicada de la app las llama, revocar NO rompe ninguna app instalada, que
--   es el riesgo que obligo a dejar sql/697 sin aplicar.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- HALLAZGO B — el proveedor no se enteraba de que su evento estaba en juego
-- ─────────────────────────────────────────────────────────────────────────────
--   Cuando el cliente sube su comprobante, sql/773 avisa al Admin y le da acuse
--   al cliente, pero al proveedor NO le llega nada. Se entera recien cuando el
--   Admin aprueba. Entre una cosa y otra su fecha ya esta apartada por el
--   trigger de disponibilidad y el no sabe por que.
--
--   CORRECCION: se le avisa al dueno del grupo en cuanto entra el comprobante,
--   con un aviso que NO promete nada: "posible evento". Sin importe, porque el
--   monto que vale es el que el Admin confirme contra el banco, no el que el
--   cliente declare.
--
--   El cambio se aplica con replace() sobre el propio prosrc, anclando el md5
--   antes y verificandolo despues, para no transcribir el cuerpo de la funcion.
--   Es la misma tecnica de sql/777.
--
--     md5 previo esperado : f39cf87bef48c0fd64e17eaa9ed267aa
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LO QUE SE REVISO Y NO HIZO FALTA TOCAR
-- ─────────────────────────────────────────────────────────────────────────────
--   · isPaid() de la app SI incluye 'deposit_paid': el proveedor ve bien su
--     evento una vez aprobado el anticipo.
--   · Las notificaciones de sql/775 estan completas en los dos sentidos: al
--     fijar quien cobra el resto avisa al proveedor y al cliente, y al
--     registrar el cobro avisa al proveedor, al cliente y al Admin.
--   · Ninguna funcion de pago de la plataforma avisa a los INTEGRANTES del
--     grupo, solo al dueno: ni siquiera la de tarjeta (_apply_confirmed_credit)
--     ni la de liberacion (release_group_earnings_atomic). El anticipo es
--     consistente con eso, asi que NO se cambia aqui. Si algun dia se quiere
--     avisar al talento, es una decision de plataforma y va en su propio
--     archivo, para los dos flujos a la vez.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- ESTADO DE LOS DATOS AL APLICAR (verificado, solo SELECT)
-- ─────────────────────────────────────────────────────────────────────────────
--   0 reservas, 0 comprobantes, 0 planes de cobro, 0 cobros en efectivo y los
--   datos bancarios del Admin sin capturar. No hay nada que reparar hacia
--   atras: estas correcciones son solo hacia adelante.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

-- Comprueba que de verdad estamos dentro de una transaccion.
SAVEPOINT s778_en_transaccion;
RELEASE SAVEPOINT s778_en_transaccion;

-- ── PRECONDICIONES ──────────────────────────────────────────────────────────
DO $pre$
DECLARE
  v_md5 TEXT;
BEGIN
  IF to_regclass('public.deposit_payment_proofs') IS NULL THEN
    RAISE EXCEPTION 'Precondicion 1: falta sql/773 (no existe deposit_payment_proofs). Abortando.';
  END IF;

  SELECT md5(p.prosrc) INTO v_md5
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname='public' AND p.proname='client_submit_deposit_proof';

  IF v_md5 IS NULL THEN
    RAISE EXCEPTION 'Precondicion 2: no existe client_submit_deposit_proof. Abortando.';
  END IF;
  IF v_md5 <> 'f39cf87bef48c0fd64e17eaa9ed267aa' THEN
    RAISE EXCEPTION
      'Precondicion 2: client_submit_deposit_proof tiene md5 % y se esperaba f39cf87bef48c0fd64e17eaa9ed267aa. Alguien la cambio. Reauditar antes de seguir. Abortando.',
      v_md5;
  END IF;

  -- El tipo 'reservation' tiene que seguir admitido por el CHECK.
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='public.notifications'::regclass
       AND conname='notifications_type_check'
       AND pg_get_constraintdef(oid) LIKE '%''reservation''%'
  ) THEN
    RAISE EXCEPTION 'Precondicion 3: notifications.type ya no admite reservation. Abortando.';
  END IF;
END
$pre$;

-- ── HALLAZGO A — cerrar el acceso a las dos RPC viejas ──────────────────────
-- Se usa to_regprocedure para no fallar si alguna ya no existiera. OJO con la
-- leccion de sql/722: to_regprocedure ignora argumentos DEFAULT y nombres de
-- parametro, asi que aqui se nombran los tipos exactos y nada mas.
DO $revocar$
DECLARE
  v_fn   TEXT;
  v_oid  oid;
  v_n    INT := 0;
BEGIN
  FOREACH v_fn IN ARRAY ARRAY[
    'public.client_confirm_deposit_paid(uuid)',
    'public.client_mark_deposit_pending(uuid)'
  ] LOOP
    v_oid := to_regprocedure(v_fn);
    IF v_oid IS NULL THEN
      RAISE NOTICE 'No existe %, nada que revocar.', v_fn;
      CONTINUE;
    END IF;
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', v_fn);
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM anon', v_fn);
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM authenticated', v_fn);
    v_n := v_n + 1;
    RAISE NOTICE 'EXECUTE revocado en % (PUBLIC, anon, authenticated).', v_fn;
  END LOOP;

  IF v_n = 0 THEN
    RAISE EXCEPTION 'Hallazgo A: no se encontro ninguna de las dos funciones. Reauditar. Abortando.';
  END IF;
END
$revocar$;

-- ── HALLAZGO B — avisar al proveedor en cuanto entra el comprobante ─────────
DO $aviso$
DECLARE
  v_src    TEXT;
  v_nuevo  TEXT;
  v_ancla  TEXT := E'  RETURN jsonb_build_object(''ok'', true, ''proof_id'', v_proof_id,';
  v_bloque TEXT;
BEGIN
  SELECT p.prosrc INTO v_src
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname='public' AND p.proname='client_submit_deposit_proof';

  IF (SELECT count(*) FROM regexp_matches(v_src, regexp_replace(v_ancla, '([().*+?\[\]{}|^$\\])', E'\\\\\\1', 'g'), 'g')) <> 1 THEN
    RAISE EXCEPTION 'Hallazgo B: el ancla no aparece exactamente una vez. Abortando.';
  END IF;

  -- Aviso al dueno del grupo. Sin importe a proposito: el monto bueno es el
  -- que el Admin confirme contra el banco, no el que el cliente declare.
  -- La fecha se consulta aparte porque v_res no trae event_date.
  v_bloque :=
    E'  -- sql/778. Al proveedor: su fecha ya quedo apartada por el trigger de\n'
 || E'  -- disponibilidad en cuanto entro este comprobante, asi que tiene que saber\n'
 || E'  -- por que. El aviso NO promete nada todavia: lo confirma el Admin.\n'
 || E'  INSERT INTO public.notifications (user_id, type, title, body, data)\n'
 || E'  SELECT g.owner_id, ''reservation'',\n'
 || E'         ''Posible evento — anticipo en revision'',\n'
 || E'         format(''Un cliente envio el comprobante de su anticipo para tu evento del %s. Lo estamos verificando con el banco y te avisamos en cuanto quede confirmado. Todavia no lo des por hecho.'',\n'
 || E'                COALESCE((SELECT r2.event_date::TEXT FROM public.reservations r2 WHERE r2.id = p_reservation_id), ''fecha por definir'')),\n'
 || E'         jsonb_build_object(''reservation_id'', p_reservation_id,\n'
 || E'                            ''screen'', ''GroupReservations'')\n'
 || E'  FROM public.groups g\n'
 || E'  WHERE g.id = v_res.group_id AND g.owner_id IS NOT NULL;\n'
 || E'\n';

  v_nuevo := replace(v_src, v_ancla, v_bloque || v_ancla);

  IF v_nuevo = v_src THEN
    RAISE EXCEPTION 'Hallazgo B: el replace no cambio nada. Abortando.';
  END IF;

  EXECUTE format(
    'CREATE OR REPLACE FUNCTION public.client_submit_deposit_proof('
    || 'p_reservation_id UUID, p_receipt_path TEXT, p_declared_amount NUMERIC, '
    || 'p_transferred_at TIMESTAMPTZ, p_transfer_reference TEXT DEFAULT NULL, '
    || 'p_note TEXT DEFAULT NULL) RETURNS JSONB '
    || 'LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''public'' AS %L',
    v_nuevo);

  RAISE NOTICE 'client_submit_deposit_proof actualizada: ahora avisa al proveedor.';
END
$aviso$;

-- ── VERIFICACION POSTERIOR ──────────────────────────────────────────────────
DO $post$
DECLARE
  v_md5    TEXT;
  v_malos  TEXT;
  v_avisa  BOOLEAN;
  v_secdef BOOLEAN;
BEGIN
  -- A. ni anon ni authenticated pueden ya con las dos viejas.
  SELECT string_agg(f.fn || ' -> ' || f.rol, ', ')
    INTO v_malos
    FROM (
      SELECT v.fn, r.rolname AS rol
        FROM (VALUES ('public.client_confirm_deposit_paid(uuid)'),
                     ('public.client_mark_deposit_pending(uuid)')) AS v(fn)
        CROSS JOIN (VALUES ('anon'), ('authenticated')) AS r(rolname)
       WHERE to_regprocedure(v.fn) IS NOT NULL
         AND has_function_privilege(r.rolname, to_regprocedure(v.fn), 'EXECUTE')
    ) f;

  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Verificacion A: todavia pueden ejecutar: %. Abortando.', v_malos;
  END IF;

  -- B. la funcion nueva avisa al proveedor, sigue siendo SECDEF y cambio de md5.
  SELECT md5(p.prosrc),
         (p.prosrc LIKE '%Posible evento%'),
         p.prosecdef
    INTO v_md5, v_avisa, v_secdef
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname='public' AND p.proname='client_submit_deposit_proof';

  IF NOT v_avisa THEN
    RAISE EXCEPTION 'Verificacion B: el aviso al proveedor no quedo en el cuerpo. Abortando.';
  END IF;
  IF NOT v_secdef THEN
    RAISE EXCEPTION 'Verificacion B: la funcion dejo de ser SECURITY DEFINER. Abortando.';
  END IF;
  IF v_md5 = 'f39cf87bef48c0fd64e17eaa9ed267aa' THEN
    RAISE EXCEPTION 'Verificacion B: el md5 no cambio. Abortando.';
  END IF;

  -- Las dos protecciones que sql/773 y 777 dejaron vivas siguen ahi.
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname='confirm_reservation_payment_v2'
       AND p.prosrc LIKE '%''deposit_paid''%'
  ) THEN
    RAISE EXCEPTION 'Verificacion C: se perdio el bloqueo de cobro duplicado de sql/777. Abortando.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname='release_group_earnings_atomic'
       AND p.prosrc LIKE '%bank_transfer%'
  ) THEN
    RAISE EXCEPTION 'Verificacion C: se perdio la exclusion de sql/774. Abortando.';
  END IF;

  RAISE NOTICE 'sql/778 OK. Nuevo md5 de client_submit_deposit_proof: %', v_md5;
END
$post$;

COMMIT;

-- ═══════════════════════════════════════════════════════════════════════════
-- VERIFICACION MANUAL (solo lectura)
-- ═══════════════════════════════════════════════════════════════════════════
--   SELECT r.rolname, has_function_privilege(r.rolname,
--            to_regprocedure('public.client_confirm_deposit_paid(uuid)'), 'EXECUTE') AS puede
--     FROM (VALUES ('anon'),('authenticated')) r(rolname);
--   Esperado: false en las dos.
--
--   SELECT md5(prosrc), prosrc LIKE '%Posible evento%'
--     FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
--    WHERE n.nspname='public' AND p.proname='client_submit_deposit_proof';
--   Esperado: md5 distinto de f39cf87bef48c0fd64e17eaa9ed267aa, y true.
-- ═══════════════════════════════════════════════════════════════════════════
