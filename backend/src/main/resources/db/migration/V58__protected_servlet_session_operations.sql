-- V58: protected shared servlet session operations; HTTP cutover follows separately.
SELECT pg_advisory_xact_lock(1832,12);
GRANT SELECT ON public.organizations TO epms_auth_function_owner;

-- Internal revocation keeps session-before-token ordering and existing audit events.
CREATE FUNCTION public.epms_auth_revoke_internal(p_session uuid,p_reason text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user uuid; v_now timestamptz:=clock_timestamp();
BEGIN
 IF p_session IS NULL OR p_reason IS NULL OR p_reason NOT IN ('LOGOUT','LOGOUT_ALL','PASSWORD_CHANGED','ADMIN_REVOKED','SECURITY_EVENT')
 THEN RAISE EXCEPTION 'invalid revocation request'; END IF;
 SELECT user_id INTO v_user FROM public.user_auth_sessions WHERE session_id=p_session FOR UPDATE;
 IF v_user IS NULL THEN RETURN false; END IF;
 UPDATE public.user_auth_sessions SET revoked_at=v_now,revocation_reason=p_reason
 WHERE session_id=p_session AND revoked_at IS NULL;
 IF NOT FOUND THEN RETURN false; END IF;
 UPDATE public.user_access_tokens SET revoked_at=v_now WHERE session_id=p_session AND revoked_at IS NULL;
 INSERT INTO public.authentication_security_events(event_type,target_user_id,outcome,reason)
 VALUES('SESSION_REVOKED',v_user,'ACCEPTED',p_reason);
 RETURN true;
END $$;
REVOKE ALL ON FUNCTION public.epms_auth_revoke_internal(uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_auth_revoke_internal(uuid,text) OWNER TO epms_auth_function_owner;
-- Grant after ownership transfer: the original owner's implicit privileges are
-- not a durable grant. Resolve the existing SECURITY DEFINER caller's owner
-- in each environment, including disposable Java integration databases.
GRANT EXECUTE ON FUNCTION public.epms_auth_revoke_internal(uuid,text) TO epms_rbac_function_owner;
DO $$
DECLARE v_owner name;
BEGIN
 SELECT pg_get_userbyid(proowner) INTO STRICT v_owner FROM pg_proc
 WHERE oid=to_regprocedure('public.epms_team_command_disable_account(uuid,uuid,text,text)')
 AND prosecdef;
 IF v_owner IN ('epms_app','epms_rbac_runtime','epms_bootstrap_runtime') THEN
  RAISE EXCEPTION 'Unexpected Team lifecycle command owner';
 END IF;
 EXECUTE format('GRANT EXECUTE ON FUNCTION public.epms_auth_revoke_internal(uuid,text) TO %I',v_owner);
END $$;

-- Legacy application-facing operation is token-only; preserve its signature and ACL.
CREATE OR REPLACE FUNCTION public.epms_auth_revoke(p_session uuid,p_reason text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF p_session IS NULL OR p_reason IS NULL OR p_reason NOT IN
 ('LOGOUT','LOGOUT_ALL','PASSWORD_CHANGED','ADMIN_REVOKED','SECURITY_EVENT') THEN
  RAISE EXCEPTION 'invalid revocation request';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.user_auth_sessions
  WHERE session_id=p_session AND session_kind='TOKEN') THEN RETURN false; END IF;
 RETURN public.epms_auth_revoke_internal(p_session,p_reason);
END $$;

-- Keep the original ownership/ACL/security mode of both protected callers.
CREATE OR REPLACE FUNCTION public.epms_team_disable_account(p_actor uuid,p_target uuid,p_type text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE
 v_org uuid; v_event uuid; v_operation uuid; v_now timestamptz;
 v_emergency boolean; v_archive boolean; v_end_type text; v_reason_code text;
 l record; m record; r record; s record;
BEGIN
 IF p_actor IS NULL OR p_target IS NULL OR p_actor=p_target OR p_reason IS NULL
 OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 OR p_type IS NULL OR p_type NOT IN
 ('PLANNED_DEACTIVATION','PLANNED_ARCHIVAL','ACCOUNT_SECURITY','EMERGENCY_DEACTIVATION','EMERGENCY_TERMINATION') THEN
  RAISE EXCEPTION 'Invalid account lifecycle request' USING ERRCODE='22023';
 END IF;
 -- Acquire shared RBAC lock before per-user credential lock, before row locks.
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
 SELECT u.organization_id INTO v_org FROM public.users u JOIN public.account_types a USING(account_type_id)
 WHERE u.user_id=p_target AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' FOR NO KEY UPDATE OF u;
 IF v_org IS NULL OR NOT EXISTS (
  SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  JOIN public.security_user_roles x ON x.user_id=u.user_id JOIN public.security_roles sr ON sr.role_id=x.role_id
  WHERE u.user_id=p_actor AND u.organization_id=v_org AND u.is_active AND NOT u.is_archived
  AND a.code='HUMAN' AND sr.code='SYSTEM_ADMIN' AND sr.is_active AND x.revoked_at IS NULL
  AND x.valid_from<=clock_timestamp() AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp())
 ) THEN RAISE EXCEPTION 'Account lifecycle requires current SYSTEM_ADMIN authority' USING ERRCODE='42501'; END IF;
 v_emergency:=p_type IN ('ACCOUNT_SECURITY','EMERGENCY_DEACTIVATION','EMERGENCY_TERMINATION');
 v_archive:=p_type IN ('PLANNED_ARCHIVAL','EMERGENCY_TERMINATION');
 v_end_type:=CASE WHEN v_archive THEN 'ACCOUNT_ARCHIVED' ELSE 'ACCOUNT_DEACTIVATED' END;
 v_reason_code:=CASE WHEN p_type='ACCOUNT_SECURITY' THEN 'ACCOUNT_SECURITY'
  WHEN p_type='EMERGENCY_TERMINATION' THEN 'EMPLOYMENT_ENDED' ELSE 'ADMINISTRATIVE_DECISION' END;
 INSERT INTO public.team_account_lifecycle_events(organization_id,actor_user_id,target_user_id,event_type,reason)
 VALUES(v_org,p_actor,p_target,p_type,btrim(p_reason)) RETURNING event_id INTO v_event;
 -- Revoke sessions through the existing protected session-before-token operation.
 FOR s IN SELECT session_id FROM public.user_auth_sessions WHERE user_id=p_target AND revoked_at IS NULL ORDER BY session_id LOOP
  PERFORM public.epms_auth_revoke_internal(s.session_id,CASE WHEN v_emergency THEN 'SECURITY_EVENT' ELSE 'ADMIN_REVOKED' END);
 END LOOP;
 -- Close leadership before membership and before disabling the account.
 FOR l IN SELECT a.team_leadership_assignment_id,a.team_id,t.is_active
   FROM public.team_leadership_assignments a JOIN public.teams t USING(team_id)
   WHERE a.user_id=p_target AND a.ended_at IS NULL ORDER BY a.team_id LOOP
  IF v_emergency AND l.is_active THEN
   PERFORM public.epms_team_emergency_succession(p_actor,l.team_id,l.team_leadership_assignment_id,p_type,p_reason);
   SELECT end_event_id INTO STRICT v_operation FROM public.team_leadership_assignments
    WHERE team_leadership_assignment_id=l.team_leadership_assignment_id;
  ELSE
   v_operation:=public.epms_team_record_event(v_org,l.team_id,p_actor,p_target,
      CASE WHEN v_emergency THEN 'EMERGENCY' ELSE 'LEADER_END' END,p_reason);
   PERFORM public.epms_team_close_leadership(l.team_leadership_assignment_id,v_operation);
   IF l.is_active AND NOT public.epms_team_has_eligible_leader(l.team_id) THEN
    RAISE EXCEPTION 'Planned departure requires leadership replacement or prior Team deactivation' USING ERRCODE='23514';
   END IF;
  END IF;
  INSERT INTO public.team_account_operation_links VALUES(v_operation,v_event);
 END LOOP;
 FOR m IN SELECT team_membership_id,team_id FROM public.team_memberships
   WHERE user_id=p_target AND left_at IS NULL ORDER BY team_id LOOP
  v_operation:=public.epms_team_record_event(v_org,m.team_id,p_actor,p_target,'MEMBER_LEAVE',p_reason);
  INSERT INTO public.team_account_operation_links VALUES(v_operation,v_event);
  v_now:=clock_timestamp();
  UPDATE public.team_leadership_alternates SET revoked_at=v_now,revoked_by_user_id=p_actor,revocation_reason=btrim(p_reason)
   WHERE team_membership_id=m.team_membership_id AND revoked_at IS NULL;
  UPDATE public.team_memberships SET left_at=v_now,end_type_code=v_end_type,
   removal_reason_code=v_reason_code,removal_comment=btrim(p_reason),removed_by_user_id=p_actor,
   account_lifecycle_event_id=v_event,updated_at=v_now,version=version+1 WHERE team_membership_id=m.team_membership_id;
 END LOOP;
 -- Revoke remaining RBAC assignments so reactivation cannot silently restore them.
 -- Future-dated grants are not issued by the current administration path; retain
 -- the existing revoked_at>=valid_from constraint rather than weakening it.
 FOR r IN SELECT assignment_id,valid_from FROM public.security_user_roles WHERE user_id=p_target AND revoked_at IS NULL ORDER BY assignment_id LOOP
  UPDATE public.security_user_roles SET revoked_at=greatest(clock_timestamp(),r.valid_from),revoked_by_user_id=p_actor
   WHERE assignment_id=r.assignment_id;
  INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
   VALUES(r.assignment_id,p_target,p_actor,'REVOKE',btrim(p_reason));
 END LOOP;
 v_now:=clock_timestamp();
 UPDATE public.users SET is_active=false,is_archived=v_archive,
  archived_at=CASE WHEN v_archive THEN v_now END,archived_by_user_id=CASE WHEN v_archive THEN p_actor END,
  archive_reason=CASE WHEN v_archive THEN btrim(p_reason) END,
  updated_by_user_id=p_actor,updated_at=v_now,version=version+1 WHERE user_id=p_target;
 RETURN v_event;
END $$;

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
  IF public.epms_auth_revoke_internal(v_session,'ADMIN_REVOKED') THEN
   INSERT INTO public.authentication_admin_revocation_history
    (actor_user_id,target_user_id,session_id,scope,reason)
   VALUES(p_actor,p_target,v_session,CASE WHEN p_session IS NULL THEN 'ALL' ELSE 'INDIVIDUAL' END,btrim(p_reason));
   v_count:=v_count+1;
  END IF;
 END LOOP;
 RETURN v_count;
END $$;

-- Internal eligibility predicate. The Java filter still enforces provisional route
-- restrictions and the original 15-minute authentication validity deadline.
CREATE FUNCTION public.epms_auth_servlet_eligible(p_user uuid,p_version timestamptz,p_now timestamptz)
RETURNS boolean LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.users u JOIN public.user_credentials c USING(user_id)
 JOIN public.organizations o USING(organization_id)
 WHERE u.user_id=p_user AND u.is_active AND NOT u.is_archived AND o.is_active
 AND c.password_changed_at=p_version AND c.password_algorithm_code='ARGON2ID'
 AND NOT c.login_admin_unlock_required
 AND (c.login_locked_until IS NULL OR c.login_locked_until<=p_now)
 AND (c.screening_status IN ('VERIFIED','CHANGE_REQUIRED') OR
 (c.screening_status='PENDING_VERIFICATION' AND c.provisional_expires_at>p_now
 AND c.provisional_expires_at=c.provisional_issued_at+interval '12 hours')))
$$;
REVOKE ALL ON FUNCTION public.epms_auth_servlet_eligible(uuid,timestamptz,timestamptz)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_auth_servlet_eligible(uuid,timestamptz,timestamptz)
 OWNER TO epms_auth_function_owner;

-- Only trusted backend code may call registration after authenticating credentials.
-- Exact credential timestamp, not a client assertion or truncated epoch value.
CREATE FUNCTION public.epms_auth_servlet_register(p_user uuid,p_version timestamptz)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_session uuid; v_now timestamptz;
BEGIN
 IF p_user IS NULL OR p_version IS NULL THEN RETURN NULL; END IF;
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_user::text,82302026));
 v_now:=clock_timestamp();
 IF NOT public.epms_auth_servlet_eligible(p_user,p_version,v_now) THEN RETURN NULL; END IF;
 INSERT INTO public.user_auth_sessions(user_id,created_at,last_activity_at,idle_expires_at,
  absolute_expires_at,credential_version,session_kind)
 VALUES(p_user,v_now,v_now,v_now+interval '30 minutes',v_now+interval '7 days',p_version,'SERVLET')
 RETURNING session_id INTO v_session;
 RETURN v_session;
