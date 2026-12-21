-- ═══════════════════════════════════════════════════════════════════════════
-- sql/779 — REFERENCIA DE PAGO EN EL ANTICIPO (el folio de la reserva)
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EL HUECO
--   Al pagar por transferencia, la app le daba al cliente banco, CLABE,
--   titular e importe minimo, pero NO le decia que poner de referencia. Del
--   lado del Admin, la cola de comprobantes mostraba nombre del cliente, grupo,
--   fecha e importe, pero nada que se pudiera cotejar contra el movimiento del
--   estado de cuenta del banco. Con dos clientes transfiriendo importes
--   parecidos el mismo dia, identificar cual deposito corresponde a cual evento
--   dependia de la foto del comprobante y de la buena memoria.
--
-- LA SOLUCION YA EXISTIA EN LA BASE
--   `reservations.folio` se genera solo con el trigger BEFORE INSERT
--   `trg_generate_folio` (funcion trg_generate_reservation_folio), con formato
--   'DRC-' || año || '-' || 4 digitos de la secuencia reservation_folio_seq.
--   Es decir TODA reserva nace con folio, desde antes de que exista cualquier
--   pago. No hay que inventar ningun identificador nuevo ni arriesgarse a que
--   choque con otro: ya es unico y ya se usa en el boleto del cliente.
--
--   13 caracteres, que caben de sobra en el campo "concepto del pago" de una
--   transferencia SPEI.
--
-- EL CAMBIO — dos funciones, solo lectura, puramente aditivo
--   · client_get_deposit_instructions: agrega r.folio al SELECT y devuelve la
--     clave 'folio' en el JSON, para que la app se la muestre al cliente junto
--     con la CLABE.
--   · admin_get_pending_deposit_proofs: agrega 'folio' a cada renglon de la
--     cola, para poder cotejar contra el estado de cuenta.
--
--   Ninguna de las dos escribe nada. No se toca el reparto, ni el importe, ni
--   los estados. Las claves existentes se devuelven igual que antes, asi que
--   una app vieja que no conozca 'folio' sigue funcionando: solo ignora una
--   clave de mas.
--
--   Se aplica con replace() sobre el propio prosrc y md5 anclado, la misma
--   tecnica de sql/777 y 778, para no transcribir cuerpos de funcion.
--
-- APLICADO EN PRODUCCION EL 2026-12-20.
--   client_get_deposit_instructions   md5 previo: 77576eee6867f6a93faa272a122240dc
--                                     md5 nuevo : f64cf6c8107a2608acd8cd1717b8103a
--   admin_get_pending_deposit_proofs  md5 previo: 0888467d0c38385b554581f4034138e0
--                                     md5 nuevo : 9658becf70891d765f75295dd02bdc5d
--
-- PROBADO ANTES DE APLICAR (en transaccion revertida, con usuarios reales):
--   reserva nueva -> folio real DRC-2026-1575; el cliente lo recibe en las
--   instrucciones; el comprobante entra y el Admin ve el MISMO folio en su
--   cola. Verificado despues que no quedo nada: 0 reservas, 0 comprobantes,
--   0 objetos en el bucket, y los datos bancarios de prueba revertidos a vacio.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

SAVEPOINT s779_en_transaccion;
RELEASE SAVEPOINT s779_en_transaccion;

-- ── PRECONDICION: el folio de verdad se genera solo ─────────────────────────
DO $pre$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger t
     WHERE t.tgrelid = 'public.reservations'::regclass
       AND NOT t.tgisinternal
       AND t.tgname = 'trg_generate_folio'
  ) THEN
    RAISE EXCEPTION
      'Precondicion: no existe el trigger trg_generate_folio. Sin el, folio seria NULL y la referencia no serviria. Abortando.';
  END IF;

  IF to_regclass('public.reservation_folio_seq') IS NULL THEN
    RAISE EXCEPTION 'Precondicion: no existe la secuencia reservation_folio_seq. Abortando.';
  END IF;
END
$pre$;

