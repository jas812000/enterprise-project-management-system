CREATE OR REPLACE FUNCTION public.epms_employee_employment_change(p_actor uuid,p_target uuid,p_version bigint,
 p_operation text,p_emergency boolean,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user public.users%ROWTYPE; v_code text:='DENIED'; v_next text; v_event uuid; v_type text;
 v_before text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF public.epms_employee_employment_authorized(p_actor,p_target) THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
  SELECT * INTO STRICT v_user FROM public.users WHERE user_id=p_target FOR UPDATE;
  v_before:=v_user.employment_status;
  v_code:='INVALID';
  IF p_operation IN ('ACTIVATE','SUSPEND','SEPARATE') AND p_version IS NOT NULL
   AND p_emergency IS NOT NULL AND p_reason IS NOT NULL AND length(btrim(p_reason)) BETWEEN 1 AND 500 THEN
   IF p_version<>v_user.version THEN v_code:='STALE';
   ELSIF v_user.is_archived OR v_user.employment_status='SEPARATED' THEN v_code:='SEPARATED';
   ELSE
    v_next:=CASE p_operation WHEN 'ACTIVATE' THEN 'ACTIVE' WHEN 'SUSPEND' THEN 'SUSPENDED' ELSE 'SEPARATED' END;
    IF v_next=v_before OR (p_emergency AND p_operation='ACTIVATE') THEN v_code:='INVALID';
    ELSIF p_operation<>'ACTIVATE' AND EXISTS(SELECT 1 FROM public.users
       WHERE supervisor_user_id=p_target AND is_active AND NOT is_archived) THEN v_code:='DIRECT_REPORTS';
    ELSE
     BEGIN
      IF p_operation<>'ACTIVATE' AND v_user.is_active THEN
       v_type:=CASE WHEN p_operation='SUSPEND' AND p_emergency THEN 'EMERGENCY_DEACTIVATION'
        WHEN p_operation='SUSPEND' THEN 'PLANNED_DEACTIVATION'
        WHEN p_emergency THEN 'EMERGENCY_TERMINATION' ELSE 'PLANNED_ARCHIVAL' END;
       -- Keep confidential personnel reasons out of ordinary Team history.
       v_event:=public.epms_team_disable_account_internal(p_actor,p_target,v_type,
         CASE WHEN p_operation='SUSPEND' THEN 'Employment suspension' ELSE 'Employment separation' END);
      ELSIF p_operation='SEPARATE' THEN
       -- An already-disabled employee cannot have active membership/leadership dependencies.
       UPDATE public.users SET is_archived=true,archived_at=clock_timestamp(),archived_by_user_id=p_actor,
        archive_reason='Employment separation' WHERE user_id=p_target;
      END IF;
      UPDATE public.users SET employment_status=v_next,updated_by_user_id=p_actor,
       updated_at=clock_timestamp(),version=version+1 WHERE user_id=p_target;
      v_code:='APPLIED';
     EXCEPTION WHEN integrity_constraint_violation OR raise_exception OR insufficient_privilege THEN
      v_event:=NULL; v_code:='BLOCKED';
     END;
    END IF;
   END IF;
  END IF;
 END IF;
 INSERT INTO public.employee_employment_history(actor_user_id,target_user_id,operation,before_status,after_status,
  account_event_id,outcome,reason) VALUES(p_actor,p_target,coalesce(left(p_operation,40),'INVALID'),v_before,
  CASE WHEN v_code='APPLIED' THEN v_next END,v_event,v_code,CASE WHEN v_code='APPLIED' THEN btrim(p_reason) END);
 RETURN v_code;
END $$;
REVOKE ALL ON FUNCTION public.epms_employee_employment_change(uuid,uuid,bigint,text,boolean,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_employment_change(uuid,uuid,bigint,text,boolean,text) TO epms_rbac_runtime;

CREATE FUNCTION public.epms_employee_account_restore(p_actor uuid,p_target uuid,p_version bigint,
 p_operation text,p_emergency boolean,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user public.users%ROWTYPE; v_code text:='DENIED'; v_next text; v_event uuid; v_role uuid;
 v_assignment uuid; v_before text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF public.epms_employee_employment_authorized(p_actor,p_target) THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
  SELECT * INTO STRICT v_user FROM public.users WHERE user_id=p_target FOR UPDATE;
  v_before:=v_user.employment_status;
  v_code:='INVALID';
  IF p_operation = 'RESTORE_ACCESS' AND p_version IS NOT NULL
   AND p_emergency IS NOT NULL AND p_reason IS NOT NULL AND length(btrim(p_reason)) BETWEEN 1 AND 500 THEN
   IF p_version<>v_user.version THEN v_code:='STALE';
   ELSIF v_user.is_archived OR v_user.employment_status='SEPARATED' THEN v_code:='SEPARATED';
   ELSIF p_operation='RESTORE_ACCESS' THEN
    IF NOT public.epms_employee_role_active(p_actor,'SYSTEM_ADMIN') THEN v_code:='DENIED';
    ELSIF v_user.is_active OR v_user.employment_status<>'ACTIVE' OR NOT EXISTS(
     SELECT 1 FROM public.employee_employment_history WHERE target_user_id=p_target
     AND operation='SUSPEND' AND outcome='APPLIED' AND account_event_id=(SELECT e.event_id
      FROM public.team_account_lifecycle_events e WHERE e.target_user_id=p_target
      ORDER BY e.occurred_at DESC,e.event_id DESC LIMIT 1)) THEN v_code:='INVALID';
    ELSE
     BEGIN
      -- Restore only baseline Member access. Prior roles and Team relationships are never restored implicitly.
      UPDATE public.users SET is_active=true,updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1
       WHERE user_id=p_target;
      SELECT role_id INTO STRICT v_role FROM public.security_roles WHERE code='MEMBER' AND is_active;
      INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
       VALUES(p_target,v_role,p_actor) RETURNING assignment_id INTO v_assignment;
      INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
       VALUES(v_assignment,p_target,p_actor,'GRANT','Baseline access restored after employment suspension');
      v_next:='ACTIVE'; v_code:='APPLIED';
     EXCEPTION WHEN integrity_constraint_violation OR raise_exception THEN v_code:='BLOCKED'; END;
    END IF;
   END IF;
  END IF;
 END IF;
 INSERT INTO public.employee_employment_history(actor_user_id,target_user_id,operation,before_status,after_status,
  account_event_id,outcome,reason) VALUES(p_actor,p_target,coalesce(left(p_operation,40),'INVALID'),v_before,
  CASE WHEN v_code='APPLIED' THEN v_next END,v_event,v_code,CASE WHEN v_code='APPLIED' THEN btrim(p_reason) END);
 RETURN v_code;
END $$;
REVOKE ALL ON FUNCTION public.epms_employee_account_restore(uuid,uuid,bigint,text,boolean,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_account_restore(uuid,uuid,bigint,text,boolean,text) TO epms_rbac_runtime;
