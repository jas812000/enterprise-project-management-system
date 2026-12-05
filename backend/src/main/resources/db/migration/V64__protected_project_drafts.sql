-- B4: protected unassigned Pending Setup drafts; finalization remains closed.
SELECT pg_advisory_xact_lock(1832,12);
GRANT SELECT, INSERT ON public.projects TO epms_rbac_function_owner;
GRANT UPDATE (name,description,start_date,end_date,updated_by_user_id,updated_at,version,
 is_archived,archived_at,archived_by_user_id,archive_reason) ON public.projects TO epms_rbac_function_owner;
CREATE TABLE public.project_draft_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,
 project_id uuid NOT NULL,
 actor_user_id uuid NOT NULL,
 operation text NOT NULL CHECK (operation IN ('CREATE','SAVE','ARCHIVE')),
 version bigint NOT NULL CHECK (version>=0),
 snapshot jsonb NOT NULL,
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(project_id,version),
 FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY (organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE TRIGGER trg_project_draft_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_draft_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_draft_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT INSERT ON public.project_draft_history TO epms_rbac_function_owner;
ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE'));
CREATE FUNCTION public.epms_project_draft(p_actor uuid,p_operation text,p_project uuid,p_version bigint,
 p_name text,p_description text,p_start date,p_end date,p_reason text)
RETURNS TABLE(project_id uuid,name text,description text,start_date date,end_date date,version bigint,is_archived boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_permission text; v_row public.projects%ROWTYPE; v_name text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('CREATE','READ','SAVE','ARCHIVE') THEN
  RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Invalid draft operation';
 END IF;
 v_permission:=CASE p_operation WHEN 'CREATE' THEN 'PROJECT_CREATE' WHEN 'READ' THEN 'PROJECT_READ'
  ELSE 'PROJECT_UPDATE' END;
 SELECT u.organization_id INTO v_org FROM public.users u
 JOIN public.account_types t ON t.account_type_id=u.account_type_id AND t.code='HUMAN'
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND EXISTS (
 SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r ON r.role_id=a.role_id
 JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
 JOIN public.security_permissions p ON p.permission_id=rp.permission_id
 WHERE a.user_id=p_actor AND r.code='PROJECT_MANAGER' AND r.is_active AND p.is_active
 AND p.code=v_permission AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()));
 IF v_org IS NULL THEN
  PERFORM public.epms_project_record_denial(p_actor,'DRAFT_'||p_operation); RETURN NEXT; RETURN;
 END IF;
 IF p_operation<>'CREATE' THEN
  SELECT d.* INTO v_row FROM public.projects d WHERE d.project_id=p_project AND d.organization_id=v_org
   AND d.created_by_user_id=p_actor AND d.project_manager_user_id IS NULL
   AND d.setup_status_code='PENDING_SETUP' AND (p_operation='READ' OR NOT d.is_archived) FOR UPDATE;
  IF NOT FOUND THEN
   PERFORM public.epms_project_record_denial(p_actor,'DRAFT_'||p_operation); RETURN NEXT; RETURN;
  END IF;
  IF p_operation<>'READ' AND (p_version IS NULL OR p_version<>v_row.version) THEN
   RAISE EXCEPTION USING ERRCODE='40001', MESSAGE='Stale draft version';
  END IF;
 END IF;
 IF p_operation IN ('CREATE','SAVE') THEN
  v_name:=btrim(regexp_replace(p_name,'[[:space:]]+',' ','g'));
  IF v_name IS NULL OR length(v_name) NOT BETWEEN 1 AND 200 OR length(p_description)>10000
   OR (p_start IS NOT NULL AND p_end IS NOT NULL AND p_end<p_start) THEN
   RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Invalid draft fields';
  END IF;
 END IF;
 IF p_operation='CREATE' THEN
  IF p_project IS NOT NULL OR p_version IS NOT NULL THEN
   RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Invalid draft creation';
  END IF;
  INSERT INTO public.projects(organization_id,created_by_user_id,updated_by_user_id,name,description,start_date,end_date)
  VALUES(v_org,p_actor,p_actor,v_name,p_description,p_start,p_end) RETURNING * INTO v_row;
 ELSIF p_operation='SAVE' THEN
  UPDATE public.projects d SET name=v_name,description=p_description,start_date=p_start,end_date=p_end,
   updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=d.version+1
   WHERE d.project_id=p_project RETURNING d.* INTO v_row;
 ELSIF p_operation='ARCHIVE' THEN
  IF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
   RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Archive reason required';
  END IF;
  UPDATE public.projects d SET is_archived=true,archived_at=clock_timestamp(),archived_by_user_id=p_actor,
   archive_reason=btrim(p_reason),updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=d.version+1
   WHERE d.project_id=p_project RETURNING d.* INTO v_row;
 END IF;
 IF p_operation<>'READ' THEN
  INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
   VALUES(v_org,v_row.project_id,p_actor,p_operation,v_row.version,to_jsonb(v_row));
 END IF;
 RETURN QUERY SELECT v_row.project_id,v_row.name::text,v_row.description,v_row.start_date,v_row.end_date,
  v_row.version,v_row.is_archived;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_draft(uuid,text,uuid,bigint,text,text,date,date,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_draft(uuid,text,uuid,bigint,text,text,date,date,text) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_draft(uuid,text,uuid,bigint,text,text,date,date,text) TO epms_rbac_runtime;
