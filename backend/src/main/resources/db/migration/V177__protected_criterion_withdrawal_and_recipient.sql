-- Withdraw draft criteria without deleting prior decisions or evidence.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.project_acceptance_criteria
 ADD COLUMN withdrawn_at timestamptz,
 ADD COLUMN withdrawn_by_user_id uuid,
 ADD COLUMN withdrawal_reason text,
 ADD CONSTRAINT project_criterion_withdrawal_consistent CHECK (
  (withdrawn_at IS NULL AND withdrawn_by_user_id IS NULL AND withdrawal_reason IS NULL)
  OR (withdrawn_at IS NOT NULL AND withdrawn_by_user_id IS NOT NULL AND withdrawal_reason IS NOT NULL
   AND length(btrim(withdrawal_reason)) BETWEEN 1 AND 500)),
 ADD FOREIGN KEY (organization_id,withdrawn_by_user_id) REFERENCES public.users(organization_id,user_id);


CREATE OR REPLACE FUNCTION public.epms_project_criteria(p_actor uuid,p_operation text,p_project uuid,p_version bigint,
 p_criterion uuid,p_title text,p_measurement text,p_evidence text)
RETURNS TABLE(project_id uuid,version bigint,items text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_row public.projects%ROWTYPE; v_permission text; v_snapshot jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_operation IS NULL OR p_operation NOT IN ('READ','SAVE','REMOVE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid criteria operation';
 END IF;
 v_permission:=CASE WHEN p_operation='READ' THEN 'PROJECT_READ' ELSE 'PROJECT_UPDATE' END;
 SELECT d.* INTO v_row FROM public.projects d
 WHERE d.project_id=p_project AND NOT d.is_archived AND (d.setup_status_code='PENDING_SETUP'
  OR (p_operation='READ' AND d.setup_status_code='FINALIZED'
   AND (d.lifecycle_status_code IN ('IN_REVIEW','DELIVERED','COMPLETED') OR
    (d.lifecycle_status_code='ON_HOLD' AND d.resume_status_code IN ('IN_REVIEW','DELIVERED')))))
 AND ((d.setup_status_code='PENDING_SETUP' AND d.created_by_user_id=p_actor AND d.project_manager_user_id IS NULL
   AND NOT EXISTS (SELECT 1 FROM public.project_management_assignments prior
    WHERE prior.project_id=d.project_id AND prior.assignment_type IN ('PERMANENT','ACTING'))
       AND public.epms_project_role_allowed(p_actor,d.organization_id,'PROJECT_MANAGER',v_permission))
    OR public.epms_project_effective_pm(p_actor,d.project_id,v_permission)
    OR (p_operation='READ' AND (public.epms_project_delivery_verifier(p_actor,d.project_id)
     OR (public.epms_project_recipient_eligible(p_actor,d.project_id) AND p_actor=(
      SELECT r.recipient_user_id FROM public.project_acceptance_recipient_history r WHERE r.project_id=d.project_id
      ORDER BY r.project_version DESC LIMIT 1))))) FOR UPDATE OF d;
 IF NOT FOUND THEN
  PERFORM public.epms_project_record_denial(p_actor,'CRITERIA_'||CASE WHEN p_operation='REMOVE' THEN 'SAVE' ELSE p_operation END); RETURN NEXT; RETURN;
 END IF;
 IF p_operation IN ('SAVE','REMOVE') THEN
  IF p_version IS NULL OR p_version<>v_row.version THEN
   RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale criteria version';
  END IF;
  IF p_operation='REMOVE' THEN
   IF p_criterion IS NULL OR p_title IS NULL OR length(btrim(p_title)) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid criterion withdrawal';
   END IF;
   UPDATE public.project_acceptance_criteria s SET withdrawn_at=clock_timestamp(),withdrawn_by_user_id=p_actor,
    withdrawal_reason=btrim(p_title) WHERE s.criterion_id=p_criterion AND s.project_id=p_project AND s.withdrawn_at IS NULL;
   IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance criterion'; END IF;
  ELSE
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
   WHERE s.criterion_id=p_criterion AND s.project_id=p_project AND s.withdrawn_at IS NULL;
   IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance criterion'; END IF;
  END IF;
  END IF;
  UPDATE public.projects d SET version=d.version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
   WHERE d.project_id=p_project RETURNING d.* INTO v_row;
  INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,'SAVE',v_row.version,to_jsonb(v_row));
 END IF;
 v_snapshot:=public.epms_project_acceptance_snapshot(p_project,v_row.version);
 IF p_operation IN ('SAVE','REMOVE') THEN
  INSERT INTO public.project_acceptance_criteria_history(organization_id,project_id,actor_user_id,project_version,snapshot)
   VALUES(v_row.organization_id,p_project,p_actor,v_row.version,v_snapshot->'items');
 END IF;
 RETURN QUERY SELECT p_project,v_row.version,v_snapshot::text;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_acceptance_snapshot(p_project uuid,p_version bigint)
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
  LEFT JOIN LATERAL (SELECT CASE WHEN public.epms_project_acceptance_decision_current(h.event_id)
    THEN h.decision_status ELSE NULL END AS decision_status FROM public.project_acceptance_decision_history h
   WHERE r.eligible AND h.project_id=s.project_id AND h.criterion_id=s.criterion_id
    AND h.criterion_revision=s.revision AND h.designation_version=r.project_version
    AND h.decision_type='AGREEMENT' ORDER BY h.project_version DESC LIMIT 1) a ON true
  LEFT JOIN LATERAL (SELECT CASE WHEN public.epms_project_acceptance_decision_current(h.event_id)
    THEN h.decision_status ELSE NULL END AS decision_status FROM public.project_acceptance_decision_history h
   WHERE r.eligible AND h.project_id=s.project_id AND h.criterion_id=s.criterion_id
    AND h.criterion_revision=s.revision AND h.designation_version=r.project_version
    AND h.decision_type='VERIFICATION' ORDER BY h.project_version DESC LIMIT 1) v ON true
  WHERE s.project_id=p_project AND s.withdrawn_at IS NULL
 )
 SELECT jsonb_build_object('projectId',p_project,'version',p_version,'items',i.items,
  'recipientUserId',r.recipient_user_id,'recipientDesignationVersion',r.project_version,
  'recipientEligible',coalesce(r.eligible,false))
 FROM criterion_items i LEFT JOIN recipient r ON true