-- ── 1. El cliente recibe la referencia ──────────────────────────────────────
DO $instr$
DECLARE v_src TEXT; v_new TEXT;
BEGIN
  SELECT p.prosrc INTO v_src FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='client_get_deposit_instructions';

  IF md5(v_src) <> '77576eee6867f6a93faa272a122240dc' THEN
    RAISE EXCEPTION 'client_get_deposit_instructions tiene md5 % y se esperaba 77576eee6867f6a93faa272a122240dc. Reauditar. Abortando.', md5(v_src);
  END IF;

  v_new := replace(v_src,
    'SELECT r.id, r.client_id, r.total_price, r.currency_code, r.status, r.payment_status',
    'SELECT r.id, r.client_id, r.total_price, r.currency_code, r.status, r.payment_status, r.folio');

  v_new := replace(v_new,
    E'    ''banco'',             NULLIF(',
    E'    ''folio'',             v_res.folio,\n    ''banco'',             NULLIF(');

  IF v_new = v_src OR v_new NOT LIKE '%r.folio%' OR v_new NOT LIKE '%''folio''%' THEN
    RAISE EXCEPTION 'El replace de las instrucciones no dejo el folio. Abortando.';
  END IF;

  EXECUTE format(
    'CREATE OR REPLACE FUNCTION public.client_get_deposit_instructions(p_reservation_id UUID) '
    || 'RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''public'' AS %L', v_new);
END
$instr$;

-- ── 2. El Admin puede cotejar contra su estado de cuenta ────────────────────
DO $cola$
DECLARE v_src TEXT; v_new TEXT;
BEGIN
  SELECT p.prosrc INTO v_src FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='admin_get_pending_deposit_proofs';

  IF md5(v_src) <> '0888467d0c38385b554581f4034138e0' THEN
    RAISE EXCEPTION 'admin_get_pending_deposit_proofs tiene md5 % y se esperaba 0888467d0c38385b554581f4034138e0. Reauditar. Abortando.', md5(v_src);
  END IF;

  v_new := replace(v_src,
    E'             ''reservation_id'',     d.reservation_id,',
    E'             ''reservation_id'',     d.reservation_id,\n             ''folio'',             r.folio,');

  IF v_new = v_src OR v_new NOT LIKE '%''folio''%' THEN
    RAISE EXCEPTION 'El replace de la cola no dejo el folio. Abortando.';
  END IF;

  EXECUTE format(
    'CREATE OR REPLACE FUNCTION public.admin_get_pending_deposit_proofs(p_limit INT DEFAULT 50) '
    || 'RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''public'' AS %L', v_new);
END
$cola$;

-- ── VERIFICACION ────────────────────────────────────────────────────────────
DO $post$
DECLARE
  v_i_md5 TEXT; v_c_md5 TEXT;
  v_i_sec BOOLEAN; v_c_sec BOOLEAN;
BEGIN
  SELECT md5(p.prosrc), p.prosecdef INTO v_i_md5, v_i_sec
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='client_get_deposit_instructions';
  SELECT md5(p.prosrc), p.prosecdef INTO v_c_md5, v_c_sec
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname='admin_get_pending_deposit_proofs';

  IF v_i_md5 = '77576eee6867f6a93faa272a122240dc' THEN
    RAISE EXCEPTION 'Verificacion: las instrucciones no cambiaron. Abortando.';
  END IF;
  IF v_c_md5 = '0888467d0c38385b554581f4034138e0' THEN
    RAISE EXCEPTION 'Verificacion: la cola no cambio. Abortando.';
  END IF;
  IF NOT v_i_sec OR NOT v_c_sec THEN
    RAISE EXCEPTION 'Verificacion: alguna dejo de ser SECURITY DEFINER. Abortando.';
  END IF;

  -- La cola sigue sin filtrar por rol? Debe seguir exigiendo admin.
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname='admin_get_pending_deposit_proofs'
       AND p.prosrc LIKE '%not_admin%'
  ) THEN
    RAISE EXCEPTION 'Verificacion: la cola perdio su validacion de rol admin. Abortando.';
  END IF;

  -- Y las instrucciones siguen respondiendo solo al dueno de la reserva.
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname='client_get_deposit_instructions'
       AND p.prosrc LIKE '%client_id IS DISTINCT FROM v_uid%'
  ) THEN
    RAISE EXCEPTION 'Verificacion: las instrucciones perdieron el control de dueno. Abortando.';
  END IF;

  RAISE NOTICE 'sql/779 OK. instrucciones=% cola=%', v_i_md5, v_c_md5;
END
$post$;

COMMIT;

-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK
--   No hace falta archivo aparte: las dos funciones se devuelven a su estado
--   anterior quitando lo que agrego este archivo, con la misma tecnica y
--   anclando los md5 nuevos. Pero NO se recomienda: quitar el folio deja otra
--   vez al cliente sin referencia que poner y al Admin sin con que cotejar, y
--   ninguna de las dos funciones escribe nada, asi que no hay riesgo que
--   justifique revertir.
-- ═══════════════════════════════════════════════════════════════════════════
