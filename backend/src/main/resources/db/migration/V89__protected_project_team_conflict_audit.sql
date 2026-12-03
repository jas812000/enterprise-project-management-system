-- B5.10: audit rejected Team allocation changes without weakening conflict checks.
SELECT pg_advisory_xact_lock(1832,12);
CREATE OR REPLACE FUNCTION public.epms_project_change_team(p_actor uuid,p_project uuid,p_operation text,
 p_version bigint,p_previous uuid,p_target uuid,p_reason_code text,p_reason text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; prior public.project_team_participations%ROWTYPE;
 c public.project_team_classifications%ROWTYPE; v_section uuid; v_allowed boolean;
 v_new uuid; v_now timestamptz; v_message text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN
 IF p_operation IS NULL OR p_operation NOT IN ('REMOVE_TEAM','REPLACE_TEAM')
  OR p_version IS NULL OR p_version<0 OR p_previous IS NULL
  OR p_reason_code IS NULL OR p_reason_code NOT IN ('REASSIGNMENT','PROJECT_REQUIREMENTS_CHANGED','OTHER')
  OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
  OR ((p_operation='REPLACE_TEAM') IS DISTINCT FROM (p_target IS NOT NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Project Team change';
 END IF;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code='PLANNED'))
  FOR UPDATE;
 SELECT * INTO prior FROM public.project_team_participations WHERE participation_id=p_previous
  AND project_id=p_project AND organization_id=d.organization_id;
 SELECT section_id INTO v_section FROM public.project_organizational_sections
  WHERE organization_id=d.organization_id AND operational_function_code='PROJECT_ASSURANCE_DELIVERY';
 v_allowed:=CASE WHEN prior.team_function_code='DEVELOPMENT' THEN
  public.epms_project_effective_pm(p_actor,p_project,'PROJECT_DEVELOPMENT_TEAM_ALLOCATE')
  WHEN prior.team_function_code IN ('REVIEW','RETURN_ASSESSMENT','DELIVERY') THEN
  public.epms_project_pad_has_authority(p_actor,v_section,'PROJECT_PAD_TEAM_ALLOCATE') ELSE false END;
 IF d.project_id IS NULL OR NOT coalesce(v_allowed,false) THEN
  PERFORM public.epms_project_record_denial(p_actor,p_operation); RETURN NULL;
 END IF;
 IF p_version<>d.version OR prior.ended_at IS NOT NULL THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project Team context';
 END IF;
 -- Do not remove the last required function from a finalized Project.
 IF d.setup_status_code='FINALIZED' AND p_operation='REMOVE_TEAM' AND NOT EXISTS (
  SELECT 1 FROM public.project_team_participations p JOIN public.project_team_classifications pc
   ON pc.classification_id=p.classification_id AND pc.ended_at IS NULL
  WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.participation_id<>p_previous
   AND p.team_function_code=prior.team_function_code AND public.epms_project_team_eligible(p.team_id,d.organization_id)) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Finalized Project requires replacement Team';
 END IF;
 IF p_operation='REPLACE_TEAM' THEN
  SELECT * INTO c FROM public.project_team_classifications WHERE team_id=p_target
   AND organization_id=d.organization_id AND ended_at IS NULL;
  IF c.classification_id IS NULL OR c.team_function_code<>prior.team_function_code OR p_target=prior.team_id
   OR NOT public.epms_project_team_eligible(p_target,d.organization_id)
   OR NOT public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE')
   OR EXISTS (SELECT 1 FROM public.project_team_participations p WHERE p.project_id=p_project
    AND p.team_id=p_target AND p.ended_at IS NULL) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Ineligible replacement Team';
  END IF;
  IF c.team_function_code='DEVELOPMENT' AND EXISTS (SELECT 1 FROM public.team_memberships m
   WHERE m.team_id=p_target AND m.user_id=d.project_manager_user_id AND m.left_at IS NULL) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project Manager Development Team conflict';
  END IF;
  IF EXISTS (SELECT 1 FROM public.project_team_participations p
   JOIN public.team_memberships om ON om.team_id=p.team_id AND om.left_at IS NULL
   JOIN public.team_memberships nm ON nm.team_id=p_target AND nm.left_at IS NULL AND nm.user_id=om.user_id
   WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.participation_id<>p_previous
    AND ((c.team_function_code='DEVELOPMENT' AND p.team_function_code IN ('REVIEW','RETURN_ASSESSMENT'))
    OR (p.team_function_code='DEVELOPMENT' AND c.team_function_code IN ('REVIEW','RETURN_ASSESSMENT')))) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Independent Team membership conflict';
  END IF;
 END IF;
 v_now:=clock_timestamp();
 UPDATE public.project_team_participations SET ended_at=v_now,ended_by_user_id=p_actor,
  end_reason_code=p_reason_code,end_comment=btrim(p_reason) WHERE participation_id=p_previous;
 IF p_operation='REPLACE_TEAM' THEN
  INSERT INTO public.project_team_participations(organization_id,project_id,team_id,team_function_code,
   classification_id,assigned_by_user_id,assigned_at)
  VALUES(d.organization_id,p_project,p_target,c.team_function_code,c.classification_id,p_actor,v_now)
  RETURNING participation_id INTO v_new;
 END IF;
 -- Existing V70/V72 triggers preserve invalidation of acceptance evidence after loss of continuity.
 UPDATE public.projects SET version=version+1,updated_at=v_now,updated_by_user_id=p_actor
  WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
 VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 INSERT INTO public.project_team_change_history(organization_id,project_id,actor_user_id,operation,
  previous_participation_id,replacement_participation_id,reason_code,reason,project_version,occurred_at)
 VALUES(d.organization_id,p_project,p_actor,p_operation,p_previous,v_new,p_reason_code,btrim(p_reason),d.version,v_now);
 RETURN d.version;
 EXCEPTION WHEN check_violation THEN
  GET STACKED DIAGNOSTICS v_message=MESSAGE_TEXT;
  IF v_message NOT IN ('Finalized Project requires replacement Team','Ineligible replacement Team',
      'Project Manager Development Team conflict','Independent Team membership conflict',
      'Project independence conflict') THEN RAISE; END IF;
  PERFORM public.epms_project_record_denial(p_actor,p_operation);
  RETURN -1;
 END;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_change_team(uuid,uuid,text,bigint,uuid,uuid,text,text)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_change_team(uuid,uuid,text,bigint,uuid,uuid,text,text) TO epms_rbac_runtime;
