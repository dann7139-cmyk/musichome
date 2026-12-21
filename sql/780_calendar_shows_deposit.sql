-- ═══════════════════════════════════════════════════════════════════════════
-- sql/780 — EL CALENDARIO DEL ADMIN MUESTRA EL ESTADO DEL ANTICIPO
-- ═══════════════════════════════════════════════════════════════════════════
--
-- QUE CIERRA
--   El informe del calendario (docs/calendario-admin/INFORME.md, seccion
--   "Integracion que depende del sistema de anticipos") dejo cinco preguntas
--   operativas SIN responder, porque cuando se escribio los archivos 773-776
--   estaban solo en disco: "su despliegue y su contenido en produccion no se
--   comprobaron". Ya estan los siete aplicados (773, 774, 775, 777, 778, 779),
--   asi que esas fuentes existen y se pueden leer.
--
--   Las cinco preguntas y de donde sale ahora cada una:
--     1. Hay un comprobante y esta pendiente?  -> deposit.proof.status
--     2. Se aprobo o se rechazo?               -> proof.status + confirmed_amount
--                                                 + reviewed_at
--     3. Cuanto resta por cobrar en el evento? -> deposit.remaining
--     4. Quien recibio el dinero?              -> collector (quien DEBE cobrar)
--                                                 + collected_by_role (quien
--                                                   cobro de verdad)
--     5. Que parte es ingreso de Daricefy?     -> my_commission y provider_total
--
-- EL CAMBIO
--   Una sola funcion, admin_get_event_detail, de SOLO LECTURA. Se le agrega la
--   clave 'deposit' a cada proveedor de la rama de RESERVAS. La rama de
--   cotizaciones pendientes NO la lleva, y es correcto: sin reserva no puede
--   haber anticipo.
--
--   'deposit' viene en NULL salvo que la reserva sea de verdad de anticipo. Se
--   reconoce por cualquiera de tres sintomas, no por uno solo:
--     · payment_provider = 'bank_transfer'  (lo que marca sql/773 al aprobar)
--     · payment_status IN ('deposit_pending','deposit_paid')
--     · existe algun comprobante para esa reserva
--   El tercero es el que importa cuando el Admin rechaza: sql/773 devuelve la
--   reserva a 'unpaid' y sin ese EXISTS el intento rechazado desapareceria del
--   detalle como si nunca hubiera pasado.
--
--   my_commission usa la MISMA formula que el resto del sistema:
--   total_price - COALESCE(group_earnings, base_price), y queda en NULL si no
--   hay con que calcularla, en vez de inventar un cero.
--
-- POR QUE ES SEGURO MOSTRAR LA COMISION AQUI
--   admin_get_event_detail corta en seco con 'not_admin' si quien llama no
--   tiene role = 'admin'. Verificado contra produccion: con el JWT de un
--   cliente real devuelve {"ok": false, "error": "not_admin"} y ningun dato.
--   El proveedor jamas pasa por esta funcion, asi que la regla de que el grupo
--   nunca ve las finanzas de Daricefy se mantiene intacta.
--
--   Se aplica con replace() sobre el prosrc y md5 anclado, la tecnica de
--   sql/777, 778 y 779.
--
-- APLICADO EN PRODUCCION EL 2026-12-20.
--   md5 previo : dc177d652fdbf29387c42dac9de2ad5d
--   md5 nuevo  : 67d2e0c9e09507dd2df36bf60acbadca
--
-- PROBADO ANTES DE APLICAR (en transaccion revertida, con usuarios, grupo y
-- evento reales): reserva de 10,000 con anticipo de 5,000 aprobado, cobrador
-- 'admin' y los 5,000 de efectivo ya registrados. El detalle devolvio
-- proof.status=approved, confirmed_amount=5000, remaining=5000,
-- my_commission=2000, provider_total=8000, collector=admin,
-- collected_by_role=admin. Despues: 0 reservas, 0 comprobantes, 0 planes,
-- 0 cobros.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

SAVEPOINT s780_en_transaccion;
RELEASE SAVEPOINT s780_en_transaccion;

-- ── PRECONDICIONES ──────────────────────────────────────────────────────────
DO $pre$
DECLARE v_falta TEXT;
BEGIN
  SELECT string_agg(t, ', ') INTO v_falta
    FROM (VALUES ('public.deposit_payment_proofs'),
                 ('public.event_remaining_plan'),
                 ('public.event_cash_collections')) AS v(t)
   WHERE to_regclass(t) IS NULL;
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'Precondicion 1: faltan las tablas %. Aplicar sql/773 y sql/775 antes. Abortando.', v_falta;
  END IF;
END
$pre$;

-- ── EL CAMBIO ───────────────────────────────────────────────────────────────
DO $x$
DECLARE
  v_src    TEXT;
  v_new    TEXT;
  v_ancla  TEXT := E'          ''has_own_sound'', g.has_sound,\n';
  v_bloque TEXT;
