-- ═══════════════════════════════════════════════════════════════════════════
-- sql/781 — EL CALENDARIO MUESTRA SI YA LE TRANSFERI AL GRUPO SU PARTE
-- ═══════════════════════════════════════════════════════════════════════════
--
-- LA PREGUNTA QUE NO SE PODIA RESPONDER DESDE EL CALENDARIO
--   El anticipo del cliente ya se veia (sql/780), pero no si YO ya le mande al
--   proveedor la parte que le toca de ese anticipo. Eso se registra en
--   Finanzas -> Transferencias con admin_register_group_payment(kind='advance'),
--   que guarda la fila en group_reservation_payments con su comprobante.
--   Para saber si un evento ya quedo saldado con el proveedor habia que
--   cruzarse de pantalla.
--
-- EL CAMBIO — tres claves mas en el bloque `deposit`, solo lectura
--   · owed_from_deposit    lo que de ese anticipo le toca al proveedor, con la
--                          formula del negocio:
--                          deposito - (total - ganancia del proveedor).
--                          Sobre 10,000 con anticipo de 5,000 y comision de
--                          2,000, da 3,000, que es exactamente el reparto
--                          acordado.
--   · transferred_to_group  la suma de lo que ya le registre transferido
--   · last_transfer_at      cuando fue la ultima
--
--   La RESTA (cuanto falta) se hace en el modulo compartido, no aqui, para que
--   quede cubierta por las pruebas del calendario. SQL entrega hechos; la
--   aritmetica que el administrador lee va donde se puede probar.
--
--   Las tres quedan en NULL si no hay con que calcularlas, en vez de inventar
--   un cero. Un "ya le transferi 0" y un "no se cuanto le transferi" no son lo
--   mismo, y confundirlos haria que un evento sin registrar pareciera saldado.
--
--   `transferred_to_group` suma TODAS las filas de la reserva, no solo las de
--   kind='advance', porque un liquidacion final tambien es dinero que ya salio
--   hacia el proveedor por ese evento.
--
-- SIGUE SIENDO SOLO PARA EL ADMIN
--   admin_get_event_detail corta con 'not_admin'. Verificado ya en sql/780 con
--   la sesion del dueno del grupo y la del cliente: no devuelven ningun dato.
--
-- APLICADO EN PRODUCCION EL 2026-12-21.
--   md5 previo : 67d2e0c9e09507dd2df36bf60acbadca
--   md5 nuevo  : 62282c86e489186353db722ecb10f86d
--
-- PROBADO ANTES DE APLICAR (transaccion revertida, sobre el evento de muestra):
--   con una transferencia de 1,000 registrada, el bloque devolvio
--   owed_from_deposit=3000.00, transferred_to_group=1000.00 y la fecha de la
--   ultima. Es decir: de los 5,000 de anticipo le tocan 3,000 y le faltan 2,000.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

SAVEPOINT s781_en_transaccion;
RELEASE SAVEPOINT s781_en_transaccion;

DO $pre$
BEGIN
  IF to_regclass('public.group_reservation_payments') IS NULL THEN
    RAISE EXCEPTION 'Precondicion: no existe group_reservation_payments. Abortando.';
  END IF;
END
$pre$;

DO $x$
DECLARE
  v_src   TEXT;
  v_new   TEXT;
  v_ancla TEXT := E'              ''provider_total'',    COALESCE(r.group_earnings, r.base_price),\n';
BEGIN
  SELECT p.prosrc INTO v_src FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='admin_get_event_detail';

  IF v_src IS NULL THEN
    RAISE EXCEPTION 'No existe admin_get_event_detail. Abortando.';
  END IF;
  IF md5(v_src) <> '67d2e0c9e09507dd2df36bf60acbadca' THEN
    RAISE EXCEPTION
      'admin_get_event_detail tiene md5 % y se esperaba 67d2e0c9e09507dd2df36bf60acbadca (el que dejo sql/780). Reauditar. Abortando.',
      md5(v_src);
  END IF;
  IF (SELECT count(*) FROM regexp_matches(v_src, '''provider_total'',    COALESCE\(r\.group_earnings, r\.base_price\),', 'g')) <> 1 THEN
    RAISE EXCEPTION 'El ancla no aparece exactamente una vez. Abortando.';
  END IF;

  v_new := replace(v_src, v_ancla, v_ancla
 || E'              ''owed_from_deposit'', CASE WHEN r.deposit_amount IS NOT NULL AND r.total_price IS NOT NULL\n'
 || E'                                              AND COALESCE(r.group_earnings, r.base_price) IS NOT NULL\n'
 || E'                                         THEN ROUND(r.deposit_amount - (r.total_price - COALESCE(r.group_earnings, r.base_price)), 2) END,\n'
 || E'              ''transferred_to_group'', (SELECT ROUND(SUM(gp.amount), 2) FROM public.group_reservation_payments gp\n'
 || E'                                          WHERE gp.reservation_id = r.id),\n'
 || E'              ''last_transfer_at'',   (SELECT max(COALESCE(gp.transferred_at, gp.created_at))\n'
 || E'                                        FROM public.group_reservation_payments gp\n'
 || E'                                       WHERE gp.reservation_id = r.id),\n');

  IF v_new = v_src OR v_new NOT LIKE '%owed_from_deposit%'
     OR v_new NOT LIKE '%transferred_to_group%' OR v_new NOT LIKE '%last_transfer_at%' THEN
    RAISE EXCEPTION 'El replace no dejo las tres claves. Abortando.';
  END IF;

  EXECUTE format(
    'CREATE OR REPLACE FUNCTION public.admin_get_event_detail(p_event_id UUID) '
    || 'RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''public'' AS %L',
    v_new);
END
$x$;

DO $post$
DECLARE v_md5 TEXT; v_src TEXT; v_sec BOOLEAN;
BEGIN
  SELECT md5(p.prosrc), p.prosrc, p.prosecdef INTO v_md5, v_src, v_sec
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='admin_get_event_detail';

  IF v_md5 = '67d2e0c9e09507dd2df36bf60acbadca' THEN
    RAISE EXCEPTION 'Verificacion: no cambio. Abortando.';
  END IF;
  IF NOT v_sec THEN
    RAISE EXCEPTION 'Verificacion: dejo de ser SECURITY DEFINER. Abortando.';
  END IF;
  IF v_src NOT LIKE '%not_admin%' THEN
    RAISE EXCEPTION 'Verificacion: perdio el corte por rol. SIN ESO quedarian expuestas la comision y las transferencias. Abortando.';
  END IF;
  -- Lo que dejaron sql/780 y el bloque original sigue en pie.
  IF v_src NOT LIKE '%my_commission%' OR v_src NOT LIKE '%g3.has_sound%' THEN
    RAISE EXCEPTION 'Verificacion: se perdio algo de sql/780 o la rama de cotizaciones. Abortando.';
  END IF;

  RAISE NOTICE 'sql/781 OK. Nuevo md5: %', v_md5;
END
$post$;

COMMIT;
