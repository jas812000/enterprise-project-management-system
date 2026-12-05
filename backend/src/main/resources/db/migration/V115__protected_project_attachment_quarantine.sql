-- Bounded private attachment quarantine. Runtime cannot attest malware status or read unscanned bytes.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_attachments (
 attachment_id uuid PRIMARY KEY DEFAULT uuidv7(), organization_id uuid NOT NULL, project_id uuid NOT NULL,
 event_id uuid NOT NULL, uploader_user_id uuid NOT NULL, filename text NOT NULL,
 media_type text NOT NULL CHECK(media_type IN ('application/pdf','image/png','image/jpeg','text/plain')),
 content_sha256 text NOT NULL CHECK(content_sha256 ~ '^[0-9a-f]{64}$'),
 content_size integer NOT NULL CHECK(content_size BETWEEN 1 AND 1048576),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY(project_id,event_id) REFERENCES public.project_communications(project_id,event_id),
 FOREIGN KEY(organization_id,uploader_user_id) REFERENCES public.users(organization_id,user_id),
 CHECK(length(filename) BETWEEN 1 AND 120 AND filename ~ '^[A-Za-z0-9][A-Za-z0-9._ -]*$' AND position('..' in filename)=0)
);
CREATE TABLE public.project_attachment_quarantine (
 attachment_id uuid PRIMARY KEY REFERENCES public.project_attachments(attachment_id), content bytea NOT NULL,
 CHECK(octet_length(content) BETWEEN 1 AND 1048576)
);
CREATE TABLE public.project_attachment_scan_history (
 scan_id uuid PRIMARY KEY DEFAULT uuidv7(), attachment_id uuid NOT NULL REFERENCES public.project_attachments(attachment_id),
 scanned_sha256 text NOT NULL CHECK(scanned_sha256 ~ '^[0-9a-f]{64}$'),
 outcome text NOT NULL CHECK(outcome IN ('CLEAN','INFECTED','ERROR')),
 scanner_reference text NOT NULL CHECK(length(btrim(scanner_reference)) BETWEEN 1 AND 200),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE public.project_attachment_access_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), attachment_id uuid NOT NULL REFERENCES public.project_attachments(attachment_id),
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id), occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX ix_project_attachment_event ON public.project_attachments(event_id,occurred_at);
CREATE INDEX ix_project_attachment_scan ON public.project_attachment_scan_history(attachment_id,occurred_at DESC,scan_id DESC);
REVOKE ALL ON public.project_attachments,public.project_attachment_quarantine,public.project_attachment_scan_history,
 public.project_attachment_access_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_attachments,public.project_attachment_quarantine,public.project_attachment_scan_history,
 public.project_attachment_access_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_attachments_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_attachments
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_project_attachment_quarantine_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_attachment_quarantine
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_project_attachment_scans_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_attachment_scan_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_project_attachment_access_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_attachment_access_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_project_attachment_upload(p_actor uuid,p_event uuid,p_filename text,p_media text,p_content bytea)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; e public.project_communications%ROWTYPE; v_id uuid; v_hash text;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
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
 SELECT * INTO e FROM public.project_communications WHERE event_id=p_event AND organization_id=v_org AND author_user_id=p_actor;
 IF e.event_id IS NULL OR NOT public.epms_project_communication_visible(p_actor,p_event) OR NOT EXISTS(
  SELECT 1 FROM public.projects d WHERE d.project_id=e.project_id AND d.lifecycle_status_code NOT IN ('CANCELLED','COMPLETED')) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Attachment unavailable'; END IF;
 IF (SELECT count(*) FROM public.project_attachments WHERE event_id=p_event)>=10
 OR (SELECT coalesce(sum(content_size),0) FROM public.project_attachments WHERE project_id=e.project_id)
   +octet_length(p_content)>104857600 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Attachment quota exceeded'; END IF;
 v_hash:=encode(sha256(p_content),'hex');
 INSERT INTO public.project_attachments(organization_id,project_id,event_id,uploader_user_id,filename,media_type,content_sha256,content_size)
 VALUES(v_org,e.project_id,p_event,p_actor,p_filename,p_media,v_hash,octet_length(p_content)) RETURNING attachment_id INTO v_id;
 INSERT INTO public.project_attachment_quarantine VALUES(v_id,p_content);
 RETURN jsonb_build_object('attachmentId',v_id,'sha256',v_hash,'status','QUARANTINED')::text;
