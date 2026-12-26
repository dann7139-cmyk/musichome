-- sql/808 — "Conjunto Inquebrantable" estaba activo SIN país asignado.
--
-- Por qué importa: party_internal.process_party cruza el grupo con la tabla
-- de países para sacar la moneda y el total de la fiesta.
--   · En el primer cruce (LEFT JOIN) la moneda sale NULL, no coincide con la
--     de la respuesta y dispara `raise exception 'party_currency'`.
--   · En el total, el cruce es INNER JOIN y la fila se cae: si era el único
--     proveedor, `totals` queda NULL y la función se sale.
--
-- En ambos casos process_queue lo atrapa como simple advertencia: la fiesta
-- NUNCA se publica, el cliente NUNCA recibe su cotización, y el sistema lo
-- reintenta cada minuto sin que nadie se entere. Un grupo mal dado de alta
-- bastaba para dejar colgada una fiesta entera en silencio.

UPDATE public.groups
   SET country_id = '242451c7-baf5-43c8-b693-577368ad88c8'   -- México / MXN
 WHERE id = '339b3e74-4dd0-4a50-87c2-b4e1aeffefba'
   AND country_id IS NULL;
