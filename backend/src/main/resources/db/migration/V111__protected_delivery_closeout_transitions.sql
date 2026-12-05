-- Delivery and closeout transitions integrated with the existing protected lifecycle.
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
 'RETURNED_RESTART',
 'DELIVERY_READ',
 'DELIVERY_ASSIGN',
 'DELIVERY_TRAIN',
 'DELIVERY_TRAIN_ACK',
 'DELIVERY_HANDOVER',
 'DELIVERY_HANDOVER_ACK',
 'DELIVERY_VERIFY_CRITERION',
 'DELIVERY_ACCEPT_CRITERION',
 'DELIVERY_REJECT_CRITERION',
 'DELIVERY_RECORD_EXTERNAL',
 'DELIVERY_APPROVE_EXTERNAL',
 'DELIVERY_REJECT_EXTERNAL',
 'DELIVERY_DELIVER',
 'DELIVERY_AAR_RECORD',
 'DELIVERY_AAR_VERIFY',
 'DELIVERY_COMPLETE',
 'PROJECT_CALENDAR_READ','PROJECT_CALENDAR_SCHEDULE','PROJECT_CALENDAR_CANCEL'));

ALTER TABLE public.project_status_history DROP CONSTRAINT ck_project_operational_status_history;
ALTER TABLE public.project_status_history ADD CONSTRAINT ck_project_operational_status_history CHECK (
 (previous_status_code IS NULL AND previous_version IS NULL AND project_version IS NULL
  AND operation_code IS NULL AND saved_resume_status_code IS NULL)
 OR (previous_status_code IS NOT NULL AND previous_version IS NOT NULL AND previous_version>=0
  AND project_version IS NOT NULL AND project_version=previous_version+1
  AND operation_code IS NOT NULL AND operation_code IN ('START','HOLD','RESUME','CANCEL','SECURITY_HOLD','TEAM_HOLD','STAGE_HOLD','FINAL_REVIEW_ENTER','FINAL_REVIEW_RETURN','RETURNED_RESTART','DELIVER','COMPLETE')
  AND (changed_by_user_id IS NOT NULL OR operation_code IN ('SECURITY_HOLD','TEAM_HOLD','STAGE_HOLD'))
  AND reason_code IS NOT NULL AND comment IS NOT NULL AND length(btrim(comment)) BETWEEN 1 AND 500));

GRANT UPDATE (completed_at) ON public.projects TO epms_rbac_function_owner;

