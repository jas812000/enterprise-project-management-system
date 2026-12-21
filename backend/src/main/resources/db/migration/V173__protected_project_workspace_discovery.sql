-- Phase 22: match discovery to existing draft authority; add bounded workspace reads.
SELECT pg_advisory_xact_lock(1832,12);

CREATE FUNCTION public.epms_project_workspace_draft_scope(p_actor uuid,p_project uuid,p_permission text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.projects d WHERE d.project_id=p_project
  AND NOT d.is_archived AND d.setup_status_code='PENDING_SETUP'
  AND public.epms_project_role_allowed(p_actor,d.organization_id,'PROJECT_MANAGER',p_permission)
  AND (public.epms_project_effective_pm(p_actor,d.project_id,p_permission)
   OR (d.created_by_user_id=p_actor AND d.project_manager_user_id IS NULL
    AND NOT EXISTS(SELECT 1 FROM public.project_management_assignments prior
     WHERE prior.project_id=d.project_id AND prior.assignment_type IN ('PERMANENT','ACTING')))))
$$;
ALTER FUNCTION public.epms_project_workspace_draft_scope(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_workspace_draft_scope(uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE OR REPLACE FUNCTION public.epms_project_portfolio_scope(p_actor uuid,p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_collaboration_scope(p_actor,p_project)
 OR public.epms_project_workspace_draft_scope(p_actor,p_project,'PROJECT_READ')
$$;

CREATE FUNCTION public.epms_project_workspace_capabilities(p_actor uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 RETURN jsonb_build_object('canCreate',public.epms_project_role_allowed(
  p_actor,v_org,'PROJECT_MANAGER','PROJECT_CREATE'))::text;
END $$;

CREATE FUNCTION public.epms_project_workspace_overview(p_actor uuid,p_project uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_org uuid;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND organization_id=v_org AND NOT is_archived;
 IF NOT FOUND OR NOT public.epms_project_portfolio_scope(p_actor,p_project) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project overview unavailable'; END IF;
 RETURN jsonb_build_object('projectId',d.project_id,'name',d.name,
  'status',coalesce(d.lifecycle_status_code,d.setup_status_code),'startDate',d.start_date,'endDate',d.end_date,
  'canReadDraft',public.epms_project_workspace_draft_scope(p_actor,p_project,'PROJECT_READ'),
  'canEditDraft',public.epms_project_workspace_draft_scope(p_actor,p_project,'PROJECT_UPDATE'),
  'canReadOperational',d.setup_status_code='FINALIZED'
   AND public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ'))::text;
END $$;

-- Separate discovery for assistants, including those still restricted to initial access.
-- No general portfolio, collaboration, reporting or management permission is granted.
CREATE FUNCTION public.epms_project_assistant_directory(p_actor uuid,p_limit integer,p_offset integer) RETURNS text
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
 SELECT jsonb_build_object('total',(SELECT count(*) FROM scoped),'projects',
  (SELECT coalesce(jsonb_agg(jsonb_build_object('projectId',project_id,'name',name,'status',status,
   'startDate',start_date,'endDate',end_date) ORDER BY lower(name),project_id),'[]'::jsonb) FROM page))
 INTO v_result;
 RETURN v_result::text;
END $$;

ALTER FUNCTION public.epms_project_workspace_capabilities(uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_workspace_overview(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_assistant_directory(uuid,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_workspace_capabilities(uuid),public.epms_project_workspace_overview(uuid,uuid),
 public.epms_project_assistant_directory(uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_workspace_capabilities(uuid),public.epms_project_workspace_overview(uuid,uuid),
 public.epms_project_assistant_directory(uuid,integer,integer) TO epms_rbac_runtime;
DO $$ BEGIN
 IF NOT public.epms_project_scanner_boundary_valid() THEN RAISE EXCEPTION 'Scanner boundary changed'; END IF;
END $$;
