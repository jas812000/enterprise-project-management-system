-- Phase 24 F2.2A: read-only internal Viewer assignments, separate from collaboration scope.
SELECT pg_advisory_xact_lock(1832,12);

-- Immutable authorization evidence; organization and identities are checked at the protected write boundary.
-- Keep historical IDs even if their role assignment or employee job is later removed.
CREATE TABLE public.project_viewer_scope_events (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,
 project_id uuid NOT NULL,
 viewer_id uuid NOT NULL,
 actor_id uuid NOT NULL,
 operation text NOT NULL CHECK(operation IN ('ASSIGN','REVOKE')),
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 role_assignment_id uuid,
 job_assigned_at timestamptz,
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 CHECK(viewer_id<>actor_id),
 CHECK((operation='ASSIGN')=(role_assignment_id IS NOT NULL AND job_assigned_at IS NOT NULL))
);
CREATE INDEX ix_project_viewer_scope_latest ON public.project_viewer_scope_events(project_id,viewer_id,occurred_at DESC,event_id DESC);
CREATE FUNCTION public.epms_viewer_scope_immutable() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Viewer assignment history is immutable'; END $$;
CREATE TRIGGER trg_project_viewer_scope_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_viewer_scope_events
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_viewer_scope_immutable();
REVOKE ALL ON FUNCTION public.epms_viewer_scope_immutable() FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
REVOKE ALL ON public.project_viewer_scope_events
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.project_viewer_scope_events TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_project_viewer_eligible(p_actor uuid,p_org uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
 JOIN public.organizations o ON o.organization_id=u.organization_id
 JOIN public.employee_job_assignments j ON j.user_id=u.user_id AND j.organization_id=u.organization_id
 WHERE u.user_id=p_actor AND u.organization_id=p_org AND u.is_active AND NOT u.is_archived
 AND NOT u.security_restricted AND u.employment_status='ACTIVE' AND a.code='HUMAN' AND a.is_active AND o.is_active
 AND j.job_code='VIEWER' AND public.epms_project_role_allowed(p_actor,p_org,'VIEWER','PROJECT_READ'))
