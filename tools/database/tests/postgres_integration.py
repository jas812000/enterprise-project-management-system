"""Exercise actual grants, rollback cleanup and Flyway in a disposable Docker PostgreSQL.

Never uses the developer database. Invoked explicitly by the B5.4 validator.
"""
import argparse
import importlib.util
import os
from pathlib import Path
import re
import secrets
import subprocess  # nosec B404 - disposable Docker and psql harness
import sys
import time
from unittest.mock import patch
from upgrade_recovery import (migrate_to_prior_version, seed_prior_state,
                              snapshot, verify_backup_restore)

SPEC = importlib.util.spec_from_file_location('epms_migrate', \
    Path(__file__).resolve().parents[1] / 'migrate.py')
MIGRATE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MIGRATE)


def command(args, env=None, input_text=None):
    """Execute an isolated test command and check its return code."""
    if not args or args[0] not in ('docker', 'psql'):
        raise ValueError('Unsupported disposable test executable')
    result = subprocess.run(  # nosec B603 - fixed argv for disposable test tools
        args, env=env, input=input_text, capture_output=True, text=True,
        timeout=120, check=False)
    if result.returncode:
        raise RuntimeError(
            f'Disposable container operation failed: {args[0]} exit {result.returncode}')
    return result.stdout.strip()


def provision_database(psql, pgenv, migrator_password):
    """Wait for the disposable server and provision restricted roles."""
    for _ in range(90):
        try:
            if command(psql + ['-c', 'SELECT 1'], pgenv) == '1':
                break
        except RuntimeError:
            time.sleep(1)
    else:
        raise RuntimeError('Disposable PostgreSQL never became ready')
    roles = ['epms_app', 'epms_rbac_runtime', 'epms_bootstrap_runtime', 'epms_migrator',
             *MIGRATE.OWNERS, 'epms_security_admin']
    definitions = []
    for role in roles:
        login = 'NOLOGIN' if role in (*MIGRATE.OWNERS, 'epms_security_admin') else 'LOGIN'
        definitions.append(
            f'CREATE ROLE {role} {login} NOINHERIT NOSUPERUSER NOCREATEDB '
            'NOCREATEROLE NOREPLICATION NOBYPASSRLS;')
    definitions.append(f"ALTER ROLE epms_migrator PASSWORD '{migrator_password}';")
    definitions.append('REVOKE CREATE ON SCHEMA public FROM PUBLIC;')
    definitions.append('GRANT USAGE ON SCHEMA public TO ' + ', '.join(roles) + ';')
    definitions.append('GRANT CREATE ON SCHEMA public TO epms_migrator;')
    command(psql, pgenv, '\n'.join(definitions))


def verify_notification_privileges(operator):
    """Verify protected notification table and function access."""
    notification_acl = operator.sql("""
        SELECT bool_and(NOT has_table_privilege(role_name, relation_name,
         'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER'))
        FROM unnest(ARRAY['epms_app','epms_rbac_runtime',
         'epms_bootstrap_runtime']) AS roles(role_name)
        CROSS JOIN unnest(ARRAY['public.team_notification_dispatches','public.team_notifications',
         'public.team_notification_receipts','public.team_security_alert_acknowledgements',
         'public.team_security_alert_resolutions','public.team_notification_attempts',
         'public.team_security_alert_escalations',
         'public.team_confidential_audit_access']) AS relations(relation_name);
        """)
    if notification_acl != 't':
        raise AssertionError('Unexpected direct Team notification table privileges')
    print('PASS: Notification tables deny direct runtime access')
    automation_acl = operator.sql("""
        SELECT bool_and(has_function_privilege('epms_rbac_runtime', signature, 'EXECUTE')
          AND NOT has_function_privilege('epms_app', signature, 'EXECUTE')
          AND NOT has_function_privilege('epms_bootstrap_runtime', signature, 'EXECUTE')
          AND NOT EXISTS (SELECT 1 FROM pg_proc p CROSS JOIN LATERAL aclexplode(p.proacl) a
           WHERE p.oid=to_regprocedure(signature) AND a.grantee=0 AND a.privilege_type='EXECUTE'))
        FROM unnest(ARRAY['public.epms_team_system_dispatch(integer,integer,integer)',
         'public.epms_team_system_escalate(integer,integer,integer)',
         'public.epms_team_command_dispatch_failures(uuid,integer,integer)',
         'public.epms_team_command_confidential_event(uuid,uuid,uuid,text,text)',
         'public.epms_team_command_confidential_access_history(uuid,uuid,integer,integer)'])
        AS funcs(signature);
        """)
    if automation_acl != 't':
        raise AssertionError('Unexpected notification automation function privileges')
    if operator.sql("""
        SELECT has_function_privilege('epms_rbac_runtime',
         'public.epms_team_dispatch_pending(uuid,uuid,integer,integer,integer,integer)', 'EXECUTE');
        """) != 'f':
        raise AssertionError('Notification dispatch helper exposed to runtime')
    print('PASS: Notification automation commands and helper privileges')


def account_lifecycle_acl(operator):
    """Verify account and emergency function ownership, security mode, ACL and configuration."""
    return operator.sql("""
        SELECT proname, pg_get_userbyid(proowner), prosecdef, proacl::text, proconfig::text
        FROM pg_proc
        WHERE oid IN (to_regprocedure('public.epms_team_disable_account(uuid,uuid,text,text)'),
                      to_regprocedure('public.epms_team_emergency_succession(uuid,uuid,uuid,text,text)'),
                      to_regprocedure('public.epms_team_command_emergency_leadership(uuid,uuid,uuid,text,text)'))
        ORDER BY proname
        """, True)


def verify_emergency_privileges(operator):
    """Ensure the V44 internal helper is never granted to runtime or PUBLIC."""
    result = operator.sql("""
        SELECT bool_and(NOT has_function_privilege(role_name,
         'public.epms_team_emergency_succession(uuid,uuid,uuid,text,text)', 'EXECUTE'))
        FROM unnest(ARRAY['epms_app','epms_rbac_runtime','epms_bootstrap_runtime']) AS roles(role_name);
        """)
    if result != 't':
        raise AssertionError('Emergency helper exposed to a runtime identity')
    result = operator.sql("""
        SELECT NOT EXISTS (SELECT 1 FROM pg_proc p
          CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
          WHERE p.oid=to_regprocedure('public.epms_team_emergency_succession(uuid,uuid,uuid,text,text)')
          AND a.grantee=0 AND a.privilege_type='EXECUTE');
        """)
    if result != 't':
        raise AssertionError('Emergency helper exposed to PUBLIC')
    print('PASS: V44 internal emergency function remains restricted')



