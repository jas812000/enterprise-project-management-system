-- Permanent departmental identities and fixed job catalog. No effective role grants here.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.employee_department_catalog (
 department_code text PRIMARY KEY,
 default_name text NOT NULL UNIQUE
);
INSERT INTO public.employee_department_catalog VALUES
 ('MANAGEMENT','Management'),
 ('HUMAN_RESOURCES','Human Resources'),
 ('CYBERSECURITY','Cybersecurity'),
 ('AUDITING','Auditing'),
 ('PROJECT_MANAGEMENT','Project Management'),
 ('PROJECT_ASSURANCE_DELIVERY','Project Assurance & Delivery (PAD)');
CREATE TABLE public.employee_job_catalog (
 job_code text PRIMARY KEY,
 department_code text NOT NULL REFERENCES public.employee_department_catalog(department_code),
 display_name text NOT NULL UNIQUE
);
INSERT INTO public.employee_job_catalog VALUES
 ('SYSTEM_ADMIN','MANAGEMENT','System Administrator'),
 ('ORG_ADMIN','MANAGEMENT','Organization Administrator'),
 ('HR_MANAGER','HUMAN_RESOURCES','HR Manager'),
 ('HR_GENERALIST','HUMAN_RESOURCES','HR Generalist'),
 ('CYBERSECURITY_MANAGER','CYBERSECURITY','Cybersecurity Manager'),
 ('CYBERSECURITY_ANALYST','CYBERSECURITY','Cybersecurity Specialist'),
 ('AUDITING_MANAGER','AUDITING','Auditing Manager'),
 ('AUDITOR','AUDITING','Auditor'),
 ('PROJECT_MANAGER','PROJECT_MANAGEMENT','Project Manager'),
 ('PROJECT_MANAGEMENT_ASSISTANT','PROJECT_MANAGEMENT','Project Management Assistant'),
 ('TEAM_LEAD','PROJECT_MANAGEMENT','Team Lead'),
 ('MEMBER','PROJECT_MANAGEMENT','Team Member'),
 ('VIEWER','PROJECT_MANAGEMENT','Viewer'),
 ('PAD_MANAGER','PROJECT_ASSURANCE_DELIVERY','PAD Manager'),
 ('PAD_TEAM_LEAD','PROJECT_ASSURANCE_DELIVERY','PAD Team Lead'),
 ('PAD_TEAM_MEMBER','PROJECT_ASSURANCE_DELIVERY','PAD Team Member');
REVOKE ALL ON public.employee_department_catalog,public.employee_job_catalog
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT ON public.employee_department_catalog,public.employee_job_catalog TO epms_rbac_function_owner;
CREATE TRIGGER trg_department_catalog_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.employee_department_catalog FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_job_catalog_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.employee_job_catalog FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
ALTER TABLE public.departments ADD COLUMN department_code text;
-- Existing protected registries take precedence over mutable display names.
UPDATE public.departments d SET department_code='HUMAN_RESOURCES'
 FROM public.employee_hr_departments h WHERE h.department_id=d.department_id;
UPDATE public.departments d SET department_code=s.department_code
 FROM public.employee_security_departments s WHERE s.department_id=d.department_id AND d.department_code IS NULL;
UPDATE public.departments d SET department_code=c.department_code
 FROM public.employee_department_catalog c WHERE d.department_code IS NULL
 AND (lower(btrim(d.name))=lower(c.default_name)
 OR (c.department_code='PROJECT_ASSURANCE_DELIVERY' AND lower(btrim(d.name))='project assurance & delivery'));
DO $$
BEGIN
 IF EXISTS(SELECT 1 FROM public.departments WHERE department_code IS NULL OR NOT is_active OR is_archived)
 OR EXISTS(SELECT 1 FROM public.departments GROUP BY department_code HAVING count(*)>1)
 OR EXISTS(SELECT 1 FROM public.employee_security_departments s JOIN public.departments d USING(department_id)
 WHERE s.department_code<>d.department_code) THEN
  RAISE EXCEPTION 'V170 requires explicit legacy department reconciliation; no departments removed';
 END IF;
END $$;
ALTER TABLE public.departments ALTER COLUMN department_code SET NOT NULL;
ALTER TABLE public.departments ADD CONSTRAINT fk_department_permanent_code FOREIGN KEY(department_code)
 REFERENCES public.employee_department_catalog(department_code),
 ADD CONSTRAINT uq_department_permanent_code UNIQUE(organization_id,department_code),
 ADD CONSTRAINT ck_department_permanent_active CHECK(is_active AND NOT is_archived);
GRANT SELECT(department_code),INSERT(department_code) ON public.departments TO epms_rbac_function_owner;
-- Seed both existing installations and future initial setup, even before an administrator exists.
INSERT INTO public.departments(organization_id,department_code,name)
 SELECT o.organization_id,c.department_code,c.default_name FROM public.organizations o
 CROSS JOIN public.employee_department_catalog c
 WHERE NOT EXISTS(SELECT 1 FROM public.departments d WHERE d.organization_id=o.organization_id
 AND d.department_code=c.department_code);
