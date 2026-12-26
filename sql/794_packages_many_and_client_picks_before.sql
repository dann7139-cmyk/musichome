-- sql/794 — Paquetes: los que quiera el proveedor, y el cliente elige los
-- suyos ANTES de pedir la cotización (puede elegir varios y se suman).
--
-- Decisión 2026-12-22/23, después de probarlo en pantalla:
--
--   1. El flujo bueno es: el cliente ve los paquetes en el perfil del proveedor
--      (o al armar su fiesta), elige el que quiere — o VARIOS — y pide la
--      cotización. Al proveedor le llega lo que el cliente eligió y él solo le
--      suma el recargo por la distancia, porque ya vio el mapa. El cliente
--      recibe el precio con ese recargo adentro y decide.
--
--      Se intentó lo contrario (el proveedor manda sus paquetes y el cliente
--      elige después, sql/792) y se desechó: el cliente YA eligió antes, así
--      que esa pantalla sobraba. La función client_pick_quote_package queda
--      neutralizada — responde 'deprecated' — en vez de borrarla, para que
--      ninguna versión vieja de la app pueda reescribir precios con ella.
--
--   2. Tres paquetes era un tope inventado. El CHECK solo admitía
--      package_1/2/3/express; ahora admite package_1 … package_99 (y express),
--      así el proveedor pone los que necesite. El regex sigue rechazando
--      cualquier otra cosa, para que no entre basura.
--
--   3. quotes.package_options cambia de sentido: ya no son "las opciones que
--      manda el proveedor" sino "los paquetes que el cliente eligió", con su
--      precio. Varios => el precio base de la cotización es la suma.
--
-- Nada de esto mueve dinero por sí solo: la comisión se sigue calculando sobre
-- base + recargo con calculate_final_price, igual que siempre.

BEGIN;

-- 1. Tantos paquetes como quiera el proveedor.
ALTER TABLE public.service_packages DROP CONSTRAINT service_packages_slot_check;
ALTER TABLE public.service_packages ADD CONSTRAINT service_packages_slot_check
  CHECK (slot = 'express' OR slot ~ '^package_[1-9][0-9]?$');

-- 2. La columna ahora guarda la eleccion del cliente.
COMMENT ON COLUMN public.quotes.package_options IS
 'Paquetes que el CLIENTE eligio al pedir la cotizacion: [{"slot","name","price"}]. Puede traer varios y el precio base es su suma. NULL = cotizacion sin paquetes (musica y demas). sql/794.';

-- 3. La RPC de "elegir despues" queda inerte.
CREATE OR REPLACE FUNCTION public.client_pick_quote_package(p_quote_id uuid, p_slot text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
BEGIN
  RETURN jsonb_build_object('ok', false, 'error', 'deprecated',
    'detalle', 'El cliente elige sus paquetes al pedir la cotizacion, no despues.');
END $$;

COMMIT;
