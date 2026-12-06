-- Task comments and attachments reuse the existing communication, scanner and retention services.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.project_communications DROP CONSTRAINT ck_communication_context,
 ADD CONSTRAINT ck_communication_context CHECK ((context_kind IS NULL AND context_id IS NULL) OR
 (kind='COMMENT' AND project_id IS NOT NULL AND context_id IS NOT NULL AND context_kind IS NOT NULL
 AND context_kind IN ('MILESTONE','REVIEW','RETURN','DELIVERY','ACCEPTANCE','AAR','TASK')));
CREATE OR REPLACE FUNCTION public.epms_project_comment_scope(p_actor uuid,p_project uuid,p_kind text,p_target uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT coalesce(public.epms_project_collaboration_scope(p_actor,p_project) AND CASE
 WHEN p_kind IS NULL THEN p_target IS NULL
 WHEN p_kind='TASK' THEN public.epms_task_collaboration_scope(p_actor,p_project,p_target)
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

ALTER TABLE public.project_attachments DROP CONSTRAINT ck_project_attachment_scope,
 ADD COLUMN task_id uuid,
 ADD CONSTRAINT ck_project_attachment_scope CHECK(num_nonnulls(event_id,calendar_item_id,task_id)<=1),
 ADD CONSTRAINT fk_project_attachment_task FOREIGN KEY(organization_id,project_id,task_id)
 REFERENCES public.tasks(organization_id,project_id,task_id);
CREATE INDEX ix_project_attachment_task ON public.project_attachments(project_id,task_id);
CREATE OR REPLACE FUNCTION public.epms_project_attachment_visible(p_actor uuid,p_attachment uuid)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.project_attachments a WHERE a.attachment_id=p_attachment AND
  CASE WHEN a.event_id IS NOT NULL THEN public.epms_project_communication_visible(p_actor,a.event_id)
  WHEN a.calendar_item_id IS NOT NULL THEN public.epms_project_calendar_attachment_visible(p_actor,a.project_id,a.calendar_item_id)
  WHEN a.task_id IS NOT NULL THEN public.epms_task_collaboration_scope(p_actor,a.project_id,a.task_id)
  ELSE public.epms_project_collaboration_scope(p_actor,a.project_id) END)
$$;
CREATE FUNCTION public.epms_project_scoped_attachment_upload(p_actor uuid,p_project uuid,p_item uuid,p_task uuid,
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
 OR (p_item IS NOT NULL AND NOT public.epms_project_calendar_attachment_visible(p_actor,p_project,p_item))
 OR (p_task IS NOT NULL AND NOT public.epms_task_collaboration_scope(p_actor,p_project,p_task))
 OR (p_item IS NOT NULL AND p_task IS NOT NULL) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Attachment unavailable'; END IF;
 IF (SELECT count(*) FROM public.project_attachments a JOIN public.project_attachment_quarantine q USING(attachment_id)
  WHERE a.project_id=p_project AND a.event_id IS NULL AND a.calendar_item_id IS NOT DISTINCT FROM p_item
  AND a.task_id IS NOT DISTINCT FROM p_task)>=10
 OR (SELECT coalesce(sum(a.content_size),0) FROM public.project_attachments a
  JOIN public.project_attachment_quarantine q USING(attachment_id) WHERE a.project_id=p_project)
  +octet_length(p_content)>104857600 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Attachment quota exceeded'; END IF;
 v_hash:=encode(sha256(p_content),'hex');
 INSERT INTO public.project_attachments(organization_id,project_id,calendar_item_id,task_id,uploader_user_id,filename,media_type,content_sha256,content_size)
 VALUES(v_org,p_project,p_item,p_task,p_actor,p_filename,p_media,v_hash,octet_length(p_content)) RETURNING attachment_id INTO v_id;
 INSERT INTO public.project_attachment_quarantine VALUES(v_id,p_content);
 RETURN jsonb_build_object('attachmentId',v_id,'sha256',v_hash,'status','QUARANTINED')::text;
END $$;

ALTER FUNCTION public.epms_project_scoped_attachment_upload(uuid,uuid,uuid,uuid,text,text,bytea) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_scoped_attachment_upload(uuid,uuid,uuid,uuid,text,text,bytea)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
CREATE FUNCTION public.epms_project_scoped_attachment_list(p_actor uuid,p_project uuid,p_item uuid,p_task uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM public.epms_project_notification_actor(p_actor,false);
 IF NOT public.epms_project_collaboration_scope(p_actor,p_project)
 OR (p_item IS NOT NULL AND NOT public.epms_project_calendar_attachment_visible(p_actor,p_project,p_item))
 OR (p_task IS NOT NULL AND NOT public.epms_task_collaboration_scope(p_actor,p_project,p_task))
 OR (p_item IS NOT NULL AND p_task IS NOT NULL) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Attachment unavailable'; END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x."attachmentId"),'[]'::jsonb) INTO v_result FROM
 (SELECT a.attachment_id AS "attachmentId",a.filename,a.media_type AS "mediaType",a.content_size AS "size",
 public.epms_project_attachment_effective_status(a.attachment_id) AS status FROM public.project_attachments a
 WHERE a.project_id=p_project AND a.event_id IS NULL AND a.calendar_item_id IS NOT DISTINCT FROM p_item AND a.task_id IS NOT DISTINCT FROM p_task) x;
 RETURN v_result::text;
END $$;

ALTER FUNCTION public.epms_project_scoped_attachment_list(uuid,uuid,uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_scoped_attachment_list(uuid,uuid,uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;

CREATE OR REPLACE FUNCTION public.epms_project_general_attachment_upload(p_actor uuid,p_project uuid,p_item uuid,
 p_filename text,p_media text,p_content bytea) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_project_scoped_attachment_upload(p_actor,p_project,p_item,NULL,p_filename,p_media,p_content)
$$;
CREATE OR REPLACE FUNCTION public.epms_project_general_attachment_list(p_actor uuid,p_project uuid,p_item uuid) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_project_scoped_attachment_list(p_actor,p_project,p_item,NULL)
$$;
CREATE FUNCTION public.epms_task_attachment_upload(p_actor uuid,p_project uuid,p_task uuid,p_filename text,p_media text,
 p_content bytea) RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF p_task IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Task required'; END IF;
 RETURN public.epms_project_scoped_attachment_upload(p_actor,p_project,NULL,p_task,p_filename,p_media,p_content);
END $$;

ALTER FUNCTION public.epms_task_attachment_upload(uuid,uuid,uuid,text,text,bytea) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_attachment_upload(uuid,uuid,uuid,text,text,bytea)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_attachment_upload(uuid,uuid,uuid,text,text,bytea) TO epms_rbac_runtime;

CREATE FUNCTION public.epms_task_attachment_list(p_actor uuid,p_project uuid,p_task uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF p_task IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Task required'; END IF;
 RETURN public.epms_project_scoped_attachment_list(p_actor,p_project,NULL,p_task);
END $$;

ALTER FUNCTION public.epms_task_attachment_list(uuid,uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_attachment_list(uuid,uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_attachment_list(uuid,uuid,uuid) TO epms_rbac_runtime;
