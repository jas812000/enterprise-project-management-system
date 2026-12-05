-- Protected dependency closure and historical queries.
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
 'TASK_HOLD','TASK_RESUME','TASK_CANCEL','TASK_DEPENDENCY_REMOVE','TASK_HISTORY_READ'));


ALTER TABLE public.task_dependencies ADD COLUMN removed_at timestamptz,
 ADD COLUMN removed_by_user_id uuid, ADD COLUMN removal_reason text,
 ADD CONSTRAINT fk_task_dependency_removal_actor FOREIGN KEY(organization_id,removed_by_user_id)
 REFERENCES public.users(organization_id,user_id),
 ADD CONSTRAINT ck_task_dependency_removal CHECK(CASE WHEN removed_at IS NULL THEN
 removed_by_user_id IS NULL AND removal_reason IS NULL ELSE removed_at>=created_at AND removed_by_user_id IS NOT NULL
 AND removal_reason IS NOT NULL AND length(btrim(removal_reason)) BETWEEN 1 AND 2000 END);
ALTER TABLE public.task_dependencies DROP CONSTRAINT task_dependencies_task_id_depends_on_task_id_key;
CREATE UNIQUE INDEX ux_task_dependency_current ON public.task_dependencies(task_id,depends_on_task_id)
 WHERE removed_at IS NULL;
DROP TRIGGER trg_task_dependencies_protected ON public.task_dependencies;
CREATE FUNCTION public.epms_task_dependency_guard() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user<>'epms_rbac_function_owner' OR TG_OP NOT IN ('INSERT','UPDATE') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Dependency mutation requires protected authority';
 END IF;
 IF TG_OP='UPDATE' AND (OLD.removed_at IS NOT NULL OR NEW.removed_at IS NULL
   OR (to_jsonb(OLD)-ARRAY['removed_at','removed_by_user_id','removal_reason']) IS DISTINCT FROM
      (to_jsonb(NEW)-ARRAY['removed_at','removed_by_user_id','removal_reason'])) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Dependency history permits closure only';
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.epms_task_dependency_guard() FROM PUBLIC,epms_app,epms_rbac_runtime;
CREATE TRIGGER trg_task_dependencies_protected BEFORE INSERT OR UPDATE OR DELETE ON public.task_dependencies
 FOR EACH ROW EXECUTE FUNCTION public.epms_task_dependency_guard();
CREATE TRIGGER trg_task_dependencies_no_truncate BEFORE TRUNCATE ON public.task_dependencies
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_foundation_closed();
GRANT UPDATE ON public.task_dependencies TO epms_rbac_function_owner;
GRANT SELECT ON public.task_status_history TO epms_rbac_function_owner;

CREATE OR REPLACE FUNCTION public.epms_task_dependency_add(p_actor uuid,p_project uuid,p_task uuid,p_prerequisite uuid,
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
        OR NOT ((v_project.lifecycle_status_code IN ('PLANNED','IN_PROGRESS') AND v_task.deficiency_event_id IS NULL)
            OR (v_project.lifecycle_status_code='RETURNED'
                AND public.epms_task_corrective_available(p_project,v_task.deficiency_event_id))) THEN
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
        JOIN reachable r ON r.task_id=d.task_id WHERE d.project_id=p_project AND d.removed_at IS NULL)
        SELECT 1 FROM reachable WHERE task_id=p_task) THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Circular Task dependency';
    END IF;
    INSERT INTO public.task_dependencies(organization_id,project_id,task_id,depends_on_task_id,created_by_user_id)
        VALUES(v_task.organization_id,p_project,p_task,p_prerequisite,p_actor) RETURNING task_dependency_id INTO v_id;
    UPDATE public.tasks SET version=version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
        WHERE task_id=p_task;
    RETURN v_id;
END $$;
CREATE OR REPLACE FUNCTION public.epms_task_prerequisites_complete(p_task uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.tasks WHERE task_id=p_task AND NOT is_archived)
 AND NOT EXISTS(SELECT 1 FROM public.task_dependencies d JOIN public.tasks t ON t.task_id=d.depends_on_task_id
 WHERE d.task_id=p_task AND d.removed_at IS NULL AND t.lifecycle_status_code<>'COMPLETED')
$$;

