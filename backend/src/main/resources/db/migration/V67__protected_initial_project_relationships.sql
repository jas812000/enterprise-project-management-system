-- B4/B5 initial appointments and allocations; replacements and succession remain closed.
SELECT pg_advisory_xact_lock(1832,12);
GRANT INSERT ON public.project_management_assignments,public.project_team_participations TO epms_rbac_function_owner;
GRANT SELECT ON public.team_memberships,public.team_leadership_assignments TO epms_rbac_function_owner;
GRANT UPDATE (project_manager_user_id) ON public.projects TO epms_rbac_function_owner;
-- Retain the named fixture guards, but allow inserts only from the protected owner.
CREATE OR REPLACE FUNCTION public.epms_project_relationships_closed() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF TG_OP='INSERT' AND current_user='epms_rbac_function_owner'
  AND TG_TABLE_NAME IN ('project_management_assignments','project_team_participations') THEN
  RETURN NULL;
 END IF;
 RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project relationship mutation requires protected operation';
END $$;
-- A role grant must carry an exact, single-use appointment-linked assignment ID.
CREATE TABLE public.project_pad_role_grant_provenance (
 role_assignment_id uuid PRIMARY KEY REFERENCES public.security_user_roles(assignment_id) DEFERRABLE INITIALLY DEFERRED,
 management_assignment_id uuid NOT NULL UNIQUE REFERENCES public.project_management_assignments(assignment_id)
);
CREATE TRIGGER trg_project_pad_grant_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_pad_role_grant_provenance FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_pad_role_grant_provenance FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_pad_role_grant_provenance TO epms_rbac_function_owner;
CREATE OR REPLACE FUNCTION public.epms_pad_assignment_closed() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user='epms_rbac_function_owner' AND NEW.revoked_at IS NULL AND NEW.valid_until IS NULL
  AND EXISTS (SELECT 1 FROM public.project_pad_role_grant_provenance g
   JOIN public.project_management_assignments m ON m.assignment_id=g.management_assignment_id
   WHERE g.role_assignment_id=NEW.assignment_id AND m.user_id=NEW.user_id
    AND m.appointed_by_user_id=NEW.granted_by_user_id AND m.ended_at IS NULL
    AND m.assignment_type='PERMANENT' AND m.operational_function_code='PROJECT_ASSURANCE_DELIVERY') THEN
  RETURN NEW;
 END IF;
 RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='PAD assignments require protected appointment operations';
END $$;
CREATE TABLE public.project_initial_relationship_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,
 project_id uuid NOT NULL,
 actor_user_id uuid NOT NULL,
 operation text NOT NULL CHECK (operation IN ('APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM')),
 target_id uuid NOT NULL,
 reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
 project_version bigint NOT NULL CHECK (project_version>0),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(project_id,project_version),
 FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY (organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE TRIGGER trg_project_initial_relationship_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_initial_relationship_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_initial_relationship_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT INSERT ON public.project_initial_relationship_history TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_project_role_allowed(p_user uuid,p_org uuid,p_role text,p_permission text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.users u JOIN public.account_types t USING(account_type_id)
 JOIN public.security_user_roles a ON a.user_id=u.user_id JOIN public.security_roles r USING(role_id)
 JOIN public.security_role_permissions rp USING(role_id) JOIN public.security_permissions p USING(permission_id)
 WHERE u.user_id=p_user AND u.organization_id=p_org AND u.is_active AND NOT u.is_archived AND t.code='HUMAN'
 AND r.code=p_role AND r.is_active AND p.is_active AND p.code=p_permission
 AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()))
$$;
CREATE FUNCTION public.epms_project_effective_pm(p_actor uuid,p_project uuid,p_permission text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.projects d JOIN public.project_management_assignments m
 ON m.organization_id=d.organization_id AND m.project_id=d.project_id
 WHERE d.project_id=p_project AND NOT d.is_archived AND d.project_manager_user_id=p_actor
 AND m.user_id=p_actor AND m.ended_at IS NULL AND m.appointed_at<=clock_timestamp()
 AND m.assignment_type='PERMANENT' AND m.operational_function_code='PROJECT_MANAGEMENT'
 AND public.epms_project_role_allowed(p_actor,d.organization_id,'PROJECT_MANAGER',p_permission)
 AND NOT EXISTS (SELECT 1 FROM public.project_management_assignments x WHERE x.user_id=p_actor
  AND x.ended_at IS NULL AND x.operational_function_code='PROJECT_ASSURANCE_DELIVERY')
 AND NOT EXISTS (SELECT 1 FROM public.project_team_participations p JOIN public.team_memberships t ON t.team_id=p.team_id
  WHERE p.project_id=d.project_id AND p.ended_at IS NULL AND p.team_function_code='DEVELOPMENT'
   AND t.user_id=p_actor AND t.left_at IS NULL))
