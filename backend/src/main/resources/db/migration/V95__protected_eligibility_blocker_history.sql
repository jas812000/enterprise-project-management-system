-- System-verifiable blocker episodes; manual blocker workflow is not introduced here.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_eligibility_blocker_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL, project_id uuid NOT NULL, actor_user_id uuid NOT NULL,
 project_version bigint NOT NULL CHECK (project_version>0),
 blocker_code text NOT NULL CHECK (blocker_code IN ('MANAGEMENT_VACANCY','EXECUTION_ELIGIBILITY')),
 operation_code text NOT NULL CHECK (operation_code IN ('OPEN','RESOLVED')),
 reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(project_id,project_version,blocker_code,operation_code),
 FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY (organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
REVOKE ALL ON public.project_eligibility_blocker_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_eligibility_blocker_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_eligibility_blocker_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_eligibility_blocker_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_project_record_eligibility_blocker() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF NEW.operation_code IN ('SECURITY_HOLD','TEAM_HOLD') THEN
  INSERT INTO public.project_eligibility_blocker_history(organization_id,project_id,actor_user_id,
   project_version,blocker_code,operation_code,reason)
  VALUES(NEW.organization_id,NEW.project_id,NEW.changed_by_user_id,NEW.project_version,
   CASE WHEN NEW.operation_code='SECURITY_HOLD' THEN 'MANAGEMENT_VACANCY' ELSE 'EXECUTION_ELIGIBILITY' END,
   'OPEN',NEW.comment);
 ELSIF NEW.operation_code='RESUME' THEN
  IF NOT public.epms_project_execution_ready(NEW.project_id) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Unresolved execution eligibility blocker';
  END IF;
  INSERT INTO public.project_eligibility_blocker_history(organization_id,project_id,actor_user_id,
   project_version,blocker_code,operation_code,reason)
  SELECT NEW.organization_id,NEW.project_id,NEW.changed_by_user_id,NEW.project_version,
   latest.blocker_code,'RESOLVED',NEW.comment FROM (
    SELECT DISTINCT ON (h.blocker_code) h.blocker_code,h.operation_code
    FROM public.project_eligibility_blocker_history h WHERE h.project_id=NEW.project_id
    ORDER BY h.blocker_code,h.project_version DESC) latest WHERE latest.operation_code='OPEN';
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_record_eligibility_blocker() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_record_eligibility_blocker()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_project_record_eligibility_blocker AFTER INSERT ON public.project_status_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_record_eligibility_blocker();
