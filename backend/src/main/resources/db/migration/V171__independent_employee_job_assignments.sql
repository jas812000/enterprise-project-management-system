-- V171 candidate: independent department pools and canonical current job assignments.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.employee_job_assignments (
 user_id uuid PRIMARY KEY REFERENCES public.users(user_id),
 organization_id uuid NOT NULL,
 department_id uuid NOT NULL,
 job_code text NOT NULL REFERENCES public.employee_job_catalog(job_code),
 assigned_by_user_id uuid REFERENCES public.users(user_id),
 assigned_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(organization_id,user_id) REFERENCES public.users(organization_id,user_id),
 FOREIGN KEY(organization_id,department_id) REFERENCES public.departments(organization_id,department_id)
);
CREATE TABLE public.employee_job_assignment_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), actor_user_id uuid, target_user_id uuid NOT NULL,
 department_id uuid, previous_job_code text, job_code text,
 outcome text NOT NULL CHECK(outcome IN ('GRANTED','DENIED','INVALID','CONFLICT','MIGRATED')),
 reason text, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_employee_job_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.employee_job_assignment_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.employee_job_assignments,public.employee_job_assignment_history
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT,DELETE ON public.employee_job_assignments TO epms_rbac_function_owner;
GRANT INSERT ON public.employee_job_assignment_history TO epms_rbac_function_owner;
-- Reconcile only the reviewed legacy profiles. Never infer a job from a baseline MEMBER grant.
DO $$
BEGIN
 IF EXISTS(SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
 WHERE a.code='HUMAN' AND NOT u.is_archived AND (u.job_title IS NOT NULL OR u.department_id IS NOT NULL
 OR EXISTS(SELECT 1 FROM public.security_user_roles x JOIN public.security_roles r USING(role_id)
 WHERE x.user_id=u.user_id AND x.revoked_at IS NULL AND (r.code NOT IN ('SYSTEM_ADMIN','ORG_ADMIN','MEMBER')
 OR x.valid_from>clock_timestamp() OR x.valid_until IS NOT NULL))
 OR (SELECT count(*) FROM public.security_user_roles x JOIN public.security_roles r USING(role_id)
 WHERE x.user_id=u.user_id AND x.revoked_at IS NULL AND r.code IN ('SYSTEM_ADMIN','ORG_ADMIN'))>1
 OR EXISTS(SELECT 1 FROM public.team_memberships m WHERE m.user_id=u.user_id AND m.left_at IS NULL)
 OR EXISTS(SELECT 1 FROM public.project_management_assignments p WHERE p.user_id=u.user_id AND p.ended_at IS NULL))) THEN
  RAISE EXCEPTION 'V171 legacy profiles differ from reviewed mapping; reconcile before migration';
 END IF;
END $$;
WITH managers AS (
 SELECT u.user_id,u.organization_id,d.department_id,r.code AS job_code,x.granted_by_user_id
 FROM public.users u JOIN public.account_types a USING(account_type_id)
 JOIN public.security_user_roles x USING(user_id) JOIN public.security_roles r USING(role_id)
 JOIN public.departments d ON d.organization_id=u.organization_id AND d.department_code='MANAGEMENT'
 WHERE a.code='HUMAN' AND NOT u.is_archived AND x.revoked_at IS NULL
 AND r.code IN ('SYSTEM_ADMIN','ORG_ADMIN') AND r.is_active
 AND x.valid_from<=clock_timestamp() AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp())
), updated AS (
 UPDATE public.users u SET department_id=m.department_id,
 job_title=(SELECT display_name FROM public.employee_job_catalog WHERE job_code=m.job_code),
 version=u.version+1,updated_at=clock_timestamp()
 FROM managers m WHERE u.user_id=m.user_id RETURNING u.user_id
), assigned AS (
 INSERT INTO public.employee_job_assignments(user_id,organization_id,department_id,job_code,assigned_by_user_id)
 SELECT m.user_id,m.organization_id,m.department_id,m.job_code,m.granted_by_user_id
 FROM managers m JOIN updated USING(user_id) RETURNING *
)
INSERT INTO public.employee_job_assignment_history(actor_user_id,target_user_id,department_id,job_code,outcome,reason)
 SELECT assigned_by_user_id,user_id,department_id,job_code,'MIGRATED','Reconciled existing administrator grant; no role granted' FROM assigned;
