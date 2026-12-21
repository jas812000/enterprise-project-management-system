-- Phase 22: scoped supporting-workflow discovery, with existing protected commands unchanged.
SELECT pg_advisory_xact_lock(1832,12);

CREATE FUNCTION public.epms_project_support_workspace(p_actor uuid,p_project uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_org uuid; v_section uuid; v_active boolean;
 v_collaboration boolean; v_admin boolean; v_pm boolean; v_review boolean; v_delivery boolean; v_closeout boolean;
 v_calendar boolean; v_kinds jsonb; v_people jsonb; v_targets jsonb; v_management jsonb:='[]'; v_teams jsonb:='[]';
 v_replacements jsonb; v_candidates jsonb; v_alternates jsonb; v_context jsonb; v_incumbent public.project_management_assignments%ROWTYPE;
 v_scope text; v_can_activate boolean; v_development boolean; v_pad_allocate boolean; r record;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND organization_id=v_org AND NOT is_archived;
 IF d.project_id IS NULL OR NOT coalesce(public.epms_project_portfolio_scope(p_actor,p_project),false) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project support workspace unavailable'; END IF;
 v_active:=d.setup_status_code='PENDING_SETUP' OR d.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED');
 v_collaboration:=public.epms_project_collaboration_scope(p_actor,p_project);
 v_admin:=public.epms_project_role_allowed(p_actor,v_org,'ORG_ADMIN','PROJECT_READ');
 v_pm:=public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE');
 v_review:=public.epms_project_stage_pad(p_actor,p_project,'REVIEW');
 v_delivery:=public.epms_project_delivery_pad(p_actor,p_project,false);
 v_closeout:=public.epms_project_delivery_pad(p_actor,p_project,true);
 v_calendar:=d.setup_status_code='FINALIZED' AND (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
  OR v_review OR v_delivery OR v_closeout OR public.epms_project_stage_pad(p_actor,p_project,'RETURN_ASSESSMENT')
  OR public.epms_project_delivery_verifier(p_actor,p_project)
  OR (public.epms_project_recipient_eligible(p_actor,p_project) AND p_actor=(SELECT recipient_user_id
    FROM public.project_acceptance_recipient_history WHERE project_id=p_project ORDER BY project_version DESC LIMIT 1))
  OR EXISTS(SELECT 1 FROM public.project_team_participations p WHERE p.project_id=p_project
    AND (public.epms_project_stage_member(p_actor,p_project,p.participation_id,'REVIEW')
      OR public.epms_project_stage_member(p_actor,p_project,p.participation_id,'RETURN_ASSESSMENT'))));
 SELECT coalesce(jsonb_agg(k.kind),'[]') INTO v_kinds FROM unnest(ARRAY['MILESTONE','INTERIM_REVIEW','FINAL_REVIEW',
   'TRAINING','DELIVERY','ACCEPTANCE','AAR']) k(kind)
 WHERE v_calendar AND v_active AND d.lifecycle_status_code<>'ON_HOLD'
  AND (d.lifecycle_status_code<>'DELIVERED' OR k.kind='AAR')
  AND (v_pm OR CASE k.kind WHEN 'MILESTONE' THEN false WHEN 'INTERIM_REVIEW' THEN v_review
  WHEN 'FINAL_REVIEW' THEN v_review WHEN 'AAR' THEN v_closeout ELSE v_delivery END);
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',u.user_id,'name',concat_ws(' ',u.first_name,u.last_name))
  ORDER BY u.last_name,u.first_name,u.user_id),'[]') INTO v_people FROM public.users u
 WHERE v_collaboration AND u.organization_id=v_org AND u.user_id<>p_actor AND public.epms_project_collaboration_scope(u.user_id,p_project);
 WITH targets AS (
  SELECT 'MILESTONE'::text AS kind,item_id AS id,title AS name FROM public.project_schedule_items
   WHERE project_id=p_project AND kind='MILESTONE' AND removed_at IS NULL
  UNION ALL SELECT 'REVIEW',review_id,'Interim review · revision '||project_version FROM public.project_interim_review_history
   WHERE project_id=p_project AND operation_code='REQUEST'
  UNION ALL SELECT 'REVIEW',review_id,'Final review · revision '||project_version FROM public.project_final_review_history
   WHERE project_id=p_project AND operation_code='REQUEST'
  UNION ALL SELECT 'RETURN',review_id,'Returned review · revision '||project_version FROM public.project_final_review_history
   WHERE project_id=p_project AND operation_code='RETURN'
  UNION ALL SELECT 'RETURN',deficiency_id,'Deficiency · revision '||project_version FROM public.project_returned_history
   WHERE project_id=p_project AND operation_code='DEFICIENCY'
  UNION ALL SELECT 'ACCEPTANCE',criterion_id,title FROM public.project_acceptance_criteria WHERE project_id=p_project
  UNION ALL SELECT CASE WHEN operation_code IN ('AAR_RECORD','AAR_VERIFY') THEN 'AAR' ELSE 'DELIVERY' END,
   event_id,operation_code||' · revision '||project_version FROM public.project_delivery_history WHERE project_id=p_project
 )
 SELECT coalesce(jsonb_agg(jsonb_build_object('kind',t.kind,'id',t.id,'name',t.name,'people',
  (SELECT coalesce(jsonb_agg(p.value),'[]') FROM jsonb_array_elements(v_people) p(value)
   WHERE public.epms_project_comment_scope((p.value->>'id')::uuid,p_project,t.kind,t.id)))
  ORDER BY t.kind,t.name,t.id),'[]') INTO v_targets FROM targets t
 WHERE v_collaboration AND public.epms_project_comment_scope(p_actor,p_project,t.kind,t.id);
 SELECT section_id INTO v_section FROM public.project_organizational_sections
 WHERE organization_id=v_org AND operational_function_code='PROJECT_ASSURANCE_DELIVERY';
 FOREACH v_scope IN ARRAY ARRAY['PM','PAD'] LOOP
  IF NOT v_active OR NOT public.epms_project_role_allowed(p_actor,v_org,'ORG_ADMIN',
     CASE WHEN v_scope='PM' THEN 'PROJECT_MANAGER_APPOINT' ELSE 'PAD_MANAGER_APPOINT' END) THEN CONTINUE; END IF;
  v_context:=public.epms_project_management_alternates(p_actor,p_project,v_scope,'READ',NULL,NULL,NULL,NULL,NULL,NULL)::jsonb;
  SELECT * INTO v_incumbent FROM public.project_management_assignments m WHERE m.assignment_id=(v_context->>'incumbentAssignmentId')::uuid;
  SELECT coalesce(jsonb_agg(x.value||jsonb_build_object('name',concat_ws(' ',u.first_name,u.last_name))
   ORDER BY (x.value->>'priority')::integer),'[]') INTO v_alternates
  FROM jsonb_array_elements(v_context->'alternates') x(value) JOIN public.users u ON u.user_id=(x.value->>'userId')::uuid;
  SELECT coalesce(jsonb_agg(jsonb_build_object('id',u.user_id,'name',concat_ws(' ',u.first_name,u.last_name),
   'canDesignate',NOT EXISTS(SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=u.user_id
    AND m.ended_at IS NULL AND ((v_scope='PM' AND m.project_id=p_project) OR (v_scope='PAD' AND m.section_id=v_section))),
   'canReplace',u.user_id IS DISTINCT FROM v_incumbent.user_id OR v_incumbent.assignment_type='ACTING')
   ORDER BY u.last_name,u.first_name,u.user_id),'[]') INTO v_candidates
  FROM public.users u WHERE u.organization_id=v_org AND u.user_id<>p_actor AND u.is_active AND NOT u.is_archived
   AND NOT u.security_restricted AND u.employment_status='ACTIVE'
   AND (v_scope='PM' OR public.epms_employee_job_code(u.user_id)='PAD_MANAGER')
   AND (public.epms_project_alternate_eligible(v_org,p_project,v_scope,u.user_id)
     OR (v_scope='PAD' AND u.user_id=v_incumbent.user_id AND v_incumbent.assignment_type='ACTING'));
  v_can_activate:=v_incumbent.assignment_id IS NOT NULL AND v_incumbent.user_id<>p_actor
   AND EXISTS(SELECT 1 FROM jsonb_array_elements(v_alternates) a WHERE (a->>'eligible')::boolean)
   AND CASE v_scope WHEN 'PM' THEN EXISTS(SELECT 1 FROM unnest(ARRAY['PROJECT_READ','PROJECT_UPDATE','PROJECT_DEVELOPMENT_TEAM_ALLOCATE']) x(code)
    WHERE NOT public.epms_project_effective_pm(v_incumbent.user_id,p_project,x.code))
   ELSE EXISTS(SELECT 1 FROM unnest(ARRAY['PROJECT_PAD_TEAM_ALLOCATE','PROJECT_PAD_OVERSIGHT_READ','PROJECT_PAD_REVIEW_COORDINATE',
    'PROJECT_PAD_RETURN_COORDINATE','PROJECT_PAD_DELIVERY_COORDINATE','PROJECT_PAD_CLOSEOUT_VERIFY']) x(code)
    WHERE NOT public.epms_project_pad_has_authority(v_incumbent.user_id,v_section,x.code)) END;
  v_management:=v_management||jsonb_build_array(jsonb_build_object('scope',v_scope,
   'incumbentAssignmentId',v_incumbent.assignment_id,'incumbentName',(SELECT concat_ws(' ',u.first_name,u.last_name)
     FROM public.users u WHERE u.user_id=v_incumbent.user_id),'assignmentType',v_incumbent.assignment_type,
   'alternates',v_alternates,'candidates',v_candidates,'canActivate',v_can_activate));
 END LOOP;
 v_development:=v_active AND public.epms_project_effective_pm(p_actor,p_project,'PROJECT_DEVELOPMENT_TEAM_ALLOCATE');
 v_pad_allocate:=v_active AND public.epms_project_pad_has_authority(p_actor,v_section,'PROJECT_PAD_TEAM_ALLOCATE');
 FOR r IN SELECT p.participation_id,p.team_id,p.team_function_code,t.name FROM public.project_team_participations p
  JOIN public.teams t USING(team_id) WHERE p.project_id=p_project AND p.ended_at IS NULL
  AND CASE p.team_function_code WHEN 'DEVELOPMENT' THEN v_development ELSE v_pad_allocate END
  ORDER BY t.name,p.participation_id LOOP
  SELECT coalesce(jsonb_agg(jsonb_build_object('id',t.team_id,'name',t.name) ORDER BY t.name,t.team_id),'[]') INTO v_replacements
  FROM public.teams t JOIN public.project_team_classifications c USING(team_id)
  WHERE t.organization_id=v_org AND c.organization_id=v_org AND c.ended_at IS NULL AND c.team_function_code=r.team_function_code
   AND public.epms_project_team_eligible(t.team_id,v_org)
   AND public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE')
   AND NOT EXISTS(SELECT 1 FROM public.project_team_participations p WHERE p.project_id=p_project AND p.team_id=t.team_id AND p.ended_at IS NULL)
   AND NOT (c.team_function_code='DEVELOPMENT' AND EXISTS(SELECT 1 FROM public.team_memberships m
    WHERE m.team_id=t.team_id AND m.user_id=d.project_manager_user_id AND m.left_at IS NULL))
   AND NOT EXISTS(SELECT 1 FROM public.project_team_participations p
    JOIN public.team_memberships om ON om.team_id=p.team_id AND om.left_at IS NULL
    JOIN public.team_memberships nm ON nm.team_id=t.team_id AND nm.left_at IS NULL AND nm.user_id=om.user_id
    WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.participation_id<>r.participation_id
     AND ((c.team_function_code='DEVELOPMENT' AND p.team_function_code IN ('REVIEW','RETURN_ASSESSMENT'))
       OR (p.team_function_code='DEVELOPMENT' AND c.team_function_code IN ('REVIEW','RETURN_ASSESSMENT'))));
  v_teams:=v_teams||jsonb_build_array(jsonb_build_object('participationId',r.participation_id,'name',r.name,
   'kind',r.team_function_code,'replacements',v_replacements,'canRemove',d.setup_status_code='PENDING_SETUP' OR EXISTS(
    SELECT 1 FROM public.project_team_participations p JOIN public.project_team_classifications pc
    ON pc.classification_id=p.classification_id AND pc.ended_at IS NULL
    WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.participation_id<>r.participation_id
     AND p.team_function_code=r.team_function_code AND public.epms_project_team_eligible(p.team_id,v_org))));
 END LOOP;
 RETURN jsonb_build_object('version',d.version,'actorId',p_actor,'active',v_active,
  'canCommunicate',v_collaboration,'canUpload',v_active AND v_collaboration,
  'canAdministerRetention',v_admin,'canReport',public.epms_project_reporting_scope(p_actor,p_project),
  'canReadCalendar',v_calendar,'calendarKinds',v_kinds,'people',v_people,'commentTargets',v_targets,'management',v_management,'teams',v_teams)::text;
END $$;
ALTER FUNCTION public.epms_project_support_workspace(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_support_workspace(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_support_workspace(uuid,uuid) TO epms_rbac_runtime;
DO $$ BEGIN
 IF NOT public.epms_project_scanner_boundary_valid() THEN RAISE EXCEPTION 'Scanner boundary changed'; END IF;
END $$;
