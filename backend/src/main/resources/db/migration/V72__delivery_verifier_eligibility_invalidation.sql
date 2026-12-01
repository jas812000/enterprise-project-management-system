-- V72: independent permanent Delivery verification invalidation.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.project_acceptance_invalidation_history DROP CONSTRAINT project_acceptance_invalidation_history_cause_check;
ALTER TABLE public.project_acceptance_invalidation_history ADD CONSTRAINT project_acceptance_invalidation_history_cause_check
 CHECK (cause IN ('PRE_V70_RECONFIRMATION','RECIPIENT_ELIGIBILITY_LOST','DELIVERY_VERIFIER_ELIGIBILITY_LOST','PRE_V72_VERIFICATION_RECONFIRMATION'));
CREATE FUNCTION public.epms_project_delivery_verifier_continuous(p_event uuid)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.project_acceptance_decision_history h
 JOIN public.security_user_roles a ON a.user_id=h.actor_user_id
 JOIN public.security_roles r ON r.role_id=a.role_id
 JOIN public.project_team_participations p ON p.project_id=h.project_id AND p.organization_id=h.organization_id
 JOIN public.project_team_classifications c ON c.classification_id=p.classification_id
 JOIN public.team_memberships tm ON tm.team_id=p.team_id AND tm.user_id=h.actor_user_id
 WHERE h.event_id=p_event AND h.decision_type='VERIFICATION'
 AND r.code IN ('MEMBER','TEAM_LEAD') AND a.revoked_at IS NULL
 AND a.valid_from<=h.occurred_at AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
 AND public.epms_project_role_allowed(h.actor_user_id,h.organization_id,r.code,'PROJECT_READ')
 AND p.team_function_code='DELIVERY' AND p.ended_at IS NULL AND p.assigned_at<=h.occurred_at
 AND c.team_function_code='DELIVERY' AND c.ended_at IS NULL AND c.classified_at<=h.occurred_at
 AND tm.left_at IS NULL AND tm.joined_at<=h.occurred_at
 AND public.epms_project_team_eligible(p.team_id,h.organization_id)
 AND public.epms_project_delivery_verifier(h.actor_user_id,h.project_id))
$$;
REVOKE ALL ON FUNCTION public.epms_project_delivery_verifier_continuous(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_delivery_verifier_continuous(uuid) OWNER TO epms_rbac_function_owner;
CREATE OR REPLACE FUNCTION public.epms_project_acceptance_decision_current(p_event uuid)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_acceptance_recipient_continuous(p_event)
 AND NOT EXISTS (SELECT 1 FROM public.project_acceptance_invalidation_history i WHERE i.decision_event_id=p_event)
 AND EXISTS (SELECT 1 FROM public.project_acceptance_decision_history h WHERE h.event_id=p_event
 AND (h.decision_type='AGREEMENT' OR public.epms_project_delivery_verifier_continuous(p_event)))
$$;
-- Before AND after: catch expiration before restoration as well as new losses.
CREATE OR REPLACE FUNCTION public.epms_project_acceptance_reconcile() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 INSERT INTO public.project_acceptance_invalidation_history(decision_event_id,cause,source_table)
 SELECT h.event_id,CASE WHEN NOT public.epms_project_acceptance_recipient_continuous(h.event_id)
 THEN 'RECIPIENT_ELIGIBILITY_LOST' ELSE 'DELIVERY_VERIFIER_ELIGIBILITY_LOST' END,TG_TABLE_NAME
 FROM public.project_acceptance_decision_history h
 WHERE NOT EXISTS (SELECT 1 FROM public.project_acceptance_invalidation_history i WHERE i.decision_event_id=h.event_id)
 AND (NOT public.epms_project_acceptance_recipient_continuous(h.event_id)
 OR (h.decision_type='VERIFICATION' AND NOT public.epms_project_delivery_verifier_continuous(h.event_id)))
 ON CONFLICT (decision_event_id) DO NOTHING;
 RETURN NULL;
END $$;
CREATE TRIGGER trg_v72_acceptance_before BEFORE INSERT OR UPDATE OR DELETE
 ON public.teams FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v72_acceptance_after AFTER INSERT OR UPDATE OR DELETE
 ON public.teams FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v72_acceptance_before BEFORE INSERT OR UPDATE OR DELETE
 ON public.team_leadership_assignments FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v72_acceptance_after AFTER INSERT OR UPDATE OR DELETE
 ON public.team_leadership_assignments FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v72_acceptance_before BEFORE INSERT OR UPDATE OR DELETE
 ON public.project_team_classifications FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v72_acceptance_after AFTER INSERT OR UPDATE OR DELETE
 ON public.project_team_classifications FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
-- Conservative cutover: temporary historical verifier losses before V72 cannot be reconstructed.
-- Preserve agreements and immutable original decisions; require fresh verification.
INSERT INTO public.project_acceptance_invalidation_history(decision_event_id,cause,source_table)
 SELECT event_id,'PRE_V72_VERIFICATION_RECONFIRMATION','migration_v72_reconfirmation'
 FROM public.project_acceptance_decision_history WHERE decision_type='VERIFICATION'
 ON CONFLICT (decision_event_id) DO NOTHING;
