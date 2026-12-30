package com.jamesstevens.epms.user;

import com.jamesstevens.epms.testsupport.EmployeeJobFixture;


import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.jamesstevens.epms.team.repository.TeamCommandRepository;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.UUID;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;

@Testcontainers
class EmployeeOnboardingIntegrationTest {
    @Container
    static PostgreSQLContainer postgres = new PostgreSQLContainer("postgres:18")
            .withInitScript("rbac-test-db-init.sql");

    private static String runtimePassword;
    private static UUID organizationId;

    @BeforeAll
    static void migrate() throws SQLException {
        Flyway flyway = Flyway.configure()
                .dataSource(postgres.getJdbcUrl(), postgres.getUsername(), postgres.getPassword())
                .locations("classpath:db/migration").load();
        flyway.migrate();
        flyway.validate();
        runtimePassword = UUID.randomUUID().toString();
        try (Connection c = connect()) {
            execute(c, "ALTER ROLE epms_rbac_runtime PASSWORD '" + runtimePassword + "'");
            organizationId = id(c, "INSERT INTO public.organizations(name) VALUES ('Onboarding test') "
                    + "RETURNING organization_id");
        }
    }

    private static JdbcTemplate runtimeJdbc() {
        return new JdbcTemplate(new DriverManagerDataSource(postgres.getJdbcUrl(),
                "epms_rbac_runtime", runtimePassword));
    }

    private static final String HASH = "$argon2id$v=19$m=65536,t=3,p=1$Zml4dHVyZXNhbHQ$Zml4dHVyZWhhc2g";
    private static final String CREATED = "CREATED:";
    private static final String PRECHECK = "SELECT public.epms_employee_onboarding_preflight(?,?)";
    private static final String OPTIONS = "SELECT public.epms_employee_onboarding_options(?)";

