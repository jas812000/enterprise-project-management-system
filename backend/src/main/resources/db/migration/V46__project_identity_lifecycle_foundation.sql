-- Phase 13 B2.2: closed-by-default Project persistence foundation.
-- Operational commands, eligibility and transition history writers follow later.
CREATE TABLE public.project_setup_statuses (
    project_setup_status_id uuid PRIMARY KEY DEFAULT uuidv7(),
    code varchar(50) NOT NULL UNIQUE,
    display_name varchar(150) NOT NULL CHECK (btrim(display_name) <> ''),
    description text,
    is_active boolean NOT NULL DEFAULT true,
    sort_order integer NOT NULL CHECK (sort_order >= 0),
    CHECK (code ~ '^[A-Z][A-Z0-9_]*$')
);
INSERT INTO public.project_setup_statuses(code, display_name, sort_order) VALUES
    ('PENDING_SETUP', 'Pending Setup', 10),
    ('FINALIZED', 'Finalized', 20);

CREATE TABLE public.project_lifecycle_statuses (
    project_lifecycle_status_id uuid PRIMARY KEY DEFAULT uuidv7(),
    code varchar(50) NOT NULL UNIQUE,
    display_name varchar(150) NOT NULL CHECK (btrim(display_name) <> ''),
    description text,
    is_active boolean NOT NULL DEFAULT true,
    sort_order integer NOT NULL CHECK (sort_order >= 0),
    CHECK (code ~ '^[A-Z][A-Z0-9_]*$')
);
INSERT INTO public.project_lifecycle_statuses(code, display_name, sort_order) VALUES
    ('PLANNED', 'Planned', 10),
    ('IN_PROGRESS', 'In Progress', 20),
    ('IN_REVIEW', 'In Review', 30),
    ('RETURNED', 'Returned', 40),
    ('DELIVERED', 'Delivered', 50),
    ('COMPLETED', 'Completed', 60),
    ('ON_HOLD', 'On Hold', 70),
    ('CANCELLED', 'Cancelled', 80);

CREATE TABLE public.project_hold_reasons (
    project_hold_reason_id uuid PRIMARY KEY DEFAULT uuidv7(),
    code varchar(50) NOT NULL UNIQUE,
    display_name varchar(150) NOT NULL CHECK (btrim(display_name) <> ''),
    description text,
    is_active boolean NOT NULL DEFAULT true,
    sort_order integer NOT NULL CHECK (sort_order >= 0),
    CHECK (code ~ '^[A-Z][A-Z0-9_]*$')
);
INSERT INTO public.project_hold_reasons(code, display_name, sort_order) VALUES
    ('RESOURCE_UNAVAILABLE', 'Resource Unavailable', 10),
    ('SECURITY_RESTRICTION', 'Security Restriction', 20),
    ('ADMINISTRATIVE_DECISION', 'Administrative Decision', 30),
    ('OTHER', 'Other', 40);

CREATE TABLE public.project_cancellation_reasons (
    project_cancellation_reason_id uuid PRIMARY KEY DEFAULT uuidv7(),
    code varchar(50) NOT NULL UNIQUE,
    display_name varchar(150) NOT NULL CHECK (btrim(display_name) <> ''),
    description text,
    is_active boolean NOT NULL DEFAULT true,
    sort_order integer NOT NULL CHECK (sort_order >= 0),
    CHECK (code ~ '^[A-Z][A-Z0-9_]*$')
);
INSERT INTO public.project_cancellation_reasons(code, display_name, sort_order) VALUES
    ('ADMINISTRATIVE_DECISION', 'Administrative Decision', 10),
    ('SCOPE_CHANGE', 'Scope Change', 20),
    ('RESOURCE_UNAVAILABLE', 'Resource Unavailable', 30),
    ('OTHER', 'Other', 40);

