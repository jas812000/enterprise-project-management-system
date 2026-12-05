-- Operational Delivery responsibilities and acceptance evidence. Existing setup evidence is retained.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_delivery_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), organization_id uuid NOT NULL, project_id uuid NOT NULL,
 project_version bigint NOT NULL CHECK(project_version>0), actor_user_id uuid NOT NULL,
 operation_code text NOT NULL CHECK(operation_code IN ('ASSIGN','TRAIN','TRAIN_ACK','HANDOVER','HANDOVER_ACK',
  'VERIFY_CRITERION','ACCEPT_CRITERION','REJECT_CRITERION','RECORD_EXTERNAL','APPROVE_EXTERNAL','REJECT_EXTERNAL',
  'DELIVER','AAR_RECORD','AAR_VERIFY','COMPLETE')),
 approval_version bigint NOT NULL, assignment_version bigint NOT NULL, designation_version bigint NOT NULL,
 participation_id uuid NOT NULL REFERENCES public.project_team_participations(participation_id),
 criterion_id uuid, criterion_revision bigint, reference_event_id uuid,
 external_evidence_id uuid REFERENCES public.project_external_acceptance_evidence(evidence_id),
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 evidence text CHECK(length(btrim(evidence)) BETWEEN 1 AND 500), attendees uuid[],
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(project_id,project_version), UNIQUE(project_id,event_id),
 FOREIGN KEY(organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY(organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id),
 FOREIGN KEY(project_id,approval_version) REFERENCES public.project_final_review_history(project_id,project_version),
 FOREIGN KEY(project_id,assignment_version) REFERENCES public.project_delivery_history(project_id,project_version),
 FOREIGN KEY(organization_id,project_id,designation_version) REFERENCES public.project_acceptance_recipient_history(organization_id,project_id,project_version),
 FOREIGN KEY(organization_id,project_id,criterion_id) REFERENCES public.project_acceptance_criteria(organization_id,project_id,criterion_id),
 FOREIGN KEY(project_id,reference_event_id) REFERENCES public.project_delivery_history(project_id,event_id),
 CHECK(approval_version<project_version AND designation_version<project_version),
 CHECK((operation_code='ASSIGN' AND assignment_version=project_version) OR (operation_code<>'ASSIGN' AND assignment_version<project_version)),
 CHECK((criterion_id IS NULL AND criterion_revision IS NULL) OR (criterion_id IS NOT NULL AND criterion_revision>0)),
 CHECK((operation_code IN ('VERIFY_CRITERION','ACCEPT_CRITERION','REJECT_CRITERION','RECORD_EXTERNAL','APPROVE_EXTERNAL','REJECT_EXTERNAL'))=(criterion_id IS NOT NULL)),
 CHECK((operation_code IN ('RECORD_EXTERNAL','APPROVE_EXTERNAL','REJECT_EXTERNAL'))=(external_evidence_id IS NOT NULL)),
 CHECK((operation_code='AAR_RECORD')=(attendees IS NOT NULL))
);
CREATE INDEX ix_delivery_history_scope ON public.project_delivery_history(project_id,assignment_version,operation_code,criterion_id,project_version DESC);
CREATE UNIQUE INDEX ux_delivery_transition_once ON public.project_delivery_history(project_id,operation_code) WHERE operation_code IN ('DELIVER','COMPLETE');
REVOKE ALL ON public.project_delivery_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_delivery_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_delivery_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_delivery_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_project_delivery_approval(p_project uuid) RETURNS bigint
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT CASE WHEN public.epms_project_final_review_approved(p_project) THEN
 (SELECT project_version FROM public.project_final_review_history WHERE project_id=p_project
  AND review_id=public.epms_project_current_final_review(p_project) AND operation_code='APPROVE'
  ORDER BY project_version DESC LIMIT 1) END
$$;
CREATE FUNCTION public.epms_project_delivery_assignment(p_project uuid) RETURNS public.project_delivery_history
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT h.* FROM public.project_delivery_history h WHERE h.project_id=p_project AND h.operation_code='ASSIGN'
 AND h.approval_version=public.epms_project_delivery_approval(p_project)
 AND h.designation_version=(SELECT max(r.project_version) FROM public.project_acceptance_recipient_history r WHERE r.project_id=p_project)
 ORDER BY h.project_version DESC LIMIT 1
