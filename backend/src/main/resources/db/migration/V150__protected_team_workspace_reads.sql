-- Team workspace read projections. Existing command authority and table ACLs are unchanged.
-- Keep the legacy Team command owner and reuse the V54 scoped profile predicate.
SELECT pg_advisory_xact_lock(1832,12);
CREATE FUNCTION public.epms_team_ui_profile_scope(p_actor uuid,p_team uuid)
RETURNS TABLE(team_id uuid,name text,description text,lifecycle_status text,version bigint)
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_now timestamptz;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_now:=clock_timestamp();
 IF NOT EXISTS (SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  JOIN public.security_user_roles x ON x.user_id=u.user_id JOIN public.security_roles r USING(role_id)
  WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND a.code='HUMAN'
  AND r.is_active AND x.revoked_at IS NULL AND x.valid_from<=v_now
  AND (x.valid_until IS NULL OR x.valid_until>v_now)
  AND r.code IN ('SYSTEM_ADMIN','ORG_ADMIN','PROJECT_MANAGER','TEAM_LEAD','MEMBER','VIEWER','AUDITOR'))
  AND NOT public.epms_project_pad_read_scope(p_actor,
   (SELECT u.organization_id FROM public.users u WHERE u.user_id=p_actor),NULL) THEN
  RAISE EXCEPTION 'Team read denied' USING ERRCODE='42501'; END IF;
 -- Repeat account/role checks within the actual result query, before sorting and paging.
 RETURN QUERY WITH actor_roles AS (
  SELECT u.organization_id,r.code FROM public.users u JOIN public.account_types a USING(account_type_id)
  JOIN public.security_user_roles x ON x.user_id=u.user_id JOIN public.security_roles r USING(role_id)
  WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND a.code='HUMAN'
  AND r.is_active AND x.revoked_at IS NULL AND x.valid_from<=v_now
  AND (x.valid_until IS NULL OR x.valid_until>v_now)
 ) SELECT t.team_id,t.name::text,t.description::text,t.lifecycle_status::text,t.version::bigint
 FROM public.teams t WHERE (p_team IS NULL OR t.team_id=p_team) AND EXISTS (
  SELECT 1 FROM actor_roles ar WHERE ar.organization_id=t.organization_id AND (
   ar.code IN ('SYSTEM_ADMIN','ORG_ADMIN') OR (NOT t.is_archived AND (
    (ar.code IN ('MEMBER','TEAM_LEAD') AND EXISTS (
     SELECT 1 FROM public.team_memberships m WHERE m.organization_id=t.organization_id
     AND m.team_id=t.team_id AND m.user_id=p_actor AND m.left_at IS NULL
     AND m.joined_at<=v_now)) OR
    (ar.code='TEAM_LEAD' AND public.epms_team_has_leadership_scope(p_actor,t.team_id)) OR
    (ar.code='PROJECT_ASSURANCE_DELIVERY_MANAGER' AND
     public.epms_project_pad_read_scope(p_actor,t.organization_id,t.team_id))
   ))))
