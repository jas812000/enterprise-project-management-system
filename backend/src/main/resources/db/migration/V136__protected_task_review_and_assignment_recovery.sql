-- Scoped reviewer delegation and exceptional assignment recovery.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.task_reviewer_delegation_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,project_id uuid NOT NULL,participation_id uuid NOT NULL,
 team_function_code varchar(50) NOT NULL DEFAULT 'DEVELOPMENT' CHECK(team_function_code='DEVELOPMENT'),
 reviewer_user_id uuid NOT NULL,actor_user_id uuid NOT NULL,
 operation_code text NOT NULL CHECK(operation_code IN ('GRANT','REVOKE')),
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 2000),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(organization_id,project_id,participation_id,team_function_code)
  REFERENCES public.project_team_participations(organization_id,project_id,participation_id,team_function_code),
 FOREIGN KEY(organization_id,reviewer_user_id) REFERENCES public.users(organization_id,user_id),
 FOREIGN KEY(organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE INDEX ix_task_reviewer_scope ON public.task_reviewer_delegation_history
 (participation_id,reviewer_user_id,occurred_at DESC,event_id DESC);
REVOKE ALL ON public.task_reviewer_delegation_history FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_bootstrap_owner,epms_auth_function_owner,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.task_reviewer_delegation_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_task_reviewer_history_protected BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
 ON public.task_reviewer_delegation_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_definition_write_guard();
CREATE FUNCTION public.epms_task_delegated_reviewer(p_actor uuid,p_project uuid,p_participation uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM (SELECT * FROM public.task_reviewer_delegation_history h
  WHERE h.project_id=p_project AND h.participation_id=p_participation AND h.reviewer_user_id=p_actor
  ORDER BY h.occurred_at DESC,h.event_id DESC LIMIT 1) h
 WHERE h.operation_code='GRANT'
  AND public.epms_project_stage_member(p_actor,p_project,p_participation,'DEVELOPMENT')
  AND public.epms_project_role_allowed(p_actor,h.organization_id,'MEMBER','TASK_UPDATE_ASSIGNED')
  AND public.epms_project_stage_lead(h.actor_user_id,p_project,p_participation,'DEVELOPMENT')
  AND public.epms_project_role_allowed(h.actor_user_id,h.organization_id,'TEAM_LEAD','TASK_ASSIGN')
  AND EXISTS(SELECT 1 FROM public.team_memberships m JOIN public.project_team_participations p
    ON p.team_id=m.team_id WHERE p.participation_id=p_participation AND m.user_id=p_actor
    AND m.left_at IS NULL AND m.joined_at<=h.occurred_at)
  AND EXISTS(SELECT 1 FROM public.team_leadership_assignments l JOIN public.project_team_participations p
    ON p.team_id=l.team_id WHERE p.participation_id=p_participation AND l.user_id=h.actor_user_id
    AND l.ended_at IS NULL AND l.assigned_at<=h.occurred_at)
  AND EXISTS(SELECT 1 FROM public.security_user_roles r JOIN public.security_roles sr USING(role_id)
    WHERE r.user_id=p_actor AND sr.code='MEMBER' AND sr.is_active AND r.revoked_at IS NULL
    AND r.valid_from<=h.occurred_at AND (r.valid_until IS NULL OR r.valid_until>clock_timestamp())))
$$;

ALTER FUNCTION public.epms_task_delegated_reviewer(uuid,uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_delegated_reviewer(uuid,uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;

CREATE FUNCTION public.epms_task_reviewer_command(p_actor uuid,p_project uuid,p_participation uuid,
 p_operation text,p_reviewer uuid,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_event public.task_reviewer_delegation_history%ROWTYPE;
BEGIN
 IF p_operation IS NULL OR p_operation NOT IN ('GRANT','REVOKE') OR p_reviewer IS NULL OR p_reason IS NULL
  OR length(btrim(p_reason)) NOT BETWEEN 1 AND 2000 OR p_actor=p_reviewer THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid reviewer delegation';
 END IF;
 IF current_setting('transaction_isolation')<>'read committed' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Reviewer delegation requires Read Committed isolation'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT p.organization_id INTO v_org FROM public.project_team_participations p JOIN public.projects d USING(project_id)
 WHERE p.project_id=p_project AND p.participation_id=p_participation AND p.ended_at IS NULL
  AND p.team_function_code='DEVELOPMENT' AND NOT d.is_archived AND d.setup_status_code='FINALIZED'
  AND d.lifecycle_status_code IN ('PLANNED','IN_PROGRESS','RETURNED','ON_HOLD');
 IF v_org IS NULL OR NOT public.epms_project_stage_lead(p_actor,p_project,p_participation,'DEVELOPMENT')
  OR NOT public.epms_project_role_allowed(p_actor,v_org,'TEAM_LEAD','TASK_ASSIGN') THEN
  PERFORM public.epms_project_record_denial(p_actor,'TASK_ASSIGN'); RETURN NULL;
 END IF;
 IF p_operation='GRANT' AND (NOT public.epms_project_stage_member(p_reviewer,p_project,p_participation,'DEVELOPMENT')
  OR NOT public.epms_project_role_allowed(p_reviewer,v_org,'MEMBER','TASK_UPDATE_ASSIGNED')) THEN
  PERFORM public.epms_project_record_denial(p_actor,'TASK_ASSIGN'); RETURN NULL;
 END IF;
 IF (p_operation='GRANT' AND public.epms_task_delegated_reviewer(p_reviewer,p_project,p_participation))
  OR (p_operation='REVOKE' AND NOT EXISTS(SELECT 1 FROM (SELECT operation_code
   FROM public.task_reviewer_delegation_history WHERE participation_id=p_participation AND reviewer_user_id=p_reviewer
   ORDER BY occurred_at DESC,event_id DESC LIMIT 1) last_event WHERE operation_code='GRANT')) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Reviewer delegation already in requested state';
 END IF;
 INSERT INTO public.task_reviewer_delegation_history(organization_id,project_id,participation_id,reviewer_user_id,
  actor_user_id,operation_code,reason) VALUES(v_org,p_project,p_participation,p_reviewer,p_actor,p_operation,btrim(p_reason))
 RETURNING * INTO v_event;
 RETURN to_jsonb(v_event)::text;
END $$;

ALTER FUNCTION public.epms_task_reviewer_command(uuid,uuid,uuid,text,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_reviewer_command(uuid,uuid,uuid,text,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_reviewer_command(uuid,uuid,uuid,text,uuid,text) TO epms_rbac_runtime;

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
        v_allowed:=(v_lead OR public.epms_task_delegated_reviewer(p_actor,p_project,v_task.participation_id))
            AND v_eligible AND v_execution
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
    v_recovery boolean;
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
                AND public.epms_task_corrective_available(p_project,v_task.deficiency_event_id))
            OR (v_project.lifecycle_status_code='ON_HOLD' AND p_operation='REASSIGN')) THEN
        PERFORM public.epms_project_record_denial(p_actor,'TASK_'||p_operation);
        RETURN NULL;
    END IF;
    IF p_version IS NULL OR p_version<>v_task.version THEN
        RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Task version';
    END IF;
    SELECT a.* INTO v_current FROM public.task_assignments a WHERE a.task_id=p_task AND a.unassigned_at IS NULL
        FOR UPDATE;
    v_recovery:=v_current.task_assignment_id IS NULL AND EXISTS(
        SELECT 1 FROM public.task_assignments a WHERE a.task_id=p_task
        AND a.assignment_period_number=(SELECT max(x.assignment_period_number) FROM public.task_assignments x
            WHERE x.task_id=p_task) AND a.end_reason_code IN ('SECURITY_INELIGIBILITY','TEAM_REPLACEMENT'));
    IF (p_operation IN ('ASSIGN','SELECT') AND (v_task.lifecycle_status_code<>'TO_DO' OR v_recovery)) OR
        (p_operation='REASSIGN' AND (v_task.lifecycle_status_code IN ('COMPLETED','CANCELLED') OR
         (NOT v_recovery AND (v_task.lifecycle_status_code='IN_REVIEW' OR
          (v_task.lifecycle_status_code='ON_HOLD' AND v_task.resume_status_code='IN_REVIEW'))))) THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Assignment conflicts with Task state';
    END IF;
    IF p_operation='REASSIGN' THEN
        IF (v_current.task_assignment_id IS NULL AND NOT v_recovery) OR coalesce(v_current.user_id=v_target,false) OR p_comment IS NULL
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
    IF v_recovery AND v_task.lifecycle_status_code='IN_REVIEW' THEN
        INSERT INTO public.task_status_history(organization_id,task_id,previous_status_code,new_status_code,
            changed_by_user_id,reason_code,comment) VALUES(v_task.organization_id,p_task,'IN_REVIEW','RETURNED',
            p_actor,'ASSIGNMENT_RECOVERY',btrim(p_comment));
    END IF;
    UPDATE public.tasks SET version=version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp(),
        lifecycle_status_code=CASE WHEN v_recovery AND v_task.lifecycle_status_code='IN_REVIEW'
            THEN 'RETURNED' ELSE v_task.lifecycle_status_code END,
        resume_status_code=CASE WHEN v_recovery AND v_task.resume_status_code='IN_REVIEW'
            THEN 'RETURNED' ELSE v_task.resume_status_code END
        WHERE task_id=p_task;
    IF v_recovery AND v_task.resume_status_code='IN_REVIEW' THEN
        INSERT INTO public.task_definition_history(organization_id,task_id,actor_user_id,version,snapshot)
            SELECT organization_id,task_id,p_actor,version,to_jsonb(t) FROM public.tasks t WHERE t.task_id=p_task;
    END IF;
    RETURN to_jsonb(v_new)::text;
END $$;
