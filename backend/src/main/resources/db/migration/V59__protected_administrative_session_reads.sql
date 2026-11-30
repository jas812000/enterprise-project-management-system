-- V59: confidential session administration projections; no runtime table grants.
SELECT pg_advisory_xact_lock(1832,12);
GRANT SELECT ON public.authentication_admin_revocation_history TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_auth_admin_read_target(p_actor uuid,p_target uuid,p_limit integer,p_offset integer)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 SELECT u.organization_id INTO v_org FROM public.users u
 JOIN public.organizations o USING(organization_id)
 JOIN public.account_types a USING(account_type_id)
 JOIN public.security_user_roles x ON x.user_id=u.user_id
 JOIN public.security_roles r ON r.role_id=x.role_id
 JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
 JOIN public.security_permissions p ON p.permission_id=rp.permission_id
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND o.is_active
 AND a.code='HUMAN' AND r.code='SYSTEM_ADMIN' AND r.is_active AND p.is_active
 AND p.code='SESSION_REVOKE_ADMIN' AND x.revoked_at IS NULL
 AND x.valid_from<=clock_timestamp() AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp());
 IF v_org IS NULL OR NOT EXISTS (SELECT 1 FROM public.users u
  WHERE u.user_id=p_target AND u.organization_id=v_org) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Session administration denied';
 END IF;
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 OR p_offset IS NULL OR p_offset<0 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid page';
 END IF;
END $$;
CREATE FUNCTION public.epms_auth_admin_read_sessions(p_actor uuid,p_target uuid,p_limit integer,p_offset integer)
RETURNS TABLE(session_id uuid,session_kind varchar,created_at timestamptz,last_activity_at timestamptz,
 idle_expires_at timestamptz,absolute_expires_at timestamptz,revoked_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM public.epms_auth_admin_read_target(p_actor,p_target,p_limit,p_offset);
 RETURN QUERY SELECT s.session_id,s.session_kind,s.created_at,s.last_activity_at,
  s.idle_expires_at,s.absolute_expires_at,s.revoked_at FROM public.user_auth_sessions s
 WHERE s.user_id=p_target ORDER BY s.created_at DESC,s.session_id DESC LIMIT p_limit OFFSET p_offset;
END $$;
CREATE FUNCTION public.epms_auth_admin_read_history(p_actor uuid,p_target uuid,p_limit integer,p_offset integer)
RETURNS TABLE(event_id uuid,actor_user_id uuid,target_user_id uuid,session_id uuid,scope varchar,
 reason varchar,occurred_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM public.epms_auth_admin_read_target(p_actor,p_target,p_limit,p_offset);
 RETURN QUERY SELECT h.event_id,h.actor_user_id,h.target_user_id,h.session_id,h.scope,h.reason,h.occurred_at
 FROM public.authentication_admin_revocation_history h WHERE h.target_user_id=p_target
 ORDER BY h.occurred_at DESC,h.event_id DESC LIMIT p_limit OFFSET p_offset;
END $$;
REVOKE ALL ON FUNCTION public.epms_auth_admin_read_target(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_auth_admin_read_target(uuid,uuid,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_auth_admin_read_sessions(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_auth_admin_read_sessions(uuid,uuid,integer,integer) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_auth_admin_read_sessions(uuid,uuid,integer,integer) TO epms_rbac_runtime;
REVOKE ALL ON FUNCTION public.epms_auth_admin_read_history(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_auth_admin_read_history(uuid,uuid,integer,integer) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_auth_admin_read_history(uuid,uuid,integer,integer) TO epms_rbac_runtime;

-- Preserve V58 authority, ownership and lock ordering; reject all-whitespace reasons.
CREATE OR REPLACE FUNCTION public.epms_auth_admin_revoke(p_actor uuid,p_target uuid,p_session uuid,p_reason text)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_session uuid; v_count integer:=0;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT u.organization_id INTO v_org FROM public.users u
 JOIN public.organizations o USING(organization_id)
 JOIN public.account_types a USING(account_type_id)
 JOIN public.security_user_roles x ON x.user_id=u.user_id
 JOIN public.security_roles r ON r.role_id=x.role_id
 JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
 JOIN public.security_permissions p ON p.permission_id=rp.permission_id
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND o.is_active
 AND a.code='HUMAN' AND r.code='SYSTEM_ADMIN' AND r.is_active AND p.is_active
 AND p.code='SESSION_REVOKE_ADMIN' AND x.revoked_at IS NULL
 AND x.valid_from<=clock_timestamp() AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp());
 IF v_org IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Session administration denied';
 END IF;
 IF p_target IS NULL OR p_target=p_actor OR p_reason IS NULL OR p_reason !~ '[^[:space:]]'
 OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid session revocation request';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
 IF NOT EXISTS (SELECT 1 FROM public.users u WHERE u.user_id=p_target AND u.organization_id=v_org) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Session administration denied';
 END IF;
 -- Existing issuance takes the same per-user lock; legacy rotation and revocation
 -- take session locks before token locks. Do not hold token locks first.
 FOR v_session IN SELECT s.session_id FROM public.user_auth_sessions s
  WHERE s.user_id=p_target AND s.revoked_at IS NULL AND (p_session IS NULL OR s.session_id=p_session)
  ORDER BY s.session_id
 LOOP
  IF public.epms_auth_revoke_internal(v_session,'ADMIN_REVOKED') THEN
   INSERT INTO public.authentication_admin_revocation_history
    (actor_user_id,target_user_id,session_id,scope,reason)
   VALUES(p_actor,p_target,v_session,CASE WHEN p_session IS NULL THEN 'ALL' ELSE 'INDIVIDUAL' END,btrim(p_reason));
   v_count:=v_count+1;
  END IF;
 END LOOP;
 RETURN v_count;
END $$;