def verify_project_function_catalogs(operator):
    """Verify V45 functional catalogs and runtime privilege isolation."""
    if operator.sql(
        "SELECT count(*)=4 FROM public.project_team_functions"
    ) != 't':
        raise AssertionError('V45 functional catalog missing')

    for runtime in (
        'epms_app',
        'epms_rbac_runtime',
        'epms_bootstrap_runtime',
    ):
        for table in (
            'project_operational_functions',
            'project_team_functions',
        ):
            if operator.sql(
                "SELECT has_table_privilege(:'runtime', :'table',"
                "'SELECT,INSERT,UPDATE,DELETE,TRUNCATE');",
                runtime=runtime,
                table='public.' + table,
            ) != 'f':
                raise AssertionError(
                    'V45 catalog exposed to runtime identity'
                )

    print('PASS: V45 catalog and runtime privilege isolation')


def verify_project_lifecycle_foundation(operator):
    """Verify V46 lifecycle catalogs and runtime privilege isolation."""
    if operator.sql(
        "SELECT count(*)=8 FROM public.project_lifecycle_statuses"
    ) != 't':
        raise AssertionError('V46 lifecycle catalog missing')

    if operator.sql("""
        SELECT bool_and(NOT has_table_privilege(
            role_name, relation_name,
            'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER'
        ))
        FROM unnest(ARRAY[
            'epms_app',
            'epms_rbac_runtime',
            'epms_bootstrap_runtime'
        ]) roles(role_name)
        CROSS JOIN unnest(ARRAY[
            'public.projects',
            'public.project_status_history',
            'public.project_setup_statuses',
            'public.project_lifecycle_statuses',
            'public.project_hold_reasons',
            'public.project_cancellation_reasons'
        ]) relations(relation_name)
        """) != 't':
        raise AssertionError('V46 Project tables exposed to runtime')

    print('PASS: V46 lifecycle catalog and runtime privilege isolation')


def verify_project_organizational_terminology(operator):
    """Verify V47 default sections and runtime privilege isolation."""
    if operator.sql("""
        SELECT count(*)=2*(SELECT count(*) FROM public.organizations)
        FROM public.project_organizational_sections
        """) != 't':
        raise AssertionError('V47 default section initialization missing')

    if operator.sql(
        "SELECT count(*)=0 FROM public.project_team_classifications"
    ) != 't':
        raise AssertionError('V47 unexpectedly classified existing Teams')

    if operator.sql("""
        SELECT bool_and(NOT has_table_privilege(
            role_name, relation_name,
            'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER'
        ))
        FROM unnest(ARRAY[
            'epms_app',
            'epms_rbac_runtime',
            'epms_bootstrap_runtime'
        ]) roles(role_name)
        CROSS JOIN unnest(ARRAY[
            'public.project_organizational_sections',
            'public.project_section_naming_history',
            'public.project_team_classifications'
        ]) relations(relation_name)
        """) != 't':
        raise AssertionError('V47 terminology tables exposed to runtime')

    print(
        'PASS: V47 default sections, no automatic '
        'classification and runtime isolation'
    )


def verify_project_management_relationships(operator):
    """Verify V48 closed relationship foundation and runtime isolation."""
    if operator.sql("""
        SELECT bool_and(NOT has_table_privilege(role_name, relation_name,
            'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER'))
        FROM unnest(ARRAY['epms_app','epms_rbac_runtime','epms_bootstrap_runtime']) roles(role_name)
        CROSS JOIN unnest(ARRAY['public.project_management_assignments',
            'public.project_team_participations',
            'public.project_team_participation_end_reasons']) relations(relation_name)
        """) != 't':
        raise AssertionError('V48 relationship tables exposed to runtime')
    if operator.sql("""
        SELECT NOT EXISTS (SELECT 1 FROM public.project_management_assignments)
            AND NOT EXISTS (SELECT 1 FROM public.project_team_participations)
            AND (SELECT count(*)=4 FROM public.project_team_participation_end_reasons)
        """) != 't':
        raise AssertionError('V48 relationship initialization incorrect')
    print('PASS: V48 closed relationship foundation and runtime isolation')


def verify_project_foundation_security(operator):
    """Check all fourteen foundation tables, trigger functions and PUBLIC ACLs."""
    if operator.sql("""
        SELECT count(*)=14 AND bool_and(pg_get_userbyid(c.relowner)='epms_migrator'
            AND NOT EXISTS (SELECT 1 FROM aclexplode(coalesce(c.relacl,
                acldefault('r',c.relowner))) a WHERE a.grantee=0))
        FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
        WHERE n.nspname='public' AND c.relkind='r' AND c.relname IN (
            'project_operational_functions','project_team_functions','projects',
            'project_setup_statuses','project_lifecycle_statuses','project_status_history',
            'project_hold_reasons','project_cancellation_reasons','project_organizational_sections',
            'project_section_naming_history','project_team_classifications',
            'project_management_assignments','project_team_participations',
            'project_team_participation_end_reasons')
        """) != 't':
        raise AssertionError('Project foundation table owner or PUBLIC ACL mismatch')
    if operator.sql("""
        SELECT count(*)=5 AND bool_and(pg_get_userbyid(p.proowner)='epms_migrator'
            AND NOT p.prosecdef AND NOT EXISTS (SELECT 1 FROM
                aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a WHERE a.grantee=0)
            AND NOT has_function_privilege('epms_app',p.oid,'EXECUTE')
            AND NOT has_function_privilege('epms_rbac_runtime',p.oid,'EXECUTE')
            AND NOT has_function_privilege('epms_bootstrap_runtime',p.oid,'EXECUTE'))
        FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='public' AND p.proname IN (
            'epms_project_foundation_guard','epms_project_history_immutable',
            'epms_project_section_foundation_guard','epms_project_terminology_closed',
            'epms_project_relationships_closed')
        """) != 't':
        raise AssertionError('Project guard function ownership or ACL mismatch')
    if operator.sql("""
        SELECT count(*)=4 AND bool_and(t.tgenabled='O')
        FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
        JOIN pg_namespace n ON n.oid=c.relnamespace
        WHERE n.nspname='public' AND NOT t.tgisinternal AND (c.relname,t.tgname) IN (
            ('project_setup_statuses','trg_project_setup_catalog_fixed'),
            ('project_lifecycle_statuses','trg_project_lifecycle_catalog_fixed'),
            ('projects','trg_project_no_truncate'),
            ('project_status_history','trg_project_history_insert_closed'))
        """) != 't':
        raise AssertionError('V49 foundation guards missing or disabled')
    print('PASS: V49 foundation ownership, PUBLIC ACLs and guard isolation')


