-- B5.2: planned section-wide PAD Manager replacement, with appointment-linked role grants.
SELECT pg_advisory_xact_lock(1832,12);

-- Retain V76's one-time attributed closure; extend it only to permanent PAD periods.
CREATE OR REPLACE FUNCTION public.epms_project_management_period_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user='epms_rbac_function_owner' AND OLD.ended_at IS NULL
  AND ((OLD.project_id IS NOT NULL AND OLD.section_id IS NULL
    AND OLD.operational_function_code='PROJECT_MANAGEMENT')
   OR (OLD.project_id IS NULL AND OLD.section_id IS NOT NULL
    AND OLD.operational_function_code='PROJECT_ASSURANCE_DELIVERY'))
  AND OLD.assignment_type='PERMANENT' AND NEW.ended_at IS NOT NULL
  AND NEW.ended_at>=OLD.appointed_at AND NEW.ended_by_user_id IS NOT NULL
  AND length(btrim(NEW.end_reason)) BETWEEN 1 AND 500
  AND (to_jsonb(NEW)-ARRAY['ended_at','ended_by_user_id','end_reason']) IS NOT DISTINCT FROM
      (to_jsonb(OLD)-ARRAY['ended_at','ended_by_user_id','end_reason']) THEN
  RETURN NEW;
 END IF;
 RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Management assignment history is immutable';
END $$;

CREATE TABLE public.project_pad_manager_replacement_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,
 section_id uuid NOT NULL,
 operational_function_code varchar(50) NOT NULL DEFAULT 'PROJECT_ASSURANCE_DELIVERY'
  CHECK (operational_function_code='PROJECT_ASSURANCE_DELIVERY'),
 context_project_id uuid NOT NULL,
 actor_user_id uuid NOT NULL,
 previous_assignment_id uuid NOT NULL UNIQUE REFERENCES public.project_management_assignments(assignment_id),
 replacement_assignment_id uuid NOT NULL UNIQUE REFERENCES public.project_management_assignments(assignment_id),
 previous_role_assignment_id uuid NOT NULL REFERENCES public.security_user_roles(assignment_id),
 replacement_role_assignment_id uuid NOT NULL UNIQUE REFERENCES public.security_user_roles(assignment_id),
 reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
 project_version bigint NOT NULL CHECK (project_version>0),
 occurred_at timestamptz NOT NULL,
 UNIQUE(context_project_id,project_version),
 CHECK (previous_assignment_id<>replacement_assignment_id AND previous_role_assignment_id<>replacement_role_assignment_id),
 FOREIGN KEY (organization_id,section_id,operational_function_code)
  REFERENCES public.project_organizational_sections(organization_id,section_id,operational_function_code),
 FOREIGN KEY (organization_id,context_project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY (organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE TRIGGER trg_pad_manager_replacement_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_pad_manager_replacement_history FOR EACH STATEMENT
 EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_pad_manager_replacement_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT INSERT ON public.project_pad_manager_replacement_history TO epms_rbac_function_owner;

ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE','CRITERIA_READ','CRITERIA_SAVE','APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM',
 'RECIPIENT_DESIGNATE','CRITERIA_AGREEMENT','CRITERIA_VERIFICATION','SCHEDULE_REMOVE','READINESS_READ','FINALIZE',
 'EXTERNAL_EVIDENCE_RECORD','EXTERNAL_EVIDENCE_READ','EXTERNAL_EVIDENCE_REVIEW','EXTERNAL_EVIDENCE_SUPERSEDE',
 'FINALIZED_PROJECT_READ','REPLACE_PM','PAD_APPOINTMENT_READ','REPLACE_PAD'));

