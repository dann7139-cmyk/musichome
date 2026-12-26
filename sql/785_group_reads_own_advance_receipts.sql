-- sql/785 — el grupo no podía ver el comprobante de SU propio anticipo/pago
--
-- admin_register_group_payment (ya existe) sube el comprobante a
-- refund-receipts bajo `{group_id}/advance_...` o `{group_id}/final_...`
-- (FinancialScreen.tsx:834,901). La única política de lectura de ese bucket
-- aparte de admin es rr_client_read, que compara el PRIMER segmento de la
-- ruta contra auth.uid() — eso sirve para los comprobantes de REEMBOLSO AL
-- CLIENTE (carpeta = uid del cliente), pero la carpeta aquí es group_id, no
-- el uid del dueño del grupo: nunca coinciden, así que el grupo nunca podía
-- abrir su propio comprobante. Política nueva, scopeada solo a esa carpeta —
-- no toca rr_client_read ni rr_admin_all.

BEGIN;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM storage.buckets WHERE id = 'refund-receipts') THEN
    RAISE EXCEPTION 'Precondicion: no existe el bucket refund-receipts. Abortando.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_policies
     WHERE schemaname = 'storage' AND tablename = 'objects' AND policyname = 'rr_group_owner_read'
  ) THEN
    RAISE EXCEPTION 'Precondicion: la politica rr_group_owner_read ya existe. Abortando.';
  END IF;
END $$;

-- OJO con `name` sin calificar: dentro del subquery, Postgres lo resuelve a
-- groups.name (el nombre del grupo), NO a la ruta del archivo — groups
-- tambien tiene esa columna y gana la de adentro. La politica quedaba
-- siempre en falso y Storage respondia "Object not found" en vez de "sin
-- permiso". Tiene que ser objects.name, calificado.
CREATE POLICY rr_group_owner_read ON storage.objects FOR SELECT TO public
  USING (
    bucket_id = 'refund-receipts'
    AND EXISTS (
      SELECT 1 FROM public.groups g
       WHERE g.id::text = (storage.foldername(objects.name))[1]
         AND g.owner_id = auth.uid()
    )
  );

COMMIT;
