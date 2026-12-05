-- V127: complete the approved CM01-CM16 and scoped portfolio requirements.
-- Reuse V114 immutable events/audiences and V113 notification dispatch; no new service identity.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.project_communications ALTER COLUMN project_id DROP NOT NULL,
 ADD COLUMN context_kind text,
 ADD COLUMN context_id uuid,
 ADD COLUMN message_scope text,
 ADD COLUMN message_team_id uuid,
 ADD CONSTRAINT ck_communication_context CHECK (
  (context_kind IS NULL AND context_id IS NULL) OR
  (kind='COMMENT' AND project_id IS NOT NULL AND context_id IS NOT NULL
   AND context_kind IS NOT NULL AND context_kind IN ('MILESTONE','REVIEW','RETURN','DELIVERY','ACCEPTANCE','AAR'))),
 ADD CONSTRAINT ck_communication_message_scope CHECK (
  (project_id IS NOT NULL AND message_scope IS NULL AND message_team_id IS NULL) OR
  (project_id IS NULL AND kind='MESSAGE' AND message_scope IS NOT NULL AND message_scope IN ('DIRECT','TEAM','BROADCAST')
   AND (message_team_id IS NOT NULL)=(message_scope='TEAM'))),
 ADD CONSTRAINT fk_communication_team FOREIGN KEY(organization_id,message_team_id)
  REFERENCES public.teams(organization_id,team_id),
 ADD CONSTRAINT fk_communication_org_previous FOREIGN KEY(organization_id,previous_id)
  REFERENCES public.project_communications(organization_id,event_id),
 ADD CONSTRAINT fk_communication_org_reply FOREIGN KEY(organization_id,reply_to_id)
  REFERENCES public.project_communications(organization_id,event_id);
