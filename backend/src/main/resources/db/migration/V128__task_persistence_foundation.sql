-- Phase 14: closed Task persistence foundation. Commands and eligibility checks follow.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.task_lifecycle_statuses (
    task_lifecycle_status_id uuid PRIMARY KEY DEFAULT uuidv7(),
    code varchar(50) NOT NULL UNIQUE,
    display_name varchar(100) NOT NULL,
    description text,
    is_active boolean NOT NULL DEFAULT true,
    sort_order integer NOT NULL CHECK (sort_order >= 0)
);
INSERT INTO public.task_lifecycle_statuses(code,display_name,sort_order) VALUES
    ('TO_DO','To Do',10),('IN_PROGRESS','In Progress',20),('IN_REVIEW','In Review',30),
    ('RETURNED','Returned',40),('ON_HOLD','On Hold',50),('COMPLETED','Completed',60),
    ('CANCELLED','Cancelled',70);
CREATE TABLE public.task_priorities (
    task_priority_id uuid PRIMARY KEY DEFAULT uuidv7(),
    code varchar(50) NOT NULL UNIQUE,
    display_name varchar(100) NOT NULL,
    description text,
    is_active boolean NOT NULL DEFAULT true,
    sort_order integer NOT NULL CHECK (sort_order >= 0)
);
INSERT INTO public.task_priorities(code,display_name,sort_order) VALUES
    ('LOW','Low',10),('MEDIUM','Medium',20),('HIGH','High',30),('CRITICAL','Critical',40);
CREATE TABLE public.task_hold_reasons (
    code varchar(50) PRIMARY KEY,
    display_name varchar(150) NOT NULL
);
INSERT INTO public.task_hold_reasons(code,display_name)
    SELECT code,display_name FROM public.project_hold_reasons WHERE is_active;
