-- Cybersecurity role and password-recovery security-event foundation.
SELECT pg_advisory_xact_lock(1832,12);
INSERT INTO public.security_roles(code,display_name) VALUES ('CYBERSECURITY','Cybersecurity');
INSERT INTO public.security_role_permissions(role_id,permission_id)
SELECT r.role_id,p.permission_id FROM public.security_roles r CROSS JOIN public.security_permissions p
WHERE r.code='CYBERSECURITY' AND p.code='SECURITY_AUDIT_READ';

CREATE OR REPLACE FUNCTION public.epms_rbac_assign_role(p_actor uuid,p_target uuid,p_role text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_role uuid; v_assignment uuid; v_priv text;
BEGIN
 IF p_actor IS NULL OR p_target IS NULL OR p_role IS NULL OR p_reason IS NULL
    OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
 THEN RAISE EXCEPTION 'invalid RBAC assignment request'; END IF;
 IF p_actor=p_target THEN RAISE EXCEPTION 'self-assignment prohibited'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(1832,12);
 SELECT r.role_id INTO v_role FROM public.security_roles r
 WHERE r.code=p_role AND r.is_active;
 IF v_role IS NULL THEN RAISE EXCEPTION 'unknown or inactive role'; END IF;
 v_priv:=CASE WHEN p_role IN ('SYSTEM_ADMIN','AUDITOR','ORG_ADMIN','CYBERSECURITY')
 THEN 'PRIVILEGED_ROLE_ASSIGN' ELSE 'OPERATIONAL_ROLE_ASSIGN' END;
 IF NOT EXISTS (
 SELECT 1 FROM public.security_user_roles a
 JOIN public.security_roles r ON r.role_id=a.role_id AND r.is_active
 JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
 JOIN public.security_permissions p ON p.permission_id=rp.permission_id AND p.is_active
 JOIN public.users u ON u.user_id=a.user_id AND u.is_active AND NOT u.is_archived
 JOIN public.account_types t ON t.account_type_id=u.account_type_id AND t.code='HUMAN'
 WHERE a.user_id=p_actor AND a.revoked_at IS NULL
 AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
 AND p.code=v_priv)
 THEN RAISE EXCEPTION 'RBAC actor lacks current assignment authority'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.users u JOIN public.account_types t
 ON t.account_type_id=u.account_type_id WHERE u.user_id=p_target
 AND u.is_active AND NOT u.is_archived AND t.code='HUMAN')
 THEN RAISE EXCEPTION 'target must be an active HUMAN user'; END IF;
 IF EXISTS (SELECT 1 FROM public.security_user_roles
 WHERE user_id=p_target AND role_id=v_role AND revoked_at IS NULL)
 THEN RAISE EXCEPTION 'duplicate active role assignment'; END IF;
 INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
 VALUES(p_target,v_role,p_actor) RETURNING assignment_id INTO v_assignment;
 INSERT INTO public.security_role_assignment_history
 (assignment_id,target_user_id,actor_user_id,action,reason)
 VALUES(v_assignment,p_target,p_actor,'GRANT',btrim(p_reason));
 RETURN v_assignment;
