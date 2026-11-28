-- B3.4b: scoped PAD profile and personal notification reads; no appointment or dispatch writers opened.
SELECT pg_advisory_xact_lock(1832,12);
-- The legacy Team command owner is the migrator. Bridge only a fixed read permission,
-- without exposing the general V53 predicate to any runtime or migrator identity.
CREATE FUNCTION public.epms_project_pad_read_scope(p_actor uuid,p_org uuid,p_team uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF p_actor IS NULL OR p_org IS NULL THEN RETURN false; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_team IS NULL THEN
  RETURN EXISTS (SELECT 1 FROM public.project_organizational_sections s
   WHERE s.organization_id=p_org AND s.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
    AND public.epms_project_pad_has_authority(p_actor,s.section_id,'PROJECT_PAD_OVERSIGHT_READ'));
 END IF;
 RETURN EXISTS (SELECT 1 FROM public.project_team_classifications c
  JOIN public.teams t ON t.organization_id=c.organization_id AND t.team_id=c.team_id
  WHERE c.organization_id=p_org AND c.team_id=p_team AND NOT t.is_archived
   AND c.ended_at IS NULL AND c.classified_at<=clock_timestamp()
   AND c.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
   AND c.team_function_code IN ('REVIEW','RETURN_ASSESSMENT','DELIVERY')
   AND public.epms_project_pad_has_authority(p_actor,c.section_id,'PROJECT_PAD_OVERSIGHT_READ'));
END $$;
REVOKE ALL ON FUNCTION public.epms_project_pad_read_scope(uuid,uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_pad_read_scope(uuid,uuid,uuid) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_pad_read_scope(uuid,uuid,uuid) TO CURRENT_USER;

CREATE OR REPLACE FUNCTION public.epms_team_command_profiles(p_actor uuid,p_team uuid,p_limit integer,p_offset integer)
RETURNS TABLE(team_id uuid,name text,description text,lifecycle_status text,version bigint)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_now timestamptz;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 OR p_offset IS NULL OR p_offset<0 THEN
  RAISE EXCEPTION 'Invalid Team page' USING ERRCODE='22023'; END IF;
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
 ORDER BY t.name,t.team_id LIMIT p_limit OFFSET p_offset;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_command_profiles(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_team_command_profiles(uuid,uuid,integer,integer) TO epms_rbac_runtime;

-- Do not change V38/V39 dispatch eligibility or lock order. These helpers are read/receipt only.
CREATE FUNCTION public.epms_team_notification_read_actor(p_actor uuid)
RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 SELECT u.organization_id INTO v_org FROM public.users u WHERE u.user_id=p_actor;
 IF public.epms_project_pad_read_scope(p_actor,v_org,NULL) THEN RETURN v_org; END IF;
 RETURN public.epms_team_notification_actor(p_actor,false);
END $$;
CREATE FUNCTION public.epms_team_notification_read_scope(p_actor uuid,p_org uuid,p_team uuid,p_audience text)
RETURNS boolean LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF public.epms_team_notification_scope(p_actor,p_org,p_team,p_audience) THEN RETURN true; END IF;
 IF p_audience='PERSONAL' THEN
  RETURN public.epms_project_pad_read_scope(p_actor,p_org,NULL);
 END IF;
 RETURN false;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_notification_read_actor(uuid),
 public.epms_team_notification_read_scope(uuid,uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

CREATE OR REPLACE FUNCTION public.epms_team_command_notification_inbox(p_actor uuid,p_limit integer,p_offset integer)
RETURNS TABLE(notification_id uuid,team_id uuid,kind text,severity text,occurred_at timestamptz,
 read_at timestamptz,acknowledged_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 PERFORM public.epms_team_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_team_notification_read_actor(p_actor);
 RETURN QUERY SELECT n.notification_id,d.team_id,n.kind,n.severity,coalesce(o.occurred_at,l.occurred_at),
  rd.occurred_at,ack.occurred_at
 FROM public.team_notifications n JOIN public.team_notification_dispatches d USING(dispatch_id)
 LEFT JOIN public.team_operation_events o ON o.event_id=d.operation_event_id
 LEFT JOIN public.team_lifecycle_events l ON l.event_id=d.lifecycle_event_id
 LEFT JOIN public.team_notification_receipts rd ON rd.notification_id=n.notification_id AND rd.action='READ'
 LEFT JOIN public.team_notification_receipts ack ON ack.notification_id=n.notification_id AND ack.action='ACKNOWLEDGE'
 WHERE n.recipient_user_id=p_actor AND n.organization_id=v_org
 AND public.epms_team_notification_read_scope(p_actor,v_org,d.team_id,n.audience)
 ORDER BY n.created_at DESC,n.notification_id DESC LIMIT p_limit OFFSET p_offset;
END $$;

CREATE OR REPLACE FUNCTION public.epms_team_command_notification_receipt(p_actor uuid,p_notification uuid,p_action text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_alert uuid; v_severity text;
BEGIN
 IF p_action IS NULL OR p_action NOT IN ('READ','ACKNOWLEDGE') THEN
  RAISE EXCEPTION 'Invalid notification receipt' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_team_notification_read_actor(p_actor);
 SELECT a.alert_id,n.severity INTO v_alert,v_severity FROM public.team_notifications n
 JOIN public.team_notification_dispatches d USING(dispatch_id)
 LEFT JOIN public.team_security_alerts a ON a.event_id=d.operation_event_id
 WHERE n.notification_id=p_notification AND n.recipient_user_id=p_actor AND n.organization_id=v_org
 AND public.epms_team_notification_read_scope(p_actor,v_org,d.team_id,n.audience);
 IF NOT FOUND THEN RAISE EXCEPTION 'Notification unavailable' USING ERRCODE='42501'; END IF;
 INSERT INTO public.team_notification_receipts(notification_id,recipient_user_id,action)
 VALUES(p_notification,p_actor,'READ') ON CONFLICT DO NOTHING;
 IF p_action='ACKNOWLEDGE' THEN
  INSERT INTO public.team_notification_receipts(notification_id,recipient_user_id,action)
  VALUES(p_notification,p_actor,'ACKNOWLEDGE') ON CONFLICT DO NOTHING;
  IF v_severity='CRITICAL' AND v_alert IS NOT NULL THEN
   INSERT INTO public.team_security_alert_acknowledgements(alert_id,actor_user_id)
   VALUES(v_alert,p_actor) ON CONFLICT DO NOTHING;
  END IF;
 END IF;
END $$;

CREATE OR REPLACE FUNCTION public.epms_team_command_operation_history(p_actor uuid,p_team uuid,p_limit integer,p_offset integer)
RETURNS TABLE(event_id uuid,source_kind text,event_kind text,occurred_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 PERFORM public.epms_team_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_team_notification_actor(p_actor,false);
 IF NOT public.epms_team_notification_has_role(p_actor,v_org,ARRAY['SYSTEM_ADMIN','ORG_ADMIN'])
  AND NOT (public.epms_team_notification_has_role(p_actor,v_org,ARRAY['TEAM_LEAD'])
   AND EXISTS (SELECT 1 FROM public.teams t WHERE t.team_id=p_team AND t.organization_id=v_org
    AND NOT t.is_archived AND (EXISTS (SELECT 1 FROM public.team_memberships m
     WHERE m.organization_id=v_org AND m.team_id=p_team AND m.user_id=p_actor
      AND m.left_at IS NULL AND m.joined_at<=clock_timestamp())
     OR public.epms_team_has_leadership_scope(p_actor,p_team)))) THEN
  RAISE EXCEPTION 'Team history access denied' USING ERRCODE='42501'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.teams t WHERE t.team_id=p_team AND t.organization_id=v_org) THEN
  RAISE EXCEPTION 'Team unavailable' USING ERRCODE='42501'; END IF;
 RETURN QUERY SELECT h.event_id,h.source_kind,h.event_kind,h.occurred_at FROM (
  SELECT o.event_id,'OPERATION'::text AS source_kind,o.operation AS event_kind,o.occurred_at
  FROM public.team_operation_events o WHERE o.team_id=p_team AND o.organization_id=v_org
  UNION ALL
  SELECT l.event_id,'LIFECYCLE'::text,'TEAM_'||l.to_status,l.occurred_at
  FROM public.team_lifecycle_events l WHERE l.team_id=p_team AND l.organization_id=v_org
 ) h ORDER BY h.occurred_at DESC,h.event_id,h.source_kind LIMIT p_limit OFFSET p_offset;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_command_notification_inbox(uuid,integer,integer),
 public.epms_team_command_notification_receipt(uuid,uuid,text),
 public.epms_team_command_operation_history(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_team_command_notification_inbox(uuid,integer,integer),
 public.epms_team_command_notification_receipt(uuid,uuid,text),
 public.epms_team_command_operation_history(uuid,uuid,integer,integer) TO epms_rbac_runtime;
-- PAD-specific recipient routing and oversight notification generation remain B8.