def verify_pad_role_foundation(operator):
    """Verify catalog expansion and closed PAD assignment boundary."""
    if operator.sql("""
        SELECT (SELECT count(*) FROM public.security_roles)=8
           AND (SELECT count(*) FROM public.security_permissions)=33
           AND (SELECT count(*) FROM public.security_role_permissions)=50
           AND EXISTS (SELECT 1 FROM public.security_roles
             WHERE code='PROJECT_ASSURANCE_DELIVERY_MANAGER' AND is_system_defined AND is_active)
        """) != 't':
        raise AssertionError('V50 RBAC catalog mismatch')
    if operator.sql("""
        SELECT EXISTS (SELECT 1 FROM pg_trigger
          WHERE tgrelid='public.security_user_roles'::regclass
          AND tgname='trg_pad_assignment_closed' AND tgenabled='O')
          AND NOT EXISTS (SELECT 1 FROM public.security_user_roles x
            JOIN public.security_roles r USING(role_id)
            WHERE r.code='PROJECT_ASSURANCE_DELIVERY_MANAGER')
          AND NOT has_function_privilege('epms_rbac_runtime',
            'public.epms_pad_assignment_closed()', 'EXECUTE')
          AND NOT has_function_privilege('epms_app',
            'public.epms_pad_assignment_closed()', 'EXECUTE')
          AND NOT has_function_privilege('epms_bootstrap_runtime',
            'public.epms_pad_assignment_closed()', 'EXECUTE')
        """) != 't':
        raise AssertionError('V50 PAD assignment boundary mismatch')
    print('PASS: V50 RBAC catalog and closed PAD assignment boundary')


def verify_section_commands(operator):
    """Verify V51 restricted command ownership and execution privileges."""
    if operator.sql("""
        SELECT count(*)=2 AND bool_and(p.prosecdef
          AND pg_get_userbyid(p.proowner)='epms_rbac_function_owner'
          AND NOT has_function_privilege('epms_app',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_bootstrap_runtime',p.oid,'EXECUTE')
          AND NOT EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl,
            acldefault('f',p.proowner))) a WHERE a.grantee=0)
          AND (has_function_privilege('epms_rbac_runtime',p.oid,'EXECUTE')
            = (p.proname='epms_project_command_section_terminology')))
        FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='public' AND p.proname IN
          ('epms_project_initialize_sections','epms_project_command_section_terminology')
        """) != 't':
        raise AssertionError('V51 protected command ownership or privileges mismatch')
    print('PASS: V51 protected terminology command ownership and privileges')


def verify_team_classification_command(operator):
    """Verify V52 classification epoch and restricted command metadata."""
    if operator.sql("""
        SELECT count(*)=1 AND bool_and(p.prosecdef
          AND pg_get_userbyid(p.proowner)='epms_rbac_function_owner'
          AND has_function_privilege('epms_rbac_runtime',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_app',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_bootstrap_runtime',p.oid,'EXECUTE')
          AND NOT EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl,
            acldefault('f',p.proowner))) a WHERE a.grantee=0))
        FROM pg_proc p WHERE p.oid=to_regprocedure(
          'public.epms_project_command_team_classification(uuid,uuid,uuid,text,bigint,text)')
        """) != 't':
        raise AssertionError('V52 classification command ownership or ACL mismatch')
    if operator.sql("""
        SELECT EXISTS (SELECT 1 FROM pg_constraint WHERE conname=
          'fk_project_participation_classification_epoch' AND convalidated)
          AND EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid=
          'public.project_team_classifications'::regclass AND
          tgname='trg_project_classification_guard' AND tgenabled='O')
        """) != 't':
        raise AssertionError('V52 epoch reference or guard missing')
    print('PASS: V52 protected classification command and historical epoch reference')


def verify_pad_appointment_predicate(operator):
    """Verify V53 internal-only predicate ownership and closed writers."""
    if operator.sql("""
        SELECT count(*)=1 AND bool_and(p.prosecdef
          AND pg_get_userbyid(p.proowner)='epms_rbac_function_owner'
          AND NOT has_function_privilege('epms_migrator',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_app',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_rbac_runtime',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_bootstrap_runtime',p.oid,'EXECUTE')
          AND NOT EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl,
            acldefault('f',p.proowner))) a WHERE a.grantee=0))
        FROM pg_proc p WHERE p.oid=to_regprocedure(
          'public.epms_project_pad_has_authority(uuid,uuid,text)')
        """) != 't':
        raise AssertionError('V53 internal PAD predicate ACL mismatch')
    if operator.sql("""
        SELECT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid=
          'public.project_management_assignments'::regclass AND
          tgname='trg_project_management_closed' AND tgenabled='O')
          AND NOT public.epms_project_pad_has_authority(NULL,NULL,NULL)
        """, admin=True) != 't':
        raise AssertionError('V53 closed management guard or null denial mismatch')
    print('PASS: V53 internal appointment predicate and closed management boundary')


