-- Read-only pending independent approval queue for the existing V147 recovery flow.
CREATE FUNCTION public.epms_recovery_assistance_pending(p_actor uuid)
RETURNS TABLE(case_id uuid,target_email text,mode text,expires_at timestamptz,approved boolean,can_approve boolean)
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT v.case_id,v.target_email,v.mode,v.expires_at,v.approved,v.can_approve
 FROM public.authentication_recovery_assistance a
 CROSS JOIN LATERAL public.epms_recovery_assistance_view(p_actor,a.case_id) v
 WHERE a.approved_at IS NULL AND a.expires_at>clock_timestamp()
 AND v.can_approve AND public.epms_recovery_assistance_allowed(p_actor)
 ORDER BY a.expires_at,a.case_id LIMIT 100;
$$;
ALTER FUNCTION public.epms_recovery_assistance_pending(uuid) OWNER TO epms_auth_function_owner;
REVOKE ALL ON FUNCTION public.epms_recovery_assistance_pending(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_recovery_assistance_pending(uuid) TO epms_app;

-- User-initiated, unverified requests. These records cannot issue or consume a credential.
CREATE TABLE public.authentication_assisted_recovery_requests (
 request_id uuid PRIMARY KEY DEFAULT uuidv7(),
 target_user_id uuid NOT NULL REFERENCES public.users(user_id),
 account_lookup_hmac varchar(64) NOT NULL CHECK(account_lookup_hmac ~ '^[0-9a-f]{64}$'),
 credential_version timestamptz NOT NULL,
 email_digest bytea NOT NULL CHECK(octet_length(email_digest)=32),
 requested_at timestamptz NOT NULL,
 expires_at timestamptz NOT NULL CHECK(expires_at=requested_at+interval '15 minutes')
);
CREATE INDEX idx_assisted_recovery_request_target
 ON public.authentication_assisted_recovery_requests(target_user_id,expires_at);
REVOKE ALL ON public.authentication_assisted_recovery_requests
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.authentication_assisted_recovery_requests TO epms_auth_function_owner;

-- Share the established public recovery rate ledger and lock ordering.
-- No account existence, request identifier or credential is returned to HTTP callers.
CREATE FUNCTION public.epms_assisted_recovery_request(p_email text,p_hmac text,p_source text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user uuid; v_now timestamptz; v_version timestamptz; v_email text;
 v_count integer; v_request uuid;
BEGIN
 IF p_email IS NULL OR length(p_email) NOT BETWEEN 1 AND 320 OR p_email<>lower(btrim(p_email))
 OR p_hmac IS NULL OR p_hmac !~ '^[0-9a-f]{64}$'
 OR p_source IS NULL OR p_source !~ '^[0-9a-f]{64}$' THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid recovery request';
 END IF;
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_hmac,823145));
 SELECT u.user_id INTO v_user FROM public.users u WHERE lower(u.email)=p_email;
 IF v_user IS NOT NULL THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text,82302026));
 END IF;
 v_now:=clock_timestamp();
 SELECT count(*)::integer INTO v_count FROM public.authentication_recovery_requests r
 WHERE (r.account_lookup_hmac=p_hmac OR (v_user IS NOT NULL AND r.target_user_id=v_user))
 AND r.requested_at>v_now-interval '15 minutes';
 INSERT INTO public.authentication_recovery_requests(account_lookup_hmac,target_user_id,requested_at)
 VALUES(p_hmac,v_user,v_now);
 IF v_user IS NOT NULL AND v_count<3 THEN
  SELECT u.email,c.password_changed_at INTO v_email,v_version
  FROM public.users u JOIN public.user_credentials c USING(user_id)
  JOIN public.account_types t USING(account_type_id) JOIN public.organizations o USING(organization_id)
  WHERE u.user_id=v_user AND lower(u.email)=p_email AND u.is_active AND NOT u.is_archived
  AND o.is_active AND t.code='HUMAN' AND c.password_algorithm_code='ARGON2ID'
  AND NOT c.login_admin_unlock_required;
  IF FOUND AND NOT EXISTS(SELECT 1 FROM public.authentication_assisted_recovery_requests a
      WHERE a.target_user_id=v_user AND a.expires_at>v_now) THEN
   INSERT INTO public.authentication_assisted_recovery_requests(target_user_id,account_lookup_hmac,
     credential_version,email_digest,requested_at,expires_at)
   VALUES(v_user,p_hmac,v_version,sha256(convert_to(lower(v_email),'UTF8')),v_now,v_now+interval '15 minutes')
   RETURNING request_id INTO v_request;
  END IF;
 END IF;
 INSERT INTO public.authentication_security_events(event_type,target_user_id,account_lookup_hmac,source_ip_hmac,
   correlation_id,reason,outcome)
 VALUES(CASE WHEN v_request IS NOT NULL THEN 'PASSWORD_RECOVERY_ASSISTANCE_REQUESTED'
             WHEN v_count>=3 THEN 'PASSWORD_RECOVERY_PRIORITY' ELSE 'PASSWORD_RECOVERY_REJECTED' END,
   v_user,p_hmac,p_source,v_request,
   CASE WHEN v_request IS NOT NULL THEN 'AWAITING_FIRST_APPROVAL'
        WHEN v_count>=3 THEN 'ASSISTANCE_RATE_LIMIT' ELSE 'ASSISTANCE_REQUEST_NOT_CREATED' END,
   CASE WHEN v_request IS NOT NULL THEN 'ACCEPTED' ELSE 'REJECTED' END);
 RETURN v_request IS NOT NULL;
