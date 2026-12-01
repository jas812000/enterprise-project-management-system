-- V71: protected Project readiness and one-time publication to PLANNED.
-- Other lifecycle transitions remain closed. Use the existing shared security lock.
SELECT pg_advisory_xact_lock(1832,12);

CREATE TABLE public.project_finalization_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,
 project_id uuid NOT NULL UNIQUE,
 actor_user_id uuid NOT NULL,
 previous_version bigint NOT NULL CHECK (previous_version>=0),
 project_version bigint NOT NULL CHECK (project_version=previous_version+1),
 readiness jsonb NOT NULL CHECK (jsonb_typeof(readiness)='object'
  AND readiness->'ready' IS NOT DISTINCT FROM 'true'::jsonb),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY (organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE TRIGGER trg_project_finalization_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_finalization_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_finalization_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_finalization_history TO epms_rbac_function_owner;
GRANT UPDATE (setup_status_code,lifecycle_status_code) ON public.projects TO epms_rbac_function_owner;
GRANT INSERT ON public.project_status_history TO epms_rbac_function_owner;
GRANT SELECT ON public.team_leadership_alternates TO epms_rbac_function_owner;

-- Readiness is computed from current state, not supplied by the API caller.
-- This internal function may be used only by trusted code under the shared lock.
CREATE FUNCTION public.epms_project_readiness_snapshot(p_project uuid)
RETURNS jsonb LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_blockers text[]:=ARRAY[]::text[];
 v_warnings text[]:=ARRAY[]::text[]; v_function text; v_acceptance jsonb;
 v_pad_section uuid; v_pad_actor uuid; v_items jsonb;
BEGIN
 SELECT * INTO STRICT d FROM public.projects WHERE project_id=p_project;
 IF d.setup_status_code<>'PENDING_SETUP' OR d.lifecycle_status_code IS NOT NULL OR d.is_archived THEN
  v_blockers:=array_append(v_blockers,'NOT_PENDING_SETUP');
 END IF;
 IF d.description IS NULL OR btrim(regexp_replace(d.description,'[[:space:]]+',' ','g'))='' THEN
  v_blockers:=array_append(v_blockers,'DESCRIPTION_REQUIRED');
 END IF;
 IF d.start_date IS NULL OR d.end_date IS NULL OR d.end_date<d.start_date THEN
  v_blockers:=array_append(v_blockers,'PROJECT_DATES_REQUIRED');
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.project_schedule_items s WHERE s.project_id=p_project
  AND s.removed_at IS NULL AND s.kind='OBJECTIVE') THEN
  v_blockers:=array_append(v_blockers,'OBJECTIVE_REQUIRED');
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.project_schedule_items s WHERE s.project_id=p_project
  AND s.removed_at IS NULL AND s.kind='MILESTONE') THEN
  v_warnings:=array_append(v_warnings,'NO_MILESTONES');
 END IF;
 IF EXISTS (SELECT 1 FROM public.project_schedule_items s WHERE s.project_id=p_project
  AND s.removed_at IS NULL AND s.kind='MILESTONE' AND s.due_date IS NULL) THEN
  v_warnings:=array_append(v_warnings,'UNDATED_MILESTONES');
 END IF;
 IF EXISTS (SELECT 1 FROM public.project_schedule_items s WHERE s.project_id=p_project
  AND s.removed_at IS NULL AND s.due_date IS NOT NULL
  AND (s.due_date<d.start_date OR s.due_date>d.end_date)) THEN
  v_blockers:=array_append(v_blockers,'MILESTONE_OUTSIDE_PROJECT_DATES');
 END IF;
 IF NOT public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE') THEN
  v_blockers:=array_append(v_blockers,'ELIGIBLE_PROJECT_MANAGER_REQUIRED');
 END IF;
 SELECT s.section_id INTO v_pad_section FROM public.project_organizational_sections s
 WHERE s.organization_id=d.organization_id AND s.operational_function_code='PROJECT_ASSURANCE_DELIVERY';
 SELECT m.user_id INTO v_pad_actor FROM public.project_management_assignments m
 WHERE m.organization_id=d.organization_id AND m.section_id=v_pad_section AND m.ended_at IS NULL
  AND m.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
  AND m.assignment_type IN ('PERMANENT','ACTING')
  AND public.epms_project_pad_has_authority(m.user_id,v_pad_section,'PROJECT_PAD_TEAM_ALLOCATE')
 ORDER BY m.assignment_id LIMIT 1;
 IF v_pad_actor IS NULL THEN
  v_blockers:=array_append(v_blockers,'ELIGIBLE_PAD_MANAGER_REQUIRED');
 END IF;
 IF d.project_manager_user_id IS NOT NULL AND d.project_manager_user_id=v_pad_actor THEN
  v_blockers:=array_append(v_blockers,'MANAGEMENT_CONFLICT');
 END IF;
 -- Revalidate every open allocation, not only the presence of a function code.
 IF EXISTS (SELECT 1 FROM public.project_team_participations p
  LEFT JOIN public.project_team_classifications c ON c.classification_id=p.classification_id
   AND c.organization_id=p.organization_id AND c.team_id=p.team_id
   AND c.team_function_code=p.team_function_code AND c.ended_at IS NULL
  WHERE p.project_id=p_project AND p.ended_at IS NULL AND
   (c.classification_id IS NULL OR p.assigned_at>clock_timestamp()
    OR NOT public.epms_project_team_eligible(p.team_id,d.organization_id))) THEN
  v_blockers:=array_append(v_blockers,'INELIGIBLE_TEAM_ALLOCATION');
 END IF;
 FOREACH v_function IN ARRAY ARRAY['DEVELOPMENT','REVIEW','RETURN_ASSESSMENT','DELIVERY'] LOOP
  IF NOT EXISTS (SELECT 1 FROM public.project_team_participations p
   JOIN public.project_team_classifications c ON c.classification_id=p.classification_id
    AND c.organization_id=p.organization_id AND c.team_id=p.team_id
    AND c.team_function_code=p.team_function_code AND c.ended_at IS NULL
   WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.team_function_code=v_function
    AND p.assigned_at<=clock_timestamp() AND public.epms_project_team_eligible(p.team_id,d.organization_id)) THEN
   v_blockers:=array_append(v_blockers,v_function||'_TEAM_REQUIRED');
  END IF;
 END LOOP;
 -- Preserve the approved Delivery exemption; recheck Development versus Review/Returned.
 IF EXISTS (SELECT 1 FROM public.project_team_participations a
  JOIN public.project_team_participations b ON b.project_id=a.project_id AND b.ended_at IS NULL
   AND b.team_function_code IN ('REVIEW','RETURN_ASSESSMENT')
  JOIN public.team_memberships am ON am.team_id=a.team_id AND am.left_at IS NULL
  JOIN public.team_memberships bm ON bm.team_id=b.team_id AND bm.left_at IS NULL AND bm.user_id=am.user_id
  WHERE a.project_id=p_project AND a.ended_at IS NULL AND a.team_function_code='DEVELOPMENT') THEN
  v_blockers:=array_append(v_blockers,'INDEPENDENT_TEAM_MEMBERSHIP_CONFLICT');
 END IF;
 -- Minimum independent Review staffing: at least one currently eligible non-manager reviewer.
 -- The business baseline does not prescribe a larger numerical threshold.
 IF NOT EXISTS (SELECT 1 FROM public.project_team_participations p
  JOIN public.project_team_classifications c ON c.classification_id=p.classification_id AND c.ended_at IS NULL
  JOIN public.team_memberships m ON m.team_id=p.team_id AND m.left_at IS NULL
  WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.team_function_code='REVIEW'
   AND public.epms_project_team_eligible(p.team_id,d.organization_id)
   AND m.user_id IS DISTINCT FROM d.project_manager_user_id AND m.user_id IS DISTINCT FROM v_pad_actor
   AND (public.epms_project_role_allowed(m.user_id,d.organization_id,'MEMBER','PROJECT_READ')
    OR public.epms_project_role_allowed(m.user_id,d.organization_id,'TEAM_LEAD','PROJECT_READ'))
   AND NOT EXISTS (SELECT 1 FROM public.project_team_participations x
    JOIN public.team_memberships y ON y.team_id=x.team_id AND y.left_at IS NULL AND y.user_id=m.user_id
    WHERE x.project_id=p_project AND x.ended_at IS NULL AND x.team_function_code='DEVELOPMENT')) THEN
  v_blockers:=array_append(v_blockers,'INDEPENDENT_REVIEWER_REQUIRED');
 END IF;
 v_acceptance:=public.epms_project_acceptance_snapshot(p_project,d.version);
 v_items:=v_acceptance->'items';
 IF NOT coalesce((v_acceptance->>'recipientEligible')::boolean,false) THEN
  v_blockers:=array_append(v_blockers,'ELIGIBLE_RECIPIENT_REQUIRED');
 END IF;
 IF coalesce(jsonb_array_length(v_items),0)=0 THEN
  v_blockers:=array_append(v_blockers,'ACCEPTANCE_CRITERION_REQUIRED');
 END IF;
 IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_items) AS x(item)
  WHERE x.item->>'agreementStatus' IS DISTINCT FROM 'AGREED') THEN
  v_blockers:=array_append(v_blockers,'ACCEPTANCE_AGREEMENT_REQUIRED');
 END IF;
 IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_items) AS x(item)
  WHERE x.item->>'verificationStatus' IS DISTINCT FROM 'VERIFIED') THEN
  v_blockers:=array_append(v_blockers,'DELIVERY_VERIFICATION_REQUIRED');
 END IF;
 -- V70 invalidates recipient authority. Also require the actor of each latest
 -- verification to have current Delivery authority at the publication boundary.
 IF EXISTS (SELECT 1 FROM public.project_acceptance_criteria s
  LEFT JOIN LATERAL (SELECT h.actor_user_id FROM public.project_acceptance_decision_history h
   WHERE h.project_id=s.project_id AND h.criterion_id=s.criterion_id AND h.criterion_revision=s.revision
    AND h.designation_version=(v_acceptance->>'recipientDesignationVersion')::bigint
    AND h.decision_type='VERIFICATION' ORDER BY h.project_version DESC LIMIT 1) v ON true
  WHERE s.project_id=p_project AND v.actor_user_id IS NOT NULL
   AND NOT public.epms_project_delivery_verifier(v.actor_user_id,p_project)) THEN
  v_blockers:=array_append(v_blockers,'DELIVERY_VERIFIER_NO_LONGER_ELIGIBLE');
 END IF;
 -- Succession designation operations are not opened by V71. These are warnings,
 -- not a new prerequisite or a grant of dormant alternate authority.
 IF (SELECT count(*) FROM public.project_management_assignments m WHERE m.project_id=p_project
  AND m.assignment_type='ALTERNATE' AND m.ended_at IS NULL AND m.appointed_at<=clock_timestamp())<2 THEN
  v_warnings:=array_append(v_warnings,'PM_ALTERNATES_BELOW_PREFERRED');
 END IF;
 IF (SELECT count(*) FROM public.project_management_assignments m WHERE m.section_id=v_pad_section
  AND m.assignment_type='ALTERNATE' AND m.ended_at IS NULL AND m.appointed_at<=clock_timestamp())<2 THEN
  v_warnings:=array_append(v_warnings,'PAD_ALTERNATES_BELOW_PREFERRED');
 END IF;
 IF EXISTS (SELECT 1 FROM public.project_team_participations p WHERE p.project_id=p_project AND p.ended_at IS NULL
  AND (SELECT count(*) FROM public.team_leadership_alternates a
   JOIN public.team_memberships m ON m.team_membership_id=a.team_membership_id AND m.left_at IS NULL
   JOIN public.users u ON u.user_id=a.user_id AND u.organization_id=a.organization_id
   JOIN public.account_types t ON t.account_type_id=u.account_type_id
   WHERE a.team_id=p.team_id AND a.revoked_at IS NULL AND u.is_active AND NOT u.is_archived AND t.code='HUMAN'
    AND NOT EXISTS (SELECT 1 FROM public.team_leadership_assignments l WHERE l.user_id=a.user_id AND l.ended_at IS NULL)
    AND NOT EXISTS (SELECT 1 FROM public.security_user_roles ur JOIN public.security_roles r USING(role_id)
     WHERE ur.user_id=a.user_id AND ur.revoked_at IS NULL AND r.code IN ('TEAM_LEAD','AUDITOR')))<2) THEN
  v_warnings:=array_append(v_warnings,'TEAM_ALTERNATES_BELOW_PREFERRED');
 END IF;
 RETURN jsonb_build_object('projectId',p_project,'version',d.version,'setupStatus',d.setup_status_code,
  'lifecycleStatus',d.lifecycle_status_code,'ready',cardinality(v_blockers)=0,
  'blockers',to_jsonb(v_blockers),'warnings',to_jsonb(v_warnings));
