-- Refine protected Team reads and add reviewed, append-only history disclosures.
-- V150 and existing evidence are immutable. No direct runtime table privileges.
SELECT pg_advisory_xact_lock(1832,12);
CREATE FUNCTION public.epms_team_ui_supervises(p_user uuid,p_team uuid)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.team_leadership_assignments l
 JOIN public.teams t ON t.team_id=l.team_id AND t.organization_id=l.organization_id
 JOIN public.security_user_roles x ON x.assignment_id=l.rbac_assignment_id AND x.user_id=l.user_id
 JOIN public.security_roles r ON r.role_id=x.role_id
 WHERE l.user_id=p_user AND l.team_id=p_team AND NOT t.is_archived
 AND l.ended_at IS NULL AND r.code='TEAM_LEAD' AND r.is_active AND x.revoked_at IS NULL
 AND x.valid_from<=clock_timestamp() AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp())
 AND public.epms_team_eligible_member(l.team_membership_id,p_team))
$$;

REVOKE ALL ON FUNCTION public.epms_team_ui_supervises(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE FUNCTION public.epms_team_ui_workspace(p_actor uuid,p_team uuid,p_limit integer,p_offset integer,p_sort text,p_desc boolean)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE t record; v_org uuid; v_admin boolean; v_manage boolean; v_lead boolean;
 v_roster boolean; v_history boolean; v_review boolean; v_alternates boolean; v_classify boolean;
 v_members jsonb; v_leaders jsonb; v_slots jsonb; v_reasons jsonb; v_options jsonb;
BEGIN
 IF p_team IS NULL OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
 OR p_offset IS NULL OR p_offset<0 OR p_sort IS NULL
 OR p_sort NOT IN ('LAST_NAME','FIRST_NAME','JOINED_AT') OR p_desc IS NULL THEN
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
  AND public.epms_team_ui_supervises(p_actor,p_team);
 -- Current Members can read their own roster, but never dormant alternate identities.
 v_roster:=v_admin OR v_lead OR (t.lifecycle_status<>'ARCHIVED'
  AND public.epms_team_notification_has_role(p_actor,v_org,ARRAY['MEMBER','TEAM_LEAD'])
  AND EXISTS (SELECT 1 FROM public.team_memberships m WHERE m.organization_id=v_org
   AND m.team_id=p_team AND m.user_id=p_actor AND m.left_at IS NULL
   AND m.joined_at<=clock_timestamp()));
 v_history:=v_admin OR (t.lifecycle_status<>'ARCHIVED' AND v_lead);
 v_review:=public.epms_team_notification_has_role(p_actor,v_org,ARRAY['SYSTEM_ADMIN']);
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
  WITH ranked AS (
   SELECT m.team_membership_id,m.user_id,u.first_name,u.last_name,
    concat_ws(' ',u.first_name,u.last_name) AS display_name,m.joined_at,
    u.is_active AND NOT u.is_archived AS active,
    row_number() OVER (ORDER BY
     CASE WHEN NOT p_desc AND p_sort='LAST_NAME' THEN lower(u.last_name) END ASC,
     CASE WHEN p_desc AND p_sort='LAST_NAME' THEN lower(u.last_name) END DESC,
     CASE WHEN NOT p_desc AND p_sort='FIRST_NAME' THEN lower(u.first_name) END ASC,
     CASE WHEN p_desc AND p_sort='FIRST_NAME' THEN lower(u.first_name) END DESC,
     CASE WHEN NOT p_desc AND p_sort='JOINED_AT' THEN m.joined_at END ASC,
     CASE WHEN p_desc AND p_sort='JOINED_AT' THEN m.joined_at END DESC,
     lower(u.last_name),lower(u.first_name),m.team_membership_id) AS row_no
   FROM public.team_memberships m JOIN public.users u
    ON u.user_id=m.user_id AND u.organization_id=m.organization_id
   WHERE m.organization_id=v_org AND m.team_id=p_team AND m.left_at IS NULL
    AND m.joined_at<=clock_timestamp()
  ), page AS (SELECT * FROM ranked ORDER BY row_no LIMIT p_limit OFFSET p_offset)
  SELECT coalesce(jsonb_agg(jsonb_build_object('membershipId',m.team_membership_id,
   'userId',m.user_id,'displayName',m.display_name,'firstName',m.first_name,'lastName',m.last_name,
   'joinedAt',m.joined_at,'active',m.active) ORDER BY m.row_no),'[]'::jsonb) INTO v_members
   FROM page m;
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
  'canViewLifecycle',v_admin,'canReviewHistory',v_review,
  'members',v_members,'leaders',v_leaders,'alternates',v_slots,'membershipEndReasons',v_reasons,
  'classificationOptions',v_options)::text;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_ui_workspace(uuid,uuid,integer,integer,text,boolean)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_ui_workspace(uuid,uuid,integer,integer,text,boolean) TO epms_rbac_runtime;