def verify_pad_read_scope(operator):
    """Verify V54 bridge and original V53 execution restrictions after elevation."""
    if operator.sql("""
        SELECT count(*)=1 AND bool_and(p.prosecdef
          AND pg_get_userbyid(p.proowner)='epms_rbac_function_owner'
          AND has_function_privilege('epms_migrator',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_app',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_rbac_runtime',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_bootstrap_runtime',p.oid,'EXECUTE')
          AND NOT EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl,
            acldefault('f',p.proowner))) a WHERE a.grantee=0))
        FROM pg_proc p WHERE p.oid=to_regprocedure(
          'public.epms_project_pad_read_scope(uuid,uuid,uuid)')
        """) != 't':
        raise AssertionError('V54 PAD read bridge ACL mismatch')
    if operator.sql("""
        SELECT NOT public.epms_project_pad_read_scope(NULL,NULL,NULL)
          AND NOT has_function_privilege('epms_migrator',
            'public.epms_project_pad_has_authority(uuid,uuid,text)','EXECUTE')
        """, admin=True) != 't':
        raise AssertionError('V54 null denial or V53 direct ACL mismatch')
    print('PASS: V54 restricted read bridge and preserved V53 direct ACL')
    verify_management_role_guard(operator)


def verify_management_role_guard(operator):
    """Verify V55 trigger ownership and unchanged closed appointment boundaries."""
    if operator.sql("""
        SELECT count(*)=1 AND bool_and(p.prosecdef
          AND pg_get_userbyid(p.proowner)='epms_rbac_function_owner'
          AND NOT has_function_privilege('epms_app',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_rbac_runtime',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_bootstrap_runtime',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_migrator',p.oid,'EXECUTE')
          AND NOT EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl,
            acldefault('f',p.proowner))) a WHERE a.grantee=0))
        FROM pg_proc p WHERE p.oid=to_regprocedure(
          'public.epms_project_guard_management_roles()')
        """) != 't':
        raise AssertionError('V55 management role guard ACL mismatch')
    if operator.sql("""
        SELECT count(*)=3 FROM pg_trigger WHERE tgenabled='O' AND
         ((tgrelid='public.security_user_roles'::regclass AND tgname IN
          ('trg_pad_assignment_closed','trg_project_management_role_compatibility')) OR
          (tgrelid='public.project_management_assignments'::regclass AND
           tgname='trg_project_management_closed'))
        """) != 't':
        raise AssertionError('V55 closed management boundaries mismatch')
    print('PASS: V55 protected role compatibility and preserved closed writers')


def verify_exact_role_matrix(operator):
    """Compare every approved role-permission pair, not just catalog counts."""
    if operator.sql("""
        WITH expected(role_code,permission_code) AS (VALUES
          ('SYSTEM_ADMIN','SECURITY_CONFIG_MANAGE'),
          ('SYSTEM_ADMIN','PRIVILEGED_ROLE_ASSIGN'),
          ('SYSTEM_ADMIN','OPERATIONAL_ROLE_ASSIGN'),
          ('SYSTEM_ADMIN','USER_MANAGE'),
          ('SYSTEM_ADMIN','ACCOUNT_UNLOCK_GRANT_MANAGE'),
          ('SYSTEM_ADMIN','SECURITY_AUDIT_READ'),
          ('SYSTEM_ADMIN','SESSION_REVOKE_ADMIN'),
          ('ORG_ADMIN','OPERATIONAL_ROLE_ASSIGN'),
          ('ORG_ADMIN','USER_MANAGE'),
          ('ORG_ADMIN','DEPARTMENT_MANAGE'),
          ('ORG_ADMIN','PROJECT_READ'),
          ('PROJECT_MANAGER','PROJECT_READ'),
          ('PROJECT_MANAGER','PROJECT_CREATE'),
          ('PROJECT_MANAGER','PROJECT_UPDATE'),
          ('PROJECT_MANAGER','TASK_ASSIGN'),
          ('PROJECT_MANAGER','TASK_UPDATE_ASSIGNED'),
          ('PROJECT_MANAGER','TIMESHEET_SUBMIT_OWN'),
          ('PROJECT_MANAGER','TIMESHEET_EDIT_OWN_DRAFT'),
          ('PROJECT_MANAGER','TIMESHEET_READ_TEAM'),
          ('PROJECT_MANAGER','TIMESHEET_APPROVAL_HISTORY_READ'),
          ('TEAM_LEAD','PROJECT_READ'),
          ('TEAM_LEAD','TASK_ASSIGN'),
          ('TEAM_LEAD','TASK_UPDATE_ASSIGNED'),
          ('TEAM_LEAD','TIMESHEET_SUBMIT_OWN'),
          ('TEAM_LEAD','TIMESHEET_EDIT_OWN_DRAFT'),
          ('TEAM_LEAD','TIMESHEET_READ_TEAM'),
          ('TEAM_LEAD','TIMESHEET_APPROVE_TEAM'),
          ('TEAM_LEAD','TIMESHEET_REJECT_TEAM'),
          ('TEAM_LEAD','TIMESHEET_APPROVAL_HISTORY_READ'),
          ('MEMBER','PROJECT_READ'),
          ('MEMBER','TASK_UPDATE_ASSIGNED'),
          ('MEMBER','TIMESHEET_SUBMIT_OWN'),
          ('MEMBER','TIMESHEET_EDIT_OWN_DRAFT'),
          ('MEMBER','TIMESHEET_APPROVAL_HISTORY_READ'),
          ('VIEWER','PROJECT_READ'),
          ('AUDITOR','SECURITY_AUDIT_READ'),
          ('ORG_ADMIN','PROJECT_SECTION_TERMINOLOGY_MANAGE'),
          ('ORG_ADMIN','PROJECT_TEAM_CLASSIFICATION_MANAGE'),
          ('ORG_ADMIN','PROJECT_MANAGER_APPOINT'),
          ('ORG_ADMIN','PAD_MANAGER_APPOINT'),
          ('ORG_ADMIN','PROJECT_MANAGEMENT_ALTERNATE_MANAGE'),
          ('ORG_ADMIN','PROJECT_GOVERNANCE_DISPUTE_RESOLVE'),
          ('PROJECT_MANAGER','PROJECT_DEVELOPMENT_TEAM_ALLOCATE'),
          ('PROJECT_MANAGER','PROJECT_PAD_TEAM_REQUEST'),
          ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_TEAM_ALLOCATE'),
          ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_OVERSIGHT_READ'),
          ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_REVIEW_COORDINATE'),
          ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_RETURN_COORDINATE'),
          ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_DELIVERY_COORDINATE'),
          ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_CLOSEOUT_VERIFY')
        ), actual AS (
          SELECT r.code::text,p.code::text FROM public.security_role_permissions rp
          JOIN public.security_roles r USING(role_id)
          JOIN public.security_permissions p USING(permission_id)
        ), differences AS (
          (SELECT * FROM expected EXCEPT SELECT * FROM actual)
          UNION ALL (SELECT * FROM actual EXCEPT SELECT * FROM expected)
        ) SELECT NOT EXISTS (SELECT 1 FROM differences)
        """) != 't':
        raise AssertionError('Exact V12/V50/V57 role permission matrix mismatch')
    print('PASS: All 50 approved role permission mappings')


