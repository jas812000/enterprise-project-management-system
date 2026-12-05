-- B3.4c: close role-update bypasses and incompatible PM grants without opening appointments.
SELECT pg_advisory_xact_lock(1832,12);
CREATE FUNCTION public.epms_project_guard_management_roles() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_code text; v_old_code text;
BEGIN
 SELECT code INTO v_code FROM public.security_roles WHERE role_id=NEW.role_id;
 IF TG_OP='UPDATE' THEN
  SELECT code INTO v_old_code FROM public.security_roles WHERE role_id=OLD.role_id;
  IF v_code='PROJECT_ASSURANCE_DELIVERY_MANAGER' OR v_old_code='PROJECT_ASSURANCE_DELIVERY_MANAGER' THEN
   -- Only revocation of an unchanged PAD assignment is allowed before B5.
   IF v_code IS DISTINCT FROM v_old_code OR NEW.user_id IS DISTINCT FROM OLD.user_id
    OR NEW.valid_from IS DISTINCT FROM OLD.valid_from OR NEW.valid_until IS DISTINCT FROM OLD.valid_until
    OR NEW.granted_by_user_id IS DISTINCT FROM OLD.granted_by_user_id
    OR NEW.assignment_id IS DISTINCT FROM OLD.assignment_id
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.revoked_at IS NOT NULL OR NEW.revoked_at IS NULL THEN
    RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='PAD role changes require protected appointment operations';
   END IF;
   RETURN NEW;
  END IF;
 END IF;
 IF v_code='PROJECT_MANAGER' AND NEW.revoked_at IS NULL THEN
  -- Existing protected writers take this lock before modifying role rows.
  PERFORM pg_advisory_xact_lock(1832,12);
  IF EXISTS (SELECT 1 FROM public.project_management_assignments m
    WHERE m.user_id=NEW.user_id AND m.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
     AND m.ended_at IS NULL)
   OR EXISTS (SELECT 1 FROM public.security_user_roles ur JOIN public.security_roles r USING(role_id)
    WHERE ur.user_id=NEW.user_id AND r.code='PROJECT_ASSURANCE_DELIVERY_MANAGER' AND ur.revoked_at IS NULL) THEN
   RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='Project Manager assignment conflicts with PAD management';
  END IF;
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_guard_management_roles()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_project_management_role_compatibility BEFORE INSERT OR UPDATE
 ON public.security_user_roles FOR EACH ROW EXECUTE FUNCTION public.epms_project_guard_management_roles();
ALTER FUNCTION public.epms_project_guard_management_roles() OWNER TO epms_rbac_function_owner;
-- V50 insert guard and V48 closed appointment guard remain enabled.
-- V53 continues checking current eligibility, role, appointment, and PM incompatibility.