CREATE FUNCTION public.epms_seed_permanent_departments() RETURNS trigger
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 INSERT INTO public.departments(organization_id,department_code,name)
 SELECT NEW.organization_id,department_code,default_name FROM public.employee_department_catalog;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_seed_permanent_departments() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_seed_permanent_departments()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_seed_permanent_departments AFTER INSERT ON public.organizations
 FOR EACH ROW EXECUTE FUNCTION public.epms_seed_permanent_departments();
-- The fixed code and primary identity cannot change. Existing names may change.
DROP TRIGGER trg_hr_department_catalog_guard ON public.departments;
DROP TRIGGER trg_security_department_catalog_guard ON public.departments;
CREATE FUNCTION public.epms_permanent_department_guard() RETURNS trigger
 LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF TG_OP IN ('DELETE','TRUNCATE') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Permanent departments cannot be removed';
 END IF;
 IF NEW.department_code IS DISTINCT FROM OLD.department_code
 OR NEW.department_id IS DISTINCT FROM OLD.department_id
 OR NEW.organization_id IS DISTINCT FROM OLD.organization_id THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Permanent department identity cannot change';
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.epms_permanent_department_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
CREATE TRIGGER trg_permanent_department_guard BEFORE UPDATE OR DELETE ON public.departments
 FOR EACH ROW EXECUTE FUNCTION public.epms_permanent_department_guard();
CREATE TRIGGER trg_permanent_department_no_truncate BEFORE TRUNCATE ON public.departments
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_permanent_department_guard();
-- Legacy protected appointment paths remain callable until the independent assignment batch.
-- They locate existing department identities rather than creating departments from names.
CREATE OR REPLACE FUNCTION public.epms_employee_hr_department(p_org uuid,p_actor uuid) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_department uuid;
BEGIN
 SELECT department_id INTO STRICT v_department FROM public.departments
 WHERE organization_id=p_org AND department_code='HUMAN_RESOURCES';
 INSERT INTO public.employee_hr_departments(organization_id,department_id)
 VALUES(p_org,v_department) ON CONFLICT(organization_id) DO NOTHING;
 RETURN v_department;
END $$;
CREATE OR REPLACE FUNCTION public.epms_employee_security_department(p_org uuid,p_actor uuid,p_code text) RETURNS uuid
 LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_department uuid;
BEGIN
 IF p_code NOT IN ('CYBERSECURITY','AUDITING') THEN RAISE EXCEPTION 'Invalid security department'; END IF;
 SELECT department_id INTO STRICT v_department FROM public.departments
 WHERE organization_id=p_org AND department_code=p_code;
 INSERT INTO public.employee_security_departments(organization_id,department_id,department_code)
 VALUES(p_org,v_department,p_code) ON CONFLICT(organization_id,department_code) DO NOTHING;
 RETURN v_department;
END $$;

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
      IF p_target IS NULL OR NOT v_active THEN
       v_status:='INVALID';
      ELSE
       SELECT version INTO v_current FROM public.departments WHERE department_id=p_target
        AND organization_id=v_org AND NOT is_archived FOR UPDATE;
       IF NOT FOUND THEN v_status:='DENIED';
       ELSIF v_current<>v_version THEN v_status:='DEPARTMENT_STALE';
       ELSE
        UPDATE public.departments SET name=v_name,description=v_desc,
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

CREATE OR REPLACE FUNCTION public.epms_department_directory(p_actor uuid) RETURNS text
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result text;
BEGIN
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 BEGIN v_org:=public.epms_user_provisioning_authority(p_actor);
 EXCEPTION WHEN insufficient_privilege THEN v_org:=NULL; END;
 IF v_org IS NOT NULL THEN
  SELECT coalesce(jsonb_agg(jsonb_build_object('id',d.department_id,'name',d.name,
   'description',d.description,'active',d.is_active,'version',d.version,
   'departmentCode',d.department_code,'jobs',(SELECT jsonb_agg(jsonb_build_object(
   'code',j.job_code,'name',j.display_name) ORDER BY j.display_name) FROM public.employee_job_catalog j
   WHERE j.department_code=d.department_code))
   ORDER BY lower(d.name),d.department_id),'[]'::jsonb)::text INTO v_result
  FROM public.departments d WHERE d.organization_id=v_org AND NOT d.is_archived;
 END IF;
 INSERT INTO public.department_management_history(actor_user_id,operation,outcome)
 VALUES(p_actor,'READ',CASE WHEN v_result IS NULL THEN 'DENIED' ELSE 'GRANTED' END);
 RETURN v_result;
END $$;
