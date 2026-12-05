-- Phase 13 B2.3: closed organizational terminology and Team classification foundation.
CREATE TABLE public.project_organizational_sections (
    section_id uuid PRIMARY KEY DEFAULT uuidv7(),
    organization_id uuid NOT NULL REFERENCES public.organizations(organization_id),
    operational_function_code varchar(50) NOT NULL REFERENCES public.project_operational_functions(code),
    display_name varchar(150) NOT NULL CHECK (btrim(regexp_replace(display_name,'[[:space:]]+',' ','g')) <> ''),
    manager_display_title varchar(150) NOT NULL CHECK (btrim(regexp_replace(manager_display_title,'[[:space:]]+',' ','g')) <> ''),
    description text,
    version bigint NOT NULL DEFAULT 0 CHECK (version >= 0),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE (organization_id,operational_function_code),
    UNIQUE (organization_id,section_id,operational_function_code)
);
CREATE UNIQUE INDEX ux_project_section_normalized_name ON public.project_organizational_sections
    (organization_id,lower(btrim(regexp_replace(display_name,'[[:space:]]+',' ','g'))));
INSERT INTO public.project_organizational_sections(organization_id,operational_function_code,display_name,manager_display_title)
SELECT o.organization_id,f.code,f.default_display_name,f.default_manager_title
FROM public.organizations o CROSS JOIN public.project_operational_functions f;

CREATE TABLE public.project_section_naming_history (
    naming_history_id uuid PRIMARY KEY DEFAULT uuidv7(),
    organization_id uuid NOT NULL,
    section_id uuid NOT NULL,
    operational_function_code varchar(50) NOT NULL,
    changed_by_user_id uuid NOT NULL,
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    old_display_name varchar(150) NOT NULL,
    new_display_name varchar(150) NOT NULL,
    old_manager_title varchar(150) NOT NULL,
    new_manager_title varchar(150) NOT NULL,
    old_description text,
    new_description text,
    FOREIGN KEY (organization_id,section_id,operational_function_code)
        REFERENCES public.project_organizational_sections(organization_id,section_id,operational_function_code),
    FOREIGN KEY (organization_id,changed_by_user_id) REFERENCES public.users(organization_id,user_id),
    CHECK (old_display_name IS DISTINCT FROM new_display_name OR old_manager_title IS DISTINCT FROM new_manager_title
        OR old_description IS DISTINCT FROM new_description)
);
CREATE INDEX ix_project_section_naming_history ON public.project_section_naming_history(section_id,changed_at);

ALTER TABLE public.project_team_functions ADD CONSTRAINT uq_project_team_function_section
    UNIQUE (code,operational_function_code);
CREATE TABLE public.project_team_classifications (
    classification_id uuid PRIMARY KEY DEFAULT uuidv7(),
    organization_id uuid NOT NULL,
    team_id uuid NOT NULL,
    section_id uuid NOT NULL,
    operational_function_code varchar(50) NOT NULL,
    team_function_code varchar(50) NOT NULL,
    classified_by_user_id uuid NOT NULL,
    classified_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE (organization_id,team_id),
    FOREIGN KEY (organization_id,team_id) REFERENCES public.teams(organization_id,team_id),
    FOREIGN KEY (organization_id,section_id,operational_function_code)
        REFERENCES public.project_organizational_sections(organization_id,section_id,operational_function_code),
    FOREIGN KEY (team_function_code,operational_function_code)
        REFERENCES public.project_team_functions(code,operational_function_code),
    FOREIGN KEY (organization_id,classified_by_user_id) REFERENCES public.users(organization_id,user_id)
);

-- No ordinary mutation or classification commands until B3 authorization exists.
CREATE FUNCTION public.epms_project_section_foundation_guard() RETURNS trigger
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
    RAISE EXCEPTION 'Section mutations not enabled by foundation';
END $$;
CREATE TRIGGER trg_project_section_foundation_guard BEFORE INSERT OR UPDATE OR DELETE
    ON public.project_organizational_sections FOR EACH ROW
    EXECUTE FUNCTION public.epms_project_section_foundation_guard();
CREATE FUNCTION public.epms_project_terminology_closed() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    RAISE EXCEPTION 'Project terminology or classification mutation not enabled';
END $$;
CREATE TRIGGER trg_project_section_no_truncate BEFORE TRUNCATE ON public.project_organizational_sections
    FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_terminology_closed();
CREATE TRIGGER trg_project_naming_history_closed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.project_section_naming_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_terminology_closed();
CREATE TRIGGER trg_project_classification_closed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.project_team_classifications FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_terminology_closed();
CREATE TRIGGER trg_project_operational_catalog_fixed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.project_operational_functions FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_terminology_closed();
CREATE TRIGGER trg_project_team_catalog_fixed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.project_team_functions FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_terminology_closed();
REVOKE ALL ON FUNCTION public.epms_project_section_foundation_guard(), public.epms_project_terminology_closed()
    FROM PUBLIC, epms_app, epms_rbac_runtime, epms_bootstrap_runtime;
REVOKE ALL ON TABLE public.project_organizational_sections, public.project_section_naming_history,
    public.project_team_classifications FROM PUBLIC, epms_app, epms_rbac_runtime, epms_bootstrap_runtime;
