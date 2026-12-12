-- Two-person, identity-verified assisted recovery. Never issue a privileged email-only reset.
SELECT pg_advisory_xact_lock(1832,12);
INSERT INTO public.security_permissions(code,description)
VALUES ('PASSWORD_RECOVERY_ADMIN_ASSIST','Initiate and independently authorize verified account recovery');
INSERT INTO public.security_role_permissions(role_id,permission_id)
SELECT r.role_id,p.permission_id FROM public.security_roles r CROSS JOIN public.security_permissions p
WHERE r.code IN ('SYSTEM_ADMIN','CYBERSECURITY') AND p.code='PASSWORD_RECOVERY_ADMIN_ASSIST';

CREATE FUNCTION public.epms_recovery_assistance_allowed(p_actor uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.security_user_roles a
 JOIN public.security_roles r ON r.role_id=a.role_id AND r.is_active
 JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
 JOIN public.security_permissions p ON p.permission_id=rp.permission_id AND p.is_active
 JOIN public.users u ON u.user_id=a.user_id AND u.is_active AND NOT u.is_archived
 JOIN public.account_types t ON t.account_type_id=u.account_type_id AND t.code='HUMAN'
 WHERE a.user_id=p_actor AND r.code IN ('SYSTEM_ADMIN','CYBERSECURITY')
 AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
 AND p.code='PASSWORD_RECOVERY_ADMIN_ASSIST');
$$;
CREATE FUNCTION public.epms_recovery_is_system_admin(p_user uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
 WHERE a.user_id=p_user AND r.code='SYSTEM_ADMIN' AND r.is_active AND a.revoked_at IS NULL
 AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()));