BEGIN
  SELECT p.prosrc INTO v_src FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='admin_get_event_detail';

  IF v_src IS NULL THEN
    RAISE EXCEPTION 'Precondicion 2: no existe admin_get_event_detail. Abortando.';
  END IF;
  IF md5(v_src) <> 'dc177d652fdbf29387c42dac9de2ad5d' THEN
    RAISE EXCEPTION
      'admin_get_event_detail tiene md5 % y se esperaba dc177d652fdbf29387c42dac9de2ad5d. Alguien la cambio. Reauditar. Abortando.',
      md5(v_src);
  END IF;

  -- El ancla es la rama de RESERVAS (alias g). La de cotizaciones usa g3, asi
  -- que no se toca: sin reserva no hay anticipo posible.
  IF (SELECT count(*) FROM regexp_matches(v_src, '''has_own_sound'', g\.has_sound,', 'g')) <> 1 THEN
    RAISE EXCEPTION 'El ancla de la rama de reservas no aparece exactamente una vez. Abortando.';
  END IF;

  v_bloque :=
    v_ancla
 || E'          ''deposit'', CASE\n'
 || E'            WHEN COALESCE(r.payment_provider,'''') = ''bank_transfer''\n'
 || E'                 OR r.payment_status IN (''deposit_pending'',''deposit_paid'')\n'
 || E'                 OR EXISTS (SELECT 1 FROM public.deposit_payment_proofs dpx WHERE dpx.reservation_id = r.id)\n'
 || E'            THEN jsonb_build_object(\n'
 || E'              ''payment_status'',    r.payment_status,\n'
 || E'              ''deposit_amount'',    r.deposit_amount,\n'
 || E'              ''remaining'',         CASE WHEN r.deposit_amount IS NOT NULL AND r.total_price IS NOT NULL\n'
 || E'                                         THEN ROUND(r.total_price - r.deposit_amount, 2) END,\n'
 || E'              ''proof'',             (SELECT jsonb_build_object(''status'', dp.status,\n'
 || E'                                             ''declared_amount'', dp.declared_amount,\n'
 || E'                                             ''confirmed_amount'', dp.confirmed_amount,\n'
 || E'                                             ''reviewed_at'', dp.reviewed_at)\n'
 || E'                                       FROM public.deposit_payment_proofs dp\n'
 || E'                                      WHERE dp.reservation_id = r.id\n'
 || E'                                      ORDER BY dp.created_at DESC LIMIT 1),\n'
 || E'              ''collector'',         COALESCE((SELECT pl.collector FROM public.event_remaining_plan pl\n'
 || E'                                                WHERE pl.reservation_id = r.id), ''group''),\n'
 || E'              ''cash_collected'',    (SELECT ROUND(SUM(cc.amount), 2) FROM public.event_cash_collections cc\n'
 || E'                                       WHERE cc.reservation_id = r.id),\n'
 || E'              ''collected_by_role'', (SELECT cc.collected_by_role FROM public.event_cash_collections cc\n'
 || E'                                       WHERE cc.reservation_id = r.id ORDER BY cc.created_at DESC LIMIT 1),\n'
 || E'              ''provider_total'',    COALESCE(r.group_earnings, r.base_price),\n'
 || E'              ''my_commission'',     CASE WHEN COALESCE(r.group_earnings, r.base_price) IS NOT NULL\n'
 || E'                                              AND r.total_price IS NOT NULL\n'
 || E'                                         THEN ROUND(r.total_price - COALESCE(r.group_earnings, r.base_price), 2) END\n'
 || E'            ) END,\n';

  v_new := replace(v_src, v_ancla, v_bloque);

  IF v_new = v_src OR v_new NOT LIKE '%''deposit''%' THEN
    RAISE EXCEPTION 'El replace no dejo el bloque del anticipo. Abortando.';
  END IF;

  EXECUTE format(
    'CREATE OR REPLACE FUNCTION public.admin_get_event_detail(p_event_id UUID) '
    || 'RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''public'' AS %L',
    v_new);
END
$x$;

-- ── VERIFICACION ────────────────────────────────────────────────────────────
DO $post$
DECLARE v_md5 TEXT; v_sec BOOLEAN; v_src TEXT;
BEGIN
  SELECT md5(p.prosrc), p.prosecdef, p.prosrc INTO v_md5, v_sec, v_src
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='admin_get_event_detail';

  IF v_md5 = 'dc177d652fdbf29387c42dac9de2ad5d' THEN
    RAISE EXCEPTION 'Verificacion: la funcion no cambio. Abortando.';
  END IF;
  IF NOT v_sec THEN
    RAISE EXCEPTION 'Verificacion: dejo de ser SECURITY DEFINER. Abortando.';
  END IF;
  IF v_src NOT LIKE '%not_admin%' THEN
    RAISE EXCEPTION 'Verificacion: perdio el corte por rol admin. SIN ESO la comision quedaria expuesta. Abortando.';
  END IF;
  -- La rama de cotizaciones sigue intacta y sin bloque de anticipo.
  IF v_src NOT LIKE '%g3.has_sound%' THEN
    RAISE EXCEPTION 'Verificacion: se daño la rama de cotizaciones. Abortando.';
  END IF;

  RAISE NOTICE 'sql/780 OK. Nuevo md5: %', v_md5;
END
$post$;

COMMIT;

-- ═══════════════════════════════════════════════════════════════════════════
-- SI HAY QUE REVERTIRLO
--   Se quita el bloque con la misma tecnica, recortando desde
--   "          'deposit', CASE" hasta la linea "            ) END," inclusive, y
--   anclando el md5 nuevo. Es una funcion de SOLO LECTURA: revertirla no toca
--   ni un peso, solo deja el calendario sin mostrar el estado del anticipo.
-- ═══════════════════════════════════════════════════════════════════════════