$$;
CREATE FUNCTION public.epms_project_delivery_member(p_actor uuid,p_project uuid,p_participation uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_delivery_verifier(p_actor,p_project) AND EXISTS(
  SELECT 1 FROM public.project_team_participations p JOIN public.team_memberships m
  ON m.organization_id=p.organization_id AND m.team_id=p.team_id AND m.left_at IS NULL
  JOIN public.project_team_classifications c ON c.classification_id=p.classification_id AND c.organization_id=p.organization_id
   AND c.team_id=p.team_id AND c.team_function_code='DELIVERY' AND c.ended_at IS NULL
  WHERE p.project_id=p_project AND p.participation_id=p_participation AND p.team_function_code='DELIVERY'
  AND p.ended_at IS NULL AND p.assigned_at<=clock_timestamp() AND c.classified_at<=clock_timestamp()
  AND m.user_id=p_actor AND m.joined_at<=clock_timestamp()
  AND public.epms_project_team_eligible(p.team_id,p.organization_id))
$$;
CREATE FUNCTION public.epms_project_delivery_lead(p_actor uuid,p_project uuid,p_participation uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_delivery_member(p_actor,p_project,p_participation) AND EXISTS(
 SELECT 1 FROM public.project_team_participations p JOIN public.team_leadership_assignments l
 ON l.organization_id=p.organization_id AND l.team_id=p.team_id AND l.ended_at IS NULL
 JOIN public.team_memberships m ON m.team_membership_id=l.team_membership_id AND m.team_id=l.team_id AND m.left_at IS NULL
 JOIN public.security_user_roles r ON r.assignment_id=l.rbac_assignment_id AND r.user_id=l.user_id
 JOIN public.security_roles s ON s.role_id=r.role_id AND s.code='TEAM_LEAD' AND s.is_active
 WHERE p.project_id=p_project AND p.participation_id=p_participation AND l.user_id=p_actor AND m.user_id=p_actor
 AND r.revoked_at IS NULL AND r.valid_from<=clock_timestamp() AND (r.valid_until IS NULL OR r.valid_until>clock_timestamp()))
$$;
CREATE FUNCTION public.epms_project_delivery_team_ready(p_project uuid,p_participation uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.project_team_participations p JOIN public.team_memberships m
 ON m.organization_id=p.organization_id AND m.team_id=p.team_id AND m.left_at IS NULL
 WHERE p.project_id=p_project AND p.team_function_code='DELIVERY' AND p.ended_at IS NULL
 AND (p_participation IS NULL OR p.participation_id=p_participation)
 AND public.epms_project_delivery_lead(m.user_id,p_project,p.participation_id))
$$;
CREATE FUNCTION public.epms_project_delivery_pad(p_actor uuid,p_project uuid,p_closeout boolean) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.projects d JOIN public.project_organizational_sections s
 ON s.organization_id=d.organization_id AND s.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
 WHERE d.project_id=p_project AND NOT d.is_archived AND public.epms_project_pad_has_authority(p_actor,s.section_id,
 CASE WHEN p_closeout THEN 'PROJECT_PAD_CLOSEOUT_VERIFY' ELSE 'PROJECT_PAD_DELIVERY_COORDINATE' END))
$$;
CREATE FUNCTION public.epms_project_delivery_pad_ready(p_project uuid,p_closeout boolean) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.projects d JOIN public.project_management_assignments a
 ON a.organization_id=d.organization_id WHERE d.project_id=p_project AND a.ended_at IS NULL
 AND a.assignment_type IN ('PERMANENT','ACTING') AND a.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
 AND public.epms_project_delivery_pad(a.user_id,p_project,p_closeout))
$$;
CREATE FUNCTION public.epms_project_delivery_agreed(p_project uuid,p_criterion uuid,p_revision bigint,p_designation bigint) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT coalesce((SELECT h.decision_status='AGREED' AND public.epms_project_acceptance_decision_current(h.event_id)
 FROM public.project_acceptance_decision_history h WHERE h.project_id=p_project AND h.criterion_id=p_criterion
 AND h.criterion_revision=p_revision AND h.designation_version=p_designation AND h.decision_type='AGREEMENT'
 ORDER BY h.project_version DESC LIMIT 1),false)
$$;
CREATE FUNCTION public.epms_project_delivery_acknowledged(p_project uuid,p_assignment bigint,p_record text,p_ack text) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.project_delivery_history h WHERE h.project_id=p_project AND h.assignment_version=p_assignment
 AND h.operation_code=p_ack AND h.reference_event_id=(SELECT e.event_id FROM public.project_delivery_history e
 WHERE e.project_id=p_project AND e.assignment_version=p_assignment AND e.operation_code=p_record
 ORDER BY e.project_version DESC LIMIT 1))
