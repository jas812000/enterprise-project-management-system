-- B6.2: actorless, protected temporal eligibility observation.
-- Expiration itself is not a human revocation. Existing current-time authority
-- predicates remain authoritative, and no human identity is synthesized.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_temporal_role_expiration_events (
 assignment_id uuid PRIMARY KEY REFERENCES public.security_user_roles(assignment_id),
 organization_id uuid NOT NULL,
 user_id uuid NOT NULL,
 role_code text NOT NULL CHECK (role_code IN
  ('PROJECT_MANAGER','PROJECT_ASSURANCE_DELIVERY_MANAGER','TEAM_LEAD')),
 expired_at timestamptz NOT NULL,
 observed_at timestamptz NOT NULL,
 processor_kind text NOT NULL DEFAULT 'SYSTEM' CHECK (processor_kind='SYSTEM'),
 FOREIGN KEY (organization_id,user_id) REFERENCES public.users(organization_id,user_id),
 CHECK (observed_at>=expired_at)
);
CREATE TABLE public.project_temporal_eligibility_impacts (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 role_assignment_id uuid NOT NULL REFERENCES public.project_temporal_role_expiration_events(assignment_id),
 management_assignment_id uuid REFERENCES public.project_management_assignments(assignment_id),
 leadership_assignment_id uuid REFERENCES public.team_leadership_assignments(team_leadership_assignment_id),
 project_id uuid REFERENCES public.projects(project_id),
 impact_code text NOT NULL CHECK (impact_code IN
  ('MANAGEMENT_INELIGIBLE','MANAGEMENT_ALTERNATE_INELIGIBLE','TEAM_LEAD_INELIGIBLE','DEVELOPMENT_INELIGIBLE')),
 observed_at timestamptz NOT NULL,
 CHECK (CASE WHEN impact_code IN ('MANAGEMENT_INELIGIBLE','MANAGEMENT_ALTERNATE_INELIGIBLE')
  THEN management_assignment_id IS NOT NULL AND leadership_assignment_id IS NULL AND project_id IS NULL
  WHEN impact_code='TEAM_LEAD_INELIGIBLE' THEN leadership_assignment_id IS NOT NULL
   AND management_assignment_id IS NULL AND project_id IS NULL
  ELSE leadership_assignment_id IS NOT NULL AND management_assignment_id IS NULL AND project_id IS NOT NULL END)
);
CREATE UNIQUE INDEX ux_project_temporal_impact ON public.project_temporal_eligibility_impacts
 (role_assignment_id,management_assignment_id,leadership_assignment_id,project_id,impact_code) NULLS NOT DISTINCT;
REVOKE ALL ON public.project_temporal_role_expiration_events,public.project_temporal_eligibility_impacts
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_temporal_role_expiration_events,public.project_temporal_eligibility_impacts
 TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_temporal_expiration_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_temporal_role_expiration_events FOR EACH STATEMENT
 EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_project_temporal_impacts_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_temporal_eligibility_impacts FOR EACH STATEMENT
 EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE INDEX ix_security_user_roles_temporal_pending ON public.security_user_roles(valid_until,assignment_id)
 WHERE revoked_at IS NULL AND valid_until IS NOT NULL;

