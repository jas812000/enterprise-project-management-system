-- B8.1 foundation: catalog only, no recipient routing or delivery side effects.
CREATE TABLE public.project_notification_event_types (
 code varchar(60) PRIMARY KEY CHECK (code ~ '^[A-Z][A-Z0-9_]*$'),
 description text NOT NULL CHECK (btrim(description) <> ''),
 category varchar(20) NOT NULL CHECK (category IN ('LIFECYCLE','MANAGEMENT','PARTICIPATION','ASSURANCE'))
);
INSERT INTO public.project_notification_event_types(code,description,category) VALUES
 ('PROJECT_FINALIZED','Project setup finalized','LIFECYCLE'),
 ('PROJECT_STARTED','Project execution started','LIFECYCLE'),
 ('PROJECT_HELD','Project placed on hold','LIFECYCLE'),
 ('PROJECT_RESUMED','Project resumed','LIFECYCLE'),
 ('PROJECT_CANCELLED','Project cancelled','LIFECYCLE'),
 ('PROJECT_ARCHIVED','Project archived','LIFECYCLE'),
 ('PROJECT_DELIVERED','Recipient acceptance recorded','LIFECYCLE'),
 ('PROJECT_COMPLETED','Project closeout completed','LIFECYCLE'),
 ('PROJECT_MANAGER_REPLACED','Project manager replaced','MANAGEMENT'),
 ('PAD_MANAGER_REPLACED','PAD manager replaced','MANAGEMENT'),
 ('MANAGEMENT_SUCCESSION','Emergency management succession','MANAGEMENT'),
 ('MANAGEMENT_VACANCY','Management authority vacant','MANAGEMENT'),
 ('PROJECT_TEAM_REMOVED','Project Team participation ended','PARTICIPATION'),
 ('PROJECT_TEAM_REPLACED','Project Team replaced','PARTICIPATION'),
 ('INTERIM_REVIEW_RECORDED','Interim review recorded','ASSURANCE'),
 ('FINAL_REVIEW_REQUESTED','Final review requested','ASSURANCE'),
 ('PROJECT_RETURNED','Project returned for corrections','ASSURANCE');
REVOKE ALL ON TABLE public.project_notification_event_types
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT ON TABLE public.project_notification_event_types TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_notification_event_types_immutable
 BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_notification_event_types
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
