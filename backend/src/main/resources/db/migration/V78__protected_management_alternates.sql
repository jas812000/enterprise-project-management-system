-- B5.3: dormant management designations only; no emergency activation or role grants.
SELECT pg_advisory_xact_lock(1832,12);

CREATE OR REPLACE FUNCTION public.epms_project_management_period_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user='epms_rbac_function_owner' AND OLD.ended_at IS NULL
  AND ((OLD.project_id IS NOT NULL AND OLD.section_id IS NULL
    AND OLD.operational_function_code='PROJECT_MANAGEMENT')
   OR (OLD.project_id IS NULL AND OLD.section_id IS NOT NULL
    AND OLD.operational_function_code='PROJECT_ASSURANCE_DELIVERY'))
  AND OLD.assignment_type IN ('PERMANENT','ALTERNATE') AND NEW.ended_at IS NOT NULL
  AND NEW.ended_at>=OLD.appointed_at AND NEW.ended_by_user_id IS NOT NULL
  AND length(btrim(NEW.end_reason)) BETWEEN 1 AND 500
  AND (to_jsonb(NEW)-ARRAY['ended_at','ended_by_user_id','end_reason']) IS NOT DISTINCT FROM
      (to_jsonb(OLD)-ARRAY['ended_at','ended_by_user_id','end_reason']) THEN
  RETURN NEW;
 END IF;
 RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Management assignment history is immutable';
END $$;

ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE','CRITERIA_READ','CRITERIA_SAVE','APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM',
 'RECIPIENT_DESIGNATE','CRITERIA_AGREEMENT','CRITERIA_VERIFICATION','SCHEDULE_REMOVE','READINESS_READ','FINALIZE',
 'EXTERNAL_EVIDENCE_RECORD','EXTERNAL_EVIDENCE_READ','EXTERNAL_EVIDENCE_REVIEW','EXTERNAL_EVIDENCE_SUPERSEDE',
 'FINALIZED_PROJECT_READ','REPLACE_PM','PAD_APPOINTMENT_READ','REPLACE_PAD','ALTERNATE_READ','ALTERNATE_CHANGE'));


CREATE TABLE public.project_management_alternate_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,
 context_project_id uuid NOT NULL,
 assignment_id uuid NOT NULL REFERENCES public.project_management_assignments(assignment_id),
 incumbent_assignment_id uuid NOT NULL REFERENCES public.project_management_assignments(assignment_id),
 actor_user_id uuid NOT NULL,
 operation text NOT NULL CHECK (operation IN ('DESIGNATE','REMOVE')),
 reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
 project_version bigint NOT NULL CHECK (project_version>0),
 occurred_at timestamptz NOT NULL,
 UNIQUE(assignment_id,operation), UNIQUE(context_project_id,project_version),
 FOREIGN KEY (organization_id,context_project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY (organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE TRIGGER trg_project_management_alternate_history_immutable
 BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_management_alternate_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_management_alternate_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT INSERT ON public.project_management_alternate_history TO epms_rbac_function_owner;

-- Internal eligibility only. A PM candidate must already have the underlying PM role;
-- designation confers no Project appointment authority. PAD candidates receive no role grant.
CREATE FUNCTION public.epms_project_alternate_eligible(p_org uuid,p_project uuid,p_scope text,p_target uuid)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  WHERE u.user_id=p_target AND u.organization_id=p_org AND u.is_active AND NOT u.is_archived AND a.code='HUMAN')
 AND NOT EXISTS (SELECT 1 FROM public.security_user_roles ur JOIN public.security_roles r USING(role_id)
  WHERE ur.user_id=p_target AND ur.revoked_at IS NULL AND r.code IN ('AUDITOR','PROJECT_ASSURANCE_DELIVERY_MANAGER'))
 AND CASE WHEN p_scope='PM' THEN
  public.epms_project_role_allowed(p_target,p_org,'PROJECT_MANAGER','PROJECT_READ')
  AND public.epms_project_role_allowed(p_target,p_org,'PROJECT_MANAGER','PROJECT_UPDATE')
  AND public.epms_project_role_allowed(p_target,p_org,'PROJECT_MANAGER','PROJECT_DEVELOPMENT_TEAM_ALLOCATE')
  AND NOT EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=p_target
   AND m.ended_at IS NULL AND m.operational_function_code='PROJECT_ASSURANCE_DELIVERY')
  AND NOT EXISTS (SELECT 1 FROM public.project_team_participations p JOIN public.team_memberships t ON t.team_id=p.team_id
   WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.team_function_code='DEVELOPMENT'
    AND t.user_id=p_target AND t.left_at IS NULL)
 WHEN p_scope='PAD' THEN
  NOT EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=p_target AND m.ended_at IS NULL
   AND NOT (m.operational_function_code='PROJECT_ASSURANCE_DELIVERY' AND m.assignment_type='ALTERNATE'))
  AND NOT EXISTS (SELECT 1 FROM public.security_user_roles ur JOIN public.security_roles r USING(role_id)
   WHERE ur.user_id=p_target AND ur.revoked_at IS NULL AND r.code='PROJECT_MANAGER')
 ELSE false END
