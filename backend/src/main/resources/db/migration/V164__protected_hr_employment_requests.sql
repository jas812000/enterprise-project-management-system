-- Protected HR Generalist employment requests. Approval uses the existing employment command.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.employee_employment_requests (
 request_id uuid PRIMARY KEY DEFAULT uuidv7(), requester_id uuid NOT NULL REFERENCES public.users(user_id),
 target_id uuid NOT NULL REFERENCES public.users(user_id), target_version bigint NOT NULL,
 operation text NOT NULL CHECK(operation IN ('ACTIVATE','SUSPEND','SEPARATE')),
 emergency boolean NOT NULL, reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 requested_at timestamptz NOT NULL DEFAULT clock_timestamp(), CHECK(requester_id<>target_id)
);
CREATE TABLE public.employee_employment_request_decisions (
 request_id uuid PRIMARY KEY REFERENCES public.employee_employment_requests(request_id),
 reviewer_id uuid NOT NULL REFERENCES public.users(user_id), decision text NOT NULL CHECK(decision IN ('APPROVED','REJECTED')),
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 decided_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX employee_employment_requests_target_idx ON public.employee_employment_requests(target_id,requested_at);
CREATE TRIGGER trg_employment_requests_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.employee_employment_requests FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_employment_request_decisions_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.employee_employment_request_decisions FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.employee_employment_requests,public.employee_employment_request_decisions
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
-- Reuse the existing live HR checks. Never authorize a position by title alone.
CREATE FUNCTION public.epms_employment_request_eligible(p_actor uuid,p_target uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT p_actor IS DISTINCT FROM p_target AND public.epms_employee_hr_active(p_actor)
 AND NOT public.epms_employee_hr_manager_active(p_actor)
 AND EXISTS(SELECT 1 FROM public.users a JOIN public.users t ON t.organization_id=a.organization_id
 JOIN public.account_types at ON at.account_type_id=t.account_type_id
 WHERE a.user_id=p_actor AND t.user_id=p_target AND at.code='HUMAN' AND at.is_active AND NOT t.is_archived
 AND t.employment_status<>'SEPARATED')
 AND NOT EXISTS(SELECT 1 FROM public.security_user_roles ar JOIN public.security_roles r USING(role_id)
 WHERE ar.user_id=p_target AND ar.revoked_at IS NULL
 AND r.code IN ('SYSTEM_ADMIN','ORG_ADMIN','AUDITOR','CYBERSECURITY','HUMAN_RESOURCES'));
$$;
CREATE FUNCTION public.epms_employment_request_submit(p_actor uuid,p_target uuid,p_version bigint,
 p_operation text,p_emergency boolean,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user public.users%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF NOT public.epms_employment_request_eligible(p_actor,p_target) THEN RETURN 'DENIED'; END IF;
 IF p_operation IS NULL OR p_operation NOT IN ('ACTIVATE','SUSPEND','SEPARATE') OR p_version IS NULL
 OR p_emergency IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
 OR (p_operation='ACTIVATE' AND p_emergency) THEN RETURN 'INVALID'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
 SELECT * INTO STRICT v_user FROM public.users WHERE user_id=p_target FOR UPDATE;
 IF p_version<>v_user.version THEN RETURN 'STALE'; END IF;
 IF (p_operation='ACTIVATE' AND v_user.employment_status='ACTIVE')
 OR (p_operation='SUSPEND' AND v_user.employment_status='SUSPENDED') THEN RETURN 'INVALID'; END IF;
 IF EXISTS(SELECT 1 FROM public.employee_employment_requests q
 WHERE q.target_id=p_target AND NOT EXISTS(SELECT 1 FROM public.employee_employment_request_decisions d
 WHERE d.request_id=q.request_id)) THEN RETURN 'CONFLICT'; END IF;
 INSERT INTO public.employee_employment_requests(requester_id,target_id,target_version,operation,emergency,reason)
 VALUES(p_actor,p_target,p_version,p_operation,p_emergency,btrim(p_reason));
 RETURN 'REQUESTED';
END $$;
CREATE FUNCTION public.epms_employment_request_reviewer(p_actor uuid,p_target uuid,p_requester uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT p_actor IS DISTINCT FROM p_requester AND p_actor IS DISTINCT FROM p_target
 AND (public.epms_employee_role_active(p_actor,'ORG_ADMIN') OR public.epms_employee_hr_manager_active(p_actor))
 AND public.epms_employee_employment_authorized(p_actor,p_target);
$$;
CREATE FUNCTION public.epms_employment_request_list(p_actor uuid) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT CASE WHEN public.epms_employee_hr_active(p_actor) OR public.epms_employee_role_active(p_actor,'ORG_ADMIN')
 THEN coalesce((SELECT jsonb_agg(to_jsonb(q) ORDER BY q."requestedAt",q."requestId") FROM (
 SELECT r.request_id AS "requestId",r.target_id AS "targetId",t.first_name||' '||t.last_name AS "targetName",
 r.requester_id AS "requesterId",u.first_name||' '||u.last_name AS "requesterName",r.operation,r.emergency,r.reason,
 r.requested_at AS "requestedAt",public.epms_employment_request_reviewer(p_actor,r.target_id,r.requester_id) AS "canReview"
 FROM public.employee_employment_requests r JOIN public.users t ON t.user_id=r.target_id
 JOIN public.users u ON u.user_id=r.requester_id
 WHERE NOT EXISTS(SELECT 1 FROM public.employee_employment_request_decisions d WHERE d.request_id=r.request_id)
 AND ((r.requester_id=p_actor AND public.epms_employee_hr_active(p_actor))
 OR public.epms_employment_request_reviewer(p_actor,r.target_id,r.requester_id))
 ORDER BY r.requested_at,r.request_id LIMIT 100) q),'[]'::jsonb)::text END;
$$;
CREATE FUNCTION public.epms_employment_request_decide(p_actor uuid,p_request uuid,p_decision text,p_reason text)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_request public.employee_employment_requests%ROWTYPE; v_code text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT * INTO v_request FROM public.employee_employment_requests WHERE request_id=p_request;
 IF NOT FOUND OR NOT public.epms_employment_request_reviewer(p_actor,v_request.target_id,v_request.requester_id)
 THEN RETURN 'DENIED'; END IF;
 IF p_decision IS NULL OR p_decision NOT IN ('APPROVED','REJECTED') OR p_reason IS NULL
 OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN RETURN 'INVALID'; END IF;
 IF EXISTS(SELECT 1 FROM public.employee_employment_request_decisions WHERE request_id=p_request)
 THEN RETURN 'CONFLICT'; END IF;
 IF p_decision='APPROVED' THEN
  IF NOT public.epms_employment_request_eligible(v_request.requester_id,v_request.target_id) THEN RETURN 'DENIED'; END IF;
  -- Existing lifecycle checks version, current authority, succession, and employment/account invariants.
  v_code:=public.epms_employee_employment_change(p_actor,v_request.target_id,v_request.target_version,
   v_request.operation,v_request.emergency,v_request.reason);
  IF v_code<>'APPLIED' THEN RETURN v_code; END IF;
 END IF;
 INSERT INTO public.employee_employment_request_decisions(request_id,reviewer_id,decision,reason)
 VALUES(p_request,p_actor,p_decision,btrim(p_reason));
 RETURN p_decision;
END $$;
REVOKE ALL ON FUNCTION public.epms_employment_request_eligible(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
REVOKE ALL ON FUNCTION public.epms_employment_request_submit(uuid,uuid,bigint,text,boolean,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employment_request_submit(uuid,uuid,bigint,text,boolean,text) TO epms_rbac_runtime;
REVOKE ALL ON FUNCTION public.epms_employment_request_reviewer(uuid,uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
REVOKE ALL ON FUNCTION public.epms_employment_request_list(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employment_request_list(uuid) TO epms_rbac_runtime;
REVOKE ALL ON FUNCTION public.epms_employment_request_decide(uuid,uuid,text,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employment_request_decide(uuid,uuid,text,text) TO epms_rbac_runtime;