END $$;

CREATE FUNCTION public.epms_auth_servlet_validate(p_user uuid,p_session uuid)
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
 IF s.revoked_at IS NOT NULL OR v_now<s.last_activity_at OR v_now>=s.idle_expires_at
 OR v_now>=s.absolute_expires_at OR v_now>=s.created_at+interval '15 minutes'
 OR NOT public.epms_auth_servlet_eligible(p_user,s.credential_version,v_now) THEN RETURN false; END IF;
 UPDATE public.user_auth_sessions SET last_activity_at=v_now,
  idle_expires_at=least(v_now+interval '30 minutes',s.absolute_expires_at)
 WHERE session_id=p_session;
 RETURN true;
END $$;

CREATE FUNCTION public.epms_auth_servlet_logout(p_user uuid,p_session uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF p_user IS NULL OR p_session IS NULL THEN RETURN false; END IF;
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_user::text,82302026));
 IF NOT EXISTS (SELECT 1 FROM public.user_auth_sessions WHERE user_id=p_user
  AND session_id=p_session AND session_kind='SERVLET') THEN RETURN false; END IF;
 RETURN public.epms_auth_revoke_internal(p_session,'LOGOUT');
END $$;

REVOKE ALL ON FUNCTION public.epms_auth_servlet_register(uuid,timestamptz),
 public.epms_auth_servlet_validate(uuid,uuid),public.epms_auth_servlet_logout(uuid,uuid)
 FROM PUBLIC,epms_rbac_runtime,epms_bootstrap_runtime,epms_app;
