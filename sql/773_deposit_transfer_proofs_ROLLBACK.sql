-- ═══════════════════════════════════════════════════════════════════════════
-- sql/773 ROLLBACK — retira el flujo de anticipo por transferencia
-- ═══════════════════════════════════════════════════════════════════════════
--
-- JAMAS se ejecuta salvo emergencia deliberada.
--
-- SE NIEGA A CORRER si ya hay algun comprobante APROBADO: ese comprobante es el
-- respaldo de dinero que de verdad entro y que ya se acredito en dos carteras.
-- Borrar la tabla destruiria ese rastro y dejaria los movimientos de
-- wallet_transactions sin la evidencia que los explica. En ese caso NO se
-- revierte: se corrige hacia adelante.
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  REQUIERE CONFIRMACION EXPLICITA. Antes de este archivo, ejecuta:        ║
-- ║      SET s773.rollback_confirmado = 'SI';                               ║
-- ║  en la MISMA sesion. Sin eso aborta.                                    ║
-- ║                                                                         ║
-- ║  NO ES UNA MEDIDA DE SEGURIDAD: quien puede correr esto puede correr     ║
-- ║  antes el SET. Es un seguro contra pegar el archivo equivocado en una    ║
-- ║  consola de produccion.                                                 ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
-- NO borra el bucket 'deposit-proofs' si tiene objetos: las fotos de los
-- clientes no se tiran por un rollback de esquema.
--
-- NO ESTRECHA DE VUELTA reservations_payment_provider_check. El bloque 2b de
-- sql/773 le agrego 'bank_transfer'; quitarlo aqui seria peligroso y no aporta:
--   · Si existiera CUALQUIER reserva con payment_provider='bank_transfer', al
--     volver a crear el CHECK sin ese valor esa fila quedaria violando una
--     restriccion, y cualquier UPDATE posterior sobre ella fallaria.
--   · Dejarlo no abre nada: es solo un valor mas admitido en una columna
--     descriptiva, y sin las RPC de este archivo nadie puede escribirlo.
-- Si de verdad se quiere revertir, primero hay que decidir que se hace con esas
-- reservas, y eso es una migracion aparte.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

SAVEPOINT s773rb_en_transaccion;
RELEASE SAVEPOINT s773rb_en_transaccion;

DO $cerrojo$
DECLARE
  v_n_aprobados int;
  v_n_objetos   int;
BEGIN
  IF COALESCE(current_setting('s773.rollback_confirmado', true), '') <> 'SI' THEN
    RAISE EXCEPTION 'Falta SET s773.rollback_confirmado = ''SI'' en esta misma sesion. Abortando.';
  END IF;

  IF to_regclass('public.deposit_payment_proofs') IS NULL THEN
    RAISE EXCEPTION 'deposit_payment_proofs no existe: sql/773 no esta aplicado. Nada que revertir. Abortando.';
  END IF;

  SELECT count(*) INTO v_n_aprobados
  FROM public.deposit_payment_proofs WHERE status = 'approved';
  IF v_n_aprobados > 0 THEN
    RAISE EXCEPTION
      'HAY % comprobante(s) APROBADO(S): respaldan dinero ya acreditado en carteras. Este rollback destruiria ese rastro. NO se revierte: corregir hacia adelante. Abortando.',
      v_n_aprobados;
  END IF;

  SELECT count(*) INTO v_n_objetos
  FROM storage.objects WHERE bucket_id = 'deposit-proofs';
  RAISE NOTICE 'Comprobantes aprobados: 0. Objetos en el bucket deposit-proofs: % (NO se borran).', v_n_objetos;
END
$cerrojo$;

-- Reservas que quedaron esperando revision vuelven a "sin pagar", para no
-- dejarlas en un estado que ya nadie puede resolver.
UPDATE public.reservations
   SET payment_status = 'unpaid', updated_at = NOW()
 WHERE payment_status = 'deposit_pending';

DROP FUNCTION IF EXISTS public.admin_review_deposit_proof(UUID,TEXT,NUMERIC,TEXT);
DROP FUNCTION IF EXISTS public.admin_get_pending_deposit_proofs(INT);
DROP FUNCTION IF EXISTS public.admin_set_deposit_bank_details(TEXT,TEXT,TEXT,TEXT,NUMERIC);
DROP FUNCTION IF EXISTS public.admin_get_deposit_bank_details();
DROP FUNCTION IF EXISTS public.client_get_deposit_instructions(UUID);
DROP FUNCTION IF EXISTS public.client_submit_deposit_proof(UUID,TEXT,NUMERIC,TIMESTAMPTZ,TEXT,TEXT);

DROP TABLE IF EXISTS public.deposit_payment_proofs;

DROP POLICY IF EXISTS dp_client_insert ON storage.objects;
DROP POLICY IF EXISTS dp_client_read   ON storage.objects;
DROP POLICY IF EXISTS dp_admin_read    ON storage.objects;
DROP POLICY IF EXISTS dp_admin_delete  ON storage.objects;

-- El bucket solo se retira si quedo vacio.
DELETE FROM storage.buckets
 WHERE id = 'deposit-proofs'
   AND NOT EXISTS (SELECT 1 FROM storage.objects WHERE bucket_id = 'deposit-proofs');

DELETE FROM public.payment_config
 WHERE key IN ('deposit_min_percent','deposit_bank_name','deposit_bank_clabe',
               'deposit_bank_holder','deposit_bank_notes');

DO $post$
DECLARE v_n int;
BEGIN
  IF to_regclass('public.deposit_payment_proofs') IS NOT NULL THEN
    RAISE EXCEPTION 'Rollback: la tabla sigue existiendo. Abortando.';
  END IF;

  SELECT count(*) INTO v_n
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public'
    AND p.proname IN ('client_submit_deposit_proof','client_get_deposit_instructions',
                      'admin_get_pending_deposit_proofs','admin_review_deposit_proof',
                      'admin_get_deposit_bank_details','admin_set_deposit_bank_details');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Rollback: quedan % funciones de sql/773. Abortando.', v_n;
  END IF;

  IF EXISTS (SELECT 1 FROM public.reservations WHERE payment_status = 'deposit_pending') THEN
    RAISE EXCEPTION 'Rollback: quedan reservas en deposit_pending sin via para resolverse. Abortando.';
  END IF;

  RAISE WARNING 'sql/773 REVERTIDO. El cliente ya no puede subir comprobantes de anticipo.';
END
$post$;

COMMIT;