$$;
CREATE FUNCTION public.epms_project_team_eligible(p_team uuid,p_org uuid)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.teams t JOIN public.team_leadership_assignments l ON l.team_id=t.team_id
 JOIN public.team_memberships m ON m.team_membership_id=l.team_membership_id AND m.team_id=t.team_id
 JOIN public.users u ON u.user_id=m.user_id AND u.organization_id=t.organization_id
 JOIN public.account_types a USING(account_type_id)
 JOIN public.security_user_roles ur ON ur.assignment_id=l.rbac_assignment_id AND ur.user_id=l.user_id
 JOIN public.security_roles r USING(role_id)
 WHERE t.team_id=p_team AND t.organization_id=p_org AND t.is_active AND NOT t.is_archived
 AND l.ended_at IS NULL AND m.left_at IS NULL AND m.user_id=l.user_id
 AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' AND r.code='TEAM_LEAD' AND r.is_active
 AND ur.revoked_at IS NULL AND ur.valid_from<=clock_timestamp()
 AND (ur.valid_until IS NULL OR ur.valid_until>clock_timestamp()))
$$;
REVOKE ALL ON FUNCTION public.epms_project_role_allowed(uuid,uuid,text,text),
 public.epms_project_effective_pm(uuid,uuid,text),public.epms_project_team_eligible(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_role_allowed(uuid,uuid,text,text) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_effective_pm(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_team_eligible(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE','CRITERIA_READ','CRITERIA_SAVE','APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM'));
CREATE FUNCTION public.epms_project_initial_relationship(p_actor uuid,p_operation text,p_project uuid,
 p_version bigint,p_target uuid,p_reason text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; c public.project_team_classifications%ROWTYPE;
 v_section uuid; v_appointment uuid; v_role uuid; v_grant uuid; v_allowed boolean; v_lock_user uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM')
  OR p_target IS NULL OR p_version IS NULL OR p_version<0 OR p_reason IS NULL
  OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid initial relationship request';
 END IF;
 -- Shared security lock, then sorted credential locks, then Project row lock.
 FOR v_lock_user IN SELECT DISTINCT x.user_id FROM unnest(ARRAY[p_actor,
  CASE WHEN p_operation IN ('APPOINT_PM','APPOINT_PAD') THEN p_target ELSE NULL END]) AS x(user_id)
  WHERE x.user_id IS NOT NULL ORDER BY x.user_id LOOP
  PERFORM pg_advisory_xact_lock(hashtextextended(v_lock_user::text,82302026));
 END LOOP;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND setup_status_code='PENDING_SETUP'
  AND NOT is_archived FOR UPDATE;
 IF p_operation='ALLOCATE_TEAM' THEN
  SELECT * INTO c FROM public.project_team_classifications WHERE team_id=p_target
   AND organization_id=d.organization_id AND ended_at IS NULL;
  v_allowed:=CASE WHEN c.team_function_code='DEVELOPMENT' THEN
   public.epms_project_effective_pm(p_actor,p_project,'PROJECT_DEVELOPMENT_TEAM_ALLOCATE')
   ELSE public.epms_project_pad_has_authority(p_actor,c.section_id,'PROJECT_PAD_TEAM_ALLOCATE') END;
 ELSE
  v_allowed:=public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN',
   CASE WHEN p_operation='APPOINT_PM' THEN 'PROJECT_MANAGER_APPOINT' ELSE 'PAD_MANAGER_APPOINT' END);
 END IF;
 IF d.project_id IS NULL OR NOT coalesce(v_allowed,false) THEN
  PERFORM public.epms_project_record_denial(p_actor,p_operation); RETURN NULL;
 END IF;
 IF p_version<>d.version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 IF p_operation IN ('APPOINT_PM','APPOINT_PAD') THEN
  IF p_actor=p_target OR NOT EXISTS (SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
   WHERE u.user_id=p_target AND u.organization_id=d.organization_id AND u.is_active AND NOT u.is_archived AND a.code='HUMAN') THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Ineligible management candidate';
  END IF;
  IF p_operation='APPOINT_PM' THEN
   IF d.project_manager_user_id IS NOT NULL OR EXISTS (SELECT 1 FROM public.project_management_assignments m
    WHERE m.project_id=p_project AND m.ended_at IS NULL) THEN
    RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Initial PM already appointed'; END IF;
   IF NOT public.epms_project_role_allowed(p_target,d.organization_id,'PROJECT_MANAGER','PROJECT_UPDATE')
    OR NOT public.epms_project_role_allowed(p_target,d.organization_id,'PROJECT_MANAGER','PROJECT_DEVELOPMENT_TEAM_ALLOCATE')
    OR EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=p_target
     AND m.operational_function_code='PROJECT_ASSURANCE_DELIVERY' AND m.ended_at IS NULL)
    OR EXISTS (SELECT 1 FROM public.project_team_participations p JOIN public.team_memberships m ON m.team_id=p.team_id
     WHERE p.project_id=d.project_id AND p.ended_at IS NULL AND p.team_function_code='DEVELOPMENT'
     AND m.user_id=p_target AND m.left_at IS NULL) THEN
    RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Ineligible Project Manager'; END IF;
   INSERT INTO public.project_management_assignments(organization_id,project_id,operational_function_code,
    user_id,assignment_type,appointed_by_user_id)
   VALUES(d.organization_id,p_project,'PROJECT_MANAGEMENT',p_target,'PERMANENT',p_actor);
   UPDATE public.projects SET project_manager_user_id=p_target WHERE project_id=p_project;
  ELSE
   SELECT section_id INTO STRICT v_section FROM public.project_organizational_sections
    WHERE organization_id=d.organization_id AND operational_function_code='PROJECT_ASSURANCE_DELIVERY';
   IF EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.ended_at IS NULL
    AND (m.section_id=v_section OR (m.user_id=p_target AND m.operational_function_code='PROJECT_MANAGEMENT')))
    OR EXISTS (SELECT 1 FROM public.security_user_roles ur JOIN public.security_roles r USING(role_id)
     WHERE ur.user_id=p_target AND ur.revoked_at IS NULL
     AND r.code IN ('PROJECT_MANAGER','AUDITOR','PROJECT_ASSURANCE_DELIVERY_MANAGER')) THEN
    RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Ineligible or already appointed PAD Manager'; END IF;
   SELECT role_id INTO STRICT v_role FROM public.security_roles WHERE code='PROJECT_ASSURANCE_DELIVERY_MANAGER' AND is_active;
   INSERT INTO public.project_management_assignments(organization_id,section_id,operational_function_code,
    user_id,assignment_type,appointed_by_user_id)
   VALUES(d.organization_id,v_section,'PROJECT_ASSURANCE_DELIVERY',p_target,'PERMANENT',p_actor)
   RETURNING assignment_id INTO v_appointment;
   v_grant:=uuidv7();
   INSERT INTO public.project_pad_role_grant_provenance VALUES(v_grant,v_appointment);
   INSERT INTO public.security_user_roles(assignment_id,user_id,role_id,granted_by_user_id)
    VALUES(v_grant,p_target,v_role,p_actor);
   INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
    VALUES(v_grant,p_target,p_actor,'GRANT',btrim(p_reason));
  END IF;
 ELSE
  IF c.classification_id IS NULL OR NOT public.epms_project_team_eligible(p_target,d.organization_id)
   OR NOT public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE') THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Ineligible Project Team or missing PM'; END IF;
  IF c.team_function_code='DEVELOPMENT' AND EXISTS (SELECT 1 FROM public.team_memberships m
    WHERE m.team_id=p_target AND m.user_id=d.project_manager_user_id AND m.left_at IS NULL) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project Manager Development Team conflict'; END IF;
  -- Strict independent Review/Returned allocation; Delivery retains its approved exemption.
  IF EXISTS (SELECT 1 FROM public.project_team_participations p
   JOIN public.team_memberships old_member ON old_member.team_id=p.team_id AND old_member.left_at IS NULL
   JOIN public.team_memberships new_member ON new_member.team_id=p_target AND new_member.left_at IS NULL
    AND new_member.user_id=old_member.user_id
   WHERE p.project_id=d.project_id AND p.ended_at IS NULL AND
    ((c.team_function_code='DEVELOPMENT' AND p.team_function_code IN ('REVIEW','RETURN_ASSESSMENT'))
    OR (p.team_function_code='DEVELOPMENT' AND c.team_function_code IN ('REVIEW','RETURN_ASSESSMENT')))) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Independent Team membership conflict'; END IF;
  INSERT INTO public.project_team_participations(organization_id,project_id,team_id,team_function_code,
   classification_id,assigned_by_user_id)
   VALUES(d.organization_id,p_project,p_target,c.team_function_code,c.classification_id,p_actor);
 END IF;
 UPDATE public.projects SET version=version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
  WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
  VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 INSERT INTO public.project_initial_relationship_history(organization_id,project_id,actor_user_id,
  operation,target_id,reason,project_version) VALUES(d.organization_id,p_project,p_actor,p_operation,
  p_target,btrim(p_reason),d.version);
 RETURN d.version;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_initial_relationship(uuid,text,uuid,bigint,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_initial_relationship(uuid,text,uuid,bigint,uuid,text) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_initial_relationship(uuid,text,uuid,bigint,uuid,text) TO epms_rbac_runtime;

CREATE OR REPLACE FUNCTION public.epms_project_draft(p_actor uuid,p_operation text,p_project uuid,p_version bigint,
 p_name text,p_description text,p_start date,p_end date,p_reason text)
RETURNS TABLE(project_id uuid,name text,description text,start_date date,end_date date,version bigint,is_archived boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_permission text; v_row public.projects%ROWTYPE; v_name text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('CREATE','READ','SAVE','ARCHIVE') THEN
  RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Invalid draft operation';
 END IF;
 v_permission:=CASE p_operation WHEN 'CREATE' THEN 'PROJECT_CREATE' WHEN 'READ' THEN 'PROJECT_READ'
  ELSE 'PROJECT_UPDATE' END;
 SELECT u.organization_id INTO v_org FROM public.users u
 JOIN public.account_types t ON t.account_type_id=u.account_type_id AND t.code='HUMAN'
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND EXISTS (
 SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r ON r.role_id=a.role_id
 JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
 JOIN public.security_permissions p ON p.permission_id=rp.permission_id
 WHERE a.user_id=p_actor AND r.code='PROJECT_MANAGER' AND r.is_active AND p.is_active
 AND p.code=v_permission AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()));
 IF v_org IS NULL THEN
  PERFORM public.epms_project_record_denial(p_actor,'DRAFT_'||p_operation); RETURN NEXT; RETURN;
 END IF;
 IF p_operation<>'CREATE' THEN
  SELECT d.* INTO v_row FROM public.projects d WHERE d.project_id=p_project AND d.organization_id=v_org
   AND ((d.created_by_user_id=p_actor AND d.project_manager_user_id IS NULL)
    OR public.epms_project_effective_pm(p_actor,d.project_id,v_permission))
   AND d.setup_status_code='PENDING_SETUP' AND (p_operation='READ' OR NOT d.is_archived) FOR UPDATE;
  IF NOT FOUND THEN
   PERFORM public.epms_project_record_denial(p_actor,'DRAFT_'||p_operation); RETURN NEXT; RETURN;
  END IF;
  IF p_operation='ARCHIVE' AND v_row.project_manager_user_id IS NOT NULL THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Assigned draft archival requires relationship closeout';
  END IF;
  IF p_operation<>'READ' AND (p_version IS NULL OR p_version<>v_row.version) THEN
   RAISE EXCEPTION USING ERRCODE='40001', MESSAGE='Stale draft version';
  END IF;
 END IF;
 IF p_operation IN ('CREATE','SAVE') THEN
  v_name:=btrim(regexp_replace(p_name,'[[:space:]]+',' ','g'));
  IF v_name IS NULL OR length(v_name) NOT BETWEEN 1 AND 200 OR length(p_description)>10000
   OR (p_start IS NOT NULL AND p_end IS NOT NULL AND p_end<p_start) THEN
   RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Invalid draft fields';
  END IF;
 END IF;
 IF p_operation='CREATE' THEN
  IF p_project IS NOT NULL OR p_version IS NOT NULL THEN
   RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Invalid draft creation';
  END IF;
  INSERT INTO public.projects(organization_id,created_by_user_id,updated_by_user_id,name,description,start_date,end_date)
  VALUES(v_org,p_actor,p_actor,v_name,p_description,p_start,p_end) RETURNING * INTO v_row;
 ELSIF p_operation='SAVE' THEN
  UPDATE public.projects d SET name=v_name,description=p_description,start_date=p_start,end_date=p_end,
   updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=d.version+1
   WHERE d.project_id=p_project RETURNING d.* INTO v_row;
 ELSIF p_operation='ARCHIVE' THEN
  IF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
   RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Archive reason required';
  END IF;
  UPDATE public.projects d SET is_archived=true,archived_at=clock_timestamp(),archived_by_user_id=p_actor,
   archive_reason=btrim(p_reason),updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=d.version+1
   WHERE d.project_id=p_project RETURNING d.* INTO v_row;
 END IF;
 IF p_operation<>'READ' THEN
  INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
   VALUES(v_org,v_row.project_id,p_actor,p_operation,v_row.version,to_jsonb(v_row));
 END IF;
 RETURN QUERY SELECT v_row.project_id,v_row.name::text,v_row.description,v_row.start_date,v_row.end_date,
  v_row.version,v_row.is_archived;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_schedule(p_actor uuid,p_operation text,p_project uuid,p_version bigint,
 p_item uuid,p_kind text,p_title text,p_description text,p_due date,p_completed boolean)
RETURNS TABLE(project_id uuid,version bigint,items text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_row public.projects%ROWTYPE; v_permission text; v_items jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('READ','SAVE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid schedule operation';
 END IF;
 v_permission:=CASE WHEN p_operation='READ' THEN 'PROJECT_READ' ELSE 'PROJECT_UPDATE' END;
 SELECT d.* INTO v_row FROM public.projects d JOIN public.users u ON u.organization_id=d.organization_id
 JOIN public.account_types t ON t.account_type_id=u.account_type_id AND t.code='HUMAN'
 WHERE d.project_id=p_project AND u.user_id=p_actor AND u.is_active AND NOT u.is_archived
 AND ((d.created_by_user_id=p_actor AND d.project_manager_user_id IS NULL)
    OR public.epms_project_effective_pm(p_actor,d.project_id,v_permission))
 AND d.setup_status_code='PENDING_SETUP' AND NOT d.is_archived AND EXISTS (
 SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r ON r.role_id=a.role_id
 JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
 JOIN public.security_permissions p ON p.permission_id=rp.permission_id
 WHERE a.user_id=p_actor AND r.code='PROJECT_MANAGER' AND r.is_active AND p.is_active
 AND p.code=v_permission AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())) FOR UPDATE OF d;
 IF NOT FOUND THEN
  PERFORM public.epms_project_record_denial(p_actor,'SCHEDULE_'||p_operation); RETURN NEXT; RETURN;
 END IF;
 IF p_operation='SAVE' THEN
  IF p_version IS NULL OR p_version<>v_row.version THEN
   RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale schedule version';
  END IF;
  IF p_kind IS NULL OR p_kind NOT IN ('OBJECTIVE','MILESTONE') OR p_title IS NULL
   OR length(btrim(p_title)) NOT BETWEEN 1 AND 200 OR length(p_description)>10000
   OR p_completed IS NULL OR (p_kind='OBJECTIVE' AND (p_due IS NOT NULL OR p_completed))
   OR (p_due IS NOT NULL AND ((v_row.start_date IS NOT NULL AND p_due<v_row.start_date)
   OR (v_row.end_date IS NOT NULL AND p_due>v_row.end_date))) THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid schedule item';
  END IF;
  IF p_item IS NULL THEN
   INSERT INTO public.project_schedule_items(organization_id,project_id,kind,title,description,due_date,completed)
   VALUES(v_row.organization_id,p_project,p_kind,btrim(p_title),p_description,p_due,p_completed);
  ELSE
   UPDATE public.project_schedule_items s SET title=btrim(p_title),description=p_description,
    due_date=p_due,completed=p_completed WHERE s.item_id=p_item AND s.project_id=p_project AND s.kind=p_kind;
   IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid schedule item'; END IF;
  END IF;
  UPDATE public.projects d SET version=d.version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
   WHERE d.project_id=p_project RETURNING d.* INTO v_row;
  INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,'SAVE',v_row.version,to_jsonb(v_row));
 END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('itemId',s.item_id,'kind',s.kind,'title',s.title,
 'description',s.description,'dueDate',s.due_date,'completed',s.completed) ORDER BY s.item_id),'[]'::jsonb) INTO v_items
 FROM public.project_schedule_items s WHERE s.project_id=p_project;
 IF p_operation='SAVE' THEN
  INSERT INTO public.project_schedule_history(organization_id,project_id,actor_user_id,version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,v_row.version,jsonb_build_object('startDate',v_row.start_date,'endDate',v_row.end_date,'items',v_items));
 END IF;
 RETURN QUERY SELECT p_project,v_row.version,jsonb_build_object('projectId',p_project,'version',v_row.version,
 'startDate',v_row.start_date,'endDate',v_row.end_date,'items',v_items)::text;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_criteria(p_actor uuid,p_operation text,p_project uuid,p_version bigint,
 p_criterion uuid,p_title text,p_measurement text,p_evidence text)
