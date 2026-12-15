-- V159: dedicated HR role and protected employment/organization administration.
SELECT pg_advisory_xact_lock(1832,12);
INSERT INTO public.security_roles(code,display_name) VALUES('HUMAN_RESOURCES','Human Resources');
INSERT INTO public.security_permissions(code,description) VALUES
 ('PERSONNEL_MANAGE','Manage authorized employee personnel records'),
 ('HR_ORGANIZATION_PROFILE_MANAGE','Manage organization name and description'),
 ('EMPLOYMENT_LIFECYCLE_MANAGE','Manage authorized employment lifecycle transitions');
INSERT INTO public.security_role_permissions(role_id,permission_id)
SELECT r.role_id,p.permission_id FROM public.security_roles r CROSS JOIN public.security_permissions p
WHERE r.code='HUMAN_RESOURCES' AND p.code IN
 ('PERSONNEL_MANAGE','HR_ORGANIZATION_PROFILE_MANAGE','EMPLOYMENT_LIFECYCLE_MANAGE');
WITH latest AS (
 SELECT DISTINCT ON (target_user_id) target_user_id,actor_user_id,enabled
 FROM public.employee_hr_delegation_history WHERE outcome='GRANTED'
 ORDER BY target_user_id,occurred_at DESC,event_id DESC
), inserted AS (
 INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
 SELECT h.target_user_id,r.role_id,h.actor_user_id FROM latest h
 JOIN public.users u ON u.user_id=h.target_user_id AND u.is_active AND NOT u.is_archived
 JOIN public.account_types a ON a.account_type_id=u.account_type_id AND a.code='HUMAN' AND a.is_active
 CROSS JOIN public.security_roles r WHERE h.enabled AND r.code='HUMAN_RESOURCES'
 AND NOT EXISTS(SELECT 1 FROM public.security_user_roles x JOIN public.security_roles s USING(role_id)
  WHERE x.user_id=u.user_id AND x.revoked_at IS NULL AND s.code='AUDITOR')
 RETURNING assignment_id,user_id,granted_by_user_id
)
INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
SELECT assignment_id,user_id,granted_by_user_id,'GRANT','Migration of previously authorized HR delegation'
FROM inserted;
-- Internal role checks re-evaluate live authority, not claims or the legacy delegation history.
CREATE FUNCTION public.epms_employee_role_active(p_user uuid,p_role text) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.users u JOIN public.account_types t USING(account_type_id)
 JOIN public.organizations o USING(organization_id)
 JOIN public.security_user_roles a ON a.user_id=u.user_id JOIN public.security_roles r USING(role_id)
 WHERE u.user_id=p_user AND u.is_active AND NOT u.is_archived AND o.is_active AND t.code='HUMAN' AND t.is_active
 AND r.code=p_role AND r.is_active AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()));
