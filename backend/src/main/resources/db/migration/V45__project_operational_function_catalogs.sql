-- Phase 13 B2.1: closed-by-default functional catalog foundation.
-- No existing Team is classified automatically; no operational authority is granted.
CREATE TABLE public.project_operational_functions (
    code varchar(50) PRIMARY KEY,
    default_display_name varchar(150) NOT NULL,
    default_manager_title varchar(150) NOT NULL,
    CONSTRAINT ck_project_operational_function_code CHECK (
        code IN ('PROJECT_MANAGEMENT', 'PROJECT_ASSURANCE_DELIVERY')),
    CONSTRAINT ck_project_operational_function_names CHECK (
        btrim(default_display_name) <> '' AND btrim(default_manager_title) <> '')
);
INSERT INTO public.project_operational_functions VALUES
    ('PROJECT_MANAGEMENT', 'Project Management', 'Project Manager'),
    ('PROJECT_ASSURANCE_DELIVERY', 'Project Assurance & Delivery',
        'Project Assurance & Delivery Manager');

CREATE TABLE public.project_team_functions (
    code varchar(50) PRIMARY KEY,
    operational_function_code varchar(50) NOT NULL
        REFERENCES public.project_operational_functions(code),
    default_display_name varchar(150) NOT NULL,
    CONSTRAINT ck_project_team_function_mapping CHECK (
        (code = 'DEVELOPMENT' AND operational_function_code = 'PROJECT_MANAGEMENT')
        OR (code IN ('REVIEW', 'RETURN_ASSESSMENT', 'DELIVERY')
            AND operational_function_code = 'PROJECT_ASSURANCE_DELIVERY')),
    CONSTRAINT ck_project_team_function_name CHECK (btrim(default_display_name) <> '')
);
INSERT INTO public.project_team_functions VALUES
    ('DEVELOPMENT', 'PROJECT_MANAGEMENT', 'Development Team'),
    ('REVIEW', 'PROJECT_ASSURANCE_DELIVERY', 'Review Team'),
    ('RETURN_ASSESSMENT', 'PROJECT_ASSURANCE_DELIVERY', 'Returned Team'),
    ('DELIVERY', 'PROJECT_ASSURANCE_DELIVERY', 'Delivery Team');

REVOKE ALL ON TABLE public.project_operational_functions, public.project_team_functions
    FROM PUBLIC, epms_app, epms_rbac_runtime, epms_bootstrap_runtime;
-- Display overrides, actual section instances, Team assignments and protected
-- commands are subsequent migrations. Catalogs do not create effective permissions.
