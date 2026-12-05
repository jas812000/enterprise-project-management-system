-- V80 / B5.5: security-event management reconciliation.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_management_revocation_history (
 assignment_id uuid PRIMARY KEY REFERENCES public.project_management_assignments(assignment_id),
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id),
 source_event_id uuid NOT NULL,
 source_kind text NOT NULL CHECK (source_kind IN ('ACCOUNT','ROLE')),
 outcome text NOT NULL CHECK (outcome IN ('ALTERNATE_REMOVED','VACANT','SUCCESSION')),
 reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_project_management_revocation_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_management_revocation_history FOR EACH STATEMENT
 EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_management_revocation_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT INSERT ON public.project_management_revocation_history TO epms_rbac_function_owner;
GRANT SELECT (event_id,actor_user_id,target_user_id,event_type,reason)
 ON public.team_account_lifecycle_events TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_project_security_succession_internal(p_actor uuid,p_project uuid,p_scope text,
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
REVOKE ALL ON FUNCTION public.epms_project_security_succession_internal(uuid,uuid,text,bigint,uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_security_succession_internal(uuid,uuid,text,bigint,uuid,text) OWNER TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_project_reconcile_management_security(p_actor uuid,p_target uuid,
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
    AND NOT is_archived AND (setup_status_code='PENDING_SETUP' OR lifecycle_status_code='PLANNED')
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
     AND (setup_status_code='PENDING_SETUP' OR lifecycle_status_code='PLANNED');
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
     END IF;
    END IF;
   END IF;
  END IF;
  INSERT INTO public.project_management_revocation_history(assignment_id,actor_user_id,source_event_id,source_kind,outcome,reason)
   VALUES(m.assignment_id,p_actor,p_source,p_kind,v_outcome,btrim(p_reason));
 END LOOP;
END $$;

REVOKE ALL ON FUNCTION public.epms_project_reconcile_management_security(uuid,uuid,uuid,text,boolean,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_reconcile_management_security(uuid,uuid,uuid,text,boolean,text) OWNER TO epms_rbac_function_owner;
-- Preserve the existing Team wrapper owner in persistent and disposable databases.
DO $$
DECLARE v_owner name;
BEGIN
 SELECT pg_get_userbyid(proowner) INTO STRICT v_owner FROM pg_proc
 WHERE oid=to_regprocedure('public.epms_team_command_disable_account(uuid,uuid,text,text)') AND prosecdef;
 IF v_owner IN ('epms_app','epms_rbac_runtime','epms_bootstrap_runtime') THEN
  RAISE EXCEPTION 'Unexpected Team lifecycle command owner';
 END IF;
 EXECUTE format('GRANT EXECUTE ON FUNCTION public.epms_project_reconcile_management_security(uuid,uuid,uuid,text,boolean,text) TO %I',v_owner);
END $$;


CREATE OR REPLACE FUNCTION public.epms_team_disable_account(p_actor uuid,p_target uuid,p_type text,p_reason text)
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
 IF v_org IS NULL OR NOT EXISTS (
  SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  JOIN public.security_user_roles x ON x.user_id=u.user_id JOIN public.security_roles sr ON sr.role_id=x.role_id
  WHERE u.user_id=p_actor AND u.organization_id=v_org AND u.is_active AND NOT u.is_archived
  AND a.code='HUMAN' AND sr.code='SYSTEM_ADMIN' AND sr.is_active AND x.revoked_at IS NULL
  AND x.valid_from<=clock_timestamp() AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp())
 ) THEN RAISE EXCEPTION 'Account lifecycle requires current SYSTEM_ADMIN authority' USING ERRCODE='42501'; END IF;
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
   PERFORM public.epms_team_emergency_succession(p_actor,l.team_id,l.team_leadership_assignment_id,p_type,p_reason);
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
   WHERE team_membership_id=m.team_membership_id AND revoked_at IS NULL;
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
 v_priv:=CASE WHEN v_role IN ('SYSTEM_ADMIN','AUDITOR','ORG_ADMIN')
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
   AND ((d.created_by_user_id=p_actor AND d.project_manager_user_id IS NULL
   AND NOT EXISTS (SELECT 1 FROM public.project_management_assignments prior
    WHERE prior.project_id=d.project_id AND prior.assignment_type IN ('PERMANENT','ACTING')))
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

CREATE OR REPLACE FUNCTION public.epms_project_criteria(p_actor uuid,p_operation text,p_project uuid,p_version bigint,
 p_criterion uuid,p_title text,p_measurement text,p_evidence text)
RETURNS TABLE(project_id uuid,version bigint,items text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_row public.projects%ROWTYPE; v_permission text; v_snapshot jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('READ','SAVE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid criteria operation';
 END IF;
 v_permission:=CASE WHEN p_operation='READ' THEN 'PROJECT_READ' ELSE 'PROJECT_UPDATE' END;
 SELECT d.* INTO v_row FROM public.projects d
 WHERE d.project_id=p_project AND d.setup_status_code='PENDING_SETUP' AND NOT d.is_archived
 AND ((d.created_by_user_id=p_actor AND d.project_manager_user_id IS NULL
   AND NOT EXISTS (SELECT 1 FROM public.project_management_assignments prior
    WHERE prior.project_id=d.project_id AND prior.assignment_type IN ('PERMANENT','ACTING'))
       AND public.epms_project_role_allowed(p_actor,d.organization_id,'PROJECT_MANAGER',v_permission))
    OR public.epms_project_effective_pm(p_actor,d.project_id,v_permission)
    OR (p_operation='READ' AND (public.epms_project_delivery_verifier(p_actor,d.project_id)
     OR (public.epms_project_recipient_eligible(p_actor,d.project_id) AND p_actor=(
      SELECT r.recipient_user_id FROM public.project_acceptance_recipient_history r WHERE r.project_id=d.project_id
      ORDER BY r.project_version DESC LIMIT 1))))) FOR UPDATE OF d;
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
    evidence_requirement=btrim(p_evidence),revision=s.revision+CASE WHEN ROW(s.title,s.measurement,s.evidence_requirement)
    IS DISTINCT FROM ROW(btrim(p_title),btrim(p_measurement),btrim(p_evidence)) THEN 1 ELSE 0 END
   WHERE s.criterion_id=p_criterion AND s.project_id=p_project;
   IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance criterion'; END IF;
  END IF;
  UPDATE public.projects d SET version=d.version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
   WHERE d.project_id=p_project RETURNING d.* INTO v_row;
  INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,'SAVE',v_row.version,to_jsonb(v_row));
 END IF;
 v_snapshot:=public.epms_project_acceptance_snapshot(p_project,v_row.version);
 IF p_operation='SAVE' THEN
  INSERT INTO public.project_acceptance_criteria_history(organization_id,project_id,actor_user_id,project_version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,v_row.version,v_snapshot->'items');
 END IF;
 RETURN QUERY SELECT p_project,v_row.version,v_snapshot::text;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_schedule(p_actor uuid,p_operation text,p_project uuid,p_version bigint,
 p_item uuid,p_kind text,p_title text,p_description text,p_due date,p_completed boolean)
RETURNS TABLE(project_id uuid,version bigint,items text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_row public.projects%ROWTYPE; v_permission text; v_items jsonb;
 v_removed public.project_schedule_items%ROWTYPE; v_snapshot jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('READ','SAVE','REMOVE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid schedule operation';
 END IF;
 v_permission:=CASE WHEN p_operation='READ' THEN 'PROJECT_READ' ELSE 'PROJECT_UPDATE' END;
 SELECT d.* INTO v_row FROM public.projects d
 WHERE d.project_id=p_project AND NOT d.is_archived
 AND ((d.setup_status_code='PENDING_SETUP' AND d.created_by_user_id=p_actor AND d.project_manager_user_id IS NULL
   AND NOT EXISTS (SELECT 1 FROM public.project_management_assignments prior
    WHERE prior.project_id=d.project_id AND prior.assignment_type IN ('PERMANENT','ACTING'))
       AND public.epms_project_role_allowed(p_actor,d.organization_id,'PROJECT_MANAGER',v_permission))
    OR public.epms_project_effective_pm(p_actor,d.project_id,v_permission))
 FOR UPDATE OF d;
 IF NOT FOUND THEN
  PERFORM public.epms_project_record_denial(p_actor,'SCHEDULE_'||p_operation); RETURN NEXT; RETURN;
 END IF;
 IF p_operation<>'READ' THEN
  IF NOT public.epms_project_schedule_mutable(v_row.setup_status_code,v_row.lifecycle_status_code) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Schedule mutation unavailable in current lifecycle';
  END IF;
  IF p_version IS NULL OR p_version<>v_row.version THEN
   RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale schedule version';
  END IF;
 END IF;
 IF p_operation='SAVE' THEN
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
    due_date=p_due,completed=p_completed WHERE s.item_id=p_item AND s.project_id=p_project AND s.kind=p_kind AND s.removed_at IS NULL;
   IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid schedule item'; END IF;
  END IF;
 ELSIF p_operation='REMOVE' THEN
  IF p_item IS NULL OR p_description IS NULL OR length(btrim(p_description)) NOT BETWEEN 1 AND 500
   OR p_kind IS NOT NULL OR p_title IS NOT NULL OR p_due IS NOT NULL OR p_completed IS NOT NULL THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid schedule item removal';
  END IF;
  UPDATE public.project_schedule_items s SET removed_at=clock_timestamp(),removed_by_user_id=p_actor,
   removal_reason=btrim(p_description)
   WHERE s.item_id=p_item AND s.project_id=p_project AND s.removed_at IS NULL RETURNING s.* INTO v_removed;
  IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid schedule item'; END IF;
 END IF;
 IF p_operation<>'READ' THEN
  UPDATE public.projects d SET version=d.version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
   WHERE d.project_id=p_project RETURNING d.* INTO v_row;
  IF v_row.setup_status_code='PENDING_SETUP' THEN
   INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
    VALUES(v_row.organization_id,p_project,p_actor,'SAVE',v_row.version,to_jsonb(v_row));
  END IF;
 END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('itemId',s.item_id,'kind',s.kind,'title',s.title,
 'description',s.description,'dueDate',s.due_date,'completed',s.completed) ORDER BY s.item_id),'[]'::jsonb) INTO v_items
 FROM public.project_schedule_items s WHERE s.project_id=p_project AND s.removed_at IS NULL;
 IF p_operation<>'READ' THEN
  v_snapshot:=jsonb_build_object('startDate',v_row.start_date,'endDate',v_row.end_date,'items',v_items);
  IF p_operation='REMOVE' THEN
   v_snapshot:=v_snapshot||jsonb_build_object('removedItem',to_jsonb(v_removed));
  END IF;
  INSERT INTO public.project_schedule_history(organization_id,project_id,actor_user_id,version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,v_row.version,v_snapshot);
 END IF;
 RETURN QUERY SELECT p_project,v_row.version,jsonb_build_object('projectId',p_project,'version',v_row.version,
 'startDate',v_row.start_date,'endDate',v_row.end_date,'items',v_items)::text;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_publish(p_actor uuid,p_operation text,p_project uuid,p_version bigint)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_readiness jsonb; v_now timestamptz; v_allowed boolean; v_permission text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('READINESS_READ','FINALIZE') OR p_project IS NULL
  OR (p_operation='READINESS_READ' AND p_version IS NOT NULL)
  OR (p_operation='FINALIZE' AND (p_version IS NULL OR p_version<0)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Project publication request';
 END IF;
 v_permission:=CASE WHEN p_operation='READINESS_READ' THEN 'PROJECT_READ' ELSE 'PROJECT_UPDATE' END;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived FOR UPDATE;
 v_allowed:=public.epms_project_effective_pm(p_actor,p_project,v_permission)
  OR (p_operation='READINESS_READ' AND d.setup_status_code='PENDING_SETUP'
   AND d.project_manager_user_id IS NULL
   AND NOT EXISTS (SELECT 1 FROM public.project_management_assignments prior
    WHERE prior.project_id=d.project_id AND prior.assignment_type IN ('PERMANENT','ACTING')) AND d.created_by_user_id=p_actor
   AND public.epms_project_role_allowed(p_actor,d.organization_id,'PROJECT_MANAGER',v_permission));
 IF d.project_id IS NULL OR NOT coalesce(v_allowed,false) THEN
  PERFORM public.epms_project_record_denial(p_actor,p_operation); RETURN NULL;
 END IF;
 IF p_operation='FINALIZE' AND p_version<>d.version THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version';
 END IF;
 v_readiness:=public.epms_project_readiness_snapshot(p_project);
 IF p_operation='READINESS_READ' THEN RETURN v_readiness::text; END IF;
 IF (v_readiness->>'ready')::boolean IS DISTINCT FROM true THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project setup is not ready';
 END IF;
 v_now:=clock_timestamp();
 INSERT INTO public.project_finalization_history(organization_id,project_id,actor_user_id,
  previous_version,project_version,readiness,occurred_at)
 VALUES(d.organization_id,p_project,p_actor,d.version,d.version+1,v_readiness,v_now);
 UPDATE public.projects SET setup_status_code='FINALIZED',lifecycle_status_code='PLANNED',
  version=version+1,updated_by_user_id=p_actor,updated_at=v_now WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_status_history(organization_id,project_id,previous_status_code,new_status_code,
  changed_by_user_id,changed_at,reason_code,comment)
 VALUES(d.organization_id,p_project,NULL,'PLANNED',p_actor,v_now,'FINALIZED','Protected Project finalization');
 RETURN jsonb_build_object('projectId',p_project,'version',d.version,'setupStatus',d.setup_status_code,
  'lifecycleStatus',d.lifecycle_status_code,'readiness',v_readiness)::text;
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
  AND lifecycle_status_code='PLANNED' AND p_operation IN ('APPOINT_PM','APPOINT_PAD')))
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
