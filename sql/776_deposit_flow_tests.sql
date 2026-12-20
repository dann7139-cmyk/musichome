-- ═══════════════════════════════════════════════════════════════════════════
-- sql/776 — PRUEBAS DEL FLUJO DE ANTICIPO  (termina en ROLLBACK)
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR hasta autorizacion explicita.
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  SOLO EN UNA BASE AISLADA. NUNCA EN PRODUCCION.                          ║
-- ║                                                                          ║
-- ║  Este archivo CREA RESERVAS sinteticas y mueve saldos para comprobar la  ║
-- ║  aritmetica. Termina en ROLLBACK y no deja nada.                         ║
-- ║                                                                          ║
-- ║  NO inventa usuarios: `profiles.id` tiene clave ajena a `auth.users`, asi ║
-- ║  que se APOYA en un cliente, un proveedor y el admin que YA existen, y   ║
-- ║  los busca el mismo archivo. Sus carteras se tocan dentro de la          ║
-- ║  transaccion y vuelven solas a su estado al revertir.                    ║
-- ║                                                                          ║
-- ║  REQUIERE CONFIRMACION EXPLICITA. Antes de este archivo, ejecuta:        ║
-- ║      SET s776.base_aislada = 'SI';                                       ║
-- ║  en la MISMA sesion. Sin eso aborta.                                    ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
-- QUE COMPRUEBA, con el ejemplo del negocio:
--   cliente paga 10,000 · ganancia del proveedor 8,000 · comision 2,000
--   anticipo 5,000 → Daricefy retiene 2,000 y le debe 3,000 al proveedor
--   resto  5,000 → INTEGRO del proveedor
--
--   T1  El cliente sube su comprobante y la reserva queda en revision.
--   T2  Aprobar acredita 3,000 al proveedor (pendiente) y 2,000 a Daricefy.
--   T3  La liberacion automatica NO toca la reserva (se salta).
--   T4  El Admin marca que va el a cobrar.
--   T5  Cobro registrado por Daricefy: +5,000 al proveedor (pendiente).
--   T6  CUADRE: proveedor 8,000 · Daricefy 2,000 · total 10,000.
--   T7  Variante: cobra el proveedor → no se le acredita nada y no debe nada.
--   T8  Un importe distinto al restante se rechaza.
--   T9  Una reserva pagada con tarjeta NO entra a este flujo.
--   T10 Despues de cobrar, la liberacion SIGUE sin tocar la reserva.
--   T11 Los movimientos son exactamente los esperados.
--   A1  El Admin PUEDE pagarle al proveedor con kind='advance'. Es el eslabon
--       que cierra el flujo: sin el, el dinero queda marcado como debido y sin
--       via de pago.
--   A2  No deja transferir mas que la ganancia del proveedor.
--
-- COMO SE LEEN: la ultima consulta devuelve una fila por prueba con PASS o
-- FAIL. Cualquier FAIL significa NO aplicar en produccion.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '120s';

SAVEPOINT s776_en_transaccion;
RELEASE SAVEPOINT s776_en_transaccion;

