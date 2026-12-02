-- B5.4: acting management authorization and verified emergency succession.
SELECT pg_advisory_xact_lock(1832,12);

CREATE OR REPLACE FUNCTION public.epms_project_management_period_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user='epms_rbac_function_owner' AND OLD.ended_at IS NULL
  AND ((OLD.project_id IS NOT NULL AND OLD.section_id IS NULL
    AND OLD.operational_function_code='PROJECT_MANAGEMENT')
   OR (OLD.project_id IS NULL AND OLD.section_id IS NOT NULL
    AND OLD.operational_function_code='PROJECT_ASSURANCE_DELIVERY'))
  AND OLD.assignment_type IN ('PERMANENT','ALTERNATE','ACTING') AND NEW.ended_at IS NOT NULL
  AND NEW.ended_at>=OLD.appointed_at AND NEW.ended_by_user_id IS NOT NULL
  AND length(btrim(NEW.end_reason)) BETWEEN 1 AND 500
  AND (to_jsonb(NEW)-ARRAY['ended_at','ended_by_user_id','end_reason']) IS NOT DISTINCT FROM
      (to_jsonb(OLD)-ARRAY['ended_at','ended_by_user_id','end_reason']) THEN
  RETURN NEW;
 END IF;
 RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Management assignment history is immutable';
END $$;

CREATE OR REPLACE FUNCTION public.epms_pad_assignment_closed() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user='epms_rbac_function_owner' AND NEW.revoked_at IS NULL AND NEW.valid_until IS NULL
  AND EXISTS (SELECT 1 FROM public.project_pad_role_grant_provenance g
   JOIN public.project_management_assignments m ON m.assignment_id=g.management_assignment_id
   WHERE g.role_assignment_id=NEW.assignment_id AND m.user_id=NEW.user_id
    AND m.appointed_by_user_id=NEW.granted_by_user_id AND m.ended_at IS NULL
    AND m.assignment_type IN ('PERMANENT','ACTING') AND m.operational_function_code='PROJECT_ASSURANCE_DELIVERY') THEN
  RETURN NEW;
 END IF;
 RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='PAD assignments require protected appointment operations';
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_effective_pm(p_actor uuid,p_project uuid,p_permission text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.projects d JOIN public.project_management_assignments m
 ON m.organization_id=d.organization_id AND m.project_id=d.project_id
 WHERE d.project_id=p_project AND NOT d.is_archived AND d.project_manager_user_id=p_actor
 AND m.user_id=p_actor AND m.ended_at IS NULL AND m.appointed_at<=clock_timestamp()
 AND m.assignment_type IN ('PERMANENT','ACTING') AND m.operational_function_code='PROJECT_MANAGEMENT'
 AND NOT EXISTS (SELECT 1 FROM public.project_management_assignments other
  WHERE other.project_id=d.project_id AND other.assignment_id<>m.assignment_id AND other.ended_at IS NULL
   AND other.assignment_type IN ('PERMANENT','ACTING'))
 AND public.epms_project_role_allowed(p_actor,d.organization_id,'PROJECT_MANAGER',p_permission)
 AND NOT EXISTS (SELECT 1 FROM public.project_management_assignments x WHERE x.user_id=p_actor
  AND x.ended_at IS NULL AND x.operational_function_code='PROJECT_ASSURANCE_DELIVERY')
 AND NOT EXISTS (SELECT 1 FROM public.project_team_participations p JOIN public.team_memberships t ON t.team_id=p.team_id
  WHERE p.project_id=d.project_id AND p.ended_at IS NULL AND p.team_function_code='DEVELOPMENT'
   AND t.user_id=p_actor AND t.left_at IS NULL))
