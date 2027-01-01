-- V189: independent organization messaging; preserve internal audiences and state.
-- External direct messages require a currently authorized effective project manager.
SELECT pg_advisory_xact_lock(1832,12);

CREATE FUNCTION public.epms_organization_message_internal(p_user uuid,p_org uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.users u JOIN public.organizations o USING(organization_id)
  JOIN public.account_types t USING(account_type_id)
  WHERE u.user_id=p_user AND u.organization_id=p_org AND o.is_active AND t.is_active
   AND NOT u.security_restricted AND public.epms_project_collaboration_actor_eligible(p_user))
$$;
CREATE FUNCTION public.epms_organization_message_actor(p_actor uuid) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 SELECT u.organization_id INTO v_org FROM public.users u WHERE u.user_id=p_actor
 AND (public.epms_organization_message_internal(p_actor,u.organization_id)
 OR public.epms_stakeholder_eligible(p_actor,u.organization_id));
 IF v_org IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Message access denied'; END IF;
 RETURN v_org;
END $$;
CREATE FUNCTION public.epms_organization_message_pair(p_actor uuid,p_other uuid,p_org uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT p_actor<>p_other AND (
  (public.epms_organization_message_internal(p_actor,p_org)
   AND public.epms_organization_message_internal(p_other,p_org))
 OR EXISTS(SELECT 1 FROM public.projects p WHERE p.organization_id=p_org AND
  ((public.epms_organization_message_internal(p_actor,p_org)
   AND public.epms_stakeholder_scope(p_other,p.project_id)
   AND public.epms_project_effective_pm(p_actor,p.project_id,'PROJECT_READ'))
  OR (public.epms_organization_message_internal(p_other,p_org)
   AND public.epms_stakeholder_scope(p_actor,p.project_id)
   AND public.epms_project_effective_pm(p_other,p.project_id,'PROJECT_READ')))))
$$;
CREATE FUNCTION public.epms_organization_message_visible(p_actor uuid,p_event uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.project_communications e
 JOIN public.project_communication_audience a ON a.event_id=e.event_id AND a.organization_id=e.organization_id
 WHERE e.event_id=p_event AND e.kind='MESSAGE' AND e.project_id IS NULL AND a.user_id=p_actor
 AND (CASE WHEN EXISTS(SELECT 1 FROM public.project_communication_audience x
  JOIN public.users u ON u.user_id=x.user_id JOIN public.account_types t USING(account_type_id)
  WHERE x.event_id=e.event_id AND t.code='EXTERNAL_STAKEHOLDER') THEN
  e.message_scope='DIRECT'
  AND (SELECT count(*) FROM public.project_communication_audience x WHERE x.event_id=e.event_id)=2
  AND EXISTS(SELECT 1 FROM public.project_communication_audience x WHERE x.event_id=e.event_id
   AND x.user_id<>p_actor AND public.epms_organization_message_pair(p_actor,x.user_id,e.organization_id))
 ELSE public.epms_organization_message_internal(p_actor,e.organization_id)
 AND (e.message_scope<>'TEAM' OR (e.author_user_id=p_actor
  AND public.epms_project_role_allowed(p_actor,e.organization_id,'ORG_ADMIN','PROJECT_READ'))
  OR public.epms_message_team_member(p_actor,e.organization_id,e.message_team_id))
 END))
$$;
ALTER FUNCTION public.epms_organization_message_internal(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_message_internal(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
ALTER FUNCTION public.epms_organization_message_actor(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_message_actor(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
ALTER FUNCTION public.epms_organization_message_pair(uuid,uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_message_pair(uuid,uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
ALTER FUNCTION public.epms_organization_message_visible(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_message_visible(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE OR REPLACE FUNCTION public.epms_project_communication_visible(p_actor uuid,p_event uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_collaboration_actor_eligible(p_actor) AND EXISTS(
  SELECT 1 FROM public.project_communications e JOIN public.project_communication_audience a
  ON a.event_id=e.event_id AND a.organization_id=e.organization_id
  WHERE e.event_id=p_event AND a.user_id=p_actor AND CASE
  WHEN e.project_id IS NULL THEN public.epms_organization_message_visible(p_actor,p_event)
  WHEN e.kind='COMMENT' THEN public.epms_project_comment_scope(p_actor,e.project_id,e.context_kind,e.context_id)
  ELSE public.epms_project_collaboration_scope(p_actor,e.project_id) END)
$$;

CREATE OR REPLACE FUNCTION public.epms_organization_message_send(p_actor uuid,p_recipients text,p_team uuid,
 p_broadcast boolean,p_reply uuid,p_body text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_id uuid:=uuidv7(); v_thread uuid; v_scope text; v_team uuid; v_recipients uuid[];
 prior public.project_communications%ROWTYPE;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_organization_message_actor(p_actor);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 PERFORM public.epms_communication_rate_guard(p_actor);
 IF p_body IS NULL OR length(btrim(p_body)) NOT BETWEEN 1 AND 4000 OR p_broadcast IS NULL
 OR ((coalesce(p_recipients,'')<>'')::integer+(p_team IS NOT NULL)::integer+p_broadcast::integer+(p_reply IS NOT NULL)::integer)<>1 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Choose one message audience'; END IF;
 IF NOT public.epms_organization_message_internal(p_actor,v_org) AND (p_broadcast OR p_team IS NOT NULL) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Message audience unavailable'; END IF;
 v_thread:=v_id;
 IF p_reply IS NOT NULL THEN
  SELECT * INTO prior FROM public.project_communications e WHERE e.event_id=p_reply AND e.organization_id=v_org
   AND e.project_id IS NULL AND e.kind='MESSAGE';
  IF prior.event_id IS NULL OR prior.message_scope='BROADCAST'
   OR NOT public.epms_organization_message_visible(p_actor,p_reply) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Message unavailable'; END IF;
  v_thread:=prior.thread_id; v_scope:=prior.message_scope; v_team:=prior.message_team_id;
  SELECT array_agg(a.user_id) INTO v_recipients FROM public.project_communication_audience a
   WHERE a.event_id=p_reply AND a.user_id<>p_actor AND public.epms_organization_message_visible(a.user_id,p_reply);
 ELSIF p_broadcast THEN
  IF NOT public.epms_project_role_allowed(p_actor,v_org,'ORG_ADMIN','PROJECT_READ') THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Broadcast unavailable'; END IF;
  v_scope:='BROADCAST';
  SELECT array_agg(u.user_id) INTO v_recipients FROM public.users u WHERE u.organization_id=v_org
   AND u.user_id<>p_actor AND public.epms_organization_message_internal(u.user_id,v_org);
 ELSIF p_team IS NOT NULL THEN
  IF NOT public.epms_message_team_member(p_actor,v_org,p_team) AND NOT (
   public.epms_project_role_allowed(p_actor,v_org,'ORG_ADMIN','PROJECT_READ') AND EXISTS(
    SELECT 1 FROM public.teams t WHERE t.team_id=p_team AND t.organization_id=v_org AND t.lifecycle_status='ACTIVE')) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Team messaging unavailable'; END IF;
  v_scope:='TEAM'; v_team:=p_team;
  SELECT array_agg(u.user_id) INTO v_recipients FROM public.users u WHERE u.organization_id=v_org
   AND u.user_id<>p_actor AND public.epms_organization_message_internal(u.user_id,v_org)
   AND public.epms_message_team_member(u.user_id,v_org,p_team);
 ELSE
  IF length(p_recipients)>1849 OR p_recipients !~ '^[0-9a-fA-F,-]+$' THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid audience'; END IF;
  BEGIN v_recipients:=string_to_array(p_recipients,',')::uuid[];
  EXCEPTION WHEN invalid_text_representation THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid audience'; END;
  IF cardinality(v_recipients) NOT BETWEEN 1 AND 50 OR p_actor=ANY(v_recipients)
   OR cardinality(v_recipients)<>(SELECT count(DISTINCT u) FROM unnest(v_recipients) u) THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid audience'; END IF;
  IF EXISTS(SELECT 1 FROM unnest(v_recipients) x(id) WHERE NOT public.epms_organization_message_pair(p_actor,x.id,v_org)) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Message audience unavailable'; END IF;
  v_scope:='DIRECT';
 END IF;
 IF coalesce(cardinality(v_recipients),0)=0 THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='No eligible message recipient'; END IF;
 IF EXISTS(SELECT 1 FROM unnest(v_recipients) x(id)
   WHERE NOT public.epms_organization_message_pair(p_actor,x.id,v_org))
 OR ((NOT public.epms_organization_message_internal(p_actor,v_org) OR EXISTS(
  SELECT 1 FROM unnest(v_recipients) x(id) WHERE public.epms_stakeholder_eligible(x.id,v_org)))
  AND (v_scope<>'DIRECT' OR cardinality(v_recipients)<>1)) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Message audience unavailable'; END IF;
 INSERT INTO public.project_communications(event_id,thread_id,organization_id,project_id,author_user_id,kind,
  reply_to_id,body,message_scope,message_team_id)
 VALUES(v_id,v_thread,v_org,NULL,p_actor,'MESSAGE',p_reply,btrim(p_body),v_scope,v_team);
 INSERT INTO public.project_communication_audience SELECT v_id,v_org,u FROM unnest(array_append(v_recipients,p_actor)) u;
 RETURN jsonb_build_object('eventId',v_id,'threadId',v_thread)::text;
END $$;
ALTER FUNCTION public.epms_organization_message_send(uuid,text,uuid,boolean,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_message_send(uuid,text,uuid,boolean,uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_organization_message_send(uuid,text,uuid,boolean,uuid,text) TO epms_rbac_runtime;

CREATE FUNCTION public.epms_organization_message_page(p_actor uuid,p_box text,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_organization_message_actor(p_actor);
 IF p_box IS NULL OR p_box NOT IN ('ALL','INBOX','SENT','ARCHIVED') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid message folder'; END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x."occurredAt" DESC,x."eventId" DESC),'[]'::jsonb) INTO v_result
 FROM (SELECT e.event_id AS "eventId",e.thread_id AS "threadId",e.author_user_id AS "authorId",
  concat_ws(' ',u.first_name,u.last_name) AS "authorName",e.body,
  e.reply_to_id AS "replyToId",e.message_scope AS scope,e.message_team_id AS "teamId",e.occurred_at AS "occurredAt",
  coalesce(s.is_read,e.author_user_id=p_actor) AS "read",coalesce(s.archived,false) AS archived,
  CASE WHEN e.author_user_id=p_actor THEN
   (SELECT coalesce(jsonb_agg(jsonb_build_object('id',r.user_id,'name',concat_ws(' ',r.first_name,r.last_name))
      ORDER BY r.last_name,r.first_name,r.user_id),'[]'::jsonb)
    FROM public.project_communication_audience ar JOIN public.users r ON r.user_id=ar.user_id
    WHERE ar.event_id=e.event_id AND ar.user_id<>p_actor)
   ELSE '[]'::jsonb END AS recipients
  FROM public.project_communications e JOIN public.project_communication_audience a USING(event_id)
  JOIN public.users u ON e.author_user_id=u.user_id
  LEFT JOIN public.project_message_personal_state s ON s.event_id=e.event_id AND s.user_id=p_actor
  WHERE e.project_id IS NULL AND e.organization_id=v_org AND a.user_id=p_actor
   AND coalesce(s.archived,false)=(p_box='ARCHIVED')
   AND (p_box NOT IN ('INBOX','SENT') OR (e.author_user_id=p_actor)=(p_box='SENT'))
   AND public.epms_organization_message_visible(p_actor,e.event_id)
  ORDER BY e.occurred_at DESC,e.event_id DESC LIMIT p_limit OFFSET p_offset) x;
 RETURN v_result::text;
END $$;

CREATE OR REPLACE FUNCTION public.epms_organization_message_read(p_actor uuid,p_archived boolean,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF p_archived IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid archive filter'; END IF;
 RETURN public.epms_organization_message_page(p_actor,CASE WHEN p_archived THEN 'ARCHIVED' ELSE 'ALL' END,p_limit,p_offset);
END $$;

CREATE FUNCTION public.epms_organization_message_recipients(p_actor uuid,p_query text,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_organization_message_actor(p_actor);
 IF p_query IS NULL OR length(p_query)>200 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid recipient search'; END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.name,x.id),'[]'::jsonb) INTO v_result
 FROM (SELECT u.user_id AS id,concat_ws(' ',u.first_name,u.last_name) AS name,
  public.epms_stakeholder_eligible(u.user_id,v_org) AS external
  FROM public.users u WHERE u.organization_id=v_org AND u.user_id<>p_actor
   AND strpos(lower(concat_ws(' ',u.first_name,u.last_name)),lower(btrim(p_query)))>0
   AND public.epms_organization_message_pair(p_actor,u.user_id,v_org)
  ORDER BY name,id LIMIT p_limit OFFSET p_offset) x;
 RETURN v_result::text;
END $$;

CREATE FUNCTION public.epms_organization_message_unread(p_actor uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_count bigint;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_organization_message_actor(p_actor);
 SELECT count(*) INTO v_count FROM public.project_communications e
 JOIN public.project_communication_audience a USING(event_id)
 LEFT JOIN public.project_message_personal_state s ON s.event_id=e.event_id AND s.user_id=p_actor
 WHERE e.organization_id=v_org AND e.project_id IS NULL AND a.user_id=p_actor
  AND e.author_user_id<>p_actor AND NOT coalesce(s.archived,false) AND NOT coalesce(s.is_read,false)
  AND public.epms_organization_message_visible(p_actor,e.event_id);
 RETURN jsonb_build_object('unreadCount',v_count)::text;
END $$;
ALTER FUNCTION public.epms_organization_message_page(uuid,text,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_message_page(uuid,text,integer,integer) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_organization_message_page(uuid,text,integer,integer) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_organization_message_read(uuid,boolean,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_message_read(uuid,boolean,integer,integer) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_organization_message_read(uuid,boolean,integer,integer) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_organization_message_recipients(uuid,text,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_message_recipients(uuid,text,integer,integer) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_organization_message_recipients(uuid,text,integer,integer) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_organization_message_unread(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_message_unread(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_organization_message_unread(uuid) TO epms_rbac_runtime;

CREATE OR REPLACE FUNCTION public.epms_message_personal_state(p_actor uuid,p_event uuid,p_action text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_read boolean; v_archived boolean;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM public.epms_organization_message_actor(p_actor);
 IF p_action IS NULL OR p_action NOT IN ('READ','UNREAD','ARCHIVE','RESTORE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid message state'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.project_communications e WHERE e.event_id=p_event AND e.kind='MESSAGE'
  AND CASE WHEN e.project_id IS NULL THEN public.epms_organization_message_visible(p_actor,p_event)
  ELSE public.epms_project_communication_visible(p_actor,p_event) END) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Message unavailable'; END IF;
 SELECT coalesce(s.is_read,e.author_user_id=p_actor),coalesce(s.archived,false) INTO v_read,v_archived
 FROM public.project_communications e LEFT JOIN public.project_message_personal_state s
 ON s.event_id=e.event_id AND s.user_id=p_actor WHERE e.event_id=p_event;
 v_read:=CASE p_action WHEN 'READ' THEN true WHEN 'UNREAD' THEN false ELSE v_read END;
 v_archived:=CASE p_action WHEN 'ARCHIVE' THEN true WHEN 'RESTORE' THEN false ELSE v_archived END;
 INSERT INTO public.project_message_personal_state(event_id,user_id,is_read,archived) VALUES(p_event,p_actor,v_read,v_archived)
 ON CONFLICT(event_id,user_id) DO UPDATE SET is_read=EXCLUDED.is_read,archived=EXCLUDED.archived,updated_at=clock_timestamp();
 RETURN jsonb_build_object('eventId',p_event,'read',v_read,'archived',v_archived)::text;
END $$;
ALTER FUNCTION public.epms_message_personal_state(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_message_personal_state(uuid,uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_message_personal_state(uuid,uuid,text) TO epms_rbac_runtime;