$$;

CREATE OR REPLACE FUNCTION public.epms_project_acceptance_decision(p_actor uuid,p_operation text,p_project uuid,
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
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived AND (setup_status_code='PENDING_SETUP'
  OR (setup_status_code='FINALIZED' AND p_operation IN ('DESIGNATE','AGREEMENT')
   AND (lifecycle_status_code='IN_REVIEW' OR (lifecycle_status_code='ON_HOLD' AND resume_status_code='IN_REVIEW'))
   AND public.epms_project_delivery_approval(p_project) IS NOT NULL)) FOR UPDATE;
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
  SELECT * INTO c FROM public.project_acceptance_criteria s WHERE s.project_id=p_project AND s.criterion_id=p_target AND s.withdrawn_at IS NULL;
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

CREATE OR REPLACE FUNCTION public.epms_project_readiness_snapshot(p_project uuid)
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
  WHERE s.project_id=p_project AND s.withdrawn_at IS NULL AND v.actor_user_id IS NOT NULL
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

CREATE OR REPLACE FUNCTION public.epms_project_record_external_evidence(p_actor uuid,p_project uuid,p_version bigint,
 p_criterion uuid,p_revision bigint,p_recipient text,p_reference text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; c public.project_acceptance_criteria%ROWTYPE; v_id uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 IF p_version IS NULL OR p_version<0 OR p_criterion IS NULL OR p_revision IS NULL OR p_revision<1
 OR p_recipient IS NULL OR length(btrim(p_recipient)) NOT BETWEEN 1 AND 200
 OR p_reference IS NULL OR length(btrim(p_reference)) NOT BETWEEN 1 AND 500 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid external evidence request';
 END IF;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
 AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED'
 AND lifecycle_status_code IN ('PLANNED','IN_PROGRESS'))) FOR UPDATE;
 IF d.project_id IS NULL OR NOT public.epms_project_delivery_verifier(p_actor,p_project) THEN
  PERFORM public.epms_project_record_denial(p_actor,'EXTERNAL_EVIDENCE_RECORD'); RETURN NULL;
 END IF;
 IF d.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 SELECT * INTO c FROM public.project_acceptance_criteria WHERE project_id=p_project AND criterion_id=p_criterion AND withdrawn_at IS NULL;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance criterion'; END IF;
 IF c.revision<>p_revision THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale criterion revision'; END IF;
 UPDATE public.projects SET version=version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
 WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_external_acceptance_evidence(organization_id,project_id,criterion_id,criterion_revision,
 project_version,recorder_user_id,external_recipient,evidence_reference)
 VALUES(d.organization_id,p_project,p_criterion,p_revision,d.version,p_actor,btrim(p_recipient),btrim(p_reference))
 RETURNING evidence_id INTO v_id;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
 VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 RETURN jsonb_build_object('evidenceId',v_id,'projectId',p_project,'version',d.version)::text;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_delivery(p_actor uuid,p_project uuid,p_operation text,p_version bigint,
 p_participation uuid,p_criterion uuid,p_revision bigint,p_reference uuid,p_reason text,p_evidence text,
 p_external text,p_attendance text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; a public.project_delivery_history%ROWTYPE;
 ref public.project_delivery_history%ROWTYPE; recent public.project_delivery_history%ROWTYPE;
 r public.project_acceptance_recipient_history%ROWTYPE; c public.project_acceptance_criteria%ROWTYPE;
 v_pm boolean; v_pad boolean; v_closeout boolean; v_member boolean; v_recipient boolean;
 v_allowed boolean; v_stage text; v_approval bigint; v_assignment bigint; v_participation uuid;
 v_external_id uuid; v_event uuid; v_attendees uuid[]; v_version bigint; v_items jsonb;
BEGIN
 IF p_actor IS NULL OR p_project IS NULL OR p_operation IS NULL OR p_operation NOT IN ('READ','ASSIGN','TRAIN','TRAIN_ACK',
  'HANDOVER','HANDOVER_ACK','VERIFY_CRITERION','ACCEPT_CRITERION','REJECT_CRITERION','RECORD_EXTERNAL','APPROVE_EXTERNAL',
  'REJECT_EXTERNAL','DELIVER','AAR_RECORD','AAR_VERIFY','COMPLETE') OR
  (p_operation='READ' AND (p_version IS NOT NULL OR p_reason IS NOT NULL)) OR
  (p_operation<>'READ' AND (p_version IS NULL OR p_version<0 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500)) OR
  ((p_operation='ASSIGN')<>(p_participation IS NOT NULL)) OR
  ((p_operation IN ('VERIFY_CRITERION','ACCEPT_CRITERION','REJECT_CRITERION','RECORD_EXTERNAL','APPROVE_EXTERNAL','REJECT_EXTERNAL'))
   <> (p_criterion IS NOT NULL AND p_revision IS NOT NULL)) OR
  (p_revision IS NOT NULL AND p_revision<1) OR
  ((p_criterion IS NULL)<>(p_revision IS NULL)) OR
  ((p_operation IN ('TRAIN_ACK','HANDOVER_ACK','ACCEPT_CRITERION','REJECT_CRITERION','RECORD_EXTERNAL','APPROVE_EXTERNAL','REJECT_EXTERNAL','AAR_VERIFY'))<>(p_reference IS NOT NULL)) OR
  ((p_operation IN ('TRAIN','HANDOVER','VERIFY_CRITERION','RECORD_EXTERNAL','AAR_RECORD'))<>(p_evidence IS NOT NULL)) OR
  (p_evidence IS NOT NULL AND length(btrim(p_evidence)) NOT BETWEEN 1 AND 500) OR
  ((p_operation='RECORD_EXTERNAL')<>(p_external IS NOT NULL)) OR
  (p_external IS NOT NULL AND length(btrim(p_external)) NOT BETWEEN 1 AND 200) OR
  ((p_operation='AAR_RECORD')<>(p_attendance IS NOT NULL)) OR
  (p_attendance IS NOT NULL AND length(p_attendance)>3700) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid delivery command'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived AND setup_status_code='FINALIZED' FOR UPDATE;
 SELECT * INTO r FROM public.project_acceptance_recipient_history WHERE project_id=p_project ORDER BY project_version DESC LIMIT 1;
 SELECT * INTO a FROM public.epms_project_delivery_assignment(p_project);
 v_stage:=CASE WHEN d.lifecycle_status_code='ON_HOLD' THEN d.resume_status_code ELSE d.lifecycle_status_code END;
 IF v_stage IN ('DELIVERED','COMPLETED') THEN
  SELECT * INTO a FROM public.project_delivery_history WHERE project_id=p_project AND operation_code='DELIVER';
 END IF;
 v_pm:=public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE');
 v_pad:=public.epms_project_delivery_pad(p_actor,p_project,false);
 v_closeout:=public.epms_project_delivery_pad(p_actor,p_project,true);
 v_member:=public.epms_project_delivery_member(p_actor,p_project,a.participation_id);
 v_recipient:=p_actor=r.recipient_user_id AND public.epms_project_recipient_eligible(p_actor,p_project);
 v_allowed:=CASE p_operation WHEN 'READ' THEN v_pm OR v_pad OR v_closeout OR v_member OR v_recipient
 WHEN 'ASSIGN' THEN v_pad WHEN 'TRAIN' THEN v_member WHEN 'TRAIN_ACK' THEN v_recipient
 WHEN 'HANDOVER' THEN public.epms_project_delivery_lead(p_actor,p_project,a.participation_id)
 WHEN 'HANDOVER_ACK' THEN v_recipient WHEN 'VERIFY_CRITERION' THEN v_member
 WHEN 'ACCEPT_CRITERION' THEN v_recipient WHEN 'REJECT_CRITERION' THEN v_recipient
 WHEN 'RECORD_EXTERNAL' THEN v_member WHEN 'APPROVE_EXTERNAL' THEN v_member WHEN 'REJECT_EXTERNAL' THEN v_member
 WHEN 'DELIVER' THEN v_pad WHEN 'AAR_RECORD' THEN v_pm WHEN 'AAR_VERIFY' THEN v_closeout WHEN 'COMPLETE' THEN v_pm END;
 IF d.project_id IS NULL OR NOT coalesce(v_allowed,false) THEN
  PERFORM public.epms_project_record_denial(p_actor,'DELIVERY_'||p_operation); RETURN NULL; END IF;
 IF p_operation='READ' THEN
  SELECT coalesce(jsonb_agg(CASE WHEN v_member OR v_pm OR v_pad OR v_closeout THEN
   CASE WHEN h.external_evidence_id IS NOT NULL AND NOT v_member THEN to_jsonb(h)-ARRAY['external_evidence_id','evidence','reason'] ELSE to_jsonb(h) END
   ELSE CASE WHEN h.external_evidence_id IS NOT NULL THEN to_jsonb(h)-ARRAY['external_evidence_id','evidence','reason','attendees'] ELSE to_jsonb(h)-ARRAY['attendees'] END END ORDER BY h.project_version),'[]'::jsonb) INTO v_items
  FROM public.project_delivery_history h WHERE h.project_id=p_project
   AND (v_pm OR v_pad OR v_closeout OR v_member OR h.operation_code NOT IN ('AAR_RECORD','AAR_VERIFY','COMPLETE'))
   AND (v_pm OR v_pad OR v_closeout OR h.assignment_version=a.assignment_version OR h.operation_code='ASSIGN');
  -- External names and evidence details are available only through the existing confidential evidence API.
  RETURN jsonb_build_object('projectId',p_project,'version',d.version,'lifecycleStatus',d.lifecycle_status_code,
   'criteria',public.epms_project_acceptance_snapshot(p_project,d.version),'events',v_items)::text;
 END IF;
 IF d.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 v_approval:=public.epms_project_delivery_approval(p_project); v_assignment:=a.assignment_version; v_participation:=a.participation_id;
 IF p_operation IN ('AAR_RECORD','AAR_VERIFY','COMPLETE') THEN
  IF d.lifecycle_status_code<>'DELIVERED' OR NOT public.epms_project_closeout_ready(p_project)
   OR NOT public.epms_project_manual_blockers_clear(p_project,'DELIVERED') THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Closeout unavailable'; END IF;
  v_approval:=a.approval_version;
 ELSE
  IF v_stage<>'IN_REVIEW' OR v_approval IS NULL OR r.event_id IS NULL
   OR NOT public.epms_project_recipient_eligible(r.recipient_user_id,p_project)
   OR NOT public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE')
   OR NOT public.epms_project_delivery_pad_ready(p_project,false) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Delivery requires approved review and current eligibility'; END IF;
  IF p_operation='ASSIGN' THEN
   IF NOT public.epms_project_delivery_team_ready(p_project,p_participation)
    OR p_participation IS NOT DISTINCT FROM a.participation_id THEN
    RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Delivery assignment unavailable'; END IF;
   v_assignment:=d.version+1; v_participation:=p_participation;
  ELSIF d.lifecycle_status_code<>'IN_REVIEW' OR a.event_id IS NULL
   OR NOT public.epms_project_delivery_team_ready(p_project,a.participation_id)
   OR NOT public.epms_project_manual_blockers_clear(p_project,'IN_REVIEW') THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Operational delivery blocked'; END IF;
 END IF;
 IF p_criterion IS NOT NULL THEN
  SELECT * INTO c FROM public.project_acceptance_criteria WHERE project_id=p_project AND criterion_id=p_criterion AND withdrawn_at IS NULL;
  IF c.criterion_id IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid acceptance criterion'; END IF;
  IF c.revision<>p_revision THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale criterion revision'; END IF;
  IF NOT public.epms_project_delivery_agreed(p_project,c.criterion_id,c.revision,r.project_version) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Current criterion agreement required'; END IF;
 END IF;
 IF p_reference IS NOT NULL THEN
  SELECT * INTO ref FROM public.project_delivery_history WHERE project_id=p_project AND event_id=p_reference
   AND assignment_version=v_assignment;
  IF ref.event_id IS NULL OR ref.criterion_id IS DISTINCT FROM p_criterion OR ref.criterion_revision IS DISTINCT FROM p_revision THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Invalid delivery evidence reference'; END IF;
  IF p_operation IN ('APPROVE_EXTERNAL','REJECT_EXTERNAL') AND ref.actor_user_id=p_actor THEN
   PERFORM public.epms_project_record_denial(p_actor,'DELIVERY_'||p_operation); RETURN NULL; END IF;
  IF ref.operation_code IS DISTINCT FROM (CASE p_operation WHEN 'TRAIN_ACK' THEN 'TRAIN' WHEN 'HANDOVER_ACK' THEN 'HANDOVER'
   WHEN 'AAR_VERIFY' THEN 'AAR_RECORD' WHEN 'APPROVE_EXTERNAL' THEN 'RECORD_EXTERNAL'
   WHEN 'REJECT_EXTERNAL' THEN 'RECORD_EXTERNAL' ELSE 'VERIFY_CRITERION' END) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Incorrect delivery evidence type'; END IF;
  SELECT * INTO recent FROM public.project_delivery_history h WHERE h.project_id=p_project AND h.assignment_version=v_assignment
   AND h.criterion_id IS NOT DISTINCT FROM p_criterion AND h.operation_code=ref.operation_code ORDER BY h.project_version DESC LIMIT 1;
  IF recent.event_id IS DISTINCT FROM ref.event_id THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Superseded delivery evidence'; END IF;
  IF p_operation IN ('TRAIN_ACK','HANDOVER_ACK','AAR_VERIFY','APPROVE_EXTERNAL','REJECT_EXTERNAL') AND EXISTS(
   SELECT 1 FROM public.project_delivery_history WHERE project_id=p_project AND reference_event_id=p_reference
    AND operation_code IN ('TRAIN_ACK','HANDOVER_ACK','AAR_VERIFY','APPROVE_EXTERNAL','REJECT_EXTERNAL')) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Evidence already decided'; END IF;
 END IF;
 IF p_operation='RECORD_EXTERNAL' THEN
  INSERT INTO public.project_external_acceptance_evidence(organization_id,project_id,criterion_id,criterion_revision,
   project_version,recorder_user_id,external_recipient,evidence_reference)
  VALUES(d.organization_id,p_project,p_criterion,p_revision,d.version+1,p_actor,btrim(p_external),btrim(p_evidence))
  RETURNING evidence_id INTO v_external_id;
 ELSIF p_operation IN ('APPROVE_EXTERNAL','REJECT_EXTERNAL') THEN
  IF NOT public.epms_project_delivery_member(ref.actor_user_id,p_project,ref.participation_id)
   OR EXISTS(SELECT 1 FROM public.project_delivery_history h WHERE h.project_id=p_project
     AND h.assignment_version=v_assignment AND h.criterion_id=p_criterion AND h.project_version>ref.project_version
     AND h.operation_code IN ('ACCEPT_CRITERION','REJECT_CRITERION','RECORD_EXTERNAL','APPROVE_EXTERNAL','REJECT_EXTERNAL'))
   OR EXISTS(SELECT 1 FROM public.project_external_evidence_supersession WHERE evidence_id=ref.external_evidence_id)
   OR NOT EXISTS(SELECT 1 FROM public.project_delivery_history h WHERE h.event_id=ref.reference_event_id
    AND h.operation_code='VERIFY_CRITERION' AND h.project_version=(SELECT max(z.project_version) FROM public.project_delivery_history z
     WHERE z.project_id=p_project AND z.assignment_version=v_assignment AND z.criterion_id=p_criterion AND z.operation_code='VERIFY_CRITERION')) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='External evidence no longer current'; END IF;
  v_external_id:=ref.external_evidence_id;
  INSERT INTO public.project_external_evidence_review(evidence_id,reviewer_user_id,approved,reason,project_version)
   VALUES(v_external_id,p_actor,p_operation='APPROVE_EXTERNAL',btrim(p_reason),d.version+1);
 ELSIF p_operation='AAR_RECORD' THEN
  v_attendees:=string_to_array(p_attendance,',')::uuid[];
  IF NOT public.epms_project_aar_attendance(p_project,v_attendees) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Required AAR participation missing'; END IF;
 ELSIF p_operation='AAR_VERIFY' THEN
  IF p_actor=ref.actor_user_id THEN PERFORM public.epms_project_record_denial(p_actor,'DELIVERY_AAR_VERIFY'); RETURN NULL; END IF;
  IF NOT public.epms_project_aar_attendance(p_project,ref.attendees) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='AAR attendance no longer eligible'; END IF;
 ELSIF p_operation='DELIVER' THEN
  IF NOT public.epms_project_delivery_ready(p_project) OR NOT public.epms_project_manual_blockers_clear(p_project,'DELIVERED') THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Recipient acceptance and handover evidence required'; END IF;
 ELSIF p_operation='COMPLETE' THEN
  IF NOT public.epms_project_aar_verified(p_project) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Independently verified AAR required'; END IF;
 END IF;
 INSERT INTO public.project_delivery_history(organization_id,project_id,project_version,actor_user_id,operation_code,
  approval_version,assignment_version,designation_version,participation_id,criterion_id,criterion_revision,
  reference_event_id,external_evidence_id,reason,evidence,attendees)
 VALUES(d.organization_id,p_project,d.version+1,p_actor,p_operation,v_approval,v_assignment,
  CASE WHEN v_stage='DELIVERED' THEN a.designation_version ELSE r.project_version END,v_participation,p_criterion,p_revision,
  p_reference,v_external_id,btrim(p_reason),CASE WHEN p_operation='RECORD_EXTERNAL' THEN NULL ELSE btrim(p_evidence) END,v_attendees)
 RETURNING event_id INTO v_event;
 IF p_operation IN ('DELIVER','COMPLETE') THEN
  v_version:=public.epms_project_write_lifecycle(p_actor,p_project,p_operation,d.version,p_operation,p_reason);
 ELSE
  UPDATE public.projects SET version=version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
  WHERE project_id=p_project RETURNING * INTO d;
  INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
  VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
  v_version:=d.version;
 END IF;
 RETURN jsonb_build_object('projectId',p_project,'version',v_version,'eventId',v_event)::text;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_external_evidence_action(p_actor uuid,p_operation text,p_project uuid,
 p_criterion uuid,p_evidence uuid,p_version bigint,p_revision bigint,p_approved boolean,p_replacement uuid,p_reason text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; e public.project_external_acceptance_evidence%ROWTYPE;
 replacement public.project_external_acceptance_evidence%ROWTYPE; c public.project_acceptance_criteria%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 IF p_operation IS NULL OR p_operation NOT IN ('EXTERNAL_EVIDENCE_REVIEW','EXTERNAL_EVIDENCE_SUPERSEDE')
 OR p_criterion IS NULL OR p_evidence IS NULL OR p_version IS NULL OR p_version<0
 OR p_revision IS NULL OR p_revision<1 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
 OR (p_operation='EXTERNAL_EVIDENCE_REVIEW' AND (p_approved IS NULL OR p_replacement IS NOT NULL))
 OR (p_operation='EXTERNAL_EVIDENCE_SUPERSEDE' AND (p_approved IS NOT NULL OR p_replacement IS NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid evidence action'; END IF;
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
 AND (setup_status_code='PENDING_SETUP' OR (setup_status_code='FINALIZED'
 AND lifecycle_status_code IN ('PLANNED','IN_PROGRESS'))) FOR UPDATE;
 IF d.project_id IS NULL OR NOT public.epms_project_delivery_verifier(p_actor,p_project) THEN
  PERFORM public.epms_project_record_denial(p_actor,p_operation); RETURN NULL; END IF;
 IF d.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 SELECT * INTO e FROM public.project_external_acceptance_evidence WHERE evidence_id=p_evidence
 AND project_id=p_project AND organization_id=d.organization_id AND criterion_id=p_criterion;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid evidence'; END IF;
 SELECT * INTO c FROM public.project_acceptance_criteria WHERE project_id=p_project
 AND organization_id=d.organization_id AND criterion_id=p_criterion AND withdrawn_at IS NULL;
 IF NOT FOUND OR c.revision<>p_revision THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale criterion revision'; END IF;
 IF EXISTS (SELECT 1 FROM public.project_external_evidence_supersession WHERE evidence_id=p_evidence) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Evidence already superseded'; END IF;
 IF p_operation='EXTERNAL_EVIDENCE_REVIEW' THEN
  IF e.recorder_user_id=p_actor THEN
   PERFORM public.epms_project_record_denial(p_actor,p_operation); RETURN NULL; END IF;
  IF e.criterion_revision<>p_revision OR EXISTS (SELECT 1 FROM public.project_external_evidence_review
   WHERE evidence_id=p_evidence) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Evidence cannot be reviewed'; END IF;
  INSERT INTO public.project_external_evidence_review(evidence_id,reviewer_user_id,approved,reason,project_version)
  VALUES(p_evidence,p_actor,p_approved,btrim(p_reason),d.version+1);
 ELSE
  SELECT * INTO replacement FROM public.project_external_acceptance_evidence WHERE evidence_id=p_replacement
   AND project_id=p_project AND organization_id=d.organization_id AND criterion_id=p_criterion;
  IF NOT FOUND OR replacement.criterion_revision<>p_revision OR replacement.project_version<=e.project_version
   OR replacement.recorder_user_id IS DISTINCT FROM p_actor
   OR EXISTS (SELECT 1 FROM public.project_external_evidence_supersession
    WHERE evidence_id=p_replacement OR replacement_id=p_replacement) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Invalid replacement evidence'; END IF;
  INSERT INTO public.project_external_evidence_supersession(evidence_id,replacement_id,actor_user_id,reason,project_version)
  VALUES(p_evidence,p_replacement,p_actor,btrim(p_reason),d.version+1);
 END IF;
 UPDATE public.projects SET version=version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp()
 WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
 VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 RETURN jsonb_build_object('projectId',p_project,'evidenceId',p_evidence,'version',d.version)::text;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_delivery_ready(p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.projects d CROSS JOIN LATERAL public.epms_project_delivery_assignment(d.project_id) a
 JOIN public.project_acceptance_recipient_history r ON r.project_id=a.project_id AND r.project_version=a.designation_version
 WHERE d.project_id=p_project AND a.event_id IS NOT NULL
 AND public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE')
 AND public.epms_project_delivery_pad_ready(p_project,false)
 AND public.epms_project_delivery_team_ready(p_project,a.participation_id)
 AND public.epms_project_recipient_eligible(r.recipient_user_id,p_project)
 AND public.epms_project_delivery_acknowledged(p_project,a.assignment_version,'TRAIN','TRAIN_ACK')
 AND public.epms_project_delivery_acknowledged(p_project,a.assignment_version,'HANDOVER','HANDOVER_ACK')
 AND EXISTS(SELECT 1 FROM public.project_acceptance_criteria c WHERE c.project_id=p_project AND c.withdrawn_at IS NULL)
 AND NOT EXISTS(SELECT 1 FROM public.project_acceptance_criteria c WHERE c.project_id=p_project AND c.withdrawn_at IS NULL AND
  (NOT public.epms_project_delivery_agreed(p_project,c.criterion_id,c.revision,a.designation_version)
   OR NOT public.epms_project_delivery_criterion_accepted(p_project,a.assignment_version,c.criterion_id,c.revision))))
$$;

CREATE OR REPLACE FUNCTION public.epms_project_support_workspace(p_actor uuid,p_project uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_org uuid; v_section uuid; v_active boolean;
 v_collaboration boolean; v_admin boolean; v_pm boolean; v_review boolean; v_delivery boolean; v_closeout boolean;
 v_calendar boolean; v_kinds jsonb; v_people jsonb; v_targets jsonb; v_management jsonb:='[]'; v_teams jsonb:='[]';
 v_replacements jsonb; v_candidates jsonb; v_alternates jsonb; v_context jsonb; v_incumbent public.project_management_assignments%ROWTYPE;
 v_scope text; v_can_activate boolean; v_development boolean; v_pad_allocate boolean; r record;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND organization_id=v_org AND NOT is_archived;
 IF d.project_id IS NULL OR NOT coalesce(public.epms_project_portfolio_scope(p_actor,p_project),false) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project support workspace unavailable'; END IF;
 v_active:=d.setup_status_code='PENDING_SETUP' OR d.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED');
 v_collaboration:=public.epms_project_collaboration_scope(p_actor,p_project);
 v_admin:=public.epms_project_role_allowed(p_actor,v_org,'ORG_ADMIN','PROJECT_READ');
 v_pm:=public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE');
 v_review:=public.epms_project_stage_pad(p_actor,p_project,'REVIEW');
 v_delivery:=public.epms_project_delivery_pad(p_actor,p_project,false);
 v_closeout:=public.epms_project_delivery_pad(p_actor,p_project,true);
 v_calendar:=d.setup_status_code='FINALIZED' AND (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
  OR v_review OR v_delivery OR v_closeout OR public.epms_project_stage_pad(p_actor,p_project,'RETURN_ASSESSMENT')
  OR public.epms_project_delivery_verifier(p_actor,p_project)
  OR (public.epms_project_recipient_eligible(p_actor,p_project) AND p_actor=(SELECT recipient_user_id
    FROM public.project_acceptance_recipient_history WHERE project_id=p_project ORDER BY project_version DESC LIMIT 1))
  OR EXISTS(SELECT 1 FROM public.project_team_participations p WHERE p.project_id=p_project
    AND (public.epms_project_stage_member(p_actor,p_project,p.participation_id,'REVIEW')
      OR public.epms_project_stage_member(p_actor,p_project,p.participation_id,'RETURN_ASSESSMENT'))));
 SELECT coalesce(jsonb_agg(k.kind),'[]') INTO v_kinds FROM unnest(ARRAY['MILESTONE','INTERIM_REVIEW','FINAL_REVIEW',
   'TRAINING','DELIVERY','ACCEPTANCE','AAR']) k(kind)
 WHERE v_calendar AND v_active AND d.lifecycle_status_code<>'ON_HOLD'
  AND (d.lifecycle_status_code<>'DELIVERED' OR k.kind='AAR')
  AND (v_pm OR CASE k.kind WHEN 'MILESTONE' THEN false WHEN 'INTERIM_REVIEW' THEN v_review
  WHEN 'FINAL_REVIEW' THEN v_review WHEN 'AAR' THEN v_closeout ELSE v_delivery END);
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',u.user_id,'name',concat_ws(' ',u.first_name,u.last_name))
  ORDER BY u.last_name,u.first_name,u.user_id),'[]') INTO v_people FROM public.users u
 WHERE v_collaboration AND u.organization_id=v_org AND u.user_id<>p_actor AND public.epms_project_collaboration_scope(u.user_id,p_project);
 WITH targets AS (
  SELECT 'MILESTONE'::text AS kind,item_id AS id,title AS name FROM public.project_schedule_items
   WHERE project_id=p_project AND kind='MILESTONE' AND removed_at IS NULL
  UNION ALL SELECT 'REVIEW',review_id,'Interim review · revision '||project_version FROM public.project_interim_review_history
   WHERE project_id=p_project AND operation_code='REQUEST'
  UNION ALL SELECT 'REVIEW',review_id,'Final review · revision '||project_version FROM public.project_final_review_history
   WHERE project_id=p_project AND operation_code='REQUEST'
  UNION ALL SELECT 'RETURN',review_id,'Returned review · revision '||project_version FROM public.project_final_review_history
   WHERE project_id=p_project AND operation_code='RETURN'
  UNION ALL SELECT 'RETURN',deficiency_id,'Deficiency · revision '||project_version FROM public.project_returned_history
   WHERE project_id=p_project AND operation_code='DEFICIENCY'
  UNION ALL SELECT 'ACCEPTANCE',criterion_id,title FROM public.project_acceptance_criteria WHERE project_id=p_project AND withdrawn_at IS NULL
  UNION ALL SELECT CASE WHEN operation_code IN ('AAR_RECORD','AAR_VERIFY') THEN 'AAR' ELSE 'DELIVERY' END,
   event_id,operation_code||' · revision '||project_version FROM public.project_delivery_history WHERE project_id=p_project
 )
 SELECT coalesce(jsonb_agg(jsonb_build_object('kind',t.kind,'id',t.id,'name',t.name,'people',
  (SELECT coalesce(jsonb_agg(p.value),'[]') FROM jsonb_array_elements(v_people) p(value)
   WHERE public.epms_project_comment_scope((p.value->>'id')::uuid,p_project,t.kind,t.id)))
  ORDER BY t.kind,t.name,t.id),'[]') INTO v_targets FROM targets t
 WHERE v_collaboration AND public.epms_project_comment_scope(p_actor,p_project,t.kind,t.id);
 SELECT section_id INTO v_section FROM public.project_organizational_sections
 WHERE organization_id=v_org AND operational_function_code='PROJECT_ASSURANCE_DELIVERY';
 FOREACH v_scope IN ARRAY ARRAY['PM','PAD'] LOOP
  IF NOT v_active OR NOT public.epms_project_role_allowed(p_actor,v_org,'ORG_ADMIN',
     CASE WHEN v_scope='PM' THEN 'PROJECT_MANAGER_APPOINT' ELSE 'PAD_MANAGER_APPOINT' END) THEN CONTINUE; END IF;
  v_context:=public.epms_project_management_alternates(p_actor,p_project,v_scope,'READ',NULL,NULL,NULL,NULL,NULL,NULL)::jsonb;
  SELECT * INTO v_incumbent FROM public.project_management_assignments m WHERE m.assignment_id=(v_context->>'incumbentAssignmentId')::uuid;
  SELECT coalesce(jsonb_agg(x.value||jsonb_build_object('name',concat_ws(' ',u.first_name,u.last_name))
   ORDER BY (x.value->>'priority')::integer),'[]') INTO v_alternates
  FROM jsonb_array_elements(v_context->'alternates') x(value) JOIN public.users u ON u.user_id=(x.value->>'userId')::uuid;
  SELECT coalesce(jsonb_agg(jsonb_build_object('id',u.user_id,'name',concat_ws(' ',u.first_name,u.last_name),
   'canDesignate',NOT EXISTS(SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=u.user_id
    AND m.ended_at IS NULL AND ((v_scope='PM' AND m.project_id=p_project) OR (v_scope='PAD' AND m.section_id=v_section))),
   'canReplace',u.user_id IS DISTINCT FROM v_incumbent.user_id OR v_incumbent.assignment_type='ACTING')
   ORDER BY u.last_name,u.first_name,u.user_id),'[]') INTO v_candidates
  FROM public.users u WHERE u.organization_id=v_org AND u.user_id<>p_actor AND u.is_active AND NOT u.is_archived
   AND NOT u.security_restricted AND u.employment_status='ACTIVE'
   AND (v_scope='PM' OR public.epms_employee_job_code(u.user_id)='PAD_MANAGER')
   AND (public.epms_project_alternate_eligible(v_org,p_project,v_scope,u.user_id)
     OR (v_scope='PAD' AND u.user_id=v_incumbent.user_id AND v_incumbent.assignment_type='ACTING'));
  v_can_activate:=v_incumbent.assignment_id IS NOT NULL AND v_incumbent.user_id<>p_actor
   AND EXISTS(SELECT 1 FROM jsonb_array_elements(v_alternates) a WHERE (a->>'eligible')::boolean)
   AND CASE v_scope WHEN 'PM' THEN EXISTS(SELECT 1 FROM unnest(ARRAY['PROJECT_READ','PROJECT_UPDATE','PROJECT_DEVELOPMENT_TEAM_ALLOCATE']) x(code)
    WHERE NOT public.epms_project_effective_pm(v_incumbent.user_id,p_project,x.code))
   ELSE EXISTS(SELECT 1 FROM unnest(ARRAY['PROJECT_PAD_TEAM_ALLOCATE','PROJECT_PAD_OVERSIGHT_READ','PROJECT_PAD_REVIEW_COORDINATE',
    'PROJECT_PAD_RETURN_COORDINATE','PROJECT_PAD_DELIVERY_COORDINATE','PROJECT_PAD_CLOSEOUT_VERIFY']) x(code)
    WHERE NOT public.epms_project_pad_has_authority(v_incumbent.user_id,v_section,x.code)) END;
  v_management:=v_management||jsonb_build_array(jsonb_build_object('scope',v_scope,
   'incumbentAssignmentId',v_incumbent.assignment_id,'incumbentName',(SELECT concat_ws(' ',u.first_name,u.last_name)
     FROM public.users u WHERE u.user_id=v_incumbent.user_id),'assignmentType',v_incumbent.assignment_type,
   'alternates',v_alternates,'candidates',v_candidates,'canActivate',v_can_activate));
 END LOOP;
 v_development:=v_active AND public.epms_project_effective_pm(p_actor,p_project,'PROJECT_DEVELOPMENT_TEAM_ALLOCATE');
 v_pad_allocate:=v_active AND public.epms_project_pad_has_authority(p_actor,v_section,'PROJECT_PAD_TEAM_ALLOCATE');
 FOR r IN SELECT p.participation_id,p.team_id,p.team_function_code,t.name FROM public.project_team_participations p
  JOIN public.teams t USING(team_id) WHERE p.project_id=p_project AND p.ended_at IS NULL
  AND CASE p.team_function_code WHEN 'DEVELOPMENT' THEN v_development ELSE v_pad_allocate END
  ORDER BY t.name,p.participation_id LOOP
  SELECT coalesce(jsonb_agg(jsonb_build_object('id',t.team_id,'name',t.name) ORDER BY t.name,t.team_id),'[]') INTO v_replacements
  FROM public.teams t JOIN public.project_team_classifications c USING(team_id)
  WHERE t.organization_id=v_org AND c.organization_id=v_org AND c.ended_at IS NULL AND c.team_function_code=r.team_function_code
   AND public.epms_project_team_eligible(t.team_id,v_org)
   AND public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE')
   AND NOT EXISTS(SELECT 1 FROM public.project_team_participations p WHERE p.project_id=p_project AND p.team_id=t.team_id AND p.ended_at IS NULL)
   AND NOT (c.team_function_code='DEVELOPMENT' AND EXISTS(SELECT 1 FROM public.team_memberships m
    WHERE m.team_id=t.team_id AND m.user_id=d.project_manager_user_id AND m.left_at IS NULL))
   AND NOT EXISTS(SELECT 1 FROM public.project_team_participations p
    JOIN public.team_memberships om ON om.team_id=p.team_id AND om.left_at IS NULL
    JOIN public.team_memberships nm ON nm.team_id=t.team_id AND nm.left_at IS NULL AND nm.user_id=om.user_id
    WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.participation_id<>r.participation_id
     AND ((c.team_function_code='DEVELOPMENT' AND p.team_function_code IN ('REVIEW','RETURN_ASSESSMENT'))
       OR (p.team_function_code='DEVELOPMENT' AND c.team_function_code IN ('REVIEW','RETURN_ASSESSMENT'))));
  v_teams:=v_teams||jsonb_build_array(jsonb_build_object('participationId',r.participation_id,'name',r.name,
   'kind',r.team_function_code,'replacements',v_replacements,'canRemove',d.setup_status_code='PENDING_SETUP' OR EXISTS(
    SELECT 1 FROM public.project_team_participations p JOIN public.project_team_classifications pc
    ON pc.classification_id=p.classification_id AND pc.ended_at IS NULL
    WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.participation_id<>r.participation_id
     AND p.team_function_code=r.team_function_code AND public.epms_project_team_eligible(p.team_id,v_org))));
 END LOOP;
 RETURN jsonb_build_object('version',d.version,'actorId',p_actor,'active',v_active,
  'canCommunicate',v_collaboration,'canUpload',v_active AND v_collaboration,
  'canAdministerRetention',v_admin,'canReport',public.epms_project_reporting_scope(p_actor,p_project),
  'canReadCalendar',v_calendar,'calendarKinds',v_kinds,'people',v_people,'commentTargets',v_targets,'management',v_management,'teams',v_teams)::text;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_setup_context(p_actor uuid,p_project uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; v_org uuid; v_access jsonb; v_pad record;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND organization_id=v_org
  AND setup_status_code='PENDING_SETUP' AND NOT is_archived;
 v_access:=public.epms_project_setup_access(p_actor,p_project);
 IF d.project_id IS NULL OR NOT EXISTS(SELECT 1 FROM jsonb_each(v_access) a WHERE a.value='true'::jsonb)
 THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project setup unavailable'; END IF;
 SELECT m.assignment_id,m.user_id,concat_ws(' ',u.first_name,u.last_name) AS name INTO v_pad
 FROM public.project_management_assignments m JOIN public.users u USING(user_id)
 WHERE m.organization_id=v_org AND m.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
 AND m.ended_at IS NULL AND m.assignment_type IN ('PERMANENT','ACTING')
 ORDER BY m.assignment_id LIMIT 1;
 RETURN (v_access || jsonb_build_object('version',d.version,
  'pmId',CASE WHEN (v_access->>'canAppointPm')::boolean THEN d.project_manager_user_id END,
  'pmName',(SELECT concat_ws(' ',u.first_name,u.last_name) FROM public.users u
   WHERE u.user_id=d.project_manager_user_id AND ((v_access->>'canAppointPm')::boolean OR (v_access->>'canManage')::boolean OR (v_access->>'canAllocatePad')::boolean)),
  'padAssignmentId',CASE WHEN (v_access->>'canAppointPad')::boolean THEN v_pad.assignment_id END,
  'padName',CASE WHEN (v_access->>'canAppointPad')::boolean OR (v_access->>'canManage')::boolean OR (v_access->>'canAllocatePad')::boolean THEN v_pad.name END,
  'recipientName',(SELECT concat_ws(' ',u.first_name,u.last_name)
   FROM public.project_acceptance_recipient_history h JOIN public.users u ON u.user_id=h.recipient_user_id
    AND u.organization_id=h.organization_id
   WHERE h.project_id=p_project AND ((v_access->>'canManage')::boolean OR (v_access->>'canAgree')::boolean)
   ORDER BY h.project_version DESC LIMIT 1),
  'teams',coalesce((SELECT jsonb_agg(jsonb_build_object('id',t.team_id,'name',t.name,
   'function',p.team_function_code) ORDER BY t.name,t.team_id)
   FROM public.project_team_participations p JOIN public.teams t USING(team_id)
   WHERE p.project_id=p_project AND p.ended_at IS NULL AND ((v_access->>'canManage')::boolean
    OR (v_access->>'canAllocatePad')::boolean OR (v_access->>'canAllocateDevelopment')::boolean)),'[]'::jsonb)))::text;
END $$;