$$;

ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE','CRITERIA_READ','CRITERIA_SAVE','APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM',
 'RECIPIENT_DESIGNATE','CRITERIA_AGREEMENT','CRITERIA_VERIFICATION','SCHEDULE_REMOVE','READINESS_READ','FINALIZE',
 'EXTERNAL_EVIDENCE_RECORD','EXTERNAL_EVIDENCE_READ','EXTERNAL_EVIDENCE_REVIEW','EXTERNAL_EVIDENCE_SUPERSEDE',
 'FINALIZED_PROJECT_READ','REPLACE_PM','PAD_APPOINTMENT_READ','REPLACE_PAD','ALTERNATE_READ','ALTERNATE_CHANGE','EMERGENCY_SUCCESSION'));

CREATE OR REPLACE FUNCTION public.epms_project_management_alternates(p_actor uuid,p_project uuid,p_scope text,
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
  WHERE m.organization_id=d.organization_id AND m.ended_at IS NULL AND m.assignment_type IN ('PERMANENT','ACTING')
   AND ((p_scope='PM' AND m.project_id=p_project) OR (p_scope='PAD' AND m.section_id=v_section));
 IF p_operation<>'READ' THEN
  IF p_version<>d.version OR p_incumbent IS DISTINCT FROM v_incumbent THEN
   RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale alternate context';
  END IF;
  IF EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.organization_id=d.organization_id
   AND m.ended_at IS NULL AND m.assignment_type IN ('PERMANENT','ACTING')
   AND m.assignment_id<>v_incumbent
   AND ((p_scope='PM' AND m.project_id=p_project) OR (p_scope='PAD' AND m.section_id=v_section))) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Conflicting current management appointments';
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

CREATE OR REPLACE FUNCTION public.epms_project_read_pad_appointment(p_actor uuid,p_project uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_section uuid; v_old public.project_management_assignments%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code='PLANNED'));
 IF d.project_id IS NULL OR NOT public.epms_project_role_allowed(p_actor,d.organization_id,
  'ORG_ADMIN','PAD_MANAGER_APPOINT') THEN
  PERFORM public.epms_project_record_denial(p_actor,'PAD_APPOINTMENT_READ'); RETURN NULL;
 END IF;
 SELECT section_id INTO STRICT v_section FROM public.project_organizational_sections
  WHERE organization_id=d.organization_id AND operational_function_code='PROJECT_ASSURANCE_DELIVERY';
 SELECT * INTO v_old FROM public.project_management_assignments WHERE section_id=v_section
  AND organization_id=d.organization_id AND assignment_type IN ('PERMANENT','ACTING') AND ended_at IS NULL;
 RETURN jsonb_build_object('sectionId',v_section,'projectId',p_project,'version',d.version,
  'assignmentId',v_old.assignment_id,'userId',v_old.user_id,'assignmentType',v_old.assignment_type)::text;
END $$;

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
  AND organization_id=d.organization_id AND assignment_type IN ('PERMANENT','ACTING') AND ended_at IS NULL FOR UPDATE;
 IF v_old.assignment_id IS NULL OR v_old.user_id IS DISTINCT FROM d.project_manager_user_id
  OR v_old.user_id IS DISTINCT FROM v_previous_user OR v_old.appointed_at>clock_timestamp()
  OR EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.project_id=p_project
   AND m.ended_at IS NULL AND m.assignment_type IN ('PERMANENT','ACTING')
   AND m.assignment_id<>v_old.assignment_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Current Project appointment is not replaceable';
 END IF;
 IF p_actor=p_target OR (v_old.user_id=p_target AND v_old.assignment_type<>'ACTING')
  OR NOT public.epms_project_alternate_eligible(d.organization_id,p_project,'PM',p_target)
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
  AND m.assignment_type IN ('PERMANENT','ACTING') AND m.ended_at IS NULL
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
  AND organization_id=d.organization_id AND assignment_type IN ('PERMANENT','ACTING') AND ended_at IS NULL FOR UPDATE;
 IF v_old.assignment_id IS DISTINCT FROM p_expected_assignment THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale PAD appointment';
 END IF;
 IF v_old.user_id IS DISTINCT FROM v_previous_user OR v_old.appointed_at>clock_timestamp()
  OR EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.section_id=v_section
   AND m.ended_at IS NULL AND m.assignment_type IN ('PERMANENT','ACTING')
   AND m.assignment_id<>v_old.assignment_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Current PAD appointment is not replaceable';
 END IF;
 IF p_actor=p_target OR (v_old.user_id=p_target AND v_old.assignment_type<>'ACTING') OR NOT EXISTS (
  SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  WHERE u.user_id=p_target AND u.organization_id=d.organization_id AND u.is_active AND NOT u.is_archived
   AND a.code='HUMAN')
  OR EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=p_target
   AND m.operational_function_code IN ('PROJECT_MANAGEMENT','PROJECT_ASSURANCE_DELIVERY') AND m.ended_at IS NULL
   AND m.assignment_id<>v_old.assignment_id)
  OR EXISTS (SELECT 1 FROM public.security_user_roles ur JOIN public.security_roles r USING(role_id)
   WHERE ur.user_id=p_target AND ur.revoked_at IS NULL
    AND (r.code IN ('PROJECT_MANAGER','AUDITOR') OR (r.code='PROJECT_ASSURANCE_DELIVERY_MANAGER'
     AND NOT (v_old.assignment_type='ACTING' AND v_old.user_id=p_target)))) THEN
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

