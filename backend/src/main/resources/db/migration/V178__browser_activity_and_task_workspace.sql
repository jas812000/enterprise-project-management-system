-- Server-enforced browser inactivity, independent of access-token expiry.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.browser_idle_policy (
 singleton boolean PRIMARY KEY CHECK(singleton),
 minutes integer NOT NULL CHECK(minutes BETWEEN 2 AND 30));
INSERT INTO public.browser_idle_policy VALUES(true,30);
CREATE TABLE public.browser_idle_changes (
 actor_id uuid NOT NULL REFERENCES public.users(user_id),
 changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 old_minutes integer NOT NULL, new_minutes integer NOT NULL);
REVOKE ALL ON public.browser_idle_policy,public.browser_idle_changes FROM PUBLIC,epms_app,epms_rbac_runtime;
GRANT SELECT ON public.browser_idle_policy TO epms_auth_function_owner,epms_rbac_function_owner;
GRANT UPDATE(minutes) ON public.browser_idle_policy TO epms_rbac_function_owner;
GRANT INSERT ON public.browser_idle_changes TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_browser_policy(p_actor uuid,p_minutes integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE admin_ok boolean; old_limit integer;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT EXISTS(SELECT 1 FROM public.security_user_roles a
   JOIN public.security_roles r ON r.role_id=a.role_id
   JOIN public.account_types kind ON kind.account_type_id=u.account_type_id
   WHERE a.user_id=p_actor AND r.code='SYSTEM_ADMIN' AND kind.code='HUMAN' AND r.is_active
    AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
    AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()))
 INTO admin_ok FROM public.users u WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived;
 IF admin_ok IS NULL THEN RETURN NULL; END IF;
 SELECT minutes INTO STRICT old_limit FROM public.browser_idle_policy;
 IF p_minutes IS NOT NULL THEN
  IF NOT admin_ok OR p_minutes NOT BETWEEN 2 AND 30 THEN RETURN NULL; END IF;
  INSERT INTO public.browser_idle_changes(actor_id,old_minutes,new_minutes) VALUES(p_actor,old_limit,p_minutes);
  UPDATE public.browser_idle_policy SET minutes=p_minutes WHERE singleton;
 END IF;
 RETURN jsonb_build_object('minutes',coalesce(p_minutes,old_limit),'administrator',admin_ok)::text;
END $$;
ALTER FUNCTION public.epms_browser_policy(uuid,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_browser_policy(uuid,integer) FROM PUBLIC,epms_app;
GRANT EXECUTE ON FUNCTION public.epms_browser_policy(uuid,integer) TO epms_rbac_runtime;

CREATE OR REPLACE FUNCTION public.epms_auth_servlet_deadlines_valid(p_now timestamptz,p_activity timestamptz,
 p_idle timestamptz,p_absolute timestamptz,p_created timestamptz)
RETURNS boolean LANGUAGE sql IMMUTABLE STRICT SET search_path=pg_catalog AS $$
 SELECT p_activity>=p_created AND p_now>=p_activity AND p_now<p_idle AND p_now<p_absolute
$$;
CREATE OR REPLACE FUNCTION public.epms_auth_servlet_validate(p_user uuid,p_session uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s public.user_auth_sessions%ROWTYPE; v_now timestamptz;
BEGIN
 IF p_user IS NULL OR p_session IS NULL THEN RETURN false; END IF;
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_user::text,82302026));
 SELECT * INTO s FROM public.user_auth_sessions WHERE user_id=p_user AND session_id=p_session
  AND session_kind='SERVLET' FOR UPDATE;
 IF NOT FOUND THEN RETURN false; END IF;
 v_now:=clock_timestamp();
 IF s.revoked_at IS NOT NULL OR NOT public.epms_auth_servlet_deadlines_valid(
  v_now,s.last_activity_at,s.idle_expires_at,s.absolute_expires_at,s.created_at)
 OR v_now>=s.last_activity_at+make_interval(mins=>(SELECT minutes FROM public.browser_idle_policy))
 OR NOT public.epms_auth_servlet_eligible(p_user,s.credential_version,v_now) THEN RETURN false; END IF;
 RETURN true;
END $$;
CREATE FUNCTION public.epms_browser_activity(p_user uuid,p_session uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s public.user_auth_sessions%ROWTYPE; v_now timestamptz;
BEGIN
 IF p_user IS NULL OR p_session IS NULL THEN RETURN false; END IF;
 PERFORM pg_advisory_xact_lock_shared(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_user::text,82302026));
 SELECT * INTO s FROM public.user_auth_sessions WHERE user_id=p_user AND session_id=p_session
  AND session_kind='SERVLET' FOR UPDATE;
 IF NOT FOUND THEN RETURN false; END IF;
 v_now:=clock_timestamp();
 IF s.revoked_at IS NOT NULL OR NOT public.epms_auth_servlet_deadlines_valid(
  v_now,s.last_activity_at,s.idle_expires_at,s.absolute_expires_at,s.created_at)
 OR v_now>=s.last_activity_at+make_interval(mins=>(SELECT minutes FROM public.browser_idle_policy))
 OR NOT public.epms_auth_servlet_eligible(p_user,s.credential_version,v_now) THEN RETURN false; END IF;
 UPDATE public.user_auth_sessions SET last_activity_at=v_now,
  idle_expires_at=least(v_now+interval '30 minutes',s.absolute_expires_at)
 WHERE session_id=p_session;
 RETURN true;
