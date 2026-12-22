-- Protected reviewer access history and scoped reviewer-management capabilities.
SELECT pg_advisory_xact_lock(1832,12);
CREATE OR REPLACE FUNCTION public.epms_task_board_sorted(p_actor uuid,p_project uuid,p_team uuid,p_column text,p_search text,
 p_include_cancelled boolean,p_limit integer,p_offset integer,p_sort text,p_label uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_pm boolean; v_zone text; v_result jsonb;
BEGIN
 IF p_sort IS NULL OR p_sort NOT IN ('DUE','START','PRIORITY','TITLE','UPDATED') OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 200 OR p_offset IS NULL OR p_offset<0
  OR length(p_search)>200 OR (p_column IS NOT NULL AND p_column NOT IN
  ('AWAITING','ASSIGNED','IN_PROGRESS','IN_REVIEW','COMPLETED','CANCELLED','ON_HOLD','RETURNED','ACTIVE_PROGRESS','ACTIVE_ASSIGNED','ACTIVE_AWAITING','ACTIVE_REVIEW','RECOVERY')) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Task Board filter';
 END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT organization_id INTO v_org FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND setup_status_code='FINALIZED';
 v_pm:=coalesce(public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ'),false);
 IF v_org IS NULL OR NOT (v_pm OR public.epms_project_development_actor(p_actor,p_project)) THEN
  PERFORM public.epms_project_record_denial(p_actor,'TASK_READ'); RETURN NULL;
 END IF;
 IF p_label IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.labels WHERE project_id=p_project AND label_id=p_label) THEN
  PERFORM public.epms_project_record_denial(p_actor,'TASK_READ'); RETURN NULL; END IF;
 SELECT zone_name INTO v_zone FROM public.project_calendar_timezone_history WHERE organization_id=v_org
  ORDER BY revision DESC LIMIT 1;
 WITH visible AS (
  SELECT t.task_id,t.title,t.priority_code,t.start_date,t.due_date,t.version,t.lifecycle_status_code,
    t.resume_status_code,t.updated_at,t.participation_id,
    NOT public.epms_task_prerequisites_complete(t.task_id) AS blocked,
    CASE WHEN t.lifecycle_status_code='COMPLETED' THEN
     (SELECT concat_ws(' ',u.first_name,u.last_name) FROM public.task_status_history h
      JOIN public.users u ON u.user_id=h.changed_by_user_id
      WHERE h.task_id=t.task_id AND h.new_status_code='IN_REVIEW' AND h.previous_status_code='IN_PROGRESS'
      ORDER BY h.changed_at DESC,h.task_status_history_id DESC LIMIT 1) END AS completed_by,
    coalesce((SELECT a2.unassigned_at IS NOT NULL AND a2.end_reason_code IN ('SECURITY_INELIGIBILITY','TEAM_REPLACEMENT')
      FROM public.task_assignments a2 WHERE a2.task_id=t.task_id ORDER BY a2.assignment_period_number DESC LIMIT 1),false) AS recovery_required,

    (SELECT coalesce(jsonb_agg(jsonb_build_object('label_id',l.label_id,'name',l.name,
      'color_hex',l.color_hex,'is_archived',l.is_archived) ORDER BY lower(l.name),l.label_id),'[]'::jsonb)
     FROM public.task_labels j JOIN public.labels l USING(label_id)
     WHERE j.task_id=t.task_id AND j.removed_at IS NULL) AS labels,p.team_id,tm.name AS team_name,a.user_id AS assignee_id,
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
   AND (p_label IS NULL OR EXISTS(SELECT 1 FROM public.task_labels j WHERE j.task_id=t.task_id
     AND j.label_id=p_label AND j.removed_at IS NULL))
   AND (coalesce(p_include_cancelled,false) OR t.lifecycle_status_code<>'CANCELLED')
   AND (p_search IS NULL OR strpos(lower(t.title),lower(p_search))>0)
 ), classified AS (
  SELECT *, CASE WHEN recovery_required AND assignee_id IS NULL AND lifecycle_status_code NOT IN ('COMPLETED','CANCELLED') THEN 'AWAITING'
    WHEN effective_status='TO_DO' THEN CASE WHEN assignee_id IS NULL THEN 'AWAITING' ELSE 'ASSIGNED' END
    WHEN effective_status='RETURNED' THEN 'IN_PROGRESS' ELSE effective_status END AS board_column FROM visible
 ), filtered AS (SELECT * FROM classified WHERE p_column IS NULL OR board_column=p_column
   OR (p_column IN ('ON_HOLD','RETURNED') AND lifecycle_status_code=p_column)
   OR (p_column='ACTIVE_PROGRESS' AND lifecycle_status_code='IN_PROGRESS')
   OR (p_column='ACTIVE_REVIEW' AND lifecycle_status_code='IN_REVIEW')
   OR (p_column='RECOVERY' AND recovery_required AND assignee_id IS NULL AND lifecycle_status_code NOT IN ('COMPLETED','CANCELLED'))
   OR (p_column='ACTIVE_AWAITING' AND board_column='AWAITING' AND (lifecycle_status_code='TO_DO' OR recovery_required))
   OR (p_column='ACTIVE_ASSIGNED' AND lifecycle_status_code='TO_DO' AND board_column='ASSIGNED')),
 ranked AS (SELECT *,row_number() OVER (ORDER BY
  CASE WHEN p_sort='DUE' THEN due_date END,CASE WHEN p_sort='START' THEN start_date END,
  CASE WHEN p_sort='PRIORITY' THEN CASE priority_code WHEN 'CRITICAL' THEN 4 WHEN 'HIGH' THEN 3
    WHEN 'MEDIUM' THEN 2 ELSE 1 END END DESC,
  CASE WHEN p_sort='TITLE' THEN lower(title) END,CASE WHEN p_sort='UPDATED' THEN updated_at END DESC,task_id) AS row_no
  FROM filtered), page AS (SELECT * FROM ranked ORDER BY row_no LIMIT p_limit OFFSET p_offset)
 SELECT jsonb_build_object('total',(SELECT count(*) FROM filtered),
  'openDeficiencies',(SELECT coalesce(jsonb_agg(jsonb_build_object('deficiency_id',h.deficiency_id,
    'event_id',h.event_id,'required_correction',h.required_correction) ORDER BY h.project_version),'[]'::jsonb)
    FROM public.project_returned_history h JOIN public.projects pr ON pr.project_id=h.project_id
    WHERE h.project_id=p_project AND pr.lifecycle_status_code='RETURNED'
      AND public.epms_task_corrective_available(p_project,h.event_id)
      AND EXISTS(SELECT 1 FROM public.project_team_participations pt WHERE pt.project_id=p_project
        AND public.epms_project_stage_team_ready(p_project,pt.participation_id,'DEVELOPMENT')
        AND (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
          OR (public.epms_project_stage_lead(p_actor,p_project,pt.participation_id,'DEVELOPMENT')
            AND public.epms_project_role_allowed(p_actor,v_org,'TEAM_LEAD','TASK_ASSIGN'))))),
  'reviewTeams',(SELECT coalesce(jsonb_agg(jsonb_build_object('team_id',pt.team_id,'team_name',team.name,
   'participation_id',pt.participation_id,
   'canManage',(public.epms_project_stage_lead(p_actor,p_project,pt.participation_id,'DEVELOPMENT')
    AND public.epms_project_role_allowed(p_actor,pt.organization_id,'TEAM_LEAD','TASK_ASSIGN')
    AND EXISTS(SELECT 1 FROM public.projects pr WHERE pr.project_id=p_project
      AND pr.lifecycle_status_code IN ('PLANNED','IN_PROGRESS','RETURNED','ON_HOLD'))),
  'reviewers',(SELECT coalesce(jsonb_agg(jsonb_build_object('id',u.user_id,'name',concat_ws(' ',u.first_name,u.last_name),
    'lead',public.epms_project_stage_lead(u.user_id,p_project,pt.participation_id,'DEVELOPMENT'))),'[]'::jsonb)
    FROM public.users u JOIN public.team_memberships m ON m.user_id=u.user_id AND m.left_at IS NULL
    JOIN public.project_team_participations p ON p.team_id=m.team_id AND p.participation_id=pt.participation_id
    WHERE (public.epms_project_stage_lead(u.user_id,p_project,p.participation_id,'DEVELOPMENT')
       AND public.epms_project_role_allowed(u.user_id,pt.organization_id,'TEAM_LEAD','TASK_ASSIGN'))
       OR public.epms_task_delegated_reviewer(u.user_id,p_project,p.participation_id))
   ) ORDER BY team.name),'[]'::jsonb)
    FROM public.project_team_participations pt JOIN public.teams team ON team.team_id=pt.team_id
    WHERE pt.project_id=p_project AND pt.ended_at IS NULL AND pt.team_function_code='DEVELOPMENT'
     AND (v_pm OR (public.epms_project_stage_lead(p_actor,p_project,pt.participation_id,'DEVELOPMENT')
     AND public.epms_project_role_allowed(p_actor,pt.organization_id,'TEAM_LEAD','TASK_ASSIGN')))),
  'cards',(SELECT coalesce(jsonb_agg(to_jsonb(page)-'row_no' ORDER BY row_no),'[]'::jsonb) FROM page),
  'statusCounts',(SELECT coalesce(jsonb_object_agg(board_column,n),'{}'::jsonb)
    FROM (SELECT board_column,count(*) n FROM filtered GROUP BY board_column) q),
  'teamCounts',(SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY team_id,board_column),'[]'::jsonb)
    FROM (SELECT team_id,team_name,board_column,count(*) AS count FROM filtered GROUP BY team_id,team_name,board_column) q))
 INTO v_result;
 RETURN v_result::text;
