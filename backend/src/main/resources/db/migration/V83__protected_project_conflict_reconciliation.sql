-- B5.8: prevent newly introduced Project independence conflicts on either side of a relationship.
SELECT pg_advisory_xact_lock(1832,12);
LOCK TABLE public.team_memberships, public.project_management_assignments,
 public.project_team_participations IN SHARE ROW EXCLUSIVE MODE;

CREATE FUNCTION public.epms_project_conflict_exists(p_org uuid,p_project uuid,p_user uuid)
RETURNS boolean LANGUAGE sql VOLATILE SET search_path=pg_catalog AS $$
 SELECT EXISTS (
  SELECT 1 FROM public.project_management_assignments m
  JOIN public.project_team_participations p ON p.organization_id=m.organization_id AND p.project_id=m.project_id
  JOIN public.team_memberships t ON t.organization_id=p.organization_id AND t.team_id=p.team_id AND t.user_id=m.user_id
  WHERE m.organization_id=p_org AND m.ended_at IS NULL AND m.assignment_type IN ('PERMANENT','ACTING')
   AND p.ended_at IS NULL AND p.team_function_code='DEVELOPMENT' AND t.left_at IS NULL
   AND (p_project IS NULL OR m.project_id=p_project) AND (p_user IS NULL OR m.user_id=p_user)
 ) OR EXISTS (
  SELECT 1 FROM public.project_team_participations d
  JOIN public.project_team_participations i ON i.organization_id=d.organization_id AND i.project_id=d.project_id
  JOIN public.team_memberships dm ON dm.organization_id=d.organization_id AND dm.team_id=d.team_id AND dm.left_at IS NULL
  JOIN public.team_memberships im ON im.organization_id=i.organization_id AND im.team_id=i.team_id AND im.left_at IS NULL
   AND im.user_id=dm.user_id
  WHERE d.organization_id=p_org AND d.ended_at IS NULL AND i.ended_at IS NULL
   AND d.team_function_code='DEVELOPMENT' AND i.team_function_code IN ('REVIEW','RETURN_ASSESSMENT')
   AND (p_project IS NULL OR d.project_id=p_project) AND (p_user IS NULL OR dm.user_id=p_user)
 ) OR EXISTS (
  SELECT 1 FROM public.project_management_assignments pm
  JOIN public.project_management_assignments pad ON pad.organization_id=pm.organization_id AND pad.user_id=pm.user_id
  WHERE pm.organization_id=p_org AND pm.project_id IS NOT NULL AND pad.section_id IS NOT NULL
   AND pm.ended_at IS NULL AND pad.ended_at IS NULL
   AND pm.assignment_type IN ('PERMANENT','ACTING') AND pad.assignment_type IN ('PERMANENT','ACTING')
   AND (p_project IS NULL OR pm.project_id=p_project) AND (p_user IS NULL OR pm.user_id=p_user)
 )
$$;
ALTER FUNCTION public.epms_project_conflict_exists(uuid,uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_conflict_exists(uuid,uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

-- Fail closed on existing conflicts: never silently terminate membership or rewrite history.
DO $$
BEGIN
 IF EXISTS (SELECT 1 FROM public.project_management_assignments m
  WHERE m.ended_at IS NULL AND public.epms_project_conflict_exists(m.organization_id,NULL,NULL))
 OR EXISTS (SELECT 1 FROM public.project_team_participations p
  WHERE p.ended_at IS NULL AND public.epms_project_conflict_exists(p.organization_id,NULL,NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Existing Project independence conflict; reconcile before migration';
 END IF;
END $$;

-- Existing V28/V82 guards acquire this same lock before writes. The volatile
-- check reads current committed state and the current transaction's inserted row.
-- Reject stale snapshot membership inserts just as V82 rejects stale relationship inserts.
CREATE FUNCTION public.epms_project_conflict_insert_guard() RETURNS trigger
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_project uuid; v_user uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project conflict check requires Read Committed isolation';
 END IF;
 IF TG_TABLE_NAME='team_memberships' THEN
  v_user:=NEW.user_id;
 ELSIF TG_TABLE_NAME='project_management_assignments' THEN
  IF NEW.assignment_type='ALTERNATE' THEN RETURN NEW; END IF;
  v_user:=NEW.user_id;
 ELSIF TG_TABLE_NAME='project_team_participations' THEN
  v_project:=NEW.project_id;
 ELSE
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Unsupported Project conflict trigger';
 END IF;
 IF public.epms_project_conflict_exists(NEW.organization_id,v_project,v_user) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project independence conflict';
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_conflict_insert_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_conflict_insert_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_project_conflict_membership AFTER INSERT ON public.team_memberships
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_conflict_insert_guard();
CREATE TRIGGER trg_project_conflict_management AFTER INSERT ON public.project_management_assignments
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_conflict_insert_guard();
CREATE TRIGGER trg_project_conflict_participation AFTER INSERT ON public.project_team_participations
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_conflict_insert_guard();
