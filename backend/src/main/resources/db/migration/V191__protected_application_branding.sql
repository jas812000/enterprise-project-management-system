-- Organization application name uses the existing protected branding workspace.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.organization_branding
 ADD COLUMN application_name text NOT NULL DEFAULT 'Enterprise Project Management System'
 CHECK(length(application_name) BETWEEN 1 AND 100 AND application_name !~ '[[:cntrl:]]'
       AND application_name ~ '[^[:space:]]'),
 ADD COLUMN application_name_version bigint NOT NULL DEFAULT 0 CHECK(application_name_version>=0);
ALTER TABLE public.organization_branding_history
 DROP CONSTRAINT organization_branding_history_operation_check,
 ADD CONSTRAINT organization_branding_history_operation_check
 CHECK(operation IN ('UPLOAD','REMOVE','DENIED','CLEAN','ERROR','INFECTED','CANCELLED','APPLICATION_NAME')),
 ADD COLUMN old_application_name text,
 ADD COLUMN new_application_name text;

CREATE OR REPLACE FUNCTION public.epms_organization_branding(p_actor uuid,p_action text,p_content bytea) RETURNS text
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
  'applicationName',coalesce(v_brand.application_name,'Enterprise Project Management System'),
  'applicationNameVersion',coalesce(v_brand.application_name_version,0),
  'organizationName',(SELECT name FROM public.organizations WHERE organization_id=v_org),
  'canManageLogo',v_edit,'status',CASE WHEN v_edit THEN coalesce(v_brand.status,'NONE')
   WHEN v_brand.published_id IS NOT NULL THEN 'CLEAN' ELSE 'NONE' END)::text;
END $$;

-- Reuse the existing branding permission decision; no new business privileges.
CREATE FUNCTION public.epms_organization_application_name(p_actor uuid,p_version bigint,p_name text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET lock_timeout='5s' AS $$
DECLARE v_org uuid; v_access jsonb; v_name text; v_old text; v_version bigint;
BEGIN
 IF current_setting('transaction_isolation')<>'read committed' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 v_access:=public.epms_organization_branding(p_actor,'READ',NULL)::jsonb;
 IF v_access IS NULL THEN RETURN NULL; END IF;
 SELECT organization_id INTO STRICT v_org FROM public.users WHERE user_id=p_actor;
 IF NOT (v_access->>'canManageLogo')::boolean THEN
  INSERT INTO public.organization_branding_history(organization_id,actor_user_id,operation)
   VALUES(v_org,p_actor,'DENIED');
  RETURN NULL;
 END IF;
 v_name:=btrim(p_name);
 IF p_version IS NULL OR p_version<0 OR v_name IS NULL OR length(v_name) NOT BETWEEN 1 AND 100
  OR v_name ~ '[[:cntrl:]]' OR v_name !~ '[^[:space:]]' THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid application name'; END IF;
 v_old:=v_access->>'applicationName';
 v_version:=(v_access->>'applicationNameVersion')::bigint;
 IF p_version<>v_version THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale application name version'; END IF;
 IF v_name IS DISTINCT FROM v_old THEN
  INSERT INTO public.organization_branding(organization_id,application_name,application_name_version)
   VALUES(v_org,v_name,1)
   ON CONFLICT(organization_id) DO UPDATE SET application_name=EXCLUDED.application_name,
    application_name_version=public.organization_branding.application_name_version+1;
  INSERT INTO public.organization_branding_history(organization_id,actor_user_id,operation,
   old_application_name,new_application_name) VALUES(v_org,p_actor,'APPLICATION_NAME',v_old,v_name);
 END IF;
 RETURN public.epms_organization_branding(p_actor,'READ',NULL);
END $$;
ALTER FUNCTION public.epms_organization_application_name(uuid,bigint,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_application_name(uuid,bigint,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_organization_application_name(uuid,bigint,text) TO epms_rbac_runtime;
