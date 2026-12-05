-- B9: explicit historical audience, immutable discussions and messages. No implicit administrative message access.
SELECT pg_advisory_xact_lock(1832,12);
CREATE FUNCTION public.epms_project_collaboration_scope(p_actor uuid,p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
  AND d.setup_status_code='FINALIZED' AND (
   public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
   OR public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ')
   OR public.epms_project_stage_pad(p_actor,p_project,'REVIEW')
   OR public.epms_project_stage_pad(p_actor,p_project,'RETURN_ASSESSMENT')
   OR public.epms_project_delivery_pad(p_actor,p_project,false)
   OR public.epms_project_delivery_pad(p_actor,p_project,true)
   OR public.epms_project_delivery_verifier(p_actor,p_project)
   OR EXISTS(SELECT 1 FROM public.project_team_participations p WHERE p.project_id=p_project
      AND public.epms_project_stage_member(p_actor,p_project,p.participation_id,p.team_function_code))
   OR (public.epms_project_recipient_eligible(p_actor,p_project) AND p_actor=(SELECT recipient_user_id
      FROM public.project_acceptance_recipient_history WHERE project_id=p_project ORDER BY project_version DESC LIMIT 1))))
$$;
CREATE TABLE public.project_communications (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), thread_id uuid NOT NULL, organization_id uuid NOT NULL,
 project_id uuid NOT NULL, author_user_id uuid NOT NULL, kind text NOT NULL CHECK(kind IN ('COMMENT','MESSAGE')),
 previous_id uuid, reply_to_id uuid, body text NOT NULL CHECK(length(btrim(body)) BETWEEN 1 AND 4000),
 correction_reason text CHECK(length(btrim(correction_reason)) BETWEEN 1 AND 500),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(), UNIQUE(project_id,event_id),
 UNIQUE(organization_id,event_id),
 FOREIGN KEY(organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY(organization_id,author_user_id) REFERENCES public.users(organization_id,user_id),
 FOREIGN KEY(project_id,previous_id) REFERENCES public.project_communications(project_id,event_id),
 FOREIGN KEY(project_id,reply_to_id) REFERENCES public.project_communications(project_id,event_id),
 CHECK(previous_id IS NULL OR reply_to_id IS NULL),
 UNIQUE(previous_id), CHECK((previous_id IS NULL)=(correction_reason IS NULL))
);
CREATE INDEX ix_project_communication_thread ON public.project_communications(project_id,thread_id,occurred_at,event_id);
CREATE TABLE public.project_communication_audience (
 event_id uuid NOT NULL, organization_id uuid NOT NULL,
 user_id uuid NOT NULL, PRIMARY KEY(event_id,user_id),
 FOREIGN KEY(organization_id,event_id) REFERENCES public.project_communications(organization_id,event_id),
 FOREIGN KEY(organization_id,user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE INDEX ix_project_communication_recipient ON public.project_communication_audience(user_id,event_id);
REVOKE ALL ON public.project_communications,public.project_communication_audience
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_communications,public.project_communication_audience TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_communications_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_communications
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_project_communication_audience_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_communication_audience
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_project_communication_visible(p_actor uuid,p_event uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.project_communications e JOIN public.project_communication_audience a
 ON a.event_id=e.event_id AND a.organization_id=e.organization_id WHERE e.event_id=p_event AND a.user_id=p_actor
 AND public.epms_project_collaboration_scope(p_actor,e.project_id))
$$;
CREATE FUNCTION public.epms_project_communication_write(p_actor uuid,p_project uuid,p_kind text,
 p_previous uuid,p_reply uuid,p_recipients text,p_body text,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_id uuid:=uuidv7(); v_thread uuid; v_recipients uuid[]; prior public.project_communications%ROWTYPE;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 v_org:=public.epms_project_notification_actor(p_actor,false);
 IF p_kind IS NULL OR p_kind NOT IN ('COMMENT','MESSAGE') OR p_body IS NULL
 OR length(btrim(p_body)) NOT BETWEEN 1 AND 4000
 OR (p_previous IS NOT NULL AND p_reply IS NOT NULL)
 OR (p_previous IS NULL AND p_reason IS NOT NULL)
 OR (p_previous IS NOT NULL AND (p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500))
 OR ((p_previous IS NOT NULL OR p_reply IS NOT NULL) AND coalesce(p_recipients,'')<>'') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid communication'; END IF;
 IF NOT public.epms_project_collaboration_scope(p_actor,p_project) OR NOT EXISTS(SELECT 1 FROM public.projects d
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
  IF EXISTS(SELECT 1 FROM unnest(v_recipients) u WHERE NOT public.epms_project_collaboration_scope(u,p_project)) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Communication unavailable'; END IF;
  v_thread:=v_id;
 ELSE
  SELECT * INTO prior FROM public.project_communications WHERE event_id=coalesce(p_previous,p_reply)
   AND project_id=p_project AND organization_id=v_org AND kind=p_kind;
  IF prior.event_id IS NULL OR NOT public.epms_project_communication_visible(p_actor,prior.event_id)
   OR (p_previous IS NOT NULL AND prior.author_user_id<>p_actor) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Communication unavailable'; END IF;
  IF p_previous IS NOT NULL AND EXISTS(SELECT 1 FROM public.project_communications e WHERE e.previous_id=p_previous) THEN
   RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale communication revision'; END IF;
  v_thread:=prior.thread_id;
 END IF;
 INSERT INTO public.project_communications(event_id,thread_id,organization_id,project_id,author_user_id,kind,
  previous_id,reply_to_id,body,correction_reason)
 VALUES(v_id,v_thread,v_org,p_project,p_actor,p_kind,p_previous,p_reply,btrim(p_body),btrim(p_reason));
 IF p_previous IS NULL AND p_reply IS NULL THEN
  INSERT INTO public.project_communication_audience SELECT v_id,v_org,u FROM unnest(array_append(v_recipients,p_actor)) u;
 ELSE
  INSERT INTO public.project_communication_audience SELECT v_id,organization_id,user_id
   FROM public.project_communication_audience WHERE event_id=prior.event_id;
 END IF;
 RETURN jsonb_build_object('eventId',v_id,'threadId',v_thread)::text;
END $$;
CREATE FUNCTION public.epms_project_communication_read(p_actor uuid,p_project uuid,p_kind text,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 IF p_kind IS NULL OR p_kind NOT IN ('COMMENT','MESSAGE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid communication kind'; END IF;
 IF NOT public.epms_project_collaboration_scope(p_actor,p_project) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Communication unavailable'; END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x."occurredAt",x."eventId"),'[]'::jsonb) INTO v_result
 FROM (SELECT e.event_id AS "eventId",e.thread_id AS "threadId",e.author_user_id AS "authorId",
  e.previous_id AS "previousId",e.reply_to_id AS "replyToId",e.body,e.correction_reason AS "correctionReason",e.occurred_at AS "occurredAt"
  FROM public.project_communications e JOIN public.project_communication_audience a ON a.event_id=e.event_id
  WHERE e.organization_id=v_org AND e.project_id=p_project AND e.kind=p_kind AND a.user_id=p_actor
  ORDER BY e.occurred_at,e.event_id LIMIT p_limit OFFSET p_offset) x;
 RETURN v_result::text;
END $$;
ALTER FUNCTION public.epms_project_collaboration_scope(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_communication_visible(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_communication_write(uuid,uuid,text,uuid,uuid,text,text,text) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_communication_read(uuid,uuid,text,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_collaboration_scope(uuid,uuid),public.epms_project_communication_visible(uuid,uuid),
 public.epms_project_communication_write(uuid,uuid,text,uuid,uuid,text,text,text),public.epms_project_communication_read(uuid,uuid,text,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_communication_write(uuid,uuid,text,uuid,uuid,text,text,text),
 public.epms_project_communication_read(uuid,uuid,text,integer,integer) TO epms_rbac_runtime;
