-- Scoped operational team administration. Reuse the V26/V48 temporal relationships.
SELECT pg_advisory_xact_lock(1832,12);
-- Preserve a manager-created team's approved functional boundary, including pending PAD setup.
ALTER TABLE public.teams ADD COLUMN requested_operational_function_code varchar(50)
 REFERENCES public.project_operational_functions(code);

CREATE FUNCTION public.epms_team_manager_kind(p_actor uuid,p_org uuid) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT CASE
  WHEN public.epms_employee_job_code(p_actor)='PROJECT_MANAGER'
   AND public.epms_project_role_allowed(p_actor,p_org,'PROJECT_MANAGER','PROJECT_DEVELOPMENT_TEAM_ALLOCATE')
   THEN 'PROJECT_MANAGEMENT'
  WHEN public.epms_employee_job_code(p_actor)='PAD_MANAGER' AND EXISTS (
   SELECT 1 FROM public.project_organizational_sections s WHERE s.organization_id=p_org
   AND s.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
   AND public.epms_project_pad_has_authority(p_actor,s.section_id,'PROJECT_PAD_TEAM_ALLOCATE'))
   THEN 'PROJECT_ASSURANCE_DELIVERY' END
 WHERE EXISTS (SELECT 1 FROM public.users u WHERE u.user_id=p_actor AND u.organization_id=p_org
  AND u.is_active AND NOT u.is_archived AND NOT u.security_restricted AND u.employment_status='ACTIVE');