END $$;
ALTER FUNCTION public.epms_assisted_recovery_request(text,text,text) OWNER TO epms_auth_function_owner;
REVOKE ALL ON FUNCTION public.epms_assisted_recovery_request(text,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_assisted_recovery_request(text,text,text) TO epms_app;

ALTER TABLE public.authentication_security_events DROP CONSTRAINT ck_auth_event_type;
ALTER TABLE public.authentication_security_events ADD CONSTRAINT ck_auth_event_type CHECK (event_type IN
 ('LOGIN_FAILED','LOGIN_SUCCEEDED','LOGIN_LOCKED','LOGIN_REJECTED_LOCKED',
  'ACCOUNT_UNLOCK','ACCOUNT_UNLOCK_REJECTED','RATE_LIMITED',
  'TOKEN_ISSUED','TOKEN_RENEWED','TOKEN_REVOKED','TOKEN_REPLAY_DETECTED',
  'SESSION_REVOKED','SESSION_EXPIRED','PASSWORD_CHANGED',
  'PASSWORD_RECOVERY_REQUESTED','PASSWORD_RECOVERY_REPEATED','PASSWORD_RECOVERY_PRIORITY',
  'PASSWORD_RECOVERY_COMPLETED','PASSWORD_RECOVERY_REJECTED','PASSWORD_RECOVERY_EXPIRED',
  'PASSWORD_RECOVERY_PRIVILEGED','PASSWORD_RECOVERY_APPROVED','PASSWORD_RECOVERY_DELIVERY_FAILED',
  'PASSWORD_RECOVERY_ADMIN_ASSISTED','PASSWORD_RECOVERY_EMERGENCY','PASSWORD_RECOVERY_ASSISTANCE_REQUESTED'));

ALTER TABLE public.authentication_recovery_notices DROP CONSTRAINT authentication_recovery_notices_event_type_check;
ALTER TABLE public.authentication_recovery_notices ADD CONSTRAINT authentication_recovery_notices_event_type_check
 CHECK(event_type IN ('PASSWORD_RECOVERY_REQUESTED','PASSWORD_RECOVERY_REPEATED','PASSWORD_RECOVERY_PRIORITY',
 'PASSWORD_RECOVERY_PRIVILEGED','PASSWORD_RECOVERY_COMPLETED','PASSWORD_RECOVERY_ADMIN_ASSISTED',
 'PASSWORD_RECOVERY_EMERGENCY','PASSWORD_RECOVERY_APPROVED','PASSWORD_RECOVERY_ASSISTANCE_REQUESTED'));

-- Durable first-approval notices use existing V146 delivery and recipient revalidation.
-- Organization Administrator authority is not enabled by this partial batch.
CREATE FUNCTION public.epms_assisted_recovery_request_notice() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 INSERT INTO public.authentication_recovery_notices(event_id,recipient_id,event_type,owner_notice)
 SELECT NEW.event_id,u.user_id,NEW.event_type,false
 FROM public.users u JOIN public.organizations o USING(organization_id)
 WHERE u.user_id<>NEW.target_user_id AND u.is_active AND NOT u.is_archived AND o.is_active
 AND u.user_id IN (SELECT user_id FROM public.epms_recovery_security_recipients())
 AND public.epms_recovery_assistance_allowed(u.user_id)
 ON CONFLICT(event_id,recipient_id) DO NOTHING;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_assisted_recovery_request_notice() OWNER TO epms_auth_function_owner;
REVOKE ALL ON FUNCTION public.epms_assisted_recovery_request_notice()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_assisted_recovery_request_notice AFTER INSERT ON public.authentication_security_events
 FOR EACH ROW WHEN (NEW.event_type='PASSWORD_RECOVERY_ASSISTANCE_REQUESTED')
 EXECUTE FUNCTION public.epms_assisted_recovery_request_notice();

-- Staged face-to-face authorization. No credential is issued by these operations.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.authentication_assisted_recovery_requests
 ADD COLUMN first_officer uuid REFERENCES public.users(user_id),
 ADD COLUMN first_reference varchar(80),
 ADD COLUMN first_approved_at timestamptz,
 ADD COLUMN second_officer uuid REFERENCES public.users(user_id),
 ADD COLUMN second_reference varchar(80),
 ADD COLUMN second_approved_at timestamptz,
 ADD CONSTRAINT ck_assisted_first CHECK (
  (first_officer IS NULL AND first_reference IS NULL AND first_approved_at IS NULL) OR
  (first_officer IS NOT NULL AND first_reference IS NOT NULL AND first_approved_at IS NOT NULL
   AND first_officer<>target_user_id AND first_approved_at>=requested_at AND first_approved_at<expires_at)),
 ADD CONSTRAINT ck_assisted_second CHECK (
  (second_officer IS NULL AND second_reference IS NULL AND second_approved_at IS NULL) OR
  (second_officer IS NOT NULL AND second_reference IS NOT NULL AND second_approved_at IS NOT NULL
   AND first_officer IS NOT NULL AND second_officer<>first_officer AND second_officer<>target_user_id
   AND second_approved_at>=first_approved_at AND second_approved_at<first_approved_at+interval '15 minutes'));
GRANT UPDATE ON public.authentication_assisted_recovery_requests TO epms_auth_function_owner;
INSERT INTO public.security_role_permissions(role_id,permission_id)
 SELECT r.role_id,p.permission_id FROM public.security_roles r CROSS JOIN public.security_permissions p
 WHERE r.code='ORG_ADMIN' AND p.code='PASSWORD_RECOVERY_ADMIN_ASSIST';
-- Keep the legacy V147 email-assisted authority unchanged. New authority is target-specific.
CREATE FUNCTION public.epms_assisted_recovery_officer(p_actor uuid,p_target uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT p_actor<>p_target AND EXISTS (
 SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
 JOIN public.security_role_permissions rp USING(role_id)
 JOIN public.security_permissions p USING(permission_id)
 JOIN public.users u ON u.user_id=a.user_id
 JOIN public.organizations o ON o.organization_id=u.organization_id
 JOIN public.account_types t ON t.account_type_id=u.account_type_id
 WHERE a.user_id=p_actor AND u.is_active AND NOT u.is_archived AND o.is_active AND t.code='HUMAN'
 AND r.is_active AND p.is_active AND p.code='PASSWORD_RECOVERY_ADMIN_ASSIST'
 AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
 AND (r.code IN ('SYSTEM_ADMIN','CYBERSECURITY') OR
 (r.code='ORG_ADMIN' AND NOT public.epms_recovery_is_privileged(p_target))));
$$;
ALTER FUNCTION public.epms_assisted_recovery_officer(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_assisted_recovery_officer(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_assisted_recovery_officer(uuid,uuid) TO epms_auth_function_owner;

CREATE FUNCTION public.epms_assisted_recovery_queue(p_actor uuid)
RETURNS TABLE(request_id uuid,target_email text,stage text,approval_deadline timestamptz)
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT a.request_id,u.email::text,
 CASE WHEN a.first_officer IS NULL THEN 'FIRST' ELSE 'SECOND' END,
 COALESCE(a.first_approved_at+interval '15 minutes',a.expires_at)
 FROM public.authentication_assisted_recovery_requests a JOIN public.users u ON u.user_id=a.target_user_id
 JOIN public.user_credentials c ON c.user_id=u.user_id JOIN public.organizations o ON o.organization_id=u.organization_id
 WHERE a.second_officer IS NULL AND u.is_active AND NOT u.is_archived AND o.is_active
 AND c.password_changed_at=a.credential_version AND NOT c.login_admin_unlock_required
 AND sha256(convert_to(lower(u.email),'UTF8'))=a.email_digest
 AND COALESCE(a.first_approved_at+interval '15 minutes',a.expires_at)>clock_timestamp()
 AND public.epms_assisted_recovery_officer(p_actor,a.target_user_id)
 AND (a.first_officer IS NULL OR (a.first_officer<>p_actor
 AND public.epms_assisted_recovery_officer(a.first_officer,a.target_user_id)))
 ORDER BY a.requested_at,a.request_id LIMIT 100;
$$;
CREATE FUNCTION public.epms_assisted_recovery_authorize(p_actor uuid,p_request uuid,p_stage text,
 p_reference text,p_verified boolean) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a public.authentication_assisted_recovery_requests%ROWTYPE; v_target uuid;
 v_now timestamptz; v_ok boolean:=false;
BEGIN
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 SELECT target_user_id INTO v_target FROM public.authentication_assisted_recovery_requests WHERE request_id=p_request;
 IF v_target IS NOT NULL AND p_verified IS TRUE AND p_reference ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,79}$' THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(v_target::text,82302026));
  SELECT * INTO a FROM public.authentication_assisted_recovery_requests WHERE request_id=p_request FOR UPDATE;
  v_now:=clock_timestamp();
  IF a.second_officer IS NULL AND public.epms_assisted_recovery_officer(p_actor,v_target)
   AND EXISTS (SELECT 1 FROM public.users u JOIN public.user_credentials c USING(user_id)
    JOIN public.organizations o USING(organization_id) JOIN public.account_types t USING(account_type_id)
    WHERE u.user_id=v_target AND u.is_active AND NOT u.is_archived AND o.is_active AND t.code='HUMAN'
    AND c.password_algorithm_code='ARGON2ID' AND NOT c.login_admin_unlock_required
    AND c.password_changed_at=a.credential_version AND sha256(convert_to(lower(u.email),'UTF8'))=a.email_digest) THEN
   IF p_stage='FIRST' AND a.first_officer IS NULL AND a.expires_at>v_now THEN
    UPDATE public.authentication_assisted_recovery_requests SET first_officer=p_actor,
     first_reference=p_reference,first_approved_at=v_now WHERE request_id=p_request;
    v_ok:=true;
   ELSIF p_stage='SECOND' AND a.first_officer IS NOT NULL AND a.first_officer<>p_actor
    AND a.first_approved_at+interval '15 minutes'>v_now
    AND public.epms_assisted_recovery_officer(a.first_officer,v_target) THEN
    UPDATE public.authentication_assisted_recovery_requests SET second_officer=p_actor,
     second_reference=p_reference,second_approved_at=v_now WHERE request_id=p_request;
    v_ok:=true;
   END IF;
  END IF;
 END IF;
 INSERT INTO public.authentication_security_events(event_type,target_user_id,actor_user_id,correlation_id,reason,outcome)
 VALUES(CASE WHEN v_ok AND p_stage='FIRST' THEN 'PASSWORD_RECOVERY_ASSISTANCE_REQUESTED'
             WHEN v_ok THEN 'PASSWORD_RECOVERY_APPROVED' ELSE 'PASSWORD_RECOVERY_REJECTED' END,
  v_target,p_actor,p_request,CASE WHEN v_ok AND p_stage='FIRST' THEN 'AWAITING_SECOND_APPROVAL'
    WHEN v_ok THEN 'STAGED_APPROVAL_NO_CREDENTIAL' ELSE 'STAGED_APPROVAL_DENIED' END,
  CASE WHEN v_ok THEN 'ACCEPTED' ELSE 'REJECTED' END);
 RETURN v_ok;
END $$;
ALTER FUNCTION public.epms_assisted_recovery_queue(uuid) OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_assisted_recovery_authorize(uuid,uuid,text,text,boolean) OWNER TO epms_auth_function_owner;
REVOKE ALL ON FUNCTION public.epms_assisted_recovery_queue(uuid),public.epms_assisted_recovery_authorize(uuid,uuid,text,text,boolean)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
-- No runtime grant until credential issuance is integrated atomically with second approval.

CREATE OR REPLACE FUNCTION public.epms_assisted_recovery_request_notice() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 INSERT INTO public.authentication_recovery_notices(event_id,recipient_id,event_type,owner_notice)
 SELECT NEW.event_id,u.user_id,NEW.event_type,false FROM public.users u
 WHERE public.epms_assisted_recovery_officer(u.user_id,NEW.target_user_id)
 AND (NEW.actor_user_id IS NULL OR u.user_id<>NEW.actor_user_id)
 ON CONFLICT(event_id,recipient_id) DO NOTHING;
 RETURN NEW;
END $$;

-- The restricted authentication function owner needs only these audit fields to recheck
-- assisted-notice eligibility. Preserve the existing INSERT-only access to all other fields.
GRANT SELECT (event_id, correlation_id, reason) ON public.authentication_security_events
 TO epms_auth_function_owner;

CREATE OR REPLACE FUNCTION public.epms_recovery_notice_claim()
RETURNS TABLE(notice_id uuid,lease_id uuid,event_id uuid,event_type text,email text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE n public.authentication_recovery_notices%ROWTYPE; v_email text; v_lease uuid;
BEGIN
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 SELECT q.* INTO n FROM public.authentication_recovery_notices q
 WHERE q.delivered_at IS NULL AND q.cancelled_at IS NULL AND q.next_attempt_at<=clock_timestamp()
 AND (q.lease_until IS NULL OR q.lease_until<=clock_timestamp())
 ORDER BY q.next_attempt_at,q.notice_id LIMIT 1 FOR UPDATE SKIP LOCKED;
 IF NOT FOUND THEN RETURN; END IF;
 SELECT u.email INTO v_email FROM public.users u JOIN public.organizations o USING(organization_id)
 JOIN public.account_types a USING(account_type_id)
 WHERE u.user_id=n.recipient_id AND u.is_active AND NOT u.is_archived AND o.is_active AND a.code='HUMAN'
 AND (CASE WHEN n.event_type='PASSWORD_RECOVERY_ASSISTANCE_REQUESTED' THEN EXISTS (
 SELECT 1 FROM public.authentication_security_events e
 JOIN public.authentication_assisted_recovery_requests r ON r.request_id=e.correlation_id
 WHERE e.event_id=n.event_id AND r.second_officer IS NULL
 AND public.epms_assisted_recovery_officer(u.user_id,r.target_user_id)
 AND ((e.reason='AWAITING_FIRST_APPROVAL' AND r.first_officer IS NULL AND r.expires_at>clock_timestamp())
 OR (e.reason='AWAITING_SECOND_APPROVAL' AND r.first_officer<>u.user_id
 AND public.epms_assisted_recovery_officer(r.first_officer,r.target_user_id)
 AND r.first_approved_at+interval '15 minutes'>clock_timestamp())))
 ELSE n.owner_notice OR u.user_id IN (SELECT user_id FROM public.epms_recovery_security_recipients()) END);
 IF v_email IS NULL THEN
  UPDATE public.authentication_recovery_notices q SET cancelled_at=clock_timestamp(),lease_id=NULL,lease_until=NULL
  WHERE q.notice_id=n.notice_id;
  RETURN;
 END IF;
 v_lease:=uuidv7();
 UPDATE public.authentication_recovery_notices q SET lease_id=v_lease,
 lease_until=clock_timestamp()+interval '2 minutes',attempts=q.attempts+1 WHERE q.notice_id=n.notice_id;
 RETURN QUERY SELECT n.notice_id,v_lease,n.event_id,n.event_type,v_email;
END $$;


CREATE OR REPLACE FUNCTION public.epms_assisted_recovery_request(p_email text,p_hmac text,p_source text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user uuid; v_now timestamptz; v_version timestamptz; v_email text;
 v_count integer; v_request uuid;
BEGIN
 IF p_email IS NULL OR length(p_email) NOT BETWEEN 1 AND 320 OR p_email<>lower(btrim(p_email))
 OR p_hmac IS NULL OR p_hmac !~ '^[0-9a-f]{64}$'
 OR p_source IS NULL OR p_source !~ '^[0-9a-f]{64}$' THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid recovery request';
 END IF;
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_hmac,823145));
 SELECT u.user_id INTO v_user FROM public.users u WHERE lower(u.email)=p_email;
 IF v_user IS NOT NULL THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text,82302026));
 END IF;
 v_now:=clock_timestamp();
 SELECT count(*)::integer INTO v_count FROM public.authentication_recovery_requests r
 WHERE (r.account_lookup_hmac=p_hmac OR (v_user IS NOT NULL AND r.target_user_id=v_user))
 AND r.requested_at>v_now-interval '15 minutes';
 INSERT INTO public.authentication_recovery_requests(account_lookup_hmac,target_user_id,requested_at)
 VALUES(p_hmac,v_user,v_now);
 IF v_user IS NOT NULL AND v_count<3 THEN
  SELECT u.email,c.password_changed_at INTO v_email,v_version
  FROM public.users u JOIN public.user_credentials c USING(user_id)
  JOIN public.account_types t USING(account_type_id) JOIN public.organizations o USING(organization_id)
  WHERE u.user_id=v_user AND lower(u.email)=p_email AND u.is_active AND NOT u.is_archived
  AND o.is_active AND t.code='HUMAN' AND c.password_algorithm_code='ARGON2ID'
  AND NOT c.login_admin_unlock_required;
  IF FOUND AND NOT EXISTS(SELECT 1 FROM public.authentication_assisted_recovery_requests a
      WHERE a.target_user_id=v_user AND a.second_officer IS NULL
      AND a.credential_version=v_version
      AND COALESCE(a.first_approved_at+interval '15 minutes',a.expires_at)>v_now) THEN
   INSERT INTO public.authentication_assisted_recovery_requests(target_user_id,account_lookup_hmac,
     credential_version,email_digest,requested_at,expires_at)
   VALUES(v_user,p_hmac,v_version,sha256(convert_to(lower(v_email),'UTF8')),v_now,v_now+interval '15 minutes')
   RETURNING request_id INTO v_request;
  END IF;
 END IF;
 INSERT INTO public.authentication_security_events(event_type,target_user_id,account_lookup_hmac,source_ip_hmac,
   correlation_id,reason,outcome)
 VALUES(CASE WHEN v_request IS NOT NULL THEN 'PASSWORD_RECOVERY_ASSISTANCE_REQUESTED'
             WHEN v_count>=3 THEN 'PASSWORD_RECOVERY_PRIORITY' ELSE 'PASSWORD_RECOVERY_REJECTED' END,
   v_user,p_hmac,p_source,v_request,
   CASE WHEN v_request IS NOT NULL THEN 'AWAITING_FIRST_APPROVAL'
        WHEN v_count>=3 THEN 'ASSISTANCE_RATE_LIMIT' ELSE 'ASSISTANCE_REQUEST_NOT_CREATED' END,
   CASE WHEN v_request IS NOT NULL THEN 'ACCEPTED' ELSE 'REJECTED' END);
 RETURN v_request IS NOT NULL;
END $$;

-- Atomic temporary credential lifecycle. V148 remains unapplied in persistent environments.
-- A separate recovery state disables ordinary login and token/session registration.
ALTER TABLE public.user_credentials DROP CONSTRAINT ck_credential_screening_status;
ALTER TABLE public.user_credentials ADD CONSTRAINT ck_credential_screening_status
 CHECK (screening_status IN ('VERIFIED','PENDING_VERIFICATION','CHANGE_REQUIRED','EXPIRED','RECOVERY_REQUIRED'));
GRANT UPDATE (screening_status,password_changed_at,must_change_password,updated_at,version,
 provisional_issued_at,provisional_expires_at,screening_digest_ciphertext,screening_digest_key_id,
 screening_outage_id,screening_retry_attempts,next_screening_retry_at,screening_claim_token,screening_claim_expires_at)
 ON public.user_credentials TO epms_auth_function_owner;

CREATE TABLE public.authentication_assisted_credentials (
 request_id uuid PRIMARY KEY REFERENCES public.authentication_assisted_recovery_requests(request_id),
 target_user_id uuid NOT NULL REFERENCES public.users(user_id),
 credential_version timestamptz NOT NULL,
 issued_at timestamptz NOT NULL,
 expires_at timestamptz NOT NULL CHECK(expires_at=issued_at+interval '3 minutes'),
 temporary_hash varchar(500) CHECK(temporary_hash IS NULL OR temporary_hash LIKE '$argon2id$%'),
 failed_attempts integer NOT NULL DEFAULT 0 CHECK(failed_attempts BETWEEN 0 AND 3),
 consumed_at timestamptz,
 session_hash bytea UNIQUE CHECK(session_hash IS NULL OR octet_length(session_hash)=32),
 session_expires_at timestamptz,
 completed_at timestamptz,
 invalidated_at timestamptz,
 CHECK((consumed_at IS NULL AND session_expires_at IS NULL) OR
 (consumed_at IS NOT NULL AND consumed_at>=issued_at AND consumed_at<expires_at
 AND session_expires_at=consumed_at+interval '5 minutes')),
 CHECK(temporary_hash IS NULL OR (consumed_at IS NULL AND invalidated_at IS NULL AND failed_attempts<3)),
 CHECK(session_hash IS NULL OR (consumed_at IS NOT NULL AND completed_at IS NULL AND invalidated_at IS NULL)),
 CHECK(completed_at IS NULL OR (consumed_at IS NOT NULL AND completed_at>=consumed_at
 AND completed_at<session_expires_at AND session_hash IS NULL)),
 CHECK(invalidated_at IS NULL OR (temporary_hash IS NULL AND session_hash IS NULL))
);
CREATE UNIQUE INDEX idx_assisted_current_credential ON public.authentication_assisted_credentials(target_user_id)
 WHERE completed_at IS NULL AND invalidated_at IS NULL;
REVOKE ALL ON public.authentication_assisted_credentials
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT,UPDATE ON public.authentication_assisted_credentials TO epms_auth_function_owner;

-- Called only by the trusted backend. The raw password never enters SQL.
CREATE FUNCTION public.epms_assisted_issue(p_actor uuid,p_request uuid,p_reference text,p_verified boolean,p_hash text)
RETURNS timestamptz LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_target uuid; v_now timestamptz; v_session uuid; v_version timestamptz;
BEGIN
 IF p_hash IS NULL OR length(p_hash)>500 OR p_hash NOT LIKE '$argon2id$%' THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid temporary credential hash';
 END IF;
 -- The existing approval function takes the shared RBAC and per-target locks and revalidates both officers.
 IF NOT public.epms_assisted_recovery_authorize(p_actor,p_request,'SECOND',p_reference,p_verified) THEN
  RETURN NULL;
 END IF;
 SELECT target_user_id INTO STRICT v_target FROM public.authentication_assisted_recovery_requests
 WHERE request_id=p_request;
 v_now:=clock_timestamp();
 UPDATE public.authentication_assisted_credentials SET invalidated_at=v_now,temporary_hash=NULL,session_hash=NULL
 WHERE target_user_id=v_target AND completed_at IS NULL AND invalidated_at IS NULL;
 -- Keep the previous hash only for permanent-password reuse detection; no ordinary authentication can use it.
 UPDATE public.user_credentials SET screening_status='RECOVERY_REQUIRED',must_change_password=true,
  password_changed_at=greatest(v_now,password_changed_at+interval '1 microsecond'),updated_at=v_now,version=version+1,
  provisional_issued_at=NULL,provisional_expires_at=NULL,screening_digest_ciphertext=NULL,screening_digest_key_id=NULL,
  screening_outage_id=NULL,screening_retry_attempts=0,next_screening_retry_at=NULL,
  screening_claim_token=NULL,screening_claim_expires_at=NULL
 WHERE user_id=v_target AND NOT login_admin_unlock_required
 RETURNING password_changed_at INTO STRICT v_version;
 UPDATE public.authentication_recovery_requests SET consumed_at=v_now
 WHERE target_user_id=v_target AND token_hash IS NOT NULL AND consumed_at IS NULL;
 FOR v_session IN SELECT session_id FROM public.user_auth_sessions
  WHERE user_id=v_target AND revoked_at IS NULL ORDER BY session_id LOOP
  PERFORM public.epms_auth_revoke_internal(v_session,'PASSWORD_CHANGED');
 END LOOP;
 v_now:=clock_timestamp();
 INSERT INTO public.authentication_assisted_credentials(request_id,target_user_id,credential_version,
  issued_at,expires_at,temporary_hash)
 VALUES(p_request,v_target,v_version,v_now,v_now+interval '3 minutes',p_hash);
 INSERT INTO public.authentication_security_events(event_type,target_user_id,actor_user_id,correlation_id,reason,outcome)
 VALUES('PASSWORD_RECOVERY_APPROVED',v_target,p_actor,p_request,'TEMPORARY_CREDENTIAL_ISSUED','ACCEPTED');
 RETURN v_now+interval '3 minutes';
END $$;

-- Internal eligibility predicate: email/version/status and both officers remain current.
CREATE FUNCTION public.epms_assisted_credential_eligible(p_request uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.authentication_assisted_credentials t
 JOIN public.authentication_assisted_recovery_requests a USING(request_id,target_user_id)
 JOIN public.users u ON u.user_id=t.target_user_id JOIN public.user_credentials c ON c.user_id=u.user_id
 JOIN public.organizations o ON o.organization_id=u.organization_id
 JOIN public.account_types k ON k.account_type_id=u.account_type_id
 WHERE t.request_id=p_request AND t.invalidated_at IS NULL AND t.completed_at IS NULL
 AND u.is_active AND NOT u.is_archived AND o.is_active AND k.code='HUMAN'
 AND c.password_algorithm_code='ARGON2ID' AND c.screening_status='RECOVERY_REQUIRED'
 AND c.password_changed_at=t.credential_version AND NOT c.login_admin_unlock_required
 AND sha256(convert_to(lower(u.email),'UTF8'))=a.email_digest
 AND public.epms_assisted_recovery_officer(a.first_officer,t.target_user_id)
 AND public.epms_assisted_recovery_officer(a.second_officer,t.target_user_id));
$$;

-- Lookup and finish must execute in ONE application transaction. Both acquire the same per-account lock.
-- No hash leaves the trusted backend. An absent/expired credential gives the same generic login failure.
CREATE FUNCTION public.epms_assisted_attempt(p_email text)
RETURNS TABLE(request_id uuid,temporary_hash text) LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_target uuid; t public.authentication_assisted_credentials%ROWTYPE; v_now timestamptz;
BEGIN
 IF p_email IS NULL OR length(p_email) NOT BETWEEN 1 AND 320 OR p_email<>lower(btrim(p_email)) THEN RETURN; END IF;
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 SELECT u.user_id INTO v_target FROM public.users u WHERE lower(u.email)=p_email;
 IF v_target IS NULL THEN RETURN; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(v_target::text,82302026));
 SELECT * INTO t FROM public.authentication_assisted_credentials c
 WHERE c.target_user_id=v_target AND c.completed_at IS NULL AND c.invalidated_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RETURN; END IF;
 v_now:=clock_timestamp();
 IF t.consumed_at IS NOT NULL THEN RETURN; END IF;
 IF t.expires_at<=v_now OR NOT public.epms_assisted_credential_eligible(t.request_id) THEN
  UPDATE public.authentication_assisted_credentials c SET invalidated_at=v_now,temporary_hash=NULL,session_hash=NULL
  WHERE c.request_id=t.request_id;
  INSERT INTO public.authentication_security_events(event_type,target_user_id,correlation_id,reason,outcome)
  VALUES('PASSWORD_RECOVERY_EXPIRED',v_target,t.request_id,'TEMPORARY_CREDENTIAL_UNAVAILABLE','REJECTED');
  RETURN;
 END IF;
 IF t.failed_attempts<3 AND t.temporary_hash IS NOT NULL THEN
  RETURN QUERY SELECT t.request_id,t.temporary_hash::text;
 END IF;