CREATE OR REPLACE FUNCTION public.epms_team_ui_workspace(p_actor uuid,p_team uuid,p_limit integer,p_offset integer)
RETURNS text LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_team_ui_workspace(p_actor,p_team,p_limit,p_offset,'LAST_NAME',false);
$$;
REVOKE ALL ON FUNCTION public.epms_team_ui_workspace(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_ui_workspace(uuid,uuid,integer,integer) TO epms_rbac_runtime;

CREATE TABLE public.team_history_disclosure_decisions (
 decision_id uuid PRIMARY KEY DEFAULT uuidv7(),
 actor_user_id uuid NOT NULL,
 requested_team_id uuid NOT NULL,
 requested_event_id uuid NOT NULL,
 source_kind text NOT NULL CHECK (source_kind IN ('OPERATION','LIFECYCLE')),
 audience text NOT NULL CHECK (audience IN ('ORG_ADMIN','TEAM_LEAD')),
 decision text NOT NULL CHECK (decision IN ('RELEASE','WITHHOLD')),
 outcome text NOT NULL CHECK (outcome IN ('GRANTED','DENIED')),
 excerpt text,
 justification text,
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 CHECK ((outcome='DENIED' AND excerpt IS NULL AND justification IS NULL)
  OR (outcome='GRANTED' AND justification IS NOT NULL AND length(btrim(justification)) BETWEEN 1 AND 500
   AND ((decision='WITHHOLD' AND excerpt IS NULL) OR (decision='RELEASE' AND excerpt IS NOT NULL
    AND length(btrim(excerpt)) BETWEEN 1 AND 500))))
);
CREATE INDEX ix_team_history_disclosure_event ON public.team_history_disclosure_decisions
 (requested_team_id,requested_event_id,source_kind,audience,occurred_at DESC,decision_id DESC)
 WHERE outcome='GRANTED';
CREATE TRIGGER trg_team_history_disclosures_immutable BEFORE UPDATE OR DELETE
 ON public.team_history_disclosure_decisions FOR EACH ROW EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_team_history_disclosures_no_truncate BEFORE TRUNCATE
 ON public.team_history_disclosure_decisions FOR EACH STATEMENT EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_team_audit_access_no_truncate BEFORE TRUNCATE
 ON public.team_confidential_audit_access FOR EACH STATEMENT EXECUTE FUNCTION public.epms_reject_security_history_mutation();
REVOKE ALL ON public.team_history_disclosure_decisions
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
ALTER TABLE public.team_confidential_audit_access
 DROP CONSTRAINT team_confidential_audit_access_access_scope_check;
ALTER TABLE public.team_confidential_audit_access
 ADD CONSTRAINT team_confidential_audit_access_access_scope_check
 CHECK (access_scope IN ('SYSTEM_ADMIN','ORG_ADMIN','TEAM_LEAD'));

-- The latest authorized decision controls disclosure. Prior decisions and original evidence remain immutable.
-- System administrators already have the protected raw-event review capability. They may publish a separately
-- reviewed excerpt, never classify arbitrary raw reason text automatically. Denials commit before HTTP 403.
CREATE FUNCTION public.epms_team_history_review(p_actor uuid,p_team uuid,p_event uuid,p_source text,
 p_audience text,p_decision text,p_excerpt text,p_justification text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_granted boolean:=false;
BEGIN
 IF p_actor IS NULL OR p_team IS NULL OR p_event IS NULL OR p_source IS NULL
 OR p_source NOT IN ('OPERATION','LIFECYCLE') OR p_audience IS NULL OR p_audience NOT IN ('ORG_ADMIN','TEAM_LEAD')
 OR p_decision IS NULL OR p_decision NOT IN ('RELEASE','WITHHOLD') OR p_justification IS NULL
 OR length(btrim(p_justification)) NOT BETWEEN 1 AND 500
 OR (p_decision='RELEASE' AND (p_excerpt IS NULL OR length(btrim(p_excerpt)) NOT BETWEEN 1 AND 500))
 OR (p_decision='WITHHOLD' AND p_excerpt IS NOT NULL) THEN
  RAISE EXCEPTION 'Invalid Team disclosure request' USING ERRCODE='22023'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION 'Read Committed required' USING ERRCODE='23514'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
 IF public.epms_team_notification_has_role(p_actor,v_org,ARRAY['SYSTEM_ADMIN']) THEN
  IF p_source='OPERATION' THEN
   v_granted:=EXISTS (SELECT 1 FROM public.team_operation_events o WHERE o.organization_id=v_org
    AND o.team_id=p_team AND o.event_id=p_event AND (p_audience='ORG_ADMIN' OR
     (o.operation IN ('TEAM_CREATE','TEAM_PROFILE_UPDATE','MEMBER_JOIN','MEMBER_LEAVE','LEADER_ASSIGN','LEADER_END')
      AND NOT EXISTS (SELECT 1 FROM public.team_account_operation_links l WHERE l.operation_event_id=o.event_id))));
  ELSE
   v_granted:=EXISTS (SELECT 1 FROM public.team_lifecycle_events l WHERE l.organization_id=v_org
    AND l.team_id=p_team AND l.event_id=p_event);
  END IF;
 END IF;
 INSERT INTO public.team_history_disclosure_decisions(actor_user_id,requested_team_id,requested_event_id,
  source_kind,audience,decision,outcome,excerpt,justification)
 VALUES(p_actor,p_team,p_event,p_source,p_audience,p_decision,CASE WHEN v_granted THEN 'GRANTED' ELSE 'DENIED' END,
  CASE WHEN v_granted AND p_decision='RELEASE' THEN btrim(p_excerpt) END,
  CASE WHEN v_granted THEN btrim(p_justification) END);
 RETURN v_granted;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_history_review(uuid,uuid,uuid,text,text,text,text,text)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_history_review(uuid,uuid,uuid,text,text,text,text,text) TO epms_rbac_runtime;

-- Return scoped, safe event details. Unreviewed free text is restricted even for ordinary event types.
-- SYSTEM_ADMIN retains the existing raw review boundary; ORG_ADMIN receives only reviewed excerpts.
CREATE OR REPLACE FUNCTION public.epms_team_command_confidential_event(p_actor uuid,p_team uuid,p_event uuid,
 p_source text,p_justification text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_scope text; v_detail jsonb; v_decision text; v_excerpt text;
BEGIN
 IF p_actor IS NULL OR p_team IS NULL OR p_event IS NULL OR p_source IS NULL
 OR p_source NOT IN ('OPERATION','LIFECYCLE') OR p_justification IS NULL
 OR length(btrim(p_justification)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION 'Invalid confidential audit request' USING ERRCODE='22023'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION 'Read Committed required' USING ERRCODE='23514'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
 IF public.epms_team_notification_has_role(p_actor,v_org,ARRAY['SYSTEM_ADMIN']) THEN
  v_scope:='SYSTEM_ADMIN';
 ELSIF public.epms_team_notification_has_role(p_actor,v_org,ARRAY['ORG_ADMIN']) THEN
  v_scope:='ORG_ADMIN';
 ELSIF public.epms_team_notification_has_role(p_actor,v_org,ARRAY['TEAM_LEAD'])
  AND public.epms_team_ui_supervises(p_actor,p_team)
  AND EXISTS (SELECT 1 FROM public.teams t WHERE t.team_id=p_team AND t.organization_id=v_org AND NOT t.is_archived) THEN
  v_scope:='TEAM_LEAD';
 END IF;
 IF v_scope IN ('ORG_ADMIN','TEAM_LEAD') THEN
  SELECT d.decision,d.excerpt INTO v_decision,v_excerpt FROM public.team_history_disclosure_decisions d
  WHERE d.requested_team_id=p_team AND d.requested_event_id=p_event AND d.source_kind=p_source
   AND d.audience=v_scope AND d.outcome='GRANTED'
  ORDER BY d.occurred_at DESC,d.decision_id DESC LIMIT 1;
 END IF;
 IF v_scope IS NOT NULL AND p_source='OPERATION' THEN
  SELECT jsonb_build_object('eventId',o.event_id,'teamId',o.team_id,'sourceKind','OPERATION',
   'eventKind',CASE WHEN v_scope='TEAM_LEAD' AND o.operation='EMERGENCY' THEN 'LEADERSHIP_CHANGED' ELSE o.operation END,
   'occurredAt',o.occurred_at)
   || CASE WHEN v_scope='SYSTEM_ADMIN' THEN jsonb_build_object('actorUserId',o.actor_user_id,
    'targetUserId',o.target_user_id,'actorName',concat_ws(' ',actor.first_name,actor.last_name),
    'targetName',concat_ws(' ',target.first_name,target.last_name),'reason',o.reason,
    'profileBefore',o.profile_before,'profileAfter',o.profile_after,
    'similarTeamIds',o.similar_team_ids,'reviewedNameConflicts',o.reviewed_name_conflicts)
    ELSE '{}'::jsonb END
   || CASE WHEN v_scope='SYSTEM_ADMIN' AND a.event_id IS NOT NULL THEN jsonb_build_object('accountLifecycle',
    jsonb_build_object('eventId',a.event_id,'eventType',a.event_type,'actorUserId',a.actor_user_id,
    'targetUserId',a.target_user_id,'reason',a.reason,'occurredAt',a.occurred_at)) ELSE '{}'::jsonb END
   || CASE WHEN v_scope='ORG_ADMIN' AND l.operation_event_id IS NULL AND o.operation IN
    ('TEAM_CREATE','TEAM_PROFILE_UPDATE','MEMBER_JOIN','MEMBER_LEAVE','LEADER_ASSIGN','LEADER_END','ALTERNATE_DESIGNATE','ALTERNATE_REVOKE')
    THEN jsonb_build_object('actorName',concat_ws(' ',actor.first_name,actor.last_name),
     'targetName',concat_ws(' ',target.first_name,target.last_name)) ELSE '{}'::jsonb END
   || CASE WHEN v_scope='TEAM_LEAD' AND l.operation_event_id IS NULL AND o.operation IN
    ('MEMBER_JOIN','MEMBER_LEAVE','LEADER_ASSIGN','LEADER_END')
    THEN jsonb_build_object('targetName',concat_ws(' ',target.first_name,target.last_name)) ELSE '{}'::jsonb END
   || CASE WHEN v_scope='TEAM_LEAD' AND o.operation='EMERGENCY' THEN jsonb_build_object('targetName',
    concat_ws(' ',target.first_name,target.last_name),'successorNames',coalesce((SELECT jsonb_agg(concat_ws(' ',u.first_name,u.last_name)
     ORDER BY x.assigned_at,x.team_leadership_assignment_id) FROM public.team_leadership_assignments x JOIN public.users u
     ON u.user_id=x.user_id AND u.organization_id=x.organization_id WHERE x.organization_id=v_org
      AND x.team_id=p_team AND x.assignment_event_id=o.event_id),'[]'::jsonb)) ELSE '{}'::jsonb END
   INTO v_detail FROM public.team_operation_events o
   LEFT JOIN public.team_account_operation_links l ON l.operation_event_id=o.event_id
   LEFT JOIN public.team_account_lifecycle_events a ON a.event_id=l.account_event_id
   LEFT JOIN public.users actor ON actor.user_id=o.actor_user_id AND actor.organization_id=o.organization_id
   LEFT JOIN public.users target ON target.user_id=o.target_user_id AND target.organization_id=o.organization_id
   WHERE o.organization_id=v_org AND o.team_id=p_team AND o.event_id=p_event
   AND (v_scope='SYSTEM_ADMIN' OR (v_scope='ORG_ADMIN' AND (v_decision='RELEASE' OR
    (l.operation_event_id IS NULL AND o.operation IN ('TEAM_CREATE','TEAM_PROFILE_UPDATE','MEMBER_JOIN','MEMBER_LEAVE',
     'LEADER_ASSIGN','LEADER_END','ALTERNATE_DESIGNATE','ALTERNATE_REVOKE'))))
    OR (v_scope='TEAM_LEAD' AND (o.operation='EMERGENCY' OR (l.operation_event_id IS NULL AND o.operation IN
     ('TEAM_CREATE','TEAM_PROFILE_UPDATE','MEMBER_JOIN','MEMBER_LEAVE','LEADER_ASSIGN','LEADER_END')))));
 ELSIF v_scope IS NOT NULL AND p_source='LIFECYCLE' THEN
  SELECT jsonb_build_object('eventId',l.event_id,'teamId',l.team_id,'sourceKind','LIFECYCLE',
   'eventKind','TEAM_'||l.to_status,'occurredAt',l.occurred_at,'fromStatus',l.from_status,'toStatus',l.to_status,
   'resultingVersion',l.resulting_version)
   || CASE WHEN v_scope='SYSTEM_ADMIN' THEN jsonb_build_object('reason',l.reason,'actorUserId',l.actor_user_id,
    'actorName',concat_ws(' ',u.first_name,u.last_name)) ELSE '{}'::jsonb END
   INTO v_detail FROM public.team_lifecycle_events l JOIN public.users u
    ON u.user_id=l.actor_user_id AND u.organization_id=l.organization_id
   WHERE l.organization_id=v_org AND l.team_id=p_team AND l.event_id=p_event;
 END IF;
 IF v_detail IS NOT NULL AND v_scope='SYSTEM_ADMIN' THEN
  v_detail:=v_detail||jsonb_build_object('disclosures',coalesce((
   SELECT jsonb_agg(jsonb_build_object('audience',x.audience,'decision',x.decision,'excerpt',x.excerpt,
    'occurredAt',x.occurred_at) ORDER BY x.audience)
   FROM (SELECT DISTINCT ON (d.audience) d.audience,d.decision,d.excerpt,d.occurred_at
    FROM public.team_history_disclosure_decisions d WHERE d.requested_team_id=p_team
    AND d.requested_event_id=p_event AND d.source_kind=p_source AND d.outcome='GRANTED'
    ORDER BY d.audience,d.occurred_at DESC,d.decision_id DESC) x),'[]'::jsonb));
 END IF;
 IF v_detail IS NOT NULL AND v_scope IN ('ORG_ADMIN','TEAM_LEAD') THEN
  v_detail:=v_detail||jsonb_build_object('disclosureStatus',coalesce(v_decision,'UNCLASSIFIED'));
  IF v_decision='RELEASE' THEN v_detail:=v_detail||jsonb_build_object('reason',v_excerpt); END IF;
 END IF;
 INSERT INTO public.team_confidential_audit_access(actor_user_id,requested_team_id,requested_event_id,
  source_kind,outcome,access_scope,justification)
 VALUES(p_actor,p_team,p_event,p_source,CASE WHEN v_detail IS NULL THEN 'DENIED' ELSE 'GRANTED' END,
  CASE WHEN v_detail IS NOT NULL THEN v_scope END,CASE WHEN v_detail IS NOT NULL THEN btrim(p_justification) END);
 RETURN v_detail::text;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_command_confidential_event(uuid,uuid,uuid,text,text)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_command_confidential_event(uuid,uuid,uuid,text,text) TO epms_rbac_runtime;

-- Non-administrators receive only supervising-Team operational history, never alternate events.
CREATE OR REPLACE FUNCTION public.epms_team_command_operation_history(p_actor uuid,p_team uuid,p_limit integer,p_offset integer)
RETURNS TABLE(event_id uuid,source_kind text,event_kind text,occurred_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_admin boolean;
BEGIN
 PERFORM public.epms_team_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_team_notification_actor(p_actor,false);
 v_admin:=public.epms_team_notification_has_role(p_actor,v_org,ARRAY['SYSTEM_ADMIN','ORG_ADMIN']);
 IF NOT EXISTS (SELECT 1 FROM public.teams t WHERE t.team_id=p_team AND t.organization_id=v_org)
 OR NOT (v_admin OR (public.epms_team_notification_has_role(p_actor,v_org,ARRAY['TEAM_LEAD'])
  AND public.epms_team_ui_supervises(p_actor,p_team) AND EXISTS (SELECT 1 FROM public.teams t
   WHERE t.team_id=p_team AND t.organization_id=v_org AND NOT t.is_archived))) THEN
  RAISE EXCEPTION 'Team history access denied' USING ERRCODE='42501'; END IF;
 RETURN QUERY SELECT h.event_id,h.source_kind,h.event_kind,h.occurred_at FROM (
  SELECT o.event_id,'OPERATION'::text AS source_kind,
   CASE WHEN NOT v_admin AND o.operation='EMERGENCY' THEN 'LEADERSHIP_CHANGED' ELSE o.operation END AS event_kind,o.occurred_at
  FROM public.team_operation_events o WHERE o.team_id=p_team AND o.organization_id=v_org
   AND (v_admin OR o.operation='EMERGENCY' OR (o.operation IN ('TEAM_CREATE','TEAM_PROFILE_UPDATE','MEMBER_JOIN',
    'MEMBER_LEAVE','LEADER_ASSIGN','LEADER_END') AND NOT EXISTS (SELECT 1 FROM public.team_account_operation_links l
     WHERE l.operation_event_id=o.event_id)))
  UNION ALL
  SELECT l.event_id,'LIFECYCLE'::text,'TEAM_'||l.to_status,l.occurred_at
  FROM public.team_lifecycle_events l WHERE l.team_id=p_team AND l.organization_id=v_org
 ) h ORDER BY h.occurred_at DESC,h.event_id,h.source_kind LIMIT p_limit OFFSET p_offset;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_command_operation_history(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_command_operation_history(uuid,uuid,integer,integer) TO epms_rbac_runtime;

-- Preserve V54 recipient scope and receipts; enrich only ordinary current membership and permanent leadership facts.
CREATE FUNCTION public.epms_team_ui_notification_inbox(p_actor uuid,p_limit integer,p_offset integer)
RETURNS TABLE(notification_id uuid,team_id uuid,kind text,severity text,occurred_at timestamptz,
 read_at timestamptz,acknowledged_at timestamptz,team_name text,subject_name text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 RETURN QUERY SELECT i.notification_id,i.team_id,i.kind,i.severity,i.occurred_at,i.read_at,i.acknowledged_at,
  CASE WHEN scope.allowed THEN t.name::text END,
  CASE WHEN scope.allowed AND i.kind IN ('MEMBER_JOIN','LEADER_ASSIGN') AND o.operation=i.kind
   AND o.organization_id=t.organization_id AND o.team_id=t.team_id AND NOT t.is_archived
   AND NOT EXISTS (SELECT 1 FROM public.team_account_operation_links l WHERE l.operation_event_id=o.event_id)
   AND u.is_active AND NOT u.is_archived
   AND EXISTS (SELECT 1 FROM public.team_memberships m WHERE m.organization_id=t.organization_id
    AND m.team_id=t.team_id AND m.user_id=u.user_id AND m.left_at IS NULL AND m.joined_at<=clock_timestamp())
   AND (i.kind='MEMBER_JOIN' OR EXISTS (SELECT 1 FROM public.team_leadership_assignments x
    WHERE x.organization_id=t.organization_id AND x.team_id=t.team_id AND x.user_id=u.user_id
     AND x.assignment_type='PERMANENT' AND x.ended_at IS NULL AND x.assigned_at<=clock_timestamp()))
   THEN concat_ws(' ',u.first_name,u.last_name) END
 FROM public.epms_team_command_notification_inbox(p_actor,p_limit,p_offset) i
 JOIN public.team_notifications n ON n.notification_id=i.notification_id AND n.recipient_user_id=p_actor
 JOIN public.team_notification_dispatches d ON d.dispatch_id=n.dispatch_id AND d.organization_id=n.organization_id
 JOIN public.teams t ON t.team_id=i.team_id AND t.organization_id=n.organization_id
 LEFT JOIN public.team_operation_events o ON o.event_id=d.operation_event_id
 LEFT JOIN public.users u ON u.user_id=o.target_user_id AND u.organization_id=t.organization_id
 CROSS JOIN LATERAL (SELECT (public.epms_team_notification_has_role(p_actor,t.organization_id,ARRAY['SYSTEM_ADMIN','ORG_ADMIN'])
  OR (NOT t.is_archived AND public.epms_team_notification_has_role(p_actor,t.organization_id,ARRAY['MEMBER','TEAM_LEAD'])
   AND (EXISTS (SELECT 1 FROM public.team_memberships m WHERE m.organization_id=t.organization_id AND m.team_id=t.team_id
    AND m.user_id=p_actor AND m.left_at IS NULL AND m.joined_at<=clock_timestamp())
    OR public.epms_team_ui_supervises(p_actor,t.team_id)))) AS allowed) scope
 ORDER BY n.created_at DESC,n.notification_id DESC;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_ui_notification_inbox(uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_ui_notification_inbox(uuid,integer,integer) TO epms_rbac_runtime;
CREATE TRIGGER trg_team_operation_events_no_truncate BEFORE TRUNCATE ON public.team_operation_events
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_team_lifecycle_events_no_truncate BEFORE TRUNCATE ON public.team_lifecycle_events
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_reject_security_history_mutation();

-- Classified organizational membership notes: the submitting administrator explicitly selects this scope.
-- Legacy and mixed notes are not automatically classified. The original event is never updated.
CREATE FUNCTION public.epms_team_history_classify_membership(p_actor uuid,p_team uuid,p_target uuid,
 p_operation text,p_prior uuid[],p_reason text)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_event uuid;
BEGIN
 SELECT o.event_id INTO STRICT v_event FROM public.team_operation_events o
 WHERE o.team_id=p_team AND o.actor_user_id=p_actor AND o.target_user_id=p_target
 AND o.operation=p_operation AND o.reason=btrim(p_reason) AND NOT (o.event_id=ANY(p_prior))
 AND NOT EXISTS (SELECT 1 FROM public.team_account_operation_links l WHERE l.operation_event_id=o.event_id);
 INSERT INTO public.team_history_disclosure_decisions(actor_user_id,requested_team_id,requested_event_id,
  source_kind,audience,decision,outcome,excerpt,justification)
 VALUES(p_actor,p_team,v_event,'OPERATION','ORG_ADMIN','RELEASE','GRANTED',btrim(p_reason),
  'Submitting administrator classified these notes as organizational at entry');
END $$;
REVOKE ALL ON FUNCTION public.epms_team_history_classify_membership(uuid,uuid,uuid,text,uuid[],text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE FUNCTION public.epms_team_command_join_member_organizational(p_actor uuid,p_team uuid,p_user uuid,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_prior uuid[]; v_membership uuid;
BEGIN
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION 'Read Committed required' USING ERRCODE='23514'; END IF;
 PERFORM public.epms_team_require_admin(p_actor,p_team,p_reason);
 SELECT coalesce(array_agg(event_id),ARRAY[]::uuid[]) INTO v_prior FROM public.team_operation_events
 WHERE team_id=p_team AND actor_user_id=p_actor AND target_user_id=p_user AND operation='MEMBER_JOIN';
 v_membership:=public.epms_team_command_join_member(p_actor,p_team,p_user,p_reason);
 IF v_membership IS NOT NULL THEN
  PERFORM public.epms_team_history_classify_membership(p_actor,p_team,p_user,'MEMBER_JOIN',v_prior,p_reason);
 END IF;
 RETURN v_membership;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_command_join_member_organizational(uuid,uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_command_join_member_organizational(uuid,uuid,uuid,text) TO epms_rbac_runtime;

CREATE FUNCTION public.epms_team_command_leave_member_organizational(p_actor uuid,p_team uuid,p_membership uuid,
 p_end_type text,p_reason_code text,p_comment text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_prior uuid[]; v_user uuid;
BEGIN
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION 'Read Committed required' USING ERRCODE='23514'; END IF;
 PERFORM public.epms_team_require_admin(p_actor,p_team,p_comment);
 SELECT user_id INTO v_user FROM public.team_memberships WHERE team_membership_id=p_membership
 AND team_id=p_team AND left_at IS NULL;
 SELECT coalesce(array_agg(event_id),ARRAY[]::uuid[]) INTO v_prior FROM public.team_operation_events
 WHERE team_id=p_team AND actor_user_id=p_actor AND target_user_id=v_user AND operation='MEMBER_LEAVE';
 PERFORM public.epms_team_command_leave_member(p_actor,p_team,p_membership,p_end_type,p_reason_code,p_comment);
 PERFORM public.epms_team_history_classify_membership(p_actor,p_team,v_user,'MEMBER_LEAVE',v_prior,p_comment);
END $$;
REVOKE ALL ON FUNCTION public.epms_team_command_leave_member_organizational(uuid,uuid,uuid,text,text,text)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_team_command_leave_member_organizational(uuid,uuid,uuid,text,text,text) TO epms_rbac_runtime;
