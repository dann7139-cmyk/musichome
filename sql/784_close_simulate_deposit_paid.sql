-- ═══════════════════════════════════════════════════════════════════════════
-- sql/784 — SE CIERRA `simulate_deposit_paid`, HERMANA DE LAS QUE CERRO sql/778
-- ═══════════════════════════════════════════════════════════════════════════
--
-- COMO APARECIO
--   sql/778 cerro dos RPC viejas que dejaban al cliente declararse pagado sin
--   pagar. Las busque POR NOMBRE EXACTO, y por eso se me escapo esta tercera.
--   Aparecio al repetir el barrido bien: por patron, no por lista.
--
--   El barrido correcto, que hay que repetir ante cualquier duda:
--     SELECT proname FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
--      WHERE n.nspname='public' AND p.prosecdef
--        AND p.prosrc ~ 'payment_status\s*(:?=|,)\s*''(paid|deposit_paid|fully_paid)'''
--        AND has_function_privilege('authenticated', p.oid, 'EXECUTE');
--   Dio 4. Dos solo COMPARAN el estado (client_cancel_reservation y
--   get_cancellation_policy), una valida rol y es legitima
--   (register_event_cash_collection, de sql/775), y la cuarta es esta.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- QUE HACIA
-- ─────────────────────────────────────────────────────────────────────────────
--   `simulate_deposit_paid(p_reservation_id uuid)`, SECURITY DEFINER, concedida
--   a `anon` y a `authenticated`. El nombre lo dice: es una funcion de PRUEBA
--   que quedo viva en produccion.
--
--     UPDATE reservations SET payment_status='deposit_paid',
--            status = CASE WHEN status IN ('pending','accepted') THEN 'confirmed'
--                          ELSE status END
--      WHERE id = p_reservation_id AND client_id = auth.uid();
--
--   SI filtra por `client_id = auth.uid()`, asi que `anon` NO puede tocar la
--   reserva de nadie: con uid NULL no hay fila que coincida. Eso acota el daño,
--   pero no lo elimina.
--
--   CUALQUIER CLIENTE AUTENTICADO podia marcar SU PROPIO evento como pagado,
--   sin dinero, sin comprobante y sin que nadie revisara. Y es PEOR que las dos
--   de sql/778, porque ademas:
--     · pone status='confirmed', o sea el evento queda en firme
--     · notifica al dueno del grupo y a todos sus integrantes que "el anticipo
--       fue pagado", invitandolos a presentarse
--     · le abre al cliente la direccion exacta del evento
--
--   Y la cadena de dinero es la misma que ya documento sql/778: 'deposit_paid'
--   lo admite release_group_earnings_atomic, que calcula el importe con
--   COALESCE(group_earnings, base_price) —del PRECIO, no del dinero recibido—,
--   y la exclusion de sql/774 no lo frena porque esta funcion no toca
--   payment_provider. Con la llegada verificada, al proveedor se le acredita la
--   ganancia completa de un pago inexistente.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LA CORRECCION
-- ─────────────────────────────────────────────────────────────────────────────
--   REVOKE EXECUTE de PUBLIC, anon y authenticated. No se hace DROP: revocar es
--   reversible de una linea y basta para cerrar el acceso.
--
--   Es seguro SIN OTA: `git log -S` sobre todo el historial en src/, web/ y
--   supabase/ no devuelve ni un commit. NINGUNA version publicada de la app la
--   llamo jamas, asi que revocarla no rompe ninguna app instalada.
--
-- APLICADO EN PRODUCCION EL 2026-12-21.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

SAVEPOINT s784_en_transaccion;
RELEASE SAVEPOINT s784_en_transaccion;

DO $cierre$
DECLARE v_oid oid;
BEGIN
  v_oid := to_regprocedure('public.simulate_deposit_paid(uuid)');
  IF v_oid IS NULL THEN
    RAISE EXCEPTION 'No existe simulate_deposit_paid(uuid). Reauditar. Abortando.';
  END IF;

  REVOKE ALL ON FUNCTION public.simulate_deposit_paid(uuid) FROM PUBLIC;
  REVOKE ALL ON FUNCTION public.simulate_deposit_paid(uuid) FROM anon;
  REVOKE ALL ON FUNCTION public.simulate_deposit_paid(uuid) FROM authenticated;
END
$cierre$;

DO $post$
DECLARE v_mal TEXT;
BEGIN
  SELECT string_agg(r.rolname, ', ') INTO v_mal
    FROM (VALUES ('anon'), ('authenticated')) r(rolname)
   WHERE has_function_privilege(r.rolname,
           to_regprocedure('public.simulate_deposit_paid(uuid)'), 'EXECUTE');
  IF v_mal IS NOT NULL THEN
    RAISE EXCEPTION 'Verificacion: todavia pueden ejecutarla: %. Abortando.', v_mal;
  END IF;

  -- Las RPC buenas del anticipo tienen que seguir funcionando.
  IF NOT has_function_privilege('authenticated',
        to_regprocedure('public.client_submit_deposit_proof(uuid,text,numeric,timestamptz,text,text)'),
        'EXECUTE') THEN
    RAISE EXCEPTION 'Verificacion: se revoco de mas, el cliente ya no puede subir comprobantes. Abortando.';
  END IF;

  RAISE NOTICE 'sql/784 OK.';
END
$post$;

COMMIT;
