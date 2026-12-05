-- B5.10 partial: enforce archival postconditions independently of the command.
SELECT pg_advisory_xact_lock(1832,12);
LOCK TABLE public.projects, public.project_management_assignments,
 public.project_team_participations IN SHARE ROW EXCLUSIVE MODE;
CREATE FUNCTION public.epms_project_archive_postcondition() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF NOT NEW.is_archived OR OLD.is_archived THEN RETURN NEW; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 IF NEW.project_manager_user_id IS NOT NULL OR EXISTS (
  SELECT 1 FROM public.project_management_assignments m
  WHERE m.organization_id=NEW.organization_id AND m.project_id=NEW.project_id AND m.ended_at IS NULL
 ) OR EXISTS (
  SELECT 1 FROM public.project_team_participations p
  WHERE p.organization_id=NEW.organization_id AND p.project_id=NEW.project_id AND p.ended_at IS NULL
 ) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Archived Project must have no open participation';
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_archive_postcondition() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_archive_postcondition()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_project_archive_postcondition BEFORE UPDATE OF is_archived ON public.projects
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_archive_postcondition();