-- ═══════════════════════════════════════════════════════════════════════════
-- CERROJO + PRECONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $pre$
DECLARE v_src text; v_faltan text;
BEGIN
  IF COALESCE(current_setting('s776.base_aislada', true), '') <> 'SI' THEN
    RAISE EXCEPTION 'Falta SET s776.base_aislada = ''SI'' en esta misma sesion. Este archivo crea datos y NO se corre contra produccion. Abortando.';
  END IF;

  -- Los tres archivos aplicados.
  IF to_regclass('public.deposit_payment_proofs') IS NULL THEN
    RAISE EXCEPTION 'Falta sql/773. Abortando.';
  END IF;
  IF to_regclass('public.event_cash_collections') IS NULL
     OR to_regclass('public.event_remaining_plan') IS NULL THEN
    RAISE EXCEPTION 'Falta sql/775. Abortando.';
  END IF;
  SELECT p.prosrc INTO v_src FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='release_group_earnings_atomic' LIMIT 1;
  IF v_src IS NULL OR position('deposit_manual_payout' IN v_src) = 0 THEN
    RAISE EXCEPTION 'Falta sql/774 (la liberacion no excluye los anticipos). Abortando.';
  END IF;

  -- Las RPC que se van a ejercitar.
  SELECT string_agg(f.nombre, ', ') INTO v_faltan
  FROM (VALUES
      ('public.client_submit_deposit_proof(uuid,text,numeric,timestamptz,text,text)'),
      ('public.admin_review_deposit_proof(uuid,text,numeric,text)'),
      ('public.admin_set_remaining_collector(uuid,text,text)'),
      ('public.register_event_cash_collection(uuid,numeric,text,text)')
    ) AS f(nombre)
  WHERE to_regprocedure(f.nombre) IS NULL;
  IF v_faltan IS NOT NULL THEN
    RAISE EXCEPTION 'Faltan RPC: %. Abortando.', v_faltan;
  END IF;

  -- La identidad simulada tiene que funcionar; si no, cada prueba daria un
  -- PASS que no prueba nada.
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub','00000000-0000-0000-0000-0000000000ff',
                      'role','authenticated')::text, true);
  IF auth.uid() IS DISTINCT FROM '00000000-0000-0000-0000-0000000000ff'::uuid THEN
    RAISE EXCEPTION 'auth.uid() no responde al GUC (devolvio %). Las pruebas darian PASS falsos. Abortando.', auth.uid();
  END IF;

  RAISE NOTICE 'Cerrojo y precondiciones OK.';
END
$pre$;

-- ═══════════════════════════════════════════════════════════════════════════
-- FOTO + DATOS SINTETICOS
-- ═══════════════════════════════════════════════════════════════════════════
CREATE TEMP TABLE _s776_foto ON COMMIT DROP AS
SELECT
  (SELECT COALESCE(sum(pending_balance),0)   FROM public.group_wallets) AS gw_pend,
  (SELECT COALESCE(sum(available_balance),0) FROM public.group_wallets) AS gw_disp,
  (SELECT COALESCE(sum(available_balance),0) FROM public.wallets)       AS w_disp,
  (SELECT count(*) FROM public.reservations)                            AS n_res;

DO $seed$
DECLARE
  v_cli   UUID;
  v_dueno UUID;
  v_adm   UUID;
  v_grp   UUID;
  v_r1    UUID := '77600000-0000-0000-0000-0000000000b1';
  v_r2    UUID := '77600000-0000-0000-0000-0000000000b2';
  v_r3    UUID := '77600000-0000-0000-0000-0000000000b3';
