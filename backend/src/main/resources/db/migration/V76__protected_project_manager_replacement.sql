-- B5: planned Project Manager replacement. Existing appointment roles are unchanged.
SELECT pg_advisory_xact_lock(1832,12);

-- Permit only a one-time attributed closure of a permanent Project Manager period.
-- PAD, alternate, acting and Team participation updates remain closed.
CREATE OR REPLACE FUNCTION public.epms_project_relationships_closed() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user='epms_rbac_function_owner' AND (
  (TG_OP='INSERT' AND TG_TABLE_NAME IN ('project_management_assignments','project_team_participations'))
  OR (TG_OP='UPDATE' AND TG_TABLE_NAME='project_management_assignments')) THEN
  RETURN NULL;
 END IF;
 RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project relationship mutation requires protected operation';
END $$;
CREATE FUNCTION public.epms_project_management_period_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user='epms_rbac_function_owner' AND OLD.ended_at IS NULL
  AND OLD.project_id IS NOT NULL AND OLD.operational_function_code='PROJECT_MANAGEMENT'
  AND OLD.assignment_type='PERMANENT' AND NEW.ended_at IS NOT NULL
  AND NEW.ended_at>=OLD.appointed_at AND NEW.ended_by_user_id IS NOT NULL
  AND length(btrim(NEW.end_reason)) BETWEEN 1 AND 500
  AND (to_jsonb(NEW)-ARRAY['ended_at','ended_by_user_id','end_reason']) IS NOT DISTINCT FROM
      (to_jsonb(OLD)-ARRAY['ended_at','ended_by_user_id','end_reason']) THEN
  RETURN NEW;
 END IF;
 RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Management assignment history is immutable';
END $$;
REVOKE ALL ON FUNCTION public.epms_project_management_period_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_project_management_period_guard BEFORE UPDATE ON public.project_management_assignments
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_management_period_guard();
GRANT UPDATE (ended_at,ended_by_user_id,end_reason) ON public.project_management_assignments
 TO epms_rbac_function_owner;

CREATE TABLE public.project_manager_replacement_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,
 project_id uuid NOT NULL,
 actor_user_id uuid NOT NULL,
 previous_assignment_id uuid NOT NULL UNIQUE REFERENCES public.project_management_assignments(assignment_id),
 replacement_assignment_id uuid NOT NULL UNIQUE REFERENCES public.project_management_assignments(assignment_id),
 reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
 project_version bigint NOT NULL CHECK (project_version>0),
 occurred_at timestamptz NOT NULL,
 UNIQUE(project_id,project_version),
 CHECK (previous_assignment_id<>replacement_assignment_id),
 FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY (organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE TRIGGER trg_project_manager_replacement_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_manager_replacement_history FOR EACH STATEMENT
 EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_manager_replacement_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT INSERT ON public.project_manager_replacement_history TO epms_rbac_function_owner;

ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE','CRITERIA_READ','CRITERIA_SAVE','APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM',
 'RECIPIENT_DESIGNATE','CRITERIA_AGREEMENT','CRITERIA_VERIFICATION','SCHEDULE_REMOVE','READINESS_READ','FINALIZE',
 'EXTERNAL_EVIDENCE_RECORD','EXTERNAL_EVIDENCE_READ','EXTERNAL_EVIDENCE_REVIEW','EXTERNAL_EVIDENCE_SUPERSEDE',
 'FINALIZED_PROJECT_READ','REPLACE_PM'));