END $$;

CREATE FUNCTION public.epms_assisted_claim(p_request uuid,p_match boolean,p_session_hash bytea)
RETURNS timestamptz LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_target uuid; t public.authentication_assisted_credentials%ROWTYPE; v_now timestamptz;
BEGIN
 IF p_session_hash IS NULL OR octet_length(p_session_hash)<>32 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid restricted session digest';
 END IF;
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 SELECT target_user_id INTO v_target FROM public.authentication_assisted_credentials WHERE request_id=p_request;
 IF v_target IS NULL THEN RETURN NULL; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(v_target::text,82302026));
 SELECT * INTO t FROM public.authentication_assisted_credentials WHERE request_id=p_request FOR UPDATE;
 v_now:=clock_timestamp();
 IF t.consumed_at IS NOT NULL OR t.invalidated_at IS NOT NULL OR t.temporary_hash IS NULL
 OR t.failed_attempts>=3 OR t.completed_at IS NOT NULL THEN RETURN NULL; END IF;
 IF t.expires_at<=v_now OR NOT public.epms_assisted_credential_eligible(p_request) THEN
  UPDATE public.authentication_assisted_credentials SET invalidated_at=v_now,temporary_hash=NULL,session_hash=NULL
  WHERE request_id=p_request;
  INSERT INTO public.authentication_security_events(event_type,target_user_id,correlation_id,reason,outcome)
  VALUES('PASSWORD_RECOVERY_EXPIRED',v_target,p_request,'TEMPORARY_CREDENTIAL_UNAVAILABLE','REJECTED');
  RETURN NULL;
 END IF;
 IF p_match IS NOT TRUE THEN
  UPDATE public.authentication_assisted_credentials SET failed_attempts=failed_attempts+1,
   temporary_hash=CASE WHEN failed_attempts=2 THEN NULL ELSE temporary_hash END,
   invalidated_at=CASE WHEN failed_attempts=2 THEN v_now ELSE NULL END
  WHERE request_id=p_request;
  INSERT INTO public.authentication_security_events(event_type,target_user_id,correlation_id,reason,outcome)
  VALUES('PASSWORD_RECOVERY_REJECTED',v_target,p_request,
   CASE WHEN t.failed_attempts=2 THEN 'TEMPORARY_ATTEMPTS_EXHAUSTED' ELSE 'TEMPORARY_PASSWORD_INCORRECT' END,'REJECTED');
  RETURN NULL;
 END IF;
 UPDATE public.authentication_assisted_credentials SET consumed_at=v_now,temporary_hash=NULL,
  session_hash=p_session_hash,session_expires_at=v_now+interval '5 minutes' WHERE request_id=p_request;
 INSERT INTO public.authentication_security_events(event_type,target_user_id,correlation_id,reason,outcome)
 VALUES('LOGIN_SUCCEEDED',v_target,p_request,'RESTRICTED_RECOVERY_AUTHENTICATED','ACCEPTED');
 RETURN v_now+interval '5 minutes';