CREATE OR REPLACE FUNCTION public.epms_project_acceptance_decision(p_actor uuid,p_operation text,p_project uuid,
 p_version bigint,p_target uuid,p_revision bigint,p_approved boolean,p_reason text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; r public.project_acceptance_recipient_history%ROWTYPE;
 c public.project_acceptance_criteria%ROWTYPE; v_allowed boolean; v_operation text;
 v_lock_user uuid; v_status text; v_snapshot jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('DESIGNATE','AGREEMENT','VERIFICATION')
  OR p_target IS NULL OR p_version IS NULL OR p_version<0
  OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
  OR (p_operation='DESIGNATE' AND (p_revision IS NOT NULL OR p_approved IS NOT NULL))
  OR (p_operation<>'DESIGNATE' AND (p_revision IS NULL OR p_revision<1 OR p_approved IS NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance decision request';
 END IF;
 FOR v_lock_user IN SELECT DISTINCT x.user_id FROM unnest(ARRAY[p_actor,
  CASE WHEN p_operation='DESIGNATE' THEN p_target ELSE NULL END]) AS x(user_id)
  WHERE x.user_id IS NOT NULL ORDER BY x.user_id LOOP
  PERFORM pg_advisory_xact_lock(hashtextextended(v_lock_user::text,82302026));
 END LOOP;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived AND (setup_status_code='PENDING_SETUP'
  OR (setup_status_code='FINALIZED' AND p_operation IN ('DESIGNATE','AGREEMENT')
   AND (lifecycle_status_code='IN_REVIEW' OR (lifecycle_status_code='ON_HOLD' AND resume_status_code='IN_REVIEW'))
   AND public.epms_project_delivery_approval(p_project) IS NOT NULL)) FOR UPDATE;
 SELECT * INTO r FROM public.project_acceptance_recipient_history h WHERE h.project_id=p_project
  ORDER BY h.project_version DESC LIMIT 1;
 v_operation:=CASE WHEN p_operation='DESIGNATE' THEN 'RECIPIENT_DESIGNATE' ELSE 'CRITERIA_'||p_operation END;
 v_allowed:=CASE p_operation
  WHEN 'DESIGNATE' THEN public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
  WHEN 'AGREEMENT' THEN r.recipient_user_id=p_actor AND public.epms_project_recipient_eligible(p_actor,p_project)
  WHEN 'VERIFICATION' THEN r.recipient_user_id IS NOT NULL AND r.recipient_user_id IS DISTINCT FROM p_actor
   AND public.epms_project_recipient_eligible(r.recipient_user_id,p_project)
   AND public.epms_project_delivery_verifier(p_actor,p_project) END;
 IF d.project_id IS NULL OR NOT coalesce(v_allowed,false) THEN
  PERFORM public.epms_project_record_denial(p_actor,v_operation); RETURN NULL;
 END IF;
 IF p_version<>d.version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 IF p_operation='DESIGNATE' THEN
  IF NOT public.epms_project_recipient_eligible(p_target,p_project) OR r.recipient_user_id=p_target THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Ineligible or unchanged acceptance recipient';
  END IF;
 ELSE
  SELECT * INTO c FROM public.project_acceptance_criteria s WHERE s.project_id=p_project AND s.criterion_id=p_target;
  IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance criterion'; END IF;
  IF c.revision<>p_revision THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale criterion revision'; END IF;
  v_status:=CASE WHEN NOT p_approved THEN 'REJECTED' WHEN p_operation='AGREEMENT' THEN 'AGREED' ELSE 'VERIFIED' END;
 END IF;
 UPDATE public.projects x SET version=x.version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
  WHERE x.project_id=p_project RETURNING x.* INTO d;
 IF p_operation='DESIGNATE' THEN
  INSERT INTO public.project_acceptance_recipient_history(organization_id,project_id,project_version,
   recipient_user_id,actor_user_id,reason) VALUES(d.organization_id,p_project,d.version,p_target,p_actor,btrim(p_reason));
 ELSE
  INSERT INTO public.project_acceptance_decision_history(organization_id,project_id,project_version,
   criterion_id,criterion_revision,designation_version,decision_type,decision_status,actor_user_id,reason)
  VALUES(d.organization_id,p_project,d.version,p_target,c.revision,r.project_version,p_operation,v_status,p_actor,btrim(p_reason));
 END IF;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
  VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 v_snapshot:=public.epms_project_acceptance_snapshot(p_project,d.version);
 INSERT INTO public.project_acceptance_criteria_history(organization_id,project_id,actor_user_id,project_version,snapshot)
  VALUES(d.organization_id,p_project,p_actor,d.version,v_snapshot->'items');
 RETURN v_snapshot::text;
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
 WHERE d.project_id=p_project AND NOT d.is_archived AND (d.setup_status_code='PENDING_SETUP'
  OR (p_operation='READ' AND d.setup_status_code='FINALIZED'
   AND (d.lifecycle_status_code IN ('IN_REVIEW','DELIVERED','COMPLETED') OR
    (d.lifecycle_status_code='ON_HOLD' AND d.resume_status_code IN ('IN_REVIEW','DELIVERED')))))
 AND ((d.setup_status_code='PENDING_SETUP' AND d.created_by_user_id=p_actor AND d.project_manager_user_id IS NULL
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

CREATE OR REPLACE FUNCTION public.epms_project_stage_ready(p_project uuid,p_stage text) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT coalesce(CASE p_stage WHEN 'PLANNED' THEN public.epms_project_execution_ready(p_project)
 WHEN 'IN_PROGRESS' THEN public.epms_project_execution_ready(p_project)
 WHEN 'IN_REVIEW' THEN EXISTS(SELECT 1 FROM public.projects d WHERE d.project_id=p_project
  AND public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE'))
  AND CASE WHEN public.epms_project_final_review_approved(p_project) THEN
   public.epms_project_delivery_pad_ready(p_project,false)
   AND public.epms_project_recipient_eligible((SELECT recipient_user_id FROM public.project_acceptance_recipient_history
    WHERE project_id=p_project ORDER BY project_version DESC LIMIT 1),p_project)
   AND public.epms_project_delivery_team_ready(p_project,(public.epms_project_delivery_assignment(p_project)).participation_id)
  ELSE public.epms_project_stage_pad_ready(p_project,'REVIEW')
   AND public.epms_project_final_review_assignment(p_project,public.epms_project_current_final_review(p_project)) IS NOT NULL
   AND public.epms_project_stage_team_ready(p_project,
    public.epms_project_final_review_assignment(p_project,public.epms_project_current_final_review(p_project)),'REVIEW') END
 WHEN 'RETURNED' THEN public.epms_project_execution_ready(p_project)
  AND public.epms_project_stage_pad_ready(p_project,'RETURN_ASSESSMENT')
  AND EXISTS(SELECT 1 FROM public.project_final_review_history WHERE project_id=p_project
    AND review_id=public.epms_project_current_final_review(p_project) AND operation_code='RETURN')
  AND public.epms_project_stage_team_ready(p_project,
   public.epms_project_returned_assignment(p_project,public.epms_project_current_final_review(p_project)),'RETURN_ASSESSMENT')
 WHEN 'DELIVERED' THEN public.epms_project_closeout_ready(p_project)
 ELSE false END,false)
$$;

CREATE OR REPLACE FUNCTION public.epms_project_lifecycle_authorized(p_actor uuid,p_project uuid,p_operation text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
  AND d.setup_status_code='FINALIZED' AND CASE p_operation
  WHEN 'CANCEL' THEN public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ')
  WHEN 'SECURITY_HOLD' THEN d.project_manager_user_id IS NULL
  WHEN 'TEAM_HOLD' THEN d.lifecycle_status_code='IN_PROGRESS' AND CASE WHEN p_actor IS NULL
   THEN NOT public.epms_project_has_eligible_development(p_project)
   ELSE NOT public.epms_project_execution_ready(p_project) END
  WHEN 'STAGE_HOLD' THEN p_actor IS NULL AND d.lifecycle_status_code IN ('IN_REVIEW','RETURNED','DELIVERED')
   AND NOT public.epms_project_stage_ready(p_project,d.lifecycle_status_code)
  WHEN 'FINAL_REVIEW_ENTER' THEN public.epms_project_stage_pad(p_actor,p_project,'REVIEW')
  WHEN 'FINAL_REVIEW_RETURN' THEN public.epms_project_stage_lead(p_actor,p_project,
   public.epms_project_final_review_assignment(p_project,public.epms_project_current_final_review(p_project)),'REVIEW')
  WHEN 'RETURNED_RESTART' THEN public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
  WHEN 'DELIVER' THEN public.epms_project_delivery_pad(p_actor,p_project,false)
  WHEN 'COMPLETE' THEN public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
  WHEN 'START'  THEN public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
  WHEN 'HOLD' THEN (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
   OR public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ'))
  WHEN 'RESUME' THEN (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
   OR public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ'))
  ELSE false END)
$$;

CREATE OR REPLACE FUNCTION public.epms_project_stage_transition_evidence(p_project uuid,p_actor uuid,p_operation text,p_comment text)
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
 WHEN p_operation IN ('DELIVER','COMPLETE') THEN EXISTS(
  SELECT 1 FROM public.projects d JOIN public.project_delivery_history h ON h.project_id=d.project_id
   AND h.organization_id=d.organization_id AND h.project_version=d.version+1
  WHERE d.project_id=p_project AND h.actor_user_id=p_actor AND h.operation_code=p_operation AND h.reason=btrim(p_comment))
 ELSE false END
$$;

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
  WHEN 'STAGE_HOLD' THEN p_source IN ('IN_REVIEW','RETURNED','DELIVERED') AND p_target='ON_HOLD' AND p_reason='RESOURCE_UNAVAILABLE'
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
  WHEN 'DELIVER' THEN p_source='IN_REVIEW' AND p_target='DELIVERED' AND p_reason=p_operation
   AND public.epms_project_delivery_ready(p_project) AND public.epms_project_delivery_pad_ready(p_project,true)
   AND public.epms_project_manual_blockers_clear(p_project,'IN_REVIEW')
   AND public.epms_project_manual_blockers_clear(p_project,'DELIVERED')
   AND public.epms_project_stage_transition_evidence(p_project,p_actor,p_operation,p_comment)
  WHEN 'COMPLETE' THEN p_source='DELIVERED' AND p_target='COMPLETED' AND p_reason=p_operation
   AND public.epms_project_closeout_ready(p_project) AND public.epms_project_aar_verified(p_project)
   AND public.epms_project_manual_blockers_clear(p_project,'DELIVERED')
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
  WHEN 'RETURNED_RESTART' THEN 'IN_PROGRESS' WHEN 'DELIVER' THEN 'DELIVERED'
  WHEN 'COMPLETE' THEN 'COMPLETED' WHEN 'RESUME' THEN d.resume_status_code WHEN 'CANCEL' THEN 'CANCELLED' END;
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
  completed_at=CASE WHEN v_target='COMPLETED' THEN v_now ELSE NULL END,
  cancelled_at=CASE WHEN v_target='CANCELLED' THEN v_now ELSE NULL END,
  cancelled_by_user_id=CASE WHEN v_target='CANCELLED' THEN p_actor ELSE NULL END,
  cancellation_reason_code=CASE WHEN v_target='CANCELLED' THEN v_reason ELSE NULL END,
  cancellation_comment=CASE WHEN v_target='CANCELLED' THEN btrim(p_comment) ELSE NULL END,
  version=version+1,updated_by_user_id=p_actor,updated_at=v_now WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
 VALUES(d.organization_id,d.project_id,p_actor,'SAVE',d.version,to_jsonb(d));
 RETURN d.version;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_foundation_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Projects must not be deleted'; END IF;
 IF TG_OP='INSERT' THEN
  IF NEW.updated_by_user_id IS NULL THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Human creation actor required';
  END IF;
  IF NEW.setup_status_code<>'PENDING_SETUP' OR NEW.lifecycle_status_code IS NOT NULL OR NEW.is_archived THEN
   RAISE EXCEPTION 'Project foundation allows drafts only'; END IF;
  RETURN NEW;
 END IF;
 IF NEW.updated_by_user_id IS NULL AND OLD.updated_by_user_id IS NOT NULL
  AND current_user<>'epms_rbac_function_owner' THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='System attribution requires protected operation';
 END IF;
 IF OLD.is_archived OR NEW.organization_id IS DISTINCT FROM OLD.organization_id
  OR NEW.project_id IS DISTINCT FROM OLD.project_id OR NEW.created_at IS DISTINCT FROM OLD.created_at
  OR NEW.created_by_user_id IS DISTINCT FROM OLD.created_by_user_id THEN
  RAISE EXCEPTION 'Immutable Project identity or archived record';
 END IF;
 -- Hold resume state and cancellation metadata can change only with a matching transition.
 IF NEW.lifecycle_status_code IS NOT DISTINCT FROM OLD.lifecycle_status_code AND
  (NEW.resume_status_code IS DISTINCT FROM OLD.resume_status_code
   OR NEW.completed_at IS DISTINCT FROM OLD.completed_at
   OR NEW.cancelled_at IS DISTINCT FROM OLD.cancelled_at
   OR NEW.cancelled_by_user_id IS DISTINCT FROM OLD.cancelled_by_user_id
   OR NEW.cancellation_reason_code IS DISTINCT FROM OLD.cancellation_reason_code
   OR NEW.cancellation_comment IS DISTINCT FROM OLD.cancellation_comment) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Immutable Project lifecycle metadata';
 END IF;
 IF NEW.setup_status_code IS DISTINCT FROM OLD.setup_status_code
  OR NEW.lifecycle_status_code IS DISTINCT FROM OLD.lifecycle_status_code THEN
  IF current_user<>'epms_rbac_function_owner' THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project lifecycle transition requires protected operation';
  END IF;
  IF OLD.setup_status_code='FINALIZED' AND NEW.setup_status_code='FINALIZED'
   AND NEW.version=OLD.version+1 AND EXISTS (SELECT 1 FROM public.project_status_history h
    WHERE h.organization_id=OLD.organization_id AND h.project_id=OLD.project_id
     AND h.previous_status_code=OLD.lifecycle_status_code AND h.new_status_code=NEW.lifecycle_status_code
     AND h.previous_version=OLD.version AND h.project_version=NEW.version
     AND h.changed_by_user_id IS NOT DISTINCT FROM NEW.updated_by_user_id AND h.changed_at=NEW.updated_at
     AND h.saved_resume_status_code IS NOT DISTINCT FROM CASE WHEN NEW.lifecycle_status_code='ON_HOLD'
       THEN OLD.lifecycle_status_code ELSE OLD.resume_status_code END
     AND NEW.resume_status_code IS NOT DISTINCT FROM CASE WHEN NEW.lifecycle_status_code='ON_HOLD'
       THEN OLD.lifecycle_status_code ELSE NULL END
     AND public.epms_project_operational_event_valid(OLD.project_id,h.changed_by_user_id,h.operation_code,
       OLD.lifecycle_status_code,NEW.lifecycle_status_code,OLD.resume_status_code,h.reason_code,h.comment)
     AND (CASE WHEN NEW.lifecycle_status_code='CANCELLED' THEN
       NEW.cancelled_at=NEW.updated_at AND NEW.cancelled_by_user_id=NEW.updated_by_user_id
       AND NEW.cancellation_reason_code=h.reason_code AND NEW.cancellation_comment=h.comment
       ELSE NEW.cancelled_at IS NULL AND NEW.cancelled_by_user_id IS NULL
       AND NEW.cancellation_reason_code IS NULL AND NEW.cancellation_comment IS NULL END)
     AND (CASE WHEN NEW.lifecycle_status_code='COMPLETED' THEN NEW.completed_at=NEW.updated_at
          ELSE NEW.completed_at IS NULL END)
     AND (to_jsonb(NEW)-ARRAY['lifecycle_status_code','resume_status_code','version','updated_by_user_id','updated_at',
       'cancelled_at','cancelled_by_user_id','cancellation_reason_code','cancellation_comment','completed_at'])
      IS NOT DISTINCT FROM
      (to_jsonb(OLD)-ARRAY['lifecycle_status_code','resume_status_code','version','updated_by_user_id','updated_at',
       'cancelled_at','cancelled_by_user_id','cancellation_reason_code','cancellation_comment','completed_at'])) THEN
   RETURN NEW;
  END IF;
  IF (OLD.setup_status_code='PENDING_SETUP'  AND OLD.lifecycle_status_code IS NULL
   AND NEW.setup_status_code='FINALIZED' AND NEW.lifecycle_status_code IS NOT DISTINCT FROM 'PLANNED'
   AND NEW.version=OLD.version+1 AND NEW.updated_by_user_id=OLD.project_manager_user_id
   AND (to_jsonb(NEW)-ARRAY['setup_status_code','lifecycle_status_code','version','updated_by_user_id','updated_at'])
    IS NOT DISTINCT FROM
    (to_jsonb(OLD)-ARRAY['setup_status_code','lifecycle_status_code','version','updated_by_user_id','updated_at'])
   AND EXISTS (SELECT 1 FROM public.project_finalization_history f
    WHERE f.organization_id=OLD.organization_id AND f.project_id=OLD.project_id
     AND f.previous_version=OLD.version AND f.project_version=NEW.version
     AND f.actor_user_id=NEW.updated_by_user_id AND f.occurred_at=NEW.updated_at)) IS DISTINCT FROM true THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project lifecycle transition unavailable';
  END IF;
 END IF;
 RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_reconcile_assurance_stages(p_org uuid) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 FOR d IN SELECT q.* FROM public.projects q WHERE q.setup_status_code='FINALIZED' AND NOT q.is_archived
  AND (p_org IS NULL OR q.organization_id=p_org) AND q.lifecycle_status_code IN ('IN_REVIEW','RETURNED','DELIVERED')
  AND NOT public.epms_project_stage_ready(q.project_id,q.lifecycle_status_code)
  ORDER BY q.project_id FOR UPDATE OF q LOOP
  IF NOT public.epms_project_stage_ready(d.project_id,d.lifecycle_status_code) THEN
   PERFORM public.epms_project_write_lifecycle(NULL,d.project_id,'STAGE_HOLD',d.version,'RESOURCE_UNAVAILABLE',
    'System reconciliation: mandatory '||d.lifecycle_status_code||' eligibility lost');
  END IF;
 END LOOP;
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
   AND (p.setup_status_code='PENDING_SETUP' OR p.lifecycle_status_code IN ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED','ON_HOLD'))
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
  IF v_acting IS NULL AND d.setup_status_code='FINALIZED' AND d.lifecycle_status_code IN ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED') THEN
   PERFORM public.epms_project_write_lifecycle(NULL,d.project_id,'SECURITY_HOLD',d.version,
    'SECURITY_RESTRICTION',v_reason);
  END IF;
 END LOOP;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_final_review(p_actor uuid,p_project uuid,p_operation text,p_version bigint,
 p_review uuid,p_participation uuid,p_reason text,p_findings text,p_recommendations text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; a public.project_final_review_history%ROWTYPE; v_review uuid;
 v_current uuid; v_participation uuid; v_pm boolean; v_pad boolean; v_admin boolean; v_allowed boolean;
 v_transition text; v_version bigint; v_events jsonb; v_decided boolean; v_stage text;
BEGIN
 IF p_actor IS NULL OR p_project IS NULL OR p_operation IS NULL OR p_operation NOT IN
  ('READ','REQUEST','ASSIGN','FINDINGS','APPROVE','RETURN')
  OR (p_operation='READ' AND (p_review IS NULL OR p_version IS NOT NULL OR p_reason IS NOT NULL))
  OR (p_operation<>'READ' AND (p_version IS NULL OR p_version<0 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500))
  OR (p_operation='REQUEST' AND p_review IS NOT NULL) OR (p_operation<>'REQUEST' AND p_review IS NULL)
  OR ((p_operation='ASSIGN')<>(p_participation IS NOT NULL))
  OR (p_operation='FINDINGS' AND (p_findings IS NULL OR p_recommendations IS NULL
    OR length(btrim(p_findings)) NOT BETWEEN 1 AND 500 OR length(btrim(p_recommendations)) NOT BETWEEN 1 AND 500))
  OR (p_operation<>'FINDINGS' AND (p_findings IS NOT NULL OR p_recommendations IS NOT NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid final review command'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived AND setup_status_code='FINALIZED' FOR UPDATE;
 v_current:=public.epms_project_current_final_review(p_project);
 SELECT * INTO a FROM public.project_final_review_history WHERE project_id=p_project AND review_id=p_review
  AND operation_code='ASSIGN' ORDER BY project_version DESC LIMIT 1;
 v_pm:=public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE');
 v_pad:=public.epms_project_stage_pad(p_actor,p_project,'REVIEW');
 v_admin:=public.epms_project_followup_admin(p_actor,p_project);
 v_allowed:=CASE p_operation WHEN 'REQUEST' THEN v_pm WHEN 'ASSIGN' THEN v_pad
  WHEN 'READ' THEN v_pm OR v_pad OR v_admin OR public.epms_project_stage_member(p_actor,p_project,a.participation_id,'REVIEW')
  WHEN 'FINDINGS' THEN public.epms_project_stage_member(p_actor,p_project,a.participation_id,'REVIEW')
  ELSE public.epms_project_stage_lead(p_actor,p_project,a.participation_id,'REVIEW') END;
 IF d.project_id IS NULL OR NOT coalesce(v_allowed,false) OR (p_operation<>'REQUEST' AND NOT EXISTS(
  SELECT 1 FROM public.project_final_review_history WHERE project_id=p_project AND review_id=p_review AND operation_code='REQUEST')) THEN
  PERFORM public.epms_project_record_denial(p_actor,'FINAL_REVIEW_'||p_operation); RETURN NULL; END IF;
 IF p_operation='READ' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(h) ORDER BY h.project_version),'[]'::jsonb) INTO v_events
  FROM public.project_final_review_history h WHERE h.project_id=p_project AND h.review_id=p_review;
  RETURN jsonb_build_object('projectId',p_project,'reviewId',p_review,'version',d.version,'events',v_events)::text;
 END IF;
 IF d.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 v_stage:=CASE WHEN d.lifecycle_status_code='ON_HOLD' THEN d.resume_status_code ELSE d.lifecycle_status_code END;
 IF p_operation='REQUEST' THEN
  IF d.lifecycle_status_code<>'IN_PROGRESS' OR NOT public.epms_project_execution_ready(p_project)
   OR NOT public.epms_project_manual_blockers_clear(p_project,'IN_PROGRESS')
   OR NOT public.epms_project_stage_pad_ready(p_project,'REVIEW')
   OR NOT public.epms_project_stage_team_ready(p_project,NULL,'REVIEW')
   OR (v_current IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.project_final_review_history
    WHERE project_id=p_project AND review_id=v_current AND operation_code='RETURN')) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Final review request unavailable'; END IF;
  v_review:=uuidv7();
 ELSE
  IF p_review IS DISTINCT FROM v_current OR EXISTS(SELECT 1 FROM public.project_final_review_history
   WHERE project_id=p_project AND review_id=p_review AND operation_code='RETURN') THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Final review cycle closed'; END IF;
  v_review:=p_review; v_participation:=a.participation_id;
  v_decided:=EXISTS(SELECT 1 FROM public.project_final_review_history WHERE project_id=p_project AND review_id=p_review
   AND operation_code='APPROVE' AND project_version>a.project_version);
  IF p_operation='ASSIGN' THEN
   IF NOT public.epms_project_stage_team_ready(p_project,p_participation,'REVIEW')
    OR p_participation IS NOT DISTINCT FROM a.participation_id OR v_stage NOT IN ('IN_PROGRESS','IN_REVIEW')
    OR (a.event_id IS NULL AND d.lifecycle_status_code<>'IN_PROGRESS')
    OR (a.event_id IS NOT NULL AND v_stage<>'IN_REVIEW') THEN
    RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Final review assignment unavailable'; END IF;
   v_participation:=p_participation;
   IF a.event_id IS NULL THEN
    IF NOT public.epms_project_execution_ready(p_project) OR NOT public.epms_project_manual_blockers_clear(p_project,'IN_PROGRESS')
     OR NOT public.epms_project_manual_blockers_clear(p_project,'IN_REVIEW') THEN
     RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Final review entry blocked'; END IF;
    v_transition:='FINAL_REVIEW_ENTER';
   END IF;
  ELSE
   IF d.lifecycle_status_code<>'IN_REVIEW' OR v_decided OR NOT public.epms_project_stage_pad_ready(p_project,'REVIEW')
    OR NOT public.epms_project_stage_team_ready(p_project,a.participation_id,'REVIEW')
    OR NOT public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE')
    OR NOT public.epms_project_manual_blockers_clear(p_project,'IN_REVIEW') THEN
    RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Final review operation blocked'; END IF;
   IF p_operation IN ('APPROVE','RETURN') AND NOT EXISTS(SELECT 1 FROM public.project_final_review_history
    WHERE project_id=p_project AND review_id=p_review AND operation_code='FINDINGS' AND project_version>a.project_version) THEN
    RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Current independent findings required'; END IF;
   IF p_operation='RETURN' THEN
    IF NOT public.epms_project_stage_pad_ready(p_project,'RETURN_ASSESSMENT')
     OR NOT public.epms_project_stage_team_ready(p_project,NULL,'RETURN_ASSESSMENT') THEN
     RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Independent Returned Team unavailable'; END IF;
    v_transition:='FINAL_REVIEW_RETURN';
   END IF;
  END IF;
 END IF;
 v_version:=p_version+1;
 INSERT INTO public.project_final_review_history(review_id,organization_id,project_id,actor_user_id,project_version,
  operation_code,participation_id,reason,findings,recommendations)
 VALUES(v_review,d.organization_id,p_project,p_actor,v_version,p_operation,v_participation,btrim(p_reason),
  btrim(p_findings),btrim(p_recommendations));
 IF v_transition IS NULL THEN
  v_version:=public.epms_project_followup_version(p_actor,p_project,p_version);
  IF p_operation='APPROVE' AND NOT public.epms_project_stage_ready(p_project,'IN_REVIEW') THEN
   v_version:=public.epms_project_write_lifecycle(NULL,p_project,'STAGE_HOLD',v_version,'RESOURCE_UNAVAILABLE',
    'System reconciliation: mandatory delivery eligibility lost');
  END IF;
 ELSE
  v_version:=public.epms_project_write_lifecycle(p_actor,p_project,v_transition,p_version,v_transition,p_reason);
  IF v_transition='FINAL_REVIEW_RETURN' AND NOT public.epms_project_stage_ready(p_project,'RETURNED') THEN
   v_version:=public.epms_project_write_lifecycle(NULL,p_project,'STAGE_HOLD',v_version,'RESOURCE_UNAVAILABLE',
    'System reconciliation: mandatory Returned eligibility lost');
  END IF;
 END IF;
 RETURN jsonb_build_object('projectId',p_project,'reviewId',v_review,'version',v_version,'operation',p_operation)::text;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_record_lifecycle_notification() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_code text; v_severity text:='NORMAL';
BEGIN
 v_code:=CASE NEW.operation_code WHEN 'START' THEN 'PROJECT_STARTED' WHEN 'HOLD' THEN 'PROJECT_HELD'
  WHEN 'SECURITY_HOLD' THEN 'PROJECT_HELD' WHEN 'STAGE_HOLD' THEN 'PROJECT_HELD'
  WHEN 'FINAL_REVIEW_RETURN' THEN 'PROJECT_RETURNED' WHEN 'RETURNED_RESTART' THEN 'PROJECT_EXECUTION_RESTARTED' WHEN 'TEAM_HOLD' THEN 'PROJECT_HELD'
  WHEN 'DELIVER' THEN 'PROJECT_DELIVERED' WHEN 'COMPLETE' THEN 'PROJECT_COMPLETED'
  WHEN 'RESUME' THEN 'PROJECT_RESUMED' WHEN 'CANCEL' THEN 'PROJECT_CANCELLED' END;
 IF v_code IS NULL THEN RETURN NEW; END IF;
 IF NEW.operation_code IN ('SECURITY_HOLD','TEAM_HOLD','STAGE_HOLD') THEN v_severity:='CRITICAL'; END IF;
 INSERT INTO public.project_lifecycle_notification_events(organization_id,project_id,actor_user_id,
  project_version,event_code,severity)
 VALUES(NEW.organization_id,NEW.project_id,NEW.changed_by_user_id,NEW.project_version,v_code,v_severity);
 RETURN NEW;
END $$;

INSERT INTO public.project_notification_event_types(code,description,category) VALUES
 ('DELIVERY_WORKFLOW_RECORDED','Delivery or closeout evidence recorded','ASSURANCE'),
 ('PROJECT_CALENDAR_RECORDED','Project calendar event recorded','ASSURANCE');
CREATE FUNCTION public.epms_project_record_delivery_event() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF TG_TABLE_NAME='project_delivery_history' AND NEW.operation_code IN ('DELIVER','COMPLETE') THEN RETURN NEW; END IF;
 INSERT INTO public.project_lifecycle_notification_events(organization_id,project_id,actor_user_id,project_version,event_code,severity)
 VALUES(NEW.organization_id,NEW.project_id,NEW.actor_user_id,NEW.project_version,
  CASE WHEN TG_TABLE_NAME='project_delivery_history' THEN 'DELIVERY_WORKFLOW_RECORDED' ELSE 'PROJECT_CALENDAR_RECORDED' END,'NORMAL');
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_record_delivery_event() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_record_delivery_event() FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_delivery_workflow_event AFTER INSERT ON public.project_delivery_history FOR EACH ROW EXECUTE FUNCTION public.epms_project_record_delivery_event();
CREATE TRIGGER trg_project_calendar_event AFTER INSERT ON public.project_operational_calendar_history FOR EACH ROW EXECUTE FUNCTION public.epms_project_record_delivery_event();
