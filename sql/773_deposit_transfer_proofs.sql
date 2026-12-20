-- ═══════════════════════════════════════════════════════════════════════════
-- sql/773 — ANTICIPO POR TRANSFERENCIA: comprobante del cliente + revisión admin
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR hasta autorizacion explicita.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- QUE HABILITA
-- ─────────────────────────────────────────────────────────────────────────────
--   1. El cliente transfiere el anticipo a la cuenta de Daricefy y SUBE LA FOTO
--      del comprobante desde la app.
--   2. Esa foto cae en una cola que solo ve el Admin.
--   3. El Admin la coteja contra su banco y aprueba o rechaza.
--   4. Al aprobar: la reserva queda confirmada, el grupo ve su evento
--      confirmado y su ganancia PROPORCIONAL acreditada en pending_balance, y
--      Daricefy acredita su comision proporcional. Exactamente el mismo estado
--      que deja un pago con tarjeta: payout_status='held'.
--
-- POR QUE ESO IMPORTA: al dejar la reserva en 'held' con pending_balance
-- acreditado, el flujo que YA EXISTE para pagarle el anticipo al grupo
-- —admin_register_group_payment(kind='advance'), sql/529+533, con comprobante
-- obligatorio— sigue funcionando sin un solo cambio. Esta migracion no compite
-- con el, lo alimenta.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LA COMISION SALE COMPLETA DEL ANTICIPO
-- ─────────────────────────────────────────────────────────────────────────────
--   Regla del negocio, con el ejemplo que la define:
--       cliente paga ......... 10,000
--       ganancia del grupo ...  8,000
--       comision Daricefy ....  2,000
--       anticipo 50% .........  5,000  →  Daricefy retiene los 2,000 completos
--                                         y al grupo le tocan 3,000
--       resto en el evento ...  5,000  →  INTEGRO del grupo
--       resultado ............  grupo 8,000 · Daricefy 2,000
--
--   NO es un reparto proporcional. La comision no se parte en mitades: se cobra
--   toda de la primera entrada de dinero, que es la que Daricefy recibe en su
--   banco.
--
--   PROPIEDAD QUE SE SIGUE SOLA, y por la que sql/775 es tan simple:
--       le_falta_al_grupo = ganancia_total − (anticipo − comision)
--                         = total − anticipo
--                         = el resto por cobrar
--   Es decir, lo que se cobre despues es EXACTAMENTE lo que le falta al grupo.
--   Por eso el grupo NUNCA le queda debiendo comision a Daricefy, ni siquiera
--   cuando es el quien cobra el efectivo, y por eso nunca necesita ver la
--   comision.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- NADA SE LE PAGA AL GRUPO EN AUTOMATICO
-- ─────────────────────────────────────────────────────────────────────────────
--   El dinero del anticipo llega al banco de Daricefy, no a una cuenta del
--   grupo. Por eso al aprobar se acredita en `pending_balance`, que en este
--   sistema significa "te lo debemos", y NO en `available_balance`, que es lo
--   unico retirable con el boton de cobro.
--
--   El pago real lo hace el Admin por transferencia y lo registra con su
--   comprobante usando admin_register_group_payment(kind='advance'), que ya
--   existe (sql/529+533) y descuenta de `pending_balance`.
--
--   sql/774 se encarga de que la liberacion automatica post-evento NO toque
--   estas reservas: sin eso, el dinero pasaria solo a `available_balance` y el
--   grupo podria pedir el retiro de algo que el Admin todavia no transfiere.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- DE DONDE SALE LA GANANCIA DEL GRUPO (y por que NO se divide entre 1.20)
-- ─────────────────────────────────────────────────────────────────────────────
--   Se usa COALESCE(group_earnings, base_price) — EN ESE ORDEN, a proposito:
--   es exactamente la prioridad que usa release_group_earnings_atomic. Si este
--   archivo usara el orden inverso y una reserva trajera las dos columnas con
--   valores distintos, la mitad acreditada aqui y la mitad liberada alla
--   hablarian de numeros diferentes y el reparto no cuadraria.
--   Si las dos son NULL, se RECHAZA la aprobacion con 'group_earnings_unknown'.
--   NO se usa el total/1.20 que _apply_confirmed_credit mantiene como
--   compatibilidad historica: la comision vigente es el MAYOR entre 20% y el
--   piso por hora contratada, con techo de 35% (sql/683). Dividir entre 1.20
--   una reserva que se cotizo con el piso le daria al grupo MAS de lo que le
--   toca y a Daricefy menos. Preferimos abortar antes que repartir con una
--   formula que no corresponde.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LO QUE NO HACE
-- ─────────────────────────────────────────────────────────────────────────────
--   · NO toca Stripe, Conekta, webhooks ni edge functions.
--   · NO toca confirm_reservation_payment_v2 ni _apply_confirmed_credit.
--   · NO toca withdrawals, request_withdrawal ni el retiro pendiente.
--   · NO modifica ningun importe existente (se verifica en postcondiciones).
--   · NO altera chk_payment_status_v4: 'deposit_pending' y 'deposit_paid' YA
--     estan permitidos (sql/519). Tampoco altera chk_wt_type ni el CHECK de
--     notifications.type: se reutilizan tipos ya validos a proposito, porque
--     un tipo ausente del CHECK rompe el INSERT en silencio (leccion de
--     sql/600+601).
--   · NO le enseña al grupo ni un dato financiero de Daricefy: la tabla de
--     comprobantes NO tiene policy de lectura para el grupo.
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  DEPENDENCIA DURA: APLICAR sql/774 ANTES O EN LA MISMA VENTANA.          ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
--   release_group_earnings_atomic (version vigente en sql/529:225) libera al
--   terminar el evento la ganancia COMPLETA del grupo:
--       v_total := COALESCE(group_earnings, base_price, ROUND(total_price*0.9,2));
--       v_to_release := v_total;   -- y suma eso a available_balance
--   ...y ADMITE EXPLICITAMENTE payment_status='deposit_paid' en su guarda.
--
--   Es decir: si se aplica SOLO este archivo, una reserva con anticipo del 50%
--   recibiria al terminar el evento el 100% de la ganancia del grupo en
--   available_balance, aunque Daricefy solo haya cobrado la mitad. El
--   GREATEST(0, pending − x) de esa funcion ademas lo haria SIN error visible.
--
--   sql/774 corrige eso: topa la liberacion a lo realmente cobrado. Mientras no
--   este aplicado, NO aprobar ningun anticipo con este flujo.
--
-- CRITERIO DE PARO: cualquier RAISE EXCEPTION aborta TODO. No reparar a mano.
-- Rollback: sql/773_deposit_transfer_proofs_ROLLBACK.sql
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

-- Prueba de que corre dentro de una transaccion explicita (25P01 si no).
SAVEPOINT s773_en_transaccion;
RELEASE SAVEPOINT s773_en_transaccion;

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 0 — FOTO DE LOS DATOS ECONOMICOS
-- ═══════════════════════════════════════════════════════════════════════════
CREATE TEMP TABLE _s773_foto ON COMMIT DROP AS
SELECT
  (SELECT count(*)                                FROM public.reservations)     AS n_res,
  (SELECT COALESCE(sum(total_price),0)            FROM public.reservations)     AS sum_res,
  (SELECT count(*)                                FROM public.wallet_transactions) AS n_movs,
  (SELECT COALESCE(sum(amount),0)                 FROM public.wallet_transactions) AS sum_movs,
  (SELECT COALESCE(sum(pending_balance),0)        FROM public.group_wallets)    AS sum_gw_pend,
  (SELECT COALESCE(sum(available_balance),0)      FROM public.group_wallets)    AS sum_gw_disp,
  (SELECT COALESCE(sum(available_balance),0)      FROM public.wallets)          AS sum_w_disp;

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 1 — PRECONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $pre$
DECLARE
  v_faltan text;
  v_n      int;