END $$;

CREATE FUNCTION public.epms_task_reviewer_history(p_actor uuid,p_project uuid,p_participation uuid,
 p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 OR p_offset IS NULL OR p_offset<0 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid reviewer history page';
 END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT pt.organization_id INTO v_org FROM public.project_team_participations pt
 JOIN public.projects pr ON pr.project_id=pt.project_id AND pr.organization_id=pt.organization_id
 WHERE pt.project_id=p_project AND pt.participation_id=p_participation AND pt.ended_at IS NULL
  AND pt.team_function_code='DEVELOPMENT' AND NOT pr.is_archived AND pr.setup_status_code='FINALIZED';
 IF v_org IS NULL OR NOT coalesce((public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
    OR (public.epms_project_stage_lead(p_actor,p_project,p_participation,'DEVELOPMENT')
      AND public.epms_project_role_allowed(p_actor,v_org,'TEAM_LEAD','TASK_ASSIGN'))),false) THEN
  PERFORM public.epms_project_record_denial(p_actor,'TASK_READ'); RETURN NULL;
 END IF;
 WITH scoped AS (
  SELECT h.event_id,h.operation_code,h.reason,h.occurred_at,
   concat_ws(' ',reviewer.first_name,reviewer.last_name) AS reviewer_name,
   concat_ws(' ',actor.first_name,actor.last_name) AS actor_name
  FROM public.task_reviewer_delegation_history h
  JOIN public.users reviewer ON reviewer.user_id=h.reviewer_user_id AND reviewer.organization_id=h.organization_id
  JOIN public.users actor ON actor.user_id=h.actor_user_id AND actor.organization_id=h.organization_id
  WHERE h.organization_id=v_org AND h.project_id=p_project AND h.participation_id=p_participation
 ), page AS (
  SELECT * FROM scoped ORDER BY occurred_at DESC,event_id DESC LIMIT p_limit OFFSET p_offset
 )
 SELECT jsonb_build_object('total',(SELECT count(*) FROM scoped),
  'events',(SELECT coalesce(jsonb_agg(to_jsonb(page) ORDER BY occurred_at DESC,event_id DESC),'[]'::jsonb) FROM page))
 INTO v_result;
 RETURN v_result::text;
END $$;
ALTER FUNCTION public.epms_task_reviewer_history(uuid,uuid,uuid,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_reviewer_history(uuid,uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_reviewer_history(uuid,uuid,uuid,integer,integer) TO epms_rbac_runtime;
