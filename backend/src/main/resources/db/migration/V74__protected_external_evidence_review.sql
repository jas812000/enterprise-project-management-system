-- V74: scoped confidential evidence access, independent review and immutable supersession.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_external_evidence_review (
 evidence_id uuid PRIMARY KEY REFERENCES public.project_external_acceptance_evidence(evidence_id),
 reviewer_user_id uuid NOT NULL REFERENCES public.users(user_id),
 approved boolean NOT NULL,
 reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
 project_version bigint NOT NULL CHECK (project_version>0),
 reviewed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE public.project_external_evidence_supersession (
 evidence_id uuid PRIMARY KEY REFERENCES public.project_external_acceptance_evidence(evidence_id),
 replacement_id uuid NOT NULL UNIQUE REFERENCES public.project_external_acceptance_evidence(evidence_id),
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id),
 reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
 project_version bigint NOT NULL CHECK (project_version>0),
 superseded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 CHECK (evidence_id<>replacement_id)
);
CREATE TABLE public.project_external_evidence_access (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 project_id uuid NOT NULL REFERENCES public.projects(project_id),
 criterion_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id),
 accessed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX ix_project_external_evidence_scope ON public.project_external_acceptance_evidence
 (project_id,criterion_id,project_version DESC);
CREATE TRIGGER trg_external_review_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_external_evidence_review FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_external_supersession_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_external_evidence_supersession FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_external_access_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_external_evidence_access FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_external_evidence_review,public.project_external_evidence_supersession,
 public.project_external_evidence_access FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_external_evidence_review,public.project_external_evidence_supersession,
 public.project_external_evidence_access TO epms_rbac_function_owner;
ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE','CRITERIA_READ','CRITERIA_SAVE','APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM',
 'RECIPIENT_DESIGNATE','CRITERIA_AGREEMENT','CRITERIA_VERIFICATION','SCHEDULE_REMOVE','READINESS_READ','FINALIZE','EXTERNAL_EVIDENCE_RECORD',
 'EXTERNAL_EVIDENCE_READ','EXTERNAL_EVIDENCE_REVIEW','EXTERNAL_EVIDENCE_SUPERSEDE','FINALIZED_PROJECT_READ'));
CREATE FUNCTION public.epms_project_external_evidence_read(p_actor uuid,p_project uuid,p_criterion uuid,
 p_before bigint,p_limit integer) RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_items jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 IF p_criterion IS NULL OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
 OR (p_before IS NOT NULL AND p_before<1) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid evidence page'; END IF;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived;
 IF d.project_id IS NULL OR NOT public.epms_project_delivery_verifier(p_actor,p_project) THEN
  PERFORM public.epms_project_record_denial(p_actor,'EXTERNAL_EVIDENCE_READ'); RETURN NULL; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.project_acceptance_criteria c WHERE c.project_id=p_project
  AND c.criterion_id=p_criterion AND c.organization_id=d.organization_id) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance criterion'; END IF;
 SELECT coalesce(jsonb_agg(x.item ORDER BY x.project_version DESC),'[]'::jsonb) INTO v_items FROM (
  SELECT e.project_version,jsonb_build_object('evidenceId',e.evidence_id,'criterionRevision',e.criterion_revision,
   'projectVersion',e.project_version,'recorderUserId',e.recorder_user_id,'externalRecipient',e.external_recipient,
   'evidenceReference',e.evidence_reference,'recordedAt',e.recorded_at,
   'reviewStatus',CASE WHEN s.evidence_id IS NOT NULL THEN 'SUPERSEDED'
    WHEN e.criterion_revision<>c.revision THEN 'STALE_REVISION'
    WHEN r.evidence_id IS NULL THEN 'PENDING' WHEN r.approved THEN 'APPROVED' ELSE 'REJECTED' END,
   'reviewerUserId',r.reviewer_user_id,'reviewApproved',r.approved,'reviewReason',r.reason,'reviewedAt',r.reviewed_at,
   'replacementId',s.replacement_id,'supersededByUserId',s.actor_user_id,
   'supersessionReason',s.reason,'supersededAt',s.superseded_at) item
  FROM public.project_external_acceptance_evidence e
  JOIN public.project_acceptance_criteria c ON c.criterion_id=e.criterion_id AND c.project_id=e.project_id
   AND c.organization_id=e.organization_id
  LEFT JOIN public.project_external_evidence_review r ON r.evidence_id=e.evidence_id
  LEFT JOIN public.project_external_evidence_supersession s ON s.evidence_id=e.evidence_id
  WHERE e.project_id=p_project AND e.organization_id=d.organization_id AND e.criterion_id=p_criterion
   AND (p_before IS NULL OR e.project_version<p_before)
  ORDER BY e.project_version DESC LIMIT p_limit) x;
 INSERT INTO public.project_external_evidence_access(project_id,criterion_id,actor_user_id)
 VALUES(p_project,p_criterion,p_actor);
 RETURN jsonb_build_object('projectId',p_project,'version',d.version,'items',v_items)::text;
