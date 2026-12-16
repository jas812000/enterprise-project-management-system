-- V160: independent administrative initiation plus authenticated mailbox proof.
CREATE TABLE public.employee_work_email_requests (
 request_id uuid PRIMARY KEY DEFAULT uuidv7(), target_user_id uuid NOT NULL REFERENCES public.users(user_id),
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id), previous_email text NOT NULL, requested_email text NOT NULL,
 token_digest bytea NOT NULL CHECK(octet_length(token_digest)=32), reason text NOT NULL,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(), expires_at timestamptz NOT NULL,
 CHECK(actor_user_id<>target_user_id), CHECK(expires_at>created_at)
);
CREATE TABLE public.employee_work_email_events (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), request_id uuid REFERENCES public.employee_work_email_requests(request_id),
 actor_user_id uuid NOT NULL, target_user_id uuid, operation text NOT NULL, outcome text NOT NULL,
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_employee_work_email_requests_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.employee_work_email_requests FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_employee_work_email_events_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.employee_work_email_events FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.employee_work_email_requests,public.employee_work_email_events FROM PUBLIC,epms_app,
 epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.employee_work_email_requests,public.employee_work_email_events TO epms_rbac_function_owner;
GRANT UPDATE(email) ON public.users TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_employee_email_admin_authorized(p_actor uuid,p_target uuid) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 BEGIN v_org:=public.epms_employee_personnel_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN RETURN false; END;
 RETURN p_actor IS DISTINCT FROM p_target AND EXISTS(SELECT 1 FROM public.users u
 JOIN public.account_types t USING(account_type_id) WHERE u.user_id=p_target AND u.organization_id=v_org
 AND u.is_active AND NOT u.is_archived AND u.employment_status='ACTIVE' AND t.code='HUMAN' AND t.is_active
 AND (public.epms_employee_role_active(p_actor,'SYSTEM_ADMIN') OR NOT EXISTS(
 SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
 WHERE a.user_id=u.user_id AND a.revoked_at IS NULL AND r.code IN
 ('SYSTEM_ADMIN','ORG_ADMIN','AUDITOR','CYBERSECURITY','HUMAN_RESOURCES'))));
