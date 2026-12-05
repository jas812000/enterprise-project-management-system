-- V122: general attachments reuse V115 quarantine and V119 visibility.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.project_attachments ALTER COLUMN event_id DROP NOT NULL,
 ADD COLUMN calendar_item_id uuid,
 ADD CONSTRAINT ck_project_attachment_scope CHECK (event_id IS NULL OR calendar_item_id IS NULL);
CREATE INDEX ix_project_attachment_calendar ON public.project_attachments(project_id,calendar_item_id);
CREATE FUNCTION public.epms_project_calendar_attachment_visible(p_actor uuid,p_project uuid,p_item uuid)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_collaboration_actor_eligible(p_actor) AND EXISTS(
  SELECT 1 FROM public.projects d JOIN LATERAL (
   SELECT h.kind,h.operation_code FROM public.project_operational_calendar_history h
   WHERE h.project_id=d.project_id AND h.item_id=p_item ORDER BY h.project_version DESC LIMIT 1
  ) h ON true WHERE d.project_id=p_project AND NOT d.is_archived AND d.setup_status_code='FINALIZED'
  AND h.operation_code='SCHEDULE' AND (
   public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
   OR public.epms_project_delivery_pad(p_actor,p_project,false) OR public.epms_project_delivery_pad(p_actor,p_project,true)
   OR public.epms_project_stage_pad(p_actor,p_project,'REVIEW') OR public.epms_project_stage_pad(p_actor,p_project,'RETURN_ASSESSMENT')
   OR (h.kind IN ('TRAINING','DELIVERY','ACCEPTANCE') AND public.epms_project_recipient_eligible(p_actor,p_project)
    AND p_actor=(SELECT recipient_user_id FROM public.project_acceptance_recipient_history
     WHERE project_id=p_project ORDER BY project_version DESC LIMIT 1))
   OR (h.kind IN ('TRAINING','DELIVERY','ACCEPTANCE','AAR') AND public.epms_project_delivery_verifier(p_actor,p_project))
   OR EXISTS(SELECT 1 FROM public.project_team_participations p WHERE p.project_id=p_project AND (
    (h.kind IN ('INTERIM_REVIEW','FINAL_REVIEW','AAR') AND public.epms_project_stage_member(p_actor,p_project,p.participation_id,'REVIEW'))
    OR (h.kind='AAR' AND public.epms_project_stage_member(p_actor,p_project,p.participation_id,'RETURN_ASSESSMENT'))))
  ))
