-- Add dashboard aggregates to the existing protected task metrics contract.
SELECT pg_advisory_xact_lock(1832,12);
CREATE OR REPLACE FUNCTION public.epms_task_report(p_actor uuid,p_project uuid,p_mode text,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text; v_count integer; v_zone text; v_today date;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_mode IS NULL OR p_mode NOT IN ('METRICS','CSV','XLSX','PDF') OR p_offset>10000 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Task report'; END IF;
 SELECT organization_id INTO v_org FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND setup_status_code='FINALIZED';
 IF v_org IS NULL OR NOT public.epms_project_collaboration_actor_eligible(p_actor)
 OR NOT (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
  OR public.epms_project_development_actor(p_actor,p_project)) THEN
  PERFORM public.epms_project_record_denial(p_actor,'TASK_READ'); RETURN NULL; END IF;
 SELECT zone_name INTO v_zone FROM public.project_calendar_timezone_history WHERE organization_id=v_org ORDER BY revision DESC LIMIT 1;
 v_today := (clock_timestamp() AT TIME ZONE coalesce(v_zone,'UTC'))::date;
 WITH visible AS MATERIALIZED (
 SELECT t.task_id,t.title,t.lifecycle_status_code AS status,t.start_date,t.due_date,p.team_id,tm.name AS team_name,
  t.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED') AND t.due_date<
   v_today AS overdue,
  a.user_id AS assignee_id,
  NOT public.epms_task_prerequisites_complete(t.task_id) AS blocked,
  coalesce((SELECT a2.unassigned_at IS NOT NULL AND a2.end_reason_code IN ('SECURITY_INELIGIBILITY','TEAM_REPLACEMENT')
    FROM public.task_assignments a2 WHERE a2.task_id=t.task_id ORDER BY a2.assignment_period_number DESC LIMIT 1),false) AS recovery_required,
  coalesce((SELECT sum(e.duration_minutes) FROM public.time_entries e WHERE e.task_id=t.task_id
   AND (e.user_id=p_actor OR public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
   OR public.epms_project_stage_lead(p_actor,p_project,t.participation_id,'DEVELOPMENT'))),0) AS work_minutes
 FROM public.tasks t JOIN public.project_team_participations p USING(participation_id)
 JOIN public.teams tm USING(team_id)
 LEFT JOIN public.task_assignments a ON a.task_id=t.task_id AND a.unassigned_at IS NULL
 AND public.epms_project_stage_member(a.user_id,p_project,t.participation_id,'DEVELOPMENT')
 AND (public.epms_project_role_allowed(a.user_id,t.organization_id,'MEMBER','TASK_UPDATE_ASSIGNED')
 OR public.epms_project_role_allowed(a.user_id,t.organization_id,'TEAM_LEAD','TASK_UPDATE_ASSIGNED'))
 WHERE t.project_id=p_project AND NOT t.is_archived
 AND public.epms_task_collaboration_scope(p_actor,p_project,t.task_id)),
 page AS (SELECT * FROM visible ORDER BY due_date,task_id LIMIT p_limit OFFSET p_offset),
 teams AS (SELECT team_id,team_name,count(*) AS total,count(*) FILTER (WHERE status='COMPLETED') AS completed,
  count(*) FILTER (WHERE status NOT IN ('COMPLETED','CANCELLED')) AS outstanding,
  count(*) FILTER (WHERE overdue) AS overdue,sum(work_minutes) AS visible_work_minutes FROM visible GROUP BY team_id,team_name)
 SELECT CASE WHEN p_mode='METRICS' THEN jsonb_build_object('total',(SELECT count(*) FROM visible),
  'completed',(SELECT count(*) FROM visible WHERE status='COMPLETED'),
  'cancelled',(SELECT count(*) FROM visible WHERE status='CANCELLED'),
  'outstanding',(SELECT count(*) FROM visible WHERE status NOT IN ('COMPLETED','CANCELLED')),
  'overdue',(SELECT count(*) FROM visible WHERE overdue),
  'completionPercent',(SELECT coalesce(round(100.0*count(*) FILTER (WHERE status='COMPLETED')/
    nullif(count(*) FILTER (WHERE status<>'CANCELLED'),0),2),0) FROM visible),
  'visibleWorkMinutes',(SELECT coalesce(sum(work_minutes),0) FROM visible),
  'dashboard',jsonb_build_object('myOpen',(SELECT count(*) FROM visible WHERE status NOT IN ('COMPLETED','CANCELLED') AND assignee_id=p_actor),
   'unassigned',(SELECT count(*) FROM visible WHERE status NOT IN ('COMPLETED','CANCELLED') AND assignee_id IS NULL),
   'blocked',(SELECT count(*) FROM visible WHERE status NOT IN ('COMPLETED','CANCELLED') AND blocked),
   'recoveryRequired',(SELECT count(*) FROM visible WHERE status NOT IN ('COMPLETED','CANCELLED') AND recovery_required AND assignee_id IS NULL),
   'upcoming',(SELECT count(*) FROM visible WHERE status NOT IN ('COMPLETED','CANCELLED') AND due_date BETWEEN v_today AND v_today+6),
   'statusCounts',(SELECT coalesce(jsonb_object_agg(status,n),'{}'::jsonb) FROM
    (SELECT status,count(*) n FROM visible GROUP BY status) q),
   'teamStatusCounts',(SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY team_id,status),'[]'::jsonb) FROM
    (SELECT team_id,team_name,status,count(*) AS count FROM visible GROUP BY team_id,team_name,status) q)),
  'teams',(SELECT coalesce(jsonb_agg(to_jsonb(teams) ORDER BY team_id),'[]'::jsonb) FROM teams))::text
 WHEN p_mode='CSV' THEN 'taskId,title,status,startDate,dueDate,team,visibleWorkMinutes'||chr(13)||chr(10)||coalesce((SELECT string_agg(
  public.epms_project_csv_cell(task_id::text)||','||public.epms_project_csv_cell(title)||','||
  public.epms_project_csv_cell(status)||','||public.epms_project_csv_cell(start_date::text)||','||
  public.epms_project_csv_cell(due_date::text)||','||public.epms_project_csv_cell(team_name)||','||
  public.epms_project_csv_cell(work_minutes::text),chr(13)||chr(10) ORDER BY due_date,task_id) FROM page),'')
 ELSE (SELECT coalesce(jsonb_agg(jsonb_build_object('projectId',task_id,'name',title,'status',status,
  'startDate',start_date,'endDate',due_date,'team',team_name,'workMinutes',work_minutes) ORDER BY due_date,task_id),'[]'::jsonb)::text FROM page) END,
 (SELECT count(*)::integer FROM page) INTO v_result,v_count;
 IF p_mode<>'METRICS' THEN INSERT INTO public.task_export_history(organization_id,project_id,actor_user_id,format_code,
  page_limit,page_offset,row_count) VALUES(v_org,p_project,p_actor,p_mode,p_limit,p_offset,v_count); END IF;
 RETURN v_result;
END $$;