RETURNS TABLE(project_id uuid,version bigint,items text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_row public.projects%ROWTYPE; v_permission text; v_items jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('READ','SAVE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid criteria operation';
 END IF;
 v_permission:=CASE WHEN p_operation='READ' THEN 'PROJECT_READ' ELSE 'PROJECT_UPDATE' END;
 SELECT d.* INTO v_row FROM public.projects d JOIN public.users u ON u.organization_id=d.organization_id
 JOIN public.account_types t ON t.account_type_id=u.account_type_id AND t.code='HUMAN'
 WHERE d.project_id=p_project AND u.user_id=p_actor AND u.is_active AND NOT u.is_archived
 AND ((d.created_by_user_id=p_actor AND d.project_manager_user_id IS NULL)
    OR public.epms_project_effective_pm(p_actor,d.project_id,v_permission))
 AND d.setup_status_code='PENDING_SETUP' AND NOT d.is_archived AND EXISTS (
 SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r ON r.role_id=a.role_id
 JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
 JOIN public.security_permissions p ON p.permission_id=rp.permission_id
 WHERE a.user_id=p_actor AND r.code='PROJECT_MANAGER' AND r.is_active AND p.is_active
 AND p.code=v_permission AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())) FOR UPDATE OF d;
 IF NOT FOUND THEN
  PERFORM public.epms_project_record_denial(p_actor,'CRITERIA_'||p_operation); RETURN NEXT; RETURN;
 END IF;
 IF p_operation='SAVE' THEN
  IF p_version IS NULL OR p_version<>v_row.version THEN
   RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale criteria version';
  END IF;
  IF p_title IS NULL OR length(btrim(p_title)) NOT BETWEEN 1 AND 200
   OR p_measurement IS NULL OR length(btrim(p_measurement)) NOT BETWEEN 1 AND 10000
   OR p_evidence IS NULL OR length(btrim(p_evidence)) NOT BETWEEN 1 AND 10000 THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance criterion';
  END IF;
  IF p_criterion IS NULL THEN
   INSERT INTO public.project_acceptance_criteria(organization_id,project_id,title,measurement,evidence_requirement)
   VALUES(v_row.organization_id,p_project,btrim(p_title),btrim(p_measurement),btrim(p_evidence));
  ELSE
   UPDATE public.project_acceptance_criteria s SET title=btrim(p_title),measurement=btrim(p_measurement),
    evidence_requirement=btrim(p_evidence),revision=s.revision+1
   WHERE s.criterion_id=p_criterion AND s.project_id=p_project;
   IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance criterion'; END IF;
  END IF;
  UPDATE public.projects d SET version=d.version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
   WHERE d.project_id=p_project RETURNING d.* INTO v_row;
  INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,'SAVE',v_row.version,to_jsonb(v_row));
 END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('criterionId',s.criterion_id,'title',s.title,
 'measurement',s.measurement,'evidenceRequirement',s.evidence_requirement,'revision',s.revision,
 'agreementStatus','PENDING','verificationStatus','PENDING') ORDER BY s.criterion_id),'[]'::jsonb) INTO v_items
 FROM public.project_acceptance_criteria s WHERE s.project_id=p_project;
 IF p_operation='SAVE' THEN
  INSERT INTO public.project_acceptance_criteria_history(organization_id,project_id,actor_user_id,project_version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,v_row.version,v_items);
 END IF;
 RETURN QUERY SELECT p_project,v_row.version,jsonb_build_object('projectId',p_project,'version',v_row.version,
 'items',v_items)::text;
END $$;
