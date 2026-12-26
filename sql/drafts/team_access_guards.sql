-- BORRADOR LOCAL. Revisar el esquema desplegado y las dependencias antes de autorizar.
-- Se requiere primero team_operations.sql y un único propietario verificado.
BEGIN;
DO $guard$
DECLARE
  signature text;
  proc_oid regprocedure;
  def text;
  guarded text;
  check_sql text;
BEGIN
  IF (SELECT count(*) FROM field_team.owner o JOIN public.profiles p ON p.id=o.uid WHERE p.role='admin') <> 1
    OR (SELECT count(*) FROM public.profiles WHERE role='admin') <> 1 THEN
    RAISE EXCEPTION 'verify_single_admin_owner';
  END IF;
  FOREACH signature IN ARRAY ARRAY[
    'public.admin_get_pending_deposit_proofs(integer)',
    'public.admin_get_deposit_bank_details()',
    'public.admin_get_pending_cash_collections(integer)',
    'public.admin_set_deposit_bank_details(text,text,text,text,numeric)',
    'public.admin_review_deposit_proof(uuid,text,numeric,text)',
    'public.admin_set_remaining_collector(uuid,text,text)',
    'public.register_event_cash_collection(uuid,numeric,text,text)'
  ] LOOP
    proc_oid:=signature::regprocedure;
    IF NOT EXISTS (SELECT FROM pg_proc p JOIN pg_language l ON l.oid=p.prolang
      WHERE p.oid=proc_oid AND l.lanname='plpgsql' AND p.prosecdef AND p.prorettype='jsonb'::regtype
      AND (SELECT count(*) FROM pg_proc x WHERE x.pronamespace=p.pronamespace AND x.proname=p.proname)=1)
    THEN RAISE EXCEPTION 'unexpected_security_contract %',signature; END IF;
    def:=pg_get_functiondef(proc_oid);
    IF position('field_team.is_owner()' IN def)>0 THEN RAISE EXCEPTION 'already_guarded %',signature; END IF;
    -- Conservar la ruta del proveedor para registrar su propio efectivo, con
    -- las validaciones originales del procedimiento. Solo se limita la ruta admin.
    check_sql:=CASE WHEN signature LIKE 'public.register_event_cash_collection(%'
      THEN 'IF EXISTS (SELECT FROM public.profiles WHERE id=auth.uid() AND role IN (''admin'',''admin_ops'')) AND NOT field_team.is_owner()'
      ELSE 'IF NOT field_team.is_owner()' END ||
      ' THEN RETURN jsonb_build_object(''ok'',false,''error'',''not_admin''); END IF;';
    guarded:=regexp_replace(def,'(?n)^BEGIN[[:blank:]]*$',E'BEGIN\n  '||check_sql);
    IF guarded=def THEN RAISE EXCEPTION 'unexpected_body %',signature; END IF;
    EXECUTE guarded;
  END LOOP;
END
$guard$;

-- La función solo comprueba el UUID autenticado. No expone la tabla de propietarios.
GRANT EXECUTE ON FUNCTION field_team.is_owner() TO authenticated;
ALTER POLICY dpp_admin_read ON public.deposit_payment_proofs TO authenticated USING (field_team.is_owner());
ALTER POLICY erp_admin_read ON public.event_remaining_plan TO authenticated USING (field_team.is_owner());
ALTER POLICY ecc_admin_read ON public.event_cash_collections TO authenticated USING (field_team.is_owner());
ALTER POLICY dp_admin_read ON storage.objects TO authenticated
  USING (bucket_id='deposit-proofs' AND field_team.is_owner());

-- Nadie adquiere permisos administrativos mediante los metadatos de registro,
-- una actualización de perfil o la activación de un código de trabajo.
CREATE FUNCTION field_team.guard_roles() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog AS $$
BEGIN
  IF TG_OP='INSERT' THEN
    IF NEW.role IN ('admin','admin_ops') OR NEW.admin_can_manage_payouts IS TRUE OR NEW.admin_country_scope IS NOT NULL
      THEN RAISE EXCEPTION 'privileged_profile_requires_review'; END IF;
  ELSIF (NEW.role IS DISTINCT FROM OLD.role AND
          (NEW.role IN ('admin','admin_ops') OR OLD.role IN ('admin','admin_ops')))
     OR NEW.admin_country_scope IS DISTINCT FROM OLD.admin_country_scope
     OR NEW.admin_can_manage_payouts IS DISTINCT FROM OLD.admin_can_manage_payouts
     OR NEW.id IS DISTINCT FROM OLD.id THEN
    RAISE EXCEPTION 'privileged_profile_requires_review';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION field_team.guard_roles() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER team_guard_roles BEFORE INSERT OR UPDATE ON public.profiles
FOR EACH ROW EXECUTE FUNCTION field_team.guard_roles();
COMMIT;
