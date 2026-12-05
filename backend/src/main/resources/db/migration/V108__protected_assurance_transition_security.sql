-- Final-review and Returned transitions, stage-specific gates, immutable history and reconciliation.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE','CRITERIA_READ','CRITERIA_SAVE','APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM',
 'RECIPIENT_DESIGNATE','CRITERIA_AGREEMENT','CRITERIA_VERIFICATION','SCHEDULE_REMOVE','READINESS_READ','FINALIZE',
 'EXTERNAL_EVIDENCE_RECORD','EXTERNAL_EVIDENCE_READ','EXTERNAL_EVIDENCE_REVIEW','EXTERNAL_EVIDENCE_SUPERSEDE',
 'FINALIZED_PROJECT_READ','REPLACE_PM','PAD_APPOINTMENT_READ','REPLACE_PAD','ALTERNATE_READ','ALTERNATE_CHANGE','EMERGENCY_SUCCESSION','REMOVE_TEAM','REPLACE_TEAM','TEAM_JOIN_PROJECT_CONFLICT','LIFECYCLE_START','LIFECYCLE_HOLD','LIFECYCLE_RESUME','LIFECYCLE_CANCEL',
 'INTERIM_REQUEST','INTERIM_ASSIGN','INTERIM_COMPLETE','INTERIM_READ',
 'INTERIM_FOLLOWUP_READ',
 'INTERIM_FOLLOWUP_CLARIFY',
 'INTERIM_FOLLOWUP_RESPOND',
 'INTERIM_FOLLOWUP_REVISE',
 'INTERIM_FOLLOWUP_PROPOSE_AMENDMENT',
 'INTERIM_FOLLOWUP_APPROVE_AMENDMENT',
 'INTERIM_FOLLOWUP_REJECT_AMENDMENT',
 'INTERIM_FOLLOWUP_ESCALATE',
 'INTERIM_FOLLOWUP_ACKNOWLEDGE_ESCALATION',
 'LIFECYCLE_REQUEST_READ',
 'LIFECYCLE_REQUEST_REQUEST',
 'LIFECYCLE_REQUEST_APPROVE',
 'LIFECYCLE_REQUEST_REJECT',
 'OPERATIONAL_BLOCKER_READ',
 'OPERATIONAL_BLOCKER_REPORT',
 'OPERATIONAL_BLOCKER_BEGIN_RESOLUTION',
 'OPERATIONAL_BLOCKER_SUBMIT_EVIDENCE',
 'OPERATIONAL_BLOCKER_VERIFY',
 'OPERATIONAL_BLOCKER_REJECT_EVIDENCE',
 'OPERATIONAL_BLOCKER_REASSIGN',
 'FINAL_REVIEW_READ',
 'FINAL_REVIEW_REQUEST',
 'FINAL_REVIEW_ASSIGN',
 'FINAL_REVIEW_FINDINGS',
 'FINAL_REVIEW_APPROVE',
 'FINAL_REVIEW_RETURN',
 'RETURNED_READ',
 'RETURNED_ASSIGN',
 'RETURNED_DEFICIENCY',
 'RETURNED_SUBMIT',
 'RETURNED_VERIFY',
 'RETURNED_REJECT',
 'RETURNED_RESTART'));
ALTER TABLE public.project_status_history DROP CONSTRAINT ck_project_operational_status_history;
ALTER TABLE public.project_status_history ADD CONSTRAINT ck_project_operational_status_history CHECK (
 (previous_status_code IS NULL AND previous_version IS NULL AND project_version IS NULL
  AND operation_code IS NULL AND saved_resume_status_code IS NULL)
 OR (previous_status_code IS NOT NULL AND previous_version IS NOT NULL AND previous_version>=0
  AND project_version IS NOT NULL AND project_version=previous_version+1
  AND operation_code IS NOT NULL AND operation_code IN ('START','HOLD','RESUME','CANCEL','SECURITY_HOLD','TEAM_HOLD','STAGE_HOLD','FINAL_REVIEW_ENTER','FINAL_REVIEW_RETURN','RETURNED_RESTART')
  AND (changed_by_user_id IS NOT NULL OR operation_code IN ('SECURITY_HOLD','TEAM_HOLD','STAGE_HOLD'))
  AND reason_code IS NOT NULL AND comment IS NOT NULL AND length(btrim(comment)) BETWEEN 1 AND 500));
