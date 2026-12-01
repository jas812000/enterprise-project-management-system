-- V68: criterion-revision agreement and Delivery verification during Pending Setup.
-- No lifecycle transition, global permission expansion, or externally attributed acceptance.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_acceptance_recipient_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,
 project_id uuid NOT NULL,
 project_version bigint NOT NULL CHECK (project_version>0),
 recipient_user_id uuid NOT NULL,
 actor_user_id uuid NOT NULL,
 reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(project_id,project_version),
 UNIQUE(organization_id,project_id,project_version),
 FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY (organization_id,recipient_user_id) REFERENCES public.users(organization_id,user_id),
 FOREIGN KEY (organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
ALTER TABLE public.project_acceptance_criteria ADD CONSTRAINT uq_project_criterion_scope
 UNIQUE(organization_id,project_id,criterion_id);
CREATE TABLE public.project_acceptance_decision_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL,
 project_id uuid NOT NULL,
 project_version bigint NOT NULL CHECK (project_version>0),
 criterion_id uuid NOT NULL,
 criterion_revision bigint NOT NULL CHECK (criterion_revision>0),
 designation_version bigint NOT NULL CHECK (designation_version>0),
 decision_type text NOT NULL CHECK (decision_type IN ('AGREEMENT','VERIFICATION')),
 decision_status text NOT NULL,
 actor_user_id uuid NOT NULL,
 reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(project_id,project_version),
 CHECK (project_version>designation_version),
 CHECK ((decision_type='AGREEMENT' AND decision_status IN ('AGREED','REJECTED'))
     OR (decision_type='VERIFICATION' AND decision_status IN ('VERIFIED','REJECTED'))),
 FOREIGN KEY (organization_id,project_id,criterion_id)
  REFERENCES public.project_acceptance_criteria(organization_id,project_id,criterion_id),
 FOREIGN KEY (organization_id,project_id,designation_version)
  REFERENCES public.project_acceptance_recipient_history(organization_id,project_id,project_version),
 FOREIGN KEY (organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE INDEX project_acceptance_decision_lookup_idx ON public.project_acceptance_decision_history
 (project_id,criterion_id,criterion_revision,designation_version,decision_type,project_version DESC);
CREATE TRIGGER trg_project_acceptance_recipient_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_acceptance_recipient_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_project_acceptance_decision_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_acceptance_decision_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_acceptance_recipient_history,public.project_acceptance_decision_history
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_acceptance_recipient_history,public.project_acceptance_decision_history
 TO epms_rbac_function_owner;
-- Resource-scoped agreement: a designated, eligible HUMAN MEMBER with PROJECT_READ;
-- current Project management or allocated Team membership is incompatible with recipient authority.
CREATE FUNCTION public.epms_project_recipient_eligible(p_actor uuid,p_project uuid)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
  AND public.epms_project_role_allowed(p_actor,d.organization_id,'MEMBER','PROJECT_READ')
  AND d.project_manager_user_id IS DISTINCT FROM p_actor
  AND NOT EXISTS (SELECT 1 FROM public.project_management_assignments m
   WHERE m.organization_id=d.organization_id AND m.user_id=p_actor AND m.ended_at IS NULL
   AND (m.project_id=d.project_id OR m.operational_function_code='PROJECT_ASSURANCE_DELIVERY'))
  AND NOT EXISTS (SELECT 1 FROM public.project_team_participations p JOIN public.team_memberships m
   ON m.team_id=p.team_id AND m.left_at IS NULL AND m.user_id=p_actor
   WHERE p.project_id=d.project_id AND p.ended_at IS NULL))
$$;
-- Delivery authority is tied to a current allocated and currently classified eligible Team.
-- The V67 exemption for Development/Delivery membership overlap remains unchanged.
CREATE FUNCTION public.epms_project_delivery_verifier(p_actor uuid,p_project uuid)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.projects d
  JOIN public.project_team_participations p ON p.organization_id=d.organization_id AND p.project_id=d.project_id
  JOIN public.project_team_classifications c ON c.classification_id=p.classification_id
   AND c.organization_id=p.organization_id AND c.team_id=p.team_id
  JOIN public.team_memberships m ON m.team_id=p.team_id AND m.user_id=p_actor AND m.left_at IS NULL
  WHERE d.project_id=p_project AND NOT d.is_archived AND p.ended_at IS NULL
   AND p.team_function_code='DELIVERY' AND c.team_function_code='DELIVERY' AND c.ended_at IS NULL
   AND public.epms_project_team_eligible(p.team_id,d.organization_id)
   AND (public.epms_project_role_allowed(p_actor,d.organization_id,'MEMBER','PROJECT_READ')
    OR public.epms_project_role_allowed(p_actor,d.organization_id,'TEAM_LEAD','PROJECT_READ'))
   AND d.project_manager_user_id IS DISTINCT FROM p_actor
   AND NOT EXISTS (SELECT 1 FROM public.project_management_assignments a
    WHERE a.organization_id=d.organization_id AND a.user_id=p_actor AND a.ended_at IS NULL
    AND (a.project_id=d.project_id OR a.operational_function_code='PROJECT_ASSURANCE_DELIVERY')))