END $$;

-- A successful claim creates a restricted recovery capability, not a normal application session.
CREATE FUNCTION public.epms_assisted_session(p_digest bytea,p_complete boolean)
RETURNS TABLE(user_id uuid,expires_at timestamptz) LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_target uuid; t public.authentication_assisted_credentials%ROWTYPE; v_now timestamptz;
BEGIN
 IF p_digest IS NULL OR octet_length(p_digest)<>32 THEN RETURN; END IF;
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 SELECT c.target_user_id INTO v_target FROM public.authentication_assisted_credentials c WHERE c.session_hash=p_digest;
 IF v_target IS NULL THEN RETURN; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(v_target::text,82302026));
 SELECT * INTO t FROM public.authentication_assisted_credentials c WHERE c.session_hash=p_digest FOR UPDATE;
 IF NOT FOUND THEN RETURN; END IF;
 v_now:=clock_timestamp();
 IF t.session_expires_at<=v_now OR NOT public.epms_assisted_credential_eligible(t.request_id) THEN
  UPDATE public.authentication_assisted_credentials c SET invalidated_at=v_now,session_hash=NULL,temporary_hash=NULL
  WHERE c.request_id=t.request_id;
  INSERT INTO public.authentication_security_events(event_type,target_user_id,correlation_id,reason,outcome)
  VALUES('PASSWORD_RECOVERY_EXPIRED',v_target,t.request_id,'RESTRICTED_SESSION_UNAVAILABLE','REJECTED');
  RETURN;
 END IF;
 IF p_complete IS TRUE THEN
  -- Must run in the same transaction as permanent password persistence and mandatory audit.
  UPDATE public.authentication_assisted_credentials c SET completed_at=v_now,session_hash=NULL
  WHERE c.request_id=t.request_id;
 END IF;
 RETURN QUERY SELECT v_target,t.session_expires_at;
