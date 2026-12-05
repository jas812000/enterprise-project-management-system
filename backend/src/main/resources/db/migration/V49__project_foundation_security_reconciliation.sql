-- Phase 13 B2.5: close foundation mutation gaps before enabling commands.
CREATE TRIGGER trg_project_setup_catalog_fixed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.project_setup_statuses FOR EACH STATEMENT
    EXECUTE FUNCTION public.epms_project_terminology_closed();
CREATE TRIGGER trg_project_lifecycle_catalog_fixed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.project_lifecycle_statuses FOR EACH STATEMENT
    EXECUTE FUNCTION public.epms_project_terminology_closed();
CREATE TRIGGER trg_project_no_truncate BEFORE TRUNCATE ON public.projects
    FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_project_history_insert_closed BEFORE INSERT ON public.project_status_history
    FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_terminology_closed();
-- Future protected lifecycle commands must replace only the history INSERT guard
-- with a narrow writer boundary and retain UPDATE/DELETE/TRUNCATE protection.
