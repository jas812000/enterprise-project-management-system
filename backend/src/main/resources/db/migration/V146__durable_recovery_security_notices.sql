-- Durable, secret-free security notification outbox. Recovery links are never queued here.
CREATE TABLE public.authentication_recovery_notices (
    notice_id uuid PRIMARY KEY DEFAULT uuidv7(),
    event_id uuid NOT NULL REFERENCES public.authentication_security_events(event_id),
    recipient_id uuid NOT NULL REFERENCES public.users(user_id),
    event_type text NOT NULL CHECK (event_type IN ('PASSWORD_RECOVERY_REQUESTED',
        'PASSWORD_RECOVERY_REPEATED','PASSWORD_RECOVERY_PRIORITY','PASSWORD_RECOVERY_PRIVILEGED',
        'PASSWORD_RECOVERY_COMPLETED')),
    owner_notice boolean NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    next_attempt_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    attempts integer NOT NULL DEFAULT 0 CHECK (attempts>=0),
    lease_id uuid,
    lease_until timestamptz,
    delivered_at timestamptz,
    cancelled_at timestamptz,
    UNIQUE(event_id,recipient_id),
    CHECK ((lease_id IS NULL)=(lease_until IS NULL)),
    CHECK (delivered_at IS NULL OR cancelled_at IS NULL)
);
CREATE INDEX idx_recovery_notice_pending ON public.authentication_recovery_notices(next_attempt_at,notice_id)
 WHERE delivered_at IS NULL AND cancelled_at IS NULL;
REVOKE ALL ON public.authentication_recovery_notices
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT,UPDATE ON public.authentication_recovery_notices TO epms_auth_function_owner;

-- Queue in the same transaction as the immutable audit event. No SMTP side effect before commit.
CREATE FUNCTION public.epms_recovery_notice_enqueue() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_count integer; v_owner uuid;
BEGIN
 IF NEW.event_type='PASSWORD_RECOVERY_COMPLETED' THEN
  v_owner:=NEW.target_user_id;
 ELSE
  -- Suppress the ordinary request event when a separate privileged event follows it.
  IF NEW.event_type<>'PASSWORD_RECOVERY_PRIVILEGED' AND NEW.target_user_id IS NOT NULL
   AND public.epms_recovery_is_privileged(NEW.target_user_id) THEN RETURN NEW; END IF;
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
CREATE TRIGGER trg_recovery_notice_enqueue AFTER INSERT ON public.authentication_security_events
 FOR EACH ROW WHEN (NEW.event_type IN ('PASSWORD_RECOVERY_REQUESTED','PASSWORD_RECOVERY_REPEATED',
 'PASSWORD_RECOVERY_PRIORITY','PASSWORD_RECOVERY_PRIVILEGED','PASSWORD_RECOVERY_COMPLETED'))
 EXECUTE FUNCTION public.epms_recovery_notice_enqueue();

-- A single bounded claim; lease fencing prevents stale workers from acknowledging newer claims.
CREATE FUNCTION public.epms_recovery_notice_claim()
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
 AND (n.owner_notice OR u.user_id IN (SELECT user_id FROM public.epms_recovery_security_recipients()));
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

CREATE FUNCTION public.epms_recovery_notice_finish(p_notice uuid,p_lease uuid,p_delivered boolean) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE n public.authentication_recovery_notices%ROWTYPE;
BEGIN
 IF p_delivered IS NULL THEN RETURN false; END IF;
 SELECT q.* INTO n FROM public.authentication_recovery_notices q
 WHERE q.notice_id=p_notice AND q.lease_id=p_lease AND q.lease_until>clock_timestamp()
 AND q.delivered_at IS NULL AND q.cancelled_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RETURN false; END IF;
 IF p_delivered THEN
  UPDATE public.authentication_recovery_notices SET delivered_at=clock_timestamp(),lease_id=NULL,lease_until=NULL
  WHERE notice_id=p_notice;
 ELSE
  UPDATE public.authentication_recovery_notices SET lease_id=NULL,lease_until=NULL,
   next_attempt_at=clock_timestamp()+make_interval(mins=>LEAST(60,1 << LEAST(n.attempts-1,6)))
  WHERE notice_id=p_notice;
  INSERT INTO public.authentication_security_events(event_type,target_user_id,correlation_id,reason,outcome)
  VALUES('PASSWORD_RECOVERY_DELIVERY_FAILED',n.recipient_id,n.event_id,'SECURITY_NOTIFICATION_FAILED','REJECTED');
 END IF;
 RETURN true;
END $$;
ALTER FUNCTION public.epms_recovery_notice_enqueue() OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_recovery_notice_claim() OWNER TO epms_auth_function_owner;
ALTER FUNCTION public.epms_recovery_notice_finish(uuid,uuid,boolean) OWNER TO epms_auth_function_owner;
REVOKE ALL ON FUNCTION public.epms_recovery_notice_enqueue(),public.epms_recovery_notice_claim(),
 public.epms_recovery_notice_finish(uuid,uuid,boolean)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_recovery_notice_claim(),public.epms_recovery_notice_finish(uuid,uuid,boolean)
 TO epms_app;
