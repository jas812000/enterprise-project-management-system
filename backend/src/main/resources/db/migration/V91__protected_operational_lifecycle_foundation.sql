-- B6.2: protected lifecycle command foundation. Existing V71 publication remains unchanged.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.project_status_history ADD COLUMN previous_version bigint,
 ADD COLUMN project_version bigint, ADD COLUMN operation_code text,
 ADD COLUMN saved_resume_status_code varchar(50) REFERENCES public.project_lifecycle_statuses(code);
ALTER TABLE public.project_status_history ADD CONSTRAINT ck_project_operational_status_history CHECK (
 (previous_status_code IS NULL AND previous_version IS NULL AND project_version IS NULL
  AND operation_code IS NULL AND saved_resume_status_code IS NULL)
 OR (previous_status_code IS NOT NULL AND previous_version IS NOT NULL AND previous_version>=0
  AND project_version IS NOT NULL AND project_version=previous_version+1
  AND operation_code IS NOT NULL AND operation_code IN ('START','HOLD','RESUME','CANCEL','SECURITY_HOLD','TEAM_HOLD')
  AND changed_by_user_id IS NOT NULL AND reason_code IS NOT NULL AND comment IS NOT NULL
  AND length(btrim(comment)) BETWEEN 1 AND 500));
CREATE UNIQUE INDEX ux_project_operational_status_version ON public.project_status_history(project_id,project_version)
 WHERE project_version IS NOT NULL;
GRANT SELECT ON public.project_status_history,public.project_hold_reasons,public.project_cancellation_reasons
 TO epms_rbac_function_owner;
GRANT UPDATE (resume_status_code,cancelled_at,cancelled_by_user_id,cancellation_reason_code,cancellation_comment)
 ON public.projects TO epms_rbac_function_owner;
ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE','CRITERIA_READ','CRITERIA_SAVE','APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM',
 'RECIPIENT_DESIGNATE','CRITERIA_AGREEMENT','CRITERIA_VERIFICATION','SCHEDULE_REMOVE','READINESS_READ','FINALIZE',
 'EXTERNAL_EVIDENCE_RECORD','EXTERNAL_EVIDENCE_READ','EXTERNAL_EVIDENCE_REVIEW','EXTERNAL_EVIDENCE_SUPERSEDE',
 'FINALIZED_PROJECT_READ','REPLACE_PM','PAD_APPOINTMENT_READ','REPLACE_PAD','ALTERNATE_READ','ALTERNATE_CHANGE','EMERGENCY_SUCCESSION','REMOVE_TEAM','REPLACE_TEAM','TEAM_JOIN_PROJECT_CONFLICT','LIFECYCLE_START','LIFECYCLE_HOLD','LIFECYCLE_RESUME','LIFECYCLE_CANCEL',
 'INTERIM_REQUEST','INTERIM_ASSIGN','INTERIM_COMPLETE','INTERIM_READ'));

-- Recheck current execution-stage eligibility; later PAD/acceptance prerequisites remain stage-specific.
CREATE FUNCTION public.epms_project_execution_ready(p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.projects d WHERE d.project_id=p_project
  AND d.setup_status_code='FINALIZED' AND NOT d.is_archived
  AND public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE')
  AND EXISTS (SELECT 1 FROM public.project_finalization_history f WHERE f.project_id=p_project)
  AND EXISTS (SELECT 1 FROM public.project_team_participations p WHERE p.project_id=p_project
   AND p.team_function_code='DEVELOPMENT' AND p.ended_at IS NULL AND p.assigned_at<=clock_timestamp())
  AND NOT EXISTS (SELECT 1 FROM public.project_team_participations p
   LEFT JOIN public.project_team_classifications c ON c.classification_id=p.classification_id
    AND c.organization_id=p.organization_id AND c.team_id=p.team_id AND c.team_function_code=p.team_function_code
    AND c.ended_at IS NULL WHERE p.project_id=p_project AND p.team_function_code='DEVELOPMENT'
    AND p.ended_at IS NULL AND (c.classification_id IS NULL OR p.assigned_at>clock_timestamp()
     OR NOT public.epms_project_team_eligible(p.team_id,d.organization_id)))
  AND NOT EXISTS (SELECT 1 FROM public.project_team_participations p
   JOIN public.project_team_participations q ON q.project_id=p.project_id AND q.ended_at IS NULL
    AND q.team_function_code IN ('REVIEW','RETURN_ASSESSMENT')
   JOIN public.team_memberships a ON a.team_id=p.team_id AND a.left_at IS NULL
   JOIN public.team_memberships b ON b.team_id=q.team_id AND b.left_at IS NULL AND a.user_id=b.user_id
   WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.team_function_code='DEVELOPMENT'))
