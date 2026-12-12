-- Account appearance and organization branding. Existing scanner lease API is retained.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.user_appearance_preferences (
 user_id uuid PRIMARY KEY REFERENCES public.users(user_id),
 theme text NOT NULL CHECK(theme IN ('SYSTEM','LIGHT','DARK')),
 density text NOT NULL CHECK(density IN ('COMFORTABLE','COMPACT')),
 sidebar text NOT NULL CHECK(sidebar IN ('EXPANDED','COLLAPSED')),
 version bigint NOT NULL CHECK(version>0),
 updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE public.organization_branding (
 organization_id uuid PRIMARY KEY REFERENCES public.organizations(organization_id),
 published_id uuid UNIQUE, published_content bytea,
 candidate_id uuid UNIQUE, candidate_content bytea, candidate_hash text,
 submitted_by uuid REFERENCES public.users(user_id),
 status text NOT NULL DEFAULT 'NONE' CHECK(status IN ('NONE','QUARANTINED','ERROR','INFECTED','CLEAN','CANCELLED')),
 lease_token uuid UNIQUE, lease_expires_at timestamptz, last_attempt_at timestamptz,
 CHECK ((published_id IS NULL)=(published_content IS NULL)),
 CHECK (published_content IS NULL OR octet_length(published_content) BETWEEN 1 AND 1048576),
 CHECK ((candidate_id IS NULL)=(candidate_content IS NULL)),
 CHECK ((candidate_id IS NULL)=(candidate_hash IS NULL)),
 CHECK ((candidate_id IS NULL)=(submitted_by IS NULL)),
 CHECK ((candidate_id IS NOT NULL)=(status IN ('QUARANTINED','ERROR'))),
 CHECK (candidate_content IS NULL OR octet_length(candidate_content) BETWEEN 1 AND 1048576),
 CHECK ((lease_token IS NULL)=(lease_expires_at IS NULL)),
 CHECK (lease_token IS NULL OR candidate_id IS NOT NULL)
);
CREATE TABLE public.organization_branding_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL REFERENCES public.organizations(organization_id),
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id),
 operation text NOT NULL CHECK(operation IN ('UPLOAD','REMOVE','DENIED','CLEAN','ERROR','INFECTED','CANCELLED')),
 logo_id uuid, content_sha256 text,
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
REVOKE ALL ON public.user_appearance_preferences,public.organization_branding,public.organization_branding_history
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT SELECT,INSERT,UPDATE ON public.user_appearance_preferences,public.organization_branding TO epms_rbac_function_owner;
GRANT SELECT,INSERT ON public.organization_branding_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_organization_branding_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.organization_branding_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();