def verify_governance_internal_acl(operator):
    """Check the V56 internal helper is not callable by runtime or migrator roles."""
    if operator.sql("""
        SELECT count(*)=1 AND bool_and(p.prosecdef
          AND pg_get_userbyid(p.proowner)='epms_rbac_function_owner'
          AND p.proconfig=ARRAY['search_path=pg_catalog']
          AND NOT has_function_privilege('epms_app',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_rbac_runtime',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_bootstrap_runtime',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_migrator',p.oid,'EXECUTE')
          AND NOT EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl,
            acldefault('f',p.proowner))) a WHERE a.grantee=0))
        FROM pg_proc p WHERE p.oid=to_regprocedure(
          'public.epms_project_governance_read_org(uuid,text)')
        """) != 't':
        raise AssertionError('V56 internal governance helper ACL mismatch')
    print('PASS: V56 internal governance helper restricted execution')


def verify_governance_reads(operator):
    """Verify protected read ownership and narrowly granted execution."""
    if operator.sql("""
        SELECT count(*)=4 AND bool_and(p.prosecdef
          AND pg_get_userbyid(p.proowner)='epms_rbac_function_owner'
          AND has_function_privilege('epms_rbac_runtime',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_app',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_bootstrap_runtime',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_migrator',p.oid,'EXECUTE')
          AND NOT EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl,
            acldefault('f',p.proowner))) a WHERE a.grantee=0))
        FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='public' AND p.proname IN ('epms_project_read_sections',
          'epms_project_read_section_history','epms_project_read_classification',
          'epms_project_read_classification_history')
        """) != 't':
        raise AssertionError('V56 protected read ACL mismatch')
    verify_management_role_guard(operator)
    verify_exact_role_matrix(operator)
    verify_governance_internal_acl(operator)
    print('PASS: V56 protected governance read ACL')


def verify_admin_session_boundary(operator):
    """Verify the new command and confidential history privilege boundaries."""
    if operator.sql("""
        SELECT count(*)=1 AND bool_and(p.prosecdef
          AND pg_get_userbyid(p.proowner)='epms_rbac_function_owner'
          AND p.proconfig=ARRAY['search_path=pg_catalog']
          AND has_function_privilege('epms_rbac_runtime',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_app',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_bootstrap_runtime',p.oid,'EXECUTE')
          AND NOT has_function_privilege('epms_migrator',p.oid,'EXECUTE')
          AND NOT EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl,
            acldefault('f',p.proowner))) a WHERE a.grantee=0))
        FROM pg_proc p WHERE p.oid=to_regprocedure(
          'public.epms_auth_admin_revoke(uuid,uuid,uuid,text)')
        """) != 't':
        raise AssertionError('V57 administrative command ACL mismatch')
    if operator.sql("""
        SELECT bool_and(NOT has_table_privilege(role_name,
          'public.authentication_admin_revocation_history','SELECT,INSERT,UPDATE,DELETE,TRUNCATE'))
        FROM (VALUES ('epms_app'),('epms_rbac_runtime'),('epms_bootstrap_runtime')) r(role_name)
        """) != 't':
        raise AssertionError('V57 confidential history exposed')
    print('PASS: V57 administrative session command and history ACLs')


def verify_admin_session_commands(operator):
    """Exercise the restricted command using synthetic sessions and rollback."""
    operator.sql("""
        BEGIN;
        DO $$
        DECLARE a uuid; u uuid; s1 uuid; s2 uuid; s3 uuid;
        BEGIN
          SELECT user_id INTO STRICT a FROM public.users WHERE email='admin@example.invalid';
          SELECT user_id INTO STRICT u FROM public.users WHERE email='leader@example.invalid';
          INSERT INTO public.user_auth_sessions
           (user_id,idle_expires_at,absolute_expires_at,credential_version)
          VALUES(u,now()+interval '30 minutes',now()+interval '1 day',now())
          RETURNING session_id INTO s1;
          INSERT INTO public.user_auth_sessions
           (user_id,idle_expires_at,absolute_expires_at,credential_version)
          VALUES(u,now()+interval '30 minutes',now()+interval '1 day',now())
          RETURNING session_id INTO s2;
          INSERT INTO public.user_auth_sessions
           (user_id,idle_expires_at,absolute_expires_at,credential_version)
          VALUES(a,now()+interval '30 minutes',now()+interval '1 day',now())
          RETURNING session_id INTO s3;
          INSERT INTO public.user_access_tokens(session_id,token_type,token_hash,expires_at)
          VALUES(s1,'ACCESS',decode(repeat('ab',32),'hex'),now()+interval '15 minutes');
          BEGIN
            INSERT INTO public.user_auth_sessions
              (user_id,idle_expires_at,absolute_expires_at,credential_version,session_kind)
            VALUES(u,now()+interval '30 minutes',now()+interval '1 day',now(),'INVALID');
            RAISE EXCEPTION 'Unknown session kind unexpectedly accepted';
          EXCEPTION WHEN check_violation THEN NULL;
          END;
          BEGIN
            PERFORM public.epms_auth_admin_revoke(u,a,s3,'Unauthorized');
            RAISE EXCEPTION 'Non-administrator accepted';
          EXCEPTION WHEN insufficient_privilege THEN NULL;
          END;
          BEGIN
            PERFORM public.epms_auth_admin_revoke(a,u,s1,' ');
            RAISE EXCEPTION 'Blank reason accepted';
          EXCEPTION WHEN invalid_parameter_value THEN NULL;
          END;
          IF public.epms_auth_admin_revoke(a,u,s3,'Wrong target')<>0
          OR public.epms_auth_admin_revoke(a,u,s1,'Synthetic revocation')<>1 THEN
            RAISE EXCEPTION 'Individual revocation mismatch';
          END IF;
          IF NOT EXISTS (SELECT 1 FROM public.user_access_tokens WHERE session_id=s1 AND revoked_at IS NOT NULL)
          OR NOT EXISTS (SELECT 1 FROM public.user_auth_sessions WHERE session_id=s2 AND revoked_at IS NULL) THEN
            RAISE EXCEPTION 'Token or unaffected session mismatch';
          END IF;
          IF public.epms_auth_admin_revoke(a,u,s1,'Repeated request')<>0
          OR public.epms_auth_admin_revoke(a,u,NULL,'Synthetic all-session revocation')<>1 THEN
            RAISE EXCEPTION 'All-session revocation or idempotency mismatch';
          END IF;
          IF EXISTS (SELECT 1 FROM public.user_auth_sessions WHERE user_id=u AND revoked_at IS NULL)
          OR NOT EXISTS (SELECT 1 FROM public.user_auth_sessions WHERE session_id=s3 AND revoked_at IS NULL)
          OR (SELECT count(*) FROM public.authentication_admin_revocation_history
              WHERE actor_user_id=a AND target_user_id=u AND session_id IN (s1,s2))<>2 THEN
            RAISE EXCEPTION 'Session scope or audit mismatch';
          END IF;
          BEGIN
            UPDATE public.authentication_admin_revocation_history SET reason='Tampered' WHERE session_id=s1;
            RAISE EXCEPTION 'Mutation unexpectedly accepted' USING ERRCODE='XX000';
          EXCEPTION WHEN raise_exception THEN NULL;
          END;
          BEGIN
            TRUNCATE public.authentication_admin_revocation_history;
            RAISE EXCEPTION 'Truncate unexpectedly accepted' USING ERRCODE='XX000';
          EXCEPTION WHEN raise_exception THEN NULL;
          END;
          IF (SELECT count(*) FROM public.authentication_admin_revocation_history WHERE session_id IN (s1,s2))<>2 THEN
            RAISE EXCEPTION 'Audit integrity mismatch';
          END IF;
        END $$;
        ROLLBACK;
        """, admin=True)
    print(
        'PASS: V57 individual/all-session revocation, '
        'denial, history and session kind constraint'
    )