END $$;
CREATE OR REPLACE FUNCTION public.epms_rbac_revoke_role(p_actor uuid,p_assignment uuid,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_target uuid; v_role text; v_priv text; v_result uuid;
BEGIN
 IF p_actor IS NULL OR p_assignment IS NULL OR p_reason IS NULL
 OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
 THEN RAISE EXCEPTION 'invalid RBAC revocation request'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(1832,12);
 SELECT a.user_id,r.code INTO v_target,v_role FROM public.security_user_roles a
 JOIN public.security_roles r ON r.role_id=a.role_id
 WHERE a.assignment_id=p_assignment AND a.revoked_at IS NULL;
 IF v_target IS NULL THEN RAISE EXCEPTION 'assignment missing or already revoked'; END IF;
 IF p_actor=v_target THEN RAISE EXCEPTION 'self-revocation prohibited'; END IF;
 v_priv:=CASE WHEN v_role IN ('SYSTEM_ADMIN','AUDITOR','ORG_ADMIN','CYBERSECURITY')
 THEN 'PRIVILEGED_ROLE_ASSIGN' ELSE 'OPERATIONAL_ROLE_ASSIGN' END;
 IF NOT EXISTS (
 SELECT 1 FROM public.security_user_roles a
 JOIN public.security_roles r ON r.role_id=a.role_id AND r.is_active
 JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
 JOIN public.security_permissions p ON p.permission_id=rp.permission_id AND p.is_active
 JOIN public.users u ON u.user_id=a.user_id AND u.is_active AND NOT u.is_archived
 JOIN public.account_types t ON t.account_type_id=u.account_type_id AND t.code='HUMAN'
 WHERE a.user_id=p_actor AND a.revoked_at IS NULL
 AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
 AND p.code=v_priv)
 THEN RAISE EXCEPTION 'RBAC actor lacks current revocation authority'; END IF;
 UPDATE public.security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id=p_actor
 WHERE assignment_id=p_assignment AND revoked_at IS NULL RETURNING assignment_id INTO v_result;
 INSERT INTO public.security_role_assignment_history
 (assignment_id,target_user_id,actor_user_id,action,reason)
 VALUES(v_result,v_target,p_actor,'REVOKE',btrim(p_reason));
 PERFORM public.epms_project_reconcile_management_security(p_actor,v_target,v_result,'ROLE',true,p_reason);
 RETURN v_result;
END $$;

-- Preserve ownership and the original restricted caller boundary.
ALTER FUNCTION public.epms_rbac_assign_role(uuid,uuid,text,text) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_rbac_revoke_role(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_rbac_assign_role(uuid,uuid,text,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.epms_rbac_revoke_role(uuid,uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.epms_rbac_assign_role(uuid,uuid,text,text) TO epms_rbac_runtime;
GRANT EXECUTE ON FUNCTION public.epms_rbac_revoke_role(uuid,uuid,text) TO epms_rbac_runtime;

-- Extend the existing audit catalog; do not expose credentials or token material.
ALTER TABLE public.authentication_security_events DROP CONSTRAINT ck_auth_event_type;
ALTER TABLE public.authentication_security_events ADD CONSTRAINT ck_auth_event_type CHECK (event_type IN
 ('LOGIN_FAILED','LOGIN_SUCCEEDED','LOGIN_LOCKED','LOGIN_REJECTED_LOCKED',
  'ACCOUNT_UNLOCK','ACCOUNT_UNLOCK_REJECTED','RATE_LIMITED',
  'TOKEN_ISSUED','TOKEN_RENEWED','TOKEN_REVOKED','TOKEN_REPLAY_DETECTED',
  'SESSION_REVOKED','SESSION_EXPIRED','PASSWORD_CHANGED',
  'PASSWORD_RECOVERY_REQUESTED','PASSWORD_RECOVERY_REPEATED','PASSWORD_RECOVERY_PRIORITY',
  'PASSWORD_RECOVERY_COMPLETED','PASSWORD_RECOVERY_REJECTED','PASSWORD_RECOVERY_EXPIRED',
  'PASSWORD_RECOVERY_PRIVILEGED','PASSWORD_RECOVERY_APPROVED','PASSWORD_RECOVERY_DELIVERY_FAILED',
  'PASSWORD_RECOVERY_ADMIN_ASSISTED','PASSWORD_RECOVERY_EMERGENCY'));

-- Internal classification for subsequent recovery operations. Current role state, not session claims.
CREATE FUNCTION public.epms_recovery_is_privileged(p_user uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.security_user_roles a
 JOIN public.security_roles r ON r.role_id=a.role_id
 WHERE a.user_id=p_user AND r.is_active
 AND r.code IN ('SYSTEM_ADMIN','ORG_ADMIN','AUDITOR','CYBERSECURITY')
 AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()));
$$;
ALTER FUNCTION public.epms_recovery_is_privileged(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_recovery_is_privileged(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_recovery_is_privileged(uuid) TO epms_auth_function_owner;

-- Security notification recipient resolution, internal only. No message delivery in this migration.
CREATE FUNCTION public.epms_recovery_security_recipients() RETURNS TABLE(user_id uuid)
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT DISTINCT u.user_id FROM public.users u
 JOIN public.account_types t ON t.account_type_id=u.account_type_id
 JOIN public.security_user_roles a ON a.user_id=u.user_id
 JOIN public.security_roles r ON r.role_id=a.role_id
 WHERE u.is_active AND NOT u.is_archived AND t.code='HUMAN'
 AND r.is_active AND r.code IN ('SYSTEM_ADMIN','CYBERSECURITY')
 AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp());
$$;
ALTER FUNCTION public.epms_recovery_security_recipients() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_recovery_security_recipients() FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_recovery_security_recipients() TO epms_auth_function_owner;