$$;
CREATE FUNCTION public.epms_project_delivery_criterion_accepted(p_project uuid,p_assignment bigint,p_criterion uuid,p_revision bigint) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 WITH verified AS (SELECT h.* FROM public.project_delivery_history h WHERE h.project_id=p_project
 AND h.assignment_version=p_assignment AND h.criterion_id=p_criterion AND h.criterion_revision=p_revision
 AND h.operation_code='VERIFY_CRITERION' ORDER BY h.project_version DESC LIMIT 1),
 outcome AS (SELECT h.* FROM public.project_delivery_history h WHERE h.project_id=p_project
 AND h.assignment_version=p_assignment AND h.criterion_id=p_criterion AND h.criterion_revision=p_revision
 AND h.operation_code IN ('ACCEPT_CRITERION','REJECT_CRITERION','RECORD_EXTERNAL','APPROVE_EXTERNAL','REJECT_EXTERNAL')
 ORDER BY h.project_version DESC LIMIT 1)
 SELECT EXISTS(SELECT 1 FROM verified v CROSS JOIN outcome o
 WHERE o.project_version>v.project_version AND v.project_version>(SELECT max(h.project_version) FROM public.project_acceptance_decision_history h
 WHERE h.project_id=p_project AND h.criterion_id=p_criterion AND h.criterion_revision=p_revision
 AND h.designation_version=v.designation_version AND h.decision_type='AGREEMENT')
 AND public.epms_project_delivery_member(v.actor_user_id,p_project,v.participation_id)
 AND ((o.operation_code='ACCEPT_CRITERION' AND o.reference_event_id=v.event_id
  AND public.epms_project_recipient_eligible(o.actor_user_id,p_project)) OR
 (o.operation_code='APPROVE_EXTERNAL' AND EXISTS(SELECT 1 FROM public.project_delivery_history e
  JOIN public.project_external_acceptance_evidence x ON x.evidence_id=e.external_evidence_id
  JOIN public.project_external_evidence_review r ON r.evidence_id=x.evidence_id
  WHERE e.project_id=p_project AND e.event_id=o.reference_event_id AND e.reference_event_id=v.event_id
  AND e.operation_code='RECORD_EXTERNAL' AND e.assignment_version=p_assignment
  AND x.evidence_id=o.external_evidence_id AND r.approved AND r.reviewer_user_id=o.actor_user_id
  AND e.actor_user_id<>o.actor_user_id AND public.epms_project_delivery_member(e.actor_user_id,p_project,e.participation_id)
  AND public.epms_project_delivery_member(o.actor_user_id,p_project,o.participation_id)
  AND NOT EXISTS(SELECT 1 FROM public.project_external_evidence_supersession s WHERE s.evidence_id=x.evidence_id)))))
$$;
CREATE FUNCTION public.epms_project_delivery_ready(p_project uuid) RETURNS boolean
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
 AND EXISTS(SELECT 1 FROM public.project_acceptance_criteria c WHERE c.project_id=p_project)
 AND NOT EXISTS(SELECT 1 FROM public.project_acceptance_criteria c WHERE c.project_id=p_project AND
  (NOT public.epms_project_delivery_agreed(p_project,c.criterion_id,c.revision,a.designation_version)
   OR NOT public.epms_project_delivery_criterion_accepted(p_project,a.assignment_version,c.criterion_id,c.revision))))
