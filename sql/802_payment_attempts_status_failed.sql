-- sql/802 — Admitir el estado 'failed' en payment_attempts.
--
-- sql/801 agrego last_error para no volver a perder el motivo de un cobro que
-- no se pudo crear, pero el CHECK solo permitia
-- creating/created/consumed/abandoned. Sin esto, el UPDATE que marca el fallo
-- revienta y, como la funcion no revisa ese error, se perderia en silencio
-- EXACTAMENTE igual que antes. Detectado al probarlo, no al leerlo.
--
-- 'abandoned' no sirve para esto: significa que el cliente se fue. 'failed' es
-- que el proveedor rechazo crear el cobro, que es otra cosa y es la que hay
-- que poder contar.

ALTER TABLE public.payment_attempts
  DROP CONSTRAINT IF EXISTS payment_attempts_status_check;

ALTER TABLE public.payment_attempts
  ADD CONSTRAINT payment_attempts_status_check
  CHECK (status = ANY (ARRAY['creating'::text, 'created'::text, 'consumed'::text, 'abandoned'::text, 'failed'::text]));