$$;
ALTER FUNCTION public.epms_team_manager_kind(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_team_manager_kind(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_manager_kind(uuid,uuid) TO CURRENT_USER;

-- PMs may read their own development teams or teams on projects they currently manage.
-- Changes to shared teams require authority over every ongoing project using the team.
-- PAD scope remains appointment-scoped, and a proposed PAD team needs ORG_ADMIN classification.
CREATE FUNCTION public.epms_team_manager_scope(p_actor uuid,p_team uuid,p_write boolean) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.teams t
 LEFT JOIN public.project_team_classifications c ON c.team_id=t.team_id
  AND c.organization_id=t.organization_id AND c.ended_at IS NULL
 WHERE t.team_id=p_team AND NOT t.is_archived AND (
  (public.epms_team_manager_kind(p_actor,t.organization_id)='PROJECT_MANAGEMENT'
   AND c.team_function_code='DEVELOPMENT'
   AND (t.created_by_user_id=p_actor OR EXISTS (
    SELECT 1 FROM public.project_team_participations p JOIN public.projects d USING(project_id)
    WHERE p.team_id=t.team_id AND p.ended_at IS NULL AND NOT d.is_archived
     AND coalesce(d.lifecycle_status_code,'') NOT IN ('COMPLETED','CANCELLED')
     AND public.epms_project_effective_pm(p_actor,p.project_id,'PROJECT_DEVELOPMENT_TEAM_ALLOCATE')))
   AND (NOT p_write OR NOT EXISTS (
    SELECT 1 FROM public.project_team_participations p JOIN public.projects d USING(project_id)
    WHERE p.team_id=t.team_id AND p.ended_at IS NULL AND NOT d.is_archived
     AND coalesce(d.lifecycle_status_code,'') NOT IN ('COMPLETED','CANCELLED')
     AND NOT public.epms_project_effective_pm(p_actor,p.project_id,'PROJECT_DEVELOPMENT_TEAM_ALLOCATE'))))
  OR (public.epms_team_manager_kind(p_actor,t.organization_id)='PROJECT_ASSURANCE_DELIVERY'
   AND ((c.team_function_code IN ('REVIEW','RETURN_ASSESSMENT','DELIVERY')
     AND public.epms_project_pad_has_authority(p_actor,c.section_id,'PROJECT_PAD_TEAM_ALLOCATE'))
    OR (NOT p_write AND c.classification_id IS NULL AND t.created_by_user_id=p_actor
     AND t.requested_operational_function_code='PROJECT_ASSURANCE_DELIVERY')))));
$$;
ALTER FUNCTION public.epms_team_manager_scope(uuid,uuid,boolean) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_team_manager_scope(uuid,uuid,boolean)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_manager_scope(uuid,uuid,boolean) TO CURRENT_USER;

-- Shared job predicate used for both candidate reads and classification writes.
CREATE FUNCTION public.epms_team_job_matches(p_user uuid,p_function text) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT CASE WHEN p_function='DEVELOPMENT' THEN coalesce(public.epms_employee_job_code(p_user),'')
   IN ('TEAM_LEAD','MEMBER','PROJECT_MANAGER')
  WHEN p_function IN ('REVIEW','RETURN_ASSESSMENT','DELIVERY') THEN coalesce(public.epms_employee_job_code(p_user),'')
   IN ('PAD_TEAM_LEAD','PAD_TEAM_MEMBER','PAD_MANAGER')
  WHEN p_function IS NULL THEN coalesce(public.epms_employee_job_code(p_user),'')
   IN ('TEAM_LEAD','MEMBER','PROJECT_MANAGER','PAD_TEAM_LEAD','PAD_TEAM_MEMBER','PAD_MANAGER')
  ELSE false END;
$$;
ALTER FUNCTION public.epms_team_job_matches(uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_team_job_matches(uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_job_matches(uuid,text) TO CURRENT_USER;

-- Only PM-created development teams receive automatic classification. PAD classification
-- remains a separate existing Organization Administrator command, not a new grant.
CREATE FUNCTION public.epms_team_classify_new_development(p_actor uuid,p_team uuid,p_reason text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_section uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT t.organization_id,s.section_id INTO v_org,v_section FROM public.teams t
 JOIN public.project_organizational_sections s ON s.organization_id=t.organization_id
  AND s.operational_function_code='PROJECT_MANAGEMENT'
 WHERE t.team_id=p_team AND t.created_by_user_id=p_actor AND t.lifecycle_status='PENDING_SETUP'
  AND t.requested_operational_function_code='PROJECT_MANAGEMENT'
  AND public.epms_team_manager_kind(p_actor,t.organization_id)='PROJECT_MANAGEMENT';
 IF NOT FOUND THEN RAISE EXCEPTION 'Development Team creation denied' USING ERRCODE='42501'; END IF;
 INSERT INTO public.project_team_classifications(organization_id,team_id,section_id,operational_function_code,
  team_function_code,classified_by_user_id,version,classification_reason)
 VALUES(v_org,p_team,v_section,'PROJECT_MANAGEMENT','DEVELOPMENT',p_actor,0,btrim(p_reason));
END $$;
ALTER FUNCTION public.epms_team_classify_new_development(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_team_classify_new_development(uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_classify_new_development(uuid,uuid,text) TO CURRENT_USER;

CREATE FUNCTION public.epms_team_classification_job_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF EXISTS (SELECT 1 FROM public.teams t WHERE t.team_id=NEW.team_id
  AND t.requested_operational_function_code IS NOT NULL
  AND t.requested_operational_function_code<>NEW.operational_function_code)
 OR EXISTS (SELECT 1 FROM public.team_memberships m WHERE m.team_id=NEW.team_id
  AND m.left_at IS NULL AND NOT public.epms_team_job_matches(m.user_id,NEW.team_function_code)) THEN
  RAISE EXCEPTION 'Team classification requires compatible departmental jobs and function' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_team_classification_job_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_team_classification_job_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_team_classification_job_guard BEFORE INSERT ON public.project_team_classifications
 FOR EACH ROW EXECUTE FUNCTION public.epms_team_classification_job_guard();

CREATE OR REPLACE FUNCTION public.epms_employee_team_job_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_function text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT team_function_code INTO v_function FROM public.project_team_classifications
 WHERE organization_id=NEW.organization_id AND team_id=NEW.team_id AND ended_at IS NULL;
 IF NOT public.epms_team_job_matches(NEW.user_id,v_function)
 OR (v_function IS NULL AND EXISTS (SELECT 1 FROM public.teams t WHERE t.team_id=NEW.team_id
  AND t.requested_operational_function_code IS NOT NULL)) THEN
  RAISE EXCEPTION 'Team membership requires a matching departmental job and approved function' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;

-- An open participation must be ended by the existing protected project workflow first.
-- Never cascade project participation or other team memberships during archival.
CREATE FUNCTION public.epms_team_archive_dependencies_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF NEW.requested_operational_function_code IS DISTINCT FROM OLD.requested_operational_function_code THEN
  RAISE EXCEPTION 'Team creation function is immutable' USING ERRCODE='23514'; END IF;
 IF NEW.is_archived AND NOT OLD.is_archived AND EXISTS (
  SELECT 1 FROM public.project_team_participations p WHERE p.team_id=NEW.team_id AND p.ended_at IS NULL) THEN
  RAISE EXCEPTION 'Open Project participation prevents Team archival' USING ERRCODE='23514'; END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_team_archive_dependencies_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_team_archive_dependencies_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_team_archive_dependencies_guard BEFORE UPDATE ON public.teams
 FOR EACH ROW EXECUTE FUNCTION public.epms_team_archive_dependencies_guard();

CREATE FUNCTION public.epms_team_require_organization_admin(p_actor uuid,p_team uuid,p_reason text)
RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION 'Team operation requires a reason' USING ERRCODE='22023'; END IF;
 SELECT organization_id INTO v_org FROM public.teams WHERE team_id=p_team AND NOT is_archived;
 IF v_org IS NULL OR NOT EXISTS (
  SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  JOIN public.security_user_roles x ON x.user_id=u.user_id
  JOIN public.security_roles r ON r.role_id=x.role_id
  JOIN public.security_effective_user_permissions p ON p.user_id=u.user_id
  WHERE u.user_id=p_actor AND u.organization_id=v_org AND u.is_active AND NOT u.is_archived
   AND a.code='HUMAN' AND r.code IN ('SYSTEM_ADMIN','ORG_ADMIN') AND r.is_active
   AND x.revoked_at IS NULL AND x.valid_from<=clock_timestamp()
   AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp())
   AND p.permission_code='OPERATIONAL_ROLE_ASSIGN') THEN
  RAISE EXCEPTION 'Team operation requires current organization administration authority' USING ERRCODE='42501'; END IF;
 RETURN v_org;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_require_organization_admin(uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE OR REPLACE FUNCTION public.epms_team_require_admin(p_actor uuid,p_team uuid,p_reason text)
RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION 'Team operation requires a reason' USING ERRCODE='22023'; END IF;
 SELECT organization_id INTO v_org FROM public.teams WHERE team_id=p_team AND NOT is_archived;
 IF v_org IS NOT NULL AND public.epms_team_manager_scope(p_actor,p_team,true) THEN
  IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
   RAISE EXCEPTION 'Scoped Team management requires Read Committed' USING ERRCODE='23514'; END IF;
  RETURN v_org; END IF;
 IF v_org IS NULL OR NOT EXISTS (
  SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  JOIN public.security_user_roles x ON x.user_id=u.user_id
  JOIN public.security_roles r ON r.role_id=x.role_id
  JOIN public.security_effective_user_permissions p ON p.user_id=u.user_id
  WHERE u.user_id=p_actor AND u.organization_id=v_org AND u.is_active AND NOT u.is_archived
   AND a.code='HUMAN' AND r.code IN ('SYSTEM_ADMIN','ORG_ADMIN') AND r.is_active
   AND x.revoked_at IS NULL AND x.valid_from<=clock_timestamp()
   AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp())
   AND p.permission_code='OPERATIONAL_ROLE_ASSIGN') THEN
  RAISE EXCEPTION 'Team operation requires current organization administration authority' USING ERRCODE='42501'; END IF;
 RETURN v_org;
END $$;

CREATE OR REPLACE FUNCTION public.epms_team_emergency_succession(p_actor uuid,p_team uuid,p_assignment uuid,p_type text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 PERFORM public.epms_team_require_organization_admin(p_actor,p_team,p_reason);
 RETURN public.epms_team_emergency_succession_internal(p_actor,p_team,p_assignment,p_type,p_reason);
END $$;

CREATE OR REPLACE FUNCTION public.epms_team_require_profile_admin(p_actor uuid,p_reason text)
RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION 'Team operation requires a reason' USING ERRCODE='22023';
 END IF;
 SELECT u.organization_id INTO v_org FROM public.users u
 JOIN public.account_types a USING(account_type_id)
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND a.code='HUMAN'
 AND EXISTS (
  SELECT 1 FROM public.security_user_roles x JOIN public.security_roles r USING(role_id)
  WHERE x.user_id=u.user_id AND r.code IN ('SYSTEM_ADMIN','ORG_ADMIN') AND r.is_active
  AND x.revoked_at IS NULL AND x.valid_from<=clock_timestamp()
  AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp()))
 AND EXISTS (SELECT 1 FROM public.security_effective_user_permissions p
  WHERE p.user_id=u.user_id AND p.permission_code='OPERATIONAL_ROLE_ASSIGN');
 IF v_org IS NULL THEN
  IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
   RAISE EXCEPTION 'Scoped Team management requires Read Committed' USING ERRCODE='23514'; END IF;
  SELECT u.organization_id INTO v_org FROM public.users u WHERE u.user_id=p_actor
   AND public.epms_team_manager_kind(p_actor,u.organization_id) IS NOT NULL;
 END IF;
 IF v_org IS NULL THEN
  RAISE EXCEPTION 'Team operation requires current organization administration authority'
   USING ERRCODE='42501';
 END IF;
 RETURN v_org;
END $$;

CREATE OR REPLACE FUNCTION public.epms_team_command_create_reviewed(p_actor uuid,p_name text,p_description text,
 p_override boolean,p_reason text,p_review text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_team uuid; v_matches uuid[];
v_review jsonb; v_kind text;
BEGIN
 v_org:=public.epms_team_require_profile_admin(p_actor,p_reason);
 v_kind:=public.epms_team_manager_kind(p_actor,v_org);
 v_matches:=public.epms_team_profile_conflicts(v_org,NULL,p_name);
 v_review:=public.epms_team_require_conflict_review(p_actor,v_org,NULL,
  p_name,v_matches,p_override,p_review);
 INSERT INTO public.teams(organization_id,name,description,created_by_user_id,updated_by_user_id,
  requested_operational_function_code)
 VALUES(v_org,btrim(p_name),p_description,p_actor,p_actor,v_kind) RETURNING team_id INTO v_team;
 INSERT INTO public.team_operation_events(organization_id,team_id,actor_user_id,target_user_id,
  operation,reason,profile_after,similar_team_ids,reviewed_name_conflicts)
 VALUES(v_org,v_team,p_actor,p_actor,'TEAM_CREATE',btrim(p_reason),
  jsonb_build_object('name',btrim(p_name),'description',p_description,'version',0),v_matches,v_review);
 IF v_kind='PROJECT_MANAGEMENT' THEN
  PERFORM public.epms_team_classify_new_development(p_actor,v_team,p_reason); END IF;
 RETURN v_team;
END $$;

CREATE OR REPLACE FUNCTION public.epms_team_command_update_profile_reviewed(p_actor uuid,p_team uuid,p_version bigint,
 p_name text,p_description text,p_override boolean,p_reason text,p_review text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_old public.teams%ROWTYPE; v_matches uuid[]:=ARRAY[]::uuid[];
v_review jsonb;
BEGIN
 v_org:=public.epms_team_require_admin(p_actor,p_team,p_reason);
 SELECT * INTO v_old FROM public.teams WHERE organization_id=v_org AND team_id=p_team
  AND NOT is_archived FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Team unavailable' USING ERRCODE='42501'; END IF;
 IF p_version IS DISTINCT FROM v_old.version THEN
  RAISE EXCEPTION 'Stale Team version' USING ERRCODE='40001'; END IF;
 IF btrim(p_name) IS DISTINCT FROM v_old.name THEN
  v_matches:=public.epms_team_profile_conflicts(v_org,p_team,p_name);
 END IF;
 v_review:=public.epms_team_require_conflict_review(p_actor,v_org,p_team,
  p_name,v_matches,p_override,p_review);
 UPDATE public.teams SET name=btrim(p_name),description=p_description,updated_by_user_id=p_actor,
  updated_at=clock_timestamp(),version=version+1 WHERE team_id=p_team;
 INSERT INTO public.team_operation_events(organization_id,team_id,actor_user_id,target_user_id,
  operation,reason,profile_before,profile_after,similar_team_ids,reviewed_name_conflicts)
 VALUES(v_org,p_team,p_actor,p_actor,'TEAM_PROFILE_UPDATE',btrim(p_reason),
  jsonb_build_object('name',v_old.name,'description',v_old.description,'version',v_old.version),
  jsonb_build_object('name',btrim(p_name),'description',p_description,'version',v_old.version+1),
  v_matches,v_review);
 RETURN v_old.version+1;
END $$;

CREATE OR REPLACE FUNCTION public.epms_team_command_profile_conflicts(p_actor uuid,p_team uuid,p_name text)
RETURNS TABLE(team_id uuid,name text) LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_matches uuid[];
BEGIN
 IF p_team IS NULL THEN
  v_org:=public.epms_team_require_profile_admin(p_actor,'Review Team name conflicts');
 ELSE
  v_org:=public.epms_team_require_admin(p_actor,p_team,'Review Team name conflicts');
 END IF;
 IF p_team IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.teams t
  WHERE t.team_id=p_team AND t.organization_id=v_org AND NOT t.is_archived) THEN
  RAISE EXCEPTION 'Team unavailable' USING ERRCODE='42501'; END IF;
 v_matches:=public.epms_team_profile_conflicts(v_org,p_team,p_name);
 RETURN QUERY SELECT t.team_id,t.name::text FROM public.teams t
 WHERE t.organization_id=v_org AND t.team_id=ANY(v_matches) ORDER BY t.name,t.team_id;
END $$;

CREATE OR REPLACE FUNCTION public.epms_team_command_review_conflicts(p_actor uuid,p_team uuid,p_name text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_matches uuid[];
BEGIN
 IF p_team IS NULL THEN
  v_org:=public.epms_team_require_profile_admin(p_actor,'Review Team name conflicts');
 ELSE
  v_org:=public.epms_team_require_admin(p_actor,p_team,'Review Team name conflicts');
 END IF;
 IF p_team IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.teams t
  WHERE t.organization_id=v_org AND t.team_id=p_team AND NOT t.is_archived) THEN
  RAISE EXCEPTION 'Team unavailable' USING ERRCODE='42501'; END IF;
 v_matches:=public.epms_team_profile_conflicts(v_org,p_team,p_name);
 RETURN public.epms_team_conflict_snapshot(p_actor,v_org,p_team,p_name,v_matches);
END $$;

CREATE OR REPLACE FUNCTION public.epms_team_ui_profile_scope(p_actor uuid,p_team uuid)
RETURNS TABLE(team_id uuid,name text,description text,lifecycle_status text,version bigint)
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_now timestamptz;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_now:=clock_timestamp();
 IF NOT EXISTS (SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  JOIN public.security_user_roles x ON x.user_id=u.user_id JOIN public.security_roles r USING(role_id)
  WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND a.code='HUMAN'
  AND r.is_active AND x.revoked_at IS NULL AND x.valid_from<=v_now
  AND (x.valid_until IS NULL OR x.valid_until>v_now)
  AND r.code IN ('SYSTEM_ADMIN','ORG_ADMIN','PROJECT_MANAGER','TEAM_LEAD','MEMBER','VIEWER','AUDITOR'))
  AND NOT public.epms_project_pad_read_scope(p_actor,
   (SELECT u.organization_id FROM public.users u WHERE u.user_id=p_actor),NULL) THEN
  RAISE EXCEPTION 'Team read denied' USING ERRCODE='42501'; END IF;
 -- Repeat account/role checks within the actual result query, before sorting and paging.
 RETURN QUERY WITH actor_roles AS (
  SELECT u.organization_id,r.code FROM public.users u JOIN public.account_types a USING(account_type_id)
  JOIN public.security_user_roles x ON x.user_id=u.user_id JOIN public.security_roles r USING(role_id)
  WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND a.code='HUMAN'
  AND r.is_active AND x.revoked_at IS NULL AND x.valid_from<=v_now
  AND (x.valid_until IS NULL OR x.valid_until>v_now)
 ) SELECT t.team_id,t.name::text,t.description::text,t.lifecycle_status::text,t.version::bigint
 FROM public.teams t WHERE (p_team IS NULL OR t.team_id=p_team) AND EXISTS (
  SELECT 1 FROM actor_roles ar WHERE ar.organization_id=t.organization_id AND (
   ar.code IN ('SYSTEM_ADMIN','ORG_ADMIN') OR (NOT t.is_archived AND (
    (ar.code IN ('MEMBER','TEAM_LEAD','PROJECT_MANAGER') AND EXISTS (
     SELECT 1 FROM public.team_memberships m WHERE m.organization_id=t.organization_id
     AND m.team_id=t.team_id AND m.user_id=p_actor AND m.left_at IS NULL
     AND m.joined_at<=v_now)) OR
    (ar.code='TEAM_LEAD' AND public.epms_team_has_leadership_scope(p_actor,t.team_id)) OR
    public.epms_team_manager_scope(p_actor,t.team_id,false) OR
    (ar.code='PROJECT_ASSURANCE_DELIVERY_MANAGER' AND
     public.epms_project_pad_read_scope(p_actor,t.organization_id,t.team_id))
   ))))
;
END $$;

CREATE FUNCTION public.epms_team_ui_can_manage_team(p_actor uuid,p_team uuid) RETURNS boolean
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 PERFORM public.epms_team_require_admin(p_actor,p_team,'Check Team management scope');
 RETURN true;
EXCEPTION WHEN insufficient_privilege THEN RETURN false;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_ui_can_manage_team(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE OR REPLACE FUNCTION public.epms_team_ui_workspace(p_actor uuid,p_team uuid,p_limit integer,p_offset integer,p_sort text,p_desc boolean)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE t record; v_org uuid; v_admin boolean; v_manage boolean; v_lead boolean;
 v_roster boolean; v_history boolean; v_review boolean; v_alternates boolean; v_classify boolean;
 v_members jsonb; v_leaders jsonb; v_slots jsonb; v_reasons jsonb; v_options jsonb;
BEGIN
 IF p_team IS NULL OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
 OR p_offset IS NULL OR p_offset<0 OR p_sort IS NULL
 OR p_sort NOT IN ('LAST_NAME','FIRST_NAME','JOINED_AT') OR p_desc IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Team workspace query'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT * INTO t FROM public.epms_team_ui_summaries(p_actor,p_team);
 IF NOT FOUND THEN RETURN NULL; END IF;
 SELECT organization_id INTO STRICT v_org FROM public.teams WHERE team_id=p_team;
 v_admin:=public.epms_team_notification_has_role(p_actor,v_org,ARRAY['SYSTEM_ADMIN','ORG_ADMIN']);
 v_manage:=t.lifecycle_status<>'ARCHIVED' AND public.epms_team_ui_can_manage_team(p_actor,p_team);
 v_lead:=public.epms_team_notification_has_role(p_actor,v_org,ARRAY['TEAM_LEAD'])
  AND public.epms_team_ui_supervises(p_actor,p_team);
 -- Current Members can read their own roster, but never dormant alternate identities.
 v_roster:=v_admin OR v_manage OR v_lead OR (t.lifecycle_status<>'ARCHIVED'
  AND public.epms_team_notification_has_role(p_actor,v_org,ARRAY['MEMBER','TEAM_LEAD'])
  AND EXISTS (SELECT 1 FROM public.team_memberships m WHERE m.organization_id=v_org
   AND m.team_id=p_team AND m.user_id=p_actor AND m.left_at IS NULL
   AND m.joined_at<=clock_timestamp()));
 v_history:=v_admin OR (t.lifecycle_status<>'ARCHIVED' AND v_lead);
 v_review:=public.epms_team_notification_has_role(p_actor,v_org,ARRAY['SYSTEM_ADMIN']);
 -- Dormant alternates are confidential. The existing readiness endpoint remains unchanged.
 v_alternates:=v_admin AND t.lifecycle_status<>'ARCHIVED';
 v_classify:=t.lifecycle_status<>'ARCHIVED' AND EXISTS (
  SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  JOIN public.security_user_roles ur ON ur.user_id=u.user_id
  JOIN public.security_roles r USING(role_id)
  JOIN public.security_role_permissions rp USING(role_id)
  JOIN public.security_permissions p USING(permission_id)
  WHERE u.user_id=p_actor AND u.organization_id=v_org AND u.is_active AND NOT u.is_archived
  AND a.code='HUMAN' AND r.code='ORG_ADMIN' AND r.is_active AND p.is_active
  AND p.code='PROJECT_TEAM_CLASSIFICATION_MANAGE' AND ur.revoked_at IS NULL
  AND ur.valid_from<=clock_timestamp() AND (ur.valid_until IS NULL OR ur.valid_until>clock_timestamp()));
 IF v_roster THEN
  WITH ranked AS (
   SELECT m.team_membership_id,m.user_id,u.first_name,u.last_name,
    concat_ws(' ',u.first_name,u.last_name) AS display_name,m.joined_at,
    u.is_active AND NOT u.is_archived AS active,
    row_number() OVER (ORDER BY
     CASE WHEN NOT p_desc AND p_sort='LAST_NAME' THEN lower(u.last_name) END ASC,
     CASE WHEN p_desc AND p_sort='LAST_NAME' THEN lower(u.last_name) END DESC,
     CASE WHEN NOT p_desc AND p_sort='FIRST_NAME' THEN lower(u.first_name) END ASC,
     CASE WHEN p_desc AND p_sort='FIRST_NAME' THEN lower(u.first_name) END DESC,
     CASE WHEN NOT p_desc AND p_sort='JOINED_AT' THEN m.joined_at END ASC,
     CASE WHEN p_desc AND p_sort='JOINED_AT' THEN m.joined_at END DESC,
     lower(u.last_name),lower(u.first_name),m.team_membership_id) AS row_no
   FROM public.team_memberships m JOIN public.users u
    ON u.user_id=m.user_id AND u.organization_id=m.organization_id
   WHERE m.organization_id=v_org AND m.team_id=p_team AND m.left_at IS NULL
    AND m.joined_at<=clock_timestamp()
  ), page AS (SELECT * FROM ranked ORDER BY row_no LIMIT p_limit OFFSET p_offset)
  SELECT coalesce(jsonb_agg(jsonb_build_object('membershipId',m.team_membership_id,
   'userId',m.user_id,'displayName',m.display_name,'firstName',m.first_name,'lastName',m.last_name,
   'joinedAt',m.joined_at,'active',m.active) ORDER BY m.row_no),'[]'::jsonb) INTO v_members
   FROM page m;
  SELECT coalesce(jsonb_agg(jsonb_build_object('assignmentId',l.team_leadership_assignment_id,
   'membershipId',l.team_membership_id,'userId',l.user_id,'displayName',concat_ws(' ',u.first_name,u.last_name),
   'assignmentType',l.assignment_type,'assignedAt',l.assigned_at)
   ORDER BY l.assigned_at,l.team_leadership_assignment_id),'[]'::jsonb) INTO v_leaders
  FROM public.team_leadership_assignments l JOIN public.users u
   ON u.user_id=l.user_id AND u.organization_id=l.organization_id
  WHERE l.organization_id=v_org AND l.team_id=p_team AND l.ended_at IS NULL
   AND l.assigned_at<=clock_timestamp();
 END IF;
 IF v_alternates THEN
  SELECT coalesce(jsonb_agg(jsonb_build_object('priority',r.priority,'readiness',r.readiness,
   'alternateId',a.team_leadership_alternate_id,'membershipId',a.team_membership_id,
   'userId',a.user_id,'displayName',CASE WHEN u.user_id IS NOT NULL THEN concat_ws(' ',u.first_name,u.last_name) END)
   ORDER BY r.priority),'[]'::jsonb) INTO v_slots
  FROM public.epms_team_alternate_readiness(p_team) r
  LEFT JOIN public.team_leadership_alternates a ON a.organization_id=v_org AND a.team_id=p_team
   AND a.priority=r.priority AND a.revoked_at IS NULL AND a.designated_at<=clock_timestamp()
  LEFT JOIN public.users u ON u.user_id=a.user_id AND u.organization_id=a.organization_id;
 END IF;
 IF v_manage THEN
  SELECT coalesce(jsonb_agg(jsonb_build_object('code',r.code,'displayName',r.display_name)
   ORDER BY r.sort_order,r.code),'[]'::jsonb) INTO v_reasons
  FROM public.membership_end_reasons r WHERE r.is_active;
 END IF;
 IF v_classify THEN
  SELECT coalesce(jsonb_agg(jsonb_build_object('sectionId',s.section_id,'sectionName',s.display_name,
   'functionCode',f.code,'functionName',f.default_display_name) ORDER BY s.display_name,f.default_display_name),
   '[]'::jsonb) INTO v_options
  FROM public.project_organizational_sections s JOIN public.project_team_functions f USING(operational_function_code)
  WHERE s.organization_id=v_org;
 END IF;
 RETURN jsonb_build_object('teamId',t.team_id,'name',t.name,'description',t.description,
  'lifecycleStatus',t.lifecycle_status,'version',t.version,'classificationCode',t.classification_code,
  'classificationName',t.classification_name,'sectionName',t.section_name,'sectionId',t.section_id,
  'classificationVersion',coalesce(t.classification_version,-1),'memberCount',t.member_count,
  'canEditProfile',v_manage,'canManageOperations',v_manage,'canManageClassification',v_classify,
  'canViewRoster',v_roster,'canViewHistory',v_history,'canViewAlternates',v_alternates,
  'canViewLifecycle',v_admin,'canReviewHistory',v_review,
  'members',v_members,'leaders',v_leaders,'alternates',v_slots,'membershipEndReasons',v_reasons,
  'classificationOptions',v_options)::text;
END $$;

CREATE OR REPLACE FUNCTION public.epms_team_ui_membership_candidates(p_actor uuid,p_team uuid,p_search text,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text; v_function text;
BEGIN
 IF p_team IS NULL OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
 OR p_offset IS NULL OR p_offset<0 OR p_search IS NULL OR length(p_search)>200 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Team candidate query'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 v_org:=public.epms_team_require_admin(p_actor,p_team,'Read Team membership candidates');
 SELECT team_function_code INTO v_function FROM public.project_team_classifications
 WHERE team_id=p_team AND ended_at IS NULL;
 WITH candidates AS MATERIALIZED (SELECT u.user_id,concat_ws(' ',u.first_name,u.last_name) AS display_name,
   u.email::text AS email FROM public.users u JOIN public.account_types a USING(account_type_id)
   WHERE u.organization_id=v_org AND u.is_active AND NOT u.is_archived AND a.code='HUMAN'
   AND NOT u.security_restricted AND u.employment_status='ACTIVE'
   AND public.epms_team_job_matches(u.user_id,v_function)
   AND NOT (v_function IS NULL AND EXISTS (SELECT 1 FROM public.teams t WHERE t.team_id=p_team
    AND t.requested_operational_function_code IS NOT NULL))
   AND NOT EXISTS (SELECT 1 FROM public.team_memberships m WHERE m.team_id=p_team
    AND m.user_id=u.user_id AND m.left_at IS NULL)
   AND (p_search='' OR position(lower(btrim(p_search)) in lower(concat_ws(' ',u.first_name,u.last_name,u.email)))>0)),
 page AS (SELECT * FROM candidates ORDER BY display_name,user_id LIMIT p_limit OFFSET p_offset)
 SELECT jsonb_build_object('matchingTotal',(SELECT count(*) FROM candidates),
  'candidates',coalesce((SELECT jsonb_agg(jsonb_build_object('userId',c.user_id,'displayName',c.display_name,
   'email',c.email) ORDER BY c.display_name,c.user_id) FROM page c),'[]'::jsonb))::text INTO v_result;
 RETURN v_result;
END $$;

CREATE OR REPLACE FUNCTION public.epms_team_command_join_member_organizational(p_actor uuid,p_team uuid,p_user uuid,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_prior uuid[]; v_membership uuid;
BEGIN
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION 'Read Committed required' USING ERRCODE='23514'; END IF;
 PERFORM public.epms_team_require_organization_admin(p_actor,p_team,p_reason);
 SELECT coalesce(array_agg(event_id),ARRAY[]::uuid[]) INTO v_prior FROM public.team_operation_events
 WHERE team_id=p_team AND actor_user_id=p_actor AND target_user_id=p_user AND operation='MEMBER_JOIN';
 v_membership:=public.epms_team_command_join_member(p_actor,p_team,p_user,p_reason);
 IF v_membership IS NOT NULL THEN
  PERFORM public.epms_team_history_classify_membership(p_actor,p_team,p_user,'MEMBER_JOIN',v_prior,p_reason);
 END IF;
 RETURN v_membership;
END $$;

CREATE OR REPLACE FUNCTION public.epms_team_command_leave_member_organizational(p_actor uuid,p_team uuid,p_membership uuid,
 p_end_type text,p_reason_code text,p_comment text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_prior uuid[]; v_user uuid;
BEGIN
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION 'Read Committed required' USING ERRCODE='23514'; END IF;
 PERFORM public.epms_team_require_organization_admin(p_actor,p_team,p_comment);
 SELECT user_id INTO v_user FROM public.team_memberships WHERE team_membership_id=p_membership
 AND team_id=p_team AND left_at IS NULL;
 SELECT coalesce(array_agg(event_id),ARRAY[]::uuid[]) INTO v_prior FROM public.team_operation_events
 WHERE team_id=p_team AND actor_user_id=p_actor AND target_user_id=v_user AND operation='MEMBER_LEAVE';
 PERFORM public.epms_team_command_leave_member(p_actor,p_team,p_membership,p_end_type,p_reason_code,p_comment);
 PERFORM public.epms_team_history_classify_membership(p_actor,p_team,v_user,'MEMBER_LEAVE',v_prior,p_comment);
END $$;

DO $$ BEGIN
 IF EXISTS (SELECT 1 FROM public.project_team_classifications c JOIN public.team_memberships m
  ON m.team_id=c.team_id AND m.organization_id=c.organization_id
  WHERE c.ended_at IS NULL AND m.left_at IS NULL
   AND NOT public.epms_team_job_matches(m.user_id,c.team_function_code)) THEN
  RAISE EXCEPTION 'Existing Team classification and job conflicts require explicit reconciliation'; END IF;
 IF EXISTS (SELECT 1 FROM public.teams t JOIN public.project_team_participations p USING(team_id)
  WHERE t.is_archived AND p.ended_at IS NULL) THEN
  RAISE EXCEPTION 'Archived Team retains open Project participation; reconcile before V172'; END IF;
END $$;
