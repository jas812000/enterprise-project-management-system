package com.jamesstevens.epms.user;

import com.jamesstevens.epms.testsupport.EmployeeJobFixture;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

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
class EmployeeDirectoryIntegrationTest {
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
            organizationId = id(c, "INSERT INTO public.organizations(name) VALUES ('Employee test') "
                    + "RETURNING organization_id");
        }
    }

    private static JdbcTemplate runtimeJdbc() {
        return new JdbcTemplate(new DriverManagerDataSource(postgres.getJdbcUrl(),
                "epms_rbac_runtime", runtimePassword));
    }

    @Test
    void directoryIsScopedAndDeniedReadsAreRecorded() throws SQLException {
        try (Connection connection = connect()) {
            UUID org = organizationId;
            UUID admin = user(connection, org, "DirectoryAdmin");
            UUID member = user(connection, org, "DirectoryMember");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='MEMBER'", member);
            JdbcTemplate jdbc = runtimeJdbc();
            String directory = jdbc.queryForObject("SELECT public.epms_employee_directory(?, ?, ?, ?)",
                    String.class, admin, "DirectoryMember", 10, 0);
            assertNotNull(directory);
            assertTrue(directory.contains(member.toString()));
            assertTrue(directory.contains("DirectoryMember"));
            assertNull(jdbc.queryForObject("SELECT public.epms_employee_directory(?, ?, ?, ?)",
                    String.class, member, "", 10, 0));
            String profile = jdbc.queryForObject("SELECT public.epms_employee_self(?)", String.class, member);
            assertNotNull(profile);
            assertTrue(profile.contains(member.toString()));
            assertTrue(!profile.contains(admin.toString()));
            assertThrows(DataAccessException.class,
                    () -> jdbc.queryForObject("SELECT public.epms_employee_directory(?, ?, ?, ?)",
                            String.class, admin, "", 101, 0));
            assertThrows(DataAccessException.class,
                    () -> jdbc.queryForObject("SELECT count(*) FROM public.employee_directory_access", Long.class));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.employee_directory_access "
                    + "WHERE actor_user_id=? AND operation='DIRECTORY' AND outcome='DENIED')", member));
            assertThrows(SQLException.class,
                    () -> execute(connection, "DELETE FROM public.employee_directory_access"));
        }
    }

    @Test
    void officialUpdatesEnforceAuthorityVersionAndSupervisorRules() throws SQLException {
        try (Connection connection = connect()) {
            UUID org = organizationId;
            UUID admin = user(connection, org, "OfficialAdmin");
            UUID member = user(connection, org, "OfficialMember");
            UUID supervisor = user(connection, org, "OfficialSupervisor");
            UUID department = id(connection, "SELECT department_id FROM public.departments "
                    + "WHERE organization_id=? AND department_code='PROJECT_MANAGEMENT'", org);
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            JdbcTemplate jdbc = runtimeJdbc();
            String body = officialBody(null, supervisor, 0);
            assertNull(jdbc.queryForObject("SELECT public.epms_employee_official_options(?)", String.class, member));
            assertNotNull(jdbc.queryForObject("SELECT public.epms_employee_official_options(?)", String.class, admin));
            assertEquals("DENIED", officialEdit(jdbc, member, supervisor, body));
            assertEquals("DENIED", officialEdit(jdbc, admin, admin, body));
            assertEquals("INVALID", officialEdit(jdbc, admin, member, "{}"));
            SQLException secondOrganization = assertThrows(SQLException.class,
                    () -> execute(connection, "INSERT INTO public.organizations(name) VALUES ('Other employer')"));
            assertEquals("23505", secondOrganization.getSQLState());
            UUID missingUser = UUID.randomUUID();
            assertEquals("DENIED", officialEdit(jdbc, admin, missingUser, body));
            assertEquals("INVALID", officialEdit(jdbc, admin, member, officialBody(null, missingUser, 0)));
            assertEquals("INVALID", officialEdit(jdbc, admin, member,
                    officialBody(UUID.randomUUID(), supervisor, 0)));
            assertEquals("INVALID", officialEdit(jdbc, admin, member, officialBody(null, member, 0)));
            assertEquals("GRANTED", officialEdit(jdbc, admin, member, body));
            assertEquals("CONFLICT", officialEdit(jdbc, admin, member, body));
            assertEquals("INVALID", officialEdit(jdbc, admin, supervisor, officialBody(null, member, 0)));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.users WHERE user_id=? "
                    + "AND supervisor_user_id=? AND department_id IS NULL AND version=1 AND job_title IS NULL)",
                    member, supervisor));
            String profile = jdbc.queryForObject("SELECT public.epms_employee_self(?)", String.class, member);
            assertNotNull(profile);
            assertTrue(profile.contains("Natalie"));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.employee_official_change_history "
                    + "WHERE actor_user_id=? AND target_user_id=? AND outcome='DENIED')", member, supervisor));
            assertThrows(DataAccessException.class,
                    () -> jdbc.update("UPDATE public.users SET job_title='Unauthorized' WHERE user_id=?", member));
            assertThrows(SQLException.class,
                    () -> execute(connection, "DELETE FROM public.employee_official_change_history"));
        }
    }

    @Test
    void departmentsEnforceAuthorityVersionAndAssignmentProtection() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = user(connection, organizationId, "DepartmentAdmin");
            UUID member = user(connection, organizationId, "DepartmentMember");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            JdbcTemplate jdbc = runtimeJdbc();
            assertNull(jdbc.queryForObject("SELECT public.epms_department_directory(?)", String.class, member));
            String body = departmentBody("Department fixture", true, 0);
            assertEquals("DENIED", departmentSave(jdbc, member, null, body));
            assertEquals("INVALID", departmentSave(jdbc, admin, null, body));
            assertTrue(flag(connection, "SELECT count(*)=6 FROM public.departments"));
            assertTrue(flag(connection, "SELECT count(*)=16 FROM public.employee_job_catalog"));
            assertTrue(flag(connection, "SELECT count(*)=5 FROM public.employee_job_catalog "
                    + "WHERE department_code='PROJECT_MANAGEMENT'"));
            String catalog = jdbc.queryForObject("SELECT public.epms_department_directory(?)", String.class, admin);
            assertNotNull(catalog);
            assertTrue(catalog.contains("Project Management Assistant"));
            assertTrue(catalog.contains("Viewer"));
            UUID department = id(connection, "SELECT department_id FROM public.departments "
                    + "WHERE department_code='MANAGEMENT'");
            assertEquals("GRANTED", departmentSave(jdbc, admin, department,
                    departmentBody("Department renamed", true, 0)));
            assertEquals("DEPARTMENT_STALE", departmentSave(jdbc, admin, department, body));
            assertEquals("INVALID", departmentSave(jdbc, admin, department,
                    departmentBody("Department renamed", false, 1)));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.departments "
                    + "WHERE department_id=? AND department_code='MANAGEMENT' AND is_active)", department));
            assertThrows(SQLException.class, () -> execute(connection,
                    "DELETE FROM public.departments WHERE department_id=?", department));
            assertThrows(SQLException.class, () -> execute(connection,
                    "UPDATE public.departments SET department_code='AUDITING' WHERE department_id=?", department));
            assertThrows(SQLException.class, () -> execute(connection,
                    "UPDATE public.departments SET is_active=false WHERE department_id=?", department));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                    "SELECT count(*) FROM public.employee_job_catalog", Long.class));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.department_management_history "
                    + "WHERE actor_user_id=? AND outcome='DENIED')", member));
            assertThrows(DataAccessException.class,
                    () -> jdbc.update("UPDATE public.departments SET name='Unauthorized' WHERE department_id=?",
                            department));
            assertThrows(SQLException.class,
                    () -> execute(connection, "DELETE FROM public.department_management_history"));
        }
    }

    @Test
    void personnelDelegationAndPersonalInformationStaySeparateFromProvisioning() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = user(connection, organizationId, "PersonnelAdmin");
            UUID hr = user(connection, organizationId, "PersonnelHr");
            UUID member = user(connection, organizationId, "PersonnelMember");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            JdbcTemplate jdbc = runtimeJdbc();
            String personal = "{\"version\":0,\"details\":{\"preferredName\":\"Private fixture\"}}";
            assertEquals("GRANTED", personalEdit(jdbc, member, member, personal));
            assertEquals("CONFLICT", personalEdit(jdbc, member, member, personal));
            assertEquals("DENIED", personalEdit(jdbc, hr, member, personal));
            assertNull(personalRead(jdbc, hr, member));
            assertTrue(personalRead(jdbc, member, member).contains("Private fixture"));
            assertEquals("DENIED", hrChange(jdbc, hr, member, true));
            assertEquals("DENIED", hrChange(jdbc, admin, admin, true));
            EmployeeJobFixture.department(connection, hr, "HUMAN_RESOURCES");
            assertEquals("GRANTED", hrChange(jdbc, admin, hr, true));
            assertEquals("false", jdbc.queryForObject("SELECT public.epms_employee_can_provision(?)",
                    String.class, hr));
            assertTrue(personalRead(jdbc, hr, member).contains("Private fixture"));
            String directory = jdbc.queryForObject("SELECT public.epms_employee_directory(?, ?, ?, ?)",
                    String.class, hr, "PersonnelMember", 10, 0);
            assertNotNull(directory);
            assertTrue(!directory.contains("Private fixture"));
            assertNotNull(jdbc.queryForObject("SELECT public.epms_employee_official_options(?)", String.class, hr));
            assertEquals("DENIED", officialEdit(jdbc, hr, hr, "{}"));
            assertEquals("INVALID", personalEdit(jdbc, member, member,
                    "{\"version\":1,\"details\":{\"jobTitle\":\"Administrator\"}}"));
            String address = "{\"version\":1,\"details\":{\"streetAddress\":\"123 Example Street\","
                    + "\"city\":\"Dallas\",\"state\":\"TX\",\"zipCode\":\"01234\"}}";
            assertEquals("INVALID", personalEdit(jdbc, member, member, address.replace("01234", "abc")));
            assertEquals("INVALID", personalEdit(jdbc, member, member, address.replace("TX", "ZZ")));
            assertEquals("GRANTED", personalEdit(jdbc, member, member, address));
            assertTrue(personalRead(jdbc, member, member).contains("01234"));
            assertEquals("GRANTED", hrChange(jdbc, admin, hr, false));
            assertNull(personalRead(jdbc, hr, member));
            assertNull(jdbc.queryForObject("SELECT public.epms_employee_directory(?, ?, ?, ?)",
                    String.class, hr, "", 10, 0));
            assertThrows(DataAccessException.class,
                    () -> jdbc.queryForObject("SELECT count(*) FROM public.employee_personal_information", Long.class));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.employee_personal_access_history "
                    + "WHERE actor_user_id=? AND outcome='DENIED')", hr));
            // The legacy delegation table is no longer populated by role grants or revocations.
            // Exercise the retired command to create a real denied-attempt audit record.
            assertEquals("DENIED", jdbc.queryForObject("SELECT public.epms_employee_hr_change(?,?,?,?)",
                    String.class, admin, hr, true, "Retired mechanism fixture"));
            assertNull(personalRead(jdbc, hr, member));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.employee_hr_delegation_history "
                    + "WHERE actor_user_id=? AND target_user_id=? AND outcome='DENIED')", admin, hr));
            assertThrows(SQLException.class, () -> execute(connection,
                    "UPDATE public.employee_hr_delegation_history SET outcome='GRANTED' "
                            + "WHERE actor_user_id=? AND target_user_id=?", admin, hr));
            assertThrows(SQLException.class, () -> execute(connection,
                    "DELETE FROM public.employee_hr_delegation_history WHERE actor_user_id=? AND target_user_id=?",
                    admin, hr));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                    "SELECT count(*) FROM public.employee_hr_delegation_history", Long.class));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.employee_hr_delegation_history "
                    + "WHERE actor_user_id=? AND target_user_id=? AND outcome='DENIED')", admin, hr));
        }
    }

    @Test
    void identityChangesAreManagementControlledAndPrivate() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = user(connection, organizationId, "IdentityAdmin");
            UUID hr = user(connection, organizationId, "IdentityHr");
            UUID member = user(connection, organizationId, "IdentityMember");
            UUID unrelated = user(connection, organizationId, "IdentityUnrelated");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            JdbcTemplate jdbc = runtimeJdbc();
            String identity = """
                    {"version":0,"middleName":"Private Middle","dateOfBirth":"1990-02-01","reason":"Fixture"}
                    """;
            assertNull(identityRead(jdbc, unrelated, member));
            assertEquals("DENIED", identityEdit(jdbc, member, member, identity));
            assertEquals("DENIED", identityEdit(jdbc, admin, admin, identity));
            assertEquals("DENIED", identityEdit(jdbc, hr, member, identity));
            assertEquals("INVALID", identityEdit(jdbc, admin, member, identity.replace("1990-02-01", "2999-01-01")));
            assertEquals("INVALID", identityEdit(jdbc, admin, member, identity.replace("1990-02-01", "1990-02-30")));
            assertEquals("GRANTED", identityEdit(jdbc, admin, member, identity));
            assertEquals("CONFLICT", identityEdit(jdbc, admin, member, identity));
            String ownIdentity = identityRead(jdbc, member, member);
            assertNotNull(ownIdentity);
            assertTrue(ownIdentity.contains("Private Middle"));
            assertTrue(ownIdentity.contains("1990-02-01"));
            EmployeeJobFixture.department(connection, hr, "HUMAN_RESOURCES");
            assertEquals("GRANTED", hrChange(jdbc, admin, hr, true));
            assertTrue(identityRead(jdbc, hr, member).contains("Private Middle"));
            assertEquals("GRANTED", identityEdit(jdbc, hr, member, identity.replace("\"version\":0", "\"version\":1")));
            assertEquals("GRANTED", hrChange(jdbc, admin, hr, false));
            assertNull(identityRead(jdbc, hr, member));
            String directory = jdbc.queryForObject("SELECT public.epms_employee_directory(?, ?, ?, ?)",
                    String.class, admin, "IdentityMember", 10, 0);
            assertNotNull(directory);
            assertTrue(!directory.contains("Private Middle"));
            assertTrue(!directory.contains("1990-02-01"));
            assertThrows(DataAccessException.class,
                    () -> jdbc.queryForObject("SELECT count(*) FROM public.employee_identity_information", Long.class));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.employee_identity_access_history "
                    + "WHERE actor_user_id=? AND outcome='DENIED')", unrelated));
            assertThrows(SQLException.class,
                    () -> execute(connection, "DELETE FROM public.employee_identity_access_history"));
        }
    }

    @Test
    void photoStorageAndCorrectionReviewsEnforceScopeAndVersion() throws SQLException {
        try (Connection connection = connect()) {
            UUID admin = user(connection, organizationId, "CorrectionAdmin");
            UUID member = user(connection, organizationId, "CorrectionMember");
            UUID unrelated = user(connection, organizationId, "CorrectionUnrelated");
            execute(connection, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            JdbcTemplate jdbc = runtimeJdbc();
            assertEquals("DENIED", jdbc.queryForObject("SELECT public.epms_employee_photo_check(?, ?)",
                    String.class, unrelated, member));
            assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_photo_check(?, ?)",
                    String.class, member, member));
            assertEquals("INVALID", photoSave(jdbc, member, member, 0, new byte[] {1, 2, 3, 4}, false, null));
            assertEquals("SCAN_UNAVAILABLE", photoSave(jdbc, member, member, 0, null, false, "SCAN_UNAVAILABLE"));
            assertEquals("PHOTO_REJECTED", photoSave(jdbc, member, member, 0, null, false, "PHOTO_REJECTED"));
            byte[] photo = testPhoto();
            assertEquals("DENIED", photoSave(jdbc, unrelated, member, 0, photo, false, null));
            assertEquals("GRANTED", photoSave(jdbc, member, member, 0, photo, false, null));
            assertTrue(flag(connection, "SELECT photo IS NOT NULL FROM public.employee_identity_information "
                    + "WHERE user_id=?", member));
            assertEquals("CONFLICT", photoSave(jdbc, member, member, 0, null, true, null));
            assertEquals("GRANTED", photoSave(jdbc, member, member, 1, null, true, null));
            assertTrue(flag(connection, "SELECT photo IS NULL FROM public.employee_identity_information "
                    + "WHERE user_id=?", member));
            String correction = """
                    {"field":"workPhone","requestedValue":"555-0100","reason":"Fixture correction"}
                    """;
            assertEquals("DENIED", correctionSubmit(jdbc, admin, member, correction));
            assertEquals("INVALID", correctionSubmit(jdbc, member, member, correction.replace("workPhone", "role")));
            assertEquals("GRANTED", correctionSubmit(jdbc, member, member, correction));
            UUID requestId = id(connection, "SELECT request_id FROM public.employee_correction_requests "
                    + "WHERE user_id=?", member);
            assertNull(jdbc.queryForObject("SELECT public.epms_employee_corrections(?, ?, ?)",
                    String.class, unrelated, member, 0));
            String requested = jdbc.queryForObject("SELECT public.epms_employee_corrections(?, ?, ?)",
                    String.class, member, member, 0);
            assertNotNull(requested);
            assertTrue(requested.contains("PENDING"));
            String decision = "{\"decision\":\"DECLINED\",\"reason\":\"Fixture review\"}";
            assertEquals("DENIED", correctionReview(jdbc, member, member, requestId, decision));
            assertEquals("DENIED", correctionReview(jdbc, admin, unrelated, requestId, decision));
            assertEquals("GRANTED", correctionReview(jdbc, admin, member, requestId, decision));
            assertEquals("CONFLICT", correctionReview(jdbc, admin, member, requestId, decision));
            assertTrue(jdbc.queryForObject("SELECT public.epms_employee_corrections(?, ?, ?)",
                    String.class, member, member, 0).contains("DECLINED"));
            assertTrue(flag(connection, "SELECT job_title IS NULL FROM public.users WHERE user_id=?", member));
            assertTrue(jdbc.queryForObject("SELECT public.epms_employee_correction_inbox(?,0)",
                    String.class, member).contains("DECLINED"));
            assertEquals("DENIED", jdbc.queryForObject("SELECT public.epms_employee_correction_ack(?, ?)",
                    String.class, admin, requestId));
            assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_correction_ack(?, ?)",
                    String.class, member, requestId));
            assertFalse(jdbc.queryForObject("SELECT public.epms_employee_corrections(?, ?, ?)",
                    String.class, member, member, 0).contains(requestId.toString()));
            assertTrue(flag(connection, "SELECT EXISTS(SELECT 1 FROM public.employee_correction_reviews "
                    + "WHERE request_id=?)", requestId));
            String lastName = correction.replace("workPhone", "lastName").replace("555-0100", "Evans-Smith");
            assertEquals("GRANTED", correctionSubmit(jdbc, member, member, lastName));
            UUID nameRequest = id(connection, "SELECT request_id FROM public.employee_correction_requests "
                    + "WHERE user_id=? AND field_name='lastName'", member);
            assertTrue(jdbc.queryForObject("SELECT public.epms_employee_correction_inbox(?,0)",
                    String.class, admin).contains(nameRequest.toString()));
            assertFalse(jdbc.queryForObject("SELECT public.epms_employee_correction_inbox(?,0)",
                    String.class, unrelated).contains(nameRequest.toString()));
            EmployeeJobFixture.department(connection, unrelated, "HUMAN_RESOURCES");
            assertEquals("GRANTED", hrChange(jdbc, admin, unrelated, true));
            assertTrue(jdbc.queryForObject("SELECT public.epms_employee_correction_inbox(?,0)",
                    String.class, unrelated).contains(nameRequest.toString()));
            assertEquals("GRANTED", hrChange(jdbc, admin, unrelated, false));
            assertFalse(jdbc.queryForObject("SELECT public.epms_employee_correction_inbox(?,0)",
                    String.class, unrelated).contains(nameRequest.toString()));
            String approval = decision.replace("DECLINED", "APPROVED");
            assertEquals("DENIED", correctionReview(jdbc, member, member, nameRequest, approval));
            assertEquals("GRANTED", correctionReview(jdbc, admin, member, nameRequest, approval));
            assertTrue(flag(connection, "SELECT last_name='Evans-Smith' FROM public.users WHERE user_id=?", member));
            assertTrue(jdbc.queryForObject("SELECT public.epms_employee_correction_detail(?, ?, ?)",
                    String.class, member, member, nameRequest).contains("APPROVED"));
            assertEquals("CONFLICT", correctionReview(jdbc, admin, member, nameRequest, approval));
            assertTrue(jdbc.queryForObject("SELECT public.epms_employee_correction_inbox(?,0)",
                    String.class, member).contains(nameRequest.toString()));
            assertEquals("GRANTED", correctionSubmit(jdbc, member, member, lastName.replace("Evans-Smith", "Second")));
            UUID staleRequest = id(connection, "SELECT request_id FROM public.employee_correction_requests "
                    + "WHERE user_id=? AND requested_value='Second'", member);
            assertEquals("GRANTED", correctionSubmit(jdbc, member, member, lastName.replace("Evans-Smith", "Third")));
            UUID otherRequest = id(connection, "SELECT request_id FROM public.employee_correction_requests "
                    + "WHERE user_id=? AND requested_value='Third'", member);
            assertEquals("GRANTED", correctionReview(jdbc, admin, member, otherRequest, approval));
            assertEquals("CONFLICT", correctionReview(jdbc, admin, member, staleRequest, approval));
            assertTrue(flag(connection, "SELECT last_name='Third' FROM public.users WHERE user_id=?", member));
            assertTrue(flag(connection, "SELECT NOT EXISTS(SELECT 1 FROM public.employee_correction_reviews "
                    + "WHERE request_id=?)", staleRequest));
            String emailChange = lastName.replace("lastName", "email").replace("Evans-Smith", "new@example.invalid");
            assertEquals("GRANTED", correctionSubmit(jdbc, member, member, emailChange));
            UUID emailRequest = id(connection, "SELECT request_id FROM public.employee_correction_requests "
                    + "WHERE user_id=? AND field_name='email'", member);
            assertEquals("VERIFICATION_REQUIRED", correctionReview(jdbc, admin, member, emailRequest, approval));
            assertTrue(flag(connection, "SELECT NOT EXISTS(SELECT 1 FROM public.employee_correction_reviews "
                    + "WHERE request_id=?)", emailRequest));
            assertThrows(SQLException.class,
                    () -> execute(connection, "DELETE FROM public.employee_correction_acknowledgments"));
            assertThrows(DataAccessException.class,
                    () -> jdbc.queryForObject("SELECT count(*) FROM public.employee_correction_requests", Long.class));
            assertThrows(SQLException.class,
                    () -> execute(connection, "DELETE FROM public.employee_correction_reviews"));
        }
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

    private static String identityRead(JdbcTemplate jdbc, UUID actor, UUID target) {
        return jdbc.queryForObject("SELECT public.epms_employee_identity_read(?, ?)", String.class, actor, target);
    }

    private static String identityEdit(JdbcTemplate jdbc, UUID actor, UUID target, String body) {
        return jdbc.queryForObject("SELECT public.epms_employee_identity_edit(?, ?, ?)",
                String.class, actor, target, body);
    }

    private static String photoSave(JdbcTemplate jdbc, UUID actor, UUID target, long version, byte[] photo,
            boolean remove, String failure) {
        return jdbc.queryForObject("SELECT public.epms_employee_photo_save(?, ?, ?, ?, ?, ?)",
                String.class, actor, target, version, photo, remove, failure);
    }

    private static String correctionSubmit(JdbcTemplate jdbc, UUID actor, UUID target, String body) {
        return jdbc.queryForObject("SELECT public.epms_employee_correction_submit(?, ?, ?)",
                String.class, actor, target, body);
    }

    private static String correctionReview(JdbcTemplate jdbc, UUID actor, UUID target, UUID requestId, String body) {
        return jdbc.queryForObject("SELECT public.epms_employee_correction_review(?, ?, ?, ?)",
                String.class, actor, target, requestId, body);
    }

    private static String departmentBody(String name, boolean active, long version) {
        return """
                {"name":"%s","description":null,"active":%s,"version":%d,"reason":"Fixture change"}
                """.formatted(name, active, version);
    }

    private static String departmentSave(JdbcTemplate jdbc, UUID actor, UUID target, String body) {
        return jdbc.queryForObject("SELECT public.epms_department_save(?, ?, ?)",
                String.class, actor, target, body);
    }

    private static String personalEdit(JdbcTemplate jdbc, UUID actor, UUID target, String body) {
        return jdbc.queryForObject("SELECT public.epms_employee_personal_edit(?, ?, ?)",
                String.class, actor, target, body);
    }

    private static String personalRead(JdbcTemplate jdbc, UUID actor, UUID target) {
        return jdbc.queryForObject("SELECT public.epms_employee_personal_read(?, ?)", String.class, actor, target);
    }

    private static String hrChange(JdbcTemplate jdbc, UUID actor, UUID target, boolean enabled) {
        String profile = jdbc.queryForObject("SELECT public.epms_employee_directory(?, '', 100, 0)", String.class, actor);
        if (profile == null) {
            return "DENIED";
        }
        Long version = jdbc.queryForObject("SELECT (e->>'version')::bigint FROM "
                + "jsonb_array_elements((public.epms_employee_directory(?, '', 100, 0)::jsonb)->'employees') e "
                + "WHERE e->>'userId'=?", Long.class, actor, target.toString());
        return jdbc.queryForObject("SELECT public.epms_employee_hr_position_change(?,?,?,?,?)", String.class,
                actor, target, version, enabled ? "HR_GENERALIST" : "NONE", "Fixture appointment");
    }

    private static String officialBody(UUID department, UUID supervisor, long version) {
        return """
                {"version":%d,"firstName":"Natalie","lastName":"Evans","employeeNumber":"100",
                "departmentId":%s,"supervisorUserId":"%s","jobTitle":null,"workPhone":"555-0100",
                "workPhoneExtension":"100","employmentStartDate":"2026-01-01","employmentType":"Full-time",
                "reason":"Fixture correction"}
                """.formatted(version, department == null ? "null" : "\"" + department + "\"", supervisor);
    }

    private static String officialEdit(JdbcTemplate jdbc, UUID actor, UUID target, String body) {
        return jdbc.queryForObject("SELECT public.epms_employee_official_edit(?, ?, ?)",
                String.class, actor, target, body);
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
