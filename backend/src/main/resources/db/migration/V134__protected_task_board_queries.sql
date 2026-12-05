-- Task Board: shared filtered, paginated card data and counts; no board-state mutations.
SELECT pg_advisory_xact_lock(1832,12);
CREATE FUNCTION public.epms_task_board(p_actor uuid,p_project uuid,p_team uuid,p_column text,p_search text,
 p_include_cancelled boolean,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_pm boolean; v_zone text; v_result jsonb;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 200 OR p_offset IS NULL OR p_offset<0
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
    t.resume_status_code,p.team_id,tm.name AS team_name,a.user_id AS assignee_id,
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
 page AS (SELECT * FROM filtered ORDER BY due_date,task_id LIMIT p_limit OFFSET p_offset)
 SELECT jsonb_build_object('total',(SELECT count(*) FROM filtered),
  'cards',(SELECT coalesce(jsonb_agg(to_jsonb(page) ORDER BY due_date,task_id),'[]'::jsonb) FROM page),
  'statusCounts',(SELECT coalesce(jsonb_object_agg(board_column,n),'{}'::jsonb)
    FROM (SELECT board_column,count(*) n FROM filtered GROUP BY board_column) q),
  'teamCounts',(SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY team_id,board_column),'[]'::jsonb)
    FROM (SELECT team_id,team_name,board_column,count(*) AS count FROM filtered GROUP BY team_id,team_name,board_column) q))
 INTO v_result;
 RETURN v_result::text;
END $$;

ALTER FUNCTION public.epms_task_board(uuid,uuid,uuid,text,text,boolean,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_board(uuid,uuid,uuid,text,text,boolean,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_board(uuid,uuid,uuid,text,text,boolean,integer,integer) TO epms_rbac_runtime;