-- Read a section-wide compare-and-swap token through the existing authorized Project context.
CREATE FUNCTION public.epms_project_read_pad_appointment(p_actor uuid,p_project uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_section uuid; v_old public.project_management_assignments%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code='PLANNED'));
 IF d.project_id IS NULL OR NOT public.epms_project_role_allowed(p_actor,d.organization_id,
  'ORG_ADMIN','PAD_MANAGER_APPOINT') THEN
  PERFORM public.epms_project_record_denial(p_actor,'PAD_APPOINTMENT_READ'); RETURN NULL;
 END IF;
 SELECT section_id INTO STRICT v_section FROM public.project_organizational_sections
  WHERE organization_id=d.organization_id AND operational_function_code='PROJECT_ASSURANCE_DELIVERY';
 SELECT * INTO v_old FROM public.project_management_assignments WHERE section_id=v_section
  AND organization_id=d.organization_id AND assignment_type='PERMANENT' AND ended_at IS NULL;
 RETURN jsonb_build_object('sectionId',v_section,'projectId',p_project,'version',d.version,
  'assignmentId',v_old.assignment_id,'userId',v_old.user_id)::text;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_read_pad_appointment(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_read_pad_appointment(uuid,uuid) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_read_pad_appointment(uuid,uuid) TO epms_rbac_runtime;

CREATE FUNCTION public.epms_project_replace_pad_manager(p_actor uuid,p_project uuid,p_version bigint,
 p_expected_assignment uuid,p_target uuid,p_reason text) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_old public.project_management_assignments%ROWTYPE;
 v_old_grant public.security_user_roles%ROWTYPE; v_section uuid; v_previous_user uuid;
 v_lock_user uuid; v_role uuid; v_replacement uuid; v_grant uuid; v_now timestamptz;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_version IS NULL OR p_version<0 OR p_expected_assignment IS NULL OR p_target IS NULL
  OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid PAD replacement request';
 END IF;
 -- The shared security lock serializes section-wide changes, even across different Projects.
 SELECT s.section_id,m.user_id INTO v_section,v_previous_user FROM public.projects p
 JOIN public.project_organizational_sections s ON s.organization_id=p.organization_id
  AND s.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
 LEFT JOIN public.project_management_assignments m ON m.section_id=s.section_id
  AND m.assignment_type='PERMANENT' AND m.ended_at IS NULL
 WHERE p.project_id=p_project;
 FOR v_lock_user IN SELECT DISTINCT x.user_id FROM unnest(ARRAY[p_actor,p_target,v_previous_user]) AS x(user_id)
  WHERE x.user_id IS NOT NULL ORDER BY x.user_id LOOP
  PERFORM pg_advisory_xact_lock(hashtextextended(v_lock_user::text,82302026));
 END LOOP;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED' AND lifecycle_status_code='PLANNED'))
  FOR UPDATE;
 IF d.project_id IS NULL OR NOT public.epms_project_role_allowed(p_actor,d.organization_id,
  'ORG_ADMIN','PAD_MANAGER_APPOINT') THEN
  PERFORM public.epms_project_record_denial(p_actor,'REPLACE_PAD'); RETURN NULL;
 END IF;
 IF p_version<>d.version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 SELECT * INTO v_old FROM public.project_management_assignments WHERE section_id=v_section
  AND organization_id=d.organization_id AND assignment_type='PERMANENT' AND ended_at IS NULL FOR UPDATE;
 IF v_old.assignment_id IS DISTINCT FROM p_expected_assignment THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale PAD appointment';
 END IF;
 IF v_old.user_id IS DISTINCT FROM v_previous_user OR v_old.appointed_at>clock_timestamp()
  OR EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.section_id=v_section
   AND m.ended_at IS NULL AND m.assignment_type<>'PERMANENT') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Current PAD appointment is not replaceable';
 END IF;
 IF p_actor=p_target OR v_old.user_id=p_target OR NOT EXISTS (
  SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  WHERE u.user_id=p_target AND u.organization_id=d.organization_id AND u.is_active AND NOT u.is_archived
   AND a.code='HUMAN')
  OR EXISTS (SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=p_target
   AND m.operational_function_code IN ('PROJECT_MANAGEMENT','PROJECT_ASSURANCE_DELIVERY') AND m.ended_at IS NULL)
  OR EXISTS (SELECT 1 FROM public.security_user_roles ur JOIN public.security_roles r USING(role_id)
   WHERE ur.user_id=p_target AND ur.revoked_at IS NULL
    AND r.code IN ('PROJECT_MANAGER','AUDITOR','PROJECT_ASSURANCE_DELIVERY_MANAGER')) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Ineligible replacement PAD Manager';
 END IF;
 SELECT role_id INTO STRICT v_role FROM public.security_roles
  WHERE code='PROJECT_ASSURANCE_DELIVERY_MANAGER' AND is_active;
 -- Refuse unprovenanced or mismatched grants. Previously revoked grants are not revoked twice.
 SELECT ur.* INTO v_old_grant FROM public.project_pad_role_grant_provenance g
 JOIN public.security_user_roles ur ON ur.assignment_id=g.role_assignment_id
 WHERE g.management_assignment_id=v_old.assignment_id AND ur.user_id=v_old.user_id
  AND ur.role_id=v_role AND ur.granted_by_user_id=v_old.appointed_by_user_id FOR UPDATE OF ur;
 IF v_old_grant.assignment_id IS NULL OR EXISTS (
  SELECT 1 FROM public.security_user_roles ur WHERE ur.user_id=v_old.user_id AND ur.role_id=v_role
   AND ur.revoked_at IS NULL AND ur.assignment_id<>v_old_grant.assignment_id) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='PAD role provenance conflict';
 END IF;
 v_now:=clock_timestamp();
 UPDATE public.project_management_assignments SET ended_at=v_now,ended_by_user_id=p_actor,end_reason=btrim(p_reason)
  WHERE assignment_id=v_old.assignment_id;
 IF v_old_grant.revoked_at IS NULL THEN
  UPDATE public.security_user_roles SET revoked_at=greatest(v_now,v_old_grant.valid_from),revoked_by_user_id=p_actor
   WHERE assignment_id=v_old_grant.assignment_id AND revoked_at IS NULL;
  INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
   VALUES(v_old_grant.assignment_id,v_old.user_id,p_actor,'REVOKE',btrim(p_reason));
 END IF;
 INSERT INTO public.project_management_assignments(organization_id,section_id,operational_function_code,
  user_id,assignment_type,appointed_by_user_id,appointed_at)
 VALUES(d.organization_id,v_section,'PROJECT_ASSURANCE_DELIVERY',p_target,'PERMANENT',p_actor,v_now)
 RETURNING assignment_id INTO v_replacement;
 v_grant:=uuidv7();
 INSERT INTO public.project_pad_role_grant_provenance VALUES(v_grant,v_replacement);
 INSERT INTO public.security_user_roles(assignment_id,user_id,role_id,granted_by_user_id,valid_from)
  VALUES(v_grant,p_target,v_role,p_actor,v_now);
 INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
  VALUES(v_grant,p_target,p_actor,'GRANT',btrim(p_reason));
 -- All six PAD permissions must still be available after role and appointment reconciliation.
 IF EXISTS (SELECT 1 FROM unnest(ARRAY['PROJECT_PAD_TEAM_ALLOCATE','PROJECT_PAD_OVERSIGHT_READ',
  'PROJECT_PAD_REVIEW_COORDINATE','PROJECT_PAD_RETURN_COORDINATE','PROJECT_PAD_DELIVERY_COORDINATE',
  'PROJECT_PAD_CLOSEOUT_VERIFY']) AS permission(code)
  WHERE NOT public.epms_project_pad_has_authority(p_target,v_section,permission.code)) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Replacement PAD authority unavailable';
 END IF;
 UPDATE public.projects SET version=version+1,updated_by_user_id=p_actor,updated_at=v_now
  WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
  VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 INSERT INTO public.project_pad_manager_replacement_history(organization_id,section_id,context_project_id,
  actor_user_id,previous_assignment_id,replacement_assignment_id,previous_role_assignment_id,
  replacement_role_assignment_id,reason,project_version,occurred_at)
 VALUES(d.organization_id,v_section,p_project,p_actor,v_old.assignment_id,v_replacement,v_old_grant.assignment_id,
  v_grant,btrim(p_reason),d.version,v_now);
 RETURN d.version;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_replace_pad_manager(uuid,uuid,bigint,uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_replace_pad_manager(uuid,uuid,bigint,uuid,uuid,text) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_replace_pad_manager(uuid,uuid,bigint,uuid,uuid,text) TO epms_rbac_runtime;