$$;
ALTER FUNCTION public.epms_recovery_assistance_allowed(uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_recovery_is_system_admin(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_recovery_assistance_allowed(uuid),public.epms_recovery_is_system_admin(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_recovery_assistance_allowed(uuid),public.epms_recovery_is_system_admin(uuid)
 TO epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_recovery_assistance_allowed(uuid) TO epms_app;

CREATE TABLE public.authentication_recovery_assistance (
 case_id uuid PRIMARY KEY DEFAULT uuidv7(),
 target_user_id uuid NOT NULL REFERENCES public.users(user_id),
 initiator_id uuid NOT NULL REFERENCES public.users(user_id),
 mode text NOT NULL CHECK(mode IN ('ADMIN_ASSISTED','EMERGENCY')),
 verification_reference varchar(80) NOT NULL CHECK(verification_reference ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,79}$'),
 account_lookup_hmac varchar(64) NOT NULL CHECK(account_lookup_hmac ~ '^[0-9a-f]{64}$'),
 credential_version timestamptz NOT NULL,
 email_digest bytea NOT NULL CHECK(octet_length(email_digest)=32),
 initiated_at timestamptz NOT NULL,
 expires_at timestamptz NOT NULL CHECK(expires_at=initiated_at+interval '15 minutes'),
 approver_id uuid REFERENCES public.users(user_id),
 approval_reference varchar(80) CHECK(approval_reference ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,79}$'),
 approved_at timestamptz,
 CHECK(target_user_id<>initiator_id),
 CHECK(approver_id IS NULL OR (approver_id<>initiator_id AND approver_id<>target_user_id)),
 CHECK((approver_id IS NULL AND approval_reference IS NULL AND approved_at IS NULL)
    OR (approver_id IS NOT NULL AND approval_reference IS NOT NULL AND approved_at IS NOT NULL
       AND approved_at>=initiated_at AND approved_at<expires_at))
);
CREATE INDEX idx_recovery_assistance_target ON public.authentication_recovery_assistance(target_user_id,initiated_at);
ALTER TABLE public.authentication_recovery_requests ADD COLUMN assistance_id uuid UNIQUE
 REFERENCES public.authentication_recovery_assistance(case_id);
ALTER TABLE public.authentication_recovery_requests ADD CONSTRAINT ck_recovery_assistance_token
 CHECK(assistance_id IS NULL OR token_hash IS NOT NULL);
REVOKE ALL ON public.authentication_recovery_assistance
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT,UPDATE ON public.authentication_recovery_assistance TO epms_auth_function_owner;

-- The actor is bound by the authenticated HTTP session in the trusted application.
-- Each participant independently verifies identity through an approved external channel.
-- Only a non-secret case/ticket reference and an affirmative attestation are retained.
CREATE FUNCTION public.epms_recovery_assistance_start(p_actor uuid,p_email text,p_hmac text,
 p_mode text,p_reference text,p_verified boolean) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user uuid; v_case uuid; v_version timestamptz; v_email text; v_now timestamptz;
BEGIN
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 IF public.epms_recovery_assistance_allowed(p_actor) AND p_verified IS TRUE
 AND p_email IS NOT NULL AND length(p_email) BETWEEN 1 AND 320 AND p_email=lower(btrim(p_email))
 AND p_hmac ~ '^[0-9a-f]{64}$' AND p_mode IN ('ADMIN_ASSISTED','EMERGENCY')
 AND p_reference ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,79}$' THEN
  SELECT u.user_id INTO v_user FROM public.users u WHERE lower(u.email)=p_email;
  IF v_user IS NOT NULL AND v_user<>p_actor THEN
   PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text,82302026));
   SELECT u.email,c.password_changed_at INTO v_email,v_version
   FROM public.users u JOIN public.user_credentials c USING(user_id)
   JOIN public.account_types t USING(account_type_id) JOIN public.organizations o USING(organization_id)
   WHERE u.user_id=v_user AND lower(u.email)=p_email AND u.is_active AND NOT u.is_archived AND o.is_active
   AND t.code='HUMAN' AND c.password_algorithm_code='ARGON2ID' AND NOT c.login_admin_unlock_required;
   v_now:=clock_timestamp();
   IF FOUND AND (p_mode='ADMIN_ASSISTED' OR public.epms_recovery_is_system_admin(v_user))
   AND NOT EXISTS (SELECT 1 FROM public.authentication_recovery_assistance a
       WHERE a.target_user_id=v_user AND a.approved_at IS NULL AND a.expires_at>v_now) THEN
    INSERT INTO public.authentication_recovery_assistance(target_user_id,initiator_id,mode,
       verification_reference,account_lookup_hmac,credential_version,email_digest,initiated_at,expires_at)
    VALUES(v_user,p_actor,p_mode,p_reference,p_hmac,v_version,sha256(convert_to(lower(v_email),'UTF8')),
       v_now,v_now+interval '15 minutes') RETURNING case_id INTO v_case;
   END IF;
  END IF;
 END IF;
 INSERT INTO public.authentication_security_events(event_type,target_user_id,actor_user_id,correlation_id,reason,outcome)
 VALUES(CASE WHEN v_case IS NULL THEN 'PASSWORD_RECOVERY_REJECTED'
             WHEN p_mode='EMERGENCY' THEN 'PASSWORD_RECOVERY_EMERGENCY'
             ELSE 'PASSWORD_RECOVERY_ADMIN_ASSISTED' END,v_user,p_actor,v_case,
        CASE WHEN v_case IS NULL THEN 'ASSISTANCE_START_DENIED' ELSE 'IDENTITY_VERIFIED_PENDING_APPROVAL' END,
        CASE WHEN v_case IS NULL THEN 'REJECTED' ELSE 'ACCEPTED' END);
 RETURN v_case;
END $$;

CREATE FUNCTION public.epms_recovery_assistance_view(p_actor uuid,p_case uuid)
RETURNS TABLE(case_id uuid,target_email text,mode text,expires_at timestamptz,approved boolean,can_approve boolean)
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT a.case_id,u.email::text,a.mode,a.expires_at,a.approved_at IS NOT NULL,
 a.approved_at IS NULL AND a.expires_at>clock_timestamp() AND a.initiator_id<>p_actor
 AND public.epms_recovery_assistance_allowed(a.initiator_id)
 FROM public.authentication_recovery_assistance a JOIN public.users u ON u.user_id=a.target_user_id
 WHERE a.case_id=p_case AND a.target_user_id<>p_actor AND public.epms_recovery_assistance_allowed(p_actor);
