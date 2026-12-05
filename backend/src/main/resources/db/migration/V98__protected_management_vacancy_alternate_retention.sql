-- B6.2-A: retain dormant management slots across vacancy; allow independent protected recovery.
SELECT pg_advisory_xact_lock(1832,12);
CREATE OR REPLACE FUNCTION public.epms_project_reconcile_management_security(p_actor uuid,p_target uuid,
 p_source uuid,p_kind text,p_emergency boolean,p_reason text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE m public.project_management_assignments%ROWTYPE; d public.projects%ROWTYPE;
 v_scope text; v_project uuid; v_result text; v_now timestamptz; g record; v_outcome text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_kind='ACCOUNT' THEN
  IF NOT EXISTS (SELECT 1 FROM public.team_account_lifecycle_events e
   WHERE e.event_id=p_source AND e.actor_user_id=p_actor AND e.target_user_id=p_target
   AND e.reason=btrim(p_reason) AND p_emergency=(e.event_type IN
    ('ACCOUNT_SECURITY','EMERGENCY_DEACTIVATION','EMERGENCY_TERMINATION'))) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Unverified account event';
  END IF;
 ELSIF p_kind='ROLE' THEN
  IF NOT EXISTS (SELECT 1 FROM public.security_user_roles r
   WHERE r.assignment_id=p_source AND r.user_id=p_target AND r.revoked_by_user_id=p_actor
   AND r.revoked_at IS NOT NULL) OR NOT p_emergency THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Unverified role event';
  END IF;
 ELSE
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Unknown management security event';
 END IF;
 FOR m IN SELECT * FROM public.project_management_assignments
  WHERE user_id=p_target AND ended_at IS NULL
   AND operational_function_code IN ('PROJECT_MANAGEMENT','PROJECT_ASSURANCE_DELIVERY')
  ORDER BY CASE WHEN assignment_type='ALTERNATE' THEN 0 ELSE 1 END,assignment_id LOOP
  v_scope:=CASE WHEN m.project_id IS NOT NULL THEN 'PM' ELSE 'PAD' END;
  v_project:=m.project_id;
  IF v_scope='PAD' THEN
   SELECT project_id INTO v_project FROM public.projects WHERE organization_id=m.organization_id
    AND NOT is_archived AND (setup_status_code='PENDING_SETUP' OR lifecycle_status_code IN
     ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED','ON_HOLD'))
    ORDER BY project_id LIMIT 1;
  END IF;
  IF m.assignment_type='ALTERNATE' THEN
   -- Preserve the dormant designation; activation always rechecks current eligibility.
   -- The deferred eligibility recorder observes the final transaction state.
   CONTINUE;
  ELSE
   IF v_scope='PM' AND public.epms_project_effective_pm(p_target,v_project,'PROJECT_READ')
    AND public.epms_project_effective_pm(p_target,v_project,'PROJECT_UPDATE')
    AND public.epms_project_effective_pm(p_target,v_project,'PROJECT_DEVELOPMENT_TEAM_ALLOCATE') THEN CONTINUE; END IF;
   IF v_scope='PAD' AND NOT EXISTS (SELECT 1 FROM unnest(ARRAY['PROJECT_PAD_TEAM_ALLOCATE',
    'PROJECT_PAD_OVERSIGHT_READ','PROJECT_PAD_REVIEW_COORDINATE','PROJECT_PAD_RETURN_COORDINATE',
    'PROJECT_PAD_DELIVERY_COORDINATE','PROJECT_PAD_CLOSEOUT_VERIFY']) AS permission(code)
    WHERE NOT public.epms_project_pad_has_authority(p_target,m.section_id,permission.code)) THEN CONTINUE; END IF;
   v_outcome:='VACANT';
   v_result:=NULL;
   IF p_emergency AND v_project IS NOT NULL THEN
    SELECT * INTO d FROM public.projects WHERE project_id=v_project AND NOT is_archived
     AND (setup_status_code='PENDING_SETUP' OR lifecycle_status_code IN
     ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED','ON_HOLD'));
    IF FOUND THEN
     -- A failed successor eligibility check must not prevent security revocation.
     BEGIN
      v_result:=public.epms_project_security_succession_internal(p_actor,v_project,v_scope,d.version,m.assignment_id,p_reason);
     EXCEPTION WHEN check_violation OR unique_violation THEN
      v_result:=NULL;
     END;
    END IF;
   END IF;
   IF v_result IS NOT NULL THEN v_outcome:='SUCCESSION'; END IF;
  END IF;
  IF v_outcome<>'SUCCESSION' THEN
   v_now:=clock_timestamp();
   UPDATE public.project_management_assignments SET ended_at=greatest(v_now,m.appointed_at),
    ended_by_user_id=p_actor,end_reason=btrim(p_reason) WHERE assignment_id=m.assignment_id AND ended_at IS NULL;
   IF v_outcome='ALTERNATE_REMOVED' AND v_scope='PM' THEN
    UPDATE public.projects SET version=version+1,updated_by_user_id=p_actor,updated_at=v_now
     WHERE project_id=m.project_id AND NOT is_archived RETURNING * INTO d;
    IF FOUND THEN
     INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
      VALUES(d.organization_id,d.project_id,p_actor,'SAVE',d.version,to_jsonb(d));
    END IF;
   END IF;
   IF v_outcome='VACANT' THEN
    -- Close linked PAD grant only; never revoke unrelated role assignments.
    FOR g IN SELECT r.assignment_id,r.valid_from FROM public.project_pad_role_grant_provenance p
     JOIN public.security_user_roles r ON r.assignment_id=p.role_assignment_id
     WHERE p.management_assignment_id=m.assignment_id AND r.revoked_at IS NULL LOOP
     UPDATE public.security_user_roles SET revoked_at=greatest(v_now,g.valid_from),revoked_by_user_id=p_actor
      WHERE assignment_id=g.assignment_id;
     INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
      VALUES(g.assignment_id,p_target,p_actor,'REVOKE',btrim(p_reason));
    END LOOP;
    -- Retain dormant designations across vacancy. They grant no effective authority.
    -- V97 deferred reconciliation records their final eligibility and coverage.
    IF v_scope='PM' THEN
     UPDATE public.projects SET project_manager_user_id=NULL,version=version+1,
      updated_by_user_id=p_actor,updated_at=v_now WHERE project_id=m.project_id AND NOT is_archived
      RETURNING * INTO d;
     IF FOUND THEN
      INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
       VALUES(d.organization_id,d.project_id,p_actor,'SAVE',d.version,to_jsonb(d));
      IF d.setup_status_code='FINALIZED' AND d.lifecycle_status_code IN
       ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED') THEN
       PERFORM public.epms_project_write_lifecycle(p_actor,d.project_id,'SECURITY_HOLD',d.version,
        'SECURITY_RESTRICTION',btrim(p_reason));
      END IF;
     END IF;
    END IF;
   END IF;
  END IF;
  INSERT INTO public.project_management_revocation_history(assignment_id,actor_user_id,source_event_id,source_kind,outcome,reason)
   VALUES(m.assignment_id,p_actor,p_source,p_kind,v_outcome,btrim(p_reason));
 END LOOP;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_initial_relationship(p_actor uuid,p_operation text,p_project uuid,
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
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED'
  AND lifecycle_status_code IN ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED','ON_HOLD') AND p_operation IN ('APPOINT_PM','APPOINT_PAD')))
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
 IF d.setup_status_code='FINALIZED' AND NOT EXISTS (
  SELECT 1 FROM public.project_management_assignments prior
  WHERE prior.organization_id=d.organization_id AND prior.ended_at IS NOT NULL
   AND prior.assignment_type IN ('PERMANENT','ACTING')
   AND ((p_operation='APPOINT_PM' AND prior.project_id=p_project)
    OR (p_operation='APPOINT_PAD' AND prior.section_id IN (
     SELECT section_id FROM public.project_organizational_sections
     WHERE organization_id=d.organization_id AND operational_function_code='PROJECT_ASSURANCE_DELIVERY')))) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Finalized Project requires existing management history';
 END IF;
 IF p_operation IN ('APPOINT_PM','APPOINT_PAD') THEN
  IF p_actor=p_target OR NOT EXISTS (SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
   WHERE u.user_id=p_target AND u.organization_id=d.organization_id AND u.is_active AND NOT u.is_archived AND a.code='HUMAN') THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Ineligible management candidate';
  END IF;
  IF p_operation='APPOINT_PM' THEN
   IF d.project_manager_user_id IS NOT NULL OR EXISTS (SELECT 1 FROM public.project_management_assignments m
    WHERE m.project_id=p_project AND m.ended_at IS NULL
     AND (m.assignment_type IN ('PERMANENT','ACTING') OR m.user_id=p_target)) THEN
    RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Initial PM already appointed or candidate has a dormant slot'; END IF;
   IF NOT public.epms_project_role_allowed(p_target,d.organization_id,'PROJECT_MANAGER','PROJECT_UPDATE')
    OR NOT public.epms_project_role_allowed(p_target,d.organization_id,'PROJECT_MANAGER','PROJECT_READ')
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
    AND ((m.section_id=v_section AND (m.assignment_type IN ('PERMANENT','ACTING') OR m.user_id=p_target))
     OR (m.user_id=p_target AND m.operational_function_code='PROJECT_MANAGEMENT')))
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

