"""Shared SQL predicates for protected database function acceptance tests."""

DENY_BOOTSTRAP_MIGRATOR_PUBLIC = """
          AND NOT has_function_privilege('epms_bootstrap_runtime',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_migrator',p.oid,'EXECUTE')
          AND NOT EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl,
            acldefault('f',p.proowner))) a WHERE a.grantee=0)
"""

RBAC_RUNTIME_ONLY = """
          AND has_function_privilege('epms_rbac_runtime',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_app',p.oid,'EXECUTE')
""" + DENY_BOOTSTRAP_MIGRATOR_PUBLIC
