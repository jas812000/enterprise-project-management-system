-- Protected, scoped filtering and operational security summary. No data rewrites.
CREATE FUNCTION public.epms_employee_directory_filtered(p_actor uuid,p_search text,p_limit integer,p_offset integer,p_archive boolean,p_department uuid,p_account text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 IF p_account IS NULL OR p_account NOT IN ('ALL','ACTIVE','INACTIVE') OR p_archive IS NULL OR p_actor IS NULL OR p_search IS NULL OR length(p_search)>200 OR p_limit IS NULL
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
    u.employment_start_date,u.employment_type,u.employment_status,public.epms_employee_job_code(u.user_id) AS job_code,
    public.epms_employee_roles(u.user_id) AS roles,
    public.epms_employee_hr_active(u.user_id) AS hr_enabled,
    coalesce(public.epms_employee_hr_position(u.user_id),public.epms_employee_security_position(u.user_id)) AS hr_position,
   public.epms_employee_security_active_position(u.user_id) AS active_security_position
   FROM public.users u JOIN public.account_types a ON a.account_type_id=u.account_type_id
   LEFT JOIN public.departments d ON d.department_id=u.department_id AND d.organization_id=u.organization_id
   LEFT JOIN public.users s ON s.user_id=u.supervisor_user_id AND s.organization_id=u.organization_id
   WHERE u.organization_id=v_org AND a.code='HUMAN'
   AND (u.is_archived OR u.employment_status='SEPARATED')=p_archive
   AND (p_department IS NULL OR u.department_id=p_department)
   AND (p_account='ALL' OR (p_account='ACTIVE')=(u.is_active AND NOT u.is_archived))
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
    'jobCode',p.job_code,'jobTitle',p.job_title,'workPhone',p.work_phone,'workPhoneExtension',p.work_phone_extension,
    'employmentStartDate',p.employment_start_date,'employmentType',p.employment_type,'hrEnabled',p.hr_enabled,'departmentalPosition',p.hr_position,'activeSecurityPosition',p.active_security_position,'employmentStatus',p.employment_status,'roles',p.roles)
    ORDER BY lower(p.last_name),lower(p.first_name),p.user_id) FROM page p),'[]'::jsonb))::text
   INTO v_result;
 END IF;
 INSERT INTO public.employee_directory_access(actor_user_id,operation,outcome)
 VALUES(p_actor,CASE WHEN p_archive THEN 'ARCHIVE' ELSE 'DIRECTORY' END,CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
CREATE FUNCTION public.epms_employee_security_audit_filtered(p_actor uuid,p_limit integer,p_offset integer,p_operation text,p_outcome text,p_from timestamptz,p_until timestamptz,p_sort text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF public.epms_employee_security_active_position(p_actor) IN ('AUDITOR','AUDITING_MANAGER') AND p_limit BETWEEN 1 AND 100 AND p_offset>=0
 AND p_operation IS NOT NULL AND length(p_operation)<=60 AND p_outcome IS NOT NULL AND length(p_outcome)<=60
 AND p_sort IN ('NEWEST','OLDEST','OPERATION','OUTCOME')
 AND (p_from IS NULL OR p_until IS NULL OR p_from<p_until) THEN
  SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
  WITH events AS (
   SELECT h.event_id,h.actor_user_id,h.target_user_id,h.operation,h.outcome,h.reason,h.occurred_at,h.previous_position,h.position_code,NULL::boolean AS before_restricted,NULL::boolean AS after_restricted
    FROM public.employee_security_position_history h JOIN public.users u ON u.user_id=h.actor_user_id
    WHERE u.organization_id=v_org
   UNION ALL
   SELECT h.event_id,h.actor_user_id,h.target_user_id,h.operation,h.outcome,h.reason,h.occurred_at,NULL::text,NULL::text,h.before_restricted,h.after_restricted
    FROM public.employee_security_restriction_history h JOIN public.users u ON u.user_id=h.actor_user_id
    WHERE u.organization_id=v_org AND h.operation<>'AUDIT_READ'
  ), filtered AS MATERIALIZED (SELECT * FROM events WHERE
   (p_operation='' OR operation=p_operation) AND (p_outcome='' OR outcome=p_outcome)
   AND (p_from IS NULL OR occurred_at>=p_from) AND (p_until IS NULL OR occurred_at<p_until)),
  page AS (SELECT * FROM filtered ORDER BY CASE WHEN p_sort='OPERATION' THEN operation END, CASE WHEN p_sort='OUTCOME' THEN outcome END, CASE WHEN p_sort='OLDEST' THEN occurred_at END ASC, occurred_at DESC,event_id DESC LIMIT p_limit OFFSET p_offset)
  SELECT jsonb_build_object('matchingTotal',(SELECT count(*) FROM filtered),'events',coalesce((SELECT jsonb_agg(
   jsonb_build_object('eventId',e.event_id,'actorUserId',e.actor_user_id,'targetUserId',e.target_user_id,
    'actorName',nullif(trim(concat_ws(' ',a.first_name,a.last_name)),''),
    'targetName',nullif(trim(concat_ws(' ',t.first_name,t.last_name)),''),
    'operation',e.operation,'outcome',e.outcome,'reason',e.reason,'occurredAt',e.occurred_at,'previousPosition',e.previous_position,'positionCode',e.position_code,
    'beforeRestricted',e.before_restricted,'afterRestricted',e.after_restricted)
    ORDER BY CASE WHEN p_sort='OPERATION' THEN e.operation END, CASE WHEN p_sort='OUTCOME' THEN e.outcome END, CASE WHEN p_sort='OLDEST' THEN e.occurred_at END ASC, e.occurred_at DESC,e.event_id DESC) FROM page e
    LEFT JOIN public.users a ON a.user_id=e.actor_user_id AND a.organization_id=v_org
    LEFT JOIN public.users t ON t.user_id=e.target_user_id AND t.organization_id=v_org),'[]'::jsonb))::text INTO v_result;
 END IF;
 INSERT INTO public.employee_security_restriction_history(actor_user_id,operation,outcome)
  VALUES(p_actor,'AUDIT_READ',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_security_restriction_directory(p_actor uuid,p_search text,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_manager boolean; v_result text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_manager:=coalesce(public.epms_employee_security_active_position(p_actor)='CYBERSECURITY_MANAGER',false);
 IF (v_manager OR public.epms_employee_restriction_clearance(p_actor)) AND p_search IS NOT NULL AND length(p_search)<=200
 AND p_limit BETWEEN 1 AND 100 AND p_offset>=0 THEN
  SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
  WITH eligible AS MATERIALIZED (
   SELECT u.user_id,u.first_name,u.last_name,u.email,u.is_active,u.is_archived,u.employment_status,u.security_restricted,u.version,
    public.epms_employee_security_position(u.user_id) AS position_code,
    public.epms_employee_restriction_clearance(u.user_id) AS clearance
   FROM public.users u JOIN public.account_types a USING(account_type_id)
   WHERE u.organization_id=v_org AND a.code='HUMAN' AND u.user_id<>p_actor
    AND (NOT u.is_archived OR u.security_restricted)
    AND (btrim(p_search)<>'' AND position(lower(btrim(p_search)) in lower(concat_ws(' ',u.first_name,u.last_name,u.email)))>0)
  ), page AS (SELECT * FROM eligible ORDER BY lower(last_name),lower(first_name),user_id LIMIT p_limit OFFSET p_offset)
  SELECT jsonb_build_object('canLift',v_manager,'matchingTotal',(SELECT count(*) FROM eligible),
   'employees',coalesce((SELECT jsonb_agg(jsonb_build_object('userId',p.user_id,'name',concat_ws(' ',p.first_name,p.last_name),
    'email',p.email,'active',p.is_active,'archived',p.is_archived,'employmentStatus',p.employment_status,
    'securityRestricted',p.security_restricted,'version',p.version,'position',p.position_code,'clearance',p.clearance)
    ORDER BY lower(p.last_name),lower(p.first_name),p.user_id) FROM page p),'[]'::jsonb))::text INTO v_result;
 END IF;
 IF v_result IS NULL OR btrim(p_search)<>'' THEN
  INSERT INTO public.employee_security_restriction_history(actor_user_id,operation,outcome,reason)
   VALUES(p_actor,'DIRECTORY',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'APPLIED' END,
    concat('Searched for: ',CASE WHEN p_search IS NULL OR length(p_search)>200 THEN '[invalid search]'
      WHEN btrim(p_search)='' THEN '[blank]' ELSE regexp_replace(btrim(p_search),'[[:cntrl:]]',' ','g') END,
      CASE WHEN v_result IS NULL THEN '' ELSE concat(' — ',v_result::jsonb->>'matchingTotal',' matching employee(s)') END));
 END IF;
 RETURN v_result;
END $$;
CREATE FUNCTION public.epms_employee_cybersecurity_dashboard(p_actor uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_position text; v_clearance boolean; v_result text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_position:=public.epms_employee_security_active_position(p_actor);
 IF v_position IN ('CYBERSECURITY_MANAGER','CYBERSECURITY_ANALYST') THEN
  SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
  v_clearance:=v_position='CYBERSECURITY_MANAGER' OR public.epms_employee_restriction_clearance(p_actor);
  WITH people AS MATERIALIZED (
   SELECT u.user_id,u.first_name,u.last_name,concat_ws(' ',u.first_name,u.last_name) AS name,
    u.is_active,u.security_restricted,
    d.department_id IS NOT NULL AND NOT u.is_archived AND u.employment_status<>'SEPARATED' AS cyber,
    CASE WHEN d.department_id IS NOT NULL THEN public.epms_employee_security_position(u.user_id) END AS position_code,
    CASE WHEN d.department_id IS NOT NULL THEN public.epms_employee_security_active_position(u.user_id) END AS active_position,
    CASE WHEN d.department_id IS NOT NULL THEN public.epms_employee_restriction_clearance(u.user_id) ELSE false END AS clearance
   FROM public.users u JOIN public.account_types t USING(account_type_id)
   LEFT JOIN public.employee_security_departments d ON d.organization_id=u.organization_id
    AND d.department_id=u.department_id AND d.department_code='CYBERSECURITY'
   WHERE u.organization_id=v_org AND t.code='HUMAN' AND (NOT u.is_archived OR u.security_restricted)
  )
  SELECT jsonb_build_object('position',v_position,'canRestrict',v_clearance,
   'cyberEmployees',count(*) FILTER (WHERE cyber),
   'activeCyberAccounts',count(*) FILTER (WHERE cyber AND is_active),
   'inactiveCyberAccounts',count(*) FILTER (WHERE cyber AND NOT is_active),
   'cyberManagers',count(*) FILTER (WHERE cyber AND position_code='CYBERSECURITY_MANAGER'),
   'cyberSpecialists',count(*) FILTER (WHERE cyber AND position_code='CYBERSECURITY_ANALYST'),
   'awaitingAppointment',count(*) FILTER (WHERE cyber AND position_code IS NULL),
   'restrictedAccounts',CASE WHEN v_clearance THEN count(*) FILTER (WHERE security_restricted) END,
   'restrictedCyberAccounts',CASE WHEN v_clearance THEN count(*) FILTER (WHERE cyber AND security_restricted) END,
   'clearedSpecialists',CASE WHEN v_position='CYBERSECURITY_MANAGER' THEN count(*) FILTER (WHERE cyber AND clearance) END,
   'unclearedSpecialists',CASE WHEN v_position='CYBERSECURITY_MANAGER' THEN count(*) FILTER (WHERE cyber AND active_position='CYBERSECURITY_ANALYST' AND NOT clearance) END,
   'people',jsonb_build_object(
    'cyberEmployees',coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber),'[]'::jsonb),
    'activeCyberAccounts',coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND is_active),'[]'::jsonb),
    'inactiveCyberAccounts',coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND NOT is_active),'[]'::jsonb),
    'cyberManagers',coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND position_code='CYBERSECURITY_MANAGER'),'[]'::jsonb),
    'cyberSpecialists',coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND position_code='CYBERSECURITY_ANALYST'),'[]'::jsonb),
    'awaitingAppointment',coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND position_code IS NULL),'[]'::jsonb),
    'restrictedAccounts',CASE WHEN v_clearance THEN coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE security_restricted),'[]'::jsonb) END,
    'restrictedCyberAccounts',CASE WHEN v_clearance THEN coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND security_restricted),'[]'::jsonb) END,
    'clearedSpecialists',CASE WHEN v_position='CYBERSECURITY_MANAGER' THEN coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND clearance),'[]'::jsonb) END,
    'unclearedSpecialists',CASE WHEN v_position='CYBERSECURITY_MANAGER' THEN coalesce(jsonb_agg(name ORDER BY lower(last_name),lower(first_name),user_id) FILTER (WHERE cyber AND active_position='CYBERSECURITY_ANALYST' AND NOT clearance),'[]'::jsonb) END))::text INTO v_result FROM people;
 END IF;
 RETURN v_result;
