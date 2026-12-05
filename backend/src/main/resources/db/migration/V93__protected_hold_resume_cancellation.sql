-- B6.6: expose protected lifecycle commands and preserve security revocation/recovery after execution begins.
SELECT pg_advisory_xact_lock(1832,12);
CREATE OR REPLACE FUNCTION public.epms_project_security_succession_internal(p_actor uuid,p_project uuid,p_scope text,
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
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code IN
   ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED','ON_HOLD')))
  FOR UPDATE;
 IF d.project_id IS NULL THEN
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
  AND m.user_id<>p_actor AND public.epms_project_alternate_eligible(d.organization_id,p_project,p_scope,m.user_id)
  ORDER BY m.alternate_priority LIMIT 1 FOR UPDATE;
 IF v_alternate.assignment_id IS NULL THEN
  RETURN NULL;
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
   IF public.epms_project_alternate_eligible(m.organization_id,v_project,v_scope,p_target) THEN CONTINUE; END IF;
   v_outcome:='ALTERNATE_REMOVED';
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
    -- Dormant slots cannot remain attached to a vacant appointment.
    FOR g IN SELECT assignment_id,appointed_at FROM public.project_management_assignments a
     WHERE a.ended_at IS NULL AND a.assignment_type='ALTERNATE'
      AND ((v_scope='PM' AND a.project_id=m.project_id) OR (v_scope='PAD' AND a.section_id=m.section_id)) LOOP
     UPDATE public.project_management_assignments SET ended_at=greatest(v_now,g.appointed_at),
      ended_by_user_id=p_actor,end_reason=btrim(p_reason) WHERE assignment_id=g.assignment_id;
     INSERT INTO public.project_management_revocation_history(assignment_id,actor_user_id,source_event_id,source_kind,outcome,reason)
      VALUES(g.assignment_id,p_actor,p_source,p_kind,'ALTERNATE_REMOVED',btrim(p_reason));
    END LOOP;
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

CREATE OR REPLACE FUNCTION public.epms_project_management_alternates(p_actor uuid,p_project uuid,p_scope text,
 p_operation text,p_version bigint,p_incumbent uuid,p_priority integer,p_target uuid,p_slot uuid,p_reason text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_section uuid; v_incumbent uuid; v_slot uuid;
 v_assignment uuid; v_now timestamptz; v_lock_user uuid; v_result text;
 v_audit_message text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN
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
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code IN
   ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED','ON_HOLD')))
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
 EXCEPTION WHEN check_violation THEN
  GET STACKED DIAGNOSTICS v_audit_message=MESSAGE_TEXT;
  IF v_audit_message NOT IN ('Ineligible alternate',
   'Conflicting current management appointments',
   'Project independence conflict') THEN RAISE; END IF;
  PERFORM public.epms_project_record_denial(p_actor,'ALTERNATE_CHANGE');
  RETURN 'B5_CONFLICT';
 END;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_replace_manager(p_actor uuid,p_project uuid,p_version bigint,
 p_target uuid,p_reason text) RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_old public.project_management_assignments%ROWTYPE;
 v_previous_user uuid; v_lock_user uuid; v_replacement uuid; v_now timestamptz;
 v_audit_message text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN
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
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code IN
   ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED','ON_HOLD')))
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
 EXCEPTION WHEN check_violation THEN
  GET STACKED DIAGNOSTICS v_audit_message=MESSAGE_TEXT;
  IF v_audit_message NOT IN ('Ineligible replacement Project Manager',
   'Current Project appointment is not replaceable',
   'Project independence conflict') THEN RAISE; END IF;
  PERFORM public.epms_project_record_denial(p_actor,'REPLACE_PM');
  RETURN -1;
 END;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_replace_pad_manager(p_actor uuid,p_project uuid,p_version bigint,
 p_expected_assignment uuid,p_target uuid,p_reason text) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_old public.project_management_assignments%ROWTYPE;
 v_old_grant public.security_user_roles%ROWTYPE; v_section uuid; v_previous_user uuid;
 v_lock_user uuid; v_role uuid; v_replacement uuid; v_grant uuid; v_now timestamptz;
 v_audit_message text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN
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
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code IN
   ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED','ON_HOLD')))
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
 EXCEPTION WHEN check_violation THEN
  GET STACKED DIAGNOSTICS v_audit_message=MESSAGE_TEXT;
  IF v_audit_message NOT IN ('Ineligible replacement PAD Manager',
   'Current PAD appointment is not replaceable',
   'PAD role provenance conflict',
   'Replacement PAD authority unavailable',
   'Project independence conflict') THEN RAISE; END IF;
  PERFORM public.epms_project_record_denial(p_actor,'REPLACE_PAD');
  RETURN -1;
 END;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_emergency_succession(p_actor uuid,p_project uuid,p_scope text,
 p_version bigint,p_incumbent uuid,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_org uuid; v_section uuid;
 v_old public.project_management_assignments%ROWTYPE; v_alternate public.project_management_assignments%ROWTYPE;
 v_old_grant public.security_user_roles%ROWTYPE; v_role uuid; v_grant uuid; v_acting uuid;
 v_lock_user uuid; v_now timestamptz; v_permissions text[];
 v_audit_message text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN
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
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code IN
   ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED','ON_HOLD')))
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
 EXCEPTION WHEN check_violation THEN
  GET STACKED DIAGNOSTICS v_audit_message=MESSAGE_TEXT;
  IF v_audit_message NOT IN ('Incumbent remains eligible; use planned replacement',
   'No eligible management alternate; vacancy reconciliation required',
   'Self-activation prohibited',
   'Invalid incumbent context',
   'Project management pointer conflict',
   'PAD section unavailable',
   'PAD role provenance conflict',
   'Acting authority unavailable',
   'Project independence conflict') THEN RAISE; END IF;
  PERFORM public.epms_project_record_denial(p_actor,'EMERGENCY_SUCCESSION');
  RETURN 'B5_CONFLICT';
 END;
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
    WHERE m.project_id=p_project AND m.ended_at IS NULL) THEN
    RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Initial PM already appointed'; END IF;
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

CREATE OR REPLACE FUNCTION public.epms_project_change_team(p_actor uuid,p_project uuid,p_operation text,
 p_version bigint,p_previous uuid,p_target uuid,p_reason_code text,p_reason text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; prior public.project_team_participations%ROWTYPE;
 c public.project_team_classifications%ROWTYPE; v_section uuid; v_allowed boolean;
 v_new uuid; v_now timestamptz; v_message text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN
 IF p_operation IS NULL OR p_operation NOT IN ('REMOVE_TEAM','REPLACE_TEAM')
  OR p_version IS NULL OR p_version<0 OR p_previous IS NULL
  OR p_reason_code IS NULL OR p_reason_code NOT IN ('REASSIGNMENT','PROJECT_REQUIREMENTS_CHANGED','OTHER')
  OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
  OR ((p_operation='REPLACE_TEAM') IS DISTINCT FROM (p_target IS NOT NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Project Team change';
 END IF;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code IN
   ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED','ON_HOLD')))
  FOR UPDATE;
 SELECT * INTO prior FROM public.project_team_participations WHERE participation_id=p_previous
  AND project_id=p_project AND organization_id=d.organization_id;
 SELECT section_id INTO v_section FROM public.project_organizational_sections
  WHERE organization_id=d.organization_id AND operational_function_code='PROJECT_ASSURANCE_DELIVERY';
 v_allowed:=CASE WHEN prior.team_function_code='DEVELOPMENT' THEN
  public.epms_project_effective_pm(p_actor,p_project,'PROJECT_DEVELOPMENT_TEAM_ALLOCATE')
  WHEN prior.team_function_code IN ('REVIEW','RETURN_ASSESSMENT','DELIVERY') THEN
  public.epms_project_pad_has_authority(p_actor,v_section,'PROJECT_PAD_TEAM_ALLOCATE') ELSE false END;
 IF d.project_id IS NULL OR NOT coalesce(v_allowed,false) THEN
  PERFORM public.epms_project_record_denial(p_actor,p_operation); RETURN NULL;
 END IF;
 IF p_version<>d.version OR prior.ended_at IS NOT NULL THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project Team context';
 END IF;
 -- Do not remove the last required function from a finalized Project.
 IF d.setup_status_code='FINALIZED' AND p_operation='REMOVE_TEAM' AND NOT EXISTS (
  SELECT 1 FROM public.project_team_participations p JOIN public.project_team_classifications pc
   ON pc.classification_id=p.classification_id AND pc.ended_at IS NULL
  WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.participation_id<>p_previous
   AND p.team_function_code=prior.team_function_code AND public.epms_project_team_eligible(p.team_id,d.organization_id)) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Finalized Project requires replacement Team';
 END IF;
 IF p_operation='REPLACE_TEAM' THEN
  SELECT * INTO c FROM public.project_team_classifications WHERE team_id=p_target
   AND organization_id=d.organization_id AND ended_at IS NULL;
  IF c.classification_id IS NULL OR c.team_function_code<>prior.team_function_code OR p_target=prior.team_id
   OR NOT public.epms_project_team_eligible(p_target,d.organization_id)
   OR NOT public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE')
   OR EXISTS (SELECT 1 FROM public.project_team_participations p WHERE p.project_id=p_project
    AND p.team_id=p_target AND p.ended_at IS NULL) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Ineligible replacement Team';
  END IF;
  IF c.team_function_code='DEVELOPMENT' AND EXISTS (SELECT 1 FROM public.team_memberships m
   WHERE m.team_id=p_target AND m.user_id=d.project_manager_user_id AND m.left_at IS NULL) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project Manager Development Team conflict';
  END IF;
  IF EXISTS (SELECT 1 FROM public.project_team_participations p
   JOIN public.team_memberships om ON om.team_id=p.team_id AND om.left_at IS NULL
   JOIN public.team_memberships nm ON nm.team_id=p_target AND nm.left_at IS NULL AND nm.user_id=om.user_id
   WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.participation_id<>p_previous
    AND ((c.team_function_code='DEVELOPMENT' AND p.team_function_code IN ('REVIEW','RETURN_ASSESSMENT'))
    OR (p.team_function_code='DEVELOPMENT' AND c.team_function_code IN ('REVIEW','RETURN_ASSESSMENT')))) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Independent Team membership conflict';
  END IF;
 END IF;
 v_now:=clock_timestamp();
 UPDATE public.project_team_participations SET ended_at=v_now,ended_by_user_id=p_actor,
  end_reason_code=p_reason_code,end_comment=btrim(p_reason) WHERE participation_id=p_previous;
 IF p_operation='REPLACE_TEAM' THEN
  INSERT INTO public.project_team_participations(organization_id,project_id,team_id,team_function_code,
   classification_id,assigned_by_user_id,assigned_at)
  VALUES(d.organization_id,p_project,p_target,c.team_function_code,c.classification_id,p_actor,v_now)
  RETURNING participation_id INTO v_new;
 END IF;
 -- Existing V70/V72 triggers preserve invalidation of acceptance evidence after loss of continuity.
 UPDATE public.projects SET version=version+1,updated_at=v_now,updated_by_user_id=p_actor
  WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
 VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 INSERT INTO public.project_team_change_history(organization_id,project_id,actor_user_id,operation,
  previous_participation_id,replacement_participation_id,reason_code,reason,project_version,occurred_at)
 VALUES(d.organization_id,p_project,p_actor,p_operation,p_previous,v_new,p_reason_code,btrim(p_reason),d.version,v_now);
 RETURN d.version;
 EXCEPTION WHEN check_violation THEN
  GET STACKED DIAGNOSTICS v_message=MESSAGE_TEXT;
  IF v_message NOT IN ('Finalized Project requires replacement Team','Ineligible replacement Team',
      'Project Manager Development Team conflict','Independent Team membership conflict',
      'Project independence conflict') THEN RAISE; END IF;
  PERFORM public.epms_project_record_denial(p_actor,p_operation);
  RETURN -1;
 END;
END $$;

CREATE FUNCTION public.epms_project_lifecycle(p_actor uuid,p_project uuid,p_operation text,p_version bigint,
 p_reason text,p_comment text) RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_actor IS NULL OR p_project IS NULL OR p_operation IS NULL
  OR p_operation NOT IN ('START','HOLD','RESUME','CANCEL') OR p_version IS NULL OR p_version<0
  OR p_comment IS NULL OR length(btrim(p_comment)) NOT BETWEEN 1 AND 500
  OR (p_operation IN ('START','RESUME') AND p_reason IS NOT NULL)
  OR (p_operation IN ('HOLD','CANCEL') AND (p_reason IS NULL OR length(p_reason)>50)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Project lifecycle command'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project lifecycle requires Read Committed isolation'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived FOR UPDATE;
 IF d.project_id IS NULL OR NOT public.epms_project_lifecycle_authorized(p_actor,p_project,p_operation) THEN
  PERFORM public.epms_project_record_denial(p_actor,'LIFECYCLE_'||p_operation); RETURN NULL; END IF;
 RETURN public.epms_project_write_lifecycle(p_actor,p_project,p_operation,p_version,p_reason,p_comment);
END $$;
ALTER FUNCTION public.epms_project_lifecycle(uuid,uuid,text,bigint,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_lifecycle(uuid,uuid,text,bigint,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_lifecycle(uuid,uuid,text,bigint,text,text) TO epms_rbac_runtime;
CREATE OR REPLACE FUNCTION public.epms_project_read_pad_appointment(p_actor uuid,p_project uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_section uuid; v_old public.project_management_assignments%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code IN
   ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED','ON_HOLD')));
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


-- V31 already locks and verifies the exact Team lifecycle event before a Team status change.
-- Observe only its verified ACTIVE -> INACTIVE transitions; serialize via the same shared lock.
GRANT SELECT ON public.team_lifecycle_events TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_project_team_loss_hold() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE e public.team_lifecycle_events%ROWTYPE; d public.projects%ROWTYPE;
BEGIN
 IF OLD.lifecycle_status<>'ACTIVE' OR NEW.lifecycle_status<>'INACTIVE' THEN RETURN NEW; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT * INTO e FROM public.team_lifecycle_events WHERE team_id=NEW.team_id
  AND organization_id=NEW.organization_id AND from_status=OLD.lifecycle_status AND to_status=NEW.lifecycle_status
  AND resulting_version=NEW.version AND actor_user_id=NEW.updated_by_user_id;
 IF e.event_id IS NULL THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Unverified Team lifecycle event'; END IF;
 FOR d IN SELECT p.* FROM public.projects p WHERE p.organization_id=NEW.organization_id
  AND p.setup_status_code='FINALIZED' AND p.lifecycle_status_code='IN_PROGRESS' AND NOT p.is_archived
  AND EXISTS (SELECT 1 FROM public.project_team_participations t WHERE t.project_id=p.project_id
   AND t.team_id=NEW.team_id AND t.team_function_code='DEVELOPMENT' AND t.ended_at IS NULL)
  ORDER BY p.project_id FOR UPDATE OF p LOOP
  IF NOT public.epms_project_execution_ready(d.project_id) THEN
   PERFORM public.epms_project_write_lifecycle(e.actor_user_id,d.project_id,'TEAM_HOLD',d.version,
    'RESOURCE_UNAVAILABLE',e.reason);
  END IF;
 END LOOP;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_team_loss_hold() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_team_loss_hold() FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_project_team_loss_hold AFTER UPDATE OF lifecycle_status ON public.teams
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_team_loss_hold();