def verify_servlet_session_boundary(operator):
    """Check exact runtime execution and internal helper isolation."""
    if operator.sql("""
        SELECT count(*)=3 AND bool_and(p.prosecdef AND
          pg_get_userbyid(p.proowner)='epms_auth_function_owner' AND
          p.proconfig=ARRAY['search_path=pg_catalog'] AND
          has_function_privilege('epms_app',p.oid,'EXECUTE') AND
          NOT has_function_privilege('epms_rbac_runtime',p.oid,'EXECUTE') AND
          NOT has_function_privilege('epms_bootstrap_runtime',p.oid,'EXECUTE') AND
          NOT has_function_privilege('epms_migrator',p.oid,'EXECUTE') AND
          NOT EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl,
            acldefault('f',p.proowner))) a WHERE a.grantee=0))
        FROM pg_proc p WHERE p.oid IN (
          to_regprocedure('public.epms_auth_servlet_register(uuid,timestamptz)'),
          to_regprocedure('public.epms_auth_servlet_validate(uuid,uuid)'),
          to_regprocedure('public.epms_auth_servlet_logout(uuid,uuid)'))
        """) != 't':
        raise AssertionError('V58 servlet command ACL mismatch')
    if operator.sql("""
        SELECT bool_and(NOT has_function_privilege(role_name,signature,'EXECUTE'))
        FROM unnest(ARRAY['epms_app','epms_rbac_runtime','epms_bootstrap_runtime']) r(role_name)
        CROSS JOIN unnest(ARRAY['public.epms_auth_revoke_internal(uuid,text)',
          'public.epms_auth_servlet_eligible(uuid,timestamptz,timestamptz)']) f(signature)
        """) != 't':
        raise AssertionError('V58 internal helper exposed')
    if operator.sql("""
        SELECT bool_and(NOT has_table_privilege(role_name,table_name,
          'SELECT,INSERT,UPDATE,DELETE,TRUNCATE'))
        FROM unnest(ARRAY['epms_app','epms_rbac_runtime','epms_bootstrap_runtime']) r(role_name)
        CROSS JOIN unnest(ARRAY['public.user_auth_sessions',
          'public.user_access_tokens']) t(table_name)
        """) != 't':
        raise AssertionError('V58 direct session access exposed')
    if operator.sql("""
        SELECT count(*)=1 AND bool_and(p.prosecdef
          AND pg_get_userbyid(p.proowner)='epms_migrator'
          AND has_function_privilege(p.proowner,
            'public.epms_auth_revoke_internal(uuid,text)','EXECUTE')
          AND NOT has_function_privilege(p.proowner,
            'public.epms_auth_servlet_eligible(uuid,timestamptz,timestamptz)','EXECUTE'))
        FROM pg_proc p WHERE p.oid=to_regprocedure(
          'public.epms_team_command_disable_account(uuid,uuid,text,text)')
        """) != 't':
        raise AssertionError('V58 protected lifecycle owner bridge mismatch')
    if operator.sql("""
        SELECT has_function_privilege('epms_rbac_function_owner',
          'public.epms_auth_revoke_internal(uuid,text)','EXECUTE') AND NOT EXISTS (
          SELECT 1 FROM pg_proc p CROSS JOIN LATERAL
          aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
          WHERE p.oid=to_regprocedure('public.epms_auth_revoke_internal(uuid,text)')
          AND a.grantee=0 AND a.privilege_type='EXECUTE')
        """) != 't':
        raise AssertionError('V58 internal revocation owner or PUBLIC ACL mismatch')
    print('PASS: V58 protected servlet command ACLs')