$$;
-- AAR attendance must include current PM, PAD closeout authority and scoped representatives.
CREATE FUNCTION public.epms_project_aar_attendance(p_project uuid,p_attendees uuid[]) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT coalesce(cardinality(p_attendees) BETWEEN 4 AND 100 AND NOT EXISTS(
  SELECT 1 FROM unnest(p_attendees) a(user_id) WHERE a.user_id IS NULL OR NOT EXISTS(
   SELECT 1 FROM public.users u JOIN public.projects d ON d.organization_id=u.organization_id
   JOIN public.account_types t ON t.account_type_id=u.account_type_id AND t.code='HUMAN'
   WHERE d.project_id=p_project AND u.user_id=a.user_id AND u.is_active AND NOT u.is_archived))
 AND cardinality(p_attendees)=(SELECT count(DISTINCT x) FROM unnest(p_attendees) x)
 AND EXISTS(SELECT 1 FROM public.projects d WHERE d.project_id=p_project AND d.project_manager_user_id=ANY(p_attendees)
 AND public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE'))
 AND EXISTS(SELECT 1 FROM unnest(p_attendees) a(user_id) WHERE public.epms_project_delivery_pad(a.user_id,p_project,true))
 AND EXISTS(SELECT 1 FROM public.project_team_participations p CROSS JOIN unnest(p_attendees) a(user_id)
 WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.team_function_code='DEVELOPMENT'
 AND public.epms_project_stage_lead(a.user_id,p_project,p.participation_id,'DEVELOPMENT'))
 AND EXISTS(SELECT 1 FROM public.project_team_participations p CROSS JOIN unnest(p_attendees) a(user_id)
 WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.team_function_code='REVIEW'
 AND public.epms_project_stage_member(a.user_id,p_project,p.participation_id,'REVIEW'))
 AND EXISTS(SELECT 1 FROM public.project_team_participations p CROSS JOIN unnest(p_attendees) a(user_id)
 WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.team_function_code='DELIVERY'
 AND public.epms_project_delivery_member(a.user_id,p_project,p.participation_id))
 AND (NOT EXISTS(SELECT 1 FROM public.project_final_review_history h WHERE h.project_id=p_project AND h.operation_code='RETURN')
 OR EXISTS(SELECT 1 FROM public.project_team_participations p CROSS JOIN unnest(p_attendees) a(user_id)
 WHERE p.project_id=p_project AND p.ended_at IS NULL AND p.team_function_code='RETURN_ASSESSMENT'
 AND public.epms_project_stage_member(a.user_id,p_project,p.participation_id,'RETURN_ASSESSMENT'))),false)
$$;
CREATE FUNCTION public.epms_project_closeout_ready(p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.project_delivery_history h JOIN public.project_status_history s
 ON s.project_id=h.project_id AND s.project_version=h.project_version AND s.new_status_code='DELIVERED'
 JOIN public.projects d ON d.project_id=h.project_id WHERE h.project_id=p_project AND h.operation_code='DELIVER'
 AND public.epms_project_effective_pm(d.project_manager_user_id,p_project,'PROJECT_UPDATE')
 AND public.epms_project_delivery_pad_ready(p_project,true)
 AND public.epms_project_delivery_team_ready(p_project,NULL))
$$;
CREATE FUNCTION public.epms_project_aar_verified(p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.project_delivery_history v JOIN public.project_delivery_history a
 ON a.project_id=v.project_id AND a.event_id=v.reference_event_id AND a.operation_code='AAR_RECORD'
 WHERE v.project_id=p_project AND v.operation_code='AAR_VERIFY' AND v.actor_user_id<>a.actor_user_id
 AND public.epms_project_delivery_pad(v.actor_user_id,p_project,true)
 AND a.project_version=(SELECT max(h.project_version) FROM public.project_delivery_history h WHERE h.project_id=p_project AND h.operation_code='AAR_RECORD'))
$$;
CREATE FUNCTION public.epms_project_delivery(p_actor uuid,p_project uuid,p_operation text,p_version bigint,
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
  SELECT * INTO c FROM public.project_acceptance_criteria WHERE project_id=p_project AND criterion_id=p_criterion;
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

ALTER FUNCTION public.epms_project_delivery_approval(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_delivery_approval(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

ALTER FUNCTION public.epms_project_delivery_assignment(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_delivery_assignment(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

ALTER FUNCTION public.epms_project_delivery_member(uuid,uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_delivery_member(uuid,uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

ALTER FUNCTION public.epms_project_delivery_lead(uuid,uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_delivery_lead(uuid,uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

ALTER FUNCTION public.epms_project_delivery_team_ready(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_delivery_team_ready(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

ALTER FUNCTION public.epms_project_delivery_pad(uuid,uuid,boolean) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_delivery_pad(uuid,uuid,boolean) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

ALTER FUNCTION public.epms_project_delivery_pad_ready(uuid,boolean) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_delivery_pad_ready(uuid,boolean) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

ALTER FUNCTION public.epms_project_delivery_agreed(uuid,uuid,bigint,bigint) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_delivery_agreed(uuid,uuid,bigint,bigint) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

ALTER FUNCTION public.epms_project_delivery_acknowledged(uuid,bigint,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_delivery_acknowledged(uuid,bigint,text,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

ALTER FUNCTION public.epms_project_delivery_criterion_accepted(uuid,bigint,uuid,bigint) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_delivery_criterion_accepted(uuid,bigint,uuid,bigint) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

ALTER FUNCTION public.epms_project_delivery_ready(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_delivery_ready(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

ALTER FUNCTION public.epms_project_aar_attendance(uuid,uuid[]) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_aar_attendance(uuid,uuid[]) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

ALTER FUNCTION public.epms_project_closeout_ready(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_closeout_ready(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

ALTER FUNCTION public.epms_project_aar_verified(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_aar_verified(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

ALTER FUNCTION public.epms_project_delivery(uuid,uuid,text,bigint,uuid,uuid,bigint,uuid,text,text,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_delivery(uuid,uuid,text,bigint,uuid,uuid,bigint,uuid,text,text,text,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_delivery(uuid,uuid,text,bigint,uuid,uuid,bigint,uuid,text,text,text,text) TO epms_rbac_runtime;