-- V79: explicit, verified emergency succession. Automatic account-event integration is V80.
CREATE TABLE public.project_management_succession_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,
 context_project_id uuid NOT NULL,
 actor_user_id uuid NOT NULL,
 scope text NOT NULL CHECK (scope IN ('PM','PAD')),
 incumbent_assignment_id uuid NOT NULL UNIQUE REFERENCES public.project_management_assignments(assignment_id),
 alternate_assignment_id uuid NOT NULL UNIQUE REFERENCES public.project_management_assignments(assignment_id),
 acting_assignment_id uuid NOT NULL UNIQUE REFERENCES public.project_management_assignments(assignment_id),
 alternate_priority smallint NOT NULL CHECK (alternate_priority IN (1,2)),
 reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
 project_version bigint NOT NULL CHECK (project_version>0),
 occurred_at timestamptz NOT NULL,
 UNIQUE(context_project_id,project_version),
 CHECK (incumbent_assignment_id<>alternate_assignment_id AND incumbent_assignment_id<>acting_assignment_id
  AND alternate_assignment_id<>acting_assignment_id),
 FOREIGN KEY (organization_id,context_project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY (organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE TRIGGER trg_project_management_succession_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_management_succession_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_management_succession_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT INSERT ON public.project_management_succession_history TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_project_emergency_succession(p_actor uuid,p_project uuid,p_scope text,
 p_version bigint,p_incumbent uuid,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_org uuid; v_section uuid;
 v_old public.project_management_assignments%ROWTYPE; v_alternate public.project_management_assignments%ROWTYPE;
 v_old_grant public.security_user_roles%ROWTYPE; v_role uuid; v_grant uuid; v_acting uuid;
 v_lock_user uuid; v_now timestamptz; v_permissions text[];
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_scope IS NULL OR p_scope NOT IN ('PM','PAD') OR p_version IS NULL OR p_version<0
  OR p_incumbent IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid emergency succession request';
 END IF;
 SELECT organization_id INTO v_org FROM public.projects WHERE project_id=p_project;
 IF p_scope='PAD' THEN
  SELECT section_id INTO v_section FROM public.project_organizational_sections
   WHERE organization_id=v_org AND operational_function_code='PROJECT_ASSURANCE_DELIVERY';
 END IF;
 -- Same global -> credential -> Project lock order used by V78 and account commands.
 FOR v_lock_user IN SELECT DISTINCT x.user_id FROM (
  SELECT p_actor AS user_id UNION ALL SELECT m.user_id FROM public.project_management_assignments m
   WHERE m.organization_id=v_org AND m.ended_at IS NULL
   AND ((p_scope='PM' AND m.project_id=p_project) OR (p_scope='PAD' AND m.section_id=v_section))
 ) x WHERE x.user_id IS NOT NULL ORDER BY x.user_id LOOP
  PERFORM pg_advisory_xact_lock(hashtextextended(v_lock_user::text,82302026));
 END LOOP;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code='PLANNED'))
  FOR UPDATE;
 IF d.project_id IS NULL OR NOT public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN',
  CASE WHEN p_scope='PM' THEN 'PROJECT_MANAGER_APPOINT' ELSE 'PAD_MANAGER_APPOINT' END) THEN
  PERFORM public.epms_project_record_denial(p_actor,'EMERGENCY_SUCCESSION'); RETURN NULL;
 END IF;
 IF p_version<>d.version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 IF p_scope='PAD' AND v_section IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='PAD section unavailable';
 END IF;
 SELECT * INTO v_old FROM public.project_management_assignments m WHERE m.organization_id=d.organization_id
  AND m.ended_at IS NULL AND m.assignment_type IN ('PERMANENT','ACTING')
  AND ((p_scope='PM' AND m.project_id=p_project) OR (p_scope='PAD' AND m.section_id=v_section))
  ORDER BY m.assignment_id LIMIT 1 FOR UPDATE;
 IF v_old.assignment_id IS DISTINCT FROM p_incumbent THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale management appointment';
 END IF;
 IF v_old.appointed_at>clock_timestamp() OR v_old.user_id=p_actor
  OR EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.organization_id=d.organization_id
   AND m.ended_at IS NULL AND m.assignment_type IN ('PERMANENT','ACTING') AND m.assignment_id<>v_old.assignment_id
   AND ((p_scope='PM' AND m.project_id=p_project) OR (p_scope='PAD' AND m.section_id=v_section))) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Invalid incumbent context';
 END IF;
 -- An emergency is verified from current authority, never asserted by the caller's reason.
 IF p_scope='PM' THEN
  IF d.project_manager_user_id IS DISTINCT FROM v_old.user_id THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project management pointer conflict';
  END IF;
  v_permissions:=ARRAY['PROJECT_READ','PROJECT_UPDATE','PROJECT_DEVELOPMENT_TEAM_ALLOCATE'];
  IF NOT EXISTS (SELECT 1 FROM unnest(v_permissions) AS permission(code)
   WHERE NOT public.epms_project_effective_pm(v_old.user_id,p_project,permission.code)) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Incumbent remains eligible; use planned replacement';
  END IF;
 ELSE
  v_permissions:=ARRAY['PROJECT_PAD_TEAM_ALLOCATE','PROJECT_PAD_OVERSIGHT_READ','PROJECT_PAD_REVIEW_COORDINATE',
   'PROJECT_PAD_RETURN_COORDINATE','PROJECT_PAD_DELIVERY_COORDINATE','PROJECT_PAD_CLOSEOUT_VERIFY'];
  IF NOT EXISTS (SELECT 1 FROM unnest(v_permissions) AS permission(code)
   WHERE NOT public.epms_project_pad_has_authority(v_old.user_id,v_section,permission.code)) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Incumbent remains eligible; use planned replacement';
  END IF;
  SELECT role_id INTO STRICT v_role FROM public.security_roles WHERE code='PROJECT_ASSURANCE_DELIVERY_MANAGER';
  SELECT ur.* INTO v_old_grant FROM public.project_pad_role_grant_provenance g
   JOIN public.security_user_roles ur ON ur.assignment_id=g.role_assignment_id
   WHERE g.management_assignment_id=v_old.assignment_id AND ur.user_id=v_old.user_id
    AND ur.role_id=v_role AND ur.granted_by_user_id=v_old.appointed_by_user_id FOR UPDATE OF ur;
  IF v_old_grant.assignment_id IS NULL OR EXISTS (
   SELECT 1 FROM public.security_user_roles ur WHERE ur.user_id=v_old.user_id AND ur.role_id=v_role
   AND ur.revoked_at IS NULL AND ur.assignment_id<>v_old_grant.assignment_id) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='PAD role provenance conflict';
  END IF;
 END IF;
 SELECT * INTO v_alternate FROM public.project_management_assignments m WHERE m.organization_id=d.organization_id
  AND m.ended_at IS NULL AND m.assignment_type='ALTERNATE' AND m.appointed_at<=clock_timestamp()
  AND ((p_scope='PM' AND m.project_id=p_project) OR (p_scope='PAD' AND m.section_id=v_section))
  AND public.epms_project_alternate_eligible(d.organization_id,p_project,p_scope,m.user_id)
  ORDER BY m.alternate_priority LIMIT 1 FOR UPDATE;
 IF v_alternate.assignment_id IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='No eligible management alternate; vacancy reconciliation required';
 END IF;
 IF v_alternate.user_id=p_actor THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Self-activation prohibited';
 END IF;
 v_now:=clock_timestamp();
 UPDATE public.project_management_assignments SET ended_at=v_now,ended_by_user_id=p_actor,end_reason=btrim(p_reason)
  WHERE assignment_id IN (v_old.assignment_id,v_alternate.assignment_id);
 IF p_scope='PAD' AND v_old_grant.revoked_at IS NULL THEN
  UPDATE public.security_user_roles SET revoked_at=greatest(v_now,v_old_grant.valid_from),revoked_by_user_id=p_actor
   WHERE assignment_id=v_old_grant.assignment_id AND revoked_at IS NULL;
  INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
   VALUES(v_old_grant.assignment_id,v_old.user_id,p_actor,'REVOKE',btrim(p_reason));
 END IF;
 INSERT INTO public.project_management_assignments(organization_id,project_id,section_id,operational_function_code,
  user_id,assignment_type,appointed_by_user_id,appointed_at)
 VALUES(d.organization_id,CASE WHEN p_scope='PM' THEN p_project END,v_section,
  v_old.operational_function_code,v_alternate.user_id,'ACTING',p_actor,v_now) RETURNING assignment_id INTO v_acting;
 IF p_scope='PAD' THEN
  v_grant:=uuidv7();
  INSERT INTO public.project_pad_role_grant_provenance VALUES(v_grant,v_acting);
  INSERT INTO public.security_user_roles(assignment_id,user_id,role_id,granted_by_user_id,valid_from)
   VALUES(v_grant,v_alternate.user_id,v_role,p_actor,v_now);
  INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
   VALUES(v_grant,v_alternate.user_id,p_actor,'GRANT',btrim(p_reason));
 END IF;
 UPDATE public.projects SET project_manager_user_id=CASE WHEN p_scope='PM' THEN v_alternate.user_id
  ELSE project_manager_user_id END,version=version+1,updated_by_user_id=p_actor,updated_at=v_now
  WHERE project_id=p_project RETURNING * INTO d;
 IF EXISTS (SELECT 1 FROM unnest(v_permissions) AS permission(code) WHERE NOT CASE WHEN p_scope='PM' THEN
   public.epms_project_effective_pm(v_alternate.user_id,p_project,permission.code)
   ELSE public.epms_project_pad_has_authority(v_alternate.user_id,v_section,permission.code) END) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Acting authority unavailable';
 END IF;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
  VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 INSERT INTO public.project_management_succession_history(organization_id,context_project_id,actor_user_id,scope,
  incumbent_assignment_id,alternate_assignment_id,acting_assignment_id,alternate_priority,reason,project_version,occurred_at)
 VALUES(d.organization_id,p_project,p_actor,p_scope,v_old.assignment_id,v_alternate.assignment_id,v_acting,
  v_alternate.alternate_priority,btrim(p_reason),d.version,v_now);
 RETURN jsonb_build_object('projectId',p_project,'scope',p_scope,'sectionId',v_section,'version',d.version,
  'assignmentId',v_acting,'userId',v_alternate.user_id,'assignmentType','ACTING',
  'previousAssignmentId',v_old.assignment_id,'alternateAssignmentId',v_alternate.assignment_id)::text;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_emergency_succession(uuid,uuid,text,bigint,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_emergency_succession(uuid,uuid,text,bigint,uuid,text) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_emergency_succession(uuid,uuid,text,bigint,uuid,text) TO epms_rbac_runtime;

