-- sql/788 — el cancelador automático ya no mata reservas cuyo anticipo está
-- EN REVISIÓN.
--
-- Hallazgo real 2026-12-22, salido de una pregunta del dueño ("si yo cobro el
-- anticipo, el grupo espera a que yo confirme… me puedo tardar"): el hueco ya
-- existía con las transferencias, no hacía falta el efectivo.
--
-- Cadena exacta:
--   1. client_submit_deposit_proof deja payment_status='deposit_pending' y
--      pone updated_at = NOW(). El cliente YA transfirió.
--   2. auto_cancel_unpaid_bookings cancela toda reserva accepted/confirmed con
--      payment_status NOT IN ('paid','deposit_paid','fully_paid') y más de 24 h
--      sin movimiento. 'deposit_pending' entra en ese NOT IN.
--   3. Si el Admin tarda más de 24 h en revisar el comprobante, el sistema
--      cancela la reserva y le avisa al cliente "❌ Reserva cancelada por falta
--      de pago" — a un cliente que ya pagó. Y al grupo le tumba la fecha.
--
-- Se excluye 'deposit_pending': mientras el comprobante espera revisión, la
-- reserva no se cancela sola. No abre una puerta para parquear reservas con
-- comprobantes falsos: al rechazarlo, admin_review_deposit_proof regresa la
-- reserva a 'unpaid' con updated_at = NOW(), así que el plazo de 24 h vuelve a
-- correr desde ahí y el cancelador la vuelve a alcanzar.
--
-- Sin cambios de dinero: solo deja de cancelar lo que no debía cancelar.

BEGIN;

DO $$
DECLARE
  v_src   text;
  v_nuevo text;
  v_viejo_md5 text;
  v_nuevo_md5 text;
BEGIN
  SELECT prosrc, md5(prosrc) INTO v_src, v_viejo_md5
  FROM pg_proc WHERE proname = 'auto_cancel_unpaid_bookings'
    AND pronamespace = 'public'::regnamespace;
  IF v_src IS NULL THEN
    RAISE EXCEPTION 'Precondicion: no existe auto_cancel_unpaid_bookings. Abortando.';
  END IF;
  IF v_src NOT LIKE '%AND  r.payment_status NOT IN (''paid'', ''deposit_paid'', ''fully_paid'')%' THEN
    RAISE EXCEPTION 'Precondicion: no se encontro el filtro exacto de payment_status. Abortando sin tocar nada.';
  END IF;

  v_nuevo := replace(v_src,
    'AND  r.payment_status NOT IN (''paid'', ''deposit_paid'', ''fully_paid'')',
    'AND  r.payment_status NOT IN (''paid'', ''deposit_paid'', ''fully_paid'', ''deposit_pending'')'
  );
  IF v_nuevo = v_src THEN
    RAISE EXCEPTION 'El replace() no cambio nada — el texto no calzo exacto. Abortando.';
  END IF;

  EXECUTE format('CREATE OR REPLACE FUNCTION public.auto_cancel_unpaid_bookings(%s) RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''public'' AS %L',
    pg_get_function_arguments('public.auto_cancel_unpaid_bookings'::regproc), v_nuevo);

  SELECT md5(prosrc) INTO v_nuevo_md5
  FROM pg_proc WHERE proname = 'auto_cancel_unpaid_bookings'
    AND pronamespace = 'public'::regnamespace;
  RAISE NOTICE 'md5 antes=% despues=%', v_viejo_md5, v_nuevo_md5;
  IF v_nuevo_md5 = v_viejo_md5 THEN
    RAISE EXCEPTION 'CREATE OR REPLACE no cambio el cuerpo. Abortando.';
  END IF;
END $$;

COMMIT;
