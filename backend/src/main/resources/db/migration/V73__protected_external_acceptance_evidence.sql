-- V73: confidential, attributed external evidence intake; not recipient impersonation.
CREATE TABLE public.project_external_acceptance_evidence (
 evidence_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL, project_id uuid NOT NULL,
 criterion_id uuid NOT NULL, criterion_revision bigint NOT NULL CHECK (criterion_revision>0),
 project_version bigint NOT NULL CHECK (project_version>0),
 recorder_user_id uuid NOT NULL,
 external_recipient text NOT NULL CHECK (length(btrim(external_recipient)) BETWEEN 1 AND 200),
 evidence_reference text NOT NULL CHECK (length(btrim(evidence_reference)) BETWEEN 1 AND 500),
 recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(project_id,project_version),
 FOREIGN KEY (organization_id,project_id,criterion_id)
 REFERENCES public.project_acceptance_criteria(organization_id,project_id,criterion_id),
 FOREIGN KEY (organization_id,recorder_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE TRIGGER trg_project_external_evidence_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_external_acceptance_evidence FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_external_acceptance_evidence FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_external_acceptance_evidence TO epms_rbac_function_owner;
ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE','CRITERIA_READ','CRITERIA_SAVE','APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM',
 'RECIPIENT_DESIGNATE','CRITERIA_AGREEMENT','CRITERIA_VERIFICATION','SCHEDULE_REMOVE','READINESS_READ','FINALIZE','EXTERNAL_EVIDENCE_RECORD'));
CREATE FUNCTION public.epms_project_record_external_evidence(p_actor uuid,p_project uuid,p_version bigint,
 p_criterion uuid,p_revision bigint,p_recipient text,p_reference text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; c public.project_acceptance_criteria%ROWTYPE; v_id uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 IF p_version IS NULL OR p_version<0 OR p_criterion IS NULL OR p_revision IS NULL OR p_revision<1
 OR p_recipient IS NULL OR length(btrim(p_recipient)) NOT BETWEEN 1 AND 200
 OR p_reference IS NULL OR length(btrim(p_reference)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid external evidence request';
 END IF;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
 AND setup_status_code='PENDING_SETUP' FOR UPDATE;
 IF d.project_id IS NULL OR NOT public.epms_project_delivery_verifier(p_actor,p_project) THEN
  PERFORM public.epms_project_record_denial(p_actor,'EXTERNAL_EVIDENCE_RECORD'); RETURN NULL;
 END IF;
 IF d.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 SELECT * INTO c FROM public.project_acceptance_criteria WHERE project_id=p_project AND criterion_id=p_criterion;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance criterion'; END IF;
 IF c.revision<>p_revision THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale criterion revision'; END IF;
 UPDATE public.projects SET version=version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
 WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_external_acceptance_evidence(organization_id,project_id,criterion_id,criterion_revision,
 project_version,recorder_user_id,external_recipient,evidence_reference)
 VALUES(d.organization_id,p_project,p_criterion,p_revision,d.version,p_actor,btrim(p_recipient),btrim(p_reference))
 RETURNING evidence_id INTO v_id;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
 VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 RETURN jsonb_build_object('evidenceId',v_id,'projectId',p_project,'version',d.version)::text;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_record_external_evidence(uuid,uuid,bigint,uuid,bigint,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_record_external_evidence(uuid,uuid,bigint,uuid,bigint,text,text) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_record_external_evidence(uuid,uuid,bigint,uuid,bigint,text,text) TO epms_rbac_runtime;
