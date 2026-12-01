-- V75: scoped finalized Project read and planning-stage evidence intake.
SELECT pg_advisory_xact_lock(1832,12);
CREATE FUNCTION public.epms_project_finalized_read(p_actor uuid,p_project uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
 AND setup_status_code='FINALIZED';
 IF d.project_id IS NULL OR NOT public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ') THEN
  PERFORM public.epms_project_record_denial(p_actor,'FINALIZED_PROJECT_READ'); RETURN NULL; END IF;
 RETURN jsonb_build_object('projectId',d.project_id,'name',d.name,'description',d.description,
  'startDate',d.start_date,'endDate',d.end_date,'version',d.version,'setupStatus',d.setup_status_code,
  'lifecycleStatus',d.lifecycle_status_code,'projectManagerUserId',d.project_manager_user_id)::text;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_finalized_read(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_finalized_read(uuid,uuid) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_finalized_read(uuid,uuid) TO epms_rbac_runtime;
CREATE OR REPLACE FUNCTION public.epms_project_record_external_evidence(p_actor uuid,p_project uuid,p_version bigint,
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
 AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED'
 AND lifecycle_status_code IN ('PLANNED','IN_PROGRESS'))) FOR UPDATE;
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
