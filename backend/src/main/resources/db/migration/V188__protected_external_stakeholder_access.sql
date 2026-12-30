-- F2.2C: enable external Stakeholders after the dormant V187 foundation.
SELECT pg_advisory_xact_lock(1832,12);
-- The V187 enrollment command cannot coexist with active credential enrollment.
DROP FUNCTION public.epms_stakeholder_enroll(uuid,text,text,text,text,text);
DROP TRIGGER trg_stakeholder_dormant ON public.users;
DROP TRIGGER trg_stakeholder_role_dormant ON public.security_user_roles;
DROP TRIGGER trg_stakeholder_credentials_dormant ON public.user_credentials;
DROP FUNCTION public.epms_stakeholder_dormant_guard();
DROP FUNCTION public.epms_stakeholder_role_dormant_guard();
DROP FUNCTION public.epms_stakeholder_credentials_dormant_guard();
UPDATE public.account_types SET is_active=true,description='Outside agency representative'
 WHERE code='EXTERNAL_STAKEHOLDER';
ALTER TABLE public.security_roles DISABLE TRIGGER trg_rbac_roles_catalog;
UPDATE public.security_roles SET is_active=true WHERE code='STAKEHOLDER';
ALTER TABLE public.security_roles ENABLE TRIGGER trg_rbac_roles_catalog;
GRANT UPDATE(is_active,updated_at,updated_by_user_id,version) ON public.users TO epms_rbac_function_owner;
-- Classification cannot be switched into employee access or vice versa.
CREATE FUNCTION public.epms_stakeholder_account_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_external constant uuid := '0199a000-0000-7000-8000-000000000004';
BEGIN
 IF TG_OP='UPDATE' AND (OLD.account_type_id=v_external OR NEW.account_type_id=v_external)
  AND OLD.account_type_id<>NEW.account_type_id THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Stakeholder classification cannot be changed';
 END IF;
 IF NEW.account_type_id=v_external AND
  (NEW.department_id IS NOT NULL OR NEW.employee_number IS NOT NULL OR NEW.job_title IS NOT NULL
   OR NEW.supervisor_user_id IS NOT NULL OR NEW.owner_user_id IS NOT NULL OR NEW.backup_owner_user_id IS NOT NULL
   OR NEW.employment_status<>'NOT_RECORDED' OR NEW.employment_start_date IS NOT NULL
   OR NEW.employment_type IS NOT NULL) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='External account must remain separate';
 END IF;
 IF NEW.account_type_id=v_external AND current_user<>'epms_rbac_function_owner' THEN
  IF TG_OP='INSERT' THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Protected stakeholder enrollment required';
  ELSIF NEW.is_active AND NOT OLD.is_active AND NOT (
   OLD.security_restricted AND OLD.security_resume_on_clear AND NOT NEW.security_restricted
   AND NOT NEW.security_resume_on_clear AND current_user IS NOT DISTINCT FROM pg_get_userbyid((SELECT proowner FROM pg_proc
    WHERE oid=to_regprocedure('public.epms_employee_security_restriction_change(uuid,uuid,bigint,text,text)')))) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Protected stakeholder enrollment required';
  END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_stakeholder_account BEFORE INSERT OR UPDATE ON public.users
 FOR EACH ROW EXECUTE FUNCTION public.epms_stakeholder_account_guard();
REVOKE ALL ON FUNCTION public.epms_stakeholder_account_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE OR REPLACE FUNCTION public.epms_reject_nonhuman_role_assignment() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$
BEGIN
 IF NOT EXISTS (
  SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  JOIN public.security_roles r ON r.role_id=NEW.role_id
  WHERE u.user_id=NEW.user_id AND u.is_active AND NOT u.is_archived
  AND ((a.code='HUMAN' AND r.code<>'STAKEHOLDER')
    OR (a.code='EXTERNAL_STAKEHOLDER' AND r.code='STAKEHOLDER' AND current_user='epms_rbac_function_owner'))
 ) THEN RAISE EXCEPTION 'RBAC role incompatible with account classification'; END IF;
 RETURN NEW;
END $$;
DROP TRIGGER trg_security_user_roles_human ON public.security_user_roles;
CREATE TRIGGER trg_security_user_roles_human BEFORE INSERT OR UPDATE OF user_id,role_id
 ON public.security_user_roles FOR EACH ROW EXECUTE FUNCTION public.epms_reject_nonhuman_role_assignment();

