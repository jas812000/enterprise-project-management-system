-- Security restrictions are distinct from employment and administrative account transitions.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.users ADD COLUMN security_restricted boolean NOT NULL DEFAULT false,
 ADD COLUMN security_resume_on_clear boolean NOT NULL DEFAULT false,
 ADD CONSTRAINT ck_users_security_restriction_account CHECK(NOT security_restricted OR NOT is_active),
 ADD CONSTRAINT ck_users_security_resume CHECK(NOT security_resume_on_clear OR (security_restricted AND NOT is_active));
CREATE TABLE public.employee_security_restriction_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), actor_user_id uuid NOT NULL, target_user_id uuid,
 operation text NOT NULL, outcome text NOT NULL CHECK(outcome IN ('APPLIED','GRANTED','DENIED','INVALID','CONFLICT','BLOCKED','STALE')),
 before_restricted boolean, after_restricted boolean, reason text, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_security_restriction_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.employee_security_restriction_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.employee_security_restriction_history
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,epms_rbac_function_owner;
-- No application runtime receives UPDATE on the independent restriction fields.
-- This invoker trigger also protects installations with broader legacy column grants.
CREATE FUNCTION public.epms_security_restriction_write_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF (TG_OP='INSERT' AND (NEW.security_restricted OR NEW.security_resume_on_clear)) OR
    (TG_OP='UPDATE' AND (NEW.security_restricted IS DISTINCT FROM OLD.security_restricted
       OR NEW.security_resume_on_clear IS DISTINCT FROM OLD.security_resume_on_clear)) THEN
  IF current_user IS DISTINCT FROM pg_get_userbyid((SELECT proowner FROM pg_proc
     WHERE oid=to_regprocedure('public.epms_employee_security_restriction_change(uuid,uuid,bigint,text,text)'))) THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Protected security restriction operation required';
  END IF;
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.epms_security_restriction_write_guard() FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;

CREATE FUNCTION public.epms_employee_restriction_clearance(p_user uuid) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.employee_security_positions p WHERE p.user_id=p_user
  AND p.restriction_clearance AND public.epms_employee_security_active_position(p_user)='CYBERSECURITY_ANALYST');
