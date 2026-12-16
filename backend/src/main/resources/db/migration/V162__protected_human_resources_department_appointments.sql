-- Departmental HR appointments are the authoritative source of HR access.
-- Existing RBAC grants are retained as internal projections; ordinary role commands cannot grant them.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.employee_hr_departments (
 organization_id uuid PRIMARY KEY REFERENCES public.organizations(organization_id),
 department_id uuid NOT NULL UNIQUE,
 FOREIGN KEY(organization_id,department_id) REFERENCES public.departments(organization_id,department_id),
 UNIQUE(organization_id,department_id)
);
CREATE TABLE public.employee_hr_positions (
 user_id uuid PRIMARY KEY REFERENCES public.users(user_id), organization_id uuid NOT NULL,
 department_id uuid NOT NULL, position_code text NOT NULL CHECK(position_code IN ('HR_GENERALIST','HR_MANAGER')),
 assignment_id uuid NOT NULL UNIQUE REFERENCES public.security_user_roles(assignment_id),
 FOREIGN KEY(organization_id,department_id) REFERENCES public.employee_hr_departments(organization_id,department_id)
);
CREATE TABLE public.employee_hr_position_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), actor_user_id uuid NOT NULL, target_user_id uuid NOT NULL,
 previous_department_id uuid, department_id uuid, previous_position text, position_code text,
 outcome text NOT NULL CHECK(outcome IN ('GRANTED','DENIED','INVALID','CONFLICT','MIGRATED')),
 reason text, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_hr_position_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.employee_hr_position_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_hr_department_identity_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.employee_hr_departments FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.employee_hr_departments,public.employee_hr_positions,public.employee_hr_position_history
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.employee_hr_departments TO epms_rbac_function_owner;
GRANT SELECT,INSERT,UPDATE,DELETE ON public.employee_hr_positions TO epms_rbac_function_owner;
GRANT INSERT ON public.employee_hr_position_history TO epms_rbac_function_owner;
-- Department identity is registered explicitly, never inferred dynamically from a display name or job title.
CREATE FUNCTION public.epms_employee_hr_department(p_org uuid,p_actor uuid) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_department uuid;
BEGIN
 SELECT department_id INTO v_department FROM public.employee_hr_departments WHERE organization_id=p_org;
 IF v_department IS NULL THEN
  SELECT department_id INTO v_department FROM public.departments
   WHERE organization_id=p_org AND lower(name)='human resources' AND is_active AND NOT is_archived;
  IF v_department IS NULL THEN
   INSERT INTO public.departments(organization_id,name,created_by_user_id,updated_by_user_id)
    VALUES(p_org,'Human Resources',p_actor,p_actor) RETURNING department_id INTO v_department;
  END IF;
  INSERT INTO public.employee_hr_departments(organization_id,department_id) VALUES(p_org,v_department);
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.departments WHERE department_id=v_department AND is_active AND NOT is_archived) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Registered Human Resources department is unavailable';
 END IF;
 RETURN v_department;
