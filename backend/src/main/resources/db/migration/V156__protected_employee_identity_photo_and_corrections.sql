-- Protected one-to-one identity extension, bounded photo storage, and append-only correction requests.
CREATE TABLE public.employee_identity_information (
 user_id uuid PRIMARY KEY REFERENCES public.users(user_id),
 middle_name varchar(100), date_of_birth date, photo bytea,
 version bigint NOT NULL DEFAULT 0,
 CHECK (photo IS NULL OR octet_length(photo) BETWEEN 4 AND 1048576)
);
CREATE TABLE public.employee_identity_access_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), actor_user_id uuid NOT NULL, target_user_id uuid,
 operation text NOT NULL CHECK (operation IN ('READ','IDENTITY_EDIT','PHOTO_CHECK','PHOTO_EDIT',
  'CORRECTION_READ','CORRECTION_SUBMIT','CORRECTION_REVIEW')),
 outcome text NOT NULL CHECK (outcome IN ('GRANTED','DENIED','INVALID','CONFLICT',
  'PHOTO_REJECTED','SCAN_UNAVAILABLE')),
 reason text, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE public.employee_correction_requests (
 request_id uuid PRIMARY KEY DEFAULT uuidv7(), user_id uuid NOT NULL REFERENCES public.users(user_id),
 field_name text NOT NULL CHECK (field_name IN ('firstName','middleName','lastName','dateOfBirth',
  'employeeNumber','email','jobTitle','department','supervisor','workPhone','employmentStartDate','employmentType')),
 requested_value varchar(500) NOT NULL, reason varchar(500) NOT NULL,
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE public.employee_correction_reviews (
 request_id uuid PRIMARY KEY REFERENCES public.employee_correction_requests(request_id),
 reviewer_user_id uuid NOT NULL REFERENCES public.users(user_id),
 decision text NOT NULL CHECK (decision IN ('RESOLVED','DECLINED')),
 reason varchar(500) NOT NULL, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER trg_employee_identity_access_history_immutable BEFORE UPDATE OR DELETE ON public.employee_identity_access_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_employee_identity_access_history_no_truncate BEFORE TRUNCATE ON public.employee_identity_access_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_employee_correction_requests_immutable BEFORE UPDATE OR DELETE ON public.employee_correction_requests
 FOR EACH ROW EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_employee_correction_requests_no_truncate BEFORE TRUNCATE ON public.employee_correction_requests
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_employee_correction_reviews_immutable BEFORE UPDATE OR DELETE ON public.employee_correction_reviews
 FOR EACH ROW EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_employee_correction_reviews_no_truncate BEFORE TRUNCATE ON public.employee_correction_reviews
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_reject_security_history_mutation();
REVOKE ALL ON public.employee_identity_information FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,
 epms_attachment_scanner;
GRANT SELECT,INSERT,UPDATE ON public.employee_identity_information TO epms_rbac_function_owner;
REVOKE ALL ON public.employee_identity_access_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,
 epms_attachment_scanner;
GRANT INSERT ON public.employee_identity_access_history TO epms_rbac_function_owner;
REVOKE ALL ON public.employee_correction_requests FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,
 epms_attachment_scanner;
GRANT SELECT,INSERT ON public.employee_correction_requests TO epms_rbac_function_owner;
REVOKE ALL ON public.employee_correction_reviews FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,
 epms_attachment_scanner;
GRANT SELECT,INSERT ON public.employee_correction_reviews TO epms_rbac_function_owner;

-- Existing personal-target authorization verifies the authenticated actor, current HR grant,
-- organization, and active human account. Its advisory lock serializes personnel writes.
CREATE FUNCTION public.epms_employee_identity_target(p_actor uuid,p_target uuid,p_management boolean)
 RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 RETURN coalesce(public.epms_employee_personal_target(p_actor,p_target),false)
  AND (NOT p_management OR p_actor<>p_target)
  AND EXISTS (SELECT 1 FROM public.users WHERE user_id=p_target AND NOT is_archived);
END $$;
ALTER FUNCTION public.epms_employee_identity_target(uuid,uuid,boolean) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_identity_target(uuid,uuid,boolean)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE FUNCTION public.epms_employee_identity_read(p_actor uuid,p_target uuid) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text;
BEGIN
 IF public.epms_employee_identity_target(p_actor,p_target,false) THEN
  SELECT jsonb_build_object('version',coalesce(d.version,0),'middleName',d.middle_name,
   'dateOfBirth',d.date_of_birth,'photo',replace(encode(d.photo,'base64'),chr(10),''))::text
  INTO v_result FROM public.users u LEFT JOIN public.employee_identity_information d USING(user_id)
  WHERE u.user_id=p_target;
 END IF;
 INSERT INTO public.employee_identity_access_history(actor_user_id,target_user_id,operation,outcome)
 VALUES(p_actor,p_target,'READ',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;

CREATE FUNCTION public.epms_employee_identity_edit(p_actor uuid,p_target uuid,p_body text) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_status text:='DENIED'; v_data jsonb; v_reason text; v_middle text; v_birth date;
 v_version bigint; v_current bigint;
BEGIN
 IF public.epms_employee_identity_target(p_actor,p_target,true) THEN
  v_status:='INVALID';
  BEGIN
   IF p_body IS NOT NULL AND octet_length(p_body)<=4000 THEN
    v_data:=p_body::jsonb;
    IF jsonb_typeof(v_data)='object' AND v_data ?& ARRAY['version','middleName','dateOfBirth','reason']
     AND (SELECT count(*) FROM jsonb_object_keys(v_data))=4
     AND jsonb_typeof(v_data->'version')='number' AND (v_data->>'version') ~ '^[0-9]+$'
     AND jsonb_typeof(v_data->'middleName') IN ('string','null')
     AND jsonb_typeof(v_data->'dateOfBirth') IN ('string','null')
     AND jsonb_typeof(v_data->'reason')='string' THEN
     v_middle:=nullif(btrim(v_data->>'middleName'),''); v_reason:=btrim(v_data->>'reason');
     IF coalesce(length(v_middle),0)<=100 AND length(v_reason) BETWEEN 1 AND 500
      AND (v_data->>'dateOfBirth' IS NULL OR (v_data->>'dateOfBirth') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$') THEN
      v_birth:=(v_data->>'dateOfBirth')::date;
      IF v_birth IS NULL OR v_birth<=current_date THEN
       v_version:=(v_data->>'version')::bigint;
       INSERT INTO public.employee_identity_information(user_id) VALUES(p_target) ON CONFLICT DO NOTHING;
       SELECT version INTO v_current FROM public.employee_identity_information WHERE user_id=p_target FOR UPDATE;
       IF v_current<>v_version THEN v_status:='CONFLICT';
       ELSE
        UPDATE public.employee_identity_information SET middle_name=v_middle,date_of_birth=v_birth,
         version=version+1 WHERE user_id=p_target;
        v_status:='GRANTED';
       END IF;
      END IF;
     END IF;
    END IF;
   END IF;
  EXCEPTION WHEN data_exception OR integrity_constraint_violation THEN v_status:='INVALID'; END;
 END IF;
 INSERT INTO public.employee_identity_access_history(actor_user_id,target_user_id,operation,outcome,reason)
 VALUES(p_actor,p_target,'IDENTITY_EDIT',v_status,CASE WHEN v_status='GRANTED' THEN v_reason END);
 RETURN v_status;
END $$;

-- The application checks authorization before scanning, validates JPEG/PNG contents,
-- scans the raw bytes via authenticated TLS ClamAV and stores only a bounded re-encoded JPEG.
CREATE FUNCTION public.epms_employee_photo_check(p_actor uuid,p_target uuid) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_status text:='DENIED';
BEGIN
 IF public.epms_employee_identity_target(p_actor,p_target,false) THEN v_status:='GRANTED'; END IF;
 INSERT INTO public.employee_identity_access_history(actor_user_id,target_user_id,operation,outcome)
 VALUES(p_actor,p_target,'PHOTO_CHECK',v_status);
 RETURN v_status;
END $$;
CREATE FUNCTION public.epms_employee_photo_save(p_actor uuid,p_target uuid,p_version bigint,p_photo bytea,
 p_remove boolean,p_failure text) RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_status text:='DENIED'; v_current bigint;
BEGIN
 IF public.epms_employee_identity_target(p_actor,p_target,false) THEN
  v_status:='INVALID';
  IF p_failure IN ('INVALID','PHOTO_REJECTED','SCAN_UNAVAILABLE') AND p_photo IS NULL AND NOT p_remove THEN
   v_status:=p_failure;
  ELSIF p_failure IS NULL AND p_version>=0 AND p_remove IS NOT NULL AND
   ((p_remove AND p_photo IS NULL) OR (NOT p_remove AND octet_length(p_photo) BETWEEN 4 AND 1048576
    AND substring(p_photo FROM 1 FOR 2)=decode('ffd8','hex')
    AND substring(p_photo FROM octet_length(p_photo)-1 FOR 2)=decode('ffd9','hex'))) THEN
   INSERT INTO public.employee_identity_information(user_id) VALUES(p_target) ON CONFLICT DO NOTHING;
   SELECT version INTO v_current FROM public.employee_identity_information WHERE user_id=p_target FOR UPDATE;
   IF v_current<>p_version THEN v_status:='CONFLICT';
   ELSE
    UPDATE public.employee_identity_information SET photo=p_photo,version=version+1 WHERE user_id=p_target;
    v_status:='GRANTED';
   END IF;
  END IF;
 END IF;
 INSERT INTO public.employee_identity_access_history(actor_user_id,target_user_id,operation,outcome)
 VALUES(p_actor,p_target,'PHOTO_EDIT',v_status);
 RETURN v_status;
END $$;

CREATE FUNCTION public.epms_employee_corrections(p_actor uuid,p_target uuid,p_offset integer) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text;
BEGIN
 IF p_offset IS NULL OR p_offset<0 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid offset'; END IF;
 IF public.epms_employee_identity_target(p_actor,p_target,false) THEN
  WITH requests AS MATERIALIZED (
   SELECT q.request_id,q.field_name,q.requested_value,q.reason,q.occurred_at,
    coalesce(r.decision,'PENDING') AS decision,r.reason AS review_reason,r.occurred_at AS reviewed_at
   FROM public.employee_correction_requests q LEFT JOIN public.employee_correction_reviews r USING(request_id)
   WHERE q.user_id=p_target
  ), page AS (SELECT * FROM requests ORDER BY occurred_at DESC,request_id DESC LIMIT 25 OFFSET p_offset)
  SELECT jsonb_build_object('total',(SELECT count(*) FROM requests),'requests',coalesce((
   SELECT jsonb_agg(jsonb_build_object('requestId',request_id,'field',field_name,'requestedValue',requested_value,
    'reason',reason,'createdAt',occurred_at,'status',decision,'reviewReason',review_reason,'reviewedAt',reviewed_at)
    ORDER BY occurred_at DESC,request_id DESC) FROM page),'[]'::jsonb))::text INTO v_result;
 END IF;
 INSERT INTO public.employee_identity_access_history(actor_user_id,target_user_id,operation,outcome)
 VALUES(p_actor,p_target,'CORRECTION_READ',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
CREATE FUNCTION public.epms_employee_correction_submit(p_actor uuid,p_target uuid,p_body text) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_status text:='DENIED'; v_data jsonb; v_field text; v_value text; v_reason text;
BEGIN
 IF public.epms_employee_identity_target(p_actor,p_target,false) AND p_actor=p_target THEN
  v_status:='INVALID';
  BEGIN
   IF p_body IS NOT NULL AND octet_length(p_body)<=6000 THEN
    v_data:=p_body::jsonb;
    IF jsonb_typeof(v_data)='object' AND v_data ?& ARRAY['field','requestedValue','reason']
     AND (SELECT count(*) FROM jsonb_object_keys(v_data))=3
     AND jsonb_typeof(v_data->'field')='string' AND jsonb_typeof(v_data->'requestedValue')='string'
     AND jsonb_typeof(v_data->'reason')='string' THEN
     v_field:=v_data->>'field'; v_value:=btrim(v_data->>'requestedValue'); v_reason:=btrim(v_data->>'reason');
     IF v_field IN ('firstName','middleName','lastName','dateOfBirth','employeeNumber','email','jobTitle',
      'department','supervisor','workPhone','employmentStartDate','employmentType')
      AND length(v_value) BETWEEN 1 AND 500 AND length(v_reason) BETWEEN 1 AND 500 THEN
      INSERT INTO public.employee_correction_requests(user_id,field_name,requested_value,reason)
       VALUES(p_target,v_field,v_value,v_reason);
      v_status:='GRANTED';
     END IF;
    END IF;
   END IF;
  EXCEPTION WHEN data_exception OR integrity_constraint_violation THEN v_status:='INVALID'; END;
 END IF;
 INSERT INTO public.employee_identity_access_history(actor_user_id,target_user_id,operation,outcome)
 VALUES(p_actor,p_target,'CORRECTION_SUBMIT',v_status);
 RETURN v_status;
END $$;
CREATE FUNCTION public.epms_employee_correction_review(p_actor uuid,p_target uuid,p_request uuid,p_body text)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_status text:='DENIED'; v_data jsonb; v_decision text; v_reason text;
BEGIN
 IF public.epms_employee_identity_target(p_actor,p_target,true)
  AND EXISTS (SELECT 1 FROM public.employee_correction_requests WHERE request_id=p_request AND user_id=p_target) THEN
  v_status:='INVALID';
  BEGIN
   IF p_body IS NOT NULL AND octet_length(p_body)<=4000 THEN
    v_data:=p_body::jsonb;
    IF jsonb_typeof(v_data)='object' AND v_data ?& ARRAY['decision','reason']
     AND (SELECT count(*) FROM jsonb_object_keys(v_data))=2
     AND jsonb_typeof(v_data->'decision')='string' AND jsonb_typeof(v_data->'reason')='string' THEN
     v_decision:=v_data->>'decision'; v_reason:=btrim(v_data->>'reason');
     IF v_decision IN ('RESOLVED','DECLINED') AND length(v_reason) BETWEEN 1 AND 500 THEN
      INSERT INTO public.employee_correction_reviews(request_id,reviewer_user_id,decision,reason)
       VALUES(p_request,p_actor,v_decision,v_reason) ON CONFLICT DO NOTHING;
      v_status:=CASE WHEN FOUND THEN 'GRANTED' ELSE 'CONFLICT' END;
     END IF;
    END IF;
   END IF;
  EXCEPTION WHEN data_exception OR integrity_constraint_violation THEN v_status:='INVALID'; END;
 END IF;
 INSERT INTO public.employee_identity_access_history(actor_user_id,target_user_id,operation,outcome)
 VALUES(p_actor,p_target,'CORRECTION_REVIEW',v_status);
 RETURN v_status;
END $$;
ALTER FUNCTION public.epms_employee_identity_read(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_identity_read(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_identity_read(uuid,uuid) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_employee_identity_edit(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_identity_edit(uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_identity_edit(uuid,uuid,text) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_employee_photo_check(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_photo_check(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_photo_check(uuid,uuid) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_employee_photo_save(uuid,uuid,bigint,bytea,boolean,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_photo_save(uuid,uuid,bigint,bytea,boolean,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_photo_save(uuid,uuid,bigint,bytea,boolean,text) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_employee_corrections(uuid,uuid,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_corrections(uuid,uuid,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_corrections(uuid,uuid,integer) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_employee_correction_submit(uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_correction_submit(uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_correction_submit(uuid,uuid,text) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_employee_correction_review(uuid,uuid,uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_correction_review(uuid,uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_correction_review(uuid,uuid,uuid,text) TO epms_rbac_runtime;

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
  'hrEnabled',coalesce((SELECT h.enabled FROM public.employee_hr_delegation_history h
   WHERE h.target_user_id=u.user_id AND h.outcome='GRANTED'
   ORDER BY h.occurred_at DESC,h.event_id DESC LIMIT 1),false))::text INTO v_result
 FROM public.users u JOIN public.account_types a ON a.account_type_id=u.account_type_id
 JOIN public.organizations o ON o.organization_id=u.organization_id AND o.is_active
 LEFT JOIN public.departments d ON d.department_id=u.department_id AND d.organization_id=u.organization_id
 LEFT JOIN public.users s ON s.user_id=u.supervisor_user_id AND s.organization_id=u.organization_id
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' AND a.is_active;
 INSERT INTO public.employee_directory_access(actor_user_id,operation,outcome)
 VALUES(p_actor,'SELF',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