$$;

CREATE FUNCTION public.epms_recovery_assistance_approve(p_actor uuid,p_case uuid,p_reference text,
 p_verified boolean,p_hash bytea) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a public.authentication_recovery_assistance%ROWTYPE; v_user uuid; v_email text; v_now timestamptz;
 v_count integer; v_deliver text; v_reason text:='ASSISTANCE_APPROVAL_DENIED'; v_type text:='PASSWORD_RECOVERY_REJECTED';
BEGIN
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 IF public.epms_recovery_assistance_allowed(p_actor) AND p_verified IS TRUE
 AND p_reference ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,79}$' AND octet_length(p_hash)=32 THEN
  SELECT target_user_id INTO v_user FROM public.authentication_recovery_assistance WHERE case_id=p_case;
  IF v_user IS NOT NULL THEN
   PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text,82302026));
   SELECT * INTO a FROM public.authentication_recovery_assistance WHERE case_id=p_case FOR UPDATE;
   v_now:=clock_timestamp();
   IF a.approved_at IS NULL AND a.expires_at>v_now AND p_actor<>a.initiator_id AND p_actor<>a.target_user_id
   AND public.epms_recovery_assistance_allowed(a.initiator_id)
   AND (a.mode='ADMIN_ASSISTED' OR public.epms_recovery_is_system_admin(v_user)) THEN
    SELECT u.email INTO v_email FROM public.users u JOIN public.user_credentials c USING(user_id)
    JOIN public.account_types t USING(account_type_id) JOIN public.organizations o USING(organization_id)
    WHERE u.user_id=v_user AND u.is_active AND NOT u.is_archived AND o.is_active AND t.code='HUMAN'
    AND c.password_algorithm_code='ARGON2ID' AND NOT c.login_admin_unlock_required
    AND c.password_changed_at=a.credential_version AND sha256(convert_to(lower(u.email),'UTF8'))=a.email_digest;
    IF FOUND THEN
     SELECT count(*)::integer+1 INTO v_count FROM public.authentication_recovery_requests r
     WHERE (r.target_user_id=v_user OR r.account_lookup_hmac=a.account_lookup_hmac)
     AND r.requested_at>v_now-interval '15 minutes';
     IF v_count<=3 THEN
      UPDATE public.authentication_recovery_assistance SET approver_id=p_actor,approval_reference=p_reference,
        approved_at=v_now WHERE case_id=p_case;
      INSERT INTO public.authentication_recovery_requests(account_lookup_hmac,target_user_id,requested_at,
       token_hash,expires_at,credential_version,email_digest,assistance_id)
      VALUES(a.account_lookup_hmac,v_user,v_now,p_hash,v_now+interval '5 minutes',a.credential_version,
       a.email_digest,p_case);
      v_deliver:=v_email; v_reason:='INDEPENDENT_VERIFICATION_APPROVED'; v_type:='PASSWORD_RECOVERY_APPROVED';
     ELSE
      INSERT INTO public.authentication_recovery_requests(account_lookup_hmac,target_user_id,requested_at)
      VALUES(a.account_lookup_hmac,v_user,v_now);
      v_reason:='ASSISTANCE_RATE_LIMIT'; v_type:='PASSWORD_RECOVERY_PRIORITY';
     END IF;
    END IF;
   END IF;
  END IF;
 END IF;
 INSERT INTO public.authentication_security_events(event_type,target_user_id,actor_user_id,correlation_id,
  account_lookup_hmac,reason,outcome)
 VALUES(v_type,v_user,p_actor,p_case,a.account_lookup_hmac,v_reason,
  CASE WHEN v_deliver IS NULL THEN 'REJECTED' ELSE 'ACCEPTED' END);
 RETURN v_deliver;
END $$;