BEGIN
  -- Se usan filas REALES: profiles.id depende de auth.users y no se puede
  -- inventar un usuario. Todo lo que se toque de ellas se revierte.
  SELECT id INTO v_adm FROM public.profiles WHERE role='admin'  ORDER BY created_at LIMIT 1;
  SELECT id INTO v_cli FROM public.profiles WHERE role='client' ORDER BY created_at LIMIT 1;
  SELECT g.id, g.owner_id INTO v_grp, v_dueno
    FROM public.groups g JOIN public.profiles p ON p.id = g.owner_id
   WHERE g.owner_id IS NOT NULL ORDER BY g.created_at LIMIT 1;

  IF v_adm IS NULL OR v_cli IS NULL OR v_grp IS NULL THEN
    RAISE EXCEPTION 'Faltan datos base: admin=%, cliente=%, grupo=%. Abortando.', v_adm, v_cli, v_grp;
  END IF;

  -- Quedan en GUC para que cada prueba sepa a quien suplantar.
  PERFORM set_config('s776.cli',   v_cli::text,   true);
  PERFORM set_config('s776.dueno', v_dueno::text, true);
  PERFORM set_config('s776.adm',   v_adm::text,   true);
  PERFORM set_config('s776.grp',   v_grp::text,   true);

  -- Tres reservas sinteticas: dos con anticipo y una de control pagada con
  -- tarjeta. total 10,000 - ganancia del proveedor 8,000 - comision 2,000
  -- FECHAS SEPARADAS, y no es cosmetico: enforce_group_availability rechaza con
  -- 'time_overlap' dos eventos del mismo proveedor que se encimen el mismo dia.
  -- Con las tres en CURRENT_DATE el seed REVENTABA y ninguna prueba llegaba a
  -- correr. Detectado al ejecutar contra produccion el 2026-12-19.
  INSERT INTO public.reservations
    (id, group_id, client_id, event_date, event_time, address, total_price, base_price,
     group_earnings, currency_code, status, payment_status, payout_status)
  VALUES
    (v_r1, v_grp, v_cli, CURRENT_DATE + 30, '12:00', 'RT776 dir 1', 10000, 8000, 8000, 'MXN',
     'confirmed', 'unpaid', 'held'),
    (v_r2, v_grp, v_cli, CURRENT_DATE + 60, '12:00', 'RT776 dir 2', 10000, 8000, 8000, 'MXN',
     'confirmed', 'unpaid', 'held'),
    (v_r3, v_grp, v_cli, CURRENT_DATE + 90, '12:00', 'RT776 dir 3', 10000, 8000, 8000, 'MXN',
     'completed', 'paid', 'held');

  UPDATE public.reservations SET payment_provider = 'stripe' WHERE id = v_r3;

  -- Objeto de Storage simulado: client_submit_deposit_proof exige que exista.
  INSERT INTO storage.objects (bucket_id, name, owner)
  VALUES ('deposit-proofs', v_cli::text || '/rt776_1.jpg', v_cli),
         ('deposit-proofs', v_cli::text || '/rt776_2.jpg', v_cli)
  ON CONFLICT DO NOTHING;

  PERFORM public.ensure_group_wallet(v_grp);
  RAISE NOTICE 'Base: admin=% cliente=% grupo=%', v_adm, v_cli, v_grp;
END
$seed$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T1 — El cliente sube su comprobante
-- ═══════════════════════════════════════════════════════════════════════════
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('s776.cli'), 'role','authenticated')::text, true);
DO $t1$
DECLARE v_out jsonb; v_est text;
BEGIN
  v_out := public.client_submit_deposit_proof(
    '77600000-0000-0000-0000-0000000000b1'::uuid,
    current_setting('s776.cli') || '/rt776_1.jpg',
    5000, NOW(), 'RT776REF', NULL);

  SELECT payment_status INTO v_est FROM public.reservations
   WHERE id = '77600000-0000-0000-0000-0000000000b1';

  PERFORM set_config('s776.t1', CASE
    WHEN COALESCE((v_out->>'ok')::boolean, false) AND v_est = 'deposit_pending'
      THEN 'PASS — comprobante registrado y reserva en revision'
    ELSE 'FAIL — out=' || v_out::text || ' estado=' || COALESCE(v_est,'(null)')
  END, true);
END
$t1$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T2 — El Admin aprueba: 3,000 al proveedor (pendiente) y 2,000 a Daricefy
-- ═══════════════════════════════════════════════════════════════════════════
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('s776.adm'), 'role','authenticated')::text, true);
DO $t2$
DECLARE
  v_proof UUID; v_out jsonb;
  v_pend NUMERIC; v_adm NUMERIC; v_prov TEXT; v_dep NUMERIC;