$$;
ALTER FUNCTION public.epms_employee_restriction_clearance(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_restriction_clearance(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_restriction_clearance(uuid) TO CURRENT_USER;
CREATE FUNCTION public.epms_employee_restriction_clearance_change(p_actor uuid,p_target uuid,p_version bigint,
 p_enabled boolean,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_code text:='DENIED'; u public.users%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_actor IS DISTINCT FROM p_target AND public.epms_employee_security_active_position(p_actor)='CYBERSECURITY_MANAGER'
 AND public.epms_employee_security_active_position(p_target)='CYBERSECURITY_ANALYST' THEN
  SELECT * INTO u FROM public.users WHERE user_id=p_target AND organization_id=(SELECT organization_id FROM public.users WHERE user_id=p_actor)
   FOR UPDATE;
  IF FOUND THEN
   IF p_version IS DISTINCT FROM u.version THEN v_code:='STALE';
   ELSIF p_enabled IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN v_code:='INVALID';
   ELSIF p_enabled IS NOT DISTINCT FROM public.epms_employee_restriction_clearance(p_target) THEN v_code:='INVALID';
   ELSE
    UPDATE public.employee_security_positions SET restriction_clearance=p_enabled WHERE user_id=p_target;
    UPDATE public.users SET version=version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp() WHERE user_id=p_target;
    v_code:='APPLIED';
   END IF;
  END IF;
 END IF;
 INSERT INTO public.employee_security_restriction_history(actor_user_id,target_user_id,operation,outcome,reason)
 VALUES(p_actor,p_target,CASE WHEN p_enabled THEN 'CLEARANCE_GRANT' ELSE 'CLEARANCE_REVOKE' END,v_code,
  CASE WHEN v_code='APPLIED' THEN btrim(p_reason) END);
 RETURN v_code;
END $$;
REVOKE ALL ON FUNCTION public.epms_employee_restriction_clearance_change(uuid,uuid,bigint,boolean,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_restriction_clearance_change(uuid,uuid,bigint,boolean,text) TO epms_rbac_runtime;

-- Only the invariant checker may regard a temporarily held leader as a dormant
-- relationship. All effective Team/RBAC/authentication predicates still require is_active.
CREATE FUNCTION public.epms_team_security_dormant_member(p_membership uuid,p_team uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.team_memberships m JOIN public.users u
  ON u.user_id=m.user_id AND u.organization_id=m.organization_id
  JOIN public.account_types a USING(account_type_id)
  JOIN public.teams t ON t.team_id=m.team_id AND t.organization_id=m.organization_id
  WHERE m.team_membership_id=p_membership AND m.team_id=p_team AND m.left_at IS NULL
  AND u.security_restricted AND u.security_resume_on_clear AND NOT u.is_active AND NOT u.is_archived
  AND u.employment_status='ACTIVE' AND a.code='HUMAN' AND NOT t.is_archived);
$$;
REVOKE ALL ON FUNCTION public.epms_team_security_dormant_member(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;

CREATE OR REPLACE FUNCTION public.epms_rbac_guard_user_lifecycle() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$
DECLARE v_count integer;
BEGIN
 IF TG_OP='UPDATE' AND (NEW.is_active IS DISTINCT FROM OLD.is_active OR
   NEW.is_archived IS DISTINCT FROM OLD.is_archived OR
   NEW.account_type_id IS DISTINCT FROM OLD.account_type_id) THEN
  PERFORM pg_advisory_xact_lock(1832, 12);
  IF NEW.security_restricted AND NOT OLD.security_restricted AND NEW.security_resume_on_clear
   AND OLD.is_active AND NOT NEW.is_active AND NEW.is_archived=OLD.is_archived
   AND NEW.account_type_id=OLD.account_type_id THEN RETURN NEW; END IF;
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
        AND x.valid_from<=clock_timestamp() AND u.is_active AND NOT u.is_archived AND a.code='HUMAN';
    IF v_count=0 THEN RAISE EXCEPTION 'Cannot disable or reclassify the last active SYSTEM_ADMIN'; END IF;
  END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.epms_team_guard_account_lifecycle() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF NEW.is_active IS DISTINCT FROM OLD.is_active OR NEW.is_archived IS DISTINCT FROM OLD.is_archived
 OR NEW.account_type_id IS DISTINCT FROM OLD.account_type_id THEN
  PERFORM pg_advisory_xact_lock(1832,12);
  IF NEW.security_restricted AND NOT OLD.security_restricted AND NEW.security_resume_on_clear
   AND OLD.is_active AND NOT NEW.is_active AND NEW.is_archived=OLD.is_archived
   AND NEW.account_type_id=OLD.account_type_id THEN RETURN NEW; END IF;
  IF (NOT NEW.is_active OR NEW.is_archived OR NOT EXISTS
      (SELECT 1 FROM public.account_types WHERE account_type_id=NEW.account_type_id AND code='HUMAN'))
    AND (EXISTS (SELECT 1 FROM public.team_memberships WHERE user_id=OLD.user_id AND left_at IS NULL)
      OR EXISTS (SELECT 1 FROM public.team_leadership_assignments WHERE user_id=OLD.user_id AND ended_at IS NULL)
      OR EXISTS (SELECT 1 FROM public.team_leadership_alternates WHERE user_id=OLD.user_id AND revoked_at IS NULL)) THEN
   RAISE EXCEPTION 'Close Team dependencies through protected account lifecycle operation';
  END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.epms_team_validate_transaction() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF EXISTS (SELECT 1 FROM public.teams t WHERE t.is_active
  AND NOT public.epms_team_has_eligible_leader(t.team_id)) THEN
  RAISE EXCEPTION 'Active Team must retain eligible membership and leadership';
 END IF;
 IF EXISTS (SELECT 1 FROM public.security_user_roles x JOIN public.security_roles r USING(role_id)
  WHERE r.code='TEAM_LEAD' AND x.revoked_at IS NULL AND NOT EXISTS (
   SELECT 1 FROM public.team_leadership_assignments l WHERE l.rbac_assignment_id=x.assignment_id
   AND l.user_id=x.user_id AND l.ended_at IS NULL AND (public.epms_team_eligible_member(l.team_membership_id,l.team_id)
    OR public.epms_team_security_dormant_member(l.team_membership_id,l.team_id)))) THEN
  RAISE EXCEPTION 'TEAM_LEAD requires an open eligible Team relationship';
 END IF;
 IF EXISTS (SELECT 1 FROM public.team_leadership_assignments l JOIN public.teams t USING(team_id)
  WHERE l.ended_at IS NULL AND ((NOT public.epms_team_eligible_member(l.team_membership_id,l.team_id)
   AND NOT public.epms_team_security_dormant_member(l.team_membership_id,l.team_id)) OR NOT EXISTS (
   SELECT 1 FROM public.security_user_roles x JOIN public.security_roles r USING(role_id)
   WHERE x.assignment_id=l.rbac_assignment_id AND x.user_id=l.user_id AND r.code='TEAM_LEAD'
   AND r.is_active AND x.revoked_at IS NULL AND x.valid_from<=clock_timestamp() AND x.valid_until IS NULL))) THEN
  RAISE EXCEPTION 'Active Team leadership requires valid scoped RBAC';
 END IF;
 RETURN NULL;
END $$;

CREATE FUNCTION public.epms_employee_security_restriction_change(p_actor uuid,p_target uuid,p_version bigint,
 p_operation text,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_code text:='DENIED'; v_position text; u public.users%ROWTYPE; s record; t record;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_position:=public.epms_employee_security_active_position(p_actor);
 IF p_actor IS DISTINCT FROM p_target AND (v_position='CYBERSECURITY_MANAGER' OR
    (p_operation='IMPOSE' AND public.epms_employee_restriction_clearance(p_actor))) THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
  SELECT * INTO u FROM public.users WHERE user_id=p_target AND organization_id=(SELECT organization_id FROM public.users WHERE user_id=p_actor)
   AND EXISTS(SELECT 1 FROM public.account_types a WHERE a.account_type_id=users.account_type_id AND a.code='HUMAN' AND a.is_active)
   FOR UPDATE;
  IF FOUND THEN
   IF p_version IS DISTINCT FROM u.version THEN v_code:='STALE';
   ELSIF p_operation IS NULL OR p_operation NOT IN ('IMPOSE','LIFT') OR p_reason IS NULL
     OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN v_code:='INVALID';
   ELSIF p_operation='IMPOSE' AND (u.security_restricted OR u.is_archived) THEN v_code:='INVALID';
   ELSIF p_operation='LIFT' AND NOT u.security_restricted THEN v_code:='INVALID';
   ELSIF p_operation='IMPOSE' AND v_position<>'CYBERSECURITY_MANAGER'
    AND public.epms_employee_security_active_position(p_target)='CYBERSECURITY_MANAGER' THEN v_code:='DENIED';
   ELSIF p_operation='IMPOSE' AND public.epms_employee_security_active_position(p_target)='CYBERSECURITY_MANAGER'
    AND NOT EXISTS(SELECT 1 FROM public.employee_security_positions p WHERE p.user_id<>p_target
     AND p.organization_id=u.organization_id AND public.epms_employee_security_active_position(p.user_id)='CYBERSECURITY_MANAGER') THEN v_code:='BLOCKED';
   ELSIF p_operation='IMPOSE' AND u.is_active AND u.employment_status<>'ACTIVE' THEN v_code:='BLOCKED';
   ELSIF p_operation='LIFT' AND u.security_resume_on_clear AND (u.employment_status<>'ACTIVE' OR u.is_archived)
     THEN v_code:='BLOCKED';
   ELSE
    BEGIN
     IF p_operation='IMPOSE' THEN
      UPDATE public.users SET security_restricted=true,security_resume_on_clear=u.is_active,is_active=false,
       updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1 WHERE user_id=p_target;
      FOR s IN SELECT session_id FROM public.user_auth_sessions WHERE user_id=p_target AND revoked_at IS NULL ORDER BY session_id LOOP
       PERFORM public.epms_auth_revoke_internal(s.session_id,'SECURITY_EVENT');
      END LOOP;
      -- Temporary restrictions never grant emergency alternate leadership automatically.
      -- If the last eligible lead is lost, deactivate the Team while preserving its assignments.
      FOR t IN SELECT q.* FROM public.teams q WHERE q.is_active AND EXISTS(
       SELECT 1 FROM public.team_leadership_assignments l WHERE l.team_id=q.team_id AND l.user_id=p_target AND l.ended_at IS NULL)
       AND NOT public.epms_team_has_eligible_leader(q.team_id) ORDER BY q.team_id FOR UPDATE OF q LOOP
       INSERT INTO public.team_lifecycle_events(organization_id,team_id,actor_user_id,from_status,to_status,resulting_version,reason)
        VALUES(t.organization_id,t.team_id,p_actor,'ACTIVE','INACTIVE',t.version+1,'Temporary security restriction: eligible leadership unavailable');
       UPDATE public.teams SET lifecycle_status='INACTIVE',is_active=false,updated_by_user_id=p_actor,
        updated_at=clock_timestamp(),version=version+1 WHERE team_id=t.team_id;
      END LOOP;
     ELSE
      -- Restore only access that was active before this restriction and has not
      -- subsequently been independently disabled. Never reactivate a Team here.
      UPDATE public.users SET security_restricted=false,security_resume_on_clear=false,
       is_active=(u.security_resume_on_clear AND u.employment_status='ACTIVE' AND NOT u.is_archived),
       updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1 WHERE user_id=p_target;
     END IF;
     v_code:='APPLIED';
    EXCEPTION WHEN integrity_constraint_violation OR raise_exception OR insufficient_privilege THEN v_code:='BLOCKED'; END;
   END IF;
  END IF;
 END IF;
 INSERT INTO public.employee_security_restriction_history(actor_user_id,target_user_id,operation,outcome,before_restricted,after_restricted,reason)
 VALUES(p_actor,p_target,coalesce(left(p_operation,40),'INVALID'),v_code,
  CASE WHEN v_code='APPLIED' THEN u.security_restricted END,
  CASE WHEN v_code='APPLIED' THEN p_operation='IMPOSE' END,CASE WHEN v_code='APPLIED' THEN btrim(p_reason) END);
 RETURN v_code;
END $$;
REVOKE ALL ON FUNCTION public.epms_employee_security_restriction_change(uuid,uuid,bigint,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_security_restriction_change(uuid,uuid,bigint,text,text) TO epms_rbac_runtime;
CREATE TRIGGER trg_security_restriction_write_guard BEFORE INSERT OR UPDATE OF security_restricted,security_resume_on_clear ON public.users
 FOR EACH ROW EXECUTE FUNCTION public.epms_security_restriction_write_guard();

-- A restricted employee may still be suspended or separated by authorized HR.
-- The permanent lifecycle closes the retained relationships and cancels automatic resume.

CREATE OR REPLACE FUNCTION public.epms_team_disable_account_internal(p_actor uuid,p_target uuid,p_type text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE
 v_org uuid; v_event uuid; v_operation uuid; v_now timestamptz;
 v_emergency boolean; v_archive boolean; v_end_type text; v_reason_code text;
 l record; m record; r record; s record;
BEGIN
 IF p_actor IS NULL OR p_target IS NULL OR p_actor=p_target OR p_reason IS NULL
 OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 OR p_type IS NULL OR p_type NOT IN
 ('PLANNED_DEACTIVATION','PLANNED_ARCHIVAL','ACCOUNT_SECURITY','EMERGENCY_DEACTIVATION','EMERGENCY_TERMINATION') THEN
  RAISE EXCEPTION 'Invalid account lifecycle request' USING ERRCODE='22023';
 END IF;
 -- Acquire shared RBAC lock before per-user credential lock, before row locks.
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
 SELECT u.organization_id INTO v_org FROM public.users u JOIN public.account_types a USING(account_type_id)
 WHERE u.user_id=p_target AND (u.is_active OR u.security_resume_on_clear) AND NOT u.is_archived AND a.code='HUMAN' FOR NO KEY UPDATE OF u;
 IF v_org IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Active employee unavailable'; END IF;
 v_emergency:=p_type IN ('ACCOUNT_SECURITY','EMERGENCY_DEACTIVATION','EMERGENCY_TERMINATION');
 v_archive:=p_type IN ('PLANNED_ARCHIVAL','EMERGENCY_TERMINATION');
 v_end_type:=CASE WHEN v_archive THEN 'ACCOUNT_ARCHIVED' ELSE 'ACCOUNT_DEACTIVATED' END;
 v_reason_code:=CASE WHEN p_type='ACCOUNT_SECURITY' THEN 'ACCOUNT_SECURITY'
  WHEN p_type='EMERGENCY_TERMINATION' THEN 'EMPLOYMENT_ENDED' ELSE 'ADMINISTRATIVE_DECISION' END;
 INSERT INTO public.team_account_lifecycle_events(organization_id,actor_user_id,target_user_id,event_type,reason)
 VALUES(v_org,p_actor,p_target,p_type,btrim(p_reason)) RETURNING event_id INTO v_event;
 -- Revoke sessions through the existing protected session-before-token operation.
 FOR s IN SELECT session_id FROM public.user_auth_sessions WHERE user_id=p_target AND revoked_at IS NULL ORDER BY session_id LOOP
  PERFORM public.epms_auth_revoke_internal(s.session_id,CASE WHEN v_emergency THEN 'SECURITY_EVENT' ELSE 'ADMIN_REVOKED' END);
 END LOOP;
 -- Close leadership before membership and before disabling the account.
 FOR l IN SELECT a.team_leadership_assignment_id,a.team_id,t.is_active
   FROM public.team_leadership_assignments a JOIN public.teams t USING(team_id)
   WHERE a.user_id=p_target AND a.ended_at IS NULL ORDER BY a.team_id LOOP
  IF v_emergency AND l.is_active THEN
   PERFORM public.epms_team_emergency_succession_internal(p_actor,l.team_id,l.team_leadership_assignment_id,p_type,p_reason);
   SELECT end_event_id INTO STRICT v_operation FROM public.team_leadership_assignments
    WHERE team_leadership_assignment_id=l.team_leadership_assignment_id;
  ELSE
   v_operation:=public.epms_team_record_event(v_org,l.team_id,p_actor,p_target,
      CASE WHEN v_emergency THEN 'EMERGENCY' ELSE 'LEADER_END' END,p_reason);
   PERFORM public.epms_team_close_leadership(l.team_leadership_assignment_id,v_operation);
   IF l.is_active AND NOT public.epms_team_has_eligible_leader(l.team_id) THEN
    RAISE EXCEPTION 'Planned departure requires leadership replacement or prior Team deactivation' USING ERRCODE='23514';
   END IF;
  END IF;
  INSERT INTO public.team_account_operation_links VALUES(v_operation,v_event);
 END LOOP;
 FOR m IN SELECT team_membership_id,team_id FROM public.team_memberships
   WHERE user_id=p_target AND left_at IS NULL ORDER BY team_id LOOP
  v_operation:=public.epms_team_record_event(v_org,m.team_id,p_actor,p_target,'MEMBER_LEAVE',p_reason);
  INSERT INTO public.team_account_operation_links VALUES(v_operation,v_event);
  v_now:=clock_timestamp();
  UPDATE public.team_leadership_alternates SET revoked_at=v_now,revoked_by_user_id=p_actor,revocation_reason=btrim(p_reason)
   WHERE team_membership_id=m.team_membership_id AND revoked_at IS NULL AND (NOT v_emergency OR v_archive);
  UPDATE public.team_memberships SET left_at=v_now,end_type_code=v_end_type,
   removal_reason_code=v_reason_code,removal_comment=btrim(p_reason),removed_by_user_id=p_actor,
   account_lifecycle_event_id=v_event,updated_at=v_now,version=version+1 WHERE team_membership_id=m.team_membership_id;
 END LOOP;
 -- Revoke remaining RBAC assignments so reactivation cannot silently restore them.
 -- Future-dated grants are not issued by the current administration path; retain
 -- the existing revoked_at>=valid_from constraint rather than weakening it.
 FOR r IN SELECT assignment_id,valid_from FROM public.security_user_roles WHERE user_id=p_target AND revoked_at IS NULL ORDER BY assignment_id LOOP
  UPDATE public.security_user_roles SET revoked_at=greatest(clock_timestamp(),r.valid_from),revoked_by_user_id=p_actor
   WHERE assignment_id=r.assignment_id;
  INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
   VALUES(r.assignment_id,p_target,p_actor,'REVOKE',btrim(p_reason));
 END LOOP;
 v_now:=clock_timestamp();
 UPDATE public.users SET is_active=false,is_archived=v_archive,security_resume_on_clear=false,
  archived_at=CASE WHEN v_archive THEN v_now END,archived_by_user_id=CASE WHEN v_archive THEN p_actor END,
  archive_reason=CASE WHEN v_archive THEN btrim(p_reason) END,
  updated_by_user_id=p_actor,updated_at=v_now,version=version+1 WHERE user_id=p_target;
 PERFORM public.epms_project_reconcile_management_security(p_actor,p_target,v_event,'ACCOUNT',v_emergency,p_reason);
 RETURN v_event;
END $$;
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
      IF p_operation<>'ACTIVATE' AND (v_user.is_active OR v_user.security_resume_on_clear) THEN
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
CREATE OR REPLACE FUNCTION public.epms_employee_account_restore(p_actor uuid,p_target uuid,p_version bigint,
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
    ELSIF v_user.security_restricted THEN v_code:='BLOCKED';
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

CREATE FUNCTION public.epms_employee_security_restriction_directory(p_actor uuid,p_search text,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_manager boolean; v_result text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_manager:=coalesce(public.epms_employee_security_active_position(p_actor)='CYBERSECURITY_MANAGER',false);
 IF (v_manager OR public.epms_employee_restriction_clearance(p_actor)) AND p_search IS NOT NULL AND length(p_search)<=200
 AND p_limit BETWEEN 1 AND 100 AND p_offset>=0 THEN
  SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
  WITH eligible AS MATERIALIZED (
   SELECT u.user_id,u.first_name,u.last_name,u.email,u.is_active,u.is_archived,u.employment_status,u.security_restricted,u.version,
    public.epms_employee_security_position(u.user_id) AS position_code,
    public.epms_employee_restriction_clearance(u.user_id) AS clearance
   FROM public.users u JOIN public.account_types a USING(account_type_id)
   WHERE u.organization_id=v_org AND a.code='HUMAN' AND u.user_id<>p_actor
    AND (NOT u.is_archived OR u.security_restricted)
    AND (p_search='' OR position(lower(btrim(p_search)) in lower(concat_ws(' ',u.first_name,u.last_name,u.email)))>0)
  ), page AS (SELECT * FROM eligible ORDER BY lower(last_name),lower(first_name),user_id LIMIT p_limit OFFSET p_offset)
  SELECT jsonb_build_object('canLift',v_manager,'matchingTotal',(SELECT count(*) FROM eligible),
   'employees',coalesce((SELECT jsonb_agg(jsonb_build_object('userId',p.user_id,'name',concat_ws(' ',p.first_name,p.last_name),
    'email',p.email,'active',p.is_active,'archived',p.is_archived,'employmentStatus',p.employment_status,
    'securityRestricted',p.security_restricted,'version',p.version,'position',p.position_code,'clearance',p.clearance)
    ORDER BY lower(p.last_name),lower(p.first_name),p.user_id) FROM page p),'[]'::jsonb))::text INTO v_result;
 END IF;
 INSERT INTO public.employee_security_restriction_history(actor_user_id,operation,outcome)
  VALUES(p_actor,'DIRECTORY',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
REVOKE ALL ON FUNCTION public.epms_employee_security_restriction_directory(uuid,text,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_security_restriction_directory(uuid,text,integer,integer) TO epms_rbac_runtime;
-- Auditors have independent read access to both append-only security histories.
CREATE FUNCTION public.epms_employee_security_audit(p_actor uuid,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF public.epms_employee_security_active_position(p_actor)='AUDITOR' AND p_limit BETWEEN 1 AND 100 AND p_offset>=0 THEN
  SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
  WITH events AS (
   SELECT h.event_id,h.actor_user_id,h.target_user_id,h.operation,h.outcome,h.reason,h.occurred_at
    FROM public.employee_security_position_history h JOIN public.users u ON u.user_id=h.actor_user_id
    WHERE u.organization_id=v_org
   UNION ALL
   SELECT h.event_id,h.actor_user_id,h.target_user_id,h.operation,h.outcome,h.reason,h.occurred_at
    FROM public.employee_security_restriction_history h JOIN public.users u ON u.user_id=h.actor_user_id
    WHERE u.organization_id=v_org AND h.operation<>'AUDIT_READ'
  ), page AS (SELECT * FROM events ORDER BY occurred_at DESC,event_id DESC LIMIT p_limit OFFSET p_offset)
  SELECT jsonb_build_object('matchingTotal',(SELECT count(*) FROM events),'events',coalesce((SELECT jsonb_agg(
   jsonb_build_object('eventId',e.event_id,'actorUserId',e.actor_user_id,'targetUserId',e.target_user_id,
    'operation',e.operation,'outcome',e.outcome,'reason',e.reason,'occurredAt',e.occurred_at)
    ORDER BY e.occurred_at DESC,e.event_id DESC) FROM page e),'[]'::jsonb))::text INTO v_result;
 END IF;
 INSERT INTO public.employee_security_restriction_history(actor_user_id,operation,outcome)
  VALUES(p_actor,'AUDIT_READ',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
REVOKE ALL ON FUNCTION public.epms_employee_security_audit(uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_security_audit(uuid,integer,integer) TO epms_rbac_runtime;

GRANT EXECUTE ON FUNCTION public.epms_employee_security_position(uuid) TO CURRENT_USER;
CREATE OR REPLACE FUNCTION public.epms_employee_directory(p_actor uuid,p_search text,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 IF p_actor IS NULL OR p_search IS NULL OR length(p_search)>200 OR p_limit IS NULL
 OR p_limit NOT BETWEEN 1 AND 100 OR p_offset IS NULL OR p_offset<0 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid employee directory query'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 BEGIN
  v_org:=public.epms_employee_personnel_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL;
 END;
 IF v_org IS NOT NULL THEN
  WITH employees AS MATERIALIZED (
   SELECT u.user_id,u.first_name,u.last_name,u.employee_number,u.email,u.department_id,
    d.name AS department_name,u.supervisor_user_id,
    CASE WHEN s.user_id IS NOT NULL THEN concat_ws(' ',s.first_name,s.last_name) END AS supervisor_name,
    u.is_active,u.is_archived,u.security_restricted,u.version,u.job_title,u.work_phone,u.work_phone_extension,
    u.employment_start_date,u.employment_type,u.employment_status,public.epms_employee_roles(u.user_id) AS roles,
    public.epms_employee_hr_active(u.user_id) AS hr_enabled,
    coalesce(public.epms_employee_hr_position(u.user_id),public.epms_employee_security_position(u.user_id)) AS hr_position,
   public.epms_employee_security_active_position(u.user_id) AS active_security_position
   FROM public.users u JOIN public.account_types a ON a.account_type_id=u.account_type_id
   LEFT JOIN public.departments d ON d.department_id=u.department_id AND d.organization_id=u.organization_id
   LEFT JOIN public.users s ON s.user_id=u.supervisor_user_id AND s.organization_id=u.organization_id
   WHERE u.organization_id=v_org AND a.code='HUMAN'
   AND (p_search='' OR position(lower(btrim(p_search)) in lower(concat_ws(' ',
    u.first_name,u.last_name,u.email,u.employee_number,d.name)))>0)
  ), page AS (SELECT * FROM employees ORDER BY lower(last_name),lower(first_name),user_id
    LIMIT p_limit OFFSET p_offset)
  SELECT jsonb_build_object('matchingTotal',(SELECT count(*) FROM employees),
   'employees',coalesce((SELECT jsonb_agg(jsonb_build_object('userId',p.user_id,
    'firstName',p.first_name,'lastName',p.last_name,'employeeNumber',p.employee_number,
    'email',p.email,'departmentId',p.department_id,'departmentName',p.department_name,
    'supervisorUserId',p.supervisor_user_id,'supervisorName',p.supervisor_name,
    'active',p.is_active,'archived',p.is_archived,'securityRestricted',p.security_restricted,'version',p.version,
    'jobTitle',p.job_title,'workPhone',p.work_phone,'workPhoneExtension',p.work_phone_extension,
    'employmentStartDate',p.employment_start_date,'employmentType',p.employment_type,'hrEnabled',p.hr_enabled,'departmentalPosition',p.hr_position,'activeSecurityPosition',p.active_security_position,'employmentStatus',p.employment_status,'roles',p.roles)
    ORDER BY lower(p.last_name),lower(p.first_name),p.user_id) FROM page p),'[]'::jsonb))::text
   INTO v_result;
 END IF;
 INSERT INTO public.employee_directory_access(actor_user_id,operation,outcome)
 VALUES(p_actor,'DIRECTORY',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_self(p_actor uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text;
BEGIN
 IF p_actor IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid employee query'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT jsonb_build_object('userId',u.user_id,'firstName',u.first_name,'lastName',u.last_name,
  'employeeNumber',u.employee_number,'email',u.email,'departmentId',u.department_id,'departmentName',d.name,
  'supervisorUserId',u.supervisor_user_id,'supervisorName',
  CASE WHEN s.user_id IS NOT NULL THEN concat_ws(' ',s.first_name,s.last_name) END,
  'active',u.is_active,'archived',u.is_archived,'securityRestricted',u.security_restricted,'version',u.version,
  'restrictionClearance',public.epms_employee_restriction_clearance(u.user_id),
  'activeSecurityPosition',public.epms_employee_security_active_position(u.user_id),
  'jobTitle',u.job_title,'workPhone',u.work_phone,'workPhoneExtension',u.work_phone_extension,
  'employmentStartDate',u.employment_start_date,'employmentType',u.employment_type,
  'hrEnabled',public.epms_employee_hr_active(u.user_id),'departmentalPosition',coalesce(public.epms_employee_hr_position(u.user_id),public.epms_employee_security_position(u.user_id)),'employmentStatus',u.employment_status,
  'roles',public.epms_employee_roles(u.user_id))::text INTO v_result
 FROM public.users u JOIN public.account_types a ON a.account_type_id=u.account_type_id
 JOIN public.organizations o ON o.organization_id=u.organization_id AND o.is_active
 LEFT JOIN public.departments d ON d.department_id=u.department_id AND d.organization_id=u.organization_id
 LEFT JOIN public.users s ON s.user_id=u.supervisor_user_id AND s.organization_id=u.organization_id
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' AND a.is_active;
 INSERT INTO public.employee_directory_access(actor_user_id,operation,outcome)
 VALUES(p_actor,'SELF',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
