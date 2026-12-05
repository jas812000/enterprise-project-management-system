-- Current-stage authority and independent review completion.
SELECT pg_advisory_xact_lock(1832,12);
CREATE OR REPLACE FUNCTION public.epms_project_execution_ready(p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.projects d WHERE d.project_id=p_project
  AND d.setup_status_code='FINALIZED' AND NOT d.is_archived
  AND public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE')
  AND EXISTS (SELECT 1 FROM public.project_finalization_history f WHERE f.project_id=p_project)
  AND EXISTS (SELECT 1 FROM public.project_team_participations p
   JOIN public.project_team_classifications c ON c.classification_id=p.classification_id
    AND c.organization_id=p.organization_id AND c.team_id=p.team_id AND c.team_function_code=p.team_function_code
   WHERE p.project_id=p_project AND p.organization_id=d.organization_id AND p.team_function_code='DEVELOPMENT'
    AND p.ended_at IS NULL AND p.assigned_at<=clock_timestamp() AND c.ended_at IS NULL
    AND c.classified_at<=clock_timestamp() AND public.epms_project_team_eligible(p.team_id,d.organization_id))
  AND NOT EXISTS (SELECT 1 FROM public.project_team_participations p
   JOIN public.project_team_participations q ON q.project_id=p.project_id AND q.ended_at IS NULL
    AND q.team_function_code IN ('REVIEW','RETURN_ASSESSMENT')
   JOIN public.team_memberships a ON a.team_id=p.team_id AND a.left_at IS NULL
   JOIN public.team_memberships b ON b.team_id=q.team_id AND b.left_at IS NULL AND a.user_id=b.user_id
   WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.team_function_code='DEVELOPMENT'))
