-- Preserve existing grants and ownership; refine protected department and personal operations.
CREATE OR REPLACE FUNCTION public.epms_department_save(p_actor uuid,p_target uuid,p_body text) RETURNS text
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
       ELSIF v_current<>v_version THEN v_status:='DEPARTMENT_STALE';
       ELSIF NOT v_active AND EXISTS (SELECT 1 FROM public.users WHERE organization_id=v_org
        AND department_id=p_target AND NOT is_archived) THEN v_status:='DEPARTMENT_ASSIGNED';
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
  EXCEPTION WHEN unique_violation THEN v_status:='DEPARTMENT_DUPLICATE';
   WHEN data_exception OR integrity_constraint_violation THEN v_status:='INVALID';
  END;
 END IF;
 INSERT INTO public.department_management_history(actor_user_id,department_id,operation,outcome,reason)
 VALUES(p_actor,v_id,CASE WHEN p_target IS NULL THEN 'CREATE' ELSE 'UPDATE' END,CASE WHEN v_status LIKE 'DEPARTMENT_%' THEN 'CONFLICT' ELSE v_status END,
  CASE WHEN v_status='GRANTED' THEN v_reason END);
 RETURN v_status;
END $$;

CREATE OR REPLACE FUNCTION public.epms_employee_personal_edit(p_actor uuid,p_target uuid,p_body text) RETURNS text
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
       WHEN 'personalEmail' THEN 320 WHEN 'address' THEN 500
       WHEN 'streetAddress' THEN 200 WHEN 'apartmentSuite' THEN 100 WHEN 'city' THEN 100
       WHEN 'state' THEN 2 WHEN 'zipCode' THEN 10 WHEN 'emergencyName' THEN 150
       WHEN 'emergencyRelationship' THEN 100 WHEN 'emergencyPhone' THEN 50
       WHEN 'emergencyAlternatePhone' THEN 50 ELSE 0 END;
      v_valid:=v_valid AND v_limit>0 AND jsonb_typeof(v_details->v_key)='string'
       AND length(v_details->>v_key)<=v_limit;
      IF v_key='personalEmail' AND coalesce(v_details->>v_key,'')<>'' THEN
       v_valid:=v_valid AND (v_details->>v_key) ~ '^[^[:space:]@]+@[^[:space:]@]+$';
      END IF;
     END LOOP;
     IF coalesce(v_details->>'streetAddress','')<>'' OR coalesce(v_details->>'apartmentSuite','')<>''
      OR coalesce(v_details->>'city','')<>'' OR coalesce(v_details->>'state','')<>''
      OR coalesce(v_details->>'zipCode','')<>'' THEN
      v_valid:=v_valid AND coalesce(length(btrim(v_details->>'streetAddress'))>0,false)
       AND coalesce(length(btrim(v_details->>'city'))>0,false)
       AND coalesce((v_details->>'state')=ANY(string_to_array(
        'AL AK AZ AR CA CO CT DE DC FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY',' ')),false)
       AND coalesce((v_details->>'zipCode') ~ '^[0-9]{5}(-[0-9]{4})?$',false);
     END IF;
     IF v_valid THEN
      v_version:=(v_data->>'version')::bigint;
      INSERT INTO public.employee_personal_information(user_id) VALUES(p_target) ON CONFLICT DO NOTHING;
      SELECT version INTO v_current FROM public.employee_personal_information WHERE user_id=p_target FOR UPDATE;
      IF v_version<>v_current THEN v_status:='CONFLICT';
      ELSE UPDATE public.employee_personal_information SET details=CASE
       WHEN coalesce(v_details->>'streetAddress','')<>'' THEN v_details-'address'
       WHEN details ? 'address' THEN v_details || jsonb_build_object('address',details->>'address')
       ELSE v_details END,version=version+1 WHERE user_id=p_target;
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
