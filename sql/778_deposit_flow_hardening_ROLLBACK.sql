-- ═══════════════════════════════════════════════════════════════════════════
-- sql/778 ROLLBACK
-- ═══════════════════════════════════════════════════════════════════════════
--
-- JAMAS se ejecuta salvo emergencia deliberada.
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  REQUIERE CONFIRMACION EXPLICITA. Antes de este archivo, ejecuta:        ║
-- ║      SET s778.rollback_confirmado = 'SI';                               ║
-- ║  en la MISMA sesion. Sin eso aborta.                                    ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
-- ⚠️ NO SE RECOMIENDA REVERTIR EL HALLAZGO A. Devolver EXECUTE sobre
--    client_confirm_deposit_paid a `authenticated` reabre un hueco de dinero
--    real: cualquier cliente puede dejar su propia reserva en 'deposit_paid'
--    sin pagar nada, y esa reserva entra a la cadena de pago al proveedor
--    porque release_group_earnings_atomic admite ese estado y calcula el
--    importe del precio de la reserva, no del dinero recibido. Por eso este
--    archivo revierte POR SEPARADO cada hallazgo y el A exige una segunda
--    confirmacion aparte.
--
-- El Hallazgo B (el aviso al proveedor) si es seguro de revertir: solo deja de
-- mandar una notificacion.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

SAVEPOINT s778rb_en_transaccion;
RELEASE SAVEPOINT s778rb_en_transaccion;

DO $cerrojo$
BEGIN
  IF COALESCE(current_setting('s778.rollback_confirmado', true), '') <> 'SI' THEN
    RAISE EXCEPTION 'Falta SET s778.rollback_confirmado = ''SI'' en esta misma sesion. Abortando.';
  END IF;
END
$cerrojo$;

-- ── REVERTIR HALLAZGO B — quitar el aviso al proveedor ──────────────────────
DO $quitar_aviso$
DECLARE
  v_src   TEXT;
  v_nuevo TEXT;
  v_ini   INT;
  v_fin   INT;
BEGIN
  SELECT p.prosrc INTO v_src
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname='public' AND p.proname='client_submit_deposit_proof';

  IF v_src IS NULL THEN
    RAISE EXCEPTION 'No existe client_submit_deposit_proof. Abortando.';
  END IF;

  IF v_src NOT LIKE '%Posible evento%' THEN
    RAISE NOTICE 'El aviso al proveedor ya no esta. Nada que revertir en el Hallazgo B.';
  ELSE
    -- El bloque va desde su primer comentario "-- sql/778." hasta el punto y
    -- coma que cierra su INSERT, justo antes del RETURN final.
    v_ini := position('  -- sql/778.' IN v_src);
    v_fin := position(E'WHERE g.id = v_res.group_id AND g.owner_id IS NOT NULL;\n\n' IN v_src);
    IF v_ini = 0 OR v_fin = 0 OR v_fin < v_ini THEN
      RAISE EXCEPTION 'No se pudo delimitar el bloque del aviso. Revertir a mano desde sql/773. Abortando.';
    END IF;
    v_nuevo := substr(v_src, 1, v_ini - 1)
            || substr(v_src, v_fin + length(E'WHERE g.id = v_res.group_id AND g.owner_id IS NOT NULL;\n\n'));

    IF v_nuevo LIKE '%Posible evento%' THEN
      RAISE EXCEPTION 'Quedo rastro del aviso tras el recorte. Abortando.';
    END IF;

    EXECUTE format(
      'CREATE OR REPLACE FUNCTION public.client_submit_deposit_proof('
      || 'p_reservation_id UUID, p_receipt_path TEXT, p_declared_amount NUMERIC, '
      || 'p_transferred_at TIMESTAMPTZ, p_transfer_reference TEXT DEFAULT NULL, '
      || 'p_note TEXT DEFAULT NULL) RETURNS JSONB '
      || 'LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''public'' AS %L',
      v_nuevo);

    RAISE WARNING 'Hallazgo B revertido: el proveedor ya NO se entera hasta que apruebes el anticipo.';
  END IF;
END
$quitar_aviso$;

-- ── REVERTIR HALLAZGO A — reabrir las dos RPC viejas ────────────────────────
-- Exige una SEGUNDA confirmacion porque reabre un hueco de dinero.
--     SET s778.reabrir_rpc_viejas = 'SI, ENTIENDO EL RIESGO';
DO $reabrir$
DECLARE
  v_fn TEXT;
BEGIN
  IF COALESCE(current_setting('s778.reabrir_rpc_viejas', true), '') <> 'SI, ENTIENDO EL RIESGO' THEN
    RAISE NOTICE 'Hallazgo A NO revertido (falta SET s778.reabrir_rpc_viejas). Las dos RPC viejas siguen cerradas, que es lo correcto.';
    RETURN;
  END IF;

  FOREACH v_fn IN ARRAY ARRAY[
    'public.client_confirm_deposit_paid(uuid)',
    'public.client_mark_deposit_pending(uuid)'
  ] LOOP
    IF to_regprocedure(v_fn) IS NULL THEN
      RAISE NOTICE 'No existe %, nada que reabrir.', v_fn;
      CONTINUE;
    END IF;
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', v_fn);
    RAISE WARNING 'REABIERTA %: un cliente puede volver a declararse pagado sin pagar.', v_fn;
  END LOOP;
END
$reabrir$;

COMMIT;
