-- Independent administrative account transitions and last-administrator protection.
SELECT pg_advisory_xact_lock(1832,12);
CREATE OR REPLACE FUNCTION public.epms_rbac_guard_user_lifecycle() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$
DECLARE v_count integer;
BEGIN
 IF TG_OP='UPDATE' AND (NEW.is_active IS DISTINCT FROM OLD.is_active OR
   NEW.is_archived IS DISTINCT FROM OLD.is_archived OR
   NEW.account_type_id IS DISTINCT FROM OLD.account_type_id) THEN
  PERFORM pg_advisory_xact_lock(1832, 12);
  IF EXISTS (SELECT 1 FROM public.security_user_roles x JOIN public.security_roles r ON r.role_id=x.role_id
             WHERE x.user_id=OLD.user_id AND r.code='SYSTEM_ADMIN' AND x.revoked_at IS NULL
               AND x.valid_from<=clock_timestamp())
    AND (NOT NEW.is_active OR NEW.is_archived OR NOT EXISTS
      (SELECT 1 FROM public.account_types a WHERE a.account_type_id=NEW.account_type_id AND a.code='HUMAN')) THEN
    SELECT count(*) INTO v_count FROM public.security_user_roles x
      JOIN public.security_roles r ON r.role_id=x.role_id
      JOIN public.users u ON u.user_id=x.user_id
      JOIN public.account_types a ON a.account_type_id=u.account_type_id
      WHERE r.code='SYSTEM_ADMIN' AND x.user_id<>OLD.user_id AND x.revoked_at IS NULL
        AND x.valid_from<=clock_timestamp() AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp())
        AND r.is_active AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' AND a.is_active;
    IF v_count=0 THEN RAISE EXCEPTION 'Cannot disable or reclassify the last active SYSTEM_ADMIN'; END IF;
  END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_account_restore(p_actor uuid,p_target uuid,p_version bigint,
 p_operation text,p_emergency boolean,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u public.users%ROWTYPE; v_code text:='DENIED'; v_event uuid; v_role uuid; v_assignment uuid;
 v_before text; v_type text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF public.epms_employee_role_active(p_actor,'SYSTEM_ADMIN')
 AND public.epms_employee_employment_authorized(p_actor,p_target) THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
  SELECT * INTO STRICT u FROM public.users WHERE user_id=p_target FOR UPDATE;
  v_before:=u.employment_status;
  IF p_operation IS NULL OR p_operation NOT IN ('RESTORE_ACCESS','ACTIVATE_ACCESS','DEACTIVATE_ACCESS')
   OR p_version IS NULL OR p_emergency IS NULL OR p_reason IS NULL
   OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN v_code:='INVALID';
  ELSIF p_version<>u.version THEN v_code:='STALE';
  ELSIF u.is_archived OR u.employment_status='SEPARATED' THEN v_code:='SEPARATED';
  ELSIF p_operation='DEACTIVATE_ACCESS' THEN
   IF NOT (u.is_active OR u.security_resume_on_clear) THEN v_code:='INVALID';
   ELSE
    BEGIN
     v_type:=CASE WHEN p_emergency THEN 'EMERGENCY_DEACTIVATION' ELSE 'PLANNED_DEACTIVATION' END;
     v_event:=public.epms_team_disable_account_internal(p_actor,p_target,v_type,'Administrative account deactivation');
     v_code:='APPLIED';
    EXCEPTION WHEN integrity_constraint_violation OR raise_exception OR insufficient_privilege THEN
     v_event:=NULL; v_code:='BLOCKED';
    END;
   END IF;
  ELSIF u.security_restricted THEN v_code:='BLOCKED';
  ELSIF u.is_active OR u.employment_status<>'ACTIVE' OR p_emergency THEN v_code:='INVALID';
  ELSIF EXISTS(SELECT 1 FROM public.security_user_roles WHERE user_id=p_target AND revoked_at IS NULL)
   OR EXISTS(SELECT 1 FROM public.team_memberships WHERE user_id=p_target AND left_at IS NULL)
   OR EXISTS(SELECT 1 FROM public.team_leadership_assignments WHERE user_id=p_target AND ended_at IS NULL)
   OR EXISTS(SELECT 1 FROM public.team_leadership_alternates WHERE user_id=p_target AND revoked_at IS NULL)
   THEN v_code:='BLOCKED';
  ELSE
   BEGIN
    UPDATE public.users SET is_active=true,updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1
     WHERE user_id=p_target;
    SELECT role_id INTO STRICT v_role FROM public.security_roles WHERE code='MEMBER' AND is_active;
    INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
     VALUES(p_target,v_role,p_actor) RETURNING assignment_id INTO v_assignment;
    INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
     VALUES(v_assignment,p_target,p_actor,'GRANT','Administrative baseline account activation');
    v_code:='APPLIED';
   EXCEPTION WHEN integrity_constraint_violation OR raise_exception OR insufficient_privilege THEN v_code:='BLOCKED';
   END;
  END IF;
 END IF;
 INSERT INTO public.employee_employment_history(actor_user_id,target_user_id,operation,before_status,after_status,
  account_event_id,outcome,reason) VALUES(p_actor,p_target,coalesce(left(p_operation,40),'INVALID'),v_before,
  CASE WHEN v_code='APPLIED' THEN v_before END,v_event,v_code,CASE WHEN v_code='APPLIED' THEN btrim(p_reason) END);
 RETURN v_code;
END $$;
REVOKE ALL ON FUNCTION public.epms_employee_account_restore(uuid,uuid,bigint,text,boolean,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_account_restore(uuid,uuid,bigint,text,boolean,text) TO epms_rbac_runtime;
