-- Phase 24 F2.1: aggregate-only dashboards; do not expand operational task scope.
SELECT pg_advisory_xact_lock(1832,12);

CREATE FUNCTION public.epms_dashboard_task_completion(p_project uuid) RETURNS integer
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT round(100.0 * count(*) FILTER (WHERE lifecycle_status_code='COMPLETED')
   / nullif(count(*),0))::integer
 FROM public.tasks WHERE project_id=p_project AND NOT is_archived
  AND lifecycle_status_code<>'CANCELLED'
$$;
ALTER FUNCTION public.epms_dashboard_task_completion(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_dashboard_task_completion(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE OR REPLACE FUNCTION public.epms_project_assistant_directory(p_actor uuid,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result jsonb;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_offset>10000 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid assistant directory page'; END IF;
 WITH scoped AS MATERIALIZED (
  SELECT d.project_id,d.name,coalesce(d.lifecycle_status_code,d.setup_status_code) AS status,d.start_date,d.end_date
  FROM public.projects d WHERE EXISTS(SELECT 1 FROM public.project_assistant_scope_events e
   WHERE e.project_id=d.project_id AND e.assistant_id=p_actor)
   AND public.epms_project_assistant_scope(p_actor,d.project_id) IS NOT NULL
 ), page AS (
  SELECT * FROM scoped ORDER BY lower(name),project_id LIMIT p_limit OFFSET p_offset
 )
 SELECT jsonb_build_object('total',(SELECT count(*) FROM scoped),
  'statusCounts',(SELECT coalesce(jsonb_object_agg(status,n),'{}'::jsonb) FROM
    (SELECT status,count(*) AS n FROM scoped GROUP BY status) x),
  'projects',
  (SELECT coalesce(jsonb_agg(jsonb_build_object('projectId',project_id,'name',name,'status',status,
   'startDate',start_date,'endDate',end_date,'taskCompletion',CASE WHEN status<>'PENDING_SETUP' THEN public.epms_dashboard_task_completion(project_id) END) ORDER BY lower(name),project_id),'[]'::jsonb) FROM page))
 INTO v_result;
 RETURN v_result::text;
END $$;

CREATE OR REPLACE FUNCTION public.epms_employee_directory_filtered(p_actor uuid,p_search text,p_limit integer,p_offset integer,p_archive boolean,p_department uuid,p_account text)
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
   'overview',CASE WHEN NOT p_archive AND p_search='' AND p_department IS NULL AND p_account='ALL' THEN
   (SELECT jsonb_build_object('total',count(*),'activeAccounts',count(*) FILTER(WHERE is_active),
    'inactiveAccounts',count(*) FILTER(WHERE NOT is_active),
    'activeEmployees',count(*) FILTER(WHERE employment_status='ACTIVE'),
    'suspendedEmployees',count(*) FILTER(WHERE employment_status='SUSPENDED'),
    'unassignedDepartment',count(*) FILTER(WHERE department_id IS NULL),
    'awaitingJob',count(*) FILTER(WHERE department_id IS NOT NULL AND job_code IS NULL),
    'departments',(SELECT coalesce(jsonb_agg(jsonb_build_object('id',department_id,'name',coalesce(department_name,'Unassigned'),
          'count',n) ORDER BY department_name NULLS LAST,department_id),'[]'::jsonb)
       FROM (SELECT department_id,department_name,count(*) AS n FROM employees GROUP BY department_id,department_name) groups))
     FROM employees) END,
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
     OR public.epms_project_development_actor(p_actor,d.project_id))) IS TRUE AS task_access,
   public.epms_project_role_allowed(p_actor,v_org,'VIEWER','PROJECT_READ')
    AND public.epms_employee_job_code(p_actor)='VIEWER' AS stakeholder,
   (public.epms_employee_job_code(p_actor)='PAD_TEAM_LEAD' AND EXISTS(
      SELECT 1 FROM public.project_team_participations p WHERE p.project_id=d.project_id
      AND p.team_function_code='DELIVERY' AND public.epms_project_delivery_lead(p_actor,d.project_id,p.participation_id)
   )) IS TRUE AS delivery_lead
  FROM public.projects d
  WHERE d.organization_id=v_org AND NOT d.is_archived AND d.setup_status_code='FINALIZED'
   -- Match authorized finalized project discovery; task metrics retain their separate predicate.
   AND public.epms_project_portfolio_scope(p_actor,d.project_id)
   AND public.epms_project_collaboration_scope(p_actor,d.project_id)
 ), reports AS MATERIALIZED (
  SELECT d.*,CASE WHEN task_access THEN
    public.epms_task_report(p_actor,d.project_id,'METRICS',1,0)::jsonb END AS metrics,
   CASE WHEN stakeholder OR delivery_lead THEN public.epms_dashboard_task_completion(project_id) END AS task_completion,
   CASE WHEN delivery_lead THEN CASE
     WHEN status IN ('DELIVERED','COMPLETED') THEN 'DELIVERED'
     WHEN status='CANCELLED' THEN 'CANCELLED'
     WHEN status='ON_HOLD' THEN 'ON_HOLD'
     WHEN public.epms_project_delivery_ready(project_id) THEN 'READY_FOR_DELIVERY'
     WHEN (public.epms_project_delivery_assignment(project_id)).event_id IS NOT NULL THEN 'DELIVERY_IN_PROGRESS'
     WHEN public.epms_project_final_review_approved(project_id) THEN 'AWAITING_DELIVERY_ASSIGNMENT'
     ELSE 'AWAITING_ASSURANCE' END END AS delivery_stage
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
  'deliveryCounts',(SELECT coalesce(jsonb_object_agg(delivery_stage,n),'{}'::jsonb) FROM
   (SELECT delivery_stage,count(*) AS n FROM reports WHERE delivery_stage IS NOT NULL GROUP BY delivery_stage) counts),
  'myReviews',(SELECT count(*) FROM work WHERE review),
  'myTasks',(SELECT coalesce(jsonb_agg(card ORDER BY due_date,task_id),'[]'::jsonb)
   FROM (SELECT * FROM previews WHERE mine ORDER BY due_date,task_id LIMIT 10) x),
  'reviewTasks',(SELECT coalesce(jsonb_agg(card ORDER BY due_date,task_id),'[]'::jsonb)
   FROM (SELECT * FROM previews WHERE review ORDER BY due_date,task_id LIMIT 10) x),
  'unread',(public.epms_project_notification_unread(p_actor)::jsonb->'unread'),
  'calendar',public.epms_project_portfolio_calendar(p_actor,v_today,v_today+6,10,0)::jsonb,
  'projects',(SELECT coalesce(jsonb_agg(jsonb_build_object('projectId',project_id,'name',name,
    'status',status,'startDate',start_date,'endDate',end_date,'metrics',metrics,'taskCompletion',task_completion,'deliveryStage',delivery_stage)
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

-- Scoped assistant aggregate detail; no task identifiers or row access.
CREATE OR REPLACE FUNCTION public.epms_project_assistant_read(p_actor uuid,p_project uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF public.epms_project_assistant_scope(p_actor,p_project) IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Assistant project read denied'; END IF;
 SELECT jsonb_build_object('projectId',d.project_id,'name',d.name,'description',d.description,
  'startDate',d.start_date,'endDate',d.end_date,'version',d.version,'setupStatus',d.setup_status_code,
   'lifecycleStatus',d.lifecycle_status_code,
  'taskCompletion',CASE WHEN d.setup_status_code<>'PENDING_SETUP' THEN public.epms_dashboard_task_completion(d.project_id) END,
  'taskStatusCounts',CASE WHEN d.setup_status_code='PENDING_SETUP' THEN '{}'::jsonb ELSE
    (SELECT coalesce(jsonb_object_agg(status,n),'{}'::jsonb) FROM
      (SELECT t.lifecycle_status_code status,count(*) n FROM public.tasks t
       WHERE t.project_id=d.project_id AND NOT t.is_archived GROUP BY t.lifecycle_status_code) counts) END)::text INTO v_result FROM public.projects d WHERE d.project_id=p_project;
 RETURN v_result;
END $$;
