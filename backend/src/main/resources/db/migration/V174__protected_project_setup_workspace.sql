-- Phase 22: scope draft setup discovery and candidate names to existing command authority.
SELECT pg_advisory_xact_lock(1832,12);

CREATE FUNCTION public.epms_project_setup_access(p_actor uuid,p_project uuid) RETURNS jsonb
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object(
  'canAppointPm',public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_MANAGER_APPOINT'),
  'canAppointPad',public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PAD_MANAGER_APPOINT'),
  'canAllocateDevelopment',public.epms_project_effective_pm(p_actor,p_project,'PROJECT_DEVELOPMENT_TEAM_ALLOCATE'),
  'canAllocatePad',EXISTS(SELECT 1 FROM public.project_organizational_sections s
   WHERE s.organization_id=d.organization_id AND s.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
    AND public.epms_project_pad_has_authority(p_actor,s.section_id,'PROJECT_PAD_TEAM_ALLOCATE')),
  'canManage',public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE'),
  'canReviewProposals',public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ'),
  'canEdit',public.epms_project_workspace_draft_scope(p_actor,p_project,'PROJECT_UPDATE'),
  'canRead',public.epms_project_workspace_draft_scope(p_actor,p_project,'PROJECT_READ'),
  'canAgree',EXISTS(SELECT 1 FROM public.project_acceptance_recipient_history h WHERE h.project_id=p_project
   AND h.recipient_user_id=p_actor AND h.project_version=(SELECT max(x.project_version)
    FROM public.project_acceptance_recipient_history x WHERE x.project_id=p_project)
   AND public.epms_project_recipient_eligible(p_actor,p_project)),
  'canVerify',public.epms_project_delivery_verifier(p_actor,p_project) AND EXISTS(
   SELECT 1 FROM public.project_acceptance_recipient_history h WHERE h.project_id=p_project
    AND h.project_version=(SELECT max(x.project_version) FROM public.project_acceptance_recipient_history x WHERE x.project_id=p_project)
    AND h.recipient_user_id<>p_actor AND public.epms_project_recipient_eligible(h.recipient_user_id,p_project)))
 FROM public.projects d WHERE d.project_id=p_project AND d.setup_status_code='PENDING_SETUP' AND NOT d.is_archived
