-- V123: content-only purge, never delete metadata or immutable audit history.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_attachment_hold_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),attachment_id uuid NOT NULL REFERENCES public.project_attachments(attachment_id),
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id),active boolean NOT NULL,
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX ix_project_attachment_hold ON public.project_attachment_hold_history(attachment_id,occurred_at DESC,event_id DESC);
CREATE TABLE public.project_attachment_purge_history (
 attachment_id uuid PRIMARY KEY REFERENCES public.project_attachments(attachment_id),
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id),reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 content_sha256 text NOT NULL,content_size integer NOT NULL,classification text NOT NULL CHECK(classification IN ('CLEAN','INFECTED')),
 eligible_at timestamptz NOT NULL,occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
REVOKE ALL ON public.project_attachment_hold_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.project_attachment_hold_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_attachment_hold_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_attachment_hold_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_attachment_purge_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.project_attachment_purge_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_attachment_purge_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_attachment_purge_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();

-- Allow content deletion only when an immutable purge authorization is present.
DROP TRIGGER trg_project_attachment_quarantine_immutable ON public.project_attachment_quarantine;
CREATE TRIGGER trg_project_attachment_quarantine_immutable BEFORE UPDATE OR TRUNCATE
 ON public.project_attachment_quarantine FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_project_attachment_delete_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.project_attachment_purge_history h
  WHERE h.attachment_id=OLD.attachment_id AND h.content_sha256=encode(sha256(OLD.content),'hex')
  AND h.content_size=octet_length(OLD.content)) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Purge authorization required'; END IF;
 RETURN OLD;
END $$;
ALTER FUNCTION public.epms_project_attachment_delete_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_attachment_delete_guard() FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;


CREATE TRIGGER trg_project_attachment_delete_guard BEFORE DELETE ON public.project_attachment_quarantine
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_attachment_delete_guard();
GRANT DELETE ON public.project_attachment_quarantine TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_project_attachment_retention_due(p_id uuid) RETURNS timestamptz
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT CASE WHEN public.epms_project_attachment_effective_status(a.attachment_id)='INFECTED'
  THEN (SELECT min(h.occurred_at) FROM public.project_attachment_scan_history h
   WHERE h.attachment_id=a.attachment_id AND h.outcome='INFECTED')+interval '720 hours'
  WHEN public.epms_project_attachment_effective_status(a.attachment_id)='CLEAN'
    AND d.lifecycle_status_code IN ('COMPLETED','CANCELLED')
  THEN coalesce(d.completed_at,d.cancelled_at)+interval '8760 hours' ELSE NULL END
 FROM public.project_attachments a JOIN public.projects d USING(project_id) WHERE a.attachment_id=p_id