$$;
ALTER FUNCTION public.epms_project_calendar_attachment_visible(uuid,uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_calendar_attachment_visible(uuid,uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;


CREATE FUNCTION public.epms_project_attachment_visible(p_actor uuid,p_attachment uuid)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.project_attachments a WHERE a.attachment_id=p_attachment AND
  CASE WHEN a.event_id IS NOT NULL THEN public.epms_project_communication_visible(p_actor,a.event_id)
  WHEN a.calendar_item_id IS NOT NULL THEN public.epms_project_calendar_attachment_visible(p_actor,a.project_id,a.calendar_item_id)
  ELSE public.epms_project_collaboration_scope(p_actor,a.project_id) END)
$$;
ALTER FUNCTION public.epms_project_attachment_visible(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_attachment_visible(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;


CREATE FUNCTION public.epms_project_general_attachment_upload(p_actor uuid,p_project uuid,p_item uuid,
 p_filename text,p_media text,p_content bytea) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_id uuid; v_hash text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 IF p_filename IS NULL OR length(p_filename) NOT BETWEEN 1 AND 120 OR p_filename !~ '^[A-Za-z0-9][A-Za-z0-9._ -]*$'
 OR position('..' in p_filename)>0 OR p_content IS NULL OR octet_length(p_content) NOT BETWEEN 1 AND 1048576
 OR p_media IS NULL OR p_media NOT IN ('application/pdf','image/png','image/jpeg','text/plain') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid attachment'; END IF;
 IF NOT (CASE p_media WHEN 'application/pdf' THEN lower(p_filename) LIKE '%.pdf' AND substring(p_content FROM 1 FOR 5)=decode('255044462d','hex')
 WHEN 'image/png' THEN lower(p_filename) LIKE '%.png' AND substring(p_content FROM 1 FOR 8)=decode('89504e470d0a1a0a','hex')
 WHEN 'image/jpeg' THEN (lower(p_filename) LIKE '%.jpg' OR lower(p_filename) LIKE '%.jpeg') AND substring(p_content FROM 1 FOR 3)=decode('ffd8ff','hex')
 WHEN 'text/plain' THEN lower(p_filename) LIKE '%.txt' AND position(decode('00','hex') in p_content)=0 ELSE false END) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Attachment type mismatch'; END IF;

 IF NOT EXISTS(SELECT 1 FROM public.projects d WHERE d.project_id=p_project AND d.organization_id=v_org
  AND NOT d.is_archived AND d.setup_status_code='FINALIZED'
  AND d.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED')
  AND public.epms_project_collaboration_scope(p_actor,p_project))
 OR (p_item IS NOT NULL AND NOT public.epms_project_calendar_attachment_visible(p_actor,p_project,p_item)) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Attachment unavailable'; END IF;
 IF (SELECT count(*) FROM public.project_attachments a JOIN public.project_attachment_quarantine q USING(attachment_id)
  WHERE a.project_id=p_project AND a.event_id IS NULL AND a.calendar_item_id IS NOT DISTINCT FROM p_item)>=10
 OR (SELECT coalesce(sum(a.content_size),0) FROM public.project_attachments a
  JOIN public.project_attachment_quarantine q USING(attachment_id) WHERE a.project_id=p_project)
  +octet_length(p_content)>104857600 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Attachment quota exceeded'; END IF;
 v_hash:=encode(sha256(p_content),'hex');
 INSERT INTO public.project_attachments(organization_id,project_id,calendar_item_id,uploader_user_id,filename,media_type,content_sha256,content_size)
 VALUES(v_org,p_project,p_item,p_actor,p_filename,p_media,v_hash,octet_length(p_content)) RETURNING attachment_id INTO v_id;
 INSERT INTO public.project_attachment_quarantine VALUES(v_id,p_content);
 RETURN jsonb_build_object('attachmentId',v_id,'sha256',v_hash,'status','QUARANTINED')::text;
END $$;
CREATE FUNCTION public.epms_project_general_attachment_list(p_actor uuid,p_project uuid,p_item uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM public.epms_project_notification_actor(p_actor,false);
 IF NOT public.epms_project_collaboration_scope(p_actor,p_project)
 OR (p_item IS NOT NULL AND NOT public.epms_project_calendar_attachment_visible(p_actor,p_project,p_item)) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Attachment unavailable'; END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x."attachmentId"),'[]'::jsonb) INTO v_result FROM
 (SELECT a.attachment_id AS "attachmentId",a.filename,a.media_type AS "mediaType",a.content_size AS "size",
 public.epms_project_attachment_effective_status(a.attachment_id) AS status FROM public.project_attachments a
 WHERE a.project_id=p_project AND a.event_id IS NULL AND a.calendar_item_id IS NOT DISTINCT FROM p_item) x;
 RETURN v_result::text;
END $$;
CREATE OR REPLACE FUNCTION public.epms_project_attachment_download(p_actor uuid,p_attachment uuid) RETURNS bytea
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_content bytea;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM public.epms_project_notification_actor(p_actor,false);
 SELECT q.content INTO v_content FROM public.project_attachments a JOIN public.project_attachment_quarantine q USING(attachment_id)
 WHERE a.attachment_id=p_attachment AND public.epms_project_attachment_visible(p_actor,a.attachment_id)
 AND public.epms_project_attachment_effective_status(a.attachment_id)='CLEAN';
 IF v_content IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Attachment unavailable'; END IF;
 INSERT INTO public.project_attachment_access_history(attachment_id,actor_user_id) VALUES(p_attachment,p_actor);
 RETURN v_content;
END $$;
ALTER FUNCTION public.epms_project_general_attachment_upload(uuid,uuid,uuid,text,text,bytea) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_general_attachment_upload(uuid,uuid,uuid,text,text,bytea) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_general_attachment_upload(uuid,uuid,uuid,text,text,bytea) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_general_attachment_list(uuid,uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_general_attachment_list(uuid,uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_general_attachment_list(uuid,uuid,uuid) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_attachment_download(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_attachment_download(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_attachment_download(uuid,uuid) TO epms_rbac_runtime;