GRANT EXECUTE ON FUNCTION public.epms_auth_servlet_register(uuid,timestamptz),
 public.epms_auth_servlet_validate(uuid,uuid),public.epms_auth_servlet_logout(uuid,uuid) TO epms_app;
ALTER FUNCTION public.epms_auth_servlet_register(uuid,timestamptz) OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_auth_servlet_validate(uuid,uuid) OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_auth_servlet_logout(uuid,uuid) OWNER TO epms_auth_function_owner;

-- Prevent token attachment to servlet sessions, including future trusted writers.
CREATE FUNCTION public.epms_auth_guard_token_session_kind() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM public.user_auth_sessions WHERE session_id=NEW.session_id
  AND session_kind='TOKEN') THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Invalid token session kind'; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.epms_auth_guard_token_session_kind() FROM PUBLIC;
ALTER FUNCTION public.epms_auth_guard_token_session_kind() OWNER TO epms_auth_function_owner;
CREATE TRIGGER trg_auth_token_session_kind BEFORE INSERT OR UPDATE OF session_id
 ON public.user_access_tokens FOR EACH ROW EXECUTE FUNCTION public.epms_auth_guard_token_session_kind();
CREATE FUNCTION public.epms_auth_guard_session_kind() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF NEW.session_kind IS DISTINCT FROM OLD.session_kind THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Session kind is immutable'; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.epms_auth_guard_session_kind() FROM PUBLIC;
ALTER FUNCTION public.epms_auth_guard_session_kind() OWNER TO epms_auth_function_owner;
CREATE TRIGGER trg_auth_session_kind_immutable BEFORE UPDATE OF session_kind
 ON public.user_auth_sessions FOR EACH ROW EXECUTE FUNCTION public.epms_auth_guard_session_kind();
ALTER TABLE public.user_auth_sessions DROP CONSTRAINT ck_auth_servlet_issuance_closed;