CREATE FUNCTION public.epms_appearance_preferences(p_actor uuid,p_update boolean,p_version bigint,
 p_theme text,p_density text,p_sidebar text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET lock_timeout='5s' AS $$
DECLARE v_pref public.user_appearance_preferences%ROWTYPE;
BEGIN
 IF current_setting('transaction_isolation')<>'read committed' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 IF NOT EXISTS(SELECT 1 FROM public.users u JOIN public.account_types t USING(account_type_id)
  WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND t.code='HUMAN' AND t.is_active) THEN RETURN NULL; END IF;
 IF p_update IS NULL OR (NOT p_update AND (p_version IS NOT NULL OR p_theme IS NOT NULL
  OR p_density IS NOT NULL OR p_sidebar IS NOT NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid appearance request'; END IF;
 SELECT * INTO v_pref FROM public.user_appearance_preferences WHERE user_id=p_actor;
 IF p_update THEN
  IF p_version IS NULL OR p_version<0 OR p_theme IS NULL OR p_theme NOT IN ('SYSTEM','LIGHT','DARK')
   OR p_density IS NULL OR p_density NOT IN ('COMFORTABLE','COMPACT')
   OR p_sidebar IS NULL OR p_sidebar NOT IN ('EXPANDED','COLLAPSED') THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid appearance preferences'; END IF;
  IF p_version<>coalesce(v_pref.version,0) THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale appearance version'; END IF;
  INSERT INTO public.user_appearance_preferences AS pref(user_id,theme,density,sidebar,version)
  VALUES(p_actor,p_theme,p_density,p_sidebar,1)
  ON CONFLICT(user_id) DO UPDATE SET theme=EXCLUDED.theme,density=EXCLUDED.density,
   sidebar=EXCLUDED.sidebar,version=pref.version+1,updated_at=clock_timestamp()
  RETURNING * INTO v_pref;
 END IF;
 RETURN jsonb_build_object('theme',coalesce(v_pref.theme,'SYSTEM'),'density',coalesce(v_pref.density,'COMFORTABLE'),
  'sidebar',coalesce(v_pref.sidebar,'EXPANDED'),'version',coalesce(v_pref.version,0))::text;
END $$;

CREATE FUNCTION public.epms_organization_branding(p_actor uuid,p_action text,p_content bytea) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET lock_timeout='5s' AS $$
DECLARE v_org uuid; v_edit boolean; v_brand public.organization_branding%ROWTYPE; v_id uuid; v_hash text;
BEGIN
 IF current_setting('transaction_isolation')<>'read committed' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT u.organization_id INTO v_org FROM public.users u JOIN public.account_types t USING(account_type_id)
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND t.code='HUMAN' AND t.is_active;
 IF v_org IS NULL THEN RETURN NULL; END IF;
 IF p_action IS NULL OR p_action NOT IN ('READ','UPLOAD','REMOVE') OR (p_action<>'UPLOAD' AND p_content IS NOT NULL) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid branding request'; END IF;
 v_edit:=(public.epms_project_role_allowed(p_actor,v_org,'SYSTEM_ADMIN','SECURITY_CONFIG_MANAGE')
  OR EXISTS(SELECT 1 FROM public.users u JOIN public.account_types t USING(account_type_id)
  JOIN public.security_user_roles a ON a.user_id=u.user_id
  JOIN public.security_roles r USING(role_id)
  WHERE u.user_id=p_actor AND u.organization_id=v_org
  AND u.is_active AND NOT u.is_archived AND t.code='HUMAN' AND t.is_active
  AND r.code='ORG_ADMIN' AND r.is_active AND a.revoked_at IS NULL
  AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())));
 IF p_action<>'READ' AND NOT v_edit THEN
  INSERT INTO public.organization_branding_history(organization_id,actor_user_id,operation) VALUES(v_org,p_actor,'DENIED');
  RETURN NULL;
 END IF;
 IF p_action='UPLOAD' THEN
  IF p_content IS NULL OR octet_length(p_content) NOT BETWEEN 33 AND 1048576
   OR substring(p_content FROM 1 FOR 8)<>decode('89504e470d0a1a0a','hex') THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid PNG'; END IF;
  SELECT * INTO v_brand FROM public.organization_branding WHERE organization_id=v_org;
  IF v_brand.candidate_id IS NOT NULL THEN
   INSERT INTO public.organization_branding_history(organization_id,actor_user_id,operation,logo_id,content_sha256)
   VALUES(v_org,p_actor,'CANCELLED',v_brand.candidate_id,v_brand.candidate_hash);
  END IF;
  v_id:=uuidv7(); v_hash:=encode(pg_catalog.sha256(p_content),'hex');
  INSERT INTO public.organization_branding(organization_id,candidate_id,candidate_content,candidate_hash,submitted_by,status)
  VALUES(v_org,v_id,p_content,v_hash,p_actor,'QUARANTINED')
  ON CONFLICT(organization_id) DO UPDATE SET candidate_id=EXCLUDED.candidate_id,
   candidate_content=EXCLUDED.candidate_content,candidate_hash=EXCLUDED.candidate_hash,submitted_by=EXCLUDED.submitted_by,
   status='QUARANTINED',lease_token=NULL,lease_expires_at=NULL,last_attempt_at=NULL;
  INSERT INTO public.organization_branding_history(organization_id,actor_user_id,operation,logo_id,content_sha256)
  VALUES(v_org,p_actor,'UPLOAD',v_id,v_hash);
 ELSIF p_action='REMOVE' THEN
  SELECT * INTO v_brand FROM public.organization_branding WHERE organization_id=v_org;
  IF v_brand.candidate_id IS NOT NULL THEN
   INSERT INTO public.organization_branding_history(organization_id,actor_user_id,operation,logo_id,content_sha256)
   VALUES(v_org,p_actor,'CANCELLED',v_brand.candidate_id,v_brand.candidate_hash);
  END IF;
  IF v_brand.candidate_id IS NOT NULL OR v_brand.published_id IS NOT NULL THEN
   INSERT INTO public.organization_branding_history(organization_id,actor_user_id,operation,logo_id,content_sha256)
   VALUES(v_org,p_actor,'REMOVE',coalesce(v_brand.published_id,v_brand.candidate_id),
    CASE WHEN v_brand.published_content IS NOT NULL THEN encode(pg_catalog.sha256(v_brand.published_content),'hex')
     ELSE v_brand.candidate_hash END);
  END IF;
  UPDATE public.organization_branding SET published_id=NULL,published_content=NULL,candidate_id=NULL,
   candidate_content=NULL,candidate_hash=NULL,submitted_by=NULL,status='NONE',lease_token=NULL,lease_expires_at=NULL,
   last_attempt_at=NULL WHERE organization_id=v_org;
 END IF;
 SELECT * INTO v_brand FROM public.organization_branding WHERE organization_id=v_org;
 RETURN jsonb_build_object('hasLogo',v_brand.published_id IS NOT NULL,'logoId',v_brand.published_id,
  'canManageLogo',v_edit,'status',CASE WHEN v_edit THEN coalesce(v_brand.status,'NONE')
   WHEN v_brand.published_id IS NOT NULL THEN 'CLEAN' ELSE 'NONE' END)::text;
END $$;

CREATE FUNCTION public.epms_organization_logo(p_actor uuid) RETURNS bytea
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_content bytea;
BEGIN
 SELECT u.organization_id INTO v_org FROM public.users u JOIN public.account_types t USING(account_type_id)
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND t.code='HUMAN' AND t.is_active;
 IF v_org IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Logo access denied'; END IF;
 SELECT published_content INTO v_content FROM public.organization_branding WHERE organization_id=v_org;
 RETURN v_content;
END $$;

ALTER FUNCTION public.epms_appearance_preferences(uuid,boolean,bigint,text,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_appearance_preferences(uuid,boolean,bigint,text,text,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_appearance_preferences(uuid,boolean,bigint,text,text,text) TO epms_rbac_runtime;

ALTER FUNCTION public.epms_organization_branding(uuid,text,bytea) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_branding(uuid,text,bytea) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_organization_branding(uuid,text,bytea) TO epms_rbac_runtime;

ALTER FUNCTION public.epms_organization_logo(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_logo(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_organization_logo(uuid) TO epms_rbac_runtime;

CREATE OR REPLACE FUNCTION public.epms_project_scanner_claim()
RETURNS TABLE(attachment_id uuid,token uuid,content bytea,sha256 text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET lock_timeout='5s' AS $$
DECLARE v_id uuid; v_token uuid:=uuidv7();
BEGIN
 IF session_user<>'epms_attachment_scanner' OR NOT public.epms_project_scanner_boundary_valid() THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Scanner identity required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 -- A single pending organization image shares the existing scanner lease protocol.
 SELECT b.candidate_id INTO v_id FROM public.organization_branding b
 WHERE b.status IN ('QUARANTINED','ERROR') AND (b.lease_expires_at IS NULL OR b.lease_expires_at<=clock_timestamp())
  AND (b.last_attempt_at IS NULL OR b.last_attempt_at<=clock_timestamp()-interval '1 minute')
  AND b.candidate_hash=encode(pg_catalog.sha256(b.candidate_content),'hex')
 ORDER BY b.organization_id LIMIT 1;
 IF v_id IS NOT NULL THEN
  UPDATE public.organization_branding SET lease_token=v_token,lease_expires_at=clock_timestamp()+interval '2 minutes'
   WHERE candidate_id=v_id;
  RETURN QUERY SELECT b.candidate_id,v_token,b.candidate_content,b.candidate_hash
   FROM public.organization_branding b WHERE b.candidate_id=v_id;
  RETURN;
 END IF;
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
DECLARE v_brand public.organization_branding%ROWTYPE; v_outcome text;
BEGIN
 IF session_user<>'epms_attachment_scanner' OR NOT public.epms_project_scanner_boundary_valid() THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Scanner identity required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT * INTO v_brand FROM public.organization_branding WHERE candidate_id=p_id;
 IF FOUND THEN
  IF v_brand.lease_token IS DISTINCT FROM p_token OR p_token IS NULL
   OR v_brand.lease_expires_at IS NULL OR v_brand.lease_expires_at<=clock_timestamp()
   OR p_hash IS DISTINCT FROM v_brand.candidate_hash
   OR p_hash IS DISTINCT FROM encode(pg_catalog.sha256(v_brand.candidate_content),'hex')
   OR p_outcome IS NULL OR p_outcome NOT IN ('CLEAN','INFECTED','ERROR') THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Scan lease unavailable'; END IF;
  v_outcome:=p_outcome;
  IF p_outcome='CLEAN' AND (NOT (public.epms_project_role_allowed(v_brand.submitted_by,v_brand.organization_id,
   'SYSTEM_ADMIN','SECURITY_CONFIG_MANAGE') OR EXISTS(SELECT 1 FROM public.users u JOIN public.account_types t USING(account_type_id)
  JOIN public.security_user_roles a ON a.user_id=u.user_id
  JOIN public.security_roles r USING(role_id)
  WHERE u.user_id=v_brand.submitted_by AND u.organization_id=v_brand.organization_id
  AND u.is_active AND NOT u.is_archived AND t.code='HUMAN' AND t.is_active
  AND r.code='ORG_ADMIN' AND r.is_active AND a.revoked_at IS NULL
  AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()))) OR NOT EXISTS(SELECT 1 FROM public.users u
    JOIN public.account_types t USING(account_type_id) WHERE u.user_id=v_brand.submitted_by AND t.is_active))
  THEN v_outcome:='CANCELLED'; END IF;
  INSERT INTO public.organization_branding_history(organization_id,actor_user_id,operation,logo_id,content_sha256)
  VALUES(v_brand.organization_id,v_brand.submitted_by,v_outcome,p_id,p_hash);
  UPDATE public.organization_branding SET
   published_id=CASE WHEN v_outcome='CLEAN' THEN candidate_id ELSE published_id END,
   published_content=CASE WHEN v_outcome='CLEAN' THEN candidate_content ELSE published_content END,
   candidate_id=CASE WHEN v_outcome='ERROR' THEN candidate_id ELSE NULL END,
   candidate_content=CASE WHEN v_outcome='ERROR' THEN candidate_content ELSE NULL END,
   candidate_hash=CASE WHEN v_outcome='ERROR' THEN candidate_hash ELSE NULL END,
   submitted_by=CASE WHEN v_outcome='ERROR' THEN submitted_by ELSE NULL END,
   status=v_outcome,lease_token=NULL,lease_expires_at=NULL,last_attempt_at=clock_timestamp()
  WHERE organization_id=v_brand.organization_id;
  RETURN true;
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.project_attachment_scan_leases l
  WHERE l.attachment_id=p_id AND l.token=p_token AND l.expires_at>clock_timestamp())
  OR coalesce(public.epms_project_attachment_effective_status(p_id),'MISSING') NOT IN ('QUARANTINED','ERROR') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Scan lease unavailable'; END IF;
 PERFORM public.epms_project_attachment_record_scan(p_id,p_hash,p_outcome,'ClamAV lease '||p_token::text);
 DELETE FROM public.project_attachment_scan_leases WHERE attachment_id=p_id;
 RETURN true;
END $$;

DO $$ BEGIN
 IF NOT public.epms_project_scanner_boundary_valid() THEN
  RAISE EXCEPTION 'Attachment scanner boundary is not restricted'; END IF;
END $$;

-- Field-level profile authorization supersedes the V142 function, not its history.
CREATE OR REPLACE FUNCTION public.epms_organization_profile(p_actor uuid,p_update boolean,p_version bigint,
 p_name text,p_description text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org public.organizations%ROWTYPE; v_id uuid; v_edit boolean; v_terminology boolean;
 v_calendar boolean; v_calendar_edit boolean; v_old jsonb; v_description_edit boolean;
BEGIN
 IF p_update IS NULL OR (NOT p_update AND (p_version IS NOT NULL OR p_name IS NOT NULL OR p_description IS NOT NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Organization request'; END IF;
 IF current_setting('transaction_isolation')<>'read committed' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT u.organization_id INTO v_id FROM public.users u JOIN public.account_types t USING(account_type_id)
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND t.code='HUMAN' AND t.is_active;
 IF v_id IS NULL THEN RETURN NULL; END IF;
 v_edit:=public.epms_project_role_allowed(p_actor,v_id,'SYSTEM_ADMIN','SECURITY_CONFIG_MANAGE');
 v_description_edit:=EXISTS(SELECT 1 FROM public.users u JOIN public.account_types t USING(account_type_id)
  JOIN public.security_user_roles a ON a.user_id=u.user_id
  JOIN public.security_roles r USING(role_id)
  WHERE u.user_id=p_actor AND u.organization_id=v_id
  AND u.is_active AND NOT u.is_archived AND t.code='HUMAN' AND t.is_active
  AND r.code='ORG_ADMIN' AND r.is_active AND a.revoked_at IS NULL
  AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()));
 v_terminology:=public.epms_project_role_allowed(p_actor,v_id,'ORG_ADMIN','PROJECT_SECTION_TERMINOLOGY_MANAGE');
 v_calendar:=EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
 WHERE a.user_id=p_actor AND r.is_active AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()));
 v_calendar_edit:=public.epms_project_role_allowed(p_actor,v_id,'ORG_ADMIN','PROJECT_READ');
 IF p_update AND NOT (v_edit OR v_description_edit) THEN
  INSERT INTO public.organization_profile_history(organization_id,actor_user_id,operation)
  VALUES(v_id,p_actor,'DENIED'); RETURN NULL;
 END IF;
 IF p_update THEN
  IF p_version IS NULL OR p_version<0 OR p_name IS NULL OR length(btrim(p_name)) NOT BETWEEN 1 AND 200
   OR p_name !~ '[^[:space:]]' THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Organization profile'; END IF;
  SELECT * INTO STRICT v_org FROM public.organizations WHERE organization_id=v_id FOR UPDATE;
  IF v_org.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Organization version'; END IF;
  IF (NOT v_edit AND v_org.name IS DISTINCT FROM btrim(p_name))
   OR (NOT v_description_edit AND v_org.description IS DISTINCT FROM p_description) THEN
   INSERT INTO public.organization_profile_history(organization_id,actor_user_id,operation)
   VALUES(v_id,p_actor,'DENIED'); RETURN NULL;
  END IF;
  IF v_org.name IS DISTINCT FROM btrim(p_name) OR v_org.description IS DISTINCT FROM p_description THEN
   v_old:=jsonb_build_object('name',v_org.name,'description',v_org.description,'version',v_org.version);
   UPDATE public.organizations SET name=btrim(p_name),description=p_description,updated_by_user_id=p_actor,
    updated_at=clock_timestamp(),version=version+1 WHERE organization_id=v_id RETURNING * INTO v_org;
   INSERT INTO public.organization_profile_history(organization_id,actor_user_id,operation,old_snapshot,new_snapshot)
   VALUES(v_id,p_actor,'UPDATE',v_old,jsonb_build_object('name',v_org.name,'description',v_org.description,'version',v_org.version));
  END IF;
 ELSE
  SELECT * INTO STRICT v_org FROM public.organizations WHERE organization_id=v_id;
 END IF;
 RETURN jsonb_build_object('organizationId',v_org.organization_id,'name',v_org.name,'description',v_org.description,
 'active',v_org.is_active,'createdAt',v_org.created_at,'updatedAt',v_org.updated_at,'version',v_org.version,
 'canEditProfile',(v_edit OR v_description_edit),'canEditName',v_edit,
 'canEditDescription',v_description_edit,'canManageTerminology',v_terminology,'canReadCalendar',v_calendar,
 'canEditCalendar',v_calendar_edit)::text;
END $$;
