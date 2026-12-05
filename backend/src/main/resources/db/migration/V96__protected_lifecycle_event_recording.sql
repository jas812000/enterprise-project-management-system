-- Transactional lifecycle and review event recording, no external delivery.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_lifecycle_notification_events (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), organization_id uuid NOT NULL, project_id uuid NOT NULL,
 actor_user_id uuid NOT NULL, project_version bigint NOT NULL CHECK (project_version>0),
 event_code varchar(60) NOT NULL REFERENCES public.project_notification_event_types(code),
 severity text NOT NULL CHECK (severity IN ('NORMAL','HIGH','CRITICAL')),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(project_id,project_version,event_code),
 FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY (organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
REVOKE ALL ON public.project_lifecycle_notification_events FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_lifecycle_notification_events TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_lifecycle_notification_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_lifecycle_notification_events FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_project_record_lifecycle_notification() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_code text; v_severity text:='NORMAL';
BEGIN
 v_code:=CASE NEW.operation_code WHEN 'START' THEN 'PROJECT_STARTED' WHEN 'HOLD' THEN 'PROJECT_HELD'
  WHEN 'SECURITY_HOLD' THEN 'PROJECT_HELD' WHEN 'TEAM_HOLD' THEN 'PROJECT_HELD'
  WHEN 'RESUME' THEN 'PROJECT_RESUMED' WHEN 'CANCEL' THEN 'PROJECT_CANCELLED' END;
 IF v_code IS NULL THEN RETURN NEW; END IF;
 IF NEW.operation_code IN ('SECURITY_HOLD','TEAM_HOLD') THEN v_severity:='CRITICAL'; END IF;
 INSERT INTO public.project_lifecycle_notification_events(organization_id,project_id,actor_user_id,
  project_version,event_code,severity)
 VALUES(NEW.organization_id,NEW.project_id,NEW.changed_by_user_id,NEW.project_version,v_code,v_severity);
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_record_lifecycle_notification() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_record_lifecycle_notification()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_project_record_lifecycle_notification AFTER INSERT ON public.project_status_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_record_lifecycle_notification();
CREATE FUNCTION public.epms_project_record_review_notification() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 INSERT INTO public.project_lifecycle_notification_events(organization_id,project_id,actor_user_id,
  project_version,event_code,severity)
 VALUES(NEW.organization_id,NEW.project_id,NEW.actor_user_id,NEW.project_version,'INTERIM_REVIEW_RECORDED','NORMAL');
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_record_review_notification() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_record_review_notification()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_project_record_review_notification AFTER INSERT ON public.project_interim_review_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_record_review_notification();
