-- ═══════════════════════════════════════════════════════════════════════════
-- sql/775 ROLLBACK — retira el cobro en efectivo del resto
-- ═══════════════════════════════════════════════════════════════════════════
--
-- JAMAS se ejecuta salvo emergencia deliberada.
--
-- SE NIEGA A CORRER si ya hay algun cobro registrado. Cada fila de
-- event_cash_collections documenta efectivo que cambio de manos en un evento
-- real, y cuando lo cobro Daricefy tambien respalda el importe que se le
-- acredito al proveedor como "te lo debemos". Borrar la tabla destruiria esa
-- constancia y dejaria el movimiento de la cartera sin explicacion. En ese caso
-- NO se revierte: se corrige hacia adelante.
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  REQUIERE CONFIRMACION EXPLICITA. Antes de este archivo, ejecuta:        ║
-- ║      SET s775.rollback_confirmado = 'SI';                               ║
-- ║  en la MISMA sesion. Sin eso aborta.                                    ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

SAVEPOINT s775rb_en_transaccion;
RELEASE SAVEPOINT s775rb_en_transaccion;

DO $cerrojo$
DECLARE
  v_n          int;
  v_acreditado numeric;
  v_planes     int;
BEGIN
  IF COALESCE(current_setting('s775.rollback_confirmado', true), '') <> 'SI' THEN
    RAISE EXCEPTION 'Falta SET s775.rollback_confirmado = ''SI'' en esta misma sesion. Abortando.';
  END IF;

  IF to_regclass('public.event_cash_collections') IS NULL THEN
    RAISE EXCEPTION 'event_cash_collections no existe: sql/775 no esta aplicado. Nada que revertir. Abortando.';
  END IF;

  SELECT count(*), COALESCE(sum(credited_to_group), 0)
    INTO v_n, v_acreditado
  FROM public.event_cash_collections;

  IF v_n > 0 THEN
    RAISE EXCEPTION
      'HAY % cobro(s) en efectivo registrado(s) (acreditado al proveedor: %). Son la constancia de dinero real. Este rollback la destruiria. NO se revierte: corregir hacia adelante. Abortando.',
      v_n, v_acreditado;
  END IF;

  SELECT count(*) INTO v_planes FROM public.event_remaining_plan;
  RAISE NOTICE 'Cerrojo OK: 0 cobros registrados. Se borraran % plan(es) de quien cobra.', v_planes;
END
$cerrojo$;

DROP FUNCTION IF EXISTS public.admin_get_pending_cash_collections(INT);
DROP FUNCTION IF EXISTS public.admin_set_remaining_collector(UUID,TEXT,TEXT);
DROP FUNCTION IF EXISTS public.register_event_cash_collection(UUID,NUMERIC,TEXT,TEXT);

DROP TABLE IF EXISTS public.event_cash_collections;
DROP TABLE IF EXISTS public.event_remaining_plan;

DO $post$
DECLARE v_n int;
BEGIN
  IF to_regclass('public.event_cash_collections') IS NOT NULL
     OR to_regclass('public.event_remaining_plan') IS NOT NULL THEN
    RAISE EXCEPTION 'Rollback: alguna tabla sigue existiendo. Abortando.';
  END IF;

  SELECT count(*) INTO v_n
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public'
    AND p.proname IN ('register_event_cash_collection','admin_set_remaining_collector',
                      'admin_get_pending_cash_collections');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Rollback: quedan % funciones de sql/775. Abortando.', v_n;
  END IF;

  RAISE WARNING 'sql/775 REVERTIDO. Ya no se puede registrar el cobro en efectivo del resto. OJO: si quedan reservas con anticipo, su resto queda sin via de registro y seguiran apareciendo como a medio pagar.';
END
$post$;

COMMIT;