$$;
CREATE OR REPLACE FUNCTION public.epms_project_lifecycle_authorized(p_actor uuid,p_project uuid,p_operation text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
  AND d.setup_status_code='FINALIZED' AND CASE p_operation
  WHEN 'CANCEL' THEN public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ')
  WHEN 'SECURITY_HOLD' THEN d.project_manager_user_id IS NULL
  WHEN 'TEAM_HOLD' THEN d.lifecycle_status_code='IN_PROGRESS' AND NOT public.epms_project_execution_ready(p_project)
  WHEN 'START' THEN public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
  WHEN 'HOLD' THEN (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
   OR public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ'))
  WHEN 'RESUME' THEN (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
   OR public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ'))
  ELSE false END)
$$;
CREATE FUNCTION public.epms_project_interim_lead(p_actor uuid,p_project uuid,p_participation uuid)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_interim_reviewer(p_actor,p_project,p_participation) AND EXISTS (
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
ALTER FUNCTION public.epms_project_interim_lead(uuid,uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_interim_lead(uuid,uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

CREATE OR REPLACE FUNCTION public.epms_project_interim_review(p_actor uuid,p_project uuid,p_operation text,p_version bigint,
 p_review uuid,p_participation uuid,p_comment text,p_recommendations text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_section uuid; v_review uuid; v_participation uuid;
 v_request public.project_interim_review_history%ROWTYPE; v_assignment public.project_interim_review_history%ROWTYPE;
 v_pm boolean; v_pad boolean; v_allowed boolean; v_items jsonb; v_now timestamptz;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_actor IS NULL OR p_project IS NULL OR p_operation IS NULL
  OR p_operation NOT IN ('REQUEST','ASSIGN','COMPLETE','READ')
  OR (p_operation<>'READ' AND (p_version IS NULL OR p_version<0 OR p_comment IS NULL
   OR length(btrim(p_comment)) NOT BETWEEN 1 AND 500))
  OR (p_operation='REQUEST' AND (p_review IS NOT NULL OR p_participation IS NOT NULL))
  OR (p_operation IN ('ASSIGN','COMPLETE') AND p_review IS NULL)
  OR (p_operation='ASSIGN' AND p_participation IS NULL)
  OR (p_operation='COMPLETE' AND (p_participation IS NOT NULL OR p_recommendations IS NULL
   OR length(btrim(p_recommendations)) NOT BETWEEN 1 AND 500))
  OR (p_operation<>'COMPLETE' AND p_recommendations IS NOT NULL)
  OR (p_operation='READ' AND (p_review IS NULL OR p_version IS NOT NULL OR p_participation IS NOT NULL
   OR p_comment IS NOT NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid interim review request'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Interim review requires Read Committed isolation'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND setup_status_code='FINALIZED' FOR UPDATE;
 SELECT section_id INTO v_section FROM public.project_organizational_sections WHERE organization_id=d.organization_id
  AND operational_function_code='PROJECT_ASSURANCE_DELIVERY';
 v_pm:=public.epms_project_effective_pm(p_actor,p_project,CASE WHEN p_operation='READ' THEN 'PROJECT_READ'
  ELSE 'PROJECT_UPDATE' END);
 v_pad:=public.epms_project_pad_has_authority(p_actor,v_section,'PROJECT_PAD_REVIEW_COORDINATE');
 SELECT * INTO v_request FROM public.project_interim_review_history WHERE project_id=p_project
  AND review_id=p_review AND operation_code='REQUEST';
 SELECT * INTO v_assignment FROM public.project_interim_review_history WHERE project_id=p_project
  AND review_id=p_review AND operation_code='ASSIGN' ORDER BY project_version DESC LIMIT 1;
 v_allowed:=CASE p_operation WHEN 'REQUEST' THEN v_pm WHEN 'ASSIGN' THEN v_pad
  WHEN 'COMPLETE' THEN public.epms_project_interim_lead(p_actor,p_project,v_assignment.participation_id)
   AND p_actor IS DISTINCT FROM v_request.actor_user_id AND p_actor IS DISTINCT FROM v_assignment.actor_user_id
  WHEN 'READ' THEN v_pm OR v_pad OR public.epms_project_interim_reviewer(p_actor,p_project,v_assignment.participation_id)
  ELSE false END;
 IF d.project_id IS NULL OR NOT coalesce(v_allowed,false) OR (p_operation<>'REQUEST' AND v_request.review_id IS NULL) THEN
  PERFORM public.epms_project_record_denial(p_actor,'INTERIM_'||p_operation); RETURN NULL; END IF;
 IF p_operation='READ' THEN
  SELECT jsonb_agg(jsonb_build_object('operation',h.operation_code,'actorUserId',h.actor_user_id,
   'participationId',h.participation_id,'version',h.project_version,'comment',h.comment,
   'recommendations',h.recommendations,'occurredAt',h.occurred_at) ORDER BY h.project_version) INTO v_items
  FROM public.project_interim_review_history h WHERE h.project_id=p_project AND h.review_id=p_review;
  RETURN jsonb_build_object('reviewId',p_review,'projectId',p_project,'version',d.version,'events',v_items)::text;
 END IF;
 IF p_version<>d.version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 IF d.lifecycle_status_code<>'IN_PROGRESS' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Interim review requires Project execution'; END IF;
 IF NOT public.epms_project_execution_ready(p_project) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project execution eligibility unavailable'; END IF;
 IF p_operation='REQUEST' THEN
  IF NOT EXISTS (SELECT 1 FROM public.project_management_assignments a WHERE a.section_id=v_section
    AND a.ended_at IS NULL AND a.assignment_type IN ('PERMANENT','ACTING')
    AND public.epms_project_pad_has_authority(a.user_id,v_section,'PROJECT_PAD_REVIEW_COORDINATE')) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Interim review requires eligible PAD management'; END IF;
  v_review:=uuidv7();
 ELSIF p_operation='ASSIGN' THEN
  IF v_assignment.participation_id IS NOT DISTINCT FROM p_participation
   OR EXISTS (SELECT 1 FROM public.project_interim_review_history h WHERE h.review_id=p_review
    AND h.operation_code='COMPLETE') OR NOT EXISTS (SELECT 1 FROM public.project_team_participations p
   JOIN public.team_memberships m ON m.team_id=p.team_id AND m.left_at IS NULL
   WHERE p.participation_id=p_participation AND p.project_id=p_project
    AND public.epms_project_interim_reviewer(m.user_id,p_project,p_participation)) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Interim review assignment unavailable'; END IF;
  v_review:=p_review; v_participation:=p_participation;
 ELSE
  IF EXISTS (SELECT 1 FROM public.project_interim_review_history h WHERE h.review_id=p_review
    AND h.operation_code='COMPLETE') THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Interim review already completed'; END IF;
  v_review:=p_review; v_participation:=v_assignment.participation_id;
 END IF;
 v_now:=clock_timestamp();
 UPDATE public.projects SET version=version+1,updated_by_user_id=p_actor,updated_at=v_now
  WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_interim_review_history(review_id,organization_id,project_id,actor_user_id,
  operation_code,participation_id,project_version,comment,recommendations,occurred_at)
 VALUES(v_review,d.organization_id,p_project,p_actor,p_operation,v_participation,d.version,btrim(p_comment),
  btrim(p_recommendations),v_now);
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
 VALUES(d.organization_id,d.project_id,p_actor,'SAVE',d.version,to_jsonb(d));
 RETURN jsonb_build_object('reviewId',v_review,'projectId',p_project,'version',d.version,
  'lifecycleStatus',d.lifecycle_status_code,'operation',p_operation)::text;
END $$;
