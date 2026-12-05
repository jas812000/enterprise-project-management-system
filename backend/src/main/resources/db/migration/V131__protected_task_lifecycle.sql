-- Protected Task lifecycle, internal review and prerequisite enforcement.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.project_governance_denial_history
 DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history
 ADD CONSTRAINT project_governance_denial_history_operation_check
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
 'PROJECT_CALENDAR_READ','PROJECT_CALENDAR_SCHEDULE','PROJECT_CALENDAR_CANCEL','TASK_CREATE','TASK_UPDATE','TASK_READ','TASK_ASSIGN','TASK_SELECT','TASK_REASSIGN','TASK_DEPENDENCY_ADD','TASK_START','TASK_SUBMIT','TASK_RETURN','TASK_APPROVE','TASK_RESTART',
 'TASK_HOLD','TASK_RESUME','TASK_CANCEL'));

GRANT SELECT ON public.task_hold_reasons,public.task_cancellation_reasons TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_task_lifecycle(p_actor uuid,p_project uuid,p_task uuid,p_operation text,
 p_version bigint,p_reason text,p_comment text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
    v_project public.projects%ROWTYPE;
    v_task public.tasks%ROWTYPE;
    v_assignee uuid;
    v_manager boolean;
    v_lead boolean;
    v_worker boolean;
    v_eligible boolean;
    v_allowed boolean;
    v_previous text;
    v_next text;
    v_reason text;
BEGIN
    IF p_operation IS NULL OR p_operation NOT IN ('START','SUBMIT','RETURN','APPROVE','RESTART','HOLD','RESUME','CANCEL') THEN
        RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Task lifecycle operation';
    END IF;
    IF current_setting('transaction_isolation') <> 'read committed' THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Task lifecycle requires Read Committed isolation';
    END IF;
    PERFORM pg_advisory_xact_lock(1832,12);
    SELECT d.* INTO v_project FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
        AND d.setup_status_code='FINALIZED' FOR UPDATE;
    IF NOT FOUND THEN
        PERFORM public.epms_project_record_denial(p_actor,'TASK_'||p_operation);
        RETURN NULL;
    END IF;
    SELECT t.* INTO v_task FROM public.tasks t WHERE t.project_id=p_project AND t.task_id=p_task
        AND NOT t.is_archived FOR UPDATE;
    IF NOT FOUND THEN
        PERFORM public.epms_project_record_denial(p_actor,'TASK_'||p_operation);
        RETURN NULL;
    END IF;
    SELECT a.user_id INTO v_assignee FROM public.task_assignments a
        WHERE a.task_id=p_task AND a.unassigned_at IS NULL FOR UPDATE;
    v_manager:=coalesce(public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE'),false);
    v_lead:=coalesce(public.epms_project_stage_lead(p_actor,p_project,v_task.participation_id,'DEVELOPMENT')
        AND public.epms_project_role_allowed(p_actor,v_task.organization_id,'TEAM_LEAD','TASK_ASSIGN'),false);
    v_eligible:=coalesce(public.epms_project_stage_team_ready(p_project,v_task.participation_id,'DEVELOPMENT')
        AND public.epms_project_stage_member(v_assignee,p_project,v_task.participation_id,'DEVELOPMENT')
        AND (public.epms_project_role_allowed(v_assignee,v_task.organization_id,'MEMBER','TASK_UPDATE_ASSIGNED')
             OR public.epms_project_role_allowed(v_assignee,v_task.organization_id,'TEAM_LEAD','TASK_UPDATE_ASSIGNED')),false);
    v_worker:=v_eligible AND coalesce(v_assignee=p_actor,false);
    IF p_operation IN ('START','SUBMIT','RESTART') THEN
        v_allowed:=v_worker AND v_project.lifecycle_status_code='IN_PROGRESS';
    ELSIF p_operation IN ('APPROVE','RETURN') THEN
        v_allowed:=v_lead AND v_eligible AND v_project.lifecycle_status_code='IN_PROGRESS'
            AND NOT EXISTS(SELECT 1 FROM public.task_assignments a WHERE a.task_id=p_task AND a.user_id=p_actor);
    ELSE
        v_allowed:=(v_manager OR v_lead) AND v_project.lifecycle_status_code IN ('PLANNED','IN_PROGRESS');
    END IF;
    IF NOT coalesce(v_allowed,false) THEN
        PERFORM public.epms_project_record_denial(p_actor,'TASK_'||p_operation);
        RETURN NULL;
    END IF;
    IF p_version IS NULL OR p_version<>v_task.version THEN
        RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Task version';
    END IF;
    IF length(p_comment)>2000 OR length(p_reason)>50 THEN
        RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Task lifecycle explanation';
    END IF;
    v_previous:=v_task.lifecycle_status_code;
    v_next:=CASE
        WHEN p_operation='START' AND v_previous='TO_DO' THEN 'IN_PROGRESS'
        WHEN p_operation='RESTART' AND v_previous='RETURNED' THEN 'IN_PROGRESS'
        WHEN p_operation='SUBMIT' AND v_previous='IN_PROGRESS' THEN 'IN_REVIEW'
        WHEN p_operation='APPROVE' AND v_previous='IN_REVIEW' THEN 'COMPLETED'
        WHEN p_operation='RETURN' AND v_previous='IN_REVIEW' THEN 'RETURNED'
        WHEN p_operation='HOLD' AND v_previous IN ('TO_DO','IN_PROGRESS','IN_REVIEW','RETURNED') THEN 'ON_HOLD'
        WHEN p_operation='RESUME' AND v_previous='ON_HOLD' THEN v_task.resume_status_code
        WHEN p_operation='CANCEL' AND v_previous IN ('TO_DO','IN_PROGRESS','IN_REVIEW','RETURNED','ON_HOLD') THEN 'CANCELLED'
        ELSE NULL END;
    IF v_next IS NULL THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Invalid Task lifecycle transition';
    END IF;
    IF p_operation IN ('START','RESTART','SUBMIT','APPROVE')
        AND NOT public.epms_task_prerequisites_complete(p_task) THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Task prerequisites are incomplete';
    END IF;
    IF p_operation='RESUME' AND v_next<>'TO_DO' AND (NOT v_eligible
        OR v_project.lifecycle_status_code<>'IN_PROGRESS' OR NOT public.epms_task_prerequisites_complete(p_task)) THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Task cannot resume active work';
    END IF;
    IF p_operation IN ('HOLD','CANCEL','RETURN') AND (p_comment IS NULL OR p_comment !~ '[^[:space:]]') THEN
        RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Task lifecycle explanation is required';
    END IF;
    IF p_operation='HOLD' AND NOT EXISTS(SELECT 1 FROM public.task_hold_reasons r WHERE r.code=p_reason) THEN
        RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Task hold reason';
    END IF;
    IF p_operation='CANCEL' AND NOT EXISTS(SELECT 1 FROM public.task_cancellation_reasons r
        WHERE r.code=p_reason AND r.is_active) THEN
        RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Task cancellation reason';
    END IF;
    IF p_operation NOT IN ('HOLD','CANCEL') AND p_reason IS NOT NULL THEN
        RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Unexpected Task reason code';
    END IF;
    v_reason:=CASE WHEN p_operation='RETURN' THEN 'REVIEW_RETURNED' ELSE p_reason END;
    UPDATE public.tasks t SET lifecycle_status_code=v_next,
        resume_status_code=CASE WHEN p_operation='HOLD' THEN v_previous ELSE NULL END,
        completed_at=CASE WHEN p_operation='APPROVE' THEN clock_timestamp() ELSE NULL END,
        cancelled_at=CASE WHEN p_operation='CANCEL' THEN clock_timestamp() ELSE NULL END,
        cancelled_by_user_id=CASE WHEN p_operation='CANCEL' THEN p_actor ELSE NULL END,
        cancellation_reason_code=CASE WHEN p_operation='CANCEL' THEN p_reason ELSE NULL END,
        cancellation_comment=CASE WHEN p_operation='CANCEL' THEN btrim(p_comment) ELSE NULL END,
        updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=t.version+1
        WHERE t.task_id=p_task RETURNING t.* INTO v_task;
    INSERT INTO public.task_status_history(organization_id,task_id,previous_status_code,new_status_code,
        changed_by_user_id,reason_code,comment)
        VALUES(v_task.organization_id,p_task,v_previous,v_next,p_actor,v_reason,btrim(p_comment));
    RETURN to_jsonb(v_task)::text;
END $$;
ALTER FUNCTION public.epms_task_lifecycle(uuid,uuid,uuid,text,bigint,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_lifecycle(uuid,uuid,uuid,text,bigint,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_lifecycle(uuid,uuid,uuid,text,bigint,text,text) TO epms_rbac_runtime;

-- A hold must not permit reassignment of work already submitted for review.
CREATE OR REPLACE FUNCTION public.epms_task_assignment(p_actor uuid,p_operation text,p_project uuid,p_task uuid,
 p_version bigint,p_assignee uuid,p_comment text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
    v_project public.projects%ROWTYPE;
    v_task public.tasks%ROWTYPE;
    v_current public.task_assignments%ROWTYPE;
    v_new public.task_assignments%ROWTYPE;
    v_target uuid;
    v_period integer;
    v_allowed boolean;
BEGIN
    IF p_operation IS NULL OR p_operation NOT IN ('ASSIGN','SELECT','REASSIGN') THEN
        RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid assignment operation';
    END IF;
    IF current_setting('transaction_isolation') <> 'read committed' THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Task assignment requires Read Committed isolation';
    END IF;
    PERFORM pg_advisory_xact_lock(1832,12);
    SELECT d.* INTO v_project FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
        AND d.setup_status_code='FINALIZED' FOR UPDATE;
    IF NOT FOUND THEN
        PERFORM public.epms_project_record_denial(p_actor,'TASK_'||p_operation);
        RETURN NULL;
    END IF;
    SELECT t.* INTO v_task FROM public.tasks t WHERE t.project_id=p_project AND t.task_id=p_task
        AND NOT t.is_archived FOR UPDATE;
    IF NOT FOUND THEN
        PERFORM public.epms_project_record_denial(p_actor,'TASK_'||p_operation);
        RETURN NULL;
    END IF;
    v_target:=CASE WHEN p_operation='SELECT' THEN p_actor ELSE p_assignee END;
    IF p_operation='SELECT' THEN
        v_allowed:=p_assignee IS NULL AND public.epms_project_stage_member(p_actor,p_project,
            v_task.participation_id,'DEVELOPMENT') AND (
            public.epms_project_role_allowed(p_actor,v_task.organization_id,'MEMBER','TASK_UPDATE_ASSIGNED') OR
            public.epms_project_role_allowed(p_actor,v_task.organization_id,'TEAM_LEAD','TASK_UPDATE_ASSIGNED'));
    ELSE
        v_allowed:=public.epms_project_effective_pm(p_actor,p_project,'TASK_ASSIGN') OR
            (public.epms_project_stage_lead(p_actor,p_project,v_task.participation_id,'DEVELOPMENT') AND
             public.epms_project_role_allowed(p_actor,v_task.organization_id,'TEAM_LEAD','TASK_ASSIGN'));
    END IF;
    IF NOT coalesce(v_allowed,false) OR NOT coalesce(public.epms_project_stage_team_ready(p_project,
        v_task.participation_id,'DEVELOPMENT'),false) OR v_target IS NULL
        OR NOT coalesce(public.epms_project_stage_member(v_target,p_project,v_task.participation_id,'DEVELOPMENT'),false)
        OR NOT (public.epms_project_role_allowed(v_target,v_task.organization_id,'MEMBER','TASK_UPDATE_ASSIGNED')
            OR public.epms_project_role_allowed(v_target,v_task.organization_id,'TEAM_LEAD','TASK_UPDATE_ASSIGNED'))
        OR v_project.lifecycle_status_code NOT IN ('PLANNED','IN_PROGRESS') THEN
        PERFORM public.epms_project_record_denial(p_actor,'TASK_'||p_operation);
        RETURN NULL;
    END IF;
    IF p_version IS NULL OR p_version<>v_task.version THEN
        RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Task version';
    END IF;
    IF (p_operation IN ('ASSIGN','SELECT') AND v_task.lifecycle_status_code<>'TO_DO') OR
        (p_operation='REASSIGN' AND (v_task.lifecycle_status_code NOT IN ('TO_DO','IN_PROGRESS','RETURNED','ON_HOLD')
            OR (v_task.lifecycle_status_code='ON_HOLD' AND v_task.resume_status_code='IN_REVIEW'))) THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Assignment conflicts with Task state';
    END IF;
    SELECT a.* INTO v_current FROM public.task_assignments a WHERE a.task_id=p_task AND a.unassigned_at IS NULL
        FOR UPDATE;
    IF p_operation='REASSIGN' THEN
        IF v_current.task_assignment_id IS NULL OR v_current.user_id=v_target OR p_comment IS NULL
            OR p_comment !~ '[^[:space:]]' OR length(p_comment)>2000 THEN
            RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Reassignment requires a different assignee and reason';
        END IF;
        UPDATE public.task_assignments SET unassigned_at=clock_timestamp(),ended_by_user_id=p_actor,
            end_type_code='REASSIGNMENT',end_reason_code='REASSIGNMENT',end_comment=btrim(p_comment),
            updated_at=clock_timestamp(),version=version+1 WHERE task_assignment_id=v_current.task_assignment_id;
    ELSIF v_current.task_assignment_id IS NOT NULL THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Task already assigned';
    END IF;
    SELECT coalesce(max(a.assignment_period_number),0)+1 INTO v_period FROM public.task_assignments a
        WHERE a.task_id=p_task;
    INSERT INTO public.task_assignments(organization_id,task_id,user_id,assigned_by_user_id,assignment_period_number)
        VALUES(v_task.organization_id,p_task,v_target,p_actor,v_period) RETURNING * INTO v_new;
    UPDATE public.tasks SET version=version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
        WHERE task_id=p_task;
    RETURN to_jsonb(v_new)::text;
END $$;
