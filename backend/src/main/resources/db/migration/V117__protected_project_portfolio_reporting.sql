-- B10: scoped portfolio search, date/team filters, deterministic pages and bounded CSV exports.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_export_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), organization_id uuid NOT NULL, actor_user_id uuid NOT NULL,
 format_code text NOT NULL CHECK(format_code='CSV'), page_limit integer NOT NULL CHECK(page_limit BETWEEN 1 AND 100),
 page_offset integer NOT NULL CHECK(page_offset BETWEEN 0 AND 10000),
 row_count integer NOT NULL CHECK(row_count BETWEEN 0 AND page_limit),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
REVOKE ALL ON public.project_export_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_export_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_exports_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_export_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_project_reporting_scope(p_actor uuid,p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
 AND d.setup_status_code='FINALIZED' AND (
 public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
 OR public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ')
 OR EXISTS(SELECT 1 FROM public.project_organizational_sections s WHERE s.organization_id=d.organization_id
 AND s.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
 AND public.epms_project_pad_has_authority(p_actor,s.section_id,'PROJECT_PAD_OVERSIGHT_READ'))))
$$;
CREATE FUNCTION public.epms_project_portfolio_scope(p_actor uuid,p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_collaboration_scope(p_actor,p_project) OR EXISTS(
 SELECT 1 FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
 AND d.setup_status_code='PENDING_SETUP' AND d.created_by_user_id=p_actor
 AND d.project_manager_user_id IS NULL AND public.epms_project_role_allowed(p_actor,d.organization_id,'PROJECT_MANAGER','PROJECT_READ'))
$$;
CREATE FUNCTION public.epms_project_csv_cell(p_value text) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT '"'||replace(CASE WHEN coalesce(p_value,'') ~ '^[[:space:]]*[=+@-]' OR coalesce(p_value,'') ~ '^[[:cntrl:]]'
 THEN ''''||p_value ELSE coalesce(p_value,'') END,'"','""')||'"'
$$;
CREATE FUNCTION public.epms_project_portfolio(p_actor uuid,p_mode text,p_query text,p_status text,p_from date,p_to date,
 p_team uuid,p_sort text,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text; v_count integer;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 IF p_mode IS NULL OR p_mode NOT IN ('SEARCH','SUMMARY','CSV') OR p_sort IS NULL OR p_sort NOT IN ('NAME','START','UPDATED')
 OR length(coalesce(p_query,''))>200 OR (p_from IS NOT NULL AND p_to IS NOT NULL AND p_from>p_to)
 OR p_offset>10000 OR (p_status IS NOT NULL AND p_status NOT IN ('PENDING_SETUP','PLANNED','IN_PROGRESS','IN_REVIEW',
 'RETURNED','DELIVERED','COMPLETED','ON_HOLD','CANCELLED')) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid portfolio query'; END IF;
 WITH scoped AS MATERIALIZED (
  SELECT d.project_id,d.name,coalesce(d.lifecycle_status_code,d.setup_status_code) AS status,d.start_date,d.end_date,d.updated_at
  FROM public.projects d WHERE d.organization_id=v_org AND NOT d.is_archived
   AND public.epms_project_portfolio_scope(p_actor,d.project_id)
   AND (p_mode='SEARCH' OR public.epms_project_reporting_scope(p_actor,d.project_id))
   AND (p_query IS NULL OR position(lower(p_query) in lower(d.name))>0)
   AND (p_status IS NULL OR coalesce(d.lifecycle_status_code,d.setup_status_code)=p_status)
   AND (p_from IS NULL OR d.end_date>=p_from) AND (p_to IS NULL OR d.start_date<=p_to)
   AND (p_team IS NULL OR (public.epms_project_reporting_scope(p_actor,d.project_id) AND EXISTS(
    SELECT 1 FROM public.project_team_participations p WHERE p.project_id=d.project_id AND p.team_id=p_team AND p.ended_at IS NULL)))
 ), page AS (
  SELECT s.*,row_number() OVER(ORDER BY CASE WHEN p_sort='NAME' THEN lower(s.name) END,
   CASE WHEN p_sort='START' THEN s.start_date END NULLS LAST,
   CASE WHEN p_sort='UPDATED' THEN s.updated_at END DESC NULLS LAST,s.project_id) AS row_no FROM scoped s
  ORDER BY CASE WHEN p_sort='NAME' THEN lower(s.name) END, CASE WHEN p_sort='START' THEN s.start_date END NULLS LAST,
   CASE WHEN p_sort='UPDATED' THEN s.updated_at END DESC NULLS LAST,s.project_id LIMIT p_limit OFFSET p_offset
 ) SELECT CASE p_mode WHEN 'SEARCH' THEN (SELECT coalesce(jsonb_agg(jsonb_build_object('projectId',project_id,'name',name,
  'status',status,'startDate',start_date,'endDate',end_date) ORDER BY row_no),'[]'::jsonb)::text FROM page)
 WHEN 'CSV' THEN 'projectId,name,status,startDate,endDate'||chr(13)||chr(10)||coalesce((SELECT string_agg(
  public.epms_project_csv_cell(project_id::text)||','||public.epms_project_csv_cell(name)||','||
  public.epms_project_csv_cell(status)||','||public.epms_project_csv_cell(start_date::text)||','||
  public.epms_project_csv_cell(end_date::text),chr(13)||chr(10) ORDER BY row_no) FROM page),'')
 ELSE (SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.status),'[]'::jsonb)::text FROM
  (SELECT status,count(*) AS projects FROM scoped GROUP BY status) x) END,(SELECT count(*)::integer FROM page) INTO v_result,v_count;
 IF p_mode='CSV' THEN
  INSERT INTO public.project_export_history(organization_id,actor_user_id,format_code,page_limit,page_offset,row_count)
  VALUES(v_org,p_actor,'CSV',p_limit,p_offset,v_count);
 END IF;
 RETURN v_result;
END $$;
CREATE FUNCTION public.epms_project_assurance_report(p_actor uuid,p_project uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM public.epms_project_notification_actor(p_actor,false);
 IF NOT public.epms_project_reporting_scope(p_actor,p_project) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project report unavailable'; END IF;
 RETURN jsonb_build_object('projectId',p_project,
 'finalReviews',(SELECT count(*) FROM public.project_final_review_history WHERE project_id=p_project AND operation_code='REQUEST'),
 'finalApprovals',(SELECT count(*) FROM public.project_final_review_history WHERE project_id=p_project AND operation_code='APPROVE'),
 'deficiencies',(SELECT count(*) FROM public.project_returned_history WHERE project_id=p_project AND operation_code='DEFICIENCY'),
 'verifiedDeficiencies',(SELECT count(*) FROM (SELECT DISTINCT ON (deficiency_id) operation_code FROM public.project_returned_history
  WHERE project_id=p_project AND deficiency_id IS NOT NULL ORDER BY deficiency_id,project_version DESC) r WHERE operation_code='VERIFY'),
 'deliveryEvents',(SELECT count(*) FROM public.project_delivery_history WHERE project_id=p_project AND operation_code='DELIVER'),
 'aarRecords',(SELECT count(*) FROM public.project_delivery_history WHERE project_id=p_project AND operation_code='AAR_RECORD'),
 'aarVerifications',(SELECT count(*) FROM public.project_delivery_history WHERE project_id=p_project AND operation_code='AAR_VERIFY'))::text;
END $$;
CREATE FUNCTION public.epms_project_portfolio_calendar(p_actor uuid,p_from date,p_to date,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 IF p_from IS NULL OR p_to IS NULL OR p_to<p_from OR p_to-p_from>366 OR p_offset>10000 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid calendar range'; END IF;
 WITH scoped AS MATERIALIZED (SELECT d.project_id FROM public.projects d WHERE d.organization_id=v_org
 AND public.epms_project_reporting_scope(p_actor,d.project_id)), latest AS (
 SELECT DISTINCT ON (h.item_id) h.item_id,h.project_id,h.kind,h.title,h.scheduled_on,h.operation_code
 FROM public.project_operational_calendar_history h JOIN scoped s USING(project_id)
 ORDER BY h.item_id,h.project_version DESC), items AS (
 SELECT item_id,project_id,kind,title,scheduled_on FROM latest WHERE operation_code='SCHEDULE'
 UNION ALL SELECT m.item_id,m.project_id,m.kind,m.title,m.due_date FROM public.project_schedule_items m
 JOIN scoped s USING(project_id) WHERE m.kind='MILESTONE' AND m.removed_at IS NULL)
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x."scheduledOn",x."itemId"),'[]'::jsonb) INTO v_result FROM
 (SELECT item_id AS "itemId",project_id AS "projectId",kind,title,scheduled_on AS "scheduledOn" FROM items
 WHERE scheduled_on BETWEEN p_from AND p_to ORDER BY scheduled_on,item_id LIMIT p_limit OFFSET p_offset) x;
 RETURN v_result::text;
END $$;
CREATE FUNCTION public.epms_project_team_workload(p_actor uuid,p_from date,p_to date,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 IF (p_from IS NOT NULL AND p_to IS NOT NULL AND p_from>p_to) OR p_offset>10000 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid workload range'; END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x."teamName",x."teamId",x.status),'[]'::jsonb) INTO v_result FROM
 (SELECT t.team_id AS "teamId",t.name AS "teamName",d.lifecycle_status_code AS status,count(DISTINCT d.project_id) AS projects
 FROM public.projects d JOIN public.project_team_participations p USING(project_id,organization_id)
 JOIN public.teams t USING(team_id,organization_id) WHERE d.organization_id=v_org AND p.ended_at IS NULL AND NOT t.is_archived
 AND public.epms_project_reporting_scope(p_actor,d.project_id)
 AND (p_from IS NULL OR d.end_date>=p_from) AND (p_to IS NULL OR d.start_date<=p_to)
 GROUP BY t.team_id,t.name,d.lifecycle_status_code ORDER BY t.name,t.team_id,d.lifecycle_status_code LIMIT p_limit OFFSET p_offset) x;
 RETURN v_result::text;
END $$;
ALTER FUNCTION public.epms_project_reporting_scope(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_portfolio_scope(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_csv_cell(text) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_portfolio(uuid,text,text,text,date,date,uuid,text,integer,integer) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_assurance_report(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_portfolio_calendar(uuid,date,date,integer,integer) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_team_workload(uuid,date,date,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_reporting_scope(uuid,uuid),public.epms_project_portfolio_scope(uuid,uuid),
 public.epms_project_csv_cell(text),public.epms_project_portfolio(uuid,text,text,text,date,date,uuid,text,integer,integer),
 public.epms_project_assurance_report(uuid,uuid),public.epms_project_portfolio_calendar(uuid,date,date,integer,integer),
 public.epms_project_team_workload(uuid,date,date,integer,integer) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_portfolio(uuid,text,text,text,date,date,uuid,text,integer,integer),
 public.epms_project_assurance_report(uuid,uuid),public.epms_project_portfolio_calendar(uuid,date,date,integer,integer),
 public.epms_project_team_workload(uuid,date,date,integer,integer) TO epms_rbac_runtime;
