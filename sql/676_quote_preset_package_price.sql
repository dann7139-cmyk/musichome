-- ============================================================================
-- 676 — Prellenar el precio del paquete al proveedor cuando cotiza
-- ============================================================================
-- Petición real (2026-09-22): "que elija un paquete de precio y por la
-- ubicación... el proveedor al cotizar suba por el traslado" — el precio del
-- paquete que ve el cliente debe aparecer YA PUESTO en el campo de precio del
-- proveedor (editable), no que lo tenga que volver a escribir. El traslado
-- sigue siendo un campo aparte (travel_cost, ya existente).
--
-- Columnas puramente informativas — NO alimentan ningún cálculo de precio ni
-- comisión (calculate_final_price sigue leyendo solo price_per_hour/travel_cost
-- reales que el proveedor confirma). Solo se usan para prellenar un input en
-- el cliente (QuoteDetailScreen), editable y sobreescribible.
-- ============================================================================

BEGIN;

ALTER TABLE public.quotes
  ADD COLUMN IF NOT EXISTS preset_package_price numeric(10,2),
  ADD COLUMN IF NOT EXISTS preset_package_name  text;

COMMENT ON COLUMN public.quotes.preset_package_price IS
  'Precio neto del paquete (service_packages) que el cliente eligió al pedir la cotización — solo para prellenar el campo de precio del proveedor, no afecta cálculos.';
COMMENT ON COLUMN public.quotes.preset_package_name IS
  'Nombre del paquete elegido, para mostrarlo como referencia al proveedor.';

COMMIT;