-- Historical replies are retained; only new comment replies are forbidden at the protected command boundary.
CREATE INDEX ix_communication_author_time ON public.project_communications(author_user_id,occurred_at);
CREATE INDEX ix_communication_context ON public.project_communications(project_id,context_kind,context_id,occurred_at);
CREATE TABLE public.project_message_personal_state (
 event_id uuid NOT NULL,user_id uuid NOT NULL,is_read boolean NOT NULL DEFAULT false,
 archived boolean NOT NULL DEFAULT false,updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(event_id,user_id),
 FOREIGN KEY(event_id,user_id) REFERENCES public.project_communication_audience(event_id,user_id)
);
REVOKE ALL ON public.project_message_personal_state FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT,UPDATE ON public.project_message_personal_state TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_message_team_member(p_actor uuid,p_org uuid,p_team uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_collaboration_actor_eligible(p_actor) AND EXISTS(
  SELECT 1 FROM public.teams t JOIN public.team_memberships m USING(organization_id,team_id)
  WHERE t.organization_id=p_org AND t.team_id=p_team AND t.lifecycle_status='ACTIVE'
  AND m.user_id=p_actor AND m.left_at IS NULL AND m.joined_at<=clock_timestamp())
$$;

ALTER FUNCTION public.epms_message_team_member(uuid,uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_message_team_member(uuid,uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE FUNCTION public.epms_project_comment_scope(p_actor uuid,p_project uuid,p_kind text,p_target uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT coalesce(public.epms_project_collaboration_scope(p_actor,p_project) AND CASE
 WHEN p_kind IS NULL THEN p_target IS NULL
 WHEN p_kind='MILESTONE' THEN EXISTS(SELECT 1 FROM public.project_schedule_items s
  WHERE s.project_id=p_project AND s.item_id=p_target AND s.kind='MILESTONE')
  AND (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
   OR public.epms_project_stage_pad(p_actor,p_project,'REVIEW')
   OR public.epms_project_stage_pad(p_actor,p_project,'RETURN_ASSESSMENT')
   OR public.epms_project_delivery_pad(p_actor,p_project,false)
   OR public.epms_project_delivery_pad(p_actor,p_project,true))
 WHEN p_kind='REVIEW' THEN (
  EXISTS(SELECT 1 FROM public.project_interim_review_history h WHERE h.project_id=p_project AND h.review_id=p_target
   AND (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
    OR public.epms_project_stage_pad(p_actor,p_project,'REVIEW')
    OR public.epms_project_interim_reviewer(p_actor,p_project,h.participation_id)))
  OR EXISTS(SELECT 1 FROM public.project_final_review_history h WHERE h.project_id=p_project AND h.review_id=p_target
   AND (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
    OR public.epms_project_stage_pad(p_actor,p_project,'REVIEW') OR public.epms_project_followup_admin(p_actor,p_project)
    OR public.epms_project_stage_member(p_actor,p_project,h.participation_id,'REVIEW'))))
 WHEN p_kind='RETURN' THEN EXISTS(SELECT 1 FROM public.project_returned_history h WHERE h.project_id=p_project
  AND (h.review_id=p_target OR h.deficiency_id=p_target) AND (
   public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
   OR public.epms_project_stage_pad(p_actor,p_project,'RETURN_ASSESSMENT')
   OR public.epms_project_followup_admin(p_actor,p_project) OR public.epms_project_development_actor(p_actor,p_project)
   OR public.epms_project_stage_member(p_actor,p_project,h.participation_id,'RETURN_ASSESSMENT')))
 WHEN p_kind IN ('DELIVERY','ACCEPTANCE','AAR') THEN (
   CASE p_kind WHEN 'ACCEPTANCE' THEN EXISTS(SELECT 1 FROM public.project_acceptance_criteria c
    WHERE c.project_id=p_project AND c.criterion_id=p_target)
   ELSE EXISTS(SELECT 1 FROM public.project_delivery_history h WHERE h.project_id=p_project AND h.event_id=p_target
    AND CASE WHEN p_kind='AAR' THEN h.operation_code IN ('AAR_RECORD','AAR_VERIFY')
     ELSE h.operation_code NOT IN ('AAR_RECORD','AAR_VERIFY') END) END)
   AND (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
    OR public.epms_project_delivery_pad(p_actor,p_project,p_kind='AAR')
    OR public.epms_project_delivery_verifier(p_actor,p_project)
    OR EXISTS(SELECT 1 FROM public.project_acceptance_recipient_history r WHERE r.project_id=p_project
     AND r.recipient_user_id=p_actor AND public.epms_project_recipient_eligible(p_actor,p_project)
     AND r.project_version=(SELECT max(x.project_version) FROM public.project_acceptance_recipient_history x
       WHERE x.project_id=p_project)))
 ELSE false END,false)
$$;

ALTER FUNCTION public.epms_project_comment_scope(uuid,uuid,text,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_comment_scope(uuid,uuid,text,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE OR REPLACE FUNCTION public.epms_project_communication_visible(p_actor uuid,p_event uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_collaboration_actor_eligible(p_actor) AND EXISTS(
  SELECT 1 FROM public.project_communications e JOIN public.project_communication_audience a
  ON a.event_id=e.event_id AND a.organization_id=e.organization_id
  WHERE e.event_id=p_event AND a.user_id=p_actor AND CASE
  WHEN e.project_id IS NULL THEN e.message_scope<>'TEAM' OR (e.author_user_id=p_actor
    AND public.epms_project_role_allowed(p_actor,e.organization_id,'ORG_ADMIN','PROJECT_READ'))
   OR public.epms_message_team_member(p_actor,e.organization_id,e.message_team_id)
  WHEN e.kind='COMMENT' THEN public.epms_project_comment_scope(p_actor,e.project_id,e.context_kind,e.context_id)
  ELSE public.epms_project_collaboration_scope(p_actor,e.project_id) END)
$$;
CREATE FUNCTION public.epms_communication_rate_guard(p_actor uuid) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF (SELECT count(*) FROM public.project_communications e WHERE e.author_user_id=p_actor
  AND e.occurred_at>clock_timestamp()-interval '1 minute')>=60 THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Communication rate exceeded'; END IF;
END $$;

ALTER FUNCTION public.epms_communication_rate_guard(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_communication_rate_guard(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE FUNCTION public.epms_project_communication_write_context(p_actor uuid,p_project uuid,p_kind text,
 p_previous uuid,p_reply uuid,p_recipients text,p_body text,p_reason text,p_context text,p_target uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_id uuid:=uuidv7(); v_thread uuid; v_recipients uuid[]; prior public.project_communications%ROWTYPE;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 PERFORM public.epms_communication_rate_guard(p_actor);
 IF (p_kind='COMMENT' AND p_reply IS NOT NULL)
 OR (p_kind='MESSAGE' AND (p_context IS NOT NULL OR p_target IS NOT NULL))
 OR p_kind IS NULL OR p_kind NOT IN ('COMMENT','MESSAGE') OR p_body IS NULL
 OR length(btrim(p_body)) NOT BETWEEN 1 AND 4000
 OR (p_previous IS NOT NULL AND p_reply IS NOT NULL)
 OR (p_previous IS NULL AND p_reason IS NOT NULL)
 OR (p_previous IS NOT NULL AND (p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500))
 OR ((p_previous IS NOT NULL OR p_reply IS NOT NULL) AND coalesce(p_recipients,'')<>'') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid communication'; END IF;
 IF NOT public.epms_project_comment_scope(p_actor,p_project,p_context,p_target) OR NOT EXISTS(SELECT 1 FROM public.projects d
  WHERE d.project_id=p_project AND d.organization_id=v_org AND d.lifecycle_status_code NOT IN ('CANCELLED','COMPLETED')) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Communication unavailable'; END IF;
 IF p_previous IS NULL AND p_reply IS NULL THEN
  IF p_recipients IS NULL OR length(p_recipients)>1849 OR p_recipients !~ '^[0-9a-fA-F,-]+$' THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid audience'; END IF;
  BEGIN v_recipients:=string_to_array(p_recipients,',')::uuid[];
  EXCEPTION WHEN invalid_text_representation THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid audience'; END;
  IF cardinality(v_recipients) NOT BETWEEN 1 AND 50 OR p_actor=ANY(v_recipients)
   OR cardinality(v_recipients)<>(SELECT count(DISTINCT u) FROM unnest(v_recipients) u) THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid audience'; END IF;
  IF EXISTS(SELECT 1 FROM unnest(v_recipients) u WHERE NOT public.epms_project_comment_scope(u,p_project,p_context,p_target)) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Communication unavailable'; END IF;
  v_thread:=v_id;
 ELSE
  SELECT * INTO prior FROM public.project_communications WHERE event_id=coalesce(p_previous,p_reply)
   AND project_id=p_project AND organization_id=v_org AND kind=p_kind
   AND context_kind IS NOT DISTINCT FROM p_context AND context_id IS NOT DISTINCT FROM p_target;
  IF prior.event_id IS NULL OR NOT public.epms_project_communication_visible(p_actor,prior.event_id)
   OR (p_previous IS NOT NULL AND prior.author_user_id<>p_actor) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Communication unavailable'; END IF;
  IF p_previous IS NOT NULL AND EXISTS(SELECT 1 FROM public.project_communications e WHERE e.previous_id=p_previous) THEN
   RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale communication revision'; END IF;
  v_thread:=prior.thread_id;
 END IF;
 INSERT INTO public.project_communications(event_id,thread_id,organization_id,project_id,author_user_id,kind,
  previous_id,reply_to_id,body,correction_reason,context_kind,context_id)
 VALUES(v_id,v_thread,v_org,p_project,p_actor,p_kind,p_previous,p_reply,btrim(p_body),btrim(p_reason),p_context,p_target);
 IF p_previous IS NULL AND p_reply IS NULL THEN
  INSERT INTO public.project_communication_audience SELECT v_id,v_org,u FROM unnest(array_append(v_recipients,p_actor)) u;
 ELSE
  INSERT INTO public.project_communication_audience SELECT v_id,organization_id,user_id
   FROM public.project_communication_audience WHERE event_id=prior.event_id;
 END IF;
 RETURN jsonb_build_object('eventId',v_id,'threadId',v_thread)::text;
END $$;
ALTER FUNCTION public.epms_project_communication_write_context(uuid,uuid,text,uuid,uuid,text,text,text,text,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_communication_write_context(uuid,uuid,text,uuid,uuid,text,text,text,text,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_communication_write_context(uuid,uuid,text,uuid,uuid,text,text,text,text,uuid) TO epms_rbac_runtime;

CREATE OR REPLACE FUNCTION public.epms_project_communication_write(p_actor uuid,p_project uuid,p_kind text,
 p_previous uuid,p_reply uuid,p_recipients text,p_body text,p_reason text) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_project_communication_write_context(p_actor,p_project,p_kind,p_previous,p_reply,
  p_recipients,p_body,p_reason,NULL,NULL)
$$;

CREATE FUNCTION public.epms_project_communication_read_context(p_actor uuid,p_project uuid,p_kind text,p_limit integer,p_offset integer,p_context text,p_target uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 IF p_kind IS NULL OR p_kind NOT IN ('COMMENT','MESSAGE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid communication kind'; END IF;
 IF NOT public.epms_project_comment_scope(p_actor,p_project,p_context,p_target) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Communication unavailable'; END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x."occurredAt",x."eventId"),'[]'::jsonb) INTO v_result
 FROM (SELECT e.event_id AS "eventId",e.thread_id AS "threadId",e.author_user_id AS "authorId",
  e.previous_id AS "previousId",e.reply_to_id AS "replyToId",e.body,e.correction_reason AS "correctionReason",e.occurred_at AS "occurredAt",e.context_kind AS "contextKind",e.context_id AS "contextId",
  coalesce(s.is_read,e.author_user_id=p_actor) AS "read",coalesce(s.archived,false) AS archived
  FROM public.project_communications e JOIN public.project_communication_audience a ON a.event_id=e.event_id
  LEFT JOIN public.project_message_personal_state s ON s.event_id=e.event_id AND s.user_id=p_actor
  WHERE e.organization_id=v_org AND e.project_id=p_project AND e.kind=p_kind AND a.user_id=p_actor
  AND e.context_kind IS NOT DISTINCT FROM p_context AND e.context_id IS NOT DISTINCT FROM p_target
  AND public.epms_project_communication_visible(p_actor,e.event_id)
  ORDER BY e.occurred_at,e.event_id LIMIT p_limit OFFSET p_offset) x;
 RETURN v_result::text;
END $$;
ALTER FUNCTION public.epms_project_communication_read_context(uuid,uuid,text,integer,integer,text,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_communication_read_context(uuid,uuid,text,integer,integer,text,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_communication_read_context(uuid,uuid,text,integer,integer,text,uuid) TO epms_rbac_runtime;

CREATE OR REPLACE FUNCTION public.epms_project_communication_read(p_actor uuid,p_project uuid,p_kind text,p_limit integer,p_offset integer)
RETURNS text LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_project_communication_read_context(p_actor,p_project,p_kind,p_limit,p_offset,NULL,NULL)
$$;

CREATE FUNCTION public.epms_organization_message_send(p_actor uuid,p_recipients text,p_team uuid,
 p_broadcast boolean,p_reply uuid,p_body text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_id uuid:=uuidv7(); v_thread uuid; v_scope text; v_team uuid; v_recipients uuid[];
 prior public.project_communications%ROWTYPE;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 PERFORM public.epms_communication_rate_guard(p_actor);
 IF p_body IS NULL OR length(btrim(p_body)) NOT BETWEEN 1 AND 4000 OR p_broadcast IS NULL
 OR ((coalesce(p_recipients,'')<>'')::integer+(p_team IS NOT NULL)::integer+p_broadcast::integer+(p_reply IS NOT NULL)::integer)<>1 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Choose one message audience'; END IF;
 v_thread:=v_id;
 IF p_reply IS NOT NULL THEN
  SELECT * INTO prior FROM public.project_communications e WHERE e.event_id=p_reply AND e.organization_id=v_org
   AND e.project_id IS NULL AND e.kind='MESSAGE';
  IF prior.event_id IS NULL OR prior.message_scope='BROADCAST'
   OR NOT public.epms_project_communication_visible(p_actor,p_reply) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Message unavailable'; END IF;
  v_thread:=prior.thread_id; v_scope:=prior.message_scope; v_team:=prior.message_team_id;
  SELECT array_agg(a.user_id) INTO v_recipients FROM public.project_communication_audience a
   WHERE a.event_id=p_reply AND a.user_id<>p_actor AND public.epms_project_communication_visible(a.user_id,p_reply);
 ELSIF p_broadcast THEN
  IF NOT public.epms_project_role_allowed(p_actor,v_org,'ORG_ADMIN','PROJECT_READ') THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Broadcast unavailable'; END IF;
  v_scope:='BROADCAST';
  SELECT array_agg(u.user_id) INTO v_recipients FROM public.users u WHERE u.organization_id=v_org
   AND u.user_id<>p_actor AND public.epms_project_collaboration_actor_eligible(u.user_id);
 ELSIF p_team IS NOT NULL THEN
  IF NOT public.epms_message_team_member(p_actor,v_org,p_team) AND NOT (
   public.epms_project_role_allowed(p_actor,v_org,'ORG_ADMIN','PROJECT_READ') AND EXISTS(
    SELECT 1 FROM public.teams t WHERE t.team_id=p_team AND t.organization_id=v_org AND t.lifecycle_status='ACTIVE')) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Team messaging unavailable'; END IF;
  v_scope:='TEAM'; v_team:=p_team;
  SELECT array_agg(u.user_id) INTO v_recipients FROM public.users u WHERE u.organization_id=v_org
   AND u.user_id<>p_actor AND public.epms_message_team_member(u.user_id,v_org,p_team);
 ELSE
  IF length(p_recipients)>1849 OR p_recipients !~ '^[0-9a-fA-F,-]+$' THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid audience'; END IF;
  BEGIN v_recipients:=string_to_array(p_recipients,',')::uuid[];
  EXCEPTION WHEN invalid_text_representation THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid audience'; END;
  IF cardinality(v_recipients) NOT BETWEEN 1 AND 50 OR p_actor=ANY(v_recipients)
   OR cardinality(v_recipients)<>(SELECT count(DISTINCT u) FROM unnest(v_recipients) u) THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid audience'; END IF;
  IF EXISTS(SELECT 1 FROM unnest(v_recipients) x(id) WHERE NOT EXISTS(SELECT 1 FROM public.users u
   WHERE u.user_id=x.id AND u.organization_id=v_org AND public.epms_project_collaboration_actor_eligible(u.user_id))) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Message audience unavailable'; END IF;
  v_scope:='DIRECT';
 END IF;
 IF coalesce(cardinality(v_recipients),0)=0 THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='No eligible message recipient'; END IF;
 INSERT INTO public.project_communications(event_id,thread_id,organization_id,project_id,author_user_id,kind,
  reply_to_id,body,message_scope,message_team_id)
 VALUES(v_id,v_thread,v_org,NULL,p_actor,'MESSAGE',p_reply,btrim(p_body),v_scope,v_team);
 INSERT INTO public.project_communication_audience SELECT v_id,v_org,u FROM unnest(array_append(v_recipients,p_actor)) u;
 RETURN jsonb_build_object('eventId',v_id,'threadId',v_thread)::text;
END $$;

ALTER FUNCTION public.epms_organization_message_send(uuid,text,uuid,boolean,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_message_send(uuid,text,uuid,boolean,uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_organization_message_send(uuid,text,uuid,boolean,uuid,text) TO epms_rbac_runtime;

CREATE FUNCTION public.epms_organization_message_read(p_actor uuid,p_archived boolean,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 IF p_archived IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid archive filter'; END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x."occurredAt" DESC,x."eventId" DESC),'[]'::jsonb) INTO v_result
 FROM (SELECT e.event_id AS "eventId",e.thread_id AS "threadId",e.author_user_id AS "authorId",e.body,
  e.reply_to_id AS "replyToId",e.message_scope AS scope,e.message_team_id AS "teamId",e.occurred_at AS "occurredAt",
  coalesce(s.is_read,e.author_user_id=p_actor) AS "read",coalesce(s.archived,false) AS archived
  FROM public.project_communications e JOIN public.project_communication_audience a USING(event_id)
  LEFT JOIN public.project_message_personal_state s ON s.event_id=e.event_id AND s.user_id=p_actor
  WHERE e.project_id IS NULL AND e.organization_id=v_org AND a.user_id=p_actor
   AND coalesce(s.archived,false)=p_archived AND public.epms_project_communication_visible(p_actor,e.event_id)
  ORDER BY e.occurred_at DESC,e.event_id DESC LIMIT p_limit OFFSET p_offset) x;
 RETURN v_result::text;
END $$;

ALTER FUNCTION public.epms_organization_message_read(uuid,boolean,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_message_read(uuid,boolean,integer,integer) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_organization_message_read(uuid,boolean,integer,integer) TO epms_rbac_runtime;

CREATE FUNCTION public.epms_message_personal_state(p_actor uuid,p_event uuid,p_action text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_read boolean; v_archived boolean;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM public.epms_project_notification_actor(p_actor,false);
 IF p_action IS NULL OR p_action NOT IN ('READ','UNREAD','ARCHIVE','RESTORE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid message state'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.project_communications e WHERE e.event_id=p_event AND e.kind='MESSAGE')
 OR NOT public.epms_project_communication_visible(p_actor,p_event) THEN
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

CREATE OR REPLACE FUNCTION public.epms_project_notification_source_scope(p_actor uuid,p_kind text,p_source uuid,
 p_org uuid,p_project uuid,p_section uuid,p_team uuid,p_code text,p_when timestamptz) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_collaboration_actor_eligible(p_actor) AND CASE WHEN p_kind='COMMUNICATION' THEN EXISTS(SELECT 1 FROM public.project_communications e
  WHERE e.event_id=p_source AND e.organization_id=p_org AND e.project_id IS NOT DISTINCT FROM p_project AND e.author_user_id<>p_actor
  AND public.epms_project_communication_visible(p_actor,e.event_id))
 WHEN p_kind='CALENDAR_REMINDER' THEN EXISTS(
 SELECT 1 FROM public.project_calendar_reminder_sources r JOIN public.project_operational_calendar_history h USING(event_id)
 WHERE r.reminder_id=p_source AND h.organization_id=p_org AND h.project_id=p_project
 AND NOT EXISTS(SELECT 1 FROM public.project_operational_calendar_history newer
  WHERE newer.project_id=h.project_id AND newer.item_id=h.item_id AND newer.project_version>h.project_version)
 AND public.epms_project_calendar_attachment_visible(p_actor,h.project_id,h.item_id))
 ELSE public.epms_project_notification_scope(p_actor,p_org,p_project,p_section,p_team,p_code,p_when) END
$$;

CREATE OR REPLACE FUNCTION public.epms_project_portfolio(p_actor uuid,p_mode text,p_query text,p_status text,p_from date,p_to date,
 p_team uuid,p_sort text,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text; v_count integer;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 IF p_mode IS NULL OR p_mode NOT IN ('SEARCH','SUMMARY','CSV','XLSX','PDF','COUNT','AUTOCOMPLETE','METRICS') OR p_sort IS NULL OR p_sort NOT IN ('NAME','START','UPDATED')
 OR length(coalesce(p_query,''))>200 OR (p_from IS NOT NULL AND p_to IS NOT NULL AND p_from>p_to)
 OR p_offset>10000 OR (p_status IS NOT NULL AND p_status NOT IN ('PENDING_SETUP','PLANNED','IN_PROGRESS','IN_REVIEW',
 'RETURNED','DELIVERED','COMPLETED','ON_HOLD','CANCELLED')) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid portfolio query'; END IF;
 WITH scoped AS MATERIALIZED (
  SELECT d.project_id,d.name,coalesce(d.lifecycle_status_code,d.setup_status_code) AS status,d.start_date,d.end_date,d.updated_at
  FROM public.projects d WHERE d.organization_id=v_org AND NOT d.is_archived
   AND public.epms_project_portfolio_scope(p_actor,d.project_id)
   AND (p_mode IN ('SEARCH','COUNT','AUTOCOMPLETE') OR public.epms_project_reporting_scope(p_actor,d.project_id))
   AND (p_query IS NULL OR position(lower(p_query) in lower(d.name))>0)
   AND (p_status IS NULL OR coalesce(d.lifecycle_status_code,d.setup_status_code)=p_status)
   AND (p_from IS NULL OR d.end_date>=p_from) AND (p_to IS NULL OR d.start_date<=p_to)
   AND (p_team IS NULL OR (public.epms_project_reporting_scope(p_actor,d.project_id) AND EXISTS(
    SELECT 1 FROM public.project_team_participations p WHERE p.project_id=d.project_id AND p.team_id=p_team AND p.ended_at IS NULL)))
 ), page AS (
  SELECT s.*,row_number() OVER(ORDER BY CASE WHEN p_sort='NAME' THEN lower(s.name) END,
   CASE WHEN p_sort='START' THEN s.start_date END NULLS LAST,
   CASE WHEN p_sort='UPDATED' THEN s.updated_at END DESC NULLS LAST,s.project_id) AS row_no FROM scoped s
  ORDER BY CASE WHEN p_sort='NAME' THEN lower(s.name) END, CASE WHEN p_sort='START' THEN s.start_date END NULLS LAST,
   CASE WHEN p_sort='UPDATED' THEN s.updated_at END DESC NULLS LAST,s.project_id LIMIT p_limit OFFSET p_offset
 ) SELECT CASE WHEN p_mode IN ('SEARCH','XLSX','PDF') THEN (SELECT coalesce(jsonb_agg(jsonb_build_object('projectId',project_id,'name',name,
  'status',status,'startDate',start_date,'endDate',end_date) ORDER BY row_no),'[]'::jsonb)::text FROM page)
 WHEN p_mode='COUNT' THEN (SELECT jsonb_build_object('total',count(*))::text FROM scoped)
 WHEN p_mode='AUTOCOMPLETE' THEN (SELECT coalesce(jsonb_agg(jsonb_build_object('projectId',project_id,'name',name)
  ORDER BY row_no),'[]'::jsonb)::text FROM page)
 WHEN p_mode='METRICS' THEN (SELECT jsonb_build_object('total',count(*),
  'overdue',count(*) FILTER(WHERE end_date<CURRENT_DATE AND status NOT IN ('COMPLETED','CANCELLED','PENDING_SETUP')),
  'onHold',count(*) FILTER(WHERE status='ON_HOLD'),
  'completed',count(*) FILTER(WHERE status='COMPLETED'),
  'inReview',count(*) FILTER(WHERE status='IN_REVIEW'),
  'returned',count(*) FILTER(WHERE status='RETURNED'),
  'delivered',count(*) FILTER(WHERE status='DELIVERED'),
  'cancelled',count(*) FILTER(WHERE status='CANCELLED'))::text FROM scoped)
 WHEN p_mode='CSV' THEN 'projectId,name,status,startDate,endDate'||chr(13)||chr(10)||coalesce((SELECT string_agg(
  public.epms_project_csv_cell(project_id::text)||','||public.epms_project_csv_cell(name)||','||
  public.epms_project_csv_cell(status)||','||public.epms_project_csv_cell(start_date::text)||','||
  public.epms_project_csv_cell(end_date::text),chr(13)||chr(10) ORDER BY row_no) FROM page),'')
 ELSE (SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.status),'[]'::jsonb)::text FROM
  (SELECT status,count(*) AS projects FROM scoped GROUP BY status) x) END,(SELECT count(*)::integer FROM page) INTO v_result,v_count;
 IF p_mode IN ('CSV','XLSX','PDF') THEN
  INSERT INTO public.project_export_history(organization_id,actor_user_id,format_code,page_limit,page_offset,row_count)
  VALUES(v_org,p_actor,p_mode,p_limit,p_offset,v_count);
 END IF;
 RETURN v_result;
END $$;
DO $$ BEGIN
 IF NOT public.epms_project_scanner_boundary_valid() THEN RAISE EXCEPTION 'Scanner boundary changed'; END IF;
END $$;
