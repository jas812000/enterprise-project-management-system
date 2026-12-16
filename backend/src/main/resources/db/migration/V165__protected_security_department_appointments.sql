-- Departmental appointments are authoritative for new Cybersecurity and Auditing access.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.employee_security_departments (
 organization_id uuid NOT NULL REFERENCES public.organizations(organization_id),
 department_id uuid NOT NULL UNIQUE,
 department_code text NOT NULL CHECK(department_code IN ('CYBERSECURITY','AUDITING')),
 PRIMARY KEY(organization_id,department_code), UNIQUE(organization_id,department_id),
 FOREIGN KEY(organization_id,department_id) REFERENCES public.departments(organization_id,department_id)
);
CREATE TABLE public.employee_security_positions (
 user_id uuid PRIMARY KEY REFERENCES public.users(user_id), organization_id uuid NOT NULL,
 department_id uuid NOT NULL, position_code text NOT NULL
 CHECK(position_code IN ('CYBERSECURITY_ANALYST','CYBERSECURITY_MANAGER','AUDITOR')),
 assignment_id uuid NOT NULL UNIQUE REFERENCES public.security_user_roles(assignment_id),
 restriction_clearance boolean NOT NULL DEFAULT false,
 CHECK(NOT restriction_clearance OR position_code='CYBERSECURITY_ANALYST'),
 FOREIGN KEY(organization_id,department_id) REFERENCES public.employee_security_departments(organization_id,department_id)
);
CREATE TABLE public.employee_security_position_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), actor_user_id uuid NOT NULL,
 target_user_id uuid, operation text NOT NULL, previous_position text, position_code text,
 outcome text NOT NULL CHECK(outcome IN ('GRANTED','DENIED','INVALID','CONFLICT','MIGRATED')),
 reason text, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_security_position_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.employee_security_position_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_security_department_identity_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.employee_security_departments FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON public.employee_security_departments,public.employee_security_positions,public.employee_security_position_history
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.employee_security_departments TO epms_rbac_function_owner;
GRANT SELECT,INSERT,UPDATE,DELETE ON public.employee_security_positions TO epms_rbac_function_owner;
GRANT INSERT ON public.employee_security_position_history TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_employee_security_department(p_org uuid,p_actor uuid,p_code text) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_department uuid; v_name text;
BEGIN
 IF p_code NOT IN ('CYBERSECURITY','AUDITING') THEN RAISE EXCEPTION 'Invalid security department'; END IF;
 v_name:=CASE p_code WHEN 'CYBERSECURITY' THEN 'Cybersecurity' ELSE 'Auditing' END;
 SELECT department_id INTO v_department FROM public.employee_security_departments
 WHERE organization_id=p_org AND department_code=p_code;
 IF v_department IS NULL THEN
  SELECT department_id INTO v_department FROM public.departments
   WHERE organization_id=p_org AND lower(name)=lower(v_name) AND is_active AND NOT is_archived;
  IF v_department IS NULL THEN
   INSERT INTO public.departments(organization_id,name,created_by_user_id,updated_by_user_id)
    VALUES(p_org,v_name,p_actor,p_actor) RETURNING department_id INTO v_department;
  END IF;
  INSERT INTO public.employee_security_departments(organization_id,department_id,department_code)
   VALUES(p_org,v_department,p_code);
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.departments WHERE department_id=v_department AND is_active AND NOT is_archived)
 THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Registered security department unavailable'; END IF;
 RETURN v_department;
