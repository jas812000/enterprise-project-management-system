-- Read-only display identity for active human and external stakeholder accounts.
-- The management workspace, scanner, and write privileges remain unchanged.
CREATE FUNCTION public.epms_display_branding(p_actor uuid) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('organizationName',o.name,
  'applicationName',coalesce(b.application_name,'Enterprise Project Management System'),
  'hasLogo',b.published_id IS NOT NULL,'logoId',b.published_id)::text
 FROM public.users u JOIN public.account_types t USING(account_type_id)
 JOIN public.organizations o ON o.organization_id=u.organization_id
 LEFT JOIN public.organization_branding b ON b.organization_id=o.organization_id
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND NOT u.security_restricted AND o.is_active
 AND t.is_active AND t.code IN ('HUMAN','EXTERNAL_STAKEHOLDER');
$$;
CREATE FUNCTION public.epms_display_branding_logo(p_actor uuid) RETURNS bytea
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT b.published_content
 FROM public.users u JOIN public.account_types t USING(account_type_id)
 JOIN public.organizations o ON o.organization_id=u.organization_id
 JOIN public.organization_branding b ON b.organization_id=o.organization_id
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND NOT u.security_restricted AND o.is_active
 AND t.is_active AND t.code IN ('HUMAN','EXTERNAL_STAKEHOLDER')
 AND b.published_id IS NOT NULL;
$$;
ALTER FUNCTION public.epms_display_branding(uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_display_branding_logo(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_display_branding(uuid),public.epms_display_branding_logo(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_display_branding(uuid),public.epms_display_branding_logo(uuid)
 TO epms_rbac_runtime;
