-- Protected final review cycle. A favorable review is not recipient acceptance or delivery.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_final_review_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), review_id uuid NOT NULL, organization_id uuid NOT NULL,
 project_id uuid NOT NULL, actor_user_id uuid NOT NULL, project_version bigint NOT NULL CHECK(project_version>0),
 operation_code text NOT NULL CHECK(operation_code IN ('REQUEST','ASSIGN','FINDINGS','APPROVE','RETURN')),
 participation_id uuid REFERENCES public.project_team_participations(participation_id),
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 findings text CHECK(length(btrim(findings)) BETWEEN 1 AND 500),
 recommendations text CHECK(length(btrim(recommendations)) BETWEEN 1 AND 500),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(), UNIQUE(project_id,project_version),
 FOREIGN KEY(organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY(organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id),
 CHECK ((operation_code='REQUEST')=(participation_id IS NULL)),
 CHECK ((operation_code='FINDINGS' AND findings IS NOT NULL AND recommendations IS NOT NULL)
 OR (operation_code<>'FINDINGS' AND findings IS NULL AND recommendations IS NULL))
);
CREATE UNIQUE INDEX ux_final_review_request ON public.project_final_review_history(review_id) WHERE operation_code='REQUEST';
CREATE UNIQUE INDEX ux_final_review_return ON public.project_final_review_history(review_id) WHERE operation_code='RETURN';
CREATE INDEX ix_final_review_project ON public.project_final_review_history(project_id,review_id,project_version DESC);
REVOKE ALL ON public.project_final_review_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_final_review_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_final_review_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_final_review_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();

