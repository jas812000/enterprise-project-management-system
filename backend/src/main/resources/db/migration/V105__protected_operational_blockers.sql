-- Manual operational blockers have an append-only state machine. System-verifiable eligibility blockers
-- remain in their separate protected V95/V102 histories; manual commands cannot resolve them.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_operational_blocker_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), blocker_id uuid NOT NULL, organization_id uuid NOT NULL,
 project_id uuid NOT NULL, actor_user_id uuid NOT NULL, project_version bigint NOT NULL CHECK(project_version>0),
 operation_code text NOT NULL CHECK(operation_code IN ('REPORT','BEGIN_RESOLUTION','SUBMIT_EVIDENCE','VERIFY','REJECT_EVIDENCE','REASSIGN')),
 state_code text NOT NULL CHECK(state_code IN ('OPEN','IN_RESOLUTION','PENDING_VERIFICATION','RESOLVED')),
 category text NOT NULL CHECK(category IN ('MANAGEMENT','TEAM','SECURITY','RESOURCE','EXTERNAL_DEPENDENCY','FINANCIAL','TECHNICAL','OPERATIONAL')),
 severity text NOT NULL CHECK(severity IN ('NORMAL','HIGH','CRITICAL')), blocking boolean NOT NULL,
 affected_stage text NOT NULL CHECK(affected_stage IN ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED')),
 responsible_user_id uuid NOT NULL, criteria text NOT NULL CHECK(length(btrim(criteria)) BETWEEN 1 AND 500),
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 evidence text CHECK(length(btrim(evidence)) BETWEEN 1 AND 500),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(), UNIQUE(project_id,project_version),
 FOREIGN KEY(organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY(organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id),
 FOREIGN KEY(organization_id,responsible_user_id) REFERENCES public.users(organization_id,user_id),
 CHECK ((operation_code='SUBMIT_EVIDENCE')=(evidence IS NOT NULL))
);
CREATE UNIQUE INDEX ux_operational_blocker_report ON public.project_operational_blocker_history(blocker_id) WHERE operation_code='REPORT';
CREATE INDEX ix_operational_blocker_current ON public.project_operational_blocker_history(project_id,blocker_id,project_version DESC);
REVOKE ALL ON public.project_operational_blocker_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_operational_blocker_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_operational_blocker_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_operational_blocker_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_project_blocker_authority(p_actor uuid,p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT coalesce(public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
  OR public.epms_project_followup_pad(p_actor,p_project) OR public.epms_project_followup_admin(p_actor,p_project)
  OR public.epms_project_followup_team_lead(p_actor,p_project),false)
$$;
CREATE FUNCTION public.epms_project_manual_blockers_clear(p_project uuid,p_stage text) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT NOT EXISTS(SELECT 1 FROM (SELECT DISTINCT ON (blocker_id) state_code,blocking,affected_stage
  FROM public.project_operational_blocker_history WHERE project_id=p_project ORDER BY blocker_id,project_version DESC) h
  WHERE h.blocking AND h.affected_stage=p_stage AND h.state_code<>'RESOLVED')
$$;
ALTER FUNCTION public.epms_project_blocker_authority(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_manual_blockers_clear(uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_blocker_authority(uuid,uuid),public.epms_project_manual_blockers_clear(uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

-- Strictly typed command fields are validated at the database boundary as well as by HTTP.
CREATE FUNCTION public.epms_project_operational_blocker(p_actor uuid,p_project uuid,p_operation text,p_version bigint,
 p_blocker uuid,p_responsible uuid,p_category text,p_severity text,p_blocking boolean,p_stage text,p_criteria text,
 p_reason text,p_evidence text) RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; h public.project_operational_blocker_history%ROWTYPE;
 v_id uuid; v_version bigint; v_state text; v_actor uuid; v_category text; v_severity text; v_blocking boolean;
 v_stage text; v_criteria text; v_admin boolean; v_pm boolean; v_pad boolean; v_allowed boolean; v_items jsonb;
BEGIN
 IF p_actor IS NULL OR p_project IS NULL OR p_operation IS NULL OR p_operation NOT IN
  ('READ','REPORT','BEGIN_RESOLUTION','SUBMIT_EVIDENCE','VERIFY','REJECT_EVIDENCE','REASSIGN')
  OR (p_operation='READ' AND (p_version IS NOT NULL OR p_reason IS NOT NULL))
  OR (p_operation<>'READ' AND (p_version IS NULL OR p_version<0 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500))
  OR (p_operation='REPORT' AND (p_blocker IS NOT NULL OR p_responsible IS NULL OR p_category IS NULL
   OR p_category NOT IN ('MANAGEMENT','TEAM','SECURITY','RESOURCE','EXTERNAL_DEPENDENCY','FINANCIAL','TECHNICAL','OPERATIONAL')
   OR p_severity IS NULL OR p_severity NOT IN ('NORMAL','HIGH','CRITICAL') OR p_blocking IS NULL
   OR p_stage IS NULL OR p_stage NOT IN ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED')
   OR p_criteria IS NULL OR length(btrim(p_criteria)) NOT BETWEEN 1 AND 500))
  OR (p_operation NOT IN ('READ','REPORT') AND p_blocker IS NULL)
  OR (p_operation<>'REPORT' AND (p_category IS NOT NULL OR p_severity IS NOT NULL OR p_blocking IS NOT NULL OR p_stage IS NOT NULL OR p_criteria IS NOT NULL))
  OR (p_operation='REASSIGN' AND p_responsible IS NULL)
  OR (p_operation NOT IN ('REPORT','REASSIGN') AND p_responsible IS NOT NULL)
  OR (p_operation='SUBMIT_EVIDENCE' AND (p_evidence IS NULL OR length(btrim(p_evidence)) NOT BETWEEN 1 AND 500))
  OR (p_operation<>'SUBMIT_EVIDENCE' AND p_evidence IS NOT NULL) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid operational blocker command'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived AND setup_status_code='FINALIZED' FOR UPDATE;
 SELECT * INTO h FROM public.project_operational_blocker_history WHERE project_id=p_project AND blocker_id=p_blocker ORDER BY project_version DESC LIMIT 1;
 v_admin:=public.epms_project_followup_admin(p_actor,p_project);
 v_pm:=public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE');
 v_pad:=public.epms_project_followup_pad(p_actor,p_project);
 v_allowed:=public.epms_project_blocker_authority(p_actor,p_project) AND CASE p_operation
  WHEN 'READ' THEN true WHEN 'REPORT' THEN true
  WHEN 'BEGIN_RESOLUTION' THEN p_actor=h.responsible_user_id
  WHEN 'SUBMIT_EVIDENCE' THEN p_actor=h.responsible_user_id
  WHEN 'REASSIGN' THEN v_pm OR v_pad OR v_admin
  WHEN 'VERIFY' THEN v_pm OR v_pad OR v_admin WHEN 'REJECT_EVIDENCE' THEN v_pm OR v_pad OR v_admin ELSE false END;
 IF d.project_id IS NULL OR NOT coalesce(v_allowed,false) OR (p_blocker IS NOT NULL AND h.blocker_id IS NULL) THEN
  PERFORM public.epms_project_record_denial(p_actor,'OPERATIONAL_BLOCKER_'||p_operation); RETURN NULL; END IF;
 IF p_operation='READ' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.project_version),'[]'::jsonb) INTO v_items
   FROM public.project_operational_blocker_history x WHERE x.project_id=p_project AND (p_blocker IS NULL OR x.blocker_id=p_blocker)
   AND (v_admin OR v_pm OR v_pad OR EXISTS(SELECT 1 FROM public.project_operational_blocker_history y
    WHERE y.blocker_id=x.blocker_id AND y.project_id=p_project AND (y.actor_user_id=p_actor OR y.responsible_user_id=p_actor)));
  RETURN jsonb_build_object('projectId',p_project,'version',d.version,'events',v_items)::text;
 END IF;
 IF d.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 IF d.lifecycle_status_code IN ('COMPLETED','CANCELLED') THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Terminal Project'; END IF;
 IF p_operation IN ('REPORT','REASSIGN') AND NOT public.epms_project_blocker_authority(p_responsible,p_project) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Responsible authority unavailable'; END IF;
 IF p_operation='REPORT' THEN
  v_id:=uuidv7(); v_state:='OPEN'; v_actor:=p_responsible; v_category:=p_category; v_severity:=p_severity;
  v_blocking:=p_blocking; v_stage:=p_stage; v_criteria:=btrim(p_criteria);
 ELSE
  v_id:=h.blocker_id; v_actor:=h.responsible_user_id; v_category:=h.category; v_severity:=h.severity;
  v_blocking:=h.blocking; v_stage:=h.affected_stage; v_criteria:=h.criteria;
  v_state:=CASE p_operation WHEN 'BEGIN_RESOLUTION' THEN 'IN_RESOLUTION' WHEN 'SUBMIT_EVIDENCE' THEN 'PENDING_VERIFICATION'
   WHEN 'VERIFY' THEN 'RESOLVED' WHEN 'REJECT_EVIDENCE' THEN 'IN_RESOLUTION' WHEN 'REASSIGN' THEN 'IN_RESOLUTION' END;
  IF (p_operation='BEGIN_RESOLUTION' AND h.state_code<>'OPEN') OR (p_operation='SUBMIT_EVIDENCE' AND h.state_code<>'IN_RESOLUTION')
   OR (p_operation IN ('VERIFY','REJECT_EVIDENCE') AND h.state_code<>'PENDING_VERIFICATION')
   OR (p_operation='REASSIGN' AND h.state_code NOT IN ('OPEN','IN_RESOLUTION')) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Invalid blocker state transition'; END IF;
  IF p_operation IN ('VERIFY','REJECT_EVIDENCE') AND (h.category IN ('SECURITY','FINANCIAL') OR h.severity='CRITICAL')
   AND (p_actor=h.actor_user_id OR p_actor=h.responsible_user_id) THEN
   PERFORM public.epms_project_record_denial(p_actor,'OPERATIONAL_BLOCKER_'||p_operation); RETURN NULL; END IF;
  IF p_operation='REASSIGN' THEN v_actor:=p_responsible; END IF;
 END IF;
 v_version:=public.epms_project_followup_version(p_actor,p_project,p_version);
 INSERT INTO public.project_operational_blocker_history(blocker_id,organization_id,project_id,actor_user_id,project_version,
  operation_code,state_code,category,severity,blocking,affected_stage,responsible_user_id,criteria,reason,evidence)
 VALUES(v_id,d.organization_id,p_project,p_actor,v_version,p_operation,v_state,v_category,v_severity,v_blocking,v_stage,v_actor,
  v_criteria,btrim(p_reason),btrim(p_evidence));
 RETURN jsonb_build_object('blockerId',v_id,'projectId',p_project,'version',v_version,'state',v_state)::text;
END $$;
ALTER FUNCTION public.epms_project_operational_blocker(uuid,uuid,text,bigint,uuid,uuid,text,text,boolean,text,text,text,text)
 OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_operational_blocker(uuid,uuid,text,bigint,uuid,uuid,text,text,boolean,text,text,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_operational_blocker(uuid,uuid,text,bigint,uuid,uuid,text,text,boolean,text,text,text,text)
 TO epms_rbac_runtime;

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
  WHEN 'RESUME' THEN p_source='ON_HOLD' AND p_target=p_resume AND p_reason='RESUMED'
   AND p_resume IN ('PLANNED','IN_PROGRESS') AND public.epms_project_execution_ready(p_project)
   AND public.epms_project_manual_blockers_clear(p_project,p_resume)
  WHEN 'CANCEL' THEN p_target='CANCELLED' AND EXISTS (
   SELECT 1 FROM public.project_cancellation_reasons WHERE code=p_reason AND is_active)
  ELSE false END,false)
$$;

INSERT INTO public.project_notification_event_types(code,description,category)
 VALUES('OPERATIONAL_BLOCKER_RECORDED','Operational blocker event recorded','LIFECYCLE');
CREATE FUNCTION public.epms_project_record_workflow_v105() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 INSERT INTO public.project_lifecycle_notification_events(organization_id,project_id,actor_user_id,project_version,event_code,severity)
 VALUES(NEW.organization_id,NEW.project_id,NEW.actor_user_id,NEW.project_version,'OPERATIONAL_BLOCKER_RECORDED',NEW.severity);
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_record_workflow_v105() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_record_workflow_v105() FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_record_workflow_v105 AFTER INSERT ON public.project_operational_blocker_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_record_workflow_v105();
