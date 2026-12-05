-- B8.1/B8.2: reconcile the Project event catalog and expose only scoped notification metadata.
SELECT pg_advisory_xact_lock(1832,12);
INSERT INTO public.project_notification_event_types(code,description,category) VALUES
 ('MANAGEMENT_ALTERNATE_COVERAGE','Management succession coverage changed','MANAGEMENT'),
 ('TEAM_ALTERNATE_COVERAGE','Team succession coverage changed','MANAGEMENT'),
 ('EXECUTION_ELIGIBILITY_LOST','Required execution eligibility lost','LIFECYCLE'),
 ('EXECUTION_ELIGIBILITY_RESTORED','Execution eligibility restored','LIFECYCLE');

-- Immutable committed business histories are the outbox; no delivery is executed in a business trigger.
-- Never include actor identity, alternate identities, comments, evidence or security reasons in payloads.
GRANT SELECT ON public.project_draft_history,public.project_manager_replacement_history,
 public.project_pad_manager_replacement_history,public.project_management_succession_history,
 public.project_management_revocation_history,public.project_team_change_history
 TO epms_rbac_function_owner;
CREATE VIEW public.project_notification_sources AS
 SELECT 'LIFECYCLE'::text AS source_kind,event_id AS source_id,organization_id,project_id,
  NULL::uuid AS section_id,NULL::uuid AS team_id,event_code::text AS event_code,severity,occurred_at
 FROM public.project_lifecycle_notification_events
 UNION ALL SELECT 'FINALIZATION',event_id,organization_id,project_id,NULL,NULL,'PROJECT_FINALIZED','NORMAL',occurred_at
 FROM public.project_finalization_history
 UNION ALL SELECT 'ARCHIVAL',event_id,organization_id,project_id,NULL,NULL,'PROJECT_ARCHIVED','NORMAL',occurred_at
 FROM public.project_draft_history WHERE operation='ARCHIVE'
 UNION ALL SELECT 'PM_REPLACEMENT',event_id,organization_id,project_id,NULL,NULL,'PROJECT_MANAGER_REPLACED','NORMAL',occurred_at
 FROM public.project_manager_replacement_history
 UNION ALL SELECT 'PAD_REPLACEMENT',event_id,organization_id,NULL,section_id,NULL,'PAD_MANAGER_REPLACED','NORMAL',occurred_at
 FROM public.project_pad_manager_replacement_history
 UNION ALL SELECT 'SUCCESSION',h.event_id,h.organization_id,a.project_id,a.section_id,NULL,
  'MANAGEMENT_SUCCESSION','HIGH',h.occurred_at
 FROM public.project_management_succession_history h JOIN public.project_management_assignments a
 ON a.assignment_id=h.incumbent_assignment_id
 UNION ALL SELECT 'MANAGEMENT_VACANCY',h.assignment_id,a.organization_id,a.project_id,a.section_id,NULL,
  'MANAGEMENT_VACANCY','CRITICAL',h.occurred_at
 FROM public.project_management_revocation_history h JOIN public.project_management_assignments a USING(assignment_id)
 WHERE h.outcome='VACANT'
 UNION ALL SELECT 'TEMPORAL_VACANCY',event_id,organization_id,project_id,NULL,NULL,
  'MANAGEMENT_VACANCY','CRITICAL',occurred_at FROM public.project_temporal_management_actions WHERE outcome='VACANT'
 UNION ALL SELECT 'TEAM_CHANGE',event_id,organization_id,project_id,NULL,NULL,
  CASE operation WHEN 'REMOVE_TEAM' THEN 'PROJECT_TEAM_REMOVED' ELSE 'PROJECT_TEAM_REPLACED' END,'NORMAL',occurred_at
 FROM public.project_team_change_history
 UNION ALL SELECT 'MANAGEMENT_COVERAGE',h.event_id,a.organization_id,a.project_id,a.section_id,NULL,
  'MANAGEMENT_ALTERNATE_COVERAGE',h.severity,h.occurred_at
 FROM public.project_alternate_eligibility_events h JOIN public.project_management_assignments a USING(assignment_id)
 UNION ALL SELECT 'TEAM_COVERAGE',event_id,organization_id,NULL,NULL,team_id,'TEAM_ALTERNATE_COVERAGE',severity,occurred_at
 FROM public.team_alternate_eligibility_events
 UNION ALL SELECT 'EXECUTION_ELIGIBILITY',event_id,organization_id,project_id,NULL,NULL,
  CASE operation_code WHEN 'LOSS' THEN 'EXECUTION_ELIGIBILITY_LOST' ELSE 'EXECUTION_ELIGIBILITY_RESTORED' END,
  severity,observed_at FROM public.project_execution_eligibility_events;
