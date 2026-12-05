-- B6.2: preserve dormant designations on direct eligibility loss and record confidential coverage alerts.
SELECT pg_advisory_xact_lock(1832,12);
CREATE OR REPLACE FUNCTION public.epms_project_reconcile_management_security(p_actor uuid,p_target uuid,
 p_source uuid,p_kind text,p_emergency boolean,p_reason text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE m public.project_management_assignments%ROWTYPE; d public.projects%ROWTYPE;
 v_scope text; v_project uuid; v_result text; v_now timestamptz; g record; v_outcome text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_kind='ACCOUNT' THEN
  IF NOT EXISTS (SELECT 1 FROM public.team_account_lifecycle_events e
   WHERE e.event_id=p_source AND e.actor_user_id=p_actor AND e.target_user_id=p_target
   AND e.reason=btrim(p_reason) AND p_emergency=(e.event_type IN
    ('ACCOUNT_SECURITY','EMERGENCY_DEACTIVATION','EMERGENCY_TERMINATION'))) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Unverified account event';
  END IF;
 ELSIF p_kind='ROLE' THEN
  IF NOT EXISTS (SELECT 1 FROM public.security_user_roles r
   WHERE r.assignment_id=p_source AND r.user_id=p_target AND r.revoked_by_user_id=p_actor
   AND r.revoked_at IS NOT NULL) OR NOT p_emergency THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Unverified role event';
  END IF;
 ELSE
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Unknown management security event';
 END IF;
 FOR m IN SELECT * FROM public.project_management_assignments
  WHERE user_id=p_target AND ended_at IS NULL
   AND operational_function_code IN ('PROJECT_MANAGEMENT','PROJECT_ASSURANCE_DELIVERY')
  ORDER BY CASE WHEN assignment_type='ALTERNATE' THEN 0 ELSE 1 END,assignment_id LOOP
  v_scope:=CASE WHEN m.project_id IS NOT NULL THEN 'PM' ELSE 'PAD' END;
  v_project:=m.project_id;
  IF v_scope='PAD' THEN
   SELECT project_id INTO v_project FROM public.projects WHERE organization_id=m.organization_id
    AND NOT is_archived AND (setup_status_code='PENDING_SETUP' OR lifecycle_status_code IN
     ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED','ON_HOLD'))
    ORDER BY project_id LIMIT 1;
  END IF;
  IF m.assignment_type='ALTERNATE' THEN
   -- Preserve the dormant designation; activation always rechecks current eligibility.
   -- The deferred eligibility recorder observes the final transaction state.
   CONTINUE;
  ELSE
   IF v_scope='PM' AND public.epms_project_effective_pm(p_target,v_project,'PROJECT_READ')
    AND public.epms_project_effective_pm(p_target,v_project,'PROJECT_UPDATE')
    AND public.epms_project_effective_pm(p_target,v_project,'PROJECT_DEVELOPMENT_TEAM_ALLOCATE') THEN CONTINUE; END IF;
   IF v_scope='PAD' AND NOT EXISTS (SELECT 1 FROM unnest(ARRAY['PROJECT_PAD_TEAM_ALLOCATE',
    'PROJECT_PAD_OVERSIGHT_READ','PROJECT_PAD_REVIEW_COORDINATE','PROJECT_PAD_RETURN_COORDINATE',
    'PROJECT_PAD_DELIVERY_COORDINATE','PROJECT_PAD_CLOSEOUT_VERIFY']) AS permission(code)
    WHERE NOT public.epms_project_pad_has_authority(p_target,m.section_id,permission.code)) THEN CONTINUE; END IF;
   v_outcome:='VACANT';
   v_result:=NULL;
   IF p_emergency AND v_project IS NOT NULL THEN
    SELECT * INTO d FROM public.projects WHERE project_id=v_project AND NOT is_archived
     AND (setup_status_code='PENDING_SETUP' OR lifecycle_status_code IN
     ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED','ON_HOLD'));
    IF FOUND THEN
     -- A failed successor eligibility check must not prevent security revocation.
     BEGIN
      v_result:=public.epms_project_security_succession_internal(p_actor,v_project,v_scope,d.version,m.assignment_id,p_reason);
     EXCEPTION WHEN check_violation OR unique_violation THEN
      v_result:=NULL;
     END;
    END IF;
   END IF;
   IF v_result IS NOT NULL THEN v_outcome:='SUCCESSION'; END IF;
  END IF;
  IF v_outcome<>'SUCCESSION' THEN
   v_now:=clock_timestamp();
   UPDATE public.project_management_assignments SET ended_at=greatest(v_now,m.appointed_at),
    ended_by_user_id=p_actor,end_reason=btrim(p_reason) WHERE assignment_id=m.assignment_id AND ended_at IS NULL;
   IF v_outcome='ALTERNATE_REMOVED' AND v_scope='PM' THEN
    UPDATE public.projects SET version=version+1,updated_by_user_id=p_actor,updated_at=v_now
     WHERE project_id=m.project_id AND NOT is_archived RETURNING * INTO d;
    IF FOUND THEN
     INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
      VALUES(d.organization_id,d.project_id,p_actor,'SAVE',d.version,to_jsonb(d));
    END IF;
   END IF;
   IF v_outcome='VACANT' THEN
    -- Close linked PAD grant only; never revoke unrelated role assignments.
    FOR g IN SELECT r.assignment_id,r.valid_from FROM public.project_pad_role_grant_provenance p
     JOIN public.security_user_roles r ON r.assignment_id=p.role_assignment_id
     WHERE p.management_assignment_id=m.assignment_id AND r.revoked_at IS NULL LOOP
     UPDATE public.security_user_roles SET revoked_at=greatest(v_now,g.valid_from),revoked_by_user_id=p_actor
      WHERE assignment_id=g.assignment_id;
     INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
      VALUES(g.assignment_id,p_target,p_actor,'REVOKE',btrim(p_reason));
    END LOOP;
    -- Dormant slots cannot remain attached to a vacant appointment.
    FOR g IN SELECT assignment_id,appointed_at FROM public.project_management_assignments a
     WHERE a.ended_at IS NULL AND a.assignment_type='ALTERNATE'
      AND ((v_scope='PM' AND a.project_id=m.project_id) OR (v_scope='PAD' AND a.section_id=m.section_id)) LOOP
     UPDATE public.project_management_assignments SET ended_at=greatest(v_now,g.appointed_at),
      ended_by_user_id=p_actor,end_reason=btrim(p_reason) WHERE assignment_id=g.assignment_id;
     INSERT INTO public.project_management_revocation_history(assignment_id,actor_user_id,source_event_id,source_kind,outcome,reason)
      VALUES(g.assignment_id,p_actor,p_source,p_kind,'ALTERNATE_REMOVED',btrim(p_reason));
    END LOOP;
    IF v_scope='PM' THEN
     UPDATE public.projects SET project_manager_user_id=NULL,version=version+1,
      updated_by_user_id=p_actor,updated_at=v_now WHERE project_id=m.project_id AND NOT is_archived
      RETURNING * INTO d;
     IF FOUND THEN
      INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
       VALUES(d.organization_id,d.project_id,p_actor,'SAVE',d.version,to_jsonb(d));
      IF d.setup_status_code='FINALIZED' AND d.lifecycle_status_code IN
       ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED') THEN
       PERFORM public.epms_project_write_lifecycle(p_actor,d.project_id,'SECURITY_HOLD',d.version,
        'SECURITY_RESTRICTION',btrim(p_reason));
      END IF;
     END IF;
    END IF;
   END IF;
  END IF;
  INSERT INTO public.project_management_revocation_history(assignment_id,actor_user_id,source_event_id,source_kind,outcome,reason)
   VALUES(m.assignment_id,p_actor,p_source,p_kind,v_outcome,btrim(p_reason));
 END LOOP;
END $$;

CREATE TABLE public.project_alternate_eligibility_events (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 assignment_id uuid NOT NULL REFERENCES public.project_management_assignments(assignment_id),
 event_code text NOT NULL CHECK (event_code IN ('INELIGIBLE','COVERAGE_CHANGED','RESTORED')),
 eligible_count integer NOT NULL CHECK (eligible_count BETWEEN 0 AND 2),
 severity text NOT NULL CHECK (severity IN ('NORMAL','HIGH','CRITICAL')),
 source_table text NOT NULL,
 source_id uuid,
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 CHECK ((event_code='RESTORED' AND severity='NORMAL') OR
  (event_code<>'RESTORED' AND severity=CASE WHEN eligible_count=0 THEN 'CRITICAL' ELSE 'HIGH' END))
);
CREATE INDEX ix_project_alternate_eligibility_events_assignment
 ON public.project_alternate_eligibility_events(assignment_id,occurred_at DESC,event_id DESC);
REVOKE ALL ON public.project_alternate_eligibility_events FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_alternate_eligibility_events TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_alternate_eligibility_events_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_alternate_eligibility_events FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();

CREATE FUNCTION public.epms_project_record_alternate_eligibility(p_org uuid,p_source text,p_source_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a public.project_management_assignments%ROWTYPE; v_scope text; v_eligible boolean;
 v_count integer; v_previous public.project_alternate_eligibility_events%ROWTYPE; v_event text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 FOR a IN SELECT * FROM public.project_management_assignments WHERE organization_id=p_org
  AND assignment_type='ALTERNATE' AND ended_at IS NULL ORDER BY assignment_id LOOP
  v_scope:=CASE WHEN a.project_id IS NOT NULL THEN 'PM' ELSE 'PAD' END;
  v_eligible:=coalesce(public.epms_project_alternate_eligible(a.organization_id,a.project_id,v_scope,a.user_id),false);
  SELECT count(*) INTO v_count FROM public.project_management_assignments b
   WHERE b.organization_id=a.organization_id AND b.assignment_type='ALTERNATE' AND b.ended_at IS NULL
    AND b.project_id IS NOT DISTINCT FROM a.project_id AND b.section_id IS NOT DISTINCT FROM a.section_id
    AND public.epms_project_alternate_eligible(b.organization_id,b.project_id,v_scope,b.user_id);
  SELECT * INTO v_previous FROM public.project_alternate_eligibility_events e
   WHERE e.assignment_id=a.assignment_id ORDER BY occurred_at DESC,event_id DESC LIMIT 1;
  v_event:=NULL;
  IF NOT v_eligible THEN
   IF v_previous.event_id IS NULL OR v_previous.event_code='RESTORED' THEN v_event:='INELIGIBLE';
   ELSIF v_previous.eligible_count<>v_count THEN v_event:='COVERAGE_CHANGED'; END IF;
  ELSIF v_previous.event_id IS NOT NULL AND v_previous.event_code<>'RESTORED' THEN v_event:='RESTORED'; END IF;
  IF v_event IS NOT NULL THEN
   INSERT INTO public.project_alternate_eligibility_events(assignment_id,event_code,eligible_count,severity,
    source_table,source_id) VALUES(a.assignment_id,v_event,v_count,
    CASE WHEN v_event='RESTORED' THEN 'NORMAL' WHEN v_count=0 THEN 'CRITICAL' ELSE 'HIGH' END,
    p_source,p_source_id);
  END IF;
 END LOOP;
END $$;
ALTER FUNCTION public.epms_project_record_alternate_eligibility(uuid,text,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_record_alternate_eligibility(uuid,text,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

CREATE FUNCTION public.epms_project_alternate_eligibility_changed() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_source uuid;
BEGIN
 IF TG_TABLE_NAME='security_user_roles' THEN
  SELECT organization_id INTO v_org FROM public.users WHERE user_id=NEW.user_id;
  v_source:=NEW.assignment_id;
 ELSE
  v_org:=NEW.organization_id;
  v_source:=CASE TG_TABLE_NAME WHEN 'users' THEN (to_jsonb(NEW)->>'user_id')::uuid
   WHEN 'team_memberships' THEN (to_jsonb(NEW)->>'team_membership_id')::uuid
   WHEN 'project_management_assignments' THEN (to_jsonb(NEW)->>'assignment_id')::uuid
   WHEN 'project_team_participations' THEN (to_jsonb(NEW)->>'participation_id')::uuid END;
 END IF;
 PERFORM public.epms_project_record_alternate_eligibility(v_org,TG_TABLE_NAME,v_source);
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_alternate_eligibility_changed() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_alternate_eligibility_changed()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
-- Deferred until transaction completion to avoid transient alerts during atomic replacement.
CREATE CONSTRAINT TRIGGER trg_alt_eligibility_users AFTER INSERT OR UPDATE ON public.users
 DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.epms_project_alternate_eligibility_changed();
CREATE CONSTRAINT TRIGGER trg_alt_eligibility_security_user_roles AFTER INSERT OR UPDATE ON public.security_user_roles
 DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.epms_project_alternate_eligibility_changed();
CREATE CONSTRAINT TRIGGER trg_alt_eligibility_team_memberships AFTER INSERT OR UPDATE ON public.team_memberships
 DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.epms_project_alternate_eligibility_changed();
CREATE CONSTRAINT TRIGGER trg_alt_eligibility_project_management_assignments AFTER INSERT OR UPDATE ON public.project_management_assignments
 DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.epms_project_alternate_eligibility_changed();
CREATE CONSTRAINT TRIGGER trg_alt_eligibility_project_team_participations AFTER INSERT OR UPDATE ON public.project_team_participations
 DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.epms_project_alternate_eligibility_changed();
-- Capture pre-existing ineligible designations without modifying them.
DO $$
DECLARE v_org uuid;
BEGIN
 FOR v_org IN SELECT DISTINCT organization_id FROM public.project_management_assignments
  WHERE assignment_type='ALTERNATE' AND ended_at IS NULL LOOP
  PERFORM public.epms_project_record_alternate_eligibility(v_org,'MIGRATION',NULL);
 END LOOP;
END $$;
