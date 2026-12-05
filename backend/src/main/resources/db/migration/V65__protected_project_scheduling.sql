-- B4 scheduling foundation: protected versioned objective and milestone records.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_schedule_items (
 item_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,
 project_id uuid NOT NULL,
 kind text NOT NULL CHECK (kind IN ('OBJECTIVE','MILESTONE')),
 title text NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
 description text CHECK (length(description)<=10000),
 due_date date,
 completed boolean NOT NULL DEFAULT false,
 CHECK (kind='MILESTONE' OR (due_date IS NULL AND NOT completed)),
 FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id)
);
CREATE INDEX project_schedule_items_project_idx ON public.project_schedule_items(project_id);
CREATE TABLE public.project_schedule_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,
 project_id uuid NOT NULL,
 actor_user_id uuid NOT NULL,
 version bigint NOT NULL,
 snapshot jsonb NOT NULL,
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(project_id,version),
 FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY (organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE TRIGGER trg_project_schedule_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_schedule_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_schedule_items,public.project_schedule_history
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT,UPDATE ON public.project_schedule_items TO epms_rbac_function_owner;
GRANT INSERT ON public.project_schedule_history TO epms_rbac_function_owner;
ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE'));
CREATE FUNCTION public.epms_project_schedule_dates_guard() RETURNS trigger
 LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF EXISTS (SELECT 1 FROM public.project_schedule_items s WHERE s.project_id=NEW.project_id
 AND s.due_date IS NOT NULL AND ((NEW.start_date IS NOT NULL AND s.due_date<NEW.start_date)
 OR (NEW.end_date IS NOT NULL AND s.due_date>NEW.end_date))) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Milestone outside project dates';
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_schedule_dates_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_project_schedule_dates BEFORE UPDATE OF start_date,end_date ON public.projects
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_schedule_dates_guard();
CREATE FUNCTION public.epms_project_schedule(p_actor uuid,p_operation text,p_project uuid,p_version bigint,
 p_item uuid,p_kind text,p_title text,p_description text,p_due date,p_completed boolean)
RETURNS TABLE(project_id uuid,version bigint,items text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_row public.projects%ROWTYPE; v_permission text; v_items jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('READ','SAVE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid schedule operation';
 END IF;
 v_permission:=CASE WHEN p_operation='READ' THEN 'PROJECT_READ' ELSE 'PROJECT_UPDATE' END;
 SELECT d.* INTO v_row FROM public.projects d JOIN public.users u ON u.organization_id=d.organization_id
 JOIN public.account_types t ON t.account_type_id=u.account_type_id AND t.code='HUMAN'
 WHERE d.project_id=p_project AND u.user_id=p_actor AND u.is_active AND NOT u.is_archived
 AND d.created_by_user_id=p_actor AND d.project_manager_user_id IS NULL
 AND d.setup_status_code='PENDING_SETUP' AND NOT d.is_archived AND EXISTS (
 SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r ON r.role_id=a.role_id
 JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
 JOIN public.security_permissions p ON p.permission_id=rp.permission_id
 WHERE a.user_id=p_actor AND r.code='PROJECT_MANAGER' AND r.is_active AND p.is_active
 AND p.code=v_permission AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())) FOR UPDATE OF d;
 IF NOT FOUND THEN
  PERFORM public.epms_project_record_denial(p_actor,'SCHEDULE_'||p_operation); RETURN NEXT; RETURN;
 END IF;
 IF p_operation='SAVE' THEN
  IF p_version IS NULL OR p_version<>v_row.version THEN
   RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale schedule version';
  END IF;
  IF p_kind IS NULL OR p_kind NOT IN ('OBJECTIVE','MILESTONE') OR p_title IS NULL
   OR length(btrim(p_title)) NOT BETWEEN 1 AND 200 OR length(p_description)>10000
   OR p_completed IS NULL OR (p_kind='OBJECTIVE' AND (p_due IS NOT NULL OR p_completed))
   OR (p_due IS NOT NULL AND ((v_row.start_date IS NOT NULL AND p_due<v_row.start_date)
   OR (v_row.end_date IS NOT NULL AND p_due>v_row.end_date))) THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid schedule item';
  END IF;
  IF p_item IS NULL THEN
   INSERT INTO public.project_schedule_items(organization_id,project_id,kind,title,description,due_date,completed)
   VALUES(v_row.organization_id,p_project,p_kind,btrim(p_title),p_description,p_due,p_completed);
  ELSE
   UPDATE public.project_schedule_items s SET title=btrim(p_title),description=p_description,
    due_date=p_due,completed=p_completed WHERE s.item_id=p_item AND s.project_id=p_project AND s.kind=p_kind;
   IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid schedule item'; END IF;
  END IF;
  UPDATE public.projects d SET version=d.version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
   WHERE d.project_id=p_project RETURNING d.* INTO v_row;
  INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,'SAVE',v_row.version,to_jsonb(v_row));
 END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('itemId',s.item_id,'kind',s.kind,'title',s.title,
 'description',s.description,'dueDate',s.due_date,'completed',s.completed) ORDER BY s.item_id),'[]'::jsonb) INTO v_items
 FROM public.project_schedule_items s WHERE s.project_id=p_project;
 IF p_operation='SAVE' THEN
  INSERT INTO public.project_schedule_history(organization_id,project_id,actor_user_id,version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,v_row.version,jsonb_build_object('startDate',v_row.start_date,'endDate',v_row.end_date,'items',v_items));
 END IF;
 RETURN QUERY SELECT p_project,v_row.version,jsonb_build_object('projectId',p_project,'version',v_row.version,
 'startDate',v_row.start_date,'endDate',v_row.end_date,'items',v_items)::text;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_schedule(uuid,text,uuid,bigint,uuid,text,text,text,date,boolean)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_schedule(uuid,text,uuid,bigint,uuid,text,text,text,date,boolean)
 OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_schedule(uuid,text,uuid,bigint,uuid,text,text,text,date,boolean)
 TO epms_rbac_runtime;
