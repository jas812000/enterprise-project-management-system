-- Independent interim review follow-up. Existing request/assignment/completion records remain immutable.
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
 'OPERATIONAL_BLOCKER_REASSIGN'));


CREATE TABLE public.project_interim_followup_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), organization_id uuid NOT NULL, project_id uuid NOT NULL,
 review_id uuid NOT NULL, participation_id uuid NOT NULL REFERENCES public.project_team_participations(participation_id),
 actor_user_id uuid NOT NULL, project_version bigint NOT NULL CHECK(project_version>0),
 operation_code text NOT NULL CHECK(operation_code IN ('CLARIFY','RESPOND','REVISE','PROPOSE_AMENDMENT',
  'APPROVE_AMENDMENT','REJECT_AMENDMENT','ESCALATE','ACKNOWLEDGE_ESCALATION')),
 reference_id uuid REFERENCES public.project_interim_followup_history(event_id),
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 findings text CHECK(length(btrim(findings)) BETWEEN 1 AND 500),
 recommendations text CHECK(length(btrim(recommendations)) BETWEEN 1 AND 500),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(), UNIQUE(project_id,project_version),
 FOREIGN KEY(organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY(organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id),
 CHECK ((operation_code IN ('REVISE','PROPOSE_AMENDMENT')) = (findings IS NOT NULL AND recommendations IS NOT NULL)),
 CHECK ((operation_code IN ('RESPOND','APPROVE_AMENDMENT','REJECT_AMENDMENT','ACKNOWLEDGE_ESCALATION')) = (reference_id IS NOT NULL))
);
CREATE UNIQUE INDEX ux_interim_followup_answer ON public.project_interim_followup_history(reference_id)
 WHERE reference_id IS NOT NULL;
CREATE INDEX ix_interim_followup_review ON public.project_interim_followup_history(project_id,review_id,project_version);
REVOKE ALL ON public.project_interim_followup_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_interim_followup_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_interim_followup_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_interim_followup_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();

-- Common scope predicates for follow-up workflows; never grant implicit business authority to system administrators.
CREATE FUNCTION public.epms_project_followup_pad(p_actor uuid,p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.projects d JOIN public.project_organizational_sections s
  ON s.organization_id=d.organization_id AND s.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
  WHERE d.project_id=p_project AND NOT d.is_archived
  AND public.epms_project_pad_has_authority(p_actor,s.section_id,'PROJECT_PAD_REVIEW_COORDINATE'))