END $$;
ALTER FUNCTION public.epms_employee_directory_filtered(uuid,text,integer,integer,boolean,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_directory_filtered(uuid,text,integer,integer,boolean,uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_directory_filtered(uuid,text,integer,integer,boolean,uuid,text) TO epms_rbac_runtime;
-- Keep the migration owner, matching the existing protected security audit function.
-- V166 deliberately denies the RBAC function owner access to restriction history.
REVOKE ALL ON FUNCTION public.epms_employee_security_audit_filtered(uuid,integer,integer,text,text,timestamptz,timestamptz,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_security_audit_filtered(uuid,integer,integer,text,text,timestamptz,timestamptz,text) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_employee_cybersecurity_dashboard(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_cybersecurity_dashboard(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_cybersecurity_dashboard(uuid) TO epms_rbac_runtime;

-- Portfolio status chart uses the entire authorized population, not the current page.
CREATE OR REPLACE FUNCTION public.epms_project_dashboard(p_actor uuid,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 v_org uuid;
 v_today date;
 v_result jsonb;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 50 OR p_offset IS NULL OR p_offset<0 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid dashboard page';
 END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 SELECT (clock_timestamp() AT TIME ZONE coalesce((SELECT zone_name
  FROM public.project_calendar_timezone_history WHERE organization_id=v_org
  ORDER BY revision DESC LIMIT 1),'UTC'))::date INTO v_today;

 WITH projects_visible AS MATERIALIZED (
  SELECT d.project_id,d.name,d.lifecycle_status_code AS status,d.start_date,d.end_date,
   (public.epms_project_collaboration_actor_eligible(p_actor) AND
    (public.epms_project_effective_pm(p_actor,d.project_id,'PROJECT_READ')
     OR public.epms_project_development_actor(p_actor,d.project_id))) IS TRUE AS task_access
  FROM public.projects d
  WHERE d.organization_id=v_org AND NOT d.is_archived AND d.setup_status_code='FINALIZED'
   -- Match authorized finalized project discovery; task metrics retain their separate predicate.
   AND public.epms_project_portfolio_scope(p_actor,d.project_id)
   AND public.epms_project_collaboration_scope(p_actor,d.project_id)
 ), reports AS MATERIALIZED (
  SELECT d.*,CASE WHEN task_access THEN
    public.epms_task_report(p_actor,d.project_id,'METRICS',1,0)::jsonb END AS metrics
  FROM projects_visible d
 ), work AS MATERIALIZED (
  SELECT t.task_id,t.project_id,t.title,t.due_date,t.lifecycle_status_code AS status,
   a.user_id=p_actor AS mine,
   (t.lifecycle_status_code='IN_REVIEW'
    AND public.epms_project_stage_team_ready(t.project_id,t.participation_id,'DEVELOPMENT')
    AND ((d.status='IN_PROGRESS' AND t.deficiency_event_id IS NULL)
     OR (d.status='RETURNED' AND public.epms_task_corrective_available(t.project_id,t.deficiency_event_id)))
    AND ((public.epms_project_stage_lead(p_actor,t.project_id,t.participation_id,'DEVELOPMENT')
     AND public.epms_project_role_allowed(p_actor,v_org,'TEAM_LEAD','TASK_ASSIGN'))
     OR public.epms_task_delegated_reviewer(p_actor,t.project_id,t.participation_id))
    AND NOT EXISTS(SELECT 1 FROM public.task_assignments prev
     WHERE prev.task_id=t.task_id AND prev.user_id=p_actor)) IS TRUE AS review
  FROM reports d JOIN public.tasks t ON t.project_id=d.project_id
  JOIN public.task_assignments a ON a.task_id=t.task_id AND a.unassigned_at IS NULL
  WHERE d.metrics IS NOT NULL AND NOT t.is_archived AND t.organization_id=v_org
   AND t.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED')
   AND (a.user_id=p_actor OR t.lifecycle_status_code='IN_REVIEW')
   AND public.epms_task_collaboration_scope(p_actor,t.project_id,t.task_id)
   AND public.epms_project_stage_member(a.user_id,t.project_id,t.participation_id,'DEVELOPMENT')
   AND (public.epms_project_role_allowed(a.user_id,v_org,'MEMBER','TASK_UPDATE_ASSIGNED')
    OR public.epms_project_role_allowed(a.user_id,v_org,'TEAM_LEAD','TASK_UPDATE_ASSIGNED'))
 ), page AS (
  SELECT * FROM reports ORDER BY lower(name),project_id LIMIT p_limit OFFSET p_offset
 ), previews AS (
  SELECT task_id,due_date,mine,review,jsonb_build_object('projectId',project_id,'taskId',task_id,
   'title',title,'dueDate',due_date,'status',status) AS card FROM work WHERE mine OR review
 )
 SELECT jsonb_build_object(
  'asOf',v_today,'totalProjects',count(*),'activeProjects',count(*) FILTER(WHERE status='IN_PROGRESS'),
  'completedProjects',count(*) FILTER(WHERE status='COMPLETED'),'taskProjects',count(metrics),
  'projectStatusCounts',(SELECT coalesce(jsonb_object_agg(status,n),'{}'::jsonb) FROM
   (SELECT status,count(*) AS n FROM reports GROUP BY status) counts),
  'myReviews',(SELECT count(*) FROM work WHERE review),
  'myTasks',(SELECT coalesce(jsonb_agg(card ORDER BY due_date,task_id),'[]'::jsonb)
   FROM (SELECT * FROM previews WHERE mine ORDER BY due_date,task_id LIMIT 10) x),
  'reviewTasks',(SELECT coalesce(jsonb_agg(card ORDER BY due_date,task_id),'[]'::jsonb)
   FROM (SELECT * FROM previews WHERE review ORDER BY due_date,task_id LIMIT 10) x),
  'unread',(public.epms_project_notification_unread(p_actor)::jsonb->'unread'),
  'calendar',public.epms_project_portfolio_calendar(p_actor,v_today,v_today+6,10,0)::jsonb,
  'projects',(SELECT coalesce(jsonb_agg(jsonb_build_object('projectId',project_id,'name',name,
    'status',status,'startDate',start_date,'endDate',end_date,'metrics',metrics)
    ORDER BY lower(name),project_id),'[]'::jsonb) FROM page),
  'statusCounts',(SELECT coalesce(jsonb_object_agg(code,n),'{}'::jsonb) FROM
   (SELECT s.key AS code,sum(s.value::bigint) AS n FROM reports r
    CROSS JOIN LATERAL jsonb_each_text(r.metrics#>'{dashboard,statusCounts}') s GROUP BY s.key) counts),
  'total',coalesce(sum((metrics#>>'{total}')::bigint),0),
  'completed',coalesce(sum((metrics#>>'{completed}')::bigint),0),
  'cancelled',coalesce(sum((metrics#>>'{cancelled}')::bigint),0),
  'outstanding',coalesce(sum((metrics#>>'{outstanding}')::bigint),0),
  'overdue',coalesce(sum((metrics#>>'{overdue}')::bigint),0),
  'myOpen',coalesce(sum((metrics#>>'{dashboard,myOpen}')::bigint),0),
  'blocked',coalesce(sum((metrics#>>'{dashboard,blocked}')::bigint),0),
  'upcoming',coalesce(sum((metrics#>>'{dashboard,upcoming}')::bigint),0),
  'unassigned',coalesce(sum((metrics#>>'{dashboard,unassigned}')::bigint),0),
  'recoveryRequired',coalesce(sum((metrics#>>'{dashboard,recoveryRequired}')::bigint),0)
 ) INTO v_result FROM reports;
 RETURN v_result::text;
END $$;
