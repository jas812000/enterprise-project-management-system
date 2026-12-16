-- Restricted baseline access and cancellation of stale work-email verification on access loss.
SELECT pg_advisory_xact_lock(1832,12);
CREATE FUNCTION public.epms_employee_initial_access_restricted(p_user uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  WHERE u.user_id=p_user AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' AND a.is_active
  AND (u.created_by_user_id IS NOT NULL OR EXISTS(SELECT 1 FROM public.employee_employment_history h
   WHERE h.target_user_id=u.user_id AND h.operation IN ('RESTORE_ACCESS','ACTIVATE_ACCESS') AND h.outcome='APPLIED'))
  AND NOT EXISTS(SELECT 1 FROM public.security_user_roles x JOIN public.security_roles r USING(role_id)
   WHERE x.user_id=u.user_id AND r.is_active AND r.code<>'MEMBER' AND x.revoked_at IS NULL
    AND x.valid_from<=clock_timestamp() AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp())
    AND (r.code<>'HUMAN_RESOURCES' OR public.epms_employee_hr_active(u.user_id))
    AND (r.code NOT IN ('CYBERSECURITY','AUDITOR') OR public.epms_employee_security_active_position(u.user_id) IS NOT NULL))
  AND NOT EXISTS(SELECT 1 FROM public.team_memberships m JOIN public.teams t
    ON t.team_id=m.team_id AND t.organization_id=m.organization_id
    WHERE m.user_id=u.user_id AND m.organization_id=u.organization_id AND m.left_at IS NULL AND NOT t.is_archived));
