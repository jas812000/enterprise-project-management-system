-- B3.4a: internal appointment-scoped PAD authorization; no assignment writers opened.
SELECT pg_advisory_xact_lock(1832,12);
GRANT SELECT ON public.project_management_assignments TO epms_rbac_function_owner;
-- All callers must retain the shared security lock until the protected operation completes.
-- The predicate checks current account, role, permission and appointment together.
CREATE FUNCTION public.epms_project_pad_has_authority(
 p_actor uuid,p_section uuid,p_permission text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_now timestamptz;
BEGIN
 IF p_actor IS NULL OR p_section IS NULL OR p_permission IS NULL OR p_permission NOT IN (
  'PROJECT_PAD_TEAM_ALLOCATE','PROJECT_PAD_OVERSIGHT_READ','PROJECT_PAD_REVIEW_COORDINATE',
  'PROJECT_PAD_RETURN_COORDINATE','PROJECT_PAD_DELIVERY_COORDINATE','PROJECT_PAD_CLOSEOUT_VERIFY') THEN
  RETURN false;
 END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(1832,12);
 v_now:=clock_timestamp();
 RETURN EXISTS (
  SELECT 1 FROM public.project_organizational_sections s
  JOIN public.users u ON u.organization_id=s.organization_id AND u.user_id=p_actor
  JOIN public.account_types a ON a.account_type_id=u.account_type_id AND a.code='HUMAN'
  JOIN public.project_management_assignments m ON m.organization_id=s.organization_id
   AND m.section_id=s.section_id AND m.user_id=u.user_id
  WHERE s.section_id=p_section AND s.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
   AND u.is_active AND NOT u.is_archived AND m.ended_at IS NULL AND m.appointed_at<=v_now
   AND m.operational_function_code='PROJECT_ASSURANCE_DELIVERY'
   AND (m.assignment_type='ACTING' OR (m.assignment_type='PERMANENT' AND NOT EXISTS (
    SELECT 1 FROM public.project_management_assignments acting
    WHERE acting.organization_id=s.organization_id AND acting.section_id=s.section_id
     AND acting.assignment_type='ACTING' AND acting.ended_at IS NULL AND acting.appointed_at<=v_now)))
   AND EXISTS (SELECT 1 FROM public.security_user_roles ur
    JOIN public.security_roles r ON r.role_id=ur.role_id
    JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
    JOIN public.security_permissions p ON p.permission_id=rp.permission_id
    WHERE ur.user_id=p_actor AND r.code='PROJECT_ASSURANCE_DELIVERY_MANAGER' AND r.is_active
     AND p.code=p_permission AND p.is_active AND ur.revoked_at IS NULL
     AND ur.valid_from<=v_now AND (ur.valid_until IS NULL OR ur.valid_until>v_now))
   AND NOT EXISTS (SELECT 1 FROM public.security_user_roles ur JOIN public.security_roles r USING(role_id)
    WHERE ur.user_id=p_actor AND r.is_active AND r.code IN ('PROJECT_MANAGER','AUDITOR')
     AND ur.revoked_at IS NULL AND ur.valid_from<=v_now
     AND (ur.valid_until IS NULL OR ur.valid_until>v_now))
   AND NOT EXISTS (SELECT 1 FROM public.project_management_assignments pm
    WHERE pm.user_id=p_actor AND pm.operational_function_code='PROJECT_MANAGEMENT'
     AND pm.ended_at IS NULL)
 );
END $$;
REVOKE ALL ON FUNCTION public.epms_project_pad_has_authority(uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
ALTER FUNCTION public.epms_project_pad_has_authority(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
-- V50 PAD assignment and V48 management relationship guards remain enabled.
