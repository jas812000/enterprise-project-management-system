-- B6.1 foundation: policy predicate only; V71 operational transition guard remains closed.
CREATE FUNCTION public.epms_project_transition_allowed(p_from text,p_to text,p_resume text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT COALESCE(CASE
  WHEN p_from IS NULL THEN p_to='PLANNED' AND p_resume IS NULL
  WHEN p_from IN ('COMPLETED','CANCELLED') THEN false
  WHEN p_from='ON_HOLD' THEN p_to='CANCELLED' OR
   (p_to=p_resume AND p_resume IN ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED'))
  WHEN p_from IN ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED') THEN
   p_to IN ('ON_HOLD','CANCELLED') OR
   (p_from='PLANNED' AND p_to='IN_PROGRESS') OR
   (p_from='IN_PROGRESS' AND p_to='IN_REVIEW') OR
   (p_from='IN_REVIEW' AND p_to IN ('RETURNED','DELIVERED')) OR
   (p_from='RETURNED' AND p_to='IN_PROGRESS') OR
   (p_from='DELIVERED' AND p_to='COMPLETED')
  ELSE false END,false)
$$;
ALTER FUNCTION public.epms_project_transition_allowed(text,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_transition_allowed(text,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE FUNCTION public.epms_project_transition_matrix_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF NEW.lifecycle_status_code IS DISTINCT FROM OLD.lifecycle_status_code AND
  NOT public.epms_project_transition_allowed(OLD.lifecycle_status_code,NEW.lifecycle_status_code,OLD.resume_status_code) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Invalid Project lifecycle transition';
 END IF;
 IF NEW.lifecycle_status_code='ON_HOLD' AND OLD.lifecycle_status_code IS DISTINCT FROM 'ON_HOLD'
  AND NEW.resume_status_code IS DISTINCT FROM OLD.lifecycle_status_code THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Hold must preserve previous lifecycle status';
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_transition_matrix_guard() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_transition_matrix_guard()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_project_transition_matrix BEFORE UPDATE OF lifecycle_status_code,resume_status_code ON public.projects
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_transition_matrix_guard();
