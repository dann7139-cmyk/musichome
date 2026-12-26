-- ═══════════════════════════════════════════════════════════════════════════
-- BORRADOR — Alternativa A: endurecer en el sitio las primitivas de llegada
--            y liberación de pago, sin depender de que los usuarios
--            actualicen la app desde la tienda.
-- ═══════════════════════════════════════════════════════════════════════════
--
-- ⛔ BORRADOR. NO EJECUTAR. NO APLICADO. NO INCORPORADO AL PLAN DE COMMITS.
--    Redactado para revisión humana. Ninguna línea de este archivo se ha
--    ejecutado contra ninguna base de datos.
--
-- ── QUÉ PROBLEMA CIERRA ────────────────────────────────────────────────────
-- `release_half_on_arrival` y `release_group_earnings_atomic` no comprueban
-- NADA sobre quién las llama. Sus guardas son de GPS autoatestiguado y de
-- ESTADO. Ambas están otorgadas a `authenticated` (sql/205a, 225, 226, 227,
-- 229a, 231…). Cadena abusiva: un usuario autenticado marca llegada sobre una
-- reserva ajena y a continuación libera ese pago.
--
-- `sql/700` cierra esto revocando las primitivas, pero NO SE PUEDE APLICAR:
-- la app publicada las llama directamente y el proyecto no tiene OTA
-- (`expo-updates` ausente, `app.json` sin bloque `updates`), así que un build
-- distribuido conserva su bundle hasta que el usuario reinstale.
--
-- Este borrador toma el camino que `sql/742` ya demostró con
-- `validate_start_code`: **endurecer la primitiva en su sitio**. La app
-- instalada la llama como dueño legítimo y sigue funcionando; un atacante con
-- un `reservation_id` ajeno queda bloqueado. No hace falta esperar a la tienda
-- y `sql/700` deja de estar en el camino crítico del lanzamiento.
--
-- ── POR QUÉ RENOMBRAR Y NO «CREATE OR REPLACE» ─────────────────────────────
-- Añadir una comprobación con CREATE OR REPLACE obliga a reescribir el cuerpo
-- COMPLETO de las dos funciones: ~220 líneas de lógica financiera (umbral GPS
-- de 250 m, distancia, moneda USD frente a MXN, asientos en
-- `wallet_transactions`, `financial_audit_logs`, notificaciones). Retranscribir
-- código de dinero es un riesgo que no compensa.
--
-- Este borrador NO TOCA una sola línea de esa lógica:
--   1. Renombra cada primitiva a `*_core` (el cuerpo viaja intacto).
--   2. Crea en su lugar una función con la MISMA firma que solo autoriza y
--      delega.
--   3. Retira el acceso directo al `*_core`.
-- Todos los llamadores existentes siguen escribiendo el mismo nombre con los
-- mismos argumentos y no se enteran del cambio.
--
-- ── DEPENDENCIAS ───────────────────────────────────────────────────────────
--   · sql/699 aplicado → aporta `reservation_group_if_owner(UUID)`, la única
--     condición de propiedad compartida de la Etapa 2.5.
--   · sql/467 aplicado → define `release_half_on_arrival(UUID, FLOAT8, FLOAT8)`.
--   · sql/529 aplicado → define `release_group_earnings_atomic(UUID, UUID)`.
--   · sql/424 aplicado → eliminó la sobrecarga de 1 argumento de
--     `release_half_on_arrival`; si no estuviera aplicado existiría una
--     segunda puerta que este borrador NO cubre.
--   · Tabla `profiles` con columna `role` y valores 'admin' / 'admin_ops'.
--
-- ⚠️  NO VERIFICADO: no se ha consultado la base, así que no está confirmado
--     que esas migraciones estén aplicadas ni que las firmas vivas coincidan
--     exactamente con las de los archivos. Debe comprobarse antes de aplicar.
--
-- ── QUÉ NO CAMBIA ──────────────────────────────────────────────────────────
-- Ninguna regla económica. No toca porcentajes, importes, el momento del
-- payout, wallets, comisiones, Stripe/Conekta, el umbral GPS de 250 m, las
-- reglas de llegada ni los estados financieros. Solo añade **quién puede
-- pedirlo**.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

