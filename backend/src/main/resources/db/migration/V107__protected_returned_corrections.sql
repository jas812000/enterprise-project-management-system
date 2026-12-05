-- Returned assessment, corrective-action evidence, and independent verification.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_returned_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), review_id uuid NOT NULL, organization_id uuid NOT NULL,
 project_id uuid NOT NULL, actor_user_id uuid NOT NULL, project_version bigint NOT NULL CHECK(project_version>0),
 operation_code text NOT NULL CHECK(operation_code IN ('ASSIGN','DEFICIENCY','SUBMIT','VERIFY','REJECT','RESTART')),
 participation_id uuid NOT NULL REFERENCES public.project_team_participations(participation_id),
 deficiency_id uuid, reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 required_correction text CHECK(length(btrim(required_correction)) BETWEEN 1 AND 500),
 evidence text CHECK(length(btrim(evidence)) BETWEEN 1 AND 500), occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(project_id,project_version), FOREIGN KEY(organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY(organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id),
 CHECK ((operation_code IN ('DEFICIENCY','SUBMIT','VERIFY','REJECT'))=(deficiency_id IS NOT NULL)),
 CHECK ((operation_code='DEFICIENCY')=(required_correction IS NOT NULL)),
 CHECK ((operation_code='SUBMIT')=(evidence IS NOT NULL))
);
CREATE UNIQUE INDEX ux_returned_deficiency ON public.project_returned_history(deficiency_id) WHERE operation_code='DEFICIENCY';
CREATE UNIQUE INDEX ux_returned_restart ON public.project_returned_history(review_id) WHERE operation_code='RESTART';
CREATE INDEX ix_returned_history ON public.project_returned_history(project_id,review_id,project_version DESC);
CREATE INDEX ix_returned_deficiency ON public.project_returned_history(deficiency_id,project_version DESC);
REVOKE ALL ON public.project_returned_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_returned_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_returned_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_returned_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_project_returned_assignment(p_project uuid,p_review uuid) RETURNS uuid
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT participation_id FROM public.project_returned_history WHERE project_id=p_project AND review_id=p_review
 AND operation_code='ASSIGN' ORDER BY project_version DESC LIMIT 1
$$;
CREATE FUNCTION public.epms_project_returned_corrections_verified(p_project uuid,p_review uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.project_returned_history WHERE project_id=p_project AND review_id=p_review AND operation_code='DEFICIENCY')
 AND NOT EXISTS(SELECT 1 FROM (SELECT DISTINCT ON (deficiency_id) operation_code FROM public.project_returned_history
 WHERE project_id=p_project AND review_id=p_review AND deficiency_id IS NOT NULL
 ORDER BY deficiency_id,project_version DESC) h WHERE h.operation_code<>'VERIFY')
$$;
CREATE FUNCTION public.epms_project_development_actor(p_actor uuid,p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.project_team_participations p WHERE p.project_id=p_project
 AND public.epms_project_stage_member(p_actor,p_project,p.participation_id,'DEVELOPMENT'))