def verify_servlet_session_commands(operator):
    """Verify lifecycle and type separation using rollback-only synthetic credentials."""
    operator.sql("""
        BEGIN;
        DO $$
        DECLARE a uuid; u uuid; v timestamptz; s1 uuid; s2 uuid; s3 uuid; tok uuid;
        BEGIN
          SELECT user_id INTO STRICT a FROM public.users WHERE email='admin@example.invalid';
          SELECT user_id INTO STRICT u FROM public.users WHERE email='leader@example.invalid';
          INSERT INTO public.user_credentials(user_id,password_hash,password_algorithm_code)
          VALUES(u,'synthetic-unusable-fixture','ARGON2ID') RETURNING password_changed_at INTO v;
          IF public.epms_auth_servlet_register(u,v-interval '1 second') IS NOT NULL THEN
            RAISE EXCEPTION 'Stale credential registration accepted';
          END IF;
          s1:=public.epms_auth_servlet_register(u,v);
          s2:=public.epms_auth_servlet_register(u,v);
          IF s1 IS NULL OR s2 IS NULL OR s1=s2 OR NOT public.epms_auth_servlet_validate(u,s1)
          OR public.epms_auth_servlet_validate(a,s1) OR public.epms_auth_servlet_logout(a,s1)
          OR public.epms_auth_revoke(s1,'LOGOUT') THEN
            RAISE EXCEPTION 'Servlet registration or identity boundary mismatch';
          END IF;
          BEGIN
            INSERT INTO public.user_access_tokens(session_id,token_type,token_hash,expires_at)
            VALUES(s1,'ACCESS',decode(repeat('cd',32),'hex'),now()+interval '15 minutes');
            RAISE EXCEPTION 'Servlet token attachment accepted';
          EXCEPTION WHEN check_violation THEN NULL;
          END;
          BEGIN
            UPDATE public.user_auth_sessions SET session_kind='TOKEN' WHERE session_id=s1;
            RAISE EXCEPTION 'Session kind conversion accepted';
          EXCEPTION WHEN check_violation THEN NULL;
          END;
          tok:=public.epms_auth_issue(u,decode(repeat('ef',32),'hex'),
            decode(repeat('fa',32),'hex'));
          IF tok IS NULL OR public.epms_auth_servlet_validate(u,tok)
          OR public.epms_auth_servlet_logout(u,tok)
          OR public.epms_auth_validate_access(decode(repeat('ef',32),'hex')) IS DISTINCT FROM u THEN
            RAISE EXCEPTION 'Token compatibility mismatch';
          END IF;
          IF public.epms_auth_admin_revoke(a,u,s1,'Servlet fixture')<>1 THEN
            RAISE EXCEPTION 'Individual revocation failed';
          END IF;
          IF public.epms_auth_servlet_validate(u,s1)
          OR NOT public.epms_auth_servlet_validate(u,s2) THEN
            RAISE EXCEPTION 'Individual servlet administrative revocation mismatch';
          END IF;
          IF NOT public.epms_auth_servlet_logout(u,s2) THEN
            RAISE EXCEPTION 'Servlet logout failed';
          END IF;
          IF public.epms_auth_servlet_logout(u,s2) OR public.epms_auth_servlet_validate(u,s2) THEN
            RAISE EXCEPTION 'Servlet logout mismatch';
          END IF;
          s3:=public.epms_auth_servlet_register(u,v);
          IF s3 IS NULL OR public.epms_auth_admin_revoke(a,u,NULL,'All sessions fixture')<>2 THEN
            RAISE EXCEPTION 'All-session revocation failed';
          END IF;
          IF public.epms_auth_servlet_validate(u,s3)
          OR public.epms_auth_validate_access(decode(repeat('ef',32),'hex')) IS NOT NULL THEN
            RAISE EXCEPTION 'Mixed all-session revocation mismatch';
          END IF;
          s3:=public.epms_auth_servlet_register(u,v);
          UPDATE public.user_auth_sessions SET created_at=clock_timestamp()-interval '16 minutes',
            last_activity_at=clock_timestamp()-interval '16 minutes',
            idle_expires_at=clock_timestamp()+interval '14 minutes',
            absolute_expires_at=clock_timestamp()+interval '6 days' WHERE session_id=s3;
          IF s3 IS NULL OR public.epms_auth_servlet_validate(u,s3) THEN
            RAISE EXCEPTION 'Authentication deadline not enforced';
          END IF;
          s3:=public.epms_auth_servlet_register(u,v);
          UPDATE public.user_credentials SET password_changed_at=v+interval '1 second'
            WHERE user_id=u;
          IF s3 IS NULL OR public.epms_auth_servlet_validate(u,s3) THEN
            RAISE EXCEPTION 'Credential freshness not enforced';
          END IF;
          UPDATE public.user_credentials SET screening_status='CHANGE_REQUIRED',
            must_change_password=true WHERE user_id=u;
          s3:=public.epms_auth_servlet_register(u,v+interval '1 second');
          IF s3 IS NULL OR NOT public.epms_auth_servlet_validate(u,s3) THEN
            RAISE EXCEPTION 'Restricted password-change session rejected';
          END IF;
          UPDATE public.user_credentials SET screening_status='PENDING_VERIFICATION',
            provisional_issued_at=now()-interval '13 hours',
            provisional_expires_at=now()-interval '1 hour' WHERE user_id=u;
          IF public.epms_auth_servlet_validate(u,s3)
          OR public.epms_auth_servlet_register(u,v+interval '1 second') IS NOT NULL THEN
            RAISE EXCEPTION 'Expired provisional credential accepted';
          END IF;
          SET LOCAL ROLE epms_rbac_runtime;
          PERFORM public.epms_team_command_disable_account(a,u,'ACCOUNT_SECURITY',
            'Session lifecycle fixture');
          RESET ROLE;
          IF EXISTS (SELECT 1 FROM public.user_auth_sessions WHERE user_id=u AND revoked_at IS NULL)
          OR public.epms_auth_servlet_validate(u,s3) THEN
            RAISE EXCEPTION 'Account lifecycle did not revoke servlet sessions';
          END IF;
        END $$;
        ROLLBACK;
        """, admin=True)
    print('PASS: V58 servlet registration, validation, revocation and lifecycle')


