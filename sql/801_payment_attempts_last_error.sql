-- sql/801 — Guardar POR QUE falló un intento de cobro.
--
-- Al revisar "pagar a meses no jala" (2026-12-26) resultó que el unico intento
-- registrado en toda la base se quedo en status='creating' con
-- provider_order_id NULL: Stripe nunca devolvio un PaymentIntent y el motivo se
-- perdio, porque la funcion solo lo escribia en consola. Sin eso no se puede
-- saber si fue la cuenta, el plazo, el monto o la tarjeta.

ALTER TABLE public.payment_attempts
  ADD COLUMN IF NOT EXISTS last_error text,
  ADD COLUMN IF NOT EXISTS failed_at timestamptz;

COMMENT ON COLUMN public.payment_attempts.last_error IS
 'Mensaje exacto del proveedor cuando el intento no pudo crearse. sql/801.';
COMMENT ON COLUMN public.payment_attempts.failed_at IS
 'Cuando se marco como fallido. sql/801.';
