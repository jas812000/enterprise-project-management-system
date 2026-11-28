-- Phase 13 B2.4: closed management and participation persistence.
-- Protected appointment, succession, eligibility and history writers follow later.
CREATE TABLE public.project_management_assignments (
    assignment_id uuid PRIMARY KEY DEFAULT uuidv7(),
    organization_id uuid NOT NULL,
    project_id uuid,
    section_id uuid,
    operational_function_code varchar(50) NOT NULL,
    user_id uuid NOT NULL,
    assignment_type varchar(20) NOT NULL CHECK (assignment_type IN ('PERMANENT','ACTING','ALTERNATE')),
    alternate_priority smallint,
    appointed_by_user_id uuid NOT NULL,
    appointed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    ended_at timestamptz,
    ended_by_user_id uuid,
    end_reason text,
    FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
    FOREIGN KEY (organization_id,section_id,operational_function_code)
        REFERENCES public.project_organizational_sections(organization_id,section_id,operational_function_code),
    FOREIGN KEY (organization_id,user_id) REFERENCES public.users(organization_id,user_id),
    FOREIGN KEY (organization_id,appointed_by_user_id) REFERENCES public.users(organization_id,user_id),
    FOREIGN KEY (organization_id,ended_by_user_id) REFERENCES public.users(organization_id,user_id),
    CHECK ((project_id IS NOT NULL AND section_id IS NULL AND operational_function_code='PROJECT_MANAGEMENT')
        OR (project_id IS NULL AND section_id IS NOT NULL AND operational_function_code='PROJECT_ASSURANCE_DELIVERY')),
    CHECK (CASE WHEN assignment_type='ALTERNATE' THEN alternate_priority IS NOT NULL AND alternate_priority IN (1,2)
        ELSE alternate_priority IS NULL END),
    CHECK (user_id <> appointed_by_user_id),
    CHECK (CASE WHEN ended_at IS NULL THEN ended_by_user_id IS NULL AND end_reason IS NULL
        ELSE ended_at >= appointed_at AND end_reason IS NOT NULL AND btrim(end_reason) <> '' END)
);
CREATE UNIQUE INDEX ux_project_management_current_appointment ON public.project_management_assignments
    (project_id,assignment_type) WHERE ended_at IS NULL AND project_id IS NOT NULL AND assignment_type IN ('PERMANENT','ACTING');
CREATE UNIQUE INDEX ux_pad_management_current_appointment ON public.project_management_assignments
    (section_id,assignment_type) WHERE ended_at IS NULL AND section_id IS NOT NULL AND assignment_type IN ('PERMANENT','ACTING');
CREATE UNIQUE INDEX ux_project_management_alternate_priority ON public.project_management_assignments
    (project_id,alternate_priority) WHERE ended_at IS NULL AND project_id IS NOT NULL AND assignment_type='ALTERNATE';
CREATE UNIQUE INDEX ux_pad_management_alternate_priority ON public.project_management_assignments
    (section_id,alternate_priority) WHERE ended_at IS NULL AND section_id IS NOT NULL AND assignment_type='ALTERNATE';
CREATE UNIQUE INDEX ux_project_management_current_user ON public.project_management_assignments
    (project_id,user_id) WHERE ended_at IS NULL AND project_id IS NOT NULL;
CREATE UNIQUE INDEX ux_pad_management_current_user ON public.project_management_assignments
    (section_id,user_id) WHERE ended_at IS NULL AND section_id IS NOT NULL;
CREATE INDEX ix_project_management_user_history ON public.project_management_assignments(user_id,appointed_at);

CREATE TABLE public.project_team_participation_end_reasons (
    code varchar(50) PRIMARY KEY,
    display_name varchar(150) NOT NULL CHECK (btrim(display_name) <> '')
);
INSERT INTO public.project_team_participation_end_reasons(code,display_name) VALUES
    ('REASSIGNMENT','Reassignment'),('SECURITY_INELIGIBILITY','Security Ineligibility'),
    ('PROJECT_REQUIREMENTS_CHANGED','Project Requirements Changed'),('OTHER','Other');
ALTER TABLE public.project_team_classifications ADD CONSTRAINT uq_project_team_classification_scope
    UNIQUE (organization_id,team_id,team_function_code);
CREATE TABLE public.project_team_participations (
    participation_id uuid PRIMARY KEY DEFAULT uuidv7(),
    organization_id uuid NOT NULL,
    project_id uuid NOT NULL,
    team_id uuid NOT NULL,
    team_function_code varchar(50) NOT NULL,
    assigned_by_user_id uuid NOT NULL,
    assigned_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    ended_at timestamptz,
    ended_by_user_id uuid,
    end_reason_code varchar(50) REFERENCES public.project_team_participation_end_reasons(code),
    end_comment text,
    FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
    FOREIGN KEY (organization_id,team_id,team_function_code)
        REFERENCES public.project_team_classifications(organization_id,team_id,team_function_code),
    FOREIGN KEY (organization_id,assigned_by_user_id) REFERENCES public.users(organization_id,user_id),
    FOREIGN KEY (organization_id,ended_by_user_id) REFERENCES public.users(organization_id,user_id),
    CHECK (CASE WHEN ended_at IS NULL THEN ended_by_user_id IS NULL AND end_reason_code IS NULL AND end_comment IS NULL
        ELSE ended_at >= assigned_at AND end_reason_code IS NOT NULL AND end_comment IS NOT NULL AND btrim(end_comment) <> '' END)
);
CREATE UNIQUE INDEX ux_project_team_current_participation ON public.project_team_participations(project_id,team_id)
    WHERE ended_at IS NULL;
CREATE INDEX ix_project_team_participation_history ON public.project_team_participations(project_id,assigned_at);
CREATE INDEX ix_team_project_participation_history ON public.project_team_participations(team_id,assigned_at);

CREATE FUNCTION public.epms_project_relationships_closed() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    RAISE EXCEPTION 'Project relationship mutation not enabled by foundation';
END $$;
CREATE TRIGGER trg_project_management_closed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.project_management_assignments FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_relationships_closed();
CREATE TRIGGER trg_project_participation_closed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.project_team_participations FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_relationships_closed();
CREATE TRIGGER trg_project_participation_reasons_fixed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.project_team_participation_end_reasons FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_relationships_closed();
REVOKE ALL ON FUNCTION public.epms_project_relationships_closed() FROM PUBLIC, epms_app, epms_rbac_runtime, epms_bootstrap_runtime;
REVOKE ALL ON TABLE public.project_management_assignments, public.project_team_participations,
    public.project_team_participation_end_reasons FROM PUBLIC, epms_app, epms_rbac_runtime, epms_bootstrap_runtime;
