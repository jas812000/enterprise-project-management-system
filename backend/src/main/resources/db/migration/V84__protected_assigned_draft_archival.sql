-- B5.9: archive assigned drafts and close Project-scoped relationships atomically.
SELECT pg_advisory_xact_lock(1832,12);
LOCK TABLE public.projects, public.project_management_assignments,
 public.project_team_participations IN SHARE ROW EXCLUSIVE MODE;
-- Do not silently change already archived records.
DO $$
BEGIN
 IF EXISTS (SELECT 1 FROM public.projects d WHERE d.is_archived AND (
 d.project_manager_user_id IS NOT NULL OR EXISTS (
 SELECT 1 FROM public.project_management_assignments m WHERE m.project_id=d.project_id AND m.ended_at IS NULL)
 OR EXISTS (SELECT 1 FROM public.project_team_participations t WHERE t.project_id=d.project_id AND t.ended_at IS NULL))) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Archived Project has open relationships; reconcile before migration';
 END IF;
END $$;
CREATE OR REPLACE FUNCTION public.epms_project_draft(p_actor uuid,p_operation text,p_project uuid,p_version bigint,
 p_name text,p_description text,p_start date,p_end date,p_reason text)
RETURNS TABLE(project_id uuid,name text,description text,start_date date,end_date date,version bigint,is_archived boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_permission text; v_row public.projects%ROWTYPE; v_name text; v_now timestamptz;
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
   AND ((d.created_by_user_id=p_actor AND d.project_manager_user_id IS NULL
   AND NOT EXISTS (SELECT 1 FROM public.project_management_assignments prior
    WHERE prior.project_id=d.project_id AND prior.assignment_type IN ('PERMANENT','ACTING')))
    OR public.epms_project_effective_pm(p_actor,d.project_id,v_permission))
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
  v_now:=clock_timestamp();
  UPDATE public.project_management_assignments m
   SET ended_at=greatest(v_now,m.appointed_at),ended_by_user_id=p_actor,end_reason=btrim(p_reason)
   WHERE m.organization_id=v_org AND m.project_id=p_project AND m.ended_at IS NULL;
  UPDATE public.project_team_participations t
   SET ended_at=greatest(v_now,t.assigned_at),ended_by_user_id=p_actor,
       end_reason_code='OTHER',end_comment=btrim(p_reason)
   WHERE t.organization_id=v_org AND t.project_id=p_project AND t.ended_at IS NULL;
  UPDATE public.projects d SET is_archived=true,archived_at=v_now,archived_by_user_id=p_actor,
   project_manager_user_id=NULL,archive_reason=btrim(p_reason),updated_by_user_id=p_actor,
   updated_at=v_now,version=d.version+1
   WHERE d.project_id=p_project RETURNING d.* INTO v_row;
 END IF;
 IF p_operation<>'READ' THEN
  INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
   VALUES(v_org,v_row.project_id,p_actor,p_operation,v_row.version,to_jsonb(v_row));
 END IF;
 RETURN QUERY SELECT v_row.project_id,v_row.name::text,v_row.description,v_row.start_date,v_row.end_date,
  v_row.version,v_row.is_archived;
END $$;
-- Existing function identity and runtime grants are preserved by CREATE OR REPLACE.
CREATE FUNCTION public.epms_project_archived_relationship_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF NEW.project_id IS NOT NULL AND EXISTS (SELECT 1 FROM public.projects d
  WHERE d.project_id=NEW.project_id AND d.organization_id=NEW.organization_id AND d.is_archived) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Archived Project cannot acquire relationships';
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_archived_relationship_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_archived_relationship_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_project_archived_management BEFORE INSERT ON public.project_management_assignments
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_archived_relationship_guard();
CREATE TRIGGER trg_project_archived_participation BEFORE INSERT ON public.project_team_participations
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_archived_relationship_guard();