;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_ui_profile_scope(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE OR REPLACE FUNCTION public.epms_team_command_profiles(p_actor uuid,p_team uuid,p_limit integer,p_offset integer)
RETURNS TABLE(team_id uuid,name text,description text,lifecycle_status text,version bigint)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 OR p_offset IS NULL OR p_offset<0 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Team page'; END IF;
 RETURN QUERY SELECT p.team_id,p.name,p.description,p.lifecycle_status,p.version
 FROM public.epms_team_ui_profile_scope(p_actor,p_team) p
 ORDER BY p.name,p.team_id LIMIT p_limit OFFSET p_offset;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_command_profiles(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_command_profiles(uuid,uuid,integer,integer) TO epms_rbac_runtime;

-- A resource-specific capability, using the existing protected profile command guard.
CREATE FUNCTION public.epms_team_ui_can_manage(p_actor uuid)
RETURNS boolean LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 PERFORM public.epms_team_require_profile_admin(p_actor,'Check Team workspace capability');
 RETURN true;
EXCEPTION WHEN insufficient_privilege THEN RETURN false;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_ui_can_manage(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

-- Only non-confidential classification labels and current membership counts accompany profiles.
CREATE FUNCTION public.epms_team_ui_summaries(p_actor uuid,p_team uuid)
RETURNS TABLE(team_id uuid,name text,description text,lifecycle_status text,version bigint,
 classification_code text,classification_name text,section_name text,section_id uuid,
 classification_version bigint,member_count bigint)
LANGUAGE sql VOLATILE SET search_path=pg_catalog AS $$
 SELECT p.team_id,p.name,p.description,p.lifecycle_status,p.version,
  c.team_function_code::text,f.default_display_name::text,s.display_name::text,c.section_id,
  c.version,(SELECT count(*) FROM public.team_memberships m
   WHERE m.team_id=p.team_id AND m.left_at IS NULL AND m.joined_at<=clock_timestamp())
 FROM public.epms_team_ui_profile_scope(p_actor,p_team) p
 LEFT JOIN public.project_team_classifications c ON c.team_id=p.team_id
  AND c.ended_at IS NULL AND c.classified_at<=clock_timestamp()
 LEFT JOIN public.project_team_functions f ON f.code=c.team_function_code
 LEFT JOIN public.project_organizational_sections s ON s.section_id=c.section_id
  AND s.organization_id=c.organization_id;
$$;
REVOKE ALL ON FUNCTION public.epms_team_ui_summaries(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE FUNCTION public.epms_team_ui_directory(p_actor uuid,p_search text,p_status text,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text; v_manage boolean;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 OR p_offset IS NULL OR p_offset<0
 OR p_search IS NULL OR length(p_search)>200 OR p_status IS NULL
 OR p_status NOT IN ('','PENDING_SETUP','ACTIVE','INACTIVE','ARCHIVED') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Team directory query'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 v_manage:=public.epms_team_ui_can_manage(p_actor);
 WITH scoped AS MATERIALIZED (SELECT * FROM public.epms_team_ui_summaries(p_actor,NULL)),
 filtered AS MATERIALIZED (SELECT * FROM scoped t WHERE (p_status='' OR t.lifecycle_status=p_status)
  AND (p_search='' OR position(lower(btrim(p_search)) in lower(t.name))>0
   OR position(lower(btrim(p_search)) in lower(coalesce(t.classification_name,'Unclassified')))>0)),
 page AS (SELECT * FROM filtered ORDER BY name,team_id LIMIT p_limit OFFSET p_offset)
 SELECT jsonb_build_object('canCreate',v_manage,'total',(SELECT count(*) FROM scoped),
  'active',(SELECT count(*) FROM scoped WHERE lifecycle_status='ACTIVE'),
  'pendingSetup',(SELECT count(*) FROM scoped WHERE lifecycle_status='PENDING_SETUP'),
  'inactive',(SELECT count(*) FROM scoped WHERE lifecycle_status='INACTIVE'),
  'archived',(SELECT count(*) FROM scoped WHERE lifecycle_status='ARCHIVED'),
  'matchingTotal',(SELECT count(*) FROM filtered),
  'teams',coalesce((SELECT jsonb_agg(jsonb_build_object('teamId',t.team_id,'name',t.name,
   'description',t.description,'lifecycleStatus',t.lifecycle_status,'version',t.version,
   'classificationCode',t.classification_code,'classificationName',t.classification_name,
   'sectionName',t.section_name,'memberCount',t.member_count) ORDER BY t.name,t.team_id)
   FROM page t),'[]'::jsonb))::text INTO v_result;
 RETURN v_result;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_ui_directory(uuid,text,text,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_ui_directory(uuid,text,text,integer,integer) TO epms_rbac_runtime;

CREATE FUNCTION public.epms_team_ui_workspace(p_actor uuid,p_team uuid,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE t record; v_org uuid; v_admin boolean; v_manage boolean; v_lead boolean;
 v_roster boolean; v_history boolean; v_alternates boolean; v_classify boolean;
 v_members jsonb; v_leaders jsonb; v_slots jsonb; v_reasons jsonb; v_options jsonb;
BEGIN
 IF p_team IS NULL OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
 OR p_offset IS NULL OR p_offset<0 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Team workspace query'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT * INTO t FROM public.epms_team_ui_summaries(p_actor,p_team);
 IF NOT FOUND THEN RETURN NULL; END IF;
 SELECT organization_id INTO STRICT v_org FROM public.teams WHERE team_id=p_team;
 v_admin:=public.epms_team_notification_has_role(p_actor,v_org,ARRAY['SYSTEM_ADMIN','ORG_ADMIN']);
 v_manage:=t.lifecycle_status<>'ARCHIVED' AND public.epms_team_ui_can_manage(p_actor);
 v_lead:=public.epms_team_notification_has_role(p_actor,v_org,ARRAY['TEAM_LEAD'])
  AND public.epms_team_has_leadership_scope(p_actor,p_team);
 -- Personnel identities are limited to administrators and current supervising leads.
 -- Ordinary members and scoped PAD managers retain the existing profile scope.
 v_roster:=v_admin OR v_lead;
 v_history:=v_admin OR (t.lifecycle_status<>'ARCHIVED'
  AND public.epms_team_notification_has_role(p_actor,v_org,ARRAY['TEAM_LEAD'])
  AND (v_lead OR EXISTS (SELECT 1 FROM public.team_memberships m
   WHERE m.team_id=p_team AND m.user_id=p_actor AND m.left_at IS NULL
   AND m.joined_at<=clock_timestamp())));
 -- Dormant alternates are confidential. The existing readiness endpoint remains unchanged.
 v_alternates:=v_admin AND t.lifecycle_status<>'ARCHIVED';
 v_classify:=t.lifecycle_status<>'ARCHIVED' AND EXISTS (
  SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  JOIN public.security_user_roles ur ON ur.user_id=u.user_id
  JOIN public.security_roles r USING(role_id)
  JOIN public.security_role_permissions rp USING(role_id)
  JOIN public.security_permissions p USING(permission_id)
  WHERE u.user_id=p_actor AND u.organization_id=v_org AND u.is_active AND NOT u.is_archived
  AND a.code='HUMAN' AND r.code='ORG_ADMIN' AND r.is_active AND p.is_active
  AND p.code='PROJECT_TEAM_CLASSIFICATION_MANAGE' AND ur.revoked_at IS NULL
  AND ur.valid_from<=clock_timestamp() AND (ur.valid_until IS NULL OR ur.valid_until>clock_timestamp()));
 IF v_roster THEN
  SELECT coalesce(jsonb_agg(jsonb_build_object('membershipId',m.team_membership_id,
   'userId',m.user_id,'displayName',m.display_name,'joinedAt',m.joined_at,'active',m.active)
   ORDER BY m.display_name,m.team_membership_id),'[]'::jsonb) INTO v_members
  FROM (SELECT m.team_membership_id,m.user_id,concat_ws(' ',u.first_name,u.last_name) AS display_name,
   m.joined_at,u.is_active AND NOT u.is_archived AS active
   FROM public.team_memberships m JOIN public.users u
    ON u.user_id=m.user_id AND u.organization_id=m.organization_id
   WHERE m.organization_id=v_org AND m.team_id=p_team AND m.left_at IS NULL
    AND m.joined_at<=clock_timestamp()
   ORDER BY display_name,m.team_membership_id LIMIT p_limit OFFSET p_offset) m;
  SELECT coalesce(jsonb_agg(jsonb_build_object('assignmentId',l.team_leadership_assignment_id,
   'membershipId',l.team_membership_id,'userId',l.user_id,'displayName',concat_ws(' ',u.first_name,u.last_name),
   'assignmentType',l.assignment_type,'assignedAt',l.assigned_at)
   ORDER BY l.assigned_at,l.team_leadership_assignment_id),'[]'::jsonb) INTO v_leaders
  FROM public.team_leadership_assignments l JOIN public.users u
   ON u.user_id=l.user_id AND u.organization_id=l.organization_id
  WHERE l.organization_id=v_org AND l.team_id=p_team AND l.ended_at IS NULL
   AND l.assigned_at<=clock_timestamp();
 END IF;
 IF v_alternates THEN
  SELECT coalesce(jsonb_agg(jsonb_build_object('priority',r.priority,'readiness',r.readiness,
   'alternateId',a.team_leadership_alternate_id,'membershipId',a.team_membership_id,
   'userId',a.user_id,'displayName',CASE WHEN u.user_id IS NOT NULL THEN concat_ws(' ',u.first_name,u.last_name) END)
   ORDER BY r.priority),'[]'::jsonb) INTO v_slots
  FROM public.epms_team_alternate_readiness(p_team) r
  LEFT JOIN public.team_leadership_alternates a ON a.organization_id=v_org AND a.team_id=p_team
   AND a.priority=r.priority AND a.revoked_at IS NULL AND a.designated_at<=clock_timestamp()
  LEFT JOIN public.users u ON u.user_id=a.user_id AND u.organization_id=a.organization_id;
 END IF;
 IF v_manage THEN
  SELECT coalesce(jsonb_agg(jsonb_build_object('code',r.code,'displayName',r.display_name)
   ORDER BY r.sort_order,r.code),'[]'::jsonb) INTO v_reasons
  FROM public.membership_end_reasons r WHERE r.is_active;
 END IF;
 IF v_classify THEN
  SELECT coalesce(jsonb_agg(jsonb_build_object('sectionId',s.section_id,'sectionName',s.display_name,
   'functionCode',f.code,'functionName',f.default_display_name) ORDER BY s.display_name,f.default_display_name),
   '[]'::jsonb) INTO v_options
  FROM public.project_organizational_sections s JOIN public.project_team_functions f USING(operational_function_code)
  WHERE s.organization_id=v_org;
 END IF;
 RETURN jsonb_build_object('teamId',t.team_id,'name',t.name,'description',t.description,
  'lifecycleStatus',t.lifecycle_status,'version',t.version,'classificationCode',t.classification_code,
  'classificationName',t.classification_name,'sectionName',t.section_name,'sectionId',t.section_id,
  'classificationVersion',coalesce(t.classification_version,-1),'memberCount',t.member_count,
  'canEditProfile',v_manage,'canManageOperations',v_manage,'canManageClassification',v_classify,
  'canViewRoster',v_roster,'canViewHistory',v_history,'canViewAlternates',v_alternates,
  'members',v_members,'leaders',v_leaders,'alternates',v_slots,'membershipEndReasons',v_reasons,
  'classificationOptions',v_options)::text;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_ui_workspace(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_ui_workspace(uuid,uuid,integer,integer) TO epms_rbac_runtime;

-- Administrative picker: base membership eligibility, not a guarantee that a future command will succeed.
-- Project independence, concurrency and all other command checks remain in the protected write path.
CREATE FUNCTION public.epms_team_ui_membership_candidates(p_actor uuid,p_team uuid,p_search text,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 IF p_team IS NULL OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
 OR p_offset IS NULL OR p_offset<0 OR p_search IS NULL OR length(p_search)>200 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Team candidate query'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 v_org:=public.epms_team_require_admin(p_actor,p_team,'Read Team membership candidates');
 WITH candidates AS MATERIALIZED (SELECT u.user_id,concat_ws(' ',u.first_name,u.last_name) AS display_name,
   u.email::text AS email FROM public.users u JOIN public.account_types a USING(account_type_id)
   WHERE u.organization_id=v_org AND u.is_active AND NOT u.is_archived AND a.code='HUMAN'
   AND NOT EXISTS (SELECT 1 FROM public.team_memberships m WHERE m.team_id=p_team
    AND m.user_id=u.user_id AND m.left_at IS NULL)
   AND (p_search='' OR position(lower(btrim(p_search)) in lower(concat_ws(' ',u.first_name,u.last_name,u.email)))>0)),
 page AS (SELECT * FROM candidates ORDER BY display_name,user_id LIMIT p_limit OFFSET p_offset)
 SELECT jsonb_build_object('matchingTotal',(SELECT count(*) FROM candidates),
  'candidates',coalesce((SELECT jsonb_agg(jsonb_build_object('userId',c.user_id,'displayName',c.display_name,
   'email',c.email) ORDER BY c.display_name,c.user_id) FROM page c),'[]'::jsonb))::text INTO v_result;
 RETURN v_result;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_ui_membership_candidates(uuid,uuid,text,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_ui_membership_candidates(uuid,uuid,text,integer,integer) TO epms_rbac_runtime;
