package com.jamesstevens.epms.user;

import com.jamesstevens.epms.testsupport.EmployeeJobFixture;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.UUID;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;
import org.springframework.dao.DataAccessException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;

@Testcontainers
class EmployeeJobFoundationIntegrationTest {
    @Container
    static PostgreSQLContainer postgres = new PostgreSQLContainer("postgres:18")
            .withInitScript("rbac-test-db-init.sql");

    private static String runtimePassword;
    private static UUID organizationId;
    private static UUID bootstrapAdmin;

    @BeforeAll
    static void migrate() throws SQLException {
        Flyway flyway = Flyway.configure()
                .dataSource(postgres.getJdbcUrl(), postgres.getUsername(), postgres.getPassword())
                .locations("classpath:db/migration").load();
        Flyway.configure().dataSource(postgres.getJdbcUrl(), postgres.getUsername(), postgres.getPassword())
                .locations("classpath:db/migration").target("172").load().migrate();
        flyway.migrate();
        flyway.validate();
        runtimePassword = UUID.randomUUID().toString();
        try (Connection c = connect()) {
            execute(c, "ALTER ROLE epms_rbac_runtime PASSWORD '" + runtimePassword + "'");
            organizationId = id(c, "INSERT INTO public.organizations(name) VALUES ('Job foundation test') "
                    + "RETURNING organization_id");
        }
        try (Connection bootstrap = DriverManager.getConnection(postgres.getJdbcUrl(), "epms_bootstrap_runtime",
                "bootstrap-test-only-local-container-password")) {
            bootstrapAdmin = id(bootstrap, "SELECT public.epms_bootstrap_initial_admin(?,?,?,?)",
                    "Initial", "Administrator", "initial-admin@example.invalid",
                    "$argon2id$v=19$m=65536,t=3,p=1$Zml4dHVyZXNhbHQ$Zml4dHVyZWhhc2g");
        }
    }

    private static JdbcTemplate runtimeJdbc() {
        return new JdbcTemplate(new DriverManagerDataSource(postgres.getJdbcUrl(),
                "epms_rbac_runtime", runtimePassword));
    }