CREATE FUNCTION public.epms_project_stage_ready(p_project uuid,p_stage text) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT coalesce(CASE p_stage WHEN 'PLANNED' THEN public.epms_project_execution_ready(p_project)
 WHEN 'IN_PROGRESS' THEN public.epms_project_execution_ready(p_project)
 WHEN 'IN_REVIEW' THEN EXISTS(SELECT 1 FROM public.projects d WHERE d.project_id=p_project
  AND public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE'))
  AND public.epms_project_stage_pad_ready(p_project,'REVIEW')
  AND public.epms_project_final_review_assignment(p_project,public.epms_project_current_final_review(p_project)) IS NOT NULL
  AND public.epms_project_stage_team_ready(p_project,
   public.epms_project_final_review_assignment(p_project,public.epms_project_current_final_review(p_project)),'REVIEW')
 WHEN 'RETURNED' THEN public.epms_project_execution_ready(p_project)
  AND public.epms_project_stage_pad_ready(p_project,'RETURN_ASSESSMENT')
  AND EXISTS(SELECT 1 FROM public.project_final_review_history WHERE project_id=p_project
    AND review_id=public.epms_project_current_final_review(p_project) AND operation_code='RETURN')
  AND public.epms_project_stage_team_ready(p_project,
   public.epms_project_returned_assignment(p_project,public.epms_project_current_final_review(p_project)),'RETURN_ASSESSMENT')
 ELSE false END,false)
$$;
ALTER FUNCTION public.epms_project_stage_ready(uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_stage_ready(uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE OR REPLACE FUNCTION public.epms_project_lifecycle_authorized(p_actor uuid,p_project uuid,p_operation text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
  AND d.setup_status_code='FINALIZED' AND CASE p_operation
  WHEN 'CANCEL' THEN public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ')
  WHEN 'SECURITY_HOLD' THEN d.project_manager_user_id IS NULL
  WHEN 'TEAM_HOLD' THEN d.lifecycle_status_code='IN_PROGRESS' AND CASE WHEN p_actor IS NULL
   THEN NOT public.epms_project_has_eligible_development(p_project)
   ELSE NOT public.epms_project_execution_ready(p_project) END
  WHEN 'STAGE_HOLD' THEN p_actor IS NULL AND d.lifecycle_status_code IN ('IN_REVIEW','RETURNED')
   AND NOT public.epms_project_stage_ready(p_project,d.lifecycle_status_code)
  WHEN 'FINAL_REVIEW_ENTER' THEN public.epms_project_stage_pad(p_actor,p_project,'REVIEW')
  WHEN 'FINAL_REVIEW_RETURN' THEN public.epms_project_stage_lead(p_actor,p_project,
   public.epms_project_final_review_assignment(p_project,public.epms_project_current_final_review(p_project)),'REVIEW')
  WHEN 'RETURNED_RESTART' THEN public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
  WHEN 'START'  THEN public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
  WHEN 'HOLD' THEN (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
   OR public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ'))
  WHEN 'RESUME' THEN (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
   OR public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ'))
  ELSE false END)
$$;
CREATE FUNCTION public.epms_project_stage_transition_evidence(p_project uuid,p_actor uuid,p_operation text,p_comment text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT CASE WHEN p_operation IN ('FINAL_REVIEW_ENTER','FINAL_REVIEW_RETURN') THEN EXISTS(
  SELECT 1 FROM public.projects d JOIN public.project_final_review_history h ON h.project_id=d.project_id
   AND h.organization_id=d.organization_id AND h.project_version=d.version+1
  WHERE d.project_id=p_project AND h.review_id=public.epms_project_current_final_review(p_project)
   AND h.actor_user_id=p_actor AND h.reason=btrim(p_comment)
   AND h.operation_code=CASE p_operation WHEN 'FINAL_REVIEW_ENTER' THEN 'ASSIGN' ELSE 'RETURN' END)
 WHEN p_operation='RETURNED_RESTART' THEN EXISTS(
  SELECT 1 FROM public.projects d JOIN public.project_returned_history h ON h.project_id=d.project_id
   AND h.organization_id=d.organization_id AND h.project_version=d.version+1
  WHERE d.project_id=p_project AND h.review_id=public.epms_project_current_final_review(p_project)
   AND h.actor_user_id=p_actor AND h.reason=btrim(p_comment) AND h.operation_code='RESTART')
 ELSE false END
$$;
ALTER FUNCTION public.epms_project_stage_transition_evidence(uuid,uuid,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_stage_transition_evidence(uuid,uuid,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE OR REPLACE FUNCTION public.epms_project_operational_event_valid(p_project uuid,p_actor uuid,p_operation text,
 p_source text,p_target text,p_resume text,p_reason text,p_comment text) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT COALESCE(public.epms_project_lifecycle_authorized(p_actor,p_project,p_operation)
  AND length(btrim(p_comment)) BETWEEN 1 AND 500 AND
  public.epms_project_transition_allowed(p_source,p_target,p_resume) AND CASE p_operation
  WHEN 'START' THEN p_source='PLANNED' AND p_target='IN_PROGRESS' AND p_reason='STARTED'
   AND public.epms_project_execution_ready(p_project)
   AND public.epms_project_manual_blockers_clear(p_project,'PLANNED')
   AND public.epms_project_manual_blockers_clear(p_project,'IN_PROGRESS')
  WHEN 'HOLD' THEN p_source<>'ON_HOLD' AND p_target='ON_HOLD' AND EXISTS (
   SELECT 1 FROM public.project_hold_reasons WHERE code=p_reason AND is_active)
  WHEN 'SECURITY_HOLD' THEN p_source<>'ON_HOLD' AND p_target='ON_HOLD' AND p_reason='SECURITY_RESTRICTION'
  WHEN 'TEAM_HOLD' THEN p_source='IN_PROGRESS' AND p_target='ON_HOLD' AND p_reason='RESOURCE_UNAVAILABLE'
  WHEN 'STAGE_HOLD' THEN p_source IN ('IN_REVIEW','RETURNED') AND p_target='ON_HOLD' AND p_reason='RESOURCE_UNAVAILABLE'
  WHEN 'FINAL_REVIEW_ENTER' THEN p_source='IN_PROGRESS' AND p_target='IN_REVIEW' AND p_reason=p_operation
   AND public.epms_project_execution_ready(p_project) AND public.epms_project_stage_ready(p_project,'IN_REVIEW')
   AND public.epms_project_manual_blockers_clear(p_project,'IN_PROGRESS')
   AND public.epms_project_manual_blockers_clear(p_project,'IN_REVIEW')
   AND public.epms_project_stage_transition_evidence(p_project,p_actor,p_operation,p_comment)
  WHEN 'FINAL_REVIEW_RETURN' THEN p_source='IN_REVIEW' AND p_target='RETURNED' AND p_reason=p_operation
   AND public.epms_project_stage_ready(p_project,'IN_REVIEW')
   AND public.epms_project_stage_pad_ready(p_project,'RETURN_ASSESSMENT')
   AND public.epms_project_stage_team_ready(p_project,NULL,'RETURN_ASSESSMENT')
   AND public.epms_project_manual_blockers_clear(p_project,'IN_REVIEW')
   AND public.epms_project_stage_transition_evidence(p_project,p_actor,p_operation,p_comment)
  WHEN 'RETURNED_RESTART' THEN p_source='RETURNED' AND p_target='IN_PROGRESS' AND p_reason=p_operation
   AND public.epms_project_stage_ready(p_project,'RETURNED')
   AND public.epms_project_returned_corrections_verified(p_project,public.epms_project_current_final_review(p_project))
   AND public.epms_project_manual_blockers_clear(p_project,'RETURNED')
   AND public.epms_project_manual_blockers_clear(p_project,'IN_PROGRESS')
   AND public.epms_project_stage_transition_evidence(p_project,p_actor,p_operation,p_comment)
  WHEN 'RESUME'  THEN p_source='ON_HOLD' AND p_target=p_resume AND p_reason='RESUMED'
   AND public.epms_project_stage_ready(p_project,p_resume)
   AND (p_resume<>'RETURNED' OR public.epms_project_returned_assignment(p_project,
     public.epms_project_current_final_review(p_project)) IS NOT NULL)
   AND public.epms_project_manual_blockers_clear(p_project,p_resume)
  WHEN 'CANCEL' THEN p_target='CANCELLED' AND EXISTS (
   SELECT 1 FROM public.project_cancellation_reasons WHERE code=p_reason AND is_active)
  ELSE false END,false)
$$;
CREATE OR REPLACE FUNCTION public.epms_project_write_lifecycle(p_actor uuid,p_project uuid,p_operation text,
 p_version bigint,p_reason text,p_comment text) RETURNS bigint
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_target text; v_reason text; v_now timestamptz;
BEGIN
 IF p_actor IS NULL AND p_operation NOT IN ('SECURITY_HOLD','TEAM_HOLD','STAGE_HOLD') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='System lifecycle operation unavailable'; END IF;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived FOR UPDATE;
 IF d.project_id IS NULL OR p_version IS DISTINCT FROM d.version THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 v_target:=CASE p_operation WHEN 'START' THEN 'IN_PROGRESS' WHEN 'HOLD' THEN 'ON_HOLD'
  WHEN 'SECURITY_HOLD' THEN 'ON_HOLD' WHEN 'TEAM_HOLD' THEN 'ON_HOLD' WHEN 'STAGE_HOLD' THEN 'ON_HOLD'
  WHEN 'FINAL_REVIEW_ENTER' THEN 'IN_REVIEW' WHEN 'FINAL_REVIEW_RETURN' THEN 'RETURNED'
  WHEN 'RETURNED_RESTART' THEN 'IN_PROGRESS' WHEN 'RESUME' THEN d.resume_status_code WHEN 'CANCEL' THEN 'CANCELLED' END;
 v_reason:=CASE p_operation WHEN 'START' THEN 'STARTED' WHEN 'RESUME' THEN 'RESUMED' ELSE p_reason END;
 IF NOT public.epms_project_operational_event_valid(p_project,p_actor,p_operation,d.lifecycle_status_code,
  v_target,d.resume_status_code,v_reason,p_comment) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project lifecycle operation blocked'; END IF;
 v_now:=clock_timestamp();
 INSERT INTO public.project_status_history(organization_id,project_id,previous_status_code,new_status_code,
  changed_by_user_id,changed_at,reason_code,comment,previous_version,project_version,operation_code,
  saved_resume_status_code)
 VALUES(d.organization_id,p_project,d.lifecycle_status_code,v_target,p_actor,v_now,v_reason,btrim(p_comment),
  d.version,d.version+1,p_operation,CASE WHEN v_target='ON_HOLD' THEN d.lifecycle_status_code
   ELSE d.resume_status_code END);
 UPDATE public.projects SET lifecycle_status_code=v_target,
  resume_status_code=CASE WHEN v_target='ON_HOLD' THEN d.lifecycle_status_code ELSE NULL END,
  cancelled_at=CASE WHEN v_target='CANCELLED' THEN v_now ELSE NULL END,
  cancelled_by_user_id=CASE WHEN v_target='CANCELLED' THEN p_actor ELSE NULL END,
  cancellation_reason_code=CASE WHEN v_target='CANCELLED' THEN v_reason ELSE NULL END,
  cancellation_comment=CASE WHEN v_target='CANCELLED' THEN btrim(p_comment) ELSE NULL END,
  version=version+1,updated_by_user_id=p_actor,updated_at=v_now WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
 VALUES(d.organization_id,d.project_id,p_actor,'SAVE',d.version,to_jsonb(d));
 RETURN d.version;
END $$;
CREATE OR REPLACE FUNCTION public.epms_project_record_eligibility_blocker() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF NEW.operation_code IN ('SECURITY_HOLD','TEAM_HOLD','STAGE_HOLD') THEN
  INSERT INTO public.project_eligibility_blocker_history(organization_id,project_id,actor_user_id,
   project_version,blocker_code,operation_code,reason)
  VALUES(NEW.organization_id,NEW.project_id,NEW.changed_by_user_id,NEW.project_version,
   CASE WHEN NEW.operation_code='SECURITY_HOLD' THEN 'MANAGEMENT_VACANCY' ELSE 'EXECUTION_ELIGIBILITY' END,
   'OPEN',NEW.comment);
 ELSIF NEW.operation_code='RESUME' THEN
  IF NOT public.epms_project_stage_ready(NEW.project_id,NEW.new_status_code) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Unresolved execution eligibility blocker';
  END IF;
  INSERT INTO public.project_eligibility_blocker_history(organization_id,project_id,actor_user_id,
   project_version,blocker_code,operation_code,reason)
  SELECT NEW.organization_id,NEW.project_id,NEW.changed_by_user_id,NEW.project_version,
   latest.blocker_code,'RESOLVED',NEW.comment FROM (
    SELECT DISTINCT ON (h.blocker_code) h.blocker_code,h.operation_code
    FROM public.project_eligibility_blocker_history h WHERE h.project_id=NEW.project_id
    ORDER BY h.blocker_code,h.project_version DESC) latest WHERE latest.operation_code='OPEN';
 END IF;
 RETURN NEW;
END $$;
INSERT INTO public.project_notification_event_types(code,description,category) VALUES
 ('FINAL_REVIEW_RECORDED','Final review event recorded','ASSURANCE'),
 ('RETURNED_CORRECTION_RECORDED','Returned correction event recorded','ASSURANCE'),
 ('PROJECT_EXECUTION_RESTARTED','Verified Returned corrections restart execution','LIFECYCLE');
CREATE FUNCTION public.epms_project_record_final_workflow() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_code text;
BEGIN
 v_code:=CASE WHEN TG_TABLE_NAME='project_final_review_history' THEN
   CASE WHEN NEW.operation_code='REQUEST' THEN 'FINAL_REVIEW_REQUESTED' ELSE 'FINAL_REVIEW_RECORDED' END
  ELSE 'RETURNED_CORRECTION_RECORDED' END;
 INSERT INTO public.project_lifecycle_notification_events(organization_id,project_id,actor_user_id,project_version,event_code,severity)
 VALUES(NEW.organization_id,NEW.project_id,NEW.actor_user_id,NEW.project_version,v_code,'NORMAL');
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_record_final_workflow() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_record_final_workflow() FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_final_review_event AFTER INSERT ON public.project_final_review_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_record_final_workflow();
CREATE TRIGGER trg_returned_event AFTER INSERT ON public.project_returned_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_record_final_workflow();
CREATE OR REPLACE FUNCTION public.epms_project_record_lifecycle_notification() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_code text; v_severity text:='NORMAL';
BEGIN
 v_code:=CASE NEW.operation_code WHEN 'START' THEN 'PROJECT_STARTED' WHEN 'HOLD' THEN 'PROJECT_HELD'
  WHEN 'SECURITY_HOLD' THEN 'PROJECT_HELD' WHEN 'STAGE_HOLD' THEN 'PROJECT_HELD'
  WHEN 'FINAL_REVIEW_RETURN' THEN 'PROJECT_RETURNED' WHEN 'RETURNED_RESTART' THEN 'PROJECT_EXECUTION_RESTARTED' WHEN 'TEAM_HOLD' THEN 'PROJECT_HELD'
  WHEN 'RESUME' THEN 'PROJECT_RESUMED' WHEN 'CANCEL' THEN 'PROJECT_CANCELLED' END;
 IF v_code IS NULL THEN RETURN NEW; END IF;
 IF NEW.operation_code IN ('SECURITY_HOLD','TEAM_HOLD','STAGE_HOLD') THEN v_severity:='CRITICAL'; END IF;
 INSERT INTO public.project_lifecycle_notification_events(organization_id,project_id,actor_user_id,
  project_version,event_code,severity)
 VALUES(NEW.organization_id,NEW.project_id,NEW.changed_by_user_id,NEW.project_version,v_code,v_severity);
 RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.epms_project_reconcile_expired_pm() RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE m record; d public.projects%ROWTYPE; a public.project_management_assignments%ROWTYPE;
 v_acting uuid; v_now timestamptz; v_user uuid; v_reason text:='Project Manager role expired';
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 FOR m IN SELECT x.assignment_id,x.project_id,x.user_id,x.organization_id,e.assignment_id AS expiration_id
  FROM public.project_management_assignments x
  JOIN public.projects p ON p.project_id=x.project_id AND p.organization_id=x.organization_id
  JOIN public.project_temporal_role_expiration_events e ON e.user_id=x.user_id AND e.organization_id=x.organization_id
  JOIN public.security_user_roles r ON r.assignment_id=e.assignment_id AND r.user_id=x.user_id
  WHERE x.ended_at IS NULL AND x.assignment_type IN ('PERMANENT','ACTING') AND x.appointed_at<=clock_timestamp()
   AND e.role_code='PROJECT_MANAGER' AND r.revoked_at IS NULL AND r.valid_until<=clock_timestamp()
   AND p.project_manager_user_id=x.user_id AND NOT p.is_archived
   AND (p.setup_status_code='PENDING_SETUP' OR p.lifecycle_status_code IN ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','ON_HOLD'))
   AND NOT public.epms_project_role_allowed(x.user_id,x.organization_id,'PROJECT_MANAGER','PROJECT_UPDATE')
  ORDER BY x.project_id LOOP
  -- Same global -> sorted credential -> Project lock order as V93.
  FOR v_user IN SELECT DISTINCT q.user_id FROM public.project_management_assignments q
   WHERE q.project_id=m.project_id AND q.ended_at IS NULL ORDER BY q.user_id LOOP
   PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text,82302026));
  END LOOP;
  SELECT * INTO d FROM public.projects WHERE project_id=m.project_id FOR UPDATE;
  IF d.project_manager_user_id IS DISTINCT FROM m.user_id OR NOT EXISTS (
    SELECT 1 FROM public.project_management_assignments q WHERE q.assignment_id=m.assignment_id AND q.ended_at IS NULL)
   OR public.epms_project_role_allowed(m.user_id,m.organization_id,'PROJECT_MANAGER','PROJECT_UPDATE') THEN CONTINUE; END IF;
  v_acting:=NULL;
  SELECT * INTO a FROM public.project_management_assignments q WHERE q.project_id=d.project_id
   AND q.organization_id=d.organization_id AND q.ended_at IS NULL AND q.assignment_type='ALTERNATE'
   AND q.appointed_at<=clock_timestamp() AND q.user_id<>m.user_id
   AND public.epms_project_alternate_eligible(d.organization_id,d.project_id,'PM',q.user_id)
   ORDER BY q.alternate_priority LIMIT 1 FOR UPDATE;
  v_now:=clock_timestamp();
  UPDATE public.project_management_assignments SET ended_at=v_now,closure_expiration_id=m.expiration_id,
   end_reason=v_reason WHERE assignment_id=m.assignment_id;
  IF a.assignment_id IS NOT NULL THEN
   UPDATE public.project_management_assignments SET ended_at=v_now,closure_expiration_id=m.expiration_id,
    end_reason='Activated after incumbent expiration' WHERE assignment_id=a.assignment_id;
   INSERT INTO public.project_management_assignments(organization_id,project_id,operational_function_code,
    user_id,assignment_type,appointment_expiration_id,appointed_at)
   VALUES(d.organization_id,d.project_id,'PROJECT_MANAGEMENT',a.user_id,'ACTING',m.expiration_id,v_now)
   RETURNING assignment_id INTO v_acting;
  END IF;
  UPDATE public.projects SET project_manager_user_id=a.user_id,version=version+1,updated_by_user_id=NULL,
   updated_at=v_now WHERE project_id=d.project_id RETURNING * INTO d;
  IF v_acting IS NOT NULL THEN
   IF EXISTS (SELECT 1 FROM unnest(ARRAY['PROJECT_READ','PROJECT_UPDATE','PROJECT_DEVELOPMENT_TEAM_ALLOCATE']) p(code)
    WHERE NOT public.epms_project_effective_pm(a.user_id,d.project_id,p.code)) THEN
    RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Temporal successor authority unavailable'; END IF;
   INSERT INTO public.project_management_succession_history(organization_id,context_project_id,actor_user_id,scope,
    incumbent_assignment_id,alternate_assignment_id,acting_assignment_id,alternate_priority,reason,project_version,occurred_at)
   VALUES(d.organization_id,d.project_id,NULL,'PM',m.assignment_id,a.assignment_id,v_acting,a.alternate_priority,
    v_reason,d.version,v_now);
  END IF;
  INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
   VALUES(d.organization_id,d.project_id,NULL,'SAVE',d.version,to_jsonb(d));
  INSERT INTO public.project_temporal_management_actions(organization_id,project_id,expiration_id,
   incumbent_assignment_id,acting_assignment_id,outcome,project_version)
  VALUES(d.organization_id,d.project_id,m.expiration_id,m.assignment_id,v_acting,
   CASE WHEN v_acting IS NULL THEN 'VACANT' ELSE 'SUCCESSION' END,d.version);
  IF v_acting IS NULL AND d.setup_status_code='FINALIZED' AND d.lifecycle_status_code IN ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED') THEN
   PERFORM public.epms_project_write_lifecycle(NULL,d.project_id,'SECURITY_HOLD',d.version,
    'SECURITY_RESTRICTION',v_reason);
  END IF;
 END LOOP;
END $$;
CREATE FUNCTION public.epms_project_reconcile_assurance_stages(p_org uuid) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 FOR d IN SELECT q.* FROM public.projects q WHERE q.setup_status_code='FINALIZED' AND NOT q.is_archived
  AND (p_org IS NULL OR q.organization_id=p_org) AND q.lifecycle_status_code IN ('IN_REVIEW','RETURNED')
  AND NOT public.epms_project_stage_ready(q.project_id,q.lifecycle_status_code)
  ORDER BY q.project_id FOR UPDATE OF q LOOP
  IF NOT public.epms_project_stage_ready(d.project_id,d.lifecycle_status_code) THEN
   PERFORM public.epms_project_write_lifecycle(NULL,d.project_id,'STAGE_HOLD',d.version,'RESOURCE_UNAVAILABLE',
    'System reconciliation: mandatory '||d.lifecycle_status_code||' eligibility lost');
  END IF;
 END LOOP;
END $$;
ALTER FUNCTION public.epms_project_reconcile_assurance_stages(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_reconcile_assurance_stages(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE OR REPLACE FUNCTION public.epms_project_system_observe_expirations() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE o uuid; v_count integer;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='System eligibility requires Read Committed isolation'; END IF;
 v_count:=public.epms_project_observe_expirations_internal();
 PERFORM public.epms_project_reconcile_expired_pm();
 PERFORM public.epms_project_reconcile_system_development();
 PERFORM public.epms_project_reconcile_assurance_stages(NULL);
 FOR o IN SELECT organization_id FROM public.organizations ORDER BY organization_id LOOP
  PERFORM public.epms_team_record_alternate_coverage(o,NULL,'TEMPORAL_SWEEP',NULL);
  PERFORM public.epms_project_record_execution_eligibility(o,NULL,'TEMPORAL_SWEEP',NULL);
 END LOOP;
 RETURN v_count;
END $$;
CREATE OR REPLACE FUNCTION public.epms_project_alternate_eligibility_changed() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_source uuid;
BEGIN
 IF TG_TABLE_NAME='security_user_roles' THEN
  SELECT organization_id INTO v_org FROM public.users WHERE user_id=NEW.user_id;
  v_source:=NEW.assignment_id;
 ELSE
  v_org:=NEW.organization_id;
  v_source:=CASE TG_TABLE_NAME WHEN 'users' THEN (to_jsonb(NEW)->>'user_id')::uuid
   WHEN 'team_memberships' THEN (to_jsonb(NEW)->>'team_membership_id')::uuid
   WHEN 'project_management_assignments' THEN (to_jsonb(NEW)->>'assignment_id')::uuid
   WHEN 'project_team_participations' THEN (to_jsonb(NEW)->>'participation_id')::uuid END;
 END IF;
 PERFORM public.epms_project_record_alternate_eligibility(v_org,TG_TABLE_NAME,v_source);
 -- Reuse the existing deferred queue for relevant loss mutations.
 IF TG_OP='UPDATE' THEN
  PERFORM public.epms_project_reconcile_development_change(TG_TABLE_NAME,to_jsonb(OLD),to_jsonb(NEW));
 END IF;
 PERFORM public.epms_team_record_alternate_coverage(v_org,NULL,TG_TABLE_NAME,v_source);
 PERFORM public.epms_project_record_execution_eligibility(v_org,NULL,TG_TABLE_NAME,v_source);
 PERFORM public.epms_project_reconcile_assurance_stages(v_org);
 RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.epms_project_development_change_trigger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF TG_OP='UPDATE' THEN
  PERFORM public.epms_project_reconcile_development_change(TG_TABLE_NAME,to_jsonb(OLD),to_jsonb(NEW));
 END IF;
 PERFORM public.epms_team_record_alternate_coverage(NEW.organization_id,NEW.team_id,TG_TABLE_NAME,NEW.team_id);
 PERFORM public.epms_project_record_execution_eligibility(NEW.organization_id,NULL,TG_TABLE_NAME,NEW.team_id);
 PERFORM public.epms_project_reconcile_assurance_stages(NEW.organization_id);
 RETURN NEW;
END $$;
