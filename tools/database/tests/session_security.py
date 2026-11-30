"""Verify protected authentication session and administrative security boundaries."""

from security_sql import (
    DENY_BOOTSTRAP_MIGRATOR_PUBLIC,
    RBAC_RUNTIME_ONLY,
)


def verify_admin_session_boundary(operator):
    """Verify the new command and confidential history privilege boundaries."""
    if operator.sql(f"""
        SELECT count(*)=1 AND bool_and(p.prosecdef
          AND pg_get_userbyid(p.proowner)='epms_rbac_function_owner'
          AND p.proconfig=ARRAY['search_path=pg_catalog']
          {RBAC_RUNTIME_ONLY})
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
    if operator.sql(f"""
        SELECT count(*)=3 AND bool_and(p.prosecdef AND
          pg_get_userbyid(p.proowner)='epms_auth_function_owner' AND
          p.proconfig=ARRAY['search_path=pg_catalog'] AND
          has_function_privilege('epms_app',p.oid,'EXECUTE') AND
          NOT has_function_privilege('epms_rbac_runtime',p.oid,'EXECUTE')
          {DENY_BOOTSTRAP_MIGRATOR_PUBLIC})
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


def verify_admin_session_reads(operator):
    """Verify protected metadata projection and runtime isolation."""
    if operator.sql(f"""
        SELECT count(*)=2 AND bool_and(p.prosecdef AND
          pg_get_userbyid(p.proowner)='epms_rbac_function_owner' AND
          p.proconfig=ARRAY['search_path=pg_catalog']
          {RBAC_RUNTIME_ONLY})
        FROM pg_proc p WHERE p.oid IN (
          to_regprocedure('public.epms_auth_admin_read_sessions(uuid,uuid,integer,integer)'),
          to_regprocedure('public.epms_auth_admin_read_history(uuid,uuid,integer,integer)'))
        """) != 't':
        raise AssertionError('V59 protected read ACL mismatch')
    if operator.sql("""
        SELECT bool_and(NOT has_function_privilege(role_name,
          'public.epms_auth_admin_read_target(uuid,uuid,integer,integer)','EXECUTE')
          AND NOT has_table_privilege(role_name,'public.authentication_admin_revocation_history',
            'SELECT,INSERT,UPDATE,DELETE,TRUNCATE'))
        FROM unnest(ARRAY['epms_app','epms_rbac_runtime','epms_bootstrap_runtime']) r(role_name)
        """) != 't':
        raise AssertionError('V59 internal read or direct history access exposed')
    operator.sql("""
        BEGIN;
        DO $$
        DECLARE a uuid; u uuid; v timestamptz; session_uuid uuid;
        BEGIN
          SELECT user_id INTO STRICT a FROM public.users WHERE email='admin@example.invalid';
          SELECT user_id INTO STRICT u FROM public.users WHERE email='leader@example.invalid';
          INSERT INTO public.user_credentials(user_id,password_hash,password_algorithm_code)
          VALUES(u,'synthetic-unusable-fixture','ARGON2ID') RETURNING password_changed_at INTO v;
          session_uuid:=public.epms_auth_servlet_register(u,v);
          SET LOCAL ROLE epms_rbac_runtime;
          IF NOT EXISTS (SELECT 1 FROM public.epms_auth_admin_read_sessions(a,u,100,0) s
            WHERE s.session_id=session_uuid AND s.session_kind='SERVLET') THEN
            RAISE EXCEPTION 'V59 session projection missing';
          END IF;
          BEGIN
            PERFORM public.epms_auth_admin_read_sessions(u,a,100,0);
            RAISE EXCEPTION 'V59 unauthorized read accepted';
          EXCEPTION WHEN insufficient_privilege THEN NULL;
          END;
          BEGIN
            PERFORM public.epms_auth_admin_revoke(a,u,session_uuid,chr(9)||chr(10));
            RAISE EXCEPTION 'V59 whitespace-only reason accepted';
          EXCEPTION WHEN invalid_parameter_value THEN NULL;
          END;
          IF public.epms_auth_admin_revoke(a,u,session_uuid,'V59 fixture')<>1 THEN
            RAISE EXCEPTION 'V59 revocation failed';
          END IF;
          IF NOT EXISTS (SELECT 1 FROM public.epms_auth_admin_read_history(a,u,100,0) h
            WHERE h.session_id=session_uuid AND h.actor_user_id=a AND h.reason='V59 fixture') THEN
            RAISE EXCEPTION 'V59 history projection missing';
          END IF;
          RESET ROLE;
        END $$;
        ROLLBACK;
        """, admin=True)
    print('PASS: V59 protected administrative session and history reads')