    @Test
    void administratorCreatesAccountPersonnelPhotoInGeneralPool() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "OnboardingAdmin");
            UUID department = id(connection, "SELECT department_id FROM public.departments "
                    + "WHERE organization_id=? AND department_code='PROJECT_MANAGEMENT'", organizationId);
            UUID supervisor = user(connection, organizationId, "OnboardingSupervisor");
            JdbcTemplate jdbc = runtimeJdbc();
            UUID team = new TeamCommandRepository(jdbc).create(admin, "Onboarding Team", null, false, "Fixture");
            assertTrue(jdbc.queryForObject(OPTIONS, String.class, admin).contains(team.toString()));
            String email = uniqueEmail();
            String rejected = onboardingBody(email, "ON-100", department, supervisor, team);
            assertEquals("OFFICIAL_INVALID", onboard(jdbc, admin, rejected, testPhoto()));
            assertNoAccount(connection, email);
            String details = onboardingBody(email, "ON-100", null, supervisor, null);
            String result = onboard(jdbc, admin, details, testPhoto());
            assertTrue(result.startsWith(CREATED), result);
            UUID employee = UUID.fromString(result.substring(CREATED.length()));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.users WHERE user_id=? "
                    + "AND department_id IS NULL AND supervisor_user_id=? AND job_title IS NULL "
                    + "AND employee_number='ON-100')", employee, supervisor));
            assertTrue(flag(connection, "SELECT must_change_password AND password_hash=? "
                    + "FROM public.user_credentials WHERE user_id=?", HASH, employee));
            assertEquals(1L, scalar(connection, "SELECT count(*) FROM public.security_user_roles WHERE user_id=?",
                    employee));
            assertEquals("MEMBER", scalar(connection, "SELECT r.code FROM public.security_user_roles a "
                    + "JOIN public.security_roles r USING(role_id) WHERE a.user_id=?", employee));
            assertTrue(flag(connection, "SELECT middle_name='Ann' AND date_of_birth='1990-01-02'::date "
                    + "AND photo IS NOT NULL FROM public.employee_identity_information WHERE user_id=?", employee));
            assertEquals("01234", scalar(connection, "SELECT details->>'zipCode' "
                    + "FROM public.employee_personal_information "
                    + "WHERE user_id=?", employee));
            assertFalse(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.team_memberships WHERE user_id=? "
                    + "AND team_id=? AND left_at IS NULL)", employee, team));
            assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_department_change(?,?,?,?,?)",
                    String.class, admin, employee, securityVersion(connection, employee), department, "Assign department"));
            assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_job_change(?,?,?,?,?)",
                    String.class, admin, employee, securityVersion(connection, employee), "MEMBER", "Assign job"));
            new TeamCommandRepository(jdbc).joinMember(admin, team, employee, "Assign team separately");
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.team_memberships WHERE user_id=? "
                    + "AND team_id=? AND left_at IS NULL)", employee, team));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.employee_onboarding_history "
                    + "WHERE actor_user_id=? AND target_user_id=? AND outcome='CREATED')", admin, employee));
            assertFalse(flag(connection, "SELECT has_table_privilege('epms_rbac_runtime',"
                    + "'public.employee_onboarding_history','INSERT')"));
            assertThrows(SQLException.class,
                    () -> execute(connection, "DELETE FROM public.employee_onboarding_history"));
            assertEquals("DUPLICATE_EMAIL", onboard(jdbc, admin, details, null));
            assertEquals("DUPLICATE_EMPLOYEE_NUMBER", onboard(jdbc, admin,
                    details.replace(email, uniqueEmail()), null));
        }
    }

    @Test
    void restrictedHrCanCreateOnlyNewMemberAndRevocationIsImmediate() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "OnboardingGrantAdmin");
            UUID hr = user(connection, organizationId, "OnboardingHR");
            UUID outsider = user(connection, organizationId, "OnboardingOutsider");
            JdbcTemplate jdbc = runtimeJdbc();
            String email = uniqueEmail();
            String details = onboardingBody(email, null, null, null, null);
            assertEquals("EMAIL_INVALID",
                    onboard(jdbc, admin, details.replace(email, "browser-onboard3@example"), null));
            assertNoAccount(connection, "browser-onboard3@example");
            assertNull(jdbc.queryForObject(OPTIONS, String.class, outsider));
            assertEquals("DENIED", onboard(jdbc, outsider, details, null));
            assertEquals("DENIED", jdbc.queryForObject(PRECHECK, String.class, outsider, null));
            grantOrganizationAdministration(connection, admin);
            prepareDepartment(connection, jdbc, admin, hr, "HUMAN_RESOURCES");
            assertEquals("GRANTED", appoint(connection, jdbc, admin, hr, "HR_GENERALIST"));
            assertEquals("false", jdbc.queryForObject("SELECT public.epms_employee_can_provision(?)",
                    String.class, hr));
            assertTrue(jdbc.queryForObject(OPTIONS, String.class, hr).contains("\"teamAssignmentAllowed\": false"));
            String result = onboard(jdbc, hr, details, null);
            assertTrue(result.startsWith(CREATED), result);
            UUID employee = UUID.fromString(result.substring(CREATED.length()));
            assertEquals("MEMBER", scalar(connection, "SELECT r.code FROM public.security_user_roles a "
                    + "JOIN public.security_roles r USING(role_id) WHERE a.user_id=?", employee));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.security_role_assignment_history "
                    + "WHERE target_user_id=? AND actor_user_id=? AND action='GRANT')", employee, hr));
            UUID team = new TeamCommandRepository(jdbc).create(admin, "HR restricted Team", null, false, "Fixture");
            String deniedEmail = uniqueEmail();
            assertEquals("OFFICIAL_INVALID", onboard(jdbc, hr, onboardingBody(deniedEmail, null, null, null, team), null));
            assertNoAccount(connection, deniedEmail);
            assertEquals("INVALID", onboard(jdbc, hr, onboardingBody(deniedEmail, null, null, null, null)
                    .replace("\"teamId\":null", "\"role\":\"SYSTEM_ADMIN\",\"teamId\":null"), null));
            assertEquals("GRANTED", appoint(connection, jdbc, admin, hr, "NONE"));
            assertNull(jdbc.queryForObject(OPTIONS, String.class, hr));
            assertEquals("DENIED", onboard(jdbc, hr, onboardingBody(deniedEmail, null, null, null, null), null));
            assertNoAccount(connection, deniedEmail);
        }
    }

    @Test
    void invalidPersonalInformationAndPhotoRollBackEveryBusinessWrite() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "OnboardingRollbackAdmin");
            JdbcTemplate jdbc = runtimeJdbc();
            String email = uniqueEmail();
            String details = onboardingBody(email, "ON-ROLLBACK", null, null, null);
            long before = (Long) scalar(connection, "SELECT count(*) FROM public.user_credentials");
            long rolesBefore = (Long) scalar(connection, "SELECT count(*) FROM public.security_user_roles");
            assertEquals("PERSONAL_INVALID", onboard(jdbc, admin, details.replace("01234", "badzip"), null));
            assertNoAccount(connection, email);
            assertEquals("PHOTO_INVALID", onboard(jdbc, admin, details, new byte[] {1, 2, 3, 4}));
            assertNoAccount(connection, email);
            assertEquals("IDENTITY_INVALID", onboard(jdbc, admin, details.replace("1990-01-02", "2990-01-02"), null));
            assertNoAccount(connection, email);
            assertEquals("OFFICIAL_INVALID", onboard(jdbc, admin,
                    onboardingBody(email, null, UUID.randomUUID(), null, null), null));
            assertEquals("SUPERVISOR_UNAVAILABLE", onboard(jdbc, admin,
                    onboardingBody(email, null, null, UUID.randomUUID(), null), null));
            assertEquals("OFFICIAL_INVALID", onboard(jdbc, admin,
                    onboardingBody(email, null, null, null, UUID.randomUUID()), null));
            assertNoAccount(connection, email);
            assertEquals(before, scalar(connection, "SELECT count(*) FROM public.user_credentials"));
            assertEquals(rolesBefore, scalar(connection, "SELECT count(*) FROM public.security_user_roles"));
            assertEquals(6L, scalar(connection, "SELECT count(*) FROM public.employee_onboarding_history "
                    + "WHERE actor_user_id=? AND target_user_id IS NULL", admin));
            assertEquals("PASSWORD_COMPROMISED", jdbc.queryForObject(PRECHECK, String.class, admin,
                    "PASSWORD_COMPROMISED"));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.employee_onboarding_history "
                    + "WHERE actor_user_id=? AND outcome='PASSWORD_COMPROMISED')", admin));
            assertTrue(onboard(jdbc, admin, details, null).startsWith(CREATED));
        }
    }

    @Test
    void correctionListsAndInboxReturnFiveAtSixRecordBoundary() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "PaginationAdmin");
            UUID employee = user(connection, organizationId, "PaginationEmployee");
            JdbcTemplate jdbc = runtimeJdbc();
            for (int index = 0; index < 6; index++) {
                String body = "{\"field\":\"workPhone\",\"requestedValue\":\"555-010" + index
                        + "\",\"reason\":\"Fixture\"}";
                assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_correction_submit(?,?,?)",
                        String.class, employee, employee, body));
            }
            assertEquals(5, jdbc.queryForObject("SELECT jsonb_array_length("
                    + "public.epms_employee_corrections(?,?,0)::jsonb->'requests')",
                    Integer.class, employee, employee));
            assertEquals(1, jdbc.queryForObject("SELECT jsonb_array_length("
                    + "public.epms_employee_corrections(?,?,5)::jsonb->'requests')",
                    Integer.class, employee, employee));
            assertEquals(6, jdbc.queryForObject(
                    "SELECT (public.epms_employee_corrections(?,?,0)::jsonb->>'total')::int",
                    Integer.class, employee, employee));
            assertEquals(5, jdbc.queryForObject("SELECT jsonb_array_length("
                    + "public.epms_employee_correction_inbox(?,0)::jsonb->'items')", Integer.class, admin));
        }
    }

    @Test
    void dedicatedHrRoleControlsPersonnelAndOrganizationWithMandatoryNotices() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "LifecycleAdmin");
            UUID orgAdmin = user(connection, organizationId, "LifecycleOrgAdmin");
            UUID hr = user(connection, organizationId, "LifecycleHR");
            UUID cyber = user(connection, organizationId, "LifecycleCyber");
            UUID member = user(connection, organizationId, "LifecycleOrdinary");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", orgAdmin);
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='CYBERSECURITY'", cyber);
            JdbcTemplate jdbc = runtimeJdbc();
            assertEquals("DENIED", jdbc.queryForObject("SELECT public.epms_employee_hr_change(?,?,?,?)",
                    String.class, admin, hr, true, "Retired path"));
            prepareDepartment(connection, jdbc, orgAdmin, hr, "HUMAN_RESOURCES");
            assertEquals("GRANTED", appoint(connection, jdbc, orgAdmin, hr, "HR_MANAGER"));
            assertThrows(org.springframework.dao.DataAccessException.class,
                    () -> jdbc.queryForObject("SELECT public.epms_rbac_assign_role(?,?,?,?)", UUID.class,
                            hr, member, "HUMAN_RESOURCES", "Unauthorized"));
            long version = ((Number) scalar(connection, "SELECT version FROM public.organizations "
                    + "WHERE organization_id=?", organizationId)).longValue();
            String update = "SELECT public.epms_organization_profile_v2(?,?,?,?,?,?,?)";
            assertNull(jdbc.queryForObject(update, String.class, hr, true, version,
                    "HR Fixture Organization", "Description", "Fixture rename", false));
            assertNotNull(jdbc.queryForObject(update, String.class, hr, true, version,
                    "HR Fixture Organization", "Description", "Fixture rename", true));
            UUID event = id(connection, "SELECT event_id FROM public.organization_profile_history "
                    + "WHERE actor_user_id=? AND operation='UPDATE' ORDER BY occurred_at DESC LIMIT 1", hr);
            for (UUID recipient : java.util.List.of(admin, orgAdmin, cyber)) {
                String inbox = jdbc.queryForObject("SELECT public.epms_organization_critical_inbox(?,?)",
                        String.class, recipient, 0);
                assertTrue(inbox.contains(event.toString()));
            }
            assertFalse(jdbc.queryForObject("SELECT public.epms_organization_critical_inbox(?,?)",
                    String.class, member, 0).contains(event.toString()));
            assertEquals("DENIED", jdbc.queryForObject("SELECT public.epms_organization_critical_ack(?,?)",
                    String.class, member, event));
            assertEquals("APPLIED", jdbc.queryForObject("SELECT public.epms_organization_critical_ack(?,?)",
                    String.class, cyber, event));
            assertFalse(jdbc.queryForObject("SELECT public.epms_organization_critical_inbox(?,?)",
                    String.class, cyber, 0).contains(event.toString()));
            assertEquals("GRANTED", appoint(connection, jdbc, orgAdmin, hr, "NONE"));
            assertNull(jdbc.queryForObject(OPTIONS, String.class, hr));
            assertThrows(SQLException.class,
                    () -> execute(connection, "DELETE FROM public.organization_critical_acknowledgments"));
        }
    }

    @Test
    void personnelTransitionsAndVerifiedEmailPreserveSecurityBoundaries() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "EmploymentAdmin");
            UUID hr = user(connection, organizationId, "EmploymentHR");
            UUID member = user(connection, organizationId, "EmploymentMember");
            EmployeeJobFixture.seed(connection, member, "MEMBER");
            UUID outsider = user(connection, organizationId, "EmploymentOutsider");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='MEMBER'", member);
            JdbcTemplate jdbc = runtimeJdbc();
            grantOrganizationAdministration(connection, admin);
            prepareDepartment(connection, jdbc, admin, hr, "HUMAN_RESOURCES");
            assertEquals("GRANTED", appoint(connection, jdbc, admin, hr, "HR_MANAGER"));
            TeamCommandRepository teamCommands = new TeamCommandRepository(jdbc);
            UUID team = teamCommands.create(admin, "Employment fixture Team", null, false, "Fixture Team");
            teamCommands.joinMember(admin, team, member, "Fixture membership");
            String transition = "SELECT public.epms_employee_employment_change(?,?,?,?,?,?)";
            long version = ((Number) scalar(connection, "SELECT version FROM public.users WHERE user_id=?",
                    member)).longValue();
            assertEquals("DENIED", jdbc.queryForObject(transition, String.class, outsider, member,
                    version, "SUSPEND", false, "Fixture"));
            assertEquals("APPLIED", jdbc.queryForObject(transition, String.class, hr, member,
                    version, "SUSPEND", false, "Fixture"));
            assertEquals("SUSPENDED", scalar(connection, "SELECT employment_status FROM public.users WHERE user_id=?",
                    member));
            assertFalse(flag(connection, "SELECT is_active FROM public.users WHERE user_id=?", member));
            assertFalse(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.team_memberships "
                    + "WHERE user_id=? AND left_at IS NULL)", member));
            assertNull(scalar(connection, "SELECT public.epms_employee_job_code(?)", member));
            assertTrue(flag(connection, "SELECT department_id IS NOT NULL FROM public.users WHERE user_id=?", member));
            assertFalse(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.security_user_roles "
                    + "WHERE user_id=? AND revoked_at IS NULL)", member));
            version = ((Number) scalar(connection, "SELECT version FROM public.users WHERE user_id=?",
                    member)).longValue();
            assertEquals("APPLIED", jdbc.queryForObject(transition, String.class, hr, member,
                    version, "ACTIVATE", false, "Fixture"));
            assertFalse(flag(connection, "SELECT is_active FROM public.users WHERE user_id=?", member));
            version = ((Number) scalar(connection, "SELECT version FROM public.users WHERE user_id=?",
                    member)).longValue();
            assertEquals("INVALID", jdbc.queryForObject(transition, String.class, admin, member,
                    version, "RESTORE_ACCESS", false, "Fixture"));
            String restore = "SELECT public.epms_employee_account_restore(?,?,?,?,?,?)";
            assertEquals("DENIED", jdbc.queryForObject(restore, String.class, hr, member,
                    version, "RESTORE_ACCESS", false, "Fixture"));
            assertEquals("INVALID", jdbc.queryForObject(restore, String.class, admin, member,
                    version, "SUSPEND", false, "Fixture"));
            assertEquals("APPLIED", jdbc.queryForObject(restore, String.class, admin, member,
                    version, "RESTORE_ACCESS", false, "Fixture"));
            version = ((Number) scalar(connection, "SELECT version FROM public.users WHERE user_id=?",
                    member)).longValue();
            String newEmail = uniqueEmail();
            byte[] digest = new byte[32];
            digest[0] = 9;
            String issued = jdbc.queryForObject("SELECT public.epms_employee_email_request(?,?,?,?,?,?)",
                    String.class, hr, member, version, newEmail, "Verified fixture", digest);
            assertTrue(issued.startsWith("ISSUED:"));
            UUID requestId = UUID.fromString(issued.substring("ISSUED:".length()));
            String confirm = "SELECT public.epms_employee_email_confirm(?,?,?)";
            assertEquals("DENIED", jdbc.queryForObject(confirm, String.class, outsider, requestId, digest));
            assertEquals("INVALID_CODE", jdbc.queryForObject(confirm, String.class, member, requestId, new byte[32]));
            assertEquals("APPLIED", jdbc.queryForObject(confirm, String.class, member, requestId, digest));
            assertEquals(newEmail, scalar(connection, "SELECT email FROM public.users WHERE user_id=?", member));
            assertEquals("DENIED", jdbc.queryForObject(confirm, String.class, member, requestId, digest));
            version = ((Number) scalar(connection, "SELECT version FROM public.users WHERE user_id=?",
                    member)).longValue();
            assertEquals("APPLIED", jdbc.queryForObject(transition, String.class, hr, member,
                    version, "SEPARATE", false, "Fixture separation"));
            assertTrue(flag(connection, "SELECT is_archived FROM public.users WHERE user_id=?", member));
            assertEquals("SEPARATED", scalar(connection, "SELECT employment_status FROM public.users WHERE user_id=?",
                    member));
            assertThrows(SQLException.class,
                    () -> execute(connection, "DELETE FROM public.employee_employment_history"));
        }
    }

    @Test
    void firstSuspensionPersistsBothStatusesAndDatabaseRejectsInvalidActivation() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = user(connection, organizationId, "EmploymentInvariantOrgAdmin");
            UUID employee = user(connection, organizationId, "EmploymentInvariantEmployee");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='MEMBER'", employee);
            JdbcTemplate jdbc = runtimeJdbc();
            String transition = "SELECT public.epms_employee_employment_change(?,?,?,?,?,?)";
            long version = ((Number) scalar(connection, "SELECT version FROM public.users WHERE user_id=?",
                    employee)).longValue();
            assertEquals("APPLIED", jdbc.queryForObject(transition, String.class, admin, employee,
                    version, "SUSPEND", false, "First suspension invariant fixture"));
            assertTrue(flag(connection, "SELECT NOT is_active AND employment_status='SUSPENDED' "
                    + "FROM public.users WHERE user_id=?", employee));
            String directory = jdbc.queryForObject("SELECT public.epms_employee_directory(?,?,?,?)",
                    String.class, admin, "EmploymentInvariantEmployee", 20, 0);
            assertNotNull(directory);
            assertTrue(directory.contains(employee.toString()));
            assertTrue(directory.contains("\"employmentStatus\": \"SUSPENDED\""));
            assertTrue(directory.contains("\"active\": false"));
            assertEquals("23514", assertThrows(SQLException.class, () -> execute(connection,
                    "UPDATE public.users SET is_active=true WHERE user_id=?", employee)).getSQLState());
            long suspendedVersion = ((Number) scalar(connection, "SELECT version FROM public.users WHERE user_id=?",
                    employee)).longValue();
            assertEquals("INVALID", jdbc.queryForObject(transition, String.class, admin, employee,
                    suspendedVersion, "SUSPEND", false, "Repeated suspension fixture"));
            assertEquals("APPLIED", jdbc.queryForObject(transition, String.class, admin, employee,
                    suspendedVersion, "ACTIVATE", false, "Reactivation fixture"));
            assertTrue(flag(connection, "SELECT NOT is_active AND employment_status='ACTIVE' "
                    + "FROM public.users WHERE user_id=?", employee));
            long reactivatedVersion = ((Number) scalar(connection, "SELECT version FROM public.users WHERE user_id=?",
                    employee)).longValue();
            assertEquals("APPLIED", jdbc.queryForObject(transition, String.class, admin, employee,
                    reactivatedVersion, "SEPARATE", false, "Separation invariant fixture"));
            assertTrue(flag(connection, "SELECT NOT is_active AND employment_status='SEPARATED' "
                    + "FROM public.users WHERE user_id=?", employee));
            assertThrows(SQLException.class, () -> execute(connection,
                    "UPDATE public.users SET is_active=true WHERE user_id=?", employee));
            String current = jdbc.queryForObject("SELECT public.epms_employee_directory(?,?,?,?)",
                    String.class, admin, "EmploymentInvariantEmployee", 20, 0);
            String archived = jdbc.queryForObject("SELECT public.epms_employee_archive(?,?,?,?)",
                    String.class, admin, "EmploymentInvariantEmployee", 20, 0);
            assertNotNull(current);
            assertNotNull(archived);
            assertFalse(current.contains(employee.toString()));
            assertTrue(archived.contains(employee.toString()));
            assertNull(jdbc.queryForObject("SELECT public.epms_employee_archive(?,?,?,?)",
                    String.class, employee, "", 20, 0));
        }
    }

    @Test
    void protectedDepartmentAppointmentsDistinguishGeneralistManagerAndOrdinaryTitle() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "DepartmentAdmin");
            grantOrganizationAdministration(connection, admin);
            UUID generalist = user(connection, organizationId, "DepartmentGeneralist");
            UUID target = user(connection, organizationId, "DepartmentTarget");
            JdbcTemplate jdbc = runtimeJdbc();
            execute(connection, "UPDATE public.users SET job_title='Human Resources Manager' WHERE user_id=?", target);
            assertNull(jdbc.queryForObject(OPTIONS, String.class, target));
            assertEquals("DENIED", appoint(connection, jdbc, target, generalist, "HR_MANAGER"));
            assertThrows(org.springframework.dao.DataAccessException.class,
                    () -> jdbc.queryForObject("SELECT public.epms_rbac_assign_role(?,?,?,?)", UUID.class,
                            admin, generalist, "HUMAN_RESOURCES", "Retired role grant"));
            prepareDepartment(connection, jdbc, admin, generalist, "HUMAN_RESOURCES");
            assertEquals("GRANTED", appoint(connection, jdbc, admin, generalist, "HR_GENERALIST"));
            assertTrue(flag(connection, "SELECT public.epms_employee_hr_active(?)", generalist));
            assertFalse(flag(connection, "SELECT public.epms_employee_hr_manager_active(?)", generalist));
            UUID department = id(connection, "SELECT department_id FROM public.users WHERE user_id=?", generalist);
            assertThrows(org.springframework.dao.DataAccessException.class, () -> jdbc.update(
                    "UPDATE public.users SET department_id=? WHERE user_id=?", department, target));
            prepareDepartment(connection, jdbc, admin, target, "HUMAN_RESOURCES");
            assertEquals(department, id(connection, "SELECT department_id FROM public.users WHERE user_id=?", target));
            assertNull(scalar(connection, "SELECT public.epms_employee_job_code(?)", target));
            assertFalse(flag(connection, "SELECT public.epms_employee_hr_active(?)", target));
            assertNull(jdbc.queryForObject(OPTIONS, String.class, target));
            assertEquals("DENIED", appoint(connection, jdbc, generalist, target, "HR_MANAGER"));
            long version = ((Number) scalar(connection, "SELECT version FROM public.organizations WHERE organization_id=?",
                    organizationId)).longValue();
            String update = "SELECT public.epms_organization_profile_v2(?,?,?,?,?,?,?)";
            assertNull(jdbc.queryForObject(update, String.class, generalist, true, version,
                    "Denied HR Generalist Rename", null, "Fixture", true));
            prepareDepartment(connection, jdbc, admin, generalist, "HUMAN_RESOURCES");
            assertEquals("GRANTED", appoint(connection, jdbc, admin, generalist, "HR_MANAGER"));
            assertTrue(flag(connection, "SELECT public.epms_employee_hr_manager_active(?)", generalist));
            assertTrue(jdbc.queryForObject("SELECT public.epms_employee_self(?)", String.class, generalist)
                    .contains("HR_MANAGER"));
            assertFalse(jdbc.queryForObject("SELECT public.epms_employee_self(?)", String.class, generalist)
                    .contains("\"code\": \"HUMAN_RESOURCES\""));
            assertEquals("GRANTED", appoint(connection, jdbc, admin, generalist, "NONE"));
            assertNull(jdbc.queryForObject(OPTIONS, String.class, generalist));
            assertThrows(SQLException.class, () -> execute(connection, "DELETE FROM public.employee_hr_position_history"));
        }
    }

    @Test
    void generalistRequestsRequireIndependentAuthorizedApproval() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "RequestAdmin");
            grantOrganizationAdministration(connection, admin);
            UUID generalist = user(connection, organizationId, "RequestGeneralist");
            UUID manager = user(connection, organizationId, "RequestManager");
            UUID member = user(connection, organizationId, "RequestMember");
            UUID outsider = user(connection, organizationId, "RequestOutsider");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='MEMBER'", member);
            JdbcTemplate jdbc = runtimeJdbc();
            prepareDepartment(connection, jdbc, admin, generalist, "HUMAN_RESOURCES");
            assertEquals("GRANTED", appoint(connection, jdbc, admin, generalist, "HR_GENERALIST"));
            prepareDepartment(connection, jdbc, admin, manager, "HUMAN_RESOURCES");
            assertEquals("GRANTED", appoint(connection, jdbc, admin, manager, "HR_MANAGER"));
            long version = ((Number) scalar(connection, "SELECT version FROM public.users WHERE user_id=?", member)).longValue();
            String submit = "SELECT public.epms_employment_request_submit(?,?,?,?,?,?)";
            String decide = "SELECT public.epms_employment_request_decide(?,?,?,?)";
            String list = "SELECT public.epms_employment_request_list(?)";
            assertEquals("DENIED", jdbc.queryForObject(submit, String.class, outsider, member, version, "SUSPEND", false, "Fixture"));
            assertEquals("DENIED", jdbc.queryForObject("SELECT public.epms_employee_employment_change(?,?,?,?,?,?)", String.class,
                    generalist, member, version, "SUSPEND", false, "Fixture"));
            assertEquals("REQUESTED", jdbc.queryForObject(submit, String.class, generalist, member, version, "SUSPEND", false, "Fixture"));
            assertTrue(flag(connection, "SELECT is_active FROM public.users WHERE user_id=?", member));
            UUID requestId = id(connection, "SELECT request_id FROM public.employee_employment_requests WHERE target_id=?", member);
            assertEquals("CONFLICT", jdbc.queryForObject(submit, String.class, generalist, member, version, "SUSPEND", false, "Fixture"));
            assertNull(jdbc.queryForObject(list, String.class, outsider));
            assertTrue(jdbc.queryForObject(list, String.class, generalist).contains(requestId.toString()));
            assertTrue(jdbc.queryForObject(list, String.class, manager).contains(requestId.toString()));
            String inbox = "SELECT public.epms_employee_action_inbox(?,0)";
            String ack = "SELECT public.epms_employee_action_ack(?,?)";
            assertTrue(jdbc.queryForObject(inbox, String.class, manager).contains(requestId.toString()));
            assertFalse(jdbc.queryForObject(inbox, String.class, outsider).contains(requestId.toString()));
            assertFalse(jdbc.queryForObject(inbox, String.class, generalist).contains(requestId.toString()));
            assertEquals("DENIED", jdbc.queryForObject(ack, String.class, manager, requestId));
            assertEquals("DENIED", jdbc.queryForObject(decide, String.class, generalist, requestId, "APPROVED", "Fixture"));
            assertEquals("DENIED", jdbc.queryForObject(decide, String.class, outsider, requestId, "APPROVED", "Fixture"));
            assertEquals("APPROVED", jdbc.queryForObject(decide, String.class, manager, requestId, "APPROVED", "Fixture"));
            assertFalse(jdbc.queryForObject(inbox, String.class, manager).contains(requestId.toString()));
            assertTrue(jdbc.queryForObject(inbox, String.class, generalist).contains(requestId.toString()));
            assertEquals("GRANTED", jdbc.queryForObject(ack, String.class, generalist, requestId));
            assertFalse(jdbc.queryForObject(inbox, String.class, generalist).contains(requestId.toString()));
            assertEquals("SUSPENDED", scalar(connection, "SELECT employment_status FROM public.users WHERE user_id=?", member));
            assertFalse(flag(connection, "SELECT is_active FROM public.users WHERE user_id=?", member));
            assertEquals("CONFLICT", jdbc.queryForObject(decide, String.class, admin, requestId, "APPROVED", "Fixture"));
            long suspendedVersion = ((Number) scalar(connection, "SELECT version FROM public.users WHERE user_id=?", member)).longValue();
            assertEquals("REQUESTED", jdbc.queryForObject(submit, String.class, generalist, member, suspendedVersion,
                    "ACTIVATE", false, "Fixture"));
            UUID second = id(connection, "SELECT request_id FROM public.employee_employment_requests q WHERE target_id=? "
                    + "AND NOT EXISTS(SELECT 1 FROM public.employee_employment_request_decisions d WHERE d.request_id=q.request_id)", member);
            execute(connection, "UPDATE public.users SET version=version+1 WHERE user_id=?", member);
            assertEquals("STALE", jdbc.queryForObject(decide, String.class, admin, second, "APPROVED", "Fixture"));
            assertEquals("REJECTED", jdbc.queryForObject(decide, String.class, admin, second, "REJECTED", "Stale fixture"));
            assertEquals("SUSPENDED", scalar(connection, "SELECT employment_status FROM public.users WHERE user_id=?", member));
            assertFalse(flag(connection, "SELECT has_table_privilege('epms_rbac_runtime',"
                    + "'public.employee_employment_requests','INSERT')"));
            assertThrows(SQLException.class, () -> execute(connection, "DELETE FROM public.employee_employment_request_decisions"));
        }
    }

    @Test
    void generalistRoutinePersonnelChangesRemainDirectButNeverSelfReviewed() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "MatrixRoutineAdmin");
            grantOrganizationAdministration(connection, admin);
            UUID generalist = user(connection, organizationId, "MatrixRoutineGeneralist");
            UUID member = user(connection, organizationId, "MatrixRoutineMember");
            JdbcTemplate jdbc = runtimeJdbc();
            prepareDepartment(connection, jdbc, admin, generalist, "HUMAN_RESOURCES");
            assertEquals("GRANTED", appoint(connection, jdbc, admin, generalist, "HR_GENERALIST"));
            String edit = "SELECT public.epms_employee_official_edit(?,?,?)";
            String body = """
                    {"version":0,"firstName":"Routine","lastName":"Member","employeeNumber":null,
                    "departmentId":null,"supervisorUserId":null,"jobTitle":null,"workPhone":"555-0100",
                    "workPhoneExtension":null,"employmentStartDate":null,"employmentType":null,
                    "reason":"Routine personnel update"}
                    """;
            assertEquals("DENIED", jdbc.queryForObject(edit, String.class, generalist, generalist, body));
            assertEquals("GRANTED", jdbc.queryForObject(edit, String.class, generalist, member, body));
            assertEquals("555-0100", scalar(connection, "SELECT work_phone FROM public.users WHERE user_id=?", member));
            String submit = "SELECT public.epms_employee_correction_submit(?,?,?)";
            String correction = """
                    {"field":"workPhone","requestedValue":"555-0101","reason":"Ordinary correction"}
                    """;
            assertEquals("GRANTED", jdbc.queryForObject(submit, String.class, member, member, correction));
            UUID request = id(connection, "SELECT request_id FROM public.employee_correction_requests WHERE user_id=?",
                    member);
            String review = "SELECT public.epms_employee_correction_review(?,?,?,?)";
            String decision = "{\"decision\":\"APPROVED\",\"reason\":\"Independent review\"}";
            assertEquals("DENIED", jdbc.queryForObject(review, String.class, member, member, request, decision));
            assertEquals("GRANTED", jdbc.queryForObject(review, String.class, generalist, member, request, decision));
            assertEquals("555-0101", scalar(connection, "SELECT work_phone FROM public.users WHERE user_id=?", member));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.employee_correction_reviews "
                    + "WHERE request_id=? AND reviewer_user_id=? AND decision='APPROVED')", request, generalist));
            assertEquals("CONFLICT", jdbc.queryForObject(review, String.class, generalist, member, request, decision));
            assertEquals("GRANTED", appoint(connection, jdbc, admin, generalist, "NONE"));
            assertEquals("DENIED", jdbc.queryForObject(edit, String.class, generalist, member, body));
        }
    }

    @Test
    void generalistCanInitiateEmailVerificationWithoutChangingAddress() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "MatrixEmailAdmin");
            grantOrganizationAdministration(connection, admin);
            UUID generalist = user(connection, organizationId, "MatrixEmailGeneralist");
            UUID member = user(connection, organizationId, "MatrixEmailMember");
            JdbcTemplate jdbc = runtimeJdbc();
            prepareDepartment(connection, jdbc, admin, generalist, "HUMAN_RESOURCES");
            assertEquals("GRANTED", appoint(connection, jdbc, admin, generalist, "HR_GENERALIST"));
            String original = (String) scalar(connection, "SELECT email FROM public.users WHERE user_id=?", member);
            long version = ((Number) scalar(connection, "SELECT version FROM public.users WHERE user_id=?",
                    member)).longValue();
            String request = "SELECT public.epms_employee_email_request(?,?,?,?,?,?)";
            byte[] digest = new byte[32];
            digest[0] = 17;
            assertEquals("DENIED", jdbc.queryForObject(request, String.class, generalist, generalist,
                    version, uniqueEmail(), "Fixture", digest));
            String replacement = uniqueEmail();
            String issued = jdbc.queryForObject(request, String.class, generalist, member,
                    version, replacement, "Verified request", digest);
            assertNotNull(issued);
            assertTrue(issued.startsWith("ISSUED:"));
            UUID requestId = UUID.fromString(issued.substring("ISSUED:".length()));
            String inbox = "SELECT public.epms_employee_action_inbox(?,0)";
            String notices = jdbc.queryForObject(inbox, String.class, member);
            assertTrue(notices.contains(requestId.toString()));
            assertTrue(notices.contains("EMAIL_VERIFY"));
            assertFalse(notices.contains(replacement));
            assertFalse(jdbc.queryForObject(inbox, String.class, generalist).contains(requestId.toString()));
            assertEquals("DENIED", jdbc.queryForObject("SELECT public.epms_employee_action_ack(?,?)",
                    String.class, member, requestId));
            assertEquals(original, scalar(connection, "SELECT email FROM public.users WHERE user_id=?", member));
            String confirm = "SELECT public.epms_employee_email_confirm(?,?,?)";
            assertEquals("DENIED", jdbc.queryForObject(confirm, String.class, generalist, requestId, digest));
            assertEquals("APPLIED", jdbc.queryForObject(confirm, String.class, member, requestId, digest));
            assertEquals(replacement, scalar(connection, "SELECT email FROM public.users WHERE user_id=?", member));
            assertFalse(jdbc.queryForObject(inbox, String.class, member).contains("EMAIL_VERIFY"));
            assertTrue(jdbc.queryForObject(inbox, String.class, member).contains("EMAIL_CHANGED"));
        }
    }

    @Test
    void organizationFieldCapabilitiesMatchDepartmentalAuthority() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "MatrixProfileAdmin");
            UUID orgAdmin = user(connection, organizationId, "MatrixProfileOrgAdmin");
            grantOrganizationAdministration(connection, orgAdmin);
            UUID generalist = user(connection, organizationId, "MatrixProfileGeneralist");
            UUID manager = user(connection, organizationId, "MatrixProfileManager");
            JdbcTemplate jdbc = runtimeJdbc();
            prepareDepartment(connection, jdbc, orgAdmin, generalist, "HUMAN_RESOURCES");
            assertEquals("GRANTED", appoint(connection, jdbc, orgAdmin, generalist, "HR_GENERALIST"));
            prepareDepartment(connection, jdbc, orgAdmin, manager, "HUMAN_RESOURCES");
            assertEquals("GRANTED", appoint(connection, jdbc, orgAdmin, manager, "HR_MANAGER"));
            assertProfileCapabilities(jdbc, admin, true, false);
            assertProfileCapabilities(jdbc, orgAdmin, true, true);
            assertProfileCapabilities(jdbc, generalist, false, true);
            assertProfileCapabilities(jdbc, manager, true, true);
            String update = "SELECT public.epms_organization_profile_v2(?,?,?,?,?,?,?)";
            long version = ((Number) scalar(connection, "SELECT version FROM public.organizations "
                    + "WHERE organization_id=?", organizationId)).longValue();
            String name = (String) scalar(connection, "SELECT name FROM public.organizations WHERE organization_id=?",
                    organizationId);
            String description = "HR approval matrix " + UUID.randomUUID();
            assertNull(jdbc.queryForObject(update, String.class, generalist, true, version,
                    "Denied Generalist Name", description, "Fixture", true));
            assertEquals(name, scalar(connection, "SELECT name FROM public.organizations WHERE organization_id=?",
                    organizationId));
            assertNotNull(jdbc.queryForObject(update, String.class, generalist, true, version,
                    name, description, "Routine description", false));
            assertNull(jdbc.queryForObject(update, String.class, manager, true, version + 1,
                    "Unconfirmed Manager Name", description, "Fixture", false));
            assertNotNull(jdbc.queryForObject(update, String.class, manager, true, version + 1,
                    "Approved Manager Name", description, "Confirmed rename", true));
            assertNotNull(jdbc.queryForObject(update, String.class, orgAdmin, true, version + 2,
                    "Approved Organization Administrator Name", description, "Confirmed rename", true));
            assertEquals("Approved Organization Administrator Name", scalar(connection,
                    "SELECT name FROM public.organizations WHERE organization_id=?", organizationId));
            assertEquals("GRANTED", appoint(connection, jdbc, orgAdmin, manager, "NONE"));
            assertProfileCapabilities(jdbc, manager, false, false);
        }
    }

    @Test
    void securityDepartmentalAppointmentsRequireIndependentSystemAdministration() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "SecurityAppointmentAdmin");
            UUID orgAdmin = user(connection, organizationId, "SecurityAppointmentOrgAdmin");
            grantOrganizationAdministration(connection, orgAdmin);
            UUID analyst = user(connection, organizationId, "SecurityAnalyst");
            UUID auditor = user(connection, organizationId, "SecurityAuditor");
            JdbcTemplate jdbc = runtimeJdbc();
            assertEquals("DENIED", securityAppointment(connection, jdbc, orgAdmin, analyst, "CYBERSECURITY_ANALYST"));
            assertEquals("DENIED", securityAppointment(connection, jdbc, admin, admin, "CYBERSECURITY_MANAGER"));
            prepareDepartment(connection, jdbc, admin, analyst, "CYBERSECURITY");
            assertEquals("GRANTED", securityAppointment(connection, jdbc, admin, analyst, "CYBERSECURITY_ANALYST"));
            prepareDepartment(connection, jdbc, admin, auditor, "AUDITING");
            assertEquals("GRANTED", securityAppointment(connection, jdbc, admin, auditor, "AUDITOR"));
            assertEquals("CYBERSECURITY_ANALYST", scalar(connection,
                    "SELECT position_code FROM public.employee_security_positions WHERE user_id=?", analyst));
            assertNull(jdbc.queryForObject("SELECT public.epms_employee_security_restriction_directory(?,'',20,0)",
                    String.class, analyst));
            assertNull(jdbc.queryForObject("SELECT public.epms_employee_security_audit(?,20,0)", String.class, admin));
            assertEquals(Boolean.TRUE, jdbc.queryForObject("""
                    SELECT EXISTS (SELECT 1 FROM jsonb_array_elements(
                      public.epms_employee_security_audit(?,20,0)::jsonb->'events') e
                      WHERE e->>'actorUserId'=?::text AND e->>'targetUserId'=?::text
                      AND e->>'actorName' IS NOT NULL AND e->>'targetName' IS NOT NULL)
                    """, Boolean.class, auditor, admin, auditor));
            assertEquals("DENIED", securityRestriction(connection, jdbc, auditor, analyst, "IMPOSE"));
            prepareDepartment(connection, jdbc, admin, auditor, "AUDITING");
            assertEquals("GRANTED", securityAppointment(connection, jdbc, admin, auditor, "AUDITING_MANAGER"));
            assertNotNull(jdbc.queryForObject("SELECT public.epms_employee_security_audit(?,20,0)",
                    String.class, auditor));
            assertNull(jdbc.queryForObject("SELECT public.epms_employee_security_restriction_directory(?,'',20,0)",
                    String.class, auditor));
            assertEquals("DENIED", securityRestriction(connection, jdbc, auditor, analyst, "IMPOSE"));
            assertFalse(flag(connection, "SELECT has_table_privilege('epms_rbac_runtime',"
                    + "'public.employee_action_notice_receipts','SELECT,INSERT,UPDATE,DELETE')"));
            assertEquals("GRANTED", securityAppointment(connection, jdbc, admin, analyst, "NONE"));
            assertFalse(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.employee_security_positions "
                    + "WHERE user_id=?)", analyst));
        }
    }

    @Test
    void independentRestrictionPreservesRolesAndRequiresManagerForRemoval() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "RestrictionAdmin");
            UUID manager = user(connection, organizationId, "RestrictionManager");
            UUID analyst = user(connection, organizationId, "RestrictionAnalyst");
            UUID target = user(connection, organizationId, "RestrictionEmployee");
            JdbcTemplate jdbc = runtimeJdbc();
            prepareDepartment(connection, jdbc, admin, manager, "CYBERSECURITY");
            assertEquals("GRANTED", securityAppointment(connection, jdbc, admin, manager, "CYBERSECURITY_MANAGER"));
            prepareDepartment(connection, jdbc, admin, analyst, "CYBERSECURITY");
            assertEquals("GRANTED", securityAppointment(connection, jdbc, admin, analyst, "CYBERSECURITY_ANALYST"));
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='MEMBER'", target);
            assertEquals("DENIED", securityRestriction(connection, jdbc, admin, target, "IMPOSE"));
            assertEquals("DENIED", securityRestriction(connection, jdbc, analyst, target, "IMPOSE"));
            assertEquals("APPLIED", jdbc.queryForObject(
                    "SELECT public.epms_employee_restriction_clearance_change(?,?,?,?,?)",
                    String.class, manager, analyst, securityVersion(connection, analyst), true, "Fixture clearance"));
            assertEquals("APPLIED", securityRestriction(connection, jdbc, analyst, target, "IMPOSE"));
            assertTrue(flag(connection,
                    "SELECT security_restricted AND NOT is_active FROM public.users WHERE user_id=?",
                    target));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.security_user_roles "
                    + "WHERE user_id=? AND revoked_at IS NULL)", target));
            assertEquals("DENIED", securityRestriction(connection, jdbc, analyst, target, "LIFT"));
            assertEquals("BLOCKED", jdbc.queryForObject("SELECT public.epms_employee_account_restore(?,?,?,?,?,?)",
                    String.class, admin, target, securityVersion(connection, target), "RESTORE_ACCESS", false,
                    "Fixture restore attempt"));
            assertEquals("APPLIED", securityRestriction(connection, jdbc, manager, target, "LIFT"));
            assertTrue(flag(connection,
                    "SELECT NOT security_restricted AND is_active FROM public.users WHERE user_id=?",
                    target));
        }
    }

    @Test
    void independentRestrictionDoesNotReactivateAnAlreadyInactiveAccount() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "InactiveRestrictionAdmin");
            UUID manager = user(connection, organizationId, "InactiveRestrictionManager");
            UUID target = user(connection, organizationId, "InactiveRestrictionEmployee");
            JdbcTemplate jdbc = runtimeJdbc();
            prepareDepartment(connection, jdbc, admin, manager, "CYBERSECURITY");
            assertEquals("GRANTED", securityAppointment(connection, jdbc, admin, manager, "CYBERSECURITY_MANAGER"));
            execute(connection, "UPDATE public.users SET is_active=false WHERE user_id=?", target);
            assertEquals("APPLIED", securityRestriction(connection, jdbc, manager, target, "IMPOSE"));
            assertEquals("APPLIED", securityRestriction(connection, jdbc, manager, target, "LIFT"));
            assertTrue(flag(connection, "SELECT NOT is_active AND NOT security_restricted FROM public.users "
                    + "WHERE user_id=?", target));
            assertEquals("DENIED", securityRestriction(connection, jdbc, manager, manager, "IMPOSE"));
            assertThrows(org.springframework.dao.DataAccessException.class, () -> jdbc.update(
                    "UPDATE public.users SET security_restricted=true WHERE user_id=?", target));
            assertThrows(org.springframework.dao.DataAccessException.class, () -> jdbc.update(
                    "DELETE FROM public.employee_security_restriction_history WHERE target_user_id=?", target));
        }
    }

    @Test
    void filteredSecurityWorkspacePreservesAuthorization() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "R5FilterAdmin");
            UUID manager = user(connection, organizationId, "R5FilterManager");
            UUID analyst = user(connection, organizationId, "R5FilterAnalyst");
            UUID auditor = user(connection, organizationId, "R5FilterAuditor");
            JdbcTemplate jdbc = runtimeJdbc();
            prepareDepartment(connection, jdbc, admin, manager, "CYBERSECURITY");
            prepareDepartment(connection, jdbc, admin, analyst, "CYBERSECURITY");
            prepareDepartment(connection, jdbc, admin, auditor, "AUDITING");
            assertEquals("GRANTED", securityAppointment(connection, jdbc, admin, manager, "CYBERSECURITY_MANAGER"));
            assertEquals("GRANTED", securityAppointment(connection, jdbc, admin, analyst, "CYBERSECURITY_ANALYST"));
            assertEquals("GRANTED", securityAppointment(connection, jdbc, admin, auditor, "AUDITOR"));
            assertEquals(0, jdbc.queryForObject("SELECT (public.epms_employee_security_restriction_directory(?,'',20,0)::jsonb->>'matchingTotal')::int", Integer.class, manager));
            assertFalse(flag(connection, """
                    SELECT EXISTS (SELECT 1 FROM public.employee_security_restriction_history
                      WHERE actor_user_id=? AND operation='DIRECTORY')
                    """, manager));
            assertEquals(1, jdbc.queryForObject("""
                    SELECT (public.epms_employee_security_restriction_directory(?,'R5FilterAnalyst',20,0)
                     ::jsonb->>'matchingTotal')::int
                    """, Integer.class, manager));
            assertTrue(flag(connection, """
                    SELECT EXISTS (SELECT 1 FROM public.employee_security_restriction_history
                      WHERE actor_user_id=? AND operation='DIRECTORY' AND outcome='APPLIED'
                      AND reason LIKE 'Searched for: R5FilterAnalyst%')
                    """, manager));
            assertNull(jdbc.queryForObject("SELECT public.epms_employee_security_restriction_directory(?,'R5FilterManager',20,0)", String.class, analyst));
            assertTrue(flag(connection, """
                    SELECT EXISTS (SELECT 1 FROM public.employee_security_restriction_history
                      WHERE actor_user_id=? AND operation='DIRECTORY' AND outcome='DENIED')
                    """, analyst));
            assertNull(jdbc.queryForObject("SELECT public.epms_employee_cybersecurity_dashboard(?)", String.class, admin));
            assertTrue(jdbc.queryForObject("SELECT public.epms_employee_cybersecurity_dashboard(?)::jsonb->>'restrictedAccounts' IS NULL", Boolean.class, analyst));
            assertTrue(jdbc.queryForObject("""
                    SELECT public.epms_employee_cybersecurity_dashboard(?)::jsonb->'people'
                        ->'cyberSpecialists' @> '["R5FilterAnalyst Test"]'::jsonb
                    """, Boolean.class, manager));
            assertTrue(jdbc.queryForObject("""
                    SELECT public.epms_employee_cybersecurity_dashboard(?)::jsonb->'people'
                        ->'unclearedSpecialists' @> '["R5FilterAnalyst Test"]'::jsonb
                    """, Boolean.class, manager));
            assertTrue(jdbc.queryForObject("""
                    SELECT public.epms_employee_cybersecurity_dashboard(?)::jsonb->'people'
                        ->>'restrictedAccounts' IS NULL
                    """, Boolean.class, analyst));
            assertNull(jdbc.queryForObject("SELECT public.epms_employee_security_audit_filtered(?,20,0,'','',NULL,NULL,'NEWEST')", String.class, manager));
            assertTrue(flag(connection, """
                    SELECT (SELECT proowner FROM pg_proc WHERE oid=to_regprocedure(
                      'public.epms_employee_security_audit(uuid,integer,integer)')) =
                      (SELECT proowner FROM pg_proc WHERE oid=to_regprocedure(
                      'public.epms_employee_security_audit_filtered(uuid,integer,integer,text,text,timestamptz,timestamptz,text)'))
                    """));
            assertFalse(jdbc.queryForObject("""
                    SELECT has_table_privilege(current_user,
                      'public.employee_security_restriction_history','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
                    """, Boolean.class));
            assertTrue(flag(connection, """
                    SELECT EXISTS (SELECT 1 FROM public.employee_security_restriction_history
                      WHERE actor_user_id=? AND operation='AUDIT_READ' AND outcome='DENIED')
                    """, manager));
            assertTrue(jdbc.queryForObject("""
                    SELECT (d->'overview'->>'total')::int=(d->>'matchingTotal')::int
                      AND (d->'overview'->>'activeAccounts')::int+
                          (d->'overview'->>'inactiveAccounts')::int=(d->>'matchingTotal')::int
                    FROM (SELECT public.epms_employee_directory_filtered(?,'',1,0,false,NULL,'ALL')::jsonb d) q
                    """, Boolean.class, admin));
            assertNull(jdbc.queryForObject(
                    "SELECT public.epms_employee_directory_filtered(?,'',1,0,false,NULL,'ALL')",
                    String.class, analyst));
            UUID department = id(connection, "SELECT department_id FROM public.users WHERE user_id=?", manager);
            assertEquals(2, jdbc.queryForObject("SELECT (public.epms_employee_directory_filtered(?,'R5Filter',20,0,false,?,'ACTIVE')::jsonb->>'matchingTotal')::int", Integer.class, admin, department));
            assertEquals(0, jdbc.queryForObject("SELECT (public.epms_employee_directory_filtered(?,'R5Filter',20,0,false,?,'INACTIVE')::jsonb->>'matchingTotal')::int", Integer.class, admin, department));
            assertNull(jdbc.queryForObject("SELECT public.epms_employee_directory_filtered(?,'',20,0,false,?,'ALL')", String.class, analyst, department));
            assertEquals(Boolean.TRUE, jdbc.queryForObject("""
                    SELECT EXISTS (SELECT 1 FROM jsonb_array_elements(
                      public.epms_employee_security_audit_filtered(?,100,0,'APPOINT','GRANTED',
                        now()-interval '1 hour',now()+interval '1 hour','OLDEST')::jsonb->'events') e
                      WHERE e->>'targetUserId'=?::text)
                    """, Boolean.class, auditor, analyst));
            assertEquals("APPLIED", securityRestriction(connection, jdbc, manager, analyst, "IMPOSE"));
            assertEquals(1, jdbc.queryForObject("SELECT (public.epms_employee_directory_filtered(?,'R5Filter',20,0,false,?,'INACTIVE')::jsonb->>'matchingTotal')::int", Integer.class, admin, department));
            assertTrue(jdbc.queryForObject("""
                    SELECT public.epms_employee_cybersecurity_dashboard(?)::jsonb->'people'->'inactiveCyberAccounts'
                        @> '["R5FilterAnalyst Test"]'::jsonb
                    """, Boolean.class, manager));
            assertTrue(jdbc.queryForObject("""
                    SELECT public.epms_employee_cybersecurity_dashboard(?)::jsonb->'people'->'restrictedCyberAccounts'
                        @> '["R5FilterAnalyst Test"]'::jsonb
                    """, Boolean.class, manager));

        }
    }

    @Test
    void historicalSecurityAuditDateRanges() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "HistoricalAuditAdmin");
            UUID auditor = user(connection, organizationId, "HistoricalAuditAuditor");
            JdbcTemplate jdbc = runtimeJdbc();
            prepareDepartment(connection, jdbc, admin, auditor, "AUDITING");
            assertEquals("GRANTED", securityAppointment(connection, jdbc, admin, auditor, "AUDITOR"));
            execute(connection, """
                    INSERT INTO public.employee_security_restriction_history
                        (actor_user_id,operation,outcome,reason,occurred_at) VALUES
                        (?, 'DIRECTORY','GRANTED','Synthetic date fixture', TIMESTAMPTZ '2026-12-10 12:00:00+00'),
                        (?, 'DIRECTORY','DENIED','Synthetic date fixture', TIMESTAMPTZ '2026-12-12 12:00:00+00'),
                        (?, 'DIRECTORY','GRANTED','Synthetic date fixture', TIMESTAMPTZ '2026-12-15 12:00:00+00')
                    """, admin, admin, admin);
            String query = """
                    SELECT (public.epms_employee_security_audit_filtered(?,20,0,'DIRECTORY','',
                        ?::timestamptz,?::timestamptz,'OLDEST')::jsonb->>'matchingTotal')::int
                    """;
            assertEquals(1, jdbc.queryForObject(query, Integer.class, auditor,
                    "2026-12-10T00:00:00Z", "2026-12-11T00:00:00Z"));
            assertEquals(0, jdbc.queryForObject(query, Integer.class, auditor,
                    "2026-12-11T00:00:00Z", "2026-12-12T00:00:00Z"));
            assertEquals(2, jdbc.queryForObject(query, Integer.class, auditor,
                    "2026-12-12T00:00:00Z", "2026-12-16T00:00:00Z"));
        }
    }

    private static long securityVersion(Connection connection, UUID userId) throws SQLException {
        return ((Number) scalar(connection, "SELECT version FROM public.users WHERE user_id=?", userId)).longValue();
    }

    private static String securityAppointment(Connection connection, JdbcTemplate jdbc, UUID actor, UUID target,
            String position) throws SQLException {
        return jdbc.queryForObject("SELECT public.epms_employee_security_position_change(?,?,?,?,?)", String.class,
                actor, target, securityVersion(connection, target), position, "Fixture appointment");
    }

    private static String securityRestriction(Connection connection, JdbcTemplate jdbc, UUID actor, UUID target,
            String operation) throws SQLException {
        return jdbc.queryForObject("SELECT public.epms_employee_security_restriction_change(?,?,?,?,?)", String.class,
                actor, target, securityVersion(connection, target), operation, "Fixture restriction");
    }

    @Test
    void accountAdministrationIsIndependentAndBaselineAccessIsRestricted() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "IndependentAccountAdmin");
            JdbcTemplate jdbc = runtimeJdbc();
            String created = onboard(jdbc, admin, onboardingBody(uniqueEmail(), null, null, null, null), null);
            assertTrue(created.startsWith(CREATED));
            UUID target = UUID.fromString(created.substring(CREATED.length()));
            String command = "SELECT public.epms_employee_account_restore(?,?,?,?,?,?)";
            String access = "SELECT public.epms_employee_initial_access_restricted(?)";
            assertEquals(Boolean.TRUE, jdbc.queryForObject(access, Boolean.class, target));
            TeamCommandRepository teams = new TeamCommandRepository(jdbc);
            UUID team = teams.create(admin, "Independent account fixture Team", null, false, "Fixture");
            prepareDepartment(connection, jdbc, admin, target, "PROJECT_MANAGEMENT");
            assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_job_change(?,?,?,?,?)",
                    String.class, admin, target, securityVersion(connection, target), "MEMBER", "Fixture job"));
            teams.joinMember(admin, team, target, "Fixture membership");
            assertEquals(Boolean.FALSE, jdbc.queryForObject(access, Boolean.class, target));
            assertEquals("DENIED", jdbc.queryForObject(command, String.class, target, target,
                    securityVersion(connection, target), "DEACTIVATE_ACCESS", false, "Fixture"));
            assertEquals("APPLIED", jdbc.queryForObject(command, String.class, admin, target,
                    securityVersion(connection, target), "DEACTIVATE_ACCESS", false, "Fixture"));
            assertFalse(flag(connection, "SELECT is_active FROM public.users WHERE user_id=?", target));
            assertEquals("ACTIVE", scalar(connection, "SELECT employment_status FROM public.users WHERE user_id=?",
                    target));
            assertFalse(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.team_memberships "
                    + "WHERE user_id=? AND left_at IS NULL)", target));
            assertFalse(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.security_user_roles "
                    + "WHERE user_id=? AND revoked_at IS NULL)", target));
            assertEquals("APPLIED", jdbc.queryForObject(command, String.class, admin, target,
                    securityVersion(connection, target), "RESTORE_ACCESS", false, "Fixture"));
            assertEquals(Boolean.TRUE, jdbc.queryForObject(access, Boolean.class, target));
            assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_job_change(?,?,?,?,?)", String.class,
                    admin, target, securityVersion(connection, target), "VIEWER", "Fixture operational assignment"));
            assertEquals(Boolean.FALSE, jdbc.queryForObject(access, Boolean.class, target));
        }
    }

    @Test
    void deactivationDuringSecurityRestrictionCancelsAutomaticResume() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "SecurityAccountAdmin");
            UUID manager = user(connection, organizationId, "SecurityAccountManager");
            UUID target = user(connection, organizationId, "SecurityAccountTarget");
            JdbcTemplate jdbc = runtimeJdbc();
            prepareDepartment(connection, jdbc, admin, manager, "CYBERSECURITY");
            assertEquals("GRANTED", securityAppointment(connection, jdbc, admin, manager, "CYBERSECURITY_MANAGER"));
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='MEMBER'", target);
            assertEquals("APPLIED", securityRestriction(connection, jdbc, manager, target, "IMPOSE"));
            String command = "SELECT public.epms_employee_account_restore(?,?,?,?,?,?)";
            assertEquals("BLOCKED", jdbc.queryForObject(command, String.class, admin, target,
                    securityVersion(connection, target), "ACTIVATE_ACCESS", false, "Fixture"));
            assertEquals("APPLIED", jdbc.queryForObject(command, String.class, admin, target,
                    securityVersion(connection, target), "DEACTIVATE_ACCESS", false, "Fixture"));
            assertTrue(flag(connection, "SELECT security_restricted AND NOT security_resume_on_clear "
                    + "AND NOT is_active FROM public.users WHERE user_id=?", target));
            assertEquals("APPLIED", securityRestriction(connection, jdbc, manager, target, "LIFT"));
            assertFalse(flag(connection, "SELECT is_active FROM public.users WHERE user_id=?", target));
            assertEquals("ACTIVE", scalar(connection, "SELECT employment_status FROM public.users WHERE user_id=?",
                    target));
        }
    }

    @Test
    void pendingWorkEmailProofCannotSurviveAdministrativeDeactivation() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = administrator(connection, "EmailAccessAdmin");
            UUID target = user(connection, organizationId, "EmailAccessTarget");
            JdbcTemplate jdbc = runtimeJdbc();
            byte[] digest = new byte[32];
            digest[0] = 7;
            String original = (String) scalar(connection, "SELECT email FROM public.users WHERE user_id=?", target);
            String issued = jdbc.queryForObject("SELECT public.epms_employee_email_request(?,?,?,?,?,?)", String.class,
                    admin, target, securityVersion(connection, target), uniqueEmail(), "Fixture", digest);
            assertTrue(issued.startsWith("ISSUED:"));
            UUID requestId = UUID.fromString(issued.substring("ISSUED:".length()));
            String command = "SELECT public.epms_employee_account_restore(?,?,?,?,?,?)";
            assertEquals("APPLIED", jdbc.queryForObject(command, String.class, admin, target,
                    securityVersion(connection, target), "DEACTIVATE_ACCESS", false, "Fixture"));
            assertEquals("APPLIED", jdbc.queryForObject(command, String.class, admin, target,
                    securityVersion(connection, target), "ACTIVATE_ACCESS", false, "Fixture"));
            assertEquals("DENIED", jdbc.queryForObject("SELECT public.epms_employee_email_confirm(?,?,?)",
                    String.class, target, requestId, digest));
            assertEquals(original, scalar(connection, "SELECT email FROM public.users WHERE user_id=?", target));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.employee_work_email_events "
                    + "WHERE request_id=? AND outcome='SUPERSEDED')", requestId));
        }
    }

    private static void assertProfileCapabilities(JdbcTemplate jdbc, UUID actor, boolean name, boolean description) {
        String query = "SELECT (public.epms_organization_profile_v2(?,false,null,null,null,null,false)::jsonb"
                + "->>?)::boolean";
        assertEquals(name, jdbc.queryForObject(query, Boolean.class, actor, "canEditName"));
        assertEquals(description, jdbc.queryForObject(query, Boolean.class, actor, "canEditDescription"));
    }

    private static void grantOrganizationAdministration(Connection connection, UUID admin) throws SQLException {
        execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
    }

    private static void prepareDepartment(Connection connection, JdbcTemplate jdbc, UUID actor,
                                          UUID target, String departmentCode) throws SQLException {
        UUID department = id(connection, "SELECT d.department_id FROM public.departments d "
                + "JOIN public.users u ON u.organization_id=d.organization_id WHERE u.user_id=? "
                + "AND d.department_code=?", target, departmentCode);
        Object current = scalar(connection, "SELECT department_id FROM public.users WHERE user_id=?", target);
        if (!department.equals(current)) {
            assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_department_change(?,?,?,?,?)",
                    String.class, actor, target, securityVersion(connection, target), department, "Department pool fixture"));
        }
    }

    private static String appoint(Connection connection, JdbcTemplate jdbc, UUID actor, UUID target, String position)
            throws SQLException {
        long version = ((Number) scalar(connection, "SELECT version FROM public.users WHERE user_id=?", target)).longValue();
        return jdbc.queryForObject("SELECT public.epms_employee_hr_position_change(?,?,?,?,?)", String.class,
                actor, target, version, position, "Fixture appointment");
    }

    private static UUID administrator(Connection connection, String name) throws SQLException {
        UUID admin = user(connection, organizationId, name);
        execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                + "SELECT ?,role_id FROM public.security_roles WHERE code='SYSTEM_ADMIN'", admin);
        return admin;
    }

    private static String uniqueEmail() {
        return "onboard-" + UUID.randomUUID() + "@example.invalid";
    }

    private static String quoted(Object value) {
        return value == null ? "null" : "\"" + value + "\"";
    }

    private static String onboardingBody(String email, String number, UUID department, UUID supervisor, UUID team) {
        return """
                {"email":"%s","reason":"Fixture onboarding","official":{"firstName":"New","lastName":"Employee",
                "employeeNumber":%s,"departmentId":%s,"supervisorUserId":%s,"jobTitle":null,
                "workPhone":"555-0100","workPhoneExtension":"101","employmentStartDate":"2026-01-01",
                "employmentType":"Full-time"},"identity":{"middleName":"Ann","dateOfBirth":"1990-01-02"},
                "personal":{"streetAddress":"123 Example Street","city":"Dallas","state":"TX","zipCode":"01234"},
                "teamId":%s}
                """.formatted(email, quoted(number), quoted(department), quoted(supervisor), quoted(team));
    }

    private static String onboard(JdbcTemplate jdbc, UUID actor, String details, byte[] photo) {
        return jdbc.queryForObject("SELECT public.epms_employee_onboard(?,?,?,?)", String.class,
                actor, details, HASH, photo);
    }

    private static void assertNoAccount(Connection connection, String email) throws SQLException {
        assertFalse(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.users WHERE email=?)", email));
    }

    private static byte[] testPhoto() {
        java.awt.image.BufferedImage image = new java.awt.image.BufferedImage(8, 8,
                java.awt.image.BufferedImage.TYPE_INT_RGB);
        try (java.io.ByteArrayOutputStream output = new java.io.ByteArrayOutputStream()) {
            assertTrue(javax.imageio.ImageIO.write(image, "JPEG", output));
            return output.toByteArray();
        } catch (java.io.IOException exception) {
            throw new AssertionError("Unable to generate fixture photo", exception);
        } finally {
            image.flush();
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

    private static UUID id(Connection c, String sql, Object... args) throws SQLException {
        UUID result = (UUID) scalar(c, sql, args);
        assertNotNull(result);
        return result;
    }

    private static boolean flag(Connection c, String sql, Object... args) throws SQLException {
        return Boolean.TRUE.equals(scalar(c, sql, args));
    }

    private static void execute(Connection c, String sql, Object... args) throws SQLException {
        try (PreparedStatement p = bind(c, sql, args)) {
            p.execute();
        }
    }
}