def exercise_migrations(report, admin_password, container):
    """Run actual migration and injected failure cleanup scenarios."""
    operator = MIGRATE.Operator(
        argparse.Namespace(
            allow_elevation=True,
            admin_user='postgres',
        ),
        report,
    )
    operator.admin_password = admin_password
    operator.identity()

    # Verify real psql quoting, including apostrophes and SQL punctuation.
    probe = "literal' ; SELECT 42; --"
    if operator.sql("SELECT :'probe';", probe=probe) != probe:
        raise AssertionError(
            'SQL parameter quoting changed the supplied value'
        )

    operator.audit()
    info = operator.flyway('info')
    versions = MIGRATE.pending(info)

    if versions != list(range(1, 59)):
        raise RuntimeError(
            'Disposable database must start with exactly V1–V58 pending'
        )

    owners = MIGRATE.review_inventory(
        info,
        operator.config,
        MIGRATE.ROOT / 'backend/src/main/resources/db/migration',
    )

    operator.approved_versions = versions
    migrate_to_prior_version(
        operator,
        owners,
        MIGRATE.ROOT / 'backend',
    )

    upgrade_versions = [42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58]

    if MIGRATE.pending(operator.flyway('info')) != upgrade_versions:
        raise RuntimeError(
            'Expected V42–V58 pending after staged V41 migration'
        )

    operator.audit()
    operator.owner_audit()
    seed_prior_state(operator)

    prior = snapshot(operator)
    prior_acl = account_lifecycle_acl(operator)

    verify_backup_restore(container, report, prior)

    operator.approved_versions = upgrade_versions
    with patch.object(sys.stdin, 'isatty', return_value=True), \
            patch('builtins.input', return_value='ELEVATE epms'):
        operator.apply([MIGRATE.OWNERS[0], MIGRATE.OWNERS[2]])
    operator.approved_versions = None
    operator.flyway('validate')

    if MIGRATE.pending(operator.flyway('info')) or snapshot(operator) != prior:
        raise RuntimeError(
            'V42–V58 migration incomplete or representative data changed'
        )

    if account_lifecycle_acl(operator) != prior_acl:
        raise AssertionError(
            'V42–V58 changed protected account/emergency function '
            'security metadata'
        )

    operator.audit()
    operator.owner_audit()

    print(
        'PASS: V41 to V58 upgrade preserves representative '
        'Team and security data'
    )

    verify_upgrade_features(operator)
    verify_failed_elevation_cleanup(operator, report)


def verify_upgrade_features(operator):
    """Reconcile all security and project boundaries after the staged upgrade."""
    verify_notification_privileges(operator)
    verify_emergency_privileges(operator)
    verify_project_function_catalogs(operator)
    verify_project_lifecycle_foundation(operator)
    verify_project_organizational_terminology(operator)
    verify_project_management_relationships(operator)
    verify_project_foundation_security(operator)
    verify_pad_role_foundation(operator)
    verify_section_commands(operator)
    verify_team_classification_command(operator)
    verify_pad_appointment_predicate(operator)
    verify_pad_read_scope(operator)
    verify_governance_reads(operator)
    verify_admin_session_boundary(operator)
    verify_admin_session_commands(operator)
    verify_servlet_session_boundary(operator)
    verify_servlet_session_commands(operator)


def verify_failed_elevation_cleanup(operator, report):
    """Verify temporary grants are cleaned up on an injected migration failure."""
    def fail_after_grant(_goal):
        """Verify fail after grant."""
        if operator.sql("SELECT pg_has_role('epms_migrator',"
                        "'epms_auth_function_owner','USAGE')") != 't':
            raise AssertionError('Temporary inherited membership not established')
        if operator.sql("SELECT has_schema_privilege('epms_auth_function_owner',"
                        "'public','CREATE')") != 't':
            raise AssertionError('Temporary schema CREATE not established')
        raise RuntimeError('Injected migration failure')

    with patch.object(sys.stdin, 'isatty', return_value=True), patch('builtins.input', \
        return_value='ELEVATE epms'), patch.object(operator, 'flyway', \
            side_effect=fail_after_grant):
        try:
            operator.apply([MIGRATE.OWNERS[2]])
        except RuntimeError as exc:
            if str(exc) != 'Injected migration failure':
                raise
        else:
            raise AssertionError('Injected failure unexpectedly succeeded')
    operator.audit()
    operator.owner_audit()
    if (report / 'RECOVERY.sql').exists():
        raise AssertionError('Recovery journal remained after successful cleanup')
    print('PASS: Real temporary grants revoked after injected failure')


def main():
    """Run the command-line workflow and return its exit status."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--report', required=True, type=Path)
    args = parser.parse_args()
    args.report.mkdir(parents=True, exist_ok=False)
    name = 'epms-b58-test-' + secrets.token_hex(8)
    admin_password = secrets.token_hex(24)
    migrator_password = secrets.token_hex(24)
    env = os.environ.copy()
    env['POSTGRES_PASSWORD'] = admin_password
    container = None
    try:
        container = command(['docker', 'run', '--rm', '-d', '--name', name, '-p', '127.0.0.1::5432',
                             '-e', 'POSTGRES_PASSWORD', '-e', 'POSTGRES_DB=epms', \
                                 'postgres:18'], env)
        if not re.fullmatch('[a-f0-9]{64}', container):
            raise RuntimeError('Could not identify disposable container')
        address = command(['docker', 'port', container, '5432/tcp'])
        if not re.fullmatch(r'127\.0\.0\.1:[0-9]+', address):
            raise RuntimeError('Unexpected disposable database port binding')
        url = 'jdbc:' + 'postgresql' + '://' + address + '/epms'
        isolated = {key: val for key, val in os.environ.items() if not key.startswith(('EPMS_', \
            'FLYWAY_', 'PG'))}
        isolated.update(EPMS_FLYWAY_URL=url, EPMS_FLYWAY_USERNAME='epms_migrator',
                        EPMS_FLYWAY_PASSWORD=migrator_password)
        pgenv = {**isolated, 'PGPASSWORD': admin_password}
        psql = ['psql', '-X', '-w', '-v', 'ON_ERROR_STOP=1', '-h', '127.0.0.1', '-p',
                address.split(':')[-1], '-U', 'postgres', '-d', 'epms', '-At']
        provision_database(psql, pgenv, migrator_password)
        with patch.dict(os.environ, isolated, clear=True):
            exercise_migrations(args.report, admin_password, container)
        return 0
    finally:
        if container and re.fullmatch('[a-f0-9]{64}', container):
            command(['docker', 'rm', '-f', container])


if __name__ == '__main__':
    try:
        sys.exit(main())
    except AssertionError as failure:
        print('FAIL: disposable migration assertion:', str(failure), file=sys.stderr)
        sys.exit(1)
    except (RuntimeError, ValueError, OSError, subprocess.SubprocessError) as failure:
        print('FAIL: disposable migration test:', type(failure).__name__, file=sys.stderr)
        sys.exit(1)
