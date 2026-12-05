-- Shared Task Board sorting, scoped metrics and bounded report export.
SELECT pg_advisory_xact_lock(1832,12);
CREATE FUNCTION public.epms_task_board_sorted(p_actor uuid,p_project uuid,p_team uuid,p_column text,p_search text,
 p_include_cancelled boolean,p_limit integer,p_offset integer,p_sort text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_pm boolean; v_zone text; v_result jsonb;
BEGIN
 IF p_sort IS NULL OR p_sort NOT IN ('DUE','START','PRIORITY','TITLE','UPDATED') OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 200 OR p_offset IS NULL OR p_offset<0
  OR length(p_search)>200 OR (p_column IS NOT NULL AND p_column NOT IN
  ('AWAITING','ASSIGNED','IN_PROGRESS','IN_REVIEW','COMPLETED','CANCELLED')) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Task Board filter';
 END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT organization_id INTO v_org FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND setup_status_code='FINALIZED';
 v_pm:=coalesce(public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ'),false);
 IF v_org IS NULL OR NOT (v_pm OR public.epms_project_development_actor(p_actor,p_project)) THEN
  PERFORM public.epms_project_record_denial(p_actor,'TASK_READ'); RETURN NULL;
 END IF;
 SELECT zone_name INTO v_zone FROM public.project_calendar_timezone_history WHERE organization_id=v_org
  ORDER BY revision DESC LIMIT 1;
 WITH visible AS (
  SELECT t.task_id,t.title,t.priority_code,t.start_date,t.due_date,t.version,t.lifecycle_status_code,
    t.resume_status_code,t.updated_at,p.team_id,tm.name AS team_name,a.user_id AS assignee_id,
    CASE WHEN t.lifecycle_status_code='ON_HOLD' THEN t.resume_status_code ELSE t.lifecycle_status_code END AS effective_status,
    (t.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED') AND
     t.due_date < (clock_timestamp() AT TIME ZONE coalesce(v_zone,'UTC'))::date) AS overdue
  FROM public.tasks t JOIN public.project_team_participations p ON p.participation_id=t.participation_id
   JOIN public.teams tm ON tm.team_id=p.team_id
   LEFT JOIN public.task_assignments a ON a.task_id=t.task_id AND a.unassigned_at IS NULL
   AND public.epms_project_stage_member(a.user_id,p_project,t.participation_id,'DEVELOPMENT')
   AND (public.epms_project_role_allowed(a.user_id,t.organization_id,'MEMBER','TASK_UPDATE_ASSIGNED')
    OR public.epms_project_role_allowed(a.user_id,t.organization_id,'TEAM_LEAD','TASK_UPDATE_ASSIGNED'))
  WHERE t.project_id=p_project AND NOT t.is_archived AND (v_pm OR
   public.epms_project_stage_member(p_actor,p_project,t.participation_id,'DEVELOPMENT'))
   AND (p_team IS NULL OR p.team_id=p_team)
   AND (coalesce(p_include_cancelled,false) OR t.lifecycle_status_code<>'CANCELLED')
   AND (p_search IS NULL OR strpos(lower(t.title),lower(p_search))>0)
 ), classified AS (
  SELECT *, CASE WHEN effective_status='TO_DO' THEN CASE WHEN assignee_id IS NULL THEN 'AWAITING' ELSE 'ASSIGNED' END
    WHEN effective_status='RETURNED' THEN 'IN_PROGRESS' ELSE effective_status END AS board_column FROM visible
 ), filtered AS (SELECT * FROM classified WHERE p_column IS NULL OR board_column=p_column),
 ranked AS (SELECT *,row_number() OVER (ORDER BY
  CASE WHEN p_sort='DUE' THEN due_date END,CASE WHEN p_sort='START' THEN start_date END,
  CASE WHEN p_sort='PRIORITY' THEN CASE priority_code WHEN 'CRITICAL' THEN 4 WHEN 'HIGH' THEN 3
    WHEN 'MEDIUM' THEN 2 ELSE 1 END END DESC,
  CASE WHEN p_sort='TITLE' THEN lower(title) END,CASE WHEN p_sort='UPDATED' THEN updated_at END DESC,task_id) AS row_no
  FROM filtered), page AS (SELECT * FROM ranked ORDER BY row_no LIMIT p_limit OFFSET p_offset)
 SELECT jsonb_build_object('total',(SELECT count(*) FROM filtered),
  'cards',(SELECT coalesce(jsonb_agg(to_jsonb(page)-'row_no' ORDER BY row_no),'[]'::jsonb) FROM page),
  'statusCounts',(SELECT coalesce(jsonb_object_agg(board_column,n),'{}'::jsonb)
    FROM (SELECT board_column,count(*) n FROM filtered GROUP BY board_column) q),
  'teamCounts',(SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY team_id,board_column),'[]'::jsonb)
    FROM (SELECT team_id,team_name,board_column,count(*) AS count FROM filtered GROUP BY team_id,team_name,board_column) q))
 INTO v_result;
 RETURN v_result::text;
END $$;

ALTER FUNCTION public.epms_task_board_sorted(uuid,uuid,uuid,text,text,boolean,integer,integer,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_board_sorted(uuid,uuid,uuid,text,text,boolean,integer,integer,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_board_sorted(uuid,uuid,uuid,text,text,boolean,integer,integer,text) TO epms_rbac_runtime;

CREATE OR REPLACE FUNCTION public.epms_task_board(p_actor uuid,p_project uuid,p_team uuid,p_column text,p_search text,
 p_include_cancelled boolean,p_limit integer,p_offset integer) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_task_board_sorted(p_actor,p_project,p_team,p_column,p_search,p_include_cancelled,p_limit,p_offset,'DUE')
$$;
CREATE TABLE public.task_export_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),organization_id uuid NOT NULL,project_id uuid NOT NULL,
 actor_user_id uuid NOT NULL,format_code text NOT NULL CHECK(format_code IN ('CSV','XLSX','PDF')),
 page_limit integer NOT NULL CHECK(page_limit BETWEEN 1 AND 100),page_offset integer NOT NULL CHECK(page_offset BETWEEN 0 AND 10000),
 row_count integer NOT NULL CHECK(row_count BETWEEN 0 AND page_limit),occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY(organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id));
REVOKE ALL ON public.task_export_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,
 epms_attachment_scanner,epms_bootstrap_owner,epms_auth_function_owner;
GRANT SELECT,INSERT ON public.task_export_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_task_exports_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON public.task_export_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_task_report(p_actor uuid,p_project uuid,p_mode text,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text; v_count integer; v_zone text;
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
 WITH visible AS MATERIALIZED (
 SELECT t.task_id,t.title,t.lifecycle_status_code AS status,t.start_date,t.due_date,p.team_id,tm.name AS team_name,
  t.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED') AND t.due_date<
   (clock_timestamp() AT TIME ZONE coalesce(v_zone,'UTC'))::date AS overdue,
  coalesce((SELECT sum(e.duration_minutes) FROM public.time_entries e WHERE e.task_id=t.task_id
   AND (e.user_id=p_actor OR public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
   OR public.epms_project_stage_lead(p_actor,p_project,t.participation_id,'DEVELOPMENT'))),0) AS work_minutes
 FROM public.tasks t JOIN public.project_team_participations p USING(participation_id)
 JOIN public.teams tm USING(team_id) WHERE t.project_id=p_project AND NOT t.is_archived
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

ALTER FUNCTION public.epms_task_report(uuid,uuid,text,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_report(uuid,uuid,text,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_report(uuid,uuid,text,integer,integer) TO epms_rbac_runtime;