ALTER VIEW public.project_notification_sources OWNER TO epms_rbac_function_owner;
REVOKE ALL ON public.project_notification_sources FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

-- The same event-time/current authority boundary is used at dispatch and at every read/receipt.
-- A dormant alternate is never a recipient merely because of its designation.
CREATE FUNCTION public.epms_project_notification_scope(p_actor uuid,p_org uuid,p_project uuid,
 p_section uuid,p_team uuid,p_code text,p_when timestamptz) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
 WHERE u.user_id=p_actor AND u.organization_id=p_org AND u.is_active AND NOT u.is_archived AND a.code='HUMAN')
 AND (
  (public.epms_project_role_allowed(p_actor,p_org,'ORG_ADMIN','PROJECT_READ') AND EXISTS(
   SELECT 1 FROM public.security_user_roles ur JOIN public.security_roles r USING(role_id)
   WHERE ur.user_id=p_actor AND r.code='ORG_ADMIN' AND r.is_active AND ur.revoked_at IS NULL
    AND ur.valid_from<=p_when AND (ur.valid_until IS NULL OR ur.valid_until>clock_timestamp())))
  OR (p_project IS NOT NULL AND public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
   AND EXISTS(SELECT 1 FROM public.project_management_assignments m WHERE m.user_id=p_actor
    AND m.project_id=p_project AND m.assignment_type IN ('PERMANENT','ACTING') AND m.ended_at IS NULL
    AND m.appointed_at<=p_when))
  OR (p_code NOT IN ('MANAGEMENT_ALTERNATE_COVERAGE','MANAGEMENT_SUCCESSION','MANAGEMENT_VACANCY','PROJECT_MANAGER_REPLACED')
   AND EXISTS(SELECT 1 FROM public.project_organizational_sections s
    JOIN public.project_management_assignments m ON m.section_id=s.section_id AND m.organization_id=s.organization_id
    WHERE s.organization_id=p_org AND s.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
    AND (p_section=s.section_id OR (p_project IS NOT NULL AND EXISTS(SELECT 1 FROM public.projects d
      WHERE d.project_id=p_project AND d.organization_id=p_org AND NOT d.is_archived))
     OR (p_team IS NOT NULL AND EXISTS(SELECT 1 FROM public.project_team_classifications cl
      WHERE cl.team_id=p_team AND cl.section_id=s.section_id AND cl.ended_at IS NULL)))
    AND m.user_id=p_actor AND m.appointed_at<=p_when AND m.ended_at IS NULL
    AND m.assignment_type IN ('PERMANENT','ACTING')
    AND public.epms_project_pad_has_authority(p_actor,s.section_id,'PROJECT_PAD_OVERSIGHT_READ')))
  OR (p_section IS NOT NULL AND EXISTS(SELECT 1 FROM public.project_management_assignments m
    WHERE m.section_id=p_section AND m.organization_id=p_org AND m.user_id=p_actor AND m.appointed_at<=p_when
    AND m.ended_at IS NULL AND m.assignment_type IN ('PERMANENT','ACTING')
    AND public.epms_project_pad_has_authority(p_actor,p_section,'PROJECT_PAD_OVERSIGHT_READ')))
  OR (p_team IS NOT NULL AND EXISTS(SELECT 1 FROM public.project_team_participations p
    JOIN public.project_management_assignments m ON m.project_id=p.project_id AND m.organization_id=p.organization_id
    WHERE p.organization_id=p_org AND p.team_id=p_team AND p.assigned_at<=p_when AND p.ended_at IS NULL
    AND p.team_function_code='DEVELOPMENT' AND m.user_id=p_actor AND m.appointed_at<=p_when
    AND m.ended_at IS NULL AND m.assignment_type IN ('PERMANENT','ACTING')
    AND public.epms_project_effective_pm(p_actor,p.project_id,'PROJECT_READ')))
  OR (p_code NOT IN ('MANAGEMENT_ALTERNATE_COVERAGE','MANAGEMENT_SUCCESSION','MANAGEMENT_VACANCY',
     'PROJECT_MANAGER_REPLACED','PAD_MANAGER_REPLACED','PROJECT_ARCHIVED') AND EXISTS(
    SELECT 1 FROM public.team_leadership_assignments l JOIN public.team_memberships m
     ON m.team_membership_id=l.team_membership_id AND m.team_id=l.team_id AND m.user_id=l.user_id
    JOIN public.security_user_roles ur ON ur.assignment_id=l.rbac_assignment_id AND ur.user_id=l.user_id
    JOIN public.security_roles sr ON sr.role_id=ur.role_id
    WHERE l.organization_id=p_org AND l.user_id=p_actor AND l.ended_at IS NULL AND l.assigned_at<=p_when
     AND m.left_at IS NULL AND m.joined_at<=p_when AND ur.revoked_at IS NULL AND ur.valid_from<=p_when
     AND (ur.valid_until IS NULL OR ur.valid_until>clock_timestamp()) AND sr.code='TEAM_LEAD' AND sr.is_active
     AND public.epms_project_team_eligible(l.team_id,p_org)
     AND (l.team_id=p_team OR EXISTS(SELECT 1 FROM public.project_team_participations p
       JOIN public.projects d ON d.project_id=p.project_id AND d.organization_id=p.organization_id
       JOIN public.project_team_classifications cl ON cl.classification_id=p.classification_id
       WHERE p.project_id=p_project AND p.organization_id=p_org AND p.team_id=l.team_id
        AND p.ended_at IS NULL AND p.assigned_at<=p_when AND NOT d.is_archived AND cl.ended_at IS NULL
        AND CASE WHEN p_code IN ('INTERIM_REVIEW_RECORDED','INTERIM_REVIEW_FOLLOWUP','FINAL_REVIEW_REQUESTED',
           'FINAL_REVIEW_RECORDED') THEN p.team_function_code='REVIEW'
         WHEN p_code IN ('PROJECT_RETURNED','RETURNED_CORRECTION_RECORDED') THEN p.team_function_code='RETURN_ASSESSMENT'
         WHEN p_code='DELIVERY_WORKFLOW_RECORDED' THEN p.team_function_code='DELIVERY'
         WHEN p_code='EXECUTION_ELIGIBILITY_LOST' THEN p.team_function_code='DEVELOPMENT'
         ELSE true END))))
  OR (p_code IN ('DELIVERY_WORKFLOW_RECORDED','PROJECT_DELIVERED','PROJECT_COMPLETED') AND p_project IS NOT NULL
   AND public.epms_project_recipient_eligible(p_actor,p_project) AND EXISTS(
    SELECT 1 FROM public.project_acceptance_recipient_history h WHERE h.project_id=p_project
     AND h.recipient_user_id=p_actor AND h.occurred_at<=p_when
     AND h.project_version=(SELECT max(x.project_version) FROM public.project_acceptance_recipient_history x
      WHERE x.project_id=p_project)))
 )
$$;
ALTER FUNCTION public.epms_project_notification_scope(uuid,uuid,uuid,uuid,uuid,text,timestamptz)
 OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_notification_scope(uuid,uuid,uuid,uuid,uuid,text,timestamptz)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