END $$;
ALTER FUNCTION public.epms_employee_email_admin_authorized(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_email_admin_authorized(uuid,uuid) FROM PUBLIC,epms_app,
 epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE FUNCTION public.epms_employee_email_terminal(p_request uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.employee_work_email_events WHERE request_id=p_request
 AND outcome IN ('APPLIED','SUPERSEDED','DELIVERY_FAILED','LOCKED'));
$$;
ALTER FUNCTION public.epms_employee_email_terminal(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_email_terminal(uuid) FROM PUBLIC,epms_app,
 epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE FUNCTION public.epms_employee_email_request(p_actor uuid,p_target uuid,p_version bigint,p_email text,
 p_reason text,p_digest bytea) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user public.users%ROWTYPE; v_id uuid; v_code text:='DENIED'; v_email text:=lower(btrim(p_email));
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF public.epms_employee_email_admin_authorized(p_actor,p_target) THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
  SELECT * INTO STRICT v_user FROM public.users WHERE user_id=p_target FOR UPDATE;
  IF v_user.version IS DISTINCT FROM p_version THEN v_code:='STALE';
  ELSIF NOT public.epms_employee_work_email_valid(v_email) OR v_email=lower(v_user.email)
   OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
   OR p_digest IS NULL OR octet_length(p_digest)<>32 THEN v_code:='INVALID';
  ELSIF EXISTS(SELECT 1 FROM public.users WHERE lower(email)=v_email) THEN v_code:='DUPLICATE_EMAIL';
  ELSIF EXISTS(SELECT 1 FROM public.employee_work_email_requests WHERE target_user_id=p_target
    AND created_at>clock_timestamp()-interval '1 minute') THEN v_code:='RATE_LIMITED';
  ELSE
   INSERT INTO public.employee_work_email_events(request_id,actor_user_id,target_user_id,operation,outcome)
    SELECT request_id,p_actor,p_target,'REQUEST','SUPERSEDED' FROM public.employee_work_email_requests
    WHERE target_user_id=p_target AND expires_at>clock_timestamp() AND NOT public.epms_employee_email_terminal(request_id);
   INSERT INTO public.employee_work_email_requests(target_user_id,actor_user_id,previous_email,requested_email,
    token_digest,reason,expires_at) VALUES(p_target,p_actor,v_user.email,v_email,p_digest,btrim(p_reason),
    clock_timestamp()+interval '15 minutes') RETURNING request_id INTO v_id;
   v_code:='ISSUED';
  END IF;
 END IF;
 INSERT INTO public.employee_work_email_events(request_id,actor_user_id,target_user_id,operation,outcome)
 VALUES(v_id,p_actor,p_target,'REQUEST',v_code);
 RETURN CASE WHEN v_code='ISSUED' THEN 'ISSUED:'||v_id::text ELSE v_code END;
END $$;
CREATE FUNCTION public.epms_employee_email_delivery_failed(p_actor uuid,p_request uuid) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 INSERT INTO public.employee_work_email_events(request_id,actor_user_id,target_user_id,operation,outcome)
 SELECT request_id,p_actor,target_user_id,'DELIVERY','DELIVERY_FAILED' FROM public.employee_work_email_requests
 WHERE request_id=p_request AND actor_user_id=p_actor AND NOT public.epms_employee_email_terminal(request_id);
$$;
CREATE FUNCTION public.epms_employee_email_pending(p_actor uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT jsonb_build_object('requestId',q.request_id,'requestedEmail',q.requested_email,'expiresAt',q.expires_at)::text
 INTO v_result FROM public.employee_work_email_requests q JOIN public.users u ON u.user_id=q.target_user_id
 WHERE q.target_user_id=p_actor AND u.is_active AND NOT u.is_archived AND u.email=q.previous_email
 AND q.expires_at>clock_timestamp() AND NOT public.epms_employee_email_terminal(q.request_id)
 AND public.epms_employee_email_admin_authorized(q.actor_user_id,p_actor)
 ORDER BY q.created_at DESC LIMIT 1;
 RETURN coalesce(v_result,'null');
END $$;
CREATE FUNCTION public.epms_employee_email_confirm(p_actor uuid,p_request uuid,p_digest bytea) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_request public.employee_work_email_requests%ROWTYPE; v_code text:='DENIED'; v_session uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 SELECT * INTO v_request FROM public.employee_work_email_requests WHERE request_id=p_request AND target_user_id=p_actor;
 IF FOUND AND NOT public.epms_employee_email_terminal(p_request) THEN
  IF v_request.expires_at<=clock_timestamp() THEN v_code:='EXPIRED';
  ELSIF NOT public.epms_employee_email_admin_authorized(v_request.actor_user_id,p_actor)
   OR NOT EXISTS(SELECT 1 FROM public.users WHERE user_id=p_actor AND email=v_request.previous_email) THEN v_code:='DENIED';
  ELSIF p_digest IS NULL OR p_digest<>v_request.token_digest THEN
   IF (SELECT count(*) FROM public.employee_work_email_events WHERE request_id=p_request AND outcome='INVALID_CODE')>=4
    THEN v_code:='LOCKED'; ELSE v_code:='INVALID_CODE'; END IF;
  ELSIF EXISTS(SELECT 1 FROM public.users WHERE lower(email)=v_request.requested_email) THEN v_code:='DUPLICATE_EMAIL';
  ELSE
   BEGIN
    UPDATE public.users SET email=v_request.requested_email,updated_by_user_id=v_request.actor_user_id,
     updated_at=clock_timestamp(),version=version+1 WHERE user_id=p_actor;
    FOR v_session IN SELECT session_id FROM public.user_auth_sessions WHERE user_id=p_actor AND revoked_at IS NULL
      ORDER BY session_id LOOP
     PERFORM public.epms_auth_revoke_internal(v_session,'SECURITY_EVENT');
    END LOOP;
    v_code:='APPLIED';
   EXCEPTION WHEN unique_violation THEN v_code:='DUPLICATE_EMAIL'; END;
  END IF;
 END IF;
 INSERT INTO public.employee_work_email_events(request_id,actor_user_id,target_user_id,operation,outcome)
 VALUES(v_request.request_id,p_actor,p_actor,'CONFIRM',v_code);
 RETURN v_code;
END $$;
ALTER FUNCTION public.epms_employee_email_request(uuid,uuid,bigint,text,text,bytea) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_employee_email_delivery_failed(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_employee_email_pending(uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_employee_email_confirm(uuid,uuid,bytea) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_email_request(uuid,uuid,bigint,text,text,bytea),
 public.epms_employee_email_delivery_failed(uuid,uuid),public.epms_employee_email_pending(uuid),
 public.epms_employee_email_confirm(uuid,uuid,bytea) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_email_request(uuid,uuid,bigint,text,text,bytea),
 public.epms_employee_email_delivery_failed(uuid,uuid),public.epms_employee_email_pending(uuid),
 public.epms_employee_email_confirm(uuid,uuid,bytea) TO epms_rbac_runtime;