END $$;
-- Owner-only scan attestation boundary. Never exposed to epms_rbac_runtime. A real trusted scanner is required before release.
CREATE FUNCTION public.epms_project_attachment_record_scan(p_attachment uuid,p_hash text,p_outcome text,p_reference text)
RETURNS boolean LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_outcome IS NULL OR p_outcome NOT IN ('CLEAN','INFECTED','ERROR') OR p_reference IS NULL
 OR length(btrim(p_reference)) NOT BETWEEN 1 AND 200 OR NOT EXISTS(SELECT 1 FROM public.project_attachments a
 JOIN public.project_attachment_quarantine q USING(attachment_id) WHERE a.attachment_id=p_attachment
 AND a.content_sha256=p_hash AND encode(sha256(q.content),'hex')=p_hash) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid scan attestation'; END IF;
 INSERT INTO public.project_attachment_scan_history(attachment_id,scanned_sha256,outcome,scanner_reference)
 VALUES(p_attachment,p_hash,p_outcome,btrim(p_reference)); RETURN true;
END $$;
CREATE FUNCTION public.epms_project_attachment_list(p_actor uuid,p_event uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM public.epms_project_notification_actor(p_actor,false);
 IF NOT public.epms_project_communication_visible(p_actor,p_event) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Attachment unavailable'; END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x."attachmentId"),'[]'::jsonb) INTO v_result FROM
 (SELECT a.attachment_id AS "attachmentId",a.filename,a.media_type AS "mediaType",a.content_size AS "size",
 coalesce((SELECT s.outcome FROM public.project_attachment_scan_history s WHERE s.attachment_id=a.attachment_id
 ORDER BY s.occurred_at DESC,s.scan_id DESC LIMIT 1),'QUARANTINED') AS status
 FROM public.project_attachments a WHERE a.event_id=p_event) x;
 RETURN v_result::text;
END $$;
CREATE FUNCTION public.epms_project_attachment_download(p_actor uuid,p_attachment uuid) RETURNS bytea
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_content bytea;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM public.epms_project_notification_actor(p_actor,false);
 SELECT q.content INTO v_content FROM public.project_attachments a JOIN public.project_attachment_quarantine q USING(attachment_id)
 WHERE a.attachment_id=p_attachment AND public.epms_project_communication_visible(p_actor,a.event_id)
 AND a.content_sha256=encode(sha256(q.content),'hex') AND a.content_size=octet_length(q.content)
 AND NOT EXISTS(SELECT 1 FROM public.project_attachment_scan_history bad WHERE bad.attachment_id=a.attachment_id
  AND bad.outcome='INFECTED')
 AND EXISTS(SELECT 1 FROM public.project_attachment_scan_history s WHERE s.scan_id=(SELECT x.scan_id
  FROM public.project_attachment_scan_history x WHERE x.attachment_id=a.attachment_id ORDER BY x.occurred_at DESC,x.scan_id DESC LIMIT 1)
  AND s.outcome='CLEAN' AND s.scanned_sha256=a.content_sha256);
 IF v_content IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Attachment unavailable'; END IF;
 INSERT INTO public.project_attachment_access_history(attachment_id,actor_user_id) VALUES(p_attachment,p_actor);
 RETURN v_content;
END $$;
ALTER FUNCTION public.epms_project_attachment_upload(uuid,uuid,text,text,bytea) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_attachment_record_scan(uuid,text,text,text) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_attachment_list(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_attachment_download(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_attachment_upload(uuid,uuid,text,text,bytea),
 public.epms_project_attachment_record_scan(uuid,text,text,text),public.epms_project_attachment_list(uuid,uuid),
 public.epms_project_attachment_download(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_attachment_upload(uuid,uuid,text,text,bytea),
 public.epms_project_attachment_list(uuid,uuid),public.epms_project_attachment_download(uuid,uuid) TO epms_rbac_runtime;
