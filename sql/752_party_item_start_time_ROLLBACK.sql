-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK de sql/752 — hora de inicio por servicio
-- ═══════════════════════════════════════════════════════════════════════════
-- NO SE EJECUTA SALVO EMERGENCIA DELIBERADA.
--
-- COMO SE REVIERTE, Y POR QUE ASI
--   Las dos funciones vuelven a su version anterior **volviendo a ejecutar
--   sql/748_party_proposal_persist.sql tal cual**. Esa migracion es idempotente
--   (`CREATE OR REPLACE` + `ADD COLUMN IF NOT EXISTS`), asi que reaplicarla
--   deja exactamente las funciones de antes de sql/752 y no toca nada mas.
--
--   No se duplican aqui los 900 renglones de sql/748: dos copias del mismo
--   cuerpo divergen en cuanto alguien corrija una sola, y entonces el rollback
--   restauraria una version que nunca existio. La fuente de verdad es sql/748.
--
--   PASO 1.  Ejecutar sql/748_party_proposal_persist.sql completo.
--   PASO 2.  Ejecutar la comprobacion de abajo.
--
-- QUE **NO** SE DESHACE, A PROPOSITO
--   · **NO se elimina la columna `start_time`.** Guarda la hora que el cliente
--     eligio para cada servicio: es un dato suyo, y un DROP COLUMN lo
--     perderia para siempre. La columna es nullable y, con las funciones de
--     sql/748 instaladas, simplemente deja de leerse y de escribirse — no
--     molesta a nadie. Quitarla es una decision aparte y deliberada, nunca
--     parte de un rollback.
--   · NO se borra ninguna fila de party_proposals ni de party_proposal_items.
--   · NO se toca ninguna cotizacion, reserva, pago, notificacion ni
--     temporizador: sql/752 nunca los toco.
--
-- CONSECUENCIA DE REVERTIR
--   La app deja de poder guardar y leer la hora por servicio. Las horas ya
--   guardadas se quedan en la columna, invisibles, y vuelven a aparecer si
--   algun dia se reaplica sql/752. Si la pantalla nueva ya esta publicada,
--   mandara `start_time` y la version vieja de la RPC lo **ignorara** sin
--   error (jsonb admite claves que la funcion no lee), asi que no se rompe
--   nada: simplemente no se guarda la hora.
-- ═══════════════════════════════════════════════════════════════════════════

-- ── COMPROBACION POSTERIOR (ejecutar DESPUES de reaplicar sql/748) ────────
-- Todo debe salir como dice la columna `esperado`.
SELECT 'funciones sin start_time'          AS comprobacion,
       (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
          WHERE n.nspname = 'public'
            AND p.proname IN ('client_save_party_proposal','client_get_party_proposal')
            AND p.prosrc ~ 'start_time')::text AS valor,
       '0' AS esperado
UNION ALL
SELECT 'las 2 funciones existen',
       (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
          WHERE n.nspname = 'public'
            AND p.proname IN ('client_save_party_proposal','client_get_party_proposal'))::text,
       '2'
UNION ALL
SELECT 'la columna start_time SIGUE ahi (no se borra)',
       (SELECT count(*) FROM information_schema.columns
          WHERE table_schema = 'public' AND table_name = 'party_proposal_items'
            AND column_name = 'start_time')::text,
       '1'
UNION ALL
SELECT 'horas guardadas que se conservan',
       (SELECT count(*) FROM public.party_proposal_items WHERE start_time IS NOT NULL)::text,
       'las que hubiera (no debe bajar)'
UNION ALL
SELECT 'servicios totales (no debe cambiar)',
       (SELECT count(*) FROM public.party_proposal_items)::text,
       'igual que antes del rollback'
UNION ALL
SELECT 'anon puede ejecutar las RPC',
       (SELECT coalesce(bool_or(has_function_privilege('anon', p.oid, 'EXECUTE')), false)
          FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
          WHERE n.nspname = 'public'
            AND p.proname IN ('client_save_party_proposal','client_get_party_proposal'))::text,
       'false';
