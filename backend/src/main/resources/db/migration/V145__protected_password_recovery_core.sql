-- Protected ordinary-account password recovery. V144 supplies role classification and audit recipients.
-- No HTTP route is activated by this migration. Privileged recovery requires separate authorization.
CREATE TABLE public.authentication_recovery_requests (
    request_id uuid PRIMARY KEY DEFAULT uuidv7(),
    account_lookup_hmac varchar(64) NOT NULL CHECK (account_lookup_hmac ~ '^[0-9a-f]{64}$'),
    target_user_id uuid REFERENCES public.users(user_id),
    requested_at timestamptz NOT NULL,
    token_hash bytea UNIQUE CHECK (token_hash IS NULL OR octet_length(token_hash)=32),
    expires_at timestamptz,
    credential_version timestamptz,
    email_digest bytea,
    consumed_at timestamptz,
    CHECK ((token_hash IS NULL AND expires_at IS NULL AND credential_version IS NULL AND email_digest IS NULL)
       OR (token_hash IS NOT NULL AND target_user_id IS NOT NULL AND expires_at IS NOT NULL
          AND credential_version IS NOT NULL AND email_digest IS NOT NULL
          AND octet_length(email_digest)=32 AND expires_at=requested_at+interval '5 minutes')),
    CHECK (consumed_at IS NULL OR token_hash IS NOT NULL)
);
CREATE INDEX idx_recovery_account_window ON public.authentication_recovery_requests(account_lookup_hmac,requested_at);
CREATE INDEX idx_recovery_user_window ON public.authentication_recovery_requests(target_user_id,requested_at);
REVOKE ALL ON public.authentication_recovery_requests
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT,UPDATE ON public.authentication_recovery_requests TO epms_auth_function_owner;
GRANT SELECT (account_type_id,code) ON public.account_types TO epms_auth_function_owner;

-- Serialize each normalized account key, and then follow the established RBAC -> credential lock order.
-- No token plaintext is ever passed to PostgreSQL. Only the trusted application can invoke this function.
CREATE FUNCTION public.epms_recovery_request(p_email text,p_account_hmac text,p_hash bytea,p_source_hmac text)
RETURNS TABLE(event_id uuid,target_user_id uuid,delivery_email text,attempt_count integer,event_type text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user uuid; v_now timestamptz; v_count integer; v_version timestamptz;
 v_email text; v_event uuid; v_type text; v_eligible boolean:=false; v_privileged boolean:=false;
BEGIN
 IF p_email IS NULL OR length(p_email) NOT BETWEEN 1 AND 320 OR p_email<>lower(btrim(p_email))
 OR p_account_hmac IS NULL OR p_account_hmac !~ '^[0-9a-f]{64}$'
 OR p_hash IS NULL OR octet_length(p_hash)<>32
 OR p_source_hmac IS NULL OR p_source_hmac !~ '^[0-9a-f]{64}$' THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid recovery request';
 END IF;
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_account_hmac,823145));
 SELECT u.user_id INTO v_user FROM public.users u WHERE lower(u.email)=p_email;
 IF v_user IS NOT NULL THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text,82302026));
 END IF;
 v_now:=clock_timestamp();
 SELECT count(*)::integer+1 INTO v_count FROM public.authentication_recovery_requests r
 WHERE (r.account_lookup_hmac=p_account_hmac OR (v_user IS NOT NULL AND r.target_user_id=v_user))
 AND r.requested_at>v_now-interval '15 minutes';
 IF v_user IS NOT NULL THEN
  v_privileged:=public.epms_recovery_is_privileged(v_user);
  SELECT u.email,c.password_changed_at INTO v_email,v_version
  FROM public.users u JOIN public.user_credentials c USING(user_id)
  JOIN public.account_types a USING(account_type_id) JOIN public.organizations o USING(organization_id)
  WHERE u.user_id=v_user AND lower(u.email)=p_email AND u.is_active AND NOT u.is_archived AND o.is_active
  AND a.code='HUMAN' AND c.password_algorithm_code='ARGON2ID'
  AND NOT c.login_admin_unlock_required;
  v_eligible:=FOUND AND NOT v_privileged AND v_count<=3;
 END IF;
 IF v_eligible THEN
  INSERT INTO public.authentication_recovery_requests(account_lookup_hmac,target_user_id,requested_at,
      token_hash,expires_at,credential_version,email_digest)
  VALUES(p_account_hmac,v_user,v_now,p_hash,v_now+interval '5 minutes',v_version,
      sha256(convert_to(lower(v_email),'UTF8')));
 ELSE
  INSERT INTO public.authentication_recovery_requests(account_lookup_hmac,target_user_id,requested_at)
  VALUES(p_account_hmac,v_user,v_now);
 END IF;
 v_type:=CASE WHEN v_count>3 THEN 'PASSWORD_RECOVERY_PRIORITY'
              WHEN v_count>1 THEN 'PASSWORD_RECOVERY_REPEATED' ELSE 'PASSWORD_RECOVERY_REQUESTED' END;
 v_event:=uuidv7();
 INSERT INTO public.authentication_security_events(event_id,event_type,target_user_id,account_lookup_hmac,source_ip_hmac,
     reason,outcome)
 VALUES(v_event,v_type,v_user,p_account_hmac,p_source_hmac,'RECOVERY_REQUEST',
     CASE WHEN v_eligible THEN 'ACCEPTED' ELSE 'REJECTED' END);
 IF v_privileged THEN
  v_event:=uuidv7();
  INSERT INTO public.authentication_security_events(event_id,event_type,target_user_id,account_lookup_hmac,
      source_ip_hmac,reason,outcome)
  VALUES(v_event,'PASSWORD_RECOVERY_PRIVILEGED',v_user,p_account_hmac,p_source_hmac,
      'INDEPENDENT_VERIFICATION_REQUIRED','REJECTED');
  v_type:='PASSWORD_RECOVERY_PRIVILEGED';
 END IF;
 RETURN QUERY SELECT v_event,v_user,CASE WHEN v_eligible THEN v_email ELSE NULL::text END,v_count,v_type;
