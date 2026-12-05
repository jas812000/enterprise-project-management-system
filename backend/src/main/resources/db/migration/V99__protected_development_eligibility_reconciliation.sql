-- B6.2: reconcile Development Team eligibility at the final transaction state.
SELECT pg_advisory_xact_lock(1832,12);

-- Preserve V94 readiness semantics, but attribute a TEAM_HOLD only to actual loss
-- of all eligible Development Teams. PM vacancy continues through its own path.
CREATE FUNCTION public.epms_project_has_eligible_development(p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS (SELECT 1 FROM public.project_team_participations p
 JOIN public.project_team_classifications c ON c.classification_id=p.classification_id
  AND c.organization_id=p.organization_id AND c.team_id=p.team_id
  AND c.team_function_code=p.team_function_code
 WHERE p.project_id=p_project AND p.team_function_code='DEVELOPMENT'
  AND p.ended_at IS NULL AND p.assigned_at<=clock_timestamp()
  AND c.ended_at IS NULL AND c.classified_at<=clock_timestamp()
  AND public.epms_project_team_eligible(p.team_id,p.organization_id))
$$;
ALTER FUNCTION public.epms_project_has_eligible_development(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_has_eligible_development(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

-- Private reconciliation; only protected trigger paths may supply attribution.
-- Limit the scan to Projects related to the changed resource. The existing
-- lifecycle writer supplies version checks, immutable history, blockers and events.
CREATE FUNCTION public.epms_project_reconcile_development_loss(p_org uuid,p_actor uuid,
 p_team uuid,p_project uuid,p_user uuid,p_source text) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE;
BEGIN
 IF p_org IS NULL OR p_actor IS NULL OR (p_team IS NULL AND p_project IS NULL AND p_user IS NULL)
  OR NOT EXISTS (SELECT 1 FROM public.users u WHERE u.organization_id=p_org AND u.user_id=p_actor)
 THEN RETURN; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 FOR d IN SELECT q.* FROM public.projects q WHERE q.organization_id=p_org
  AND q.setup_status_code='FINALIZED' AND q.lifecycle_status_code='IN_PROGRESS' AND NOT q.is_archived
  AND (q.project_id=p_project OR EXISTS (
   SELECT 1 FROM public.project_team_participations p WHERE p.project_id=q.project_id
    AND p.organization_id=p_org AND p.team_function_code='DEVELOPMENT' AND p.ended_at IS NULL
    AND (p.team_id=p_team OR EXISTS (SELECT 1 FROM public.team_leadership_assignments l
      WHERE l.organization_id=p_org AND l.team_id=p.team_id AND l.user_id=p_user))))
  ORDER BY q.project_id FOR UPDATE OF q LOOP
  IF NOT public.epms_project_has_eligible_development(d.project_id) THEN
   PERFORM public.epms_project_write_lifecycle(p_actor,d.project_id,'TEAM_HOLD',d.version,
    'RESOURCE_UNAVAILABLE','Development eligibility lost: '||p_source);
  END IF;
 END LOOP;
END $$;
ALTER FUNCTION public.epms_project_reconcile_development_loss(uuid,uuid,uuid,uuid,uuid,text)
 OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_reconcile_development_loss(uuid,uuid,uuid,uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

-- Only loss-related UPDATEs with a recorded actor are handled here. Actorless
-- temporal expiration is deliberately left to the subsequent protected sweep.
CREATE FUNCTION public.epms_project_reconcile_development_change(p_source text,p_old jsonb,p_new jsonb)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_actor uuid; v_team uuid; v_project uuid; v_user uuid;
BEGIN
 v_org:=(p_new->>'organization_id')::uuid;
 CASE p_source
 WHEN 'users' THEN
  IF NOT ((p_old->>'is_active'='true' AND p_new->>'is_active'='false')
   OR (p_old->>'is_archived'='false' AND p_new->>'is_archived'='true')
   OR p_old->>'account_type_id' IS DISTINCT FROM p_new->>'account_type_id') THEN RETURN; END IF;
  v_actor:=(p_new->>'updated_by_user_id')::uuid;
  v_user:=(p_new->>'user_id')::uuid;
 WHEN 'security_user_roles' THEN
  IF p_old->>'revoked_at' IS NOT NULL OR p_new->>'revoked_at' IS NULL
   OR NOT EXISTS (SELECT 1 FROM public.security_roles r WHERE r.role_id=(p_new->>'role_id')::uuid
    AND r.code='TEAM_LEAD') THEN RETURN; END IF;
  v_user:=(p_new->>'user_id')::uuid;
  SELECT organization_id INTO v_org FROM public.users WHERE user_id=v_user;
  v_actor:=(p_new->>'revoked_by_user_id')::uuid;
 WHEN 'team_memberships' THEN
  IF p_old->>'left_at' IS NOT NULL OR p_new->>'left_at' IS NULL THEN RETURN; END IF;
  v_actor:=(p_new->>'removed_by_user_id')::uuid;
  v_team:=(p_new->>'team_id')::uuid;
 WHEN 'team_leadership_assignments' THEN
  IF p_old->>'ended_at' IS NOT NULL OR p_new->>'ended_at' IS NULL THEN RETURN; END IF;
  v_actor:=(p_new->>'ended_by_user_id')::uuid;
  v_team:=(p_new->>'team_id')::uuid;
 WHEN 'project_team_classifications' THEN
  IF p_old->>'ended_at' IS NOT NULL OR p_new->>'ended_at' IS NULL THEN RETURN; END IF;
  v_actor:=(p_new->>'ended_by_user_id')::uuid;
  v_team:=(p_new->>'team_id')::uuid;
 WHEN 'project_team_participations' THEN
  IF p_old->>'ended_at' IS NOT NULL OR p_new->>'ended_at' IS NULL
   OR p_new->>'team_function_code'<>'DEVELOPMENT' THEN RETURN; END IF;
  v_actor:=(p_new->>'ended_by_user_id')::uuid;
  v_project:=(p_new->>'project_id')::uuid;
 WHEN 'teams' THEN
  IF p_old->>'lifecycle_status'<>'ACTIVE' OR p_new->>'lifecycle_status'='ACTIVE' THEN RETURN; END IF;
  v_actor:=(p_new->>'updated_by_user_id')::uuid;
  v_team:=(p_new->>'team_id')::uuid;
 ELSE RETURN;
 END CASE;
 PERFORM public.epms_project_reconcile_development_loss(v_org,v_actor,v_team,v_project,v_user,p_source);
END $$;
ALTER FUNCTION public.epms_project_reconcile_development_change(text,jsonb,jsonb) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_reconcile_development_change(text,jsonb,jsonb)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

CREATE OR REPLACE FUNCTION public.epms_project_alternate_eligibility_changed() RETURNS trigger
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
 -- Reuse the existing deferred queue for relevant loss mutations.
 IF TG_OP='UPDATE' THEN
  PERFORM public.epms_project_reconcile_development_change(TG_TABLE_NAME,to_jsonb(OLD),to_jsonb(NEW));
 END IF;
 RETURN NEW;
END $$;

-- Existing V97 trigger ownership and privileges are unchanged by replacement.
CREATE FUNCTION public.epms_project_development_change_trigger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM public.epms_project_reconcile_development_change(TG_TABLE_NAME,to_jsonb(OLD),to_jsonb(NEW));
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_development_change_trigger() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_development_change_trigger()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE CONSTRAINT TRIGGER trg_development_leadership_loss AFTER UPDATE ON public.team_leadership_assignments
 DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
 WHEN (OLD.ended_at IS NULL AND NEW.ended_at IS NOT NULL)
 EXECUTE FUNCTION public.epms_project_development_change_trigger();
CREATE CONSTRAINT TRIGGER trg_development_classification_loss AFTER UPDATE ON public.project_team_classifications
 DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
 WHEN (OLD.ended_at IS NULL AND NEW.ended_at IS NOT NULL)
 EXECUTE FUNCTION public.epms_project_development_change_trigger();
CREATE CONSTRAINT TRIGGER trg_development_team_loss AFTER UPDATE ON public.teams
 DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
 WHEN (OLD.lifecycle_status='ACTIVE' AND NEW.lifecycle_status<>'ACTIVE')
 EXECUTE FUNCTION public.epms_project_development_change_trigger();