CREATE FUNCTION public.epms_stakeholder_enroll(p_actor uuid,p_first text,p_last text,p_email text,
 p_agency text,p_reason text,p_hash text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_type uuid; v_user uuid; v_assignment uuid;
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
 IF p_hash IS NULL OR length(p_hash) NOT BETWEEN 50 AND 500 OR p_hash NOT LIKE '$argon2id$%'
  OR p_first IS NULL OR length(btrim(p_first)) NOT BETWEEN 1 AND 100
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
 VALUES(v_org,v_type,btrim(p_first),btrim(p_last),lower(btrim(p_email)),true,'NOT_RECORDED',p_actor,p_actor)
 RETURNING user_id INTO v_user;
 INSERT INTO public.external_stakeholder_enrollments(user_id,organization_id,agency_name,enrolled_by_user_id,reason)
 VALUES(v_user,v_org,btrim(p_agency),p_actor,btrim(p_reason));
 INSERT INTO public.user_credentials(user_id,password_hash,password_algorithm_code,must_change_password)
 VALUES(v_user,p_hash,'ARGON2ID',true);
 INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
 SELECT v_user,role_id,p_actor FROM public.security_roles WHERE code='STAKEHOLDER' AND is_active
 RETURNING assignment_id INTO STRICT v_assignment;
 INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
 VALUES(v_assignment,v_user,p_actor,'GRANT',btrim(p_reason));
 RETURN v_user;
END $$;
ALTER FUNCTION public.epms_stakeholder_enroll(uuid,text,text,text,text,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_stakeholder_enroll(uuid,text,text,text,text,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_stakeholder_enroll(uuid,text,text,text,text,text,text) TO epms_rbac_runtime;

CREATE TABLE public.project_stakeholder_scope_events (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL, project_id uuid NOT NULL, stakeholder_id uuid NOT NULL, actor_id uuid NOT NULL,
 operation text NOT NULL CHECK(operation IN ('ASSIGN','REVOKE')),
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 role_assignment_id uuid, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 CHECK((operation='ASSIGN')=(role_assignment_id IS NOT NULL)), CHECK(stakeholder_id<>actor_id)
);
CREATE INDEX ix_stakeholder_scope_latest ON public.project_stakeholder_scope_events
 (project_id,stakeholder_id,occurred_at DESC,event_id DESC);
CREATE TRIGGER trg_project_stakeholder_scope_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_stakeholder_scope_events FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_stakeholder_scope_events
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.project_stakeholder_scope_events TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_stakeholder_eligible(p_user uuid,p_org uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.external_stakeholder_enrollments e
 JOIN public.users u USING(user_id,organization_id)
 JOIN public.account_types t USING(account_type_id)
 JOIN public.organizations o USING(organization_id)
 JOIN public.security_user_roles a USING(user_id)
 JOIN public.security_roles r USING(role_id)
 WHERE e.user_id=p_user AND e.organization_id=p_org AND u.is_active AND NOT u.is_archived
 AND NOT u.security_restricted AND t.code='EXTERNAL_STAKEHOLDER' AND t.is_active AND o.is_active
 AND r.code='STAKEHOLDER' AND r.is_active AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()))
$$;
CREATE FUNCTION public.epms_stakeholder_scope(p_user uuid,p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.project_stakeholder_scope_events e
 JOIN public.projects p USING(project_id,organization_id)
 JOIN public.security_user_roles a ON a.assignment_id=e.role_assignment_id AND a.user_id=e.stakeholder_id
 JOIN public.security_roles r USING(role_id)
 WHERE e.project_id=p_project AND e.stakeholder_id=p_user AND e.operation='ASSIGN'
 AND e.event_id=(SELECT x.event_id FROM public.project_stakeholder_scope_events x WHERE x.project_id=p_project
  AND x.stakeholder_id=p_user ORDER BY x.occurred_at DESC,x.event_id DESC LIMIT 1)
 AND NOT p.is_archived AND p.setup_status_code='FINALIZED' AND r.code='STAKEHOLDER' AND r.is_active
 AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
 AND public.epms_stakeholder_eligible(p_user,p.organization_id))
$$;
CREATE FUNCTION public.epms_stakeholder_admin(p_actor uuid) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor AND NOT security_restricted
 AND employment_status='ACTIVE' AND public.epms_employee_job_code(p_actor)='ORG_ADMIN'
 AND public.epms_employee_role_active(p_actor,'ORG_ADMIN');
 IF v_org IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Stakeholder administration denied'; END IF;
 RETURN v_org;
END $$;
CREATE FUNCTION public.epms_stakeholder_directory(p_actor uuid,p_query text,p_limit integer,p_offset integer,p_organization text DEFAULT '') RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 v_org:=public.epms_stakeholder_admin(p_actor);
 IF p_query IS NULL OR length(p_query)>200 OR p_organization IS NULL OR length(p_organization)>200 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid search'; END IF;
 WITH matching AS MATERIALIZED (SELECT u.user_id AS id,concat_ws(' ',u.first_name,u.last_name) AS name,
 u.first_name,u.last_name,u.email,e.agency_name AS agency,u.is_active AS active,u.security_restricted AS restricted,u.version
 FROM public.external_stakeholder_enrollments e JOIN public.users u USING(user_id,organization_id)
 WHERE e.organization_id=v_org AND (btrim(p_organization)='' OR lower(e.agency_name)=lower(btrim(p_organization)))
 AND position(lower(btrim(p_query)) in
 lower(concat_ws(' ',u.first_name,u.last_name,u.email,e.agency_name)))>0),
 page AS (SELECT * FROM matching ORDER BY lower(last_name),lower(first_name),lower(agency),id LIMIT p_limit OFFSET p_offset)
 SELECT jsonb_build_object('total',(SELECT count(*) FROM matching),
 'organizations',coalesce((SELECT jsonb_agg(agency ORDER BY lower(agency)) FROM
  (SELECT min(agency_name) AS agency FROM public.external_stakeholder_enrollments WHERE organization_id=v_org
   GROUP BY lower(agency_name)) orgs),'[]'::jsonb),
 'stakeholders',coalesce((SELECT jsonb_agg(to_jsonb(p)-'first_name'-'last_name' ORDER BY lower(last_name),lower(first_name),lower(agency),id) FROM page p),'[]'::jsonb))
 INTO v_result;
 RETURN v_result::text;
END $$;
CREATE FUNCTION public.epms_stakeholder_deactivate(p_actor uuid,p_target uuid,p_version bigint,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; u public.users%ROWTYPE; v_row record;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_stakeholder_admin(p_actor);
 IF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Reason required'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
 SELECT a.* INTO u FROM public.users a JOIN public.external_stakeholder_enrollments e USING(user_id,organization_id)
 WHERE a.user_id=p_target AND a.organization_id=v_org FOR UPDATE OF a;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Stakeholder unavailable'; END IF;
 IF u.version<>p_version OR NOT (u.is_active OR u.security_resume_on_clear)
 OR NOT EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
  WHERE a.user_id=p_target AND r.code='STAKEHOLDER' AND a.revoked_at IS NULL) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Stakeholder state changed'; END IF;
 FOR v_row IN SELECT session_id FROM public.user_auth_sessions WHERE user_id=p_target AND revoked_at IS NULL LOOP
  PERFORM public.epms_auth_revoke_internal(v_row.session_id,'ADMIN_REVOKED');
 END LOOP;
 FOR v_row IN SELECT assignment_id,valid_from FROM public.security_user_roles WHERE user_id=p_target AND revoked_at IS NULL LOOP
  UPDATE public.security_user_roles SET revoked_at=greatest(clock_timestamp(),v_row.valid_from),revoked_by_user_id=p_actor
   WHERE assignment_id=v_row.assignment_id;
  INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
   VALUES(v_row.assignment_id,p_target,p_actor,'REVOKE',btrim(p_reason));
 END LOOP;
 UPDATE public.users SET is_active=false,updated_at=clock_timestamp(),
  updated_by_user_id=p_actor,version=version+1 WHERE user_id=p_target;
 RETURN '{"deactivated":true}';
END $$;
CREATE FUNCTION public.epms_stakeholder_projects(p_actor uuid,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 SELECT organization_id INTO v_org FROM public.external_stakeholder_enrollments WHERE user_id=p_actor;
 IF v_org IS NULL OR NOT public.epms_stakeholder_eligible(p_actor,v_org) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Stakeholder access denied'; END IF;
 WITH scoped AS MATERIALIZED (SELECT d.project_id AS "projectId",d.name,d.lifecycle_status_code AS status,
 d.start_date AS "startDate",d.end_date AS "endDate",public.epms_dashboard_task_completion(d.project_id) AS "taskCompletion"
 FROM public.projects d WHERE d.organization_id=v_org AND public.epms_stakeholder_scope(p_actor,d.project_id)),
 page AS (SELECT * FROM scoped ORDER BY name,"projectId" LIMIT p_limit OFFSET p_offset)
 SELECT jsonb_build_object('total',(SELECT count(*) FROM scoped),
 'statusCounts',(SELECT coalesce(jsonb_object_agg(status,n),'{}'::jsonb) FROM (SELECT status,count(*) n FROM scoped GROUP BY status) x),
 'projects',
 coalesce((SELECT jsonb_agg(to_jsonb(p) ORDER BY name,"projectId") FROM page p),'[]'::jsonb)) INTO v_result;
 RETURN v_result::text;
END $$;

CREATE FUNCTION public.epms_project_stakeholder_candidates(p_actor uuid,p_project uuid,p_query text,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 IF p_query IS NULL OR length(p_query)>200 OR p_offset>10000 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid viewer candidate query'; END IF;
 IF NOT public.epms_project_viewer_manage(p_actor,p_project) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Stakeholder management denied'; END IF;
 SELECT organization_id INTO STRICT v_org FROM public.projects WHERE project_id=p_project;
 WITH scoped AS MATERIALIZED (
  SELECT u.user_id AS id,concat_ws(' ',u.first_name,u.last_name) AS name,e.agency_name AS agency,
   public.epms_stakeholder_eligible(u.user_id,v_org) AS eligible,
   public.epms_stakeholder_scope(u.user_id,p_project) AS active,
   coalesce(latest.operation='ASSIGN',false) AS assigned
  FROM public.users u JOIN public.external_stakeholder_enrollments e USING(user_id,organization_id)
  LEFT JOIN LATERAL (SELECT operation FROM public.project_stakeholder_scope_events x
   WHERE x.project_id=p_project AND x.stakeholder_id=u.user_id ORDER BY x.occurred_at DESC,x.event_id DESC LIMIT 1) latest ON true
  WHERE u.organization_id=v_org AND u.user_id<>p_actor
   AND (public.epms_stakeholder_eligible(u.user_id,v_org) OR latest.operation='ASSIGN')
   AND (CASE WHEN btrim(p_query)='' THEN coalesce(latest.operation='ASSIGN',false)
        ELSE position(lower(btrim(p_query)) in lower(concat_ws(' ',u.first_name,u.last_name,e.agency_name)))>0 END)
 ), page AS (SELECT * FROM scoped ORDER BY assigned DESC,lower(name),id LIMIT p_limit OFFSET p_offset)
 SELECT jsonb_build_object('total',(SELECT count(*) FROM scoped),'viewers',
  coalesce((SELECT jsonb_agg(to_jsonb(p) ORDER BY assigned DESC,lower(name),id) FROM page p),'[]'::jsonb))
 INTO v_result;
 RETURN v_result::text;
END $$;

CREATE FUNCTION public.epms_project_stakeholder_assign(p_actor uuid,p_project uuid,p_stakeholder uuid,p_enabled boolean,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_role uuid; v_latest text; v_id uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_enabled IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid viewer assignment'; END IF;
 IF NOT public.epms_project_viewer_manage(p_actor,p_project) OR p_actor=p_stakeholder THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Stakeholder assignment denied'; END IF;
 SELECT organization_id INTO STRICT v_org FROM public.projects WHERE project_id=p_project FOR UPDATE;
 IF NOT EXISTS(SELECT 1 FROM public.users u WHERE u.user_id=p_stakeholder AND u.organization_id=v_org) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Stakeholder assignment denied'; END IF;
 SELECT operation INTO v_latest FROM public.project_stakeholder_scope_events
 WHERE project_id=p_project AND stakeholder_id=p_stakeholder ORDER BY occurred_at DESC,event_id DESC LIMIT 1;
 IF p_enabled THEN
  IF NOT public.epms_stakeholder_eligible(p_stakeholder,v_org)
   OR public.epms_stakeholder_scope(p_stakeholder,p_project) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Stakeholder assignment unavailable or unchanged'; END IF;
  SELECT a.assignment_id INTO STRICT v_role
  FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
  WHERE a.user_id=p_stakeholder AND r.code='STAKEHOLDER' AND a.revoked_at IS NULL
   AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp());
 ELSIF v_latest IS DISTINCT FROM 'ASSIGN' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Stakeholder assignment unchanged';
 END IF;
 INSERT INTO public.project_stakeholder_scope_events(organization_id,project_id,stakeholder_id,actor_id,operation,reason,role_assignment_id)
 VALUES(v_org,p_project,p_stakeholder,p_actor,CASE WHEN p_enabled THEN 'ASSIGN' ELSE 'REVOKE' END,btrim(p_reason),v_role)
 RETURNING event_id INTO v_id;
 RETURN jsonb_build_object('eventId',v_id,'assigned',p_enabled)::text;
END $$;
ALTER FUNCTION public.epms_stakeholder_eligible(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_stakeholder_eligible(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
ALTER FUNCTION public.epms_stakeholder_scope(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_stakeholder_scope(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
ALTER FUNCTION public.epms_stakeholder_admin(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_stakeholder_admin(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
ALTER FUNCTION public.epms_stakeholder_directory(uuid,text,integer,integer,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_stakeholder_directory(uuid,text,integer,integer,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_stakeholder_directory(uuid,text,integer,integer,text) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_stakeholder_deactivate(uuid,uuid,bigint,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_stakeholder_deactivate(uuid,uuid,bigint,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_stakeholder_deactivate(uuid,uuid,bigint,text) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_stakeholder_projects(uuid,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_stakeholder_projects(uuid,integer,integer) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_stakeholder_projects(uuid,integer,integer) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_stakeholder_candidates(uuid,uuid,text,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_stakeholder_candidates(uuid,uuid,text,integer,integer) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_stakeholder_candidates(uuid,uuid,text,integer,integer) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_stakeholder_assign(uuid,uuid,uuid,boolean,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_stakeholder_assign(uuid,uuid,uuid,boolean,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_stakeholder_assign(uuid,uuid,uuid,boolean,text) TO epms_rbac_runtime;

CREATE OR REPLACE FUNCTION public.epms_recovery_request(p_email text,p_account_hmac text,p_hash bytea,p_source_hmac text)
RETURNS TABLE(event_id uuid,target_user_id uuid,delivery_email text,attempt_count integer,event_type text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user uuid; v_now timestamptz; v_count integer; v_version timestamptz;
 v_email text; v_event uuid; v_type text; v_eligible boolean:=false; v_privileged boolean:=false;
BEGIN
 IF p_email IS NULL OR length(p_email) NOT BETWEEN 1 AND 320 OR p_email<>lower(btrim(p_email))
 OR p_account_hmac IS NULL OR p_account_hmac !~ '^[0-9a-f]{64}$'
 OR p_hash IS NULL OR octet_length(p_hash)<>32
 OR p_source_hmac IS NULL OR p_source_hmac !~ '^[0-9a-f]{64}$' THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid recovery request';
 END IF;
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_account_hmac,823145));
 SELECT u.user_id INTO v_user FROM public.users u WHERE lower(u.email)=p_email;
 IF v_user IS NOT NULL THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text,82302026));
 END IF;
 v_now:=clock_timestamp();
 SELECT count(*)::integer+1 INTO v_count FROM public.authentication_recovery_requests r
 WHERE (r.account_lookup_hmac=p_account_hmac OR (v_user IS NOT NULL AND r.target_user_id=v_user))
 AND r.requested_at>v_now-interval '15 minutes';
 IF v_user IS NOT NULL THEN
  v_privileged:=public.epms_recovery_is_privileged(v_user);
  SELECT u.email,c.password_changed_at INTO v_email,v_version
  FROM public.users u JOIN public.user_credentials c USING(user_id)
  JOIN public.account_types a USING(account_type_id) JOIN public.organizations o USING(organization_id)
  WHERE u.user_id=v_user AND lower(u.email)=p_email AND u.is_active AND NOT u.is_archived AND o.is_active
  AND a.code IN ('HUMAN','EXTERNAL_STAKEHOLDER') AND c.password_algorithm_code='ARGON2ID'
  AND NOT c.login_admin_unlock_required;
  v_eligible:=FOUND AND NOT v_privileged AND v_count<=3;
 END IF;
 IF v_eligible THEN
  INSERT INTO public.authentication_recovery_requests(account_lookup_hmac,target_user_id,requested_at,
      token_hash,expires_at,credential_version,email_digest)
  VALUES(p_account_hmac,v_user,v_now,p_hash,v_now+interval '5 minutes',v_version,
      sha256(convert_to(lower(v_email),'UTF8')));
 ELSE
  INSERT INTO public.authentication_recovery_requests(account_lookup_hmac,target_user_id,requested_at)
  VALUES(p_account_hmac,v_user,v_now);
 END IF;
 v_type:=CASE WHEN v_count>3 THEN 'PASSWORD_RECOVERY_PRIORITY'
              WHEN v_count>1 THEN 'PASSWORD_RECOVERY_REPEATED' ELSE 'PASSWORD_RECOVERY_REQUESTED' END;
 v_event:=uuidv7();
 INSERT INTO public.authentication_security_events(event_id,event_type,target_user_id,account_lookup_hmac,source_ip_hmac,
     reason,outcome)
 VALUES(v_event,v_type,v_user,p_account_hmac,p_source_hmac,'RECOVERY_REQUEST',
     CASE WHEN v_eligible THEN 'ACCEPTED' ELSE 'REJECTED' END);
 IF v_privileged THEN
  v_event:=uuidv7();
  INSERT INTO public.authentication_security_events(event_id,event_type,target_user_id,account_lookup_hmac,
      source_ip_hmac,reason,outcome)
  VALUES(v_event,'PASSWORD_RECOVERY_PRIVILEGED',v_user,p_account_hmac,p_source_hmac,
      'INDEPENDENT_VERIFICATION_REQUIRED','REJECTED');
  v_type:='PASSWORD_RECOVERY_PRIVILEGED';
 END IF;
 RETURN QUERY SELECT v_event,v_user,CASE WHEN v_eligible THEN v_email ELSE NULL::text END,v_count,v_type;
END $$;

CREATE OR REPLACE FUNCTION public.epms_recovery_consume(p_hash bytea) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user uuid; r public.authentication_recovery_requests%ROWTYPE; v_now timestamptz;
 v_session uuid; v_reason text:='INVALID_OR_USED_TOKEN'; v_event text:='PASSWORD_RECOVERY_REJECTED';
BEGIN
 IF p_hash IS NOT NULL AND octet_length(p_hash)=32 THEN
  PERFORM pg_advisory_xact_lock_shared(1832,12);
  SELECT target_user_id INTO v_user FROM public.authentication_recovery_requests WHERE token_hash=p_hash;
  IF v_user IS NOT NULL THEN
   PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text,82302026));
   SELECT * INTO r FROM public.authentication_recovery_requests WHERE token_hash=p_hash FOR UPDATE;
   v_now:=clock_timestamp();
   IF r.consumed_at IS NULL AND r.expires_at<=v_now THEN
    v_reason:='EXPIRED_TOKEN'; v_event:='PASSWORD_RECOVERY_EXPIRED';
   ELSIF r.consumed_at IS NULL AND r.expires_at>v_now THEN
    IF ((r.assistance_id IS NULL AND NOT public.epms_recovery_is_privileged(v_user))
      OR (r.assistance_id IS NOT NULL AND public.epms_recovery_assistance_valid(r.assistance_id,v_user)))
      AND EXISTS (
     SELECT 1 FROM public.users u JOIN public.user_credentials c USING(user_id)
     JOIN public.account_types a USING(account_type_id) JOIN public.organizations o USING(organization_id)
     WHERE u.user_id=v_user AND u.is_active AND NOT u.is_archived AND o.is_active AND a.code IN ('HUMAN','EXTERNAL_STAKEHOLDER')
     AND c.password_algorithm_code='ARGON2ID' AND NOT c.login_admin_unlock_required
     AND c.password_changed_at=r.credential_version AND sha256(convert_to(lower(u.email),'UTF8'))=r.email_digest
    ) THEN
     -- Consuming a single valid token also invalidates all other outstanding recovery tokens.
     UPDATE public.authentication_recovery_requests SET consumed_at=v_now
     WHERE target_user_id=v_user AND token_hash IS NOT NULL AND consumed_at IS NULL;
     FOR v_session IN SELECT session_id FROM public.user_auth_sessions
      WHERE user_id=v_user AND revoked_at IS NULL ORDER BY session_id LOOP
      PERFORM public.epms_auth_revoke_internal(v_session,'PASSWORD_CHANGED');
     END LOOP;
     RETURN v_user;
    END IF;
    v_reason:='ACCOUNT_NO_LONGER_ELIGIBLE';
   END IF;
  END IF;
 END IF;
 INSERT INTO public.authentication_security_events(event_type,target_user_id,reason,outcome)
 VALUES(v_event,v_user,v_reason,'REJECTED');
 RETURN NULL;
END $$;

CREATE OR REPLACE FUNCTION public.epms_assisted_recovery_request(p_email text,p_hmac text,p_source text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user uuid; v_now timestamptz; v_version timestamptz; v_email text;
 v_count integer; v_request uuid;
BEGIN
 IF p_email IS NULL OR length(p_email) NOT BETWEEN 1 AND 320 OR p_email<>lower(btrim(p_email))
 OR p_hmac IS NULL OR p_hmac !~ '^[0-9a-f]{64}$'
 OR p_source IS NULL OR p_source !~ '^[0-9a-f]{64}$' THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid recovery request';
 END IF;
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_hmac,823145));
 SELECT u.user_id INTO v_user FROM public.users u WHERE lower(u.email)=p_email;
 IF v_user IS NOT NULL THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text,82302026));
 END IF;
 v_now:=clock_timestamp();
 SELECT count(*)::integer INTO v_count FROM public.authentication_recovery_requests r
 WHERE (r.account_lookup_hmac=p_hmac OR (v_user IS NOT NULL AND r.target_user_id=v_user))
 AND r.requested_at>v_now-interval '15 minutes';
 INSERT INTO public.authentication_recovery_requests(account_lookup_hmac,target_user_id,requested_at)
 VALUES(p_hmac,v_user,v_now);
 IF v_user IS NOT NULL AND v_count<3 THEN
  SELECT u.email,c.password_changed_at INTO v_email,v_version
  FROM public.users u JOIN public.user_credentials c USING(user_id)
  JOIN public.account_types t USING(account_type_id) JOIN public.organizations o USING(organization_id)
  WHERE u.user_id=v_user AND lower(u.email)=p_email AND u.is_active AND NOT u.is_archived
  AND o.is_active AND t.code IN ('HUMAN','EXTERNAL_STAKEHOLDER') AND c.password_algorithm_code='ARGON2ID'
  AND NOT c.login_admin_unlock_required;
  IF FOUND AND NOT EXISTS(SELECT 1 FROM public.authentication_assisted_recovery_requests a
      WHERE a.target_user_id=v_user AND a.second_officer IS NULL
      AND a.credential_version=v_version
      AND COALESCE(a.first_approved_at+interval '15 minutes',a.expires_at)>v_now) THEN
   INSERT INTO public.authentication_assisted_recovery_requests(target_user_id,account_lookup_hmac,
     credential_version,email_digest,requested_at,expires_at)
   VALUES(v_user,p_hmac,v_version,sha256(convert_to(lower(v_email),'UTF8')),v_now,v_now+interval '15 minutes')
   RETURNING request_id INTO v_request;
  END IF;
 END IF;
 INSERT INTO public.authentication_security_events(event_type,target_user_id,account_lookup_hmac,source_ip_hmac,
   correlation_id,reason,outcome)
 VALUES(CASE WHEN v_request IS NOT NULL THEN 'PASSWORD_RECOVERY_ASSISTANCE_REQUESTED'
             WHEN v_count>=3 THEN 'PASSWORD_RECOVERY_PRIORITY' ELSE 'PASSWORD_RECOVERY_REJECTED' END,
   v_user,p_hmac,p_source,v_request,
   CASE WHEN v_request IS NOT NULL THEN 'AWAITING_FIRST_APPROVAL'
        WHEN v_count>=3 THEN 'ASSISTANCE_RATE_LIMIT' ELSE 'ASSISTANCE_REQUEST_NOT_CREATED' END,
   CASE WHEN v_request IS NOT NULL THEN 'ACCEPTED' ELSE 'REJECTED' END);
 RETURN v_request IS NOT NULL;
END $$;

CREATE OR REPLACE FUNCTION public.epms_assisted_recovery_authorize(p_actor uuid,p_request uuid,p_stage text,
 p_reference text,p_verified boolean) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a public.authentication_assisted_recovery_requests%ROWTYPE; v_target uuid;
 v_now timestamptz; v_ok boolean:=false;
BEGIN
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 SELECT target_user_id INTO v_target FROM public.authentication_assisted_recovery_requests WHERE request_id=p_request;
 IF v_target IS NOT NULL AND p_verified IS TRUE AND p_reference ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,79}$' THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(v_target::text,82302026));
  SELECT * INTO a FROM public.authentication_assisted_recovery_requests WHERE request_id=p_request FOR UPDATE;
  v_now:=clock_timestamp();
  IF a.second_officer IS NULL AND public.epms_assisted_recovery_officer(p_actor,v_target)
   AND EXISTS (SELECT 1 FROM public.users u JOIN public.user_credentials c USING(user_id)
    JOIN public.organizations o USING(organization_id) JOIN public.account_types t USING(account_type_id)
    WHERE u.user_id=v_target AND u.is_active AND NOT u.is_archived AND o.is_active AND t.code IN ('HUMAN','EXTERNAL_STAKEHOLDER')
    AND c.password_algorithm_code='ARGON2ID' AND NOT c.login_admin_unlock_required
    AND c.password_changed_at=a.credential_version AND sha256(convert_to(lower(u.email),'UTF8'))=a.email_digest) THEN
   IF p_stage='FIRST' AND a.first_officer IS NULL AND a.expires_at>v_now THEN
    UPDATE public.authentication_assisted_recovery_requests SET first_officer=p_actor,
     first_reference=p_reference,first_approved_at=v_now WHERE request_id=p_request;
    v_ok:=true;
   ELSIF p_stage='SECOND' AND a.first_officer IS NOT NULL AND a.first_officer<>p_actor
    AND a.first_approved_at+interval '15 minutes'>v_now
    AND public.epms_assisted_recovery_officer(a.first_officer,v_target) THEN
    UPDATE public.authentication_assisted_recovery_requests SET second_officer=p_actor,
     second_reference=p_reference,second_approved_at=v_now WHERE request_id=p_request;
    v_ok:=true;
   END IF;
  END IF;
 END IF;
 INSERT INTO public.authentication_security_events(event_type,target_user_id,actor_user_id,correlation_id,reason,outcome)
 VALUES(CASE WHEN v_ok AND p_stage='FIRST' THEN 'PASSWORD_RECOVERY_ASSISTANCE_REQUESTED'
             WHEN v_ok THEN 'PASSWORD_RECOVERY_APPROVED' ELSE 'PASSWORD_RECOVERY_REJECTED' END,
  v_target,p_actor,p_request,CASE WHEN v_ok AND p_stage='FIRST' THEN 'AWAITING_SECOND_APPROVAL'
    WHEN v_ok THEN 'STAGED_APPROVAL_NO_CREDENTIAL' ELSE 'STAGED_APPROVAL_DENIED' END,
  CASE WHEN v_ok THEN 'ACCEPTED' ELSE 'REJECTED' END);
 RETURN v_ok;
END $$;

CREATE OR REPLACE FUNCTION public.epms_assisted_credential_eligible(p_request uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.authentication_assisted_credentials t
 JOIN public.authentication_assisted_recovery_requests a USING(request_id,target_user_id)
 JOIN public.users u ON u.user_id=t.target_user_id JOIN public.user_credentials c ON c.user_id=u.user_id
 JOIN public.organizations o ON o.organization_id=u.organization_id
 JOIN public.account_types k ON k.account_type_id=u.account_type_id
 WHERE t.request_id=p_request AND t.invalidated_at IS NULL AND t.completed_at IS NULL
 AND u.is_active AND NOT u.is_archived AND o.is_active AND k.code IN ('HUMAN','EXTERNAL_STAKEHOLDER')
 AND c.password_algorithm_code='ARGON2ID' AND c.screening_status='RECOVERY_REQUIRED'
 AND c.password_changed_at=t.credential_version AND NOT c.login_admin_unlock_required
 AND sha256(convert_to(lower(u.email),'UTF8'))=a.email_digest
 AND public.epms_assisted_recovery_officer(a.first_officer,t.target_user_id)
 AND public.epms_assisted_recovery_officer(a.second_officer,t.target_user_id));
$$;

CREATE OR REPLACE FUNCTION public.epms_employee_security_restriction_change(p_actor uuid,p_target uuid,p_version bigint,
 p_operation text,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_code text:='DENIED'; v_position text; u public.users%ROWTYPE; s record; t record;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_position:=public.epms_employee_security_active_position(p_actor);
 IF p_actor IS DISTINCT FROM p_target AND (v_position='CYBERSECURITY_MANAGER' OR
    (p_operation='IMPOSE' AND public.epms_employee_restriction_clearance(p_actor))) THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
  SELECT * INTO u FROM public.users WHERE user_id=p_target AND organization_id=(SELECT organization_id FROM public.users WHERE user_id=p_actor)
   AND EXISTS(SELECT 1 FROM public.account_types a WHERE a.account_type_id=users.account_type_id AND a.code IN ('HUMAN','EXTERNAL_STAKEHOLDER') AND a.is_active)
   FOR UPDATE;
  IF FOUND THEN
   IF p_version IS DISTINCT FROM u.version THEN v_code:='STALE';
   ELSIF p_operation IS NULL OR p_operation NOT IN ('IMPOSE','LIFT') OR p_reason IS NULL
     OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN v_code:='INVALID';
   ELSIF p_operation='IMPOSE' AND (u.security_restricted OR u.is_archived) THEN v_code:='INVALID';
   ELSIF p_operation='LIFT' AND NOT u.security_restricted THEN v_code:='INVALID';
   ELSIF p_operation='IMPOSE' AND v_position<>'CYBERSECURITY_MANAGER'
    AND public.epms_employee_security_active_position(p_target)='CYBERSECURITY_MANAGER' THEN v_code:='DENIED';
   ELSIF p_operation='IMPOSE' AND public.epms_employee_security_active_position(p_target)='CYBERSECURITY_MANAGER'
    AND NOT EXISTS(SELECT 1 FROM public.employee_security_positions p WHERE p.user_id<>p_target
     AND p.organization_id=u.organization_id AND public.epms_employee_security_active_position(p.user_id)='CYBERSECURITY_MANAGER') THEN v_code:='BLOCKED';
   ELSIF p_operation='IMPOSE' AND u.is_active AND (u.employment_status<>'ACTIVE' AND NOT (u.employment_status='NOT_RECORDED' AND
     u.account_type_id='0199a000-0000-7000-8000-000000000004')) THEN v_code:='BLOCKED';
   ELSIF p_operation='LIFT' AND u.security_resume_on_clear AND ((u.employment_status<>'ACTIVE' AND NOT (u.employment_status='NOT_RECORDED' AND
     u.account_type_id='0199a000-0000-7000-8000-000000000004')) OR u.is_archived)
     THEN v_code:='BLOCKED';
   ELSE
    BEGIN
     IF p_operation='IMPOSE' THEN
      UPDATE public.users SET security_restricted=true,security_resume_on_clear=u.is_active,is_active=false,
       updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1 WHERE user_id=p_target;
      FOR s IN SELECT session_id FROM public.user_auth_sessions WHERE user_id=p_target AND revoked_at IS NULL ORDER BY session_id LOOP
       PERFORM public.epms_auth_revoke_internal(s.session_id,'SECURITY_EVENT');
      END LOOP;
      -- Temporary restrictions never grant emergency alternate leadership automatically.
      -- If the last eligible lead is lost, deactivate the Team while preserving its assignments.
      FOR t IN SELECT q.* FROM public.teams q WHERE q.is_active AND EXISTS(
       SELECT 1 FROM public.team_leadership_assignments l WHERE l.team_id=q.team_id AND l.user_id=p_target AND l.ended_at IS NULL)
       AND NOT public.epms_team_has_eligible_leader(q.team_id) ORDER BY q.team_id FOR UPDATE OF q LOOP
       INSERT INTO public.team_lifecycle_events(organization_id,team_id,actor_user_id,from_status,to_status,resulting_version,reason)
        VALUES(t.organization_id,t.team_id,p_actor,'ACTIVE','INACTIVE',t.version+1,'Temporary security restriction: eligible leadership unavailable');
       UPDATE public.teams SET lifecycle_status='INACTIVE',is_active=false,updated_by_user_id=p_actor,
        updated_at=clock_timestamp(),version=version+1 WHERE team_id=t.team_id;
      END LOOP;
     ELSE
      -- Restore only access that was active before this restriction and has not
      -- subsequently been independently disabled. Never reactivate a Team here.
      UPDATE public.users SET security_restricted=false,security_resume_on_clear=false,
       is_active=(u.security_resume_on_clear AND (u.employment_status='ACTIVE' OR (u.employment_status='NOT_RECORDED' AND
        u.account_type_id='0199a000-0000-7000-8000-000000000004')) AND NOT u.is_archived
        AND (NOT EXISTS(SELECT 1 FROM public.account_types a WHERE a.account_type_id=u.account_type_id
         AND a.code='EXTERNAL_STAKEHOLDER') OR EXISTS(SELECT 1 FROM public.security_user_roles a
         JOIN public.security_roles r USING(role_id) WHERE a.user_id=p_target AND r.code='STAKEHOLDER'
         AND a.revoked_at IS NULL))),
       updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1 WHERE user_id=p_target;
     END IF;
     v_code:='APPLIED';
    EXCEPTION WHEN integrity_constraint_violation OR raise_exception OR insufficient_privilege THEN v_code:='BLOCKED'; END;
   END IF;
  END IF;
 END IF;
 INSERT INTO public.employee_security_restriction_history(actor_user_id,target_user_id,operation,outcome,before_restricted,after_restricted,reason)
 VALUES(p_actor,p_target,coalesce(left(p_operation,40),'INVALID'),v_code,
  CASE WHEN v_code='APPLIED' THEN u.security_restricted END,
  CASE WHEN v_code='APPLIED' THEN p_operation='IMPOSE' END,CASE WHEN v_code='APPLIED' THEN btrim(p_reason) END);
 RETURN v_code;
END $$;

CREATE OR REPLACE FUNCTION public.epms_employee_security_restriction_directory(p_actor uuid,p_search text,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_manager boolean; v_result text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_manager:=coalesce(public.epms_employee_security_active_position(p_actor)='CYBERSECURITY_MANAGER',false);
 IF (v_manager OR public.epms_employee_restriction_clearance(p_actor)) AND p_search IS NOT NULL AND length(p_search)<=200
 AND p_limit BETWEEN 1 AND 100 AND p_offset>=0 THEN
  SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
  WITH eligible AS MATERIALIZED (
   SELECT u.user_id,u.first_name,u.last_name,u.email,a.code AS account_type,u.is_active,u.is_archived,u.employment_status,u.security_restricted,u.version,
    public.epms_employee_security_position(u.user_id) AS position_code,
    public.epms_employee_restriction_clearance(u.user_id) AS clearance
   FROM public.users u JOIN public.account_types a USING(account_type_id)
   WHERE u.organization_id=v_org AND a.code IN ('HUMAN','EXTERNAL_STAKEHOLDER') AND u.user_id<>p_actor
    AND (NOT u.is_archived OR u.security_restricted)
    AND (btrim(p_search)<>'' AND position(lower(btrim(p_search)) in lower(concat_ws(' ',u.first_name,u.last_name,u.email)))>0)
  ), page AS (SELECT * FROM eligible ORDER BY lower(last_name),lower(first_name),user_id LIMIT p_limit OFFSET p_offset)
  SELECT jsonb_build_object('canLift',v_manager,'matchingTotal',(SELECT count(*) FROM eligible),
   'employees',coalesce((SELECT jsonb_agg(jsonb_build_object('userId',p.user_id,'name',concat_ws(' ',p.first_name,p.last_name),
    'email',p.email,'accountType',p.account_type,'active',p.is_active,'archived',p.is_archived,'employmentStatus',p.employment_status,
    'securityRestricted',p.security_restricted,'version',p.version,'position',p.position_code,'clearance',p.clearance)
    ORDER BY lower(p.last_name),lower(p.first_name),p.user_id) FROM page p),'[]'::jsonb))::text INTO v_result;
 END IF;
 IF v_result IS NULL OR btrim(p_search)<>'' THEN
  INSERT INTO public.employee_security_restriction_history(actor_user_id,operation,outcome,reason)
   VALUES(p_actor,'DIRECTORY',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'APPLIED' END,
    concat('Searched for: ',CASE WHEN p_search IS NULL OR length(p_search)>200 THEN '[invalid search]'
      WHEN btrim(p_search)='' THEN '[blank]' ELSE regexp_replace(btrim(p_search),'[[:cntrl:]]',' ','g') END,
      CASE WHEN v_result IS NULL THEN '' ELSE concat(' — ',v_result::jsonb->>'matchingTotal',' matching employee(s)') END));
 END IF;
 RETURN v_result;
END $$;

CREATE OR REPLACE FUNCTION public.epms_recovery_notice_claim()
RETURNS TABLE(notice_id uuid,lease_id uuid,event_id uuid,event_type text,email text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE n public.authentication_recovery_notices%ROWTYPE; v_email text; v_lease uuid;
BEGIN
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 SELECT q.* INTO n FROM public.authentication_recovery_notices q
 WHERE q.delivered_at IS NULL AND q.cancelled_at IS NULL AND q.next_attempt_at<=clock_timestamp()
 AND (q.lease_until IS NULL OR q.lease_until<=clock_timestamp())
 ORDER BY q.next_attempt_at,q.notice_id LIMIT 1 FOR UPDATE SKIP LOCKED;
 IF NOT FOUND THEN RETURN; END IF;
 SELECT u.email INTO v_email FROM public.users u JOIN public.organizations o USING(organization_id)
 JOIN public.account_types a USING(account_type_id)
 WHERE u.user_id=n.recipient_id AND u.is_active AND NOT u.is_archived AND o.is_active AND a.code IN ('HUMAN','EXTERNAL_STAKEHOLDER')
 AND (CASE WHEN n.event_type='PASSWORD_RECOVERY_ASSISTANCE_REQUESTED' THEN EXISTS (
 SELECT 1 FROM public.authentication_security_events e
 JOIN public.authentication_assisted_recovery_requests r ON r.request_id=e.correlation_id
 WHERE e.event_id=n.event_id AND r.second_officer IS NULL
 AND public.epms_assisted_recovery_officer(u.user_id,r.target_user_id)
 AND ((e.reason='AWAITING_FIRST_APPROVAL' AND r.first_officer IS NULL AND r.expires_at>clock_timestamp())
 OR (e.reason='AWAITING_SECOND_APPROVAL' AND r.first_officer<>u.user_id
 AND public.epms_assisted_recovery_officer(r.first_officer,r.target_user_id)
 AND r.first_approved_at+interval '15 minutes'>clock_timestamp())))
 ELSE n.owner_notice OR u.user_id IN (SELECT user_id FROM public.epms_recovery_security_recipients()) END);
 IF v_email IS NULL THEN
  UPDATE public.authentication_recovery_notices q SET cancelled_at=clock_timestamp(),lease_id=NULL,lease_until=NULL
  WHERE q.notice_id=n.notice_id;
  RETURN;
 END IF;
 v_lease:=uuidv7();
 UPDATE public.authentication_recovery_notices q SET lease_id=v_lease,
 lease_until=clock_timestamp()+interval '2 minutes',attempts=q.attempts+1 WHERE q.notice_id=n.notice_id;
 RETURN QUERY SELECT n.notice_id,v_lease,n.event_id,n.event_type,v_email;
END $$;

CREATE OR REPLACE FUNCTION public.epms_rbac_guard_assignment() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$
DECLARE v_role text; v_actor uuid; v_current boolean; v_count integer;
BEGIN
 PERFORM pg_advisory_xact_lock(1832, 12);
 IF TG_OP = 'DELETE' THEN
  RAISE EXCEPTION 'Role assignments must be revoked, not deleted';
 END IF;
 SELECT code INTO v_role FROM public.security_roles WHERE role_id=NEW.role_id;
 IF v_role IS NULL THEN RAISE EXCEPTION 'Unknown RBAC role'; END IF;
 IF (TG_OP='INSERT' OR NEW.revoked_at IS NULL) AND NOT EXISTS (SELECT 1 FROM public.users u JOIN public.account_types a ON a.account_type_id=u.account_type_id
                WHERE u.user_id=NEW.user_id AND ((a.code='HUMAN' AND v_role<>'STAKEHOLDER') OR (a.code='EXTERNAL_STAKEHOLDER' AND v_role='STAKEHOLDER')) AND u.is_active AND NOT u.is_archived)
 THEN RAISE EXCEPTION 'RBAC roles require an active HUMAN account'; END IF;
 IF v_role='SYSTEM_ADMIN' AND NEW.valid_until IS NOT NULL THEN
  RAISE EXCEPTION 'SYSTEM_ADMIN assignment cannot expire automatically'; END IF;
 IF TG_OP='UPDATE' THEN
  IF NEW.user_id IS DISTINCT FROM OLD.user_id OR NEW.role_id IS DISTINCT FROM OLD.role_id
     OR NEW.granted_by_user_id IS DISTINCT FROM OLD.granted_by_user_id
     OR NEW.valid_from IS DISTINCT FROM OLD.valid_from OR NEW.created_at IS DISTINCT FROM OLD.created_at
     OR NEW.valid_until IS DISTINCT FROM OLD.valid_until
     OR NEW.grant_team_event_id IS DISTINCT FROM OLD.grant_team_event_id
  THEN RAISE EXCEPTION 'Role assignment identity and validity are immutable'; END IF;
  IF OLD.revoked_at IS NOT NULL AND (NEW.revoked_at IS DISTINCT FROM OLD.revoked_at
                                    OR NEW.revoked_by_user_id IS DISTINCT FROM OLD.revoked_by_user_id
                                    OR NEW.revoke_team_event_id IS DISTINCT FROM OLD.revoke_team_event_id)
  THEN RAISE EXCEPTION 'Revocation cannot be reversed or rewritten'; END IF;
  IF OLD.revoked_at IS NULL AND NEW.revoked_at IS NOT NULL AND NEW.revoked_by_user_id IS NULL AND NEW.revoke_team_event_id IS NULL
  THEN RAISE EXCEPTION 'Revocation requires an actor'; END IF;
 END IF;
 -- Only the protected operation owner can attach a trusted Team event.
 IF NEW.grant_team_event_id IS NOT NULL AND v_role<>'TEAM_LEAD' THEN
  RAISE EXCEPTION 'Team event cannot grant unrelated role'; END IF;
 IF NEW.revoke_team_event_id IS NOT NULL AND NOT EXISTS (
  SELECT 1 FROM public.team_operation_events e WHERE e.event_id=NEW.revoke_team_event_id
  AND e.operation='EMERGENCY' AND e.target_user_id=NEW.user_id AND v_role='TEAM_LEAD') THEN
  RAISE EXCEPTION 'Invalid emergency revocation provenance'; END IF;
 IF TG_OP='UPDATE' AND v_role='TEAM_LEAD' AND NEW.revoked_at IS NOT NULL
 AND EXISTS (SELECT 1 FROM public.team_leadership_assignments l
 WHERE l.rbac_assignment_id=NEW.assignment_id AND l.ended_at IS NULL) THEN
  RAISE EXCEPTION 'Close Team leadership through protected operation before role revocation'; END IF;
 -- AUDITOR cannot coexist with any other role (including SYSTEM_ADMIN).
 IF NEW.revoked_at IS NULL AND (TG_OP='INSERT' OR OLD.revoked_at IS NOT NULL) THEN
  IF v_role='AUDITOR' AND EXISTS (
   SELECT 1 FROM public.security_user_roles x WHERE x.user_id=NEW.user_id AND x.revoked_at IS NULL
     AND (TG_OP='INSERT' OR x.assignment_id<>NEW.assignment_id)
  ) THEN RAISE EXCEPTION 'AUDITOR role cannot be combined with another role'; END IF;
  IF v_role<>'AUDITOR' AND EXISTS (
   SELECT 1 FROM public.security_user_roles x JOIN public.security_roles r ON r.role_id=x.role_id
   WHERE x.user_id=NEW.user_id AND x.revoked_at IS NULL AND r.code='AUDITOR'
     AND (TG_OP='INSERT' OR x.assignment_id<>NEW.assignment_id)
  ) THEN RAISE EXCEPTION 'AUDITOR role cannot be combined with another role'; END IF;
 END IF;
 -- Never allow revocation of the final active administrator.
 IF TG_OP='UPDATE' AND v_role='SYSTEM_ADMIN' AND OLD.revoked_at IS NULL AND NEW.revoked_at IS NOT NULL THEN
  SELECT count(*) INTO v_count FROM public.security_user_roles x
   JOIN public.security_roles r ON r.role_id=x.role_id
   JOIN public.users u ON u.user_id=x.user_id
   JOIN public.account_types a ON a.account_type_id=u.account_type_id
   WHERE r.code='SYSTEM_ADMIN' AND x.revoked_at IS NULL AND x.valid_from<=clock_timestamp()
    AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp())
    AND u.is_active AND NOT u.is_archived AND a.code='HUMAN'
    AND x.assignment_id<>OLD.assignment_id;
  IF v_count=0 THEN RAISE EXCEPTION 'Cannot revoke the last active SYSTEM_ADMIN'; END IF;
 END IF;
 RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_workspace_overview(p_actor uuid,p_project uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_org uuid;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND organization_id=v_org AND NOT is_archived;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project overview unavailable'; END IF;
 IF public.epms_project_viewer_scope(p_actor,p_project) THEN
 RETURN jsonb_build_object('projectId',d.project_id,'name',d.name,'status',d.lifecycle_status_code,
  'startDate',d.start_date,'endDate',d.end_date,'viewerRead',true,'taskCompletion',public.epms_dashboard_task_completion(p_project),
  'canReadTasks',false,'canReadDraft',false,'canEditDraft',false,'canReadOperational',false)::text;
 END IF;
 IF public.epms_project_viewer_eligible(p_actor,v_org) OR NOT public.epms_project_portfolio_scope(p_actor,p_project) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project overview unavailable'; END IF;
 RETURN jsonb_build_object('projectId',d.project_id,'name',d.name,
  'status',coalesce(d.lifecycle_status_code,d.setup_status_code),'startDate',d.start_date,'endDate',d.end_date,
  'canManageViewers',public.epms_project_viewer_manage(p_actor,p_project),
  'canManageStakeholders',public.epms_project_viewer_manage(p_actor,p_project),
  'canReadTasks',(d.setup_status_code='FINALIZED'
   AND public.epms_project_collaboration_actor_eligible(p_actor)
   AND (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
    OR public.epms_project_development_actor(p_actor,p_project))) IS TRUE,
  'canReadDraft',public.epms_project_workspace_draft_scope(p_actor,p_project,'PROJECT_READ'),
  'canEditDraft',public.epms_project_workspace_draft_scope(p_actor,p_project,'PROJECT_UPDATE'),
  'canReadOperational',d.setup_status_code='FINALIZED'
   AND public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ'))::text;
END $$;

CREATE OR REPLACE FUNCTION public.epms_appearance_preferences(p_actor uuid,p_update boolean,p_version bigint,
 p_theme text,p_density text,p_sidebar text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET lock_timeout='5s' AS $$
DECLARE v_pref public.user_appearance_preferences%ROWTYPE;
BEGIN
 IF current_setting('transaction_isolation')<>'read committed' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 IF NOT EXISTS(SELECT 1 FROM public.users u JOIN public.account_types t USING(account_type_id)
  WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND t.code IN ('HUMAN','EXTERNAL_STAKEHOLDER') AND t.is_active) THEN RETURN NULL; END IF;
 IF p_update IS NULL OR (NOT p_update AND (p_version IS NOT NULL OR p_theme IS NOT NULL
  OR p_density IS NOT NULL OR p_sidebar IS NOT NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid appearance request'; END IF;
 SELECT * INTO v_pref FROM public.user_appearance_preferences WHERE user_id=p_actor;
 IF p_update THEN
  IF p_version IS NULL OR p_version<0 OR p_theme IS NULL OR p_theme NOT IN ('SYSTEM','LIGHT','DARK')
   OR p_density IS NULL OR p_density NOT IN ('COMFORTABLE','COMPACT')
   OR p_sidebar IS NULL OR p_sidebar NOT IN ('EXPANDED','COLLAPSED') THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid appearance preferences'; END IF;
  IF p_version<>coalesce(v_pref.version,0) THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale appearance version'; END IF;
  INSERT INTO public.user_appearance_preferences AS pref(user_id,theme,density,sidebar,version)
  VALUES(p_actor,p_theme,p_density,p_sidebar,1)
  ON CONFLICT(user_id) DO UPDATE SET theme=EXCLUDED.theme,density=EXCLUDED.density,
   sidebar=EXCLUDED.sidebar,version=pref.version+1,updated_at=clock_timestamp()
  RETURNING * INTO v_pref;
 END IF;
 RETURN jsonb_build_object('theme',coalesce(v_pref.theme,'SYSTEM'),'density',coalesce(v_pref.density,'COMFORTABLE'),
  'sidebar',coalesce(v_pref.sidebar,'EXPANDED'),'version',coalesce(v_pref.version,0))::text;
END $$;

CREATE OR REPLACE FUNCTION public.epms_employee_cybersecurity_dashboard(p_actor uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_position text; v_clearance boolean; v_result text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_position:=public.epms_employee_security_active_position(p_actor);
 IF v_position IN ('CYBERSECURITY_MANAGER','CYBERSECURITY_ANALYST') THEN
  SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
  v_clearance:=v_position='CYBERSECURITY_MANAGER' OR public.epms_employee_restriction_clearance(p_actor);
  WITH people AS MATERIALIZED (
   SELECT u.user_id,u.first_name,u.last_name,concat_ws(' ',u.first_name,u.last_name) AS name,
    u.is_active,u.security_restricted,
    d.department_id IS NOT NULL AND NOT u.is_archived AND u.employment_status<>'SEPARATED' AS cyber,
    CASE WHEN d.department_id IS NOT NULL THEN public.epms_employee_security_position(u.user_id) END AS position_code,
    CASE WHEN d.department_id IS NOT NULL THEN public.epms_employee_security_active_position(u.user_id) END AS active_position,
    CASE WHEN d.department_id IS NOT NULL THEN public.epms_employee_restriction_clearance(u.user_id) ELSE false END AS clearance
   FROM public.users u JOIN public.account_types t USING(account_type_id)
   LEFT JOIN public.employee_security_departments d ON d.organization_id=u.organization_id
    AND d.department_id=u.department_id AND d.department_code='CYBERSECURITY'
   WHERE u.organization_id=v_org AND t.code IN ('HUMAN','EXTERNAL_STAKEHOLDER') AND (NOT u.is_archived OR u.security_restricted)
  )
  SELECT jsonb_build_object('position',v_position,'canRestrict',v_clearance,
   'cyberEmployees',count(*) FILTER (WHERE cyber),
   'activeCyberAccounts',count(*) FILTER (WHERE cyber AND is_active),
   'inactiveCyberAccounts',count(*) FILTER (WHERE cyber AND NOT is_active),
   'cyberManagers',count(*) FILTER (WHERE cyber AND position_code='CYBERSECURITY_MANAGER'),
   'cyberSpecialists',count(*) FILTER (WHERE cyber AND position_code='CYBERSECURITY_ANALYST'),
   'awaitingAppointment',count(*) FILTER (WHERE cyber AND position_code IS NULL),
   'restrictedAccounts',CASE WHEN v_clearance THEN count(*) FILTER (WHERE security_restricted) END,
   'restrictedCyberAccounts',CASE WHEN v_clearance THEN count(*) FILTER (WHERE cyber AND security_restricted) END,
   'clearedSpecialists',CASE WHEN v_position='CYBERSECURITY_MANAGER' THEN count(*) FILTER (WHERE cyber AND clearance) END,
   'unclearedSpecialists',CASE WHEN v_position='CYBERSECURITY_MANAGER' THEN count(*) FILTER (WHERE cyber AND active_position='CYBERSECURITY_ANALYST' AND NOT clearance) END,
   'people',jsonb_build_object(
    'cyberEmployees',coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber),'[]'::jsonb),
    'activeCyberAccounts',coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND is_active),'[]'::jsonb),
    'inactiveCyberAccounts',coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND NOT is_active),'[]'::jsonb),
    'cyberManagers',coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND position_code='CYBERSECURITY_MANAGER'),'[]'::jsonb),
    'cyberSpecialists',coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND position_code='CYBERSECURITY_ANALYST'),'[]'::jsonb),
    'awaitingAppointment',coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND position_code IS NULL),'[]'::jsonb),
    'restrictedAccounts',CASE WHEN v_clearance THEN coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE security_restricted),'[]'::jsonb) END,
    'restrictedCyberAccounts',CASE WHEN v_clearance THEN coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND security_restricted),'[]'::jsonb) END,
    'clearedSpecialists',CASE WHEN v_position='CYBERSECURITY_MANAGER' THEN coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND clearance),'[]'::jsonb) END,
    'unclearedSpecialists',CASE WHEN v_position='CYBERSECURITY_MANAGER' THEN coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND active_position='CYBERSECURITY_ANALYST' AND NOT clearance),'[]'::jsonb) END))::text INTO v_result FROM people;
 END IF;
 RETURN v_result;
END $$;
