-- Atomic employee onboarding: current personnel authority, fixed HUMAN MEMBER, no arbitrary role grants.
CREATE TABLE public.employee_onboarding_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), actor_user_id uuid NOT NULL,
 target_user_id uuid REFERENCES public.users(user_id),
 outcome text NOT NULL CHECK (outcome IN ('CREATED','DENIED','INVALID','DUPLICATE_EMAIL',
  'DUPLICATE_EMPLOYEE_NUMBER','DEPARTMENT_UNAVAILABLE','SUPERVISOR_UNAVAILABLE','TEAM_UNAVAILABLE',
  'TEAM_DENIED','OFFICIAL_INVALID','PERSONAL_INVALID','IDENTITY_INVALID','PHOTO_INVALID',
  'PHOTO_REJECTED','SCAN_UNAVAILABLE','PASSWORD_LENGTH','PASSWORD_COMPROMISED','SCREENING_UNAVAILABLE',
  'PROVISIONING_UNAVAILABLE')),
 reason text, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_employee_onboarding_immutable BEFORE UPDATE OR DELETE ON public.employee_onboarding_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_employee_onboarding_no_truncate BEFORE TRUNCATE ON public.employee_onboarding_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_reject_security_history_mutation();
REVOKE ALL ON public.employee_onboarding_history FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
GRANT INSERT ON public.employee_onboarding_history TO epms_rbac_function_owner;
-- The existing Team command remains the authorization boundary. HR authority alone does not confer Team administration.
GRANT EXECUTE ON FUNCTION public.epms_team_command_join_member_organizational(uuid,uuid,uuid,text)
 TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_employee_onboarding_options(p_actor uuid) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_options jsonb; v_admin boolean:=false;
BEGIN
 BEGIN v_org:=public.epms_employee_personnel_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN RETURN NULL; END;
 v_options:=public.epms_employee_official_options(p_actor)::jsonb;
 BEGIN PERFORM public.epms_user_provisioning_authority(p_actor); v_admin:=true;
 EXCEPTION WHEN insufficient_privilege THEN v_admin:=false; END;
 RETURN (v_options || jsonb_build_object('teams',coalesce((SELECT jsonb_agg(
  jsonb_build_object('id',team_id,'name',name) ORDER BY lower(name),team_id)
  FROM public.teams WHERE organization_id=v_org AND NOT is_archived
   AND lifecycle_status IN ('ACTIVE','PENDING_SETUP') AND v_admin),'[]'::jsonb),
  'teamAssignmentAllowed',v_admin))::text;
END $$;

-- The trusted Java service records rejected preflight operations without passing credentials or personal values.
CREATE FUNCTION public.epms_employee_onboarding_preflight(p_actor uuid,p_failure text) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_status text:='DENIED';
BEGIN
 BEGIN
  PERFORM public.epms_employee_personnel_authority(p_actor);
  v_status:=CASE WHEN p_failure IN ('PASSWORD_LENGTH','PASSWORD_COMPROMISED','SCREENING_UNAVAILABLE',
   'INVALID','PHOTO_INVALID','PHOTO_REJECTED','SCAN_UNAVAILABLE','PROVISIONING_UNAVAILABLE')
   THEN p_failure ELSE 'GRANTED' END;
 EXCEPTION WHEN insufficient_privilege THEN v_status:='DENIED'; END;
 IF v_status<>'GRANTED' THEN
  INSERT INTO public.employee_onboarding_history(actor_user_id,outcome) VALUES(p_actor,v_status);
 END IF;
 RETURN v_status;
END $$;

