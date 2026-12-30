-- F2.2B foundation: external agency enrollment, deliberately disabled until security parity is complete.
SELECT pg_advisory_xact_lock(1832,12);
INSERT INTO public.account_types(account_type_id,code,display_name,description,is_active,sort_order)
 VALUES('0199a000-0000-7000-8000-000000000004','EXTERNAL_STAKEHOLDER','External Stakeholder','Outside agency representative; enrollment only',false,90);
INSERT INTO public.security_roles(code,display_name,is_active)
 VALUES('STAKEHOLDER','Stakeholder',false);

CREATE TABLE public.external_stakeholder_enrollments (
 user_id uuid PRIMARY KEY,
 organization_id uuid NOT NULL,
 agency_name varchar(200) NOT NULL CHECK(length(btrim(agency_name)) BETWEEN 1 AND 200),
 enrolled_by_user_id uuid NOT NULL,
 reason varchar(500) NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 enrolled_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(organization_id,user_id) REFERENCES public.users(organization_id,user_id),
 FOREIGN KEY(organization_id,enrolled_by_user_id) REFERENCES public.users(organization_id,user_id),
 CHECK(user_id<>enrolled_by_user_id)
);
CREATE TRIGGER trg_stakeholder_enrollment_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.external_stakeholder_enrollments FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.external_stakeholder_enrollments
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.external_stakeholder_enrollments TO epms_rbac_function_owner;
GRANT INSERT(is_active,employment_status) ON public.users TO epms_rbac_function_owner;

-- Fail closed even if an existing generic account-management path is invoked.
CREATE FUNCTION public.epms_stakeholder_dormant_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_external constant uuid := '0199a000-0000-7000-8000-000000000004';
BEGIN
 IF TG_OP='UPDATE' AND (OLD.account_type_id=v_external OR NEW.account_type_id=v_external)
  AND OLD.account_type_id<>NEW.account_type_id THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Stakeholder account classification cannot be changed';
 END IF;
 IF NEW.account_type_id=v_external AND
  (NEW.is_active OR NEW.department_id IS NOT NULL OR NEW.employee_number IS NOT NULL
   OR NEW.job_title IS NOT NULL OR NEW.supervisor_user_id IS NOT NULL
   OR NEW.employment_status<>'NOT_RECORDED' OR NEW.employment_start_date IS NOT NULL
   OR NEW.employment_type IS NOT NULL
   OR NEW.owner_user_id IS NOT NULL OR NEW.backup_owner_user_id IS NOT NULL) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Stakeholder enrollment must remain dormant and separate';
 END IF;
 IF TG_OP='INSERT' AND NEW.account_type_id=v_external
  AND current_user<>'epms_rbac_function_owner' THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Protected stakeholder enrollment required';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_stakeholder_dormant BEFORE INSERT OR UPDATE ON public.users
 FOR EACH ROW EXECUTE FUNCTION public.epms_stakeholder_dormant_guard();
REVOKE ALL ON FUNCTION public.epms_stakeholder_dormant_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE FUNCTION public.epms_stakeholder_role_dormant_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF EXISTS(SELECT 1 FROM public.security_roles WHERE role_id=NEW.role_id AND code='STAKEHOLDER') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Stakeholder role not enabled';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_stakeholder_role_dormant BEFORE INSERT OR UPDATE OF role_id ON public.security_user_roles
 FOR EACH ROW EXECUTE FUNCTION public.epms_stakeholder_role_dormant_guard();
ALTER FUNCTION public.epms_stakeholder_role_dormant_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_stakeholder_role_dormant_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE FUNCTION public.epms_stakeholder_credentials_dormant_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF EXISTS(SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  WHERE u.user_id=NEW.user_id AND a.code='EXTERNAL_STAKEHOLDER') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Stakeholder credentials not enabled';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_stakeholder_credentials_dormant BEFORE INSERT OR UPDATE OF user_id ON public.user_credentials
 FOR EACH ROW EXECUTE FUNCTION public.epms_stakeholder_credentials_dormant_guard();
ALTER FUNCTION public.epms_stakeholder_credentials_dormant_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_stakeholder_credentials_dormant_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE FUNCTION public.epms_stakeholder_enroll(p_actor uuid,p_first text,p_last text,p_email text,
 p_agency text,p_reason text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_type uuid; v_user uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT u.organization_id INTO v_org FROM public.users u
 WHERE u.user_id=p_actor AND NOT u.security_restricted AND u.employment_status='ACTIVE'
 AND public.epms_employee_job_code(p_actor)='ORG_ADMIN'
 AND public.epms_employee_role_active(p_actor,'ORG_ADMIN');
 IF v_org IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Stakeholder enrollment denied';
 END IF;
 PERFORM public.epms_user_provisioning_authority(p_actor);
 IF p_first IS NULL OR length(btrim(p_first)) NOT BETWEEN 1 AND 100
  OR p_last IS NULL OR length(btrim(p_last)) NOT BETWEEN 1 AND 100
  OR p_email IS NULL OR length(btrim(p_email)) NOT BETWEEN 3 AND 320
  OR btrim(p_email) !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
  OR p_agency IS NULL OR length(btrim(p_agency)) NOT BETWEEN 1 AND 200
  OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid stakeholder enrollment';
 END IF;
 SELECT account_type_id INTO STRICT v_type FROM public.account_types WHERE code='EXTERNAL_STAKEHOLDER';
 INSERT INTO public.users(organization_id,account_type_id,first_name,last_name,email,is_active,employment_status,
  created_by_user_id,updated_by_user_id)
 VALUES(v_org,v_type,btrim(p_first),btrim(p_last),lower(btrim(p_email)),false,'NOT_RECORDED',p_actor,p_actor)
 RETURNING user_id INTO v_user;
 INSERT INTO public.external_stakeholder_enrollments(user_id,organization_id,agency_name,enrolled_by_user_id,reason)
 VALUES(v_user,v_org,btrim(p_agency),p_actor,btrim(p_reason));
 RETURN v_user;
END $$;
ALTER FUNCTION public.epms_stakeholder_enroll(uuid,text,text,text,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_stakeholder_enroll(uuid,text,text,text,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_stakeholder_enroll(uuid,text,text,text,text,text) TO epms_rbac_runtime;