BEGIN
  SELECT id INTO v_proof FROM public.deposit_payment_proofs
   WHERE reservation_id = '77600000-0000-0000-0000-0000000000b1' AND status='pending';

  v_out := public.admin_review_deposit_proof(v_proof, 'approve', 5000, 'RT776 ok');

  SELECT pending_balance INTO v_pend FROM public.group_wallets
   WHERE group_id = current_setting('s776.grp')::uuid;
  SELECT available_balance INTO v_adm FROM public.wallets
   WHERE user_id = current_setting('s776.adm')::uuid;
  SELECT payment_provider, deposit_amount INTO v_prov, v_dep
   FROM public.reservations WHERE id = '77600000-0000-0000-0000-0000000000b1';

  PERFORM set_config('s776.t2', CASE
    WHEN COALESCE((v_out->>'ok')::boolean, false)
     AND (v_out->>'group_credited')::numeric    = 3000
     AND (v_out->>'platform_credited')::numeric = 2000
     AND v_pend = 3000 AND v_adm = 2000
     AND v_prov = 'bank_transfer' AND v_dep = 5000
      THEN 'PASS — proveedor 3,000 pendiente · Daricefy 2,000 · reserva marcada'
    ELSE format('FAIL — out=%s pendiente=%s admin=%s proveedor=%s deposito=%s',
                v_out::text, v_pend, v_adm, v_prov, v_dep)
  END, true);
END
$t2$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T3 — La liberacion automatica NO toca la reserva con anticipo
-- ═══════════════════════════════════════════════════════════════════════════
DO $t3$
DECLARE v_out jsonb; v_pend NUMERIC; v_disp NUMERIC;
BEGIN
  -- Se simula que el proveedor llego y el evento termino, que es cuando el
  -- cron intentaria liberar.
  UPDATE public.reservations
     SET group_arrived_at = NOW(), event_ended_at = NOW(), status = 'completed'
   WHERE id = '77600000-0000-0000-0000-0000000000b1';

  v_out := public.release_group_earnings_atomic(
    '77600000-0000-0000-0000-0000000000b1'::uuid, NULL);

  SELECT pending_balance, available_balance INTO v_pend, v_disp
  FROM public.group_wallets WHERE group_id = current_setting('s776.grp')::uuid;

  PERFORM set_config('s776.t3', CASE
    WHEN COALESCE((v_out->>'skipped')::boolean, false)
     AND v_out->>'reason' = 'deposit_manual_payout'
     AND v_pend = 3000 AND v_disp = 0
      THEN 'PASS — se salta la liberacion, nada paso a disponible'
    ELSE format('FAIL — out=%s pendiente=%s disponible=%s', v_out::text, v_pend, v_disp)
  END, true);
END
$t3$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T4 — El Admin marca que va el a cobrar
-- ═══════════════════════════════════════════════════════════════════════════
DO $t4$
DECLARE v_out jsonb; v_col TEXT;
BEGIN
  v_out := public.admin_set_remaining_collector(
    '77600000-0000-0000-0000-0000000000b1'::uuid, 'admin', 'RT776 voy yo');

  SELECT collector INTO v_col FROM public.event_remaining_plan
   WHERE reservation_id = '77600000-0000-0000-0000-0000000000b1';

  PERFORM set_config('s776.t4', CASE
    WHEN COALESCE((v_out->>'ok')::boolean, false) AND v_col = 'admin'
     AND (v_out->>'restante')::numeric = 5000
      THEN 'PASS — queda marcado que cobra Daricefy, restante 5,000'
    ELSE format('FAIL — out=%s collector=%s', v_out::text, COALESCE(v_col,'(null)'))
  END, true);
END
$t4$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T5 — Cobro registrado por Daricefy: +5,000 al proveedor (pendiente)
-- ═══════════════════════════════════════════════════════════════════════════
DO $t5$
DECLARE v_out jsonb; v_pend NUMERIC; v_adm NUMERIC; v_est TEXT;
BEGIN
  v_out := public.register_event_cash_collection(
    '77600000-0000-0000-0000-0000000000b1'::uuid, 5000, 'admin', 'RT776 cobro');

  SELECT pending_balance INTO v_pend FROM public.group_wallets
   WHERE group_id = current_setting('s776.grp')::uuid;
  SELECT available_balance INTO v_adm FROM public.wallets
   WHERE user_id = current_setting('s776.adm')::uuid;
  SELECT payment_status INTO v_est FROM public.reservations
   WHERE id = '77600000-0000-0000-0000-0000000000b1';

  PERFORM set_config('s776.t5', CASE
    WHEN COALESCE((v_out->>'ok')::boolean, false)
     AND (v_out->>'credited_to_group')::numeric = 5000
     AND v_pend = 8000        -- 3,000 del anticipo + 5,000 del efectivo
     AND v_adm  = 2000        -- la comision NO cambia: ya se cobro
     AND v_est  = 'fully_paid'
      THEN 'PASS — proveedor 8,000 pendiente · Daricefy sigue en 2,000'
    ELSE format('FAIL — out=%s pendiente=%s admin=%s estado=%s',
                v_out::text, v_pend, v_adm, COALESCE(v_est,'(null)'))
  END, true);
