-- B6.2: immutable execution eligibility observations and restoration.
-- Protected automatic remediation and observations; never impersonate human actors.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_execution_eligibility_events (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,project_id uuid NOT NULL,
 blocker_code text NOT NULL CHECK (blocker_code IN ('MANAGEMENT_VACANCY','EXECUTION_ELIGIBILITY')),
 operation_code text NOT NULL CHECK (operation_code IN ('LOSS','RESTORED')),
 severity text NOT NULL CHECK (severity IN ('NORMAL','CRITICAL')),
 observed_status text NOT NULL CHECK (observed_status IN ('PLANNED','IN_PROGRESS','ON_HOLD')),
 project_version bigint NOT NULL CHECK (project_version>=0),
 source_table text NOT NULL, source_id uuid,
 observed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 CHECK (severity=CASE WHEN operation_code='LOSS' THEN 'CRITICAL' ELSE 'NORMAL' END)
);
CREATE INDEX ix_project_execution_eligibility_latest ON public.project_execution_eligibility_events
 (project_id,blocker_code,observed_at DESC,event_id DESC);
REVOKE ALL ON public.project_execution_eligibility_events
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_execution_eligibility_events TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_execution_eligibility_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_execution_eligibility_events FOR EACH STATEMENT
 EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_project_record_execution_eligibility(p_org uuid,p_project uuid,
 p_source text,p_source_id uuid) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE d record; b record; v_previous text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 FOR d IN SELECT q.* FROM public.projects q WHERE q.organization_id=p_org
  AND (p_project IS NULL OR q.project_id=p_project) AND q.setup_status_code='FINALIZED' AND NOT q.is_archived
  AND (q.lifecycle_status_code IN ('PLANNED','IN_PROGRESS') OR
   (q.lifecycle_status_code='ON_HOLD' AND q.resume_status_code IN ('PLANNED','IN_PROGRESS')))
  ORDER BY q.project_id LOOP
  FOR b IN SELECT 'MANAGEMENT_VACANCY'::text AS code,
   NOT coalesce(public.epms_project_effective_pm(d.project_manager_user_id,d.project_id,'PROJECT_UPDATE'),false) AS lost
   UNION ALL SELECT 'EXECUTION_ELIGIBILITY',NOT public.epms_project_has_eligible_development(d.project_id) LOOP
   -- Development eligibility is required for execution, not merely a future PLANNED stage.
   IF b.code='EXECUTION_ELIGIBILITY' AND coalesce(d.resume_status_code,d.lifecycle_status_code)='PLANNED'
    THEN CONTINUE; END IF;
   SELECT e.operation_code INTO v_previous FROM public.project_execution_eligibility_events e
    WHERE e.project_id=d.project_id AND e.blocker_code=b.code ORDER BY observed_at DESC,event_id DESC LIMIT 1;
   IF (b.lost AND v_previous IS DISTINCT FROM 'LOSS') OR (NOT b.lost AND v_previous='LOSS') THEN
    INSERT INTO public.project_execution_eligibility_events(organization_id,project_id,blocker_code,
     operation_code,severity,observed_status,project_version,source_table,source_id)
    VALUES(d.organization_id,d.project_id,b.code,CASE WHEN b.lost THEN 'LOSS' ELSE 'RESTORED' END,
     CASE WHEN b.lost THEN 'CRITICAL' ELSE 'NORMAL' END,d.lifecycle_status_code,d.version,p_source,p_source_id);
   END IF;
  END LOOP;
 END LOOP;