CREATE FUNCTION public.epms_employee_onboard(p_actor uuid,p_body text,p_hash text,p_photo bytea) RETURNS text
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
    OR length(v_email) NOT BETWEEN 3 AND 320 OR v_email !~ '^[^[:space:]@]+@[^[:space:]@]+$'
    OR length(v_reason) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid employee identity or reason'; END IF;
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
ALTER FUNCTION public.epms_employee_onboarding_options(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_onboarding_options(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_onboarding_options(uuid) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_employee_onboarding_preflight(uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_onboarding_preflight(uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_onboarding_preflight(uuid,text) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_employee_onboard(uuid,text,text,bytea) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_onboard(uuid,text,text,bytea) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_onboard(uuid,text,text,bytea) TO epms_rbac_runtime;

CREATE OR REPLACE FUNCTION public.epms_employee_corrections(p_actor uuid,p_target uuid,p_offset integer) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text;
BEGIN
 IF p_offset IS NULL OR p_offset<0 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid offset'; END IF;
 IF public.epms_employee_identity_target(p_actor,p_target,false) THEN
  WITH requests AS MATERIALIZED (
   SELECT q.request_id,q.field_name,q.requested_value,q.reason,q.occurred_at,
    coalesce(r.decision,'PENDING') AS decision,r.reason AS review_reason,r.occurred_at AS reviewed_at,s.display_value AS original_value,
    s.request_id IS NOT NULL AS has_snapshot,
    public.epms_employee_correction_value(q.user_id,q.field_name,true) AS current_value
   FROM public.employee_correction_requests q LEFT JOIN public.employee_correction_reviews r USING(request_id)
   LEFT JOIN public.employee_correction_snapshots s USING(request_id)
   LEFT JOIN public.employee_correction_acknowledgments a USING(request_id)
   WHERE q.user_id=p_target AND (p_actor<>p_target OR a.request_id IS NULL)
  ), page AS (SELECT * FROM requests ORDER BY occurred_at DESC,request_id DESC LIMIT 5 OFFSET p_offset)
  SELECT jsonb_build_object('total',(SELECT count(*) FROM requests),'requests',coalesce((
   SELECT jsonb_agg(jsonb_build_object('requestId',request_id,'field',field_name,'requestedValue',requested_value,
    'originalValue',original_value,'currentValue',current_value,'hasSnapshot',has_snapshot,
    'reason',reason,'createdAt',occurred_at,'status',decision,'reviewReason',review_reason,'reviewedAt',reviewed_at)
    ORDER BY occurred_at DESC,request_id DESC) FROM page),'[]'::jsonb))::text INTO v_result;
 END IF;
 INSERT INTO public.employee_identity_access_history(actor_user_id,target_user_id,operation,outcome)
 VALUES(p_actor,p_target,'CORRECTION_READ',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;

CREATE OR REPLACE FUNCTION public.epms_employee_correction_inbox(p_actor uuid,p_offset integer) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 IF p_offset IS NULL OR p_offset<0 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid offset'; END IF;
 IF public.epms_employee_identity_target(p_actor,p_actor,false) THEN
  BEGIN v_org:=public.epms_employee_personnel_authority(p_actor);
  EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL; END;
  WITH notices AS MATERIALIZED (
   SELECT q.request_id,q.user_id,concat_ws(' ',u.first_name,u.last_name) AS employee_name,
    CASE WHEN r.request_id IS NULL THEN 'REVIEW_REQUIRED' ELSE r.decision END AS kind,
    coalesce(r.occurred_at,q.occurred_at) AS occurred_at
   FROM public.employee_correction_requests q JOIN public.users u USING(user_id)
   LEFT JOIN public.employee_correction_reviews r USING(request_id)
   LEFT JOIN public.employee_correction_acknowledgments a USING(request_id)
   WHERE (q.user_id=p_actor AND r.request_id IS NOT NULL AND a.request_id IS NULL)
      OR (q.user_id<>p_actor AND u.organization_id=v_org AND NOT u.is_archived AND r.request_id IS NULL)
  ), page AS (SELECT * FROM notices ORDER BY occurred_at DESC,request_id DESC LIMIT 5 OFFSET p_offset)
  SELECT jsonb_build_object('total',(SELECT count(*) FROM notices),'items',coalesce((
   SELECT jsonb_agg(jsonb_build_object('requestId',request_id,'employeeId',user_id,'employeeName',employee_name,
    'kind',kind,'occurredAt',occurred_at) ORDER BY occurred_at DESC,request_id DESC) FROM page),'[]'::jsonb))::text
  INTO v_result;
 END IF;
 INSERT INTO public.employee_identity_access_history(actor_user_id,operation,outcome)
 VALUES(p_actor,'CORRECTION_READ',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