END $$;

ALTER FUNCTION public.epms_browser_activity(uuid,uuid) OWNER TO epms_auth_function_owner;
REVOKE ALL ON FUNCTION public.epms_browser_activity(uuid,uuid) FROM PUBLIC,epms_rbac_runtime;
GRANT EXECUTE ON FUNCTION public.epms_browser_activity(uuid,uuid) TO epms_app;
CREATE OR REPLACE FUNCTION public.epms_task_board_sorted(p_actor uuid,p_project uuid,p_team uuid,p_column text,p_search text,
 p_include_cancelled boolean,p_limit integer,p_offset integer,p_sort text,p_label uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_pm boolean; v_zone text; v_result jsonb;
BEGIN
 IF p_sort IS NULL OR p_sort NOT IN ('DUE','START','PRIORITY','TITLE','UPDATED') OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 200 OR p_offset IS NULL OR p_offset<0
  OR length(p_search)>200 OR (p_column IS NOT NULL AND p_column NOT IN
  ('AWAITING','ASSIGNED','IN_PROGRESS','IN_REVIEW','COMPLETED','CANCELLED','ON_HOLD','RETURNED','ACTIVE_PROGRESS','ACTIVE_ASSIGNED','ACTIVE_AWAITING','ACTIVE_REVIEW')) THEN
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
  SELECT *, CASE WHEN effective_status='TO_DO' THEN CASE WHEN assignee_id IS NULL THEN 'AWAITING' ELSE 'ASSIGNED' END
    WHEN effective_status='RETURNED' THEN 'IN_PROGRESS' ELSE effective_status END AS board_column FROM visible
 ), filtered AS (SELECT * FROM classified WHERE p_column IS NULL OR board_column=p_column
   OR (p_column IN ('ON_HOLD','RETURNED') AND lifecycle_status_code=p_column)
   OR (p_column='ACTIVE_PROGRESS' AND lifecycle_status_code='IN_PROGRESS')
   OR (p_column='ACTIVE_REVIEW' AND lifecycle_status_code='IN_REVIEW')
   OR (p_column IN ('ACTIVE_ASSIGNED','ACTIVE_AWAITING') AND lifecycle_status_code='TO_DO'
     AND board_column=substr(p_column,8))),
 ranked AS (SELECT *,row_number() OVER (ORDER BY
  CASE WHEN p_sort='DUE' THEN due_date END,CASE WHEN p_sort='START' THEN start_date END,
  CASE WHEN p_sort='PRIORITY' THEN CASE priority_code WHEN 'CRITICAL' THEN 4 WHEN 'HIGH' THEN 3
    WHEN 'MEDIUM' THEN 2 ELSE 1 END END DESC,
  CASE WHEN p_sort='TITLE' THEN lower(title) END,CASE WHEN p_sort='UPDATED' THEN updated_at END DESC,task_id) AS row_no
  FROM filtered), page AS (SELECT * FROM ranked ORDER BY row_no LIMIT p_limit OFFSET p_offset)
 SELECT jsonb_build_object('total',(SELECT count(*) FROM filtered),
  'reviewTeams',(SELECT coalesce(jsonb_agg(jsonb_build_object('team_id',pt.team_id,'team_name',team.name,
   'participation_id',pt.participation_id,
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
     AND public.epms_project_stage_lead(p_actor,p_project,pt.participation_id,'DEVELOPMENT')
     AND public.epms_project_role_allowed(p_actor,pt.organization_id,'TEAM_LEAD','TASK_ASSIGN')),
  'cards',(SELECT coalesce(jsonb_agg(to_jsonb(page)-'row_no' ORDER BY row_no),'[]'::jsonb) FROM page),
  'statusCounts',(SELECT coalesce(jsonb_object_agg(board_column,n),'{}'::jsonb)
    FROM (SELECT board_column,count(*) n FROM filtered GROUP BY board_column) q),
  'teamCounts',(SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY team_id,board_column),'[]'::jsonb)
    FROM (SELECT team_id,team_name,board_column,count(*) AS count FROM filtered GROUP BY team_id,team_name,board_column) q))
 INTO v_result;
 RETURN v_result::text;
END $$;
CREATE OR REPLACE FUNCTION public.epms_task_history(p_actor uuid,p_project uuid,p_task uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_task public.tasks%ROWTYPE; v_management boolean;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT t.* INTO v_task FROM public.tasks t JOIN public.projects p ON p.project_id=t.project_id
 WHERE t.task_id=p_task AND t.project_id=p_project AND NOT t.is_archived AND NOT p.is_archived
 AND p.setup_status_code='FINALIZED';
 v_management:=coalesce(public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ') OR
  public.epms_project_stage_lead(p_actor,p_project,v_task.participation_id,'DEVELOPMENT'),false);
 IF v_task.task_id IS NULL OR NOT (v_management OR coalesce(public.epms_project_stage_member(
  p_actor,p_project,v_task.participation_id,'DEVELOPMENT'),false)) THEN
  PERFORM public.epms_project_record_denial(p_actor,'TASK_HISTORY_READ'); RETURN NULL;
 END IF;
 RETURN jsonb_build_object('taskId',p_task,

  'canReview',coalesce((public.epms_project_stage_lead(p_actor,p_project,v_task.participation_id,'DEVELOPMENT')
    AND public.epms_project_role_allowed(p_actor,v_task.organization_id,'TEAM_LEAD','TASK_ASSIGN')
    OR public.epms_task_delegated_reviewer(p_actor,p_project,v_task.participation_id))
    AND NOT EXISTS(SELECT 1 FROM public.task_assignments a WHERE a.task_id=p_task AND a.user_id=p_actor),false),
  'reviewers',(SELECT coalesce(jsonb_agg(jsonb_build_object('id',u.user_id,'name',concat_ws(' ',u.first_name,u.last_name),
    'lead',public.epms_project_stage_lead(u.user_id,p_project,v_task.participation_id,'DEVELOPMENT'))),'[]'::jsonb)
    FROM public.users u JOIN public.team_memberships m ON m.user_id=u.user_id AND m.left_at IS NULL
    JOIN public.project_team_participations p ON p.team_id=m.team_id AND p.participation_id=v_task.participation_id
    WHERE (public.epms_project_stage_lead(u.user_id,p_project,p.participation_id,'DEVELOPMENT')
       AND public.epms_project_role_allowed(u.user_id,v_task.organization_id,'TEAM_LEAD','TASK_ASSIGN'))
       OR public.epms_task_delegated_reviewer(u.user_id,p_project,p.participation_id)),
  'assignments',(SELECT coalesce(jsonb_agg(jsonb_build_object('user_id',a.user_id,
    'name',concat_ws(' ',u.first_name,u.last_name),'assigned_at',a.assigned_at,'unassigned_at',a.unassigned_at,
    'end_reason_code',CASE WHEN v_management THEN a.end_reason_code END,
    'end_comment',CASE WHEN v_management THEN a.end_comment END) ORDER BY a.assignment_period_number),'[]'::jsonb)
    FROM public.task_assignments a JOIN public.users u ON u.user_id=a.user_id
    WHERE a.task_id=p_task AND (v_management OR a.user_id=p_actor OR a.unassigned_at IS NULL)),
  'statuses',(SELECT coalesce(jsonb_agg(jsonb_build_object('actor',concat_ws(' ',u.first_name,u.last_name),
    'previous_status_code',h.previous_status_code,'new_status_code',h.new_status_code,'changed_at',h.changed_at,
    'reason_code',CASE WHEN v_management OR h.new_status_code IN ('RETURNED','COMPLETED','CANCELLED','ON_HOLD') THEN h.reason_code END,
    'comment',CASE WHEN v_management OR (h.reason_code IS DISTINCT FROM 'ASSIGNMENT_RECOVERY' AND h.new_status_code IN ('RETURNED','COMPLETED','CANCELLED','ON_HOLD','IN_REVIEW')) THEN h.comment END)
    ORDER BY h.changed_at,h.task_status_history_id),'[]'::jsonb)
    FROM public.task_status_history h JOIN public.users u ON u.user_id=h.changed_by_user_id WHERE h.task_id=p_task),
  'definitions',(SELECT coalesce(jsonb_agg(jsonb_build_object('version',h.version,'occurred_at',h.occurred_at,
    'snapshot',jsonb_build_object('title',h.snapshot->>'title')) ORDER BY h.version),'[]'::jsonb)
    FROM public.task_definition_history h WHERE h.task_id=p_task AND (v_management OR h.version=0)),
  'dependencies',(SELECT coalesce(jsonb_agg(jsonb_build_object('depends_on_task_id',t.task_id,'title',t.title,
    'created_at',d.created_at,'removed_at',d.removed_at,'removal_reason',CASE WHEN v_management THEN d.removal_reason END,
    'status',t.lifecycle_status_code) ORDER BY d.created_at),'[]'::jsonb)
    FROM public.task_dependencies d JOIN public.tasks t ON t.task_id=d.depends_on_task_id
    WHERE d.task_id=p_task AND t.project_id=p_project AND NOT t.is_archived AND
    (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
      OR public.epms_project_stage_member(p_actor,p_project,t.participation_id,'DEVELOPMENT'))),
  'dependents',(SELECT coalesce(jsonb_agg(jsonb_build_object('id',t.task_id,'title',t.title) ORDER BY t.title),'[]'::jsonb)
    FROM public.task_dependencies d JOIN public.tasks t ON t.task_id=d.task_id
    WHERE d.depends_on_task_id=p_task AND d.removed_at IS NULL AND t.project_id=p_project AND NOT t.is_archived
    AND (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
      OR public.epms_project_stage_member(p_actor,p_project,t.participation_id,'DEVELOPMENT'))))::text;
END $$;
