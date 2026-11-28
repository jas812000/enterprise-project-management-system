-- B3.3: temporal Team classification and protected classification command.
SELECT pg_advisory_xact_lock(1832,12);
-- V47/V48 writers were deliberately closed. Fail rather than infer historical epochs.
DO $$ BEGIN
 IF EXISTS (SELECT 1 FROM public.project_team_classifications)
 OR EXISTS (SELECT 1 FROM public.project_team_participations) THEN
  RAISE EXCEPTION 'V52 requires empty closed classification and participation foundations';
 END IF;
END $$;
DO $$ DECLARE fk text; BEGIN
 SELECT conname INTO STRICT fk FROM pg_constraint
 WHERE conrelid='public.project_team_participations'::regclass
 AND confrelid='public.project_team_classifications'::regclass AND contype='f';
 EXECUTE format('ALTER TABLE public.project_team_participations DROP CONSTRAINT %I',fk);
END $$;
ALTER TABLE public.project_team_classifications
 DROP CONSTRAINT project_team_classifications_organization_id_team_id_key,
 DROP CONSTRAINT uq_project_team_classification_scope,
 ADD COLUMN version bigint NOT NULL DEFAULT 0 CHECK(version>=0),
 ADD COLUMN classification_reason text NOT NULL CHECK(btrim(classification_reason)<>''),
 ADD COLUMN ended_at timestamptz,
 ADD COLUMN ended_by_user_id uuid,
 ADD COLUMN end_reason text,
 ADD CONSTRAINT fk_project_classification_end_actor FOREIGN KEY (organization_id,ended_by_user_id)
 REFERENCES public.users(organization_id,user_id),
 ADD CONSTRAINT ck_project_classification_end CHECK (CASE WHEN ended_at IS NULL THEN
 ended_by_user_id IS NULL AND end_reason IS NULL ELSE ended_at>=classified_at
 AND ended_by_user_id IS NOT NULL AND end_reason IS NOT NULL AND btrim(end_reason)<>'' END),
 ADD CONSTRAINT uq_project_classification_epoch UNIQUE(organization_id,team_id,version),
 ADD CONSTRAINT uq_project_classification_reference UNIQUE(organization_id,team_id,team_function_code,classification_id);
CREATE UNIQUE INDEX ux_project_team_current_classification
 ON public.project_team_classifications(organization_id,team_id) WHERE ended_at IS NULL;
ALTER TABLE public.project_team_participations ADD COLUMN classification_id uuid NOT NULL,
 ADD CONSTRAINT fk_project_participation_classification_epoch
 FOREIGN KEY (organization_id,team_id,team_function_code,classification_id)
 REFERENCES public.project_team_classifications(organization_id,team_id,team_function_code,classification_id);

GRANT SELECT ON public.teams,public.project_team_functions,public.project_team_classifications,
 public.project_team_participations TO epms_rbac_function_owner;
GRANT INSERT ON public.project_team_classifications TO epms_rbac_function_owner;
GRANT UPDATE (ended_at,ended_by_user_id,end_reason) ON public.project_team_classifications TO epms_rbac_function_owner;
DROP TRIGGER trg_project_classification_closed ON public.project_team_classifications;
CREATE TRIGGER trg_project_classification_closed BEFORE DELETE OR TRUNCATE
 ON public.project_team_classifications FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_terminology_closed();
CREATE FUNCTION public.epms_project_classification_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user<>'epms_rbac_function_owner' THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Classification requires protected command';
 END IF;
 IF TG_OP='INSERT' THEN
  IF NEW.ended_at IS NOT NULL THEN RAISE EXCEPTION 'Classification must start current'; END IF;
 ELSIF OLD.ended_at IS NOT NULL OR NEW.ended_at IS NULL OR
   (NEW.classification_id,NEW.organization_id,NEW.team_id,NEW.section_id,NEW.operational_function_code,
    NEW.team_function_code,NEW.classified_by_user_id,NEW.classified_at,NEW.version,NEW.classification_reason)
   IS DISTINCT FROM
   (OLD.classification_id,OLD.organization_id,OLD.team_id,OLD.section_id,OLD.operational_function_code,
    OLD.team_function_code,OLD.classified_by_user_id,OLD.classified_at,OLD.version,OLD.classification_reason) THEN
  RAISE EXCEPTION 'Classification history is immutable';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_project_classification_guard BEFORE INSERT OR UPDATE ON public.project_team_classifications
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_classification_guard();
REVOKE ALL ON FUNCTION public.epms_project_classification_guard() FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