END $$;

-- Only the credential service calls consume, inside the same transaction as password persistence.
-- Re-check current roles, current email, credential version, account status and token deadline.
CREATE FUNCTION public.epms_recovery_consume(p_hash bytea) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user uuid; r public.authentication_recovery_requests%ROWTYPE; v_now timestamptz;
 v_session uuid; v_reason text:='INVALID_OR_USED_TOKEN'; v_event text:='PASSWORD_RECOVERY_REJECTED';
BEGIN
 IF p_hash IS NOT NULL AND octet_length(p_hash)=32 THEN
  PERFORM pg_advisory_xact_lock_shared(1832,12);
  SELECT target_user_id INTO v_user FROM public.authentication_recovery_requests WHERE token_hash=p_hash;
  IF v_user IS NOT NULL THEN
   PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text,82302026));
   SELECT * INTO r FROM public.authentication_recovery_requests WHERE token_hash=p_hash FOR UPDATE;
   v_now:=clock_timestamp();
   IF r.consumed_at IS NULL AND r.expires_at<=v_now THEN
    v_reason:='EXPIRED_TOKEN'; v_event:='PASSWORD_RECOVERY_EXPIRED';
   ELSIF r.consumed_at IS NULL AND r.expires_at>v_now THEN
    IF NOT public.epms_recovery_is_privileged(v_user) AND EXISTS (
     SELECT 1 FROM public.users u JOIN public.user_credentials c USING(user_id)
     JOIN public.account_types a USING(account_type_id) JOIN public.organizations o USING(organization_id)
     WHERE u.user_id=v_user AND u.is_active AND NOT u.is_archived AND o.is_active AND a.code='HUMAN'
     AND c.password_algorithm_code='ARGON2ID' AND NOT c.login_admin_unlock_required
     AND c.password_changed_at=r.credential_version AND sha256(convert_to(lower(u.email),'UTF8'))=r.email_digest
    ) THEN
     -- Consuming a single valid token also invalidates all other outstanding recovery tokens.
     UPDATE public.authentication_recovery_requests SET consumed_at=v_now
     WHERE target_user_id=v_user AND token_hash IS NOT NULL AND consumed_at IS NULL;
     FOR v_session IN SELECT session_id FROM public.user_auth_sessions
      WHERE user_id=v_user AND revoked_at IS NULL ORDER BY session_id LOOP
      PERFORM public.epms_auth_revoke_internal(v_session,'PASSWORD_CHANGED');
     END LOOP;
     RETURN v_user;
    END IF;
    v_reason:='ACCOUNT_NO_LONGER_ELIGIBLE';
   END IF;
  END IF;
 END IF;
 INSERT INTO public.authentication_security_events(event_type,target_user_id,reason,outcome)
 VALUES(v_event,v_user,v_reason,'REJECTED');
 RETURN NULL;
END $$;

-- If sending the owner link fails, invalidate that token and record a sanitized failure.
CREATE FUNCTION public.epms_recovery_delivery_failed(p_hash bytea) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user uuid;
BEGIN
 SELECT target_user_id INTO v_user FROM public.authentication_recovery_requests WHERE token_hash=p_hash;
 IF v_user IS NOT NULL THEN
  PERFORM pg_advisory_xact_lock_shared(1832,12);
  PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text,82302026));
  UPDATE public.authentication_recovery_requests SET consumed_at=clock_timestamp()
   WHERE token_hash=p_hash AND consumed_at IS NULL;
  INSERT INTO public.authentication_security_events(event_type,target_user_id,reason,outcome)
  VALUES('PASSWORD_RECOVERY_DELIVERY_FAILED',v_user,'RESET_EMAIL_FAILED','REJECTED');
 END IF;
END $$;

-- Resolve current, active security recipients; the owner is optionally included after completion.
CREATE FUNCTION public.epms_recovery_notice_recipients(p_owner uuid) RETURNS TABLE(email text)
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT DISTINCT u.email::text FROM public.users u JOIN public.organizations o USING(organization_id)
 JOIN public.account_types a USING(account_type_id)
 WHERE u.is_active AND NOT u.is_archived AND o.is_active AND a.code='HUMAN'
 AND (u.user_id=p_owner OR u.user_id IN (SELECT user_id FROM public.epms_recovery_security_recipients()))
 ORDER BY 1;
$$;
ALTER FUNCTION public.epms_recovery_request(text,text,bytea,text) OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_recovery_consume(bytea) OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_recovery_delivery_failed(bytea) OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_recovery_notice_recipients(uuid) OWNER TO epms_auth_function_owner;
REVOKE ALL ON FUNCTION public.epms_recovery_request(text,text,bytea,text),public.epms_recovery_consume(bytea),
 public.epms_recovery_delivery_failed(bytea),public.epms_recovery_notice_recipients(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_recovery_request(text,text,bytea,text),public.epms_recovery_consume(bytea),
 public.epms_recovery_delivery_failed(bytea),public.epms_recovery_notice_recipients(uuid) TO epms_app;