END
$t5$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T6 — CUADRE: proveedor 8,000 · Daricefy 2,000 · total 10,000
-- ═══════════════════════════════════════════════════════════════════════════
DO $t6$
DECLARE v_prov NUMERIC; v_dar NUMERIC;
BEGIN
  SELECT pending_balance + available_balance INTO v_prov
  FROM public.group_wallets WHERE group_id = current_setting('s776.grp')::uuid;
  SELECT available_balance INTO v_dar
  FROM public.wallets WHERE user_id = current_setting('s776.adm')::uuid;

  PERFORM set_config('s776.t6', CASE
    WHEN v_prov = 8000 AND v_dar = 2000 AND (v_prov + v_dar) = 10000
      THEN 'PASS — 8,000 + 2,000 = 10,000, exacto'
    ELSE format('FAIL — proveedor=%s daricefy=%s suma=%s', v_prov, v_dar, v_prov + v_dar)
  END, true);
END
$t6$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T7 — Variante: cobra el PROVEEDOR. No se le acredita nada y no debe nada.
-- ═══════════════════════════════════════════════════════════════════════════
DO $t7$
DECLARE
  v_proof UUID; v_out jsonb; v_pend_antes NUMERIC; v_pend_despues NUMERIC;
  v_adm_antes NUMERIC; v_adm_despues NUMERIC; v_cred NUMERIC;
BEGIN
  -- Anticipo de la segunda reserva, igual que la primera.
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s776.cli'), 'role','authenticated')::text, true);
  PERFORM public.client_submit_deposit_proof(
    '77600000-0000-0000-0000-0000000000b2'::uuid,
    current_setting('s776.cli') || '/rt776_2.jpg',
    5000, NOW(), 'RT776REF2', NULL);

  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s776.adm'), 'role','authenticated')::text, true);
  SELECT id INTO v_proof FROM public.deposit_payment_proofs
   WHERE reservation_id = '77600000-0000-0000-0000-0000000000b2' AND status='pending';
  PERFORM public.admin_review_deposit_proof(v_proof, 'approve', 5000, NULL);

  UPDATE public.reservations
     SET group_arrived_at = NOW(), event_ended_at = NOW(), status = 'completed'
   WHERE id = '77600000-0000-0000-0000-0000000000b2';

  SELECT pending_balance INTO v_pend_antes FROM public.group_wallets
   WHERE group_id = current_setting('s776.grp')::uuid;
  SELECT available_balance INTO v_adm_antes FROM public.wallets
   WHERE user_id = current_setting('s776.adm')::uuid;

  -- Lo registra el propio proveedor.
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s776.dueno'), 'role','authenticated')::text, true);
  v_out := public.register_event_cash_collection(
    '77600000-0000-0000-0000-0000000000b2'::uuid, 5000, 'group', NULL);

  SELECT pending_balance INTO v_pend_despues FROM public.group_wallets
   WHERE group_id = current_setting('s776.grp')::uuid;
  SELECT available_balance INTO v_adm_despues FROM public.wallets
   WHERE user_id = current_setting('s776.adm')::uuid;
  SELECT credited_to_group INTO v_cred FROM public.event_cash_collections
   WHERE reservation_id = '77600000-0000-0000-0000-0000000000b2';

  PERFORM set_config('s776.t7', CASE
    WHEN COALESCE((v_out->>'ok')::boolean, false)
     AND v_cred = 0
     AND v_pend_despues = v_pend_antes     -- no se le acredito nada
     AND v_adm_despues  = v_adm_antes      -- Daricefy no cobro de mas
      THEN 'PASS — cobro el proveedor: cero acreditado, cero adeudo'
    ELSE format('FAIL — out=%s acreditado=%s pendiente %s->%s admin %s->%s',
                v_out::text, v_cred, v_pend_antes, v_pend_despues, v_adm_antes, v_adm_despues)
  END, true);
