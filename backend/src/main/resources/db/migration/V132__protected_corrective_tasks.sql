-- Corrective Task ownership and Project review boundaries.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.tasks ADD COLUMN deficiency_event_id uuid REFERENCES public.project_returned_history(event_id);
CREATE INDEX ix_task_deficiency ON public.tasks(deficiency_event_id) WHERE deficiency_event_id IS NOT NULL;

CREATE FUNCTION public.epms_task_corrective_available(p_project uuid,p_event uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.project_returned_history h
  WHERE h.event_id=p_event AND h.project_id=p_project AND h.operation_code='DEFICIENCY'
   AND h.review_id=public.epms_project_current_final_review(p_project)
   AND (SELECT x.operation_code FROM public.project_returned_history x
     WHERE x.project_id=p_project AND x.review_id=h.review_id AND x.deficiency_id=h.deficiency_id
     ORDER BY x.project_version DESC LIMIT 1) IN ('DEFICIENCY','REJECT'))
$$;

ALTER FUNCTION public.epms_task_corrective_available(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_corrective_available(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
CREATE FUNCTION public.epms_task_definition_linked(p_actor uuid,p_operation text,p_project uuid,p_task uuid,
 p_participation uuid,p_version bigint,p_title text,p_description text,p_priority text,p_start date,p_due date,p_deficiency uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
    v_project public.projects%ROWTYPE;
    v_task public.tasks%ROWTYPE;
    v_participation uuid;
    v_priority text;
    v_allowed boolean;
    v_event uuid;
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
        IF p_deficiency IS NOT NULL THEN
            SELECT h.event_id INTO v_event FROM public.project_returned_history h
                WHERE h.project_id=p_project AND h.deficiency_id=p_deficiency AND h.operation_code='DEFICIENCY';
        END IF;
    ELSE
        SELECT t.* INTO v_task FROM public.tasks t WHERE t.project_id=p_project AND t.task_id=p_task
            AND NOT t.is_archived FOR UPDATE;
        IF NOT FOUND THEN
            PERFORM public.epms_project_record_denial(p_actor,'TASK_'||p_operation);
            RETURN NULL;
        END IF;
        v_participation:=v_task.participation_id;
        v_event:=v_task.deficiency_event_id;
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
            AND ((v_project.lifecycle_status_code IN ('PLANNED','IN_PROGRESS') AND v_event IS NULL
                  AND p_deficiency IS NULL)
              OR (v_project.lifecycle_status_code='RETURNED'
                  AND public.epms_task_corrective_available(p_project,v_event)));
    END IF;
    IF NOT coalesce(v_allowed,false) THEN
        PERFORM public.epms_project_record_denial(p_actor,'TASK_'||p_operation);
        RETURN NULL;
    END IF;
    IF p_operation='READ' THEN
        RETURN to_jsonb(v_task)::text;
    END IF;
    IF p_operation<>'CREATE' AND p_deficiency IS NOT NULL THEN
        RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Unexpected deficiency identifier';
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
            title,description,priority_code,start_date,due_date,deficiency_event_id)
        VALUES(v_project.organization_id,p_project,v_participation,p_actor,p_actor,btrim(p_title),p_description,
            v_priority,p_start,p_due,v_event) RETURNING * INTO v_task;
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
ALTER FUNCTION public.epms_task_definition_linked(uuid,text,uuid,uuid,uuid,bigint,text,text,text,date,date,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_definition_linked(uuid,text,uuid,uuid,uuid,bigint,text,text,text,date,date,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_definition_linked(uuid,text,uuid,uuid,uuid,bigint,text,text,text,date,date,uuid) TO epms_rbac_runtime;

CREATE OR REPLACE FUNCTION public.epms_task_definition(p_actor uuid,p_operation text,p_project uuid,p_task uuid,
 p_participation uuid,p_version bigint,p_title text,p_description text,p_priority text,p_start date,p_due date)
RETURNS text LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_task_definition_linked(p_actor,p_operation,p_project,p_task,p_participation,p_version,
  p_title,p_description,p_priority,p_start,p_due,NULL)
$$;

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
        OR NOT ((v_project.lifecycle_status_code IN ('PLANNED','IN_PROGRESS') AND v_task.deficiency_event_id IS NULL)
            OR (v_project.lifecycle_status_code='RETURNED'
                AND public.epms_task_corrective_available(p_project,v_task.deficiency_event_id))) THEN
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

CREATE OR REPLACE FUNCTION public.epms_task_lifecycle(p_actor uuid,p_project uuid,p_task uuid,p_operation text,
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
    v_execution boolean;
    v_planning boolean;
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
    v_execution:=(v_project.lifecycle_status_code='IN_PROGRESS' AND v_task.deficiency_event_id IS NULL)
        OR (v_project.lifecycle_status_code='RETURNED'
            AND public.epms_task_corrective_available(p_project,v_task.deficiency_event_id));
    v_planning:=v_execution OR (v_project.lifecycle_status_code='PLANNED' AND v_task.deficiency_event_id IS NULL);
    IF p_operation IN ('START','SUBMIT','RESTART') THEN
        v_allowed:=v_worker AND v_execution;
    ELSIF p_operation IN ('APPROVE','RETURN') THEN
        v_allowed:=v_lead AND v_eligible AND v_execution
            AND NOT EXISTS(SELECT 1 FROM public.task_assignments a WHERE a.task_id=p_task AND a.user_id=p_actor);
    ELSE
        v_allowed:=(v_manager OR v_lead) AND v_planning;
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
        OR NOT v_execution OR NOT public.epms_task_prerequisites_complete(p_task)) THEN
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

-- Project lifecycle changes share the existing governance transaction lock.
CREATE FUNCTION public.epms_task_project_review_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF (OLD.lifecycle_status_code='IN_PROGRESS' AND NEW.lifecycle_status_code='IN_REVIEW')
    OR (OLD.lifecycle_status_code='RETURNED' AND NEW.lifecycle_status_code='IN_PROGRESS') THEN
  IF EXISTS(SELECT 1 FROM public.tasks t WHERE t.project_id=NEW.project_id
     AND t.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED')) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Outstanding Tasks prevent Project transition';
  END IF;
 END IF;
 RETURN NEW;
END $$;

ALTER FUNCTION public.epms_task_project_review_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_project_review_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;

CREATE TRIGGER trg_project_task_review_guard BEFORE UPDATE OF lifecycle_status_code ON public.projects
 FOR EACH ROW EXECUTE FUNCTION public.epms_task_project_review_guard();

-- Completion never verifies a deficiency. Submission and independent verification remain explicit.
CREATE FUNCTION public.epms_task_correction_evidence_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF NEW.operation_code IN ('SUBMIT','VERIFY') AND EXISTS(
  SELECT 1 FROM public.tasks t JOIN public.project_returned_history h ON h.event_id=t.deficiency_event_id
  WHERE h.project_id=NEW.project_id AND h.review_id=NEW.review_id AND h.deficiency_id=NEW.deficiency_id
   AND t.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED')) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Outstanding corrective Tasks prevent deficiency evidence decision';
 END IF;
 RETURN NEW;
END $$;

ALTER FUNCTION public.epms_task_correction_evidence_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_correction_evidence_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;

CREATE TRIGGER trg_task_correction_evidence_guard BEFORE INSERT ON public.project_returned_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_task_correction_evidence_guard();

-- Reject the initial final-review request too, not just entry into IN_REVIEW.
CREATE FUNCTION public.epms_task_final_request_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF NEW.operation_code='REQUEST' AND EXISTS(SELECT 1 FROM public.tasks t WHERE t.project_id=NEW.project_id
    AND t.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED')) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Outstanding Tasks prevent final Project review request';
 END IF;
 RETURN NEW;
END $$;

ALTER FUNCTION public.epms_task_final_request_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_final_request_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;

CREATE TRIGGER trg_task_final_request_guard BEFORE INSERT ON public.project_final_review_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_task_final_request_guard();