CREATE FUNCTION public.epms_project_replace_manager(p_actor uuid,p_project uuid,p_version bigint,
 p_target uuid,p_reason text) RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_old public.project_management_assignments%ROWTYPE;
 v_previous_user uuid; v_lock_user uuid; v_replacement uuid; v_now timestamptz;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_version IS NULL OR p_version<0 OR p_target IS NULL OR p_reason IS NULL
  OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid manager replacement request';
 END IF;
 -- Security lock precedes credential locks and the Project row lock, as in V67.
 SELECT project_manager_user_id INTO v_previous_user FROM public.projects WHERE project_id=p_project;
 FOR v_lock_user IN SELECT DISTINCT x.user_id FROM unnest(ARRAY[p_actor,p_target,v_previous_user]) AS x(user_id)
  WHERE x.user_id IS NOT NULL ORDER BY x.user_id LOOP
  PERFORM pg_advisory_xact_lock(hashtextextended(v_lock_user::text,82302026));
 END LOOP;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code='PLANNED'))
  FOR UPDATE;
 IF d.project_id IS NULL OR NOT public.epms_project_role_allowed(p_actor,d.organization_id,
  'ORG_ADMIN','PROJECT_MANAGER_APPOINT') THEN
  PERFORM public.epms_project_record_denial(p_actor,'REPLACE_PM'); RETURN NULL;
 END IF;
 IF p_version<>d.version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 SELECT * INTO v_old FROM public.project_management_assignments WHERE project_id=p_project
  AND organization_id=d.organization_id AND assignment_type='PERMANENT' AND ended_at IS NULL FOR UPDATE;
 IF v_old.assignment_id IS NULL OR v_old.user_id IS DISTINCT FROM d.project_manager_user_id
  OR v_old.user_id IS DISTINCT FROM v_previous_user OR v_old.appointed_at>clock_timestamp()
  OR EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.project_id=p_project
   AND m.ended_at IS NULL AND m.assignment_type<>'PERMANENT') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Current Project appointment is not replaceable';
 END IF;
 IF p_actor=p_target OR v_old.user_id=p_target
  OR NOT public.epms_project_role_allowed(p_target,d.organization_id,'PROJECT_MANAGER','PROJECT_UPDATE')
  OR NOT public.epms_project_role_allowed(p_target,d.organization_id,'PROJECT_MANAGER','PROJECT_READ')
  OR NOT public.epms_project_role_allowed(p_target,d.organization_id,'PROJECT_MANAGER','PROJECT_DEVELOPMENT_TEAM_ALLOCATE')
  OR EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=p_target
   AND m.operational_function_code='PROJECT_ASSURANCE_DELIVERY' AND m.ended_at IS NULL)
  OR EXISTS (SELECT 1 FROM public.project_team_participations p JOIN public.team_memberships m ON m.team_id=p.team_id
   WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.team_function_code='DEVELOPMENT'
    AND m.user_id=p_target AND m.left_at IS NULL) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Ineligible replacement Project Manager';
 END IF;
 v_now:=clock_timestamp();
 UPDATE public.project_management_assignments SET ended_at=v_now,ended_by_user_id=p_actor,end_reason=btrim(p_reason)
  WHERE assignment_id=v_old.assignment_id;
 INSERT INTO public.project_management_assignments(organization_id,project_id,operational_function_code,
  user_id,assignment_type,appointed_by_user_id,appointed_at)
 VALUES(d.organization_id,p_project,'PROJECT_MANAGEMENT',p_target,'PERMANENT',p_actor,v_now)
 RETURNING assignment_id INTO v_replacement;
 UPDATE public.projects SET project_manager_user_id=p_target,version=version+1,
  updated_by_user_id=p_actor,updated_at=v_now WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
 VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 INSERT INTO public.project_manager_replacement_history(organization_id,project_id,actor_user_id,
  previous_assignment_id,replacement_assignment_id,reason,project_version,occurred_at)
 VALUES(d.organization_id,p_project,p_actor,v_old.assignment_id,v_replacement,btrim(p_reason),d.version,v_now);
 RETURN d.version;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_replace_manager(uuid,uuid,bigint,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_replace_manager(uuid,uuid,bigint,uuid,text) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_replace_manager(uuid,uuid,bigint,uuid,text) TO epms_rbac_runtime;