$$;
ALTER FUNCTION public.epms_employee_role_active(uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_role_active(uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
CREATE FUNCTION public.epms_employee_hr_active(p_user uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_employee_role_active(p_user,'HUMAN_RESOURCES') AND EXISTS(
  SELECT 1 FROM public.security_roles r JOIN public.security_role_permissions rp USING(role_id)
  JOIN public.security_permissions p USING(permission_id) WHERE r.code='HUMAN_RESOURCES'
  AND r.is_active AND p.code='PERSONNEL_MANAGE' AND p.is_active);
$$;
ALTER FUNCTION public.epms_employee_hr_active(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_hr_active(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
CREATE FUNCTION public.epms_employee_roles(p_user uuid) RETURNS jsonb
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT coalesce(jsonb_agg(jsonb_build_object('code',r.code,'name',r.display_name,'assignmentId',a.assignment_id)
 ORDER BY r.display_name),'[]'::jsonb) FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
 WHERE a.user_id=p_user AND r.is_active AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp());
$$;
ALTER FUNCTION public.epms_employee_roles(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_roles(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
-- The former delegation command is retired, including direct database callers. Historical rows are immutable.
CREATE OR REPLACE FUNCTION public.epms_employee_hr_change(p_actor uuid,p_target uuid,p_enabled boolean,p_reason text)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 INSERT INTO public.employee_hr_delegation_history(actor_user_id,target_user_id,enabled,outcome)
 VALUES(p_actor,p_target,coalesce(p_enabled,false),'DENIED');
 RETURN 'DENIED';
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_personnel_authority(p_actor uuid) RETURNS uuid
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN RETURN public.epms_user_provisioning_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 SELECT u.organization_id INTO v_org FROM public.users u
 JOIN public.organizations o ON o.organization_id=u.organization_id AND o.is_active
 JOIN public.account_types a ON a.account_type_id=u.account_type_id AND a.code='HUMAN' AND a.is_active
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived
 AND public.epms_employee_hr_active(p_actor)
 AND NOT EXISTS (SELECT 1 FROM public.security_user_roles r JOIN public.security_roles s USING(role_id)
  WHERE r.user_id=p_actor AND r.revoked_at IS NULL AND r.valid_from<=clock_timestamp()
  AND (r.valid_until IS NULL OR r.valid_until>clock_timestamp()) AND s.is_active AND s.code='AUDITOR');
 IF v_org IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Personnel access denied'; END IF;
 RETURN v_org;
END $$;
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
  IF NOT EXISTS(SELECT 1 FROM public.users u WHERE u.user_id=p_target
   AND u.organization_id=public.epms_user_provisioning_authority(p_actor)) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='HR role assignment denied'; END IF;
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
  IF NOT EXISTS(SELECT 1 FROM public.users u WHERE u.user_id=v_target
   AND u.organization_id=public.epms_user_provisioning_authority(p_actor)) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='HR role revocation denied'; END IF;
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
CREATE OR REPLACE FUNCTION public.epms_recovery_is_privileged(p_user uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r ON r.role_id=a.role_id
 WHERE a.user_id=p_user AND r.is_active AND r.code IN ('SYSTEM_ADMIN','ORG_ADMIN','AUDITOR','CYBERSECURITY','HUMAN_RESOURCES')
 AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()));
$$;
-- A separate employment field deliberately does not infer separation from a disabled security account.
ALTER TABLE public.users ADD COLUMN employment_status text NOT NULL DEFAULT 'ACTIVE'
 CHECK(employment_status IN ('ACTIVE','SUSPENDED','SEPARATED','NOT_RECORDED'));
UPDATE public.users SET employment_status='NOT_RECORDED' WHERE NOT is_active OR is_archived;
GRANT SELECT(employment_status) ON public.users TO epms_rbac_function_owner;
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
    public.epms_employee_hr_active(u.user_id) AS hr_enabled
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
    'employmentStartDate',p.employment_start_date,'employmentType',p.employment_type,'hrEnabled',p.hr_enabled,'employmentStatus',p.employment_status,'roles',p.roles)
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
  'hrEnabled',public.epms_employee_hr_active(u.user_id),'employmentStatus',u.employment_status,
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
CREATE FUNCTION public.epms_employee_work_email_valid(p_email text) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT coalesce(length(p_email) BETWEEN 3 AND 254 AND length(split_part(p_email,'@',1)) BETWEEN 1 AND 64
 AND split_part(p_email,'@',1) !~ '(^[.]|[.]$|[.][.])'
 AND p_email ~ '^[A-Za-z0-9.!#$%&''*+/=?^_`{|}~-]+@[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?([.][A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$'
 AND split_part(p_email,'@',2) ~ '[.]([A-Za-z]{2,63}|xn--[A-Za-z0-9-]{2,59})$',false);
$$;
ALTER FUNCTION public.epms_employee_work_email_valid(text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_work_email_valid(text) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
ALTER TABLE public.employee_onboarding_history DROP CONSTRAINT employee_onboarding_history_outcome_check;
ALTER TABLE public.employee_onboarding_history ADD CONSTRAINT employee_onboarding_history_outcome_check
 CHECK (outcome IN ('CREATED','DENIED','INVALID','EMAIL_INVALID','DUPLICATE_EMAIL','DUPLICATE_EMPLOYEE_NUMBER',
 'DEPARTMENT_UNAVAILABLE','SUPERVISOR_UNAVAILABLE','TEAM_UNAVAILABLE','TEAM_DENIED','OFFICIAL_INVALID',
 'PERSONAL_INVALID','IDENTITY_INVALID','PHOTO_INVALID','PHOTO_REJECTED','SCAN_UNAVAILABLE',
 'PASSWORD_LENGTH','PASSWORD_COMPROMISED','SCREENING_UNAVAILABLE','PROVISIONING_UNAVAILABLE'));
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
CREATE OR REPLACE FUNCTION public.epms_user_provision_member(p_actor uuid,p_first text,p_last text,
 p_email text,p_hash text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_type uuid; v_user uuid;
BEGIN
 v_org:=public.epms_user_provisioning_authority(p_actor);
 IF p_first IS NULL OR length(btrim(p_first)) NOT BETWEEN 1 AND 100
 OR p_last IS NULL OR length(btrim(p_last)) NOT BETWEEN 1 AND 100
 OR NOT public.epms_employee_work_email_valid(p_email)
 OR p_hash IS NULL OR length(p_hash) NOT BETWEEN 50 AND 500 OR p_hash NOT LIKE '$argon2id$%'
 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
 THEN RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Invalid provisioning request'; END IF;
 SELECT account_type_id INTO v_type FROM public.account_types WHERE code='HUMAN' AND is_active;
 IF v_type IS NULL THEN RAISE EXCEPTION 'HUMAN account type unavailable'; END IF;
 INSERT INTO public.users(organization_id,account_type_id,first_name,last_name,email,
 created_by_user_id,updated_by_user_id)
 VALUES(v_org,v_type,btrim(p_first),btrim(p_last),lower(p_email),p_actor,p_actor)
 RETURNING user_id INTO v_user;
 INSERT INTO public.user_credentials(user_id,password_hash,password_algorithm_code,must_change_password)
 VALUES(v_user,p_hash,'ARGON2ID',true);
 PERFORM public.epms_rbac_assign_role(p_actor,v_user,'MEMBER',btrim(p_reason));
 RETURN v_user;
END $$;
CREATE FUNCTION public.epms_team_emergency_succession_internal(p_actor uuid,p_team uuid,p_assignment uuid,p_type text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_user uuid; v_event uuid; v_incoming uuid; v_alt uuid; v_outcome text; a record;
BEGIN
 SELECT organization_id INTO v_org FROM public.teams WHERE team_id=p_team AND NOT is_archived;
 IF v_org IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid internal succession'; END IF;
 IF p_type IS NULL OR p_type NOT IN ('ACCOUNT_SECURITY','EMERGENCY_DEACTIVATION','EMERGENCY_LEADERSHIP_SUSPENSION','EMERGENCY_UNAVAILABILITY','EMERGENCY_TERMINATION') THEN
  RAISE EXCEPTION 'Emergency succession requires an emergency event' USING ERRCODE='22023'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.teams WHERE team_id=p_team AND is_active) THEN
  RAISE EXCEPTION 'Emergency succession requires active Team' USING ERRCODE='23514'; END IF;
 SELECT user_id INTO v_user FROM public.team_leadership_assignments
 WHERE team_leadership_assignment_id=p_assignment AND team_id=p_team AND ended_at IS NULL;
 IF NOT FOUND THEN
  RAISE EXCEPTION 'Active leadership assignment unavailable' USING ERRCODE='23514'; END IF;
 IF p_actor=v_user THEN RAISE EXCEPTION 'Self-declared emergency prohibited' USING ERRCODE='42501'; END IF;
 v_event:=public.epms_team_record_event(v_org,p_team,p_actor,v_user,'EMERGENCY',p_reason);
 PERFORM public.epms_team_close_leadership(p_assignment,v_event);
 UPDATE public.team_leadership_alternates SET revoked_at=clock_timestamp(),revocation_event_id=v_event,revocation_reason=p_reason
 WHERE team_id=p_team AND user_id=v_user AND revoked_at IS NULL;
 IF public.epms_team_has_eligible_leader(p_team) THEN v_outcome:='OTHER_LEAD_AVAILABLE';
 ELSE
  FOR a IN SELECT * FROM public.team_leadership_alternates WHERE team_id=p_team AND revoked_at IS NULL ORDER BY priority LOOP
   IF a.user_id<>v_user AND a.user_id<>p_actor AND public.epms_team_eligible_member(a.team_membership_id,p_team)
   AND NOT EXISTS (SELECT 1 FROM public.team_leadership_assignments WHERE user_id=a.user_id AND ended_at IS NULL)
   AND NOT EXISTS (SELECT 1 FROM public.security_user_roles x JOIN public.security_roles r USING(role_id)
    WHERE x.user_id=a.user_id AND x.revoked_at IS NULL AND r.code IN ('TEAM_LEAD','AUDITOR')) THEN
    v_incoming:=public.epms_team_open_leadership(a.team_membership_id,p_team,v_event,'ACTING');
    v_alt:=a.team_leadership_alternate_id;
    v_outcome:=CASE WHEN a.priority=1 THEN 'FIRST_ALTERNATE_ACTIVATED' ELSE 'SECOND_ALTERNATE_ACTIVATED' END;
    UPDATE public.team_leadership_alternates SET revoked_at=clock_timestamp(),revocation_event_id=v_event,revocation_reason='Activated as acting leader'
    WHERE team_leadership_alternate_id=v_alt;
    EXIT;
   END IF;
  END LOOP;
  IF v_incoming IS NULL THEN
   v_outcome:='NO_ELIGIBLE_SUCCESSOR';
   INSERT INTO public.team_security_alerts(event_id,alert_code) VALUES(v_event,'NO_ELIGIBLE_SUCCESSOR');
   INSERT INTO public.team_lifecycle_events(organization_id,team_id,actor_user_id,from_status,to_status,resulting_version,reason)
    SELECT v_org,p_team,p_actor,lifecycle_status,'INACTIVE',version+1,btrim(p_reason) FROM public.teams WHERE team_id=p_team;
   UPDATE public.teams SET lifecycle_status='INACTIVE',is_active=false,updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1 WHERE team_id=p_team;
  END IF;
 END IF;
 INSERT INTO public.team_leadership_succession_events(organization_id,team_id,outgoing_user_id,evaluated_alternate_id,incoming_assignment_id,emergency_event_type,outcome,event_reason,operation_event_id)
 VALUES(v_org,p_team,v_user,v_alt,v_incoming,p_type,v_outcome,btrim(p_reason),v_event);
 RETURN v_incoming;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_emergency_succession_internal(uuid,uuid,uuid,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,epms_rbac_function_owner;
CREATE OR REPLACE FUNCTION public.epms_team_emergency_succession(p_actor uuid,p_team uuid,p_assignment uuid,p_type text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 PERFORM public.epms_team_require_admin(p_actor,p_team,p_reason);
 RETURN public.epms_team_emergency_succession_internal(p_actor,p_team,p_assignment,p_type,p_reason);
END $$;
CREATE FUNCTION public.epms_team_disable_account_internal(p_actor uuid,p_target uuid,p_type text,p_reason text)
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
 WHERE u.user_id=p_target AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' FOR NO KEY UPDATE OF u;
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
 v_now:=clock_timestamp();
 UPDATE public.users SET is_active=false,is_archived=v_archive,
  archived_at=CASE WHEN v_archive THEN v_now END,archived_by_user_id=CASE WHEN v_archive THEN p_actor END,
  archive_reason=CASE WHEN v_archive THEN btrim(p_reason) END,
  updated_by_user_id=p_actor,updated_at=v_now,version=version+1 WHERE user_id=p_target;
 PERFORM public.epms_project_reconcile_management_security(p_actor,p_target,v_event,'ACCOUNT',v_emergency,p_reason);
 RETURN v_event;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_disable_account_internal(uuid,uuid,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,epms_rbac_function_owner;
CREATE OR REPLACE FUNCTION public.epms_team_disable_account(p_actor uuid,p_target uuid,p_type text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE
 v_org uuid;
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
 WHERE u.user_id=p_target AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' FOR NO KEY UPDATE OF u;
 IF v_org IS NULL OR NOT EXISTS (
  SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  JOIN public.security_user_roles x ON x.user_id=u.user_id JOIN public.security_roles sr ON sr.role_id=x.role_id
  WHERE u.user_id=p_actor AND u.organization_id=v_org AND u.is_active AND NOT u.is_archived
  AND a.code='HUMAN' AND sr.code='SYSTEM_ADMIN' AND sr.is_active AND x.revoked_at IS NULL
  AND x.valid_from<=clock_timestamp() AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp())
 ) THEN RAISE EXCEPTION 'Account lifecycle requires current SYSTEM_ADMIN authority' USING ERRCODE='42501'; END IF;
 RETURN public.epms_team_disable_account_internal(p_actor,p_target,p_type,p_reason);
END $$;
-- A personnel transition is separate from a security account-state change.
CREATE TABLE public.employee_employment_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), actor_user_id uuid NOT NULL, target_user_id uuid,
 operation text NOT NULL, before_status text, after_status text, account_event_id uuid,
 outcome text NOT NULL, reason text, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_employee_employment_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.employee_employment_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.employee_employment_history FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner,epms_rbac_function_owner;
-- HR and Org Admin cannot remove a privileged administrator, auditor, cybersecurity responder or another HR role.
-- The System Administrator remains subject to the original last-administrator and self-action guards.
CREATE FUNCTION public.epms_employee_employment_authorized(p_actor uuid,p_target uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT p_actor IS DISTINCT FROM p_target AND EXISTS(SELECT 1 FROM public.users a JOIN public.users t
 ON a.organization_id=t.organization_id JOIN public.account_types at ON t.account_type_id=at.account_type_id
 WHERE a.user_id=p_actor AND t.user_id=p_target AND at.code='HUMAN' AND at.is_active
 AND (public.epms_employee_role_active(p_actor,'SYSTEM_ADMIN') OR public.epms_employee_role_active(p_actor,'ORG_ADMIN')
  OR public.epms_employee_hr_active(p_actor))
 AND (public.epms_employee_role_active(p_actor,'SYSTEM_ADMIN') OR NOT EXISTS(
 SELECT 1 FROM public.security_user_roles ar JOIN public.security_roles r USING(role_id)
 WHERE ar.user_id=p_target AND ar.revoked_at IS NULL AND r.code IN ('SYSTEM_ADMIN','ORG_ADMIN','AUDITOR','CYBERSECURITY','HUMAN_RESOURCES'))));
$$;
REVOKE ALL ON FUNCTION public.epms_employee_employment_authorized(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE FUNCTION public.epms_employee_employment_change(p_actor uuid,p_target uuid,p_version bigint,
 p_operation text,p_emergency boolean,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user public.users%ROWTYPE; v_code text:='DENIED'; v_next text; v_event uuid; v_type text; v_role uuid;
 v_assignment uuid; v_before text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF public.epms_employee_employment_authorized(p_actor,p_target) THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
  SELECT * INTO STRICT v_user FROM public.users WHERE user_id=p_target FOR UPDATE;
  v_before:=v_user.employment_status;
  v_code:='INVALID';
  IF p_operation IN ('ACTIVATE','SUSPEND','SEPARATE','RESTORE_ACCESS') AND p_version IS NOT NULL
   AND p_emergency IS NOT NULL AND p_reason IS NOT NULL AND length(btrim(p_reason)) BETWEEN 1 AND 500 THEN
   IF p_version<>v_user.version THEN v_code:='STALE';
   ELSIF v_user.is_archived OR v_user.employment_status='SEPARATED' THEN v_code:='SEPARATED';
   ELSIF p_operation='RESTORE_ACCESS' THEN
    IF NOT public.epms_employee_role_active(p_actor,'SYSTEM_ADMIN') THEN v_code:='DENIED';
    ELSIF v_user.is_active OR v_user.employment_status<>'ACTIVE' OR NOT EXISTS(
     SELECT 1 FROM public.employee_employment_history WHERE target_user_id=p_target
     AND operation='SUSPEND' AND outcome='APPLIED' AND account_event_id=(SELECT e.event_id
      FROM public.team_account_lifecycle_events e WHERE e.target_user_id=p_target
      ORDER BY e.occurred_at DESC,e.event_id DESC LIMIT 1)) THEN v_code:='INVALID';
    ELSE
     BEGIN
      -- Restore only baseline Member access. Prior roles and Team relationships are never restored implicitly.
      UPDATE public.users SET is_active=true,updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1
       WHERE user_id=p_target;
      SELECT role_id INTO STRICT v_role FROM public.security_roles WHERE code='MEMBER' AND is_active;
      INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
       VALUES(p_target,v_role,p_actor) RETURNING assignment_id INTO v_assignment;
      INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
       VALUES(v_assignment,p_target,p_actor,'GRANT','Baseline access restored after employment suspension');
      v_next:='ACTIVE'; v_code:='APPLIED';
     EXCEPTION WHEN integrity_constraint_violation OR raise_exception THEN v_code:='BLOCKED'; END;
    END IF;
   ELSE
    v_next:=CASE p_operation WHEN 'ACTIVATE' THEN 'ACTIVE' WHEN 'SUSPEND' THEN 'SUSPENDED' ELSE 'SEPARATED' END;
    IF v_next=v_before OR (p_emergency AND p_operation='ACTIVATE') THEN v_code:='INVALID';
    ELSIF p_operation<>'ACTIVATE' AND EXISTS(SELECT 1 FROM public.users
       WHERE supervisor_user_id=p_target AND is_active AND NOT is_archived) THEN v_code:='DIRECT_REPORTS';
    ELSE
     BEGIN
      IF p_operation<>'ACTIVATE' AND v_user.is_active THEN
       v_type:=CASE WHEN p_operation='SUSPEND' AND p_emergency THEN 'EMERGENCY_DEACTIVATION'
        WHEN p_operation='SUSPEND' THEN 'PLANNED_DEACTIVATION'
        WHEN p_emergency THEN 'EMERGENCY_TERMINATION' ELSE 'PLANNED_ARCHIVAL' END;
       -- Keep confidential personnel reasons out of ordinary Team history.
       v_event:=public.epms_team_disable_account_internal(p_actor,p_target,v_type,
         CASE WHEN p_operation='SUSPEND' THEN 'Employment suspension' ELSE 'Employment separation' END);
      ELSIF p_operation='SEPARATE' THEN
       -- An already-disabled employee cannot have active membership/leadership dependencies.
       UPDATE public.users SET is_archived=true,archived_at=clock_timestamp(),archived_by_user_id=p_actor,
        archive_reason='Employment separation' WHERE user_id=p_target;
      END IF;
      UPDATE public.users SET employment_status=v_next,updated_by_user_id=p_actor,
       updated_at=clock_timestamp(),version=version+1 WHERE user_id=p_target;
      v_code:='APPLIED';
     EXCEPTION WHEN integrity_constraint_violation OR raise_exception OR insufficient_privilege THEN
      v_event:=NULL; v_code:='BLOCKED';
     END;
    END IF;
   END IF;
  END IF;
 END IF;
 INSERT INTO public.employee_employment_history(actor_user_id,target_user_id,operation,before_status,after_status,
  account_event_id,outcome,reason) VALUES(p_actor,p_target,coalesce(left(p_operation,40),'INVALID'),v_before,
  CASE WHEN v_code='APPLIED' THEN v_next END,v_event,v_code,CASE WHEN v_code='APPLIED' THEN btrim(p_reason) END);
 RETURN v_code;
END $$;
REVOKE ALL ON FUNCTION public.epms_employee_employment_change(uuid,uuid,bigint,text,boolean,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_employment_change(uuid,uuid,bigint,text,boolean,text) TO epms_rbac_runtime;
DO $$ DECLARE v_owner name;
BEGIN
 SELECT pg_get_userbyid(proowner) INTO STRICT v_owner FROM pg_proc
 WHERE oid=to_regprocedure('public.epms_team_command_disable_account(uuid,uuid,text,text)') AND prosecdef;
 IF v_owner IN ('epms_app','epms_rbac_runtime','epms_bootstrap_runtime') THEN
  RAISE EXCEPTION 'Unexpected protected Team command owner'; END IF;
 EXECUTE format('GRANT EXECUTE ON FUNCTION public.epms_employee_role_active(uuid,text) TO %I',v_owner);
 EXECUTE format('GRANT EXECUTE ON FUNCTION public.epms_employee_hr_active(uuid) TO %I',v_owner);
 EXECUTE format('GRANT EXECUTE ON FUNCTION public.epms_team_disable_account_internal(uuid,uuid,text,text) TO %I',v_owner);
 EXECUTE format('GRANT EXECUTE ON FUNCTION public.epms_team_emergency_succession_internal(uuid,uuid,uuid,text,text) TO %I',v_owner);
 GRANT EXECUTE ON FUNCTION public.epms_employee_role_active(uuid,text),public.epms_employee_hr_active(uuid) TO CURRENT_USER;
END $$;
ALTER TABLE public.organization_profile_history ADD COLUMN change_reason text;
CREATE TABLE public.organization_critical_recipients (
 event_id uuid NOT NULL REFERENCES public.organization_profile_history(event_id),
 recipient_user_id uuid NOT NULL REFERENCES public.users(user_id), PRIMARY KEY(event_id,recipient_user_id)
);
CREATE TABLE public.organization_critical_acknowledgments (
 event_id uuid NOT NULL, recipient_user_id uuid NOT NULL, acknowledged_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(event_id,recipient_user_id), FOREIGN KEY(event_id,recipient_user_id)
 REFERENCES public.organization_critical_recipients(event_id,recipient_user_id)
);
CREATE TABLE public.organization_critical_access_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), actor_user_id uuid NOT NULL, notice_id uuid,
 operation text NOT NULL, outcome text NOT NULL, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_org_critical_recipients_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.organization_critical_recipients FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_org_critical_ack_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.organization_critical_acknowledgments FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_org_critical_access_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.organization_critical_access_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.organization_critical_recipients,public.organization_critical_acknowledgments,
 public.organization_critical_access_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.organization_critical_recipients,public.organization_critical_acknowledgments
 TO epms_rbac_function_owner;
GRANT INSERT ON public.organization_critical_access_history TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_organization_profile_v2(p_actor uuid,p_update boolean,p_version bigint,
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
 OR public.epms_employee_hr_active(p_actor);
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
ALTER FUNCTION public.epms_organization_profile_v2(uuid,boolean,bigint,text,text,text,boolean) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_profile_v2(uuid,boolean,bigint,text,text,text,boolean)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_organization_profile_v2(uuid,boolean,bigint,text,text,text,boolean) TO epms_rbac_runtime;
-- Older callers cannot change the name without a reason and explicit confirmation.
CREATE OR REPLACE FUNCTION public.epms_organization_profile(p_actor uuid,p_update boolean,p_version bigint,
 p_name text,p_description text) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_organization_profile_v2(p_actor,p_update,p_version,p_name,p_description,NULL,false);
$$;
CREATE FUNCTION public.epms_organization_critical_authority(p_actor uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_employee_role_active(p_actor,'SYSTEM_ADMIN') OR public.epms_employee_role_active(p_actor,'ORG_ADMIN')
  OR public.epms_employee_role_active(p_actor,'CYBERSECURITY');
$$;
ALTER FUNCTION public.epms_organization_critical_authority(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_critical_authority(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
CREATE FUNCTION public.epms_organization_critical_inbox(p_actor uuid,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text:='{"total":0,"items":[]}';
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_offset IS NULL OR p_offset<0 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid offset'; END IF;
 IF public.epms_organization_critical_authority(p_actor) THEN
  WITH notices AS MATERIALIZED (
   SELECT h.event_id,h.old_snapshot->>'name' AS old_name,h.new_snapshot->>'name' AS new_name,
    concat_ws(' ',u.first_name,u.last_name) AS actor_name,h.change_reason,h.occurred_at
   FROM public.organization_critical_recipients r JOIN public.organization_profile_history h USING(event_id)
   JOIN public.users u ON u.user_id=h.actor_user_id
   WHERE r.recipient_user_id=p_actor AND NOT EXISTS(SELECT 1 FROM public.organization_critical_acknowledgments a
     WHERE a.event_id=r.event_id AND a.recipient_user_id=p_actor)
  ), page AS (SELECT * FROM notices ORDER BY occurred_at DESC,event_id DESC LIMIT 5 OFFSET p_offset)
  SELECT jsonb_build_object('total',(SELECT count(*) FROM notices),'items',coalesce((SELECT jsonb_agg(jsonb_build_object(
   'eventId',event_id,'oldName',old_name,'newName',new_name,'actorName',actor_name,'reason',change_reason,'occurredAt',occurred_at)
   ORDER BY occurred_at DESC,event_id DESC) FROM page),'[]'::jsonb))::text INTO v_result;
 END IF;
 IF public.epms_organization_critical_authority(p_actor) THEN
  INSERT INTO public.organization_critical_access_history(actor_user_id,operation,outcome) VALUES(p_actor,'READ','GRANTED');
 END IF;
 RETURN v_result;
END $$;
ALTER FUNCTION public.epms_organization_critical_inbox(uuid,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_critical_inbox(uuid,integer) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_organization_critical_inbox(uuid,integer) TO epms_rbac_runtime;
CREATE FUNCTION public.epms_organization_critical_ack(p_actor uuid,p_event uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_code text:='DENIED';
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF public.epms_organization_critical_authority(p_actor) AND EXISTS(SELECT 1 FROM public.organization_critical_recipients
  WHERE event_id=p_event AND recipient_user_id=p_actor) THEN
  INSERT INTO public.organization_critical_acknowledgments(event_id,recipient_user_id) VALUES(p_event,p_actor)
   ON CONFLICT DO NOTHING;
  v_code:='APPLIED';
 END IF;
 INSERT INTO public.organization_critical_access_history(actor_user_id,notice_id,operation,outcome)
  VALUES(p_actor,p_event,'ACKNOWLEDGE',v_code);
 RETURN v_code;
END $$;
ALTER FUNCTION public.epms_organization_critical_ack(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_critical_ack(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_organization_critical_ack(uuid,uuid) TO epms_rbac_runtime;