CREATE TABLE public.task_cancellation_reasons (
    task_cancellation_reason_id uuid PRIMARY KEY DEFAULT uuidv7(),
    code varchar(50) NOT NULL UNIQUE,
    display_name varchar(150) NOT NULL,
    description text,
    is_active boolean NOT NULL DEFAULT true,
    sort_order integer NOT NULL CHECK (sort_order >= 0),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
INSERT INTO public.task_cancellation_reasons(code,display_name,description,sort_order)
    SELECT code,display_name,description,sort_order FROM public.project_cancellation_reasons WHERE is_active;
CREATE TABLE public.assignment_end_reasons (
    assignment_end_reason_id uuid PRIMARY KEY DEFAULT uuidv7(),
    code varchar(50) NOT NULL UNIQUE,
    display_name varchar(150) NOT NULL,
    description text,
    is_active boolean NOT NULL DEFAULT true,
    sort_order integer NOT NULL CHECK (sort_order >= 0),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
INSERT INTO public.assignment_end_reasons(code,display_name,sort_order) VALUES
    ('REASSIGNMENT','Reassignment',10),('SECURITY_INELIGIBILITY','Security Ineligibility',20),
    ('TEAM_REPLACEMENT','Team Replacement',30),('OTHER','Other',40);
-- A Task references the actual participating Development Team, not an arbitrary Team.
ALTER TABLE public.project_team_participations ADD CONSTRAINT uq_task_participation_scope
    UNIQUE (organization_id,project_id,participation_id,team_function_code);
CREATE TABLE public.tasks (
    task_id uuid PRIMARY KEY DEFAULT uuidv7(),
    organization_id uuid NOT NULL,
    project_id uuid NOT NULL,
    participation_id uuid NOT NULL,
    team_function_code varchar(50) NOT NULL DEFAULT 'DEVELOPMENT' CHECK (team_function_code='DEVELOPMENT'),
    lifecycle_status_code varchar(50) NOT NULL DEFAULT 'TO_DO' REFERENCES public.task_lifecycle_statuses(code),
    resume_status_code varchar(50) REFERENCES public.task_lifecycle_statuses(code),
    priority_code varchar(50) NOT NULL DEFAULT 'MEDIUM' REFERENCES public.task_priorities(code),
    created_by_user_id uuid NOT NULL,
    updated_by_user_id uuid NOT NULL,
    cancelled_by_user_id uuid,
    archived_by_user_id uuid,
    title varchar(200) NOT NULL CHECK (title ~ '[^[:space:]]'),
    description text,
    start_date date NOT NULL,
    due_date date NOT NULL,
    completed_at timestamptz,
    cancelled_at timestamptz,
    cancellation_reason_code varchar(50) REFERENCES public.task_cancellation_reasons(code),
    cancellation_comment text,
    is_archived boolean NOT NULL DEFAULT false,
    archived_at timestamptz,
    archive_reason text,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    version bigint NOT NULL DEFAULT 0 CHECK (version >= 0),
    UNIQUE (organization_id,task_id),
    UNIQUE (organization_id,project_id,task_id),
    FOREIGN KEY (organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
    FOREIGN KEY (organization_id,project_id,participation_id,team_function_code)
        REFERENCES public.project_team_participations(organization_id,project_id,participation_id,team_function_code),
    FOREIGN KEY (organization_id,created_by_user_id) REFERENCES public.users(organization_id,user_id),
    FOREIGN KEY (organization_id,updated_by_user_id) REFERENCES public.users(organization_id,user_id),
    FOREIGN KEY (organization_id,cancelled_by_user_id) REFERENCES public.users(organization_id,user_id),
    FOREIGN KEY (organization_id,archived_by_user_id) REFERENCES public.users(organization_id,user_id),
    CONSTRAINT ck_task_dates CHECK (isfinite(start_date) AND isfinite(due_date) AND start_date <= due_date),
    CONSTRAINT ck_task_resume CHECK (CASE WHEN lifecycle_status_code='ON_HOLD' THEN
        resume_status_code IS NOT NULL AND resume_status_code IN ('TO_DO','IN_PROGRESS','IN_REVIEW','RETURNED')
        ELSE resume_status_code IS NULL END),
    CONSTRAINT ck_task_completion CHECK ((lifecycle_status_code='COMPLETED')=(completed_at IS NOT NULL)),
    CONSTRAINT ck_task_cancellation CHECK (CASE WHEN lifecycle_status_code='CANCELLED' THEN
        cancelled_at IS NOT NULL AND cancelled_by_user_id IS NOT NULL AND cancellation_reason_code IS NOT NULL
        AND cancellation_comment IS NOT NULL AND cancellation_comment ~ '[^[:space:]]'
        ELSE cancelled_at IS NULL AND cancelled_by_user_id IS NULL AND cancellation_reason_code IS NULL
        AND cancellation_comment IS NULL END),
    CONSTRAINT ck_task_archival CHECK (CASE WHEN is_archived THEN
        lifecycle_status_code IN ('COMPLETED','CANCELLED') AND archived_at IS NOT NULL
        AND archived_by_user_id IS NOT NULL AND archive_reason IS NOT NULL AND archive_reason ~ '[^[:space:]]'
        ELSE archived_at IS NULL AND archived_by_user_id IS NULL AND archive_reason IS NULL END)
);
CREATE INDEX ix_tasks_project_status ON public.tasks(project_id,lifecycle_status_code);
CREATE INDEX ix_tasks_participation ON public.tasks(participation_id);
CREATE TABLE public.task_assignments (
    task_assignment_id uuid PRIMARY KEY DEFAULT uuidv7(),
    organization_id uuid NOT NULL,
    task_id uuid NOT NULL,
    user_id uuid NOT NULL,
    assigned_by_user_id uuid NOT NULL,
    ended_by_user_id uuid,
    assignment_period_number integer NOT NULL CHECK (assignment_period_number > 0),
    assigned_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    unassigned_at timestamptz,
    end_type_code varchar(50),
    end_reason_code varchar(50) REFERENCES public.assignment_end_reasons(code),
    end_comment text,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    version bigint NOT NULL DEFAULT 0 CHECK (version >= 0),
    UNIQUE (task_id,assignment_period_number),
    FOREIGN KEY (organization_id,task_id) REFERENCES public.tasks(organization_id,task_id),
    FOREIGN KEY (organization_id,user_id) REFERENCES public.users(organization_id,user_id),
    FOREIGN KEY (organization_id,assigned_by_user_id) REFERENCES public.users(organization_id,user_id),
    FOREIGN KEY (organization_id,ended_by_user_id) REFERENCES public.users(organization_id,user_id),
    CONSTRAINT ck_task_assignment_end CHECK (isfinite(assigned_at) AND CASE WHEN unassigned_at IS NULL THEN
        ended_by_user_id IS NULL AND end_type_code IS NULL AND end_reason_code IS NULL AND end_comment IS NULL
        ELSE isfinite(unassigned_at) AND unassigned_at >= assigned_at AND ended_by_user_id IS NOT NULL
        AND end_type_code IS NOT NULL AND end_type_code ~ '[^[:space:]]' AND end_reason_code IS NOT NULL
        AND end_comment IS NOT NULL AND end_comment ~ '[^[:space:]]' END)
);
CREATE UNIQUE INDEX ux_task_current_assignment ON public.task_assignments(task_id) WHERE unassigned_at IS NULL;
CREATE INDEX ix_task_assignments_user ON public.task_assignments(user_id,assigned_at);
CREATE TABLE public.task_dependencies (
    task_dependency_id uuid PRIMARY KEY DEFAULT uuidv7(),
    organization_id uuid NOT NULL,
    project_id uuid NOT NULL,
    task_id uuid NOT NULL,
    depends_on_task_id uuid NOT NULL,
    created_by_user_id uuid NOT NULL,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE (task_id,depends_on_task_id),
    CONSTRAINT ck_task_dependency_not_self CHECK (task_id<>depends_on_task_id),
    FOREIGN KEY (organization_id,project_id,task_id) REFERENCES public.tasks(organization_id,project_id,task_id),
    FOREIGN KEY (organization_id,project_id,depends_on_task_id)
        REFERENCES public.tasks(organization_id,project_id,task_id),
    FOREIGN KEY (organization_id,created_by_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE INDEX ix_task_dependencies_prerequisite ON public.task_dependencies(depends_on_task_id);
CREATE TABLE public.task_status_history (
    task_status_history_id uuid PRIMARY KEY DEFAULT uuidv7(),
    organization_id uuid NOT NULL,
    task_id uuid NOT NULL,
    previous_status_code varchar(50) REFERENCES public.task_lifecycle_statuses(code),
    new_status_code varchar(50) NOT NULL REFERENCES public.task_lifecycle_statuses(code),
    changed_by_user_id uuid NOT NULL,
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    reason_code varchar(50),
    comment text,
    FOREIGN KEY (organization_id,task_id) REFERENCES public.tasks(organization_id,task_id),
    FOREIGN KEY (organization_id,changed_by_user_id) REFERENCES public.users(organization_id,user_id),
    CHECK (previous_status_code IS DISTINCT FROM new_status_code),
    CHECK (CASE WHEN new_status_code IN ('ON_HOLD','CANCELLED','RETURNED') THEN
        reason_code IS NOT NULL AND reason_code ~ '[^[:space:]]'
        AND comment IS NOT NULL AND comment ~ '[^[:space:]]' ELSE true END)
);
CREATE INDEX ix_task_status_history_task ON public.task_status_history(task_id,changed_at);
-- No Task writer or runtime grants are enabled in this foundation migration.
CREATE FUNCTION public.epms_task_foundation_closed() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Task mutation requires a protected operation';
END $$;
CREATE TRIGGER trg_task_lifecycle_statuses_closed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.task_lifecycle_statuses FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_foundation_closed();
CREATE TRIGGER trg_task_priorities_closed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.task_priorities FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_foundation_closed();
CREATE TRIGGER trg_task_hold_reasons_closed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.task_hold_reasons FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_foundation_closed();
CREATE TRIGGER trg_task_cancellation_reasons_closed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.task_cancellation_reasons FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_foundation_closed();
CREATE TRIGGER trg_assignment_end_reasons_closed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.assignment_end_reasons FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_foundation_closed();
CREATE TRIGGER trg_tasks_closed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.tasks FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_foundation_closed();
CREATE TRIGGER trg_task_assignments_closed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.task_assignments FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_foundation_closed();
CREATE TRIGGER trg_task_dependencies_closed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.task_dependencies FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_foundation_closed();
CREATE TRIGGER trg_task_status_history_closed BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON public.task_status_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_task_foundation_closed();
REVOKE ALL ON TABLE public.task_lifecycle_statuses,
    public.task_priorities,
    public.task_hold_reasons,
    public.task_cancellation_reasons,
    public.assignment_end_reasons,
    public.tasks,
    public.task_assignments,
    public.task_dependencies,
    public.task_status_history
    FROM PUBLIC, epms_app, epms_rbac_runtime, epms_bootstrap_runtime,
    epms_rbac_function_owner, epms_bootstrap_owner, epms_auth_function_owner, epms_attachment_scanner;
REVOKE ALL ON FUNCTION public.epms_task_foundation_closed() FROM PUBLIC, epms_app, epms_rbac_runtime, epms_bootstrap_runtime,
    epms_rbac_function_owner, epms_bootstrap_owner, epms_auth_function_owner, epms_attachment_scanner;
