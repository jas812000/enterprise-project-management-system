-- V63: durable authenticated governance denials; commit before translating to HTTP 403.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_governance_denial_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL REFERENCES public.organizations(organization_id),
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id),
 operation text NOT NULL CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS',
  'SECTION_HISTORY','CLASSIFICATION_READ','CLASSIFICATION_HISTORY','DENIAL_HISTORY')),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX ix_project_denial_org ON public.project_governance_denial_history
 (organization_id,occurred_at DESC,event_id DESC);
CREATE TRIGGER trg_project_denial_immutable BEFORE UPDATE OR DELETE
 ON public.project_governance_denial_history FOR EACH ROW
 EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_project_denial_no_truncate BEFORE TRUNCATE
 ON public.project_governance_denial_history FOR EACH STATEMENT
 EXECUTE FUNCTION public.epms_reject_security_history_mutation();
REVOKE ALL ON public.project_governance_denial_history
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_governance_denial_history TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_project_record_denial(p_actor uuid,p_operation text)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 INSERT INTO public.project_governance_denial_history(organization_id,actor_user_id,operation)
 SELECT organization_id,user_id,p_operation FROM public.users WHERE user_id=p_actor
$$;
REVOKE ALL ON FUNCTION public.epms_project_record_denial(uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_record_denial(uuid,text) OWNER TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_project_command_section_terminology_audited(p_actor uuid,p_section uuid,p_version bigint,p_name text,p_title text,p_description text,p_restore boolean,p_override boolean,p_override_reason text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_message text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN
  RETURN public.epms_project_command_section_terminology(p_actor,p_section,p_version,p_name,p_title,p_description,p_restore,p_override,p_override_reason);
 EXCEPTION WHEN insufficient_privilege THEN
  GET STACKED DIAGNOSTICS v_message=MESSAGE_TEXT;
  IF v_message IS DISTINCT FROM 'Terminology operation denied' THEN RAISE; END IF;
  PERFORM public.epms_project_record_denial(p_actor,'TERMINOLOGY');
  RETURN NULL;
 END;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_command_section_terminology_audited(uuid,uuid,bigint,text,text,text,boolean,boolean,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_command_section_terminology_audited(uuid,uuid,bigint,text,text,text,boolean,boolean,text) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_command_section_terminology_audited(uuid,uuid,bigint,text,text,text,boolean,boolean,text) TO epms_rbac_runtime;
REVOKE ALL ON FUNCTION public.epms_project_command_section_terminology(uuid,uuid,bigint,text,text,text,boolean,boolean,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE FUNCTION public.epms_project_command_team_classification_audited(p_actor uuid,p_team uuid,p_section uuid,p_function text,p_version bigint,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_message text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN
  RETURN public.epms_project_command_team_classification(p_actor,p_team,p_section,p_function,p_version,p_reason);
 EXCEPTION WHEN insufficient_privilege THEN
  GET STACKED DIAGNOSTICS v_message=MESSAGE_TEXT;
  IF v_message IS DISTINCT FROM 'Classification denied' THEN RAISE; END IF;
  PERFORM public.epms_project_record_denial(p_actor,'CLASSIFICATION');
  RETURN NULL;
 END;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_command_team_classification_audited(uuid,uuid,uuid,text,bigint,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_command_team_classification_audited(uuid,uuid,uuid,text,bigint,text) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_command_team_classification_audited(uuid,uuid,uuid,text,bigint,text) TO epms_rbac_runtime;
REVOKE ALL ON FUNCTION public.epms_project_command_team_classification(uuid,uuid,uuid,text,bigint,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE FUNCTION public.epms_project_read_sections_audited(p_actor uuid)
RETURNS TABLE (section_id uuid, operational_function_code text, display_name text, manager_display_title text, description text, version bigint) LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_message text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN
  RETURN QUERY SELECT * FROM public.epms_project_read_sections(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN
  GET STACKED DIAGNOSTICS v_message=MESSAGE_TEXT;
  IF v_message IS DISTINCT FROM 'Governance read denied' THEN RAISE; END IF;
  PERFORM public.epms_project_record_denial(p_actor,'SECTIONS');
  RETURN NEXT; RETURN;
 END;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_read_sections_audited(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_read_sections_audited(uuid) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_read_sections_audited(uuid) TO epms_rbac_runtime;
REVOKE ALL ON FUNCTION public.epms_project_read_sections(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE FUNCTION public.epms_project_read_section_history_v62_audited(p_actor uuid,p_resource uuid,p_limit integer,p_offset integer)
RETURNS TABLE (naming_history_id uuid, changed_by_user_id uuid, changed_at timestamptz, old_display_name text, new_display_name text, old_manager_title text, new_manager_title text, old_description text, new_description text, similarity_override boolean, override_reason text, similarity_conflicts text) LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_message text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN
  RETURN QUERY SELECT * FROM public.epms_project_read_section_history_v62(p_actor,p_resource,p_limit,p_offset);
 EXCEPTION WHEN insufficient_privilege THEN
  GET STACKED DIAGNOSTICS v_message=MESSAGE_TEXT;
  IF v_message IS DISTINCT FROM 'Governance read denied' THEN RAISE; END IF;
  PERFORM public.epms_project_record_denial(p_actor,'SECTION_HISTORY');
  RETURN NEXT; RETURN;
 END;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_read_section_history_v62_audited(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_read_section_history_v62_audited(uuid,uuid,integer,integer) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_read_section_history_v62_audited(uuid,uuid,integer,integer) TO epms_rbac_runtime;
REVOKE ALL ON FUNCTION public.epms_project_read_section_history_v62(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE FUNCTION public.epms_project_read_classification_audited(p_actor uuid,p_resource uuid)
RETURNS TABLE (classification_id uuid, team_id uuid, section_id uuid, operational_function_code text, team_function_code text, version bigint, classified_by_user_id uuid, classified_at timestamptz, classification_reason text, ended_at timestamptz, ended_by_user_id uuid, end_reason text) LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_message text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN
  RETURN QUERY SELECT * FROM public.epms_project_read_classification(p_actor,p_resource);
 EXCEPTION WHEN insufficient_privilege THEN
  GET STACKED DIAGNOSTICS v_message=MESSAGE_TEXT;
  IF v_message IS DISTINCT FROM 'Governance read denied' THEN RAISE; END IF;
  PERFORM public.epms_project_record_denial(p_actor,'CLASSIFICATION_READ');
  RETURN NEXT; RETURN;
 END;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_read_classification_audited(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_read_classification_audited(uuid,uuid) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_read_classification_audited(uuid,uuid) TO epms_rbac_runtime;
REVOKE ALL ON FUNCTION public.epms_project_read_classification(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE FUNCTION public.epms_project_read_classification_history_audited(p_actor uuid,p_resource uuid,p_limit integer,p_offset integer)
RETURNS TABLE (classification_id uuid, team_id uuid, section_id uuid, operational_function_code text, team_function_code text, version bigint, classified_by_user_id uuid, classified_at timestamptz, classification_reason text, ended_at timestamptz, ended_by_user_id uuid, end_reason text) LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_message text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN
  RETURN QUERY SELECT * FROM public.epms_project_read_classification_history(p_actor,p_resource,p_limit,p_offset);
 EXCEPTION WHEN insufficient_privilege THEN
  GET STACKED DIAGNOSTICS v_message=MESSAGE_TEXT;
  IF v_message IS DISTINCT FROM 'Governance read denied' THEN RAISE; END IF;
  PERFORM public.epms_project_record_denial(p_actor,'CLASSIFICATION_HISTORY');
  RETURN NEXT; RETURN;
 END;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_read_classification_history_audited(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_read_classification_history_audited(uuid,uuid,integer,integer) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_read_classification_history_audited(uuid,uuid,integer,integer) TO epms_rbac_runtime;
REVOKE ALL ON FUNCTION public.epms_project_read_classification_history(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
REVOKE ALL ON FUNCTION public.epms_project_command_section_terminology(uuid,uuid,bigint,text,text,text,boolean)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
REVOKE ALL ON FUNCTION public.epms_project_read_section_history(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
-- Security audit metadata is separate from business governance authority.
CREATE FUNCTION public.epms_project_read_denials(p_actor uuid,p_limit integer,p_offset integer)
RETURNS TABLE(event_id uuid,actor_user_id uuid,operation text,occurred_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_message text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN
  PERFORM public.epms_auth_admin_read_target(p_actor,p_actor,p_limit,p_offset);
 EXCEPTION WHEN insufficient_privilege THEN
  GET STACKED DIAGNOSTICS v_message=MESSAGE_TEXT;
  IF v_message IS DISTINCT FROM 'Session administration denied' THEN RAISE; END IF;
  PERFORM public.epms_project_record_denial(p_actor,'DENIAL_HISTORY');
  RETURN NEXT; RETURN;
 END;
 SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
 RETURN QUERY SELECT h.event_id,h.actor_user_id,h.operation,h.occurred_at
 FROM public.project_governance_denial_history h WHERE h.organization_id=v_org
 ORDER BY h.occurred_at DESC,h.event_id DESC LIMIT p_limit OFFSET p_offset;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_read_denials(uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_read_denials(uuid,integer,integer) OWNER TO epms_rbac_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_project_read_denials(uuid,integer,integer) TO epms_rbac_runtime;