CREATE TABLE public.projects (
    project_id uuid PRIMARY KEY DEFAULT uuidv7(),
    organization_id uuid NOT NULL REFERENCES public.organizations(organization_id),
    project_manager_user_id uuid,
    setup_status_code varchar(50) NOT NULL DEFAULT 'PENDING_SETUP'
        REFERENCES public.project_setup_statuses(code),
    lifecycle_status_code varchar(50) REFERENCES public.project_lifecycle_statuses(code),
    resume_status_code varchar(50) REFERENCES public.project_lifecycle_statuses(code),
    created_by_user_id uuid NOT NULL,
    updated_by_user_id uuid NOT NULL,
    archived_by_user_id uuid,
    cancelled_by_user_id uuid,
    name varchar(200) NOT NULL CHECK (btrim(regexp_replace(name,'[[:space:]]+',' ','g')) <> ''),
    description text,
    start_date date,
    end_date date,
    completed_at timestamptz,
    cancelled_at timestamptz,
    cancellation_reason_code varchar(50) REFERENCES public.project_cancellation_reasons(code),
    cancellation_comment text,
    is_archived boolean NOT NULL DEFAULT false,
    archived_at timestamptz,
    archive_reason text,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    version bigint NOT NULL DEFAULT 0 CHECK (version >= 0),
    UNIQUE (organization_id, project_id),
    CHECK (start_date IS NULL OR end_date IS NULL OR end_date >= start_date),
    CHECK ((setup_status_code='PENDING_SETUP' AND lifecycle_status_code IS NULL)
        OR (setup_status_code='FINALIZED' AND lifecycle_status_code IS NOT NULL
            AND start_date IS NOT NULL AND end_date IS NOT NULL)),
    CHECK (CASE WHEN lifecycle_status_code='ON_HOLD' THEN
        resume_status_code IS NOT NULL AND resume_status_code IN
            ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED')
        ELSE resume_status_code IS NULL END),
    CHECK ((lifecycle_status_code IS NOT DISTINCT FROM 'COMPLETED') = (completed_at IS NOT NULL)),
    CHECK (CASE WHEN lifecycle_status_code='CANCELLED' THEN
        cancelled_at IS NOT NULL AND cancellation_reason_code IS NOT NULL
        AND cancellation_comment IS NOT NULL AND btrim(cancellation_comment) <> ''
        AND cancelled_by_user_id IS NOT NULL
        ELSE cancelled_at IS NULL AND cancellation_reason_code IS NULL
        AND cancellation_comment IS NULL AND cancelled_by_user_id IS NULL END),
    CHECK (CASE WHEN is_archived THEN archived_at IS NOT NULL AND archived_by_user_id IS NOT NULL
        AND archive_reason IS NOT NULL AND btrim(archive_reason) <> ''
        AND (setup_status_code='PENDING_SETUP' OR lifecycle_status_code IN ('COMPLETED','CANCELLED'))
        ELSE archived_at IS NULL AND archived_by_user_id IS NULL AND archive_reason IS NULL END),
    FOREIGN KEY (organization_id, project_manager_user_id) REFERENCES public.users(organization_id,user_id),
    FOREIGN KEY (organization_id, created_by_user_id) REFERENCES public.users(organization_id,user_id),
    FOREIGN KEY (organization_id, updated_by_user_id) REFERENCES public.users(organization_id,user_id),
    FOREIGN KEY (organization_id, archived_by_user_id) REFERENCES public.users(organization_id,user_id),
    FOREIGN KEY (organization_id, cancelled_by_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE UNIQUE INDEX ux_projects_org_normalized_name ON public.projects
    (organization_id, lower(btrim(regexp_replace(name,'[[:space:]]+',' ','g'))));
CREATE TABLE public.project_status_history (
    project_status_history_id uuid PRIMARY KEY DEFAULT uuidv7(),
    organization_id uuid NOT NULL,
    project_id uuid NOT NULL,
    previous_status_code varchar(50) REFERENCES public.project_lifecycle_statuses(code),
    new_status_code varchar(50) NOT NULL REFERENCES public.project_lifecycle_statuses(code),
    changed_by_user_id uuid,
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    reason_code varchar(50),
    comment text,
    FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
    FOREIGN KEY (organization_id,changed_by_user_id) REFERENCES public.users(organization_id,user_id),
    CHECK (previous_status_code IS DISTINCT FROM new_status_code),
    CHECK (CASE WHEN new_status_code IN ('ON_HOLD','CANCELLED') THEN
        reason_code IS NOT NULL AND btrim(reason_code) <> ''
        AND comment IS NOT NULL AND btrim(comment) <> '' ELSE true END)
);
CREATE INDEX ix_project_status_history_project ON public.project_status_history(project_id,changed_at);
CREATE FUNCTION public.epms_project_foundation_guard() RETURNS trigger
 LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Projects must not be deleted'; END IF;
    IF TG_OP='INSERT' THEN
        IF NEW.setup_status_code <> 'PENDING_SETUP' OR NEW.lifecycle_status_code IS NOT NULL
            OR NEW.is_archived THEN RAISE EXCEPTION 'Project foundation allows drafts only'; END IF;
        RETURN NEW;
    END IF;
    IF OLD.is_archived OR NEW.organization_id IS DISTINCT FROM OLD.organization_id
        OR NEW.project_id IS DISTINCT FROM OLD.project_id
        OR NEW.created_at IS DISTINCT FROM OLD.created_at
        OR NEW.created_by_user_id IS DISTINCT FROM OLD.created_by_user_id THEN
        RAISE EXCEPTION 'Immutable Project identity or archived record';
    END IF;
    IF NEW.setup_status_code IS DISTINCT FROM OLD.setup_status_code
        OR NEW.lifecycle_status_code IS DISTINCT FROM OLD.lifecycle_status_code THEN
        RAISE EXCEPTION 'Project transitions not enabled by foundation';
    END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER trg_project_foundation_guard BEFORE INSERT OR UPDATE OR DELETE ON public.projects
    FOR EACH ROW EXECUTE FUNCTION public.epms_project_foundation_guard();
CREATE FUNCTION public.epms_project_history_immutable() RETURNS trigger
 LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    RAISE EXCEPTION 'Project history is append-only';
END $$;
CREATE TRIGGER trg_project_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
    ON public.project_status_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
REVOKE ALL ON FUNCTION public.epms_project_foundation_guard(), public.epms_project_history_immutable()
    FROM PUBLIC, epms_app, epms_rbac_runtime, epms_bootstrap_runtime;
REVOKE ALL ON TABLE public.projects, public.project_status_history,
    public.project_setup_statuses, public.project_lifecycle_statuses,
    public.project_hold_reasons, public.project_cancellation_reasons
    FROM PUBLIC, epms_app, epms_rbac_runtime, epms_bootstrap_runtime;
