-- Protected single-organization profile and current UI capabilities.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.organization_profile_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL REFERENCES public.organizations(organization_id),
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id),
 operation text NOT NULL CHECK(operation IN ('UPDATE','DENIED')),
 old_snapshot jsonb, new_snapshot jsonb,
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 CHECK ((operation='UPDATE' AND old_snapshot IS NOT NULL AND new_snapshot IS NOT NULL)
 OR (operation='DENIED' AND old_snapshot IS NULL AND new_snapshot IS NULL))
);
REVOKE ALL ON public.organization_profile_history FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner,epms_bootstrap_owner,epms_auth_function_owner;
GRANT SELECT,INSERT ON public.organization_profile_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_organization_profile_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.organization_profile_history FOR EACH STATEMENT
 EXECUTE FUNCTION public.epms_project_history_immutable();
GRANT UPDATE(name,description,updated_by_user_id,updated_at,version) ON public.organizations
 TO epms_rbac_function_owner;

CREATE FUNCTION public.epms_organization_profile(p_actor uuid,p_update boolean,p_version bigint,
 p_name text,p_description text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org public.organizations%ROWTYPE; v_id uuid; v_edit boolean; v_terminology boolean;
 v_calendar boolean; v_calendar_edit boolean; v_old jsonb;
BEGIN
 IF p_update IS NULL OR (NOT p_update AND (p_version IS NOT NULL OR p_name IS NOT NULL OR p_description IS NOT NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Organization request'; END IF;
 IF current_setting('transaction_isolation')<>'read committed' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT u.organization_id INTO v_id FROM public.users u JOIN public.account_types t USING(account_type_id)
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND t.code='HUMAN' AND t.is_active;
 IF v_id IS NULL THEN RETURN NULL; END IF;
 v_edit:=public.epms_project_role_allowed(p_actor,v_id,'SYSTEM_ADMIN','SECURITY_CONFIG_MANAGE');
 v_terminology:=public.epms_project_role_allowed(p_actor,v_id,'ORG_ADMIN','PROJECT_SECTION_TERMINOLOGY_MANAGE');
 v_calendar:=EXISTS(SELECT 1 FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
 WHERE a.user_id=p_actor AND r.is_active AND a.revoked_at IS NULL AND a.valid_from<=clock_timestamp()
 AND (a.valid_until IS NULL OR a.valid_until>clock_timestamp()));
 v_calendar_edit:=public.epms_project_role_allowed(p_actor,v_id,'ORG_ADMIN','PROJECT_READ');
 IF p_update AND NOT v_edit THEN
  INSERT INTO public.organization_profile_history(organization_id,actor_user_id,operation)
  VALUES(v_id,p_actor,'DENIED'); RETURN NULL;
 END IF;
 IF p_update THEN
  IF p_version IS NULL OR p_version<0 OR p_name IS NULL OR length(btrim(p_name)) NOT BETWEEN 1 AND 200
   OR p_name !~ '[^[:space:]]' THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Organization profile'; END IF;
  SELECT * INTO STRICT v_org FROM public.organizations WHERE organization_id=v_id FOR UPDATE;
  IF v_org.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Organization version'; END IF;
  IF v_org.name IS DISTINCT FROM btrim(p_name) OR v_org.description IS DISTINCT FROM p_description THEN
   v_old:=jsonb_build_object('name',v_org.name,'description',v_org.description,'version',v_org.version);
   UPDATE public.organizations SET name=btrim(p_name),description=p_description,updated_by_user_id=p_actor,
    updated_at=clock_timestamp(),version=version+1 WHERE organization_id=v_id RETURNING * INTO v_org;
   INSERT INTO public.organization_profile_history(organization_id,actor_user_id,operation,old_snapshot,new_snapshot)
   VALUES(v_id,p_actor,'UPDATE',v_old,jsonb_build_object('name',v_org.name,'description',v_org.description,'version',v_org.version));
  END IF;
 ELSE
  SELECT * INTO STRICT v_org FROM public.organizations WHERE organization_id=v_id;
 END IF;
 RETURN jsonb_build_object('organizationId',v_org.organization_id,'name',v_org.name,'description',v_org.description,
 'active',v_org.is_active,'createdAt',v_org.created_at,'updatedAt',v_org.updated_at,'version',v_org.version,
 'canEditProfile',v_edit,'canManageTerminology',v_terminology,'canReadCalendar',v_calendar,
 'canEditCalendar',v_calendar_edit)::text;
END $$;
ALTER FUNCTION public.epms_organization_profile(uuid,boolean,bigint,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_organization_profile(uuid,boolean,bigint,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_organization_profile(uuid,boolean,bigint,text,text) TO epms_rbac_runtime;
