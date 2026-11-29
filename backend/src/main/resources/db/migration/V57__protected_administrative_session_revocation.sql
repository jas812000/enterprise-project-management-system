-- C19a: shared session type foundation and restricted administrative revocation.
-- Servlet issuance remains closed until its registration and validation routines exist.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.user_auth_sessions ADD COLUMN session_kind varchar(12) NOT NULL DEFAULT 'TOKEN';
ALTER TABLE public.user_auth_sessions ADD CONSTRAINT ck_auth_session_kind
 CHECK (session_kind IN ('TOKEN','SERVLET'));
ALTER TABLE public.user_auth_sessions ADD CONSTRAINT ck_auth_servlet_issuance_closed
 CHECK (session_kind='TOKEN');

INSERT INTO public.security_permissions(code,description)
 VALUES ('SESSION_REVOKE_ADMIN','Administratively revoke authenticated sessions');
INSERT INTO public.security_role_permissions(role_id,permission_id)
 SELECT r.role_id,p.permission_id FROM public.security_roles r
 CROSS JOIN public.security_permissions p
 WHERE r.code='SYSTEM_ADMIN' AND p.code='SESSION_REVOKE_ADMIN';

CREATE TABLE public.authentication_admin_revocation_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id),
 target_user_id uuid NOT NULL REFERENCES public.users(user_id),
 session_id uuid NOT NULL REFERENCES public.user_auth_sessions(session_id),
 scope varchar(12) NOT NULL CHECK (scope IN ('INDIVIDUAL','ALL')),
 reason varchar(500) NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(session_id)
);
CREATE TRIGGER trg_auth_admin_revocation_immutable
 BEFORE UPDATE OR DELETE ON public.authentication_admin_revocation_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_auth_admin_revocation_no_truncate
 BEFORE TRUNCATE ON public.authentication_admin_revocation_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_reject_security_history_mutation();
REVOKE ALL ON public.authentication_admin_revocation_history
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT INSERT ON public.authentication_admin_revocation_history TO epms_rbac_function_owner;
GRANT SELECT ON public.user_auth_sessions,public.organizations TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_auth_revoke(uuid,text) TO epms_rbac_function_owner;

-- NULL session means all currently unrevoked sessions of the explicit target.
-- The trusted backend must derive p_actor from an authenticated principal.
-- This function is not an identity oracle or an HTTP endpoint.
CREATE FUNCTION public.epms_auth_admin_revoke(p_actor uuid,p_target uuid,p_session uuid,p_reason text)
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
 IF p_target IS NULL OR p_target=p_actor OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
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
  IF public.epms_auth_revoke(v_session,'ADMIN_REVOKED') THEN
   INSERT INTO public.authentication_admin_revocation_history
    (actor_user_id,target_user_id,session_id,scope,reason)
   VALUES(p_actor,p_target,v_session,CASE WHEN p_session IS NULL THEN 'ALL' ELSE 'INDIVIDUAL' END,btrim(p_reason));
   v_count:=v_count+1;
  END IF;
 END LOOP;
 RETURN v_count;
END $$;
REVOKE ALL ON FUNCTION public.epms_auth_admin_revoke(uuid,uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime,epms_rbac_runtime;
GRANT EXECUTE ON FUNCTION public.epms_auth_admin_revoke(uuid,uuid,uuid,text) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_auth_admin_revoke(uuid,uuid,uuid,text) OWNER TO epms_rbac_function_owner;
