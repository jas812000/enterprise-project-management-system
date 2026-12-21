-- Phase 22: discovery for existing protected operational commands, never a new mutation authority.
SELECT pg_advisory_xact_lock(1832,12);

CREATE FUNCTION public.epms_project_lifecycle_workspace(p_actor uuid,p_project uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_org uuid; v_pm boolean; v_pm_read boolean; v_pad boolean;
 v_admin boolean; v_lead boolean; v_review_pad boolean; v_return_pad boolean; v_delivery_pad boolean;
 v_closeout boolean; v_dev boolean; v_recipient boolean; v_member boolean; v_delivery_lead boolean;
 v_blocker boolean; v_active boolean; v_current uuid; v_assigned uuid; v_review_member boolean;
 v_review_lead boolean; v_follow_member boolean; v_follow_lead boolean; v_complete boolean;
 v_delivery public.project_delivery_history%ROWTYPE; r record; v_interim jsonb:='[]';
 v_final jsonb:='[]'; v_returns jsonb:='[]'; v_read jsonb; v_follow jsonb; v_data jsonb;
 v_requests jsonb; v_blockers jsonb; v_delivery_read jsonb; v_teams jsonb; v_people jsonb;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND organization_id=v_org
  AND NOT is_archived AND setup_status_code='FINALIZED';
 IF d.project_id IS NULL OR NOT coalesce(public.epms_project_collaboration_scope(p_actor,p_project),false) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project lifecycle workspace unavailable'; END IF;
 v_pm:=coalesce(public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE'),false);
 v_pm_read:=coalesce(public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ'),false);
 v_pad:=public.epms_project_followup_pad(p_actor,p_project);
 v_admin:=public.epms_project_followup_admin(p_actor,p_project);
 v_lead:=public.epms_project_followup_team_lead(p_actor,p_project);
 v_review_pad:=public.epms_project_stage_pad(p_actor,p_project,'REVIEW');
 v_return_pad:=public.epms_project_stage_pad(p_actor,p_project,'RETURN_ASSESSMENT');
 v_delivery_pad:=public.epms_project_delivery_pad(p_actor,p_project,false);
 v_closeout:=public.epms_project_delivery_pad(p_actor,p_project,true);
 v_dev:=public.epms_project_development_actor(p_actor,p_project);
 v_blocker:=public.epms_project_blocker_authority(p_actor,p_project);
 v_active:=d.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED');
 v_current:=public.epms_project_current_final_review(p_project);
 SELECT * INTO v_delivery FROM public.epms_project_delivery_assignment(p_project);
 IF d.lifecycle_status_code IN ('DELIVERED','COMPLETED') OR d.resume_status_code='DELIVERED' THEN
  SELECT * INTO v_delivery FROM public.project_delivery_history WHERE project_id=p_project AND operation_code='DELIVER';
 END IF;
 v_member:=coalesce(public.epms_project_delivery_member(p_actor,p_project,v_delivery.participation_id),false);
 v_delivery_lead:=coalesce(public.epms_project_delivery_lead(p_actor,p_project,v_delivery.participation_id),false);
 v_recipient:=coalesce(public.epms_project_recipient_eligible(p_actor,p_project) AND p_actor=(
  SELECT recipient_user_id FROM public.project_acceptance_recipient_history
  WHERE project_id=p_project ORDER BY project_version DESC LIMIT 1),false);

 -- Existing READ functions enforce all history visibility and delivery evidence redaction.
 FOR r IN SELECT review_id,actor_user_id FROM public.project_interim_review_history
  WHERE project_id=p_project AND operation_code='REQUEST' ORDER BY project_version LOOP
  SELECT participation_id INTO v_assigned FROM public.project_interim_review_history
   WHERE project_id=p_project AND review_id=r.review_id AND operation_code='ASSIGN' ORDER BY project_version DESC LIMIT 1;
  v_review_member:=coalesce(public.epms_project_interim_reviewer(p_actor,p_project,v_assigned),false);
  v_review_lead:=coalesce(public.epms_project_interim_lead(p_actor,p_project,v_assigned),false);
  v_follow_member:=v_review_member AND NOT v_admin AND NOT v_pm AND NOT v_pad AND NOT EXISTS(
   SELECT 1 FROM public.security_user_roles g JOIN public.security_roles s ON s.role_id=g.role_id
   WHERE g.user_id=p_actor AND s.code='SYSTEM_ADMIN' AND s.is_active AND g.revoked_at IS NULL
   AND g.valid_from<=clock_timestamp() AND (g.valid_until IS NULL OR g.valid_until>clock_timestamp()));
  v_follow_lead:=v_follow_member AND v_review_lead;
  v_complete:=EXISTS(SELECT 1 FROM public.project_interim_review_history
   WHERE project_id=p_project AND review_id=r.review_id AND operation_code='COMPLETE');
  v_read:=NULL; v_follow:=NULL;
  IF v_pm_read OR v_pad OR v_review_member THEN
   v_read:=public.epms_project_interim_review(p_actor,p_project,'READ',NULL,r.review_id,NULL,NULL,NULL)::jsonb;
  END IF;
  IF v_assigned IS NOT NULL AND (v_pm OR v_pad OR v_follow_member OR (v_admin AND EXISTS(
   SELECT 1 FROM public.project_interim_followup_history WHERE project_id=p_project AND review_id=r.review_id
    AND operation_code='ESCALATE'))) THEN
   v_follow:=public.epms_project_interim_followup(p_actor,p_project,r.review_id,'READ',NULL,NULL,NULL,NULL,NULL)::jsonb;
  END IF;
  IF v_read IS NOT NULL OR v_follow IS NOT NULL THEN
   v_interim:=v_interim||jsonb_build_array(jsonb_build_object('id',r.review_id,'history',v_read,'followup',v_follow,
    'canAssign',v_pad AND NOT v_complete AND d.lifecycle_status_code='IN_PROGRESS',
    'canComplete',v_review_lead AND NOT v_complete AND d.lifecycle_status_code='IN_PROGRESS'
     AND p_actor<>r.actor_user_id AND NOT EXISTS(SELECT 1 FROM public.project_interim_review_history
       WHERE project_id=p_project AND review_id=r.review_id AND operation_code='ASSIGN'
       AND participation_id=v_assigned AND actor_user_id=p_actor),
    'canClarify',v_pm OR v_pad,'canRespond',v_follow_member,'canAmend',v_follow_lead,
    'canAcknowledge',v_admin,'complete',v_complete,'assignment',v_assigned));
  END IF;
 END LOOP;
 FOR r IN SELECT review_id FROM public.project_final_review_history
  WHERE project_id=p_project AND operation_code='REQUEST' ORDER BY project_version LOOP
  v_assigned:=public.epms_project_final_review_assignment(p_project,r.review_id);
  v_review_member:=coalesce(public.epms_project_stage_member(p_actor,p_project,v_assigned,'REVIEW'),false);
  v_review_lead:=coalesce(public.epms_project_stage_lead(p_actor,p_project,v_assigned,'REVIEW'),false);
  IF v_pm OR v_review_pad OR v_admin OR v_review_member THEN
   v_read:=public.epms_project_final_review(p_actor,p_project,'READ',NULL,r.review_id,NULL,NULL,NULL,NULL)::jsonb;
   v_final:=v_final||jsonb_build_array(jsonb_build_object('id',r.review_id,'history',v_read,'assignment',v_assigned,
    'current',r.review_id=v_current,'canAssign',v_review_pad,'canFindings',v_review_member,'canDecide',v_review_lead));
  END IF;
  IF EXISTS(SELECT 1 FROM public.project_final_review_history WHERE project_id=p_project AND review_id=r.review_id AND operation_code='RETURN') THEN
   v_assigned:=public.epms_project_returned_assignment(p_project,r.review_id);
   v_review_member:=coalesce(public.epms_project_stage_member(p_actor,p_project,v_assigned,'RETURN_ASSESSMENT'),false);
   v_review_lead:=coalesce(public.epms_project_stage_lead(p_actor,p_project,v_assigned,'RETURN_ASSESSMENT'),false);
   IF v_pm OR v_return_pad OR v_admin OR v_dev OR v_review_member THEN
    v_read:=public.epms_project_returned_workflow(p_actor,p_project,'READ',NULL,r.review_id,NULL,NULL,NULL,NULL,NULL)::jsonb;
    v_returns:=v_returns||jsonb_build_array(jsonb_build_object('id',r.review_id,'history',v_read,'assignment',v_assigned,
     'current',r.review_id=v_current,'canAssign',v_return_pad,'canDeficiency',v_review_member,
     'canSubmit',v_pm OR v_dev,'canVerify',v_review_lead,'canRestart',v_pm));
   END IF;
  END IF;
 END LOOP;
 IF v_pm OR v_pad OR v_admin OR v_lead THEN
  v_requests:=public.epms_project_lifecycle_request(p_actor,p_project,'READ',NULL,NULL,NULL,NULL,NULL)::jsonb;
 END IF;
 IF v_blocker THEN
  v_blockers:=public.epms_project_operational_blocker(p_actor,p_project,'READ',NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL)::jsonb;
 END IF;
 IF v_pm OR v_delivery_pad OR v_closeout OR v_member OR v_recipient THEN
  v_delivery_read:=public.epms_project_delivery(p_actor,p_project,'READ',NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL)::jsonb;
 END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',p.participation_id,'name',t.name,'kind',p.team_function_code)
  ORDER BY t.name,p.participation_id),'[]') INTO v_teams
 FROM public.project_team_participations p JOIN public.teams t USING(team_id)
 WHERE p.project_id=p_project AND p.ended_at IS NULL AND CASE p.team_function_code
 WHEN 'REVIEW' THEN v_review_pad AND public.epms_project_stage_team_ready(p_project,p.participation_id,'REVIEW')
  OR v_pad AND EXISTS(SELECT 1 FROM public.team_memberships m WHERE m.team_id=p.team_id AND m.left_at IS NULL
     AND public.epms_project_interim_reviewer(m.user_id,p_project,p.participation_id))
 WHEN 'RETURN_ASSESSMENT' THEN v_return_pad AND public.epms_project_stage_team_ready(p_project,p.participation_id,'RETURN_ASSESSMENT')
 WHEN 'DELIVERY' THEN v_delivery_pad AND public.epms_project_delivery_team_ready(p_project,p.participation_id)
 ELSE false END;
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',u.user_id,'name',concat_ws(' ',u.first_name,u.last_name),
  'blocker',v_blocker AND public.epms_project_blocker_authority(u.user_id,p_project),
  'attendee',v_pm AND public.epms_project_collaboration_scope(u.user_id,p_project)) ORDER BY u.last_name,u.first_name,u.user_id),'[]')
 INTO v_people FROM public.users u JOIN public.account_types a USING(account_type_id)
 WHERE u.organization_id=v_org AND u.is_active AND NOT u.is_archived AND a.code='HUMAN'
 AND ((v_blocker AND public.epms_project_blocker_authority(u.user_id,p_project))
  OR (v_pm AND d.lifecycle_status_code='DELIVERED' AND public.epms_project_collaboration_scope(u.user_id,p_project)));
 v_data:=jsonb_build_object('version',d.version,'status',d.lifecycle_status_code,'resumeStatus',d.resume_status_code,
  'actorId',p_actor,'active',v_active,'pm',v_pm,'pad',v_pad,'admin',v_admin,'lead',v_lead,
  'canStart',d.lifecycle_status_code='PLANNED' AND public.epms_project_lifecycle_authorized(p_actor,p_project,'START'),
  'canHold',v_active AND d.lifecycle_status_code<>'ON_HOLD' AND public.epms_project_lifecycle_authorized(p_actor,p_project,'HOLD'),
  'canResume',d.lifecycle_status_code='ON_HOLD' AND public.epms_project_lifecycle_authorized(p_actor,p_project,'RESUME'),
  'canCancel',v_active AND public.epms_project_lifecycle_authorized(p_actor,p_project,'CANCEL'),
  'canRequestFinal',v_pm AND d.lifecycle_status_code='IN_PROGRESS' AND (v_current IS NULL OR EXISTS(
   SELECT 1 FROM public.project_final_review_history WHERE project_id=p_project AND review_id=v_current AND operation_code='RETURN')),
  'canRequestInterim',v_pm AND d.lifecycle_status_code='IN_PROGRESS',
  'deliveryPad',v_delivery_pad,'closeout',v_closeout,'deliveryMember',v_member,'deliveryLead',v_delivery_lead,
  'recipient',v_recipient,'deliveryApproved',v_delivery_read IS NOT NULL AND public.epms_project_delivery_approval(p_project) IS NOT NULL,
  'deliveryAssignment',CASE WHEN v_delivery_read IS NOT NULL THEN v_delivery.participation_id END,
  'deliveryAssignmentVersion',CASE WHEN v_delivery_read IS NOT NULL THEN v_delivery.assignment_version END,
  'interim',v_interim,'finalReviews',v_final,'returned',v_returns,'requests',v_requests,'blockers',v_blockers,
  'delivery',v_delivery_read,'teams',v_teams,'people',v_people,
  'holdReasons',CASE WHEN v_active AND (v_pm OR v_pad OR v_admin OR v_lead) THEN
   (SELECT jsonb_agg(jsonb_build_object('id',code,'name',display_name) ORDER BY sort_order) FROM public.project_hold_reasons WHERE is_active) ELSE '[]'::jsonb END,
  'cancelReasons',CASE WHEN v_active AND (v_pm OR v_pad OR v_admin) THEN
   (SELECT jsonb_agg(jsonb_build_object('id',code,'name',display_name) ORDER BY sort_order) FROM public.project_cancellation_reasons WHERE is_active) ELSE '[]'::jsonb END);
 RETURN v_data::text;
END $$;
ALTER FUNCTION public.epms_project_lifecycle_workspace(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_lifecycle_workspace(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_lifecycle_workspace(uuid,uuid) TO epms_rbac_runtime;
DO $$ BEGIN
 IF NOT public.epms_project_scanner_boundary_valid() THEN RAISE EXCEPTION 'Scanner boundary changed'; END IF;
END $$;
