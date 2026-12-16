-- Department-first personnel management, protected archive and employee action notifications.
SELECT pg_advisory_xact_lock(1832,12);

-- Extend only the position enum; existing AUDITOR security authority remains read-only.
DO $$
DECLARE constraint_name text;
BEGIN
 SELECT conname INTO STRICT constraint_name FROM pg_constraint
 WHERE conrelid='public.employee_security_positions'::regclass AND contype='c'
 AND pg_get_constraintdef(oid) LIKE '%CYBERSECURITY_MANAGER%';
 EXECUTE format('ALTER TABLE public.employee_security_positions DROP CONSTRAINT %I',constraint_name);
END $$;
ALTER TABLE public.employee_security_positions ADD CONSTRAINT ck_employee_security_position_code
 CHECK(position_code IN ('CYBERSECURITY_ANALYST','CYBERSECURITY_MANAGER','AUDITOR','AUDITING_MANAGER'));
CREATE OR REPLACE FUNCTION public.epms_employee_security_active_position(p_user uuid) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT p.position_code FROM public.employee_security_positions p JOIN public.users u ON u.user_id=p.user_id
 JOIN public.security_user_roles a ON a.assignment_id=p.assignment_id AND a.user_id=u.user_id
 JOIN public.security_roles r USING(role_id) JOIN public.departments d ON d.department_id=p.department_id
 WHERE p.user_id=p_user AND p.department_id=u.department_id AND p.organization_id=u.organization_id
 AND u.employment_status='ACTIVE' AND d.is_active AND NOT d.is_archived
 AND r.code=CASE WHEN p.position_code IN ('AUDITOR','AUDITING_MANAGER') THEN 'AUDITOR' ELSE 'CYBERSECURITY' END
 AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
 AND public.epms_employee_role_active(p_user,r.code);
