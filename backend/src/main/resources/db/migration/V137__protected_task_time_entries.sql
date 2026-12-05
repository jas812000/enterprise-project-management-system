-- Task work entries: individual attribution and immutable revisions; no payroll or timesheet approval.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.time_entry_types (
 time_entry_type_id uuid PRIMARY KEY DEFAULT uuidv7(), code varchar(50) NOT NULL UNIQUE,
 display_name varchar(100) NOT NULL, description text, is_active boolean NOT NULL DEFAULT true,
 sort_order integer NOT NULL CHECK(sort_order>=0));
INSERT INTO public.time_entry_types(code,display_name,sort_order) VALUES('WORK','Work',10);
CREATE TABLE public.time_entries (
 time_entry_id uuid PRIMARY KEY DEFAULT uuidv7(), organization_id uuid NOT NULL,
 user_id uuid NOT NULL, project_id uuid NOT NULL, task_id uuid,
 time_entry_type_id uuid NOT NULL REFERENCES public.time_entry_types(time_entry_type_id),
 created_by_user_id uuid NOT NULL, updated_by_user_id uuid NOT NULL,
 work_date date NOT NULL CHECK(isfinite(work_date)),
 duration_minutes integer NOT NULL CHECK(duration_minutes BETWEEN 1 AND 1440),
 description text CHECK(length(description)<=2000), is_billable boolean NOT NULL DEFAULT false,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(), updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 version bigint NOT NULL DEFAULT 0 CHECK(version>=0),
 FOREIGN KEY(organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY(organization_id,project_id,task_id) REFERENCES public.tasks(organization_id,project_id,task_id),
 FOREIGN KEY(organization_id,user_id) REFERENCES public.users(organization_id,user_id),
 FOREIGN KEY(organization_id,created_by_user_id) REFERENCES public.users(organization_id,user_id),
 FOREIGN KEY(organization_id,updated_by_user_id) REFERENCES public.users(organization_id,user_id));
CREATE INDEX ix_time_entries_user_date ON public.time_entries(user_id,work_date);
CREATE INDEX ix_time_entries_task ON public.time_entries(task_id,work_date);
CREATE TABLE public.time_entry_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), time_entry_id uuid NOT NULL REFERENCES public.time_entries(time_entry_id),
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id), version bigint NOT NULL,
 snapshot jsonb NOT NULL, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(time_entry_id,version));
REVOKE ALL ON public.time_entry_types,public.time_entries,public.time_entry_history
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner,epms_rbac_function_owner;
GRANT SELECT ON public.time_entry_types TO epms_rbac_function_owner;
GRANT SELECT,INSERT,UPDATE ON public.time_entries TO epms_rbac_function_owner;
GRANT SELECT,INSERT ON public.time_entry_history TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_time_entry_guard() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user<>'epms_rbac_function_owner' OR TG_OP NOT IN ('INSERT','UPDATE')
 OR (TG_TABLE_NAME='time_entry_history' AND TG_OP<>'INSERT') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Protected time entry operation required'; END IF;
 RETURN NULL;
END $$;

ALTER FUNCTION public.epms_time_entry_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_time_entry_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;

