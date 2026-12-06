-- Protected Task definition operations. Assignment and lifecycle commands follow separately.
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
 'PROJECT_CALENDAR_READ','PROJECT_CALENDAR_SCHEDULE','PROJECT_CALENDAR_CANCEL','TASK_CREATE','TASK_UPDATE','TASK_READ'));

CREATE TABLE public.task_definition_history (
    event_id uuid PRIMARY KEY DEFAULT uuidv7(),
    organization_id uuid NOT NULL,
    task_id uuid NOT NULL,
    actor_user_id uuid NOT NULL,
    version bigint NOT NULL,
    snapshot jsonb NOT NULL,
    occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE(task_id,version),
    FOREIGN KEY(organization_id,task_id) REFERENCES public.tasks(organization_id,task_id),
    FOREIGN KEY(organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
REVOKE ALL ON TABLE public.task_definition_history
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_bootstrap_owner,
 epms_auth_function_owner,epms_attachment_scanner,epms_rbac_function_owner;
GRANT SELECT,INSERT ON public.task_definition_history TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_task_definition_write_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    IF current_user <> 'epms_rbac_function_owner' OR TG_OP NOT IN ('INSERT','UPDATE') THEN
        RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Task mutation requires protected authority';
    END IF;
    IF TG_TABLE_NAME <> 'tasks' AND TG_OP <> 'INSERT' THEN
        RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Task history is immutable';
    END IF;
    RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION public.epms_task_definition_write_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
DROP TRIGGER trg_tasks_closed ON public.tasks;
DROP TRIGGER trg_task_status_history_closed ON public.task_status_history;
CREATE TRIGGER trg_tasks_protected BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON public.tasks
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_definition_write_guard();
CREATE TRIGGER trg_task_status_history_protected BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
 ON public.task_status_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_definition_write_guard();
CREATE TRIGGER trg_task_definition_history_protected BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
 ON public.task_definition_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_definition_write_guard();
GRANT SELECT,INSERT,UPDATE ON public.tasks TO epms_rbac_function_owner;
GRANT INSERT ON public.task_status_history TO epms_rbac_function_owner;
GRANT SELECT ON public.task_priorities TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_task_project_dates_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
    IF NEW.start_date IS NOT DISTINCT FROM OLD.start_date AND NEW.end_date IS NOT DISTINCT FROM OLD.end_date THEN
        RETURN NEW;
    END IF;
    IF current_setting('transaction_isolation') <> 'read committed' THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project rescheduling requires Read Committed isolation';
    END IF;
    IF EXISTS(SELECT 1 FROM public.tasks t WHERE t.project_id=NEW.project_id
        AND (NEW.start_date IS NULL OR NEW.end_date IS NULL OR NOT isfinite(NEW.start_date)
          OR NOT isfinite(NEW.end_date) OR t.start_date<NEW.start_date OR t.due_date>NEW.end_date)) THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Task schedule outside Project dates';
    END IF;
    RETURN NEW;
END $$;
ALTER FUNCTION public.epms_task_project_dates_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_project_dates_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
CREATE TRIGGER trg_project_task_dates BEFORE UPDATE OF start_date,end_date ON public.projects
 FOR EACH ROW EXECUTE FUNCTION public.epms_task_project_dates_guard();

CREATE FUNCTION public.epms_task_definition(p_actor uuid,p_operation text,p_project uuid,p_task uuid,
 p_participation uuid,p_version bigint,p_title text,p_description text,p_priority text,p_start date,p_due date)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
    v_project public.projects%ROWTYPE;
    v_task public.tasks%ROWTYPE;
    v_participation uuid;
    v_priority text;
    v_allowed boolean;
BEGIN
    IF p_operation IS NULL OR p_operation NOT IN ('CREATE','UPDATE','READ') THEN
        RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Task operation';
    END IF;
    IF current_setting('transaction_isolation') <> 'read committed' THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Task operation requires Read Committed isolation';
    END IF;
    PERFORM pg_advisory_xact_lock(1832,12);
    SELECT d.* INTO v_project FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
        AND d.setup_status_code='FINALIZED' FOR UPDATE;
    IF NOT FOUND THEN
        PERFORM public.epms_project_record_denial(p_actor,'TASK_'||p_operation);
        RETURN NULL;
    END IF;
    IF p_operation='CREATE' THEN
        v_participation:=p_participation;
    ELSE
        SELECT t.* INTO v_task FROM public.tasks t WHERE t.project_id=p_project AND t.task_id=p_task
            AND NOT t.is_archived FOR UPDATE;
        IF NOT FOUND THEN
            PERFORM public.epms_project_record_denial(p_actor,'TASK_'||p_operation);
            RETURN NULL;
        END IF;
        v_participation:=v_task.participation_id;
    END IF;
    IF p_operation='READ' THEN
        v_allowed:=public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
            OR public.epms_project_stage_member(p_actor,p_project,v_participation,'DEVELOPMENT');
    ELSE
        v_allowed:=public.epms_project_stage_team_ready(p_project,v_participation,'DEVELOPMENT')
            AND v_participation IS NOT NULL AND (
                public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
                OR (public.epms_project_stage_lead(p_actor,p_project,v_participation,'DEVELOPMENT')
                    AND public.epms_project_role_allowed(p_actor,v_project.organization_id,'TEAM_LEAD','TASK_ASSIGN')))
            AND v_project.lifecycle_status_code IN ('PLANNED','IN_PROGRESS');
    END IF;
    IF NOT coalesce(v_allowed,false) THEN
        PERFORM public.epms_project_record_denial(p_actor,'TASK_'||p_operation);
        RETURN NULL;
    END IF;
    IF p_operation='READ' THEN
        RETURN to_jsonb(v_task)::text;
    END IF;
    IF p_operation='CREATE' AND (p_task IS NOT NULL OR p_version IS NOT NULL) THEN
        RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Task creation identifiers';
    END IF;
    IF p_operation='UPDATE' THEN
        IF p_version IS NULL OR p_version<>v_task.version THEN
            RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Task version';
        END IF;
        IF v_task.lifecycle_status_code IN ('COMPLETED','CANCELLED','IN_REVIEW','ON_HOLD')
            OR (p_participation IS NOT NULL AND p_participation<>v_task.participation_id) THEN
            RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Task definition change conflicts with current state';
        END IF;
    END IF;
    v_priority:=CASE WHEN p_operation='CREATE' THEN coalesce(p_priority,'MEDIUM') ELSE p_priority END;
    IF p_title IS NULL OR p_title !~ '[^[:space:]]' OR length(btrim(p_title))>200
        OR length(p_description)>10000 OR v_priority IS NULL
        OR NOT EXISTS(SELECT 1 FROM public.task_priorities q WHERE q.code=v_priority AND q.is_active)
        OR p_start IS NULL OR p_due IS NULL OR NOT isfinite(p_start) OR NOT isfinite(p_due) OR p_start>p_due
        OR v_project.start_date IS NULL OR v_project.end_date IS NULL
        OR NOT isfinite(v_project.start_date) OR NOT isfinite(v_project.end_date)
        OR p_start<v_project.start_date OR p_due>v_project.end_date THEN
        RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Task definition or schedule';
    END IF;
    IF p_operation='CREATE' THEN
        INSERT INTO public.tasks(organization_id,project_id,participation_id,created_by_user_id,updated_by_user_id,
            title,description,priority_code,start_date,due_date)
        VALUES(v_project.organization_id,p_project,v_participation,p_actor,p_actor,btrim(p_title),p_description,
            v_priority,p_start,p_due) RETURNING * INTO v_task;
        INSERT INTO public.task_status_history(organization_id,task_id,new_status_code,changed_by_user_id)
        VALUES(v_task.organization_id,v_task.task_id,'TO_DO',p_actor);
    ELSE
        UPDATE public.tasks t SET title=btrim(p_title),description=p_description,priority_code=v_priority,
            start_date=p_start,due_date=p_due,updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=t.version+1
        WHERE t.task_id=v_task.task_id RETURNING t.* INTO v_task;
    END IF;
    INSERT INTO public.task_definition_history(organization_id,task_id,actor_user_id,version,snapshot)
    VALUES(v_task.organization_id,v_task.task_id,p_actor,v_task.version,to_jsonb(v_task));
    RETURN to_jsonb(v_task)::text;
END $$;
ALTER FUNCTION public.epms_task_definition(uuid,text,uuid,uuid,uuid,bigint,text,text,text,date,date)
 OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_definition(uuid,text,uuid,uuid,uuid,bigint,text,text,text,date,date)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_definition(uuid,text,uuid,uuid,uuid,bigint,text,text,text,date,date)
 TO epms_rbac_runtime;