CREATE FUNCTION public.epms_employee_job_code(p_user uuid) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT j.job_code FROM public.employee_job_assignments j WHERE j.user_id=p_user;
$$;
ALTER FUNCTION public.epms_employee_job_code(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_job_code(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE FUNCTION public.epms_employee_job_department_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF EXISTS(SELECT 1 FROM public.employee_job_assignments j WHERE j.user_id=NEW.user_id
 AND (j.department_id IS DISTINCT FROM NEW.department_id OR j.organization_id IS DISTINCT FROM NEW.organization_id)) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Remove current job before changing department';
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_employee_job_department_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_job_department_guard() FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_employee_job_department_guard BEFORE UPDATE OF department_id,organization_id ON public.users
 FOR EACH ROW EXECUTE FUNCTION public.epms_employee_job_department_guard();
CREATE FUNCTION public.epms_employee_job_catalog_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF NOT EXISTS(SELECT 1 FROM public.users u JOIN public.departments d ON d.department_id=u.department_id
 JOIN public.employee_job_catalog c ON c.department_code=d.department_code
 JOIN public.account_types a USING(account_type_id)
 WHERE u.user_id=NEW.user_id AND u.organization_id=NEW.organization_id AND d.department_id=NEW.department_id
 AND c.job_code=NEW.job_code AND a.code='HUMAN' AND NOT u.is_archived) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Job requires matching employee department';
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_employee_job_catalog_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_job_catalog_guard() FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_employee_job_catalog_guard BEFORE INSERT OR UPDATE ON public.employee_job_assignments
 FOR EACH ROW EXECUTE FUNCTION public.epms_employee_job_catalog_guard();
CREATE OR REPLACE FUNCTION public.epms_employee_hr_department_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF EXISTS(SELECT 1 FROM public.employee_hr_positions p WHERE p.user_id=NEW.user_id
 AND p.department_id IS DISTINCT FROM NEW.department_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Remove protected appointment before changing department';
 END IF;
 RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_security_department_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF EXISTS(SELECT 1 FROM public.employee_security_positions p WHERE p.user_id=NEW.user_id
 AND p.department_id IS DISTINCT FROM NEW.department_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Remove protected appointment before changing department';
 END IF;
 RETURN NEW;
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
   jsonb_build_object('id',d.department_id,'name',d.name,'departmentCode',d.department_code,
   'jobs',(SELECT jsonb_agg(jsonb_build_object('code',j.job_code,'name',j.display_name) ORDER BY j.display_name)
   FROM public.employee_job_catalog j WHERE j.department_code=d.department_code)) ORDER BY lower(d.name),d.department_id)
   FROM public.departments d WHERE d.organization_id=v_org AND d.is_active AND NOT d.is_archived),'[]'::jsonb),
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
CREATE OR REPLACE FUNCTION public.epms_employee_directory_scope(p_actor uuid,p_search text,p_limit integer,p_offset integer,p_archive boolean)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 IF p_archive IS NULL OR p_actor IS NULL OR p_search IS NULL OR length(p_search)>200 OR p_limit IS NULL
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
    u.is_active,u.is_archived,u.security_restricted,u.security_resume_on_clear,u.version,u.job_title,u.work_phone,u.work_phone_extension,
    u.employment_start_date,u.employment_type,u.employment_status,public.epms_employee_job_code(u.user_id) AS job_code,
    public.epms_employee_roles(u.user_id) AS roles,
    public.epms_employee_hr_active(u.user_id) AS hr_enabled,
    coalesce(public.epms_employee_hr_position(u.user_id),public.epms_employee_security_position(u.user_id)) AS hr_position,
   public.epms_employee_security_active_position(u.user_id) AS active_security_position
   FROM public.users u JOIN public.account_types a ON a.account_type_id=u.account_type_id
   LEFT JOIN public.departments d ON d.department_id=u.department_id AND d.organization_id=u.organization_id
   LEFT JOIN public.users s ON s.user_id=u.supervisor_user_id AND s.organization_id=u.organization_id
   WHERE u.organization_id=v_org AND a.code='HUMAN'
   AND (u.is_archived OR u.employment_status='SEPARATED')=p_archive
   AND (p_search='' OR position(lower(btrim(p_search)) in lower(concat_ws(' ',
    u.first_name,u.last_name,u.email,u.employee_number,d.name)))>0)
  ), page AS (SELECT * FROM employees ORDER BY lower(last_name),lower(first_name),user_id
    LIMIT p_limit OFFSET p_offset)
  SELECT jsonb_build_object('matchingTotal',(SELECT count(*) FROM employees),
   'employees',coalesce((SELECT jsonb_agg(jsonb_build_object('userId',p.user_id,
    'firstName',p.first_name,'lastName',p.last_name,'employeeNumber',p.employee_number,
    'email',p.email,'departmentId',p.department_id,'departmentName',p.department_name,
    'supervisorUserId',p.supervisor_user_id,'supervisorName',p.supervisor_name,
    'active',p.is_active,'archived',p.is_archived,'securityRestricted',p.security_restricted,'securityResumePending',p.security_resume_on_clear,'version',p.version,
    'jobCode',p.job_code,'jobTitle',p.job_title,'workPhone',p.work_phone,'workPhoneExtension',p.work_phone_extension,
    'employmentStartDate',p.employment_start_date,'employmentType',p.employment_type,'hrEnabled',p.hr_enabled,'departmentalPosition',p.hr_position,'activeSecurityPosition',p.active_security_position,'employmentStatus',p.employment_status,'roles',p.roles)
    ORDER BY lower(p.last_name),lower(p.first_name),p.user_id) FROM page p),'[]'::jsonb))::text
   INTO v_result;
 END IF;
 INSERT INTO public.employee_directory_access(actor_user_id,operation,outcome)
 VALUES(p_actor,CASE WHEN p_archive THEN 'ARCHIVE' ELSE 'DIRECTORY' END,CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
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
  'active',u.is_active,'archived',u.is_archived,'securityRestricted',u.security_restricted,'securityResumePending',u.security_resume_on_clear,'version',u.version,
  'restrictionClearance',public.epms_employee_restriction_clearance(u.user_id),
  'activeSecurityPosition',public.epms_employee_security_active_position(u.user_id),
  'jobCode',public.epms_employee_job_code(u.user_id),'jobTitle',u.job_title,'workPhone',u.work_phone,'workPhoneExtension',u.work_phone_extension,
  'employmentStartDate',u.employment_start_date,'employmentType',u.employment_type,
  'hrEnabled',public.epms_employee_hr_active(u.user_id),'departmentalPosition',coalesce(public.epms_employee_hr_position(u.user_id),public.epms_employee_security_position(u.user_id)),'employmentStatus',u.employment_status,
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
CREATE FUNCTION public.epms_employee_department_change(p_actor uuid,p_target uuid,p_version bigint,p_department uuid,p_reason text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; u public.users%ROWTYPE; v_status text:='DENIED';
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN v_org:=public.epms_employee_personnel_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL; END;
 IF v_org IS NOT NULL AND p_actor IS DISTINCT FROM p_target THEN
  SELECT * INTO u FROM public.users WHERE user_id=p_target AND organization_id=v_org AND NOT is_archived
   AND EXISTS(SELECT 1 FROM public.account_types a WHERE a.account_type_id=users.account_type_id AND a.code='HUMAN' AND a.is_active)
   FOR UPDATE;
  IF FOUND THEN
   IF p_version IS DISTINCT FROM u.version THEN v_status:='CONFLICT';
   ELSIF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN v_status:='INVALID';
   ELSIF p_department IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.departments d WHERE d.department_id=p_department
    AND d.organization_id=v_org AND d.is_active AND NOT d.is_archived) THEN v_status:='INVALID';
   ELSIF EXISTS(SELECT 1 FROM public.employee_job_assignments j WHERE j.user_id=p_target)
    OR public.epms_employee_hr_position(p_target) IS NOT NULL OR public.epms_employee_security_position(p_target) IS NOT NULL
    OR EXISTS(SELECT 1 FROM public.security_user_roles x JOIN public.security_roles r USING(role_id)
     WHERE x.user_id=p_target AND x.revoked_at IS NULL AND r.code<>'MEMBER')
    OR EXISTS(SELECT 1 FROM public.team_memberships m WHERE m.user_id=p_target AND m.left_at IS NULL)
    OR EXISTS(SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=p_target AND m.ended_at IS NULL)
    THEN v_status:='CONFLICT';
   ELSE
    UPDATE public.users SET department_id=p_department,updated_at=clock_timestamp(),updated_by_user_id=p_actor,
     version=version+1 WHERE user_id=p_target;
    v_status:='GRANTED';
   END IF;
  END IF;
 END IF;
 INSERT INTO public.employee_official_change_history(actor_user_id,target_user_id,operation,outcome,previous_version,resulting_version,reason)
 VALUES(p_actor,p_target,'EDIT',v_status,CASE WHEN v_status='GRANTED' THEN u.version END,
 CASE WHEN v_status='GRANTED' THEN u.version+1 END,CASE WHEN v_status='GRANTED' THEN btrim(p_reason) END);
 RETURN v_status;
END $$;
ALTER FUNCTION public.epms_employee_department_change(uuid,uuid,bigint,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_department_change(uuid,uuid,bigint,uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_department_change(uuid,uuid,bigint,uuid,text) TO epms_rbac_runtime;

-- Synchronize protected HR/security job state within the same appointment transaction.
CREATE FUNCTION public.epms_employee_job_project_appointment(p_actor uuid,p_target uuid,p_org uuid,
 p_department uuid,p_job text,p_reason text) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_previous text; s record;
BEGIN
 SELECT job_code INTO v_previous FROM public.employee_job_assignments WHERE user_id=p_target;
 DELETE FROM public.employee_job_assignments WHERE user_id=p_target;
 IF p_job IS NOT NULL THEN
  INSERT INTO public.employee_job_assignments(user_id,organization_id,department_id,job_code,assigned_by_user_id)
   VALUES(p_target,p_org,p_department,p_job,p_actor);
 END IF;
 INSERT INTO public.employee_job_assignment_history(actor_user_id,target_user_id,department_id,previous_job_code,job_code,outcome,reason)
  VALUES(p_actor,p_target,p_department,v_previous,p_job,'GRANTED',btrim(p_reason));
 FOR s IN SELECT session_id FROM public.user_auth_sessions WHERE user_id=p_target AND revoked_at IS NULL ORDER BY session_id LOOP
  PERFORM public.epms_auth_revoke_internal(s.session_id,'SECURITY_EVENT');
 END LOOP;
END $$;
ALTER FUNCTION public.epms_employee_job_project_appointment(uuid,uuid,uuid,uuid,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_job_project_appointment(uuid,uuid,uuid,uuid,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE OR REPLACE FUNCTION public.epms_employee_hr_position_change(p_actor uuid,p_target uuid,p_version bigint,
 p_position text,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user public.users%ROWTYPE; v_previous public.employee_hr_positions%ROWTYPE; v_org uuid;
 v_department uuid; v_role uuid; v_assignment uuid; v_code text:='DENIED';
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_actor IS DISTINCT FROM p_target AND public.epms_employee_role_active(p_actor,'ORG_ADMIN') THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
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
   ELSIF p_position<>'NONE' AND (public.epms_employee_security_position(p_target) IS NOT NULL OR EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
      WHERE a.user_id=p_target AND a.revoked_at IS NULL AND r.code NOT IN ('MEMBER','HUMAN_RESOURCES'))
     OR EXISTS(SELECT 1 FROM public.team_memberships WHERE user_id=p_target AND left_at IS NULL)) THEN v_code:='CONFLICT';
   ELSE
    BEGIN
     v_department:=v_user.department_id;
     IF p_position<>'NONE' AND v_department IS DISTINCT FROM public.epms_employee_hr_department(v_org,p_actor) THEN
      RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Assign Human Resources department first';
     END IF;
     IF EXISTS(SELECT 1 FROM public.employee_job_assignments j WHERE j.user_id=p_target
      AND j.job_code IS DISTINCT FROM v_previous.position_code) THEN
      RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Remove current job first';
     END IF;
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
     PERFORM public.epms_employee_job_project_appointment(p_actor,p_target,v_org,v_department,nullif(p_position,'NONE'),p_reason);
     UPDATE public.users SET job_title=(SELECT display_name FROM public.employee_job_catalog WHERE job_code=nullif(p_position,'NONE')),
      updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1 WHERE user_id=p_target;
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
CREATE OR REPLACE FUNCTION public.epms_security_appointment_apply(p_actor uuid,p_target uuid,p_version bigint,
 p_position text,p_reason text,p_replace_member boolean) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE u public.users%ROWTYPE; prev public.employee_security_positions%ROWTYPE; v_org uuid;
 v_role uuid; v_assignment uuid; v_department uuid; r record;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_actor IS NULL OR p_target IS NULL OR p_actor=p_target
 OR NOT public.epms_employee_role_active(p_actor,'SYSTEM_ADMIN')
 OR NOT EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles sr USING(role_id)
  JOIN public.security_role_permissions rp USING(role_id) JOIN public.security_permissions sp USING(permission_id)
  WHERE a.user_id=p_actor AND sr.code='SYSTEM_ADMIN' AND sr.is_active AND a.revoked_at IS NULL
  AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
  AND sp.code='PRIVILEGED_ROLE_ASSIGN' AND sp.is_active)
 THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Security appointment denied'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
 SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
 SELECT * INTO u FROM public.users WHERE user_id=p_target AND organization_id=v_org AND NOT is_archived
 AND EXISTS(SELECT 1 FROM public.account_types a WHERE a.account_type_id=users.account_type_id AND a.code='HUMAN' AND a.is_active)
 FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Security appointment target unavailable'; END IF;
 IF p_version IS DISTINCT FROM u.version THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Stale employee version'; END IF;
 IF p_position IS NULL OR p_position NOT IN ('CYBERSECURITY_ANALYST','CYBERSECURITY_MANAGER','AUDITOR','AUDITING_MANAGER','NONE')
 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid security appointment'; END IF;
 SELECT * INTO prev FROM public.employee_security_positions WHERE user_id=p_target;
 IF EXISTS(SELECT 1 FROM public.employee_job_assignments j WHERE j.user_id=p_target
  AND j.job_code IS DISTINCT FROM prev.position_code) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Remove current job first';
 END IF;
 v_department:=u.department_id;
 IF p_position='NONE' AND prev.user_id IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='No appointment'; END IF;
 IF p_position<>'NONE' THEN
  IF NOT u.is_active OR u.employment_status<>'ACTIVE' OR public.epms_employee_hr_position(p_target) IS NOT NULL
   OR EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles sr USING(role_id)
    WHERE a.user_id=p_target AND a.revoked_at IS NULL AND a.assignment_id IS DISTINCT FROM prev.assignment_id
     AND (sr.code<>'MEMBER' OR NOT p_replace_member))
   OR EXISTS(SELECT 1 FROM public.team_leadership_assignments l WHERE l.user_id=p_target AND l.ended_at IS NULL)
   OR (p_replace_member AND EXISTS(SELECT 1 FROM public.team_memberships m WHERE m.user_id=p_target AND m.left_at IS NULL))
   OR (p_position NOT IN ('AUDITOR','AUDITING_MANAGER') AND EXISTS(SELECT 1 FROM public.team_memberships m WHERE m.user_id=p_target AND m.left_at IS NULL))
  THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Conflicting security appointment or Team relationship'; END IF;
  IF v_department IS DISTINCT FROM public.epms_employee_security_department(v_org,p_actor,
   CASE WHEN p_position IN ('AUDITOR','AUDITING_MANAGER') THEN 'AUDITING' ELSE 'CYBERSECURITY' END) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Assign matching department first';
  END IF;
 END IF;
 IF prev.assignment_id IS NOT NULL THEN
  UPDATE public.security_user_roles SET revoked_at=greatest(clock_timestamp(),valid_from),revoked_by_user_id=p_actor
   WHERE assignment_id=prev.assignment_id AND revoked_at IS NULL;
  IF FOUND THEN INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
   VALUES(prev.assignment_id,p_target,p_actor,'REVOKE',btrim(p_reason)); END IF;
  DELETE FROM public.employee_security_positions WHERE user_id=p_target;
 END IF;
 IF p_position<>'NONE' THEN
  -- Explicit appointments replace only baseline Member access, not other operational roles.
  FOR r IN SELECT a.assignment_id FROM public.security_user_roles a JOIN public.security_roles sr USING(role_id)
   WHERE a.user_id=p_target AND a.revoked_at IS NULL AND sr.code='MEMBER' LOOP
   UPDATE public.security_user_roles SET revoked_at=greatest(clock_timestamp(),valid_from),revoked_by_user_id=p_actor
    WHERE assignment_id=r.assignment_id;
   INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
    VALUES(r.assignment_id,p_target,p_actor,'REVOKE',btrim(p_reason));
  END LOOP;
  SELECT role_id INTO STRICT v_role FROM public.security_roles WHERE is_active
   AND code=CASE WHEN p_position IN ('AUDITOR','AUDITING_MANAGER') THEN 'AUDITOR' ELSE 'CYBERSECURITY' END;
  INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
   VALUES(p_target,v_role,p_actor) RETURNING assignment_id INTO v_assignment;
  INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
   VALUES(v_assignment,p_target,p_actor,'GRANT',btrim(p_reason));
  INSERT INTO public.employee_security_positions(user_id,organization_id,department_id,position_code,assignment_id)
   VALUES(p_target,v_org,v_department,p_position,v_assignment);
 ELSE v_assignment:=prev.assignment_id; END IF;
 PERFORM public.epms_employee_job_project_appointment(p_actor,p_target,v_org,v_department,nullif(p_position,'NONE'),p_reason);
 UPDATE public.users SET job_title=(SELECT display_name FROM public.employee_job_catalog WHERE job_code=nullif(p_position,'NONE')),
  updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1 WHERE user_id=p_target;
 INSERT INTO public.employee_security_position_history(actor_user_id,target_user_id,operation,previous_position,position_code,outcome,reason)
 VALUES(p_actor,p_target,'APPOINT',prev.position_code,nullif(p_position,'NONE'),'GRANTED',btrim(p_reason));
 RETURN v_assignment;
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_hr_active(p_user uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.employee_hr_positions p JOIN public.users u ON u.user_id=p.user_id
 JOIN public.security_user_roles a ON a.assignment_id=p.assignment_id AND a.user_id=u.user_id
 JOIN public.security_roles r USING(role_id) JOIN public.departments d ON d.department_id=p.department_id
 WHERE p.user_id=p_user AND public.epms_employee_job_code(p_user)=p.position_code AND p.department_id=u.department_id AND p.organization_id=u.organization_id
 AND u.employment_status='ACTIVE' AND d.is_active AND NOT d.is_archived AND r.code='HUMAN_RESOURCES'
 AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
 AND public.epms_employee_role_active(p_user,'HUMAN_RESOURCES')
 AND EXISTS(SELECT 1 FROM public.security_role_permissions rp JOIN public.security_permissions sp USING(permission_id)
 WHERE rp.role_id=r.role_id AND sp.code='PERSONNEL_MANAGE' AND sp.is_active));
$$;
CREATE OR REPLACE FUNCTION public.epms_employee_security_active_position(p_user uuid) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT p.position_code FROM public.employee_security_positions p JOIN public.users u ON u.user_id=p.user_id
 JOIN public.security_user_roles a ON a.assignment_id=p.assignment_id AND a.user_id=u.user_id
 JOIN public.security_roles r USING(role_id) JOIN public.departments d ON d.department_id=p.department_id
 WHERE p.user_id=p_user AND public.epms_employee_job_code(p_user)=p.position_code AND p.department_id=u.department_id AND p.organization_id=u.organization_id
 AND u.employment_status='ACTIVE' AND d.is_active AND NOT d.is_archived
 AND r.code=CASE WHEN p.position_code IN ('AUDITOR','AUDITING_MANAGER') THEN 'AUDITOR' ELSE 'CYBERSECURITY' END
 AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
 AND public.epms_employee_role_active(p_user,r.code);
$$;
CREATE OR REPLACE FUNCTION public.epms_employee_official_edit(p_actor uuid,p_target uuid,p_body text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_status text:='DENIED'; v_data jsonb; v_version bigint;
 v_current bigint; v_department uuid; v_supervisor uuid; v_start date; v_reason text;
 v_key text; v_valid boolean; v_new_version bigint; v_current_department uuid; v_current_job_title text;
BEGIN
 IF p_actor IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid actor'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 BEGIN v_org:=public.epms_employee_personnel_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL; END;
 IF v_org IS NOT NULL AND p_target IS NOT NULL AND p_target<>p_actor THEN
  SELECT u.version,u.department_id,u.job_title INTO v_current,v_current_department,v_current_job_title FROM public.users u JOIN public.account_types a
   ON a.account_type_id=u.account_type_id WHERE u.user_id=p_target AND u.organization_id=v_org
   AND NOT u.is_archived AND a.code='HUMAN' AND a.is_active FOR UPDATE OF u;
  IF FOUND THEN
   v_status:='INVALID';
   BEGIN
    IF p_body IS NOT NULL AND octet_length(p_body)<=12000 THEN
     v_data:=p_body::jsonb;
     v_valid:=jsonb_typeof(v_data)='object';
     IF v_valid THEN
      v_valid:=v_data ?& ARRAY['version','firstName','lastName','employeeNumber','departmentId',
       'supervisorUserId','jobTitle','workPhone','workPhoneExtension','employmentStartDate','employmentType','reason']
       AND (SELECT count(*) FROM jsonb_object_keys(v_data))=12
       AND jsonb_typeof(v_data->'version')='number'
       AND (v_data->>'version') ~ '^[0-9]+$';
      FOREACH v_key IN ARRAY ARRAY['firstName','lastName','employeeNumber','departmentId',
       'supervisorUserId','jobTitle','workPhone','workPhoneExtension','employmentStartDate','employmentType','reason'] LOOP
       v_valid:=v_valid AND jsonb_typeof(v_data->v_key) IN ('string','null');
      END LOOP;
     END IF;
     IF v_valid THEN
      v_version:=(v_data->>'version')::bigint;
      v_reason:=btrim(v_data->>'reason');
      v_department:=nullif(v_data->>'departmentId','')::uuid;
      v_supervisor:=nullif(v_data->>'supervisorUserId','')::uuid;
      IF v_data->>'employmentStartDate' IS NOT NULL THEN
       IF (v_data->>'employmentStartDate') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN
        RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid date'; END IF;
       v_start:=(v_data->>'employmentStartDate')::date;
      END IF;
      v_valid:=coalesce(length(btrim(v_data->>'firstName')) BETWEEN 1 AND 100,false)
       AND coalesce(length(btrim(v_data->>'lastName')) BETWEEN 1 AND 100,false)
       AND coalesce(length(v_reason) BETWEEN 1 AND 500,false)
       AND coalesce(length(v_data->>'employeeNumber'),0)<=50
       AND coalesce(length(v_data->>'jobTitle'),0)<=150
       AND coalesce(length(v_data->>'workPhone'),0)<=50
       AND coalesce(length(v_data->>'workPhoneExtension'),0)<=20
       AND coalesce(length(v_data->>'employmentType'),0)<=50;
      IF v_valid THEN
       IF v_version<>v_current THEN v_status:='CONFLICT';
       ELSIF v_department IS DISTINCT FROM v_current_department
        OR nullif(btrim(v_data->>'jobTitle'),'') IS DISTINCT FROM v_current_job_title THEN v_status:='INVALID';
       ELSIF (v_department IS NULL OR EXISTS (SELECT 1 FROM public.departments d
          WHERE d.department_id=v_department AND d.organization_id=v_org AND d.is_active AND NOT d.is_archived))
        AND (v_supervisor IS NULL OR EXISTS (SELECT 1 FROM public.users s JOIN public.account_types a
          ON a.account_type_id=s.account_type_id WHERE s.user_id=v_supervisor AND s.organization_id=v_org
          AND s.is_active AND NOT s.is_archived AND a.code='HUMAN' AND a.is_active))
        AND NOT EXISTS (WITH RECURSIVE chain(user_id) AS (
          SELECT v_supervisor WHERE v_supervisor IS NOT NULL UNION
          SELECT s.supervisor_user_id FROM chain c JOIN public.users s ON s.user_id=c.user_id
          WHERE s.organization_id=v_org AND s.supervisor_user_id IS NOT NULL)
          SELECT 1 FROM chain WHERE user_id=p_target) THEN
        UPDATE public.users SET first_name=btrim(v_data->>'firstName'),last_name=btrim(v_data->>'lastName'),
         employee_number=nullif(btrim(v_data->>'employeeNumber'),''),
         supervisor_user_id=v_supervisor,
         work_phone=nullif(btrim(v_data->>'workPhone'),''),
         work_phone_extension=nullif(btrim(v_data->>'workPhoneExtension'),''),employment_start_date=v_start,
         employment_type=nullif(btrim(v_data->>'employmentType'),''),
         updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1
         WHERE user_id=p_target AND organization_id=v_org AND version=v_current
         RETURNING version INTO v_new_version;
        IF FOUND THEN v_status:='GRANTED'; ELSE v_status:='CONFLICT'; END IF;
       END IF;
      END IF;
     END IF;
    END IF;
   EXCEPTION WHEN unique_violation THEN v_status:='CONFLICT';
    WHEN data_exception OR integrity_constraint_violation THEN v_status:='INVALID';
   END;
  END IF;
 END IF;
 INSERT INTO public.employee_official_change_history(actor_user_id,target_user_id,operation,outcome,
  previous_version,resulting_version,reason)
 VALUES(p_actor,p_target,'EDIT',v_status,CASE WHEN v_status='GRANTED' THEN v_current END,
  CASE WHEN v_status='GRANTED' THEN v_new_version END,CASE WHEN v_status='GRANTED' THEN v_reason END);
 RETURN v_status;
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_onboard(p_actor uuid,p_body text,p_hash text,p_photo bytea) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_type uuid; v_user uuid; v_role uuid; v_assignment uuid; v_team uuid;
 v_dept uuid; v_supervisor uuid; v_membership uuid; v_data jsonb; v_official jsonb;
 v_identity jsonb; v_personal jsonb; v_email text; v_reason text; v_number text;
 v_code text:='DENIED'; v_stage text:='INVALID'; v_admin boolean:=false;
BEGIN
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 BEGIN v_org:=public.epms_employee_personnel_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL; END;
 IF v_org IS NOT NULL THEN
  -- All business writes and success audit events occur in this exception subtransaction.
  -- Any rejection rolls back the account, credential, MEMBER assignment, profile and optional membership.
  BEGIN
   IF p_body IS NULL OR octet_length(p_body)>24000 OR p_hash IS NULL
    OR length(p_hash) NOT BETWEEN 50 AND 500 OR p_hash NOT LIKE '$argon2id$%' THEN
    RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid onboarding data'; END IF;
   v_data:=p_body::jsonb;
   IF jsonb_typeof(v_data) IS DISTINCT FROM 'object' OR NOT (v_data ?& ARRAY[
    'email','reason','official','identity','personal','teamId'])
    OR (SELECT count(*) FROM jsonb_object_keys(v_data))<>6
    OR jsonb_typeof(v_data->'email') IS DISTINCT FROM 'string'
    OR jsonb_typeof(v_data->'reason') IS DISTINCT FROM 'string'
    OR jsonb_typeof(v_data->'official') IS DISTINCT FROM 'object'
    OR jsonb_typeof(v_data->'identity') IS DISTINCT FROM 'object'
    OR jsonb_typeof(v_data->'personal') IS DISTINCT FROM 'object'
    OR jsonb_typeof(v_data->'teamId') NOT IN ('string','null') THEN
    RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid onboarding fields'; END IF;
   v_email:=lower(btrim(v_data->>'email')); v_reason:=btrim(v_data->>'reason');
   v_official:=v_data->'official'; v_identity:=v_data->'identity'; v_personal:=v_data->'personal';
   IF NOT (v_official ?& ARRAY['firstName','lastName','employeeNumber','departmentId','supervisorUserId',
      'jobTitle','workPhone','workPhoneExtension','employmentStartDate','employmentType'])
    OR (SELECT count(*) FROM jsonb_object_keys(v_official))<>10
    OR NOT (v_identity ?& ARRAY['middleName','dateOfBirth'])
    OR (SELECT count(*) FROM jsonb_object_keys(v_identity))<>2
    OR coalesce(length(btrim(v_official->>'firstName')),0) NOT BETWEEN 1 AND 100
    OR coalesce(length(btrim(v_official->>'lastName')),0) NOT BETWEEN 1 AND 100
    OR length(v_reason) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid employee identity or reason'; END IF;
   IF NOT public.epms_employee_work_email_valid(v_email) THEN
    v_stage:='EMAIL_INVALID'; RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid work email'; END IF;
   IF EXISTS (SELECT 1 FROM public.users WHERE organization_id=v_org AND lower(email)=v_email) THEN
    v_stage:='DUPLICATE_EMAIL'; RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Duplicate work email'; END IF;
   v_number:=nullif(btrim(v_official->>'employeeNumber'),'');
   IF v_number IS NOT NULL AND EXISTS (SELECT 1 FROM public.users
    WHERE organization_id=v_org AND lower(employee_number)=lower(v_number)) THEN
    v_stage:='DUPLICATE_EMPLOYEE_NUMBER'; RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Duplicate employee number'; END IF;
   v_stage:='OFFICIAL_INVALID';
   IF nullif(btrim(v_official->>'departmentId'),'') IS NOT NULL
    OR nullif(btrim(v_official->>'jobTitle'),'') IS NOT NULL
    OR nullif(btrim(v_data->>'teamId'),'') IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='New employees enter General Employee Pool'; END IF;
   v_stage:='DEPARTMENT_UNAVAILABLE'; v_dept:=(v_official->>'departmentId')::uuid;
   IF v_dept IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.departments
    WHERE department_id=v_dept AND organization_id=v_org AND is_active AND NOT is_archived) THEN
    RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Department unavailable'; END IF;
   v_stage:='SUPERVISOR_UNAVAILABLE'; v_supervisor:=(v_official->>'supervisorUserId')::uuid;
   IF v_supervisor IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.users u
    JOIN public.account_types a USING(account_type_id) WHERE u.user_id=v_supervisor AND u.organization_id=v_org
     AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' AND a.is_active) THEN
    RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Supervisor unavailable'; END IF;
   v_stage:='TEAM_UNAVAILABLE'; v_team:=(v_data->>'teamId')::uuid;
   BEGIN PERFORM public.epms_user_provisioning_authority(p_actor); v_admin:=true;
   EXCEPTION WHEN insufficient_privilege THEN v_admin:=false; END;
   IF v_team IS NOT NULL THEN
    IF NOT v_admin THEN v_stage:='TEAM_DENIED';
     RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Team assignment requires independent authority'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.teams WHERE team_id=v_team AND organization_id=v_org
      AND NOT is_archived AND lifecycle_status IN ('ACTIVE','PENDING_SETUP')) THEN
     RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Team unavailable'; END IF;
   END IF;
   v_stage:='PROVISIONING_UNAVAILABLE';
   IF v_admin THEN
    v_user:=public.epms_user_provision_member(p_actor,v_official->>'firstName',v_official->>'lastName',
     v_email,p_hash,v_reason);
   ELSE
    -- HR may create only a NEW HUMAN account with the fixed MEMBER role. No general role-assignment capability.
    SELECT account_type_id INTO STRICT v_type FROM public.account_types WHERE code='HUMAN' AND is_active;
    SELECT role_id INTO STRICT v_role FROM public.security_roles WHERE code='MEMBER' AND is_active;
    INSERT INTO public.users(organization_id,account_type_id,first_name,last_name,email,
     created_by_user_id,updated_by_user_id) VALUES(v_org,v_type,btrim(v_official->>'firstName'),
     btrim(v_official->>'lastName'),v_email,p_actor,p_actor) RETURNING user_id INTO v_user;
    INSERT INTO public.user_credentials(user_id,password_hash,password_algorithm_code,must_change_password)
     VALUES(v_user,p_hash,'ARGON2ID',true);
    INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
     VALUES(v_user,v_role,p_actor) RETURNING assignment_id INTO v_assignment;
    INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
     VALUES(v_assignment,v_user,p_actor,'GRANT',v_reason);
   END IF;
   v_stage:='OFFICIAL_INVALID';
   IF public.epms_employee_official_edit(p_actor,v_user,(v_official ||
      jsonb_build_object('version',0,'reason',v_reason))::text) IS DISTINCT FROM 'GRANTED' THEN
    RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Official information rejected'; END IF;
   v_stage:='IDENTITY_INVALID';
   IF public.epms_employee_identity_edit(p_actor,v_user,(v_identity ||
      jsonb_build_object('version',0,'reason',v_reason))::text) IS DISTINCT FROM 'GRANTED' THEN
    RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Identity information rejected'; END IF;
   v_stage:='PERSONAL_INVALID';
   IF public.epms_employee_personal_edit(p_actor,v_user,
      jsonb_build_object('version',0,'details',v_personal)::text) IS DISTINCT FROM 'GRANTED' THEN
    RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Personal information rejected'; END IF;
   IF p_photo IS NOT NULL THEN
    v_stage:='PHOTO_INVALID';
    IF public.epms_employee_photo_save(p_actor,v_user,1,p_photo,false,NULL) IS DISTINCT FROM 'GRANTED' THEN
     RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Profile photo rejected'; END IF;
   END IF;
   IF v_team IS NOT NULL THEN
    v_stage:='TEAM_UNAVAILABLE';
    -- Do not put private onboarding notes in Team history.
    v_membership:=public.epms_team_command_join_member_organizational(p_actor,v_team,v_user,'Employee onboarding');
    IF v_membership IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Team assignment rejected'; END IF;
   END IF;
   v_code:='CREATED';
  EXCEPTION WHEN unique_violation THEN
   v_user:=NULL; v_code:=CASE WHEN v_stage='PROVISIONING_UNAVAILABLE' THEN 'DUPLICATE_EMAIL' ELSE v_stage END;
  WHEN data_exception OR integrity_constraint_violation OR raise_exception OR insufficient_privilege OR no_data_found THEN
   v_user:=NULL; v_code:=v_stage;
  END;
 END IF;
 INSERT INTO public.employee_onboarding_history(actor_user_id,target_user_id,outcome,reason)
 VALUES(p_actor,v_user,v_code,CASE WHEN v_code='CREATED' THEN v_reason END);
 RETURN CASE WHEN v_code='CREATED' THEN 'CREATED:'||v_user::text ELSE v_code END;
END $$;

CREATE FUNCTION public.epms_employee_job_grant_role(p_actor uuid,p_target uuid,p_role text,p_reason text)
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
 IF public.epms_employee_security_position(p_target) IS NOT NULL THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Remove security departmental appointment before assigning another role';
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
 IF p_role IN ('CYBERSECURITY','AUDITOR') THEN
  RETURN public.epms_security_appointment_apply(p_actor,p_target,
   (SELECT version FROM public.users WHERE user_id=p_target),
   CASE p_role WHEN 'CYBERSECURITY' THEN 'CYBERSECURITY_ANALYST' ELSE 'AUDITOR' END,p_reason,false);
 END IF;
 INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
 VALUES(p_target,v_role,p_actor) RETURNING assignment_id INTO v_assignment;
 INSERT INTO public.security_role_assignment_history
 (assignment_id,target_user_id,actor_user_id,action,reason)
 VALUES(v_assignment,p_target,p_actor,'GRANT',btrim(p_reason));
 RETURN v_assignment;
END $$;
ALTER FUNCTION public.epms_employee_job_grant_role(uuid,uuid,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_job_grant_role(uuid,uuid,text,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE FUNCTION public.epms_employee_job_revoke_role(p_actor uuid,p_assignment uuid,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_target uuid; v_role text; v_priv text; v_result uuid; s record;
BEGIN
 IF p_actor IS NULL OR p_assignment IS NULL OR p_reason IS NULL
 OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
 THEN RAISE EXCEPTION 'invalid RBAC revocation request'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(1832,12);
 SELECT a.user_id,r.code INTO v_target,v_role FROM public.security_user_roles a
 JOIN public.security_roles r ON r.role_id=a.role_id
 WHERE a.assignment_id=p_assignment AND a.revoked_at IS NULL;
 IF v_target IS NOT NULL THEN PERFORM pg_advisory_xact_lock(hashtextextended(v_target::text,82302026)); END IF;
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
 IF EXISTS(SELECT 1 FROM public.employee_security_positions WHERE assignment_id=p_assignment) THEN
  RETURN public.epms_security_appointment_apply(p_actor,v_target,
   (SELECT version FROM public.users WHERE user_id=v_target),'NONE',p_reason,false);
 END IF;
 UPDATE public.security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id=p_actor
 WHERE assignment_id=p_assignment AND revoked_at IS NULL RETURNING assignment_id INTO v_result;
 INSERT INTO public.security_role_assignment_history
 (assignment_id,target_user_id,actor_user_id,action,reason)
 VALUES(v_result,v_target,p_actor,'REVOKE',btrim(p_reason));
 PERFORM public.epms_project_reconcile_management_security(p_actor,v_target,v_result,'ROLE',true,p_reason);
 FOR s IN SELECT session_id FROM public.user_auth_sessions WHERE user_id=v_target AND revoked_at IS NULL ORDER BY session_id LOOP
  PERFORM public.epms_auth_revoke_internal(s.session_id,'SECURITY_EVENT');
 END LOOP;
 RETURN v_result;
END $$;
ALTER FUNCTION public.epms_employee_job_revoke_role(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_job_revoke_role(uuid,uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

-- Compatibility entry points use the same job and scoped-appointment boundaries.
-- No generic operation assigns a department or bypasses a protected job change.
CREATE OR REPLACE FUNCTION public.epms_rbac_assign_role(p_actor uuid,p_target uuid,p_role text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_version bigint; v_job text; v_result uuid; v_status text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT t.version INTO v_version FROM public.users a JOIN public.users t ON t.organization_id=a.organization_id
 WHERE a.user_id=p_actor AND t.user_id=p_target;
 IF NOT FOUND OR p_actor=p_target THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Role assignment outside authorized organization'; END IF;
 IF p_role='MEMBER' THEN
  RETURN public.epms_employee_job_grant_role(p_actor,p_target,p_role,p_reason);
 ELSIF p_role IN ('CYBERSECURITY','AUDITOR') THEN
  IF public.epms_employee_job_code(p_target) IS NOT NULL THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Remove current job before granting a different role'; END IF;
  -- The previous protected compatibility endpoint maps CYBERSECURITY to Specialist, never Manager.
  RETURN public.epms_security_appointment_apply(p_actor,p_target,v_version,
   CASE p_role WHEN 'CYBERSECURITY' THEN 'CYBERSECURITY_ANALYST' ELSE 'AUDITOR' END,p_reason,false);
 ELSIF p_role NOT IN ('SYSTEM_ADMIN','ORG_ADMIN','PROJECT_MANAGER','VIEWER') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Use protected departmental or scoped appointment'; END IF;
 v_job:=public.epms_employee_job_code(p_target);
 IF v_job IS NULL THEN
  v_status:=public.epms_employee_job_change(p_actor,p_target,v_version,p_role,p_reason);
  IF v_status<>'GRANTED' THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Protected job assignment rejected'; END IF;
 ELSIF v_job=p_role AND p_role='PROJECT_MANAGER' THEN
  -- Explicit restoration of previously revoked PM authority does not create a new job or scope.
  -- The role grant and original project appointment still need their independent authorization.
  IF NOT EXISTS(SELECT 1 FROM public.users WHERE user_id=p_target AND is_active AND NOT is_archived
    AND NOT security_restricted AND employment_status='ACTIVE') THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Employee not eligible'; END IF;
  v_result:=public.epms_employee_job_grant_role(p_actor,p_target,p_role,p_reason);
  PERFORM public.epms_employee_job_project_appointment(p_actor,p_target,
    (SELECT organization_id FROM public.users WHERE user_id=p_target),
    (SELECT department_id FROM public.users WHERE user_id=p_target),p_role,p_reason);
  RETURN v_result;
 ELSE
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Remove current job before granting a different role';
 END IF;
 SELECT x.assignment_id INTO STRICT v_result FROM public.security_user_roles x JOIN public.security_roles r USING(role_id)
 WHERE x.user_id=p_target AND r.code=p_role AND x.revoked_at IS NULL;
 RETURN v_result;
END $$;
CREATE OR REPLACE FUNCTION public.epms_rbac_revoke_role(p_actor uuid,p_assignment uuid,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_target uuid; v_role text; v_version bigint; v_job text; v_status text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT x.user_id,r.code,t.version INTO v_target,v_role,v_version
 FROM public.security_user_roles x JOIN public.security_roles r USING(role_id)
 JOIN public.users t ON t.user_id=x.user_id JOIN public.users a ON a.organization_id=t.organization_id
 WHERE x.assignment_id=p_assignment AND a.user_id=p_actor AND x.revoked_at IS NULL;
 IF NOT FOUND OR p_actor=v_target THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Role revocation outside authorized organization'; END IF;
 v_job:=public.epms_employee_job_code(v_target);
 IF v_role IN ('SYSTEM_ADMIN','ORG_ADMIN','VIEWER') AND v_job=v_role THEN
  v_status:=public.epms_employee_job_change(p_actor,v_target,v_version,'NONE',p_reason);
  IF v_status<>'GRANTED' THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Protected job removal rejected'; END IF;
  RETURN p_assignment;
 ELSIF v_role IN ('PROJECT_MANAGER','PROJECT_ASSURANCE_DELIVERY_MANAGER','TEAM_LEAD','MEMBER','AUDITOR','CYBERSECURITY') THEN
  -- Emergency/scoped revocation must remain available. Existing protected role reconciliation
  -- closes dependent authority; retaining a primary job does not restore the revoked role.
  RETURN public.epms_employee_job_revoke_role(p_actor,p_assignment,p_reason);
 END IF;
 RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Use protected job removal';
END $$;
-- The job catalog and scoped role grants remain separate. No blanket TEAM_LEAD or PAD
-- manager grant is made here. Existing protected appointments must still establish scope.
CREATE FUNCTION public.epms_employee_job_change(p_actor uuid,p_target uuid,p_version bigint,p_job text,p_reason text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u public.users%ROWTYPE; v_org uuid; v_current text; v_requested text; v_role text;
 v_assignment uuid; v_status text:='DENIED'; v_authorized boolean;
BEGIN
 IF p_actor IS NULL OR p_target IS NULL THEN RETURN 'INVALID'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
 SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
 SELECT * INTO u FROM public.users WHERE user_id=p_target AND organization_id=v_org AND NOT is_archived
  AND EXISTS(SELECT 1 FROM public.account_types a WHERE a.account_type_id=users.account_type_id AND a.code='HUMAN' AND a.is_active)
  FOR UPDATE;
 IF FOUND AND p_actor IS DISTINCT FROM p_target THEN
  v_current:=public.epms_employee_job_code(p_target);
  v_requested:=nullif(p_job,'NONE');
  -- HR/security job commands retain their distinct authorization and specialized policy.
  v_authorized:=CASE WHEN coalesce(v_current,v_requested) IN ('SYSTEM_ADMIN','ORG_ADMIN')
   THEN public.epms_employee_role_active(p_actor,'SYSTEM_ADMIN')
   ELSE (public.epms_employee_role_active(p_actor,'ORG_ADMIN')
    OR public.epms_employee_role_active(p_actor,'SYSTEM_ADMIN')) END;
  IF NOT v_authorized THEN v_status:='DENIED';
  ELSIF p_version IS DISTINCT FROM u.version THEN v_status:='CONFLICT';
  ELSIF p_job IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
    OR (v_requested IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.employee_job_catalog WHERE job_code=v_requested))
   THEN v_status:='INVALID';
  ELSIF v_current IN ('HR_MANAGER','HR_GENERALIST','CYBERSECURITY_MANAGER','CYBERSECURITY_ANALYST','AUDITING_MANAGER','AUDITOR')
   OR v_requested IN ('HR_MANAGER','HR_GENERALIST','CYBERSECURITY_MANAGER','CYBERSECURITY_ANALYST','AUDITING_MANAGER','AUDITOR')
   THEN v_status:='DENIED';
  ELSIF NOT u.is_active OR u.security_restricted OR u.employment_status<>'ACTIVE' THEN v_status:='CONFLICT';
  ELSIF v_current IS NOT NULL AND v_requested IS NOT NULL THEN v_status:='CONFLICT';
  ELSIF v_current IS NULL AND v_requested IS NULL THEN v_status:='CONFLICT';
  ELSIF v_requested IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.departments d
   JOIN public.employee_job_catalog c ON c.department_code=d.department_code
   WHERE d.department_id=u.department_id AND d.organization_id=v_org AND c.job_code=v_requested)
   THEN v_status:='CONFLICT';
  ELSIF EXISTS(SELECT 1 FROM public.team_memberships m WHERE m.user_id=p_target AND m.left_at IS NULL)
   OR EXISTS(SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=p_target AND m.ended_at IS NULL)
   OR EXISTS(SELECT 1 FROM public.task_assignments t WHERE t.user_id=p_target AND t.unassigned_at IS NULL)
   THEN v_status:='CONFLICT';
  ELSIF v_current IS NULL AND EXISTS(SELECT 1 FROM public.security_user_roles x JOIN public.security_roles r USING(role_id)
   WHERE x.user_id=p_target AND x.revoked_at IS NULL AND r.code<>'MEMBER') THEN v_status:='CONFLICT';
  ELSE
   BEGIN
    IF v_requested IS NOT NULL THEN
     -- The job is inserted before a role grant so the role guard can verify its provenance.
     PERFORM public.epms_employee_job_project_appointment(p_actor,p_target,v_org,u.department_id,v_requested,p_reason);
     v_role:=CASE WHEN v_requested IN ('SYSTEM_ADMIN','ORG_ADMIN','PROJECT_MANAGER','VIEWER') THEN v_requested
      WHEN v_requested IN ('MEMBER','PAD_TEAM_MEMBER','TEAM_LEAD','PAD_TEAM_LEAD') THEN 'MEMBER' END;
     IF v_role IS NOT NULL AND NOT public.epms_employee_role_active(p_target,v_role) THEN
      PERFORM public.epms_employee_job_grant_role(p_actor,p_target,v_role,p_reason);
     END IF;
    ELSE
     -- Keep baseline MEMBER for account access. Revoke non-baseline grants only through
     -- the original role revocation checks, including the final System Administrator guard.
     v_role:=CASE WHEN v_current IN ('SYSTEM_ADMIN','ORG_ADMIN','PROJECT_MANAGER','VIEWER') THEN v_current
      WHEN v_current='PAD_MANAGER' THEN 'PROJECT_ASSURANCE_DELIVERY_MANAGER'
      WHEN v_current IN ('TEAM_LEAD','PAD_TEAM_LEAD') THEN 'TEAM_LEAD' END;
     SELECT x.assignment_id INTO v_assignment FROM public.security_user_roles x JOIN public.security_roles r USING(role_id)
      WHERE x.user_id=p_target AND x.revoked_at IS NULL AND r.code=v_role;
     IF v_assignment IS NOT NULL THEN
      PERFORM public.epms_employee_job_revoke_role(p_actor,v_assignment,p_reason);
     END IF;
     PERFORM public.epms_employee_job_project_appointment(p_actor,p_target,v_org,u.department_id,NULL,p_reason);
    END IF;
    UPDATE public.users SET job_title=(SELECT display_name FROM public.employee_job_catalog WHERE job_code=v_requested),
     updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1 WHERE user_id=p_target;
    v_status:='GRANTED';
   EXCEPTION WHEN insufficient_privilege THEN v_status:='DENIED';
    WHEN check_violation OR unique_violation OR raise_exception THEN v_status:='CONFLICT';
   END;
  END IF;
 END IF;
 IF v_status<>'GRANTED' THEN
  INSERT INTO public.employee_job_assignment_history(actor_user_id,target_user_id,department_id,previous_job_code,job_code,outcome,reason)
   VALUES(p_actor,p_target,u.department_id,v_current,v_requested,v_status,NULL);
 END IF;
 RETURN v_status;
END $$;
ALTER FUNCTION public.epms_employee_job_change(uuid,uuid,bigint,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_job_change(uuid,uuid,bigint,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_job_change(uuid,uuid,bigint,text,text) TO epms_rbac_runtime;
-- Existing protected project and team writers still enforce their original scoped provenance.
-- Reject nonmatching job grants in those writers; revocations and historical records are unaffected.
CREATE FUNCTION public.epms_employee_scoped_role_job_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_role text; v_job text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT code INTO v_role FROM public.security_roles WHERE role_id=NEW.role_id;
 v_job:=public.epms_employee_job_code(NEW.user_id);
 IF (v_role='PROJECT_MANAGER' AND v_job IS DISTINCT FROM 'PROJECT_MANAGER')
 OR (v_role='PROJECT_ASSURANCE_DELIVERY_MANAGER' AND v_job IS DISTINCT FROM 'PAD_MANAGER')
 OR (v_role='TEAM_LEAD' AND coalesce(v_job,'') NOT IN ('TEAM_LEAD','PAD_TEAM_LEAD')
  AND NOT (v_job='PAD_MANAGER' AND NEW.grant_team_event_id IS NOT NULL)
  AND NOT (coalesce(v_job,'') IN ('MEMBER','PAD_TEAM_MEMBER') AND NEW.granted_by_user_id IS NULL
   AND EXISTS(SELECT 1 FROM public.team_operation_events e JOIN public.team_leadership_alternates a
    ON a.team_id=e.team_id AND a.user_id=NEW.user_id AND a.revoked_at IS NULL
    WHERE e.event_id=NEW.grant_team_event_id AND e.operation='EMERGENCY'))) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Scoped role requires matching departmental job';
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_employee_scoped_role_job_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_scoped_role_job_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_employee_scoped_role_job_guard BEFORE INSERT ON public.security_user_roles
 FOR EACH ROW EXECUTE FUNCTION public.epms_employee_scoped_role_job_guard();

CREATE OR REPLACE FUNCTION public.epms_employee_initial_access_restricted(p_user uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  LEFT JOIN public.employee_job_assignments j ON j.user_id=u.user_id
  WHERE u.user_id=p_user AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' AND a.is_active
  AND NOT coalesce(CASE j.job_code
   WHEN 'SYSTEM_ADMIN' THEN public.epms_employee_role_active(u.user_id,'SYSTEM_ADMIN')
   WHEN 'ORG_ADMIN' THEN public.epms_employee_role_active(u.user_id,'ORG_ADMIN')
   WHEN 'PROJECT_MANAGER' THEN public.epms_employee_role_active(u.user_id,'PROJECT_MANAGER')
   WHEN 'VIEWER' THEN public.epms_employee_role_active(u.user_id,'VIEWER')
   WHEN 'HR_MANAGER' THEN public.epms_employee_hr_active(u.user_id)
   WHEN 'HR_GENERALIST' THEN public.epms_employee_hr_active(u.user_id)
   WHEN 'CYBERSECURITY_MANAGER' THEN public.epms_employee_security_active_position(u.user_id)='CYBERSECURITY_MANAGER'
   WHEN 'CYBERSECURITY_ANALYST' THEN public.epms_employee_security_active_position(u.user_id)='CYBERSECURITY_ANALYST'
   WHEN 'AUDITING_MANAGER' THEN public.epms_employee_security_active_position(u.user_id)='AUDITING_MANAGER'
   WHEN 'AUDITOR' THEN public.epms_employee_security_active_position(u.user_id)='AUDITOR'
   WHEN 'PAD_MANAGER' THEN public.epms_employee_role_active(u.user_id,'PROJECT_ASSURANCE_DELIVERY_MANAGER')
   ELSE j.job_code IN ('MEMBER','PAD_TEAM_MEMBER','TEAM_LEAD','PAD_TEAM_LEAD')
    AND (public.epms_employee_role_active(u.user_id,'MEMBER') OR public.epms_employee_role_active(u.user_id,'TEAM_LEAD'))
    AND (EXISTS(SELECT 1 FROM public.team_memberships m JOIN public.teams t
     ON t.team_id=m.team_id AND t.organization_id=m.organization_id
     WHERE m.user_id=u.user_id AND m.organization_id=u.organization_id AND m.left_at IS NULL AND NOT t.is_archived)
    OR (j.job_code='MEMBER' AND EXISTS(SELECT 1 FROM public.projects p
     JOIN LATERAL (SELECT h.recipient_user_id FROM public.project_acceptance_recipient_history h
      WHERE h.project_id=p.project_id ORDER BY h.project_version DESC LIMIT 1) recipient ON true
     WHERE p.organization_id=u.organization_id AND recipient.recipient_user_id=u.user_id
      AND public.epms_project_recipient_eligible(u.user_id,p.project_id))))
   END,false));
$$;
-- The original one-time CLI bootstrap is the only self-appointment exception.
-- Its separate restricted owner invokes this helper after the original protected grant.
GRANT SELECT ON public.security_bootstrap_state TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_employee_job_bootstrap(p_user uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_department uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF NOT EXISTS(SELECT 1 FROM public.security_bootstrap_state WHERE singleton_id=1
  AND completed_at IS NULL AND administrator_user_id IS NULL)
 OR NOT EXISTS(SELECT 1 FROM public.security_user_roles x JOIN public.security_roles r USING(role_id)
  WHERE x.user_id=p_user AND x.granted_by_user_id=p_user AND x.revoked_at IS NULL AND r.code='SYSTEM_ADMIN')
 OR EXISTS(SELECT 1 FROM public.employee_job_assignments WHERE user_id=p_user) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Initial administrator job bootstrap denied';
 END IF;
 SELECT organization_id INTO STRICT v_org FROM public.users WHERE user_id=p_user AND is_active AND NOT is_archived;
 SELECT department_id INTO STRICT v_department FROM public.departments WHERE organization_id=v_org AND department_code='MANAGEMENT';
 UPDATE public.users SET department_id=v_department,job_title='System Administrator',version=version+1,
  updated_at=clock_timestamp(),updated_by_user_id=p_user WHERE user_id=p_user;
 PERFORM public.epms_employee_job_project_appointment(p_user,p_user,v_org,v_department,'SYSTEM_ADMIN','Initial System Administrator CLI bootstrap');
END $$;
ALTER FUNCTION public.epms_employee_job_bootstrap(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_job_bootstrap(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_job_bootstrap(uuid) TO epms_bootstrap_owner;

CREATE OR REPLACE FUNCTION public.epms_bootstrap_initial_admin(
 p_first_name text, p_last_name text, p_email text, p_argon2id_hash text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_account uuid; v_role uuid; v_user uuid; v_assignment uuid;
BEGIN
 PERFORM pg_catalog.pg_advisory_xact_lock(1832,12);
 IF NOT EXISTS (SELECT 1 FROM public.security_bootstrap_state
   WHERE singleton_id=1 AND completed_at IS NULL AND administrator_user_id IS NULL)
 THEN RAISE EXCEPTION 'initial administrator bootstrap is unavailable'; END IF;
 IF EXISTS (SELECT 1 FROM public.security_user_roles a
   JOIN public.security_roles r ON r.role_id=a.role_id
   WHERE r.code='SYSTEM_ADMIN' AND a.revoked_at IS NULL)
 THEN RAISE EXCEPTION 'SYSTEM_ADMIN assignment already exists'; END IF;
 IF p_first_name IS NULL OR length(btrim(p_first_name)) NOT BETWEEN 1 AND 100
   OR p_last_name IS NULL OR length(btrim(p_last_name)) NOT BETWEEN 1 AND 100
   OR p_email IS NULL OR length(btrim(p_email)) NOT BETWEEN 3 AND 320
   OR p_email !~ '^[^[:space:]@]+@[^[:space:]@]+$'
   OR p_argon2id_hash IS NULL OR length(p_argon2id_hash) NOT BETWEEN 50 AND 500
   OR p_argon2id_hash NOT LIKE '$argon2id$%'
 THEN RAISE EXCEPTION 'invalid bootstrap input'; END IF;
 SELECT organization_id INTO v_org FROM public.organizations WHERE is_active;
 IF v_org IS NULL THEN RAISE EXCEPTION 'active organization required'; END IF;
 SELECT account_type_id INTO v_account FROM public.account_types
   WHERE code='HUMAN' AND is_active;
 IF v_account IS NULL THEN RAISE EXCEPTION 'active HUMAN account type required'; END IF;
 SELECT role_id INTO v_role FROM public.security_roles
   WHERE code='SYSTEM_ADMIN' AND is_active;
 IF v_role IS NULL THEN RAISE EXCEPTION 'active SYSTEM_ADMIN role required'; END IF;
 INSERT INTO public.users(organization_id,account_type_id,first_name,last_name,email)
 VALUES(v_org,v_account,btrim(p_first_name),btrim(p_last_name),btrim(p_email))
 RETURNING user_id INTO v_user;
 INSERT INTO public.user_credentials(user_id,password_hash,password_algorithm_code,
 must_change_password) VALUES(v_user,p_argon2id_hash,'ARGON2ID',false);
 INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
 VALUES(v_user,v_role,v_user) RETURNING assignment_id INTO v_assignment;
 INSERT INTO public.security_role_assignment_history
 (assignment_id,target_user_id,actor_user_id,action,reason)
 VALUES(v_assignment,v_user,v_user,'GRANT','Initial SYSTEM_ADMIN CLI bootstrap');
 PERFORM public.epms_employee_job_bootstrap(v_user);
 UPDATE public.security_bootstrap_state SET completed_at=clock_timestamp(),
 administrator_user_id=v_user WHERE singleton_id=1 AND completed_at IS NULL;
 IF NOT FOUND THEN RAISE EXCEPTION 'bootstrap state transition failed'; END IF;
 INSERT INTO public.security_bootstrap_audit
 (administrator_user_id,assignment_id,event_type,provenance)
 VALUES(v_user,v_assignment,'INITIAL_SYSTEM_ADMIN_CREATED','EXPLICIT_ADMIN_CLI');
 RETURN v_user;
END $$;

CREATE OR REPLACE FUNCTION public.epms_team_disable_account_internal(p_actor uuid,p_target uuid,p_type text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE
 v_org uuid; v_event uuid; v_operation uuid; v_now timestamptz;
 v_emergency boolean; v_archive boolean; v_end_type text; v_reason_code text;
 l record; m record; r record; s record;
BEGIN
 IF p_actor IS NULL OR p_target IS NULL OR p_actor=p_target OR p_reason IS NULL
 OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 OR p_type IS NULL OR p_type NOT IN
 ('PLANNED_DEACTIVATION','PLANNED_ARCHIVAL','ACCOUNT_SECURITY','EMERGENCY_DEACTIVATION','EMERGENCY_TERMINATION') THEN
  RAISE EXCEPTION 'Invalid account lifecycle request' USING ERRCODE='22023';
 END IF;
 -- Acquire shared RBAC lock before per-user credential lock, before row locks.
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
 SELECT u.organization_id INTO v_org FROM public.users u JOIN public.account_types a USING(account_type_id)
 WHERE u.user_id=p_target AND (u.is_active OR u.security_resume_on_clear) AND NOT u.is_archived AND a.code='HUMAN' FOR NO KEY UPDATE OF u;
 IF v_org IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Active employee unavailable'; END IF;
 v_emergency:=p_type IN ('ACCOUNT_SECURITY','EMERGENCY_DEACTIVATION','EMERGENCY_TERMINATION');
 v_archive:=p_type IN ('PLANNED_ARCHIVAL','EMERGENCY_TERMINATION');
 v_end_type:=CASE WHEN v_archive THEN 'ACCOUNT_ARCHIVED' ELSE 'ACCOUNT_DEACTIVATED' END;
 v_reason_code:=CASE WHEN p_type='ACCOUNT_SECURITY' THEN 'ACCOUNT_SECURITY'
  WHEN p_type='EMERGENCY_TERMINATION' THEN 'EMPLOYMENT_ENDED' ELSE 'ADMINISTRATIVE_DECISION' END;
 INSERT INTO public.team_account_lifecycle_events(organization_id,actor_user_id,target_user_id,event_type,reason)
 VALUES(v_org,p_actor,p_target,p_type,btrim(p_reason)) RETURNING event_id INTO v_event;
 -- Revoke sessions through the existing protected session-before-token operation.
 FOR s IN SELECT session_id FROM public.user_auth_sessions WHERE user_id=p_target AND revoked_at IS NULL ORDER BY session_id LOOP
  PERFORM public.epms_auth_revoke_internal(s.session_id,CASE WHEN v_emergency THEN 'SECURITY_EVENT' ELSE 'ADMIN_REVOKED' END);
 END LOOP;
 -- Close leadership before membership and before disabling the account.
 FOR l IN SELECT a.team_leadership_assignment_id,a.team_id,t.is_active
   FROM public.team_leadership_assignments a JOIN public.teams t USING(team_id)
   WHERE a.user_id=p_target AND a.ended_at IS NULL ORDER BY a.team_id LOOP
  IF v_emergency AND l.is_active THEN
   PERFORM public.epms_team_emergency_succession_internal(p_actor,l.team_id,l.team_leadership_assignment_id,p_type,p_reason);
   SELECT end_event_id INTO STRICT v_operation FROM public.team_leadership_assignments
    WHERE team_leadership_assignment_id=l.team_leadership_assignment_id;
  ELSE
   v_operation:=public.epms_team_record_event(v_org,l.team_id,p_actor,p_target,
      CASE WHEN v_emergency THEN 'EMERGENCY' ELSE 'LEADER_END' END,p_reason);
   PERFORM public.epms_team_close_leadership(l.team_leadership_assignment_id,v_operation);
   IF l.is_active AND NOT public.epms_team_has_eligible_leader(l.team_id) THEN
    RAISE EXCEPTION 'Planned departure requires leadership replacement or prior Team deactivation' USING ERRCODE='23514';
   END IF;
  END IF;
  INSERT INTO public.team_account_operation_links VALUES(v_operation,v_event);
 END LOOP;
 FOR m IN SELECT team_membership_id,team_id FROM public.team_memberships
   WHERE user_id=p_target AND left_at IS NULL ORDER BY team_id LOOP
  v_operation:=public.epms_team_record_event(v_org,m.team_id,p_actor,p_target,'MEMBER_LEAVE',p_reason);
  INSERT INTO public.team_account_operation_links VALUES(v_operation,v_event);
  v_now:=clock_timestamp();
  UPDATE public.team_leadership_alternates SET revoked_at=v_now,revoked_by_user_id=p_actor,revocation_reason=btrim(p_reason)
   WHERE team_membership_id=m.team_membership_id AND revoked_at IS NULL AND (NOT v_emergency OR v_archive);
  UPDATE public.team_memberships SET left_at=v_now,end_type_code=v_end_type,
   removal_reason_code=v_reason_code,removal_comment=btrim(p_reason),removed_by_user_id=p_actor,
   account_lifecycle_event_id=v_event,updated_at=v_now,version=version+1 WHERE team_membership_id=m.team_membership_id;
 END LOOP;
 -- Revoke remaining RBAC assignments so reactivation cannot silently restore them.
 -- Future-dated grants are not issued by the current administration path; retain
 -- the existing revoked_at>=valid_from constraint rather than weakening it.
 FOR r IN SELECT assignment_id,valid_from FROM public.security_user_roles WHERE user_id=p_target AND revoked_at IS NULL ORDER BY assignment_id LOOP
  UPDATE public.security_user_roles SET revoked_at=greatest(clock_timestamp(),r.valid_from),revoked_by_user_id=p_actor
   WHERE assignment_id=r.assignment_id;
  INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
   VALUES(r.assignment_id,p_target,p_actor,'REVOKE',btrim(p_reason));
 END LOOP;
 -- Permanent access removal clears job authority, never departmental membership.
 -- Temporary restrictions have their own separate path and do not call this command.
 INSERT INTO public.employee_hr_position_history(actor_user_id,target_user_id,previous_department_id,department_id,
  previous_position,position_code,outcome,reason)
 SELECT p_actor,p_target,h.department_id,h.department_id,h.position_code,NULL,'GRANTED',btrim(p_reason)
 FROM public.employee_hr_positions h WHERE h.user_id=p_target;
 INSERT INTO public.employee_security_position_history(actor_user_id,target_user_id,operation,previous_position,position_code,outcome,reason)
 SELECT p_actor,p_target,'APPOINT',h.position_code,NULL,'GRANTED',btrim(p_reason)
 FROM public.employee_security_positions h WHERE h.user_id=p_target;
 DELETE FROM public.employee_hr_positions WHERE user_id=p_target;
 DELETE FROM public.employee_security_positions WHERE user_id=p_target;
 IF public.epms_employee_job_code(p_target) IS NOT NULL THEN
  PERFORM public.epms_employee_job_project_appointment(p_actor,p_target,v_org,
   (SELECT department_id FROM public.users WHERE user_id=p_target),NULL,p_reason);
 END IF;
 v_now:=clock_timestamp();
 UPDATE public.users SET job_title=NULL,is_active=false,is_archived=v_archive,security_resume_on_clear=false,
  archived_at=CASE WHEN v_archive THEN v_now END,archived_by_user_id=CASE WHEN v_archive THEN p_actor END,
  archive_reason=CASE WHEN v_archive THEN btrim(p_reason) END,
  updated_by_user_id=p_actor,updated_at=v_now,version=version+1 WHERE user_id=p_target;
 PERFORM public.epms_project_reconcile_management_security(p_actor,p_target,v_event,'ACCOUNT',v_emergency,p_reason);
 RETURN v_event;
END $$;

-- Job eligibility is checked for each membership, not one membership per person.
CREATE FUNCTION public.epms_employee_team_job_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_job text; v_function text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_job:=public.epms_employee_job_code(NEW.user_id);
 SELECT team_function_code INTO v_function FROM public.project_team_classifications
 WHERE organization_id=NEW.organization_id AND team_id=NEW.team_id AND ended_at IS NULL;
 IF (v_function IN ('REVIEW','RETURN_ASSESSMENT','DELIVERY') AND coalesce(v_job,'') NOT IN ('PAD_TEAM_LEAD','PAD_TEAM_MEMBER','PAD_MANAGER'))
 OR (v_function='DEVELOPMENT' AND coalesce(v_job,'') NOT IN ('TEAM_LEAD','MEMBER','PROJECT_MANAGER'))
 OR (v_function IS NULL AND coalesce(v_job,'') NOT IN ('TEAM_LEAD','MEMBER','PROJECT_MANAGER','PAD_TEAM_LEAD','PAD_TEAM_MEMBER','PAD_MANAGER')) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Team membership requires a matching departmental job';
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_employee_team_job_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_team_job_guard() FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_employee_team_job_guard BEFORE INSERT ON public.team_memberships
 FOR EACH ROW EXECUTE FUNCTION public.epms_employee_team_job_guard();

-- Project Management Assistant: explicit scope and draft proposals, with PM review.
CREATE TABLE public.project_assistant_scope_events (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), organization_id uuid NOT NULL,
 project_id uuid NOT NULL, assistant_id uuid NOT NULL, actor_id uuid NOT NULL,
 operation text NOT NULL CHECK(operation IN ('ASSIGN','REMOVE')), reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY(organization_id,assistant_id) REFERENCES public.users(organization_id,user_id),
 FOREIGN KEY(organization_id,actor_id) REFERENCES public.users(organization_id,user_id),
 CHECK(assistant_id<>actor_id)
);
CREATE INDEX ix_project_assistant_scope_latest ON public.project_assistant_scope_events(project_id,assistant_id,occurred_at DESC,event_id DESC);
CREATE TABLE public.project_assistant_draft_proposals (
 proposal_id uuid PRIMARY KEY DEFAULT uuidv7(), scope_event_id uuid NOT NULL REFERENCES public.project_assistant_scope_events(event_id),
 project_id uuid NOT NULL REFERENCES public.projects(project_id), assistant_id uuid NOT NULL REFERENCES public.users(user_id),
 base_version bigint NOT NULL CHECK(base_version>=0), name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 200),
 description text CHECK(length(description)<=10000), start_date date,end_date date,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(), CHECK(end_date IS NULL OR start_date IS NULL OR end_date>=start_date)
);
CREATE TABLE public.project_assistant_proposal_decisions (
 proposal_id uuid PRIMARY KEY REFERENCES public.project_assistant_draft_proposals(proposal_id),
 actor_id uuid NOT NULL REFERENCES public.users(user_id), approved boolean NOT NULL,
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500), occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_assistant_scope_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_assistant_scope_events
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_assistant_proposals_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_assistant_draft_proposals
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_assistant_decisions_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_assistant_proposal_decisions
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_assistant_scope_events,public.project_assistant_draft_proposals,public.project_assistant_proposal_decisions
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.project_assistant_scope_events,public.project_assistant_draft_proposals,public.project_assistant_proposal_decisions TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_project_assistant_scope(p_actor uuid,p_project uuid) RETURNS uuid
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT e.event_id FROM public.project_assistant_scope_events e
 JOIN public.projects d ON d.project_id=e.project_id AND d.organization_id=e.organization_id
 JOIN public.users u ON u.user_id=e.assistant_id AND u.organization_id=e.organization_id
 JOIN public.employee_job_assignments j ON j.user_id=u.user_id
 JOIN public.account_types a USING(account_type_id) JOIN public.organizations o ON o.organization_id=u.organization_id
 WHERE e.project_id=p_project AND e.assistant_id=p_actor AND e.operation='ASSIGN'
 AND e.event_id=(SELECT x.event_id FROM public.project_assistant_scope_events x
  WHERE x.project_id=e.project_id AND x.assistant_id=e.assistant_id ORDER BY x.occurred_at DESC,x.event_id DESC LIMIT 1)
 AND j.job_code='PROJECT_MANAGEMENT_ASSISTANT' AND j.assigned_at<=e.occurred_at
 AND u.is_active AND NOT u.is_archived AND NOT u.security_restricted AND u.employment_status='ACTIVE'
 AND a.code='HUMAN' AND a.is_active AND o.is_active AND NOT d.is_archived
 AND coalesce(d.lifecycle_status_code,'') NOT IN ('COMPLETED','CANCELLED');
$$;
ALTER FUNCTION public.epms_project_assistant_scope(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_assistant_scope(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE FUNCTION public.epms_project_assistant_assign(p_actor uuid,p_project uuid,p_assistant uuid,p_enabled boolean,p_reason text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_id uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived FOR UPDATE;
 IF NOT FOUND OR p_actor=p_assistant OR NOT public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
 OR NOT EXISTS(SELECT 1 FROM public.users u WHERE u.user_id=p_assistant AND u.organization_id=d.organization_id)
 THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Assistant assignment denied'; END IF;
 IF p_enabled IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid assistant assignment'; END IF;
 IF p_enabled AND (coalesce(d.lifecycle_status_code,'') IN ('COMPLETED','CANCELLED') OR
 NOT EXISTS(SELECT 1 FROM public.users u JOIN public.employee_job_assignments j USING(user_id)
 WHERE u.user_id=p_assistant AND j.job_code='PROJECT_MANAGEMENT_ASSISTANT' AND u.is_active
 AND NOT u.is_archived AND NOT u.security_restricted AND u.employment_status='ACTIVE')) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Assistant not eligible'; END IF;
 IF p_enabled IS NOT DISTINCT FROM (public.epms_project_assistant_scope(p_assistant,p_project) IS NOT NULL) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Assistant assignment unchanged'; END IF;
 INSERT INTO public.project_assistant_scope_events(organization_id,project_id,assistant_id,actor_id,operation,reason)
 VALUES(d.organization_id,p_project,p_assistant,p_actor,CASE WHEN p_enabled THEN 'ASSIGN' ELSE 'REMOVE' END,btrim(p_reason)) RETURNING event_id INTO v_id;
 RETURN v_id;
END $$;
CREATE FUNCTION public.epms_project_assistant_read(p_actor uuid,p_project uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF public.epms_project_assistant_scope(p_actor,p_project) IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Assistant project read denied'; END IF;
 SELECT jsonb_build_object('projectId',d.project_id,'name',d.name,'description',d.description,
  'startDate',d.start_date,'endDate',d.end_date,'version',d.version,'setupStatus',d.setup_status_code,
  'lifecycleStatus',d.lifecycle_status_code)::text INTO v_result FROM public.projects d WHERE d.project_id=p_project;
 RETURN v_result;
END $$;
CREATE FUNCTION public.epms_project_assistant_propose(p_actor uuid,p_project uuid,p_version bigint,p_name text,p_description text,p_start date,p_end date) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_scope uuid; v_id uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_scope:=public.epms_project_assistant_scope(p_actor,p_project);
 IF v_scope IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Assistant draft denied'; END IF;
 SELECT * INTO STRICT d FROM public.projects WHERE project_id=p_project FOR UPDATE;
 IF d.setup_status_code<>'PENDING_SETUP' OR p_version IS DISTINCT FROM d.version THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Draft no longer editable or version stale'; END IF;
 IF p_name IS NULL OR length(btrim(p_name)) NOT BETWEEN 1 AND 200 OR length(p_description)>10000 OR p_end<p_start THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid draft fields'; END IF;
 INSERT INTO public.project_assistant_draft_proposals(scope_event_id,project_id,assistant_id,base_version,name,description,start_date,end_date)
 VALUES(v_scope,p_project,p_actor,p_version,btrim(p_name),p_description,p_start,p_end) RETURNING proposal_id INTO v_id;
 RETURN v_id;
END $$;
CREATE FUNCTION public.epms_project_assistant_proposals(p_actor uuid,p_project uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF NOT public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Assistant proposal review denied'; END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(p) || jsonb_build_object('decision',to_jsonb(d)) ORDER BY p.created_at DESC),'[]'::jsonb)::text
 INTO v_result FROM public.project_assistant_draft_proposals p LEFT JOIN public.project_assistant_proposal_decisions d USING(proposal_id)
 WHERE p.project_id=p_project;
 RETURN v_result;
END $$;
CREATE FUNCTION public.epms_project_assistant_decide(p_actor uuid,p_project uuid,p_proposal uuid,p_approved boolean,p_reason text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE p public.project_assistant_draft_proposals%ROWTYPE; v_updated uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF NOT public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Assistant proposal decision denied'; END IF;
 SELECT * INTO p FROM public.project_assistant_draft_proposals WHERE proposal_id=p_proposal AND project_id=p_project;
 IF NOT FOUND OR p.assistant_id=p_actor THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Proposal unavailable'; END IF;
 IF p_approved IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid proposal decision'; END IF;
 IF EXISTS(SELECT 1 FROM public.project_assistant_proposal_decisions WHERE proposal_id=p_proposal) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Proposal already decided'; END IF;
 IF p_approved THEN
  IF public.epms_project_assistant_scope(p.assistant_id,p_project) IS DISTINCT FROM p.scope_event_id THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Assistant scope changed'; END IF;
  SELECT d.project_id INTO v_updated FROM public.epms_project_draft(p_actor,'SAVE',p_project,p.base_version,p.name,p.description,p.start_date,p.end_date,NULL) d;
  IF v_updated IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project draft change denied'; END IF;
 END IF;
 INSERT INTO public.project_assistant_proposal_decisions VALUES(p_proposal,p_actor,p_approved,btrim(p_reason),clock_timestamp());
 RETURN p_proposal;
END $$;
ALTER FUNCTION public.epms_project_assistant_assign(uuid,uuid,uuid,boolean,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_assistant_assign(uuid,uuid,uuid,boolean,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_assistant_assign(uuid,uuid,uuid,boolean,text) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_assistant_read(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_assistant_read(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_assistant_read(uuid,uuid) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_assistant_propose(uuid,uuid,bigint,text,text,date,date) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_assistant_propose(uuid,uuid,bigint,text,text,date,date) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_assistant_propose(uuid,uuid,bigint,text,text,date,date) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_assistant_proposals(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_assistant_proposals(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_assistant_proposals(uuid,uuid) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_assistant_decide(uuid,uuid,uuid,boolean,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_assistant_decide(uuid,uuid,uuid,boolean,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_assistant_decide(uuid,uuid,uuid,boolean,text) TO epms_rbac_runtime;


-- Job positions are changed only through protected appointment commands.
CREATE OR REPLACE FUNCTION public.epms_employee_correction_submit(p_actor uuid,p_target uuid,p_body text) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_status text:='DENIED'; v_data jsonb; v_field text; v_value text; v_reason text; v_request uuid;
BEGIN
 IF public.epms_employee_identity_target(p_actor,p_target,false) AND p_actor=p_target THEN
  v_status:='INVALID';
  BEGIN
   IF p_body IS NOT NULL AND octet_length(p_body)<=6000 THEN
    v_data:=p_body::jsonb;
    IF jsonb_typeof(v_data)='object' AND v_data ?& ARRAY['field','requestedValue','reason']
     AND (SELECT count(*) FROM jsonb_object_keys(v_data))=3
     AND jsonb_typeof(v_data->'field')='string' AND jsonb_typeof(v_data->'requestedValue')='string'
     AND jsonb_typeof(v_data->'reason')='string' THEN
     v_field:=v_data->>'field'; v_value:=btrim(v_data->>'requestedValue'); v_reason:=btrim(v_data->>'reason');
     IF v_field IN ('firstName','middleName','lastName','dateOfBirth','employeeNumber','email',
      'department','supervisor','workPhone','employmentStartDate','employmentType')
      AND length(v_value) BETWEEN 1 AND 500 AND length(v_reason) BETWEEN 1 AND 500 THEN
      INSERT INTO public.employee_correction_requests(user_id,field_name,requested_value,reason)
       VALUES(p_target,v_field,v_value,v_reason) RETURNING request_id INTO v_request;
      INSERT INTO public.employee_correction_snapshots(request_id,current_value,display_value)
       VALUES(v_request,public.epms_employee_correction_value(p_target,v_field,false),
        public.epms_employee_correction_value(p_target,v_field,true));
      v_status:='GRANTED';
     END IF;
    END IF;
   END IF;
  EXCEPTION WHEN data_exception OR integrity_constraint_violation THEN v_status:='INVALID'; END;
 END IF;
 INSERT INTO public.employee_identity_access_history(actor_user_id,target_user_id,operation,outcome)
 VALUES(p_actor,p_target,'CORRECTION_SUBMIT',v_status);
 RETURN v_status;
END $$;

-- Apply only through the same protected official/identity commands, never a parallel direct update.

-- Recipient scope requires a canonical Team Member job, not just a baseline account grant.
CREATE OR REPLACE FUNCTION public.epms_project_recipient_eligible(p_actor uuid,p_project uuid)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
  AND public.epms_employee_job_code(p_actor)='MEMBER'
  AND public.epms_project_role_allowed(p_actor,d.organization_id,'MEMBER','PROJECT_READ')
  AND d.project_manager_user_id IS DISTINCT FROM p_actor
  AND NOT EXISTS (SELECT 1 FROM public.project_management_assignments m
   WHERE m.organization_id=d.organization_id AND m.user_id=p_actor AND m.ended_at IS NULL
   AND (m.project_id=d.project_id OR m.operational_function_code='PROJECT_ASSURANCE_DELIVERY'))
  AND NOT EXISTS (SELECT 1 FROM public.project_team_participations p JOIN public.team_memberships m
   ON m.team_id=p.team_id AND m.left_at IS NULL AND m.user_id=p_actor
   WHERE p.project_id=d.project_id AND p.ended_at IS NULL))
$$;
CREATE TRIGGER trg_v171_acceptance_job_before BEFORE INSERT OR DELETE ON public.employee_job_assignments
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v171_acceptance_job_after AFTER INSERT OR DELETE ON public.employee_job_assignments
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