CREATE FUNCTION public.epms_task_dependency_remove(p_actor uuid,p_project uuid,p_task uuid,p_prerequisite uuid,
 p_version bigint,p_reason text) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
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
        PERFORM public.epms_project_record_denial(p_actor,'TASK_DEPENDENCY_REMOVE');
        RETURN NULL;
    END IF;
    SELECT t.* INTO v_task FROM public.tasks t WHERE t.project_id=p_project AND t.task_id=p_task
        AND NOT t.is_archived FOR UPDATE;
    IF NOT FOUND THEN
        PERFORM public.epms_project_record_denial(p_actor,'TASK_DEPENDENCY_REMOVE');
        RETURN NULL;
    END IF;
    IF NOT coalesce(public.epms_project_stage_team_ready(p_project,v_task.participation_id,'DEVELOPMENT'),false)
        OR NOT coalesce(public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE') OR
            (public.epms_project_stage_lead(p_actor,p_project,v_task.participation_id,'DEVELOPMENT') AND
             public.epms_project_role_allowed(p_actor,v_task.organization_id,'TEAM_LEAD','TASK_ASSIGN')),false)
        OR NOT ((v_project.lifecycle_status_code IN ('PLANNED','IN_PROGRESS') AND v_task.deficiency_event_id IS NULL)
            OR (v_project.lifecycle_status_code='RETURNED'
                AND public.epms_task_corrective_available(p_project,v_task.deficiency_event_id))) THEN
        PERFORM public.epms_project_record_denial(p_actor,'TASK_DEPENDENCY_REMOVE');
        RETURN NULL;
    END IF;
    IF p_version IS NULL OR p_version<>v_task.version THEN
        RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Task version';
    END IF;
    IF v_task.lifecycle_status_code<>'TO_DO' OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 2000 THEN
        RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Dependency removal requires unstarted Task and explanation';
    END IF;
    UPDATE public.task_dependencies SET removed_at=clock_timestamp(),removed_by_user_id=p_actor,
        removal_reason=btrim(p_reason) WHERE project_id=p_project AND task_id=p_task
        AND depends_on_task_id=p_prerequisite AND removed_at IS NULL RETURNING task_dependency_id INTO v_id;
    IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Active prerequisite not found'; END IF;
    UPDATE public.tasks SET version=version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp() WHERE task_id=p_task;
    RETURN v_id;
END $$;

ALTER FUNCTION public.epms_task_dependency_remove(uuid,uuid,uuid,uuid,bigint,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_dependency_remove(uuid,uuid,uuid,uuid,bigint,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_dependency_remove(uuid,uuid,uuid,uuid,bigint,text) TO epms_rbac_runtime;

CREATE FUNCTION public.epms_task_history(p_actor uuid,p_project uuid,p_task uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_task public.tasks%ROWTYPE; v_management boolean;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT t.* INTO v_task FROM public.tasks t JOIN public.projects p ON p.project_id=t.project_id
 WHERE t.task_id=p_task AND t.project_id=p_project AND NOT t.is_archived AND NOT p.is_archived
 AND p.setup_status_code='FINALIZED';
 v_management:=coalesce(public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ') OR
  public.epms_project_stage_lead(p_actor,p_project,v_task.participation_id,'DEVELOPMENT'),false);
 IF v_task.task_id IS NULL OR NOT (v_management OR coalesce(public.epms_project_stage_member(
  p_actor,p_project,v_task.participation_id,'DEVELOPMENT'),false)) THEN
  PERFORM public.epms_project_record_denial(p_actor,'TASK_HISTORY_READ'); RETURN NULL;
 END IF;
 RETURN jsonb_build_object('taskId',p_task,
  'assignments',(SELECT coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.assignment_period_number),'[]'::jsonb)
    FROM public.task_assignments a WHERE a.task_id=p_task AND (v_management OR a.user_id=p_actor)),
  'statuses',(SELECT coalesce(jsonb_agg(to_jsonb(h) ORDER BY h.changed_at,h.task_status_history_id),'[]'::jsonb)
    FROM public.task_status_history h WHERE h.task_id=p_task AND v_management),
  'definitions',(SELECT coalesce(jsonb_agg(to_jsonb(h) ORDER BY h.version),'[]'::jsonb)
    FROM public.task_definition_history h WHERE h.task_id=p_task AND v_management),
  'dependencies',(SELECT coalesce(jsonb_agg(to_jsonb(d) ORDER BY d.created_at,d.task_dependency_id),'[]'::jsonb)
    FROM public.task_dependencies d JOIN public.tasks t ON t.task_id=d.depends_on_task_id
    WHERE d.task_id=p_task AND (v_management AND public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
      OR public.epms_project_stage_member(p_actor,p_project,t.participation_id,'DEVELOPMENT'))))::text;
END $$;

ALTER FUNCTION public.epms_task_history(uuid,uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_history(uuid,uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_history(uuid,uuid,uuid) TO epms_rbac_runtime;