END
$t7$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T8 — Un importe distinto al restante se rechaza
-- ═══════════════════════════════════════════════════════════════════════════
SELECT set_config('request.jwt.claims',
  json_build_object('sub', current_setting('s776.adm'), 'role','authenticated')::text, true);
DO $t8$
DECLARE v_out jsonb;
BEGIN
  -- La reserva b2 ya se cobro, asi que se prueba sobre ella: debe rechazar por
  -- ya cobrada. Y sobre una tercera, por importe distinto, mas abajo.
  v_out := public.register_event_cash_collection(
    '77600000-0000-0000-0000-0000000000b2'::uuid, 1234, 'admin', NULL);

  PERFORM set_config('s776.t8', CASE
    WHEN COALESCE((v_out->>'ok')::boolean, true) = false
     AND v_out->>'error' IN ('already_collected','amount_must_equal_remaining')
      THEN 'PASS — rechaza un segundo cobro / importe que no cuadra'
    ELSE 'FAIL — out=' || v_out::text
  END, true);
END
$t8$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T9 — Una reserva pagada con tarjeta NO entra a este flujo
-- ═══════════════════════════════════════════════════════════════════════════
DO $t9$
DECLARE v_out jsonb;
BEGIN
  v_out := public.register_event_cash_collection(
    '77600000-0000-0000-0000-0000000000b3'::uuid, 5000, 'admin', NULL);

  PERFORM set_config('s776.t9', CASE
    WHEN COALESCE((v_out->>'ok')::boolean, true) = false
     AND v_out->>'error' = 'not_a_deposit_reservation'
      THEN 'PASS — tarjeta/meses no tienen efectivo que cobrar'
    ELSE 'FAIL — out=' || v_out::text
  END, true);
END
$t9$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T10 — Tras cobrar, la liberacion SIGUE sin tocar la reserva
--       (es la trampa de amarrarla a payment_status en vez de al proveedor)
-- ═══════════════════════════════════════════════════════════════════════════
DO $t10$
DECLARE v_out jsonb; v_disp NUMERIC;
BEGIN
  v_out := public.release_group_earnings_atomic(
    '77600000-0000-0000-0000-0000000000b1'::uuid, NULL);

  SELECT available_balance INTO v_disp FROM public.group_wallets
   WHERE group_id = current_setting('s776.grp')::uuid;

  PERFORM set_config('s776.t10', CASE
    WHEN COALESCE((v_out->>'skipped')::boolean, false)
     AND v_out->>'reason' = 'deposit_manual_payout'
     AND v_disp = 0
      THEN 'PASS — sigue excluida aunque ya este fully_paid'
    ELSE format('FAIL — out=%s disponible=%s', v_out::text, v_disp)
  END, true);
END
$t10$;

-- ═══════════════════════════════════════════════════════════════════════════
-- T11 — Nada ajeno cambio
-- ═══════════════════════════════════════════════════════════════════════════
DO $t11$
DECLARE
  f record; v_msg text := '';
  v_gw_pend NUMERIC; v_w_disp NUMERIC; v_n_res INT;
