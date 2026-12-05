-- V125: native export data uses existing reporting scope; audit records requested format and rows.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.project_export_history DROP CONSTRAINT project_export_history_format_code_check;
ALTER TABLE public.project_export_history ADD CONSTRAINT project_export_history_format_code_check
 CHECK(format_code IN ('CSV','XLSX','PDF'));
CREATE OR REPLACE FUNCTION public.epms_project_portfolio(p_actor uuid,p_mode text,p_query text,p_status text,p_from date,p_to date,
 p_team uuid,p_sort text,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text; v_count integer;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 IF p_mode IS NULL OR p_mode NOT IN ('SEARCH','SUMMARY','CSV','XLSX','PDF') OR p_sort IS NULL OR p_sort NOT IN ('NAME','START','UPDATED')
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
 ) SELECT CASE WHEN p_mode IN ('SEARCH','XLSX','PDF') THEN (SELECT coalesce(jsonb_agg(jsonb_build_object('projectId',project_id,'name',name,
  'status',status,'startDate',start_date,'endDate',end_date) ORDER BY row_no),'[]'::jsonb)::text FROM page)
 WHEN p_mode='CSV' THEN 'projectId,name,status,startDate,endDate'||chr(13)||chr(10)||coalesce((SELECT string_agg(
  public.epms_project_csv_cell(project_id::text)||','||public.epms_project_csv_cell(name)||','||
  public.epms_project_csv_cell(status)||','||public.epms_project_csv_cell(start_date::text)||','||
  public.epms_project_csv_cell(end_date::text),chr(13)||chr(10) ORDER BY row_no) FROM page),'')
 ELSE (SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.status),'[]'::jsonb)::text FROM
  (SELECT status,count(*) AS projects FROM scoped GROUP BY status) x) END,(SELECT count(*)::integer FROM page) INTO v_result,v_count;
 IF p_mode IN ('CSV','XLSX','PDF') THEN
  INSERT INTO public.project_export_history(organization_id,actor_user_id,format_code,page_limit,page_offset,row_count)
  VALUES(v_org,p_actor,p_mode,p_limit,p_offset,v_count);
 END IF;
 RETURN v_result;
END $$;