END $$;
ALTER FUNCTION public.epms_project_record_execution_eligibility(uuid,uuid,text,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_record_execution_eligibility(uuid,uuid,text,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;


-- Extend the existing human-only history model without creating a synthetic user.
ALTER TABLE public.projects ALTER COLUMN updated_by_user_id DROP NOT NULL;
ALTER TABLE public.project_status_history DROP CONSTRAINT ck_project_operational_status_history;
ALTER TABLE public.project_status_history ADD COLUMN processor_kind text GENERATED ALWAYS AS
 (CASE WHEN changed_by_user_id IS NULL THEN 'SYSTEM' ELSE 'HUMAN' END) STORED;
ALTER TABLE public.project_status_history ADD CONSTRAINT ck_project_operational_status_history CHECK (
 (previous_status_code IS NULL AND previous_version IS NULL AND project_version IS NULL
  AND operation_code IS NULL AND saved_resume_status_code IS NULL)
 OR (previous_status_code IS NOT NULL AND previous_version IS NOT NULL AND previous_version>=0
  AND project_version IS NOT NULL AND project_version=previous_version+1
  AND operation_code IS NOT NULL AND operation_code IN ('START','HOLD','RESUME','CANCEL','SECURITY_HOLD','TEAM_HOLD')
  AND (changed_by_user_id IS NOT NULL OR operation_code IN ('SECURITY_HOLD','TEAM_HOLD'))
  AND reason_code IS NOT NULL AND comment IS NOT NULL AND length(btrim(comment)) BETWEEN 1 AND 500));
ALTER TABLE public.project_draft_history ALTER COLUMN actor_user_id DROP NOT NULL,
 ADD COLUMN processor_kind text GENERATED ALWAYS AS
 (CASE WHEN actor_user_id IS NULL THEN 'SYSTEM' ELSE 'HUMAN' END) STORED;
ALTER TABLE public.project_eligibility_blocker_history ALTER COLUMN actor_user_id DROP NOT NULL,
 ADD COLUMN processor_kind text GENERATED ALWAYS AS
 (CASE WHEN actor_user_id IS NULL THEN 'SYSTEM' ELSE 'HUMAN' END) STORED;
ALTER TABLE public.project_lifecycle_notification_events ALTER COLUMN actor_user_id DROP NOT NULL,
 ADD COLUMN processor_kind text GENERATED ALWAYS AS
 (CASE WHEN actor_user_id IS NULL THEN 'SYSTEM' ELSE 'HUMAN' END) STORED;
ALTER TABLE public.project_management_succession_history ALTER COLUMN actor_user_id DROP NOT NULL,
 ADD COLUMN processor_kind text GENERATED ALWAYS AS
 (CASE WHEN actor_user_id IS NULL THEN 'SYSTEM' ELSE 'HUMAN' END) STORED;
ALTER TABLE public.project_draft_history ADD CONSTRAINT ck_draft_system_save
 CHECK (actor_user_id IS NOT NULL OR operation='SAVE');
ALTER TABLE public.project_management_succession_history ADD CONSTRAINT ck_succession_system_pm
 CHECK (actor_user_id IS NOT NULL OR scope='PM');
ALTER TABLE public.project_lifecycle_notification_events ADD CONSTRAINT ck_notification_system_hold
 CHECK (actor_user_id IS NOT NULL OR (event_code='PROJECT_HELD' AND severity='CRITICAL'));
ALTER TABLE public.project_eligibility_blocker_history ADD CONSTRAINT ck_blocker_system_open
 CHECK (actor_user_id IS NOT NULL OR operation_code='OPEN');

-- Management actions carry the exact, immutable expiration event as provenance.
ALTER TABLE public.project_management_assignments
 ALTER COLUMN appointed_by_user_id DROP NOT NULL,
 ADD COLUMN appointment_expiration_id uuid REFERENCES public.project_temporal_role_expiration_events(assignment_id),
 ADD COLUMN closure_expiration_id uuid REFERENCES public.project_temporal_role_expiration_events(assignment_id),
 ADD CONSTRAINT ck_management_appointment_processor CHECK (
  (appointed_by_user_id IS NOT NULL AND appointment_expiration_id IS NULL)
  OR (appointed_by_user_id IS NULL AND appointment_expiration_id IS NOT NULL
   AND project_id IS NOT NULL AND assignment_type='ACTING')),
 ADD CONSTRAINT ck_management_closure_processor CHECK (
  (ended_at IS NULL AND ended_by_user_id IS NULL AND closure_expiration_id IS NULL)
  OR (ended_at IS NOT NULL AND num_nonnulls(ended_by_user_id,closure_expiration_id)=1
   AND (closure_expiration_id IS NULL OR project_id IS NOT NULL)));
ALTER TABLE public.project_management_assignments DROP CONSTRAINT ck_project_management_temporal_integrity;
ALTER TABLE public.project_management_assignments ADD CONSTRAINT ck_project_management_temporal_integrity
 CHECK (isfinite(appointed_at) AND (ended_at IS NULL OR
 (isfinite(ended_at) AND length(btrim(end_reason)) BETWEEN 1 AND 500)));
GRANT UPDATE (closure_expiration_id) ON public.project_management_assignments TO epms_rbac_function_owner;

CREATE OR REPLACE FUNCTION public.epms_project_management_period_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user='epms_rbac_function_owner' AND OLD.ended_at IS NULL
  AND ((OLD.project_id IS NOT NULL AND OLD.section_id IS NULL
    AND OLD.operational_function_code='PROJECT_MANAGEMENT')
   OR (OLD.project_id IS NULL AND OLD.section_id IS NOT NULL
    AND OLD.operational_function_code='PROJECT_ASSURANCE_DELIVERY'))
  AND OLD.assignment_type IN ('PERMANENT','ALTERNATE','ACTING') AND NEW.ended_at IS NOT NULL
  AND NEW.ended_at>=OLD.appointed_at AND (NEW.ended_by_user_id IS NOT NULL OR (NEW.closure_expiration_id IS NOT NULL
   AND OLD.project_id IS NOT NULL AND EXISTS (SELECT 1 FROM public.project_temporal_role_expiration_events e
    WHERE e.assignment_id=NEW.closure_expiration_id AND e.organization_id=OLD.organization_id
    AND e.role_code='PROJECT_MANAGER')) )
  AND length(btrim(NEW.end_reason)) BETWEEN 1 AND 500
  AND (to_jsonb(NEW)-ARRAY['ended_at','ended_by_user_id','end_reason','closure_expiration_id']) IS NOT DISTINCT FROM
      (to_jsonb(OLD)-ARRAY['ended_at','ended_by_user_id','end_reason','closure_expiration_id']) THEN
  RETURN NEW;
 END IF;
 RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Management assignment history is immutable';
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

CREATE OR REPLACE FUNCTION public.epms_project_lifecycle_authorized(p_actor uuid,p_project uuid,p_operation text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
  AND d.setup_status_code='FINALIZED' AND CASE p_operation
  WHEN 'CANCEL' THEN public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ')
  WHEN 'SECURITY_HOLD' THEN d.project_manager_user_id IS NULL
  WHEN 'TEAM_HOLD' THEN d.lifecycle_status_code='IN_PROGRESS' AND CASE WHEN p_actor IS NULL
   THEN NOT public.epms_project_has_eligible_development(p_project)
   ELSE NOT public.epms_project_execution_ready(p_project) END
  WHEN 'START' THEN public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
  WHEN 'HOLD' THEN (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
   OR public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ'))
  WHEN 'RESUME' THEN (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
   OR public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ'))
  ELSE false END)
$$;

CREATE OR REPLACE FUNCTION public.epms_project_write_lifecycle(p_actor uuid,p_project uuid,p_operation text,
 p_version bigint,p_reason text,p_comment text) RETURNS bigint
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_target text; v_reason text; v_now timestamptz;
BEGIN
 IF p_actor IS NULL AND p_operation NOT IN ('SECURITY_HOLD','TEAM_HOLD') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='System lifecycle operation unavailable'; END IF;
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

CREATE OR REPLACE FUNCTION public.epms_project_initial_relationship(p_actor uuid,p_operation text,p_project uuid,
 p_version bigint,p_target uuid,p_reason text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; c public.project_team_classifications%ROWTYPE;
 v_section uuid; v_slot uuid; v_handover timestamptz; v_appointment uuid; v_role uuid; v_grant uuid; v_allowed boolean; v_lock_user uuid;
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
  AND lifecycle_status_code IN ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED','ON_HOLD') AND p_operation IN ('APPOINT_PM','APPOINT_PAD')))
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
    WHERE m.project_id=p_project AND m.ended_at IS NULL
     AND m.assignment_type IN ('PERMANENT','ACTING')) THEN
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
   SELECT assignment_id INTO v_slot FROM public.project_management_assignments
    WHERE project_id=p_project AND user_id=p_target AND assignment_type='ALTERNATE' AND ended_at IS NULL;
   v_handover:=clock_timestamp();
   IF v_slot IS NOT NULL THEN
    IF NOT public.epms_project_alternate_eligible(d.organization_id,p_project,'PM',p_target) THEN
     RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Retained PM alternate is ineligible'; END IF;
    UPDATE public.project_management_assignments SET ended_at=v_handover,ended_by_user_id=p_actor,
     end_reason=btrim(p_reason) WHERE assignment_id=v_slot;
   END IF;
   INSERT INTO public.project_management_assignments(organization_id,project_id,operational_function_code,
    user_id,assignment_type,appointed_by_user_id,appointed_at)
   VALUES(d.organization_id,p_project,'PROJECT_MANAGEMENT',p_target,'PERMANENT',p_actor,v_handover);
   UPDATE public.projects SET project_manager_user_id=p_target WHERE project_id=p_project;
  ELSE
   SELECT section_id INTO STRICT v_section FROM public.project_organizational_sections
    WHERE organization_id=d.organization_id AND operational_function_code='PROJECT_ASSURANCE_DELIVERY';
   IF EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.ended_at IS NULL
    AND ((m.section_id=v_section AND m.assignment_type IN ('PERMANENT','ACTING'))
     OR (m.user_id=p_target AND m.operational_function_code='PROJECT_MANAGEMENT')))
    OR EXISTS (SELECT 1 FROM public.security_user_roles ur JOIN public.security_roles r USING(role_id)
     WHERE ur.user_id=p_target AND ur.revoked_at IS NULL
     AND r.code IN ('PROJECT_MANAGER','AUDITOR','PROJECT_ASSURANCE_DELIVERY_MANAGER')) THEN
    RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Ineligible or already appointed PAD Manager'; END IF;
   SELECT role_id INTO STRICT v_role FROM public.security_roles WHERE code='PROJECT_ASSURANCE_DELIVERY_MANAGER' AND is_active;
   SELECT assignment_id INTO v_slot FROM public.project_management_assignments
    WHERE section_id=v_section AND user_id=p_target AND assignment_type='ALTERNATE' AND ended_at IS NULL;
   v_handover:=clock_timestamp();
   IF v_slot IS NOT NULL THEN
    IF NOT public.epms_project_alternate_eligible(d.organization_id,p_project,'PAD',p_target) THEN
     RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Retained PAD alternate is ineligible'; END IF;
    UPDATE public.project_management_assignments SET ended_at=v_handover,ended_by_user_id=p_actor,
     end_reason=btrim(p_reason) WHERE assignment_id=v_slot;
   END IF;
   INSERT INTO public.project_management_assignments(organization_id,section_id,operational_function_code,
    user_id,assignment_type,appointed_by_user_id,appointed_at)
   VALUES(d.organization_id,v_section,'PROJECT_ASSURANCE_DELIVERY',p_target,'PERMANENT',p_actor,v_handover)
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


CREATE TABLE public.project_temporal_management_actions (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL, project_id uuid NOT NULL,
 expiration_id uuid NOT NULL REFERENCES public.project_temporal_role_expiration_events(assignment_id),
 incumbent_assignment_id uuid NOT NULL UNIQUE REFERENCES public.project_management_assignments(assignment_id),
 acting_assignment_id uuid REFERENCES public.project_management_assignments(assignment_id),
 outcome text NOT NULL CHECK (outcome IN ('SUCCESSION','VACANT')),
 processor_kind text NOT NULL DEFAULT 'SYSTEM' CHECK (processor_kind='SYSTEM'),
 project_version bigint NOT NULL CHECK (project_version>0),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 CHECK ((outcome='SUCCESSION')=(acting_assignment_id IS NOT NULL))
);
REVOKE ALL ON public.project_temporal_management_actions FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_temporal_management_actions TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_temporal_management_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_temporal_management_actions FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();

-- PM role grants can expire. PAD and TEAM_LEAD appointment-linked grants are
-- indefinite by V79/V31. Preserve their separate security-driven paths.
-- No caller-supplied human, target, outcome, timestamp, or permission grant.
CREATE FUNCTION public.epms_project_reconcile_expired_pm() RETURNS void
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
   AND (p.setup_status_code='PENDING_SETUP' OR p.lifecycle_status_code IN ('PLANNED','IN_PROGRESS','ON_HOLD'))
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
  IF v_acting IS NULL AND d.setup_status_code='FINALIZED' AND d.lifecycle_status_code IN ('PLANNED','IN_PROGRESS') THEN
   PERFORM public.epms_project_write_lifecycle(NULL,d.project_id,'SECURITY_HOLD',d.version,
    'SECURITY_RESTRICTION',v_reason);
  END IF;
 END LOOP;
END $$;
ALTER FUNCTION public.epms_project_reconcile_expired_pm() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_reconcile_expired_pm()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

-- The regular sweep also catches actual execution-stage total Development loss.
-- Earlier Team commands retain their own emergency succession and transactional safeguards.
CREATE FUNCTION public.epms_project_reconcile_system_development() RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 FOR d IN SELECT q.* FROM public.projects q WHERE q.setup_status_code='FINALIZED' AND NOT q.is_archived
  AND q.lifecycle_status_code='IN_PROGRESS' AND NOT public.epms_project_has_eligible_development(q.project_id)
  ORDER BY q.project_id FOR UPDATE OF q LOOP
  IF NOT public.epms_project_has_eligible_development(d.project_id) THEN
   PERFORM public.epms_project_write_lifecycle(NULL,d.project_id,'TEAM_HOLD',d.version,
    'RESOURCE_UNAVAILABLE','System reconciliation: no eligible Development Team');
  END IF;
 END LOOP;
END $$;
ALTER FUNCTION public.epms_project_reconcile_system_development() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_reconcile_system_development()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

-- Extend the existing actorless V100 sweep without changing its public contract.
-- The original function becomes a private helper; the wrapper exposes no identifiers.
ALTER FUNCTION public.epms_project_system_observe_expirations() RENAME TO epms_project_observe_expirations_internal;
REVOKE ALL ON FUNCTION public.epms_project_observe_expirations_internal()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE FUNCTION public.epms_project_system_observe_expirations() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE o uuid; v_count integer;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='System eligibility requires Read Committed isolation'; END IF;
 v_count:=public.epms_project_observe_expirations_internal();
 PERFORM public.epms_project_reconcile_expired_pm();
 PERFORM public.epms_project_reconcile_system_development();
 FOR o IN SELECT organization_id FROM public.organizations ORDER BY organization_id LOOP
  PERFORM public.epms_team_record_alternate_coverage(o,NULL,'TEMPORAL_SWEEP',NULL);
  PERFORM public.epms_project_record_execution_eligibility(o,NULL,'TEMPORAL_SWEEP',NULL);
 END LOOP;
 RETURN v_count;
END $$;
ALTER FUNCTION public.epms_project_system_observe_expirations() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_system_observe_expirations()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_system_observe_expirations() TO epms_rbac_runtime;

-- Reuse existing deferred mutation checks, preserving transaction-final evaluation.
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
 RETURN NEW;
END $$;
CREATE CONSTRAINT TRIGGER trg_team_alt_coverage_restoration AFTER UPDATE ON public.teams
 DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
 WHEN (OLD.lifecycle_status IS DISTINCT FROM NEW.lifecycle_status AND OLD.lifecycle_status<>'ACTIVE')
 EXECUTE FUNCTION public.epms_project_development_change_trigger();