$$;
REVOKE ALL ON FUNCTION public.epms_project_alternate_eligible(uuid,uuid,text,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_alternate_eligible(uuid,uuid,text,uuid) OWNER TO epms_rbac_function_owner;

-- A single read/command entry point, with an incumbent token and exact slot token.
-- No direct runtime access to assignments or history is introduced.
CREATE FUNCTION public.epms_project_management_alternates(p_actor uuid,p_project uuid,p_scope text,
 p_operation text,p_version bigint,p_incumbent uuid,p_priority integer,p_target uuid,p_slot uuid,p_reason text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_section uuid; v_incumbent uuid; v_slot uuid;
 v_assignment uuid; v_now timestamptz; v_lock_user uuid; v_result text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_scope IS NULL OR p_scope NOT IN ('PM','PAD') OR p_operation IS NULL
  OR p_operation NOT IN ('READ','DESIGNATE','REMOVE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid alternate request';
 END IF;
 IF p_operation<>'READ' AND (p_version IS NULL OR p_version<0 OR p_incumbent IS NULL
  OR p_priority IS NULL OR p_priority NOT IN (1,2) OR p_reason IS NULL
  OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
  OR (p_operation='DESIGNATE' AND (p_target IS NULL OR p_slot IS NOT NULL))
  OR (p_operation='REMOVE' AND (p_slot IS NULL OR p_target IS NOT NULL))) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid alternate change';
 END IF;
 FOR v_lock_user IN SELECT DISTINCT x.user_id FROM unnest(ARRAY[p_actor,p_target]) AS x(user_id)
  WHERE x.user_id IS NOT NULL ORDER BY x.user_id LOOP
  PERFORM pg_advisory_xact_lock(hashtextextended(v_lock_user::text,82302026));
 END LOOP;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code='PLANNED'))
  FOR UPDATE;
 IF d.project_id IS NULL OR NOT public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN',
  CASE WHEN p_scope='PM' THEN 'PROJECT_MANAGER_APPOINT' ELSE 'PAD_MANAGER_APPOINT' END) THEN
  PERFORM public.epms_project_record_denial(p_actor,CASE WHEN p_operation='READ' THEN 'ALTERNATE_READ'
   ELSE 'ALTERNATE_CHANGE' END); RETURN NULL;
 END IF;
 IF p_scope='PAD' THEN
  SELECT section_id INTO STRICT v_section FROM public.project_organizational_sections
   WHERE organization_id=d.organization_id AND operational_function_code='PROJECT_ASSURANCE_DELIVERY';
 END IF;
 SELECT assignment_id INTO v_incumbent FROM public.project_management_assignments m
  WHERE m.organization_id=d.organization_id AND m.ended_at IS NULL AND m.assignment_type='PERMANENT'
   AND ((p_scope='PM' AND m.project_id=p_project) OR (p_scope='PAD' AND m.section_id=v_section));
 IF p_operation<>'READ' THEN
  IF p_version<>d.version OR p_incumbent IS DISTINCT FROM v_incumbent THEN
   RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale alternate context';
  END IF;
  IF EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.organization_id=d.organization_id
   AND m.ended_at IS NULL AND m.assignment_type='ACTING'
   AND ((p_scope='PM' AND m.project_id=p_project) OR (p_scope='PAD' AND m.section_id=v_section))) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Acting appointment requires succession workflow';
  END IF;
  SELECT assignment_id INTO v_slot FROM public.project_management_assignments m
   WHERE m.organization_id=d.organization_id AND m.ended_at IS NULL AND m.assignment_type='ALTERNATE'
    AND m.alternate_priority=p_priority
    AND ((p_scope='PM' AND m.project_id=p_project) OR (p_scope='PAD' AND m.section_id=v_section));
  IF p_slot IS DISTINCT FROM v_slot THEN
   RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale alternate slot';
  END IF;
  v_now:=clock_timestamp();
  IF p_operation='DESIGNATE' THEN
   IF p_actor=p_target OR NOT public.epms_project_alternate_eligible(d.organization_id,p_project,p_scope,p_target)
    OR EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=p_target
     AND m.ended_at IS NULL AND ((p_scope='PM' AND m.project_id=p_project)
       OR (p_scope='PAD' AND m.section_id=v_section))) THEN
    RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Ineligible alternate';
   END IF;
   INSERT INTO public.project_management_assignments(organization_id,project_id,section_id,operational_function_code,
    user_id,assignment_type,alternate_priority,appointed_by_user_id,appointed_at)
   VALUES(d.organization_id,CASE WHEN p_scope='PM' THEN p_project END,v_section,
    CASE WHEN p_scope='PM' THEN 'PROJECT_MANAGEMENT' ELSE 'PROJECT_ASSURANCE_DELIVERY' END,
    p_target,'ALTERNATE',p_priority,p_actor,v_now) RETURNING assignment_id INTO v_assignment;
  ELSE
   UPDATE public.project_management_assignments SET ended_at=v_now,ended_by_user_id=p_actor,end_reason=btrim(p_reason)
    WHERE assignment_id=v_slot RETURNING assignment_id INTO v_assignment;
  END IF;
  UPDATE public.projects SET version=version+1,updated_by_user_id=p_actor,updated_at=v_now
   WHERE project_id=p_project RETURNING * INTO d;
  INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
   VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
  INSERT INTO public.project_management_alternate_history(organization_id,context_project_id,assignment_id,
   incumbent_assignment_id,actor_user_id,operation,reason,project_version,occurred_at)
   VALUES(d.organization_id,p_project,v_assignment,v_incumbent,p_actor,p_operation,btrim(p_reason),d.version,v_now);
 END IF;
 SELECT jsonb_build_object('projectId',p_project,'scope',p_scope,'sectionId',v_section,
  'version',d.version,'incumbentAssignmentId',v_incumbent,'alternates',coalesce(jsonb_agg(jsonb_build_object(
   'assignmentId',m.assignment_id,'userId',m.user_id,'priority',m.alternate_priority,
   'eligible',public.epms_project_alternate_eligible(d.organization_id,p_project,p_scope,m.user_id))
   ORDER BY m.alternate_priority) FILTER (WHERE m.assignment_id IS NOT NULL),'[]'::jsonb))::text INTO v_result
 FROM public.project_management_assignments m WHERE m.organization_id=d.organization_id AND m.ended_at IS NULL
  AND m.assignment_type='ALTERNATE'
  AND ((p_scope='PM' AND m.project_id=p_project) OR (p_scope='PAD' AND m.section_id=v_section));
 RETURN v_result;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_management_alternates(uuid,uuid,text,text,bigint,uuid,integer,uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_management_alternates(uuid,uuid,text,text,bigint,uuid,integer,uuid,uuid,text)
 OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_management_alternates(uuid,uuid,text,text,bigint,uuid,integer,uuid,uuid,text)
 TO epms_rbac_runtime;

-- Preserve planned replacement without emergency activation; remove a target slot before appointment.
CREATE OR REPLACE FUNCTION public.epms_project_replace_manager(p_actor uuid,p_project uuid,p_version bigint,
 p_target uuid,p_reason text) RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_old public.project_management_assignments%ROWTYPE;
 v_previous_user uuid; v_lock_user uuid; v_replacement uuid; v_now timestamptz;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_version IS NULL OR p_version<0 OR p_target IS NULL OR p_reason IS NULL
  OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid manager replacement request';
 END IF;
 -- Security lock precedes credential locks and the Project row lock, as in V67.
 SELECT project_manager_user_id INTO v_previous_user FROM public.projects WHERE project_id=p_project;
 FOR v_lock_user IN SELECT DISTINCT x.user_id FROM unnest(ARRAY[p_actor,p_target,v_previous_user]) AS x(user_id)
  WHERE x.user_id IS NOT NULL ORDER BY x.user_id LOOP
  PERFORM pg_advisory_xact_lock(hashtextextended(v_lock_user::text,82302026));
 END LOOP;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code='PLANNED'))
  FOR UPDATE;
 IF d.project_id IS NULL OR NOT public.epms_project_role_allowed(p_actor,d.organization_id,
  'ORG_ADMIN','PROJECT_MANAGER_APPOINT') THEN
  PERFORM public.epms_project_record_denial(p_actor,'REPLACE_PM'); RETURN NULL;
 END IF;
 IF p_version<>d.version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 SELECT * INTO v_old FROM public.project_management_assignments WHERE project_id=p_project
  AND organization_id=d.organization_id AND assignment_type='PERMANENT' AND ended_at IS NULL FOR UPDATE;
 IF v_old.assignment_id IS NULL OR v_old.user_id IS DISTINCT FROM d.project_manager_user_id
  OR v_old.user_id IS DISTINCT FROM v_previous_user OR v_old.appointed_at>clock_timestamp()
  OR EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.project_id=p_project
   AND m.ended_at IS NULL AND m.assignment_type='ACTING') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Current Project appointment is not replaceable';
 END IF;
 IF p_actor=p_target OR v_old.user_id=p_target
  OR NOT public.epms_project_role_allowed(p_target,d.organization_id,'PROJECT_MANAGER','PROJECT_UPDATE')
  OR NOT public.epms_project_role_allowed(p_target,d.organization_id,'PROJECT_MANAGER','PROJECT_READ')
  OR NOT public.epms_project_role_allowed(p_target,d.organization_id,'PROJECT_MANAGER','PROJECT_DEVELOPMENT_TEAM_ALLOCATE')
  OR EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=p_target
   AND m.operational_function_code='PROJECT_ASSURANCE_DELIVERY' AND m.ended_at IS NULL)
  OR EXISTS (SELECT 1 FROM public.project_team_participations p JOIN public.team_memberships m ON m.team_id=p.team_id
   WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.team_function_code='DEVELOPMENT'
    AND m.user_id=p_target AND m.left_at IS NULL) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Ineligible replacement Project Manager';
 END IF;
 v_now:=clock_timestamp();
 UPDATE public.project_management_assignments SET ended_at=v_now,ended_by_user_id=p_actor,end_reason=btrim(p_reason)
  WHERE assignment_id=v_old.assignment_id;
 INSERT INTO public.project_management_assignments(organization_id,project_id,operational_function_code,
  user_id,assignment_type,appointed_by_user_id,appointed_at)
 VALUES(d.organization_id,p_project,'PROJECT_MANAGEMENT',p_target,'PERMANENT',p_actor,v_now)
 RETURNING assignment_id INTO v_replacement;
 UPDATE public.projects SET project_manager_user_id=p_target,version=version+1,
  updated_by_user_id=p_actor,updated_at=v_now WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
 VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 INSERT INTO public.project_manager_replacement_history(organization_id,project_id,actor_user_id,
  previous_assignment_id,replacement_assignment_id,reason,project_version,occurred_at)
 VALUES(d.organization_id,p_project,p_actor,v_old.assignment_id,v_replacement,btrim(p_reason),d.version,v_now);
 RETURN d.version;