END $$;
ALTER FUNCTION public.epms_employee_security_department(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_security_department(uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_security_department(uuid,uuid,text) TO CURRENT_USER;

-- Migrate explicit existing grants without inferring a manager or restriction clearance.
DO $$
DECLARE r record; v_department uuid; v_position text;
BEGIN
 FOR r IN SELECT a.assignment_id,a.user_id,a.granted_by_user_id,a.valid_from,a.valid_until,sr.code,
  u.organization_id,u.is_active,u.is_archived,u.employment_status
  FROM public.security_user_roles a JOIN public.security_roles sr USING(role_id) JOIN public.users u USING(user_id)
  WHERE sr.code IN ('CYBERSECURITY','AUDITOR') AND a.revoked_at IS NULL ORDER BY a.user_id LOOP
  IF r.granted_by_user_id IS NULL OR NOT r.is_active OR r.is_archived OR r.employment_status<>'ACTIVE'
   OR r.valid_from>clock_timestamp() OR r.valid_until IS NOT NULL
   OR EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles sr USING(role_id)
    WHERE a.user_id=r.user_id AND a.revoked_at IS NULL AND sr.code<>r.code)
   OR EXISTS(SELECT 1 FROM public.team_memberships m WHERE m.user_id=r.user_id AND m.left_at IS NULL)
  THEN RAISE EXCEPTION 'Legacy security role requires explicit departmental reconciliation before V165'; END IF;
  v_position:=CASE r.code WHEN 'CYBERSECURITY' THEN 'CYBERSECURITY_ANALYST' ELSE 'AUDITOR' END;
  v_department:=public.epms_employee_security_department(r.organization_id,r.granted_by_user_id,
   CASE r.code WHEN 'CYBERSECURITY' THEN 'CYBERSECURITY' ELSE 'AUDITING' END);
  INSERT INTO public.employee_security_positions(user_id,organization_id,department_id,position_code,assignment_id)
   VALUES(r.user_id,r.organization_id,v_department,v_position,r.assignment_id);
  UPDATE public.users SET department_id=v_department,version=version+1,updated_at=clock_timestamp()
   WHERE user_id=r.user_id;
  INSERT INTO public.employee_security_position_history(actor_user_id,target_user_id,operation,position_code,outcome,reason)
   VALUES(r.granted_by_user_id,r.user_id,'MIGRATE',v_position,'MIGRATED','Existing authorized security grant; no manager clearance inferred');
 END LOOP;
END $$;

CREATE FUNCTION public.epms_employee_security_department_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF TG_OP='INSERT' OR NEW.department_id IS DISTINCT FROM OLD.department_id THEN
  PERFORM pg_advisory_xact_lock(1832,12);
  IF EXISTS(SELECT 1 FROM public.departments d WHERE d.department_id=NEW.department_id
    AND lower(d.name) IN ('cybersecurity','auditing'))
   AND NOT EXISTS(SELECT 1 FROM public.employee_security_positions p WHERE p.user_id=NEW.user_id
    AND p.department_id=NEW.department_id AND p.organization_id=NEW.organization_id)
  THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Security department requires protected appointment'; END IF;
  IF EXISTS(SELECT 1 FROM public.employee_security_positions p WHERE p.user_id=NEW.user_id
    AND p.department_id IS DISTINCT FROM NEW.department_id)
  THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Remove security appointment through protected operation first'; END IF;
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_employee_security_department_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_security_department_guard() FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_employee_security_department_guard BEFORE INSERT OR UPDATE OF department_id ON public.users
 FOR EACH ROW EXECUTE FUNCTION public.epms_employee_security_department_guard();
CREATE FUNCTION public.epms_security_department_catalog_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF EXISTS(SELECT 1 FROM public.employee_security_departments WHERE department_id=OLD.department_id)
 AND (NEW.name IS DISTINCT FROM OLD.name OR NOT NEW.is_active OR NEW.is_archived) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Registered security department cannot be renamed or deactivated'; END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_security_department_catalog_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_security_department_catalog_guard() FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_security_department_catalog_guard BEFORE UPDATE ON public.departments
 FOR EACH ROW EXECUTE FUNCTION public.epms_security_department_catalog_guard();

CREATE FUNCTION public.epms_employee_security_position(p_user uuid) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT p.position_code FROM public.employee_security_positions p JOIN public.users u ON u.user_id=p.user_id
 WHERE p.user_id=p_user AND p.department_id=u.department_id AND p.organization_id=u.organization_id;
$$;
ALTER FUNCTION public.epms_employee_security_position(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_security_position(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
CREATE FUNCTION public.epms_employee_security_active_position(p_user uuid) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT p.position_code FROM public.employee_security_positions p JOIN public.users u ON u.user_id=p.user_id
 JOIN public.security_user_roles a ON a.assignment_id=p.assignment_id AND a.user_id=u.user_id
 JOIN public.security_roles r USING(role_id) JOIN public.departments d ON d.department_id=p.department_id
 WHERE p.user_id=p_user AND p.department_id=u.department_id AND p.organization_id=u.organization_id
 AND u.employment_status='ACTIVE' AND d.is_active AND NOT d.is_archived
 AND r.code=CASE WHEN p.position_code='AUDITOR' THEN 'AUDITOR' ELSE 'CYBERSECURITY' END
 AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
 AND public.epms_employee_role_active(p_user,r.code);
$$;
ALTER FUNCTION public.epms_employee_security_active_position(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_security_active_position(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_security_active_position(uuid) TO CURRENT_USER;

-- Explicit appointment is the only new path to a manager position. Legacy role commands
-- retain their signatures but route through this protected departmental operation.
CREATE FUNCTION public.epms_security_appointment_apply(p_actor uuid,p_target uuid,p_version bigint,
 p_position text,p_reason text,p_replace_member boolean) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE u public.users%ROWTYPE; prev public.employee_security_positions%ROWTYPE; v_org uuid;
 v_role uuid; v_assignment uuid; v_department uuid; r record;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_actor IS NULL OR p_target IS NULL OR p_actor=p_target
 OR NOT public.epms_employee_role_active(p_actor,'SYSTEM_ADMIN')
 OR NOT EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles sr USING(role_id)
  JOIN public.security_role_permissions rp USING(role_id) JOIN public.security_permissions sp USING(permission_id)
  WHERE a.user_id=p_actor AND sr.code='SYSTEM_ADMIN' AND sr.is_active AND a.revoked_at IS NULL
  AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp())
  AND sp.code='PRIVILEGED_ROLE_ASSIGN' AND sp.is_active)
 THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Security appointment denied'; END IF;
 SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
 SELECT * INTO u FROM public.users WHERE user_id=p_target AND organization_id=v_org AND NOT is_archived
 AND EXISTS(SELECT 1 FROM public.account_types a WHERE a.account_type_id=users.account_type_id AND a.code='HUMAN' AND a.is_active)
 FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Security appointment target unavailable'; END IF;
 IF p_version IS DISTINCT FROM u.version THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Stale employee version'; END IF;
 IF p_position IS NULL OR p_position NOT IN ('CYBERSECURITY_ANALYST','CYBERSECURITY_MANAGER','AUDITOR','NONE')
 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid security appointment'; END IF;
 SELECT * INTO prev FROM public.employee_security_positions WHERE user_id=p_target;
 IF p_position='NONE' AND prev.user_id IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='No appointment'; END IF;
 IF p_position<>'NONE' THEN
  IF NOT u.is_active OR u.employment_status<>'ACTIVE' OR public.epms_employee_hr_position(p_target) IS NOT NULL
   OR EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles sr USING(role_id)
    WHERE a.user_id=p_target AND a.revoked_at IS NULL AND a.assignment_id IS DISTINCT FROM prev.assignment_id
     AND (sr.code<>'MEMBER' OR NOT p_replace_member))
   OR EXISTS(SELECT 1 FROM public.team_leadership_assignments l WHERE l.user_id=p_target AND l.ended_at IS NULL)
   OR (p_replace_member AND EXISTS(SELECT 1 FROM public.team_memberships m WHERE m.user_id=p_target AND m.left_at IS NULL))
   OR (p_position<>'AUDITOR' AND EXISTS(SELECT 1 FROM public.team_memberships m WHERE m.user_id=p_target AND m.left_at IS NULL))
  THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Conflicting security appointment or Team relationship'; END IF;
  v_department:=public.epms_employee_security_department(v_org,p_actor,
   CASE WHEN p_position='AUDITOR' THEN 'AUDITING' ELSE 'CYBERSECURITY' END);
 END IF;
 IF prev.assignment_id IS NOT NULL THEN
  UPDATE public.security_user_roles SET revoked_at=greatest(clock_timestamp(),valid_from),revoked_by_user_id=p_actor
   WHERE assignment_id=prev.assignment_id AND revoked_at IS NULL;
  IF FOUND THEN INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
   VALUES(prev.assignment_id,p_target,p_actor,'REVOKE',btrim(p_reason)); END IF;
  DELETE FROM public.employee_security_positions WHERE user_id=p_target;
 END IF;
 IF p_position<>'NONE' THEN
  -- Explicit appointments replace only baseline Member access, not other operational roles.
  FOR r IN SELECT a.assignment_id FROM public.security_user_roles a JOIN public.security_roles sr USING(role_id)
   WHERE a.user_id=p_target AND a.revoked_at IS NULL AND sr.code='MEMBER' LOOP
   UPDATE public.security_user_roles SET revoked_at=greatest(clock_timestamp(),valid_from),revoked_by_user_id=p_actor
    WHERE assignment_id=r.assignment_id;
   INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
    VALUES(r.assignment_id,p_target,p_actor,'REVOKE',btrim(p_reason));
  END LOOP;
  SELECT role_id INTO STRICT v_role FROM public.security_roles WHERE is_active
   AND code=CASE WHEN p_position='AUDITOR' THEN 'AUDITOR' ELSE 'CYBERSECURITY' END;
  INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
   VALUES(p_target,v_role,p_actor) RETURNING assignment_id INTO v_assignment;
  INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
   VALUES(v_assignment,p_target,p_actor,'GRANT',btrim(p_reason));
  INSERT INTO public.employee_security_positions(user_id,organization_id,department_id,position_code,assignment_id)
   VALUES(p_target,v_org,v_department,p_position,v_assignment);
 ELSE v_assignment:=prev.assignment_id; END IF;
 UPDATE public.users SET department_id=v_department,updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1
  WHERE user_id=p_target;
 INSERT INTO public.employee_security_position_history(actor_user_id,target_user_id,operation,previous_position,position_code,outcome,reason)
 VALUES(p_actor,p_target,'APPOINT',prev.position_code,nullif(p_position,'NONE'),'GRANTED',btrim(p_reason));
 RETURN v_assignment;
END $$;
ALTER FUNCTION public.epms_security_appointment_apply(uuid,uuid,bigint,text,text,boolean) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_security_appointment_apply(uuid,uuid,bigint,text,text,boolean)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE FUNCTION public.epms_employee_security_position_change(p_actor uuid,p_target uuid,p_version bigint,
 p_position text,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_code text:='GRANTED';
BEGIN
 BEGIN
  PERFORM public.epms_security_appointment_apply(p_actor,p_target,p_version,p_position,p_reason,true);
 EXCEPTION WHEN insufficient_privilege THEN v_code:='DENIED';
  WHEN data_exception THEN v_code:='INVALID';
  WHEN integrity_constraint_violation OR raise_exception OR no_data_found THEN v_code:='CONFLICT';
 END;
 IF v_code<>'GRANTED' THEN
  INSERT INTO public.employee_security_position_history(actor_user_id,target_user_id,operation,outcome)
   VALUES(p_actor,p_target,'APPOINT',v_code);
 END IF;
 RETURN v_code;
END $$;
ALTER FUNCTION public.epms_employee_security_position_change(uuid,uuid,bigint,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_security_position_change(uuid,uuid,bigint,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_security_position_change(uuid,uuid,bigint,text,text) TO epms_rbac_runtime;

CREATE FUNCTION public.epms_security_team_membership_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF NEW.left_at IS NULL AND (TG_OP='INSERT' OR NEW.user_id IS DISTINCT FROM OLD.user_id OR OLD.left_at IS NOT NULL)
  AND public.epms_employee_security_position(NEW.user_id) IS NOT NULL
 THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Security departmental personnel cannot join an operational Team'; END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_security_team_membership_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_security_team_membership_guard() FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_security_team_membership_guard BEFORE INSERT OR UPDATE OF left_at,user_id ON public.team_memberships
 FOR EACH ROW EXECUTE FUNCTION public.epms_security_team_membership_guard();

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
 IF p_role='HUMAN_RESOURCES' THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Human Resources access requires a departmental appointment';
 END IF;
 IF public.epms_employee_security_position(p_target) IS NOT NULL THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Remove security departmental appointment before assigning another role';
 END IF;
 IF p_role<>'MEMBER' AND public.epms_employee_hr_position(p_target) IS NOT NULL THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Human Resources appointment conflicts with requested role';
 END IF;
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
 IF p_role IN ('CYBERSECURITY','AUDITOR') THEN
  RETURN public.epms_security_appointment_apply(p_actor,p_target,
   (SELECT version FROM public.users WHERE user_id=p_target),
   CASE p_role WHEN 'CYBERSECURITY' THEN 'CYBERSECURITY_ANALYST' ELSE 'AUDITOR' END,p_reason,false);
 END IF;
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
 IF v_role='HUMAN_RESOURCES' THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Human Resources access requires a departmental appointment';
 END IF;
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
 IF EXISTS(SELECT 1 FROM public.employee_security_positions WHERE assignment_id=p_assignment) THEN
  RETURN public.epms_security_appointment_apply(p_actor,v_target,
   (SELECT version FROM public.users WHERE user_id=v_target),'NONE',p_reason,false);
 END IF;
 UPDATE public.security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id=p_actor
 WHERE assignment_id=p_assignment AND revoked_at IS NULL RETURNING assignment_id INTO v_result;
 INSERT INTO public.security_role_assignment_history
 (assignment_id,target_user_id,actor_user_id,action,reason)
 VALUES(v_result,v_target,p_actor,'REVOKE',btrim(p_reason));
 PERFORM public.epms_project_reconcile_management_security(p_actor,v_target,v_result,'ROLE',true,p_reason);
 RETURN v_result;
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_official_options(p_actor uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 IF p_actor IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid actor'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 BEGIN v_org:=public.epms_employee_personnel_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL; END;
 IF v_org IS NOT NULL THEN
  SELECT jsonb_build_object('departments',coalesce((SELECT jsonb_agg(
   jsonb_build_object('id',d.department_id,'name',d.name) ORDER BY lower(d.name),d.department_id)
   FROM public.departments d WHERE d.organization_id=v_org AND d.is_active AND NOT d.is_archived
   AND lower(d.name) NOT IN ('cybersecurity','auditing')
   AND NOT EXISTS(SELECT 1 FROM public.employee_hr_departments h WHERE h.department_id=d.department_id)),'[]'::jsonb),
   'supervisors',coalesce((SELECT jsonb_agg(jsonb_build_object('id',u.user_id,
    'name',concat_ws(' ',u.first_name,u.last_name),'email',u.email)
    ORDER BY lower(u.last_name),lower(u.first_name),u.user_id)
    FROM public.users u JOIN public.account_types a ON a.account_type_id=u.account_type_id
    WHERE u.organization_id=v_org AND u.is_active AND NOT u.is_archived
    AND a.code='HUMAN' AND a.is_active),'[]'::jsonb))::text INTO v_result;
 END IF;
 INSERT INTO public.employee_official_change_history(actor_user_id,operation,outcome)
 VALUES(p_actor,'OPTIONS',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;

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
    u.is_active,u.is_archived,u.version,u.job_title,u.work_phone,u.work_phone_extension,
    u.employment_start_date,u.employment_type,u.employment_status,public.epms_employee_roles(u.user_id) AS roles,
    public.epms_employee_hr_active(u.user_id) AS hr_enabled,
    coalesce(public.epms_employee_hr_position(u.user_id),public.epms_employee_security_position(u.user_id)) AS hr_position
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
    'active',p.is_active,'archived',p.is_archived,'version',p.version,
    'jobTitle',p.job_title,'workPhone',p.work_phone,'workPhoneExtension',p.work_phone_extension,
    'employmentStartDate',p.employment_start_date,'employmentType',p.employment_type,'hrEnabled',p.hr_enabled,'departmentalPosition',p.hr_position,'employmentStatus',p.employment_status,'roles',p.roles)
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
  'active',u.is_active,'archived',u.is_archived,'version',u.version,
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

CREATE OR REPLACE FUNCTION public.epms_employee_hr_position_change(p_actor uuid,p_target uuid,p_version bigint,
 p_position text,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_user public.users%ROWTYPE; v_previous public.employee_hr_positions%ROWTYPE; v_org uuid;
 v_department uuid; v_role uuid; v_assignment uuid; v_code text:='DENIED';
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF p_actor IS DISTINCT FROM p_target AND public.epms_employee_role_active(p_actor,'ORG_ADMIN') THEN
  SELECT organization_id INTO v_org FROM public.users WHERE user_id=p_actor;
  SELECT * INTO v_user FROM public.users u WHERE u.user_id=p_target AND u.organization_id=v_org
   AND NOT u.is_archived AND (p_position='NONE' OR (u.is_active AND u.employment_status='ACTIVE'))
   AND EXISTS(SELECT 1 FROM public.account_types a WHERE a.account_type_id=u.account_type_id AND a.code='HUMAN' AND a.is_active)
   FOR UPDATE;
  IF FOUND THEN
   SELECT * INTO v_previous FROM public.employee_hr_positions WHERE user_id=p_target;
   IF p_version IS DISTINCT FROM v_user.version THEN v_code:='CONFLICT';
   ELSIF p_position IS NULL OR p_position NOT IN ('HR_GENERALIST','HR_MANAGER','NONE')
    OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN v_code:='INVALID';
   ELSIF p_position='NONE' AND v_previous.user_id IS NULL THEN v_code:='INVALID';
   ELSIF p_position<>'NONE' AND (public.epms_employee_security_position(p_target) IS NOT NULL OR EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
      WHERE a.user_id=p_target AND a.revoked_at IS NULL AND r.code NOT IN ('MEMBER','HUMAN_RESOURCES'))
     OR EXISTS(SELECT 1 FROM public.team_memberships WHERE user_id=p_target AND left_at IS NULL)) THEN v_code:='CONFLICT';
   ELSE
    BEGIN
     IF p_position<>'NONE' THEN v_department:=public.epms_employee_hr_department(v_org,p_actor); END IF;
     IF v_previous.assignment_id IS NOT NULL THEN
      UPDATE public.security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id=p_actor
       WHERE assignment_id=v_previous.assignment_id AND revoked_at IS NULL;
      IF FOUND THEN
       INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
        VALUES(v_previous.assignment_id,p_target,p_actor,'REVOKE',btrim(p_reason));
      END IF;
     END IF;
     DELETE FROM public.employee_hr_positions WHERE user_id=p_target;
     IF p_position<>'NONE' THEN
      SELECT role_id INTO STRICT v_role FROM public.security_roles WHERE code='HUMAN_RESOURCES' AND is_active;
      INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
       VALUES(p_target,v_role,p_actor) RETURNING assignment_id INTO v_assignment;
      INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
       VALUES(v_assignment,p_target,p_actor,'GRANT',btrim(p_reason));
      INSERT INTO public.employee_hr_positions(user_id,organization_id,department_id,position_code,assignment_id)
       VALUES(p_target,v_org,v_department,p_position,v_assignment);
     END IF;
     UPDATE public.users SET department_id=v_department,updated_by_user_id=p_actor,updated_at=clock_timestamp(),
      version=version+1 WHERE user_id=p_target;
     v_code:='GRANTED';
    EXCEPTION WHEN integrity_constraint_violation OR raise_exception THEN v_code:='CONFLICT'; END;
   END IF;
  END IF;
 END IF;
 INSERT INTO public.employee_hr_position_history(actor_user_id,target_user_id,previous_department_id,department_id,
  previous_position,position_code,outcome,reason) VALUES(p_actor,p_target,
  CASE WHEN v_code='GRANTED' THEN v_user.department_id END,CASE WHEN v_code='GRANTED' THEN v_department END,
  CASE WHEN v_code='GRANTED' THEN v_previous.position_code END,
  CASE WHEN v_code='GRANTED' THEN nullif(p_position,'NONE') END,v_code,
  CASE WHEN v_code='GRANTED' THEN btrim(p_reason) END);
 RETURN v_code;
END $$;
