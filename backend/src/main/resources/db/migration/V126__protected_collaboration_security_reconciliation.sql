-- V126: reconcile the dedicated scanner boundary after all coordinated changes.
SELECT pg_advisory_xact_lock(1832,12);
CREATE FUNCTION public.epms_project_scanner_boundary_valid() RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='epms_attachment_scanner' AND rolcanlogin
  AND NOT (rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls OR rolinherit))
 AND NOT EXISTS(SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.member
  WHERE r.rolname='epms_attachment_scanner')
 AND NOT has_schema_privilege('epms_attachment_scanner','public','CREATE')
 AND NOT EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public' AND c.relkind IN ('r','p','v','m','f')
  AND (has_table_privilege('epms_attachment_scanner',c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
   OR has_any_column_privilege('epms_attachment_scanner',c.oid,'SELECT,INSERT,UPDATE,REFERENCES')))
 AND has_function_privilege('epms_attachment_scanner','public.epms_project_scanner_claim()','EXECUTE')
 AND has_function_privilege('epms_attachment_scanner','public.epms_project_scanner_finish(uuid,uuid,text,text)','EXECUTE')
 AND NOT EXISTS(SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.prosecdef AND p.proname NOT IN ('epms_project_scanner_claim','epms_project_scanner_finish')
  AND has_function_privilege('epms_attachment_scanner',p.oid,'EXECUTE'))
 AND NOT has_function_privilege('epms_rbac_runtime','public.epms_project_scanner_claim()','EXECUTE')
 AND NOT has_function_privilege('epms_rbac_runtime','public.epms_project_scanner_finish(uuid,uuid,text,text)','EXECUTE')
$$;
ALTER FUNCTION public.epms_project_scanner_boundary_valid() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_scanner_boundary_valid() FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;


-- The migration operator may verify the boundary without exposing protected content.
GRANT EXECUTE ON FUNCTION public.epms_project_scanner_boundary_valid() TO epms_rbac_function_owner;
DO $$
BEGIN
 IF NOT public.epms_project_scanner_boundary_valid() THEN
  RAISE EXCEPTION 'Attachment scanner boundary is not restricted';
 END IF;
END $$;
CREATE OR REPLACE FUNCTION public.epms_project_scanner_claim()
RETURNS TABLE(attachment_id uuid,token uuid,content bytea,sha256 text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET lock_timeout='5s' AS $$
DECLARE v_id uuid; v_token uuid:=uuidv7();
BEGIN
 IF session_user<>'epms_attachment_scanner' OR NOT public.epms_project_scanner_boundary_valid() THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Scanner identity required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT a.attachment_id INTO v_id FROM public.project_attachments a
 JOIN public.project_attachment_quarantine q ON q.attachment_id=a.attachment_id
 LEFT JOIN public.project_attachment_scan_leases l ON l.attachment_id=a.attachment_id
 LEFT JOIN LATERAL (SELECT h.occurred_at FROM public.project_attachment_scan_history h
  WHERE h.attachment_id=a.attachment_id ORDER BY h.occurred_at DESC,h.scan_id DESC LIMIT 1) last ON true
 WHERE public.epms_project_attachment_effective_status(a.attachment_id) IN ('QUARANTINED','ERROR')
 AND (l.expires_at IS NULL OR l.expires_at<=clock_timestamp())
 AND (last.occurred_at IS NULL OR last.occurred_at<=clock_timestamp()-interval '1 minute')
 AND a.content_size=octet_length(q.content) AND a.content_sha256=encode(pg_catalog.sha256(q.content),'hex')
 ORDER BY a.occurred_at,a.attachment_id LIMIT 1;
 IF v_id IS NULL THEN RETURN; END IF;
 INSERT INTO public.project_attachment_scan_leases AS l(attachment_id,token,expires_at)
 VALUES(v_id,v_token,clock_timestamp()+interval '2 minutes')
 ON CONFLICT ON CONSTRAINT project_attachment_scan_leases_pkey
 DO UPDATE SET token=EXCLUDED.token,expires_at=EXCLUDED.expires_at;
 RETURN QUERY SELECT a.attachment_id,v_token,q.content,a.content_sha256
 FROM public.project_attachments a JOIN public.project_attachment_quarantine q ON q.attachment_id=a.attachment_id
 WHERE a.attachment_id=v_id;
END $$;
CREATE OR REPLACE FUNCTION public.epms_project_scanner_finish(p_id uuid,p_token uuid,p_hash text,p_outcome text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET lock_timeout='5s' AS $$
BEGIN
 IF session_user<>'epms_attachment_scanner' OR NOT public.epms_project_scanner_boundary_valid() THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Scanner identity required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 IF NOT EXISTS(SELECT 1 FROM public.project_attachment_scan_leases l
  WHERE l.attachment_id=p_id AND l.token=p_token AND l.expires_at>clock_timestamp())
  OR coalesce(public.epms_project_attachment_effective_status(p_id),'MISSING') NOT IN ('QUARANTINED','ERROR') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Scan lease unavailable'; END IF;
 PERFORM public.epms_project_attachment_record_scan(p_id,p_hash,p_outcome,'ClamAV lease '||p_token::text);
 DELETE FROM public.project_attachment_scan_leases WHERE attachment_id=p_id;
 RETURN true;
END $$;
