-- Keep the V171 initial-access predicate and its role-dependent decisions unchanged.
-- Its internal recipient helper and role helpers are owned by the restricted RBAC owner.
SELECT pg_advisory_xact_lock(1832,12);
ALTER FUNCTION public.epms_employee_initial_access_restricted(uuid) OWNER TO epms_rbac_function_owner;
-- The unchanged V169 employee action functions are owned by the original migrator.
-- Preserve that caller's former implicit EXECUTE after transferring ownership.
REVOKE ALL ON FUNCTION public.epms_employee_initial_access_restricted(uuid)
 FROM PUBLIC,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_initial_access_restricted(uuid)
 TO epms_app,epms_rbac_runtime,CURRENT_USER;
-- Supply the same foundational JPA reads used by the host installation.
-- No direct write grants, helper execution grants, or role membership changes.
GRANT SELECT ON TABLE public.users,public.organizations,public.account_types,public.departments TO epms_app;