-- Generalized independent Team predicate, with exact participation/classification and current membership.
CREATE FUNCTION public.epms_project_stage_member(p_actor uuid,p_project uuid,p_participation uuid,p_function text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT CASE WHEN p_function='REVIEW' THEN public.epms_project_interim_reviewer(p_actor,p_project,p_participation)
 ELSE EXISTS(SELECT 1 FROM public.projects d JOIN public.project_team_participations p
  ON p.project_id=d.project_id AND p.organization_id=d.organization_id
 JOIN public.project_team_classifications c ON c.classification_id=p.classification_id AND c.team_id=p.team_id
  AND c.organization_id=p.organization_id AND c.team_function_code=p.team_function_code
 JOIN public.team_memberships m ON m.team_id=p.team_id AND m.organization_id=p.organization_id
 WHERE d.project_id=p_project AND NOT d.is_archived AND p.participation_id=p_participation
  AND p_function IN ('RETURN_ASSESSMENT','DEVELOPMENT') AND p.team_function_code=p_function
  AND p.ended_at IS NULL AND p.assigned_at<=clock_timestamp() AND c.ended_at IS NULL
  AND c.classified_at<=clock_timestamp() AND m.user_id=p_actor AND m.left_at IS NULL AND m.joined_at<=clock_timestamp()
  AND public.epms_project_team_eligible(p.team_id,d.organization_id)
  AND (public.epms_project_role_allowed(p_actor,d.organization_id,'MEMBER','PROJECT_READ')
   OR public.epms_project_role_allowed(p_actor,d.organization_id,'TEAM_LEAD','PROJECT_READ'))
  AND (p_function='DEVELOPMENT' OR (p_actor IS DISTINCT FROM d.project_manager_user_id
   AND NOT EXISTS(SELECT 1 FROM public.project_management_assignments a WHERE a.user_id=p_actor
    AND a.organization_id=d.organization_id AND a.ended_at IS NULL AND a.assignment_type IN ('PERMANENT','ACTING')
    AND (a.project_id=p_project OR a.operational_function_code='PROJECT_ASSURANCE_DELIVERY'))
   AND NOT EXISTS(SELECT 1 FROM public.project_team_participations x JOIN public.team_memberships y
    ON y.team_id=x.team_id AND y.left_at IS NULL AND y.user_id=p_actor
    WHERE x.project_id=p_project AND x.ended_at IS NULL AND x.team_function_code='DEVELOPMENT')))) END
$$;
CREATE FUNCTION public.epms_project_stage_lead(p_actor uuid,p_project uuid,p_participation uuid,p_function text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_stage_member(p_actor,p_project,p_participation,p_function) AND EXISTS (
 SELECT 1 FROM public.project_team_participations p
 JOIN public.team_leadership_assignments l ON l.team_id=p.team_id AND l.organization_id=p.organization_id
 JOIN public.team_memberships m ON m.team_membership_id=l.team_membership_id AND m.team_id=l.team_id
 JOIN public.security_user_roles r ON r.assignment_id=l.rbac_assignment_id AND r.user_id=l.user_id
 JOIN public.security_roles s ON s.role_id=r.role_id
 WHERE p.participation_id=p_participation AND p.project_id=p_project AND l.user_id=p_actor
 AND l.ended_at IS NULL AND m.left_at IS NULL AND m.user_id=p_actor
 AND s.code='TEAM_LEAD' AND s.is_active AND r.revoked_at IS NULL AND r.valid_from<=clock_timestamp()
 AND (r.valid_until IS NULL OR r.valid_until>clock_timestamp()))
$$;
CREATE FUNCTION public.epms_project_stage_team_ready(p_project uuid,p_participation uuid,p_function text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.project_team_participations p JOIN public.team_memberships m
  ON m.team_id=p.team_id AND m.organization_id=p.organization_id AND m.left_at IS NULL
 WHERE p.project_id=p_project AND (p_participation IS NULL OR p.participation_id=p_participation)
 AND p.team_function_code=p_function AND public.epms_project_stage_lead(m.user_id,p_project,p.participation_id,p_function))
$$;
CREATE FUNCTION public.epms_project_stage_pad(p_actor uuid,p_project uuid,p_function text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.projects d JOIN public.project_organizational_sections s
 ON s.organization_id=d.organization_id AND s.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
 WHERE d.project_id=p_project AND NOT d.is_archived AND public.epms_project_pad_has_authority(p_actor,s.section_id,
 CASE p_function WHEN 'REVIEW' THEN 'PROJECT_PAD_REVIEW_COORDINATE' WHEN 'RETURN_ASSESSMENT' THEN 'PROJECT_PAD_RETURN_COORDINATE' END))
$$;
CREATE FUNCTION public.epms_project_stage_pad_ready(p_project uuid,p_function text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.projects d JOIN public.project_management_assignments a ON a.organization_id=d.organization_id
 WHERE d.project_id=p_project AND a.ended_at IS NULL AND a.assignment_type IN ('PERMANENT','ACTING')
 AND a.operational_function_code='PROJECT_ASSURANCE_DELIVERY' AND public.epms_project_stage_pad(a.user_id,p_project,p_function))
$$;
CREATE FUNCTION public.epms_project_current_final_review(p_project uuid) RETURNS uuid
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT review_id FROM public.project_final_review_history WHERE project_id=p_project AND operation_code='REQUEST'
 ORDER BY project_version DESC LIMIT 1
$$;
CREATE FUNCTION public.epms_project_final_review_assignment(p_project uuid,p_review uuid) RETURNS uuid
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT participation_id FROM public.project_final_review_history WHERE project_id=p_project AND review_id=p_review
 AND operation_code='ASSIGN' ORDER BY project_version DESC LIMIT 1
$$;
CREATE FUNCTION public.epms_project_final_review_approved(p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT coalesce((SELECT h.operation_code='APPROVE' FROM public.project_final_review_history h
 WHERE h.project_id=p_project AND h.review_id=public.epms_project_current_final_review(p_project)
 ORDER BY h.project_version DESC LIMIT 1),false)
$$;
CREATE FUNCTION public.epms_project_final_review(p_actor uuid,p_project uuid,p_operation text,p_version bigint,
 p_review uuid,p_participation uuid,p_reason text,p_findings text,p_recommendations text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; a public.project_final_review_history%ROWTYPE; v_review uuid;
 v_current uuid; v_participation uuid; v_pm boolean; v_pad boolean; v_admin boolean; v_allowed boolean;
 v_transition text; v_version bigint; v_events jsonb; v_decided boolean; v_stage text;
BEGIN
 IF p_actor IS NULL OR p_project IS NULL OR p_operation IS NULL OR p_operation NOT IN
  ('READ','REQUEST','ASSIGN','FINDINGS','APPROVE','RETURN')
  OR (p_operation='READ' AND (p_review IS NULL OR p_version IS NOT NULL OR p_reason IS NOT NULL))
  OR (p_operation<>'READ' AND (p_version IS NULL OR p_version<0 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500))
  OR (p_operation='REQUEST' AND p_review IS NOT NULL) OR (p_operation<>'REQUEST' AND p_review IS NULL)
  OR ((p_operation='ASSIGN')<>(p_participation IS NOT NULL))
  OR (p_operation='FINDINGS' AND (p_findings IS NULL OR p_recommendations IS NULL
    OR length(btrim(p_findings)) NOT BETWEEN 1 AND 500 OR length(btrim(p_recommendations)) NOT BETWEEN 1 AND 500))
  OR (p_operation<>'FINDINGS' AND (p_findings IS NOT NULL OR p_recommendations IS NOT NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid final review command'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived AND setup_status_code='FINALIZED' FOR UPDATE;
 v_current:=public.epms_project_current_final_review(p_project);
 SELECT * INTO a FROM public.project_final_review_history WHERE project_id=p_project AND review_id=p_review
  AND operation_code='ASSIGN' ORDER BY project_version DESC LIMIT 1;
 v_pm:=public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE');
 v_pad:=public.epms_project_stage_pad(p_actor,p_project,'REVIEW');
 v_admin:=public.epms_project_followup_admin(p_actor,p_project);
 v_allowed:=CASE p_operation WHEN 'REQUEST' THEN v_pm WHEN 'ASSIGN' THEN v_pad
  WHEN 'READ' THEN v_pm OR v_pad OR v_admin OR public.epms_project_stage_member(p_actor,p_project,a.participation_id,'REVIEW')
  WHEN 'FINDINGS' THEN public.epms_project_stage_member(p_actor,p_project,a.participation_id,'REVIEW')
  ELSE public.epms_project_stage_lead(p_actor,p_project,a.participation_id,'REVIEW') END;
 IF d.project_id IS NULL OR NOT coalesce(v_allowed,false) OR (p_operation<>'REQUEST' AND NOT EXISTS(
  SELECT 1 FROM public.project_final_review_history WHERE project_id=p_project AND review_id=p_review AND operation_code='REQUEST')) THEN
  PERFORM public.epms_project_record_denial(p_actor,'FINAL_REVIEW_'||p_operation); RETURN NULL; END IF;
 IF p_operation='READ' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(h) ORDER BY h.project_version),'[]'::jsonb) INTO v_events
  FROM public.project_final_review_history h WHERE h.project_id=p_project AND h.review_id=p_review;
  RETURN jsonb_build_object('projectId',p_project,'reviewId',p_review,'version',d.version,'events',v_events)::text;
 END IF;
 IF d.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 v_stage:=CASE WHEN d.lifecycle_status_code='ON_HOLD' THEN d.resume_status_code ELSE d.lifecycle_status_code END;
 IF p_operation='REQUEST' THEN
  IF d.lifecycle_status_code<>'IN_PROGRESS' OR NOT public.epms_project_execution_ready(p_project)
   OR NOT public.epms_project_manual_blockers_clear(p_project,'IN_PROGRESS')
   OR NOT public.epms_project_stage_pad_ready(p_project,'REVIEW')
   OR NOT public.epms_project_stage_team_ready(p_project,NULL,'REVIEW')
   OR (v_current IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.project_final_review_history
    WHERE project_id=p_project AND review_id=v_current AND operation_code='RETURN')) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Final review request unavailable'; END IF;
  v_review:=uuidv7();
 ELSE
  IF p_review IS DISTINCT FROM v_current OR EXISTS(SELECT 1 FROM public.project_final_review_history
   WHERE project_id=p_project AND review_id=p_review AND operation_code='RETURN') THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Final review cycle closed'; END IF;
  v_review:=p_review; v_participation:=a.participation_id;
  v_decided:=EXISTS(SELECT 1 FROM public.project_final_review_history WHERE project_id=p_project AND review_id=p_review
   AND operation_code='APPROVE' AND project_version>a.project_version);
  IF p_operation='ASSIGN' THEN
   IF NOT public.epms_project_stage_team_ready(p_project,p_participation,'REVIEW')
    OR p_participation IS NOT DISTINCT FROM a.participation_id OR v_stage NOT IN ('IN_PROGRESS','IN_REVIEW')
    OR (a.event_id IS NULL AND d.lifecycle_status_code<>'IN_PROGRESS')
    OR (a.event_id IS NOT NULL AND v_stage<>'IN_REVIEW') THEN
    RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Final review assignment unavailable'; END IF;
   v_participation:=p_participation;
   IF a.event_id IS NULL THEN
    IF NOT public.epms_project_execution_ready(p_project) OR NOT public.epms_project_manual_blockers_clear(p_project,'IN_PROGRESS')
     OR NOT public.epms_project_manual_blockers_clear(p_project,'IN_REVIEW') THEN
     RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Final review entry blocked'; END IF;
    v_transition:='FINAL_REVIEW_ENTER';
   END IF;
  ELSE
   IF d.lifecycle_status_code<>'IN_REVIEW' OR v_decided OR NOT public.epms_project_stage_pad_ready(p_project,'REVIEW')
    OR NOT public.epms_project_stage_team_ready(p_project,a.participation_id,'REVIEW')
    OR NOT public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE')
    OR NOT public.epms_project_manual_blockers_clear(p_project,'IN_REVIEW') THEN
    RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Final review operation blocked'; END IF;
   IF p_operation IN ('APPROVE','RETURN') AND NOT EXISTS(SELECT 1 FROM public.project_final_review_history
    WHERE project_id=p_project AND review_id=p_review AND operation_code='FINDINGS' AND project_version>a.project_version) THEN
    RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Current independent findings required'; END IF;
   IF p_operation='RETURN' THEN
    IF NOT public.epms_project_stage_pad_ready(p_project,'RETURN_ASSESSMENT')
     OR NOT public.epms_project_stage_team_ready(p_project,NULL,'RETURN_ASSESSMENT') THEN
     RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Independent Returned Team unavailable'; END IF;
    v_transition:='FINAL_REVIEW_RETURN';
   END IF;
  END IF;
 END IF;
 v_version:=p_version+1;
 INSERT INTO public.project_final_review_history(review_id,organization_id,project_id,actor_user_id,project_version,
  operation_code,participation_id,reason,findings,recommendations)
 VALUES(v_review,d.organization_id,p_project,p_actor,v_version,p_operation,v_participation,btrim(p_reason),
  btrim(p_findings),btrim(p_recommendations));
 IF v_transition IS NULL THEN
  v_version:=public.epms_project_followup_version(p_actor,p_project,p_version);
 ELSE
  v_version:=public.epms_project_write_lifecycle(p_actor,p_project,v_transition,p_version,v_transition,p_reason);
  IF v_transition='FINAL_REVIEW_RETURN' AND NOT public.epms_project_stage_ready(p_project,'RETURNED') THEN
   v_version:=public.epms_project_write_lifecycle(NULL,p_project,'STAGE_HOLD',v_version,'RESOURCE_UNAVAILABLE',
    'System reconciliation: mandatory Returned eligibility lost');
  END IF;
 END IF;
 RETURN jsonb_build_object('projectId',p_project,'reviewId',v_review,'version',v_version,'operation',p_operation)::text;
END $$;
ALTER FUNCTION public.epms_project_stage_member(uuid,uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_stage_member(uuid,uuid,uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_stage_lead(uuid,uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_stage_lead(uuid,uuid,uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_stage_team_ready(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_stage_team_ready(uuid,uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_stage_pad(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_stage_pad(uuid,uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_stage_pad_ready(uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_stage_pad_ready(uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_current_final_review(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_current_final_review(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_final_review_assignment(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_final_review_assignment(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_final_review_approved(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_final_review_approved(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_final_review(uuid,uuid,text,bigint,uuid,uuid,text,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_final_review(uuid,uuid,text,bigint,uuid,uuid,text,text,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_final_review(uuid,uuid,text,bigint,uuid,uuid,text,text,text) TO epms_rbac_runtime;
