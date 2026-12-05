-- B4 acceptance definition foundation. Agreement and verification remain closed until scoped authority exists.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_acceptance_criteria (
 criterion_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,
 project_id uuid NOT NULL,
 title text NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
 measurement text NOT NULL CHECK (length(btrim(measurement)) BETWEEN 1 AND 10000),
 evidence_requirement text NOT NULL CHECK (length(btrim(evidence_requirement)) BETWEEN 1 AND 10000),
 revision bigint NOT NULL DEFAULT 1 CHECK (revision>0),
 FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id)
);
CREATE INDEX project_acceptance_criteria_project_idx ON public.project_acceptance_criteria(project_id);
CREATE TABLE public.project_acceptance_criteria_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,
 project_id uuid NOT NULL,
 actor_user_id uuid NOT NULL,
 project_version bigint NOT NULL,
 snapshot jsonb NOT NULL,
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(project_id,project_version),
 FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY (organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE TRIGGER trg_project_acceptance_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_acceptance_criteria_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_acceptance_criteria,public.project_acceptance_criteria_history
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT,UPDATE ON public.project_acceptance_criteria TO epms_rbac_function_owner;
GRANT INSERT ON public.project_acceptance_criteria_history TO epms_rbac_function_owner;
ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE','CRITERIA_READ','CRITERIA_SAVE'));
CREATE FUNCTION public.epms_project_criteria(p_actor uuid,p_operation text,p_project uuid,p_version bigint,
 p_criterion uuid,p_title text,p_measurement text,p_evidence text)
RETURNS TABLE(project_id uuid,version bigint,items text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_row public.projects%ROWTYPE; v_permission text; v_items jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('READ','SAVE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid criteria operation';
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
  PERFORM public.epms_project_record_denial(p_actor,'CRITERIA_'||p_operation); RETURN NEXT; RETURN;
 END IF;
 IF p_operation='SAVE' THEN
  IF p_version IS NULL OR p_version<>v_row.version THEN
   RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale criteria version';
  END IF;
  IF p_title IS NULL OR length(btrim(p_title)) NOT BETWEEN 1 AND 200
   OR p_measurement IS NULL OR length(btrim(p_measurement)) NOT BETWEEN 1 AND 10000
   OR p_evidence IS NULL OR length(btrim(p_evidence)) NOT BETWEEN 1 AND 10000 THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance criterion';
  END IF;
  IF p_criterion IS NULL THEN
   INSERT INTO public.project_acceptance_criteria(organization_id,project_id,title,measurement,evidence_requirement)
   VALUES(v_row.organization_id,p_project,btrim(p_title),btrim(p_measurement),btrim(p_evidence));
  ELSE
   UPDATE public.project_acceptance_criteria s SET title=btrim(p_title),measurement=btrim(p_measurement),
    evidence_requirement=btrim(p_evidence),revision=s.revision+1
   WHERE s.criterion_id=p_criterion AND s.project_id=p_project;
   IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance criterion'; END IF;
  END IF;
  UPDATE public.projects d SET version=d.version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
   WHERE d.project_id=p_project RETURNING d.* INTO v_row;
  INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,'SAVE',v_row.version,to_jsonb(v_row));
 END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('criterionId',s.criterion_id,'title',s.title,
 'measurement',s.measurement,'evidenceRequirement',s.evidence_requirement,'revision',s.revision,
 'agreementStatus','PENDING','verificationStatus','PENDING') ORDER BY s.criterion_id),'[]'::jsonb) INTO v_items
 FROM public.project_acceptance_criteria s WHERE s.project_id=p_project;
 IF p_operation='SAVE' THEN
  INSERT INTO public.project_acceptance_criteria_history(organization_id,project_id,actor_user_id,project_version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,v_row.version,v_items);
 END IF;
 RETURN QUERY SELECT p_project,v_row.version,jsonb_build_object('projectId',p_project,'version',v_row.version,
 'items',v_items)::text;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_criteria(uuid,text,uuid,bigint,uuid,text,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_criteria(uuid,text,uuid,bigint,uuid,text,text,text)
 OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_criteria(uuid,text,uuid,bigint,uuid,text,text,text)
 TO epms_rbac_runtime;