$$;
CREATE OR REPLACE FUNCTION public.epms_security_appointment_apply(p_actor uuid,p_target uuid,p_version bigint,
 p_position text,p_reason text,p_replace_member boolean) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE u public.users%ROWTYPE; prev public.employee_security_positions%ROWTYPE; v_org uuid;
 v_role uuid; v_assignment uuid; v_department uuid; r record;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_actor IS NULL OR p_target IS NULL OR p_actor=p_target
 OR NOT public.epms_employee_role_active(p_actor,'SYSTEM_ADMIN')
 OR NOT EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles sr USING(role_id)
  JOIN public.security_role_permissions rp USING(role_id) JOIN public.security_permissions sp USING(permission_id)
  WHERE a.user_id=p_actor AND sr.code='SYSTEM_ADMIN' AND sr.is_active AND a.revoked_at IS NULL
  AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
  AND sp.code='PRIVILEGED_ROLE_ASSIGN' AND sp.is_active)
 THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Security appointment denied'; END IF;
 SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
 SELECT * INTO u FROM public.users WHERE user_id=p_target AND organization_id=v_org AND NOT is_archived
 AND EXISTS(SELECT 1 FROM public.account_types a WHERE a.account_type_id=users.account_type_id AND a.code='HUMAN' AND a.is_active)
 FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Security appointment target unavailable'; END IF;
 IF p_version IS DISTINCT FROM u.version THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Stale employee version'; END IF;
 IF p_position IS NULL OR p_position NOT IN ('CYBERSECURITY_ANALYST','CYBERSECURITY_MANAGER','AUDITOR','AUDITING_MANAGER','NONE')
 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid security appointment'; END IF;
 SELECT * INTO prev FROM public.employee_security_positions WHERE user_id=p_target;
 IF p_position='NONE' AND prev.user_id IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='No appointment'; END IF;
 IF p_position<>'NONE' THEN
  IF NOT u.is_active OR u.employment_status<>'ACTIVE' OR public.epms_employee_hr_position(p_target) IS NOT NULL
   OR EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles sr USING(role_id)
    WHERE a.user_id=p_target AND a.revoked_at IS NULL AND a.assignment_id IS DISTINCT FROM prev.assignment_id
     AND (sr.code<>'MEMBER' OR NOT p_replace_member))
   OR EXISTS(SELECT 1 FROM public.team_leadership_assignments l WHERE l.user_id=p_target AND l.ended_at IS NULL)
   OR (p_replace_member AND EXISTS(SELECT 1 FROM public.team_memberships m WHERE m.user_id=p_target AND m.left_at IS NULL))
   OR (p_position NOT IN ('AUDITOR','AUDITING_MANAGER') AND EXISTS(SELECT 1 FROM public.team_memberships m WHERE m.user_id=p_target AND m.left_at IS NULL))
  THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Conflicting security appointment or Team relationship'; END IF;
  v_department:=public.epms_employee_security_department(v_org,p_actor,
   CASE WHEN p_position IN ('AUDITOR','AUDITING_MANAGER') THEN 'AUDITING' ELSE 'CYBERSECURITY' END);
 END IF;
 IF prev.assignment_id IS NOT NULL THEN
  UPDATE public.security_user_roles SET revoked_at=greatest(clock_timestamp(),valid_from),revoked_by_user_id=p_actor
   WHERE assignment_id=prev.assignment_id AND revoked_at IS NULL;
  IF FOUND THEN INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
   VALUES(prev.assignment_id,p_target,p_actor,'REVOKE',btrim(p_reason)); END IF;
  DELETE FROM public.employee_security_positions WHERE user_id=p_target;
 END IF;
 IF p_position<>'NONE' THEN
  -- Explicit appointments replace only baseline Member access, not other operational roles.
  FOR r IN SELECT a.assignment_id FROM public.security_user_roles a JOIN public.security_roles sr USING(role_id)
   WHERE a.user_id=p_target AND a.revoked_at IS NULL AND sr.code='MEMBER' LOOP
   UPDATE public.security_user_roles SET revoked_at=greatest(clock_timestamp(),valid_from),revoked_by_user_id=p_actor
    WHERE assignment_id=r.assignment_id;
   INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
    VALUES(r.assignment_id,p_target,p_actor,'REVOKE',btrim(p_reason));
  END LOOP;
  SELECT role_id INTO STRICT v_role FROM public.security_roles WHERE is_active
   AND code=CASE WHEN p_position IN ('AUDITOR','AUDITING_MANAGER') THEN 'AUDITOR' ELSE 'CYBERSECURITY' END;
  INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
   VALUES(p_target,v_role,p_actor) RETURNING assignment_id INTO v_assignment;
  INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
   VALUES(v_assignment,p_target,p_actor,'GRANT',btrim(p_reason));
  INSERT INTO public.employee_security_positions(user_id,organization_id,department_id,position_code,assignment_id)
   VALUES(p_target,v_org,v_department,p_position,v_assignment);
 ELSE v_assignment:=prev.assignment_id; END IF;
 UPDATE public.users SET department_id=v_department,updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1
  WHERE user_id=p_target;
 INSERT INTO public.employee_security_position_history(actor_user_id,target_user_id,operation,previous_position,position_code,outcome,reason)
 VALUES(p_actor,p_target,'APPOINT',prev.position_code,nullif(p_position,'NONE'),'GRANTED',btrim(p_reason));
 RETURN v_assignment;
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_security_audit(p_actor uuid,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF public.epms_employee_security_active_position(p_actor) IN ('AUDITOR','AUDITING_MANAGER') AND p_limit BETWEEN 1 AND 100 AND p_offset>=0 THEN
  SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
  WITH events AS (
   SELECT h.event_id,h.actor_user_id,h.target_user_id,h.operation,h.outcome,h.reason,h.occurred_at
    FROM public.employee_security_position_history h JOIN public.users u ON u.user_id=h.actor_user_id
    WHERE u.organization_id=v_org
   UNION ALL
   SELECT h.event_id,h.actor_user_id,h.target_user_id,h.operation,h.outcome,h.reason,h.occurred_at
    FROM public.employee_security_restriction_history h JOIN public.users u ON u.user_id=h.actor_user_id
    WHERE u.organization_id=v_org AND h.operation<>'AUDIT_READ'
  ), page AS (SELECT * FROM events ORDER BY occurred_at DESC,event_id DESC LIMIT p_limit OFFSET p_offset)
  SELECT jsonb_build_object('matchingTotal',(SELECT count(*) FROM events),'events',coalesce((SELECT jsonb_agg(
   jsonb_build_object('eventId',e.event_id,'actorUserId',e.actor_user_id,'targetUserId',e.target_user_id,
    'operation',e.operation,'outcome',e.outcome,'reason',e.reason,'occurredAt',e.occurred_at)
    ORDER BY e.occurred_at DESC,e.event_id DESC) FROM page e),'[]'::jsonb))::text INTO v_result;
 END IF;
 INSERT INTO public.employee_security_restriction_history(actor_user_id,operation,outcome)
  VALUES(p_actor,'AUDIT_READ',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
ALTER TABLE public.employee_directory_access DROP CONSTRAINT employee_directory_access_operation_check;
ALTER TABLE public.employee_directory_access ADD CONSTRAINT employee_directory_access_operation_check
 CHECK(operation IN ('DIRECTORY','SELF','ARCHIVE'));
CREATE FUNCTION public.epms_employee_directory_scope(p_actor uuid,p_search text,p_limit integer,p_offset integer,p_archive boolean)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 IF p_archive IS NULL OR p_actor IS NULL OR p_search IS NULL OR length(p_search)>200 OR p_limit IS NULL
 OR p_limit NOT BETWEEN 1 AND 100 OR p_offset IS NULL OR p_offset<0 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid employee directory query'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 BEGIN
  v_org:=public.epms_employee_personnel_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL;
 END;
 IF v_org IS NOT NULL THEN
  WITH employees AS MATERIALIZED (
   SELECT u.user_id,u.first_name,u.last_name,u.employee_number,u.email,u.department_id,
    d.name AS department_name,u.supervisor_user_id,
    CASE WHEN s.user_id IS NOT NULL THEN concat_ws(' ',s.first_name,s.last_name) END AS supervisor_name,
    u.is_active,u.is_archived,u.security_restricted,u.security_resume_on_clear,u.version,u.job_title,u.work_phone,u.work_phone_extension,
    u.employment_start_date,u.employment_type,u.employment_status,public.epms_employee_roles(u.user_id) AS roles,
    public.epms_employee_hr_active(u.user_id) AS hr_enabled,
    coalesce(public.epms_employee_hr_position(u.user_id),public.epms_employee_security_position(u.user_id)) AS hr_position,
   public.epms_employee_security_active_position(u.user_id) AS active_security_position
   FROM public.users u JOIN public.account_types a ON a.account_type_id=u.account_type_id
   LEFT JOIN public.departments d ON d.department_id=u.department_id AND d.organization_id=u.organization_id
   LEFT JOIN public.users s ON s.user_id=u.supervisor_user_id AND s.organization_id=u.organization_id
   WHERE u.organization_id=v_org AND a.code='HUMAN'
   AND (u.is_archived OR u.employment_status='SEPARATED')=p_archive
   AND (p_search='' OR position(lower(btrim(p_search)) in lower(concat_ws(' ',
    u.first_name,u.last_name,u.email,u.employee_number,d.name)))>0)
  ), page AS (SELECT * FROM employees ORDER BY lower(last_name),lower(first_name),user_id
    LIMIT p_limit OFFSET p_offset)
  SELECT jsonb_build_object('matchingTotal',(SELECT count(*) FROM employees),
   'employees',coalesce((SELECT jsonb_agg(jsonb_build_object('userId',p.user_id,
    'firstName',p.first_name,'lastName',p.last_name,'employeeNumber',p.employee_number,
    'email',p.email,'departmentId',p.department_id,'departmentName',p.department_name,
    'supervisorUserId',p.supervisor_user_id,'supervisorName',p.supervisor_name,
    'active',p.is_active,'archived',p.is_archived,'securityRestricted',p.security_restricted,'securityResumePending',p.security_resume_on_clear,'version',p.version,
    'jobTitle',p.job_title,'workPhone',p.work_phone,'workPhoneExtension',p.work_phone_extension,
    'employmentStartDate',p.employment_start_date,'employmentType',p.employment_type,'hrEnabled',p.hr_enabled,'departmentalPosition',p.hr_position,'activeSecurityPosition',p.active_security_position,'employmentStatus',p.employment_status,'roles',p.roles)
    ORDER BY lower(p.last_name),lower(p.first_name),p.user_id) FROM page p),'[]'::jsonb))::text
   INTO v_result;
 END IF;
 INSERT INTO public.employee_directory_access(actor_user_id,operation,outcome)
 VALUES(p_actor,CASE WHEN p_archive THEN 'ARCHIVE' ELSE 'DIRECTORY' END,CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
ALTER FUNCTION public.epms_employee_directory_scope(uuid,text,integer,integer,boolean) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_directory_scope(uuid,text,integer,integer,boolean)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE OR REPLACE FUNCTION public.epms_employee_directory(p_actor uuid,p_search text,p_limit integer,p_offset integer)
RETURNS text LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_employee_directory_scope(p_actor,p_search,p_limit,p_offset,false);
$$;
CREATE FUNCTION public.epms_employee_archive(p_actor uuid,p_search text,p_limit integer,p_offset integer)
RETURNS text LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_employee_directory_scope(p_actor,p_search,p_limit,p_offset,true);
$$;
ALTER FUNCTION public.epms_employee_archive(uuid,text,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_archive(uuid,text,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_archive(uuid,text,integer,integer) TO epms_rbac_runtime;

-- Pending actions are derived from protected business state, not a duplicated notification queue.
-- Durable receipts apply only to completed decisions and informational notices.
CREATE INDEX ix_employee_action_email_target ON public.employee_work_email_requests(target_user_id,created_at);
CREATE INDEX ix_employee_action_employment_target ON public.employee_employment_history(target_user_id,occurred_at);
CREATE INDEX ix_employee_action_hr_target ON public.employee_hr_position_history(target_user_id,occurred_at);
CREATE INDEX ix_employee_action_security_target ON public.employee_security_restriction_history(target_user_id,occurred_at);
CREATE INDEX ix_employee_action_position_target ON public.employee_security_position_history(target_user_id,occurred_at);
CREATE TABLE public.employee_action_notice_epoch (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton), started_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
INSERT INTO public.employee_action_notice_epoch DEFAULT VALUES;
CREATE TABLE public.employee_action_notice_receipts (
 recipient_id uuid NOT NULL REFERENCES public.users(user_id), event_id uuid NOT NULL,
 acknowledged_at timestamptz NOT NULL DEFAULT clock_timestamp(), PRIMARY KEY(recipient_id,event_id)
);
CREATE TRIGGER trg_employee_action_notice_receipts_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.employee_action_notice_receipts FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.employee_action_notice_epoch,public.employee_action_notice_receipts
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
-- This read uses the existing protected email predicate and current reviewer eligibility.
GRANT EXECUTE ON FUNCTION public.epms_employee_email_pending(uuid) TO CURRENT_USER;
CREATE FUNCTION public.epms_employee_action_events(p_actor uuid)
RETURNS TABLE(event_id uuid,kind text,subject text,operation text,occurred_at timestamptz,action_required boolean)
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 WITH actor AS MATERIALIZED (
  SELECT u.user_id,u.organization_id,public.epms_employee_initial_access_restricted(p_actor) AS restricted
  FROM public.users u JOIN public.account_types a USING(account_type_id)
  WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' AND a.is_active
 ), epoch AS (SELECT started_at FROM public.employee_action_notice_epoch),
 pending_email AS MATERIALIZED (SELECT public.epms_employee_email_pending(p_actor)::jsonb AS data FROM actor),
 events AS (
  SELECT r.request_id AS event_id,'EMPLOYMENT_REVIEW'::text AS kind,concat_ws(' ',t.first_name,t.last_name) AS subject,r.operation,r.requested_at AS occurred_at,true AS action_required
   FROM actor a JOIN public.employee_employment_requests r ON true JOIN public.users t ON t.user_id=r.target_id
   WHERE NOT a.restricted AND t.organization_id=a.organization_id AND public.epms_employment_request_reviewer(p_actor,r.target_id,r.requester_id)
   AND NOT EXISTS(SELECT 1 FROM public.employee_employment_request_decisions d WHERE d.request_id=r.request_id)
  UNION ALL
  SELECT r.request_id,'EMPLOYMENT_DECISION',concat_ws(' ',t.first_name,t.last_name),d.decision,d.decided_at,false
   FROM actor a JOIN public.employee_employment_requests r ON r.requester_id=a.user_id
   JOIN public.employee_employment_request_decisions d USING(request_id) JOIN public.users t ON t.user_id=r.target_id
   WHERE NOT a.restricted AND t.organization_id=a.organization_id AND d.decided_at >= (SELECT started_at FROM epoch)
  UNION ALL
  SELECT q.request_id,'EMAIL_VERIFY','Your account',NULL,q.created_at,true
   FROM pending_email p JOIN public.employee_work_email_requests q ON q.request_id=(p.data->>'requestId')::uuid
  UNION ALL
  SELECT e.event_id,'EMAIL_CHANGED','Your account',NULL,e.occurred_at,false
   FROM actor a JOIN public.employee_work_email_events e ON e.target_user_id=a.user_id
   WHERE e.outcome='APPLIED' AND e.occurred_at >= (SELECT started_at FROM epoch)
  UNION ALL
  SELECT h.event_id,'POSITION_CHANGED','Your account',coalesce(h.position_code,'NONE'),h.occurred_at,false
   FROM actor a JOIN public.employee_hr_position_history h ON h.target_user_id=a.user_id
   WHERE h.outcome='GRANTED' AND h.occurred_at >= (SELECT started_at FROM epoch)
  UNION ALL
  SELECT h.event_id,'POSITION_CHANGED','Your account',coalesce(h.position_code,'NONE'),h.occurred_at,false
   FROM actor a JOIN public.employee_security_position_history h ON h.target_user_id=a.user_id
   WHERE h.outcome='GRANTED' AND h.operation='APPOINT' AND h.occurred_at >= (SELECT started_at FROM epoch)
  UNION ALL
  SELECT h.change_id,'PERSONNEL_CHANGED','Your account',NULL,h.occurred_at,false
   FROM actor a JOIN public.employee_official_change_history h ON h.target_user_id=a.user_id
   WHERE h.operation='EDIT' AND h.outcome='GRANTED' AND h.occurred_at >= (SELECT started_at FROM epoch)
  UNION ALL
  SELECT h.history_id,'ROLE_CHANGED','Your account',h.action::text,h.occurred_at,false
   FROM actor a JOIN public.security_role_assignment_history h ON h.target_user_id=a.user_id
   JOIN public.security_user_roles x ON x.assignment_id=h.assignment_id JOIN public.security_roles r USING(role_id)
   WHERE h.occurred_at >= (SELECT started_at FROM epoch) AND r.code NOT IN ('HUMAN_RESOURCES','CYBERSECURITY','AUDITOR')
  UNION ALL
  SELECT h.event_id,'ACCOUNT_EMPLOYMENT',CASE WHEN t.user_id=a.user_id THEN 'Your account' ELSE concat_ws(' ',t.first_name,t.last_name) END,
   h.operation,h.occurred_at,false
   FROM actor a JOIN public.users t ON t.organization_id=a.organization_id
   JOIN public.employee_employment_history h ON h.target_user_id=t.user_id
   WHERE h.outcome='APPLIED' AND h.actor_user_id<>a.user_id AND h.occurred_at >= (SELECT started_at FROM epoch)
   AND (t.user_id=a.user_id OR public.epms_employee_role_active(a.user_id,'SYSTEM_ADMIN')
    OR (h.operation IN ('ACTIVATE','SUSPEND','SEPARATE') AND public.epms_employee_employment_authorized(a.user_id,t.user_id)))
  UNION ALL
  SELECT h.event_id,'SECURITY_CHANGE',CASE WHEN t.user_id=a.user_id THEN 'Your account' ELSE concat_ws(' ',t.first_name,t.last_name) END,
   h.operation,h.occurred_at,false
   FROM actor a JOIN public.users t ON t.organization_id=a.organization_id
   JOIN public.employee_security_restriction_history h ON h.target_user_id=t.user_id
   WHERE h.outcome='APPLIED' AND h.actor_user_id<>a.user_id AND h.occurred_at >= (SELECT started_at FROM epoch)
   AND (t.user_id=a.user_id OR public.epms_employee_security_active_position(a.user_id)='CYBERSECURITY_MANAGER')
 ) SELECT e.* FROM events e WHERE e.event_id IS NOT NULL;
$$;

REVOKE ALL ON FUNCTION public.epms_employee_action_events(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE FUNCTION public.epms_employee_action_inbox(p_actor uuid,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text; v_team_total bigint:=0; v_org uuid;
BEGIN
 IF p_offset IS NULL OR p_offset<0 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid notification page'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
   WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' AND a.is_active) THEN RETURN NULL; END IF;
 IF NOT public.epms_employee_initial_access_restricted(p_actor) THEN
  SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
  SELECT count(*) INTO v_team_total FROM public.team_notifications n
   JOIN public.team_notification_dispatches d USING(dispatch_id)
   WHERE n.recipient_user_id=p_actor AND n.organization_id=v_org
   AND public.epms_team_notification_scope(p_actor,v_org,d.team_id,n.audience)
   AND NOT EXISTS(SELECT 1 FROM public.team_notification_receipts r
    WHERE r.notification_id=n.notification_id AND r.recipient_user_id=p_actor AND r.action='ACKNOWLEDGE');
 END IF;
 WITH notices AS MATERIALIZED (
  SELECT e.* FROM public.epms_employee_action_events(p_actor) e
  WHERE NOT EXISTS(SELECT 1 FROM public.employee_action_notice_receipts r WHERE r.recipient_id=p_actor AND r.event_id=e.event_id)
 ), page AS (SELECT * FROM notices ORDER BY action_required DESC,occurred_at DESC,event_id LIMIT 5 OFFSET p_offset)
 SELECT jsonb_build_object('total',(SELECT count(*) FROM notices),'teamTotal',v_team_total,'items',coalesce((SELECT jsonb_agg(
  jsonb_build_object('eventId',p.event_id,'kind',p.kind,'subject',p.subject,'operation',p.operation,
   'occurredAt',p.occurred_at,'actionRequired',p.action_required)
  ORDER BY p.action_required DESC,p.occurred_at DESC,p.event_id) FROM page p),'[]'::jsonb))::text INTO v_result;
 RETURN v_result;
END $$;
CREATE FUNCTION public.epms_employee_action_ack(p_actor uuid,p_event uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.epms_employee_action_events(p_actor) e
   WHERE e.event_id=p_event AND NOT e.action_required) THEN RETURN 'DENIED'; END IF;
 INSERT INTO public.employee_action_notice_receipts(recipient_id,event_id) VALUES(p_actor,p_event) ON CONFLICT DO NOTHING;
 RETURN 'GRANTED';
END $$;
REVOKE ALL ON FUNCTION public.epms_employee_action_inbox(uuid,integer),public.epms_employee_action_ack(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_action_inbox(uuid,integer),public.epms_employee_action_ack(uuid,uuid)
 TO epms_rbac_runtime;