END $$;
REVOKE ALL ON FUNCTION public.epms_project_readiness_snapshot(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_readiness_snapshot(uuid) OWNER TO epms_rbac_function_owner;

-- Keep the original foundation guard's identity and archival protections.
-- Only the protected owner may perform the exact, previously audited finalization transition.
CREATE OR REPLACE FUNCTION public.epms_project_foundation_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Projects must not be deleted'; END IF;
 IF TG_OP='INSERT' THEN
  IF NEW.setup_status_code<>'PENDING_SETUP' OR NEW.lifecycle_status_code IS NOT NULL OR NEW.is_archived THEN
   RAISE EXCEPTION 'Project foundation allows drafts only'; END IF;
  RETURN NEW;
 END IF;
 IF OLD.is_archived OR NEW.organization_id IS DISTINCT FROM OLD.organization_id
  OR NEW.project_id IS DISTINCT FROM OLD.project_id OR NEW.created_at IS DISTINCT FROM OLD.created_at
  OR NEW.created_by_user_id IS DISTINCT FROM OLD.created_by_user_id THEN
  RAISE EXCEPTION 'Immutable Project identity or archived record';
 END IF;
 IF NEW.setup_status_code IS DISTINCT FROM OLD.setup_status_code
  OR NEW.lifecycle_status_code IS DISTINCT FROM OLD.lifecycle_status_code THEN
  IF current_user<>'epms_rbac_function_owner' THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project lifecycle transition requires protected operation';
  END IF;
  IF (OLD.setup_status_code='PENDING_SETUP' AND OLD.lifecycle_status_code IS NULL
   AND NEW.setup_status_code='FINALIZED' AND NEW.lifecycle_status_code IS NOT DISTINCT FROM 'PLANNED'
   AND NEW.version=OLD.version+1 AND NEW.updated_by_user_id=OLD.project_manager_user_id
   AND (to_jsonb(NEW)-ARRAY['setup_status_code','lifecycle_status_code','version','updated_by_user_id','updated_at'])
    IS NOT DISTINCT FROM
    (to_jsonb(OLD)-ARRAY['setup_status_code','lifecycle_status_code','version','updated_by_user_id','updated_at'])
   AND EXISTS (SELECT 1 FROM public.project_finalization_history f
    WHERE f.organization_id=OLD.organization_id AND f.project_id=OLD.project_id
     AND f.previous_version=OLD.version AND f.project_version=NEW.version
     AND f.actor_user_id=NEW.updated_by_user_id AND f.occurred_at=NEW.updated_at)) IS DISTINCT FROM true THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project lifecycle transition unavailable';
  END IF;
 END IF;
 RETURN NEW;
END $$;
-- Do not transfer ownership of the existing invoker guard from the migration owner.
CREATE FUNCTION public.epms_project_initial_status_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user<>'epms_rbac_function_owner' THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project status history requires protected operation';
 END IF;
 IF TG_LEVEL='STATEMENT' THEN RETURN NULL; END IF;
 IF NEW.previous_status_code IS NOT NULL OR NEW.new_status_code<>'PLANNED'
  OR NEW.reason_code IS DISTINCT FROM 'FINALIZED'
  OR NOT EXISTS (SELECT 1 FROM public.project_finalization_history f
   JOIN public.projects d ON d.project_id=f.project_id AND d.organization_id=f.organization_id
   WHERE f.project_id=NEW.project_id AND f.organization_id=NEW.organization_id
    AND f.actor_user_id=NEW.changed_by_user_id AND f.occurred_at=NEW.changed_at
    AND f.project_version=d.version AND d.setup_status_code='FINALIZED' AND d.lifecycle_status_code='PLANNED') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Invalid initial Project status history';
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_initial_status_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_initial_status_guard() OWNER TO epms_rbac_function_owner;
DROP TRIGGER trg_project_history_insert_closed ON public.project_status_history;
CREATE TRIGGER trg_project_history_insert_closed BEFORE INSERT ON public.project_status_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_initial_status_guard();
CREATE TRIGGER trg_project_history_initial_row BEFORE INSERT ON public.project_status_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_initial_status_guard();
CREATE UNIQUE INDEX ux_project_initial_status_history ON public.project_status_history(project_id)
 WHERE previous_status_code IS NULL;

ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE','CRITERIA_READ','CRITERIA_SAVE','APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM',
 'RECIPIENT_DESIGNATE','CRITERIA_AGREEMENT','CRITERIA_VERIFICATION','SCHEDULE_REMOVE','READINESS_READ','FINALIZE'));