$$;
ALTER FUNCTION public.epms_project_attachment_retention_due(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_attachment_retention_due(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;


CREATE FUNCTION public.epms_project_attachment_retention(p_actor uuid,p_id uuid,p_action text,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; a public.project_attachments%ROWTYPE; v_hold boolean; v_due timestamptz; v_status text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,true);
 SELECT * INTO a FROM public.project_attachments WHERE attachment_id=p_id AND organization_id=v_org;
 IF a.attachment_id IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Attachment unavailable'; END IF;
 IF p_action IS NULL OR p_action NOT IN ('READ','HOLD','RELEASE','PURGE')
 OR (p_action<>'READ' AND (p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500))
 OR (p_action='READ' AND p_reason IS NOT NULL) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid retention command'; END IF;
 SELECT h.active INTO v_hold FROM public.project_attachment_hold_history h WHERE h.attachment_id=p_id
 ORDER BY h.occurred_at DESC,h.event_id DESC LIMIT 1;
 v_hold:=coalesce(v_hold,false);
 v_due:=public.epms_project_attachment_retention_due(p_id);
 v_status:=public.epms_project_attachment_effective_status(p_id);
 IF p_action='READ' THEN
  RETURN jsonb_build_object('attachmentId',p_id,'held',v_hold,'eligibleAt',v_due,'status',v_status)::text; END IF;
 IF EXISTS(SELECT 1 FROM public.project_attachment_purge_history WHERE attachment_id=p_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Attachment already purged'; END IF;
 IF p_action IN ('HOLD','RELEASE') THEN
  IF v_hold=(p_action='HOLD') THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Hold state unchanged'; END IF;
  INSERT INTO public.project_attachment_hold_history(attachment_id,actor_user_id,active,reason)
   VALUES(p_id,p_actor,p_action='HOLD',btrim(p_reason));
 ELSE
  IF v_hold OR v_due IS NULL OR v_due>clock_timestamp() OR NOT EXISTS(
   SELECT 1 FROM public.project_attachment_quarantine q WHERE q.attachment_id=p_id
   AND encode(sha256(q.content),'hex')=a.content_sha256 AND octet_length(q.content)=a.content_size) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Purge unavailable'; END IF;
  IF EXISTS(SELECT 1 FROM public.project_attachment_scan_leases WHERE attachment_id=p_id AND expires_at>clock_timestamp()) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Active scan lease'; END IF;
  INSERT INTO public.project_attachment_purge_history(attachment_id,actor_user_id,reason,content_sha256,content_size,classification,eligible_at)
   VALUES(p_id,p_actor,btrim(p_reason),a.content_sha256,a.content_size,v_status,v_due);
  DELETE FROM public.project_attachment_quarantine WHERE attachment_id=p_id;
  IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Missing purge content'; END IF;
  DELETE FROM public.project_attachment_scan_leases WHERE attachment_id=p_id;
 END IF;
 RETURN jsonb_build_object('attachmentId',p_id,'operation',p_action)::text;
END $$;
ALTER FUNCTION public.epms_project_attachment_retention(uuid,uuid,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_attachment_retention(uuid,uuid,text,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_attachment_retention(uuid,uuid,text,text) TO epms_rbac_runtime;
CREATE OR REPLACE FUNCTION public.epms_project_attachment_effective_status(p_attachment uuid) RETURNS text
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT CASE
  WHEN EXISTS(SELECT 1 FROM public.project_attachment_purge_history h WHERE h.attachment_id=a.attachment_id) THEN 'PURGED'
  WHEN EXISTS(SELECT 1 FROM public.project_attachment_scan_history bad
    WHERE bad.attachment_id=a.attachment_id AND bad.outcome='INFECTED') THEN 'INFECTED'
  WHEN q.attachment_id IS NULL OR a.content_size<>octet_length(q.content) THEN 'ERROR'
  WHEN latest.outcome='CLEAN' AND (latest.scanned_sha256<>a.content_sha256
    OR encode(sha256(q.content),'hex')<>a.content_sha256) THEN 'ERROR'
  ELSE coalesce(latest.outcome,'QUARANTINED') END
 FROM public.project_attachments a LEFT JOIN public.project_attachment_quarantine q USING(attachment_id)
 LEFT JOIN LATERAL (SELECT s.outcome,s.scanned_sha256 FROM public.project_attachment_scan_history s
  WHERE s.attachment_id=a.attachment_id ORDER BY s.occurred_at DESC,s.scan_id DESC LIMIT 1) latest ON true
 WHERE a.attachment_id=p_attachment
$$;
CREATE OR REPLACE FUNCTION public.epms_project_attachment_upload(p_actor uuid,p_event uuid,p_filename text,p_media text,p_content bytea)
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
 IF (SELECT count(*) FROM public.project_attachments a JOIN public.project_attachment_quarantine q USING(attachment_id) WHERE a.event_id=p_event)>=10
 OR (SELECT coalesce(sum(a.content_size),0) FROM public.project_attachments a JOIN public.project_attachment_quarantine q USING(attachment_id) WHERE a.project_id=e.project_id)
   +octet_length(p_content)>104857600 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Attachment quota exceeded'; END IF;
 v_hash:=encode(sha256(p_content),'hex');
 INSERT INTO public.project_attachments(organization_id,project_id,event_id,uploader_user_id,filename,media_type,content_sha256,content_size)
 VALUES(v_org,e.project_id,p_event,p_actor,p_filename,p_media,v_hash,octet_length(p_content)) RETURNING attachment_id INTO v_id;
 INSERT INTO public.project_attachment_quarantine VALUES(v_id,p_content);
 RETURN jsonb_build_object('attachmentId',v_id,'sha256',v_hash,'status','QUARANTINED')::text;
END $$;