$$;
ALTER FUNCTION public.epms_project_setup_access(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_setup_access(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE OR REPLACE FUNCTION public.epms_project_portfolio_scope(p_actor uuid,p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_collaboration_scope(p_actor,p_project)
 OR public.epms_project_workspace_draft_scope(p_actor,p_project,'PROJECT_READ')
 OR EXISTS(SELECT 1 FROM jsonb_each(public.epms_project_setup_access(p_actor,p_project)) a WHERE a.value='true'::jsonb)
$$;

CREATE FUNCTION public.epms_project_setup_context(p_actor uuid,p_project uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_org uuid; v_access jsonb; v_pad record;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND organization_id=v_org
  AND setup_status_code='PENDING_SETUP' AND NOT is_archived;
 v_access:=public.epms_project_setup_access(p_actor,p_project);
 IF d.project_id IS NULL OR NOT EXISTS(SELECT 1 FROM jsonb_each(v_access) a WHERE a.value='true'::jsonb)
 THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project setup unavailable'; END IF;
 SELECT m.assignment_id,m.user_id,concat_ws(' ',u.first_name,u.last_name) AS name INTO v_pad
 FROM public.project_management_assignments m JOIN public.users u USING(user_id)
 WHERE m.organization_id=v_org AND m.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
 AND m.ended_at IS NULL AND m.assignment_type IN ('PERMANENT','ACTING')
 ORDER BY m.assignment_id LIMIT 1;
 RETURN (v_access || jsonb_build_object('version',d.version,
  'pmId',CASE WHEN (v_access->>'canAppointPm')::boolean THEN d.project_manager_user_id END,
  'pmName',(SELECT concat_ws(' ',u.first_name,u.last_name) FROM public.users u
   WHERE u.user_id=d.project_manager_user_id AND ((v_access->>'canAppointPm')::boolean OR (v_access->>'canManage')::boolean OR (v_access->>'canAllocatePad')::boolean)),
  'padAssignmentId',CASE WHEN (v_access->>'canAppointPad')::boolean THEN v_pad.assignment_id END,
  'padName',CASE WHEN (v_access->>'canAppointPad')::boolean OR (v_access->>'canManage')::boolean OR (v_access->>'canAllocatePad')::boolean THEN v_pad.name END,
  'teams',coalesce((SELECT jsonb_agg(jsonb_build_object('id',t.team_id,'name',t.name,
   'function',p.team_function_code) ORDER BY t.name,t.team_id)
   FROM public.project_team_participations p JOIN public.teams t USING(team_id)
   WHERE p.project_id=p_project AND p.ended_at IS NULL AND ((v_access->>'canManage')::boolean
    OR (v_access->>'canAllocatePad')::boolean OR (v_access->>'canAllocateDevelopment')::boolean)),'[]'::jsonb)))::text;
END $$;

CREATE FUNCTION public.epms_project_setup_options(p_actor uuid,p_project uuid,p_kind text,p_query text,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_access jsonb; v_result jsonb;
BEGIN
 PERFORM public.epms_project_notification_page(20,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_kind IS NULL OR p_kind NOT IN ('PM','PAD','TEAM','RECIPIENT','ASSISTANT')
  OR p_offset>10000 OR length(coalesce(p_query,''))>200
 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid setup candidate query'; END IF;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived AND setup_status_code='PENDING_SETUP'
  AND organization_id=public.epms_project_notification_actor(p_actor,false);
 v_access:=public.epms_project_setup_access(p_actor,p_project);
 IF d.project_id IS NULL OR NOT coalesce(CASE p_kind
  WHEN 'PM' THEN (v_access->>'canAppointPm')::boolean
  WHEN 'PAD' THEN (v_access->>'canAppointPad')::boolean
  WHEN 'TEAM' THEN (v_access->>'canAllocateDevelopment')::boolean OR (v_access->>'canAllocatePad')::boolean
  ELSE (v_access->>'canManage')::boolean END,false)
 THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Setup candidate query denied'; END IF;
 WITH candidates AS MATERIALIZED (
 SELECT u.user_id AS id,concat_ws(' ',u.first_name,u.last_name) AS name,
  CASE WHEN p_kind='ASSISTANT' THEN public.epms_project_assistant_scope(u.user_id,p_project) IS NOT NULL ELSE false END AS assigned
 FROM public.users u JOIN public.account_types a USING(account_type_id)
 WHERE p_kind<>'TEAM' AND u.organization_id=d.organization_id AND u.user_id<>p_actor
  AND u.is_active AND NOT u.is_archived AND NOT u.security_restricted AND u.employment_status='ACTIVE' AND a.code='HUMAN'
 AND CASE p_kind
 WHEN 'PM' THEN u.user_id IS DISTINCT FROM d.project_manager_user_id
  AND public.epms_project_role_allowed(u.user_id,d.organization_id,'PROJECT_MANAGER','PROJECT_UPDATE')
  AND public.epms_project_role_allowed(u.user_id,d.organization_id,'PROJECT_MANAGER','PROJECT_READ')
  AND public.epms_project_role_allowed(u.user_id,d.organization_id,'PROJECT_MANAGER','PROJECT_DEVELOPMENT_TEAM_ALLOCATE')
  AND NOT EXISTS(SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=u.user_id
    AND m.operational_function_code='PROJECT_ASSURANCE_DELIVERY' AND m.ended_at IS NULL)
  AND NOT EXISTS(SELECT 1 FROM public.project_team_participations p JOIN public.team_memberships m USING(team_id)
    WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.team_function_code='DEVELOPMENT' AND m.user_id=u.user_id AND m.left_at IS NULL)
 WHEN 'PAD' THEN public.epms_employee_job_code(u.user_id)='PAD_MANAGER'
  AND NOT EXISTS(SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=u.user_id AND m.ended_at IS NULL)
  AND NOT EXISTS(SELECT 1 FROM public.security_user_roles r JOIN public.security_roles s USING(role_id)
   WHERE r.user_id=u.user_id AND r.revoked_at IS NULL AND s.code IN ('PROJECT_MANAGER','AUDITOR','PROJECT_ASSURANCE_DELIVERY_MANAGER'))
 WHEN 'RECIPIENT' THEN public.epms_project_recipient_eligible(u.user_id,p_project)
  AND NOT EXISTS(SELECT 1 FROM public.project_acceptance_recipient_history h WHERE h.project_id=p_project
   AND h.recipient_user_id=u.user_id AND h.project_version=(SELECT max(x.project_version) FROM public.project_acceptance_recipient_history x WHERE x.project_id=p_project))
 WHEN 'ASSISTANT' THEN public.epms_employee_job_code(u.user_id)='PROJECT_MANAGEMENT_ASSISTANT'
 ELSE false END
 UNION ALL
 SELECT t.team_id,t.name||' ('||c.team_function_code||')',false
 FROM public.teams t JOIN public.project_team_classifications c USING(team_id)
 WHERE p_kind='TEAM' AND t.organization_id=d.organization_id AND c.organization_id=d.organization_id AND c.ended_at IS NULL
 AND public.epms_project_team_eligible(t.team_id,d.organization_id)
 AND public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE')
 AND ((c.team_function_code='DEVELOPMENT' AND (v_access->>'canAllocateDevelopment')::boolean)
  OR (c.team_function_code<>'DEVELOPMENT' AND public.epms_project_pad_has_authority(p_actor,c.section_id,'PROJECT_PAD_TEAM_ALLOCATE')))
 AND NOT EXISTS(SELECT 1 FROM public.project_team_participations p WHERE p.project_id=p_project AND p.team_id=t.team_id AND p.ended_at IS NULL)
 AND NOT (c.team_function_code='DEVELOPMENT' AND EXISTS(SELECT 1 FROM public.team_memberships m WHERE m.team_id=t.team_id AND m.user_id=d.project_manager_user_id AND m.left_at IS NULL))
 AND NOT EXISTS(SELECT 1 FROM public.project_team_participations p
  JOIN public.team_memberships old_member ON old_member.team_id=p.team_id AND old_member.left_at IS NULL
  JOIN public.team_memberships new_member ON new_member.team_id=t.team_id AND new_member.left_at IS NULL AND new_member.user_id=old_member.user_id
  WHERE p.project_id=p_project AND p.ended_at IS NULL AND
   ((c.team_function_code='DEVELOPMENT' AND p.team_function_code IN ('REVIEW','RETURN_ASSESSMENT'))
    OR (p.team_function_code='DEVELOPMENT' AND c.team_function_code IN ('REVIEW','RETURN_ASSESSMENT'))))
 ), matching AS (
 SELECT * FROM candidates WHERE position(lower(coalesce(p_query,'')) in lower(name))>0
 OR coalesce(p_query,'')=''
 ), page AS (SELECT * FROM matching ORDER BY lower(name),id LIMIT 20 OFFSET p_offset)
 SELECT jsonb_build_object('total',(SELECT count(*) FROM matching),
  'items',coalesce((SELECT jsonb_agg(to_jsonb(p) ORDER BY lower(p.name),p.id) FROM page p),'[]'::jsonb)) INTO v_result;
 RETURN v_result::text;
END $$;

ALTER FUNCTION public.epms_project_setup_context(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_setup_options(uuid,uuid,text,text,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_setup_context(uuid,uuid),public.epms_project_setup_options(uuid,uuid,text,text,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_setup_context(uuid,uuid),public.epms_project_setup_options(uuid,uuid,text,text,integer)
 TO epms_rbac_runtime;
DO $$ BEGIN
 IF NOT public.epms_project_scanner_boundary_valid() THEN RAISE EXCEPTION 'Scanner boundary changed'; END IF;
END $$;
