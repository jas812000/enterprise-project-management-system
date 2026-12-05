-- Protected assignment and dependency commands; lifecycle and eligibility-loss reconciliation follow.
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
 'PROJECT_CALENDAR_READ','PROJECT_CALENDAR_SCHEDULE','PROJECT_CALENDAR_CANCEL','TASK_CREATE','TASK_UPDATE','TASK_READ','TASK_ASSIGN','TASK_SELECT','TASK_REASSIGN','TASK_DEPENDENCY_ADD'));

CREATE FUNCTION public.epms_task_assignment_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    IF current_user <> 'epms_rbac_function_owner' OR TG_OP NOT IN ('INSERT','UPDATE') THEN
        RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Assignment mutation requires protected authority';
    END IF;
    IF TG_OP='UPDATE' THEN
        IF OLD.unassigned_at IS NOT NULL OR NEW.unassigned_at IS NULL
            OR (to_jsonb(NEW) - ARRAY['unassigned_at','ended_by_user_id','end_type_code','end_reason_code',
                'end_comment','updated_at','version']) IS DISTINCT FROM
                (to_jsonb(OLD) - ARRAY['unassigned_at','ended_by_user_id','end_type_code','end_reason_code',
                'end_comment','updated_at','version']) OR NEW.version<>OLD.version+1 THEN
            RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Assignment history permits closure only';
        END IF;
    END IF;
    RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.epms_task_assignment_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
DROP TRIGGER trg_task_assignments_closed ON public.task_assignments;
CREATE TRIGGER trg_task_assignments_protected BEFORE INSERT OR UPDATE OR DELETE ON public.task_assignments
 FOR EACH ROW EXECUTE FUNCTION public.epms_task_assignment_guard();
CREATE TRIGGER trg_task_assignments_no_truncate BEFORE TRUNCATE ON public.task_assignments
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_foundation_closed();
DROP TRIGGER trg_task_dependencies_closed ON public.task_dependencies;
CREATE TRIGGER trg_task_dependencies_protected BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON public.task_dependencies
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_definition_write_guard();
GRANT SELECT,INSERT,UPDATE ON public.task_assignments TO epms_rbac_function_owner;
GRANT SELECT,INSERT ON public.task_dependencies TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_task_assignment(p_actor uuid,p_operation text,p_project uuid,p_task uuid,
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
        (p_operation='REASSIGN' AND v_task.lifecycle_status_code NOT IN ('TO_DO','IN_PROGRESS','RETURNED','ON_HOLD')) THEN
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
ALTER FUNCTION public.epms_task_assignment(uuid,text,uuid,uuid,bigint,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_assignment(uuid,text,uuid,uuid,bigint,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_assignment(uuid,text,uuid,uuid,bigint,uuid,text) TO epms_rbac_runtime;

CREATE FUNCTION public.epms_task_dependency_add(p_actor uuid,p_project uuid,p_task uuid,p_prerequisite uuid,
 p_version bigint) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
    v_project public.projects%ROWTYPE;
    v_task public.tasks%ROWTYPE;
    v_id uuid;
BEGIN
    IF current_setting('transaction_isolation') <> 'read committed' THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Task dependency requires Read Committed isolation';
    END IF;
    PERFORM pg_advisory_xact_lock(1832,12);
    SELECT d.* INTO v_project FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
        AND d.setup_status_code='FINALIZED' FOR UPDATE;
    IF NOT FOUND THEN
        PERFORM public.epms_project_record_denial(p_actor,'TASK_DEPENDENCY_ADD');
        RETURN NULL;
    END IF;
    SELECT t.* INTO v_task FROM public.tasks t WHERE t.project_id=p_project AND t.task_id=p_task
        AND NOT t.is_archived FOR UPDATE;
    IF NOT FOUND THEN
        PERFORM public.epms_project_record_denial(p_actor,'TASK_DEPENDENCY_ADD');
        RETURN NULL;
    END IF;
    IF NOT coalesce(public.epms_project_stage_team_ready(p_project,v_task.participation_id,'DEVELOPMENT'),false)
        OR NOT coalesce(public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE') OR
            (public.epms_project_stage_lead(p_actor,p_project,v_task.participation_id,'DEVELOPMENT') AND
             public.epms_project_role_allowed(p_actor,v_task.organization_id,'TEAM_LEAD','TASK_ASSIGN')),false)
        OR v_project.lifecycle_status_code NOT IN ('PLANNED','IN_PROGRESS') THEN
        PERFORM public.epms_project_record_denial(p_actor,'TASK_DEPENDENCY_ADD');
        RETURN NULL;
    END IF;
    IF p_version IS NULL OR p_version<>v_task.version THEN
        RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Task version';
    END IF;
    IF v_task.lifecycle_status_code<>'TO_DO' OR p_prerequisite IS NULL OR p_task=p_prerequisite
        OR NOT EXISTS(SELECT 1 FROM public.tasks t WHERE t.task_id=p_prerequisite AND t.project_id=p_project
            AND NOT t.is_archived AND t.lifecycle_status_code<>'CANCELLED') THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Invalid Task prerequisite';
    END IF;
    IF EXISTS(WITH RECURSIVE reachable(task_id) AS (
        SELECT p_prerequisite UNION SELECT d.depends_on_task_id FROM public.task_dependencies d
        JOIN reachable r ON r.task_id=d.task_id WHERE d.project_id=p_project)
        SELECT 1 FROM reachable WHERE task_id=p_task) THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Circular Task dependency';
    END IF;
    INSERT INTO public.task_dependencies(organization_id,project_id,task_id,depends_on_task_id,created_by_user_id)
        VALUES(v_task.organization_id,p_project,p_task,p_prerequisite,p_actor) RETURNING task_dependency_id INTO v_id;
    UPDATE public.tasks SET version=version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
        WHERE task_id=p_task;
    RETURN v_id;
END $$;
ALTER FUNCTION public.epms_task_dependency_add(uuid,uuid,uuid,uuid,bigint) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_dependency_add(uuid,uuid,uuid,uuid,bigint)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_dependency_add(uuid,uuid,uuid,uuid,bigint) TO epms_rbac_runtime;

CREATE FUNCTION public.epms_task_prerequisites_complete(p_task uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.tasks WHERE task_id=p_task AND NOT is_archived)
 AND NOT EXISTS(SELECT 1 FROM public.task_dependencies d JOIN public.tasks t ON t.task_id=d.depends_on_task_id
 WHERE d.task_id=p_task AND t.lifecycle_status_code<>'COMPLETED')
$$;
ALTER FUNCTION public.epms_task_prerequisites_complete(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_prerequisites_complete(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