    @Test
    void departmentPoolDoesNotCreateJobOrRoleAndOptionsIncludeAllDepartments() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = user(connection, organizationId, "PoolAdmin");
            UUID member = user(connection, organizationId, "PoolMember");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            UUID hr = id(connection, "SELECT department_id FROM public.departments WHERE organization_id=? "
                    + "AND department_code='HUMAN_RESOURCES'", organizationId);
            JdbcTemplate jdbc = runtimeJdbc();
            String options = jdbc.queryForObject("SELECT public.epms_employee_official_options(?)", String.class, admin);
            assertNotNull(options);
            assertTrue(options.contains("PROJECT_ASSURANCE_DELIVERY"));
            assertTrue(options.contains("CYBERSECURITY"));
            assertTrue(options.contains("AUDITING"));
            assertTrue(options.contains("VIEWER"));
            String command = "SELECT public.epms_employee_department_change(?,?,?,?,?)";
            assertEquals("DENIED", jdbc.queryForObject(command, String.class, member, member, 0L, hr, "Self"));
            assertEquals("GRANTED", jdbc.queryForObject(command, String.class, admin, member, 0L, hr, "Department only"));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.users WHERE user_id=? AND department_id=?)",
                    member, hr));
            assertTrue(flag(connection, "SELECT NOT EXISTS(SELECT 1 FROM public.employee_job_assignments WHERE user_id=?)", member));
            assertTrue(flag(connection, "SELECT NOT EXISTS(SELECT 1 FROM public.security_user_roles WHERE user_id=?)", member));
            assertEquals("CONFLICT", jdbc.queryForObject(command, String.class, admin, member, 0L, null, "Stale"));
            assertEquals("GRANTED", jdbc.queryForObject(command, String.class, admin, member, 1L, null, "Return to pool"));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.users WHERE user_id=? AND department_id IS NULL)", member));
            assertNull(jdbc.queryForObject("SELECT public.epms_employee_official_options(?)", String.class, member));
        }
    }

    @Test
    void protectedAppointmentsRequireMatchingDepartmentAndPreserveDepartmentPool() throws SQLException {
        try (Connection connection = connect()) {
            UUID orgAdmin = user(connection, organizationId, "JobOrgAdmin");
            UUID systemAdmin = user(connection, organizationId, "JobSystemAdmin");
            UUID target = user(connection, organizationId, "JobTarget");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", orgAdmin);
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='SYSTEM_ADMIN'", systemAdmin);
            UUID hr = id(connection, "SELECT department_id FROM public.departments WHERE organization_id=? "
                    + "AND department_code='HUMAN_RESOURCES'", organizationId);
            UUID cyber = id(connection, "SELECT department_id FROM public.departments WHERE organization_id=? "
                    + "AND department_code='CYBERSECURITY'", organizationId);
            JdbcTemplate jdbc = runtimeJdbc();
            String department = "SELECT public.epms_employee_department_change(?,?,?,?,?)";
            String hrJob = "SELECT public.epms_employee_hr_position_change(?,?,?,?,?)";
            String securityJob = "SELECT public.epms_employee_security_position_change(?,?,?,?,?)";
            String currentJob = "SELECT EXISTS(SELECT 1 FROM public.employee_job_assignments WHERE user_id=? AND job_code=?)";
            assertEquals("CONFLICT", jdbc.queryForObject(hrJob, String.class, orgAdmin, target, 0L,
                    "HR_GENERALIST", "No department"));
            assertEquals("GRANTED", jdbc.queryForObject(department, String.class, orgAdmin, target, 0L,
                    hr, "Department only"));
            assertEquals("CONFLICT", jdbc.queryForObject(securityJob, String.class, systemAdmin, target, 1L,
                    "CYBERSECURITY_ANALYST", "Wrong department"));
            assertTrue(flag(connection, "SELECT NOT EXISTS(SELECT 1 FROM public.employee_job_assignments WHERE "
                    + "user_id=?)", target));
            UUID session = id(connection, "INSERT INTO public.user_auth_sessions(user_id,idle_expires_at,"
                    + "absolute_expires_at,credential_version,session_kind) VALUES(?,clock_timestamp()+interval '10 minutes',"
                    + "clock_timestamp()+interval '1 hour',clock_timestamp(),'SERVLET') RETURNING session_id", target);
            assertEquals("GRANTED", jdbc.queryForObject(hrJob, String.class, orgAdmin, target, 1L,
                    "HR_GENERALIST", "Assign HR job"));
            assertTrue(flag(connection, currentJob, target, "HR_GENERALIST"));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.user_auth_sessions WHERE "
                    + "session_id=? AND revoked_at IS NOT NULL)", session));
            assertEquals("CONFLICT", jdbc.queryForObject(department, String.class, orgAdmin, target, 2L,
                    cyber, "Cannot transfer appointed employee"));
            assertEquals("GRANTED", jdbc.queryForObject(hrJob, String.class, orgAdmin, target, 2L,
                    "NONE", "Remove job"));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.users WHERE user_id=? AND "
                    + "department_id=? AND job_title IS NULL)", target, hr));
            assertTrue(flag(connection, "SELECT NOT EXISTS(SELECT 1 FROM public.employee_job_assignments WHERE "
                    + "user_id=?)", target));
            assertTrue(flag(connection, "SELECT NOT EXISTS(SELECT 1 FROM public.security_user_roles a JOIN "
                    + "public.security_roles r USING(role_id) WHERE a.user_id=? AND "
                    + "r.code='HUMAN_RESOURCES' AND a.revoked_at IS NULL)", target));
            assertEquals("GRANTED", jdbc.queryForObject(department, String.class, orgAdmin, target, 3L,
                    cyber, "Transfer without job"));
            assertEquals("GRANTED", jdbc.queryForObject(securityJob, String.class, systemAdmin, target, 4L,
                    "CYBERSECURITY_ANALYST", "Assign security job"));
            assertTrue(flag(connection, currentJob, target, "CYBERSECURITY_ANALYST"));
            assertEquals("GRANTED", jdbc.queryForObject(securityJob, String.class, systemAdmin, target, 5L,
                    "NONE", "Remove security job"));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.users WHERE user_id=? AND "
                    + "department_id=? AND job_title IS NULL)", target, cyber));
            assertTrue(flag(connection, "SELECT NOT EXISTS(SELECT 1 FROM public.employee_job_assignments WHERE "
                    + "user_id=?)", target));
            assertTrue(flag(connection, "SELECT NOT EXISTS(SELECT 1 FROM public.security_user_roles a JOIN "
                    + "public.security_roles r USING(role_id) WHERE a.user_id=? AND "
                    + "r.code='CYBERSECURITY' AND a.revoked_at IS NULL)", target));
        }
    }

    @Test
    void onboardingAndOrdinaryProfileEditsCannotBypassAssignmentWorkflow() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = user(connection, organizationId, "OnboardingPoolAdmin");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            UUID department = id(connection, "SELECT department_id FROM public.departments WHERE organization_id=? "
                    + "AND department_code='PROJECT_MANAGEMENT'", organizationId);
            JdbcTemplate jdbc = runtimeJdbc();
            String email = "pool-" + UUID.randomUUID() + "@example.invalid";
            String details = """
                    {"email":"%s","reason":"Fixture onboarding","official":{"firstName":"New","lastName":"Employee",
                    "employeeNumber":null,"departmentId":null,"supervisorUserId":null,"jobTitle":null,
                    "workPhone":null,"workPhoneExtension":null,"employmentStartDate":"2026-01-01",
                    "employmentType":"Full-time"},"identity":{"middleName":"Ann","dateOfBirth":"1990-01-02"},
                    "personal":{"streetAddress":"123 Example Street","city":"Dallas","state":"TX","zipCode":"01234"},
                    "teamId":null}
                    """.formatted(email);
            String command = "SELECT public.epms_employee_onboard(?,?,?,?)";
            String hash = "$argon2id$v=19$m=65536,t=3,p=1$Zml4dHVyZXNhbHQ$Zml4dHVyZWhhc2g";
            assertEquals("OFFICIAL_INVALID", jdbc.queryForObject(command, String.class, admin,
                    details.replace("\"departmentId\":null", "\"departmentId\":\"" + department + "\""), hash, null));
            assertEquals("OFFICIAL_INVALID", jdbc.queryForObject(command, String.class, admin,
                    details.replace("\"jobTitle\":null", "\"jobTitle\":\"Project Manager\""), hash, null));
            assertEquals("OFFICIAL_INVALID", jdbc.queryForObject(command, String.class, admin,
                    details.replace("\"teamId\":null", "\"teamId\":\"" + UUID.randomUUID() + "\""), hash, null));
            assertTrue(flag(connection, "SELECT NOT EXISTS(SELECT 1 FROM public.users WHERE email=?)", email));
            String result = jdbc.queryForObject(command, String.class, admin, details, hash, null);
            assertNotNull(result);
            assertTrue(result.startsWith("CREATED:"), result);
            UUID employee = UUID.fromString(result.substring("CREATED:".length()));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.users WHERE user_id=? "
                    + "AND department_id IS NULL AND job_title IS NULL)", employee));
            assertTrue(flag(connection, "SELECT NOT EXISTS(SELECT 1 FROM public.employee_job_assignments "
                    + "WHERE user_id=?)", employee));
            assertTrue(flag(connection, "SELECT public.epms_employee_initial_access_restricted(?)", employee));
            long version = ((Number) scalar(connection, "SELECT version FROM public.users WHERE user_id=?", employee)).longValue();
            String official = """
                    {"version":%d,"firstName":"Edited","lastName":"Employee","employeeNumber":null,
                    "departmentId":null,"supervisorUserId":null,"jobTitle":null,"workPhone":null,
                    "workPhoneExtension":null,"employmentStartDate":"2026-01-01","employmentType":"Full-time",
                    "reason":"Ordinary edit"}
                    """.formatted(version);
            String edit = "SELECT public.epms_employee_official_edit(?,?,?)";
            assertEquals("INVALID", jdbc.queryForObject(edit, String.class, admin, employee,
                    official.replace("\"departmentId\":null", "\"departmentId\":\"" + department + "\"")));
            assertEquals("INVALID", jdbc.queryForObject(edit, String.class, admin, employee,
                    official.replace("\"jobTitle\":null", "\"jobTitle\":\"System Administrator\"")));
            assertEquals("GRANTED", jdbc.queryForObject(edit, String.class, admin, employee, official));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.users WHERE user_id=? "
                    + "AND first_name='Edited' AND department_id IS NULL AND job_title IS NULL)", employee));
        }
    }

    @Test
    void jobAssignmentUsesDepartmentAndAuthorityAndGenericRoleCannotBypassIt() throws SQLException {
        try (Connection connection = connect()) {
            UUID system = user(connection, organizationId, "JobBridgeSystem");
            UUID admin = user(connection, organizationId, "JobBridgeOrg");
            UUID target = user(connection, organizationId, "JobBridgeTarget");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='SYSTEM_ADMIN'", system);
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            UUID pm = id(connection, "SELECT department_id FROM public.departments WHERE organization_id=? "
                    + "AND department_code='PROJECT_MANAGEMENT'", organizationId);
            UUID management = id(connection, "SELECT department_id FROM public.departments WHERE organization_id=? "
                    + "AND department_code='MANAGEMENT'", organizationId);
            JdbcTemplate jdbc = runtimeJdbc();
            String job = "SELECT public.epms_employee_job_change(?,?,?,?,?)";
            String dept = "SELECT public.epms_employee_department_change(?,?,?,?,?)";
            String generic = "SELECT public.epms_rbac_assign_role(?,?,?,?)";
            String roleExists = "SELECT EXISTS(SELECT 1 FROM public.security_user_roles x JOIN "
                    + "public.security_roles r USING(role_id) WHERE x.user_id=? AND r.code=? AND x.revoked_at IS NULL)";
            assertEquals("CONFLICT", jdbc.queryForObject(job, String.class, admin, target, 0L, "VIEWER", "No department"));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(generic, UUID.class,
                    admin, target, "VIEWER", "Bypass"));
            assertThrows(SQLException.class, () -> execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'", target));
            assertEquals("GRANTED", jdbc.queryForObject(dept, String.class, admin, target, 0L, pm, "Department"));
            assertTrue(flag(connection, "SELECT public.epms_employee_initial_access_restricted(?)", target));
            assertEquals("DENIED", jdbc.queryForObject(job, String.class, target, target, 1L, "VIEWER", "Self"));
            assertEquals("CONFLICT", jdbc.queryForObject(job, String.class, admin, target, 0L, "VIEWER", "Stale"));
            assertEquals("GRANTED", jdbc.queryForObject(job, String.class, admin, target, 1L, "VIEWER", "Read only"));
            assertTrue(flag(connection, roleExists, target, "VIEWER"));
            assertTrue(flag(connection, "SELECT public.epms_employee_job_code(?)='VIEWER'", target));
            UUID assignment = id(connection, "SELECT x.assignment_id FROM public.security_user_roles x JOIN "
                    + "public.security_roles r USING(role_id) WHERE x.user_id=? AND r.code='VIEWER' AND x.revoked_at IS NULL", target);
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject("SELECT public.epms_rbac_revoke_role(?,?,?)",
                    UUID.class, target, assignment, "Unauthorized self removal"));
            assertEquals("CONFLICT", jdbc.queryForObject(job, String.class, admin, target, 2L, "PROJECT_MANAGER", "Replace"));
            assertEquals("GRANTED", jdbc.queryForObject(job, String.class, admin, target, 2L, "NONE", "Remove viewer"));
            assertTrue(flag(connection, "SELECT NOT EXISTS(SELECT 1 FROM public.employee_job_assignments WHERE user_id=?)", target));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.users WHERE user_id=? AND department_id=?)", target, pm));
            assertTrue(flag(connection, "SELECT public.epms_employee_initial_access_restricted(?)", target));
            assertEquals("GRANTED", jdbc.queryForObject(job, String.class, admin, target, 3L, "TEAM_LEAD", "Eligible lead"));
            assertTrue(flag(connection, "SELECT public.epms_employee_job_code(?)='TEAM_LEAD'", target));
            assertTrue(flag(connection, "SELECT NOT EXISTS(SELECT 1 FROM public.security_user_roles x JOIN "
                    + "public.security_roles r USING(role_id) WHERE x.user_id=? AND r.code='TEAM_LEAD' AND x.revoked_at IS NULL)", target));
            assertEquals("GRANTED", jdbc.queryForObject(job, String.class, admin, target, 4L, "NONE", "Remove eligibility"));
            assertEquals("GRANTED", jdbc.queryForObject(dept, String.class, admin, target, 5L, management, "Transfer"));
            assertEquals("DENIED", jdbc.queryForObject(job, String.class, admin, target, 6L, "ORG_ADMIN", "No privileged authority"));
            assertEquals("GRANTED", jdbc.queryForObject(job, String.class, system, target, 6L, "ORG_ADMIN", "Appoint"));
            assertTrue(flag(connection, roleExists, target, "ORG_ADMIN"));
            assertEquals("GRANTED", jdbc.queryForObject(job, String.class, system, target, 7L, "NONE", "Remove appointment"));
            assertTrue(flag(connection, "SELECT public.epms_employee_initial_access_restricted(?)", target));
        }
    }

    @Test
    void bootstrapCreatesCanonicalJobAndKeepsPrivateHelperInaccessible() throws SQLException {
        try (Connection connection = connect()) {
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.employee_job_assignments j JOIN "
                    + "public.departments d USING(department_id) WHERE j.user_id=? AND j.job_code='SYSTEM_ADMIN' "
                    + "AND d.department_code='MANAGEMENT')", bootstrapAdmin));
            assertTrue(flag(connection, "SELECT NOT public.epms_employee_initial_access_restricted(?)", bootstrapAdmin));
            assertTrue(flag(connection, "SELECT NOT has_function_privilege('epms_rbac_runtime', "
                    + "'public.epms_employee_job_bootstrap(uuid)', 'EXECUTE')"));
            assertTrue(flag(connection, "SELECT NOT has_function_privilege('epms_bootstrap_runtime', "
                    + "'public.epms_employee_job_bootstrap(uuid)', 'EXECUTE')"));
        }
    }

    @Test
    void assistantCanPrepareOnlyAssignedProjectAndManagerMustApproveCurrentDraft() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = user(connection, organizationId, "AssistantAdmin");
            UUID manager = user(connection, organizationId, "AssistantManager");
            UUID assistant = user(connection, organizationId, "AssistantEmployee");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            UUID department = id(connection, "SELECT department_id FROM public.departments WHERE organization_id=? "
                    + "AND department_code='PROJECT_MANAGEMENT'", organizationId);
            JdbcTemplate jdbc = runtimeJdbc();
            String dept = "SELECT public.epms_employee_department_change(?,?,?,?,?)";
            String job = "SELECT public.epms_employee_job_change(?,?,?,?,?)";
            assertEquals("GRANTED", jdbc.queryForObject(dept, String.class, admin, manager, 0L, department, "Department"));
            assertEquals("GRANTED", jdbc.queryForObject(job, String.class, admin, manager, 1L, "PROJECT_MANAGER", "Manager"));
            assertEquals("GRANTED", jdbc.queryForObject(dept, String.class, admin, assistant, 0L, department, "Department"));
            assertEquals("GRANTED", jdbc.queryForObject(job, String.class, admin, assistant, 1L,
                    "PROJECT_MANAGEMENT_ASSISTANT", "Assistant"));
            UUID project = jdbc.queryForObject("SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)",
                    UUID.class, manager, "CREATE", null, null, "Assistant project", null, null, null, null);
            assertNotNull(project);
            verifyWorkspaceDraftDiscovery(jdbc, manager, project);
            Long version = jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)", Long.class,
                    admin, "APPOINT_PM", project, 0L, manager, "Appointment");
            verifyWorkspaceDraftDiscovery(jdbc, manager, project);
            assertNotNull(version);
            String read = "SELECT public.epms_project_assistant_read(?,?)";
            String assign = "SELECT public.epms_project_assistant_assign(?,?,?,?,?)";
            String propose = "SELECT public.epms_project_assistant_propose(?,?,?,?,?,?,?)";
            String decide = "SELECT public.epms_project_assistant_decide(?,?,?,?,?)";
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(read, String.class, assistant, project));
            verifyAssistantDirectory(jdbc, assistant, project, false);
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(assign, UUID.class,
                    assistant, project, assistant, true, "Self assignment"));
            assertNotNull(jdbc.queryForObject(assign, UUID.class, manager, project, assistant, true, "Explicit scope"));
            assertTrue(jdbc.queryForObject(read, String.class, assistant, project).contains("Assistant project"));
            assertEquals(Boolean.TRUE, jdbc.queryForObject("""
                    SELECT d->'taskCompletion'='null'::jsonb AND d->'taskStatusCounts'='{}'::jsonb
                      FROM (SELECT public.epms_project_assistant_read(?,?)::jsonb d) scoped
                    """, Boolean.class, assistant, project));
            verifyAssistantDirectory(jdbc, assistant, project, true);
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(read, String.class, assistant, UUID.randomUUID()));
            UUID proposal = jdbc.queryForObject(propose, UUID.class, assistant, project, version,
                    "Proposed name", "Draft", null, null);
            assertNotNull(proposal);
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.projects WHERE project_id=? AND name='Assistant project')", project));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(decide, UUID.class,
                    assistant, project, proposal, true, "Self approval"));
            assertEquals(proposal, jdbc.queryForObject(decide, UUID.class, manager, project, proposal, true, "Reviewed"));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.projects WHERE project_id=? AND name='Proposed name')", project));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(decide, UUID.class,
                    manager, project, proposal, true, "Duplicate approval"));
            assertNotNull(jdbc.queryForObject(assign, UUID.class, manager, project, assistant, false, "Remove scope"));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(read, String.class, assistant, project));
            verifyAssistantDirectory(jdbc, assistant, project, false);
            assertTrue(flag(connection, "SELECT NOT has_table_privilege('epms_rbac_runtime', "
                    + "'public.project_assistant_draft_proposals', 'SELECT')"));
        }
    }

    private static void verifyWorkspaceDraftDiscovery(JdbcTemplate jdbc, UUID manager, UUID project) {
        String portfolio = jdbc.queryForObject("SELECT public.epms_project_portfolio(?,?,?,?,?,?,?,?,?,?)",
                String.class, manager, "SEARCH", "Assistant project", "PENDING_SETUP", null, null,
                null, "NAME", 50, 0);
        assertNotNull(portfolio);
        assertTrue(portfolio.contains(project.toString()));
        String overview = jdbc.queryForObject("SELECT public.epms_project_workspace_overview(?,?)",
                String.class, manager, project);
        assertNotNull(overview);
        assertTrue(overview.contains("\"canReadDraft\": true"));
        assertTrue(overview.contains("\"canEditDraft\": true"));
        assertTrue(overview.contains("\"canReadOperational\": false"));
        String capabilities = jdbc.queryForObject("SELECT public.epms_project_workspace_capabilities(?)",
                String.class, manager);
        assertNotNull(capabilities);
        assertTrue(capabilities.contains("\"canCreate\": true"));
    }

    private static void verifyAssistantDirectory(JdbcTemplate jdbc, UUID assistant, UUID project, boolean visible) {
        String directory = jdbc.queryForObject("SELECT public.epms_project_assistant_directory(?,?,?)",
                String.class, assistant, 50, 0);
        assertNotNull(directory);
        assertEquals(visible, directory.contains(project.toString()));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                "SELECT public.epms_project_workspace_overview(?,?)", String.class, assistant, project));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                "SELECT public.epms_project_assistant_directory(?,?,?)", String.class, assistant, 101, 0));
    }

    @Test
    void permanentAccountDeactivationClearsJobAndRestorationDoesNotRestoreAuthority() throws SQLException {
        try (Connection connection = connect()) {
            UUID system = user(connection, organizationId, "LifecycleSystem");
            UUID admin = user(connection, organizationId, "LifecycleOrg");
            UUID employee = user(connection, organizationId, "LifecycleViewer");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='SYSTEM_ADMIN'", system);
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            UUID department = id(connection, "SELECT department_id FROM public.departments WHERE organization_id=? "
                    + "AND department_code='PROJECT_MANAGEMENT'", organizationId);
            JdbcTemplate jdbc = runtimeJdbc();
            assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_department_change(?,?,?,?,?)",
                    String.class, admin, employee, 0L, department, "Department"));
            assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_job_change(?,?,?,?,?)",
                    String.class, admin, employee, 1L, "VIEWER", "Viewer"));
            String account = "SELECT public.epms_employee_account_restore(?,?,?,?,?,?)";
            assertEquals("APPLIED", jdbc.queryForObject(account, String.class, system, employee, 2L,
                    "DEACTIVATE_ACCESS", false, "Disable access"));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.users WHERE user_id=? AND department_id=? "
                    + "AND NOT is_active AND job_title IS NULL)", employee, department));
            assertTrue(flag(connection, "SELECT public.epms_employee_job_code(?) IS NULL", employee));
            long version = ((Number) scalar(connection, "SELECT version FROM public.users WHERE user_id=?", employee)).longValue();
            assertEquals("APPLIED", jdbc.queryForObject(account, String.class, system, employee, version,
                    "RESTORE_ACCESS", false, "Restore baseline only"));
            assertTrue(flag(connection, "SELECT public.epms_employee_initial_access_restricted(?)", employee));
            assertTrue(flag(connection, "SELECT public.epms_employee_job_code(?) IS NULL", employee));
        }
    }

    @Test
    void systemAdministratorRetainsOperationalAppointmentAuthority() throws SQLException {
        try (Connection connection = connect()) {
            UUID employee = user(connection, organizationId, "SystemOperationalAppointment");
            UUID department = id(connection, "SELECT department_id FROM public.departments WHERE organization_id=? "
                    + "AND department_code='PROJECT_MANAGEMENT'", organizationId);
            JdbcTemplate jdbc = runtimeJdbc();
            assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_department_change(?,?,?,?,?)",
                    String.class, bootstrapAdmin, employee, 0L, department, "Department only"));
            assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_job_change(?,?,?,?,?)",
                    String.class, bootstrapAdmin, employee, 1L, "VIEWER", "Read only"));
            assertTrue(flag(connection, "SELECT public.epms_employee_job_code(?)='VIEWER'", employee));
            assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_job_change(?,?,?,?,?)",
                    String.class, bootstrapAdmin, employee, 2L, "NONE", "Remove appointment"));
            assertTrue(flag(connection, "SELECT public.epms_employee_initial_access_restricted(?)", employee));
        }
    }

    @Test
    void departmentPoolCannotJoinTeamButEligibleMemberCanJoinTwoTeams() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = user(connection, organizationId, "MultiTeamAdmin");
            UUID employee = user(connection, organizationId, "MultiTeamMember");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            UUID department = id(connection, "SELECT department_id FROM public.departments WHERE organization_id=? "
                    + "AND department_code='PROJECT_MANAGEMENT'", organizationId);
            JdbcTemplate jdbc = runtimeJdbc();
            assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_department_change(?,?,?,?,?)",
                    String.class, admin, employee, 0L, department, "Department"));
            UUID alpha = jdbc.queryForObject("SELECT public.epms_team_command_create(?,?,?,?,?)", UUID.class,
                    admin, "Alpha Job Test", null, false, "First team");
            UUID qa = jdbc.queryForObject("SELECT public.epms_team_command_create(?,?,?,?,?)", UUID.class,
                    admin, "QA Job Test", null, false, "Second team");
            String join = "SELECT public.epms_team_command_join_member(?,?,?,?)";
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(join, UUID.class, admin, alpha, employee, "Pool"));
            assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_job_change(?,?,?,?,?)",
                    String.class, admin, employee, 1L, "MEMBER", "Team Member"));
            assertNotNull(jdbc.queryForObject(join, UUID.class, admin, alpha, employee, "First membership"));
            assertNotNull(jdbc.queryForObject(join, UUID.class, admin, qa, employee, "Second membership"));
            assertTrue(flag(connection, "SELECT count(*)=2 FROM public.team_memberships WHERE user_id=? AND left_at IS NULL", employee));
        }
    }

    @Test
    void managerTeamsAreScopedReusableAndCannotArchiveOpenProjectParticipations() throws SQLException {
        try (Connection c = connect()) {
            UUID org = organizationId;
            JdbcTemplate jdbc = runtimeJdbc();
            UUID admin = operationalFixture(c, org, "TeamScopeAdmin", "ORG_ADMIN", "ORG_ADMIN");
            UUID pm = operationalFixture(c, org, "TeamScopeManager", "PROJECT_MANAGER", "PROJECT_MANAGER");
            UUID outsider = operationalFixture(c, org, "OtherManager", "PROJECT_MANAGER", "PROJECT_MANAGER");
            UUID leader = operationalFixture(c, org, "ScopedLeader", "TEAM_LEAD", "MEMBER");
            UUID member = operationalFixture(c, org, "ScopedMember", "MEMBER", "MEMBER");
            UUID team = createTeam(jdbc, pm, "Reusable engineering team");
            UUID otherTeam = createTeam(jdbc, pm, "Independent testing team");
            assertTrue(flag(c, "SELECT count(*)=1 FROM public.project_team_classifications "
                    + "WHERE team_id=? AND team_function_code='DEVELOPMENT' AND ended_at IS NULL", team));
            assertThrows(DataAccessException.class, () -> joinTeam(jdbc, outsider, team, member));
            String update = "SELECT public.epms_team_command_update_profile(?,?,?,?,?,?,?)";
            assertEquals(1L, jdbc.queryForObject(update, Long.class, pm, team, 0L,
                    "Reusable engineering group", null, false, "Authorized rename"));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(update, Long.class,
                    outsider, team, 1L, "Unauthorized rename", null, false, "Denied"));
            UUID leaderMember = joinTeam(jdbc, pm, team, leader);
            UUID otherLeaderMember = joinTeam(jdbc, pm, otherTeam, leader);
            String leadership = "SELECT public.epms_team_command_assign_permanent(?,?,?,?)";
            assertNotNull(jdbc.queryForObject(leadership, UUID.class, pm, team, leaderMember, "Assign leader"));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(leadership, UUID.class,
                    pm, otherTeam, otherLeaderMember, "Second leadership forbidden"));
            UUID firstMember = joinTeam(jdbc, pm, team, member);
            joinTeam(jdbc, pm, otherTeam, member);
            String transition = "SELECT public.epms_team_command_transition(?,?,?,?)";
            assertNotNull(jdbc.queryForObject(transition, UUID.class, pm, team, "ACTIVE", "Activate"));
            UUID firstProject = managerProject(jdbc, admin, pm, "Northern infrastructure");
            UUID secondProject = managerProject(jdbc, admin, pm, "Southern integration");
            assertEquals(2L, jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)",
                    Long.class, pm, "ALLOCATE_TEAM", firstProject, 1L, team, "Reuse first"));
            assertEquals(2L, jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)",
                    Long.class, pm, "ALLOCATE_TEAM", secondProject, 1L, team, "Reuse second"));
            assertTrue(flag(c, "SELECT count(*)=2 FROM public.project_team_participations WHERE team_id=? "
                    + "AND ended_at IS NULL", team));
            assertTrue(flag(c, "SELECT count(*)=2 FROM public.project_management_assignments WHERE user_id=? "
                    + "AND ended_at IS NULL AND project_id IS NOT NULL", pm));
            UUID outsideProject = managerProject(jdbc, admin, outsider, "External systems migration");
            assertEquals(2L, jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)",
                    Long.class, outsider, "ALLOCATE_TEAM", outsideProject, 1L, team, "Shared across managers"));
            assertThrows(DataAccessException.class, () -> joinTeam(jdbc, pm, team, pm));
            UUID externalLink = id(c, "SELECT participation_id FROM public.project_team_participations "
                    + "WHERE project_id=? AND team_id=? AND ended_at IS NULL", outsideProject, team);
            String remove = "SELECT public.epms_project_change_team(?,?,?,?,?,?,?,?)";
            assertEquals(3L, jdbc.queryForObject(remove, Long.class, outsider, outsideProject, "REMOVE_TEAM",
                    2L, externalLink, null, "OTHER", "End external use"));
            assertNull(jdbc.queryForObject("SELECT public.epms_team_command_join_member(?,?,?,?)", UUID.class,
                    pm, team, pm, "Conflict with managed projects"));
            jdbc.queryForObject("SELECT public.epms_team_command_leave_member(?,?,?,?,?,?)", Object.class,
                    pm, team, firstMember, "ADMINISTRATIVE", "OTHER", "Only this membership");
            assertTrue(flag(c, "SELECT count(*)=1 FROM public.team_memberships WHERE user_id=? AND left_at IS NULL", member));
            assertTrue(flag(c, "SELECT count(*)=1 FROM public.team_memberships WHERE team_membership_id=? "
                    + "AND left_at IS NOT NULL", firstMember));
            UUID firstLink = id(c, "SELECT participation_id FROM public.project_team_participations "
                    + "WHERE project_id=? AND team_id=? AND ended_at IS NULL", firstProject, team);
            assertEquals(3L, jdbc.queryForObject(remove, Long.class, pm, firstProject, "REMOVE_TEAM",
                    2L, firstLink, null, "OTHER", "End first use only"));
            assertTrue(flag(c, "SELECT count(*)=1 FROM public.project_team_participations WHERE team_id=? "
                    + "AND ended_at IS NULL", team));
            assertTrue(flag(c, "SELECT ended_at IS NOT NULL FROM public.project_team_participations "
                    + "WHERE participation_id=?", firstLink));
            jdbc.queryForObject(transition, UUID.class, pm, team, "INACTIVE", "Deactivate for archival review");
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(transition, UUID.class,
                    admin, team, "ARCHIVED", "Still used by projects"));
            assertTrue(flag(c, "SELECT NOT is_archived FROM public.teams WHERE team_id=?", team));
            assertTrue(flag(c, "SELECT count(*)=1 FROM public.project_team_participations WHERE team_id=? "
                    + "AND ended_at IS NULL", team));
            assertNotNull(jdbc.queryForObject(transition, UUID.class, pm, otherTeam, "ARCHIVED", "Unused team"));
            assertTrue(flag(c, "SELECT is_archived FROM public.teams WHERE team_id=?", otherTeam));
            assertTrue(flag(c, "SELECT count(*)=1 FROM public.team_memberships WHERE user_id=? AND team_id=? "
                    + "AND left_at IS NULL", leader, team));
        }
    }

    @Test
    void padTeamCreationRequiresIndependentClassificationAndRejectsDevelopmentAuthority() throws SQLException {
        try (Connection c = connect()) {
            UUID org = organizationId;
            JdbcTemplate jdbc = runtimeJdbc();
            UUID admin = operationalFixture(c, org, "PadScopeAdmin", "ORG_ADMIN", "ORG_ADMIN");
            UUID pm = operationalFixture(c, org, "PadScopePm", "PROJECT_MANAGER", "PROJECT_MANAGER");
            UUID pad = operationalFixture(c, org, "PadScopeManager", "PAD_MANAGER", null);
            UUID employee = operationalFixture(c, org, "PadScopeMember", "PAD_TEAM_MEMBER", "MEMBER");
            UUID devMember = operationalFixture(c, org, "DevScopeMember", "MEMBER", "MEMBER");
            assertThrows(DataAccessException.class, () -> createTeam(jdbc, pad, "Unappointed PAD"));
            UUID project = managerProject(jdbc, admin, pm, "PAD appointment project");
            assertEquals(2L, jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)",
                    Long.class, admin, "APPOINT_PAD", project, 1L, pad, "Independent appointment"));
            UUID development = createTeam(jdbc, pm, "Development scope only");
            UUID review = createTeam(jdbc, pad, "Independent review scope");
            assertTrue(flag(c, "SELECT count(*)=0 FROM public.project_team_classifications WHERE team_id=?", review));
            assertThrows(DataAccessException.class, () -> joinTeam(jdbc, pad, review, employee));
            assertThrows(DataAccessException.class, () -> joinTeam(jdbc, admin, review, employee));
            UUID padSection = id(c, "SELECT section_id FROM public.project_organizational_sections "
                    + "WHERE organization_id=? AND operational_function_code='PROJECT_ASSURANCE_DELIVERY'", org);
            UUID pmSection = id(c, "SELECT section_id FROM public.project_organizational_sections "
                    + "WHERE organization_id=? AND operational_function_code='PROJECT_MANAGEMENT'", org);
            String classify = "SELECT public.epms_project_command_team_classification_audited(?,?,?,?,?,?)";
            assertNull(jdbc.queryForObject(classify, UUID.class,
                    pad, review, padSection, "REVIEW", -1L, "No self approval"));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(classify, UUID.class,
                    admin, review, pmSection, "DEVELOPMENT", -1L, "Wrong requested function"));
            assertNotNull(jdbc.queryForObject(classify, UUID.class,
                    admin, review, padSection, "REVIEW", -1L, "Independent approval"));
            assertNotNull(joinTeam(jdbc, pad, review, employee));
            assertThrows(DataAccessException.class, () -> joinTeam(jdbc, pad, review, devMember));
            assertThrows(DataAccessException.class, () -> joinTeam(jdbc, pad, development, employee));
            assertThrows(DataAccessException.class, () -> joinTeam(jdbc, pm, review, employee));
            assertTrue(flag(c, "SELECT NOT has_function_privilege('epms_rbac_runtime', "
                    + "'public.epms_team_manager_scope(uuid,uuid,boolean)', 'EXECUTE')"));
        }
    }

    @Test
    void teamClassificationCannotBypassCanonicalMembershipEligibility() throws SQLException {
        try (Connection c = connect()) {
            UUID org = organizationId;
            JdbcTemplate jdbc = runtimeJdbc();
            UUID admin = operationalFixture(c, org, "ClassificationAdmin", "ORG_ADMIN", "ORG_ADMIN");
            UUID member = operationalFixture(c, org, "ClassificationMember", "MEMBER", "MEMBER");
            UUID team = createTeam(jdbc, admin, "Legacy unclassified team");
            joinTeam(jdbc, admin, team, member);
            UUID section = id(c, "SELECT section_id FROM public.project_organizational_sections "
                    + "WHERE organization_id=? AND operational_function_code='PROJECT_ASSURANCE_DELIVERY'", org);
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                    "SELECT public.epms_project_command_team_classification_audited(?,?,?,?,?,?)", UUID.class,
                    admin, team, section, "REVIEW", -1L, "Incompatible member"));
            assertTrue(flag(c, "SELECT count(*)=0 FROM public.project_team_classifications WHERE team_id=?", team));
            assertTrue(flag(c, "SELECT count(*)=1 FROM public.team_memberships WHERE team_id=? AND left_at IS NULL", team));
        }
    }

    private static UUID operationalFixture(Connection c, UUID org, String name, String job, String role)
            throws SQLException {
        UUID employee = user(c, org, name);
        EmployeeJobFixture.seed(c, employee, job);
        if (role != null) {
            execute(c, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code=?", employee, role);
        }
        return employee;
    }

    private static UUID createTeam(JdbcTemplate jdbc, UUID actor, String name) {
        return jdbc.queryForObject("SELECT public.epms_team_command_create(?,?,?,?,?)", UUID.class,
                actor, name, null, false, "Create team");
    }

    private static UUID joinTeam(JdbcTemplate jdbc, UUID actor, UUID team, UUID employee) {
        return jdbc.queryForObject("SELECT public.epms_team_command_join_member(?,?,?,?)", UUID.class,
                actor, team, employee, "Assign member");
    }

    private static UUID managerProject(JdbcTemplate jdbc, UUID admin, UUID manager, String name) {
        UUID project = jdbc.queryForObject("SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)",
                UUID.class, manager, "CREATE", null, null, name, null, null, null, null);
        assertNotNull(project);
        assertEquals(1L, jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)",
                Long.class, admin, "APPOINT_PM", project, 0L, manager, "Appoint manager"));
        return project;
    }

    @Test
    void externalStakeholderEnrollmentAndRevocationRemainSeparate() throws SQLException {
        try (Connection c = connect()) {
            UUID admin = user(c, organizationId, "StakeholderAdmin");
            UUID member = user(c, organizationId, "StakeholderDenied");
            UUID management = id(c, "SELECT department_id FROM public.departments WHERE organization_id=? "
                    + "AND department_code='MANAGEMENT'", organizationId);
            execute(c, "UPDATE public.users SET department_id=? WHERE user_id=?", management, admin);
            execute(c, "INSERT INTO public.employee_job_assignments(user_id,organization_id,department_id,job_code) "
                    + "VALUES (?,?,?,'ORG_ADMIN')", admin, organizationId, management);
            execute(c, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            JdbcTemplate jdbc = runtimeJdbc();
            String command = "SELECT public.epms_stakeholder_enroll(?,?,?,?,?,?,?)";
            String email = UUID.randomUUID() + "@agency.example.invalid";
            String hash = "$argon2id$v=19$m=65536,t=3,p=1$abcdefghijklmnopqrstuv$abcdefghijklmnopqrstuvwxyz";
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(command, UUID.class,
                    member, "Agency", "Representative", email, "Receiving Agency", "Fixture", hash));
            UUID external = jdbc.queryForObject(command, UUID.class,
                    admin, "Agency", "Representative", email, "Receiving Agency", "Fixture", hash);
            assertNotNull(external);
            assertTrue(flag(c, "SELECT EXISTS(SELECT 1 FROM public.users u JOIN public.account_types a "
                    + "USING(account_type_id) WHERE u.user_id=? AND a.code='EXTERNAL_STAKEHOLDER' "
                    + "AND a.is_active AND u.is_active AND u.department_id IS NULL)", external));
            assertTrue(flag(c, "SELECT must_change_password FROM public.user_credentials WHERE user_id=?", external));
            assertTrue(flag(c, "SELECT NOT EXISTS(SELECT 1 FROM public.employee_job_assignments WHERE user_id=?)",
                    external));
            assertThrows(SQLException.class, () -> execute(c, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='VIEWER'", external));
            String projectsQuery = "SELECT public.epms_stakeholder_projects(?,20,0)";
            assertTrue(jdbc.queryForObject(projectsQuery, String.class, external).contains("\"total\": 0"));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(projectsQuery, String.class, member));
            assertEquals("{\"deactivated\":true}", jdbc.queryForObject(
                    "SELECT public.epms_stakeholder_deactivate(?,?,?,?)", String.class,
                    admin, external, 0L, "End access"));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(projectsQuery, String.class, external));
        }
    }

    @Test
    void externalStakeholderDirectoryAndSecurityLiftRespectScope() throws SQLException {
        try (Connection c = connect()) {
            UUID admin = user(c, organizationId, "DirectoryAdmin");
            UUID system = user(c, organizationId, "DirectorySystem");
            UUID manager = user(c, organizationId, "DirectorySecurity");
            UUID management = id(c, "SELECT department_id FROM public.departments WHERE organization_id=? "
                    + "AND department_code='MANAGEMENT'", organizationId);
            execute(c, "UPDATE public.users SET department_id=? WHERE user_id=?", management, admin);
            execute(c, "INSERT INTO public.employee_job_assignments(user_id,organization_id,department_id,job_code) "
                    + "VALUES (?,?,?,'ORG_ADMIN')", admin, organizationId, management);
            execute(c, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            execute(c, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='SYSTEM_ADMIN'", system);
            UUID cyber = id(c, "SELECT department_id FROM public.departments WHERE organization_id=? "
                    + "AND department_code='CYBERSECURITY'", organizationId);
            execute(c, "UPDATE public.users SET department_id=? WHERE user_id=?", cyber, manager);
            JdbcTemplate jdbc = runtimeJdbc();
            assertEquals("GRANTED", jdbc.queryForObject(
                    "SELECT public.epms_employee_security_position_change(?,?,?,?,?)", String.class,
                    system, manager, 0L, "CYBERSECURITY_MANAGER", "Fixture appointment"));
            String enroll = "SELECT public.epms_stakeholder_enroll(?,?,?,?,?,?,?)";
            String hash = "$argon2id$v=19$m=65536,t=3,p=1$abcdefghijklmnopqrstuv$abcdefghijklmnopqrstuvwxyz";
            String agency = "Harbor R2 " + UUID.randomUUID();
            UUID jordan = jdbc.queryForObject(enroll, UUID.class, admin, "Jordan", "Ellis",
                    UUID.randomUUID() + "@example.invalid", agency, "Fixture", hash);
            UUID casey = jdbc.queryForObject(enroll, UUID.class, admin, "Casey", "Bennett",
                    UUID.randomUUID() + "@example.invalid", agency, "Fixture", hash);
            String directory = "SELECT public.epms_stakeholder_directory(?,?,?,?,?)";
            String page = jdbc.queryForObject(directory, String.class, admin, "", 1, 0, agency);
            assertNotNull(page);
            assertTrue(page.contains(casey.toString()) && !page.contains(jordan.toString()));
            assertTrue(page.contains("\"total\": 2") && page.contains(agency));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(directory, String.class,
                    jordan, "", 20, 0, agency));
            String restriction = "SELECT public.epms_employee_security_restriction_change(?,?,?,?,?)";
            assertEquals("APPLIED", jdbc.queryForObject(restriction, String.class,
                    manager, jordan, 0L, "IMPOSE", "Fixture restriction"));
            assertEquals("DENIED", jdbc.queryForObject(restriction, String.class,
                    admin, jordan, 1L, "LIFT", "Unauthorized lift"));
            assertEquals("APPLIED", jdbc.queryForObject(restriction, String.class,
                    manager, jordan, 1L, "LIFT", "Fixture resolution"));
            assertTrue(flag(c, "SELECT is_active AND NOT security_restricted FROM public.users WHERE user_id=?",
                    jordan));
            assertEquals("APPLIED", jdbc.queryForObject(restriction, String.class,
                    manager, jordan, 2L, "IMPOSE", "Fixture restriction"));
            jdbc.queryForObject("SELECT public.epms_stakeholder_deactivate(?,?,?,?)", String.class,
                    admin, jordan, 3L, "Independent deactivation");
            assertEquals("APPLIED", jdbc.queryForObject(restriction, String.class,
                    manager, jordan, 4L, "LIFT", "Fixture resolution"));
            assertTrue(flag(c, "SELECT NOT is_active AND NOT security_restricted FROM public.users WHERE user_id=?",
                    jordan));
        }
    }

    @Test
    void restrictedApplicationCanEvaluateInitialAccessWithoutExposingInternalHelper() throws SQLException {
        try (Connection c = connect()) {
            UUID unassigned = user(c, organizationId, "InitialAccessRestricted");
            assertTrue(flag(c, """
                    SELECT prosecdef AND pg_get_userbyid(proowner)='epms_rbac_function_owner'
                     AND proconfig @> ARRAY['search_path=pg_catalog']
                    FROM pg_proc WHERE oid=to_regprocedure('public.epms_employee_initial_access_restricted(uuid)')
                    """));
            execute(c, "SET ROLE epms_app");
            assertTrue(flag(c, "SELECT current_user='epms_app'"));
            assertTrue(flag(c, "SELECT NOT public.epms_employee_initial_access_restricted(?)", bootstrapAdmin));
            assertTrue(flag(c, "SELECT public.epms_employee_initial_access_restricted(?)", unassigned));
            assertTrue(flag(c, """
                    SELECT NOT has_function_privilege(current_user,
                     'public.epms_project_recipient_eligible(uuid,uuid)','EXECUTE')
                     AND NOT has_table_privilege(current_user,'public.users','INSERT,UPDATE,DELETE')
                    """));
            assertTrue(flag(c, """
                    SELECT bool_and(has_table_privilege(current_user,t.name,'SELECT'))
                    FROM (VALUES ('public.users'),('public.organizations'),
                      ('public.account_types'),('public.departments')) t(name)
                    """));
            execute(c, "RESET ROLE");
            assertNotNull(runtimeJdbc().queryForObject(
                    "SELECT public.epms_employee_action_inbox(?,?)", String.class, bootstrapAdmin, 0));
        }
    }

    private static Connection connect() throws SQLException {
        return DriverManager.getConnection(postgres.getJdbcUrl(), postgres.getUsername(), postgres.getPassword());
    }

    private static UUID user(Connection c, UUID org, String name) throws SQLException {
        return id(c, """
                INSERT INTO public.users(organization_id,account_type_id,first_name,last_name,email)
                SELECT ?,account_type_id,?,'Test',? FROM public.account_types WHERE code='HUMAN'
                RETURNING user_id
                """, org, name, name + UUID.randomUUID() + "@example.invalid");
    }

    private static UUID id(Connection c, String sql, Object... args) throws SQLException {
        UUID result = (UUID) scalar(c, sql, args);
        assertNotNull(result);
        return result;
    }

    private static void execute(Connection c, String sql, Object... args) throws SQLException {
        try (PreparedStatement p = bind(c, sql, args)) {
            p.execute();
        }
    }

    private static boolean flag(Connection c, String sql, Object... args) throws SQLException {
        return Boolean.TRUE.equals(scalar(c, sql, args));
    }

    private static PreparedStatement bind(Connection c, String sql, Object... args) throws SQLException {
        PreparedStatement statement = c.prepareStatement(sql);
        try {
            for (int i = 0; i < args.length; i++) {
                statement.setObject(i + 1, args[i]);
            }
            return statement;
        } catch (SQLException exception) {
            statement.close();
            throw exception;
        }
    }

    private static Object scalar(Connection c, String sql, Object... args) throws SQLException {
        try (PreparedStatement p = bind(c, sql, args); ResultSet rs = p.executeQuery()) {
            assertTrue(rs.next());
            return rs.getObject(1);
        }
    }

}