END $$;

-- Preserve planned replacement without emergency activation; remove a target slot before appointment.
CREATE OR REPLACE FUNCTION public.epms_project_replace_pad_manager(p_actor uuid,p_project uuid,p_version bigint,
 p_expected_assignment uuid,p_target uuid,p_reason text) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_old public.project_management_assignments%ROWTYPE;
 v_old_grant public.security_user_roles%ROWTYPE; v_section uuid; v_previous_user uuid;
 v_lock_user uuid; v_role uuid; v_replacement uuid; v_grant uuid; v_now timestamptz;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_version IS NULL OR p_version<0 OR p_expected_assignment IS NULL OR p_target IS NULL
  OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid PAD replacement request';
 END IF;
 -- The shared security lock serializes section-wide changes, even across different Projects.
 SELECT s.section_id,m.user_id INTO v_section,v_previous_user FROM public.projects p
 JOIN public.project_organizational_sections s ON s.organization_id=p.organization_id
  AND s.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
 LEFT JOIN public.project_management_assignments m ON m.section_id=s.section_id
  AND m.assignment_type='PERMANENT' AND m.ended_at IS NULL
 WHERE p.project_id=p_project;
 FOR v_lock_user IN SELECT DISTINCT x.user_id FROM unnest(ARRAY[p_actor,p_target,v_previous_user]) AS x(user_id)
  WHERE x.user_id IS NOT NULL ORDER BY x.user_id LOOP
  PERFORM pg_advisory_xact_lock(hashtextextended(v_lock_user::text,82302026));
 END LOOP;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code='PLANNED'))
  FOR UPDATE;
 IF d.project_id IS NULL OR NOT public.epms_project_role_allowed(p_actor,d.organization_id,
  'ORG_ADMIN','PAD_MANAGER_APPOINT') THEN
  PERFORM public.epms_project_record_denial(p_actor,'REPLACE_PAD'); RETURN NULL;
 END IF;
 IF p_version<>d.version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 SELECT * INTO v_old FROM public.project_management_assignments WHERE section_id=v_section
  AND organization_id=d.organization_id AND assignment_type='PERMANENT' AND ended_at IS NULL FOR UPDATE;
 IF v_old.assignment_id IS DISTINCT FROM p_expected_assignment THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale PAD appointment';
 END IF;
 IF v_old.user_id IS DISTINCT FROM v_previous_user OR v_old.appointed_at>clock_timestamp()
  OR EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.section_id=v_section
   AND m.ended_at IS NULL AND m.assignment_type='ACTING') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Current PAD appointment is not replaceable';
 END IF;
 IF p_actor=p_target OR v_old.user_id=p_target OR NOT EXISTS (
  SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  WHERE u.user_id=p_target AND u.organization_id=d.organization_id AND u.is_active AND NOT u.is_archived
   AND a.code='HUMAN')
  OR EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=p_target
   AND m.operational_function_code IN ('PROJECT_MANAGEMENT','PROJECT_ASSURANCE_DELIVERY') AND m.ended_at IS NULL)
  OR EXISTS (SELECT 1 FROM public.security_user_roles ur JOIN public.security_roles r USING(role_id)
   WHERE ur.user_id=p_target AND ur.revoked_at IS NULL
    AND r.code IN ('PROJECT_MANAGER','AUDITOR','PROJECT_ASSURANCE_DELIVERY_MANAGER')) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Ineligible replacement PAD Manager';
 END IF;
 SELECT role_id INTO STRICT v_role FROM public.security_roles
  WHERE code='PROJECT_ASSURANCE_DELIVERY_MANAGER' AND is_active;
 -- Refuse unprovenanced or mismatched grants. Previously revoked grants are not revoked twice.
 SELECT ur.* INTO v_old_grant FROM public.project_pad_role_grant_provenance g
 JOIN public.security_user_roles ur ON ur.assignment_id=g.role_assignment_id
 WHERE g.management_assignment_id=v_old.assignment_id AND ur.user_id=v_old.user_id
  AND ur.role_id=v_role AND ur.granted_by_user_id=v_old.appointed_by_user_id FOR UPDATE OF ur;
 IF v_old_grant.assignment_id IS NULL OR EXISTS (
  SELECT 1 FROM public.security_user_roles ur WHERE ur.user_id=v_old.user_id AND ur.role_id=v_role
   AND ur.revoked_at IS NULL AND ur.assignment_id<>v_old_grant.assignment_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='PAD role provenance conflict';
 END IF;
 v_now:=clock_timestamp();
 UPDATE public.project_management_assignments SET ended_at=v_now,ended_by_user_id=p_actor,end_reason=btrim(p_reason)
  WHERE assignment_id=v_old.assignment_id;
 IF v_old_grant.revoked_at IS NULL THEN
  UPDATE public.security_user_roles SET revoked_at=greatest(v_now,v_old_grant.valid_from),revoked_by_user_id=p_actor
   WHERE assignment_id=v_old_grant.assignment_id AND revoked_at IS NULL;
  INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
   VALUES(v_old_grant.assignment_id,v_old.user_id,p_actor,'REVOKE',btrim(p_reason));
 END IF;
 INSERT INTO public.project_management_assignments(organization_id,section_id,operational_function_code,
  user_id,assignment_type,appointed_by_user_id,appointed_at)
 VALUES(d.organization_id,v_section,'PROJECT_ASSURANCE_DELIVERY',p_target,'PERMANENT',p_actor,v_now)
 RETURNING assignment_id INTO v_replacement;
 v_grant:=uuidv7();
 INSERT INTO public.project_pad_role_grant_provenance VALUES(v_grant,v_replacement);
 INSERT INTO public.security_user_roles(assignment_id,user_id,role_id,granted_by_user_id,valid_from)
  VALUES(v_grant,p_target,v_role,p_actor,v_now);
 INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
  VALUES(v_grant,p_target,p_actor,'GRANT',btrim(p_reason));
 -- All six PAD permissions must still be available after role and appointment reconciliation.
 IF EXISTS (SELECT 1 FROM unnest(ARRAY['PROJECT_PAD_TEAM_ALLOCATE','PROJECT_PAD_OVERSIGHT_READ',
  'PROJECT_PAD_REVIEW_COORDINATE','PROJECT_PAD_RETURN_COORDINATE','PROJECT_PAD_DELIVERY_COORDINATE',
  'PROJECT_PAD_CLOSEOUT_VERIFY']) AS permission(code)
  WHERE NOT public.epms_project_pad_has_authority(p_target,v_section,permission.code)) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Replacement PAD authority unavailable';
 END IF;
 UPDATE public.projects SET version=version+1,updated_by_user_id=p_actor,updated_at=v_now
  WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
  VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 INSERT INTO public.project_pad_manager_replacement_history(organization_id,section_id,context_project_id,
  actor_user_id,previous_assignment_id,replacement_assignment_id,previous_role_assignment_id,
  replacement_role_assignment_id,reason,project_version,occurred_at)
 VALUES(d.organization_id,v_section,p_project,p_actor,v_old.assignment_id,v_replacement,v_old_grant.assignment_id,
  v_grant,btrim(p_reason),d.version,v_now);
 RETURN d.version;
END $$;