-- No actor, target, timestamp or severity can be supplied by the caller.
-- Global security lock serializes the sweep with protected relationship writers.
CREATE FUNCTION public.epms_project_system_observe_expirations() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE r record; o record; v_now timestamptz; v_count integer:=0;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_now:=clock_timestamp();
 FOR r IN SELECT a.assignment_id,a.user_id,a.valid_until,u.organization_id,s.code
  FROM public.security_user_roles a JOIN public.users u ON u.user_id=a.user_id
  JOIN public.security_roles s ON s.role_id=a.role_id
  WHERE a.revoked_at IS NULL AND a.valid_until<=v_now
   AND s.code IN ('PROJECT_MANAGER','PROJECT_ASSURANCE_DELIVERY_MANAGER','TEAM_LEAD')
   AND NOT EXISTS (SELECT 1 FROM public.project_temporal_role_expiration_events e
    WHERE e.assignment_id=a.assignment_id)
  ORDER BY a.valid_until,a.assignment_id LIMIT 250 LOOP
  INSERT INTO public.project_temporal_role_expiration_events
   (assignment_id,organization_id,user_id,role_code,expired_at,observed_at)
  VALUES(r.assignment_id,r.organization_id,r.user_id,r.code,r.valid_until,v_now);
  INSERT INTO public.project_temporal_eligibility_impacts
   (role_assignment_id,management_assignment_id,impact_code,observed_at)
  SELECT r.assignment_id,m.assignment_id,CASE WHEN m.assignment_type='ALTERNATE'
   THEN 'MANAGEMENT_ALTERNATE_INELIGIBLE' ELSE 'MANAGEMENT_INELIGIBLE' END,v_now
  FROM public.project_management_assignments m
  WHERE m.organization_id=r.organization_id AND m.user_id=r.user_id AND m.ended_at IS NULL
   AND m.appointed_at<=v_now
   AND ((r.code='PROJECT_MANAGER' AND m.operational_function_code='PROJECT_MANAGEMENT')
    OR (r.code='PROJECT_ASSURANCE_DELIVERY_MANAGER'
     AND m.operational_function_code='PROJECT_ASSURANCE_DELIVERY'))
   AND CASE WHEN m.assignment_type='ALTERNATE' THEN NOT coalesce(public.epms_project_alternate_eligible(
     m.organization_id,m.project_id,CASE WHEN m.project_id IS NULL THEN 'PAD' ELSE 'PM' END,m.user_id),false)
    WHEN m.project_id IS NOT NULL THEN NOT public.epms_project_effective_pm(m.user_id,m.project_id,'PROJECT_UPDATE')
    ELSE NOT public.epms_project_pad_has_authority(m.user_id,m.section_id,'PROJECT_PAD_OVERSIGHT_READ') END
  ON CONFLICT DO NOTHING;
  IF r.code='TEAM_LEAD' THEN
   INSERT INTO public.project_temporal_eligibility_impacts
    (role_assignment_id,leadership_assignment_id,impact_code,observed_at)
   SELECT r.assignment_id,l.team_leadership_assignment_id,'TEAM_LEAD_INELIGIBLE',v_now
   FROM public.team_leadership_assignments l WHERE l.rbac_assignment_id=r.assignment_id
    AND l.organization_id=r.organization_id AND l.ended_at IS NULL
   ON CONFLICT DO NOTHING;
   INSERT INTO public.project_temporal_eligibility_impacts
    (role_assignment_id,leadership_assignment_id,project_id,impact_code,observed_at)
   SELECT DISTINCT r.assignment_id,l.team_leadership_assignment_id,d.project_id,'DEVELOPMENT_INELIGIBLE',v_now
   FROM public.team_leadership_assignments l JOIN public.project_team_participations p
    ON p.team_id=l.team_id AND p.organization_id=l.organization_id
   JOIN public.projects d ON d.project_id=p.project_id AND d.organization_id=p.organization_id
   WHERE l.rbac_assignment_id=r.assignment_id AND l.organization_id=r.organization_id AND l.ended_at IS NULL
    AND p.ended_at IS NULL AND p.assigned_at<=v_now AND p.team_function_code='DEVELOPMENT'
    AND NOT d.is_archived AND d.setup_status_code='FINALIZED' AND d.lifecycle_status_code='IN_PROGRESS'
    AND NOT public.epms_project_has_eligible_development(d.project_id)
   ON CONFLICT DO NOTHING;
  END IF;
  v_count:=v_count+1;
 END LOOP;
 -- Also observe clock-driven changes in dormant management eligibility and
 -- restoration, even where no role or relationship mutation has occurred.
 FOR o IN SELECT DISTINCT organization_id FROM public.project_management_assignments
  WHERE assignment_type='ALTERNATE' AND ended_at IS NULL ORDER BY organization_id LOOP
  PERFORM public.epms_project_record_alternate_eligibility(o.organization_id,'TEMPORAL_SWEEP',NULL);
 END LOOP;
 RETURN v_count;
END $$;
ALTER FUNCTION public.epms_project_system_observe_expirations() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_system_observe_expirations()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_system_observe_expirations() TO epms_rbac_runtime;
