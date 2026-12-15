-- Official employee fields and protected administrative edits. No new HR or lifecycle authority.
ALTER TABLE public.users ADD COLUMN job_title varchar(150),
 ADD COLUMN work_phone varchar(50), ADD COLUMN work_phone_extension varchar(20),
 ADD COLUMN employment_start_date date, ADD COLUMN employment_type varchar(50);
GRANT UPDATE (first_name,last_name,employee_number,department_id,supervisor_user_id,
 job_title,work_phone,work_phone_extension,employment_start_date,employment_type,
 updated_by_user_id,updated_at,version) ON public.users TO epms_rbac_function_owner;
GRANT SELECT (is_active,is_archived) ON public.departments TO epms_rbac_function_owner;

CREATE TABLE public.employee_official_change_history (
 change_id uuid PRIMARY KEY DEFAULT uuidv7(), actor_user_id uuid NOT NULL,
 target_user_id uuid, operation text NOT NULL CHECK (operation IN ('OPTIONS','EDIT')),
 outcome text NOT NULL CHECK (outcome IN ('GRANTED','DENIED','INVALID','CONFLICT')),
 previous_version bigint, resulting_version bigint, reason text,
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_employee_official_change_immutable BEFORE UPDATE OR DELETE
 ON public.employee_official_change_history FOR EACH ROW EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_employee_official_change_no_truncate BEFORE TRUNCATE
 ON public.employee_official_change_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_reject_security_history_mutation();
REVOKE ALL ON public.employee_official_change_history
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT INSERT ON public.employee_official_change_history TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_employee_official_options(p_actor uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 IF p_actor IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid actor'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 BEGIN v_org:=public.epms_user_provisioning_authority(p_actor);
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
ALTER FUNCTION public.epms_employee_official_options(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_official_options(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_official_options(uuid) TO epms_rbac_runtime;

CREATE FUNCTION public.epms_employee_official_edit(p_actor uuid,p_target uuid,p_body text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_status text:='DENIED'; v_data jsonb; v_version bigint;
 v_current bigint; v_department uuid; v_supervisor uuid; v_start date; v_reason text;
 v_key text; v_valid boolean; v_new_version bigint;
BEGIN
 IF p_actor IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid actor'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 BEGIN v_org:=public.epms_user_provisioning_authority(p_actor);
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
ALTER FUNCTION public.epms_employee_official_edit(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_official_edit(uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_official_edit(uuid,uuid,text) TO epms_rbac_runtime;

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
  v_org:=public.epms_user_provisioning_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL;
 END;
 IF v_org IS NOT NULL THEN
  WITH employees AS MATERIALIZED (
   SELECT u.user_id,u.first_name,u.last_name,u.employee_number,u.email,u.department_id,
    d.name AS department_name,u.supervisor_user_id,
    CASE WHEN s.user_id IS NOT NULL THEN concat_ws(' ',s.first_name,s.last_name) END AS supervisor_name,
    u.is_active,u.is_archived,u.version,u.job_title,u.work_phone,u.work_phone_extension,
    u.employment_start_date,u.employment_type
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
    'employmentStartDate',p.employment_start_date,'employmentType',p.employment_type)
    ORDER BY lower(p.last_name),lower(p.first_name),p.user_id) FROM page p),'[]'::jsonb))::text
   INTO v_result;
 END IF;
 INSERT INTO public.employee_directory_access(actor_user_id,operation,outcome)
 VALUES(p_actor,'DIRECTORY',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
ALTER FUNCTION public.epms_employee_directory(uuid,text,integer,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_directory(uuid,text,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_directory(uuid,text,integer,integer) TO epms_rbac_runtime;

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
  'employmentStartDate',u.employment_start_date,'employmentType',u.employment_type)::text INTO v_result
 FROM public.users u JOIN public.account_types a ON a.account_type_id=u.account_type_id
 JOIN public.organizations o ON o.organization_id=u.organization_id AND o.is_active
 LEFT JOIN public.departments d ON d.department_id=u.department_id AND d.organization_id=u.organization_id
 LEFT JOIN public.users s ON s.user_id=u.supervisor_user_id AND s.organization_id=u.organization_id
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' AND a.is_active;
 INSERT INTO public.employee_directory_access(actor_user_id,operation,outcome)
 VALUES(p_actor,'SELF',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
ALTER FUNCTION public.epms_employee_self(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_self(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_self(uuid) TO epms_rbac_runtime;