-- ───────────────────────────────────────────────────────────────────────────
-- 0. Predicado de autorización, compartido por las dos puertas
-- ───────────────────────────────────────────────────────────────────────────
-- Devuelve TRUE si el llamante puede operar sobre esa reserva:
--
--   a) `auth.uid()` IS NULL  → no hay JWT. Es `postgres`, `service_role` o un
--      proceso por lotes/cron. Se permite. Es IMPRESCINDIBLE: los lotes de
--      sql/205a:371, 205d:46, 210:56, 236:106, 237:62 y 451:196/212 llaman a
--      `release_group_earnings_atomic(..., NULL)` sin sesión. Bloquearlos
--      rompería la liberación automática.
--      Esta rama NO es una vía de ataque porque el paso 3 retira `PUBLIC` y
--      `anon`: para llegar aquí sin JWT hay que ser `service_role` o dueño de
--      la base. Es el mismo razonamiento de sql/703.
--
--   b) dueño del grupo de la reserva → el proveedor, caso normal.
--
--   c) 'admin' o 'admin_ops' → el admin libera pagos legítimamente:
--      `admin_verify_arrival_and_release` (sql/628) llama a
--      `release_group_earnings_atomic(p_reservation_id, v_admin_id)` con su
--      propio uid, que NO es el dueño del grupo. Sin esta rama se rompería la
--      cola de pagos del panel de administración, invocada desde
--      `src/screens/admin/DashboardScreen.tsx:483`.
--      'admin_ops' se incluye porque existe como rol en 59 archivos SQL.
--      ⚠️  DECISIÓN ABIERTA: si se quiere que `admin_ops` NO pueda liberar
--      pagos, basta quitarlo de la lista de esta función.
-- ───────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.payout_caller_allowed(p_reservation_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    auth.uid() IS NULL
    OR public.reservation_group_if_owner(p_reservation_id) IS NOT NULL
    OR EXISTS (
         SELECT 1 FROM profiles
         WHERE id = auth.uid()
           AND role IN ('admin', 'admin_ops')
       );
$$;

COMMENT ON FUNCTION public.payout_caller_allowed(UUID) IS
  'BORRADOR. Predicado de autorizacion de las puertas de llegada y payout: sin JWT (cron/service_role), dueno del grupo de la reserva, o admin/admin_ops. No comprueba estado ni dinero: eso vive en las primitivas.';

REVOKE EXECUTE ON FUNCTION public.payout_caller_allowed(UUID) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public.payout_caller_allowed(UUID) TO authenticated, service_role;


-- ───────────────────────────────────────────────────────────────────────────
-- 1. release_half_on_arrival — marca la llegada. NO libera dinero.
-- ───────────────────────────────────────────────────────────────────────────
-- Confirmado en sql/467: devuelve `released: false` y su propio comentario dice
-- «dinero se libera al FINALIZAR (modelo 2026-07-11)». Lo que hace es escribir
-- `group_arrived_at`, que es precisamente la guarda que después consulta
-- `release_group_earnings_atomic`. Por eso es el primer eslabón de la cadena.
--
-- Llamadores en SQL: solo los envoltorios de sql/699:143 y sql/742:678.
-- El admin NO pasa por aquí: `admin_verify_arrival_and_release` escribe
-- `arrival_verified = true` con un UPDATE directo. La rama (c) del predicado
-- se conserva igualmente por prudencia, porque no puedo demostrar que no
-- exista ninguna otra ruta administrativa.
-- ───────────────────────────────────────────────────────────────────────────
ALTER FUNCTION public.release_half_on_arrival(UUID, DOUBLE PRECISION, DOUBLE PRECISION)
  RENAME TO release_half_on_arrival_core;

CREATE OR REPLACE FUNCTION public.release_half_on_arrival(
  p_reservation_id UUID,
  p_lat            DOUBLE PRECISION DEFAULT NULL,
  p_lng            DOUBLE PRECISION DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.payout_caller_allowed(p_reservation_id) THEN
    -- Misma forma de error que el resto de la función: JSONB, no excepción,
    -- para no cambiar el contrato con la app instalada.
    RETURN jsonb_build_object('ok', false, 'error', 'not_authorized');
  END IF;

  RETURN public.release_half_on_arrival_core(p_reservation_id, p_lat, p_lng);
END;
$$;

COMMENT ON FUNCTION public.release_half_on_arrival(UUID, DOUBLE PRECISION, DOUBLE PRECISION) IS
  'BORRADOR. Puerta de autorizacion de la llegada. Firma identica a la original; delega en release_half_on_arrival_core sin cambiar ninguna de sus guardas (umbral 250 m, gps_required, too_far, auditoria, avisos).';

REVOKE EXECUTE ON FUNCTION public.release_half_on_arrival_core(UUID, DOUBLE PRECISION, DOUBLE PRECISION)
  FROM PUBLIC, anon, authenticated;
GRANT  EXECUTE ON FUNCTION public.release_half_on_arrival_core(UUID, DOUBLE PRECISION, DOUBLE PRECISION)
  TO postgres, service_role;

REVOKE EXECUTE ON FUNCTION public.release_half_on_arrival(UUID, DOUBLE PRECISION, DOUBLE PRECISION)
  FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public.release_half_on_arrival(UUID, DOUBLE PRECISION, DOUBLE PRECISION)
  TO authenticated, service_role;


-- ───────────────────────────────────────────────────────────────────────────
-- 2. release_group_earnings_atomic — mueve el dinero al wallet del grupo.
-- ───────────────────────────────────────────────────────────────────────────
-- `p_released_by` NO es un parámetro de autorización: es ATRIBUCIÓN. En
-- sql/529 solo se usa para (1) resolver `v_actor_role` desde `profiles`,
-- (2) escribir `reservations.released_by` y (3) el actor de
-- `financial_audit_logs`. Nadie lo valida contra `auth.uid()`.
--
-- Este borrador lo CONSERVA TAL CUAL, deliberadamente:
--   · Los lotes/cron pasan NULL y la auditoría queda sin actor, que es el
--     comportamiento actual y el correcto para un proceso automático.
--   · El admin pasa su propio uid (sql/628) y la auditoría registra al admin.
--   · Forzar `p_released_by := auth.uid()` ROMPERÍA la atribución de los lotes
--     y podría sobrescribir la del admin. No se hace.
--
-- Llamadores en SQL: 205a:338, 205a:371, 205c:188, 205d:46, 210:56, 225:363,
-- 226:406, 227:417, 229a:322, 231:296, 236:106, 237:62, 451:196, 451:212,
-- más los envoltorios de sql/699. La app NO la llama directamente (verificado:
-- ninguna `.rpc(` en `src/`), pero la app PUBLICADA sí, según la cabecera de
-- sql/700.
-- ───────────────────────────────────────────────────────────────────────────
ALTER FUNCTION public.release_group_earnings_atomic(UUID, UUID)
  RENAME TO release_group_earnings_atomic_core;

CREATE OR REPLACE FUNCTION public.release_group_earnings_atomic(
  p_reservation_id UUID,
  p_released_by    UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.payout_caller_allowed(p_reservation_id) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_authorized');
  END IF;

  -- p_released_by se pasa SIN TOCAR: es atribución, no autorización.
  RETURN public.release_group_earnings_atomic_core(p_reservation_id, p_released_by);
END;
$$;

COMMENT ON FUNCTION public.release_group_earnings_atomic(UUID, UUID) IS
  'BORRADOR. Puerta de autorizacion de la liberacion de pago. Firma identica (incluido el DEFAULT NULL, que mantiene vivas las llamadas de 1 argumento). Delega en release_group_earnings_atomic_core sin cambiar ninguna guarda de estado ni calculo de dinero. p_released_by se reenvia intacto.';

REVOKE EXECUTE ON FUNCTION public.release_group_earnings_atomic_core(UUID, UUID)
  FROM PUBLIC, anon, authenticated;
GRANT  EXECUTE ON FUNCTION public.release_group_earnings_atomic_core(UUID, UUID)
  TO postgres, service_role;

REVOKE EXECUTE ON FUNCTION public.release_group_earnings_atomic(UUID, UUID)
  FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public.release_group_earnings_atomic(UUID, UUID)
  TO authenticated, service_role;

COMMIT;


-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK RAZONADO  (ejecutar por separado; tampoco ejecutado nunca)
-- ═══════════════════════════════════════════════════════════════════════════
-- Deshace exactamente lo que añade: elimina las dos puertas, devuelve a cada
-- primitiva su nombre original y restituye los permisos previos.
--
-- ── LÍMITES Y RIESGOS DEL ROLLBACK ─────────────────────────────────────────
-- 1. REABRE EL AGUJERO. Al terminar, `release_half_on_arrival` y
--    `release_group_earnings_atomic` vuelven a ser ejecutables por cualquier
--    `authenticated` sin comprobación de identidad. Es una vuelta deliberada
--    al estado vulnerable; solo tiene sentido si la puerta rompe algo peor.
-- 2. NO RESTAURA LA ACL LITERAL ANTERIOR. Las primitivas tenían permisos
--    acumulados por sql/205a, 225, 226, 227, 229a, 231 y siguientes, y en el
--    caso de `validate_start_code` sql/703 documentó que había un `=X/postgres`
--    (EXECUTE para PUBLIC) heredado. Este rollback otorga a
--    `authenticated, service_role`, que es la intención documentada de esas
--    migraciones, pero NO reconstruye `PUBLIC` si lo hubiera. Si algún
--    llamador dependía de PUBLIC, seguiría fallando. Se considera deseable.
-- 3. NO ES ATÓMICO FRENTE A LLAMADAS EN CURSO. Entre el DROP de la puerta y
--    el RENAME de vuelta existe una ventana en la que el nombre no resuelve.
--    Va en una transacción, así que la ventana es la del bloqueo, pero una
--    liberación concurrente puede esperar o fallar.
-- 4. NO DESHACE EFECTOS DE DATOS, porque la migración no produce ninguno:
--    no escribe en reservations, wallets, wallet_transactions ni
--    financial_audit_logs.
-- 5. `payout_caller_allowed` se elimina. Si alguna otra cosa llegara a
--    usarla, se rompería. Hoy solo la usan las dos puertas de este archivo.
--
-- BEGIN;
--
-- DROP FUNCTION IF EXISTS public.release_half_on_arrival(UUID, DOUBLE PRECISION, DOUBLE PRECISION);
-- ALTER FUNCTION public.release_half_on_arrival_core(UUID, DOUBLE PRECISION, DOUBLE PRECISION)
--   RENAME TO release_half_on_arrival;
-- GRANT EXECUTE ON FUNCTION public.release_half_on_arrival(UUID, DOUBLE PRECISION, DOUBLE PRECISION)
--   TO authenticated, service_role;
--
-- DROP FUNCTION IF EXISTS public.release_group_earnings_atomic(UUID, UUID);
-- ALTER FUNCTION public.release_group_earnings_atomic_core(UUID, UUID)
--   RENAME TO release_group_earnings_atomic;
-- GRANT EXECUTE ON FUNCTION public.release_group_earnings_atomic(UUID, UUID)
--   TO authenticated, service_role;
--
-- DROP FUNCTION IF EXISTS public.payout_caller_allowed(UUID);
--
-- COMMIT;
-- ═══════════════════════════════════════════════════════════════════════════


-- ═══════════════════════════════════════════════════════════════════════════
-- PRUEBAS QUE HABRÍA QUE ESCRIBIR ANTES DE APLICAR (no incluidas aquí)
-- ═══════════════════════════════════════════════════════════════════════════
--  T1  dueño del grupo marca llegada                        → ok
--  T2  otro usuario autenticado, reserva ajena              → not_authorized
--  T3  admin libera pago                                    → ok, released_by = admin
--  T4  admin_ops libera pago                                → ok (o not_authorized, según D)
--  T5  lote sin sesión (auth.uid() NULL), p_released_by NULL → ok, atribución NULL
--  T6  anon intenta cualquiera de las dos                   → sin permiso
--  T7  llamada de 1 argumento a release_group_earnings_atomic → sigue resolviendo
--  T8  idempotencia: segunda llegada → already_arrived; segundo release → already_released
--  T9  las guardas de estado siguen vivas: payout_blocked, payment_not_confirmed,
--      open_dispute_blocks_release, no_arrival_verification
-- T10  umbral GPS: gps_required y too_far siguen devolviendo lo mismo
-- T11  has_function_privilege sobre los cuatro objetos, midiendo permiso
--      EFECTIVO y no la ACL literal (lección de sql/703)
-- ═══════════════════════════════════════════════════════════════════════════