CREATE TRIGGER trg_time_entries_protected BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON public.time_entries
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_time_entry_guard();
CREATE TRIGGER trg_time_entry_history_protected BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON public.time_entry_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_time_entry_guard();
CREATE TRIGGER trg_time_entry_types_closed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON public.time_entry_types
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_foundation_closed();
CREATE FUNCTION public.epms_task_collaboration_scope(p_actor uuid,p_project uuid,p_task uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_collaboration_actor_eligible(p_actor) AND EXISTS(
 SELECT 1 FROM public.tasks t JOIN public.projects d USING(organization_id,project_id)
 WHERE t.task_id=p_task AND t.project_id=p_project AND NOT t.is_archived AND NOT d.is_archived
 AND d.setup_status_code='FINALIZED' AND (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
 OR public.epms_project_stage_member(p_actor,p_project,t.participation_id,'DEVELOPMENT')))
$$;

ALTER FUNCTION public.epms_task_collaboration_scope(uuid,uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_collaboration_scope(uuid,uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;

CREATE FUNCTION public.epms_task_time_write(p_actor uuid,p_project uuid,p_task uuid,p_entry uuid,
 p_version bigint,p_date date,p_minutes integer,p_description text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE t public.tasks%ROWTYPE; d public.projects%ROWTYPE; e public.time_entries%ROWTYPE;
 v_zone text; v_assigned timestamptz; v_today date;
BEGIN
 IF current_setting('transaction_isolation')<>'read committed' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Time entry requires Read Committed isolation'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT * INTO t FROM public.tasks WHERE project_id=p_project AND task_id=p_task AND NOT is_archived;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived AND setup_status_code='FINALIZED';
 IF t.task_id IS NULL OR d.project_id IS NULL OR NOT public.epms_task_collaboration_scope(p_actor,p_project,p_task)
 OR NOT coalesce(public.epms_task_assignee_eligible(p_task,p_actor),false) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Time entry unavailable'; END IF;
 SELECT assigned_at INTO v_assigned FROM public.task_assignments WHERE task_id=p_task AND user_id=p_actor
 AND unassigned_at IS NULL;
 IF v_assigned IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Time entry unavailable'; END IF;
 IF t.lifecycle_status_code<>'IN_PROGRESS' OR NOT ((d.lifecycle_status_code='IN_PROGRESS' AND t.deficiency_event_id IS NULL)
 OR (d.lifecycle_status_code='RETURNED' AND public.epms_task_corrective_available(p_project,t.deficiency_event_id))) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Task is not executable'; END IF;
 SELECT zone_name INTO v_zone FROM public.project_calendar_timezone_history WHERE organization_id=t.organization_id
 ORDER BY revision DESC LIMIT 1;
 v_zone:=coalesce(v_zone,'UTC'); v_today:=(clock_timestamp() AT TIME ZONE v_zone)::date;
 IF p_date IS NULL OR NOT isfinite(p_date) OR p_date>v_today OR p_date<(v_assigned AT TIME ZONE v_zone)::date
 OR p_minutes IS NULL OR p_minutes NOT BETWEEN 1 AND 1440 OR length(p_description)>2000
 OR (p_entry IS NULL AND p_version IS NOT NULL) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid actual work entry'; END IF;
 IF p_entry IS NOT NULL THEN
  SELECT * INTO e FROM public.time_entries WHERE time_entry_id=p_entry AND task_id=p_task AND project_id=p_project
   AND user_id=p_actor FOR UPDATE;
  IF e.time_entry_id IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Time entry unavailable'; END IF;
  IF p_version IS NULL OR e.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale time entry'; END IF;
 END IF;
 IF (SELECT coalesce(sum(duration_minutes),0) FROM public.time_entries WHERE user_id=p_actor AND work_date=p_date
 AND time_entry_id IS DISTINCT FROM p_entry)+p_minutes>1440 THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Daily work duration exceeded'; END IF;
 IF p_entry IS NULL THEN
  INSERT INTO public.time_entries(organization_id,user_id,project_id,task_id,time_entry_type_id,
   created_by_user_id,updated_by_user_id,work_date,duration_minutes,description)
  VALUES(t.organization_id,p_actor,p_project,p_task,(SELECT time_entry_type_id FROM public.time_entry_types WHERE code='WORK'),
   p_actor,p_actor,p_date,p_minutes,p_description) RETURNING * INTO e;
 ELSE
  UPDATE public.time_entries SET work_date=p_date,duration_minutes=p_minutes,description=p_description,
   updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1 WHERE time_entry_id=p_entry RETURNING * INTO e;
 END IF;
 INSERT INTO public.time_entry_history(time_entry_id,actor_user_id,version,snapshot)
 VALUES(e.time_entry_id,p_actor,e.version,to_jsonb(e));
 RETURN to_jsonb(e)::text;
END $$;

ALTER FUNCTION public.epms_task_time_write(uuid,uuid,uuid,uuid,bigint,date,integer,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_time_write(uuid,uuid,uuid,uuid,bigint,date,integer,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_time_write(uuid,uuid,uuid,uuid,bigint,date,integer,text) TO epms_rbac_runtime;

CREATE FUNCTION public.epms_task_time_read(p_actor uuid,p_project uuid,p_task uuid,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_all boolean; v_result jsonb;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 IF NOT public.epms_task_collaboration_scope(p_actor,p_project,p_task) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Time entry unavailable'; END IF;
 SELECT public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ') OR
 public.epms_project_stage_lead(p_actor,p_project,t.participation_id,'DEVELOPMENT') INTO v_all
 FROM public.tasks t WHERE task_id=p_task;
 SELECT coalesce(jsonb_agg(to_jsonb(e) ORDER BY e.work_date,e.time_entry_id),'[]'::jsonb) INTO v_result
 FROM (SELECT * FROM public.time_entries WHERE project_id=p_project AND task_id=p_task
 AND (user_id=p_actor OR coalesce(v_all,false)) ORDER BY work_date,time_entry_id LIMIT p_limit OFFSET p_offset) e;
 RETURN v_result::text;
END $$;

ALTER FUNCTION public.epms_task_time_read(uuid,uuid,uuid,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_time_read(uuid,uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_time_read(uuid,uuid,uuid,integer,integer) TO epms_rbac_runtime;