END $$;
ALTER FUNCTION public.epms_employee_hr_department(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_hr_department(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_hr_department(uuid,uuid) TO CURRENT_USER;
-- Convert only explicitly authorized current legacy grants. No manager privileges are inferred.
-- Retain the prior department and source grant actor in migration history.
DO $$
DECLARE r record; v_department uuid;
BEGIN
 FOR r IN SELECT a.assignment_id,a.user_id,a.granted_by_user_id,u.organization_id,u.department_id,u.is_active,
   u.is_archived,u.employment_status,a.valid_from,a.valid_until
   FROM public.security_user_roles a JOIN public.security_roles s USING(role_id)
   JOIN public.users u USING(user_id) WHERE s.code='HUMAN_RESOURCES' AND a.revoked_at IS NULL
   ORDER BY a.user_id LOOP
  IF r.granted_by_user_id IS NULL OR NOT r.is_active OR r.is_archived OR r.employment_status<>'ACTIVE'
   OR r.valid_from>clock_timestamp() OR r.valid_until IS NOT NULL
   OR EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles sr USING(role_id)
    WHERE a.user_id=r.user_id AND a.revoked_at IS NULL AND sr.code NOT IN ('MEMBER','HUMAN_RESOURCES'))
   OR EXISTS(SELECT 1 FROM public.team_memberships tm WHERE tm.user_id=r.user_id AND tm.left_at IS NULL) THEN
   RAISE EXCEPTION 'Legacy HR grant requires administrative reconciliation before departmental migration';
  END IF;
  v_department:=public.epms_employee_hr_department(r.organization_id,r.granted_by_user_id);
  INSERT INTO public.employee_hr_positions(user_id,organization_id,department_id,position_code,assignment_id)
   VALUES(r.user_id,r.organization_id,v_department,'HR_GENERALIST',r.assignment_id);
  UPDATE public.users SET department_id=v_department,version=version+1,updated_at=clock_timestamp()
   WHERE user_id=r.user_id;
  INSERT INTO public.employee_hr_position_history(actor_user_id,target_user_id,previous_department_id,department_id,
   position_code,outcome,reason) VALUES(r.granted_by_user_id,r.user_id,r.department_id,v_department,
   'HR_GENERALIST','MIGRATED','Migration of authorized HR grant; actor identifies original granting official');
 END LOOP;
END $$;
CREATE FUNCTION public.epms_employee_hr_department_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF TG_OP='INSERT' OR NEW.department_id IS DISTINCT FROM OLD.department_id THEN
  PERFORM pg_advisory_xact_lock(1832,12);
  IF EXISTS(SELECT 1 FROM public.employee_hr_departments d WHERE d.department_id=NEW.department_id)
   AND NOT EXISTS(SELECT 1 FROM public.employee_hr_positions p WHERE p.user_id=NEW.user_id
       AND p.department_id=NEW.department_id AND p.organization_id=NEW.organization_id) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Human Resources assignment requires protected departmental appointment';
  END IF;
  IF EXISTS(SELECT 1 FROM public.employee_hr_positions p WHERE p.user_id=NEW.user_id
      AND p.department_id IS DISTINCT FROM NEW.department_id) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Remove Human Resources appointment through the protected operation first';
  END IF;
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_employee_hr_department_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_hr_department_guard() FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_employee_hr_department_guard BEFORE INSERT OR UPDATE OF department_id ON public.users
 FOR EACH ROW EXECUTE FUNCTION public.epms_employee_hr_department_guard();
CREATE FUNCTION public.epms_hr_department_catalog_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF EXISTS(SELECT 1 FROM public.employee_hr_departments WHERE department_id=OLD.department_id)
 AND (NEW.name IS DISTINCT FROM OLD.name OR NOT NEW.is_active OR NEW.is_archived) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Registered Human Resources department cannot be renamed or deactivated';
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_hr_department_catalog_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_hr_department_catalog_guard() FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_hr_department_catalog_guard BEFORE UPDATE ON public.departments
 FOR EACH ROW EXECUTE FUNCTION public.epms_hr_department_catalog_guard();
CREATE FUNCTION public.epms_employee_hr_position(p_user uuid) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT p.position_code FROM public.employee_hr_positions p JOIN public.users u ON u.user_id=p.user_id
 WHERE p.user_id=p_user AND p.department_id=u.department_id AND p.organization_id=u.organization_id;
$$;
ALTER FUNCTION public.epms_employee_hr_position(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_hr_position(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
CREATE OR REPLACE FUNCTION public.epms_employee_hr_active(p_user uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.employee_hr_positions p JOIN public.users u ON u.user_id=p.user_id
 JOIN public.security_user_roles a ON a.assignment_id=p.assignment_id AND a.user_id=u.user_id
 JOIN public.security_roles r USING(role_id) JOIN public.departments d ON d.department_id=p.department_id
 WHERE p.user_id=p_user AND p.department_id=u.department_id AND p.organization_id=u.organization_id
 AND u.employment_status='ACTIVE' AND d.is_active AND NOT d.is_archived AND r.code='HUMAN_RESOURCES'
 AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
 AND public.epms_employee_role_active(p_user,'HUMAN_RESOURCES')
 AND EXISTS(SELECT 1 FROM public.security_role_permissions rp JOIN public.security_permissions sp USING(permission_id)
 WHERE rp.role_id=r.role_id AND sp.code='PERSONNEL_MANAGE' AND sp.is_active));
$$;
CREATE FUNCTION public.epms_employee_hr_manager_active(p_user uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_employee_hr_active(p_user) AND coalesce(public.epms_employee_hr_position(p_user)='HR_MANAGER',false);
$$;
ALTER FUNCTION public.epms_employee_hr_manager_active(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_hr_manager_active(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
DO $$
DECLARE v_owner name;
BEGIN
 SELECT pg_get_userbyid(proowner) INTO STRICT v_owner FROM pg_proc
 WHERE oid='public.epms_employee_employment_authorized(uuid,uuid)'::regprocedure;
 EXECUTE format('GRANT EXECUTE ON FUNCTION public.epms_employee_hr_manager_active(uuid) TO %I',v_owner);
END $$;
GRANT EXECUTE ON FUNCTION public.epms_employee_hr_manager_active(uuid) TO CURRENT_USER;
-- Only the Organization Administrator can appoint either HR position. Existing role grants are an internal projection.
CREATE FUNCTION public.epms_employee_hr_position_change(p_actor uuid,p_target uuid,p_version bigint,
 p_position text,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user public.users%ROWTYPE; v_previous public.employee_hr_positions%ROWTYPE; v_org uuid;
 v_department uuid; v_role uuid; v_assignment uuid; v_code text:='DENIED';
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_actor IS DISTINCT FROM p_target AND public.epms_employee_role_active(p_actor,'ORG_ADMIN') THEN
  SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
  SELECT * INTO v_user FROM public.users u WHERE u.user_id=p_target AND u.organization_id=v_org
   AND NOT u.is_archived AND (p_position='NONE' OR (u.is_active AND u.employment_status='ACTIVE'))
   AND EXISTS(SELECT 1 FROM public.account_types a WHERE a.account_type_id=u.account_type_id AND a.code='HUMAN' AND a.is_active)
   FOR UPDATE;
  IF FOUND THEN
   SELECT * INTO v_previous FROM public.employee_hr_positions WHERE user_id=p_target;
   IF p_version IS DISTINCT FROM v_user.version THEN v_code:='CONFLICT';
   ELSIF p_position IS NULL OR p_position NOT IN ('HR_GENERALIST','HR_MANAGER','NONE')
    OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN v_code:='INVALID';
   ELSIF p_position='NONE' AND v_previous.user_id IS NULL THEN v_code:='INVALID';
   ELSIF p_position<>'NONE' AND (EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
      WHERE a.user_id=p_target AND a.revoked_at IS NULL AND r.code NOT IN ('MEMBER','HUMAN_RESOURCES'))
     OR EXISTS(SELECT 1 FROM public.team_memberships WHERE user_id=p_target AND left_at IS NULL)) THEN v_code:='CONFLICT';
   ELSE
    BEGIN
     IF p_position<>'NONE' THEN v_department:=public.epms_employee_hr_department(v_org,p_actor); END IF;
     IF v_previous.assignment_id IS NOT NULL THEN
      UPDATE public.security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id=p_actor
       WHERE assignment_id=v_previous.assignment_id AND revoked_at IS NULL;
      IF FOUND THEN
       INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
        VALUES(v_previous.assignment_id,p_target,p_actor,'REVOKE',btrim(p_reason));
      END IF;
     END IF;
     DELETE FROM public.employee_hr_positions WHERE user_id=p_target;
     IF p_position<>'NONE' THEN
      SELECT role_id INTO STRICT v_role FROM public.security_roles WHERE code='HUMAN_RESOURCES' AND is_active;
      INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
       VALUES(p_target,v_role,p_actor) RETURNING assignment_id INTO v_assignment;
      INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
       VALUES(v_assignment,p_target,p_actor,'GRANT',btrim(p_reason));
      INSERT INTO public.employee_hr_positions(user_id,organization_id,department_id,position_code,assignment_id)
       VALUES(p_target,v_org,v_department,p_position,v_assignment);
     END IF;
     UPDATE public.users SET department_id=v_department,updated_by_user_id=p_actor,updated_at=clock_timestamp(),
      version=version+1 WHERE user_id=p_target;
     v_code:='GRANTED';
    EXCEPTION WHEN integrity_constraint_violation OR raise_exception THEN v_code:='CONFLICT'; END;
   END IF;
  END IF;
 END IF;
 INSERT INTO public.employee_hr_position_history(actor_user_id,target_user_id,previous_department_id,department_id,
  previous_position,position_code,outcome,reason) VALUES(p_actor,p_target,
  CASE WHEN v_code='GRANTED' THEN v_user.department_id END,CASE WHEN v_code='GRANTED' THEN v_department END,
  CASE WHEN v_code='GRANTED' THEN v_previous.position_code END,
  CASE WHEN v_code='GRANTED' THEN nullif(p_position,'NONE') END,v_code,
  CASE WHEN v_code='GRANTED' THEN btrim(p_reason) END);
 RETURN v_code;
END $$;
ALTER FUNCTION public.epms_employee_hr_position_change(uuid,uuid,bigint,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_hr_position_change(uuid,uuid,bigint,text,text) FROM PUBLIC,epms_app,
 epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_hr_position_change(uuid,uuid,bigint,text,text) TO epms_rbac_runtime;

CREATE OR REPLACE FUNCTION public.epms_rbac_assign_role(p_actor uuid,p_target uuid,p_role text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_role uuid; v_assignment uuid; v_priv text;
BEGIN
 IF p_actor IS NULL OR p_target IS NULL OR p_role IS NULL OR p_reason IS NULL
    OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
 THEN RAISE EXCEPTION 'invalid RBAC assignment request'; END IF;
 IF p_actor=p_target THEN RAISE EXCEPTION 'self-assignment prohibited'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(1832,12);
 SELECT r.role_id INTO v_role FROM public.security_roles r
 WHERE r.code=p_role AND r.is_active;
 IF v_role IS NULL THEN RAISE EXCEPTION 'unknown or inactive role'; END IF;
 IF p_role='HUMAN_RESOURCES' THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Human Resources access requires a departmental appointment';
 END IF;
 IF p_role<>'MEMBER' AND public.epms_employee_hr_position(p_target) IS NOT NULL THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Human Resources appointment conflicts with requested role';
 END IF;
 v_priv:=CASE WHEN p_role IN ('SYSTEM_ADMIN','AUDITOR','ORG_ADMIN','CYBERSECURITY')
 THEN 'PRIVILEGED_ROLE_ASSIGN' ELSE 'OPERATIONAL_ROLE_ASSIGN' END;
 IF NOT EXISTS (
 SELECT 1 FROM public.security_user_roles a
 JOIN public.security_roles r ON r.role_id=a.role_id AND r.is_active
 JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
 JOIN public.security_permissions p ON p.permission_id=rp.permission_id AND p.is_active
 JOIN public.users u ON u.user_id=a.user_id AND u.is_active AND NOT u.is_archived
 JOIN public.account_types t ON t.account_type_id=u.account_type_id AND t.code='HUMAN'
 WHERE a.user_id=p_actor AND a.revoked_at IS NULL
 AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
 AND p.code=v_priv)
 THEN RAISE EXCEPTION 'RBAC actor lacks current assignment authority'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.users u JOIN public.account_types t
 ON t.account_type_id=u.account_type_id WHERE u.user_id=p_target
 AND u.is_active AND NOT u.is_archived AND t.code='HUMAN')
 THEN RAISE EXCEPTION 'target must be an active HUMAN user'; END IF;
 IF EXISTS (SELECT 1 FROM public.security_user_roles
 WHERE user_id=p_target AND role_id=v_role AND revoked_at IS NULL)
 THEN RAISE EXCEPTION 'duplicate active role assignment'; END IF;
 INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
 VALUES(p_target,v_role,p_actor) RETURNING assignment_id INTO v_assignment;
 INSERT INTO public.security_role_assignment_history
 (assignment_id,target_user_id,actor_user_id,action,reason)
 VALUES(v_assignment,p_target,p_actor,'GRANT',btrim(p_reason));
 RETURN v_assignment;
END $$;
CREATE OR REPLACE FUNCTION public.epms_rbac_revoke_role(p_actor uuid,p_assignment uuid,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_target uuid; v_role text; v_priv text; v_result uuid;
BEGIN
 IF p_actor IS NULL OR p_assignment IS NULL OR p_reason IS NULL
 OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
 THEN RAISE EXCEPTION 'invalid RBAC revocation request'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(1832,12);
 SELECT a.user_id,r.code INTO v_target,v_role FROM public.security_user_roles a
 JOIN public.security_roles r ON r.role_id=a.role_id
 WHERE a.assignment_id=p_assignment AND a.revoked_at IS NULL;
 IF v_target IS NULL THEN RAISE EXCEPTION 'assignment missing or already revoked'; END IF;
 IF p_actor=v_target THEN RAISE EXCEPTION 'self-revocation prohibited'; END IF;
 IF v_role='HUMAN_RESOURCES' THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Human Resources access requires a departmental appointment';
 END IF;
 v_priv:=CASE WHEN v_role IN ('SYSTEM_ADMIN','AUDITOR','ORG_ADMIN','CYBERSECURITY')
 THEN 'PRIVILEGED_ROLE_ASSIGN' ELSE 'OPERATIONAL_ROLE_ASSIGN' END;
 IF NOT EXISTS (
 SELECT 1 FROM public.security_user_roles a
 JOIN public.security_roles r ON r.role_id=a.role_id AND r.is_active
 JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
 JOIN public.security_permissions p ON p.permission_id=rp.permission_id AND p.is_active
 JOIN public.users u ON u.user_id=a.user_id AND u.is_active AND NOT u.is_archived
 JOIN public.account_types t ON t.account_type_id=u.account_type_id AND t.code='HUMAN'
 WHERE a.user_id=p_actor AND a.revoked_at IS NULL
 AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
 AND p.code=v_priv)
 THEN RAISE EXCEPTION 'RBAC actor lacks current revocation authority'; END IF;
 UPDATE public.security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id=p_actor
 WHERE assignment_id=p_assignment AND revoked_at IS NULL RETURNING assignment_id INTO v_result;
 INSERT INTO public.security_role_assignment_history
 (assignment_id,target_user_id,actor_user_id,action,reason)
 VALUES(v_result,v_target,p_actor,'REVOKE',btrim(p_reason));
 PERFORM public.epms_project_reconcile_management_security(p_actor,v_target,v_result,'ROLE',true,p_reason);
 RETURN v_result;
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_roles(p_user uuid) RETURNS jsonb
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT coalesce(jsonb_agg(jsonb_build_object('code',r.code,'name',r.display_name,'assignmentId',a.assignment_id)
 ORDER BY r.display_name),'[]'::jsonb) FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
 WHERE a.user_id=p_user AND r.code<>'HUMAN_RESOURCES' AND r.is_active AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp());
$$;
CREATE OR REPLACE FUNCTION public.epms_employee_directory(p_actor uuid,p_search text,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 IF p_actor IS NULL OR p_search IS NULL OR length(p_search)>200 OR p_limit IS NULL
 OR p_limit NOT BETWEEN 1 AND 100 OR p_offset IS NULL OR p_offset<0 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid employee directory query'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 BEGIN
  v_org:=public.epms_employee_personnel_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL;
 END;
 IF v_org IS NOT NULL THEN
  WITH employees AS MATERIALIZED (
   SELECT u.user_id,u.first_name,u.last_name,u.employee_number,u.email,u.department_id,
    d.name AS department_name,u.supervisor_user_id,
    CASE WHEN s.user_id IS NOT NULL THEN concat_ws(' ',s.first_name,s.last_name) END AS supervisor_name,
    u.is_active,u.is_archived,u.version,u.job_title,u.work_phone,u.work_phone_extension,
    u.employment_start_date,u.employment_type,u.employment_status,public.epms_employee_roles(u.user_id) AS roles,
    public.epms_employee_hr_active(u.user_id) AS hr_enabled,
    public.epms_employee_hr_position(u.user_id) AS hr_position
   FROM public.users u JOIN public.account_types a ON a.account_type_id=u.account_type_id
   LEFT JOIN public.departments d ON d.department_id=u.department_id AND d.organization_id=u.organization_id
   LEFT JOIN public.users s ON s.user_id=u.supervisor_user_id AND s.organization_id=u.organization_id
   WHERE u.organization_id=v_org AND a.code='HUMAN'
   AND (p_search='' OR position(lower(btrim(p_search)) in lower(concat_ws(' ',
    u.first_name,u.last_name,u.email,u.employee_number,d.name)))>0)
  ), page AS (SELECT * FROM employees ORDER BY lower(last_name),lower(first_name),user_id
    LIMIT p_limit OFFSET p_offset)
  SELECT jsonb_build_object('matchingTotal',(SELECT count(*) FROM employees),
   'employees',coalesce((SELECT jsonb_agg(jsonb_build_object('userId',p.user_id,
    'firstName',p.first_name,'lastName',p.last_name,'employeeNumber',p.employee_number,
    'email',p.email,'departmentId',p.department_id,'departmentName',p.department_name,
    'supervisorUserId',p.supervisor_user_id,'supervisorName',p.supervisor_name,
    'active',p.is_active,'archived',p.is_archived,'version',p.version,
    'jobTitle',p.job_title,'workPhone',p.work_phone,'workPhoneExtension',p.work_phone_extension,
    'employmentStartDate',p.employment_start_date,'employmentType',p.employment_type,'hrEnabled',p.hr_enabled,'departmentalPosition',p.hr_position,'employmentStatus',p.employment_status,'roles',p.roles)
    ORDER BY lower(p.last_name),lower(p.first_name),p.user_id) FROM page p),'[]'::jsonb))::text
   INTO v_result;
 END IF;
 INSERT INTO public.employee_directory_access(actor_user_id,operation,outcome)
 VALUES(p_actor,'DIRECTORY',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_self(p_actor uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text;
BEGIN
 IF p_actor IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid employee query'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT jsonb_build_object('userId',u.user_id,'firstName',u.first_name,'lastName',u.last_name,
  'employeeNumber',u.employee_number,'email',u.email,'departmentId',u.department_id,'departmentName',d.name,
  'supervisorUserId',u.supervisor_user_id,'supervisorName',
  CASE WHEN s.user_id IS NOT NULL THEN concat_ws(' ',s.first_name,s.last_name) END,
  'active',u.is_active,'archived',u.is_archived,'version',u.version,
  'jobTitle',u.job_title,'workPhone',u.work_phone,'workPhoneExtension',u.work_phone_extension,
  'employmentStartDate',u.employment_start_date,'employmentType',u.employment_type,
  'hrEnabled',public.epms_employee_hr_active(u.user_id),'departmentalPosition',public.epms_employee_hr_position(u.user_id),'employmentStatus',u.employment_status,
  'roles',public.epms_employee_roles(u.user_id))::text INTO v_result
 FROM public.users u JOIN public.account_types a ON a.account_type_id=u.account_type_id
 JOIN public.organizations o ON o.organization_id=u.organization_id AND o.is_active
 LEFT JOIN public.departments d ON d.department_id=u.department_id AND d.organization_id=u.organization_id
 LEFT JOIN public.users s ON s.user_id=u.supervisor_user_id AND s.organization_id=u.organization_id
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' AND a.is_active;
 INSERT INTO public.employee_directory_access(actor_user_id,operation,outcome)
 VALUES(p_actor,'SELF',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_official_options(p_actor uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 IF p_actor IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid actor'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 BEGIN v_org:=public.epms_employee_personnel_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL; END;
 IF v_org IS NOT NULL THEN
  SELECT jsonb_build_object('departments',coalesce((SELECT jsonb_agg(
   jsonb_build_object('id',d.department_id,'name',d.name) ORDER BY lower(d.name),d.department_id)
   FROM public.departments d WHERE d.organization_id=v_org AND d.is_active AND NOT d.is_archived
   AND NOT EXISTS(SELECT 1 FROM public.employee_hr_departments h WHERE h.department_id=d.department_id)),'[]'::jsonb),
   'supervisors',coalesce((SELECT jsonb_agg(jsonb_build_object('id',u.user_id,
    'name',concat_ws(' ',u.first_name,u.last_name),'email',u.email)
    ORDER BY lower(u.last_name),lower(u.first_name),u.user_id)
    FROM public.users u JOIN public.account_types a ON a.account_type_id=u.account_type_id
    WHERE u.organization_id=v_org AND u.is_active AND NOT u.is_archived
    AND a.code='HUMAN' AND a.is_active),'[]'::jsonb))::text INTO v_result;
 END IF;
 INSERT INTO public.employee_official_change_history(actor_user_id,operation,outcome)
 VALUES(p_actor,'OPTIONS',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_employment_authorized(p_actor uuid,p_target uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT p_actor IS DISTINCT FROM p_target AND EXISTS(SELECT 1 FROM public.users a JOIN public.users t
 ON a.organization_id=t.organization_id JOIN public.account_types at ON t.account_type_id=at.account_type_id
 WHERE a.user_id=p_actor AND t.user_id=p_target AND at.code='HUMAN' AND at.is_active
 AND (public.epms_employee_role_active(p_actor,'SYSTEM_ADMIN') OR public.epms_employee_role_active(p_actor,'ORG_ADMIN')
  OR public.epms_employee_hr_manager_active(p_actor))
 AND (public.epms_employee_role_active(p_actor,'SYSTEM_ADMIN') OR NOT EXISTS(
 SELECT 1 FROM public.security_user_roles ar JOIN public.security_roles r USING(role_id)
 WHERE ar.user_id=p_target AND ar.revoked_at IS NULL AND r.code IN ('SYSTEM_ADMIN','ORG_ADMIN','AUDITOR','CYBERSECURITY','HUMAN_RESOURCES'))));
$$;
CREATE OR REPLACE FUNCTION public.epms_organization_profile_v2(p_actor uuid,p_update boolean,p_version bigint,
 p_name text,p_description text,p_reason text,p_confirmed boolean) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org public.organizations%ROWTYPE; v_id uuid; v_edit boolean; v_terminology boolean;
 v_calendar boolean; v_calendar_edit boolean; v_old jsonb; v_description_edit boolean; v_event uuid; v_name_changed boolean;
BEGIN
 IF p_update IS NULL OR (NOT p_update AND (p_version IS NOT NULL OR p_name IS NOT NULL OR p_description IS NOT NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Organization request'; END IF;
 IF current_setting('transaction_isolation')<>'read committed' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT u.organization_id INTO v_id FROM public.users u JOIN public.account_types t USING(account_type_id)
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND t.code='HUMAN' AND t.is_active;
 IF v_id IS NULL THEN RETURN NULL; END IF;
 v_edit:=public.epms_project_role_allowed(p_actor,v_id,'SYSTEM_ADMIN','SECURITY_CONFIG_MANAGE')
 OR public.epms_employee_role_active(p_actor,'ORG_ADMIN') OR public.epms_employee_hr_manager_active(p_actor);
 v_description_edit:=EXISTS(SELECT 1 FROM public.users u JOIN public.account_types t USING(account_type_id)
  JOIN public.security_user_roles a ON a.user_id=u.user_id
  JOIN public.security_roles r USING(role_id)
  WHERE u.user_id=p_actor AND u.organization_id=v_id
  AND u.is_active AND NOT u.is_archived AND t.code='HUMAN' AND t.is_active
  AND r.code='ORG_ADMIN' AND r.is_active AND a.revoked_at IS NULL
  AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()));
 v_description_edit:=v_description_edit OR public.epms_employee_hr_active(p_actor);
 v_terminology:=public.epms_project_role_allowed(p_actor,v_id,'ORG_ADMIN','PROJECT_SECTION_TERMINOLOGY_MANAGE');
 v_calendar:=EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
 WHERE a.user_id=p_actor AND r.is_active AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()));
 v_calendar_edit:=public.epms_project_role_allowed(p_actor,v_id,'ORG_ADMIN','PROJECT_READ');
 IF p_update AND NOT (v_edit OR v_description_edit) THEN
  INSERT INTO public.organization_profile_history(organization_id,actor_user_id,operation)
  VALUES(v_id,p_actor,'DENIED'); RETURN NULL;
 END IF;
 IF p_update THEN
  IF p_version IS NULL OR p_version<0 OR p_name IS NULL OR length(btrim(p_name)) NOT BETWEEN 1 AND 200
   OR p_name !~ '[^[:space:]]' THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Organization profile'; END IF;
  SELECT * INTO STRICT v_org FROM public.organizations WHERE organization_id=v_id FOR UPDATE;
  IF v_org.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Organization version'; END IF;
  IF (NOT v_edit AND v_org.name IS DISTINCT FROM btrim(p_name))
   OR (NOT v_description_edit AND v_org.description IS DISTINCT FROM p_description) THEN
   INSERT INTO public.organization_profile_history(organization_id,actor_user_id,operation)
   VALUES(v_id,p_actor,'DENIED'); RETURN NULL;
  END IF;
  v_name_changed:=v_org.name IS DISTINCT FROM btrim(p_name);
  IF v_name_changed OR v_org.description IS DISTINCT FROM p_description THEN
   IF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 OR (v_name_changed AND p_confirmed IS DISTINCT FROM true) THEN
    INSERT INTO public.organization_profile_history(organization_id,actor_user_id,operation)
     VALUES(v_id,p_actor,'DENIED'); RETURN NULL; END IF;
   v_old:=jsonb_build_object('name',v_org.name,'description',v_org.description,'version',v_org.version);
   UPDATE public.organizations SET name=btrim(p_name),description=p_description,updated_by_user_id=p_actor,
    updated_at=clock_timestamp(),version=version+1 WHERE organization_id=v_id RETURNING * INTO v_org;
   INSERT INTO public.organization_profile_history(organization_id,actor_user_id,operation,old_snapshot,new_snapshot,change_reason)
   VALUES(v_id,p_actor,'UPDATE',v_old,jsonb_build_object('name',v_org.name,'description',v_org.description,'version',v_org.version),btrim(p_reason))
   RETURNING event_id INTO v_event;
   IF v_name_changed THEN
    INSERT INTO public.organization_critical_recipients(event_id,recipient_user_id)
    SELECT v_event,u.user_id FROM public.users u WHERE u.organization_id=v_id AND (
     public.epms_employee_role_active(u.user_id,'SYSTEM_ADMIN') OR public.epms_employee_role_active(u.user_id,'ORG_ADMIN')
     OR public.epms_employee_role_active(u.user_id,'CYBERSECURITY'));
   END IF;
  END IF;
 ELSE
  SELECT * INTO STRICT v_org FROM public.organizations WHERE organization_id=v_id;
 END IF;
 RETURN jsonb_build_object('organizationId',v_org.organization_id,'name',v_org.name,'description',v_org.description,
 'active',v_org.is_active,'createdAt',v_org.created_at,'updatedAt',v_org.updated_at,'version',v_org.version,
 'canManageDepartments',(public.epms_employee_role_active(p_actor,'SYSTEM_ADMIN') OR public.epms_employee_role_active(p_actor,'ORG_ADMIN')),'canEditProfile',(v_edit OR v_description_edit),'canEditName',v_edit,
 'canEditDescription',v_description_edit,'canManageTerminology',v_terminology,'canReadCalendar',v_calendar,
 'canEditCalendar',v_calendar_edit)::text;
END $$;

CREATE FUNCTION public.epms_hr_team_membership_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF NEW.left_at IS NULL THEN
  PERFORM pg_advisory_xact_lock(1832,12);
  IF public.epms_employee_hr_position(NEW.user_id) IS NOT NULL THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Human Resources appointees cannot join operational Teams';
  END IF;
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_hr_team_membership_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_hr_team_membership_guard() FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_hr_team_membership_guard BEFORE INSERT OR UPDATE OF left_at,user_id ON public.team_memberships
 FOR EACH ROW EXECUTE FUNCTION public.epms_hr_team_membership_guard();