BEGIN
  -- 1.1 Todas las columnas de `reservations` que esta migracion LEE o ESCRIBE.
  --     Se enumeran para abortar aqui y no a mitad de una RPC en produccion.
  --     Deliberadamente NO se usan `remaining_amount` ni `deposit_paid`:
  --     el primero es derivable (total − anticipo) y el segundo arrastra un
  --     desajuste de tipo conocido (models.ts lo declara boolean y la BD lo
  --     tiene numeric). No se tocan y asi no hay que resolver ese desajuste
  --     dentro de una migracion de dinero.
  SELECT string_agg(c.col, ', ') INTO v_faltan
  FROM (VALUES
      ('client_id'),('group_id'),('total_price'),('base_price'),('group_earnings'),
      ('currency_code'),('payment_status'),('payout_status'),('status'),
      ('deposit_amount'),('held_at'),('payment_provider'),('payment_method_type'),
      ('event_date'),('updated_at')
    ) AS c(col)
  WHERE NOT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema='public' AND table_name='reservations' AND column_name=c.col);
  IF v_faltan IS NOT NULL THEN
    RAISE EXCEPTION 'Precondicion 1.1: faltan columnas en reservations: %. Abortando.', v_faltan;
  END IF;

  -- 1.2 Los estados que vamos a escribir son validos para el CHECK vigente.
  --     Si alguien estrecho chk_payment_status_v4, esto lo detecta ANTES.
  BEGIN
    PERFORM 1 FROM public.reservations WHERE false;
    IF NOT EXISTS (
      SELECT 1 FROM pg_constraint
       WHERE conrelid='public.reservations'::regclass
         AND conname='chk_payment_status_v4'
         AND pg_get_constraintdef(oid) LIKE '%deposit_pending%'
         AND pg_get_constraintdef(oid) LIKE '%deposit_paid%'
    ) THEN
      RAISE EXCEPTION 'Precondicion 1.2: chk_payment_status_v4 ya no admite deposit_pending/deposit_paid. Abortando.';
    END IF;
  END;

  -- 1.3 Dependencias externas que esta migracion da por hechas.
  IF to_regprocedure('public.ensure_group_wallet(uuid)') IS NULL THEN
    RAISE EXCEPTION 'Precondicion 1.3a: falta ensure_group_wallet(uuid). Abortando.';
  END IF;
  IF to_regclass('public.group_wallets') IS NULL
     OR to_regclass('public.wallet_transactions') IS NULL
     OR to_regclass('public.financial_audit_logs') IS NULL
     OR to_regclass('public.payment_config') IS NULL THEN
    RAISE EXCEPTION 'Precondicion 1.3b: falta group_wallets, wallet_transactions, financial_audit_logs o payment_config. Abortando.';
  END IF;

  -- 1.4 Los tipos de movimiento que se insertan ya son validos.
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='public.wallet_transactions'::regclass AND conname='chk_wt_type'
       AND pg_get_constraintdef(oid) LIKE '%credit_pending%'
       AND pg_get_constraintdef(oid) LIKE '%platform_income%'
  ) THEN
    RAISE EXCEPTION 'Precondicion 1.4: chk_wt_type no admite credit_pending/platform_income. Abortando.';
  END IF;

  -- 1.5 Los tipos de notificacion que se usan ya son validos. Se usan SOLO
  --     tipos preexistentes para no tocar el CHECK.
  SELECT string_agg(t.tipo, ', ') INTO v_faltan
  FROM (VALUES ('admin_alert'),('financial'),('payment')) AS t(tipo)
  WHERE NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='public.notifications'::regclass
       AND conname='notifications_type_check'
       AND pg_get_constraintdef(oid) LIKE '%''' || t.tipo || '''%');
  IF v_faltan IS NOT NULL THEN
    RAISE EXCEPTION 'Precondicion 1.5: notifications.type no admite: %. Abortando.', v_faltan;
  END IF;

  -- 1.6 La guarda de columnas de reservations existe y es la conocida. Las RPC
  --     de este archivo son SECURITY DEFINER de postgres, asi que pasan su
  --     CAPA 1; si la guarda hubiera desaparecido, el modelo de seguridad que
  --     asumimos ya no seria el real.
  IF to_regprocedure('public.guard_reservation_columns()') IS NULL THEN
    RAISE EXCEPTION 'Precondicion 1.6: falta guard_reservation_columns(). Abortando.';
  END IF;

  -- 1.7 No existe ya una tabla con el nombre que vamos a crear.
  IF to_regclass('public.deposit_payment_proofs') IS NOT NULL THEN
    RAISE EXCEPTION 'Precondicion 1.7: deposit_payment_proofs ya existe. Revisar antes de reaplicar. Abortando.';
  END IF;

  RAISE NOTICE 'Precondiciones 773 1.1-1.7 OK.';
END
$pre$;

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 2 — PARAMETROS EN payment_config
-- ═══════════════════════════════════════════════════════════════════════════
-- Viven aqui para poder ajustarlos sin otra migracion.
INSERT INTO public.payment_config (key, value, description) VALUES
  ('deposit_min_percent', '50',
   'Porcentaje minimo del total que debe cubrir un anticipo por transferencia para que el Admin pueda aprobarlo (sql/773)')
ON CONFLICT (key) DO NOTHING;

-- DATOS BANCARIOS A DONDE TRANSFIERE EL CLIENTE.
-- Nacen VACIOS a proposito: esta migracion no inventa una cuenta. Mientras
-- esten vacios, client_get_deposit_instructions devuelve
-- disponible=false y la app NO ofrece el pago por transferencia, en vez de
-- mostrarle al cliente una cuenta en blanco. Llenarlos es un paso manual:
--   UPDATE payment_config SET value='BBVA'            WHERE key='deposit_bank_name';
--   UPDATE payment_config SET value='012...'          WHERE key='deposit_bank_clabe';
--   UPDATE payment_config SET value='Nombre Titular'  WHERE key='deposit_bank_holder';
INSERT INTO public.payment_config (key, value, description) VALUES
  ('deposit_bank_name',   '', 'Banco de la cuenta de Daricefy que recibe anticipos por transferencia (sql/773)'),
  ('deposit_bank_clabe',  '', 'CLABE de la cuenta que recibe anticipos por transferencia (sql/773)'),
  ('deposit_bank_holder', '', 'Titular de la cuenta que recibe anticipos por transferencia (sql/773)'),
  ('deposit_bank_notes',  '', 'Indicacion extra opcional para el cliente al transferir (sql/773)')
ON CONFLICT (key) DO NOTHING;

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 3 — TABLA DE COMPROBANTES
-- ═══════════════════════════════════════════════════════════════════════════
-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 2b — 'bank_transfer' COMO MEDIO DE PAGO VALIDO
-- ═══════════════════════════════════════════════════════════════════════════
-- DETECTADO POR LAS PRUEBAS, no por la revision: el CHECK vigente solo admitia
-- stripe/conekta/mercadopago, asi que la aprobacion del anticipo fallaba SIEMPRE
-- al intentar escribir payment_provider='bank_transfer'. Y como sql/774 reconoce
-- las reservas con anticipo por ese mismo valor, su exclusion nunca se habria
-- activado.
--
-- Se AMPLIA, no se reemplaza por otra cosa: el nuevo CHECK admite todo lo que
-- admitia antes mas 'bank_transfer', asi que ninguna fila existente puede
-- volverse invalida. Se recrea NOT VALID igual que estaba, para no forzar un
-- barrido de la tabla ni tropezar con filas historicas.
ALTER TABLE public.reservations DROP CONSTRAINT IF EXISTS reservations_payment_provider_check;
ALTER TABLE public.reservations ADD CONSTRAINT reservations_payment_provider_check
  CHECK (payment_provider = ANY (ARRAY['stripe'::text,'conekta'::text,'mercadopago'::text,'bank_transfer'::text])) NOT VALID;

CREATE TABLE public.deposit_payment_proofs (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  reservation_id     UUID NOT NULL REFERENCES public.reservations(id) ON DELETE CASCADE,
  client_id          UUID NOT NULL REFERENCES public.profiles(id),
  declared_amount    NUMERIC NOT NULL,
  currency_code      TEXT    NOT NULL,
  receipt_path       TEXT    NOT NULL,
  transfer_reference TEXT,
  transferred_at     TIMESTAMPTZ NOT NULL,
  client_note        TEXT,
  status             TEXT    NOT NULL DEFAULT 'pending',
  confirmed_amount   NUMERIC,
  reviewed_by        UUID REFERENCES public.profiles(id),
  reviewed_at        TIMESTAMPTZ,
  review_note        TEXT,
  created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT chk_dpp_amount   CHECK (declared_amount > 0),
  CONSTRAINT chk_dpp_status   CHECK (status IN ('pending','approved','rejected')),
  CONSTRAINT chk_dpp_currency CHECK (currency_code IN ('MXN','USD','CAD')),
  -- Un comprobante aprobado SIEMPRE lleva importe confirmado y revisor.
  CONSTRAINT chk_dpp_approved_complete CHECK (
    status <> 'approved'
    OR (confirmed_amount IS NOT NULL AND confirmed_amount > 0
        AND reviewed_by IS NOT NULL AND reviewed_at IS NOT NULL)
  ),
  CONSTRAINT chk_dpp_rejected_complete CHECK (
    status <> 'rejected' OR (reviewed_by IS NOT NULL AND reviewed_at IS NOT NULL)
  )
);

CREATE INDEX idx_dpp_reservation ON public.deposit_payment_proofs(reservation_id);
CREATE INDEX idx_dpp_client      ON public.deposit_payment_proofs(client_id);
CREATE INDEX idx_dpp_pending     ON public.deposit_payment_proofs(created_at)
  WHERE status = 'pending';

-- UN SOLO comprobante pendiente por reserva. Sin esto, un cliente puede
-- inundar la cola del Admin con fotos de la misma reserva y, peor, dos
-- aprobaciones del mismo anticipo acreditarian dos veces.
CREATE UNIQUE INDEX uq_dpp_una_pendiente
  ON public.deposit_payment_proofs(reservation_id)
  WHERE status = 'pending';

-- Y UN SOLO comprobante aprobado por reserva: el anticipo se aprueba una vez.
CREATE UNIQUE INDEX uq_dpp_una_aprobada
  ON public.deposit_payment_proofs(reservation_id)
  WHERE status = 'approved';

-- ── RLS: lectura acotada, CERO escritura directa ─────────────────────────────
ALTER TABLE public.deposit_payment_proofs ENABLE ROW LEVEL SECURITY;

REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.deposit_payment_proofs
  FROM anon, authenticated;
GRANT SELECT ON public.deposit_payment_proofs TO authenticated;

CREATE POLICY dpp_client_read ON public.deposit_payment_proofs FOR SELECT
  USING (client_id = auth.uid());

CREATE POLICY dpp_admin_read ON public.deposit_payment_proofs FOR SELECT
  USING (EXISTS (SELECT 1 FROM public.profiles p
                  WHERE p.id = auth.uid() AND p.role IN ('admin','admin_ops')));

-- DELIBERADAMENTE SIN POLICY PARA EL GRUPO. El comprobante dice cuanto pago el
-- cliente, es decir precio CON la comision de Daricefy dentro. El grupo nunca
-- ve esa cifra: se entera por su notificacion y por su propia cartera, donde
-- solo aparece "tu ganancia".
-- DELIBERADAMENTE SIN POLICY DE INSERT/UPDATE/DELETE: se escribe solo por RPC.

COMMENT ON TABLE public.deposit_payment_proofs IS
  'sql/773. Comprobantes de transferencia que sube el CLIENTE para pagar su anticipo, y su revision por el Admin. Escritura exclusivamente por client_submit_deposit_proof y admin_review_deposit_proof (SECURITY DEFINER). El grupo NO puede leer esta tabla: contiene el precio con comision.';

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 4 — STORAGE: bucket privado de comprobantes
-- ═══════════════════════════════════════════════════════════════════════════
-- Mismo patron que 'refund-receipts' (sql/464): privado, carpeta por usuario.
INSERT INTO storage.buckets (id, name, public)
VALUES ('deposit-proofs', 'deposit-proofs', false)
ON CONFLICT (id) DO NOTHING;

-- El cliente sube SOLO dentro de su propia carpeta {uid}/...
DROP POLICY IF EXISTS dp_client_insert ON storage.objects;
CREATE POLICY dp_client_insert ON storage.objects FOR INSERT
  WITH CHECK (
    bucket_id = 'deposit-proofs'
    AND (storage.foldername(name))[1] = auth.uid()::text
  );

DROP POLICY IF EXISTS dp_client_read ON storage.objects;
CREATE POLICY dp_client_read ON storage.objects FOR SELECT
  USING (
    bucket_id = 'deposit-proofs'
    AND (storage.foldername(name))[1] = auth.uid()::text
  );

-- El Admin lee todo y puede borrar basura; no se le concede UPDATE para que un
-- comprobante no se pueda sobrescribir despues de aprobado.
DROP POLICY IF EXISTS dp_admin_read ON storage.objects;
CREATE POLICY dp_admin_read ON storage.objects FOR SELECT
  USING (
    bucket_id = 'deposit-proofs'
    AND EXISTS (SELECT 1 FROM public.profiles p
                 WHERE p.id = auth.uid() AND p.role IN ('admin','admin_ops'))
  );

DROP POLICY IF EXISTS dp_admin_delete ON storage.objects;
CREATE POLICY dp_admin_delete ON storage.objects FOR DELETE
  USING (
    bucket_id = 'deposit-proofs'
    AND EXISTS (SELECT 1 FROM public.profiles p
                 WHERE p.id = auth.uid() AND p.role = 'admin')
  );

-- A proposito NO se crea policy de UPDATE sobre este bucket para nadie.

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 5 — RPC 1: el cliente sube su comprobante
-- ═══════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.client_submit_deposit_proof(
  p_reservation_id     UUID,
  p_receipt_path       TEXT,
  p_declared_amount    NUMERIC,
  p_transferred_at     TIMESTAMPTZ,
  p_transfer_reference TEXT DEFAULT NULL,
  p_note               TEXT DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $fn$
DECLARE
  v_uid      UUID := auth.uid();
  v_res      RECORD;
  v_currency TEXT;
  v_proof_id UUID;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_authenticated');
  END IF;
  IF p_receipt_path IS NULL OR trim(p_receipt_path) = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'receipt_required');
  END IF;
  IF p_declared_amount IS NULL OR p_declared_amount <= 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_amount');
  END IF;
  IF p_transferred_at IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'transferred_at_required');
  END IF;
  -- Una transferencia no puede ser del futuro. Margen de 1 dia por zonas
  -- horarias y por relojes de dispositivo mal puestos.
  IF p_transferred_at > NOW() + INTERVAL '1 day' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'transferred_at_in_future');
  END IF;

  -- La ruta DEBE estar dentro de la carpeta del propio cliente. Sin esto, un
  -- cliente podria registrar como suyo el comprobante de otro.
  IF split_part(p_receipt_path, '/', 1) <> v_uid::text THEN
    RETURN jsonb_build_object('ok', false, 'error', 'receipt_path_not_owned');
  END IF;

  -- Y el archivo tiene que EXISTIR de verdad en el bucket. Un comprobante que
  -- apunta a la nada manda al Admin a revisar una foto que no hay.
  IF NOT EXISTS (
    SELECT 1 FROM storage.objects
     WHERE bucket_id = 'deposit-proofs' AND name = p_receipt_path
  ) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'receipt_file_not_found');
  END IF;

  SELECT r.id, r.client_id, r.group_id, r.total_price, r.currency_code,
         r.status, r.payment_status
    INTO v_res
  FROM public.reservations r
  WHERE r.id = p_reservation_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'reservation_not_found');
  END IF;
  IF v_res.client_id IS DISTINCT FROM v_uid THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_your_reservation');
  END IF;

  -- La reserva tiene que estar VIVA y sin pagar.
  IF v_res.status IN ('cancelled','rejected','expired') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'reservation_not_active',
                              'status', v_res.status);
  END IF;
  IF COALESCE(v_res.payment_status,'unpaid')
     IN ('paid','fully_paid','deposit_paid','paid_blocked','refunded') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'already_paid',
                              'payment_status', v_res.payment_status);
  END IF;

  -- No se admite declarar MAS que el total de la reserva.
  IF p_declared_amount > v_res.total_price THEN
    RETURN jsonb_build_object('ok', false, 'error', 'amount_above_total',
                              'total_price', v_res.total_price);
  END IF;

  v_currency := UPPER(COALESCE(v_res.currency_code, 'MXN'));
  IF v_currency NOT IN ('MXN','USD','CAD') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unsupported_currency',
                              'currency', v_currency);
  END IF;

  -- El indice parcial uq_dpp_una_pendiente es la garantia dura; este mensaje
  -- existe para que el cliente lea algo util en vez de un error de indice.
  IF EXISTS (SELECT 1 FROM public.deposit_payment_proofs
              WHERE reservation_id = p_reservation_id AND status = 'pending') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'proof_already_pending');
  END IF;

  INSERT INTO public.deposit_payment_proofs
    (reservation_id, client_id, declared_amount, currency_code, receipt_path,
     transfer_reference, transferred_at, client_note)
  VALUES
    (p_reservation_id, v_uid, ROUND(p_declared_amount, 2), v_currency,
     p_receipt_path, NULLIF(trim(COALESCE(p_transfer_reference,'')), ''),
     p_transferred_at, NULLIF(trim(COALESCE(p_note,'')), ''))
  RETURNING id INTO v_proof_id;

  -- La reserva pasa a "esperando revision". Solo cambia payment_status: NO se
  -- toca `status`, para no caer en auto_cancel_expired_bookings, que actua
  -- sobre status='pending_group_confirmation' con fecha vencida.
  UPDATE public.reservations
     SET payment_status = 'deposit_pending',
         updated_at     = NOW()
   WHERE id = p_reservation_id;

  INSERT INTO public.financial_audit_logs
    (entity_type, entity_id, action, actor_id, actor_role, amount, notes)
  VALUES ('reservation', p_reservation_id, 'deposit_proof_submitted',
          v_uid, 'client', ROUND(p_declared_amount, 2),
          format('comprobante=%s declarado=%s %s ref=%s fecha_transferencia=%s',
                 v_proof_id, ROUND(p_declared_amount,2), v_currency,
                 COALESCE(p_transfer_reference,'s/ref'), p_transferred_at));

  -- Al Admin: hay algo que revisar.
  INSERT INTO public.notifications (user_id, type, title, body, data)
  SELECT p.id, 'admin_alert',
         'Comprobante de anticipo por revisar',
         format('Un cliente subio su comprobante por %s %s. Revisalo contra el banco para confirmar el evento.',
                to_char(ROUND(p_declared_amount,2), 'FM999,999,990.00'), v_currency),
         jsonb_build_object('screen', 'AdminFinancial',
                            'proof_id', v_proof_id,
                            'reservation_id', p_reservation_id)
  FROM public.profiles p WHERE p.role = 'admin';

  -- Al cliente: acuse, sin prometer que ya quedo.
  INSERT INTO public.notifications (user_id, type, title, body, data)
  VALUES (v_uid, 'financial',
          'Comprobante recibido',
          'Estamos verificando tu transferencia. En cuanto la confirmemos, tu evento queda apartado y te avisamos.',
          jsonb_build_object('screen', 'Reservations',
                             'reservation_id', p_reservation_id));

  RETURN jsonb_build_object('ok', true, 'proof_id', v_proof_id,
                            'status', 'pending',
                            'declared_amount', ROUND(p_declared_amount, 2),
                            'currency', v_currency);
END
$fn$;

REVOKE ALL ON FUNCTION public.client_submit_deposit_proof(UUID,TEXT,NUMERIC,TIMESTAMPTZ,TEXT,TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.client_submit_deposit_proof(UUID,TEXT,NUMERIC,TIMESTAMPTZ,TEXT,TEXT)
  TO authenticated;

COMMENT ON FUNCTION public.client_submit_deposit_proof(UUID,TEXT,NUMERIC,TIMESTAMPTZ,TEXT,TEXT) IS
  'sql/773. El cliente registra el comprobante de su transferencia de anticipo. NO acredita dinero ni confirma nada: solo deja la reserva en deposit_pending y encola la revision del Admin. Verifica que el archivo exista en el bucket y que la ruta sea de la carpeta del propio cliente.';

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 5b — RPC: instrucciones de pago para el cliente (solo lectura)
-- ═══════════════════════════════════════════════════════════════════════════
-- Le dice al cliente A DONDE transferir y CUANTO es el minimo. Sin esto el
-- flujo no se puede usar: nadie puede pagar a una cuenta que no conoce.
--
-- `disponible` es false si falta cualquier dato bancario en payment_config. La
-- app se apoya en ese booleano para no ofrecer siquiera la opcion, que es
-- mejor que ofrecerla y mostrar una CLABE vacia.
--
-- Solo responde al DUENO de la reserva. La cuenta bancaria es de cobro (esta
-- hecha para compartirse con quien paga), pero aun asi no se publica a
-- cualquiera: se entrega en el contexto de una reserva propia por pagar.
CREATE OR REPLACE FUNCTION public.client_get_deposit_instructions(
  p_reservation_id UUID
) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $fn$
DECLARE
  v_uid      UUID := auth.uid();
  v_res      RECORD;
  v_pct      NUMERIC;
  v_banco    TEXT;
  v_clabe    TEXT;
  v_titular  TEXT;
  v_notas    TEXT;
  v_pend     UUID;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_authenticated');
  END IF;

  SELECT r.id, r.client_id, r.total_price, r.currency_code, r.status, r.payment_status
    INTO v_res
  FROM public.reservations r WHERE r.id = p_reservation_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'reservation_not_found');
  END IF;
  IF v_res.client_id IS DISTINCT FROM v_uid THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_your_reservation');
  END IF;

  SELECT COALESCE(value::NUMERIC, 50) INTO v_pct
  FROM public.payment_config WHERE key = 'deposit_min_percent';
  v_pct := COALESCE(v_pct, 50);

  SELECT max(CASE WHEN key='deposit_bank_name'   THEN value END),
         max(CASE WHEN key='deposit_bank_clabe'  THEN value END),
         max(CASE WHEN key='deposit_bank_holder' THEN value END),
         max(CASE WHEN key='deposit_bank_notes'  THEN value END)
    INTO v_banco, v_clabe, v_titular, v_notas
  FROM public.payment_config
  WHERE key IN ('deposit_bank_name','deposit_bank_clabe','deposit_bank_holder','deposit_bank_notes');

  SELECT id INTO v_pend FROM public.deposit_payment_proofs
   WHERE reservation_id = p_reservation_id AND status = 'pending'
   LIMIT 1;

  RETURN jsonb_build_object(
    'ok', true,
    'disponible', (COALESCE(trim(v_banco),'')   <> ''
               AND COALESCE(trim(v_clabe),'')   <> ''
               AND COALESCE(trim(v_titular),'') <> ''),
    'ya_enviado',        (v_pend IS NOT NULL),
    'proof_id_pendiente', v_pend,
    'total_price',       v_res.total_price,
    'currency',          UPPER(COALESCE(v_res.currency_code,'MXN')),
    'porcentaje_minimo', v_pct,
    'minimo',            ROUND(v_res.total_price * v_pct / 100.0, 2),
    'payment_status',    v_res.payment_status,
    'banco',             NULLIF(trim(COALESCE(v_banco,'')),   ''),
    'clabe',             NULLIF(trim(COALESCE(v_clabe,'')),   ''),
    'titular',           NULLIF(trim(COALESCE(v_titular,'')), ''),
    'notas',             NULLIF(trim(COALESCE(v_notas,'')),   '')
  );
END
$fn$;

REVOKE ALL ON FUNCTION public.client_get_deposit_instructions(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.client_get_deposit_instructions(UUID) TO authenticated;

COMMENT ON FUNCTION public.client_get_deposit_instructions(UUID) IS
  'sql/773. Datos bancarios e importe minimo para que el cliente pague su anticipo por transferencia. Solo responde al dueno de la reserva. disponible=false mientras falten datos bancarios en payment_config, para que la app no ofrezca la opcion con una cuenta vacia.';

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 6 — RPC 2: la cola del Admin (solo lectura)
-- ═══════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.admin_get_pending_deposit_proofs(
  p_limit INT DEFAULT 50
) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $fn$
DECLARE
  v_min_pct NUMERIC;
  v_items   JSONB;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles
                  WHERE id = auth.uid() AND role IN ('admin','admin_ops')) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_admin');
  END IF;

  v_min_pct := COALESCE((SELECT value::NUMERIC FROM public.payment_config
                          WHERE key = 'deposit_min_percent'), 50);

  SELECT COALESCE(jsonb_agg(x ORDER BY x->>'created_at'), '[]'::jsonb)
    INTO v_items
  FROM (
    SELECT jsonb_build_object(
             'proof_id',           d.id,
             'reservation_id',     d.reservation_id,
             'client_id',          d.client_id,
             'client_name',        cp.full_name,
             'group_id',           r.group_id,
             'group_name',         g.name,
             'event_date',         r.event_date,
             'total_price',        r.total_price,
             'currency',           d.currency_code,
             'declared_amount',    d.declared_amount,
             'minimo_requerido',   ROUND(r.total_price * v_min_pct / 100.0, 2),
             'cubre_el_minimo',    (d.declared_amount >= ROUND(r.total_price * v_min_pct / 100.0, 2)),
             -- ── DESGLOSE PARA EL ADMIN, antes de decidir ──────────────────
             -- Para saber cuanto se queda y cuanto le da al proveedor SIN tener
             -- que sacar la cuenta a mano. Esto lo ve SOLO el Admin: esta RPC
             -- exige role admin/admin_ops.
             'ganancia_proveedor', COALESCE(r.group_earnings, r.base_price),
             'mi_comision',        ROUND(r.total_price - COALESCE(r.group_earnings, r.base_price), 2),
             -- Con el importe declarado: la comision se cobra COMPLETA del
             -- anticipo y lo que sobra es del proveedor.
             'me_quedo',           ROUND(r.total_price - COALESCE(r.group_earnings, r.base_price), 2),
             'le_doy',             ROUND(d.declared_amount
                                      - (r.total_price - COALESCE(r.group_earnings, r.base_price)), 2),
             'resto_por_cobrar',   ROUND(r.total_price - d.declared_amount, 2),
             -- Si la comision no cabe en el anticipo, aprobar va a fallar: se
             -- avisa aqui para que no se intente a ciegas.
             'anticipo_cubre_comision',
                 (d.declared_amount >= ROUND(r.total_price - COALESCE(r.group_earnings, r.base_price), 2)),
             'falta_ganancia_registrada', (COALESCE(r.group_earnings, r.base_price) IS NULL),
             'receipt_path',       d.receipt_path,
             'transfer_reference', d.transfer_reference,
             'transferred_at',     d.transferred_at,
             'client_note',        d.client_note,
             'created_at',         d.created_at,
             'reservation_status', r.status,
             'payment_status',     r.payment_status
           ) AS x
    FROM public.deposit_payment_proofs d
    JOIN public.reservations r ON r.id = d.reservation_id
    LEFT JOIN public.profiles cp ON cp.id = d.client_id
    LEFT JOIN public.groups   g  ON g.id  = r.group_id
    WHERE d.status = 'pending'
    ORDER BY d.created_at
    LIMIT GREATEST(1, LEAST(COALESCE(p_limit, 50), 200))
  ) s;

  RETURN jsonb_build_object('ok', true, 'items', v_items,
                            'deposit_min_percent', v_min_pct);
END
$fn$;

REVOKE ALL ON FUNCTION public.admin_get_pending_deposit_proofs(INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_get_pending_deposit_proofs(INT) TO authenticated;

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 6b — RPC: el Admin captura sus datos bancarios desde la app
-- ═══════════════════════════════════════════════════════════════════════════
-- Para no depender de un UPDATE a mano sobre payment_config. Mientras falte
-- cualquiera de los tres datos, el cliente no ve la opcion de pagar por
-- transferencia (lo decide client_get_deposit_instructions).
CREATE OR REPLACE FUNCTION public.admin_get_deposit_bank_details()
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $fn$
DECLARE
  v_banco TEXT; v_clabe TEXT; v_titular TEXT; v_notas TEXT; v_pct NUMERIC;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles
                  WHERE id = auth.uid() AND role IN ('admin','admin_ops')) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_admin');
  END IF;

  SELECT max(CASE WHEN key='deposit_bank_name'   THEN value END),
         max(CASE WHEN key='deposit_bank_clabe'  THEN value END),
         max(CASE WHEN key='deposit_bank_holder' THEN value END),
         max(CASE WHEN key='deposit_bank_notes'  THEN value END),
         max(CASE WHEN key='deposit_min_percent' THEN value END)::NUMERIC
    INTO v_banco, v_clabe, v_titular, v_notas, v_pct
  FROM public.payment_config
  WHERE key IN ('deposit_bank_name','deposit_bank_clabe','deposit_bank_holder',
                'deposit_bank_notes','deposit_min_percent');

  RETURN jsonb_build_object(
    'ok', true,
    'banco',   COALESCE(v_banco,''),
    'clabe',   COALESCE(v_clabe,''),
    'titular', COALESCE(v_titular,''),
    'notas',   COALESCE(v_notas,''),
    'porcentaje_minimo', COALESCE(v_pct, 50),
    'completo', (COALESCE(trim(v_banco),'')   <> ''
             AND COALESCE(trim(v_clabe),'')   <> ''
             AND COALESCE(trim(v_titular),'') <> ''));
END
$fn$;

REVOKE ALL ON FUNCTION public.admin_get_deposit_bank_details() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_get_deposit_bank_details() TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_set_deposit_bank_details(
  p_banco   TEXT,
  p_clabe   TEXT,
  p_titular TEXT,
  p_notas   TEXT DEFAULT NULL,
  p_min_pct NUMERIC DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $fn$
DECLARE
  v_uid   UUID := auth.uid();
  v_clabe TEXT;
BEGIN
  -- Solo 'admin': estos datos son a donde el cliente manda su dinero.
  IF NOT EXISTS (SELECT 1 FROM public.profiles
                  WHERE id = v_uid AND role = 'admin') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_admin');
  END IF;

  v_clabe := regexp_replace(COALESCE(p_clabe,''), '[^0-9]', '', 'g');

  IF COALESCE(trim(p_banco),'') = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'bank_required');
  END IF;
  IF COALESCE(trim(p_titular),'') = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'holder_required');
  END IF;
  -- CLABE mexicana: 18 digitos exactos. Es el dato que mas duele teclear mal,
  -- porque el cliente transferiria a una cuenta que no es.
  IF length(v_clabe) <> 18 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'clabe_invalid',
      'detalle', 'La CLABE debe tener 18 digitos.');
  END IF;

  IF p_min_pct IS NOT NULL AND (p_min_pct < 1 OR p_min_pct > 100) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'percent_out_of_range');
  END IF;

  UPDATE public.payment_config SET value = trim(p_banco)   WHERE key = 'deposit_bank_name';
  UPDATE public.payment_config SET value = v_clabe         WHERE key = 'deposit_bank_clabe';
  UPDATE public.payment_config SET value = trim(p_titular) WHERE key = 'deposit_bank_holder';
  UPDATE public.payment_config SET value = COALESCE(trim(p_notas),'') WHERE key = 'deposit_bank_notes';
  IF p_min_pct IS NOT NULL THEN
    UPDATE public.payment_config SET value = p_min_pct::TEXT WHERE key = 'deposit_min_percent';
  END IF;

  -- Queda en el log quien cambio la cuenta de cobro y cuando. La CLABE se
  -- anota enmascarada: el log lo pueden leer mas ojos que la configuracion.
  INSERT INTO public.financial_audit_logs
    (entity_type, entity_id, action, actor_id, actor_role, amount, notes)
  VALUES ('payment_config', v_uid, 'deposit_bank_details_set', v_uid, 'admin', 0,
          format('banco=%s clabe=****%s titular=%s',
                 trim(p_banco), right(v_clabe, 4), trim(p_titular)));

  RETURN jsonb_build_object('ok', true, 'clabe', v_clabe, 'completo', true);
END
$fn$;

REVOKE ALL ON FUNCTION public.admin_set_deposit_bank_details(TEXT,TEXT,TEXT,TEXT,NUMERIC)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_set_deposit_bank_details(TEXT,TEXT,TEXT,TEXT,NUMERIC)
  TO authenticated;

COMMENT ON FUNCTION public.admin_set_deposit_bank_details(TEXT,TEXT,TEXT,TEXT,NUMERIC) IS
  'sql/773. El Admin captura desde la app la cuenta a la que el cliente transfiere su anticipo. Valida CLABE de 18 digitos y deja constancia en financial_audit_logs con la CLABE enmascarada. Solo role=admin.';

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 7 — RPC 3: el Admin aprueba o rechaza
-- ═══════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.admin_review_deposit_proof(
  p_proof_id         UUID,
  p_decision         TEXT,
  p_confirmed_amount NUMERIC DEFAULT NULL,
  p_note             TEXT    DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $fn$
DECLARE
  v_uid         UUID := auth.uid();
  v_proof       RECORD;
  v_res         RECORD;
  v_group_id    UUID;
  v_currency    TEXT;
  v_min_pct     NUMERIC;
  v_minimo      NUMERIC;
  v_monto       NUMERIC;
  v_grupo_total NUMERIC;
  v_comision    NUMERIC;
  v_grupo_parte NUMERIC;
  v_plat_parte  NUMERIC;
  v_wallet_id   UUID;
  v_admin_id    UUID;
  v_full        BOOLEAN;
  v_nuevo_pay   TEXT;
BEGIN
  -- Solo 'admin'. Se deja FUERA a admin_ops a proposito: esto acredita dinero
  -- en dos carteras, y el alcance por pais de admin_ops no esta resuelto aqui.
  -- Ampliarlo es una decision deliberada, no un descuido.
  IF NOT EXISTS (SELECT 1 FROM public.profiles
                  WHERE id = v_uid AND role = 'admin') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_admin');
  END IF;
  IF p_decision NOT IN ('approve','reject') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_decision');
  END IF;

  SELECT * INTO v_proof FROM public.deposit_payment_proofs WHERE id = p_proof_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'proof_not_found');
  END IF;
  IF v_proof.status <> 'pending' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'proof_already_reviewed',
                              'status', v_proof.status);
  END IF;

  -- ── RECHAZO: no mueve un solo peso ───────────────────────────────────────
  IF p_decision = 'reject' THEN
    IF COALESCE(trim(p_note), '') = '' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'reject_note_required');
    END IF;

    UPDATE public.deposit_payment_proofs
       SET status = 'rejected', reviewed_by = v_uid, reviewed_at = NOW(),
           review_note = trim(p_note)
     WHERE id = p_proof_id;

    -- La reserva vuelve a "sin pagar" para que el cliente pueda reintentar o
    -- pagar con tarjeta. Solo si seguia esperando esta revision.
    UPDATE public.reservations
       SET payment_status = 'unpaid', updated_at = NOW()
     WHERE id = v_proof.reservation_id
       AND payment_status = 'deposit_pending';

    INSERT INTO public.financial_audit_logs
      (entity_type, entity_id, action, actor_id, actor_role, amount, notes)
    VALUES ('reservation', v_proof.reservation_id, 'deposit_proof_rejected',
            v_uid, 'admin', v_proof.declared_amount,
            format('comprobante=%s motivo=%s', p_proof_id, trim(p_note)));

    INSERT INTO public.notifications (user_id, type, title, body, data)
    VALUES (v_proof.client_id, 'financial',
            'No pudimos confirmar tu transferencia',
            format('%s Puedes subir otro comprobante o pagar con tarjeta.', trim(p_note)),
            jsonb_build_object('screen', 'Reservations',
                               'reservation_id', v_proof.reservation_id));

    RETURN jsonb_build_object('ok', true, 'decision', 'rejected',
                              'proof_id', p_proof_id);
  END IF;

  -- ── APROBACION ───────────────────────────────────────────────────────────
  IF p_confirmed_amount IS NULL OR p_confirmed_amount <= 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'confirmed_amount_required');
  END IF;
  v_monto := ROUND(p_confirmed_amount, 2);

  -- Orden de locks identico al de _apply_confirmed_credit y
  -- admin_register_group_payment: group_id sin lock → advisory → reserva
  -- FOR UPDATE → cartera FOR UPDATE.
  SELECT group_id INTO v_group_id FROM public.reservations WHERE id = v_proof.reservation_id;
  IF v_group_id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'reservation_not_found');
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext(v_group_id::text));

  SELECT * INTO v_res FROM public.reservations
   WHERE id = v_proof.reservation_id FOR UPDATE;

  IF v_res.status IN ('cancelled','rejected') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'reservation_not_active',
                              'status', v_res.status);
  END IF;
  IF COALESCE(v_res.payment_status,'unpaid')
     IN ('paid','fully_paid','deposit_paid','paid_blocked','refunded') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'already_paid',
                              'payment_status', v_res.payment_status);
  END IF;

  -- El payout tambien tiene que estar en blanco. Aprobar aqui pone
  -- payout_status='held', y hacerlo sobre una reserva ya liberada, bloqueada o
  -- reembolsada reescribiria un estado de pago que alguien mas ya resolvio.
  IF COALESCE(v_res.payout_status,'held') <> 'held' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'payout_status_not_eligible',
                              'payout_status', v_res.payout_status,
                              'detalle', 'La reserva ya tiene un estado de pago resuelto. Revisar a mano antes de aprobar un anticipo sobre ella.');
  END IF;

  v_currency := UPPER(COALESCE(v_res.currency_code, 'MXN'));
  IF v_currency <> v_proof.currency_code THEN
    RETURN jsonb_build_object('ok', false, 'error', 'currency_mismatch',
                              'reservation', v_currency, 'proof', v_proof.currency_code);
  END IF;

  IF v_monto > v_res.total_price THEN
    RETURN jsonb_build_object('ok', false, 'error', 'amount_above_total',
                              'total_price', v_res.total_price);
  END IF;

  v_min_pct := COALESCE((SELECT value::NUMERIC FROM public.payment_config
                          WHERE key = 'deposit_min_percent'), 50);
  v_minimo  := ROUND(v_res.total_price * v_min_pct / 100.0, 2);
  IF v_monto < v_minimo THEN
    RETURN jsonb_build_object('ok', false, 'error', 'below_minimum_deposit',
                              'minimo_requerido', v_minimo,
                              'confirmado', v_monto);
  END IF;

  -- Ganancia TOTAL del grupo. MISMA PRIORIDAD que release_group_earnings_atomic
  -- (group_earnings primero, base_price despues). Sin inventar: si la reserva no
  -- trae ninguna de las dos, se aborta. Ver la cabecera: no se usa total/1.20 ni
  -- total*0.9, porque la comision vigente es el mayor entre 20% y el piso por
  -- hora, con techo de 35%.
  v_grupo_total := COALESCE(v_res.group_earnings, v_res.base_price);
  IF v_grupo_total IS NULL OR v_grupo_total <= 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'group_earnings_unknown',
      'detalle', 'La reserva no tiene base_price ni group_earnings; no se puede repartir sin inventar la comision.');
  END IF;
  IF v_grupo_total > v_res.total_price THEN
    RETURN jsonb_build_object('ok', false, 'error', 'group_earnings_above_total',
      'detalle', 'La ganancia del grupo supera el total de la reserva. Revisar la cotizacion antes de aprobar.');
  END IF;

  -- ╔═══════════════════════════════════════════════════════════════════════╗
  -- ║  LA COMISION SALE COMPLETA DEL ANTICIPO. NO es proporcional.           ║
  -- ╚═══════════════════════════════════════════════════════════════════════╝
  -- Regla del negocio, con el ejemplo que la define:
  --   cliente paga 10,000 · ganancia del grupo 8,000 · comision 2,000
  --   anticipo del 50% = 5,000  →  Daricefy retiene 2,000, al grupo le
  --                                corresponden 3,000
  --   resto de 5,000 cobrado en el evento  →  INTEGRO del grupo
  --   total: grupo 8,000, Daricefy 2,000
  --
  -- CONSECUENCIA QUE VALE LA PENA VER: el resto por cobrar es siempre
  -- exactamente lo que le falta al grupo. Se comprueba solo:
  --   le_falta_al_grupo = ganancia_total − (anticipo − comision)
  --                     = (total − comision) − anticipo + comision
  --                     = total − anticipo
  --                     = el resto por cobrar
  -- Por eso sql/775 no tiene que repartir nada: lo que se cobre en el evento
  -- es del grupo y punto. Y por eso el grupo nunca queda debiendole comision a
  -- Daricefy aunque sea el quien cobre el efectivo.
  v_comision := ROUND(v_res.total_price - v_grupo_total, 2);
  IF v_comision < 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'negative_commission',
      'detalle', 'La ganancia del grupo supera el total. Revisar la cotizacion.');
  END IF;

  -- El anticipo tiene que alcanzar para la comision completa. Con el minimo del
  -- 50% y el techo de comision del 35% esto no puede fallar, pero si alguien
  -- bajara el minimo, aqui se detiene en vez de repartir en negativo.
  IF v_monto < v_comision THEN
    RETURN jsonb_build_object('ok', false, 'error', 'deposit_below_commission',
      'comision', v_comision, 'anticipo', v_monto,
      'detalle', 'El anticipo no alcanza a cubrir la comision del evento. Pide un anticipo mayor o revisa la cotizacion.');
  END IF;

  v_full        := (v_monto >= v_res.total_price);
  v_plat_parte  := v_comision;                        -- comision COMPLETA
  v_grupo_parte := ROUND(v_monto - v_comision, 2);    -- lo que queda es del grupo

  v_nuevo_pay := CASE WHEN v_full THEN 'paid' ELSE 'deposit_paid' END;

  -- ── Cartera del grupo ────────────────────────────────────────────────────
  PERFORM public.ensure_group_wallet(v_group_id);
  SELECT id INTO v_wallet_id FROM public.group_wallets
   WHERE group_id = v_group_id FOR UPDATE;
  IF v_wallet_id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'group_wallet_missing');
  END IF;

  -- CASE explicito por moneda. El ELSE JAMAS es "MXN por omision": sin ledger
  -- para esa moneda se prohibe acreditar, igual que _apply_confirmed_credit.
  CASE v_currency
    WHEN 'MXN' THEN
      UPDATE public.group_wallets
         SET pending_balance = pending_balance + v_grupo_parte,
             total_earned    = COALESCE(total_earned, 0) + v_grupo_parte,
             updated_at      = NOW()
       WHERE id = v_wallet_id;
    WHEN 'USD' THEN
      UPDATE public.group_wallets
         SET pending_balance_usd = COALESCE(pending_balance_usd,0) + v_grupo_parte,
             total_earned_usd    = COALESCE(total_earned_usd, 0)   + v_grupo_parte,
             updated_at          = NOW()
       WHERE id = v_wallet_id;
    ELSE
      RAISE EXCEPTION 'deposit_approve: moneda % sin cartera autorizada — credito prohibido', v_currency;
  END CASE;

  INSERT INTO public.wallet_transactions
    (group_wallet_id, group_id, type, amount, reservation_id, description,
     balance_after, currency_code)
  SELECT gw.id, gw.group_id, 'credit_pending', v_grupo_parte,
         v_proof.reservation_id,
         format('Anticipo confirmado — reserva %s', v_proof.reservation_id),
         CASE v_currency WHEN 'USD' THEN gw.pending_balance_usd ELSE gw.pending_balance END,
         v_currency
  FROM public.group_wallets gw WHERE gw.id = v_wallet_id;

  -- ── Cartera de Daricefy ──────────────────────────────────────────────────
  SELECT id INTO v_admin_id FROM public.profiles
   WHERE role = 'admin' ORDER BY created_at LIMIT 1;
  IF v_admin_id IS NOT NULL AND v_plat_parte > 0 THEN
    INSERT INTO public.wallets (user_id, available_balance, pending_balance, total_earned)
    VALUES (v_admin_id, 0, 0, 0)
    ON CONFLICT (user_id) DO NOTHING;

    CASE v_currency
      WHEN 'MXN' THEN
        UPDATE public.wallets
           SET available_balance = available_balance + v_plat_parte,
               total_earned      = COALESCE(total_earned, 0) + v_plat_parte,
               updated_at        = NOW()
         WHERE user_id = v_admin_id;
      WHEN 'USD' THEN
        UPDATE public.wallets
           SET available_balance_usd = COALESCE(available_balance_usd,0) + v_plat_parte,
               total_earned_usd      = COALESCE(total_earned_usd, 0)     + v_plat_parte,
               updated_at            = NOW()
         WHERE user_id = v_admin_id;
      ELSE
        RAISE EXCEPTION 'deposit_approve: moneda % sin cartera admin autorizada', v_currency;
    END CASE;

    INSERT INTO public.wallet_transactions
      (user_id, type, amount, reservation_id, description, currency_code)
    VALUES (v_admin_id, 'platform_income', v_plat_parte, v_proof.reservation_id,
            format('Comision completa del evento, retenida del anticipo — reserva %s',
                   v_proof.reservation_id),
            v_currency);
  END IF;

  -- ── La reserva ───────────────────────────────────────────────────────────
  UPDATE public.reservations
     SET status              = CASE WHEN status IN ('pending','pending_payment',
                                                    'pending_group_confirmation',
                                                    'accepted')
                                    THEN 'confirmed' ELSE status END,
         payment_status      = v_nuevo_pay,
         payout_status       = 'held',
         held_at             = COALESCE(held_at, NOW()),
         deposit_amount      = v_monto,
         payment_provider    = 'bank_transfer',
         payment_method_type = 'transfer',
         updated_at          = NOW()
   WHERE id = v_proof.reservation_id;

  UPDATE public.deposit_payment_proofs
     SET status = 'approved', reviewed_by = v_uid, reviewed_at = NOW(),
         confirmed_amount = v_monto,
         review_note = NULLIF(trim(COALESCE(p_note,'')), '')
   WHERE id = p_proof_id;

  INSERT INTO public.financial_audit_logs
    (entity_type, entity_id, action, actor_id, actor_role, amount, notes)
  VALUES ('reservation', v_proof.reservation_id, 'deposit_proof_approved',
          v_uid, 'admin', v_monto,
          format('comprobante=%s confirmado=%s %s comision_completa=%s por_transferir_al_grupo=%s ganancia_total_grupo=%s total=%s resto_por_cobrar=%s estado=%s',
                 p_proof_id, v_monto, v_currency, v_plat_parte,
                 v_grupo_parte, v_grupo_total, v_res.total_price,
                 ROUND(v_res.total_price - v_monto, 2), v_nuevo_pay));

  -- Al cliente: su evento ya esta apartado, y CUANTO le falta pagar en
  -- efectivo el dia del evento. Decirle la cifra exacta evita la sorpresa.
  INSERT INTO public.notifications (user_id, type, title, body, data)
  VALUES (v_proof.client_id, 'financial',
          CASE WHEN v_full THEN 'Pago confirmado' ELSE 'Anticipo confirmado' END,
          CASE WHEN v_full
               THEN 'Recibimos tu pago completo. Tu evento quedo confirmado.'
               ELSE format('Recibimos tu anticipo de %s %s. Tu evento quedo confirmado. El dia del evento pagas %s %s en efectivo al terminar.',
                           to_char(v_monto, 'FM999,999,990.00'), v_currency,
                           to_char(ROUND(v_res.total_price - v_monto, 2), 'FM999,999,990.00'), v_currency) END,
          jsonb_build_object('screen', 'Reservations',
                             'reservation_id', v_proof.reservation_id,
                             'efectivo_pendiente', ROUND(v_res.total_price - v_monto, 2)));

  -- Al grupo: SOLO lo suyo. Nunca el total ni la comision.
  -- El texto dice "te transferimos", NO "ya tienes disponible": este dinero no
  -- se retira solo con el boton, lo transfiere el Admin con su comprobante.
  INSERT INTO public.notifications (user_id, type, title, body, data)
  SELECT g.owner_id, 'payment',
         'Evento confirmado — anticipo recibido',
         CASE WHEN v_full THEN
           format('El cliente pago tu evento del %s. Te transferimos %s %s.',
                  v_res.event_date::TEXT,
                  to_char(v_grupo_parte, 'FM999,999,990.00'), v_currency)
         ELSE
           format('El cliente aparto tu evento del %s con un anticipo. Te transferimos %s %s, y los %s %s restantes se cobran en efectivo el dia del evento.',
                  v_res.event_date::TEXT,
                  to_char(v_grupo_parte, 'FM999,999,990.00'), v_currency,
                  to_char(ROUND(v_grupo_total - v_grupo_parte, 2), 'FM999,999,990.00'), v_currency)
         END,
         jsonb_build_object('reservation_id', v_proof.reservation_id,
                            'amount', v_grupo_parte, 'screen', 'Wallet')
  FROM public.groups g
  WHERE g.id = v_group_id AND g.owner_id IS NOT NULL;

  RETURN jsonb_build_object(
    'ok', true, 'decision', 'approved', 'proof_id', p_proof_id,
    'reservation_id', v_proof.reservation_id,
    'confirmed_amount', v_monto, 'currency', v_currency,
    'group_credited', v_grupo_parte, 'platform_credited', v_plat_parte,
    'payment_status', v_nuevo_pay,
    'remaining', ROUND(v_res.total_price - v_monto, 2));
END
$fn$;

REVOKE ALL ON FUNCTION public.admin_review_deposit_proof(UUID,TEXT,NUMERIC,TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_review_deposit_proof(UUID,TEXT,NUMERIC,TEXT)
  TO authenticated;

COMMENT ON FUNCTION public.admin_review_deposit_proof(UUID,TEXT,NUMERIC,TEXT) IS
  'sql/773. El Admin aprueba o rechaza un comprobante de anticipo. Aprobar retiene la comision COMPLETA del evento para Daricefy y acredita el resto del anticipo al proveedor en pending_balance (te lo debemos, lo transfiere el Admin con comprobante), dejando la reserva en payout_status=held, que es el estado que exige admin_register_group_payment(kind=advance). Lo que se cobre despues en el evento es integro del proveedor. Rechazar no mueve dinero. Solo role=admin.';

-- ═══════════════════════════════════════════════════════════════════════════
-- BLOQUE 8 — POSTCONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $post$
DECLARE
  v_f    record;
  v_n    int;
  v_malos text;
BEGIN
  -- 8.1 La tabla existe con RLS y sin escritura directa.
  IF to_regclass('public.deposit_payment_proofs') IS NULL THEN
    RAISE EXCEPTION 'Postcondicion 8.1a: no se creo deposit_payment_proofs. Abortando.';
  END IF;
  IF NOT (SELECT relrowsecurity FROM pg_class
           WHERE oid = 'public.deposit_payment_proofs'::regclass) THEN
    RAISE EXCEPTION 'Postcondicion 8.1b: deposit_payment_proofs sin RLS. Abortando.';
  END IF;

  SELECT string_agg(a.r || ' ' || b.pr, ', ') INTO v_malos
  FROM (VALUES ('anon'),('authenticated')) a(r),
       (VALUES ('INSERT'),('UPDATE'),('DELETE')) b(pr)
  WHERE has_table_privilege(a.r, 'public.deposit_payment_proofs', b.pr);
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Postcondicion 8.1c: queda escritura directa sobre deposit_payment_proofs: %. Abortando.', v_malos;
  END IF;

  -- 8.2 El grupo NO puede leer los comprobantes: no debe haber ninguna policy
  --     que mencione owner_id sobre esta tabla.
  IF EXISTS (
    SELECT 1 FROM pg_policies
     WHERE schemaname='public' AND tablename='deposit_payment_proofs'
       AND COALESCE(qual,'') ILIKE '%owner_id%'
  ) THEN
    RAISE EXCEPTION 'Postcondicion 8.2: hay una policy que expone comprobantes al grupo. El grupo no debe ver el precio con comision. Abortando.';
  END IF;

  -- 8.3 Los dos indices unicos parciales existen (uno aprobado y uno pendiente
  --     por reserva). Son los que impiden acreditar dos veces el mismo anticipo.
  SELECT count(*) INTO v_n FROM pg_indexes
   WHERE schemaname='public' AND tablename='deposit_payment_proofs'
     AND indexname IN ('uq_dpp_una_pendiente','uq_dpp_una_aprobada');
  IF v_n <> 2 THEN
    RAISE EXCEPTION 'Postcondicion 8.3: faltan los indices unicos parciales (hay %). Abortando.', v_n;
  END IF;

  -- 8.4 Las tres RPC existen, son SECDEF de postgres y NO quedaron con
  --     EXECUTE para PUBLIC (toda funcion nace con el; leccion de sql/765).
  SELECT string_agg(f.nombre, ', ') INTO v_malos
  FROM (VALUES
      ('public.client_submit_deposit_proof(uuid,text,numeric,timestamptz,text,text)'),
      ('public.client_get_deposit_instructions(uuid)'),
      ('public.admin_get_pending_deposit_proofs(integer)'),
      ('public.admin_get_deposit_bank_details()'),
      ('public.admin_set_deposit_bank_details(text,text,text,text,numeric)'),
      ('public.admin_review_deposit_proof(uuid,text,numeric,text)')
    ) AS f(nombre)
  WHERE to_regprocedure(f.nombre) IS NULL;
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Postcondicion 8.4a: faltan RPC: %. Abortando.', v_malos;
  END IF;

  SELECT string_agg(p.proname, ', ') INTO v_malos
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname='public'
    AND p.proname IN ('client_submit_deposit_proof','client_get_deposit_instructions',
                      'admin_get_pending_deposit_proofs','admin_review_deposit_proof',
                      'admin_get_deposit_bank_details','admin_set_deposit_bank_details')
    AND (NOT p.prosecdef OR pg_get_userbyid(p.proowner) <> 'postgres');
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Postcondicion 8.4b: % no son SECURITY DEFINER de postgres. Abortando.', v_malos;
  END IF;

  SELECT string_agg(f.nombre, ', ') INTO v_malos
  FROM (VALUES
      ('public.client_submit_deposit_proof(uuid,text,numeric,timestamptz,text,text)'),
      ('public.client_get_deposit_instructions(uuid)'),
      ('public.admin_get_pending_deposit_proofs(integer)'),
      ('public.admin_get_deposit_bank_details()'),
      ('public.admin_set_deposit_bank_details(text,text,text,text,numeric)'),
      ('public.admin_review_deposit_proof(uuid,text,numeric,text)')
    ) AS f(nombre)
  WHERE has_function_privilege('anon', f.nombre, 'EXECUTE');
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Postcondicion 8.4c: anon puede ejecutar: %. Abortando.', v_malos;
  END IF;

  -- 8.4d Las cuatro claves bancarias existen en payment_config (vacias esta
  --      bien; ausentes no, porque la RPC de instrucciones las espera).
  SELECT string_agg(k.clave, ', ') INTO v_malos
  FROM (VALUES ('deposit_bank_name'),('deposit_bank_clabe'),
               ('deposit_bank_holder'),('deposit_bank_notes'),
               ('deposit_min_percent')) AS k(clave)
  WHERE NOT EXISTS (SELECT 1 FROM public.payment_config WHERE key = k.clave);
  IF v_malos IS NOT NULL THEN
    RAISE EXCEPTION 'Postcondicion 8.4d: faltan claves en payment_config: %. Abortando.', v_malos;
  END IF;

  -- 8.5 El bucket existe y es PRIVADO, y nadie tiene UPDATE sobre el.
  IF NOT EXISTS (SELECT 1 FROM storage.buckets
                  WHERE id='deposit-proofs' AND public = false) THEN
    RAISE EXCEPTION 'Postcondicion 8.5a: el bucket deposit-proofs no existe o es publico. Abortando.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_policies
     WHERE schemaname='storage' AND tablename='objects' AND cmd='UPDATE'
       AND (COALESCE(qual,'') || COALESCE(with_check,'')) LIKE '%deposit-proofs%'
  ) THEN
    RAISE EXCEPTION 'Postcondicion 8.5b: hay policy de UPDATE sobre deposit-proofs; un comprobante no debe poder sobrescribirse. Abortando.';
  END IF;

  -- 8.6 NINGUN DATO ECONOMICO CAMBIO. Esta migracion es solo estructura.
  SELECT * INTO v_f FROM _s773_foto;
  IF v_f.n_res <> (SELECT count(*) FROM public.reservations)
     OR v_f.sum_res     IS DISTINCT FROM (SELECT COALESCE(sum(total_price),0) FROM public.reservations)
     OR v_f.n_movs      <> (SELECT count(*) FROM public.wallet_transactions)
     OR v_f.sum_movs    IS DISTINCT FROM (SELECT COALESCE(sum(amount),0) FROM public.wallet_transactions)
     OR v_f.sum_gw_pend IS DISTINCT FROM (SELECT COALESCE(sum(pending_balance),0) FROM public.group_wallets)
     OR v_f.sum_gw_disp IS DISTINCT FROM (SELECT COALESCE(sum(available_balance),0) FROM public.group_wallets)
     OR v_f.sum_w_disp  IS DISTINCT FROM (SELECT COALESCE(sum(available_balance),0) FROM public.wallets) THEN
    RAISE EXCEPTION 'Postcondicion 8.6: cambio algun dato economico. Abortando.';
  END IF;

  RAISE NOTICE 'sql/773 OK — tabla + bucket + 3 RPC, sin escritura directa, sin mover dinero.';
END
$post$;

COMMIT;

-- ═══════════════════════════════════════════════════════════════════════════
-- DESPUES DE APLICAR
-- ═══════════════════════════════════════════════════════════════════════════
-- 1. Verificacion de permisos (solo lectura):
--
--      SELECT p.proname,
--             has_function_privilege('anon',          p.oid,'EXECUTE') AS anon,
--             has_function_privilege('authenticated', p.oid,'EXECUTE') AS auth
--        FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
--       WHERE n.nspname='public'
--         AND p.proname IN ('client_submit_deposit_proof',
--                           'admin_get_pending_deposit_proofs',
--                           'admin_review_deposit_proof');
--    Esperado: 3 filas, anon=false, auth=true.
--
-- 2. Correr sql/602 antes y despues, exigiendo el mismo numero de PASS.
--
-- 3. Esta migracion NO cobra el 50% restante. Eso es sql/774.
-- ═══════════════════════════════════════════════════════════════════════════