CREATE FUNCTION public.epms_project_publish(p_actor uuid,p_operation text,p_project uuid,p_version bigint)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_readiness jsonb; v_now timestamptz; v_allowed boolean; v_permission text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('READINESS_READ','FINALIZE') OR p_project IS NULL
  OR (p_operation='READINESS_READ' AND p_version IS NOT NULL)
  OR (p_operation='FINALIZE' AND (p_version IS NULL OR p_version<0)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Project publication request';
 END IF;
 v_permission:=CASE WHEN p_operation='READINESS_READ' THEN 'PROJECT_READ' ELSE 'PROJECT_UPDATE' END;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived FOR UPDATE;
 v_allowed:=public.epms_project_effective_pm(p_actor,p_project,v_permission)
  OR (p_operation='READINESS_READ' AND d.setup_status_code='PENDING_SETUP'
   AND d.project_manager_user_id IS NULL AND d.created_by_user_id=p_actor
   AND public.epms_project_role_allowed(p_actor,d.organization_id,'PROJECT_MANAGER',v_permission));
 IF d.project_id IS NULL OR NOT coalesce(v_allowed,false) THEN
  PERFORM public.epms_project_record_denial(p_actor,p_operation); RETURN NULL;
 END IF;
 IF p_operation='FINALIZE' AND p_version<>d.version THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version';
 END IF;
 v_readiness:=public.epms_project_readiness_snapshot(p_project);
 IF p_operation='READINESS_READ' THEN RETURN v_readiness::text; END IF;
 IF (v_readiness->>'ready')::boolean IS DISTINCT FROM true THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project setup is not ready';
 END IF;
 v_now:=clock_timestamp();
 INSERT INTO public.project_finalization_history(organization_id,project_id,actor_user_id,
  previous_version,project_version,readiness,occurred_at)
 VALUES(d.organization_id,p_project,p_actor,d.version,d.version+1,v_readiness,v_now);
 UPDATE public.projects SET setup_status_code='FINALIZED',lifecycle_status_code='PLANNED',
  version=version+1,updated_by_user_id=p_actor,updated_at=v_now WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_status_history(organization_id,project_id,previous_status_code,new_status_code,
  changed_by_user_id,changed_at,reason_code,comment)
 VALUES(d.organization_id,p_project,NULL,'PLANNED',p_actor,v_now,'FINALIZED','Protected Project finalization');
 RETURN jsonb_build_object('projectId',p_project,'version',d.version,'setupStatus',d.setup_status_code,
  'lifecycleStatus',d.lifecycle_status_code,'readiness',v_readiness)::text;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_publish(uuid,text,uuid,bigint)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_publish(uuid,text,uuid,bigint) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_publish(uuid,text,uuid,bigint) TO epms_rbac_runtime;