$$;
-- Current state is a projection of immutable revision- and designation-bound decisions.
CREATE FUNCTION public.epms_project_acceptance_snapshot(p_project uuid,p_version bigint)
RETURNS jsonb LANGUAGE sql SET search_path=pg_catalog AS $$
 WITH recipient AS (
  SELECT r.recipient_user_id,r.project_version,
   public.epms_project_recipient_eligible(r.recipient_user_id,p_project) AS eligible
  FROM public.project_acceptance_recipient_history r WHERE r.project_id=p_project
  ORDER BY r.project_version DESC LIMIT 1
 ), criterion_items AS (
  SELECT coalesce(jsonb_agg(jsonb_build_object('criterionId',s.criterion_id,'title',s.title,
   'measurement',s.measurement,'evidenceRequirement',s.evidence_requirement,'revision',s.revision,
   'agreementStatus',coalesce(a.decision_status,'PENDING'),
   'verificationStatus',coalesce(v.decision_status,'PENDING')) ORDER BY s.criterion_id),'[]'::jsonb) AS items
  FROM public.project_acceptance_criteria s LEFT JOIN recipient r ON true
  LEFT JOIN LATERAL (SELECT h.decision_status FROM public.project_acceptance_decision_history h
   WHERE r.eligible AND h.project_id=s.project_id AND h.criterion_id=s.criterion_id
    AND h.criterion_revision=s.revision AND h.designation_version=r.project_version
    AND h.decision_type='AGREEMENT' ORDER BY h.project_version DESC LIMIT 1) a ON true
  LEFT JOIN LATERAL (SELECT h.decision_status FROM public.project_acceptance_decision_history h
   WHERE r.eligible AND h.project_id=s.project_id AND h.criterion_id=s.criterion_id
    AND h.criterion_revision=s.revision AND h.designation_version=r.project_version
    AND h.decision_type='VERIFICATION' ORDER BY h.project_version DESC LIMIT 1) v ON true
  WHERE s.project_id=p_project
 )
 SELECT jsonb_build_object('projectId',p_project,'version',p_version,'items',i.items,
  'recipientUserId',r.recipient_user_id,'recipientDesignationVersion',r.project_version,
  'recipientEligible',coalesce(r.eligible,false))
 FROM criterion_items i LEFT JOIN recipient r ON true
