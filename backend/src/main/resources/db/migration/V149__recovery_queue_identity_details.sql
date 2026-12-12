-- Recovery officers see only the identity details of currently actionable requests.
-- V148 approval and credential functions remain immutable.
GRANT EXECUTE ON FUNCTION public.epms_assisted_recovery_queue(uuid) TO epms_rbac_function_owner;
GRANT SELECT (request_id,target_user_id,first_officer) ON public.authentication_assisted_recovery_requests
 TO epms_rbac_function_owner;
GRANT SELECT (department_id,name) ON public.departments TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_assisted_recovery_queue_details(p_actor uuid)
RETURNS TABLE(request_id uuid,target_email text,stage text,approval_deadline timestamptz,
 target_name text,target_roles text,department text,first_officer_name text,first_officer_roles text)
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT q.request_id,q.target_email,q.stage,q.approval_deadline,
  concat_ws(' ',u.first_name,u.last_name),COALESCE(roles.names,''),d.name::text,
  CASE WHEN f.user_id IS NOT NULL THEN concat_ws(' ',f.first_name,f.last_name) END,officer_roles.names
 FROM public.epms_assisted_recovery_queue(p_actor) q
 JOIN public.authentication_assisted_recovery_requests a ON a.request_id=q.request_id
 JOIN public.users u ON u.user_id=a.target_user_id
 LEFT JOIN public.departments d ON d.department_id=u.department_id
 LEFT JOIN public.users f ON f.user_id=a.first_officer
 LEFT JOIN LATERAL (
  SELECT string_agg(r.display_name::text,', ' ORDER BY r.display_name) AS names
  FROM public.security_user_roles x JOIN public.security_roles r ON r.role_id=x.role_id
  WHERE x.user_id=u.user_id AND r.is_active AND x.revoked_at IS NULL
   AND x.valid_from<=clock_timestamp() AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp())
 ) roles ON true
 LEFT JOIN LATERAL (
  SELECT string_agg(r.display_name::text,', ' ORDER BY r.display_name) AS names
  FROM public.security_user_roles x JOIN public.security_roles r ON r.role_id=x.role_id
  WHERE x.user_id=f.user_id AND r.is_active AND x.revoked_at IS NULL
   AND x.valid_from<=clock_timestamp() AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp())
 ) officer_roles ON true
 ORDER BY q.approval_deadline,q.request_id;
$$;
ALTER FUNCTION public.epms_assisted_recovery_queue_details(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_assisted_recovery_queue_details(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_assisted_recovery_queue_details(uuid) TO epms_app;

-- Server-side routing: only the trusted backend can query the credential family.
CREATE FUNCTION public.epms_assisted_requires_temporary(p_email text) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.users u JOIN public.user_credentials c ON c.user_id=u.user_id
 WHERE lower(u.email)=p_email AND c.screening_status='RECOVERY_REQUIRED');
$$;
ALTER FUNCTION public.epms_assisted_requires_temporary(text) OWNER TO epms_auth_function_owner;
REVOKE ALL ON FUNCTION public.epms_assisted_requires_temporary(text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_assisted_requires_temporary(text) TO epms_app;