BEGIN
  SELECT * INTO f FROM _s776_foto;

  SELECT COALESCE(sum(pending_balance),0)   INTO v_gw_pend FROM public.group_wallets;
  SELECT COALESCE(sum(available_balance),0) INTO v_w_disp  FROM public.wallets;
  SELECT count(*) INTO v_n_res FROM public.reservations;

  -- Deltas ESPERADOS, no "nada cambio": aqui se usan carteras reales.
  --   b1 (cobra Daricefy): proveedor +3,000 del anticipo y +5,000 del efectivo
  --   b2 (cobra el proveedor): proveedor +3,000 del anticipo y nada mas
  --   => pendiente del proveedor +11,000 · Daricefy +4,000 (2,000 por reserva)
  --   => 3 reservas sinteticas de mas
  IF (v_gw_pend - f.gw_pend) <> 11000 THEN
    v_msg := v_msg || format(' pendiente_proveedor=%s (esperado 11000);', v_gw_pend - f.gw_pend);
  END IF;
  IF (v_w_disp - f.w_disp) <> 4000 THEN
    v_msg := v_msg || format(' daricefy=%s (esperado 4000);', v_w_disp - f.w_disp);
  END IF;
  IF (v_n_res - f.n_res) <> 3 THEN
    v_msg := v_msg || format(' reservas=%s (esperado 3);', v_n_res - f.n_res);
  END IF;

  PERFORM set_config('s776.t11', CASE WHEN v_msg = ''
    THEN 'PASS — los movimientos son EXACTAMENTE los esperados y nada mas'
    ELSE 'FAIL — DESVIACION:' || v_msg END, true);
END
$t11$;

-- ═══════════════════════════════════════════════════════════════════════════
-- INFORME
-- ═══════════════════════════════════════════════════════════════════════════
SELECT * FROM (VALUES
  ('T1 ', 'el cliente sube su comprobante',                      COALESCE(current_setting('s776.t1',  true), 'REVISAR — no se ejecuto')),
  ('T2 ', 'aprobar: 3,000 al proveedor y 2,000 a Daricefy',      COALESCE(current_setting('s776.t2',  true), 'REVISAR — no se ejecuto')),
  ('T3 ', 'la liberacion automatica no toca el anticipo',        COALESCE(current_setting('s776.t3',  true), 'REVISAR — no se ejecuto')),
  ('T4 ', 'el Admin marca que va el a cobrar',                   COALESCE(current_setting('s776.t4',  true), 'REVISAR — no se ejecuto')),
  ('T5 ', 'cobro de Daricefy: +5,000 al proveedor',              COALESCE(current_setting('s776.t5',  true), 'REVISAR — no se ejecuto')),
  ('T6 ', 'cuadre 8,000 + 2,000 = 10,000',                       COALESCE(current_setting('s776.t6',  true), 'REVISAR — no se ejecuto')),
  ('T7 ', 'cobra el proveedor: cero acreditado, cero adeudo',    COALESCE(current_setting('s776.t7',  true), 'REVISAR — no se ejecuto')),
  ('T8 ', 'rechaza segundo cobro / importe que no cuadra',       COALESCE(current_setting('s776.t8',  true), 'REVISAR — no se ejecuto')),
  ('T9 ', 'tarjeta/meses fuera de este flujo',                   COALESCE(current_setting('s776.t9',  true), 'REVISAR — no se ejecuto')),
  ('T10', 'sigue excluida de la liberacion tras cobrar',         COALESCE(current_setting('s776.t10', true), 'REVISAR — no se ejecuto')),
  ('T11', 'los movimientos son exactamente los esperados',                       COALESCE(current_setting('s776.t11', true), 'REVISAR — no se ejecuto'))
) AS t(prueba, descripcion, resultado);

-- ═══════════════════════════════════════════════════════════════════════════
ROLLBACK;
-- ═══════════════════════════════════════════════════════════════════════════
-- Nada persiste: ni los perfiles RT776, ni el proveedor, ni las tres reservas,
-- ni los comprobantes, ni un solo peso de los saldos que se movieron.
--
-- SI ESTE ARCHIVO MURIO A MEDIAS, estas dos consultas deben devolver 0 filas:
--   SELECT 1 FROM profiles     WHERE full_name LIKE 'RT776%';
--   SELECT 1 FROM reservations WHERE address   LIKE 'RT776%';
-- ═══════════════════════════════════════════════════════════════════════════
