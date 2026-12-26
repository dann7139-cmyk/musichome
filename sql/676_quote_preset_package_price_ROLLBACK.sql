-- ROLLBACK de 676_quote_preset_package_price.sql

BEGIN;

ALTER TABLE public.quotes
  DROP COLUMN IF EXISTS preset_package_price,
  DROP COLUMN IF EXISTS preset_package_name;

COMMIT;