$$;
REVOKE ALL ON FUNCTION public.epms_project_recipient_eligible(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_recipient_eligible(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_delivery_verifier(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_delivery_verifier(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_acceptance_snapshot(uuid,bigint)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_acceptance_snapshot(uuid,bigint) OWNER TO epms_rbac_function_owner;
ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE','CRITERIA_READ','CRITERIA_SAVE','APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM',
 'RECIPIENT_DESIGNATE','CRITERIA_AGREEMENT','CRITERIA_VERIFICATION'));
CREATE FUNCTION public.epms_project_acceptance_decision(p_actor uuid,p_operation text,p_project uuid,
 p_version bigint,p_target uuid,p_revision bigint,p_approved boolean,p_reason text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; r public.project_acceptance_recipient_history%ROWTYPE;
 c public.project_acceptance_criteria%ROWTYPE; v_allowed boolean; v_operation text;
 v_lock_user uuid; v_status text; v_snapshot jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('DESIGNATE','AGREEMENT','VERIFICATION')
  OR p_target IS NULL OR p_version IS NULL OR p_version<0
  OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
  OR (p_operation='DESIGNATE' AND (p_revision IS NOT NULL OR p_approved IS NOT NULL))
  OR (p_operation<>'DESIGNATE' AND (p_revision IS NULL OR p_revision<1 OR p_approved IS NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance decision request';
 END IF;
 FOR v_lock_user IN SELECT DISTINCT x.user_id FROM unnest(ARRAY[p_actor,
  CASE WHEN p_operation='DESIGNATE' THEN p_target ELSE NULL END]) AS x(user_id)
  WHERE x.user_id IS NOT NULL ORDER BY x.user_id LOOP
  PERFORM pg_advisory_xact_lock(hashtextextended(v_lock_user::text,82302026));
 END LOOP;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND setup_status_code='PENDING_SETUP'
  AND NOT is_archived FOR UPDATE;
 SELECT * INTO r FROM public.project_acceptance_recipient_history h WHERE h.project_id=p_project
  ORDER BY h.project_version DESC LIMIT 1;
 v_operation:=CASE WHEN p_operation='DESIGNATE' THEN 'RECIPIENT_DESIGNATE' ELSE 'CRITERIA_'||p_operation END;
 v_allowed:=CASE p_operation
  WHEN 'DESIGNATE' THEN public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE')
  WHEN 'AGREEMENT' THEN r.recipient_user_id=p_actor AND public.epms_project_recipient_eligible(p_actor,p_project)
  WHEN 'VERIFICATION' THEN r.recipient_user_id IS NOT NULL AND r.recipient_user_id IS DISTINCT FROM p_actor
   AND public.epms_project_recipient_eligible(r.recipient_user_id,p_project)
   AND public.epms_project_delivery_verifier(p_actor,p_project) END;
 IF d.project_id IS NULL OR NOT coalesce(v_allowed,false) THEN
  PERFORM public.epms_project_record_denial(p_actor,v_operation); RETURN NULL;
 END IF;
 IF p_version<>d.version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 IF p_operation='DESIGNATE' THEN
  IF NOT public.epms_project_recipient_eligible(p_target,p_project) OR r.recipient_user_id=p_target THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Ineligible or unchanged acceptance recipient';
  END IF;
 ELSE
  SELECT * INTO c FROM public.project_acceptance_criteria s WHERE s.project_id=p_project AND s.criterion_id=p_target;
  IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance criterion'; END IF;
  IF c.revision<>p_revision THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale criterion revision'; END IF;
  v_status:=CASE WHEN NOT p_approved THEN 'REJECTED' WHEN p_operation='AGREEMENT' THEN 'AGREED' ELSE 'VERIFIED' END;
 END IF;
 UPDATE public.projects x SET version=x.version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
  WHERE x.project_id=p_project RETURNING x.* INTO d;
 IF p_operation='DESIGNATE' THEN
  INSERT INTO public.project_acceptance_recipient_history(organization_id,project_id,project_version,
   recipient_user_id,actor_user_id,reason) VALUES(d.organization_id,p_project,d.version,p_target,p_actor,btrim(p_reason));
 ELSE
  INSERT INTO public.project_acceptance_decision_history(organization_id,project_id,project_version,
   criterion_id,criterion_revision,designation_version,decision_type,decision_status,actor_user_id,reason)
  VALUES(d.organization_id,p_project,d.version,p_target,c.revision,r.project_version,p_operation,v_status,p_actor,btrim(p_reason));
 END IF;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
  VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 v_snapshot:=public.epms_project_acceptance_snapshot(p_project,d.version);
 INSERT INTO public.project_acceptance_criteria_history(organization_id,project_id,actor_user_id,project_version,snapshot)
  VALUES(d.organization_id,p_project,p_actor,d.version,v_snapshot->'items');
 RETURN v_snapshot::text;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_acceptance_decision(uuid,text,uuid,bigint,uuid,bigint,boolean,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_acceptance_decision(uuid,text,uuid,bigint,uuid,bigint,boolean,text) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_acceptance_decision(uuid,text,uuid,bigint,uuid,bigint,boolean,text) TO epms_rbac_runtime;

CREATE OR REPLACE FUNCTION public.epms_project_criteria(p_actor uuid,p_operation text,p_project uuid,p_version bigint,
 p_criterion uuid,p_title text,p_measurement text,p_evidence text)
RETURNS TABLE(project_id uuid,version bigint,items text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_row public.projects%ROWTYPE; v_permission text; v_snapshot jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('READ','SAVE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid criteria operation';
 END IF;
 v_permission:=CASE WHEN p_operation='READ' THEN 'PROJECT_READ' ELSE 'PROJECT_UPDATE' END;
 SELECT d.* INTO v_row FROM public.projects d
 WHERE d.project_id=p_project AND d.setup_status_code='PENDING_SETUP' AND NOT d.is_archived
 AND ((d.created_by_user_id=p_actor AND d.project_manager_user_id IS NULL
       AND public.epms_project_role_allowed(p_actor,d.organization_id,'PROJECT_MANAGER',v_permission))
    OR public.epms_project_effective_pm(p_actor,d.project_id,v_permission)
    OR (p_operation='READ' AND (public.epms_project_delivery_verifier(p_actor,d.project_id)
     OR (public.epms_project_recipient_eligible(p_actor,d.project_id) AND p_actor=(
      SELECT r.recipient_user_id FROM public.project_acceptance_recipient_history r WHERE r.project_id=d.project_id
      ORDER BY r.project_version DESC LIMIT 1))))) FOR UPDATE OF d;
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
    evidence_requirement=btrim(p_evidence),revision=s.revision+CASE WHEN ROW(s.title,s.measurement,s.evidence_requirement)
    IS DISTINCT FROM ROW(btrim(p_title),btrim(p_measurement),btrim(p_evidence)) THEN 1 ELSE 0 END
   WHERE s.criterion_id=p_criterion AND s.project_id=p_project;
   IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance criterion'; END IF;
  END IF;
  UPDATE public.projects d SET version=d.version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
   WHERE d.project_id=p_project RETURNING d.* INTO v_row;
  INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,'SAVE',v_row.version,to_jsonb(v_row));
 END IF;
 v_snapshot:=public.epms_project_acceptance_snapshot(p_project,v_row.version);
 IF p_operation='SAVE' THEN
  INSERT INTO public.project_acceptance_criteria_history(organization_id,project_id,actor_user_id,project_version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,v_row.version,v_snapshot->'items');
 END IF;
 RETURN QUERY SELECT p_project,v_row.version,v_snapshot::text;
END $$;