END $$;
CREATE FUNCTION public.epms_project_external_evidence_action(p_actor uuid,p_operation text,p_project uuid,
 p_criterion uuid,p_evidence uuid,p_version bigint,p_revision bigint,p_approved boolean,p_replacement uuid,p_reason text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; e public.project_external_acceptance_evidence%ROWTYPE;
 replacement public.project_external_acceptance_evidence%ROWTYPE; c public.project_acceptance_criteria%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 IF p_operation IS NULL OR p_operation NOT IN ('EXTERNAL_EVIDENCE_REVIEW','EXTERNAL_EVIDENCE_SUPERSEDE')
 OR p_criterion IS NULL OR p_evidence IS NULL OR p_version IS NULL OR p_version<0
 OR p_revision IS NULL OR p_revision<1 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
 OR (p_operation='EXTERNAL_EVIDENCE_REVIEW' AND (p_approved IS NULL OR p_replacement IS NOT NULL))
 OR (p_operation='EXTERNAL_EVIDENCE_SUPERSEDE' AND (p_approved IS NOT NULL OR p_replacement IS NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid evidence action'; END IF;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
 AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED'
 AND lifecycle_status_code IN ('PLANNED','IN_PROGRESS'))) FOR UPDATE;
 IF d.project_id IS NULL OR NOT public.epms_project_delivery_verifier(p_actor,p_project) THEN
  PERFORM public.epms_project_record_denial(p_actor,p_operation); RETURN NULL; END IF;
 IF d.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 SELECT * INTO e FROM public.project_external_acceptance_evidence WHERE evidence_id=p_evidence
 AND project_id=p_project AND organization_id=d.organization_id AND criterion_id=p_criterion;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid evidence'; END IF;
 SELECT * INTO c FROM public.project_acceptance_criteria WHERE project_id=p_project
 AND organization_id=d.organization_id AND criterion_id=p_criterion;
 IF NOT FOUND OR c.revision<>p_revision THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale criterion revision'; END IF;
 IF EXISTS (SELECT 1 FROM public.project_external_evidence_supersession WHERE evidence_id=p_evidence) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Evidence already superseded'; END IF;
 IF p_operation='EXTERNAL_EVIDENCE_REVIEW' THEN
  IF e.recorder_user_id=p_actor THEN
   PERFORM public.epms_project_record_denial(p_actor,p_operation); RETURN NULL; END IF;
  IF e.criterion_revision<>p_revision OR EXISTS (SELECT 1 FROM public.project_external_evidence_review
   WHERE evidence_id=p_evidence) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Evidence cannot be reviewed'; END IF;
  INSERT INTO public.project_external_evidence_review(evidence_id,reviewer_user_id,approved,reason,project_version)
  VALUES(p_evidence,p_actor,p_approved,btrim(p_reason),d.version+1);
 ELSE
  SELECT * INTO replacement FROM public.project_external_acceptance_evidence WHERE evidence_id=p_replacement
   AND project_id=p_project AND organization_id=d.organization_id AND criterion_id=p_criterion;
  IF NOT FOUND OR replacement.criterion_revision<>p_revision OR replacement.project_version<=e.project_version
   OR replacement.recorder_user_id IS DISTINCT FROM p_actor
   OR EXISTS (SELECT 1 FROM public.project_external_evidence_supersession
    WHERE evidence_id=p_replacement OR replacement_id=p_replacement) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Invalid replacement evidence'; END IF;
  INSERT INTO public.project_external_evidence_supersession(evidence_id,replacement_id,actor_user_id,reason,project_version)
  VALUES(p_evidence,p_replacement,p_actor,btrim(p_reason),d.version+1);
 END IF;
 UPDATE public.projects SET version=version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
 WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
 VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 RETURN jsonb_build_object('projectId',p_project,'evidenceId',p_evidence,'version',d.version)::text;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_external_evidence_read(uuid,uuid,uuid,bigint,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_external_evidence_read(uuid,uuid,uuid,bigint,integer) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_external_evidence_read(uuid,uuid,uuid,bigint,integer) TO epms_rbac_runtime;
REVOKE ALL ON FUNCTION public.epms_project_external_evidence_action(uuid,text,uuid,uuid,uuid,bigint,bigint,boolean,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_external_evidence_action(uuid,text,uuid,uuid,uuid,bigint,bigint,boolean,uuid,text) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_external_evidence_action(uuid,text,uuid,uuid,uuid,bigint,bigint,boolean,uuid,text) TO epms_rbac_runtime;
