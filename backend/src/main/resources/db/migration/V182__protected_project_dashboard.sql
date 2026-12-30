-- Dashboard totals use all authorized rows. Pagination applies only to project detail.
SELECT pg_advisory_xact_lock(1832,12);
CREATE FUNCTION public.epms_project_dashboard(p_actor uuid,p_limit integer,p_offset integer)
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
   AND public.epms_project_portfolio_scope(p_actor,d.project_id)
   AND (public.epms_project_reporting_scope(p_actor,d.project_id)
    OR public.epms_project_development_actor(p_actor,d.project_id))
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

ALTER FUNCTION public.epms_project_dashboard(uuid,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_dashboard(uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_dashboard(uuid,integer,integer) TO epms_rbac_runtime;
