-- B3: protected terminology conflicts and immutable override evidence.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.project_section_naming_history
 ADD COLUMN similarity_override boolean NOT NULL DEFAULT false,
 ADD COLUMN override_reason text,
 ADD COLUMN similarity_conflicts jsonb NOT NULL DEFAULT '[]'::jsonb,
 ADD CONSTRAINT ck_project_naming_override CHECK (
  jsonb_typeof(similarity_conflicts)='array' AND (
   (similarity_override AND override_reason IS NOT NULL
    AND length(btrim(override_reason)) BETWEEN 1 AND 500 AND similarity_conflicts<>'[]'::jsonb)
   OR (NOT similarity_override AND override_reason IS NULL AND similarity_conflicts='[]'::jsonb)));
GRANT EXECUTE ON FUNCTION public.epms_team_name_key(text), public.epms_team_one_edit(text,text),
 public.epms_team_sound_key(text), public.epms_team_visual_name_key(text),
 public.epms_team_names_similar(text,text) TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_project_command_section_terminology(
 p_actor uuid,p_section uuid,p_version bigint,p_name text,p_title text,p_description text,p_restore boolean,
 p_override boolean,p_override_reason text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE prior public.project_organizational_sections%ROWTYPE;
 v_name text; v_title text; v_description text; v_next bigint; v_conflicts jsonb; v_reason text;
BEGIN
 IF p_actor IS NULL OR p_section IS NULL OR p_version IS NULL OR p_version<0 OR p_restore IS NULL OR p_override IS NULL THEN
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
 IF public.epms_team_name_key(v_name)='' OR public.epms_team_name_key(v_title)='' THEN
  RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Invalid section name or title';
 END IF;
 v_reason:=nullif(btrim(regexp_replace(p_override_reason,'[[:space:]]+',' ','g')),'');
 IF (p_override AND (v_reason IS NULL OR length(v_reason)>500))
  OR (NOT p_override AND p_override_reason IS NOT NULL) THEN
  RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Invalid terminology override reason';
 END IF;
 -- Compare section names with section names, and titles with titles, in this organization.
 -- Retain the Team distinction between exact normalized duplicates and similarity warnings.
 IF EXISTS (SELECT 1 FROM public.project_organizational_sections s
  WHERE s.organization_id=prior.organization_id AND s.section_id<>p_section AND (
    lower(btrim(regexp_replace(s.display_name,'[[:space:]]+',' ','g')))=lower(v_name)
    OR lower(btrim(regexp_replace(s.manager_display_title,'[[:space:]]+',' ','g')))=lower(v_title))) THEN
  RAISE EXCEPTION USING ERRCODE='23505', MESSAGE='Duplicate section name or title';
 END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('sectionId',s.section_id,
  'name',s.display_name,'title',s.manager_display_title,
  'nameSimilar',public.epms_team_names_similar(s.display_name,v_name),
  'titleSimilar',public.epms_team_names_similar(s.manager_display_title,v_title)) ORDER BY s.section_id),'[]'::jsonb)
 INTO v_conflicts FROM public.project_organizational_sections s
 WHERE s.organization_id=prior.organization_id AND s.section_id<>p_section
 AND (public.epms_team_names_similar(s.display_name,v_name)
  OR public.epms_team_names_similar(s.manager_display_title,v_title));
 IF (v_name,v_title,v_description) IS NOT DISTINCT FROM
    (prior.display_name,prior.manager_display_title,prior.description) THEN
  IF p_override THEN RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Override requires a change'; END IF;
  RETURN prior.version;
 END IF;
 IF v_conflicts<>'[]'::jsonb AND NOT p_override THEN
  RAISE EXCEPTION USING ERRCODE='23514', MESSAGE='Similar terminology requires authorized override';
 END IF;
 IF v_conflicts='[]'::jsonb AND p_override THEN
  RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='No similarity conflict to override';
 END IF;
 UPDATE public.project_organizational_sections SET display_name=v_name,manager_display_title=v_title,
  description=v_description,version=version+1 WHERE section_id=p_section RETURNING version INTO v_next;
 INSERT INTO public.project_section_naming_history(organization_id,section_id,operational_function_code,
  changed_by_user_id,old_display_name,new_display_name,old_manager_title,new_manager_title,old_description,new_description,similarity_override,override_reason,similarity_conflicts)
 VALUES(prior.organization_id,p_section,prior.operational_function_code,p_actor,prior.display_name,v_name,
  prior.manager_display_title,v_title,prior.description,v_description,p_override,v_reason,v_conflicts);
 RETURN v_next;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_command_section_terminology(uuid,uuid,bigint,text,text,text,boolean,boolean,text)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_command_section_terminology(uuid,uuid,bigint,text,text,text,boolean,boolean,text)
 TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_command_section_terminology(uuid,uuid,bigint,text,text,text,boolean,boolean,text)
 OWNER TO epms_rbac_function_owner;

-- Preserve the original signature without preserving a bypass.
CREATE OR REPLACE FUNCTION public.epms_project_command_section_terminology(
 p_actor uuid,p_section uuid,p_version bigint,p_name text,p_title text,p_description text,p_restore boolean)
RETURNS bigint LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_project_command_section_terminology(p_actor,p_section,p_version,
  p_name,p_title,p_description,p_restore,false,NULL::text)
$$;
CREATE FUNCTION public.epms_project_read_section_history_v62(p_actor uuid,p_resource uuid,p_limit integer,p_offset integer)
RETURNS TABLE (naming_history_id uuid, changed_by_user_id uuid, changed_at timestamptz, old_display_name text, new_display_name text, old_manager_title text, new_manager_title text, old_description text, new_description text, similarity_override boolean, override_reason text, similarity_conflicts text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 v_org:=public.epms_project_governance_read_org(p_actor,'PROJECT_SECTION_TERMINOLOGY_MANAGE');
 IF NOT EXISTS (SELECT 1 FROM public.project_organizational_sections r WHERE r.organization_id=v_org AND r.section_id=p_resource) THEN
 RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Governance resource unavailable'; END IF;
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 OR p_offset IS NULL OR p_offset<0 THEN
 RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid pagination'; END IF;
 RETURN QUERY SELECT s.naming_history_id, s.changed_by_user_id, s.changed_at, s.old_display_name::text, s.new_display_name::text, s.old_manager_title::text, s.new_manager_title::text, s.old_description::text, s.new_description::text, s.similarity_override, s.override_reason, s.similarity_conflicts::text
 FROM public.project_section_naming_history s WHERE s.organization_id=v_org AND s.section_id=p_resource
 ORDER BY s.changed_at DESC,s.naming_history_id DESC LIMIT p_limit OFFSET p_offset;
END $$;

REVOKE ALL ON FUNCTION public.epms_project_read_section_history_v62(uuid,uuid,integer,integer)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_read_section_history_v62(uuid,uuid,integer,integer)
 TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_read_section_history_v62(uuid,uuid,integer,integer)
 OWNER TO epms_rbac_function_owner;
