-- V69: retained objective/milestone removal and lifecycle-restricted schedule operations.
-- Finalization/transition authorization remains closed; this migration cannot change lifecycle.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.project_schedule_items
 ADD COLUMN removed_at timestamptz,
 ADD COLUMN removed_by_user_id uuid,
 ADD COLUMN removal_reason text,
 ADD CONSTRAINT ck_schedule_item_removal CHECK (
  (removed_at IS NULL AND removed_by_user_id IS NULL AND removal_reason IS NULL)
  OR (removed_at IS NOT NULL AND removed_by_user_id IS NOT NULL AND removal_reason IS NOT NULL
   AND length(btrim(removal_reason)) BETWEEN 1 AND 500)),
 ADD CONSTRAINT fk_schedule_item_remover FOREIGN KEY (organization_id,removed_by_user_id)
  REFERENCES public.users(organization_id,user_id);
CREATE FUNCTION public.epms_project_schedule_item_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF TG_OP='DELETE' THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Schedule items must be retained';
 END IF;
 IF OLD.removed_at IS NOT NULL THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Removed schedule items are immutable';
 END IF;
 IF NEW.removed_at IS NOT NULL AND (
  (to_jsonb(NEW)-ARRAY['removed_at','removed_by_user_id','removal_reason']) IS DISTINCT FROM
  (to_jsonb(OLD)-ARRAY['removed_at','removed_by_user_id','removal_reason'])) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Removal cannot change schedule item contents';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_project_schedule_item_retention BEFORE UPDATE OR DELETE
 ON public.project_schedule_items FOR EACH ROW EXECUTE FUNCTION public.epms_project_schedule_item_guard();
CREATE TRIGGER trg_project_schedule_item_no_truncate BEFORE TRUNCATE
 ON public.project_schedule_items FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE OR REPLACE FUNCTION public.epms_project_schedule_dates_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF EXISTS (SELECT 1 FROM public.project_schedule_items s WHERE s.project_id=NEW.project_id
 AND s.removed_at IS NULL AND s.due_date IS NOT NULL AND ((NEW.start_date IS NOT NULL AND s.due_date<NEW.start_date)
 OR (NEW.end_date IS NOT NULL AND s.due_date>NEW.end_date))) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Milestone outside project dates';
 END IF;
 RETURN NEW;
END $$;
CREATE FUNCTION public.epms_project_schedule_mutable(p_setup text,p_lifecycle text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT coalesce((p_setup='PENDING_SETUP' AND p_lifecycle IS NULL)
  OR (p_setup='FINALIZED' AND p_lifecycle IN ('PLANNED','IN_PROGRESS')),false)
$$;
REVOKE ALL ON FUNCTION public.epms_project_schedule_item_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_schedule_item_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_schedule_mutable(text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_schedule_mutable(text,text) OWNER TO epms_rbac_function_owner;
ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE','CRITERIA_READ','CRITERIA_SAVE','APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM',
 'RECIPIENT_DESIGNATE','CRITERIA_AGREEMENT','CRITERIA_VERIFICATION','SCHEDULE_REMOVE'));

CREATE OR REPLACE FUNCTION public.epms_project_schedule(p_actor uuid,p_operation text,p_project uuid,p_version bigint,
 p_item uuid,p_kind text,p_title text,p_description text,p_due date,p_completed boolean)
RETURNS TABLE(project_id uuid,version bigint,items text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_row public.projects%ROWTYPE; v_permission text; v_items jsonb;
 v_removed public.project_schedule_items%ROWTYPE; v_snapshot jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('READ','SAVE','REMOVE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid schedule operation';
 END IF;
 v_permission:=CASE WHEN p_operation='READ' THEN 'PROJECT_READ' ELSE 'PROJECT_UPDATE' END;
 SELECT d.* INTO v_row FROM public.projects d
 WHERE d.project_id=p_project AND NOT d.is_archived
 AND ((d.setup_status_code='PENDING_SETUP' AND d.created_by_user_id=p_actor AND d.project_manager_user_id IS NULL
       AND public.epms_project_role_allowed(p_actor,d.organization_id,'PROJECT_MANAGER',v_permission))
    OR public.epms_project_effective_pm(p_actor,d.project_id,v_permission))
 FOR UPDATE OF d;
 IF NOT FOUND THEN
  PERFORM public.epms_project_record_denial(p_actor,'SCHEDULE_'||p_operation); RETURN NEXT; RETURN;
 END IF;
 IF p_operation<>'READ' THEN
  IF NOT public.epms_project_schedule_mutable(v_row.setup_status_code,v_row.lifecycle_status_code) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Schedule mutation unavailable in current lifecycle';
  END IF;
  IF p_version IS NULL OR p_version<>v_row.version THEN
   RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale schedule version';
  END IF;
 END IF;
 IF p_operation='SAVE' THEN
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
    due_date=p_due,completed=p_completed WHERE s.item_id=p_item AND s.project_id=p_project AND s.kind=p_kind AND s.removed_at IS NULL;
   IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid schedule item'; END IF;
  END IF;
 ELSIF p_operation='REMOVE' THEN
  IF p_item IS NULL OR p_description IS NULL OR length(btrim(p_description)) NOT BETWEEN 1 AND 500
   OR p_kind IS NOT NULL OR p_title IS NOT NULL OR p_due IS NOT NULL OR p_completed IS NOT NULL THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid schedule item removal';
  END IF;
  UPDATE public.project_schedule_items s SET removed_at=clock_timestamp(),removed_by_user_id=p_actor,
   removal_reason=btrim(p_description)
   WHERE s.item_id=p_item AND s.project_id=p_project AND s.removed_at IS NULL RETURNING s.* INTO v_removed;
  IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid schedule item'; END IF;
 END IF;
 IF p_operation<>'READ' THEN
  UPDATE public.projects d SET version=d.version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
   WHERE d.project_id=p_project RETURNING d.* INTO v_row;
  IF v_row.setup_status_code='PENDING_SETUP' THEN
   INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
    VALUES(v_row.organization_id,p_project,p_actor,'SAVE',v_row.version,to_jsonb(v_row));
  END IF;
 END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('itemId',s.item_id,'kind',s.kind,'title',s.title,
 'description',s.description,'dueDate',s.due_date,'completed',s.completed) ORDER BY s.item_id),'[]'::jsonb) INTO v_items
 FROM public.project_schedule_items s WHERE s.project_id=p_project AND s.removed_at IS NULL;
 IF p_operation<>'READ' THEN
  v_snapshot:=jsonb_build_object('startDate',v_row.start_date,'endDate',v_row.end_date,'items',v_items);
  IF p_operation='REMOVE' THEN
   v_snapshot:=v_snapshot||jsonb_build_object('removedItem',to_jsonb(v_removed));
  END IF;
  INSERT INTO public.project_schedule_history(organization_id,project_id,actor_user_id,version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,v_row.version,v_snapshot);
 END IF;
 RETURN QUERY SELECT p_project,v_row.version,jsonb_build_object('projectId',p_project,'version',v_row.version,
 'startDate',v_row.start_date,'endDate',v_row.end_date,'items',v_items)::text;
END $$;