-- Expected version -1 means unclassified; subsequent epochs increment the version.
-- Actor identity must be bound by the authenticated backend in B3.5.
CREATE FUNCTION public.epms_project_command_team_classification(
 p_actor uuid,p_team uuid,p_section uuid,p_function text,p_version bigint,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_section_code text; prior public.project_team_classifications%ROWTYPE;
 v_at timestamptz; v_id uuid;
BEGIN
 IF p_actor IS NULL OR p_team IS NULL OR p_section IS NULL OR p_function IS NULL
 OR p_version IS NULL OR p_version< -1 OR p_reason IS NULL OR btrim(p_reason)='' THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid classification request';
 END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(1832,12);
 SELECT t.organization_id INTO v_org FROM public.teams t
 JOIN public.users u ON u.organization_id=t.organization_id AND u.user_id=p_actor
 JOIN public.account_types a ON a.account_type_id=u.account_type_id AND a.code='HUMAN'
 WHERE t.team_id=p_team AND NOT t.is_archived AND u.is_active AND NOT u.is_archived AND EXISTS (
 SELECT 1 FROM public.security_user_roles ur JOIN public.security_roles r ON r.role_id=ur.role_id
 JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
 JOIN public.security_permissions p ON p.permission_id=rp.permission_id
 WHERE ur.user_id=p_actor AND r.code='ORG_ADMIN' AND r.is_active AND p.is_active
 AND p.code='PROJECT_TEAM_CLASSIFICATION_MANAGE' AND ur.revoked_at IS NULL
 AND ur.valid_from<=clock_timestamp() AND (ur.valid_until IS NULL OR ur.valid_until>clock_timestamp()));
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Classification denied'; END IF;
 SELECT s.operational_function_code INTO v_section_code FROM public.project_organizational_sections s
 JOIN public.project_team_functions f ON f.operational_function_code=s.operational_function_code
 WHERE s.organization_id=v_org AND s.section_id=p_section AND f.code=p_function;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid section and function combination'; END IF;
 SELECT * INTO prior FROM public.project_team_classifications
 WHERE organization_id=v_org AND team_id=p_team AND ended_at IS NULL FOR UPDATE;
 IF coalesce(prior.version,-1)<>p_version THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale classification version'; END IF;
 IF prior.classification_id IS NOT NULL AND prior.section_id=p_section AND prior.team_function_code=p_function THEN
  RETURN prior.classification_id;
 END IF;
 IF EXISTS (SELECT 1 FROM public.project_team_participations WHERE organization_id=v_org
 AND team_id=p_team AND ended_at IS NULL) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Active Project participation prevents reclassification'; END IF;
 v_at:=clock_timestamp();
 IF prior.classification_id IS NOT NULL THEN
  v_at:=greatest(v_at,prior.classified_at);
  UPDATE public.project_team_classifications SET ended_at=v_at,ended_by_user_id=p_actor,end_reason=btrim(p_reason)
  WHERE classification_id=prior.classification_id;
 END IF;
 INSERT INTO public.project_team_classifications(organization_id,team_id,section_id,operational_function_code,
 team_function_code,classified_by_user_id,classified_at,version,classification_reason)
 VALUES(v_org,p_team,p_section,v_section_code,p_function,p_actor,v_at,p_version+1,btrim(p_reason))
 RETURNING classification_id INTO v_id;
 RETURN v_id;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_command_team_classification(uuid,uuid,uuid,text,bigint,text)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_command_team_classification(uuid,uuid,uuid,text,bigint,text)
 TO epms_rbac_runtime;
ALTER FUNCTION public.epms_project_command_team_classification(uuid,uuid,uuid,text,bigint,text)
 OWNER TO epms_rbac_function_owner;