$$;
CREATE FUNCTION public.epms_project_viewer_scope(p_actor uuid,p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (
 SELECT 1 FROM public.project_viewer_scope_events e JOIN public.projects d ON d.project_id=e.project_id AND d.organization_id=e.organization_id
 JOIN public.employee_job_assignments j ON j.user_id=e.viewer_id AND j.assigned_at=e.job_assigned_at
 JOIN public.security_user_roles a ON a.assignment_id=e.role_assignment_id AND a.user_id=e.viewer_id
 JOIN public.security_roles r ON r.role_id=a.role_id
 WHERE e.viewer_id=p_actor AND e.project_id=p_project AND e.operation='ASSIGN'
 AND e.event_id=(SELECT x.event_id FROM public.project_viewer_scope_events x WHERE x.project_id=p_project AND x.viewer_id=p_actor
  ORDER BY x.occurred_at DESC,x.event_id DESC LIMIT 1)
 AND NOT d.is_archived AND d.setup_status_code='FINALIZED'
 AND r.code='VIEWER' AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
 AND public.epms_project_viewer_eligible(p_actor,d.organization_id))
$$;
CREATE FUNCTION public.epms_project_viewer_manage(p_actor uuid,p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.projects d JOIN public.users u ON u.user_id=p_actor AND u.organization_id=d.organization_id
 WHERE d.project_id=p_project AND NOT d.is_archived AND d.setup_status_code='FINALIZED'
 AND u.employment_status='ACTIVE' AND NOT u.security_restricted
 AND public.epms_employee_job_code(p_actor)='PROJECT_MANAGER'
 AND public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE'))
$$;

CREATE FUNCTION public.epms_project_viewer_candidates(p_actor uuid,p_project uuid,p_query text,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 IF p_query IS NULL OR length(p_query)>200 OR p_offset>10000 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid viewer candidate query'; END IF;
 IF NOT public.epms_project_viewer_manage(p_actor,p_project) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Viewer management denied'; END IF;
 SELECT organization_id INTO STRICT v_org FROM public.projects WHERE project_id=p_project;
 WITH scoped AS MATERIALIZED (
  SELECT u.user_id AS id,concat_ws(' ',u.first_name,u.last_name) AS name,
   public.epms_project_viewer_eligible(u.user_id,v_org) AS eligible,
   public.epms_project_viewer_scope(u.user_id,p_project) AS active,
   coalesce(latest.operation='ASSIGN',false) AS assigned
  FROM public.users u
  LEFT JOIN LATERAL (SELECT operation FROM public.project_viewer_scope_events x
   WHERE x.project_id=p_project AND x.viewer_id=u.user_id ORDER BY x.occurred_at DESC,x.event_id DESC LIMIT 1) latest ON true
  WHERE u.organization_id=v_org AND u.user_id<>p_actor
   AND (public.epms_project_viewer_eligible(u.user_id,v_org) OR latest.operation='ASSIGN')
   AND (CASE WHEN btrim(p_query)='' THEN coalesce(latest.operation='ASSIGN',false)
        ELSE position(lower(btrim(p_query)) in lower(concat_ws(' ',u.first_name,u.last_name)))>0 END)
 ), page AS (SELECT * FROM scoped ORDER BY assigned DESC,lower(name),id LIMIT p_limit OFFSET p_offset)
 SELECT jsonb_build_object('total',(SELECT count(*) FROM scoped),'viewers',
  coalesce((SELECT jsonb_agg(to_jsonb(p) ORDER BY assigned DESC,lower(name),id) FROM page p),'[]'::jsonb))
 INTO v_result;
 RETURN v_result::text;
END $$;

CREATE FUNCTION public.epms_project_viewer_assign(p_actor uuid,p_project uuid,p_viewer uuid,p_enabled boolean,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_role uuid; v_job timestamptz; v_latest text; v_id uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_enabled IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid viewer assignment'; END IF;
 IF NOT public.epms_project_viewer_manage(p_actor,p_project) OR p_actor=p_viewer THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Viewer assignment denied'; END IF;
 SELECT organization_id INTO STRICT v_org FROM public.projects WHERE project_id=p_project FOR UPDATE;
 IF NOT EXISTS(SELECT 1 FROM public.users u WHERE u.user_id=p_viewer AND u.organization_id=v_org) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Viewer assignment denied'; END IF;
 SELECT operation INTO v_latest FROM public.project_viewer_scope_events
 WHERE project_id=p_project AND viewer_id=p_viewer ORDER BY occurred_at DESC,event_id DESC LIMIT 1;
 IF p_enabled THEN
  IF NOT public.epms_project_viewer_eligible(p_viewer,v_org)
   OR public.epms_project_viewer_scope(p_viewer,p_project) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Viewer assignment unavailable or unchanged'; END IF;
  SELECT a.assignment_id,j.assigned_at INTO STRICT v_role,v_job
  FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
  JOIN public.employee_job_assignments j ON j.user_id=a.user_id
  WHERE a.user_id=p_viewer AND r.code='VIEWER' AND a.revoked_at IS NULL
   AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp());
 ELSIF v_latest IS DISTINCT FROM 'ASSIGN' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Viewer assignment unchanged';
 END IF;
 INSERT INTO public.project_viewer_scope_events(organization_id,project_id,viewer_id,actor_id,operation,reason,role_assignment_id,job_assigned_at)
 VALUES(v_org,p_project,p_viewer,p_actor,CASE WHEN p_enabled THEN 'ASSIGN' ELSE 'REVOKE' END,btrim(p_reason),v_role,v_job)
 RETURNING event_id INTO v_id;
 RETURN jsonb_build_object('eventId',v_id,'assigned',p_enabled)::text;
END $$;

ALTER FUNCTION public.epms_project_viewer_eligible(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_viewer_scope(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_viewer_manage(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_viewer_candidates(uuid,uuid,text,integer,integer) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_viewer_assign(uuid,uuid,uuid,boolean,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_viewer_eligible(uuid,uuid),public.epms_project_viewer_scope(uuid,uuid),
 public.epms_project_viewer_manage(uuid,uuid),public.epms_project_viewer_candidates(uuid,uuid,text,integer,integer),
 public.epms_project_viewer_assign(uuid,uuid,uuid,boolean,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_viewer_candidates(uuid,uuid,text,integer,integer),
 public.epms_project_viewer_assign(uuid,uuid,uuid,boolean,text) TO epms_rbac_runtime;

CREATE OR REPLACE FUNCTION public.epms_project_workspace_capabilities(p_actor uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 RETURN jsonb_build_object('canCreate',public.epms_project_role_allowed(
  p_actor,v_org,'PROJECT_MANAGER','PROJECT_CREATE'),
  'viewer',public.epms_project_viewer_eligible(p_actor,v_org))::text;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_workspace_overview(p_actor uuid,p_project uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_org uuid;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND organization_id=v_org AND NOT is_archived;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project overview unavailable'; END IF;
 IF public.epms_project_viewer_scope(p_actor,p_project) THEN
 RETURN jsonb_build_object('projectId',d.project_id,'name',d.name,'status',d.lifecycle_status_code,
  'startDate',d.start_date,'endDate',d.end_date,'viewerRead',true,'taskCompletion',public.epms_dashboard_task_completion(p_project),
  'canReadTasks',false,'canReadDraft',false,'canEditDraft',false,'canReadOperational',false)::text;
 END IF;
 IF public.epms_project_viewer_eligible(p_actor,v_org) OR NOT public.epms_project_portfolio_scope(p_actor,p_project) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project overview unavailable'; END IF;
 RETURN jsonb_build_object('projectId',d.project_id,'name',d.name,
  'status',coalesce(d.lifecycle_status_code,d.setup_status_code),'startDate',d.start_date,'endDate',d.end_date,
  'canManageViewers',public.epms_project_viewer_manage(p_actor,p_project),
  'canReadTasks',(d.setup_status_code='FINALIZED'
   AND public.epms_project_collaboration_actor_eligible(p_actor)
   AND (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
    OR public.epms_project_development_actor(p_actor,p_project))) IS TRUE,
  'canReadDraft',public.epms_project_workspace_draft_scope(p_actor,p_project,'PROJECT_READ'),
  'canEditDraft',public.epms_project_workspace_draft_scope(p_actor,p_project,'PROJECT_UPDATE'),
  'canReadOperational',d.setup_status_code='FINALIZED'
   AND public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ'))::text;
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
   (NOT public.epms_project_viewer_scope(p_actor,d.project_id) AND public.epms_project_collaboration_actor_eligible(p_actor) AND
    (public.epms_project_effective_pm(p_actor,d.project_id,'PROJECT_READ')
     OR public.epms_project_development_actor(p_actor,d.project_id))) IS TRUE AS task_access,
   public.epms_project_viewer_scope(p_actor,d.project_id) AS stakeholder,
   (public.epms_employee_job_code(p_actor)='PAD_TEAM_LEAD' AND EXISTS(
      SELECT 1 FROM public.project_team_participations p WHERE p.project_id=d.project_id
      AND p.team_function_code='DELIVERY' AND public.epms_project_delivery_lead(p_actor,d.project_id,p.participation_id)
   )) IS TRUE AS delivery_lead
  FROM public.projects d
  WHERE d.organization_id=v_org AND NOT d.is_archived AND d.setup_status_code='FINALIZED'
   -- Match authorized finalized project discovery; task metrics retain their separate predicate.
   AND ((NOT public.epms_project_viewer_eligible(p_actor,v_org)
   AND public.epms_project_portfolio_scope(p_actor,d.project_id)
   AND public.epms_project_collaboration_scope(p_actor,d.project_id))
   OR public.epms_project_viewer_scope(p_actor,d.project_id))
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


DO $$ BEGIN
 IF NOT public.epms_project_scanner_boundary_valid() THEN RAISE EXCEPTION 'Scanner boundary changed'; END IF;
END $$;
