-- C25a: atomic HUMAN MEMBER provisioning using the restricted RBAC runtime.
-- Password screening and encoding occur in the trusted Java service.
GRANT SELECT ON public.organizations TO epms_rbac_function_owner;
GRANT INSERT (organization_id,account_type_id,first_name,last_name,email,
 created_by_user_id,updated_by_user_id) ON public.users TO epms_rbac_function_owner;
GRANT INSERT (user_id,password_hash,password_algorithm_code,must_change_password)
 ON public.user_credentials TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_user_provisioning_authority(p_actor uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT u.organization_id INTO v_org FROM public.users u
 JOIN public.organizations o ON o.organization_id=u.organization_id AND o.is_active
 JOIN public.account_types t ON t.account_type_id=u.account_type_id AND t.code='HUMAN' AND t.is_active
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived
 AND EXISTS (
  SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
  JOIN public.security_role_permissions rp USING(role_id)
  JOIN public.security_permissions p USING(permission_id)
  WHERE a.user_id=u.user_id AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
   AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()) AND r.is_active AND p.is_active
   AND r.code IN ('SYSTEM_ADMIN','ORG_ADMIN')
   AND p.code IN ('USER_MANAGE','OPERATIONAL_ROLE_ASSIGN')
  GROUP BY r.role_id HAVING count(DISTINCT p.code)=2);
 IF v_org IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='User provisioning denied';
 END IF;
 RETURN v_org;
END $$;

CREATE FUNCTION public.epms_user_provision_member(p_actor uuid,p_first text,p_last text,
 p_email text,p_hash text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_type uuid; v_user uuid;
BEGIN
 v_org:=public.epms_user_provisioning_authority(p_actor);
 IF p_first IS NULL OR length(btrim(p_first)) NOT BETWEEN 1 AND 100
 OR p_last IS NULL OR length(btrim(p_last)) NOT BETWEEN 1 AND 100
 OR p_email IS NULL OR length(p_email) NOT BETWEEN 3 AND 320
 OR p_email !~ '^[^[:space:]@]+@[^[:space:]@]+$'
 OR p_hash IS NULL OR length(p_hash) NOT BETWEEN 50 AND 500 OR p_hash NOT LIKE '$argon2id$%'
 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
 THEN RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Invalid provisioning request'; END IF;
 SELECT account_type_id INTO v_type FROM public.account_types WHERE code='HUMAN' AND is_active;
 IF v_type IS NULL THEN RAISE EXCEPTION 'HUMAN account type unavailable'; END IF;
 INSERT INTO public.users(organization_id,account_type_id,first_name,last_name,email,
 created_by_user_id,updated_by_user_id)
 VALUES(v_org,v_type,btrim(p_first),btrim(p_last),lower(p_email),p_actor,p_actor)
 RETURNING user_id INTO v_user;
 INSERT INTO public.user_credentials(user_id,password_hash,password_algorithm_code,must_change_password)
 VALUES(v_user,p_hash,'ARGON2ID',true);
 PERFORM public.epms_rbac_assign_role(p_actor,v_user,'MEMBER',btrim(p_reason));
 RETURN v_user;
END $$;
REVOKE ALL ON FUNCTION public.epms_user_provisioning_authority(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.epms_user_provision_member(uuid,text,text,text,text,text) FROM PUBLIC;
ALTER FUNCTION public.epms_user_provisioning_authority(uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_user_provision_member(uuid,text,text,text,text,text) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_user_provisioning_authority(uuid) TO epms_rbac_runtime;
GRANT EXECUTE ON FUNCTION public.epms_user_provision_member(uuid,text,text,text,text,text) TO epms_rbac_runtime;
