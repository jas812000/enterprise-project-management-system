-- V70: permanently invalidate acceptance decisions when recipient authority is lost.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_acceptance_invalidation_history (
 decision_event_id uuid PRIMARY KEY REFERENCES public.project_acceptance_decision_history(event_id),
 cause text NOT NULL CHECK (cause IN ('PRE_V70_RECONFIRMATION','RECIPIENT_ELIGIBILITY_LOST')),
 source_table text NOT NULL,
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_project_acceptance_invalidation_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_acceptance_invalidation_history FOR EACH STATEMENT
 EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.project_acceptance_invalidation_history
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_acceptance_invalidation_history TO epms_rbac_function_owner;
-- Conservative cutover: historical transient losses cannot be reconstructed reliably.
-- Require new agreement and verification for all decisions recorded before V70.
INSERT INTO public.project_acceptance_invalidation_history(decision_event_id,cause,source_table)
 SELECT event_id,'PRE_V70_RECONFIRMATION','migration_v70'
 FROM public.project_acceptance_decision_history;
-- A MEMBER grant is unique while unrevoked; V12 protects its identity and validity dates.
-- Requiring the same uninterrupted grant also handles expiration without a database write.
CREATE FUNCTION public.epms_project_acceptance_recipient_continuous(p_event uuid)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.project_acceptance_decision_history h
 JOIN public.project_acceptance_recipient_history r ON r.organization_id=h.organization_id
  AND r.project_id=h.project_id AND r.project_version=h.designation_version
 JOIN public.security_user_roles a ON a.user_id=r.recipient_user_id
 JOIN public.security_roles sr ON sr.role_id=a.role_id
 WHERE h.event_id=p_event AND sr.code='MEMBER' AND a.revoked_at IS NULL
  AND a.valid_from<=h.occurred_at AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
  AND public.epms_project_recipient_eligible(r.recipient_user_id,h.project_id))
$$;
REVOKE ALL ON FUNCTION public.epms_project_acceptance_recipient_continuous(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_acceptance_recipient_continuous(uuid) OWNER TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_project_acceptance_decision_current(p_event uuid)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_acceptance_recipient_continuous(p_event)
 AND NOT EXISTS (SELECT 1 FROM public.project_acceptance_invalidation_history i
  WHERE i.decision_event_id=p_event)
$$;
REVOKE ALL ON FUNCTION public.epms_project_acceptance_decision_current(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_acceptance_decision_current(uuid) OWNER TO epms_rbac_function_owner;
-- Security changes and acceptance commands serialize on the existing global lock.
-- The BEFORE statement acquires the lock before row modifications. AFTER observes
-- the completed statement. Existing account/RBAC/Team histories retain actor attribution.
CREATE FUNCTION public.epms_project_acceptance_reconcile() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF TG_WHEN='AFTER' THEN
  INSERT INTO public.project_acceptance_invalidation_history(decision_event_id,cause,source_table)
   SELECT h.event_id,'RECIPIENT_ELIGIBILITY_LOST',TG_TABLE_NAME
   FROM public.project_acceptance_decision_history h
   WHERE NOT EXISTS (SELECT 1 FROM public.project_acceptance_invalidation_history i
     WHERE i.decision_event_id=h.event_id)
    AND NOT public.epms_project_acceptance_recipient_continuous(h.event_id)
   ON CONFLICT (decision_event_id) DO NOTHING;
 END IF;
 RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_acceptance_reconcile()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_acceptance_reconcile() OWNER TO epms_rbac_function_owner;
CREATE TRIGGER trg_v70_acceptance_before BEFORE UPDATE OF is_active,is_archived,account_type_id,organization_id
 ON public.users FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_after AFTER UPDATE OF is_active,is_archived,account_type_id,organization_id
 ON public.users FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_before BEFORE INSERT OR UPDATE OR DELETE
 ON public.security_user_roles FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_after AFTER INSERT OR UPDATE OR DELETE
 ON public.security_user_roles FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_before BEFORE UPDATE OR DELETE
 ON public.security_roles FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_after AFTER UPDATE OR DELETE
 ON public.security_roles FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_before BEFORE UPDATE OR DELETE
 ON public.security_permissions FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_after AFTER UPDATE OR DELETE
 ON public.security_permissions FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_before BEFORE INSERT OR UPDATE OR DELETE
 ON public.security_role_permissions FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_after AFTER INSERT OR UPDATE OR DELETE
 ON public.security_role_permissions FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_before BEFORE UPDATE OR DELETE
 ON public.account_types FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_after AFTER UPDATE OR DELETE
 ON public.account_types FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_before BEFORE INSERT OR UPDATE OR DELETE
 ON public.project_management_assignments FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_after AFTER INSERT OR UPDATE OR DELETE
 ON public.project_management_assignments FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_before BEFORE INSERT OR UPDATE OR DELETE
 ON public.project_team_participations FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_after AFTER INSERT OR UPDATE OR DELETE
 ON public.project_team_participations FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_before BEFORE INSERT OR UPDATE OR DELETE
 ON public.team_memberships FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_after AFTER INSERT OR UPDATE OR DELETE
 ON public.team_memberships FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_before BEFORE UPDATE OF is_archived,project_manager_user_id
 ON public.projects FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
CREATE TRIGGER trg_v70_acceptance_after AFTER UPDATE OF is_archived,project_manager_user_id
 ON public.projects FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_acceptance_reconcile();
-- Evaluate only the latest decision; invalidation must never fall back to an older approval.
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
  WHERE s.project_id=p_project
 )
 SELECT jsonb_build_object('projectId',p_project,'version',p_version,'items',i.items,
  'recipientUserId',r.recipient_user_id,'recipientDesignationVersion',r.project_version,
  'recipientEligible',coalesce(r.eligible,false))
 FROM criterion_items i LEFT JOIN recipient r ON true
$$;
-- Preserve existing owner and closed internal ACL explicitly.
REVOKE ALL ON FUNCTION public.epms_project_acceptance_snapshot(uuid,bigint)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_acceptance_snapshot(uuid,bigint) OWNER TO epms_rbac_function_owner;