-- Current authority is checked again at token consumption. Emergency recovery does not bypass dual control.
CREATE FUNCTION public.epms_recovery_assistance_valid(p_case uuid,p_target uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.authentication_recovery_assistance a
 WHERE a.case_id=p_case AND a.target_user_id=p_target AND a.approved_at IS NOT NULL
 AND a.approved_at<a.expires_at AND a.initiator_id<>a.approver_id
 AND a.initiator_id<>p_target AND a.approver_id<>p_target
 AND public.epms_recovery_assistance_allowed(a.initiator_id)
 AND public.epms_recovery_assistance_allowed(a.approver_id)
 AND (a.mode='ADMIN_ASSISTED' OR public.epms_recovery_is_system_admin(p_target)));
$$;

CREATE OR REPLACE FUNCTION public.epms_recovery_consume(p_hash bytea) RETURNS uuid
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
    IF ((r.assistance_id IS NULL AND NOT public.epms_recovery_is_privileged(v_user))
      OR (r.assistance_id IS NOT NULL AND public.epms_recovery_assistance_valid(r.assistance_id,v_user)))
      AND EXISTS (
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

CREATE FUNCTION public.epms_recovery_completion_reason(p_user uuid,p_hash bytea) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT COALESCE(a.mode,'SELF_SERVICE') FROM public.authentication_recovery_requests r
 LEFT JOIN public.authentication_recovery_assistance a ON a.case_id=r.assistance_id
 WHERE r.target_user_id=p_user AND r.token_hash=p_hash AND r.consumed_at IS NOT NULL;
$$;
ALTER FUNCTION public.epms_recovery_assistance_start(uuid,text,text,text,text,boolean) OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_recovery_assistance_view(uuid,uuid) OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_recovery_assistance_approve(uuid,uuid,text,boolean,bytea) OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_recovery_assistance_valid(uuid,uuid) OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_recovery_completion_reason(uuid,bytea) OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_recovery_consume(bytea) OWNER TO epms_auth_function_owner;
REVOKE ALL ON FUNCTION public.epms_recovery_assistance_start(uuid,text,text,text,text,boolean),
 public.epms_recovery_assistance_view(uuid,uuid),public.epms_recovery_assistance_approve(uuid,uuid,text,boolean,bytea),
 public.epms_recovery_assistance_valid(uuid,uuid),public.epms_recovery_completion_reason(uuid,bytea)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_recovery_assistance_start(uuid,text,text,text,text,boolean),
 public.epms_recovery_assistance_view(uuid,uuid),public.epms_recovery_assistance_approve(uuid,uuid,text,boolean,bytea),
 public.epms_recovery_completion_reason(uuid,bytea) TO epms_app;

-- Queue owner and security notices for assisted recovery, using the existing V146 worker.
ALTER TABLE public.authentication_recovery_notices DROP CONSTRAINT authentication_recovery_notices_event_type_check;
ALTER TABLE public.authentication_recovery_notices ADD CONSTRAINT authentication_recovery_notices_event_type_check
 CHECK(event_type IN ('PASSWORD_RECOVERY_REQUESTED','PASSWORD_RECOVERY_REPEATED','PASSWORD_RECOVERY_PRIORITY',
 'PASSWORD_RECOVERY_PRIVILEGED','PASSWORD_RECOVERY_COMPLETED','PASSWORD_RECOVERY_ADMIN_ASSISTED',
 'PASSWORD_RECOVERY_EMERGENCY','PASSWORD_RECOVERY_APPROVED'));

CREATE OR REPLACE FUNCTION public.epms_recovery_notice_enqueue() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_count integer; v_owner uuid;
BEGIN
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
DROP TRIGGER trg_recovery_notice_enqueue ON public.authentication_security_events;
CREATE TRIGGER trg_recovery_notice_enqueue AFTER INSERT ON public.authentication_security_events
 FOR EACH ROW WHEN (NEW.event_type IN ('PASSWORD_RECOVERY_REQUESTED','PASSWORD_RECOVERY_REPEATED',
 'PASSWORD_RECOVERY_PRIORITY','PASSWORD_RECOVERY_PRIVILEGED','PASSWORD_RECOVERY_COMPLETED',
 'PASSWORD_RECOVERY_ADMIN_ASSISTED','PASSWORD_RECOVERY_EMERGENCY','PASSWORD_RECOVERY_APPROVED'))
 EXECUTE FUNCTION public.epms_recovery_notice_enqueue();

