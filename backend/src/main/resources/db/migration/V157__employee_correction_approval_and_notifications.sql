-- Apply approved personnel corrections atomically; keep original records and receipts immutable.
CREATE TABLE public.employee_correction_snapshots (
 request_id uuid PRIMARY KEY REFERENCES public.employee_correction_requests(request_id),
 current_value text, display_value text
);
CREATE TABLE public.employee_correction_acknowledgments (
 request_id uuid PRIMARY KEY REFERENCES public.employee_correction_reviews(request_id),
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
ALTER TABLE public.employee_correction_reviews DROP CONSTRAINT employee_correction_reviews_decision_check;
ALTER TABLE public.employee_correction_reviews ADD CHECK (decision IN ('RESOLVED','APPROVED','DECLINED'));
ALTER TABLE public.employee_identity_access_history DROP CONSTRAINT employee_identity_access_history_operation_check;
ALTER TABLE public.employee_identity_access_history ADD CHECK (operation IN ('READ','IDENTITY_EDIT','PHOTO_CHECK',
 'PHOTO_EDIT','CORRECTION_READ','CORRECTION_SUBMIT','CORRECTION_REVIEW','CORRECTION_ACK'));
CREATE TRIGGER trg_employee_correction_snapshots_immutable BEFORE UPDATE OR DELETE ON public.employee_correction_snapshots
 FOR EACH ROW EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_employee_correction_snapshots_no_truncate BEFORE TRUNCATE ON public.employee_correction_snapshots
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_reject_security_history_mutation();
REVOKE ALL ON public.employee_correction_snapshots FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.employee_correction_snapshots TO epms_rbac_function_owner;
CREATE TRIGGER trg_employee_correction_acknowledgments_immutable BEFORE UPDATE OR DELETE ON public.employee_correction_acknowledgments
 FOR EACH ROW EXECUTE FUNCTION public.epms_reject_security_history_mutation();
CREATE TRIGGER trg_employee_correction_acknowledgments_no_truncate BEFORE TRUNCATE ON public.employee_correction_acknowledgments
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_reject_security_history_mutation();
REVOKE ALL ON public.employee_correction_acknowledgments FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.employee_correction_acknowledgments TO epms_rbac_function_owner;

-- Internal helper: caller must already have personnel/own-record authority and hold the personnel lock.
CREATE FUNCTION public.epms_employee_correction_value(p_target uuid,p_field text,p_display boolean) RETURNS text
 LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT CASE p_field
  WHEN 'firstName' THEN u.first_name WHEN 'lastName' THEN u.last_name
  WHEN 'middleName' THEN i.middle_name WHEN 'dateOfBirth' THEN i.date_of_birth::text
  WHEN 'employeeNumber' THEN u.employee_number WHEN 'email' THEN u.email
  WHEN 'jobTitle' THEN u.job_title WHEN 'workPhone' THEN u.work_phone
  WHEN 'department' THEN CASE WHEN p_display THEN d.name ELSE u.department_id::text END
  WHEN 'supervisor' THEN CASE WHEN p_display THEN concat_ws(' ',s.first_name,s.last_name)
                            ELSE u.supervisor_user_id::text END
  WHEN 'employmentStartDate' THEN u.employment_start_date::text
  WHEN 'employmentType' THEN u.employment_type END
 FROM public.users u LEFT JOIN public.employee_identity_information i USING(user_id)
 LEFT JOIN public.departments d ON d.department_id=u.department_id
 LEFT JOIN public.users s ON s.user_id=u.supervisor_user_id WHERE u.user_id=p_target
$$;
ALTER FUNCTION public.epms_employee_correction_value(uuid,text,boolean) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_correction_value(uuid,text,boolean)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE OR REPLACE FUNCTION public.epms_employee_correction_submit(p_actor uuid,p_target uuid,p_body text) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_status text:='DENIED'; v_data jsonb; v_field text; v_value text; v_reason text; v_request uuid;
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
       VALUES(p_target,v_field,v_value,v_reason) RETURNING request_id INTO v_request;
      INSERT INTO public.employee_correction_snapshots(request_id,current_value,display_value)
       VALUES(v_request,public.epms_employee_correction_value(p_target,v_field,false),
        public.epms_employee_correction_value(p_target,v_field,true));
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

-- Apply only through the same protected official/identity commands, never a parallel direct update.
CREATE FUNCTION public.epms_employee_correction_apply(p_actor uuid,p_target uuid,p_field text,p_value text,p_reason text)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_body jsonb; v_key text:=p_field; v_value text:=p_value; v_candidates uuid[]; v_org uuid;
BEGIN
 IF NOT public.epms_employee_identity_target(p_actor,p_target,true) THEN RETURN 'DENIED'; END IF;
 IF p_field='email' THEN RETURN 'VERIFICATION_REQUIRED'; END IF;
 IF p_field IN ('middleName','dateOfBirth') THEN
  SELECT jsonb_build_object('version',coalesce(i.version,0),'middleName',i.middle_name,
   'dateOfBirth',i.date_of_birth,'reason',p_reason) INTO v_body FROM public.users u
   LEFT JOIN public.employee_identity_information i USING(user_id) WHERE u.user_id=p_target;
  RETURN public.epms_employee_identity_edit(p_actor,p_target,
   jsonb_set(v_body,ARRAY[p_field],to_jsonb(p_value))::text);
 END IF;
 SELECT u.organization_id,jsonb_build_object('version',u.version,'firstName',u.first_name,'lastName',u.last_name,
  'employeeNumber',u.employee_number,'departmentId',u.department_id,'supervisorUserId',u.supervisor_user_id,
  'jobTitle',u.job_title,'workPhone',u.work_phone,'workPhoneExtension',u.work_phone_extension,
  'employmentStartDate',u.employment_start_date,'employmentType',u.employment_type,'reason',p_reason)
 INTO v_org,v_body FROM public.users u WHERE u.user_id=p_target FOR UPDATE;
 IF p_field='department' THEN
  SELECT array_agg(d.department_id) INTO v_candidates FROM public.departments d WHERE d.organization_id=v_org
   AND d.is_active AND NOT d.is_archived AND lower(d.name)=lower(p_value);
  IF coalesce(cardinality(v_candidates),0)<>1 THEN RETURN 'INVALID'; END IF;
  v_key:='departmentId'; v_value:=v_candidates[1]::text;
 ELSIF p_field='supervisor' THEN
  SELECT array_agg(u.user_id) INTO v_candidates FROM public.users u JOIN public.account_types a USING(account_type_id)
   WHERE u.organization_id=v_org AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' AND a.is_active
   AND (lower(concat_ws(' ',u.first_name,u.last_name))=lower(p_value) OR lower(u.email)=lower(p_value));
  IF coalesce(cardinality(v_candidates),0)<>1 THEN RETURN 'INVALID'; END IF;
  v_key:='supervisorUserId'; v_value:=v_candidates[1]::text;
 ELSIF p_field NOT IN ('firstName','lastName','employeeNumber','jobTitle','workPhone',
                       'employmentStartDate','employmentType') THEN RETURN 'INVALID';
 END IF;
 RETURN public.epms_employee_official_edit(p_actor,p_target,jsonb_set(v_body,ARRAY[v_key],to_jsonb(v_value))::text);
END $$;
ALTER FUNCTION public.epms_employee_correction_apply(uuid,uuid,text,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_correction_apply(uuid,uuid,text,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;

CREATE OR REPLACE FUNCTION public.epms_employee_correction_review(p_actor uuid,p_target uuid,p_request uuid,p_body text)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_status text:='DENIED'; v_data jsonb; v_decision text; v_reason text;
 v_field text; v_value text; v_original text; v_has_snapshot boolean;
BEGIN
 IF public.epms_employee_identity_target(p_actor,p_target,true) THEN
  SELECT q.field_name,q.requested_value,s.current_value,s.request_id IS NOT NULL
   INTO v_field,v_value,v_original,v_has_snapshot FROM public.employee_correction_requests q
   LEFT JOIN public.employee_correction_snapshots s USING(request_id)
   WHERE q.request_id=p_request AND q.user_id=p_target ;
  IF FOUND THEN
   v_status:='INVALID';
   BEGIN
    IF p_body IS NOT NULL AND octet_length(p_body)<=4000 THEN
     v_data:=p_body::jsonb;
     IF jsonb_typeof(v_data)='object' AND v_data ?& ARRAY['decision','reason']
      AND (SELECT count(*) FROM jsonb_object_keys(v_data))=2
      AND jsonb_typeof(v_data->'decision')='string' AND jsonb_typeof(v_data->'reason')='string' THEN
      v_decision:=v_data->>'decision'; v_reason:=btrim(v_data->>'reason');
      IF v_decision IN ('APPROVED','DECLINED') AND length(v_reason) BETWEEN 1 AND 500 THEN
       IF EXISTS (SELECT 1 FROM public.employee_correction_reviews WHERE request_id=p_request) THEN
        v_status:='CONFLICT';
       ELSIF v_decision='DECLINED' THEN v_status:='GRANTED';
       ELSIF NOT v_has_snapshot OR public.epms_employee_correction_value(p_target,v_field,false)
          IS DISTINCT FROM v_original THEN v_status:='CONFLICT';
       ELSE v_status:=public.epms_employee_correction_apply(p_actor,p_target,v_field,v_value,v_reason);
       END IF;
       IF v_status='GRANTED' THEN
        INSERT INTO public.employee_correction_reviews(request_id,reviewer_user_id,decision,reason)
         VALUES(p_request,p_actor,v_decision,v_reason);
       END IF;
      END IF;
     END IF;
    END IF;
   EXCEPTION WHEN unique_violation THEN v_status:='CONFLICT';
    WHEN data_exception OR integrity_constraint_violation THEN v_status:='INVALID';
   END;
  END IF;
 END IF;
 INSERT INTO public.employee_identity_access_history(actor_user_id,target_user_id,operation,outcome)
 VALUES(p_actor,p_target,'CORRECTION_REVIEW',CASE WHEN v_status='VERIFICATION_REQUIRED' THEN 'INVALID' ELSE v_status END);
 RETURN v_status;
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_corrections(p_actor uuid,p_target uuid,p_offset integer) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text;
BEGIN
 IF p_offset IS NULL OR p_offset<0 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid offset'; END IF;
 IF public.epms_employee_identity_target(p_actor,p_target,false) THEN
  WITH requests AS MATERIALIZED (
   SELECT q.request_id,q.field_name,q.requested_value,q.reason,q.occurred_at,
    coalesce(r.decision,'PENDING') AS decision,r.reason AS review_reason,r.occurred_at AS reviewed_at,s.display_value AS original_value,
    s.request_id IS NOT NULL AS has_snapshot,
    public.epms_employee_correction_value(q.user_id,q.field_name,true) AS current_value
   FROM public.employee_correction_requests q LEFT JOIN public.employee_correction_reviews r USING(request_id)
   LEFT JOIN public.employee_correction_snapshots s USING(request_id)
   LEFT JOIN public.employee_correction_acknowledgments a USING(request_id)
   WHERE q.user_id=p_target AND (p_actor<>p_target OR a.request_id IS NULL)
  ), page AS (SELECT * FROM requests ORDER BY occurred_at DESC,request_id DESC LIMIT 25 OFFSET p_offset)
  SELECT jsonb_build_object('total',(SELECT count(*) FROM requests),'requests',coalesce((
   SELECT jsonb_agg(jsonb_build_object('requestId',request_id,'field',field_name,'requestedValue',requested_value,
    'originalValue',original_value,'currentValue',current_value,'hasSnapshot',has_snapshot,
    'reason',reason,'createdAt',occurred_at,'status',decision,'reviewReason',review_reason,'reviewedAt',reviewed_at)
    ORDER BY occurred_at DESC,request_id DESC) FROM page),'[]'::jsonb))::text INTO v_result;
 END IF;
 INSERT INTO public.employee_identity_access_history(actor_user_id,target_user_id,operation,outcome)
 VALUES(p_actor,p_target,'CORRECTION_READ',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;

CREATE FUNCTION public.epms_employee_correction_ack(p_actor uuid,p_request uuid) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_status text:='DENIED';
BEGIN
 IF public.epms_employee_identity_target(p_actor,p_actor,false) AND EXISTS (
  SELECT 1 FROM public.employee_correction_requests q JOIN public.employee_correction_reviews r USING(request_id)
  WHERE q.request_id=p_request AND q.user_id=p_actor) THEN
  INSERT INTO public.employee_correction_acknowledgments(request_id,actor_user_id) VALUES(p_request,p_actor)
   ON CONFLICT DO NOTHING;
  v_status:='GRANTED';
 END IF;
 INSERT INTO public.employee_identity_access_history(actor_user_id,target_user_id,operation,outcome)
 VALUES(p_actor,p_actor,'CORRECTION_ACK',v_status);
 RETURN v_status;
END $$;

-- Inbox is derived from immutable request/review records and live reviewer authority.
-- No personal values or reasons are returned in a notification preview.
CREATE FUNCTION public.epms_employee_correction_inbox(p_actor uuid,p_offset integer) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 IF p_offset IS NULL OR p_offset<0 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid offset'; END IF;
 IF public.epms_employee_identity_target(p_actor,p_actor,false) THEN
  BEGIN v_org:=public.epms_employee_personnel_authority(p_actor);
  EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL; END;
  WITH notices AS MATERIALIZED (
   SELECT q.request_id,q.user_id,concat_ws(' ',u.first_name,u.last_name) AS employee_name,
    CASE WHEN r.request_id IS NULL THEN 'REVIEW_REQUIRED' ELSE r.decision END AS kind,
    coalesce(r.occurred_at,q.occurred_at) AS occurred_at
   FROM public.employee_correction_requests q JOIN public.users u USING(user_id)
   LEFT JOIN public.employee_correction_reviews r USING(request_id)
   LEFT JOIN public.employee_correction_acknowledgments a USING(request_id)
   WHERE (q.user_id=p_actor AND r.request_id IS NOT NULL AND a.request_id IS NULL)
      OR (q.user_id<>p_actor AND u.organization_id=v_org AND NOT u.is_archived AND r.request_id IS NULL)
  ), page AS (SELECT * FROM notices ORDER BY occurred_at DESC,request_id DESC LIMIT 25 OFFSET p_offset)
  SELECT jsonb_build_object('total',(SELECT count(*) FROM notices),'items',coalesce((
   SELECT jsonb_agg(jsonb_build_object('requestId',request_id,'employeeId',user_id,'employeeName',employee_name,
    'kind',kind,'occurredAt',occurred_at) ORDER BY occurred_at DESC,request_id DESC) FROM page),'[]'::jsonb))::text
  INTO v_result;
 END IF;
 INSERT INTO public.employee_identity_access_history(actor_user_id,operation,outcome)
 VALUES(p_actor,'CORRECTION_READ',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
ALTER FUNCTION public.epms_employee_correction_ack(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_correction_ack(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_correction_ack(uuid,uuid) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_employee_correction_inbox(uuid,integer) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_correction_inbox(uuid,integer) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_correction_inbox(uuid,integer) TO epms_rbac_runtime;

CREATE FUNCTION public.epms_employee_correction_detail(p_actor uuid,p_target uuid,p_request uuid) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result text;
BEGIN
 IF public.epms_employee_identity_target(p_actor,p_target,false) THEN
  WITH requests AS MATERIALIZED (
   SELECT q.request_id,q.field_name,q.requested_value,q.reason,q.occurred_at,
    coalesce(r.decision,'PENDING') AS decision,r.reason AS review_reason,r.occurred_at AS reviewed_at,s.display_value AS original_value,
    s.request_id IS NOT NULL AS has_snapshot,
    public.epms_employee_correction_value(q.user_id,q.field_name,true) AS current_value
   FROM public.employee_correction_requests q LEFT JOIN public.employee_correction_reviews r USING(request_id)
   LEFT JOIN public.employee_correction_snapshots s USING(request_id)
   LEFT JOIN public.employee_correction_acknowledgments a USING(request_id)
   WHERE q.user_id=p_target AND q.request_id=p_request AND (p_actor<>p_target OR a.request_id IS NULL)
  ), page AS (SELECT * FROM requests ORDER BY occurred_at DESC,request_id DESC LIMIT 1)
  SELECT jsonb_build_object('total',(SELECT count(*) FROM requests),'requests',coalesce((
   SELECT jsonb_agg(jsonb_build_object('requestId',request_id,'field',field_name,'requestedValue',requested_value,
    'originalValue',original_value,'currentValue',current_value,'hasSnapshot',has_snapshot,
    'reason',reason,'createdAt',occurred_at,'status',decision,'reviewReason',review_reason,'reviewedAt',reviewed_at)
    ORDER BY occurred_at DESC,request_id DESC) FROM page),'[]'::jsonb))::text INTO v_result;
 END IF;
 INSERT INTO public.employee_identity_access_history(actor_user_id,target_user_id,operation,outcome)
 VALUES(p_actor,p_target,'CORRECTION_READ',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
ALTER FUNCTION public.epms_employee_correction_detail(uuid,uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_employee_correction_detail(uuid,uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_employee_correction_detail(uuid,uuid,uuid) TO epms_rbac_runtime;