$$;
REVOKE ALL ON FUNCTION public.epms_employee_initial_access_restricted(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_initial_access_restricted(uuid) TO epms_app,epms_rbac_runtime;

CREATE FUNCTION public.epms_employee_cancel_email_on_access_loss() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF (OLD.is_active AND NOT NEW.is_active) OR
   (OLD.employment_status IS DISTINCT FROM NEW.employment_status AND NEW.employment_status IN ('SUSPENDED','SEPARATED')) THEN
  INSERT INTO public.employee_work_email_events(request_id,actor_user_id,target_user_id,operation,outcome)
   SELECT q.request_id,coalesce(NEW.updated_by_user_id,NEW.user_id),NEW.user_id,'ACCESS_LOSS','SUPERSEDED'
   FROM public.employee_work_email_requests q WHERE q.target_user_id=NEW.user_id
    AND NOT EXISTS(SELECT 1 FROM public.employee_work_email_events e WHERE e.request_id=q.request_id
      AND e.outcome IN ('APPLIED','SUPERSEDED','DELIVERY_FAILED','LOCKED'));
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.epms_employee_cancel_email_on_access_loss()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_employee_cancel_email_on_access_loss AFTER UPDATE OF is_active,employment_status ON public.users
 FOR EACH ROW EXECUTE FUNCTION public.epms_employee_cancel_email_on_access_loss();
-- Restricted direct reports retain their organizational relationship and must be reassigned before separation.
CREATE OR REPLACE FUNCTION public.epms_employee_employment_change(p_actor uuid,p_target uuid,p_version bigint,
 p_operation text,p_emergency boolean,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user public.users%ROWTYPE; v_code text:='DENIED'; v_next text; v_event uuid; v_type text;
 v_before text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF public.epms_employee_employment_authorized(p_actor,p_target) THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
  SELECT * INTO STRICT v_user FROM public.users WHERE user_id=p_target FOR UPDATE;
  v_before:=v_user.employment_status;
  v_code:='INVALID';
  IF p_operation IN ('ACTIVATE','SUSPEND','SEPARATE') AND p_version IS NOT NULL
   AND p_emergency IS NOT NULL AND p_reason IS NOT NULL AND length(btrim(p_reason)) BETWEEN 1 AND 500 THEN
   IF p_version<>v_user.version THEN v_code:='STALE';
   ELSIF v_user.is_archived OR v_user.employment_status='SEPARATED' THEN v_code:='SEPARATED';
   ELSE
    v_next:=CASE p_operation WHEN 'ACTIVATE' THEN 'ACTIVE' WHEN 'SUSPEND' THEN 'SUSPENDED' ELSE 'SEPARATED' END;
    IF v_next=v_before OR (p_emergency AND p_operation='ACTIVATE') THEN v_code:='INVALID';
    ELSIF p_operation<>'ACTIVATE' AND EXISTS(SELECT 1 FROM public.users
       WHERE supervisor_user_id=p_target AND (is_active OR security_resume_on_clear) AND NOT is_archived) THEN v_code:='DIRECT_REPORTS';
    ELSE
     BEGIN
      IF p_operation<>'ACTIVATE' AND (v_user.is_active OR v_user.security_resume_on_clear) THEN
       v_type:=CASE WHEN p_operation='SUSPEND' AND p_emergency THEN 'EMERGENCY_DEACTIVATION'
        WHEN p_operation='SUSPEND' THEN 'PLANNED_DEACTIVATION'
        WHEN p_emergency THEN 'EMERGENCY_TERMINATION' ELSE 'PLANNED_ARCHIVAL' END;
       -- Keep confidential personnel reasons out of ordinary Team history.
       v_event:=public.epms_team_disable_account_internal(p_actor,p_target,v_type,
         CASE WHEN p_operation='SUSPEND' THEN 'Employment suspension' ELSE 'Employment separation' END);
      ELSIF p_operation='SEPARATE' THEN
       -- An already-disabled employee cannot have active membership/leadership dependencies.
       UPDATE public.users SET is_archived=true,archived_at=clock_timestamp(),archived_by_user_id=p_actor,
        archive_reason='Employment separation' WHERE user_id=p_target;
      END IF;
      UPDATE public.users SET employment_status=v_next,updated_by_user_id=p_actor,
       updated_at=clock_timestamp(),version=version+1 WHERE user_id=p_target;
      v_code:='APPLIED';
     EXCEPTION WHEN integrity_constraint_violation OR raise_exception OR insufficient_privilege THEN
      v_event:=NULL; v_code:='BLOCKED';
     END;
    END IF;
   END IF;
  END IF;
 END IF;
 INSERT INTO public.employee_employment_history(actor_user_id,target_user_id,operation,before_status,after_status,
  account_event_id,outcome,reason) VALUES(p_actor,p_target,coalesce(left(p_operation,40),'INVALID'),v_before,
  CASE WHEN v_code='APPLIED' THEN v_next END,v_event,v_code,CASE WHEN v_code='APPLIED' THEN btrim(p_reason) END);
 RETURN v_code;
END $$;

CREATE OR REPLACE FUNCTION public.epms_employee_directory(p_actor uuid,p_search text,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 IF p_actor IS NULL OR p_search IS NULL OR length(p_search)>200 OR p_limit IS NULL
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
 VALUES(p_actor,'DIRECTORY',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_self(p_actor uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text;
BEGIN
 IF p_actor IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid employee query'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT jsonb_build_object('userId',u.user_id,'firstName',u.first_name,'lastName',u.last_name,
  'employeeNumber',u.employee_number,'email',u.email,'departmentId',u.department_id,'departmentName',d.name,
  'supervisorUserId',u.supervisor_user_id,'supervisorName',
  CASE WHEN s.user_id IS NOT NULL THEN concat_ws(' ',s.first_name,s.last_name) END,
  'active',u.is_active,'archived',u.is_archived,'securityRestricted',u.security_restricted,'securityResumePending',u.security_resume_on_clear,'version',u.version,
  'restrictionClearance',public.epms_employee_restriction_clearance(u.user_id),
  'activeSecurityPosition',public.epms_employee_security_active_position(u.user_id),
  'jobTitle',u.job_title,'workPhone',u.work_phone,'workPhoneExtension',u.work_phone_extension,
  'employmentStartDate',u.employment_start_date,'employmentType',u.employment_type,
  'hrEnabled',public.epms_employee_hr_active(u.user_id),'departmentalPosition',coalesce(public.epms_employee_hr_position(u.user_id),public.epms_employee_security_position(u.user_id)),'employmentStatus',u.employment_status,
  'roles',public.epms_employee_roles(u.user_id))::text INTO v_result
 FROM public.users u JOIN public.account_types a ON a.account_type_id=u.account_type_id
 JOIN public.organizations o ON o.organization_id=u.organization_id AND o.is_active
 LEFT JOIN public.departments d ON d.department_id=u.department_id AND d.organization_id=u.organization_id
 LEFT JOIN public.users s ON s.user_id=u.supervisor_user_id AND s.organization_id=u.organization_id
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' AND a.is_active;
 INSERT INTO public.employee_directory_access(actor_user_id,operation,outcome)
 VALUES(p_actor,'SELF',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