END $$;

ALTER FUNCTION public.epms_assisted_issue(uuid,uuid,text,boolean,text) OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_assisted_credential_eligible(uuid) OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_assisted_attempt(text) OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_assisted_claim(uuid,boolean,bytea) OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_assisted_session(bytea,boolean) OWNER TO epms_auth_function_owner;
REVOKE ALL ON FUNCTION public.epms_assisted_issue(uuid,uuid,text,boolean,text),
 public.epms_assisted_credential_eligible(uuid),public.epms_assisted_attempt(text),
 public.epms_assisted_claim(uuid,boolean,bytea),public.epms_assisted_session(bytea,boolean)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
-- Runtime boundary: first approval cannot issue credentials; second approval must be atomic with issuance.
CREATE FUNCTION public.epms_assisted_first(p_actor uuid,p_request uuid,p_reference text,p_verified boolean)
RETURNS boolean LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_assisted_recovery_authorize(p_actor,p_request,'FIRST',p_reference,p_verified);
$$;
ALTER FUNCTION public.epms_assisted_first(uuid,uuid,text,boolean) OWNER TO epms_auth_function_owner;
REVOKE ALL ON FUNCTION public.epms_assisted_first(uuid,uuid,text,boolean)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE FUNCTION public.epms_assisted_officer_available(p_actor uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
 JOIN public.security_role_permissions rp USING(role_id) JOIN public.security_permissions p USING(permission_id)
 JOIN public.users u ON u.user_id=a.user_id JOIN public.organizations o ON o.organization_id=u.organization_id
 JOIN public.account_types t ON t.account_type_id=u.account_type_id
 WHERE a.user_id=p_actor AND u.is_active AND NOT u.is_archived AND o.is_active AND t.code='HUMAN'
 AND r.is_active AND p.is_active AND p.code='PASSWORD_RECOVERY_ADMIN_ASSIST'
 AND r.code IN ('SYSTEM_ADMIN','ORG_ADMIN','CYBERSECURITY') AND a.revoked_at IS NULL
 AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()));