$$;
CREATE FUNCTION public.epms_project_followup_admin(p_actor uuid,p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
  AND public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ'))
$$;
CREATE FUNCTION public.epms_project_followup_version(p_actor uuid,p_project uuid,p_version bigint) RETURNS bigint
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE;
BEGIN
 UPDATE public.projects SET version=version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
  WHERE project_id=p_project AND version=p_version RETURNING * INTO d;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
 VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 RETURN d.version;
END $$;
ALTER FUNCTION public.epms_project_followup_pad(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_followup_admin(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_followup_version(uuid,uuid,bigint) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_followup_pad(uuid,uuid),public.epms_project_followup_admin(uuid,uuid),
 public.epms_project_followup_version(uuid,uuid,bigint) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

CREATE FUNCTION public.epms_project_interim_followup(p_actor uuid,p_project uuid,p_review uuid,p_operation text,
 p_version bigint,p_reference uuid,p_reason text,p_findings text,p_recommendations text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; a public.project_interim_review_history%ROWTYPE;
 v_reference public.project_interim_followup_history%ROWTYPE; v_pm boolean; v_pad boolean; v_admin boolean;
 v_reviewer boolean; v_lead boolean; v_complete boolean; v_allowed boolean; v_id uuid; v_version bigint;
 v_items jsonb; v_effective jsonb; v_original jsonb;
BEGIN
 IF p_actor IS NULL OR p_project IS NULL OR p_review IS NULL OR p_operation IS NULL
  OR p_operation NOT IN ('READ','CLARIFY','RESPOND','REVISE','PROPOSE_AMENDMENT','APPROVE_AMENDMENT',
   'REJECT_AMENDMENT','ESCALATE','ACKNOWLEDGE_ESCALATION')
  OR (p_operation='READ' AND (p_version IS NOT NULL OR p_reference IS NOT NULL OR p_reason IS NOT NULL
   OR p_findings IS NOT NULL OR p_recommendations IS NOT NULL))
  OR (p_operation<>'READ' AND (p_version IS NULL OR p_version<0 OR p_reason IS NULL
   OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500))
  OR ((p_operation IN ('RESPOND','APPROVE_AMENDMENT','REJECT_AMENDMENT','ACKNOWLEDGE_ESCALATION'))
   <> (p_reference IS NOT NULL))
  OR (p_operation IN ('REVISE','PROPOSE_AMENDMENT') AND (p_findings IS NULL OR p_recommendations IS NULL
   OR length(btrim(p_findings)) NOT BETWEEN 1 AND 500 OR length(btrim(p_recommendations)) NOT BETWEEN 1 AND 500))
  OR (p_operation NOT IN ('REVISE','PROPOSE_AMENDMENT') AND (p_findings IS NOT NULL OR p_recommendations IS NOT NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid interim follow-up request'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived AND setup_status_code='FINALIZED' FOR UPDATE;
 SELECT * INTO a FROM public.project_interim_review_history WHERE project_id=p_project AND review_id=p_review
  AND operation_code='ASSIGN' ORDER BY project_version DESC LIMIT 1;
 v_pm:=coalesce(public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE'),false);
 v_pad:=public.epms_project_followup_pad(p_actor,p_project);
 v_admin:=public.epms_project_followup_admin(p_actor,p_project);
 v_reviewer:=coalesce(public.epms_project_interim_reviewer(p_actor,p_project,a.participation_id),false)
  AND NOT v_admin AND NOT v_pm AND NOT v_pad AND NOT EXISTS(SELECT 1 FROM public.security_user_roles grant_row
   JOIN public.security_roles s ON s.role_id=grant_row.role_id WHERE grant_row.user_id=p_actor AND s.code='SYSTEM_ADMIN' AND s.is_active
   AND grant_row.revoked_at IS NULL AND grant_row.valid_from<=clock_timestamp()
   AND (grant_row.valid_until IS NULL OR grant_row.valid_until>clock_timestamp()));
 v_lead:=v_reviewer AND public.epms_project_interim_lead(p_actor,p_project,a.participation_id);
 v_complete:=EXISTS(SELECT 1 FROM public.project_interim_review_history WHERE project_id=p_project AND review_id=p_review AND operation_code='COMPLETE');
 v_allowed:=CASE p_operation WHEN 'READ' THEN v_pm OR v_pad OR v_reviewer OR (v_admin AND EXISTS(
   SELECT 1 FROM public.project_interim_followup_history WHERE project_id=p_project AND review_id=p_review AND operation_code='ESCALATE'))
  WHEN 'CLARIFY' THEN v_pm OR v_pad WHEN 'RESPOND' THEN v_reviewer
  WHEN 'REVISE' THEN v_reviewer WHEN 'PROPOSE_AMENDMENT' THEN v_reviewer
  WHEN 'APPROVE_AMENDMENT' THEN v_lead WHEN 'REJECT_AMENDMENT' THEN v_lead
  WHEN 'ESCALATE' THEN v_pm OR v_pad WHEN 'ACKNOWLEDGE_ESCALATION' THEN v_admin ELSE false END;
 IF d.project_id IS NULL OR a.event_id IS NULL OR NOT coalesce(v_allowed,false) THEN
  PERFORM public.epms_project_record_denial(p_actor,'INTERIM_FOLLOWUP_'||p_operation); RETURN NULL; END IF;
 IF p_operation='READ' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(h) ORDER BY h.project_version),'[]'::jsonb) INTO v_items
   FROM public.project_interim_followup_history h WHERE h.project_id=p_project AND h.review_id=p_review;
  SELECT jsonb_build_object('findings',x.findings,'recommendations',x.recommendations,'version',x.version)
   INTO v_effective FROM (
    SELECT h.comment AS findings,h.recommendations,h.project_version AS version
    FROM public.project_interim_review_history h WHERE h.project_id=p_project AND h.review_id=p_review AND h.operation_code='COMPLETE'
    UNION ALL SELECT h.findings,h.recommendations,h.project_version FROM public.project_interim_followup_history h
     WHERE h.project_id=p_project AND h.review_id=p_review AND h.operation_code='REVISE'
     AND h.participation_id=a.participation_id AND NOT v_complete
    UNION ALL SELECT proposal.findings,proposal.recommendations,decision.project_version
     FROM public.project_interim_followup_history decision JOIN public.project_interim_followup_history proposal ON proposal.event_id=decision.reference_id
     WHERE decision.project_id=p_project AND decision.review_id=p_review AND decision.operation_code='APPROVE_AMENDMENT'
   ) x ORDER BY x.version DESC LIMIT 1;
  SELECT jsonb_agg(to_jsonb(h) ORDER BY h.project_version) INTO v_original FROM public.project_interim_review_history h
   WHERE h.project_id=p_project AND h.review_id=p_review;
  RETURN jsonb_build_object('projectId',p_project,'reviewId',p_review,'version',d.version,'events',v_items,
   'originalEvents',v_original,'effectiveFindings',v_effective)::text;
 END IF;
 IF d.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 IF d.lifecycle_status_code<>'IN_PROGRESS' OR NOT public.epms_project_execution_ready(p_project) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Interim follow-up requires execution'; END IF;
 IF (p_operation='REVISE' AND v_complete) OR (p_operation IN ('PROPOSE_AMENDMENT','APPROVE_AMENDMENT','REJECT_AMENDMENT') AND NOT v_complete) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Invalid review phase'; END IF;
 IF p_reference IS NOT NULL THEN
  SELECT * INTO v_reference FROM public.project_interim_followup_history WHERE event_id=p_reference AND project_id=p_project AND review_id=p_review;
  IF v_reference.event_id IS NULL OR v_reference.operation_code IS DISTINCT FROM (CASE p_operation WHEN 'RESPOND' THEN 'CLARIFY'
   WHEN 'ACKNOWLEDGE_ESCALATION' THEN 'ESCALATE' ELSE 'PROPOSE_AMENDMENT' END)
   OR EXISTS(SELECT 1 FROM public.project_interim_followup_history WHERE reference_id=p_reference) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Follow-up reference unavailable'; END IF;
  IF p_operation IN ('APPROVE_AMENDMENT','REJECT_AMENDMENT') AND v_reference.participation_id<>a.participation_id THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Amendment assignment changed'; END IF;
 END IF;
 IF p_operation='PROPOSE_AMENDMENT' AND EXISTS(SELECT 1 FROM public.project_interim_followup_history h
  WHERE h.project_id=p_project AND h.review_id=p_review AND h.operation_code='PROPOSE_AMENDMENT'
  AND NOT EXISTS(SELECT 1 FROM public.project_interim_followup_history x WHERE x.reference_id=h.event_id)) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Pending amendment exists'; END IF;
 v_version:=public.epms_project_followup_version(p_actor,p_project,p_version);
 INSERT INTO public.project_interim_followup_history(organization_id,project_id,review_id,participation_id,actor_user_id,
  project_version,operation_code,reference_id,reason,findings,recommendations)
 VALUES(d.organization_id,p_project,p_review,a.participation_id,p_actor,v_version,p_operation,p_reference,btrim(p_reason),
  btrim(p_findings),btrim(p_recommendations)) RETURNING event_id INTO v_id;
 RETURN jsonb_build_object('eventId',v_id,'reviewId',p_review,'projectId',p_project,'version',v_version,'operation',p_operation)::text;
END $$;
ALTER FUNCTION public.epms_project_interim_followup(uuid,uuid,uuid,text,bigint,uuid,text,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_interim_followup(uuid,uuid,uuid,text,bigint,uuid,text,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_interim_followup(uuid,uuid,uuid,text,bigint,uuid,text,text,text) TO epms_rbac_runtime;

-- Completing a review cannot silently replace the last recorded draft findings.
CREATE FUNCTION public.epms_project_interim_completion_revision_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE h public.project_interim_followup_history%ROWTYPE;
BEGIN
 IF NEW.operation_code='COMPLETE' THEN
  SELECT * INTO h FROM public.project_interim_followup_history WHERE project_id=NEW.project_id AND review_id=NEW.review_id
   AND participation_id=NEW.participation_id AND operation_code='REVISE' ORDER BY project_version DESC LIMIT 1;
  IF FOUND AND (h.findings IS DISTINCT FROM NEW.comment OR h.recommendations IS DISTINCT FROM NEW.recommendations) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Record a findings revision before completion'; END IF;
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_interim_completion_revision_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_interim_completion_revision_guard() FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_interim_completion_revision_guard BEFORE INSERT ON public.project_interim_review_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_interim_completion_revision_guard();

INSERT INTO public.project_notification_event_types(code,description,category)
 VALUES('INTERIM_REVIEW_FOLLOWUP','Interim review follow-up recorded','ASSURANCE');
CREATE FUNCTION public.epms_project_record_workflow_v103() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 INSERT INTO public.project_lifecycle_notification_events(organization_id,project_id,actor_user_id,project_version,event_code,severity)
 VALUES(NEW.organization_id,NEW.project_id,NEW.actor_user_id,NEW.project_version,'INTERIM_REVIEW_FOLLOWUP',CASE WHEN NEW.operation_code='ESCALATE' THEN 'HIGH' ELSE 'NORMAL' END);
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_record_workflow_v103() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_record_workflow_v103() FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_record_workflow_v103 AFTER INSERT ON public.project_interim_followup_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_record_workflow_v103();
