-- V60: durable administrative denials and deterministic deadline predicates.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.authentication_admin_denial_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL REFERENCES public.organizations(organization_id),
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id),
 target_user_id uuid REFERENCES public.users(user_id),
 scope varchar(12) NOT NULL CHECK (scope IN ('INDIVIDUAL','ALL')),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX ix_auth_admin_denial_actor ON public.authentication_admin_denial_history
 (actor_user_id,occurred_at DESC,event_id DESC);
CREATE TRIGGER trg_auth_admin_denial_immutable BEFORE UPDATE OR DELETE
 ON public.authentication_admin_denial_history FOR EACH ROW
 EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_auth_admin_denial_no_truncate BEFORE TRUNCATE
 ON public.authentication_admin_denial_history FOR EACH STATEMENT
 EXECUTE FUNCTION public.epms_reject_security_history_mutation();
REVOKE ALL ON public.authentication_admin_denial_history
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.authentication_admin_denial_history TO epms_rbac_function_owner;

-- A nested block rolls back rejected business changes. Its handler records a denial
-- in the outer statement. The trusted HTTP adapter must commit before mapping -1 to 403.
CREATE FUNCTION public.epms_auth_admin_revoke_audited(p_actor uuid,p_target uuid,p_session uuid,p_reason text)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_message text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN
  RETURN public.epms_auth_admin_revoke(p_actor,p_target,p_session,p_reason);
 EXCEPTION WHEN insufficient_privilege THEN
  GET STACKED DIAGNOSTICS v_message=MESSAGE_TEXT;
  IF v_message IS DISTINCT FROM 'Session administration denied' THEN RAISE; END IF;
  INSERT INTO public.authentication_admin_denial_history(organization_id,actor_user_id,target_user_id,scope)
  SELECT a.organization_id,a.user_id,t.user_id,CASE WHEN p_session IS NULL THEN 'ALL' ELSE 'INDIVIDUAL' END
  FROM public.users a LEFT JOIN public.users t ON t.user_id=p_target AND t.organization_id=a.organization_id
  WHERE a.user_id=p_actor;
  RETURN -1;
 END;
END $$;
REVOKE ALL ON FUNCTION public.epms_auth_admin_revoke_audited(uuid,uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_auth_admin_revoke_audited(uuid,uuid,uuid,text) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_auth_admin_revoke_audited(uuid,uuid,uuid,text) TO epms_rbac_runtime;
-- Close the unaudited runtime entry point; retain the original internal business contract.
REVOKE EXECUTE ON FUNCTION public.epms_auth_admin_revoke(uuid,uuid,uuid,text) FROM epms_rbac_runtime;

-- Actor-scoped audit retrieval; unknown/out-of-organization targets were redacted at insertion.
CREATE FUNCTION public.epms_auth_admin_read_denials(p_actor uuid,p_subject uuid,p_limit integer,p_offset integer)
RETURNS TABLE(event_id uuid,actor_user_id uuid,target_user_id uuid,scope varchar,occurred_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM public.epms_auth_admin_read_target(p_actor,p_subject,p_limit,p_offset);
 RETURN QUERY SELECT h.event_id,h.actor_user_id,h.target_user_id,h.scope,h.occurred_at
 FROM public.authentication_admin_denial_history h JOIN public.users a ON a.user_id=p_actor
 WHERE h.actor_user_id=p_subject AND h.organization_id=a.organization_id
 ORDER BY h.occurred_at DESC,h.event_id DESC LIMIT p_limit OFFSET p_offset;
END $$;
REVOKE ALL ON FUNCTION public.epms_auth_admin_read_denials(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_auth_admin_read_denials(uuid,uuid,integer,integer) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_auth_admin_read_denials(uuid,uuid,integer,integer) TO epms_rbac_runtime;

-- Pure internal predicate permits exact equality tests without exposing a caller-controlled clock.
CREATE FUNCTION public.epms_auth_servlet_deadlines_valid(p_now timestamptz,p_activity timestamptz,
 p_idle timestamptz,p_absolute timestamptz,p_created timestamptz)
RETURNS boolean LANGUAGE sql IMMUTABLE STRICT SET search_path=pg_catalog AS $$
 SELECT p_now>=p_activity AND p_now<p_idle AND p_now<p_absolute AND p_now<p_created+interval '15 minutes'
$$;
REVOKE ALL ON FUNCTION public.epms_auth_servlet_deadlines_valid(timestamptz,timestamptz,timestamptz,timestamptz,timestamptz)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_auth_servlet_deadlines_valid(timestamptz,timestamptz,timestamptz,timestamptz,timestamptz)
 OWNER TO epms_auth_function_owner;

CREATE OR REPLACE FUNCTION public.epms_auth_servlet_validate(p_user uuid,p_session uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s public.user_auth_sessions%ROWTYPE; v_now timestamptz;
BEGIN
 IF p_user IS NULL OR p_session IS NULL THEN RETURN false; END IF;
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_user::text,82302026));
 SELECT * INTO s FROM public.user_auth_sessions WHERE user_id=p_user AND session_id=p_session
  AND session_kind='SERVLET' FOR UPDATE;
 IF NOT FOUND THEN RETURN false; END IF;
 v_now:=clock_timestamp();
 IF s.revoked_at IS NOT NULL OR NOT public.epms_auth_servlet_deadlines_valid(
  v_now,s.last_activity_at,s.idle_expires_at,s.absolute_expires_at,s.created_at)
 OR NOT public.epms_auth_servlet_eligible(p_user,s.credential_version,v_now) THEN RETURN false; END IF;
 UPDATE public.user_auth_sessions SET last_activity_at=v_now,
  idle_expires_at=least(v_now+interval '30 minutes',s.absolute_expires_at)
 WHERE session_id=p_session;
 RETURN true;
END $$;