$$;
ALTER FUNCTION public.epms_assisted_officer_available(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_assisted_officer_available(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_assisted_officer_available(uuid) TO epms_app;
GRANT EXECUTE ON FUNCTION public.epms_assisted_first(uuid,uuid,text,boolean),
 public.epms_assisted_recovery_queue(uuid),public.epms_assisted_issue(uuid,uuid,text,boolean,text),
 public.epms_assisted_attempt(text),public.epms_assisted_claim(uuid,boolean,bytea),
 public.epms_assisted_session(bytea,boolean) TO epms_app;
-- Never expose the raw staged authorization or direct table reads.


CREATE OR REPLACE FUNCTION public.epms_recovery_notice_enqueue() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_count integer; v_owner uuid;
BEGIN
 IF NEW.reason='STAGED_APPROVAL_NO_CREDENTIAL' THEN RETURN NEW; END IF;
 IF NEW.event_type IN ('PASSWORD_RECOVERY_COMPLETED','PASSWORD_RECOVERY_ADMIN_ASSISTED',
  'PASSWORD_RECOVERY_EMERGENCY','PASSWORD_RECOVERY_APPROVED') THEN
  v_owner:=NEW.target_user_id;
 ELSE
  -- Suppress the ordinary request event when a separate privileged event follows it.
  IF NEW.event_type<>'PASSWORD_RECOVERY_PRIVILEGED' AND NEW.target_user_id IS NOT NULL
   AND public.epms_recovery_is_privileged(NEW.target_user_id)
   AND NEW.reason<>'ASSISTANCE_RATE_LIMIT' THEN RETURN NEW; END IF;
  SELECT count(*)::integer INTO v_count FROM public.authentication_recovery_requests r
  WHERE (r.account_lookup_hmac=NEW.account_lookup_hmac OR
      (NEW.target_user_id IS NOT NULL AND r.target_user_id=NEW.target_user_id))
    AND r.requested_at>clock_timestamp()-interval '15 minutes';
  IF v_count>4 THEN RETURN NEW; END IF;
 END IF;
 INSERT INTO public.authentication_recovery_notices(event_id,recipient_id,event_type,owner_notice)
 SELECT NEW.event_id,u.user_id,NEW.event_type,COALESCE(u.user_id=v_owner,false)
 FROM public.users u JOIN public.organizations o USING(organization_id)
 JOIN public.account_types a USING(account_type_id)
 WHERE u.is_active AND NOT u.is_archived AND o.is_active AND a.code='HUMAN'
 AND (u.user_id=v_owner OR u.user_id IN (SELECT user_id FROM public.epms_recovery_security_recipients()))
 ON CONFLICT(event_id,recipient_id) DO NOTHING;
 RETURN NEW;
END $$;