$$;
CREATE FUNCTION public.epms_project_returned_workflow(p_actor uuid,p_project uuid,p_operation text,p_version bigint,
 p_review uuid,p_participation uuid,p_deficiency uuid,p_reason text,p_correction text,p_evidence text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; h public.project_returned_history%ROWTYPE;
 v_assignment uuid; v_pm boolean; v_pad boolean; v_admin boolean; v_dev boolean; v_allowed boolean;
 v_deficiency uuid; v_version bigint; v_events jsonb;
BEGIN
 IF p_actor IS NULL OR p_project IS NULL OR p_review IS NULL OR p_operation IS NULL OR p_operation NOT IN
  ('READ','ASSIGN','DEFICIENCY','SUBMIT','VERIFY','REJECT','RESTART')
  OR (p_operation='READ' AND (p_version IS NOT NULL OR p_reason IS NOT NULL))
  OR (p_operation<>'READ' AND (p_version IS NULL OR p_version<0 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500))
  OR ((p_operation='ASSIGN')<>(p_participation IS NOT NULL))
  OR ((p_operation IN ('SUBMIT','VERIFY','REJECT'))<>(p_deficiency IS NOT NULL))
  OR ((p_operation='DEFICIENCY')<>(p_correction IS NOT NULL))
  OR (p_correction IS NOT NULL AND length(btrim(p_correction)) NOT BETWEEN 1 AND 500)
  OR ((p_operation='SUBMIT')<>(p_evidence IS NOT NULL))
  OR (p_evidence IS NOT NULL AND length(btrim(p_evidence)) NOT BETWEEN 1 AND 500) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Returned workflow command'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived AND setup_status_code='FINALIZED' FOR UPDATE;
 v_assignment:=public.epms_project_returned_assignment(p_project,p_review);
 SELECT * INTO h FROM public.project_returned_history WHERE project_id=p_project AND review_id=p_review
 AND deficiency_id=p_deficiency ORDER BY project_version DESC LIMIT 1;
 v_pm:=public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE');
 v_pad:=public.epms_project_stage_pad(p_actor,p_project,'RETURN_ASSESSMENT');
 v_admin:=public.epms_project_followup_admin(p_actor,p_project);
 v_dev:=public.epms_project_development_actor(p_actor,p_project);
 v_allowed:=CASE p_operation WHEN 'ASSIGN' THEN v_pad WHEN 'READ' THEN v_pm OR v_pad OR v_admin OR v_dev
  OR public.epms_project_stage_member(p_actor,p_project,v_assignment,'RETURN_ASSESSMENT')
  WHEN 'DEFICIENCY' THEN public.epms_project_stage_member(p_actor,p_project,v_assignment,'RETURN_ASSESSMENT')
  WHEN 'SUBMIT' THEN v_pm OR v_dev WHEN 'RESTART' THEN v_pm
  ELSE public.epms_project_stage_lead(p_actor,p_project,v_assignment,'RETURN_ASSESSMENT') END;
 IF d.project_id IS NULL OR NOT coalesce(v_allowed,false) OR NOT EXISTS(SELECT 1 FROM public.project_final_review_history
  WHERE project_id=p_project AND review_id=p_review AND operation_code='RETURN')
  OR (p_deficiency IS NOT NULL AND h.deficiency_id IS NULL) THEN
  PERFORM public.epms_project_record_denial(p_actor,'RETURNED_'||p_operation); RETURN NULL; END IF;
 IF p_operation='READ' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.project_version),'[]'::jsonb) INTO v_events
  FROM public.project_returned_history x WHERE x.project_id=p_project AND x.review_id=p_review;
  RETURN jsonb_build_object('projectId',p_project,'reviewId',p_review,'version',d.version,'events',v_events)::text;
 END IF;
 IF d.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 IF p_review IS DISTINCT FROM public.epms_project_current_final_review(p_project) OR EXISTS(
  SELECT 1 FROM public.project_returned_history WHERE project_id=p_project AND review_id=p_review AND operation_code='RESTART') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Returned cycle closed'; END IF;
 IF p_operation='ASSIGN' THEN
  IF NOT (d.lifecycle_status_code='RETURNED' OR (d.lifecycle_status_code='ON_HOLD' AND d.resume_status_code='RETURNED'))
   OR p_participation IS NOT DISTINCT FROM v_assignment
   OR NOT public.epms_project_stage_team_ready(p_project,p_participation,'RETURN_ASSESSMENT') THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Returned assignment unavailable'; END IF;
  v_assignment:=p_participation;
 ELSE
  IF d.lifecycle_status_code<>'RETURNED' OR NOT public.epms_project_stage_team_ready(p_project,v_assignment,'RETURN_ASSESSMENT')
   OR NOT public.epms_project_stage_pad_ready(p_project,'RETURN_ASSESSMENT')
   OR NOT public.epms_project_execution_ready(p_project) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Returned workflow unavailable'; END IF;
  IF p_operation='DEFICIENCY' THEN v_deficiency:=uuidv7(); ELSE v_deficiency:=p_deficiency; END IF;
  IF p_operation='SUBMIT' AND h.operation_code NOT IN ('DEFICIENCY','REJECT') THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Correction submission unavailable'; END IF;
  IF p_operation IN ('VERIFY','REJECT') THEN
   IF h.operation_code<>'SUBMIT' THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Correction evidence required'; END IF;
   IF h.actor_user_id=p_actor THEN PERFORM public.epms_project_record_denial(p_actor,'RETURNED_'||p_operation); RETURN NULL; END IF;
  END IF;
  IF p_operation='RESTART' AND (NOT public.epms_project_returned_corrections_verified(p_project,p_review)
   OR NOT public.epms_project_manual_blockers_clear(p_project,'RETURNED')
   OR NOT public.epms_project_manual_blockers_clear(p_project,'IN_PROGRESS')) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Verified corrections and cleared blockers required'; END IF;
 END IF;
 v_version:=p_version+1;
 INSERT INTO public.project_returned_history(review_id,organization_id,project_id,actor_user_id,project_version,
 operation_code,participation_id,deficiency_id,reason,required_correction,evidence)
 VALUES(p_review,d.organization_id,p_project,p_actor,v_version,p_operation,v_assignment,v_deficiency,btrim(p_reason),
 btrim(p_correction),btrim(p_evidence));
 IF p_operation='RESTART' THEN
  v_version:=public.epms_project_write_lifecycle(p_actor,p_project,'RETURNED_RESTART',p_version,'RETURNED_RESTART',p_reason);
 ELSE v_version:=public.epms_project_followup_version(p_actor,p_project,p_version); END IF;
 RETURN jsonb_build_object('projectId',p_project,'reviewId',p_review,'deficiencyId',v_deficiency,
 'version',v_version,'operation',p_operation)::text;
END $$;
ALTER FUNCTION public.epms_project_returned_assignment(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_returned_assignment(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_returned_corrections_verified(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_returned_corrections_verified(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_development_actor(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_development_actor(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_returned_workflow(uuid,uuid,text,bigint,uuid,uuid,uuid,text,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_returned_workflow(uuid,uuid,text,bigint,uuid,uuid,uuid,text,text,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_returned_workflow(uuid,uuid,text,bigint,uuid,uuid,uuid,text,text,text) TO epms_rbac_runtime;