$$;
ALTER FUNCTION public.epms_project_execution_ready(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_execution_ready(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

-- Candidate authority: scoped PM start/hold/resume, ORG_ADMIN cancellation;
-- cancellation and hold authority must be ratified before persistent deployment.
CREATE FUNCTION public.epms_project_lifecycle_authorized(p_actor uuid,p_project uuid,p_operation text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
  AND d.setup_status_code='FINALIZED' AND CASE p_operation
  WHEN 'CANCEL' THEN public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ')
  WHEN 'SECURITY_HOLD' THEN d.project_manager_user_id IS NULL
  WHEN 'TEAM_HOLD' THEN d.lifecycle_status_code='IN_PROGRESS' AND NOT public.epms_project_execution_ready(p_project)
  WHEN 'START' THEN public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
  WHEN 'HOLD' THEN public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
  WHEN 'RESUME' THEN public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
  ELSE false END)
$$;
ALTER FUNCTION public.epms_project_lifecycle_authorized(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_lifecycle_authorized(uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

CREATE FUNCTION public.epms_project_operational_event_valid(p_project uuid,p_actor uuid,p_operation text,
 p_source text,p_target text,p_resume text,p_reason text,p_comment text) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT COALESCE(public.epms_project_lifecycle_authorized(p_actor,p_project,p_operation)
  AND length(btrim(p_comment)) BETWEEN 1 AND 500 AND
  public.epms_project_transition_allowed(p_source,p_target,p_resume) AND CASE p_operation
  WHEN 'START' THEN p_source='PLANNED' AND p_target='IN_PROGRESS' AND p_reason='STARTED'
   AND public.epms_project_execution_ready(p_project)
  WHEN 'HOLD' THEN p_source<>'ON_HOLD' AND p_target='ON_HOLD' AND EXISTS (
   SELECT 1 FROM public.project_hold_reasons WHERE code=p_reason AND is_active)
  WHEN 'SECURITY_HOLD' THEN p_source<>'ON_HOLD' AND p_target='ON_HOLD' AND p_reason='SECURITY_RESTRICTION'
  WHEN 'TEAM_HOLD' THEN p_source='IN_PROGRESS' AND p_target='ON_HOLD' AND p_reason='RESOURCE_UNAVAILABLE'
  WHEN 'RESUME' THEN p_source='ON_HOLD' AND p_target=p_resume AND p_reason='RESUMED'
   AND p_resume IN ('PLANNED','IN_PROGRESS') AND public.epms_project_execution_ready(p_project)
  WHEN 'CANCEL' THEN p_target='CANCELLED' AND EXISTS (
   SELECT 1 FROM public.project_cancellation_reasons WHERE code=p_reason AND is_active)
  ELSE false END,false)
$$;
ALTER FUNCTION public.epms_project_operational_event_valid(uuid,uuid,text,text,text,text,text,text)
 OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_operational_event_valid(uuid,uuid,text,text,text,text,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE OR REPLACE FUNCTION public.epms_project_initial_status_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user<>'epms_rbac_function_owner' THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project status history requires protected operation';
 END IF;
 IF TG_LEVEL='STATEMENT' THEN RETURN NULL; END IF;
 IF NEW.previous_status_code IS NOT NULL THEN
  IF NOT EXISTS (SELECT 1 FROM public.projects d WHERE d.project_id=NEW.project_id
   AND d.organization_id=NEW.organization_id AND d.lifecycle_status_code=NEW.previous_status_code
   AND d.version=NEW.previous_version AND NEW.project_version=d.version+1
   AND NEW.saved_resume_status_code IS NOT DISTINCT FROM CASE WHEN NEW.new_status_code='ON_HOLD'
    THEN d.lifecycle_status_code ELSE d.resume_status_code END
   AND public.epms_project_operational_event_valid(d.project_id,NEW.changed_by_user_id,NEW.operation_code,
    d.lifecycle_status_code,NEW.new_status_code,d.resume_status_code,NEW.reason_code,NEW.comment)) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Invalid operational Project status history';
  END IF;
  RETURN NEW;
 END IF;
 IF NEW.new_status_code<>'PLANNED' 
  OR NEW.reason_code IS DISTINCT FROM 'FINALIZED'
  OR NOT EXISTS (SELECT 1 FROM public.project_finalization_history f
   JOIN public.projects d ON d.project_id=f.project_id AND d.organization_id=f.organization_id
   WHERE f.project_id=NEW.project_id AND f.organization_id=NEW.organization_id
    AND f.actor_user_id=NEW.changed_by_user_id AND f.occurred_at=NEW.changed_at
    AND f.project_version=d.version AND d.setup_status_code='FINALIZED' AND d.lifecycle_status_code='PLANNED') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Invalid initial Project status history';
 END IF;
 RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.epms_project_foundation_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Projects must not be deleted'; END IF;
 IF TG_OP='INSERT' THEN
  IF NEW.setup_status_code<>'PENDING_SETUP' OR NEW.lifecycle_status_code IS NOT NULL OR NEW.is_archived THEN
   RAISE EXCEPTION 'Project foundation allows drafts only'; END IF;
  RETURN NEW;
 END IF;
 IF OLD.is_archived OR NEW.organization_id IS DISTINCT FROM OLD.organization_id
  OR NEW.project_id IS DISTINCT FROM OLD.project_id OR NEW.created_at IS DISTINCT FROM OLD.created_at
  OR NEW.created_by_user_id IS DISTINCT FROM OLD.created_by_user_id THEN
  RAISE EXCEPTION 'Immutable Project identity or archived record';
 END IF;
 -- Hold resume state and cancellation metadata can change only with a matching transition.
 IF NEW.lifecycle_status_code IS NOT DISTINCT FROM OLD.lifecycle_status_code AND
  (NEW.resume_status_code IS DISTINCT FROM OLD.resume_status_code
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
     AND h.changed_by_user_id=NEW.updated_by_user_id AND h.changed_at=NEW.updated_at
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
     AND (to_jsonb(NEW)-ARRAY['lifecycle_status_code','resume_status_code','version','updated_by_user_id','updated_at',
       'cancelled_at','cancelled_by_user_id','cancellation_reason_code','cancellation_comment'])
      IS NOT DISTINCT FROM
      (to_jsonb(OLD)-ARRAY['lifecycle_status_code','resume_status_code','version','updated_by_user_id','updated_at',
       'cancelled_at','cancelled_by_user_id','cancellation_reason_code','cancellation_comment'])) THEN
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

-- Private writer: only protected commands and the verified V80 security-event path can call it.
CREATE FUNCTION public.epms_project_write_lifecycle(p_actor uuid,p_project uuid,p_operation text,
 p_version bigint,p_reason text,p_comment text) RETURNS bigint
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_target text; v_reason text; v_now timestamptz;
BEGIN
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived FOR UPDATE;
 IF d.project_id IS NULL OR p_version IS DISTINCT FROM d.version THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 v_target:=CASE p_operation WHEN 'START' THEN 'IN_PROGRESS' WHEN 'HOLD' THEN 'ON_HOLD'
  WHEN 'SECURITY_HOLD' THEN 'ON_HOLD' WHEN 'TEAM_HOLD' THEN 'ON_HOLD' WHEN 'RESUME' THEN d.resume_status_code WHEN 'CANCEL' THEN 'CANCELLED' END;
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
ALTER FUNCTION public.epms_project_write_lifecycle(uuid,uuid,text,bigint,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_write_lifecycle(uuid,uuid,text,bigint,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
