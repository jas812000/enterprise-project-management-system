-- Department administration with explicit existing administrative authority.
GRANT SELECT (department_id,organization_id,name,description,is_active,is_archived,version),
 INSERT (organization_id,name,description,created_by_user_id,updated_by_user_id),
 UPDATE (name,description,is_active,updated_by_user_id,updated_at,version)
 ON public.departments TO epms_rbac_function_owner;
CREATE TABLE public.department_management_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), actor_user_id uuid NOT NULL,
 department_id uuid, operation text NOT NULL CHECK (operation IN ('READ','CREATE','UPDATE')),
 outcome text NOT NULL CHECK (outcome IN ('GRANTED','DENIED','INVALID','CONFLICT')),
 reason text, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_department_management_immutable BEFORE UPDATE OR DELETE ON public.department_management_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_department_management_no_truncate BEFORE TRUNCATE ON public.department_management_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_reject_security_history_mutation();
REVOKE ALL ON public.department_management_history FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
GRANT INSERT ON public.department_management_history TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_department_directory(p_actor uuid) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 BEGIN v_org:=public.epms_user_provisioning_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL; END;
 IF v_org IS NOT NULL THEN
  SELECT coalesce(jsonb_agg(jsonb_build_object('id',d.department_id,'name',d.name,
   'description',d.description,'active',d.is_active,'version',d.version)
   ORDER BY lower(d.name),d.department_id),'[]'::jsonb)::text INTO v_result
  FROM public.departments d WHERE d.organization_id=v_org AND NOT d.is_archived;
 END IF;
 INSERT INTO public.department_management_history(actor_user_id,operation,outcome)
 VALUES(p_actor,'READ',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;

CREATE FUNCTION public.epms_department_save(p_actor uuid,p_target uuid,p_body text) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_data jsonb; v_status text:='DENIED'; v_name text; v_desc text;
 v_reason text; v_active boolean; v_version bigint; v_current bigint; v_id uuid:=p_target;
BEGIN
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 BEGIN v_org:=public.epms_user_provisioning_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL; END;
 IF v_org IS NOT NULL THEN
  v_status:='INVALID';
  BEGIN
   IF p_body IS NOT NULL AND octet_length(p_body)<=16000 THEN
    v_data:=p_body::jsonb;
    IF jsonb_typeof(v_data)='object' AND v_data ?& ARRAY['name','description','active','version','reason']
     AND (SELECT count(*) FROM jsonb_object_keys(v_data))=5
     AND jsonb_typeof(v_data->'name')='string' AND jsonb_typeof(v_data->'description') IN ('string','null')
     AND jsonb_typeof(v_data->'active')='boolean' AND jsonb_typeof(v_data->'reason')='string'
     AND jsonb_typeof(v_data->'version')='number' AND (v_data->>'version') ~ '^[0-9]+$' THEN
     v_name:=btrim(v_data->>'name'); v_desc:=nullif(btrim(v_data->>'description'),'');
     v_reason:=btrim(v_data->>'reason'); v_active:=(v_data->>'active')::boolean;
     v_version:=(v_data->>'version')::bigint;
     IF length(v_name) BETWEEN 1 AND 200 AND coalesce(length(v_desc),0)<=2000
      AND length(v_reason) BETWEEN 1 AND 500 THEN
      IF p_target IS NULL AND v_active AND v_version=0 THEN
       INSERT INTO public.departments(organization_id,name,description,created_by_user_id,updated_by_user_id)
       VALUES(v_org,v_name,v_desc,p_actor,p_actor) RETURNING department_id INTO v_id;
       v_status:='GRANTED';
      ELSIF p_target IS NOT NULL THEN
       SELECT version INTO v_current FROM public.departments WHERE department_id=p_target
        AND organization_id=v_org AND NOT is_archived FOR UPDATE;
       IF NOT FOUND THEN v_status:='DENIED';
       ELSIF v_current<>v_version THEN v_status:='CONFLICT';
       ELSIF NOT v_active AND EXISTS (SELECT 1 FROM public.users WHERE organization_id=v_org
        AND department_id=p_target AND NOT is_archived) THEN v_status:='CONFLICT';
       ELSE
        UPDATE public.departments SET name=v_name,description=v_desc,is_active=v_active,
         updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1
         WHERE department_id=p_target AND organization_id=v_org;
        v_status:='GRANTED';
       END IF;
      END IF;
     END IF;
    END IF;
   END IF;
  EXCEPTION WHEN unique_violation THEN v_status:='CONFLICT';
   WHEN data_exception OR integrity_constraint_violation THEN v_status:='INVALID';
  END;
 END IF;
 INSERT INTO public.department_management_history(actor_user_id,department_id,operation,outcome,reason)
 VALUES(p_actor,v_id,CASE WHEN p_target IS NULL THEN 'CREATE' ELSE 'UPDATE' END,v_status,
  CASE WHEN v_status='GRANTED' THEN v_reason END);
 RETURN v_status;
END $$;
ALTER FUNCTION public.epms_department_directory(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_department_directory(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_department_directory(uuid) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_department_save(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_department_save(uuid,uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_department_save(uuid,uuid,text) TO epms_rbac_runtime;

CREATE TABLE public.employee_personal_information (
 user_id uuid PRIMARY KEY REFERENCES public.users(user_id),
 details jsonb NOT NULL DEFAULT '{}'::jsonb, version bigint NOT NULL DEFAULT 0
);
REVOKE ALL ON public.employee_personal_information FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT,UPDATE ON public.employee_personal_information TO epms_rbac_function_owner;
CREATE TABLE public.employee_personal_access_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), actor_user_id uuid NOT NULL, target_user_id uuid,
 operation text NOT NULL CHECK (operation IN ('READ','EDIT')),
 outcome text NOT NULL CHECK (outcome IN ('GRANTED','DENIED','INVALID','CONFLICT')),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_employee_personal_history_immutable BEFORE UPDATE OR DELETE ON public.employee_personal_access_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_employee_personal_history_no_truncate BEFORE TRUNCATE ON public.employee_personal_access_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_reject_security_history_mutation();
REVOKE ALL ON public.employee_personal_access_history FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
GRANT INSERT ON public.employee_personal_access_history TO epms_rbac_function_owner;
-- Explicit HR delegation is independent of existing system/operational role assignment.
CREATE TABLE public.employee_hr_delegation_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), actor_user_id uuid NOT NULL, target_user_id uuid,
 enabled boolean NOT NULL, outcome text NOT NULL CHECK (outcome IN ('GRANTED','DENIED','INVALID')),
 reason text, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_employee_hr_history_immutable BEFORE UPDATE OR DELETE ON public.employee_hr_delegation_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_employee_hr_history_no_truncate BEFORE TRUNCATE ON public.employee_hr_delegation_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_reject_security_history_mutation();
REVOKE ALL ON public.employee_hr_delegation_history FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.employee_hr_delegation_history TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_employee_personnel_authority(p_actor uuid) RETURNS uuid
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 BEGIN RETURN public.epms_user_provisioning_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 SELECT u.organization_id INTO v_org FROM public.users u
 JOIN public.organizations o ON o.organization_id=u.organization_id AND o.is_active
 JOIN public.account_types a ON a.account_type_id=u.account_type_id AND a.code='HUMAN' AND a.is_active
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived
 AND coalesce((SELECT h.enabled FROM public.employee_hr_delegation_history h
  WHERE h.target_user_id=p_actor AND h.outcome='GRANTED'
  ORDER BY h.occurred_at DESC,h.event_id DESC LIMIT 1),false)
 AND NOT EXISTS (SELECT 1 FROM public.security_user_roles r JOIN public.security_roles s USING(role_id)
  WHERE r.user_id=p_actor AND r.revoked_at IS NULL AND r.valid_from<=clock_timestamp()
  AND (r.valid_until IS NULL OR r.valid_until>clock_timestamp()) AND s.is_active AND s.code='AUDITOR');
 IF v_org IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Personnel access denied'; END IF;
 RETURN v_org;
END $$;
ALTER FUNCTION public.epms_employee_personnel_authority(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_personnel_authority(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;

CREATE FUNCTION public.epms_employee_hr_change(p_actor uuid,p_target uuid,p_enabled boolean,p_reason text)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_status text:='DENIED';
BEGIN
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 BEGIN v_org:=public.epms_user_provisioning_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL; END;
 IF v_org IS NOT NULL AND p_target IS NOT NULL AND p_target<>p_actor THEN
  IF p_enabled IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
   v_status:='INVALID';
  ELSIF EXISTS (SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
   WHERE u.user_id=p_target AND u.organization_id=v_org AND a.code='HUMAN' AND a.is_active
   AND (NOT p_enabled OR (u.is_active AND NOT u.is_archived)))
   AND (NOT p_enabled OR NOT EXISTS (SELECT 1 FROM public.security_user_roles r JOIN public.security_roles s USING(role_id)
    WHERE r.user_id=p_target AND r.revoked_at IS NULL AND r.valid_from<=clock_timestamp()
    AND (r.valid_until IS NULL OR r.valid_until>clock_timestamp()) AND s.is_active AND s.code='AUDITOR')) THEN
   v_status:='GRANTED';
  END IF;
 END IF;
 INSERT INTO public.employee_hr_delegation_history(actor_user_id,target_user_id,enabled,outcome,reason)
 VALUES(p_actor,p_target,coalesce(p_enabled,false),v_status,CASE WHEN v_status='GRANTED' THEN btrim(p_reason) END);
 RETURN v_status;
END $$;
CREATE FUNCTION public.epms_employee_personal_target(p_actor uuid,p_target uuid) RETURNS boolean
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT u.organization_id INTO v_org FROM public.users u JOIN public.organizations o USING(organization_id)
 JOIN public.account_types a USING(account_type_id) WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived
 AND o.is_active AND a.code='HUMAN' AND a.is_active;
 IF v_org IS NULL THEN RETURN false; END IF;
 IF p_actor=p_target THEN RETURN true; END IF;
 BEGIN v_org:=public.epms_employee_personnel_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN RETURN false; END;
 RETURN EXISTS (SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
 WHERE u.user_id=p_target AND u.organization_id=v_org AND a.code='HUMAN' AND a.is_active);
END $$;
ALTER FUNCTION public.epms_employee_personal_target(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_personal_target(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner;
CREATE FUNCTION public.epms_employee_personal_read(p_actor uuid,p_target uuid) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text;
BEGIN
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 IF public.epms_employee_personal_target(p_actor,p_target) THEN
  SELECT jsonb_build_object('version',coalesce(d.version,0),'details',coalesce(d.details,'{}'::jsonb))::text
   INTO v_result FROM public.users u LEFT JOIN public.employee_personal_information d USING(user_id)
   WHERE u.user_id=p_target;
 END IF;
 INSERT INTO public.employee_personal_access_history(actor_user_id,target_user_id,operation,outcome)
 VALUES(p_actor,p_target,'READ',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
CREATE FUNCTION public.epms_employee_personal_edit(p_actor uuid,p_target uuid,p_body text) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_data jsonb; v_details jsonb; v_status text:='DENIED'; v_version bigint; v_current bigint;
 v_key text; v_valid boolean; v_limit integer;
BEGIN
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 IF public.epms_employee_personal_target(p_actor,p_target)
  AND EXISTS (SELECT 1 FROM public.users WHERE user_id=p_target AND NOT is_archived) THEN
  v_status:='INVALID';
  BEGIN
   IF p_body IS NOT NULL AND octet_length(p_body)<=12000 THEN
    v_data:=p_body::jsonb; v_details:=v_data->'details';
    IF jsonb_typeof(v_data)='object' AND (SELECT count(*) FROM jsonb_object_keys(v_data))=2
     AND v_data ?& ARRAY['version','details'] AND jsonb_typeof(v_data->'version')='number'
     AND (v_data->>'version') ~ '^[0-9]+$' AND jsonb_typeof(v_details)='object' THEN
     v_valid:=true;
     FOR v_key IN SELECT jsonb_object_keys(v_details) LOOP
      v_limit:=CASE v_key WHEN 'preferredName' THEN 100 WHEN 'personalPhone' THEN 50
       WHEN 'personalEmail' THEN 320 WHEN 'address' THEN 500 WHEN 'emergencyName' THEN 150
       WHEN 'emergencyRelationship' THEN 100 WHEN 'emergencyPhone' THEN 50
       WHEN 'emergencyAlternatePhone' THEN 50 ELSE 0 END;
      v_valid:=v_valid AND v_limit>0 AND jsonb_typeof(v_details->v_key)='string'
       AND length(v_details->>v_key)<=v_limit;
      IF v_key='personalEmail' AND coalesce(v_details->>v_key,'')<>'' THEN
       v_valid:=v_valid AND (v_details->>v_key) ~ '^[^[:space:]@]+@[^[:space:]@]+$';
      END IF;
     END LOOP;
     IF v_valid THEN
      v_version:=(v_data->>'version')::bigint;
      INSERT INTO public.employee_personal_information(user_id) VALUES(p_target) ON CONFLICT DO NOTHING;
      SELECT version INTO v_current FROM public.employee_personal_information WHERE user_id=p_target FOR UPDATE;
      IF v_version<>v_current THEN v_status:='CONFLICT';
      ELSE UPDATE public.employee_personal_information SET details=v_details,version=version+1 WHERE user_id=p_target;
       v_status:='GRANTED'; END IF;
     END IF;
    END IF;
   END IF;
  EXCEPTION WHEN data_exception OR integrity_constraint_violation THEN v_status:='INVALID'; END;
 END IF;
 INSERT INTO public.employee_personal_access_history(actor_user_id,target_user_id,operation,outcome)
 VALUES(p_actor,p_target,'EDIT',v_status);
 RETURN v_status;
END $$;
ALTER FUNCTION public.epms_employee_hr_change(uuid,uuid,boolean,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_hr_change(uuid,uuid,boolean,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_hr_change(uuid,uuid,boolean,text) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_employee_personal_read(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_personal_read(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_personal_read(uuid,uuid) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_employee_personal_edit(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_personal_edit(uuid,uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_personal_edit(uuid,uuid,text) TO epms_rbac_runtime;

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
   FROM public.departments d WHERE d.organization_id=v_org AND d.is_active AND NOT d.is_archived),'[]'::jsonb),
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

CREATE OR REPLACE FUNCTION public.epms_employee_official_edit(p_actor uuid,p_target uuid,p_body text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_status text:='DENIED'; v_data jsonb; v_version bigint;
 v_current bigint; v_department uuid; v_supervisor uuid; v_start date; v_reason text;
 v_key text; v_valid boolean; v_new_version bigint;
BEGIN
 IF p_actor IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid actor'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 BEGIN v_org:=public.epms_employee_personnel_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL; END;
 IF v_org IS NOT NULL AND p_target IS NOT NULL AND p_target<>p_actor THEN
  SELECT u.version INTO v_current FROM public.users u JOIN public.account_types a
   ON a.account_type_id=u.account_type_id WHERE u.user_id=p_target AND u.organization_id=v_org
   AND NOT u.is_archived AND a.code='HUMAN' AND a.is_active FOR UPDATE OF u;
  IF FOUND THEN
   v_status:='INVALID';
   BEGIN
    IF p_body IS NOT NULL AND octet_length(p_body)<=12000 THEN
     v_data:=p_body::jsonb;
     v_valid:=jsonb_typeof(v_data)='object';
     IF v_valid THEN
      v_valid:=v_data ?& ARRAY['version','firstName','lastName','employeeNumber','departmentId',
       'supervisorUserId','jobTitle','workPhone','workPhoneExtension','employmentStartDate','employmentType','reason']
       AND (SELECT count(*) FROM jsonb_object_keys(v_data))=12
       AND jsonb_typeof(v_data->'version')='number'
       AND (v_data->>'version') ~ '^[0-9]+$';
      FOREACH v_key IN ARRAY ARRAY['firstName','lastName','employeeNumber','departmentId',
       'supervisorUserId','jobTitle','workPhone','workPhoneExtension','employmentStartDate','employmentType','reason'] LOOP
       v_valid:=v_valid AND jsonb_typeof(v_data->v_key) IN ('string','null');
      END LOOP;
     END IF;
     IF v_valid THEN
      v_version:=(v_data->>'version')::bigint;
      v_reason:=btrim(v_data->>'reason');
      v_department:=nullif(v_data->>'departmentId','')::uuid;
      v_supervisor:=nullif(v_data->>'supervisorUserId','')::uuid;
      IF v_data->>'employmentStartDate' IS NOT NULL THEN
       IF (v_data->>'employmentStartDate') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN
        RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid date'; END IF;
       v_start:=(v_data->>'employmentStartDate')::date;
      END IF;
      v_valid:=coalesce(length(btrim(v_data->>'firstName')) BETWEEN 1 AND 100,false)
       AND coalesce(length(btrim(v_data->>'lastName')) BETWEEN 1 AND 100,false)
       AND coalesce(length(v_reason) BETWEEN 1 AND 500,false)
       AND coalesce(length(v_data->>'employeeNumber'),0)<=50
       AND coalesce(length(v_data->>'jobTitle'),0)<=150
       AND coalesce(length(v_data->>'workPhone'),0)<=50
       AND coalesce(length(v_data->>'workPhoneExtension'),0)<=20
       AND coalesce(length(v_data->>'employmentType'),0)<=50;
      IF v_valid THEN
       IF v_version<>v_current THEN v_status:='CONFLICT';
       ELSIF (v_department IS NULL OR EXISTS (SELECT 1 FROM public.departments d
          WHERE d.department_id=v_department AND d.organization_id=v_org AND d.is_active AND NOT d.is_archived))
        AND (v_supervisor IS NULL OR EXISTS (SELECT 1 FROM public.users s JOIN public.account_types a
          ON a.account_type_id=s.account_type_id WHERE s.user_id=v_supervisor AND s.organization_id=v_org
          AND s.is_active AND NOT s.is_archived AND a.code='HUMAN' AND a.is_active))
        AND NOT EXISTS (WITH RECURSIVE chain(user_id) AS (
          SELECT v_supervisor WHERE v_supervisor IS NOT NULL UNION
          SELECT s.supervisor_user_id FROM chain c JOIN public.users s ON s.user_id=c.user_id
          WHERE s.organization_id=v_org AND s.supervisor_user_id IS NOT NULL)
          SELECT 1 FROM chain WHERE user_id=p_target) THEN
        UPDATE public.users SET first_name=btrim(v_data->>'firstName'),last_name=btrim(v_data->>'lastName'),
         employee_number=nullif(btrim(v_data->>'employeeNumber'),''),department_id=v_department,
         supervisor_user_id=v_supervisor,job_title=nullif(btrim(v_data->>'jobTitle'),''),
         work_phone=nullif(btrim(v_data->>'workPhone'),''),
         work_phone_extension=nullif(btrim(v_data->>'workPhoneExtension'),''),employment_start_date=v_start,
         employment_type=nullif(btrim(v_data->>'employmentType'),''),
         updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1
         WHERE user_id=p_target AND organization_id=v_org AND version=v_current
         RETURNING version INTO v_new_version;
        IF FOUND THEN v_status:='GRANTED'; ELSE v_status:='CONFLICT'; END IF;
       END IF;
      END IF;
     END IF;
    END IF;
   EXCEPTION WHEN unique_violation THEN v_status:='CONFLICT';
    WHEN data_exception OR integrity_constraint_violation THEN v_status:='INVALID';
   END;
  END IF;
 END IF;
 INSERT INTO public.employee_official_change_history(actor_user_id,target_user_id,operation,outcome,
  previous_version,resulting_version,reason)
 VALUES(p_actor,p_target,'EDIT',v_status,CASE WHEN v_status='GRANTED' THEN v_current END,
  CASE WHEN v_status='GRANTED' THEN v_new_version END,CASE WHEN v_status='GRANTED' THEN v_reason END);
 RETURN v_status;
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
    u.employment_start_date,u.employment_type,
    coalesce((SELECT h.enabled FROM public.employee_hr_delegation_history h
      WHERE h.target_user_id=u.user_id AND h.outcome='GRANTED'
      ORDER BY h.occurred_at DESC,h.event_id DESC LIMIT 1),false) AS hr_enabled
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
    'employmentStartDate',p.employment_start_date,'employmentType',p.employment_type,'hrEnabled',p.hr_enabled)
    ORDER BY lower(p.last_name),lower(p.first_name),p.user_id) FROM page p),'[]'::jsonb))::text
   INTO v_result;
 END IF;
 INSERT INTO public.employee_directory_access(actor_user_id,operation,outcome)
 VALUES(p_actor,'DIRECTORY',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
CREATE FUNCTION public.epms_employee_can_provision(p_actor uuid) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM public.epms_user_provisioning_authority(p_actor);
 RETURN 'true';
EXCEPTION WHEN insufficient_privilege THEN RETURN 'false';
END $$;
ALTER FUNCTION public.epms_employee_can_provision(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_can_provision(uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_can_provision(uuid) TO epms_rbac_runtime;
