-- B3.5b: authorized governance read projections; no runtime table grants.
SELECT pg_advisory_xact_lock(1832,12);
GRANT SELECT ON public.project_section_naming_history TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_project_governance_read_org(p_actor uuid,p_permission text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT u.organization_id INTO v_org FROM public.users u
 JOIN public.account_types t ON t.account_type_id=u.account_type_id AND t.code='HUMAN'
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND EXISTS (
 SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r ON r.role_id=a.role_id
 JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
 JOIN public.security_permissions p ON p.permission_id=rp.permission_id
 WHERE a.user_id=p_actor AND r.code='ORG_ADMIN' AND r.is_active AND p.is_active
 AND p.code=p_permission AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()));
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Governance read denied'; END IF;
 RETURN v_org;
END $$;

CREATE FUNCTION public.epms_project_read_sections(p_actor uuid)
RETURNS TABLE (section_id uuid, operational_function_code text, display_name text, manager_display_title text, description text, version bigint)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 v_org:=public.epms_project_governance_read_org(p_actor,'PROJECT_SECTION_TERMINOLOGY_MANAGE');
 RETURN QUERY SELECT s.section_id, s.operational_function_code::text, s.display_name::text, s.manager_display_title::text, s.description::text, s.version
 FROM public.project_organizational_sections s WHERE s.organization_id=v_org
 ORDER BY s.operational_function_code;
END $$;

CREATE FUNCTION public.epms_project_read_section_history(p_actor uuid,p_resource uuid,p_limit integer,p_offset integer)
RETURNS TABLE (naming_history_id uuid, changed_by_user_id uuid, changed_at timestamptz, old_display_name text, new_display_name text, old_manager_title text, new_manager_title text, old_description text, new_description text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 v_org:=public.epms_project_governance_read_org(p_actor,'PROJECT_SECTION_TERMINOLOGY_MANAGE');
 IF NOT EXISTS (SELECT 1 FROM public.project_organizational_sections r WHERE r.organization_id=v_org AND r.section_id=p_resource) THEN
 RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Governance resource unavailable'; END IF;
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 OR p_offset IS NULL OR p_offset<0 THEN
 RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid pagination'; END IF;
 RETURN QUERY SELECT s.naming_history_id, s.changed_by_user_id, s.changed_at, s.old_display_name::text, s.new_display_name::text, s.old_manager_title::text, s.new_manager_title::text, s.old_description::text, s.new_description::text
 FROM public.project_section_naming_history s WHERE s.organization_id=v_org AND s.section_id=p_resource
 ORDER BY s.changed_at DESC,s.naming_history_id DESC LIMIT p_limit OFFSET p_offset;
END $$;

CREATE FUNCTION public.epms_project_read_classification(p_actor uuid,p_resource uuid)
RETURNS TABLE (classification_id uuid, team_id uuid, section_id uuid, operational_function_code text, team_function_code text, version bigint, classified_by_user_id uuid, classified_at timestamptz, classification_reason text, ended_at timestamptz, ended_by_user_id uuid, end_reason text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 v_org:=public.epms_project_governance_read_org(p_actor,'PROJECT_TEAM_CLASSIFICATION_MANAGE');
 IF NOT EXISTS (SELECT 1 FROM public.teams r WHERE r.organization_id=v_org AND r.team_id=p_resource) THEN
 RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Governance resource unavailable'; END IF;
 RETURN QUERY SELECT s.classification_id, s.team_id, s.section_id, s.operational_function_code::text, s.team_function_code::text, s.version, s.classified_by_user_id, s.classified_at, s.classification_reason::text, s.ended_at, s.ended_by_user_id, s.end_reason::text
 FROM public.project_team_classifications s WHERE s.organization_id=v_org AND s.team_id=p_resource AND s.ended_at IS NULL
 ORDER BY s.version DESC;
END $$;

CREATE FUNCTION public.epms_project_read_classification_history(p_actor uuid,p_resource uuid,p_limit integer,p_offset integer)
RETURNS TABLE (classification_id uuid, team_id uuid, section_id uuid, operational_function_code text, team_function_code text, version bigint, classified_by_user_id uuid, classified_at timestamptz, classification_reason text, ended_at timestamptz, ended_by_user_id uuid, end_reason text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 v_org:=public.epms_project_governance_read_org(p_actor,'PROJECT_TEAM_CLASSIFICATION_MANAGE');
 IF NOT EXISTS (SELECT 1 FROM public.teams r WHERE r.organization_id=v_org AND r.team_id=p_resource) THEN
 RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Governance resource unavailable'; END IF;
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 OR p_offset IS NULL OR p_offset<0 THEN
 RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid pagination'; END IF;
 RETURN QUERY SELECT s.classification_id, s.team_id, s.section_id, s.operational_function_code::text, s.team_function_code::text, s.version, s.classified_by_user_id, s.classified_at, s.classification_reason::text, s.ended_at, s.ended_by_user_id, s.end_reason::text
 FROM public.project_team_classifications s WHERE s.organization_id=v_org AND s.team_id=p_resource
 ORDER BY s.version DESC LIMIT p_limit OFFSET p_offset;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_governance_read_org(uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_governance_read_org(uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_read_sections(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_read_sections(uuid) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_read_sections(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_read_section_history(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_read_section_history(uuid,uuid,integer,integer) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_read_section_history(uuid,uuid,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_read_classification(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_read_classification(uuid,uuid) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_read_classification(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_read_classification_history(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_read_classification_history(uuid,uuid,integer,integer) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_read_classification_history(uuid,uuid,integer,integer) OWNER TO epms_rbac_function_owner;
