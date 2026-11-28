-- B3.2: protected section terminology and automatic initialization.
SELECT pg_advisory_xact_lock(1832,12);
GRANT SELECT ON public.project_operational_functions, public.project_organizational_sections
 TO epms_rbac_function_owner;
GRANT INSERT ON public.project_organizational_sections, public.project_section_naming_history
 TO epms_rbac_function_owner;
GRANT UPDATE (display_name, manager_display_title, description, version)
 ON public.project_organizational_sections TO epms_rbac_function_owner;

CREATE OR REPLACE FUNCTION public.epms_project_section_foundation_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF TG_OP='INSERT' THEN
  IF NOT EXISTS (SELECT 1 FROM public.project_operational_functions f
    WHERE f.code=NEW.operational_function_code AND f.default_display_name=NEW.display_name
    AND f.default_manager_title=NEW.manager_display_title)
    OR NEW.version<>0 OR NEW.description IS NOT NULL THEN
   RAISE EXCEPTION 'Section foundation permits default initialization only';
  END IF;
  RETURN NEW;
 END IF;
 IF TG_OP='UPDATE' AND current_user='epms_rbac_function_owner' THEN
  IF NEW.section_id IS DISTINCT FROM OLD.section_id OR NEW.organization_id IS DISTINCT FROM OLD.organization_id
   OR NEW.operational_function_code IS DISTINCT FROM OLD.operational_function_code
   OR NEW.created_at IS DISTINCT FROM OLD.created_at OR NEW.version<>OLD.version+1 THEN
   RAISE EXCEPTION 'Immutable section identity or invalid version';
  END IF;
  RETURN NEW;
 END IF;
 RAISE EXCEPTION 'Section mutation requires protected command';
END $$;
DROP TRIGGER trg_project_naming_history_closed ON public.project_section_naming_history;
CREATE TRIGGER trg_project_naming_history_closed BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_section_naming_history FOR EACH STATEMENT
 EXECUTE FUNCTION public.epms_project_terminology_closed();
CREATE FUNCTION public.epms_project_naming_insert_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user<>'epms_rbac_function_owner' THEN
  RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='Naming history requires protected command';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_project_naming_insert_guard BEFORE INSERT ON public.project_section_naming_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_naming_insert_guard();
REVOKE ALL ON FUNCTION public.epms_project_naming_insert_guard() FROM PUBLIC;

CREATE FUNCTION public.epms_project_initialize_sections() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 INSERT INTO public.project_organizational_sections(organization_id,operational_function_code,display_name,manager_display_title)
 SELECT NEW.organization_id,f.code,f.default_display_name,f.default_manager_title
 FROM public.project_operational_functions f;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_initialize_sections() FROM PUBLIC;
CREATE TRIGGER trg_project_initialize_sections AFTER INSERT ON public.organizations
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_initialize_sections();
ALTER FUNCTION public.epms_project_initialize_sections() OWNER TO epms_rbac_function_owner;

-- Actor identity must come from the authenticated backend, not a client DTO.
CREATE FUNCTION public.epms_project_command_section_terminology(
 p_actor uuid,p_section uuid,p_version bigint,p_name text,p_title text,p_description text,p_restore boolean)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE prior public.project_organizational_sections%ROWTYPE;
 v_name text; v_title text; v_description text; v_next bigint;
BEGIN
 IF p_actor IS NULL OR p_section IS NULL OR p_version IS NULL OR p_version<0 OR p_restore IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Invalid terminology request';
 END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(1832,12);
 -- Scope and permission are checked together before the row is returned or locked.
 SELECT s.* INTO prior FROM public.project_organizational_sections s
 JOIN public.users u ON u.organization_id=s.organization_id AND u.user_id=p_actor
 JOIN public.account_types t ON t.account_type_id=u.account_type_id AND t.code='HUMAN'
 WHERE s.section_id=p_section AND u.is_active AND NOT u.is_archived AND EXISTS (
  SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r ON r.role_id=a.role_id
  JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
  JOIN public.security_permissions p ON p.permission_id=rp.permission_id
  WHERE a.user_id=p_actor AND r.code='ORG_ADMIN' AND r.is_active AND p.is_active
   AND p.code='PROJECT_SECTION_TERMINOLOGY_MANAGE' AND a.revoked_at IS NULL
   AND a.valid_from<=clock_timestamp() AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()))
 FOR UPDATE OF s;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='Terminology operation denied'; END IF;
 IF prior.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001', MESSAGE='Stale section version'; END IF;
 IF p_restore THEN
  IF p_name IS NOT NULL OR p_title IS NOT NULL OR p_description IS NOT NULL THEN
   RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Restore does not accept replacement values';
  END IF;
  SELECT default_display_name,default_manager_title INTO STRICT v_name,v_title
   FROM public.project_operational_functions WHERE code=prior.operational_function_code;
  v_description:=prior.description;
 ELSE
  v_name:=btrim(regexp_replace(p_name,'[[:space:]]+',' ','g'));
  v_title:=btrim(regexp_replace(p_title,'[[:space:]]+',' ','g'));
  v_description:=p_description;
 END IF;
 IF v_name IS NULL OR v_title IS NULL OR length(v_name) NOT BETWEEN 1 AND 150
  OR length(v_title) NOT BETWEEN 1 AND 150 THEN
  RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Invalid section name or title';
 END IF;
 IF (v_name,v_title,v_description) IS NOT DISTINCT FROM
    (prior.display_name,prior.manager_display_title,prior.description) THEN RETURN prior.version; END IF;
 UPDATE public.project_organizational_sections SET display_name=v_name,manager_display_title=v_title,
  description=v_description,version=version+1 WHERE section_id=p_section RETURNING version INTO v_next;
 INSERT INTO public.project_section_naming_history(organization_id,section_id,operational_function_code,
  changed_by_user_id,old_display_name,new_display_name,old_manager_title,new_manager_title,old_description,new_description)
 VALUES(prior.organization_id,p_section,prior.operational_function_code,p_actor,prior.display_name,v_name,
  prior.manager_display_title,v_title,prior.description,v_description);
 RETURN v_next;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_command_section_terminology(uuid,uuid,bigint,text,text,text,boolean)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_command_section_terminology(uuid,uuid,bigint,text,text,text,boolean)
 TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_command_section_terminology(uuid,uuid,bigint,text,text,text,boolean)
 OWNER TO epms_rbac_function_owner;
