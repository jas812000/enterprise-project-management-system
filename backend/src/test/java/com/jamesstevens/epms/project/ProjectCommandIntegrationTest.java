package com.jamesstevens.epms.project;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.jamesstevens.epms.project.dto.GovernanceDenialView;
import com.jamesstevens.epms.project.repository.ProjectCommandRepository;
import com.jamesstevens.epms.project.service.ProjectNotificationAutomation;
import com.jamesstevens.epms.project.service.ProjectTemporalEligibilityAutomation;
import com.jamesstevens.epms.team.repository.TeamCommandRepository;
import com.jamesstevens.epms.testsupport.EmployeeJobFixture;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.UUID;
import java.util.concurrent.Callable;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.List;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.parallel.Execution;
import org.junit.jupiter.api.parallel.ExecutionMode;
import org.springframework.context.annotation.AnnotationConfigApplicationContext;
import org.springframework.core.env.MapPropertySource;
import org.springframework.dao.DataAccessException;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;

@Testcontainers
@Execution(ExecutionMode.SAME_THREAD)
class ProjectCommandIntegrationTest {

    private static final String B4_RECORD = "SELECT public.epms_project_record_external_evidence(?,?,?,?,?,?,?)";
    private static final String B4_ACTION = "SELECT public.epms_project_external_evidence_action(?,?,?,?,?,?,?,?,?,?)";

    private static final String NOTICE_RETRY = "SELECT public.epms_project_notification_retry(?,?,?)";
    private static final String NOTICE_ESCALATE = "SELECT public.epms_project_system_escalate_notifications(?,?,?)";
    private static final String NOTICE_DISPATCH = "SELECT public.epms_project_system_dispatch_notifications(?)";
    private static final String NOTICE_INBOX = "SELECT public.epms_project_notification_inbox(?,?,?)";
    private static final String NOTICE_RECEIPT = "SELECT public.epms_project_notification_receipt(?,?,?)";
    private static final String TASK_TRANSITION = "SELECT public.epms_task_lifecycle(?,?,?,?,?,?,?)";
    private static final String LIFECYCLE = "SELECT public.epms_project_lifecycle(?,?,?,?,?,?)";
    private static final String INTERIM = "SELECT public.epms_project_interim_review(?,?,?,?,?,?,?,?)";
    private static final String FOLLOWUP = "SELECT public.epms_project_interim_followup(?,?,?,?,?,?,?,?,?)";
    private static final String REQUEST = "SELECT public.epms_project_lifecycle_request(?,?,?,?,?,?,?,?)";
    private static final String BLOCKER = "SELECT public.epms_project_operational_blocker(?,?,?,?,?,?,?,?,?,?,?,?,?)";
    private static final String FINAL_REVIEW = "SELECT public.epms_project_final_review(?,?,?,?,?,?,?,?,?)";
    private static final String RETURNED = "SELECT public.epms_project_returned_workflow(?,?,?,?,?,?,?,?,?,?)";
    private static final String LIFECYCLE_STATE =
            "SELECT lifecycle_status_code=? FROM public.projects WHERE project_id=?";
    private static final String PUBLICATION = "SELECT public.epms_project_publish(?, ?, ?, ?)";
    private static final String ACCEPTANCE = "SELECT (public.epms_project_acceptance_decision(?, ?, ?, ?, ?, ?, ?, ?)"
            + "::jsonb->>'version')::bigint";
    private static final String CRITERIA_VERSION =
            "SELECT version FROM public.epms_project_criteria(?, ?, ?, ?, ?, ?, ?, ?)";
    private static final String SCHEDULE_VERSION =
            "SELECT version FROM public.epms_project_schedule(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)";

    @Container
    static PostgreSQLContainer postgres = new PostgreSQLContainer("postgres:18")
            .withInitScript("rbac-test-db-init.sql");

    private static String runtimePassword;
    private static String testJdbcUrl;

    @BeforeAll
    static void migrate() throws SQLException {
        Flyway flyway = Flyway.configure()
                .dataSource(postgres.getJdbcUrl(), postgres.getUsername(), postgres.getPassword())
                .locations("classpath:db/migration").load();
        Flyway.configure().dataSource(postgres.getJdbcUrl(), postgres.getUsername(), postgres.getPassword())
                .locations("classpath:db/migration").target("61").load().migrate();
        Flyway.configure().dataSource(postgres.getJdbcUrl(), postgres.getUsername(), postgres.getPassword())
                .locations("classpath:db/migration").target("67").load().migrate();
        Flyway.configure().dataSource(postgres.getJdbcUrl(), postgres.getUsername(), postgres.getPassword())
                .locations("classpath:db/migration").target("70").load().migrate();
        flyway.migrate();
        flyway.validate();
        runtimePassword = UUID.randomUUID().toString();
        try (Connection c = DriverManager.getConnection(postgres.getJdbcUrl(),
                postgres.getUsername(), postgres.getPassword())) {
            execute(c, "ALTER ROLE epms_rbac_runtime PASSWORD '" + runtimePassword + "'");
        }
    }

    @BeforeEach
    void isolateDatabase() throws SQLException {
        // Clone the migrated database, not another test's committed organization.
        String database = "epms_case_" + UUID.randomUUID().toString().replace("-", "");
        String template = postgres.getDatabaseName();
        assertTrue(template.matches("[a-zA-Z0-9_]+"));
        try (Connection admin = DriverManager.getConnection(databaseUrl("postgres"),
                postgres.getUsername(), postgres.getPassword())) {
            execute(admin, "CREATE DATABASE " + database + " TEMPLATE " + template);
        }
        testJdbcUrl = databaseUrl(database);
        try (Connection c = connect()) {
            assertEquals(database, scalar(c, "SELECT current_database()"));
            assertTrue(flag(c, "SELECT count(*)=0 FROM public.organizations"));
        }
        // The Testcontainers instance owns all clones and removes them when it stops.
    }

    private static String databaseUrl(String database) {
        String original = postgres.getJdbcUrl();
        String path = "/" + postgres.getDatabaseName();
        String result = original.replaceFirst(java.util.regex.Pattern.quote(path) + "(?=\\?|$)", "/" + database);
        assertNotEquals(original, result);
        return result;
    }

    private static JdbcTemplate runtimeJdbc() {
        return new JdbcTemplate(new DriverManagerDataSource(testJdbcUrl + "&socketTimeout=20",
                "epms_rbac_runtime", runtimePassword));
    }

    @Test
    void scannerConnectionHasOnlyProtectedOperations() throws SQLException {
        try (Connection owner = connect()) {
            assertTrue(flag(owner, "SELECT public.epms_project_scanner_boundary_valid()"));
        }
        try (Connection scanner = DriverManager.getConnection(testJdbcUrl, "epms_attachment_scanner",
                "scanner-test-only-local-container-password")) {
            assertEquals("epms_attachment_scanner", scalar(scanner, "SELECT session_user"));
            assertTrue(flag(scanner, "SELECT count(*)=0 FROM public.epms_project_scanner_claim()"));
            assertThrows(SQLException.class, () -> scalar(scanner,
                    "SELECT count(*) FROM public.project_attachment_quarantine"));
            assertThrows(SQLException.class, () -> scalar(scanner,
                    "SELECT public.epms_project_attachment_record_scan(?,?,?,?)",
                    UUID.randomUUID(), "0".repeat(64), "CLEAN", "Unauthorized direct scan"));
        }
    }

    @Test
    @org.junit.jupiter.api.condition.EnabledIfSystemProperty(named = "epms.test.clamav.port", matches = "[0-9]+")
    void scheduledScannerPersistsCleanAndInfectedResults() throws Exception {
        try (Connection c = connect()) {
            UUID org = id(c, "INSERT INTO public.organizations(name) VALUES ('Scanner fixture') RETURNING organization_id");
            UUID manager = user(c, org, "scanManager");
            grantNotificationTestRole(c, manager, "PROJECT_MANAGER");
            UUID project = archivedNotificationProject(manager, "Scanner fixture project");
            UUID clean = queuedScanFixture(c, org, project, manager, "EPMS clean fixture");
            String testSignature = "X5O!P%@AP[4\\PZX54(P^)7CC)7}$EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*";
            UUID infected = queuedScanFixture(c, org, project, manager, testSignature);
            UUID brandingAdmin = user(c, org, "scannerBrandingAdmin");
            EmployeeJobFixture.seed(c, brandingAdmin, "SYSTEM_ADMIN");
            grantNotificationTestRole(c, brandingAdmin, "SYSTEM_ADMIN");
            byte[] logo = brandingPng(false);
            branding(runtimeJdbc(), brandingAdmin, "UPLOAD", logo);
            try (var context = new AnnotationConfigApplicationContext()) {
                context.getEnvironment().getPropertySources().addFirst(new MapPropertySource("scanner-test",
                        java.util.Map.of("epms.project.attachments.scanner.enabled", "true",
                                "epms.project.attachments.scanner.jdbc-url", testJdbcUrl,
                                "epms.project.attachments.scanner.username", "epms_attachment_scanner",
                                "epms.project.attachments.scanner.password", "scanner-test-only-local-container-password",
                                "epms.project.attachments.scanner.port", System.getProperty("epms.test.clamav.port"),
                                "epms.project.attachments.scanner.delay-ms", "100")));
                context.register(com.jamesstevens.epms.project.service.ProjectAttachmentScannerAutomation.class);
                context.refresh();
                long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(30);
                while (!flag(c, "SELECT count(*)=2 FROM public.project_attachment_scan_history "
                        + "WHERE attachment_id IN (?,?)", clean, infected) && System.nanoTime() < deadline) {
                    Thread.sleep(100);
                }
                assertEquals("CLEAN", scalar(c, "SELECT public.epms_project_attachment_effective_status(?)", clean));
                assertEquals("INFECTED", scalar(c, "SELECT public.epms_project_attachment_effective_status(?)", infected));
                assertTrue(flag(c, "SELECT count(*)=0 FROM public.project_attachment_scan_leases"));
                assertTrue(java.util.Arrays.equals(logo, publishedLogo(runtimeJdbc(), brandingAdmin)));
            }
        }
    }

    @Test
    void appearancePreferencesAreAccountScopedAndVersioned() throws SQLException {
        try (Connection c = connect()) {
            UUID org = id(c, "INSERT INTO public.organizations(name) VALUES ('Appearance fixture') RETURNING organization_id");
            UUID first = user(c, org, "appearanceFirst");
            UUID second = user(c, org, "appearanceSecond");
            JdbcTemplate jdbc = runtimeJdbc();
            String command = "SELECT public.epms_appearance_preferences(?,?,?,?,?,?)";
            String defaults = jdbc.queryForObject(command, String.class, first, false, null, null, null, null);
            assertNotNull(defaults);
            assertTrue(defaults.contains("\"theme\": \"SYSTEM\""));
            String saved = jdbc.queryForObject(command, String.class, first, true, 0L, "DARK", "COMPACT", "COLLAPSED");
            assertNotNull(saved);
            assertTrue(saved.contains("\"version\": 1"));
            assertEquals(saved, jdbc.queryForObject(command, String.class, first, false, null, null, null, null));
            assertEquals(defaults, jdbc.queryForObject(command, String.class, second, false, null, null, null, null));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(command, String.class,
                    first, true, 0L, "LIGHT", "COMFORTABLE", "EXPANDED"));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(command, String.class,
                    first, true, 1L, "OTHER", "COMPACT", "COLLAPSED"));
            assertThrows(DataAccessException.class, () -> jdbc.update("DELETE FROM public.user_appearance_preferences"));
            assertNull(jdbc.queryForObject(command, String.class, UUID.randomUUID(), false, null, null, null, null));
        }
    }

    @Test
    void organizationLogoLeasePreservesPublishedContent() throws SQLException {
        try (Connection c = connect()) {
            UUID org = id(c, "INSERT INTO public.organizations(name) VALUES ('Branding fixture') RETURNING organization_id");
            UUID admin = user(c, org, "brandingAdmin");
            EmployeeJobFixture.seed(c, admin, "SYSTEM_ADMIN");
            UUID member = user(c, org, "brandingMember");
            UUID organizationAdmin = user(c, org, "brandingOrgAdmin");
            EmployeeJobFixture.seed(c, organizationAdmin, "ORG_ADMIN");
            UUID securityAdmin = user(c, org, "brandingSecurityAdmin");
            EmployeeJobFixture.seed(c, securityAdmin, "SYSTEM_ADMIN");
            grantNotificationTestRole(c, admin, "SYSTEM_ADMIN");
            grantNotificationTestRole(c, organizationAdmin, "ORG_ADMIN");
            grantNotificationTestRole(c, securityAdmin, "SYSTEM_ADMIN");
            JdbcTemplate jdbc = runtimeJdbc();
            byte[] first = brandingPng(false);
            byte[] second = brandingPng(true);
            assertNull(branding(jdbc, member, "UPLOAD", first));
            assertNull(branding(jdbc, member, "REMOVE", null));
            assertNull(publishedLogo(jdbc, member));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                    "SELECT count(*) FROM public.organization_branding", Integer.class));
            assertTrue(flag(c, "SELECT public.epms_project_scanner_boundary_valid()"));
            try (Connection scanner = DriverManager.getConnection(testJdbcUrl, "epms_attachment_scanner",
                    "scanner-test-only-local-container-password")) {
                assertThrows(SQLException.class, () -> scalar(scanner, "SELECT count(*) FROM public.organization_branding"));
                assertThrows(SQLException.class, () -> scalar(scanner, "SELECT public.epms_organization_logo(?)", member));
                assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                        "SELECT count(*) FROM public.epms_project_scanner_claim()", Integer.class));
                assertTrue(branding(jdbc, admin, "UPLOAD", first).contains("QUARANTINED"));
                assertNull(publishedLogo(jdbc, member));
                finishBranding(scanner, "CLEAN");
                assertTrue(java.util.Arrays.equals(first, publishedLogo(jdbc, member)));
                verifyBrandingReplacement(c, scanner, jdbc, org, admin, member, first, second);
                assertTrue(branding(jdbc, organizationAdmin, "UPLOAD", first).contains("QUARANTINED"));
                finishBranding(scanner, "CLEAN");
                assertTrue(java.util.Arrays.equals(first, publishedLogo(jdbc, member)));
                assertTrue(branding(jdbc, organizationAdmin, "REMOVE", null).contains("NONE"));
                assertNull(publishedLogo(jdbc, member));
                branding(jdbc, admin, "UPLOAD", second);
                finishBranding(scanner, "CLEAN");
                branding(jdbc, organizationAdmin, "UPLOAD", first);
                revokeManagementRole(c, admin, organizationAdmin, "ORG_ADMIN");
                finishBranding(scanner, "CLEAN");
                assertTrue(java.util.Arrays.equals(second, publishedLogo(jdbc, member)));
                assertTrue(flag(c, "SELECT status='CANCELLED' FROM public.organization_branding"));
                assertNull(branding(jdbc, organizationAdmin, "REMOVE", null));
                branding(jdbc, admin, "UPLOAD", first);
                revokeManagementRole(c, securityAdmin, admin, "SYSTEM_ADMIN");
                finishBranding(scanner, "CLEAN");
                assertTrue(java.util.Arrays.equals(second, publishedLogo(jdbc, member)));
                assertTrue(flag(c, "SELECT status='CANCELLED' FROM public.organization_branding"));
            }
            assertTrue(branding(jdbc, securityAdmin, "REMOVE", null).contains("NONE"));
            assertNull(publishedLogo(jdbc, member));
            assertTrue(flag(c, "SELECT count(*)=3 FROM public.organization_branding_history WHERE operation='DENIED'"));
            assertThrows(SQLException.class, () -> execute(c, "DELETE FROM public.organization_branding_history"));
        }
    }

    @Test
    void applicationBrandingUsesCurrentAuthorityAndRetainsLogo() throws SQLException {
        try (Connection c = connect()) {
            UUID org = id(c, "INSERT INTO public.organizations(name) VALUES ('Application branding fixture') RETURNING organization_id");
            UUID admin = user(c, org, "applicationBrandingAdmin");
            EmployeeJobFixture.seed(c, admin, "ORG_ADMIN");
            grantNotificationTestRole(c, admin, "ORG_ADMIN");
            UUID member = user(c, org, "applicationBrandingMember");
            JdbcTemplate jdbc = runtimeJdbc();
            String command = "SELECT public.epms_organization_application_name(?,?,?)";
            assertTrue(branding(jdbc, member, "READ", null).contains("Enterprise Project Management System"));
            assertNull(jdbc.queryForObject(command, String.class, member, 0L, "Denied name"));
            assertNull(jdbc.queryForObject(command, String.class, UUID.randomUUID(), 0L, "Denied name"));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(command, String.class, admin, 0L, " "));
            byte[] logo = brandingPng(false);
            branding(jdbc, admin, "UPLOAD", logo);
            try (Connection scanner = DriverManager.getConnection(testJdbcUrl, "epms_attachment_scanner",
                    "scanner-test-only-local-container-password")) {
                finishBranding(scanner, "CLEAN");
            }
            assertTrue(jdbc.queryForObject(command, String.class, admin, 0L, "Acme Projects").contains("Acme Projects"));
            assertTrue(branding(jdbc, member, "READ", null).contains("Acme Projects"));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(command, String.class, admin, 0L, "Stale name"));
            assertTrue(java.util.Arrays.equals(logo, publishedLogo(jdbc, member)));
            assertTrue(java.util.Arrays.equals(logo, jdbc.queryForObject(
                    "SELECT public.epms_display_branding_logo(?)", byte[].class, member)));
            String display = jdbc.queryForObject("SELECT public.epms_display_branding(?)", String.class, member);
            assertTrue(display.contains("Acme Projects"));
            assertTrue(display.contains("Application branding fixture"));
            assertFalse(display.contains("canManageLogo"));
            assertFalse(display.contains("applicationNameVersion"));
            UUID external = jdbc.queryForObject("SELECT public.epms_stakeholder_enroll(?,?,?,?,?,?,?)",
                    UUID.class, admin, "Agency", "Representative", UUID.randomUUID() + "@agency.example.invalid",
                    "Receiving Agency", "Branding fixture",
                    "$argon2id$v=19$m=65536,t=3,p=1$abcdefghijklmnopqrstuv$abcdefghijklmnopqrstuvwxyz");
            assertEquals(display, jdbc.queryForObject("SELECT public.epms_display_branding(?)",
                    String.class, external));
            assertTrue(java.util.Arrays.equals(logo, jdbc.queryForObject(
                    "SELECT public.epms_display_branding_logo(?)", byte[].class, external)));
            assertNull(branding(jdbc, external, "READ", null));
            assertNull(jdbc.queryForObject("SELECT public.epms_display_branding(?)", String.class,
                    UUID.randomUUID()));
            assertNull(jdbc.queryForObject("SELECT public.epms_display_branding_logo(?)", byte[].class,
                    UUID.randomUUID()));
            assertTrue(jdbc.queryForObject(command, String.class, admin, 1L,
                    "Enterprise Project Management System").contains("Enterprise Project Management System"));
            assertTrue(java.util.Arrays.equals(logo, publishedLogo(jdbc, member)));
            assertTrue(flag(c, "SELECT count(*)=2 FROM public.organization_branding_history WHERE operation='APPLICATION_NAME'"));
            assertThrows(DataAccessException.class, () -> jdbc.update("UPDATE public.organization_branding SET application_name='Bypass'"));
        }
    }

    private static void verifyBrandingReplacement(Connection c, Connection scanner, JdbcTemplate jdbc,
            UUID org, UUID admin, UUID member, byte[] first, byte[] second) throws SQLException {
        branding(jdbc, admin, "UPLOAD", second);
        finishBranding(scanner, "ERROR");
        assertTrue(java.util.Arrays.equals(first, publishedLogo(jdbc, member)));
        assertTrue(flag(scanner, "SELECT count(*)=0 FROM public.epms_project_scanner_claim()"));
        execute(c, "UPDATE public.organization_branding SET last_attempt_at=clock_timestamp()-interval '2 minutes' "
                + "WHERE organization_id=?", org);
        finishBranding(scanner, "INFECTED");
        assertTrue(java.util.Arrays.equals(first, publishedLogo(jdbc, member)));
        assertTrue(flag(c, "SELECT candidate_content IS NULL FROM public.organization_branding WHERE organization_id=?", org));
        branding(jdbc, admin, "UPLOAD", second);
        finishBranding(scanner, "CLEAN");
        assertTrue(java.util.Arrays.equals(second, publishedLogo(jdbc, member)));
        assertTrue(flag(c, "SELECT count(*)=2 FROM public.organization_branding_history WHERE operation='CLEAN'"));
    }

    private static void finishBranding(Connection scanner, String outcome) throws SQLException {
        String finish = "SELECT public.epms_project_scanner_finish(?,?,?,?)";
        try (PreparedStatement statement = scanner.prepareStatement(
                "SELECT attachment_id,token,sha256 FROM public.epms_project_scanner_claim()");
                ResultSet claim = statement.executeQuery()) {
            assertTrue(claim.next());
            UUID logoId = claim.getObject(1, UUID.class);
            UUID token = claim.getObject(2, UUID.class);
            String hash = claim.getString(3);
            assertThrows(SQLException.class, () -> flag(scanner, finish, logoId, UUID.randomUUID(), hash, outcome));
            assertThrows(SQLException.class, () -> flag(scanner, finish, logoId, token, "0".repeat(64), outcome));
            assertTrue(flag(scanner, finish, logoId, token, hash, outcome));
            assertThrows(SQLException.class, () -> flag(scanner, finish, logoId, token, hash, outcome));
        }
    }

    private static String branding(JdbcTemplate jdbc, UUID actor, String action, byte[] content) {
        return jdbc.queryForObject("SELECT public.epms_organization_branding(?,?,?)", String.class, actor, action, content);
    }

    private static byte[] publishedLogo(JdbcTemplate jdbc, UUID actor) {
        return jdbc.queryForObject("SELECT public.epms_organization_logo(?)", byte[].class, actor);
    }

    private static byte[] brandingPng(boolean second) {
        return java.util.Base64.getDecoder().decode(second
                ? "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYPgPAAEDAQAIicLsAAAAAElFTkSuQmCC"
                : "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC");
    }

    private static UUID queuedScanFixture(Connection c, UUID org, UUID project, UUID manager, String content)
            throws SQLException {
        byte[] bytes = content.getBytes(java.nio.charset.StandardCharsets.US_ASCII);
        UUID id = id(c, """
                INSERT INTO public.project_attachments(organization_id,project_id,uploader_user_id,filename,
                media_type,content_sha256,content_size) VALUES(?,?,?,'fixture.txt','text/plain',
                encode(sha256(?),'hex'),?) RETURNING attachment_id
                """, org, project, manager, bytes, bytes.length);
        execute(c, "INSERT INTO public.project_attachment_quarantine(attachment_id,content) VALUES(?,?)", id, bytes);
        return id;
    }

    @Test
    void recipientJobLossCannotRestorePriorAgreement() throws SQLException {
        try (Connection c = connect()) {
            UUID org = id(c, "INSERT INTO public.organizations(name) VALUES ('Recipient job fixture') RETURNING organization_id");
            UUID admin = user(c, org, "recipientJobAdmin");
            EmployeeJobFixture.seed(c, admin, "ORG_ADMIN");
            grantNotificationTestRole(c, admin, "ORG_ADMIN");
            UUID systemAdmin = user(c, org, "recipientJobSystemAdmin");
            EmployeeJobFixture.seed(c, systemAdmin, "SYSTEM_ADMIN");
            grantNotificationTestRole(c, systemAdmin, "SYSTEM_ADMIN");
            UUID manager = user(c, org, "recipientJobManager");
            EmployeeJobFixture.seed(c, manager, "PROJECT_MANAGER");
            grantNotificationTestRole(c, manager, "PROJECT_MANAGER");
            UUID recipient = user(c, org, "recipientJobMember");
            EmployeeJobFixture.department(c, recipient, "PROJECT_MANAGEMENT");
            grantNotificationTestRole(c, recipient, "MEMBER");
            JdbcTemplate jdbc = runtimeJdbc();
            UUID project = jdbc.queryForObject("SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)",
                    UUID.class, manager, "CREATE", null, null, "Recipient job loss example", null, null, null, null);
            assertNotNull(project);
            assertEquals(1L, jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)",
                    Long.class, admin, "APPOINT_PM", project, 0L, manager, "Appoint manager"));
            assertEquals(2L, jdbc.queryForObject(CRITERIA_VERSION, Long.class, manager, "SAVE", project,
                    1L, null, "Recipient criterion", "Measure", "Evidence"));
            UUID criterion = id(c, "SELECT criterion_id FROM public.project_acceptance_criteria WHERE project_id=?", project);
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(ACCEPTANCE, Long.class, manager,
                    "DESIGNATE", project, 2L, recipient, null, null, "Baseline grant only"));
            String job = "SELECT public.epms_employee_job_change(?,?,?,?,?)";
            long version = ((Number) scalar(c, "SELECT version FROM public.users WHERE user_id=?", recipient)).longValue();
            assertEquals("GRANTED", jdbc.queryForObject(job, String.class, systemAdmin, recipient,
                    version, "MEMBER", "Assign recipient job"));
            assertEquals(3L, jdbc.queryForObject(ACCEPTANCE, Long.class, manager, "DESIGNATE", project,
                    2L, recipient, null, null, "Designate eligible recipient"));
            assertEquals(4L, jdbc.queryForObject(ACCEPTANCE, Long.class, recipient, "AGREEMENT", project,
                    3L, criterion, 1L, true, "Agree"));
            assertEquals("AGREED/PENDING", criterionStatus(manager, project));
            version = ((Number) scalar(c, "SELECT version FROM public.users WHERE user_id=?", recipient)).longValue();
            assertEquals("GRANTED", jdbc.queryForObject(job, String.class, systemAdmin, recipient,
                    version, "NONE", "Remove recipient job"));
            assertTrue(flag(c, "SELECT public.epms_employee_role_active(?, 'MEMBER')", recipient));
            assertNull(criterionStatus(recipient, project));
            assertEquals("PENDING/PENDING", criterionStatus(manager, project));
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.project_acceptance_invalidation_history i
                    JOIN public.project_acceptance_decision_history h ON h.event_id=i.decision_event_id
                    WHERE h.project_id=? AND i.cause='RECIPIENT_ELIGIBILITY_LOST'
                    AND i.source_table='employee_job_assignments'
                    """, project));
            version = ((Number) scalar(c, "SELECT version FROM public.users WHERE user_id=?", recipient)).longValue();
            assertEquals("GRANTED", jdbc.queryForObject(job, String.class, systemAdmin, recipient,
                    version, "MEMBER", "Restore recipient job"));
            assertEquals("PENDING/PENDING", criterionStatus(recipient, project));
            assertEquals(4L, currentVersion(c, project));
        }
    }

    @Test
    void restrictedCommandsEnforceCurrentAuthorityAndVersions() throws Exception {
        try (Connection c = connect()) {
            UUID org = id(c, """
                    INSERT INTO public.organizations(name) VALUES ('Governance test') RETURNING organization_id
                    """);
            UUID admin = user(c, org, "admin");
            EmployeeJobFixture.seed(c, admin, "ORG_ADMIN");
            UUID outsider = user(c, org, "outsider");
            UUID teamAdmin = user(c, org, "teamAdmin");
            EmployeeJobFixture.seed(c, teamAdmin, "SYSTEM_ADMIN");
            execute(c, """
                    INSERT INTO public.security_user_roles(user_id,role_id)
                    SELECT ?,role_id FROM public.security_roles WHERE code='SYSTEM_ADMIN'
                    """, teamAdmin);
            execute(c, """
                    INSERT INTO public.security_user_roles(user_id,role_id)
                    SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'
                    """, admin);
            UUID section = id(c, """
                    SELECT section_id FROM public.project_organizational_sections
                    WHERE organization_id=? AND operational_function_code='PROJECT_ASSURANCE_DELIVERY'
                    """, org);
            ProjectCommandRepository commands = new ProjectCommandRepository(runtimeJdbc());
            assertThrows(DataAccessException.class,
                    () -> commands.updateTerminology(outsider, section, 0, "Assurance", "Lead", null, false, false, null));
            assertEquals(1L, commands.updateTerminology(admin, section, 0, "Assurance", "Lead", null, false, false, null));
            assertThrows(DataAccessException.class,
                    () -> commands.updateTerminology(admin, section, 0, "Stale", "Lead", null, false, false, null));
            assertEquals(2L, commands.updateTerminology(admin, section, 1, null, null, null, true, false, null));
            assertEquals(2, commands.sections(admin).size());
            assertThrows(DataAccessException.class, () -> commands.sections(outsider));
            assertEquals(2, commands.sectionHistory(admin, section, 50, 0).size());
            assertEquals(1, commands.sectionHistory(admin, section, 1, 1).size());
            assertThrows(DataAccessException.class, () -> commands.sectionHistory(outsider, section, 50, 0));
            assertThrows(DataAccessException.class, () -> commands.sectionHistory(admin, UUID.randomUUID(), 50, 0));
            assertThrows(DataAccessException.class, () -> commands.sectionHistory(admin, section, 101, 0));
            verifyNamingOverrides(c, commands, admin, outsider, section);
            UUID team = new TeamCommandRepository(runtimeJdbc())
                    .create(teamAdmin, "Assurance Team", null, false, "Create");
            assertThrows(DataAccessException.class,
                    () -> commands.classifyTeam(outsider, team, section, "REVIEW", -1, "Denied"));
            UUID classification = commands.classifyTeam(admin, team, section, "REVIEW", -1, "Initial");
            assertNotNull(classification);
            assertEquals(classification, commands.classifyTeam(admin, team, section, "REVIEW", 0, "Unchanged"));
            assertThrows(DataAccessException.class,
                    () -> commands.classifyTeam(admin, team, section, "DELIVERY", -1, "Stale"));
            UUID replacement = commands.classifyTeam(admin, team, section, "DELIVERY", 0, "Reclassify");
            assertNotEquals(classification, replacement);
            assertEquals(replacement, commands.classification(admin, team).getFirst().classificationId());
            assertEquals(2, commands.classificationHistory(admin, team, 50, 0).size());
            assertEquals(classification, commands.classificationHistory(admin, team, 1, 1)
                    .getFirst().classificationId());
            assertThrows(DataAccessException.class, () -> commands.classification(outsider, team));
            assertThrows(DataAccessException.class, () -> commands.classificationHistory(outsider, team, 50, 0));
            verifyDenialHistory(c, commands, outsider, teamAdmin, admin);
            assertTrue(flag(c, """
                    SELECT EXISTS (SELECT 1 FROM public.project_team_classifications
                    WHERE classification_id=? AND ended_at IS NOT NULL)
                    """, classification));
            verifyConcurrentGovernance(c, commands, admin, section, team, teamAdmin);
            protectedDraftCommandsPreserveScopeVersionsAndHistory(c, org);
            verifyConcurrentDrafts(c, org);
            verifyProtectedSchedule(c, org);
            verifyProtectedCriteria(c, org);
            verifyInitialRelationships(c, org, admin, teamAdmin);
            UUID emergencyAdmin = user(c, org, "emergencyAdmin");
            EmployeeJobFixture.seed(c, emergencyAdmin, "ORG_ADMIN");
            execute(c, """
                    INSERT INTO public.security_user_roles(user_id,role_id)
                    SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'
                    """, emergencyAdmin);
            verifyEmergencySuccession(c, org, emergencyAdmin, teamAdmin);
            verifyChangedAlternateEligibility(c, org, emergencyAdmin, teamAdmin);
            verifyTeamChanges(c, org, emergencyAdmin, teamAdmin);
            verifyTemporalManagement(c, org, emergencyAdmin);
            verifySecurityVacancies(c, org, emergencyAdmin, teamAdmin);
            verifyBatchFoundations(c);
        }
    }

    private static void verifyBatchFoundations(Connection c) throws SQLException {
        assertTrue(flag(c, """
                SELECT NOT EXISTS (SELECT 1 FROM public.projects d WHERE d.is_archived AND
                  (d.project_manager_user_id IS NOT NULL OR EXISTS (
                    SELECT 1 FROM public.project_management_assignments m
                    WHERE m.project_id=d.project_id AND m.ended_at IS NULL) OR EXISTS (
                    SELECT 1 FROM public.project_team_participations p
                    WHERE p.project_id=d.project_id AND p.ended_at IS NULL)))
                """));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM pg_trigger WHERE tgname='trg_project_archive_postcondition'
                  AND tgenabled='O' AND tgrelid='public.projects'::regclass
                """));
        assertTrue(flag(c, """
                WITH states(s) AS (VALUES ('PLANNED'),('IN_PROGRESS'),('IN_REVIEW'),('RETURNED'),
                  ('DELIVERED'),('COMPLETED'),('ON_HOLD'),('CANCELLED')),
                expected(a,b) AS (VALUES ('PLANNED','IN_PROGRESS'),('IN_PROGRESS','IN_REVIEW'),
                  ('IN_REVIEW','RETURNED'),('IN_REVIEW','DELIVERED'),('RETURNED','IN_PROGRESS'),
                  ('DELIVERED','COMPLETED'))
                SELECT bool_and(public.epms_project_transition_allowed(a.s,b.s,'IN_PROGRESS') =
                  (EXISTS (SELECT 1 FROM expected e WHERE e.a=a.s AND e.b=b.s)
                   OR (a.s IN ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED')
                       AND b.s IN ('ON_HOLD','CANCELLED'))
                   OR (a.s='ON_HOLD' AND b.s IN ('IN_PROGRESS','CANCELLED'))))
                FROM states a CROSS JOIN states b
                """));
        assertTrue(flag(c, """
                SELECT public.epms_project_transition_allowed(NULL,'PLANNED',NULL)
                  AND NOT public.epms_project_transition_allowed(NULL,'DELIVERED',NULL)
                  AND NOT public.epms_project_transition_allowed('ON_HOLD','DELIVERED','RETURNED')
                  AND NOT public.epms_project_transition_allowed('UNKNOWN','CANCELLED',NULL)
                """));
        verifyLifecycleMatrixCoverage(c);
        assertTrue(flag(c, "SELECT count(*)=39 FROM public.project_notification_event_types"));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_notification_event_types
                WHERE code='TASK_ASSIGNMENT_LOST' AND category='PARTICIPATION'
                """));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_notification_event_types
                WHERE code='PROJECT_CALENDAR_REMINDER' AND category='PARTICIPATION'
                """));
        assertTrue(flag(c, """
                SELECT count(*)=3 FROM public.project_notification_event_types
                WHERE (code, category) IN (('FINAL_REVIEW_RECORDED', 'ASSURANCE'),
                    ('RETURNED_CORRECTION_RECORDED', 'ASSURANCE'),
                    ('PROJECT_EXECUTION_RESTARTED', 'LIFECYCLE'))
                """));
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_notification_event_types
                WHERE code IN ('DELIVERY_WORKFLOW_RECORDED','PROJECT_CALENDAR_RECORDED')
                """));
        assertThrows(SQLException.class, () -> execute(c,
                "UPDATE public.project_notification_event_types SET description='Changed' WHERE FALSE"));
        JdbcTemplate jdbc = runtimeJdbc();
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                "SELECT count(*) FROM public.project_notification_event_types", Long.class));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                "SELECT public.epms_project_transition_allowed('PLANNED','IN_PROGRESS',NULL)", Boolean.class));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                "SELECT public.epms_project_archive_postcondition()", Object.class));
    }

    private static void verifyLifecycleMatrixCoverage(Connection c) throws SQLException {
        assertTrue(flag(c, """
                WITH states(s) AS (VALUES ('PLANNED'),('IN_PROGRESS'),('IN_REVIEW'),('RETURNED'),
                  ('DELIVERED'),('COMPLETED'),('ON_HOLD'),('CANCELLED'),('UNKNOWN'),(NULL)),
                expected(a,b) AS (VALUES ('PLANNED','IN_PROGRESS'),('IN_PROGRESS','IN_REVIEW'),
                  ('IN_REVIEW','RETURNED'),('IN_REVIEW','DELIVERED'),('RETURNED','IN_PROGRESS'),
                  ('DELIVERED','COMPLETED')),
                cases AS (
                  SELECT a.s AS source,b.s AS target,r.s AS resume,
                    COALESCE(CASE
                      WHEN a.s IS NULL THEN b.s='PLANNED' AND r.s IS NULL
                      WHEN a.s='ON_HOLD' THEN b.s='CANCELLED' OR (b.s=r.s AND r.s IN
                        ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED'))
                      WHEN a.s IN ('PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED') THEN
                        b.s IN ('ON_HOLD','CANCELLED') OR EXISTS (
                          SELECT 1 FROM expected e WHERE e.a=a.s AND e.b=b.s)
                      ELSE false END,false) AS allowed
                  FROM states a CROSS JOIN states b CROSS JOIN states r
                  WHERE a.s IS NULL OR a.s='ON_HOLD' OR r.s IS NULL)
                SELECT count(*)=280 AND bool_and(
                  public.epms_project_transition_allowed(source,target,resume)=allowed) FROM cases
                """));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM pg_trigger t JOIN pg_proc p ON p.oid=t.tgfoid
                WHERE t.tgrelid='public.projects'::regclass AND t.tgname='trg_project_transition_matrix'
                  AND t.tgenabled='O' AND p.proname='epms_project_transition_matrix_guard'
                  AND p.prosecdef AND pg_get_userbyid(p.proowner)='epms_rbac_function_owner'
                """));
        assertTrue(flag(c, """
                SELECT bool_and(NOT has_function_privilege(r.rol,
                  'public.epms_project_transition_allowed(text,text,text)','EXECUTE')
                  AND NOT has_function_privilege(r.rol,
                  'public.epms_project_transition_matrix_guard()','EXECUTE')
                  AND NOT has_column_privilege(r.rol,'public.projects','lifecycle_status_code','UPDATE')
                  AND NOT has_column_privilege(r.rol,'public.projects','resume_status_code','UPDATE'))
                FROM (VALUES ('epms_app'),('epms_rbac_runtime'),('epms_bootstrap_runtime')) r(rol)
                """));
    }

    private static void verifyConcurrentGovernance(Connection c, ProjectCommandRepository commands,
            UUID admin, UUID section, UUID team, UUID securityAdmin) throws Exception {
        List<String> terminology = race(
                () -> commands.updateTerminology(admin, section, 4, "Assurance Alpha", "Lead Alpha",
                        null, false, false, null),
                () -> commands.updateTerminology(admin, section, 4, "Assurance Beta", "Lead Beta",
                        null, false, false, null));
        assertEquals(List.of("40001", "OK"), terminology);
        assertEquals(5, commands.sectionHistory(admin, section, 50, 0).size());
        UUID other = id(c, """
                SELECT section_id FROM public.project_organizational_sections WHERE section_id<>?
                """, section);
        List<String> duplicate = race(
                () -> commands.updateTerminology(admin, section, 5, "Unified Operations", "Lead Alpha",
                        null, false, false, null),
                () -> commands.updateTerminology(admin, other, 0, "Unified Operations", "Operations Director",
                        null, false, false, null));
        assertEquals(List.of("23505", "OK"), duplicate);
        long sectionVersion = ((Number) scalar(c,
                "SELECT version FROM public.project_organizational_sections WHERE section_id=?", section)).longValue();
        long otherVersion = ((Number) scalar(c,
                "SELECT version FROM public.project_organizational_sections WHERE section_id=?", other)).longValue();
        List<String> similar = race(
                () -> commands.updateTerminology(admin, section, sectionVersion, "Operations Center", "Lead Alpha",
                        null, false, false, null),
                () -> commands.updateTerminology(admin, other, otherVersion, "Operations Centr", "Operations Director",
                        null, false, false, null));
        assertEquals(List.of("23514", "OK"), similar);
        List<String> classification = race(
                () -> commands.classifyTeam(admin, team, section, "REVIEW", 1, "Concurrent review"),
                () -> commands.classifyTeam(admin, team, section, "RETURN_ASSESSMENT", 1, "Concurrent returned"));
        assertEquals(List.of("40001", "OK"), classification);
        assertEquals(3, commands.classificationHistory(admin, team, 50, 0).size());
        assertEquals(1, commands.classification(admin, team).size());
        long crossVersion = ((Number) scalar(c,
                "SELECT version FROM public.project_organizational_sections WHERE section_id=?", section)).longValue();
        String nextFunction = "DELIVERY";
        assertEquals(List.of("OK", "OK"), race(
                () -> commands.updateTerminology(admin, section, crossVersion, "Assurance Cross", "Lead Alpha",
                        null, false, false, null),
                () -> commands.classifyTeam(admin, team, section, nextFunction, 2, "Cross-operation acceptance")));
        assertEquals(crossVersion + 1, ((Number) scalar(c,
                "SELECT version FROM public.project_organizational_sections WHERE section_id=?", section)).longValue());
        assertEquals(4, commands.classificationHistory(admin, team, 50, 0).size());
        UUID org = id(c, "SELECT organization_id FROM public.users WHERE user_id=?", admin);
        verifyConcurrentDeactivation(c, commands, org, section, securityAdmin);
        UUID assignment = id(c, """
                SELECT a.assignment_id FROM public.security_user_roles a
                JOIN public.security_roles r ON r.role_id=a.role_id
                WHERE a.user_id=? AND r.code='ORG_ADMIN' AND a.revoked_at IS NULL
                """, admin);
        long version = ((Number) scalar(c,
                "SELECT version FROM public.project_organizational_sections WHERE section_id=?", section)).longValue();
        List<String> revocation = race(
                () -> runtimeJdbc().queryForObject("SELECT public.epms_rbac_revoke_role(?, ?, ?)",
                        UUID.class, securityAdmin, assignment, "Concurrent authority revocation"),
                () -> commands.updateTerminology(admin, section, version, "Independent Assurance", "Lead Alpha",
                        null, false, false, null));
        assertTrue(revocation.equals(List.of("OK", "OK")) || revocation.equals(List.of("42501", "OK")));
        long after = ((Number) scalar(c,
                "SELECT version FROM public.project_organizational_sections WHERE section_id=?", section)).longValue();
        assertEquals(version + (revocation.contains("42501") ? 0 : 1), after);
        int denials = commands.denials(securityAdmin, 50, 0).size();
        assertThrows(DataAccessException.class, () -> commands.updateTerminology(admin, section, after,
                "Forbidden Change", "Forbidden Title", null, false, false, null));
        assertEquals(denials + 1, commands.denials(securityAdmin, 50, 0).size());
        assertEquals(after, ((Number) scalar(c,
                "SELECT version FROM public.project_organizational_sections WHERE section_id=?", section)).longValue());
    }

    private static void verifyConcurrentDeactivation(Connection c, ProjectCommandRepository commands,
            UUID org, UUID section, UUID securityAdmin) throws Exception {
        UUID actor = user(c, org, "ConcurrentDisable");
        EmployeeJobFixture.seed(c, actor, "SYSTEM_ADMIN");
        execute(c, """
                INSERT INTO public.security_user_roles(user_id,role_id)
                SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'
                """, actor);
        long before = ((Number) scalar(c,
                "SELECT version FROM public.project_organizational_sections WHERE section_id=?", section)).longValue();
        List<String> results = race(
                () -> runtimeJdbc().queryForObject(DISABLE_ACCOUNT,
                        UUID.class, securityAdmin, actor, "ACCOUNT_SECURITY", "Concurrent deactivation"),
                () -> commands.updateTerminology(actor, section, before, "Independent Services", "Services Lead",
                        null, false, false, null));
        assertTrue(results.equals(List.of("OK", "OK")) || results.equals(List.of("42501", "OK")));
        assertTrue(flag(c, "SELECT NOT is_active FROM public.users WHERE user_id=?", actor));
        long after = ((Number) scalar(c,
                "SELECT version FROM public.project_organizational_sections WHERE section_id=?", section)).longValue();
        assertEquals(before + (results.contains("42501") ? 0 : 1), after);
        int denials = commands.denials(securityAdmin, 50, 0).size();
        assertThrows(DataAccessException.class, () -> commands.updateTerminology(actor, section, after,
                "Forbidden Change", "Forbidden Title", null, false, false, null));
        assertEquals(denials + 1, commands.denials(securityAdmin, 50, 0).size());
        assertEquals(after, ((Number) scalar(c,
                "SELECT version FROM public.project_organizational_sections WHERE section_id=?", section)).longValue());
    }

    private static List<String> race(
            Callable<?> first, Callable<?> second) throws Exception {
        CyclicBarrier barrier = new CyclicBarrier(2);

        try (ExecutorService executor = Executors.newFixedThreadPool(2)) {
            Future<String> one = executor.submit(() -> outcome(barrier, first));
            Future<String> two = executor.submit(() -> outcome(barrier, second));

            try {
                return java.util.stream.Stream.of(
                                one.get(30, TimeUnit.SECONDS),
                                two.get(30, TimeUnit.SECONDS))
                        .sorted().toList();
            } finally {
                executor.shutdownNow();
            }
        }
    }

    private static String outcome(CyclicBarrier barrier, Callable<?> operation) throws Exception {
        barrier.await(10, TimeUnit.SECONDS);
        try {
            operation.call();
            return "OK";
        } catch (DataAccessException exception) {
            Throwable cause = exception.getMostSpecificCause();
            if (cause instanceof SQLException sql) {
                return sql.getSQLState();
            }
            throw exception;
        }
    }

    private static void verifyDenialHistory(Connection c, ProjectCommandRepository commands,
            UUID outsider, UUID securityAdmin, UUID orgAdmin) throws SQLException {
        assertEquals(7, commands.denials(securityAdmin, 50, 0).size());
        assertEquals(6, commands.denials(securityAdmin, 6, 0).stream()
                .map(GovernanceDenialView::operation).distinct().count());
        assertThrows(DataAccessException.class, () -> commands.denials(orgAdmin, 50, 0));
        assertThrows(DataAccessException.class, () -> commands.denials(outsider, 50, 0));
        assertEquals(9, commands.denials(securityAdmin, 50, 0).size());
        assertTrue(flag(c, """
                SELECT NOT has_table_privilege('epms_rbac_runtime',
                    'public.project_governance_denial_history','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
                AND NOT has_function_privilege('epms_rbac_runtime',
                    'public.epms_project_record_denial(uuid,text)','EXECUTE')
                AND NOT has_function_privilege('epms_rbac_runtime',
                    'public.epms_project_command_team_classification(uuid,uuid,uuid,text,bigint,text)','EXECUTE')
                """));
        assertThrows(SQLException.class, () -> execute(c, "DELETE FROM public.project_governance_denial_history"));
        assertThrows(SQLException.class, () -> execute(c, "TRUNCATE public.project_governance_denial_history"));
        assertThrows(SQLException.class, () -> execute(c,
                "UPDATE public.project_governance_denial_history SET operation='SECTIONS'"));
    }

    private static void verifyNamingOverrides(Connection c, ProjectCommandRepository commands,
            UUID admin, UUID outsider, UUID section) throws SQLException {
        assertThrows(DataAccessException.class, () -> commands.updateTerminology(admin, section,
                2, "Independent Assurance", "Project Manager", null, false, true, "Not permitted"));
        assertThrows(DataAccessException.class, () -> commands.updateTerminology(admin, section,
                2, "Independent Assurance", "Project Managr", null, false, false, null));
        assertThrows(DataAccessException.class, () -> commands.updateTerminology(outsider, section,
                2, "Independent Assurance", "Project Managr", null, false, true, "Denied"));
        assertEquals(3L, commands.updateTerminology(admin, section,
                2, "Independent Assurance", "Project Managr", null, false, true, "Independent title"));
        var history = commands.sectionHistory(admin, section, 1, 0).getFirst();
        assertTrue(history.similarityOverride());
        assertEquals("Independent title", history.overrideReason());
        assertTrue(history.similarityConflicts().contains("Project Manager"));
        assertThrows(DataAccessException.class, () -> commands.updateTerminology(admin, section,
                2, "Independent Assurance", "New Title", null, false, false, null));
        assertEquals(4L, commands.updateTerminology(admin, section, 3, null, null, null, true, false, null));
        assertTrue(flag(c, """
                SELECT NOT has_function_privilege('epms_app',
                'public.epms_project_command_section_terminology(uuid,uuid,bigint,text,text,text,boolean,boolean,text)',
                'EXECUTE') AND NOT has_table_privilege('epms_rbac_runtime',
                'public.project_section_naming_history','INSERT,UPDATE,DELETE,TRUNCATE')
                """));
    }

    @Test
    void temporalEligibilityObservationIsClockDrivenAndProtected() throws SQLException {
        try (Connection c = connect()) {
            c.setAutoCommit(false);
            try {
                UUID org = id(c, """
                        INSERT INTO public.organizations(name) VALUES ('Temporal eligibility test')
                        RETURNING organization_id
                        """);
                UUID manager = user(c, org, "temporalManager");
                EmployeeJobFixture.seed(c, manager, "PROJECT_MANAGER");
                UUID future = user(c, org, "temporalFuture");
                EmployeeJobFixture.seed(c, future, "PROJECT_MANAGER");
                UUID expired = id(c, """
                        INSERT INTO public.security_user_roles(user_id,role_id,valid_from,valid_until)
                        SELECT ?,role_id,clock_timestamp()-interval '1 hour',clock_timestamp()+interval '2 seconds'
                        FROM public.security_roles WHERE code='PROJECT_MANAGER' RETURNING assignment_id
                        """, manager);
                UUID current = id(c, """
                        INSERT INTO public.security_user_roles(user_id,role_id,valid_until)
                        SELECT ?,role_id,clock_timestamp()+interval '1 day'
                        FROM public.security_roles WHERE code='PROJECT_MANAGER' RETURNING assignment_id
                        """, future);
                String authority = "SELECT public.epms_project_role_allowed(?,?,'PROJECT_MANAGER','PROJECT_UPDATE')";
                String sweep = "SELECT public.epms_project_system_observe_expirations()";
                assertTrue(flag(c, authority, manager, org));
                execute(c, "SET LOCAL ROLE epms_rbac_runtime");
                scalar(c, sweep);
                execute(c, "RESET ROLE");
                assertTrue(flag(c, """
                        SELECT count(*)=0 FROM public.project_temporal_role_expiration_events
                        WHERE assignment_id IN (?,?)
                        """, expired, current));
                execute(c, "SELECT pg_sleep(2.1)");
                assertTrue(flag(c, "SELECT NOT public.epms_project_role_allowed(?,?,'PROJECT_MANAGER',"
                        + "'PROJECT_UPDATE')", manager, org));
                assertTrue(flag(c, authority, future, org));
                java.sql.Savepoint checkpoint = c.setSavepoint();
                execute(c, "SET LOCAL ROLE epms_rbac_runtime");
                scalar(c, sweep);
                scalar(c, sweep);
                execute(c, "RESET ROLE");
                assertTrue(flag(c, """
                        SELECT count(*)=1 FROM public.project_temporal_role_expiration_events
                        WHERE assignment_id=? AND processor_kind='SYSTEM' AND observed_at>=expired_at
                        """, expired));
                assertTrue(flag(c, """
                        SELECT count(*)=0 FROM public.project_temporal_role_expiration_events WHERE assignment_id=?
                        """, current));
                assertTrue(flag(c, """
                        SELECT NOT has_table_privilege('epms_rbac_runtime',
                         'public.project_temporal_role_expiration_events','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
                         AND NOT has_table_privilege('epms_rbac_runtime',
                         'public.project_temporal_eligibility_impacts','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
                         AND NOT has_function_privilege('epms_app',
                         'public.epms_project_system_observe_expirations()','EXECUTE')
                        """));
                c.rollback(checkpoint);
                c.releaseSavepoint(checkpoint);
                assertTrue(flag(c, """
                        SELECT count(*)=0 FROM public.project_temporal_role_expiration_events WHERE assignment_id=?
                        """, expired));
            } finally {
                c.rollback();
            }
        }
    }

    @Test
    void temporalSuccessionRetainsSkippedAlternateAndRecordsSystemActor() throws SQLException {
        try (Connection c = connect()) {
            c.setAutoCommit(false);
            try {
                UUID org = id(c, """
                        INSERT INTO public.organizations(name) VALUES ('Temporal succession test')
                        RETURNING organization_id
                        """);
                UUID admin = user(c, org, "temporalSuccessionAdmin");
                EmployeeJobFixture.seed(c, admin, "ORG_ADMIN");
                UUID incumbent = user(c, org, "temporalSuccessionIncumbent");
                EmployeeJobFixture.seed(c, incumbent, "PROJECT_MANAGER");
                UUID first = user(c, org, "temporalSuccessionFirst");
                EmployeeJobFixture.seed(c, first, "PROJECT_MANAGER");
                UUID second = user(c, org, "temporalSuccessionSecond");
                EmployeeJobFixture.seed(c, second, "PROJECT_MANAGER");
                execute(c, """
                        INSERT INTO public.security_user_roles(user_id,role_id)
                        SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'
                        """, admin);
                for (UUID target : List.of(incumbent, first)) {
                    execute(c, """
                            INSERT INTO public.security_user_roles(user_id,role_id,valid_from,valid_until)
                            SELECT ?,role_id,clock_timestamp()-interval '1 hour',clock_timestamp()+interval '5 seconds'
                            FROM public.security_roles WHERE code='PROJECT_MANAGER'
                            """, target);
                }
                execute(c, """
                        INSERT INTO public.security_user_roles(user_id,role_id)
                        SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                        """, second);
                execute(c, "SET LOCAL ROLE epms_rbac_runtime");
                UUID project = id(c, "SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)",
                        incumbent, "CREATE", null, null, "Temporal succession fixture", null, null, null, null);
                assertEquals(1L, scalar(c, "SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)",
                        admin, "APPOINT_PM", project, 0L, incumbent, "Initial"));
                execute(c, "RESET ROLE");
                UUID appointment = alternateIncumbent(c, project, "PM");
                execute(c, "SET LOCAL ROLE epms_rbac_runtime");
                assertNotNull(scalar(c, ALTERNATES, admin, project, "PM", "DESIGNATE", 1L, appointment,
                        1, first, null, "First"));
                assertNotNull(scalar(c, ALTERNATES, admin, project, "PM", "DESIGNATE", 2L, appointment,
                        2, second, null, "Second"));
                execute(c, "RESET ROLE");
                assertTrue(flag(c, "SELECT public.epms_project_effective_pm(?,?,'PROJECT_UPDATE')",
                        incumbent, project));
                execute(c, "SELECT pg_sleep(5.1)");
                assertTrue(flag(c, "SELECT NOT public.epms_project_effective_pm(?,?,'PROJECT_UPDATE')",
                        incumbent, project));
                java.sql.Savepoint checkpoint = c.setSavepoint();
                try {
                    execute(c, "SET LOCAL ROLE epms_rbac_runtime");
                    scalar(c, "SELECT public.epms_project_system_observe_expirations()");
                    scalar(c, "SELECT public.epms_project_system_observe_expirations()");
                    execute(c, "RESET ROLE");
                    assertTrue(flag(c, """
                            SELECT project_manager_user_id=? AND version=4 AND updated_by_user_id IS NULL
                            FROM public.projects WHERE project_id=?
                            """, second, project));
                    assertTrue(flag(c, """
                            SELECT count(*)=1 FROM public.project_management_assignments
                            WHERE project_id=? AND user_id=? AND assignment_type='ALTERNATE' AND ended_at IS NULL
                            """, project, first));
                    assertTrue(flag(c, """
                            SELECT count(*)=1 FROM public.project_management_succession_history
                            WHERE context_project_id=? AND alternate_priority=2 AND actor_user_id IS NULL
                            AND processor_kind='SYSTEM'
                            """, project));
                    assertTrue(flag(c, """
                            SELECT count(*)=1 FROM public.project_temporal_management_actions
                            WHERE project_id=? AND outcome='SUCCESSION' AND processor_kind='SYSTEM'
                            """, project));
                    assertTrue(flag(c, "SELECT public.epms_project_effective_pm(?,?,'PROJECT_UPDATE')",
                            second, project));
                    assertTrue(flag(c, """
                            SELECT NOT has_function_privilege('epms_rbac_runtime',
                              'public.epms_project_reconcile_expired_pm()','EXECUTE')
                            AND NOT has_table_privilege('epms_rbac_runtime',
                              'public.project_temporal_management_actions','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
                            """));
                } finally {
                    c.rollback(checkpoint);
                    c.releaseSavepoint(checkpoint);
                    execute(c, "RESET ROLE");
                }
                assertTrue(flag(c, "SELECT project_manager_user_id=? AND version=3 FROM public.projects "
                        + "WHERE project_id=?", incumbent, project));
                assertTrue(flag(c, "SELECT count(*)=0 FROM public.project_temporal_management_actions "
                        + "WHERE project_id=?", project));
            } finally {
                c.rollback();
            }
        }
    }

    @Test
    void teamAlternateCoverageRecordsLossAndRestorationWithoutAuthority() throws SQLException {
        try (Connection c = connect()) {
            c.setAutoCommit(false);
            try {
                UUID org = id(c, """
                        INSERT INTO public.organizations(name) VALUES ('Team alternate coverage test')
                        RETURNING organization_id
                        """);
                UUID admin = user(c, org, "coverageAdmin");
                EmployeeJobFixture.seed(c, admin, "SYSTEM_ADMIN");
                UUID leader = user(c, org, "coverageLeader");
                EmployeeJobFixture.seed(c, leader, "TEAM_LEAD");
                UUID first = user(c, org, "coverageFirst");
                EmployeeJobFixture.seed(c, first, "TEAM_LEAD");
                UUID second = user(c, org, "coverageSecond");
                EmployeeJobFixture.seed(c, second, "TEAM_LEAD");
                execute(c, """
                        INSERT INTO public.security_user_roles(user_id,role_id)
                        SELECT ?,role_id FROM public.security_roles WHERE code='SYSTEM_ADMIN'
                        """, admin);
                UUID cyber = createRestrictionManager(c, org, admin, "coverageSecurityManager");
                execute(c, "SET LOCAL ROLE epms_rbac_runtime");
                UUID team = id(c, "SELECT public.epms_team_command_create(?,?,?,?,?)",
                        admin, "Coverage Team", null, false, "Create");
                String join = "SELECT public.epms_team_command_join_member(?,?,?,?)";
                UUID leadMembership = id(c, join, admin, team, leader, "Join leader");
                UUID firstMembership = id(c, join, admin, team, first, "Join first");
                UUID secondMembership = id(c, join, admin, team, second, "Join second");
                assertNotNull(scalar(c, "SELECT public.epms_team_command_assign_permanent(?,?,?,?)",
                        admin, team, leadMembership, "Lead"));
                assertNotNull(scalar(c, TEAM_TRANSITION,
                        admin, team, "ACTIVE", "Activate"));
                String designate = "SELECT public.epms_team_command_designate_alternate(?,?,?,?::smallint,?)";
                UUID firstSlot = id(c, designate, admin, team, firstMembership, 1, "First");
                UUID secondSlot = id(c, designate, admin, team, secondMembership, 2, "Second");
                execute(c, "RESET ROLE");
                execute(c, "SET CONSTRAINTS public.trg_team_alt_coverage_designation IMMEDIATE");
                assertTrue(flag(c, """
                        SELECT eligible_count=2 AND severity='NORMAL' FROM public.team_alternate_eligibility_events
                        WHERE team_id=? ORDER BY occurred_at DESC,event_id DESC LIMIT 1
                        """, team));
                // The approved model does not allow a second, conflicting Auditor job.
                // A temporary security restriction makes the alternate ineligible without removing the designation.
                changeRestriction(c, cyber, first, "IMPOSE");
                execute(c, "SET CONSTRAINTS public.trg_alt_eligibility_users IMMEDIATE");
                assertTrue(flag(c, """
                        SELECT eligible_count=1 AND severity='HIGH' AND ?=ANY(ineligible_alternate_ids)
                        FROM public.team_alternate_eligibility_events WHERE team_id=?
                        ORDER BY occurred_at DESC,event_id DESC LIMIT 1
                        """, firstSlot, team));
                changeRestriction(c, cyber, first, "LIFT");
                assertTrue(flag(c, """
                        SELECT eligible_count=2 AND event_code='RESTORED' AND severity='NORMAL'
                        FROM public.team_alternate_eligibility_events WHERE team_id=?
                        ORDER BY occurred_at DESC,event_id DESC LIMIT 1
                        """, team));
                assertTrue(flag(c, """
                        SELECT count(*)=2 FROM public.team_leadership_alternates
                        WHERE team_leadership_alternate_id IN (?,?) AND revoked_at IS NULL
                        """, firstSlot, secondSlot));
                assertTrue(flag(c, """
                        SELECT NOT EXISTS (SELECT 1 FROM public.team_leadership_assignments
                         WHERE user_id IN (?,?) AND ended_at IS NULL)
                        AND NOT has_table_privilege('epms_rbac_runtime',
                         'public.team_alternate_eligibility_events','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
                        """, first, second));
            } finally {
                c.rollback();
            }
        }
    }

    private static void verifySystemExpirationHold(Connection c, UUID project, UUID admin,
            UUID recovery, long version) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            UUID org = id(c, "SELECT organization_id FROM public.projects WHERE project_id=?", project);
            UUID expiring = user(c, org, "systemHoldManager");
            EmployeeJobFixture.seed(c, expiring, "PROJECT_MANAGER");
            execute(c, """
                    INSERT INTO public.security_user_roles(user_id,role_id,valid_from,valid_until)
                    SELECT ?,role_id,clock_timestamp()-interval '1 hour',clock_timestamp()+interval '5 seconds'
                    FROM public.security_roles WHERE code='PROJECT_MANAGER'
                    """, expiring);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertEquals(version + 1, scalar(c, "SELECT public.epms_project_replace_manager(?,?,?,?,?)",
                    admin, project, version, expiring, "Expiring replacement"));
            assertEquals(version + 2, scalar(c, LIFECYCLE, expiring, project, "START", version + 1,
                    null, "Start before expiration"));
            execute(c, "RESET ROLE");
            execute(c, "SELECT pg_sleep(5.1)");
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            scalar(c, "SELECT public.epms_project_system_observe_expirations()");
            scalar(c, "SELECT public.epms_project_system_observe_expirations()");
            execute(c, "RESET ROLE");
            assertTrue(flag(c, """
                    SELECT lifecycle_status_code='ON_HOLD' AND resume_status_code='IN_PROGRESS'
                    AND project_manager_user_id IS NULL AND version=? AND updated_by_user_id IS NULL
                    FROM public.projects WHERE project_id=?
                    """, version + 4, project));
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.project_status_history WHERE project_id=?
                    AND project_version=? AND operation_code='SECURITY_HOLD' AND processor_kind='SYSTEM'
                    AND changed_by_user_id IS NULL
                    """, project, version + 4));
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.project_eligibility_blocker_history WHERE project_id=?
                    AND project_version=? AND operation_code='OPEN' AND processor_kind='SYSTEM'
                    """, project, version + 4));
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.project_lifecycle_notification_events WHERE project_id=?
                    AND project_version=? AND event_code='PROJECT_HELD' AND severity='CRITICAL'
                    AND processor_kind='SYSTEM'
                    """, project, version + 4));
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertEquals(version + 5, scalar(c, "SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)",
                    admin, "APPOINT_PM", project, version + 4, recovery, "Explicit recovery"));
            scalar(c, "SELECT public.epms_project_system_observe_expirations()");
            execute(c, "RESET ROLE");
            assertTrue(flag(c, LIFECYCLE_STATE, "ON_HOLD", project));
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.project_execution_eligibility_events
                    WHERE project_id=? AND blocker_code='MANAGEMENT_VACANCY' AND operation_code='RESTORED'
                    """, project));
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertEquals(version + 6, scalar(c, LIFECYCLE, recovery, project, "RESUME", version + 5,
                    null, "Explicit resume"));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "RESET ROLE");
        }
        assertTrue(flag(c, "SELECT version=? AND lifecycle_status_code='PLANNED' FROM public.projects "
                + "WHERE project_id=?", version, project));
    }

    @Test
    void concurrentTemporalSweepsActivateOnlyOneSuccessor() throws Exception {
        try (Connection c = connect()) {
            UUID org = id(c, """
                    INSERT INTO public.organizations(name) VALUES ('Concurrent eligibility test')
                    RETURNING organization_id
                    """);
            UUID admin = user(c, org, "sweepAdmin");
            EmployeeJobFixture.seed(c, admin, "ORG_ADMIN");
            UUID incumbent = user(c, org, "sweepIncumbent");
            EmployeeJobFixture.seed(c, incumbent, "PROJECT_MANAGER");
            UUID first = user(c, org, "sweepFirst");
            EmployeeJobFixture.seed(c, first, "PROJECT_MANAGER");
            UUID second = user(c, org, "sweepSecond");
            EmployeeJobFixture.seed(c, second, "PROJECT_MANAGER");
            execute(c, """
                    INSERT INTO public.security_user_roles(user_id,role_id)
                    SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'
                    """, admin);
            execute(c, """
                    INSERT INTO public.security_user_roles(user_id,role_id,valid_from,valid_until)
                    SELECT ?,role_id,clock_timestamp()-interval '1 hour',clock_timestamp()+interval '8 seconds'
                    FROM public.security_roles WHERE code='PROJECT_MANAGER'
                    """, incumbent);
            for (UUID target : List.of(first, second)) {
                execute(c, """
                        INSERT INTO public.security_user_roles(user_id,role_id)
                        SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                        """, target);
            }
            JdbcTemplate jdbc = runtimeJdbc();
            UUID project = jdbc.queryForObject("SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)",
                    UUID.class, incumbent, "CREATE", null, null, "Concurrent sweep fixture", null, null, null, null);
            assertNotNull(project);
            assertEquals(1L, jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)",
                    Long.class, admin, "APPOINT_PM", project, 0L, incumbent, "Initial"));
            UUID appointment = alternateIncumbent(c, project, "PM");
            assertNotNull(designateAlternate(admin, project, "PM", 1L, appointment, 1, first));
            assertNotNull(designateAlternate(admin, project, "PM", 2L, appointment, 2, second));
            execute(c, "SELECT pg_sleep(8.1)");
            Callable<Integer> sweep = () -> jdbc.queryForObject(
                    "SELECT public.epms_project_system_observe_expirations()", Integer.class);
            assertEquals(List.of("OK", "OK"), race(sweep, sweep));
            assertTrue(flag(c, """
                    SELECT project_manager_user_id=? AND version=4 FROM public.projects WHERE project_id=?
                    """, first, project));
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.project_management_succession_history
                    WHERE context_project_id=? AND processor_kind='SYSTEM' AND alternate_priority=1
                    """, project));
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.project_temporal_management_actions
                    WHERE project_id=? AND outcome='SUCCESSION'
                    """, project));
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.project_management_assignments
                    WHERE project_id=? AND user_id=? AND assignment_type='ALTERNATE' AND ended_at IS NULL
                    """, project, second));
        }
    }

    @Test
    void scheduledEligibilityReconciliationRunsWithRestrictedDatabaseConnection() throws Exception {
        try (Connection c = connect()) {
            UUID org = id(c, """
                    INSERT INTO public.organizations(name) VALUES ('Scheduled eligibility test')
                    RETURNING organization_id
                    """);
            UUID first = expiredSchedulerRole(c, org);
            try (var disabled = eligibilityContext(false)) {
                assertTrue(disabled.getBeansOfType(ProjectTemporalEligibilityAutomation.class).isEmpty());
                assertTrue(flag(c, "SELECT count(*)=0 FROM public.project_temporal_role_expiration_events "
                        + "WHERE assignment_id=?", first));
            }
            try (var enabled = eligibilityContext(true)) {
                assertEquals(1, enabled.getBeansOfType(ProjectTemporalEligibilityAutomation.class).size());
                awaitExpirationEvent(c, first);
                UUID second = expiredSchedulerRole(c, org);
                awaitExpirationEvent(c, second);
                assertTrue(flag(c, """
                        SELECT count(*)=2 FROM public.project_temporal_role_expiration_events
                        WHERE assignment_id IN (?,?) AND processor_kind='SYSTEM'
                        """, first, second));
            }
        }
    }

    private static AnnotationConfigApplicationContext eligibilityContext(boolean enabled) {
        var context = new AnnotationConfigApplicationContext();
        try {
            context.getEnvironment().getPropertySources().addFirst(new MapPropertySource("eligibility-test",
                    java.util.Map.of("epms.rbac.enabled", "true",
                            "epms.project.eligibility.automatic.enabled", Boolean.toString(enabled),
                            "epms.project.eligibility.automatic.initial-delay-ms", "10",
                            "epms.project.eligibility.automatic.fixed-delay-ms", "100")));
            context.registerBean("rbacJdbcTemplate", JdbcOperations.class,
                    ProjectCommandIntegrationTest::runtimeJdbc);
            context.register(ProjectTemporalEligibilityAutomation.class);
            context.refresh();
            return context;
        } catch (RuntimeException exception) {
            context.close();
            throw exception;
        }
    }

    private static UUID expiredSchedulerRole(Connection c, UUID org) throws SQLException {
        UUID target = user(c, org, "scheduledExpiration");
        EmployeeJobFixture.seed(c, target, "PROJECT_MANAGER");
        EmployeeJobFixture.seed(c, target, "PROJECT_MANAGER");
        return id(c, """
                INSERT INTO public.security_user_roles(user_id,role_id,valid_from,valid_until)
                SELECT ?,role_id,clock_timestamp()-interval '2 hours',clock_timestamp()-interval '1 hour'
                FROM public.security_roles WHERE code='PROJECT_MANAGER' RETURNING assignment_id
                """, target);
    }

    private static void awaitExpirationEvent(Connection c, UUID assignment) throws Exception {
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(15);
        do {
            if (flag(c, "SELECT count(*)=1 FROM public.project_temporal_role_expiration_events "
                    + "WHERE assignment_id=? AND processor_kind='SYSTEM'", assignment)) {
                return;
            }
            TimeUnit.MILLISECONDS.sleep(100);
        } while (System.nanoTime() < deadline);
        assertTrue(flag(c, "SELECT count(*)=1 FROM public.project_temporal_role_expiration_events "
                + "WHERE assignment_id=? AND processor_kind='SYSTEM'", assignment),
                "Scheduled reconciliation did not record expiration within 15 seconds");
    }

    private static Connection connect() throws SQLException {
        return DriverManager.getConnection(testJdbcUrl, postgres.getUsername(), postgres.getPassword());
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

    private static void verifyConcurrentDrafts(Connection c, UUID organizationId) throws Exception {
        UUID creator = user(c, organizationId, "concurrentDraftCreator");
        EmployeeJobFixture.seed(c, creator, "PROJECT_MANAGER");
        execute(c, """
                INSERT INTO public.security_user_roles(user_id,role_id)
                SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                """, creator);
        JdbcTemplate jdbc = runtimeJdbc();
        String command = "SELECT project_id FROM public.epms_project_draft(?, ?, ?, ?, ?, ?, ?, ?, ?)";
        List<String> creation = race(
                () -> jdbc.queryForObject(command, UUID.class, creator, "CREATE", null, null,
                        "Concurrent Draft", null, null, null, null),
                () -> jdbc.queryForObject(command, UUID.class, creator, "CREATE", null, null,
                        " concurrent   draft ", null, null, null, null));
        assertEquals(List.of("23505", "OK"), creation);
        UUID project = id(c, """
                SELECT project_id FROM public.projects WHERE organization_id=?
                AND lower(btrim(regexp_replace(name,'[[:space:]]+',' ','g')))='concurrent draft'
                """, organizationId);
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_draft_history
                WHERE project_id=? AND version=0 AND operation='CREATE' AND actor_user_id=?
                """, project, creator));
        List<String> saves = race(
                () -> jdbc.queryForObject(command, UUID.class, creator, "SAVE", project, 0L,
                        "Concurrent Draft Alpha", "Alpha", null, null, null),
                () -> jdbc.queryForObject(command, UUID.class, creator, "SAVE", project, 0L,
                        "Concurrent Draft Beta", "Beta", null, null, null));
        assertEquals(List.of("40001", "OK"), saves);
        assertTrue(flag(c, """
                SELECT version=1 AND ((name='Concurrent Draft Alpha' AND description='Alpha')
                    OR (name='Concurrent Draft Beta' AND description='Beta'))
                AND NOT is_archived AND lifecycle_status_code IS NULL
                FROM public.projects WHERE project_id=?
                """, project));
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_draft_history WHERE project_id=?
                """, project));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_draft_history h JOIN public.projects p
                    ON p.project_id=h.project_id
                WHERE h.project_id=? AND h.version=1 AND h.operation='SAVE'
                    AND h.actor_user_id=? AND h.snapshot=to_jsonb(p)
                """, project, creator));
    }

    private static void protectedDraftCommandsPreserveScopeVersionsAndHistory(Connection c, UUID org)
            throws SQLException {
        UUID creator = user(c, org, "draftCreator");
        EmployeeJobFixture.seed(c, creator, "PROJECT_MANAGER");
        UUID outsider = user(c, org, "draftOutsider");
        EmployeeJobFixture.seed(c, outsider, "PROJECT_MANAGER");
        for (UUID actor : java.util.List.of(creator, outsider)) {
            execute(c, """
                    INSERT INTO public.security_user_roles(user_id,role_id)
                    SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                    """, actor);
        }
        JdbcTemplate jdbc = runtimeJdbc();
        String command = "SELECT project_id FROM public.epms_project_draft(?, ?, ?, ?, ?, ?, ?, ?, ?)";
        UUID project = jdbc.queryForObject(command, UUID.class, creator, "CREATE", null, null,
                "Draft example", null, null, null, null);
        assertNotNull(project);
        verifyUnassignedReadiness(c, creator, outsider, project);
        assertEquals(project, jdbc.queryForObject(command, UUID.class, creator, "READ", project,
                null, null, null, null, null, null));
        assertNull(jdbc.queryForObject(command, UUID.class, outsider, "READ", project,
                null, null, null, null, null, null));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(command, UUID.class, creator,
                "CREATE", null, null, " draft   example ", null, null, null, null));
        assertEquals(project, jdbc.queryForObject(command, UUID.class, creator, "SAVE", project, 0L,
                "Draft revised", "Description", null, null, null));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(command, UUID.class, creator,
                "SAVE", project, 0L, "Stale", null, null, null, null));
        assertEquals(project, jdbc.queryForObject(command, UUID.class, creator, "ARCHIVE", project,
                1L, null, null, null, null, "Abandoned setup"));
        assertTrue(flag(c, """
                SELECT is_archived AND version=2 AND lifecycle_status_code IS NULL
                FROM public.projects WHERE project_id=?
                """, project));
        assertTrue(flag(c, "SELECT count(*)=3 FROM public.project_draft_history WHERE project_id=?", project));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_governance_denial_history
                WHERE actor_user_id=? AND operation='DRAFT_READ'
                """, outsider));
        assertThrows(DataAccessException.class,
                () -> jdbc.update("DELETE FROM public.projects WHERE FALSE"));

        assertThrows(DataAccessException.class,
                () -> jdbc.update("DELETE FROM public.project_draft_history WHERE FALSE"));
    }

    private static void verifyProtectedSchedule(Connection c, UUID organizationId) throws Exception {
        UUID creator = user(c, organizationId, "scheduleCreator");
        EmployeeJobFixture.seed(c, creator, "PROJECT_MANAGER");
        UUID outsider = user(c, organizationId, "scheduleOutsider");
        EmployeeJobFixture.seed(c, outsider, "PROJECT_MANAGER");
        for (UUID actor : List.of(creator, outsider)) {
            execute(c, """
                    INSERT INTO public.security_user_roles(user_id,role_id)
                    SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                    """, actor);
        }
        JdbcTemplate jdbc = runtimeJdbc();
        String draft = "SELECT project_id FROM public.epms_project_draft(?, ?, ?, ?, ?, ?, ?, ?, ?)";
        String schedule = "SELECT version FROM public.epms_project_schedule(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)";
        java.time.LocalDate start = java.time.LocalDate.of(2027, 1, 1);
        java.time.LocalDate end = start.plusDays(30);
        UUID project = jdbc.queryForObject(draft, UUID.class, creator, "CREATE", null, null,
                "Scheduling example", null, start, end, null);
        assertNotNull(project);
        assertNull(jdbc.queryForObject(schedule, Long.class, outsider, "READ", project,
                null, null, null, null, null, null, null));
        assertEquals(1L, jdbc.queryForObject(schedule, Long.class, creator, "SAVE", project,
                0L, null, "OBJECTIVE", "Objective", null, null, false));
        assertEquals(2L, jdbc.queryForObject(schedule, Long.class, creator, "SAVE", project,
                1L, null, "MILESTONE", "Milestone", null, end, false));
        UUID milestone = id(c, "SELECT item_id FROM public.project_schedule_items WHERE project_id=? "
                + "AND kind='MILESTONE'", project);
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(draft, UUID.class, creator,
                "SAVE", project, 2L, "Scheduling example", null, start, end.minusDays(1), null));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(schedule, Long.class, creator,
                "SAVE", project, 2L, milestone, "MILESTONE", "Outside", null, end.plusDays(1), false));
        assertEquals(List.of("40001", "OK"), race(
                () -> jdbc.queryForObject(schedule, Long.class, creator, "SAVE", project, 2L,
                        milestone, "MILESTONE", "Complete A", null, end, true),
                () -> jdbc.queryForObject(schedule, Long.class, creator, "SAVE", project, 2L,
                        milestone, "MILESTONE", "Complete B", null, end, true)));
        assertTrue(flag(c, "SELECT completed FROM public.project_schedule_items WHERE item_id=?", milestone));
        assertTrue(flag(c, "SELECT count(*)=3 FROM public.project_schedule_history WHERE project_id=? "
                + "AND actor_user_id=?", project, creator));
        assertTrue(flag(c, "SELECT version=3 FROM public.projects WHERE project_id=?", project));
        assertTrue(flag(c, "SELECT count(*)=1 FROM public.project_governance_denial_history "
                + "WHERE actor_user_id=? AND operation='SCHEDULE_READ'", outsider));
        assertThrows(DataAccessException.class,
                () -> jdbc.update("DELETE FROM public.project_schedule_items WHERE FALSE"));
        assertThrows(DataAccessException.class,
                () -> jdbc.update("DELETE FROM public.project_schedule_history WHERE FALSE"));
    }

    private static void verifyProtectedCriteria(Connection c, UUID organizationId) throws Exception {
        UUID creator = user(c, organizationId, "criteriaCreator");
        EmployeeJobFixture.seed(c, creator, "PROJECT_MANAGER");
        UUID outsider = user(c, organizationId, "criteriaOutsider");
        EmployeeJobFixture.seed(c, outsider, "PROJECT_MANAGER");
        for (UUID actor : List.of(creator, outsider)) {
            execute(c, """
                    INSERT INTO public.security_user_roles(user_id,role_id)
                    SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                    """, actor);
        }
        JdbcTemplate jdbc = runtimeJdbc();
        String draft = "SELECT project_id FROM public.epms_project_draft(?, ?, ?, ?, ?, ?, ?, ?, ?)";
        String criteria = "SELECT version FROM public.epms_project_criteria(?, ?, ?, ?, ?, ?, ?, ?)";
        UUID project = jdbc.queryForObject(draft, UUID.class, creator, "CREATE", null, null,
                "Criteria example", null, null, null, null);
        assertNotNull(project);
        assertNull(jdbc.queryForObject(criteria, Long.class, outsider, "READ", project,
                null, null, null, null, null));
        assertNull(jdbc.queryForObject(criteria, Long.class, outsider, "SAVE", project,
                0L, null, "Unauthorized", "Measure", "Evidence"));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(criteria, Long.class, creator,
                "SAVE", project, 0L, null, "Invalid", " ", "Evidence"));
        assertEquals(1L, jdbc.queryForObject(criteria, Long.class, creator, "SAVE", project,
                0L, null, "Criterion", "Measure", "Evidence"));
        UUID criterion = id(c, "SELECT criterion_id FROM public.project_acceptance_criteria WHERE project_id=?",
                project);
        assertEquals(List.of("40001", "OK"), race(
                () -> jdbc.queryForObject(criteria, Long.class, creator, "SAVE", project, 1L,
                        criterion, "Criterion A", "Measure A", "Evidence A"),
                () -> jdbc.queryForObject(criteria, Long.class, creator, "SAVE", project, 1L,
                        criterion, "Criterion B", "Measure B", "Evidence B")));
        assertTrue(flag(c, "SELECT revision=2 FROM public.project_acceptance_criteria WHERE criterion_id=?",
                criterion));
        assertTrue(flag(c, "SELECT version=2 FROM public.projects WHERE project_id=?", project));
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_acceptance_criteria_history
                WHERE project_id=? AND actor_user_id=?
                """, project, creator));
        assertTrue(flag(c, """
                SELECT snapshot->0->>'measurement'='Measure' FROM public.project_acceptance_criteria_history
                WHERE project_id=? AND project_version=1
                """, project));
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_governance_denial_history
                WHERE actor_user_id=? AND operation IN ('CRITERIA_READ','CRITERIA_SAVE')
                """, outsider));
        assertThrows(DataAccessException.class,
                () -> jdbc.update("DELETE FROM public.project_acceptance_criteria WHERE FALSE"));
        assertThrows(DataAccessException.class,
                () -> jdbc.update("DELETE FROM public.project_acceptance_criteria_history WHERE FALSE"));
        assertThrows(SQLException.class, () -> execute(c,
                "UPDATE public.project_acceptance_criteria_history SET snapshot='[]' WHERE project_id=?", project));
    }

    private static void verifyInitialRelationships(Connection c, UUID organizationId, UUID revokedAdmin,
            UUID teamAdmin) throws Exception {
        UUID admin = user(c, organizationId, "relationshipAdmin");
        EmployeeJobFixture.seed(c, admin, "ORG_ADMIN");
        execute(c, """
                INSERT INTO public.security_user_roles(user_id,role_id)
                SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'
                """, admin);
        UUID creator = user(c, organizationId, "relationshipCreator");
        EmployeeJobFixture.seed(c, creator, "PROJECT_MANAGER");
        UUID manager = user(c, organizationId, "relationshipManager");
        EmployeeJobFixture.seed(c, manager, "PROJECT_MANAGER");
        UUID assurance = user(c, organizationId, "relationshipAssurance");
        EmployeeJobFixture.seed(c, assurance, "PAD_MANAGER");
        UUID leader = user(c, organizationId, "relationshipLeader");
        EmployeeJobFixture.seed(c, leader, "PAD_TEAM_LEAD");
        for (UUID actor : List.of(creator, manager)) {
            execute(c, """
                    INSERT INTO public.security_user_roles(user_id,role_id)
                    SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                    """, actor);
        }
        JdbcTemplate jdbc = runtimeJdbc();
        String draft = "SELECT project_id FROM public.epms_project_draft(?, ?, ?, ?, ?, ?, ?, ?, ?)";
        String command = "SELECT public.epms_project_initial_relationship(?, ?, ?, ?, ?, ?)";
        UUID project = jdbc.queryForObject(draft, UUID.class, creator, "CREATE", null, null,
                "Relationship example", null, null, null, null);
        assertNotNull(project);
        assertNull(jdbc.queryForObject(command, Long.class, creator, "APPOINT_PM", project, 0L, manager, "Denied"));
        assertNull(jdbc.queryForObject(command, Long.class, revokedAdmin, "APPOINT_PM", project,
                0L, manager, "Revoked administrator"));
        assertTrue(flag(c, """
                SELECT version=0 AND project_manager_user_id IS NULL FROM public.projects WHERE project_id=?
                """, project));
        Callable<Long> appointment = () -> {
            Long version = jdbc.queryForObject(command, Long.class, admin, "APPOINT_PM", project,
                    0L, manager, "Initial");
            assertEquals(1L, version);
            return version;
        };
        assertEquals(List.of("40001", "OK"), race(appointment, appointment));
        assertTrue(flag(c, "SELECT project_manager_user_id=? FROM public.projects WHERE project_id=?",
                manager, project));
        assertNull(jdbc.queryForObject(draft, UUID.class, creator, "READ", project,
                null, null, null, null, null, null));
        assertEquals(project, jdbc.queryForObject(draft, UUID.class, manager, "READ", project,
                null, null, null, null, null, null));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(command, Long.class, admin,
                "APPOINT_PAD", project, 1L, manager, "Conflict"));
        assertEquals(2L, jdbc.queryForObject(command, Long.class, admin, "APPOINT_PAD", project,
                1L, assurance, "Initial assurance"));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_pad_role_grant_provenance g
                JOIN public.security_user_roles r ON r.assignment_id=g.role_assignment_id
                WHERE r.user_id=? AND r.revoked_at IS NULL
                """, assurance));
        UUID section = id(c, """
                SELECT section_id FROM public.project_organizational_sections
                WHERE organization_id=? AND operational_function_code='PROJECT_ASSURANCE_DELIVERY'
                """, organizationId);
        TeamCommandRepository teams = new TeamCommandRepository(jdbc);
        UUID team = teams.create(teamAdmin, "Independent allocation example", null, false, "Create");
        UUID membership = teams.joinMember(teamAdmin, team, leader, "Join");
        teams.assignPermanent(teamAdmin, team, membership, "Lead");
        teams.transition(teamAdmin, team, "ACTIVE", "Activate");
        ProjectCommandRepository governance = new ProjectCommandRepository(jdbc);
        UUID classification = governance.classifyTeam(admin, team, section, "REVIEW", -1, "Initial");
        assertNull(jdbc.queryForObject(command, Long.class, manager, "ALLOCATE_TEAM", project,
                2L, team, "Denied"));
        assertEquals(3L, jdbc.queryForObject(command, Long.class, assurance, "ALLOCATE_TEAM", project,
                2L, team, "Allocate review"));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_team_participations
                WHERE project_id=? AND classification_id=? AND assigned_by_user_id=?
                """, project, classification, assurance));
        verifyDevelopmentAllocation(c, organizationId, admin, teamAdmin, manager, project, team);
        assertTrue(flag(c, """
                SELECT count(*)=4 FROM public.project_initial_relationship_history
                WHERE project_id=? AND length(reason)>0
                """, project));
        assertThrows(SQLException.class, () -> execute(c,
                "UPDATE public.project_initial_relationship_history SET reason='Changed' WHERE project_id=?", project));
        assertThrows(DataAccessException.class, () -> jdbc.update(
                "DELETE FROM public.project_management_assignments WHERE FALSE"));
        assertThrows(DataAccessException.class, () -> jdbc.update(
                "DELETE FROM public.project_team_participations WHERE FALSE"));
        verifyAcceptanceDecisions(c, organizationId, admin, teamAdmin, manager, assurance, leader, project);
        verifyScheduleRemoval(c, manager, creator, project);
        verifyFinalization(c, organizationId, admin, teamAdmin, manager, assurance, creator, project);
        verifyPadReplacement(c, organizationId, admin, teamAdmin, manager, assurance, project, section);
    }

    private static void verifyPadReplacement(Connection c, UUID org, UUID admin, UUID securityAdmin,
            UUID projectManager, UUID previousUser, UUID project, UUID section) throws Exception {
        JdbcTemplate jdbc = runtimeJdbc();
        String read = "SELECT public.epms_project_read_pad_appointment(?,?)";
        String replace = "SELECT public.epms_project_replace_pad_manager(?,?,?,?,?,?)";
        UUID candidate = user(c, org, "padReplacementCandidate");
        EmployeeJobFixture.seed(c, candidate, "PAD_MANAGER");
        UUID alternate = user(c, org, "padReplacementContender");
        EmployeeJobFixture.seed(c, alternate, "PAD_MANAGER");
        UUID auditor = user(c, org, "padReplacementAuditor");
        execute(c, """
                INSERT INTO public.security_user_roles(user_id,role_id)
                SELECT ?,role_id FROM public.security_roles WHERE code='AUDITOR'
                """, auditor);
        UUID previous = id(c, """
                SELECT assignment_id FROM public.project_management_assignments
                WHERE section_id=? AND assignment_type='PERMANENT' AND ended_at IS NULL
                """, section);
        UUID previousGrant = id(c, """
                SELECT role_assignment_id FROM public.project_pad_role_grant_provenance
                WHERE management_assignment_id=?
                """, previous);
        long version = currentVersion(c, project);
        assertTrue(jdbc.queryForObject(read, String.class, admin, project).contains(previous.toString()));
        assertNull(jdbc.queryForObject(read, String.class, previousUser, project));
        assertNull(jdbc.queryForObject(replace, Long.class, securityAdmin, project,
                version, previous, candidate, "Denied"));
        assertEquals(-1L, jdbc.queryForObject(replace, Long.class,
                admin, project, version, previous, projectManager, "PM conflict"));
        assertEquals(-1L, jdbc.queryForObject(replace, Long.class,
                admin, project, version, previous, auditor, "Auditor conflict"));
        assertEquals(-1L, jdbc.queryForObject(replace, Long.class,
                admin, project, version, previous, previousUser, "Same PAD Manager"));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(replace, Long.class,
                admin, project, version, previous, candidate, " "));
        assertEquals(version, currentVersion(c, project));
        assertTrue(flag(c, "SELECT count(*)>=3 FROM public.project_governance_denial_history "
                + "WHERE actor_user_id=? AND operation='REPLACE_PAD'", admin));
        UUID otherProject = jdbc.queryForObject(
                "SELECT project_id FROM public.epms_project_draft(?, ?, ?, ?, ?, ?, ?, ?, ?)",
                UUID.class, projectManager, "CREATE", null, null, "PAD cross-Project race", null, null, null, null);
        assertNotNull(otherProject);
        long otherVersion = currentVersion(c, otherProject);
        assertTrue(jdbc.queryForObject(read, String.class, admin, otherProject).contains(previous.toString()));
        Callable<Long> one = () -> jdbc.queryForObject(replace, Long.class,
                admin, project, version, previous, candidate, "Planned PAD handover");
        Callable<Long> two = () -> jdbc.queryForObject(replace, Long.class,
                admin, otherProject, otherVersion, previous, alternate, "Concurrent PAD handover");
        assertEquals(List.of("40001", "OK"), race(one, two));
        assertEquals(1L, currentVersion(c, project) - version + currentVersion(c, otherProject) - otherVersion);
        UUID winner = id(c, """
                SELECT user_id FROM public.project_management_assignments
                WHERE section_id=? AND assignment_type='PERMANENT' AND ended_at IS NULL
                """, section);
        assertTrue(List.of(candidate, alternate).contains(winner));
        verifyPadReplacementHistory(c, section, admin, previous, previousGrant, previousUser, winner);
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(replace, Long.class,
                admin, otherProject, currentVersion(c, otherProject), previous, previousUser, "Stale handover"));
        assertThrows(SQLException.class, () -> execute(c,
                "UPDATE public.project_pad_manager_replacement_history SET reason='Rewrite' WHERE FALSE"));
        assertThrows(DataAccessException.class, () -> jdbc.update(
                "UPDATE public.project_management_assignments SET end_reason='Rewrite' WHERE assignment_id=?",
                previous));
        verifyPadReplacementPrivileges(c);
        verifyPadAlternates(c, org, admin, securityAdmin, project, otherProject, section);
        verifyRevokedPadReplacement(c, admin, securityAdmin, previousUser, winner, section, otherProject);
    }

    private static void verifyPadReplacementHistory(Connection c, UUID section, UUID admin,
            UUID previous, UUID previousGrant, UUID previousUser, UUID winner) throws SQLException {
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_pad_manager_replacement_history h
                JOIN public.project_management_assignments a ON a.assignment_id=h.previous_assignment_id
                JOIN public.project_management_assignments b ON b.assignment_id=h.replacement_assignment_id
                JOIN public.security_user_roles old_role ON old_role.assignment_id=h.previous_role_assignment_id
                JOIN public.security_user_roles new_role ON new_role.assignment_id=h.replacement_role_assignment_id
                JOIN public.project_pad_role_grant_provenance g ON g.role_assignment_id=new_role.assignment_id
                WHERE h.section_id=? AND h.actor_user_id=? AND a.assignment_id=? AND old_role.assignment_id=?
                AND a.ended_at=b.appointed_at AND a.ended_by_user_id=h.actor_user_id AND a.end_reason=h.reason
                AND old_role.user_id=a.user_id AND old_role.revoked_at IS NOT NULL
                AND old_role.revoked_by_user_id=h.actor_user_id AND b.user_id=? AND b.ended_at IS NULL
                AND new_role.user_id=b.user_id AND new_role.revoked_at IS NULL
                AND g.management_assignment_id=b.assignment_id
                """, section, admin, previous, previousGrant, winner));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.security_role_assignment_history
                WHERE assignment_id=? AND action='REVOKE' AND actor_user_id=?
                """, previousGrant, admin));
        assertTrue(flag(c, """
                SELECT NOT public.epms_project_pad_has_authority(?,?,'PROJECT_PAD_OVERSIGHT_READ')
                 AND public.epms_project_pad_has_authority(?,?,'PROJECT_PAD_OVERSIGHT_READ')
                """, previousUser, section, winner, section));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_management_assignments
                WHERE section_id=? AND assignment_type='PERMANENT' AND ended_at IS NULL
                """, section));
    }

    private static void verifyRevokedPadReplacement(Connection c, UUID admin, UUID securityAdmin,
            UUID previousUser, UUID winner, UUID section, UUID project) throws Exception {
        JdbcTemplate jdbc = runtimeJdbc();
        UUID org = id(c, "SELECT organization_id FROM public.projects WHERE project_id=?", project);
        UUID assignment = alternateIncumbent(c, section, "PAD");
        UUID grant = id(c, """
                SELECT role_assignment_id FROM public.project_pad_role_grant_provenance
                WHERE management_assignment_id=?
                """, assignment);
        UUID second = user(c, org, "padVacancySecond");
        EmployeeJobFixture.seed(c, second, "PAD_MANAGER");
        UUID cyber = createRestrictionManager(c, org, securityAdmin, "padVacancySecurityManager");
        assertNotNull(designateAlternate(admin, project, "PAD", currentVersion(c, project),
                assignment, 1, previousUser));
        assertNotNull(designateAlternate(admin, project, "PAD", currentVersion(c, project),
                assignment, 2, second));
        UUID firstSlot = alternateSlot(c, previousUser);
        UUID secondSlot = alternateSlot(c, second);
        changeRestriction(c, cyber, previousUser, "IMPOSE");
        changeRestriction(c, cyber, second, "IMPOSE");
        assertEquals(grant, jdbc.queryForObject("SELECT public.epms_rbac_revoke_role(?,?,?)", UUID.class,
                securityAdmin, grant, "Revoke incumbent authority"));
        long version = currentVersion(c, project);
        assertTrue(flag(c, """
                SELECT count(*)=0 FROM public.project_management_assignments
                WHERE section_id=? AND ended_at IS NULL AND assignment_type IN ('ACTING','PERMANENT')
                """, section));
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_management_assignments
                WHERE assignment_id IN (?,?) AND ended_at IS NULL
                """, firstSlot, secondSlot));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_management_revocation_history
                WHERE assignment_id=? AND outcome='VACANT'
                """, assignment));
        String appoint = "SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)";
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(appoint, Long.class,
                admin, "APPOINT_PAD", project, version, previousUser, "Ineligible retained alternate"));
        assertEquals(version, currentVersion(c, project));
        changeRestriction(c, cyber, previousUser, "LIFT");
        assertTrue(flag(c, "SELECT NOT public.epms_project_pad_has_authority(?,?,'PROJECT_PAD_OVERSIGHT_READ')",
                previousUser, section));
        Callable<Long> recover = () -> jdbc.queryForObject(appoint, Long.class,
                admin, "APPOINT_PAD", project, version, previousUser, "Explicit vacancy recovery");
        assertEquals(List.of("40001", "OK"), race(recover, recover));
        assertEquals(version + 1, currentVersion(c, project));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_management_assignments a
                JOIN public.project_pad_role_grant_provenance g ON g.management_assignment_id=a.assignment_id
                JOIN public.security_user_roles r ON r.assignment_id=g.role_assignment_id
                JOIN public.project_management_assignments old ON old.assignment_id=?
                WHERE a.section_id=? AND a.user_id=? AND a.assignment_type='PERMANENT' AND a.ended_at IS NULL
                AND r.revoked_at IS NULL AND old.ended_at=a.appointed_at AND old.ended_by_user_id=?
                """, firstSlot, section, previousUser, admin));
        assertTrue(flag(c, "SELECT ended_at IS NULL FROM public.project_management_assignments "
                + "WHERE assignment_id=?", secondSlot));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.security_role_assignment_history
                WHERE assignment_id=? AND action='REVOKE'
                """, grant));
        assertTrue(flag(c, """
                SELECT NOT public.epms_project_pad_has_authority(?,?,'PROJECT_PAD_OVERSIGHT_READ')
                 AND public.epms_project_pad_has_authority(?,?,'PROJECT_PAD_OVERSIGHT_READ')
                """, winner, section, previousUser, section));
        UUID current = alternateIncumbent(c, section, "PAD");
        assertTrue(removeAlternate(admin, project, "PAD", currentVersion(c, project), current, 2, secondSlot)
                .contains("[]"));
        changeRestriction(c, cyber, second, "LIFT");
    }

    private static UUID createRestrictionManager(Connection c, UUID org, UUID admin, String name)
            throws SQLException {
        UUID cyber = user(c, org, name);
        EmployeeJobFixture.department(c, cyber, "CYBERSECURITY");
        long version = ((Number) scalar(c, "SELECT version FROM public.users WHERE user_id=?", cyber)).longValue();
        // The fixture connection is privileged; the operation itself executes with the restricted runtime role.
        execute(c, "SET ROLE epms_rbac_runtime");
        try {
            assertEquals("GRANTED", scalar(c, "SELECT public.epms_employee_security_position_change(?,?,?,?,?)",
                    admin, cyber, version, "CYBERSECURITY_MANAGER", "Coverage fixture appointment"));
        } finally {
            execute(c, "RESET ROLE");
        }
        return cyber;
    }

    private static void changeRestriction(Connection c, UUID cyber, UUID target, String operation)
            throws SQLException {
        long version = ((Number) scalar(c, "SELECT version FROM public.users WHERE user_id=?", target)).longValue();
        execute(c, "SET ROLE epms_rbac_runtime");
        try {
            assertEquals("APPLIED", scalar(c, "SELECT public.epms_employee_security_restriction_change(?,?,?,?,?)",
                    cyber, target, version, operation, "Temporary alternate eligibility fixture"));
        } finally {
            execute(c, "RESET ROLE");
        }
    }

    private static void verifyPadReplacementPrivileges(Connection c) throws SQLException {
        assertTrue(flag(c, """
                SELECT count(*)=2 AND bool_and(pg_get_userbyid(proowner)='epms_rbac_function_owner'
                 AND prosecdef AND proconfig=ARRAY['search_path=pg_catalog'])
                FROM pg_proc WHERE oid IN ('public.epms_project_read_pad_appointment(uuid,uuid)'::regprocedure,
                 'public.epms_project_replace_pad_manager(uuid,uuid,bigint,uuid,uuid,text)'::regprocedure)
                """));
        assertTrue(flag(c, """
                SELECT has_function_privilege('epms_rbac_runtime',
                 'public.epms_project_replace_pad_manager(uuid,uuid,bigint,uuid,uuid,text)','EXECUTE')
                AND NOT has_function_privilege('epms_app',
                 'public.epms_project_replace_pad_manager(uuid,uuid,bigint,uuid,uuid,text)','EXECUTE')
                AND NOT has_function_privilege('epms_bootstrap_runtime',
                 'public.epms_project_replace_pad_manager(uuid,uuid,bigint,uuid,uuid,text)','EXECUTE')
                AND NOT has_table_privilege('epms_rbac_runtime',
                 'public.project_pad_manager_replacement_history','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
                """));
    }

    private static void verifyDevelopmentAllocation(Connection c, UUID organizationId, UUID admin,
            UUID teamAdmin, UUID manager, UUID project, UUID reviewTeam) throws Exception {
        JdbcTemplate jdbc = runtimeJdbc();
        String command = "SELECT public.epms_project_initial_relationship(?, ?, ?, ?, ?, ?)";
        TeamCommandRepository teams = new TeamCommandRepository(jdbc);
        ProjectCommandRepository governance = new ProjectCommandRepository(jdbc);
        UUID section = id(c, """
                SELECT section_id FROM public.project_organizational_sections
                WHERE organization_id=? AND operational_function_code='PROJECT_MANAGEMENT'
                """, organizationId);
        UUID development = teams.create(teamAdmin, "Development allocation example", null, false, "Create");
        governance.classifyTeam(admin, development, section, "DEVELOPMENT", -1, "Initial");
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(command, Long.class, manager,
                "ALLOCATE_TEAM", project, 3L, development, "Inactive"));
        UUID lead = user(c, organizationId, "developmentLeader");
        EmployeeJobFixture.seed(c, lead, "TEAM_LEAD");
        UUID membership = teams.joinMember(teamAdmin, development, lead, "Join");
        teams.assignPermanent(teamAdmin, development, membership, "Lead");
        teams.transition(teamAdmin, development, "ACTIVE", "Activate");
        UUID conflict = teams.joinMember(teamAdmin, development, manager, "Conflict fixture");
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(command, Long.class, manager,
                "ALLOCATE_TEAM", project, 3L, development, "Conflicting PM"));
        teams.leaveMember(teamAdmin, development, conflict, "ADMINISTRATIVE", "OTHER", "Remove fixture");
        UUID reviewLeader = id(c, """
                SELECT user_id FROM public.team_leadership_assignments WHERE team_id=? AND ended_at IS NULL
                """, reviewTeam);
        // V171 rejects an incompatible departmental job before a cross-department overlap can exist.
        assertDepartmentJobDenial(() -> teams.joinMember(teamAdmin, development, reviewLeader, "Overlap fixture"));
        assertTrue(flag(c, "SELECT NOT EXISTS(SELECT 1 FROM public.team_memberships "
                + "WHERE team_id=? AND user_id=? AND left_at IS NULL)", development, reviewLeader));
        assertEquals(4L, jdbc.queryForObject(command, Long.class, manager, "ALLOCATE_TEAM", project,
                3L, development, "Allocate development"));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_team_participations WHERE project_id=?
                AND team_id=? AND assigned_by_user_id=? AND team_function_code='DEVELOPMENT'
                """, project, development, manager));
        verifySubsequentMembershipConflicts(c, organizationId, teamAdmin, manager, development, reviewTeam, lead,
                reviewLeader);
    }

    private static void assertDepartmentJobDenial(Callable<?> command) {
        DataAccessException rejected = assertThrows(DataAccessException.class, command::call);
        Throwable cause = rejected.getMostSpecificCause();
        assertTrue(cause instanceof SQLException);
        assertEquals("23514", ((SQLException) cause).getSQLState());
        assertTrue(cause.getMessage().contains("Team membership requires a matching departmental job"));
    }

    private static void verifySubsequentMembershipConflicts(Connection c, UUID org, UUID teamAdmin,
            UUID manager, UUID development, UUID review, UUID developmentLead, UUID reviewLead) throws Exception {
        JdbcTemplate jdbc = runtimeJdbc();
        TeamCommandRepository teams = new TeamCommandRepository(jdbc);
        // A Project Manager has the correct departmental job, but still cannot join an allocated
        // Development Team on a project that they manage. Preserve the durable conflict audit.
        DataAccessException conflict = assertThrows(DataAccessException.class,
                () -> teams.joinMember(teamAdmin, development, manager, "PM conflict after allocation"));
        assertTrue(conflict.getMostSpecificCause() instanceof SQLException);
        assertEquals("23514", ((SQLException) conflict.getMostSpecificCause()).getSQLState());
        assertTrue(conflict.getMostSpecificCause().getMessage().contains("Project independence conflict"));
        assertDepartmentJobDenial(
                () -> teams.joinMember(teamAdmin, development, reviewLead, "Reviewer conflict after allocation"));
        assertDepartmentJobDenial(
                () -> teams.joinMember(teamAdmin, review, developmentLead, "Developer conflict after allocation"));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_governance_denial_history
                WHERE actor_user_id=? AND operation='TEAM_JOIN_PROJECT_CONFLICT'
                """, teamAdmin));
        assertThrows(DataAccessException.class, () -> jdbc.update(
                "DELETE FROM public.project_governance_denial_history WHERE FALSE"));
        UUID candidate = user(c, org, "concurrentIndependenceMember");
        EmployeeJobFixture.seed(c, candidate, "TEAM_LEAD");
        assertEquals(List.of("23514", "OK"), race(
                () -> teams.joinMember(teamAdmin, development, candidate, "Concurrent development join"),
                () -> teams.joinMember(teamAdmin, review, candidate, "Concurrent review join")));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_governance_denial_history
                WHERE actor_user_id=? AND operation='TEAM_JOIN_PROJECT_CONFLICT'
                """, teamAdmin));
        UUID membership = id(c, "SELECT team_membership_id FROM public.team_memberships"
                + " WHERE user_id=? AND left_at IS NULL AND team_id=?", candidate, development);
        teams.leaveMember(teamAdmin, development, membership, "ADMINISTRATIVE", "OTHER", "Resolve conflict");
        assertDepartmentJobDenial(() -> teams.joinMember(teamAdmin, review, candidate, "Still incompatible"));
        // Closure alone does not transfer a job. Explicitly remove the old job, transfer the department,
        // and assign an eligible PAD job before joining the Review Team. Keep both membership periods.
        UUID padDepartment = id(c, "SELECT department_id FROM public.departments "
                + "WHERE organization_id=? AND department_code='PROJECT_ASSURANCE_DELIVERY'", org);
        String job = "SELECT public.epms_employee_job_change(?,?,?,?,?)";
        String department = "SELECT public.epms_employee_department_change(?,?,?,?,?)";
        long version = ((Number) scalar(c, "SELECT version FROM public.users WHERE user_id=?", candidate)).longValue();
        assertEquals("GRANTED", jdbc.queryForObject(job, String.class, teamAdmin, candidate,
                version, "NONE", "Remove development job"));
        version = ((Number) scalar(c, "SELECT version FROM public.users WHERE user_id=?", candidate)).longValue();
        assertEquals("GRANTED", jdbc.queryForObject(department, String.class, teamAdmin, candidate,
                version, padDepartment, "Transfer to PAD"));
        version = ((Number) scalar(c, "SELECT version FROM public.users WHERE user_id=?", candidate)).longValue();
        assertEquals("GRANTED", jdbc.queryForObject(job, String.class, teamAdmin, candidate,
                version, "PAD_TEAM_MEMBER", "Assign PAD job"));
        assertNotNull(teams.joinMember(teamAdmin, review, candidate, "Join after authorized transfer"));
        assertTrue(flag(c, "SELECT count(*)=1 FROM public.team_memberships WHERE user_id=? AND left_at IS NULL "
                + "AND team_id=?", candidate, review));
        assertTrue(flag(c, "SELECT count(*)=1 FROM public.team_memberships WHERE user_id=? AND left_at IS NOT NULL "
                + "AND team_id=?", candidate, development));
        assertTrue(flag(c, """
                SELECT NOT has_function_privilege('epms_rbac_runtime',
                    'public.epms_project_conflict_exists(uuid,uuid,uuid)','EXECUTE')
                AND NOT has_function_privilege('epms_app','public.epms_project_conflict_insert_guard()','EXECUTE')
                """));
    }

    private static UUID acceptanceMember(Connection c, UUID organizationId, String name) throws SQLException {
        UUID member = user(c, organizationId, name);
        String fixtureJob = switch (name) {
            case "criterionDelivery", "finalizationVerifier" -> "PAD_TEAM_LEAD";
            case "raceEvidenceRecorder", "raceEvidenceReviewer" -> "PAD_TEAM_MEMBER";
            case "ReplacementTaskLead" -> "TEAM_LEAD";
            default -> "MEMBER";
        };
        EmployeeJobFixture.seed(c, member, fixtureJob);
        execute(c, """
                INSERT INTO public.security_user_roles(user_id,role_id)
                SELECT ?,role_id FROM public.security_roles WHERE code='MEMBER'
                """, member);
        return member;
    }

    private static UUID allocateDelivery(Connection c, UUID organizationId, UUID admin, UUID teamAdmin,
            UUID assurance, UUID project) throws SQLException {
        JdbcTemplate jdbc = runtimeJdbc();
        UUID delivery = acceptanceMember(c, organizationId, "criterionDelivery");
        UUID section = id(c, """
                SELECT section_id FROM public.project_organizational_sections
                WHERE organization_id=? AND operational_function_code='PROJECT_ASSURANCE_DELIVERY'
                """, organizationId);
        TeamCommandRepository teams = new TeamCommandRepository(jdbc);
        UUID team = teams.create(teamAdmin, "Customer Handover Specialists", null, false, "Create");
        UUID lead = user(c, organizationId, "criterionDeliveryLead");
        EmployeeJobFixture.seed(c, lead, "PAD_TEAM_LEAD");
        UUID membership = teams.joinMember(teamAdmin, team, lead, "Join");
        teams.joinMember(teamAdmin, team, delivery, "Join verifier");
        teams.assignPermanent(teamAdmin, team, membership, "Lead");
        teams.transition(teamAdmin, team, "ACTIVE", "Activate");
        new ProjectCommandRepository(jdbc).classifyTeam(admin, team, section, "DELIVERY", -1, "Classify");
        assertEquals(5L, jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?, ?, ?, ?, ?, ?)",
                Long.class, assurance, "ALLOCATE_TEAM", project, 4L, team, "Allocate Delivery"));
        return delivery;
    }

    private static String criterionStatus(UUID actor, UUID project) {
        return runtimeJdbc().queryForObject("""
                SELECT (items::jsonb->'items'->0->>'agreementStatus') || '/' ||
                 (items::jsonb->'items'->0->>'verificationStatus')
                FROM public.epms_project_criteria(?, ?, ?, ?, ?, ?, ?, ?)
                """, String.class, actor, "READ", project, null, null, null, null, null);
    }

    private static void verifyAcceptanceDecisions(Connection c, UUID organizationId, UUID admin, UUID teamAdmin,
            UUID manager, UUID assurance, UUID reviewer, UUID project) throws Exception {
        UUID delivery = allocateDelivery(c, organizationId, admin, teamAdmin, assurance, project);
        UUID recipient = acceptanceMember(c, organizationId, "criterionRecipient");
        UUID replacement = acceptanceMember(c, organizationId, "replacementRecipient");
        JdbcTemplate jdbc = runtimeJdbc();
        assertEquals(6L, jdbc.queryForObject(CRITERIA_VERSION, Long.class, manager, "SAVE", project,
                5L, null, "Agreed criterion", "Measured result", "Report"));
        UUID criterion = id(c, "SELECT criterion_id FROM public.project_acceptance_criteria WHERE project_id=?", project);
        assertNull(jdbc.queryForObject(ACCEPTANCE, Long.class, assurance, "DESIGNATE", project,
                6L, recipient, null, null, "Denied"));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(ACCEPTANCE, Long.class, manager,
                "DESIGNATE", project, 6L, delivery, null, null, "Conflicting recipient"));
        assertEquals(7L, jdbc.queryForObject(ACCEPTANCE, Long.class, manager, "DESIGNATE", project,
                6L, recipient, null, null, "Customer designation"));
        assertEquals("PENDING/PENDING", criterionStatus(recipient, project));
        for (UUID actor : List.of(manager, assurance, reviewer, replacement)) {
            assertNull(jdbc.queryForObject(ACCEPTANCE, Long.class, actor, "AGREEMENT", project,
                    7L, criterion, 1L, true, "Denied"));
            assertNull(jdbc.queryForObject(ACCEPTANCE, Long.class, actor, "VERIFICATION", project,
                    7L, criterion, 1L, true, "Denied"));
        }
        assertNull(jdbc.queryForObject(ACCEPTANCE, Long.class, recipient, "VERIFICATION", project,
                7L, criterion, 1L, true, "No self verification"));
        assertNull(jdbc.queryForObject(CRITERIA_VERSION, Long.class, recipient, "SAVE", project,
                7L, criterion, "Forbidden", "Measured", "Report"));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(ACCEPTANCE, Long.class, recipient,
                "AGREEMENT", project, 7L, criterion, 2L, true, "Wrong revision"));
        UUID foreignCriterion = id(c, """
                SELECT criterion_id FROM public.project_acceptance_criteria WHERE project_id<>? LIMIT 1
                """, project);
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(ACCEPTANCE, Long.class, recipient,
                "AGREEMENT", project, 7L, foreignCriterion, 1L, true, "Foreign criterion"));
        Callable<Long> agreement = () -> jdbc.queryForObject(ACCEPTANCE, Long.class, recipient,
                "AGREEMENT", project, 7L, criterion, 1L, true, "Agree");
        assertEquals(List.of("40001", "OK"), race(agreement, agreement));
        assertEquals(9L, jdbc.queryForObject(ACCEPTANCE, Long.class, delivery, "VERIFICATION", project,
                8L, criterion, 1L, true, "Measurement and evidence verified"));
        assertEquals("AGREED/VERIFIED", criterionStatus(manager, project));
        verifyAcceptanceInvalidation(c, manager, project, criterion, recipient, replacement, delivery, teamAdmin);
    }

    private static void verifyAcceptanceInvalidation(Connection c, UUID manager, UUID project, UUID criterion,
            UUID recipient, UUID replacement, UUID delivery, UUID securityAdmin) throws SQLException {
        JdbcTemplate jdbc = runtimeJdbc();
        assertEquals(10L, jdbc.queryForObject(CRITERIA_VERSION, Long.class, manager, "SAVE", project,
                9L, criterion, "Agreed criterion", "Measured result", "Report"));
        assertEquals("AGREED/VERIFIED", criterionStatus(manager, project));
        assertTrue(flag(c, "SELECT revision=1 FROM public.project_acceptance_criteria WHERE criterion_id=?", criterion));
        assertEquals(11L, jdbc.queryForObject(CRITERIA_VERSION, Long.class, manager, "SAVE", project,
                10L, criterion, "Revised criterion", "Measured result", "Revised report"));
        assertEquals("PENDING/PENDING", criterionStatus(manager, project));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(ACCEPTANCE, Long.class, recipient,
                "AGREEMENT", project, 11L, criterion, 1L, true, "Stale revision"));
        assertEquals(12L, jdbc.queryForObject(ACCEPTANCE, Long.class, recipient, "AGREEMENT", project,
                11L, criterion, 2L, true, "Agree revised"));
        assertEquals(13L, jdbc.queryForObject(ACCEPTANCE, Long.class, delivery, "VERIFICATION", project,
                12L, criterion, 2L, true, "Verify revised"));
        verifyDeliveryMembershipLoss(c, securityAdmin, project, criterion, delivery);
        assertEquals(14L, jdbc.queryForObject(ACCEPTANCE, Long.class, manager, "DESIGNATE", project,
                13L, replacement, null, null, "Recipient replacement"));
        assertEquals("PENDING/PENDING", criterionStatus(manager, project));
        assertNull(criterionStatus(recipient, project));
        assertNull(jdbc.queryForObject(ACCEPTANCE, Long.class, recipient, "AGREEMENT", project,
                14L, criterion, 2L, true, "Former recipient denied"));
        assertEquals(15L, jdbc.queryForObject(ACCEPTANCE, Long.class, replacement, "AGREEMENT", project,
                14L, criterion, 2L, false, "Not yet agreed"));
        assertEquals("REJECTED/PENDING", criterionStatus(replacement, project));
        assertEquals(16L, jdbc.queryForObject(ACCEPTANCE, Long.class, replacement, "AGREEMENT", project,
                15L, criterion, 2L, true, "Agreement now recorded"));
        assertNotNull(jdbc.queryForObject(DISABLE_ACCOUNT, UUID.class,
                securityAdmin, replacement, "ACCOUNT_SECURITY", "Recipient security loss"));
        assertNull(jdbc.queryForObject(ACCEPTANCE, Long.class, replacement, "AGREEMENT", project,
                16L, criterion, 2L, true, "Disabled recipient denied"));
        assertEquals("PENDING/PENDING", criterionStatus(manager, project));
        assertTrue(flag(c, "SELECT version=16 FROM public.projects WHERE project_id=?", project));
        verifyAcceptanceHistory(c, project);
        verifyPermanentRecipientInvalidation(c, manager, project, replacement, securityAdmin);
    }

    private static void verifyPermanentRecipientInvalidation(Connection c, UUID manager, UUID project,
            UUID recipient, UUID securityAdmin) throws SQLException {
        JdbcTemplate jdbc = runtimeJdbc();
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_acceptance_invalidation_history i
                JOIN public.project_acceptance_decision_history h ON h.event_id=i.decision_event_id
                WHERE h.project_id=? AND h.designation_version=14
                AND i.cause='RECIPIENT_ELIGIBILITY_LOST'
                """, project));
        // Reactivation is a privileged fixture, not a new runtime reactivation endpoint.
        execute(c, "UPDATE public.users SET is_active=true WHERE user_id=?", recipient);
        assertNull(scalar(c, "SELECT public.epms_employee_job_code(?)", recipient));
        long version = ((Number) scalar(c, "SELECT version FROM public.users WHERE user_id=?", recipient)).longValue();
        assertEquals("GRANTED", jdbc.queryForObject("SELECT public.epms_employee_job_change(?,?,?,?,?)",
                String.class, securityAdmin, recipient, version, "MEMBER", "Restore recipient job"));
        UUID grant = id(c, """
                SELECT a.assignment_id FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
                WHERE a.user_id=? AND r.code='MEMBER' AND a.revoked_at IS NULL
                """, recipient);
        assertNotNull(grant);
        assertEquals("PENDING/PENDING", criterionStatus(recipient, project));
        assertEquals("PENDING/PENDING", criterionStatus(manager, project));
        assertNotNull(jdbc.queryForObject("SELECT public.epms_rbac_revoke_role(?,?,?)", UUID.class,
                securityAdmin, grant, "Revoke restored authority"));
        assertNotNull(jdbc.queryForObject("SELECT public.epms_rbac_assign_role(?,?,?,?)", UUID.class,
                securityAdmin, recipient, "MEMBER", "Restore authority again"));
        assertEquals("PENDING/PENDING", criterionStatus(recipient, project));
        assertThrows(SQLException.class, () -> execute(c,
                "DELETE FROM public.project_acceptance_invalidation_history WHERE FALSE"));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                "SELECT count(*) FROM public.project_acceptance_invalidation_history", Long.class));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                "SELECT public.epms_project_acceptance_decision_current(?)", Boolean.class, recipient));
    }

    private static void verifyDeliveryMembershipLoss(Connection c, UUID securityAdmin, UUID project,
            UUID criterion, UUID delivery) throws SQLException {
        UUID team = id(c, """
                SELECT team_id FROM public.project_team_participations
                WHERE project_id=? AND team_function_code='DELIVERY' AND ended_at IS NULL
                """, project);
        UUID membership = id(c, """
                SELECT team_membership_id FROM public.team_memberships
                WHERE team_id=? AND user_id=? AND left_at IS NULL
                """, team, delivery);
        JdbcTemplate jdbc = runtimeJdbc();
        new TeamCommandRepository(jdbc).leaveMember(securityAdmin, team, membership,
                "ADMINISTRATIVE", "OTHER", "Verification scope removed");
        assertNull(jdbc.queryForObject(ACCEPTANCE, Long.class, delivery, "VERIFICATION", project,
                13L, criterion, 2L, true, "Former Delivery member denied"));
        assertTrue(flag(c, "SELECT version=13 FROM public.projects WHERE project_id=?", project));
    }

    private static void verifyAcceptanceHistory(Connection c, UUID project) throws SQLException {
        JdbcTemplate jdbc = runtimeJdbc();
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_acceptance_recipient_history WHERE project_id=?
                """, project));
        assertTrue(flag(c, """
                SELECT count(*)=6 AND count(*) FILTER (WHERE criterion_revision=1)=2
                FROM public.project_acceptance_decision_history WHERE project_id=?
                """, project));
        assertTrue(flag(c, """
                SELECT snapshot->0->>'agreementStatus'='AGREED' AND snapshot->0->>'verificationStatus'='VERIFIED'
                FROM public.project_acceptance_criteria_history WHERE project_id=? AND project_version=9
                """, project));
        assertThrows(SQLException.class, () -> execute(c,
                "UPDATE public.project_acceptance_decision_history SET reason='Changed' WHERE project_id=?", project));
        assertThrows(SQLException.class, () -> execute(c,
                "DELETE FROM public.project_acceptance_recipient_history WHERE project_id=?", project));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                "SELECT count(*) FROM public.project_acceptance_decision_history", Long.class));
        assertThrows(DataAccessException.class, () -> jdbc.update(
                "DELETE FROM public.project_acceptance_recipient_history WHERE FALSE"));
        assertTrue(flag(c, """
                SELECT count(*)=1 AND bool_and(p.prosecdef AND p.proconfig=ARRAY['search_path=pg_catalog']
                  AND pg_get_userbyid(p.proowner)='epms_rbac_function_owner'
                  AND has_function_privilege('epms_rbac_runtime',p.oid,'EXECUTE')
                  AND NOT has_function_privilege('epms_app',p.oid,'EXECUTE')
                  AND NOT has_function_privilege('epms_bootstrap_runtime',p.oid,'EXECUTE')
                  AND NOT EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
                    WHERE a.grantee=0))
                FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
                WHERE n.nspname='public' AND p.proname='epms_project_acceptance_decision'
                """));
    }

    private static void verifyScheduleRemoval(Connection c, UUID manager, UUID formerCreator, UUID project)
            throws Exception {
        JdbcTemplate jdbc = runtimeJdbc();
        assertEquals(17L, jdbc.queryForObject(SCHEDULE_VERSION, Long.class, manager, "SAVE", project,
                16L, null, "OBJECTIVE", "Retained objective", null, null, false));
        assertEquals(18L, jdbc.queryForObject(SCHEDULE_VERSION, Long.class, manager, "SAVE", project,
                17L, null, "MILESTONE", "Retained milestone", null, java.time.LocalDate.of(2027, 2, 1), false));
        UUID objective = id(c, "SELECT item_id FROM public.project_schedule_items WHERE project_id=? AND kind='OBJECTIVE'",
                project);
        UUID milestone = id(c, "SELECT item_id FROM public.project_schedule_items WHERE project_id=? AND kind='MILESTONE'",
                project);
        assertNull(jdbc.queryForObject(SCHEDULE_VERSION, Long.class, formerCreator, "REMOVE", project,
                18L, objective, null, null, "Denied", null, null));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(SCHEDULE_VERSION, Long.class, manager,
                "REMOVE", project, 18L, objective, null, null, " ", null, null));
        Callable<Long> removal = () -> jdbc.queryForObject(SCHEDULE_VERSION, Long.class, manager,
                "REMOVE", project, 18L, objective, null, null, "Remove objective", null, null);
        assertEquals(List.of("40001", "OK"), race(removal, removal));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(SCHEDULE_VERSION, Long.class, manager,
                "SAVE", project, 19L, objective, "OBJECTIVE", "Resurrection", null, null, false));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(SCHEDULE_VERSION, Long.class, manager,
                "REMOVE", project, 19L, objective, null, null, "Again", null, null));
        assertEquals(20L, jdbc.queryForObject(SCHEDULE_VERSION, Long.class, manager, "REMOVE", project,
                19L, milestone, null, null, "Remove milestone", null, null));
        assertEquals(0, jdbc.queryForObject("""
                SELECT jsonb_array_length(items::jsonb->'items')
                FROM public.epms_project_schedule(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, Integer.class, manager, "READ", project, null, null, null, null, null, null, null));
        assertEquals(21L, jdbc.queryForObject("SELECT version FROM public.epms_project_draft(?, ?, ?, ?, ?, ?, ?, ?, ?)",
                Long.class, manager, "SAVE", project, 20L, "Relationship example", null,
                java.time.LocalDate.of(2027, 3, 1), java.time.LocalDate.of(2027, 3, 31), null));
        verifyScheduleRetention(c, manager, project, objective);
    }

    private static void verifyScheduleRetention(Connection c, UUID manager, UUID project, UUID objective)
            throws SQLException {
        assertTrue(flag(c, """
                SELECT count(*)=2 AND bool_and(removed_at IS NOT NULL AND removed_by_user_id=?
                    AND length(removal_reason)>0) FROM public.project_schedule_items WHERE project_id=?
                """, manager, project));
        assertTrue(flag(c, """
                SELECT snapshot->'removedItem'->>'title'='Retained objective'
                   AND snapshot->'removedItem'->>'removal_reason'='Remove objective'
                FROM public.project_schedule_history WHERE project_id=? AND version=19
                """, project));
        assertThrows(SQLException.class, () -> execute(c,
                "UPDATE public.project_schedule_items SET removed_at=NULL WHERE item_id=?", objective));
        assertThrows(SQLException.class, () -> execute(c,
                "DELETE FROM public.project_schedule_items WHERE item_id=?", objective));
        assertTrue(flag(c, """
                SELECT public.epms_project_schedule_mutable('PENDING_SETUP',NULL)
                  AND public.epms_project_schedule_mutable('FINALIZED','PLANNED')
                  AND public.epms_project_schedule_mutable('FINALIZED','IN_PROGRESS')
                  AND NOT public.epms_project_schedule_mutable('FINALIZED',NULL)
                  AND NOT public.epms_project_schedule_mutable('PENDING_SETUP','PLANNED')
                  AND NOT EXISTS (SELECT 1 FROM public.project_lifecycle_statuses s
                    WHERE s.code NOT IN ('PLANNED','IN_PROGRESS')
                    AND public.epms_project_schedule_mutable('FINALIZED',s.code))
                """));
    }

    private static String readiness(UUID manager, UUID project) {
        String result = runtimeJdbc().queryForObject(PUBLICATION, String.class,
                manager, "READINESS_READ", project, null);
        assertNotNull(result);
        return result;
    }

    private static void verifyUnassignedReadiness(Connection c, UUID creator, UUID outsider, UUID project)
            throws SQLException {
        String report = readiness(creator, project);
        for (String code : List.of("DESCRIPTION_REQUIRED", "PROJECT_DATES_REQUIRED", "OBJECTIVE_REQUIRED",
                "ELIGIBLE_PROJECT_MANAGER_REQUIRED", "ELIGIBLE_PAD_MANAGER_REQUIRED", "DEVELOPMENT_TEAM_REQUIRED",
                "REVIEW_TEAM_REQUIRED", "RETURN_ASSESSMENT_TEAM_REQUIRED", "DELIVERY_TEAM_REQUIRED",
                "INDEPENDENT_REVIEWER_REQUIRED", "ELIGIBLE_RECIPIENT_REQUIRED", "ACCEPTANCE_CRITERION_REQUIRED")) {
            assertTrue(report.contains(code), code);
        }
        JdbcTemplate jdbc = runtimeJdbc();
        assertNull(jdbc.queryForObject(PUBLICATION, String.class, outsider, "READINESS_READ", project, null));
        assertNull(jdbc.queryForObject(PUBLICATION, String.class, creator, "FINALIZE", project, 0L));
        assertEquals(0L, currentVersion(c, project));
        assertTrue(flag(c, "SELECT count(*)=0 FROM public.project_finalization_history WHERE project_id=?", project));
    }

    private static long currentVersion(Connection c, UUID project) throws SQLException {
        return ((Number) scalar(c, "SELECT version FROM public.projects WHERE project_id=?", project)).longValue();
    }

    private static void verifyIncompletePublication(Connection c, UUID manager, UUID formerCreator, UUID project)
            throws SQLException {
        JdbcTemplate jdbc = runtimeJdbc();
        long version = currentVersion(c, project);
        assertEquals(21L, version);
        String report = readiness(manager, project);
        for (String code : List.of("DESCRIPTION_REQUIRED", "OBJECTIVE_REQUIRED", "RETURN_ASSESSMENT_TEAM_REQUIRED",
                "ACCEPTANCE_AGREEMENT_REQUIRED", "DELIVERY_VERIFICATION_REQUIRED", "NO_MILESTONES",
                "PM_ALTERNATES_BELOW_PREFERRED", "PAD_ALTERNATES_BELOW_PREFERRED", "TEAM_ALTERNATES_BELOW_PREFERRED")) {
            assertTrue(report.contains(code), code);
        }
        assertTrue(report.contains("\"ready\": false"));
        assertNull(jdbc.queryForObject(PUBLICATION, String.class, formerCreator, "READINESS_READ", project, null));
        assertNull(jdbc.queryForObject(PUBLICATION, String.class, formerCreator, "FINALIZE", project, version));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(PUBLICATION, String.class,
                manager, "FINALIZE", project, version - 1));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(PUBLICATION, String.class,
                manager, "FINALIZE", project, version));
        assertTrue(flag(c, "SELECT setup_status_code='PENDING_SETUP' AND version=? FROM public.projects WHERE project_id=?",
                version, project));
        assertTrue(flag(c, "SELECT count(*)=0 FROM public.project_finalization_history WHERE project_id=?", project));
        assertTrue(flag(c, "SELECT count(*)=0 FROM public.project_status_history WHERE project_id=?", project));
        assertThrows(SQLException.class, () -> execute(c, """
                UPDATE public.projects SET setup_status_code='FINALIZED',lifecycle_status_code='PLANNED'
                WHERE project_id=?
                """, project));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                "SELECT public.epms_project_readiness_snapshot(?)", String.class, project));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                "SELECT count(*) FROM public.project_finalization_history", Long.class));
    }

    private static UUID allocateReturnedForFinalization(Connection c, UUID organizationId, UUID admin,
            UUID teamAdmin, UUID assurance, UUID project, long version) throws SQLException {
        JdbcTemplate jdbc = runtimeJdbc();
        TeamCommandRepository teams = new TeamCommandRepository(jdbc);
        UUID team = teams.create(teamAdmin, "Deficiency Resolution Specialists", null, false, "Create Returned Team");
        UUID leader = user(c, organizationId, "finalizationReturnedLead");
        EmployeeJobFixture.seed(c, leader, "PAD_TEAM_LEAD");
        UUID membership = teams.joinMember(teamAdmin, team, leader, "Join Returned Team");
        teams.assignPermanent(teamAdmin, team, membership, "Appoint Returned Team lead");
        teams.transition(teamAdmin, team, "ACTIVE", "Activate Returned Team");
        UUID section = id(c, """
                SELECT section_id FROM public.project_organizational_sections
                WHERE organization_id=? AND operational_function_code='PROJECT_ASSURANCE_DELIVERY'
                """, organizationId);
        new ProjectCommandRepository(jdbc).classifyTeam(admin, team, section, "RETURN_ASSESSMENT", -1, "Classify Returned");
        assertEquals(version + 1, jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?, ?, ?, ?, ?, ?)",
                Long.class, assurance, "ALLOCATE_TEAM", project, version, team, "Allocate Returned"));
        return team;
    }

    private static void completeFinalizationAcceptance(Connection c, UUID organizationId, UUID teamAdmin,
            UUID manager, UUID project) throws SQLException {
        JdbcTemplate jdbc = runtimeJdbc();
        TeamCommandRepository teams = new TeamCommandRepository(jdbc);
        UUID recipient = id(c, """
                SELECT recipient_user_id FROM public.project_acceptance_recipient_history WHERE project_id=?
                ORDER BY project_version DESC LIMIT 1
                """, project);
        UUID criterion = id(c, "SELECT criterion_id FROM public.project_acceptance_criteria WHERE project_id=?", project);
        UUID deliveryTeam = id(c, """
                SELECT team_id FROM public.project_team_participations
                WHERE project_id=? AND team_function_code='DELIVERY' AND ended_at IS NULL
                """, project);
        UUID verifier = acceptanceMember(c, organizationId, "finalizationVerifier");
        UUID member = teams.joinMember(teamAdmin, deliveryTeam, verifier, "Join verifier");
        long version = currentVersion(c, project);
        assertEquals(version + 1, jdbc.queryForObject(ACCEPTANCE, Long.class, recipient,
                "AGREEMENT", project, version, criterion, 2L, true, "Reconfirm acceptance"));
        assertEquals(version + 2, jdbc.queryForObject(ACCEPTANCE, Long.class, verifier,
                "VERIFICATION", project, version + 1, criterion, 2L, true, "Verify definition"));
        assertTrue(readiness(manager, project).contains("\"ready\": true"));
        // Membership loss does not change the Project version: publication must recheck current eligibility.
        teams.leaveMember(teamAdmin, deliveryTeam, member, "ADMINISTRATIVE", "OTHER", "Verifier removed");
        assertTrue(readiness(manager, project).contains("DELIVERY_VERIFIER_NO_LONGER_ELIGIBLE"));
        assertEquals(version + 2, currentVersion(c, project));
        assertEquals("AGREED/PENDING", criterionStatus(manager, project));
        teams.joinMember(teamAdmin, deliveryTeam, verifier, "Restore verifier membership");
        assertEquals("AGREED/PENDING", criterionStatus(manager, project));
        assertTrue(flag(c, """
                SELECT EXISTS (SELECT 1 FROM public.project_acceptance_invalidation_history i
                JOIN public.project_acceptance_decision_history h ON h.event_id=i.decision_event_id
                WHERE h.project_id=? AND i.cause='DELIVERY_VERIFIER_ELIGIBILITY_LOST')
                """, project));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(PUBLICATION, String.class,
                manager, "FINALIZE", project, version + 2));
        UUID lead = id(c, """
                SELECT user_id FROM public.team_leadership_assignments WHERE team_id=? AND ended_at IS NULL
                """, deliveryTeam);
        assertEquals(version + 3, jdbc.queryForObject(ACCEPTANCE, Long.class, lead,
                "VERIFICATION", project, version + 2, criterion, 2L, true, "New eligible verification"));
        assertTrue(readiness(manager, project).contains("\"ready\": true"));
        verifyExternalEvidence(c, manager, project, criterion, lead, version + 3);
        verifyEvidenceReview(c, manager, project, criterion, lead, verifier);
        verifyReconciliationSample(c, teamAdmin, manager, project, criterion, deliveryTeam, verifier);
    }

    private static void verifyExternalEvidence(Connection c, UUID manager, UUID project, UUID criterion,
            UUID verifier, long version) throws SQLException {
        JdbcTemplate jdbc = runtimeJdbc();
        String sql = "SELECT public.epms_project_record_external_evidence(?,?,?,?,?,?,?)";
        assertNull(jdbc.queryForObject(sql, String.class, manager, project, version, criterion, 2L,
                "External customer", "Document reference"));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(sql, String.class, verifier,
                project, version, criterion, 1L, "External customer", "Document reference"));
        assertNotNull(jdbc.queryForObject(sql, String.class, verifier, project, version, criterion, 2L,
                "External customer", "Document reference"));
        assertEquals(version + 1, currentVersion(c, project));
        assertEquals("AGREED/VERIFIED", criterionStatus(manager, project));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_external_acceptance_evidence
                WHERE project_id=? AND recorder_user_id=? AND criterion_revision=2
                """, project, verifier));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                "SELECT count(*) FROM public.project_external_acceptance_evidence", Long.class));
        assertThrows(SQLException.class, () -> execute(c,
                "DELETE FROM public.project_external_acceptance_evidence WHERE FALSE"));
    }

    private static void verifyEvidenceReview(Connection c, UUID manager, UUID project, UUID criterion,
            UUID recorder, UUID reviewer) throws SQLException {
        JdbcTemplate jdbc = runtimeJdbc();
        String read = "SELECT public.epms_project_external_evidence_read(?,?,?,?,?)";
        String action = "SELECT public.epms_project_external_evidence_action(?,?,?,?,?,?,?,?,?,?)";
        String record = "SELECT public.epms_project_record_external_evidence(?,?,?,?,?,?,?)";
        UUID evidence = id(c, "SELECT evidence_id FROM public.project_external_acceptance_evidence WHERE project_id=?",
                project);
        long version = currentVersion(c, project);
        assertNull(jdbc.queryForObject(read, String.class, manager, project, criterion, null, 50));
        assertTrue(jdbc.queryForObject(read, String.class, reviewer, project, criterion, null, 50)
                .contains("External customer"));
        assertTrue(flag(c, "SELECT count(*)=1 FROM public.project_external_evidence_access WHERE project_id=?",
                project));
        assertNull(jdbc.queryForObject(action, String.class, recorder, "EXTERNAL_EVIDENCE_REVIEW", project,
                criterion, evidence, version, 2L, true, null, "Self review"));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(action, String.class, reviewer,
                "EXTERNAL_EVIDENCE_REVIEW", project, criterion, evidence, version, 2L, false, null, " "));
        assertNotNull(jdbc.queryForObject(action, String.class, reviewer, "EXTERNAL_EVIDENCE_REVIEW", project,
                criterion, evidence, version, 2L, false, null, "Insufficient evidence"));
        assertTrue(jdbc.queryForObject(read, String.class, reviewer, project, criterion, null, 50)
                .contains("REJECTED"));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(action, String.class, reviewer,
                "EXTERNAL_EVIDENCE_REVIEW", project, criterion, evidence, version + 1, 2L, true, null, "Repeat"));
        assertNotNull(jdbc.queryForObject(record, String.class, recorder, project, version + 1, criterion, 2L,
                "External customer", "Replacement document"));
        UUID replacement = id(c, """
                SELECT evidence_id FROM public.project_external_acceptance_evidence WHERE project_id=?
                ORDER BY project_version DESC LIMIT 1
                """, project);
        assertNotNull(jdbc.queryForObject(action, String.class, recorder, "EXTERNAL_EVIDENCE_SUPERSEDE", project,
                criterion, evidence, version + 2, 2L, null, replacement, "Replace incomplete evidence"));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(action, String.class, reviewer,
                "EXTERNAL_EVIDENCE_REVIEW", project, criterion, evidence, version + 3, 2L, true, null, "Superseded"));
        assertNotNull(jdbc.queryForObject(action, String.class, reviewer, "EXTERNAL_EVIDENCE_REVIEW", project,
                criterion, replacement, version + 3, 2L, true, null, "Evidence checked"));
        String page = jdbc.queryForObject(read, String.class, reviewer, project, criterion, null, 50);
        assertTrue(page.contains("APPROVED") && page.contains("SUPERSEDED"));
        assertEquals("AGREED/VERIFIED", criterionStatus(manager, project));
        assertEquals(version + 4, currentVersion(c, project));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                "SELECT count(*) FROM public.project_external_evidence_review", Long.class));
        assertThrows(SQLException.class, () -> execute(c,
                "DELETE FROM public.project_external_evidence_review WHERE FALSE"));
    }

    private static void verifyFinalization(Connection c, UUID organizationId, UUID admin, UUID teamAdmin,
            UUID manager, UUID assurance, UUID formerCreator, UUID project) throws Exception {
        verifyIncompletePublication(c, manager, formerCreator, project);
        JdbcTemplate jdbc = runtimeJdbc();
        assertEquals(22L, jdbc.queryForObject("SELECT version FROM public.epms_project_draft(?, ?, ?, ?, ?, ?, ?, ?, ?)",
                Long.class, manager, "SAVE", project, 21L, "Relationship example", "Ready for publication",
                java.time.LocalDate.of(2027, 3, 1), java.time.LocalDate.of(2027, 3, 31), null));
        assertEquals(23L, jdbc.queryForObject(SCHEDULE_VERSION, Long.class, manager, "SAVE", project,
                22L, null, "OBJECTIVE", "Publication objective", null, null, false));
        UUID returned = allocateReturnedForFinalization(c, organizationId, admin, teamAdmin, assurance, project, 23L);
        completeFinalizationAcceptance(c, organizationId, teamAdmin, manager, project);
        verifyFinalizationRechecksTeamAuthority(c, teamAdmin, manager, project, returned);
        long version = currentVersion(c, project);
        assertTrue(readiness(manager, project).contains("\"ready\": true"));
        Callable<String> publication = () -> {
            String response = jdbc.queryForObject(PUBLICATION, String.class, manager, "FINALIZE", project, version);
            assertNotNull(response);
            assertTrue(response.contains("\"lifecycleStatus\": \"PLANNED\""));
            return response;
        };
        assertEquals(List.of("40001", "OK"), race(publication, publication));
        verifyFinalizationHistory(c, manager, project, version);
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(PUBLICATION, String.class,
                manager, "FINALIZE", project, version + 1));
        assertTrue(readiness(manager, project).contains("NOT_PENDING_SETUP"));
        verifyTaskDefinitions(c, project, manager, teamAdmin);
        verifyTaskAssignments(c, project, manager, teamAdmin);
        verifyProjectLabels(c, project, manager, teamAdmin);
        verifyLifecycleCommands(c, project, manager, assurance, admin, teamAdmin, formerCreator);
        long operationalVersion = currentVersion(c, project);
        // Exercise the V69 operational scheduling route on a genuinely finalized Project.
        UUID objective = id(c, """
                SELECT item_id FROM public.project_schedule_items WHERE project_id=? AND kind='OBJECTIVE'
                AND removed_at IS NULL
                """, project);
        assertEquals(operationalVersion + 1, jdbc.queryForObject(SCHEDULE_VERSION, Long.class,
                manager, "REMOVE", project, operationalVersion, objective, null, null,
                "Operational removal", null, null));
        assertTrue(flag(c, "SELECT lifecycle_status_code='PLANNED' FROM public.projects WHERE project_id=?", project));
        assertTrue(flag(c, "SELECT removed_at IS NOT NULL FROM public.project_schedule_items WHERE item_id=?", objective));
        verifyOperationalEvidence(c, manager, formerCreator, project, operationalVersion + 1);
        verifyEvidenceRaces(c, organizationId, teamAdmin, project);
        verifyManagerReplacement(c, organizationId, admin, teamAdmin, manager, formerCreator, project);

    }

    private static final String LABEL_CATALOG = "SELECT public.epms_label_catalog(?,?,?,?,?,?,?,?,?,?)";
    private static final String TASK_LABEL = "SELECT public.epms_task_label_command(?,?,?,?,?,?)";
    private static final String LABEL_BOARD = "SELECT public.epms_task_board_sorted(?,?,?,?,?,?,?,?,?,?)";

    private static void verifyProjectLabels(Connection c, UUID project, UUID manager, UUID outsider)
            throws Exception {
        JdbcTemplate jdbc = runtimeJdbc();
        Callable<String> create = () -> jdbc.queryForObject(LABEL_CATALOG, String.class, manager, project,
                "CREATE", null, null, "Concurrency probe", null, null, null, null);
        assertEquals(List.of("23505", "OK"), race(create, create));
        UUID participation = id(c, "SELECT participation_id FROM public.project_team_participations "
                + "WHERE project_id=? AND team_function_code='DEVELOPMENT' AND ended_at IS NULL LIMIT 1", project);
        UUID lead = id(c, "SELECT l.user_id FROM public.project_team_participations p "
                + "JOIN public.team_leadership_assignments l ON l.team_id=p.team_id "
                + "WHERE p.participation_id=? AND l.ended_at IS NULL", participation);
        c.setAutoCommit(false);
        try {
            UUID org = id(c, "SELECT organization_id FROM public.projects WHERE project_id=?", project);
            UUID team = id(c, "SELECT team_id FROM public.project_team_participations WHERE participation_id=?",
                    participation);
            UUID member = acceptanceMember(c, org, "LabelFixtureMember");
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertNotNull(scalar(c, "SELECT public.epms_team_command_join_member(?,?,?,?)",
                    outsider, team, member, "Label read-only member fixture"));
            UUID task = createAssignmentTask(c, project, manager, participation, "Label fixture");
            UUID label = verifyLabelCatalog(c, project, manager, lead, outsider);
            verifyLabelAssignments(c, project, manager, lead, outsider, task, label);
            verifyCrossProjectLabel(c, project, manager, task);
            execute(c, "RESET ROLE");
            assertTrue(flag(c, "SELECT count(*)=2 AND count(*) FILTER(WHERE removed_at IS NULL)=1 "
                    + "FROM public.task_labels WHERE task_id=? AND label_id=?", task, label));
            assertTrue(flag(c, "SELECT count(*)=3 FROM public.label_history WHERE task_id=?", task));
            assertTrue(flag(c, "SELECT count(*)=1 FROM public.label_history WHERE label_id=? "
                    + "AND operation='UPDATE' AND old_snapshot->>'name'='Security Review'", label));
            for (String table : List.of("labels", "task_labels", "label_history")) {
                assertTrue(flag(c, "SELECT NOT has_table_privilege('epms_rbac_runtime',?, "
                        + "'SELECT,INSERT,UPDATE,DELETE,TRUNCATE')", "public." + table));
            }
            assertTrue(flag(c, "SELECT count(*)=2 FROM pg_constraint WHERE conrelid='public.task_labels'::regclass "
                    + "AND confrelid IN ('public.tasks'::regclass,'public.labels'::regclass) AND convalidated"));
            expectCollaborationState(c, "42501", "DELETE FROM public.label_history WHERE false");
            UUID active = id(c, "SELECT label_id FROM public.labels WHERE project_id=? AND name='Security Reviews'",
                    project);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            verifyLabelCardinality(c, project, manager, member, task, label, active, participation);
        } finally {
            c.rollback();
            c.setAutoCommit(true);
        }
    }

    private static void verifyLabelCardinality(Connection c, UUID project, UUID manager, UUID member,
            UUID task, UUID archived, UUID active, UUID participation) throws SQLException {
        assertNotNull(scalar(c, LABEL_CATALOG, member, project, "LIST", null, null, null, null, null, null, null));
        assertNull(scalar(c, TASK_LABEL, member, project, task, "ASSIGN", active, 3L));
        assertNull(scalar(c, TASK_LABEL, member, project, task, "REMOVE", archived, 3L));
        UUID otherTask = createAssignmentTask(c, project, manager, participation, "Second label fixture");
        assertNotNull(scalar(c, TASK_LABEL, manager, project, task, "ASSIGN", active, 3L));
        assertNotNull(scalar(c, TASK_LABEL, manager, project, otherTask, "ASSIGN", active, 0L));
        assertEquals(2, ((Number) scalar(c, "SELECT jsonb_array_length(public.epms_task_label_command(?,?,?,?,?,?)::jsonb)",
                member, project, task, "LIST", null, null)).intValue());
        assertEquals(2, ((Number) scalar(c, "SELECT (public.epms_task_board_sorted(?,?,?,?,?,?,?,?,?,?)::jsonb"
                + "->>'total')::integer", member, project, null, null, null, false, 1, 0, "DUE", active)).intValue());
        assertNotNull(scalar(c, TASK_LABEL, manager, project, task, "REMOVE", archived, 4L));
    }

    private static void verifyCrossProjectLabel(Connection c, UUID project, UUID manager, UUID task)
            throws SQLException {
        UUID other = id(c, "SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)",
                manager, "CREATE", null, null, "Foreign label project", null, null, null, null);
        execute(c, "SET LOCAL ROLE epms_rbac_function_owner");
        UUID foreignLabel = id(c, """
                INSERT INTO public.labels(organization_id,project_id,name,created_by_user_id,updated_by_user_id)
                SELECT organization_id,project_id,'Infrastructure',?,? FROM public.projects WHERE project_id=?
                RETURNING label_id
                """, manager, manager, other);
        expectCollaborationState(c, "23503", """
                INSERT INTO public.task_labels(organization_id,project_id,task_id,label_id,created_by_user_id)
                SELECT organization_id,project_id,task_id,?,? FROM public.tasks WHERE task_id=?
                RETURNING task_label_id
                """, foreignLabel, manager, task);
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        assertNull(scalar(c, TASK_LABEL, manager, project, task, "ASSIGN", foreignLabel, 3L));
        assertNull(scalar(c, LABEL_BOARD, manager, project, null, null, null, false, 10, 0, "DUE", foreignLabel));
    }

    private static UUID verifyLabelCatalog(Connection c, UUID project, UUID manager, UUID lead, UUID outsider)
            throws SQLException {
        assertNull(scalar(c, LABEL_CATALOG, outsider, project, "LIST", null, null, null, null, null, null, null));
        assertNull(scalar(c, LABEL_CATALOG, lead, project, "CREATE", null, null, "Denied", null, null, null, null));
        UUID label = id(c, "SELECT (public.epms_label_catalog(?,?,?,?,?,?,?,?,?,?)::jsonb->>'label_id')::uuid",
                manager, project, "CREATE", null, null, "  Security   Review  ", null, "#aabbcc", null, null);
        assertTrue(String.valueOf(scalar(c, LABEL_CATALOG, lead, project, "LIST", null, null, null, null, null, null, null))
                .contains("Security Review"));
        expectCollaborationState(c, "23505", LABEL_CATALOG, manager, project, "CREATE", null, null,
                "security review", null, null, "Override cannot permit duplicate", null);
        expectCollaborationState(c, "23514", LABEL_CATALOG, manager, project, "CREATE", null, null,
                "Security Reviews", null, null, null, null);
        assertNotNull(scalar(c, LABEL_CATALOG, manager, project, "CREATE", null, null,
                "Security Reviews", null, null, "Different approved classification", null));
        assertNotNull(scalar(c, LABEL_CATALOG, manager, project, "UPDATE", label, 0L,
                "Infrastructure", "Updated description", "#112233", null, null));
        expectCollaborationState(c, "40001", LABEL_CATALOG, manager, project, "UPDATE", label, 0L,
                "Stale", null, null, null, null);
        return label;
    }

    private static void verifyLabelAssignments(Connection c, UUID project, UUID manager, UUID lead,
            UUID outsider, UUID task, UUID label) throws SQLException {
        assertNull(scalar(c, TASK_LABEL, outsider, project, task, "ASSIGN", label, 0L));
        assertNull(scalar(c, TASK_LABEL, manager, project, task, "ASSIGN", UUID.randomUUID(), 0L));
        assertNotNull(scalar(c, TASK_LABEL, lead, project, task, "ASSIGN", label, 0L));
        expectCollaborationState(c, "23505", TASK_LABEL, manager, project, task, "ASSIGN", label, 1L);
        expectCollaborationState(c, "40001", TASK_LABEL, manager, project, task, "REMOVE", label, 0L);
        assertTrue(String.valueOf(scalar(c, LABEL_BOARD, lead, project, null, null, null, false, 10, 0, "DUE", label))
                .contains(label.toString()));
        assertNotNull(scalar(c, TASK_LABEL, manager, project, task, "REMOVE", label, 1L));
        assertEquals("[]", scalar(c, TASK_LABEL, lead, project, task, "LIST", null, null));
        assertNotNull(scalar(c, TASK_LABEL, manager, project, task, "ASSIGN", label, 2L));
        assertNotNull(scalar(c, LABEL_CATALOG, manager, project, "ARCHIVE", label, 1L,
                null, null, null, null, "Retired classification"));
        assertTrue(String.valueOf(scalar(c, TASK_LABEL, lead, project, task, "LIST", null, null))
                .contains(label.toString()));
        expectCollaborationState(c, "23514", TASK_LABEL, manager, project, task, "ASSIGN", label, 3L);
        expectCollaborationState(c, "23505", LABEL_CATALOG, manager, project, "CREATE", null, null,
                "Infrastructure", null, null, null, null);
        assertNull(scalar(c, LABEL_BOARD, outsider, project, null, null, null, false, 10, 0, "DUE", label));
    }

    private static void verifyTaskAssignments(Connection c, UUID project, UUID manager, UUID securityAdmin)
            throws SQLException {
        UUID participation = id(c, """
                SELECT participation_id FROM public.project_team_participations
                WHERE project_id=? AND team_function_code='DEVELOPMENT' AND ended_at IS NULL LIMIT 1
                """, project);
        UUID team = id(c, "SELECT team_id FROM public.project_team_participations WHERE participation_id=?",
                participation);
        UUID lead = id(c, """
                SELECT user_id FROM public.team_leadership_assignments WHERE team_id=? AND ended_at IS NULL LIMIT 1
                """, team);
        UUID org = id(c, "SELECT organization_id FROM public.projects WHERE project_id=?", project);
        c.setAutoCommit(false);
        try {
            UUID member = acceptanceMember(c, org, "TaskAssignmentMember");
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertNotNull(scalar(c, "SELECT public.epms_team_command_join_member(?,?,?,?)",
                    securityAdmin, team, member, "Task assignment fixture"));
            UUID task = createAssignmentTask(c, project, manager, participation, "Assignment example");
            UUID prerequisite = createAssignmentTask(c, project, manager, participation, "Prerequisite example");
            verifyAssignmentCommands(c, project, manager, securityAdmin, lead, member, task);
            assertNotNull(scalar(c, "SELECT public.epms_task_assignment(?,?,?,?,?,?,?)",
                    lead, "ASSIGN", project, prerequisite, 0L, member, null));
            verifyMemberWorkspace(c, member, project, task);
            verifyDependencyCommands(c, project, manager, securityAdmin, task, prerequisite);
            verifyTaskReadAndDependencyRemoval(c, project, manager, securityAdmin, task, prerequisite);
            execute(c, "RESET ROLE");
            assertTrue(flag(c, """
                    SELECT count(*)=2 AND count(*) FILTER (WHERE unassigned_at IS NULL)=1
                        AND bool_or(assignment_period_number=1 AND end_reason_code='REASSIGNMENT'
                            AND ended_by_user_id=? AND end_comment='Transfer work')
                        AND bool_or(assignment_period_number=2 AND user_id=? AND unassigned_at IS NULL)
                    FROM public.task_assignments WHERE task_id=?
                    """, manager, lead, task));
            assertTrue(flag(c, "SELECT NOT public.epms_task_prerequisites_complete(?)", task));
            assertTrue(flag(c, "SELECT public.epms_task_prerequisites_complete(?)", prerequisite));
            assertTrue(flag(c, """
                    SELECT NOT has_table_privilege('epms_rbac_runtime','public.task_assignments','UPDATE')
                        AND NOT has_table_privilege('epms_rbac_runtime','public.task_dependencies','INSERT')
                    """));
        } finally {
            c.rollback();
            c.setAutoCommit(true);
        }
    }

    private static void verifyMemberWorkspace(Connection c, UUID member, UUID project, UUID task)
            throws SQLException {
        assertNull(scalar(c, "SELECT public.epms_browser_policy(?,?)", member, 10));
        assertTrue(flag(c, """
                SELECT jsonb_array_length(h->'statuses') > 0
                  AND NOT (h->>'canReview')::boolean
                  AND jsonb_array_length(h->'assignments') = 2
                  AND h->'assignments'->0->>'end_comment' IS NULL
                  AND h->'assignments'->0->>'end_reason_code' IS NULL
                  AND h->'statuses'->0->>'new_status_code' = 'TO_DO'
                FROM (SELECT public.epms_task_history(?,?,?)::jsonb AS h) AS events
                """, member, project, task));
    }

    private static void verifyTaskReadAndDependencyRemoval(Connection c, UUID project, UUID manager,
            UUID outsider, UUID task, UUID prerequisite) throws SQLException {
        String remove = "SELECT public.epms_task_dependency_remove(?,?,?,?,?,?)";
        String history = "SELECT public.epms_task_history(?,?,?)";
        String board = "SELECT public.epms_task_board(?,?,?,?,?,?,?,?)";
        assertNull(scalar(c, remove, outsider, project, task, prerequisite, 3L, "Denied"));
        assertNull(scalar(c, history, outsider, project, task));
        assertNull(scalar(c, board, outsider, project, null, null, null, false, 10, 0));
        assertNotNull(scalar(c, history, manager, project, task));
        assertNotNull(scalar(c, board, manager, project, null, "ASSIGNED", null, false, 10, 0));
        assertNotNull(scalar(c, remove, manager, project, task, prerequisite, 3L, "Obsolete dependency"));
        expectCollaborationState(c, "23514", remove, manager, project, task, prerequisite, 4L, "Already removed");
        execute(c, "RESET ROLE");
        assertTrue(flag(c, "SELECT public.epms_task_prerequisites_complete(?)", task));
        assertTrue(flag(c, "SELECT count(*)=1 FROM public.task_dependencies WHERE task_id=? "
                + "AND removed_at IS NOT NULL AND removed_by_user_id=? AND removal_reason='Obsolete dependency'",
                task, manager));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        assertNotNull(scalar(c, "SELECT public.epms_task_dependency_add(?,?,?,?,?)",
                manager, project, task, prerequisite, 4L));
    }

    private static UUID createAssignmentTask(Connection c, UUID project, UUID manager, UUID participation,
            String title) throws SQLException {
        return id(c, "SELECT (public.epms_task_definition(?,?,?,?,?,?,?,?,?,?,?)::jsonb->>'task_id')::uuid",
                manager, "CREATE", project, null, participation, null, title, null, null,
                java.time.LocalDate.of(2027, 3, 1), java.time.LocalDate.of(2027, 3, 31));
    }

    private static void verifyAssignmentCommands(Connection c, UUID project, UUID manager, UUID securityAdmin,
            UUID lead, UUID member, UUID task) throws SQLException {
        String command = "SELECT public.epms_task_assignment(?,?,?,?,?,?,?)";
        assertNull(scalar(c, command, securityAdmin, "ASSIGN", project, task, 0L, lead, null));
        assertNull(scalar(c, command, manager, "ASSIGN", project, task, 0L, securityAdmin, null));
        assertNull(scalar(c, command, member, "ASSIGN", project, task, 0L, lead, null));
        assertNotNull(scalar(c, command, member, "SELECT", project, task, 0L, null, null));
        java.sql.Savepoint stale = c.setSavepoint();
        try {
            assertEquals("40001", assertThrows(SQLException.class, () -> scalar(c, command,
                    lead, "SELECT", project, task, 0L, null, null)).getSQLState());
        } finally {
            c.rollback(stale);
            c.releaseSavepoint(stale);
        }
        assertNotNull(scalar(c, command, manager, "REASSIGN", project, task, 1L, lead, "Transfer work"));
    }

    private static void verifyDependencyCommands(Connection c, UUID project, UUID manager, UUID securityAdmin,
            UUID task, UUID prerequisite) throws SQLException {
        String command = "SELECT public.epms_task_dependency_add(?,?,?,?,?)";
        assertNull(scalar(c, command, securityAdmin, project, task, prerequisite, 2L));
        assertNotNull(scalar(c, command, manager, project, task, prerequisite, 2L));
        java.sql.Savepoint cycle = c.setSavepoint();
        try {
            assertEquals("23514", assertThrows(SQLException.class, () -> scalar(c, command,
                    manager, project, prerequisite, task, 1L)).getSQLState());
        } finally {
            c.rollback(cycle);
            c.releaseSavepoint(cycle);
        }
        java.sql.Savepoint invalid = c.setSavepoint();
        try {
            assertEquals("23514", assertThrows(SQLException.class, () -> scalar(c, command,
                    manager, project, prerequisite, UUID.randomUUID(), 1L)).getSQLState());
        } finally {
            c.rollback(invalid);
            c.releaseSavepoint(invalid);
        }
    }

    private static void verifyTaskDefinitions(Connection c, UUID project, UUID manager, UUID securityAdmin)
            throws SQLException {
        UUID participation = id(c, """
                SELECT participation_id FROM public.project_team_participations
                WHERE project_id=? AND team_function_code='DEVELOPMENT' AND ended_at IS NULL
                LIMIT 1
                """, project);
        UUID lead = id(c, """
                SELECT l.user_id FROM public.project_team_participations p
                JOIN public.team_leadership_assignments l ON l.team_id=p.team_id
                WHERE p.participation_id=? AND l.ended_at IS NULL LIMIT 1
                """, participation);
        UUID review = id(c, """
                SELECT participation_id FROM public.project_team_participations
                WHERE project_id=? AND team_function_code='REVIEW' AND ended_at IS NULL LIMIT 1
                """, project);
        c.setAutoCommit(false);
        try {
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            verifyTaskDefinitionCommands(c, project, manager, securityAdmin, participation, lead, review);
        } finally {
            c.rollback();
            c.setAutoCommit(true);
        }
    }

    private static void verifyTaskDefinitionCommands(Connection c, UUID project, UUID manager, UUID securityAdmin,
            UUID participation, UUID lead, UUID review) throws SQLException {
        var start = java.time.LocalDate.of(2027, 3, 1);
        var due = java.time.LocalDate.of(2027, 3, 31);
        String command = "SELECT public.epms_task_definition(?,?,?,?,?,?,?,?,?,?,?)";
        assertNull(scalar(c, command, securityAdmin, "CREATE", project, null, participation, null,
                "Denied", null, null, start, due));
        assertNull(scalar(c, command, manager, "CREATE", project, null, review, null,
                "Wrong Team", null, null, start, due));
        UUID task = id(c, "SELECT (public.epms_task_definition(?,?,?,?,?,?,?,?,?,?,?)::jsonb->>'task_id')::uuid",
                manager, "CREATE", project, null, participation, null, "Task definition", null, null, start, due);
        assertNotNull(scalar(c, command, lead, "CREATE", project, null, participation, null,
                "Team Lead creation", null, "LOW", start, due));
        assertNull(scalar(c, command, securityAdmin, "READ", project, task, null, null,
                null, null, null, null, null));
        assertNull(scalar(c, command, manager, "READ", UUID.randomUUID(), task, null, null,
                null, null, null, null, null));
        assertNotNull(scalar(c, command, lead, "READ", project, task, null, null,
                null, null, null, null, null));
        assertNotNull(scalar(c, command, lead, "UPDATE", project, task, null, 0L,
                "Updated Task", "Definition", "HIGH", start, due));
        verifyTaskDefinitionRejections(c, command, project, task, manager, participation, start, due);
        execute(c, "RESET ROLE");
        verifyTaskProjectDateGuard(c, project, start);
        assertTrue(flag(c, """
                SELECT title='Updated Task' AND priority_code='HIGH' AND version=1
                    AND lifecycle_status_code='TO_DO' AND participation_id=?
                FROM public.tasks WHERE task_id=?
                """, participation, task));
        assertTrue(flag(c, """
                SELECT count(*)=2 AND bool_or(version=0 AND snapshot->>'priority_code'='MEDIUM')
                FROM public.task_definition_history WHERE task_id=?
                """, task));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.task_status_history WHERE task_id=? AND new_status_code='TO_DO'
                """, task));
        assertTrue(flag(c, """
                SELECT count(*)>=2 FROM public.project_governance_denial_history WHERE actor_user_id=?
                    AND operation IN ('TASK_CREATE','TASK_READ')
                """, securityAdmin));
        assertTrue(flag(c, """
                SELECT NOT has_table_privilege('epms_rbac_runtime','public.tasks','INSERT')
                    AND NOT has_table_privilege('epms_rbac_runtime','public.tasks','SELECT')
                    AND NOT has_function_privilege('epms_app',
                    'public.epms_task_definition(uuid,text,uuid,uuid,uuid,bigint,text,text,text,date,date)','EXECUTE')
                """));
        verifyTaskReminderReschedule(c, project, manager, task, start, due);
    }

    private static void verifyTaskReminderReschedule(Connection c, UUID project, UUID manager, UUID task,
            java.time.LocalDate start, java.time.LocalDate due) throws SQLException {
        assertTrue(flag(c, "SELECT count(*)=2 FROM public.task_deadline_reminders WHERE task_id=?", task));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        assertNotNull(scalar(c, "SELECT public.epms_task_definition(?,?,?,?,?,?,?,?,?,?,?)",
                manager, "UPDATE", project, task, null, 1L, "Updated Task", "Definition", "HIGH",
                start, due.minusDays(1)));
        execute(c, "RESET ROLE");
        assertTrue(flag(c, """
                SELECT count(*)=4 AND count(*) FILTER (WHERE task_version=2)=2
                    AND NOT bool_or(task_version=0 AND public.epms_task_deadline_open(reminder_id))
                FROM public.task_deadline_reminders WHERE task_id=?
                """, task));
    }

    private static void verifyTaskProjectDateGuard(Connection c, UUID project, java.time.LocalDate start)
            throws SQLException {
        java.sql.Savepoint boundary = c.setSavepoint();
        try {
            SQLException rejected = assertThrows(SQLException.class, () -> execute(c,
                    "UPDATE public.projects SET start_date=? WHERE project_id=?", start.plusDays(1), project));
            assertEquals("23514", rejected.getSQLState());
            assertTrue(rejected.getMessage().contains("Task schedule outside Project dates"));
        } finally {
            c.rollback(boundary);
            c.releaseSavepoint(boundary);
        }
    }

    private static void verifyTaskDefinitionRejections(Connection c, String command, UUID project, UUID task,
            UUID manager, UUID participation, java.time.LocalDate start, java.time.LocalDate due) throws SQLException {
        java.sql.Savepoint invalid = c.setSavepoint();
        try {
            assertEquals("22023", assertThrows(SQLException.class, () -> scalar(c, command,
                    manager, "CREATE", project, null, participation, null,
                    "Outside schedule", null, null, start.minusDays(1), due)).getSQLState());
        } finally {
            c.rollback(invalid);
            c.releaseSavepoint(invalid);
        }
        java.sql.Savepoint stale = c.setSavepoint();
        try {
            assertEquals("40001", assertThrows(SQLException.class, () -> scalar(c, command,
                    manager, "UPDATE", project, task, null, 0L,
                    "Stale change", null, "LOW", start, due)).getSQLState());
        } finally {
            c.rollback(stale);
            c.releaseSavepoint(stale);
        }
        java.sql.Savepoint direct = c.setSavepoint();
        try {
            assertEquals("42501", assertThrows(SQLException.class, () -> execute(c,
                    "UPDATE public.tasks SET title='Bypass' WHERE task_id=?", task)).getSQLState());
        } finally {
            c.rollback(direct);
            c.releaseSavepoint(direct);
        }
    }

    private static void verifyLifecycleCommands(Connection c, UUID project, UUID manager, UUID pad,
            UUID admin, UUID securityAdmin, UUID recovery) throws Exception {
        JdbcTemplate jdbc = runtimeJdbc();
        long version = currentVersion(c, project);
        assertNull(jdbc.queryForObject(LIFECYCLE, Long.class, securityAdmin, project,
                "START", version, null, "Denied"));
        assertNull(jdbc.queryForObject(LIFECYCLE, Long.class, manager, project,
                "CANCEL", version, "OTHER", "Denied"));
        assertTrue(flag(c, """
                SELECT count(*)>=1 FROM public.project_governance_denial_history
                WHERE actor_user_id=? AND operation='LIFECYCLE_START'
                """, securityAdmin));
        Callable<Long> hold = () -> jdbc.queryForObject(LIFECYCLE, Long.class, manager, project,
                "HOLD", version, "OTHER", "Concurrent hold");
        assertEquals(List.of("40001", "OK"), race(hold, hold));
        assertTrue(flag(c, """
                SELECT lifecycle_status_code='ON_HOLD' AND resume_status_code='PLANNED'
                FROM public.projects WHERE project_id=?
                """, project));
        verifySavedStateBoundary(c, jdbc, project);
        assertEquals(version + 2, jdbc.queryForObject(LIFECYCLE, Long.class, manager, project,
                "RESUME", version + 1, null, "Resolved"));
        assertTrue(flag(c, LIFECYCLE_STATE, "PLANNED", project));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                "SELECT public.epms_project_write_lifecycle(?,?,?,?,?,?)", Long.class,
                manager, project, "START", version + 2, null, "Direct writer"));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                "SELECT count(*) FROM public.project_interim_review_history", Long.class));
        verifyLifecycleScenario(c, project, manager, pad, admin, securityAdmin, recovery);
        verifyWorkflowRollback(c, project);
        assertEquals(version + 2, currentVersion(c, project));
        assertTrue(flag(c, LIFECYCLE_STATE, "PLANNED", project));
    }

    private static void verifyWorkflowRollback(Connection c, UUID project) throws SQLException {
        assertTrue(flag(c, """
                SELECT NOT EXISTS (SELECT 1 FROM public.project_interim_followup_history WHERE project_id=?)
                   AND NOT EXISTS (SELECT 1 FROM public.project_lifecycle_request_history WHERE project_id=?)
                   AND NOT EXISTS (SELECT 1 FROM public.project_operational_blocker_history WHERE project_id=?)
                   AND NOT EXISTS (SELECT 1 FROM public.project_lifecycle_notification_events WHERE project_id=?
                    AND event_code IN ('INTERIM_REVIEW_FOLLOWUP','LIFECYCLE_REQUEST_RECORDED',
                                       'OPERATIONAL_BLOCKER_RECORDED'))
                """, project, project, project, project));
    }

    private static void verifySavedStateBoundary(Connection c, JdbcTemplate jdbc, UUID project) throws SQLException {
        assertThrows(DataAccessException.class, () -> jdbc.update(
                "UPDATE public.projects SET resume_status_code='IN_PROGRESS' WHERE project_id=?", project));
        execute(c, "SET ROLE epms_rbac_function_owner");
        try {
            SQLException denied = assertThrows(SQLException.class, () -> execute(c,
                    "UPDATE public.projects SET resume_status_code='IN_PROGRESS' WHERE project_id=?", project));
            assertEquals("23514", denied.getSQLState());
        } finally {
            execute(c, "RESET ROLE");
        }
    }

    private static void verifyLifecycleScenario(Connection c, UUID project, UUID manager, UUID pad,
            UUID admin, UUID securityAdmin, UUID recovery) throws SQLException {
        UUID participation = id(c, """
                SELECT participation_id FROM public.project_team_participations
                WHERE project_id=? AND team_function_code='REVIEW' AND ended_at IS NULL
                """, project);
        UUID reviewer = id(c, """
                SELECT m.user_id FROM public.project_team_participations p
                JOIN public.team_memberships m ON m.team_id=p.team_id AND m.left_at IS NULL
                WHERE p.participation_id=? AND public.epms_project_interim_lead(m.user_id,p.project_id,?)
                ORDER BY m.user_id LIMIT 1
                """, participation, participation);
        UUID development = id(c, """
                SELECT team_id FROM public.project_team_participations WHERE project_id=?
                AND team_function_code='DEVELOPMENT' AND ended_at IS NULL
                """, project);
        long version = currentVersion(c, project);
        c.setAutoCommit(false);
        try {
            verifySystemExpirationHold(c, project, admin, recovery, version);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertEquals(version + 1, scalar(c, LIFECYCLE, manager, project, "START", version, null, "Start"));
            verifyTaskLifecycle(c, project, manager, securityAdmin, admin);
            long reviewed = verifyInterimScenario(c, project, manager, pad, reviewer, participation, version + 1);
            verifyFollowupWorkflow(c, project, manager, pad, reviewer, admin, reviewed);
            verifyRequestAndBlockerWorkflow(c, project, manager, pad, admin, reviewer, reviewed);
            verifyFinalAssuranceScenario(c, project, manager, pad, reviewer, participation, securityAdmin, reviewed);
            verifyExecutingLeadershipReplacement(c, project, securityAdmin, development, reviewed);
            long resumed = verifyTeamLossScenario(c, project, manager, securityAdmin, development, reviewed);
            long recovered = verifyOperationalManagementVacancy(c, project, manager, admin,
                    securityAdmin, recovery, resumed);
            assertEquals(recovered + 1, scalar(c, LIFECYCLE, admin, project, "CANCEL", recovered, "OTHER", "Close"));
            execute(c, "RESET ROLE");
            assertTrue(flag(c, """
                    SELECT lifecycle_status_code='CANCELLED' AND resume_status_code IS NULL
                      AND cancelled_by_user_id=? AND cancellation_comment='Close'
                    FROM public.projects WHERE project_id=?
                    """, admin, project));
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.project_status_history WHERE project_id=?
                    AND operation_code='CANCEL' AND project_version=? AND changed_by_user_id=?
                    """, project, recovered + 1, admin));
            verifyExpandedLifecycleHistory(c, project);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            expectLifecycleConflict(c, recovery, project, "START", recovered + 1, null);
        } finally {
            c.rollback();
            c.setAutoCommit(true);
        }
    }

    private static void verifyTaskLifecycle(Connection c, UUID project, UUID manager, UUID securityAdmin, UUID admin)
            throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            execute(c, "RESET ROLE");
            UUID participation = id(c, """
                    SELECT participation_id FROM public.project_team_participations
                    WHERE project_id=? AND team_function_code='DEVELOPMENT' AND ended_at IS NULL LIMIT 1
                    """, project);
            UUID team = id(c, PARTICIPATION_TEAM, participation);
            UUID lead = id(c, """
                    SELECT user_id FROM public.team_leadership_assignments WHERE team_id=? AND ended_at IS NULL LIMIT 1
                    """, team);
            UUID org = id(c, "SELECT organization_id FROM public.projects WHERE project_id=?", project);
            UUID member = acceptanceMember(c, org, "TaskLifecycleMember");
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertNotNull(scalar(c, "SELECT public.epms_team_command_join_member(?,?,?,?)",
                    securityAdmin, team, member, "Task lifecycle fixture"));
            assertTrue(flag(c, """
                    SELECT EXISTS (SELECT 1 FROM jsonb_array_elements(
                      public.epms_task_report(?,?,'METRICS',1,0)::jsonb->'teams') x
                      WHERE x->>'team_id'=?::text)
                    """, manager, project, team));
            UUID first = createAssignmentTask(c, project, manager, participation, "Lifecycle prerequisite");
            UUID second = createAssignmentTask(c, project, manager, participation, "Lifecycle dependent");
            verifyTaskLifecycleCommands(c, new TaskLifecycleActors(project, manager, securityAdmin, lead, member),
                    first, second);
            UUID selfReview = createAssignmentTask(c, project, manager, participation, "Self review protection");
            verifyTaskSelfReview(c, new TaskLifecycleActors(project, manager, securityAdmin, lead, member), selfReview);
            verifyTaskDelegationAndRecovery(c, new TaskLifecycleActors(project, manager, securityAdmin, lead, member),
                    participation, team, org);
            verifyTaskOwnershipTransfer(c, new TaskLifecycleActors(project, manager, securityAdmin, lead, member),
                    participation, org, admin);
            execute(c, "RESET ROLE");
            assertTrue(flag(c, """
                    SELECT lifecycle_status_code='COMPLETED' AND completed_at IS NOT NULL
                        AND cancelled_at IS NULL AND version=9 FROM public.tasks WHERE task_id=?
                    """, first));
            assertTrue(flag(c, """
                    SELECT count(*)=9 AND count(*) FILTER (WHERE new_status_code='RETURNED'
                        AND changed_by_user_id=? AND comment='Correct work')=1
                    FROM public.task_status_history WHERE task_id=?
                    """, lead, first));
            assertTrue(flag(c, """
                    SELECT lifecycle_status_code='CANCELLED' AND cancelled_by_user_id=?
                        AND cancellation_reason_code='OTHER' AND completed_at IS NULL
                    FROM public.tasks WHERE task_id=?
                    """, manager, second));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
        }
    }

    private static void verifyTaskDelegationAndRecovery(Connection c, TaskLifecycleActors a, UUID participation,
            UUID team, UUID org) throws SQLException {
        execute(c, "RESET ROLE");
        UUID reviewer = acceptanceMember(c, org, "TaskDelegatedReviewer");
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        assertNotNull(scalar(c, "SELECT public.epms_team_command_join_member(?,?,?,?)",
                a.securityAdmin(), team, reviewer, "Reviewer fixture"));
        String delegation = "SELECT public.epms_task_reviewer_command(?,?,?,?,?,?)";
        assertNull(scalar(c, delegation, a.member(), a.project(), participation, "GRANT", reviewer, "Denied"));
        assertNotNull(scalar(c, delegation, a.lead(), a.project(), participation, "GRANT", reviewer, "Review work"));
        UUID task = createAssignmentTask(c, a.project(), a.manager(), participation, "Delegated review");
        String assignment = "SELECT public.epms_task_assignment(?,?,?,?,?,?,?)";
        assertNotNull(scalar(c, assignment, a.manager(), "ASSIGN", a.project(), task, 0L, a.member(), null));
        assertNotNull(scalar(c, TASK_TRANSITION, a.member(), a.project(), task, "START", 1L, null, null));
        assertNotNull(scalar(c, TASK_TRANSITION, a.member(), a.project(), task, "SUBMIT", 2L, null, null));
        assertTrue(dashboardReview(c, reviewer, task));
        assertTrue(dashboardReview(c, a.lead(), task));
        assertFalse(dashboardReview(c, a.member(), task));
        assertNotNull(scalar(c, TASK_TRANSITION, reviewer, a.project(), task, "RETURN", 3L, null, "Correct"));
        assertNotNull(scalar(c, delegation, a.lead(), a.project(), participation, "REVOKE", reviewer, "End review"));
        verifyReviewerAccessHistory(c, a, participation, reviewer);
        assertNotNull(scalar(c, TASK_TRANSITION, a.member(), a.project(), task, "RESTART", 4L, null, null));
        assertNotNull(scalar(c, TASK_TRANSITION, a.member(), a.project(), task, "SUBMIT", 5L, null, null));
        assertFalse(dashboardReview(c, reviewer, task));
        assertNull(scalar(c, TASK_TRANSITION, reviewer, a.project(), task, "APPROVE", 6L, null, null));
        verifyTaskAssignmentLoss(c, a, team, reviewer, task);
    }

    private static void verifyReviewerAccessHistory(Connection c, TaskLifecycleActors a, UUID participation,
            UUID reviewer) throws SQLException {
        String history = "SELECT public.epms_task_reviewer_history(?,?,?,?,?)";
        assertNull(scalar(c, history, a.member(), a.project(), participation, 20, 0));
        assertNull(scalar(c, history, reviewer, a.project(), participation, 20, 0));
        assertNull(scalar(c, history, a.manager(), a.project(), UUID.randomUUID(), 20, 0));
        assertTrue(flag(c, """
                SELECT h->>'total'='2' AND h->'events'->0->>'operation_code'='REVOKE'
                  AND h->'events'->0->>'reason'='End review'
                  AND h->'events'->0->>'reviewer_name' IS NOT NULL
                  AND h->'events'->0->>'actor_name' IS NOT NULL
                FROM (SELECT public.epms_task_reviewer_history(?,?,?,?,?)::jsonb AS h) q
                """, a.lead(), a.project(), participation, 1, 0));
        assertTrue(flag(c, """
                SELECT h->'events'->0->>'operation_code'='GRANT'
                  AND h->'events'->0->>'reason'='Review work'
                FROM (SELECT public.epms_task_reviewer_history(?,?,?,?,?)::jsonb AS h) q
                """, a.manager(), a.project(), participation, 1, 1));
        assertFalse(flag(c, "SELECT has_table_privilege(current_user, "
                + "'public.task_reviewer_delegation_history','SELECT')"));
        assertNull(scalar(c, "SELECT public.epms_task_reviewer_command(?,?,?,?,?,?)",
                a.manager(), a.project(), participation, "GRANT", reviewer, "Denied"));
    }

    private static void verifyTaskAssignmentLoss(Connection c, TaskLifecycleActors a, UUID team, UUID replacement,
            UUID task) throws SQLException {
        execute(c, "RESET ROLE");
        UUID membership = id(c, "SELECT team_membership_id FROM public.team_memberships "
                + "WHERE team_id=? AND user_id=? AND left_at IS NULL", team, a.member());
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        execute(c, "SELECT public.epms_team_command_leave_member(?,?,?,?,?,?)",
                a.securityAdmin(), team, membership, "ADMINISTRATIVE", "OTHER", "Eligibility fixture");
        execute(c, "RESET ROLE");
        execute(c, "SET CONSTRAINTS public.trg_alt_eligibility_team_memberships IMMEDIATE");
        execute(c, "SET CONSTRAINTS public.trg_alt_eligibility_team_memberships DEFERRED");
        assertTrue(flag(c, "SELECT count(*)=1 FROM public.task_assignments WHERE task_id=? "
                + "AND unassigned_at IS NOT NULL AND end_reason_code='SECURITY_INELIGIBILITY' "
                + "AND ended_by_user_id IS NULL", task));
        UUID source = id(c, "SELECT task_assignment_id FROM public.task_assignments WHERE task_id=?", task);
        assertTrue(flag(c, "SELECT public.epms_project_notification_condition_open('TASK_ASSIGNMENT_LOSS',?)", source));
        assertTrue(flag(c, """
                SELECT public.epms_project_notification_source_scope(?,source_kind,source_id,organization_id,
                    project_id,section_id,team_id,event_code,occurred_at)
                FROM public.project_notification_sources WHERE source_kind='TASK_ASSIGNMENT_LOSS' AND source_id=?
                """, a.manager(), source));
        assertFalse(flag(c, """
                SELECT public.epms_project_notification_source_scope(?,source_kind,source_id,organization_id,
                    project_id,section_id,team_id,event_code,occurred_at)
                FROM public.project_notification_sources WHERE source_kind='TASK_ASSIGNMENT_LOSS' AND source_id=?
                """, a.member(), source));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        assertNull(scalar(c, TASK_TRANSITION, a.lead(), a.project(), task, "APPROVE", 7L, null, null));
        assertNotNull(scalar(c, "SELECT public.epms_task_assignment(?,?,?,?,?,?,?)",
                a.manager(), "REASSIGN", a.project(), task, 7L, replacement, "Restore eligibility"));
        assertNotNull(scalar(c, TASK_TRANSITION, replacement, a.project(), task, "RESTART", 8L, null, null));
        execute(c, "RESET ROLE");
        assertTrue(flag(c, "SELECT NOT public.epms_project_notification_condition_open('TASK_ASSIGNMENT_LOSS',?)",
                source));
        assertTrue(flag(c, "SELECT count(*)=2 FROM public.task_assignments WHERE task_id=?", task));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
    }

    private static void verifyTaskOwnershipTransfer(Connection c, TaskLifecycleActors a, UUID participation,
            UUID org, UUID admin) throws SQLException {
        execute(c, "RESET ROLE");
        UUID newLead = acceptanceMember(c, org, "ReplacementTaskLead");
        UUID section = id(c, "SELECT section_id FROM public.project_organizational_sections "
                + "WHERE organization_id=? AND operational_function_code='PROJECT_MANAGEMENT'", org);
        long version = currentVersion(c, a.project());
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        UUID team = id(c, "SELECT public.epms_team_command_create(?,?,?,?,?)",
                a.securityAdmin(), "Task Ownership Replacement Specialists", null, false, "Create replacement");
        UUID membership = id(c, "SELECT public.epms_team_command_join_member(?,?,?,?)",
                a.securityAdmin(), team, newLead, "Join replacement");
        assertNotNull(scalar(c, "SELECT public.epms_team_command_assign_permanent(?,?,?,?)",
                a.securityAdmin(), team, membership, "Appoint replacement"));
        assertNotNull(scalar(c, TEAM_TRANSITION, a.securityAdmin(), team, "ACTIVE", "Activate replacement"));
        assertNotNull(scalar(c, "SELECT public.epms_project_command_team_classification_audited(?,?,?,?,?,?)",
                admin, team, section, "DEVELOPMENT", -1L, "Classify replacement"));
        UUID task = createAssignmentTask(c, a.project(), a.manager(), participation, "Transfer ownership");
        assertNotNull(scalar(c, "SELECT public.epms_task_assignment(?,?,?,?,?,?,?)",
                a.manager(), "ASSIGN", a.project(), task, 0L, a.lead(), null));
        assertEquals(version + 1, scalar(c, "SELECT public.epms_project_change_team(?,?,?,?,?,?,?,?)",
                a.manager(), a.project(), "REPLACE_TEAM", version, participation, team, "REASSIGNMENT", "Transfer"));
        execute(c, "RESET ROLE");
        assertTrue(flag(c, """
                SELECT t.version=2 AND p.team_id=? AND p.ended_at IS NULL
                FROM public.tasks t JOIN public.project_team_participations p USING(participation_id)
                WHERE t.task_id=?
                """, team, task));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.task_assignments WHERE task_id=? AND unassigned_at IS NOT NULL
                    AND end_reason_code='TEAM_REPLACEMENT' AND ended_by_user_id=?
                """, task, a.manager()));
        assertTrue(flag(c, "SELECT count(*)=2 FROM public.task_definition_history WHERE task_id=?", task));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
    }

    private record TaskLifecycleActors(UUID project, UUID manager, UUID securityAdmin, UUID lead, UUID member) { }

    private static void verifyTaskLifecycleCommands(Connection c, TaskLifecycleActors a, UUID first, UUID second)
            throws SQLException {
        String assign = "SELECT public.epms_task_assignment(?,?,?,?,?,?,?)";
        assertNotNull(scalar(c, assign, a.manager(), "ASSIGN", a.project(), first, 0L, a.member(), null));
        assertNotNull(scalar(c, assign, a.manager(), "ASSIGN", a.project(), second, 0L, a.member(), null));
        assertNotNull(scalar(c, "SELECT public.epms_task_dependency_add(?,?,?,?,?)",
                a.manager(), a.project(), second, first, 1L));
        assertNull(scalar(c, TASK_TRANSITION, a.securityAdmin(), a.project(), first, "START", 1L, null, null));
        expectCollaborationState(c, "23514", TASK_TRANSITION,
                a.member(), a.project(), second, "START", 2L, null, null);
        assertNotNull(scalar(c, TASK_TRANSITION, a.member(), a.project(), first, "START", 1L, null, null));
        verifyTaskTimeAndCollaboration(c, a, first);
        verifyTaskReportsAndNotifications(c, a, first);
        expectCollaborationState(c, "40001", TASK_TRANSITION,
                a.member(), a.project(), first, "SUBMIT", 1L, null, null);
        assertNotNull(scalar(c, TASK_TRANSITION, a.member(), a.project(), first, "SUBMIT", 2L, null, null));
        assertNull(scalar(c, TASK_TRANSITION, a.member(), a.project(), first, "APPROVE", 3L, null, null));
        verifyTaskReviewAndResume(c, a, first);
        assertNotNull(scalar(c, TASK_TRANSITION, a.member(), a.project(), second, "START", 2L, null, null));
        assertNotNull(scalar(c, TASK_TRANSITION, a.manager(), a.project(), second, "CANCEL", 3L, "OTHER", "Stop"));
        expectCollaborationState(c, "23514", TASK_TRANSITION,
                a.manager(), a.project(), second, "HOLD", 4L, "OTHER", "Terminal");
    }

    private static boolean dashboardReview(Connection c, UUID actor, UUID task) throws SQLException {
        return flag(c, """
                SELECT (d->>'myReviews')::int > 0 AND EXISTS (
                  SELECT 1 FROM jsonb_array_elements(d->'reviewTasks') x WHERE x->>'taskId'=?::text)
                FROM (SELECT public.epms_project_dashboard(?,1,0)::jsonb AS d) s
                """, task, actor);
    }

    private static void verifyDashboard(Connection c, TaskLifecycleActors a, UUID task) throws SQLException {
        assertTrue(flag(c, """
                SELECT (public.epms_project_workspace_overview(?,?)::jsonb->>'canReadTasks')::boolean
                """, a.manager(), a.project()));
        assertTrue(flag(c, """
                WITH pages AS MATERIALIZED (
                  SELECT public.epms_project_dashboard(?,1,0)::jsonb AS first_page,
                         public.epms_project_dashboard(?,1,2147483647)::jsonb AS last_page)
                SELECT (first_page-'projects')=(last_page-'projects')
                  AND jsonb_array_length(first_page->'projects')=1
                  AND jsonb_array_length(last_page->'projects')=0
                  AND (first_page->>'myOpen')::int=2 AND (first_page->>'blocked')::int>=1
                  AND (first_page->>'unread')::int>=0 AND jsonb_typeof(first_page->'calendar')='array'
                  AND EXISTS (SELECT 1 FROM jsonb_array_elements(first_page->'myTasks') x
                              WHERE x->>'taskId'=?::text)
                  AND (first_page->>'totalProjects')::int=(SELECT sum(value::int)
                       FROM jsonb_each_text(first_page->'projectStatusCounts'))
                  AND (first_page->>'total')::int=(SELECT sum(value::int)
                       FROM jsonb_each_text(first_page->'statusCounts'))
                FROM pages
                """, a.member(), a.member(), task));
        assertTrue(flag(c, """
                SELECT (public.epms_project_dashboard(?,10,0)::jsonb->>'taskProjects')::int=0
                """, a.securityAdmin()));
        assertTrue(flag(c, """
                SELECT NOT has_function_privilege('epms_app',
                    'public.epms_project_dashboard(uuid,integer,integer)','EXECUTE')
                """));
    }

    private static void verifyTaskReportsAndNotifications(Connection c, TaskLifecycleActors a, UUID task)
            throws SQLException {
        verifyDashboard(c, a, task);
        String report = "SELECT public.epms_task_report(?,?,?,?,?)";
        String metrics = String.valueOf(scalar(c, report, a.manager(), a.project(), "METRICS", 1, 0));
        assertTrue(metrics.contains("\"visibleWorkMinutes\": 90"));
        assertTrue(metrics.contains("\"dashboard\":"));
        assertEquals(metrics, scalar(c, report, a.manager(), a.project(), "METRICS", 1, 1));
        assertTrue(flag(c, """
                SELECT (public.epms_task_report(?,?,'METRICS',1,0)::jsonb
                    ->'dashboard'->>'myOpen')::int >= 2
                """, a.member(), a.project()));
        assertTrue(flag(c, """
                SELECT (public.epms_task_report(?,?,'METRICS',1,0)::jsonb
                    ->'dashboard'->>'blocked')::int >= 1
                """, a.manager(), a.project()));

        assertNull(scalar(c, report, a.securityAdmin(), a.project(), "METRICS", 1, 0));
        assertTrue(String.valueOf(scalar(c, report, a.manager(), a.project(), "CSV", 100, 0))
                .contains(task.toString()));
        assertNull(scalar(c, report, a.manager(), UUID.randomUUID(), "METRICS", 1, 0));
        execute(c, "RESET ROLE");
        java.sql.Date due = (java.sql.Date) scalar(c, "SELECT due_date FROM public.tasks WHERE task_id=?", task);
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        assertTrue(String.valueOf(scalar(c, "SELECT public.epms_project_portfolio_calendar(?,?,?,?,?)",
                a.manager(), due, due, 100, 0)).contains(task.toString()));
        execute(c, "RESET ROLE");
        assertTrue(flag(c, "SELECT count(*)=2 FROM public.task_deadline_reminders WHERE task_id=?", task));
        assertTrue(flag(c, "SELECT count(*)=1 FROM public.task_notification_events WHERE task_id=? "
                + "AND event_code='TASK_ASSIGNED'", task));
        assertTrue(flag(c, "SELECT count(*)=1 FROM public.task_notification_events WHERE task_id=? "
                + "AND event_code='TASK_STATUS_CHANGED'", task));
        assertTrue(flag(c, "SELECT count(*)=1 FROM public.task_export_history WHERE project_id=?", a.project()));
        verifyTaskNoticeDelivery(c, a, task);
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
    }

    private static void verifyTaskNoticeDelivery(Connection c, TaskLifecycleActors a, UUID task)
            throws SQLException {
        UUID event = id(c, "SELECT event_id FROM public.task_notification_events WHERE task_id=? "
                + "AND event_code='TASK_ASSIGNED'", task);
        String deliver = "SELECT public.epms_project_notification_attempt('TASK_EVENT',?,NULL,5,30,900)";
        assertTrue(flag(c, deliver, event));
        assertFalse(flag(c, deliver, event));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_notifications WHERE source_kind='TASK_EVENT'
                AND source_id=? AND recipient_user_id=?
                """, event, a.member()));
        assertTrue(flag(c, """
                SELECT count(*)=0 FROM public.project_notifications WHERE source_kind='TASK_EVENT'
                AND source_id=? AND recipient_user_id=?
                """, event, a.securityAdmin()));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        assertTrue(flag(c, """
                SELECT (public.epms_project_notification_unread(?)::jsonb->>'unread')::int > 0
                """, a.member()));
        assertTrue(flag(c, """
                SELECT (public.epms_project_notification_unread(?)::jsonb->>'unread')::int = 0
                """, a.securityAdmin()));
        execute(c, "RESET ROLE");
    }

    private static void verifyTaskTimeAndCollaboration(Connection c, TaskLifecycleActors a, UUID task)
            throws SQLException {
        verifyTaskTimeEntries(c, a, task);
        verifyTaskScopedCollaboration(c, a, task);
    }

    private static void verifyTaskTimeEntries(Connection c, TaskLifecycleActors a, UUID task) throws SQLException {
        String write = "SELECT public.epms_task_time_write(?,?,?,?,?,?,?,?)";
        String readTime = "SELECT public.epms_task_time_read(?,?,?,?,?)";
        execute(c, "RESET ROLE");
        java.time.LocalDate date = ((java.sql.Date) scalar(c, """
                SELECT (clock_timestamp() AT TIME ZONE coalesce((SELECT h.zone_name
                  FROM public.project_calendar_timezone_history h JOIN public.projects d USING(organization_id)
                  WHERE d.project_id=? ORDER BY h.revision DESC LIMIT 1),'UTC'))::date
                """, a.project())).toLocalDate();
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        expectCollaborationState(c, "42501", write, a.securityAdmin(), a.project(), task,
                null, null, date, 60, "Unauthorized");
        UUID entry = id(c, "SELECT (public.epms_task_time_write(?,?,?,?,?,?,?,?)::jsonb->>'time_entry_id')::uuid",
                a.member(), a.project(), task, null, null, date, 60, "Actual work");
        assertNotNull(scalar(c, write, a.member(), a.project(), task, entry, 0L, date, 90, "Correction"));
        expectCollaborationState(c, "40001", write, a.member(), a.project(), task, entry, 0L, date, 90, "Stale");
        expectCollaborationState(c, "22023", write, a.member(), a.project(), task,
                null, null, date.plusDays(2), 60, "Future");
        expectCollaborationState(c, "23514", write, a.member(), a.project(), task,
                null, null, date, 1440, "Excessive");
        assertTrue(String.valueOf(scalar(c, readTime, a.manager(), a.project(), task, 50, 0))
                .contains(entry.toString()));
        expectCollaborationState(c, "42501", readTime, a.securityAdmin(), a.project(), task, 50, 0);
        expectCollaborationState(c, "42501", readTime, a.member(), UUID.randomUUID(), task, 50, 0);
        execute(c, "RESET ROLE");
        assertTrue(flag(c, "SELECT count(*)=2 FROM public.time_entry_history WHERE time_entry_id=?", entry));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
    }

    private static void verifyTaskScopedCollaboration(Connection c, TaskLifecycleActors a, UUID task)
            throws SQLException {
        String write = "SELECT public.epms_project_communication_write_context(?,?,?,?,?,?,?,?,?,?)";
        String readComments = "SELECT public.epms_project_communication_read_context(?,?,?,?,?,?,?)";
        UUID event = id(c, "SELECT (public.epms_project_communication_write_context(?,?,?,?,?,?,?,?,?,?)"
                + "::jsonb->>'eventId')::uuid", a.member(), a.project(), "COMMENT", null, null,
                a.manager().toString(), "Task progress", null, "TASK", task);
        assertTrue(String.valueOf(scalar(c, readComments, a.manager(), a.project(), "COMMENT", 50, 0, "TASK", task))
                .contains(event.toString()));
        expectCollaborationState(c, "42501", write, a.securityAdmin(), a.project(), "COMMENT", null, null,
                a.manager().toString(), "Denied", null, "TASK", task);
        String upload = "SELECT public.epms_task_attachment_upload(?,?,?,?,?,?)";
        byte[] content = "Task evidence".getBytes(java.nio.charset.StandardCharsets.UTF_8);
        UUID attachment = id(c, "SELECT (public.epms_task_attachment_upload(?,?,?,?,?,?)"
                + "::jsonb->>'attachmentId')::uuid",
                a.member(), a.project(), task, "evidence.txt", "text/plain", content);
        String list = "SELECT public.epms_task_attachment_list(?,?,?)";
        assertTrue(String.valueOf(scalar(c, list, a.manager(), a.project(), task)).contains(attachment.toString()));
        assertFalse(String.valueOf(scalar(c, "SELECT public.epms_project_general_attachment_list(?,?,?)",
                a.manager(), a.project(), null)).contains(attachment.toString()));
        expectCollaborationState(c, "42501", list, a.securityAdmin(), a.project(), task);
        expectCollaborationState(c, "42501", upload, a.member(), UUID.randomUUID(), task,
                "evidence.txt", "text/plain", content);
        expectCollaborationState(c, "42501", "SELECT public.epms_project_attachment_download(?,?)",
                a.member(), attachment);
    }

    private static void verifyTaskSelfReview(Connection c, TaskLifecycleActors a, UUID task)
            throws SQLException {
        String assign = "SELECT public.epms_task_assignment(?,?,?,?,?,?,?)";
        assertNotNull(scalar(c, assign, a.lead(), "SELECT", a.project(), task, 0L, null, null));
        assertNotNull(scalar(c, TASK_TRANSITION, a.lead(), a.project(), task, "START", 1L, null, null));
        assertNotNull(scalar(c, TASK_TRANSITION, a.lead(), a.project(), task, "SUBMIT", 2L, null, null));
        assertFalse(dashboardReview(c, a.lead(), task));
        assertNull(scalar(c, TASK_TRANSITION, a.lead(), a.project(), task, "APPROVE", 3L, null, null));
        assertNotNull(scalar(c, TASK_TRANSITION, a.manager(), a.project(), task, "HOLD", 3L, "OTHER", "Pause"));
        expectCollaborationState(c, "23514", assign,
                a.manager(), "REASSIGN", a.project(), task, 4L, a.member(), "Attempt review bypass");
        assertNotNull(scalar(c, TASK_TRANSITION, a.manager(), a.project(), task, "RESUME", 4L, null, null));
        assertNull(scalar(c, TASK_TRANSITION, a.lead(), a.project(), task, "RETURN", 5L, null, "Self review"));
        assertNotNull(scalar(c, TASK_TRANSITION, a.manager(), a.project(), task, "CANCEL", 5L, "OTHER", "Stop"));
    }

    private static void verifyTaskReviewAndResume(Connection c, TaskLifecycleActors a, UUID task)
            throws SQLException {
        assertNotNull(scalar(c, TASK_TRANSITION, a.lead(), a.project(), task, "RETURN", 3L, null, "Correct work"));
        expectCollaborationState(c, "23514", TASK_TRANSITION,
                a.member(), a.project(), task, "SUBMIT", 4L, null, null);
        assertNotNull(scalar(c, TASK_TRANSITION, a.member(), a.project(), task, "RESTART", 4L, null, null));
        expectCollaborationState(c, "22023", TASK_TRANSITION,
                a.manager(), a.project(), task, "HOLD", 5L, "OTHER", null);
        assertNotNull(scalar(c, TASK_TRANSITION, a.manager(), a.project(), task, "HOLD", 5L, "OTHER", "Pause"));
        assertNotNull(scalar(c, TASK_TRANSITION, a.manager(), a.project(), task, "RESUME", 6L, null, null));
        assertNotNull(scalar(c, TASK_TRANSITION, a.member(), a.project(), task, "SUBMIT", 7L, null, null));
        assertNotNull(scalar(c, TASK_TRANSITION, a.lead(), a.project(), task, "APPROVE", 8L, null, null));
        expectCollaborationState(c, "23514", TASK_TRANSITION,
                a.manager(), a.project(), task, "CANCEL", 9L, "OTHER", "Terminal");
    }

    private static void verifyFinalAssuranceScenario(Connection c, UUID project, UUID manager, UUID pad,
            UUID reviewer, UUID participation, UUID securityAdmin, long version) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            execute(c, "RESET ROLE");
            UUID returned = id(c, """
                    SELECT participation_id FROM public.project_team_participations
                    WHERE project_id=? AND team_function_code='RETURN_ASSESSMENT' AND ended_at IS NULL
                    """, project);
            UUID assessor = id(c, """
                    SELECT m.user_id FROM public.project_team_participations p
                    JOIN public.team_memberships m ON m.team_id=p.team_id AND m.left_at IS NULL
                    WHERE p.participation_id=? AND public.epms_project_stage_lead(
                        m.user_id,p.project_id,p.participation_id,'RETURN_ASSESSMENT')
                    LIMIT 1
                    """, returned);
            UUID team = id(c, PARTICIPATION_TEAM,
                    participation);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            verifyOutstandingTaskReviewGuard(c, project, manager, pad, reviewer, participation, version);
            UUID review = beginFinalReview(c, project, manager, pad, reviewer, participation, version);
            verifyReviewLeadershipLoss(c, project, reviewer, securityAdmin, version + 2);
            long resumed = verifyFinalReviewHold(c, project, manager, securityAdmin, team, version + 2);
            long returnedVersion = returnFinalReview(c, project, review, manager, reviewer, resumed);
            verifyReturnedCorrections(c, project, review, manager, pad, assessor, returned, securityAdmin,
                    returnedVersion);
            verifyAssuranceHistoryImmutability(c, project);
            execute(c, "RESET ROLE");
            assertTrue(flag(c, LIFECYCLE_STATE, "IN_PROGRESS", project));
            assertTrue(flag(c, """
                    SELECT count(*)=3 FROM public.project_status_history WHERE project_id=?
                    AND operation_code IN ('FINAL_REVIEW_ENTER','FINAL_REVIEW_RETURN','RETURNED_RESTART')
                    """, project));
            assertTrue(flag(c, """
                    SELECT NOT has_table_privilege('epms_rbac_runtime','public.project_final_review_history',
                        'SELECT,INSERT,UPDATE,DELETE')
                    AND NOT has_table_privilege('epms_rbac_runtime','public.project_returned_history',
                        'SELECT,INSERT,UPDATE,DELETE')
                    AND NOT has_function_privilege('epms_rbac_runtime',
                        'public.epms_project_stage_transition_evidence(uuid,uuid,text,text)','EXECUTE')
                    """));
            long nextVersion = currentVersion(c, project);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            UUID nextReview = beginFinalReview(c, project, manager, pad, reviewer, participation, nextVersion);
            assertNotEquals(review, nextReview);
            assertNotNull(scalar(c, FINAL_REVIEW, reviewer, project, "FINDINGS", nextVersion + 2,
                    nextReview, null, "New assessment", "Corrections complete", "Approve review"));
            assertNotNull(scalar(c, FINAL_REVIEW, reviewer, project, "APPROVE", nextVersion + 3,
                    nextReview, null, "Independent approval", null, null));
            execute(c, "RESET ROLE");
            assertTrue(flag(c, LIFECYCLE_STATE, "IN_REVIEW", project));
            assertTrue(flag(c, "SELECT public.epms_project_final_review_approved(?)", project));
            verifyDeliveryAndCloseout(c, project, manager, pad, reviewer, assessor, securityAdmin, nextVersion + 4);
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "RESET ROLE");
            assertTrue(flag(c, """
                    SELECT NOT EXISTS(SELECT 1 FROM public.project_final_review_history WHERE project_id=?)
                    AND NOT EXISTS(SELECT 1 FROM public.project_returned_history WHERE project_id=?)
                    AND NOT EXISTS(SELECT 1 FROM public.project_delivery_history WHERE project_id=?)
                    AND NOT EXISTS(SELECT 1 FROM public.project_operational_calendar_history WHERE project_id=?)
                    AND NOT EXISTS(SELECT 1 FROM public.project_lifecycle_notification_events WHERE project_id=?
                        AND event_code IN ('FINAL_REVIEW_REQUESTED','FINAL_REVIEW_RECORDED','PROJECT_RETURNED',
                            'RETURNED_CORRECTION_RECORDED','PROJECT_EXECUTION_RESTARTED','PROJECT_DELIVERED',
                            'PROJECT_COMPLETED','DELIVERY_WORKFLOW_RECORDED','PROJECT_CALENDAR_RECORDED'))
                    """, project, project, project, project, project));
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        }
    }

    private static final String DELIVERY_COMMAND = "SELECT public.epms_project_delivery(?,?,?,?,?,?,?,?,?,?,?,?)";
    private static final String CALENDAR_COMMAND = "SELECT public.epms_project_operational_calendar(?,?,?,?,?,?,?,?,?)";

    private record DeliveryActors(UUID project, UUID manager, UUID pad, UUID reviewer, UUID assessor,
                                  UUID lead, UUID verifier, UUID recipient, UUID development, UUID participation,
                                  UUID criterion, long revision) { }

    private static DeliveryActors deliveryActors(Connection c, UUID project, UUID manager, UUID pad,
            UUID reviewer, UUID assessor) throws SQLException {
        UUID participation = id(c, """
                SELECT participation_id FROM public.project_team_participations
                WHERE project_id=? AND team_function_code='DELIVERY' AND ended_at IS NULL
                """, project);
        UUID lead = id(c, """
                SELECT l.user_id FROM public.project_team_participations p
                JOIN public.team_leadership_assignments l ON l.team_id=p.team_id AND l.ended_at IS NULL
                WHERE p.participation_id=? ORDER BY l.user_id LIMIT 1
                """, participation);
        UUID verifier = id(c, """
                SELECT m.user_id FROM public.project_team_participations p
                JOIN public.team_memberships m ON m.team_id=p.team_id AND m.left_at IS NULL
                WHERE p.participation_id=? AND m.user_id<>?
                AND public.epms_project_delivery_member(m.user_id,p.project_id,p.participation_id)
                ORDER BY m.user_id LIMIT 1
                """, participation, lead);
        UUID recipient = id(c, """
                SELECT recipient_user_id FROM public.project_acceptance_recipient_history WHERE project_id=?
                ORDER BY project_version DESC LIMIT 1
                """, project);
        UUID development = id(c, """
                SELECT l.user_id FROM public.project_team_participations p
                JOIN public.team_leadership_assignments l ON l.team_id=p.team_id AND l.ended_at IS NULL
                WHERE p.project_id=? AND p.team_function_code='DEVELOPMENT' AND p.ended_at IS NULL
                AND public.epms_project_stage_lead(l.user_id,p.project_id,p.participation_id,'DEVELOPMENT')
                ORDER BY l.user_id LIMIT 1
                """, project);
        UUID criterion = id(c, "SELECT criterion_id FROM public.project_acceptance_criteria WHERE project_id=?",
                project);
        long revision = ((Number) scalar(c, "SELECT revision FROM public.project_acceptance_criteria WHERE criterion_id=?",
                criterion)).longValue();
        return new DeliveryActors(project, manager, pad, reviewer, assessor, lead, verifier, recipient,
                development, participation, criterion, revision);
    }

    private static void verifyDeliveryAndCloseout(Connection c, UUID project, UUID manager, UUID pad,
            UUID reviewer, UUID assessor, UUID securityAdmin, long version) throws SQLException {
        DeliveryActors a = deliveryActors(c, project, manager, pad, reviewer, assessor);
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        long scheduled = verifyOperationalCalendar(c, a, version);
        assertNull(scalar(c, DELIVERY_COMMAND, manager, project, "ASSIGN", scheduled, a.participation(),
                null, null, null, "Unauthorized assignment", null, null, null));
        assertNotNull(scalar(c, DELIVERY_COMMAND, pad, project, "ASSIGN", scheduled, a.participation(),
                null, null, null, "Assign delivery", null, null, null));
        long assigned = scheduled + 1;
        verifyMissingStageTransitionEvidence(c, pad, project, "DELIVER", assigned);
        verifyDeliveryEligibilityHold(c, a, securityAdmin, "IN_REVIEW", assigned);
        expectDeliveryConflict(c, pad, project, "DELIVER", assigned);
        long accepted = verifyDeliveryEvidence(c, a, assigned);
        assertNotNull(scalar(c, DELIVERY_COMMAND, pad, project, "DELIVER", accepted,
                null, null, null, null, "Record delivery", null, null, null));
        long delivered = accepted + 1;
        execute(c, "RESET ROLE");
        assertTrue(flag(c, LIFECYCLE_STATE, "DELIVERED", project));
        assertTrue(flag(c, "SELECT public.epms_project_closeout_ready(?)", project));
        verifyDeliveryNotifications(c, a);
        verifyCollaborationAndPortfolio(c, a, securityAdmin);
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        verifyMissingStageTransitionEvidence(c, manager, project, "COMPLETE", delivered);
        verifyDeliveryEligibilityHold(c, a, securityAdmin, "DELIVERED", delivered);
        UUID retained = workflowId(c, (String) scalar(c,
                "SELECT public.epms_project_general_attachment_upload(?,?,?,?,?,?)", manager, project, null,
                "closeout.txt", PLAIN_TEXT, "Closeout fixture".getBytes(java.nio.charset.StandardCharsets.UTF_8)),
                "attachmentId");
        execute(c, "RESET ROLE");
        assertTrue(flag(c, FILE_SCAN, retained, scalar(c, FILE_HASH, retained), CLEAN_SCAN, SCAN_FIXTURE));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        verifyDeliveryAar(c, a, delivered);
        assertTrue(flag(c, """
                SELECT public.epms_project_attachment_retention_due(?)=completed_at+interval '8760 hours'
                FROM public.projects WHERE project_id=?
                """, retained, project));
    }

    private static long verifyOperationalCalendar(Connection c, DeliveryActors a, long version) throws SQLException {
        java.time.LocalDate day = java.time.LocalDate.of(2027, 3, 15);
        verifyTimedCalendar(c, a, version, day);
        assertNull(scalar(c, CALENDAR_COMMAND, a.recipient(), a.project(), "SCHEDULE", version,
                null, "TRAINING", "Training", day, "Unauthorized scheduling"));
        UUID item = workflowId(c, (String) scalar(c, CALENDAR_COMMAND, a.manager(), a.project(), "SCHEDULE",
                version, null, "TRAINING", "Training", day, "Training schedule"), "itemId");
        assertNotNull(scalar(c, CALENDAR_COMMAND, a.pad(), a.project(), "SCHEDULE", version + 1,
                item, "TRAINING", "Revised training", day.plusDays(1), "Reschedule"));
        assertNotNull(scalar(c, CALENDAR_COMMAND, a.manager(), a.project(), "CANCEL", version + 2,
                item, null, null, null, "Cancel training appointment"));
        execute(c, "RESET ROLE");
        assertTrue(flag(c, """
                SELECT count(*)=3 AND count(*) FILTER (WHERE operation_code='CANCEL')=1
                FROM public.project_operational_calendar_history WHERE project_id=? AND item_id=?
                """, a.project(), item));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        return version + 3;
    }

    private static void verifyTimedCalendar(Connection c, DeliveryActors a, long version,
            java.time.LocalDate day) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        String calendar = "SELECT public.epms_project_operational_calendar(?,?,?,?,?,?,?,?,?,?,?)";
        String timezone = "SELECT public.epms_project_calendar_timezone(?,?)";
        try {
            execute(c, "RESET ROLE");
            UUID admin = id(c, """
                    SELECT ur.user_id FROM public.security_user_roles ur JOIN public.security_roles r USING(role_id)
                    JOIN public.users u USING(user_id) WHERE r.code='ORG_ADMIN' AND u.is_active
                    AND ur.revoked_at IS NULL ORDER BY ur.user_id LIMIT 1
                    """);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            expectCollaborationState(c, "42501", timezone, a.recipient(), "America/Chicago");
            assertNotNull(scalar(c, timezone, admin, "America/Chicago"));
            java.time.OffsetDateTime at = day.atTime(12, 0).atZone(
                    java.time.ZoneId.of("America/Chicago")).toOffsetDateTime();
            UUID item = workflowId(c, (String) scalar(c, calendar, a.manager(), a.project(), "SCHEDULE", version,
                    null, "TRAINING", "Timed training", day, "Schedule timed event", at, null), "itemId");
            String upload = "SELECT public.epms_project_general_attachment_upload(?,?,?,?,?,?)";
            byte[] payload = "Calendar file".getBytes(java.nio.charset.StandardCharsets.UTF_8);
            UUID attachment = workflowId(c, (String) scalar(c, upload, a.manager(), a.project(), item,
                    "calendar.txt", PLAIN_TEXT, payload), "attachmentId");
            expectCollaborationState(c, "42501", FILE_DOWNLOAD, a.recipient(), attachment);
            execute(c, "RESET ROLE");
            assertTrue(flag(c, """
                    SELECT count(*)=2 AND min(r.minutes_before)=60 AND max(r.minutes_before)=1440
                    FROM public.project_calendar_reminder_sources r JOIN public.project_operational_calendar_history h
                    USING(event_id) WHERE h.item_id=?
                    """, item));
            assertTrue(flag(c, """
                    SELECT bool_and(h.zone_name='America/Chicago' AND r.due_at=h.scheduled_at-
                        make_interval(mins=>r.minutes_before))
                    FROM public.project_calendar_reminder_sources r JOIN public.project_operational_calendar_history h
                    USING(event_id) WHERE h.item_id=?
                    """, item));
            verifyDueCalendarReminder(c, a, item, version);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertNotNull(scalar(c, timezone, admin, "America/New_York"));
            expectCollaborationState(c, "22023", calendar, a.manager(), a.project(), "SCHEDULE", version + 1,
                    item, "TRAINING", "Invalid reminders", day, "Duplicate reminders", at, "60,60");
            assertNotNull(scalar(c, calendar, a.manager(), a.project(), "SCHEDULE", version + 1,
                    item, "TRAINING", "Configured training", day, "Change reminders", at, "30,90"));
            execute(c, "RESET ROLE");
            assertTrue(flag(c, """
                    SELECT count(*)=2 AND min(r.minutes_before)=30 AND max(r.minutes_before)=90
                    FROM public.project_calendar_reminder_sources r JOIN public.project_operational_calendar_history h
                    USING(event_id) WHERE h.item_id=? AND h.project_version=?
                    """, item, version + 2));
            assertTrue(flag(c, """
                    SELECT count(*) FILTER(WHERE zone_name='America/Chicago')=1
                    AND count(*) FILTER(WHERE zone_name='America/New_York')=1
                    FROM public.project_operational_calendar_history WHERE item_id=?
                    """, item));
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertNotNull(scalar(c, calendar, a.manager(), a.project(), "SCHEDULE", version + 2,
                    item, "TRAINING", "No reminders", day, "Disable reminders", at, ""));
            execute(c, "RESET ROLE");
            assertTrue(flag(c, """
                    SELECT count(*)=0 FROM public.project_calendar_reminder_sources r
                    JOIN public.project_operational_calendar_history h USING(event_id)
                    WHERE h.item_id=? AND h.project_version=?
                    """, item, version + 3));
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertNotNull(scalar(c, calendar, a.manager(), a.project(), "SCHEDULE", version + 3,
                    item, "TRAINING", "Untimed training", day, "Remove time", null, null));
            execute(c, "RESET ROLE");
            assertTrue(flag(c, """
                    SELECT scheduled_at IS NULL FROM public.project_operational_calendar_history
                    WHERE item_id=? ORDER BY project_version DESC LIMIT 1
                    """, item));
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertNotNull(scalar(c, calendar, a.manager(), a.project(), "CANCEL", version + 4,
                    item, null, null, null, "Cancel calendar item", null, null));
            execute(c, "RESET ROLE");
            assertTrue(flag(c, """
                    SELECT operation_code='CANCEL' FROM public.project_operational_calendar_history
                    WHERE item_id=? ORDER BY project_version DESC LIMIT 1
                    """, item));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        }
    }

    private static void verifyDueCalendarReminder(Connection c, DeliveryActors a, UUID item, long version)
            throws SQLException {
        // This disposable fixture isolates wall-clock dispatch from the fixed Project schedule dates.
        UUID event = id(c, """
                INSERT INTO public.project_operational_calendar_history(item_id,organization_id,project_id,
                project_version,actor_user_id,operation_code,kind,title,scheduled_on,reason,scheduled_at,
                zone_name,reminder_minutes)
                SELECT uuidv7(),organization_id,project_id,?,actor_user_id,'SCHEDULE',kind,'Due reminder fixture',
                ((clock_timestamp()+interval '10 minutes') AT TIME ZONE zone_name)::date,'Clock fixture',
                clock_timestamp()+interval '10 minutes',zone_name,ARRAY[30]
                FROM public.project_operational_calendar_history WHERE item_id=? ORDER BY project_version DESC LIMIT 1
                RETURNING event_id
                """, version + 100000, item);
        UUID reminder = id(c, """
                INSERT INTO public.project_calendar_reminder_sources(event_id,minutes_before,due_at)
                SELECT event_id,30,scheduled_at-interval '30 minutes'
                FROM public.project_operational_calendar_history WHERE event_id=? RETURNING reminder_id
                """, event);
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        drainProjectNotifications(c);
        drainProjectNotifications(c);
        execute(c, "RESET ROLE");
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_notifications
                WHERE source_kind='CALENDAR_REMINDER' AND source_id=? AND recipient_user_id=?
                """, reminder, a.recipient()));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_notification_attempts
                WHERE source_kind='CALENDAR_REMINDER' AND source_id=? AND outcome='DELIVERED'
                """, reminder));
    }

    private static void verifyDeliveryEligibilityHold(Connection c, DeliveryActors a, UUID securityAdmin,
            String stage, long version) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            execute(c, "RESET ROLE");
            UUID team = id(c, PARTICIPATION_TEAM,
                    a.participation());
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            String transition = TEAM_TRANSITION;
            assertNotNull(scalar(c, transition, securityAdmin, team, "INACTIVE", "Delivery eligibility loss"));
            execute(c, "RESET ROLE");
            execute(c, "SET CONSTRAINTS ALL IMMEDIATE");
            verifyStageHoldEvidence(c, a.project(), stage, version + 1);
            verifyCriticalNotificationEscalation(c, a, version + 1);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            expectLifecycleConflict(c, a.manager(), a.project(), "RESUME", version + 1, null);
            assertNotNull(scalar(c, transition, securityAdmin, team, "ACTIVE", "Restore Delivery Team"));
            verifyRestoredStageResume(c, a.project(), a.manager(), stage, version + 1);
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "RESET ROLE");
        }
        assertEquals(version, currentVersion(c, a.project()));
        assertTrue(flag(c, LIFECYCLE_STATE, stage, a.project()));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
    }

    private static UUID deliveryEvidence(Connection c, DeliveryActors a, UUID actor, String operation,
            long version, boolean criterion, UUID reference, String evidence, String external, String attendance)
            throws SQLException {
        return workflowId(c, (String) scalar(c, DELIVERY_COMMAND, actor, a.project(), operation, version,
                null, criterion ? a.criterion() : null, criterion ? a.revision() : null, reference,
                "Operational evidence", evidence, external, attendance), "eventId");
    }

    private static long verifyDeliveryEvidence(Connection c, DeliveryActors a, long version) throws SQLException {
        UUID training = deliveryEvidence(c, a, a.lead(), "TRAIN", version, false, null,
                "Training completed", null, null);
        assertNull(scalar(c, DELIVERY_COMMAND, a.lead(), a.project(), "TRAIN_ACK", version + 1,
                null, null, null, training, "Unauthorized acknowledgement", null, null, null));
        deliveryEvidence(c, a, a.recipient(), "TRAIN_ACK", version + 1, false, training, null, null, null);
        UUID handover = deliveryEvidence(c, a, a.lead(), "HANDOVER", version + 2, false, null,
                "Handover completed", null, null);
        deliveryEvidence(c, a, a.recipient(), "HANDOVER_ACK", version + 3, false, handover, null, null, null);
        UUID verified = deliveryEvidence(c, a, a.lead(), "VERIFY_CRITERION", version + 4, true, null,
                "Operational criterion verified", null, null);
        deliveryEvidence(c, a, a.recipient(), "REJECT_CRITERION", version + 5, true, verified, null, null, null);
        expectDeliveryConflict(c, a.pad(), a.project(), "DELIVER", version + 6);
        deliveryEvidence(c, a, a.recipient(), "ACCEPT_CRITERION", version + 6, true, verified, null, null, null);
        execute(c, "RESET ROLE");
        assertTrue(flag(c, "SELECT public.epms_project_delivery_ready(?)", a.project()));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        UUID renewed = deliveryEvidence(c, a, a.lead(), "VERIFY_CRITERION", version + 7, true, null,
                "Renewed operational verification", null, null);
        expectDeliveryConflict(c, a.pad(), a.project(), "DELIVER", version + 8);
        UUID external = deliveryEvidence(c, a, a.lead(), "RECORD_EXTERNAL", version + 8, true, renewed,
                "Signed acceptance reference", "External customer", null);
        assertNull(scalar(c, DELIVERY_COMMAND, a.lead(), a.project(), "APPROVE_EXTERNAL", version + 9,
                null, a.criterion(), a.revision(), external, "Unauthorized self-review", null, null, null));
        expectDeliveryConflict(c, a.pad(), a.project(), "DELIVER", version + 9);
        deliveryEvidence(c, a, a.verifier(), "APPROVE_EXTERNAL", version + 9, true, external, null, null, null);
        return version + 10;
    }

    private static void expectDeliveryConflict(Connection c, UUID actor, UUID project, String operation,
            long version) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            SQLException conflict = assertThrows(SQLException.class, () -> scalar(c, DELIVERY_COMMAND,
                    actor, project, operation, version, null, null, null, null, "Missing evidence", null, null, null));
            assertEquals("23514", conflict.getSQLState());
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
        }
    }

    private static void verifyDeliveryAar(Connection c, DeliveryActors a, long version) throws SQLException {
        expectDeliveryConflict(c, a.manager(), a.project(), "COMPLETE", version);
        String attendees = String.join(",", List.of(a.manager(), a.pad(), a.development(), a.reviewer(),
                a.assessor(), a.lead()).stream().distinct().map(UUID::toString).toList());
        UUID aar = deliveryEvidence(c, a, a.manager(), "AAR_RECORD", version, false, null,
                "Lessons and assigned follow-up actions", null, attendees);
        assertNull(scalar(c, DELIVERY_COMMAND, a.manager(), a.project(), "AAR_VERIFY", version + 1,
                null, null, null, aar, "Unauthorized verification", null, null, null));
        expectDeliveryConflict(c, a.manager(), a.project(), "COMPLETE", version + 1);
        deliveryEvidence(c, a, a.pad(), "AAR_VERIFY", version + 1, false, aar, null, null, null);
        assertNotNull(scalar(c, DELIVERY_COMMAND, a.manager(), a.project(), "COMPLETE", version + 2,
                null, null, null, null, "Complete closeout", null, null, null));
        execute(c, "RESET ROLE");
        assertTrue(flag(c, """
                SELECT p.lifecycle_status_code='COMPLETED' AND p.completed_at=h.changed_at AND p.version=?
                FROM public.projects p JOIN public.project_status_history h USING(project_id)
                WHERE p.project_id=? AND h.operation_code='COMPLETE'
                """, version + 3, a.project()));
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_lifecycle_notification_events WHERE project_id=?
                AND event_code IN ('PROJECT_DELIVERED','PROJECT_COMPLETED')
                """, a.project()));
        assertTrue(flag(c, """
                SELECT NOT has_table_privilege('epms_rbac_runtime','public.project_delivery_history','SELECT,INSERT,UPDATE,DELETE')
                AND NOT has_table_privilege('epms_rbac_runtime','public.project_operational_calendar_history','SELECT,INSERT,UPDATE,DELETE')
                """));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        expectLifecycleConflict(c, a.manager(), a.project(), "HOLD", version + 3, "OTHER");
        execute(c, "RESET ROLE");
    }

    @Test
    void notificationDispatchRetriesAndSerializesWithoutChangingBusinessHistory() throws Exception {
        try (Connection c = connect()) {
            UUID org = id(c, "INSERT INTO public.organizations(name) VALUES ('Notification test') "
                    + "RETURNING organization_id");
            UUID admin = user(c, org, "noticeAdmin");
            EmployeeJobFixture.seed(c, admin, "ORG_ADMIN");
            UUID manager = user(c, org, "noticeManager");
            UUID outsider = user(c, org, "noticeOutsider");
            grantNotificationTestRole(c, admin, "ORG_ADMIN");
            grantNotificationTestRole(c, manager, "PROJECT_MANAGER");
            grantNotificationTestRole(c, outsider, "SYSTEM_ADMIN");
            UUID project = archivedNotificationProject(manager, "Retry fixture");
            UUID source = id(c, "SELECT source_id FROM public.project_notification_sources WHERE project_id=? "
                    + "AND source_kind='ARCHIVAL'", project);
            UUID laterAdmin = user(c, org, "noticeLaterAdmin");
            EmployeeJobFixture.seed(c, laterAdmin, "ORG_ADMIN");
            grantNotificationTestRole(c, laterAdmin, "ORG_ADMIN");
            // Force a delivery-side failure on this disposable database. Business history is already committed.
            forceNotificationDeliveryFailure(c);
            JdbcTemplate jdbc = runtimeJdbc();
            assertEquals(1, jdbc.queryForObject(NOTICE_DISPATCH, Integer.class, 100));
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.project_notification_attempts WHERE source_id=?
                    AND outcome='FAILED' AND failure_sqlstate='23514' AND next_retry_at>attempted_at
                    """, source));
            assertTrue(flag(c, "SELECT count(*)=0 FROM public.project_notifications WHERE source_id=?", source));
            assertEquals(0, jdbc.queryForObject(NOTICE_DISPATCH, Integer.class, 100));
            verifyNotificationRetryExhaustion(c, jdbc, admin, source);
            execute(c, "DROP TRIGGER trg_test_notification_failure ON public.project_notifications");
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                    NOTICE_RETRY, Boolean.class,
                    outsider, "ARCHIVAL", source));
            Callable<Boolean> retry = () -> jdbc.queryForObject(NOTICE_RETRY,
                    Boolean.class, admin, "ARCHIVAL", source);
            assertEquals(List.of("OK", "OK"), race(retry, retry));
            assertTrue(flag(c, """
                    SELECT count(*)=6 AND count(*) FILTER (WHERE outcome='DELIVERED')=1
                    FROM public.project_notification_attempts WHERE source_id=?
                    """, source));
            assertTrue(flag(c, "SELECT count(*)=1 FROM public.project_notifications WHERE source_id=?", source));
            UUID notice = id(c, "SELECT notification_id FROM public.project_notifications WHERE source_id=?", source);
            assertTrue(jdbc.queryForObject(NOTICE_INBOX, String.class, admin, 100, 0).contains(notice.toString()));
            assertEquals("[]", jdbc.queryForObject(NOTICE_INBOX, String.class, outsider, 100, 0));
            assertEquals("[]", jdbc.queryForObject(NOTICE_INBOX, String.class, laterAdmin, 100, 0));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(NOTICE_RECEIPT, Boolean.class,
                    outsider, notice, "ACKNOWLEDGE"));
            assertTrue(Boolean.TRUE.equals(jdbc.queryForObject(NOTICE_RECEIPT, Boolean.class,
                    admin, notice, "ACKNOWLEDGE")));
            assertTrue(Boolean.TRUE.equals(jdbc.queryForObject(NOTICE_RECEIPT, Boolean.class,
                    admin, notice, "ACKNOWLEDGE")));
            assertTrue(flag(c, "SELECT count(*)=2 FROM public.project_notification_receipts "
                    + "WHERE notification_id=?", notice));
            assertTrue(flag(c, "SELECT is_archived FROM public.projects WHERE project_id=?", project));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                    "SELECT count(*) FROM public.project_notification_sources", Long.class));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                    "SELECT count(*) FROM public.project_notifications", Long.class));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject(
                    "SELECT public.epms_project_notification_attempt(?,?,?,?,?,?)", Boolean.class,
                    "ARCHIVAL", source, admin, 5, 30, 900));
            assertEquals(0, jdbc.queryForObject(NOTICE_DISPATCH, Integer.class, 100));
            verifyNotificationRevocation(c, jdbc, outsider, admin, notice);
        }
    }

    private static void forceNotificationDeliveryFailure(Connection c) throws SQLException {
        execute(c, """
                CREATE FUNCTION public.epms_test_notification_failure() RETURNS trigger LANGUAGE plpgsql AS $$
                BEGIN RAISE EXCEPTION 'Fixture delivery failure' USING ERRCODE='23514'; END $$
                """);
        execute(c, """
                CREATE TRIGGER trg_test_notification_failure BEFORE INSERT ON public.project_notifications
                FOR EACH ROW EXECUTE FUNCTION public.epms_test_notification_failure()
                """);
    }

    @Test
    void automaticNotificationDispatchHonorsRetryDueTimeAndBackoff() throws Exception {
        try (Connection c = connect()) {
            UUID org = id(c, "INSERT INTO public.organizations(name) VALUES ('Timed notification retry') "
                    + "RETURNING organization_id");
            UUID admin = user(c, org, "timedNoticeAdmin");
            EmployeeJobFixture.seed(c, admin, "ORG_ADMIN");
            UUID manager = user(c, org, "timedNoticeManager");
            grantNotificationTestRole(c, admin, "ORG_ADMIN");
            grantNotificationTestRole(c, manager, "PROJECT_MANAGER");
            UUID due = retrySource(c, manager, "Due retry fixture");
            UUID future = retrySource(c, manager, "Future retry fixture");
            // Historical attempts are fixtures only; dispatch and new attempt calculation are real.
            insertRetryFixture(c, org, due, true);
            insertRetryFixture(c, org, future, false);
            forceNotificationDeliveryFailure(c);
            JdbcTemplate jdbc = runtimeJdbc();
            assertEquals(1, jdbc.queryForObject(NOTICE_DISPATCH, Integer.class, 100));
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.project_notification_attempts WHERE source_id=?
                    AND attempt_no=2 AND actor_user_id IS NULL AND outcome='FAILED' AND failure_sqlstate='23514'
                    AND abs(extract(epoch FROM next_retry_at-attempted_at)-60)<1
                    """, due));
            assertTrue(flag(c, NOTICE_ATTEMPT_COUNT, future));
            assertEquals(0, jdbc.queryForObject(NOTICE_DISPATCH, Integer.class, 100));
            assertTrue(flag(c, "SELECT count(*)=0 FROM public.project_notifications"));
        }
    }

    private static UUID retrySource(Connection c, UUID manager, String name) throws SQLException {
        UUID project = archivedNotificationProject(manager, name);
        return id(c, "SELECT source_id FROM public.project_notification_sources WHERE project_id=? "
                + "AND source_kind='ARCHIVAL'", project);
    }

    private static void insertRetryFixture(Connection c, UUID org, UUID source, boolean due) throws SQLException {
        execute(c, """
                INSERT INTO public.project_notification_attempts(source_kind,source_id,organization_id,attempt_no,
                    outcome,failure_sqlstate,attempted_at,next_retry_at,automatic_limit)
                VALUES('ARCHIVAL',?,?,1,'FAILED','23514',
                    clock_timestamp()-CASE WHEN ? THEN interval '31 seconds' ELSE interval '0 seconds' END,
                    clock_timestamp()+CASE WHEN ? THEN interval '-1 second' ELSE interval '30 seconds' END,5)
                """, source, org, due, due);
    }

    private static void verifyNotificationRetryExhaustion(Connection c, JdbcTemplate jdbc, UUID admin,
            UUID source) throws SQLException {
        for (int attempt = 2; attempt <= 5; attempt++) {
            assertFalse(Boolean.TRUE.equals(jdbc.queryForObject(
                    NOTICE_RETRY, Boolean.class,
                    admin, "ARCHIVAL", source)));
        }
        assertTrue(flag(c, """
                SELECT count(*)=4 AND bool_and(abs(extract(epoch FROM next_retry_at-attempted_at)
                    -30*power(2,attempt_no-1))<1)
                FROM public.project_notification_attempts WHERE source_id=? AND attempt_no BETWEEN 1 AND 4
                """, source));
        assertTrue(flag(c, """
                SELECT count(*)=5 AND count(*) FILTER (WHERE outcome='FAILED')=5
                AND count(*) FILTER (WHERE attempt_no=5 AND next_retry_at IS NULL)=1
                AND count(*) FILTER (WHERE actor_user_id=?)=4
                FROM public.project_notification_attempts WHERE source_id=?
                """, admin, source));
        assertEquals(0, jdbc.queryForObject(NOTICE_DISPATCH, Integer.class, 100));
        assertTrue(flag(c, "SELECT count(*)=5 FROM public.project_notification_attempts WHERE source_id=?", source));
    }

    private static void verifyNotificationRevocation(Connection c, JdbcTemplate jdbc, UUID securityAdmin,
            UUID admin, UUID notice) throws SQLException {
        revokeManagementRole(c, securityAdmin, admin, "ORG_ADMIN");
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(NOTICE_INBOX, String.class,
                admin, 100, 0));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(NOTICE_RECEIPT, Boolean.class,
                admin, notice, "ACKNOWLEDGE"));
        assertNotNull(jdbc.queryForObject("SELECT public.epms_rbac_assign_role(?,?,?,?)", UUID.class,
                securityAdmin, admin, "ORG_ADMIN", "Notification authority restoration"));
        assertEquals("[]", jdbc.queryForObject(NOTICE_INBOX, String.class, admin, 100, 0));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(NOTICE_RECEIPT, Boolean.class,
                admin, notice, "ACKNOWLEDGE"));
        assertTrue(flag(c, "SELECT count(*)=2 FROM public.project_notification_receipts WHERE notification_id=?",
                notice));
    }

    private static void grantNotificationTestRole(Connection c, UUID user, String role) throws SQLException {
        if ("PROJECT_MANAGER".equals(role)) {
            EmployeeJobFixture.seed(c, user, "PROJECT_MANAGER");
        }
        execute(c, "INSERT INTO public.security_user_roles(user_id,role_id) "
                + "SELECT ?,role_id FROM public.security_roles WHERE code=?", user, role);
    }

    private static UUID archivedNotificationProject(UUID manager, String name) {
        JdbcTemplate jdbc = runtimeJdbc();
        String command = "SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)";
        UUID project = jdbc.queryForObject(command, UUID.class, manager, "CREATE", null, null,
                name, null, null, null, null);
        assertNotNull(project);
        assertEquals(project, jdbc.queryForObject(command, UUID.class, manager, "ARCHIVE", project, 0L,
                null, null, null, null, "Archive fixture"));
        return project;
    }

    @Test
    void scheduledProjectNotificationDispatchRunsWithRestrictedConnection() throws Exception {
        try (Connection c = connect()) {
            UUID org = id(c, "INSERT INTO public.organizations(name) VALUES ('Notification scheduler') "
                    + "RETURNING organization_id");
            UUID admin = user(c, org, "schedulerAdmin");
            EmployeeJobFixture.seed(c, admin, "ORG_ADMIN");
            UUID manager = user(c, org, "schedulerManager");
            grantNotificationTestRole(c, admin, "ORG_ADMIN");
            grantNotificationTestRole(c, manager, "PROJECT_MANAGER");
            UUID project = archivedNotificationProject(manager, "Scheduled archive");
            try (var disabled = notificationContext(false)) {
                assertTrue(disabled.getBeansOfType(ProjectNotificationAutomation.class).isEmpty());
                assertTrue(flag(c, "SELECT count(*)=0 FROM public.project_notifications"));
            }
            try (var enabled = notificationContext(true)) {
                assertEquals(1, enabled.getBeansOfType(ProjectNotificationAutomation.class).size());
                long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10);
                boolean delivered = false;
                while (System.nanoTime() < deadline && !delivered) {
                    delivered = flag(c, """
                            SELECT EXISTS(SELECT 1 FROM public.project_notifications n
                            JOIN public.project_notification_sources s USING(source_kind,source_id)
                            WHERE s.project_id=? AND s.event_code='PROJECT_ARCHIVED' AND n.recipient_user_id=?)
                            """, project, admin);
                    if (!delivered) {
                        Thread.sleep(50);
                    }
                }
                assertTrue(delivered);
            }
        }
    }

    private static AnnotationConfigApplicationContext notificationContext(boolean enabled) {
        var context = new AnnotationConfigApplicationContext();
        try {
            context.getEnvironment().getPropertySources().addFirst(new MapPropertySource("notification-test",
                    java.util.Map.of("epms.rbac.enabled", "true",
                            "epms.project.notifications.automatic.enabled", Boolean.toString(enabled),
                            "epms.project.notifications.automatic.initial-delay-ms", "10",
                            "epms.project.notifications.automatic.fixed-delay-ms", "100")));
            context.registerBean("rbacJdbcTemplate", JdbcOperations.class,
                    ProjectCommandIntegrationTest::runtimeJdbc);
            context.register(ProjectNotificationAutomation.class);
            context.refresh();
            return context;
        } catch (RuntimeException exception) {
            context.close();
            throw exception;
        }
    }

    private static final String ROUTINE_PREFERENCE_FIXTURE = "Routine preference fixture";
    private static final String NOTICE_PREFERENCES = "SELECT public.epms_project_notification_preferences(?,?,?)";
    private static final String COMM_WRITE = "SELECT public.epms_project_communication_write(?,?,?,?,?,?,?,?)";
    private static final String COMM_READ = "SELECT public.epms_project_communication_read(?,?,?,?,?)";
    private static final String PLAIN_TEXT = "text/plain";
    private static final String SCAN_FIXTURE = "Disposable scanner fixture";
    private static final String CLEAN_SCAN = "CLEAN";
    private static final String INFECTED_SCAN = "INFECTED";
    private static final String QUARANTINED_SCAN = "QUARANTINED";
    private static final String NOTICE_BY_SOURCE_PREFIX = "SELECT notification_id FROM public.project_notifications WHERE source_id=? ";
    private static final String PARTICIPATION_TEAM = "SELECT team_id FROM public.project_team_participations WHERE participation_id=?";
    private static final String DISABLE_ACCOUNT = "SELECT public.epms_team_command_disable_account(?,?,?,?)";
    private static final String TEAM_TRANSITION = "SELECT public.epms_team_command_transition(?,?,?,?)";
    private static final String ORG_MESSAGE_SEND =
            "SELECT public.epms_organization_message_send(?,?,?,?,?,?)";
    private static final String ORG_MESSAGE_PAGE_ALL =
            "SELECT public.epms_organization_message_page(?,?,100,0)";
    private static final String ORG_MESSAGE_PAGE =
            "SELECT public.epms_organization_message_page(?,?,20,0)";
    private static final String ORG_REPLY_RECIPIENTS =
            "SELECT public.epms_organization_message_reply_recipients(?,?,'',100,0)";
    private static final String ORG_MESSAGE_STATE =
            "SELECT public.epms_message_personal_state(?,?,?)";
    private static final String COMM_AUDIENCE_COUNT = "SELECT count(*)=2 FROM public.project_communication_audience WHERE event_id=?";
    private static final String FILE_ACCESS_COUNT = "SELECT count(*)=1 FROM public.project_attachment_access_history WHERE attachment_id=?";
    private static final String NOTICE_ATTEMPT_COUNT = "SELECT count(*)=1 FROM public.project_notification_attempts WHERE source_id=?";
    private static final String TEAM_ELIGIBILITY_FIXTURE = "Team eligibility fixture";
    private static final String PRIVATE_DISCUSSION_FIXTURE = "Private discussion";
    private static final String FILE_UPLOAD = "SELECT public.epms_project_attachment_upload(?,?,?,?,?)";
    private static final String FILE_LIST = "SELECT public.epms_project_attachment_list(?,?)";
    private static final String FILE_SCAN = "SELECT public.epms_project_attachment_record_scan(?,?,?,?)";
    private static final String FILE_HASH = "SELECT content_sha256 FROM public.project_attachments WHERE attachment_id=?";
    private static final String ASSURANCE_REPORT = "SELECT public.epms_project_assurance_report(?,?)";
    private static final String FILE_DOWNLOAD = "SELECT public.epms_project_attachment_download(?,?)";
    private static final String PORTFOLIO = "SELECT public.epms_project_portfolio(?,?,?,?,?,?,?,?,?,?)";

    private static void verifyCollaborationAndPortfolio(Connection c, DeliveryActors a, UUID outsider)
            throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            UUID event = workflowId(c, (String) scalar(c, COMM_WRITE, a.manager(), a.project(), "COMMENT",
                    null, null, a.recipient().toString(), PRIVATE_DISCUSSION_FIXTURE, null), "eventId");
            assertTrue(((String) scalar(c, COMM_READ, a.recipient(), a.project(), "COMMENT", 100, 0))
                    .contains(PRIVATE_DISCUSSION_FIXTURE));
            assertEquals("[]", scalar(c, COMM_READ, a.pad(), a.project(), "COMMENT", 100, 0));
            assertEquals("[]", scalar(c, COMM_READ, a.recipient(), a.project(), "MESSAGE", 100, 0));
            expectCollaborationState(c, "42501", COMM_READ, outsider, a.project(), "COMMENT", 100, 0);
            UUID corrected = workflowId(c, (String) scalar(c, COMM_WRITE, a.manager(), a.project(), "COMMENT",
                    event, null, "", "Corrected discussion", "Clarification"), "eventId");
            expectCollaborationState(c, "40001", COMM_WRITE, a.manager(), a.project(), "COMMENT",
                    event, null, "", "Stale revision", "Clarification");
            expectCollaborationState(c, "42501", COMM_WRITE, a.recipient(), a.project(), "COMMENT",
                    corrected, null, "", "Unauthorized revision", "Clarification");
            expectCollaborationState(c, "22023", COMM_WRITE, a.recipient(), a.project(), "COMMENT",
                    null, corrected, "", "Recipient response", null);
            verifyContextComments(c, a, outsider);
            verifyOrganizationMessages(c, a, outsider);
            assertTrue(((String) scalar(c, COMM_READ, a.manager(), a.project(), "COMMENT", 100, 0))
                    .contains(PRIVATE_DISCUSSION_FIXTURE));
            verifyPrivateAttachment(c, a, event);
            verifyAttachmentBounds(c, a, event);
            verifyScopedPortfolio(c, a, outsider);
            verifyNativeExportScope(c, a, outsider);
            verifyGeneralAttachmentRetention(c, a, outsider);
            for (int index = 0; index < 20; index++) {
                if (((Number) scalar(c, NOTICE_DISPATCH, 100)).intValue() == 0) {
                    break;
                }
            }
            execute(c, "RESET ROLE");
            assertTrue(flag(c, """
                    SELECT count(*)=1 AND bool_and(recipient_user_id=?) FROM public.project_notifications
                    WHERE source_kind='COMMUNICATION' AND source_id=?
                    """, a.recipient(), event));
            assertTrue(flag(c, COMM_AUDIENCE_COUNT,
                    corrected));
            assertTrue(flag(c, "SELECT previous_id=? FROM public.project_communications WHERE event_id=?",
                    event, corrected));
            assertTrue(flag(c, "SELECT count(*)=0 FROM public.project_communications WHERE reply_to_id=?",
                    corrected));
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.project_notifications n JOIN public.project_communications e
                    ON e.event_id=n.source_id WHERE e.project_id IS NULL AND e.body='Independent message'
                    AND n.recipient_user_id=? AND n.source_kind='COMMUNICATION'
                    """, a.recipient()));
            verifyRoutineNotificationPreferences(c, a, event);
            verifyCollaborationPrivileges(c);
            verifyCrossModuleRecipientRevocation(c, a, outsider, event);
            verifyCrossModuleTeamLoss(c, a, outsider);
            verifyDepartmentDoesNotGrantProjectAccess(c, a, event);
            expectCollaborationState(c, "P0001", "UPDATE public.project_communications SET body='changed' WHERE FALSE");
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "RESET ROLE");
        }
        assertTrue(flag(c, "SELECT count(*)=0 FROM public.project_communications WHERE project_id=?", a.project()));
    }

    private static void verifyContextComments(Connection c, DeliveryActors a, UUID outsider) throws SQLException {
        String write = "SELECT public.epms_project_communication_write_context(?,?,?,?,?,?,?,?,?,?)";
        String read = "SELECT public.epms_project_communication_read_context(?,?,?,?,?,?,?)";
        execute(c, "RESET ROLE");
        UUID target = id(c, "SELECT event_id FROM public.project_delivery_history WHERE project_id=? "
                + "AND operation_code NOT IN ('AAR_RECORD','AAR_VERIFY') ORDER BY project_version DESC LIMIT 1",
                a.project());
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        UUID event = workflowId(c, (String) scalar(c, write, a.manager(), a.project(), "COMMENT",
                null, null, a.recipient().toString(), "Delivery context", null, "DELIVERY", target), "eventId");
        assertTrue(((String) scalar(c, read, a.recipient(), a.project(), "COMMENT", 100, 0, "DELIVERY", target))
                .contains(event.toString()));
        assertFalse(((String) scalar(c, COMM_READ, a.manager(), a.project(), "COMMENT", 100, 0))
                .contains(event.toString()));
        expectCollaborationState(c, "42501", read, outsider, a.project(), "COMMENT", 100, 0, "DELIVERY", target);
        expectCollaborationState(c, "42501", write, a.manager(), a.project(), "COMMENT",
                null, null, a.recipient().toString(), "Invalid target", null, "DELIVERY", UUID.randomUUID());
        expectCollaborationState(c, "22023", write, a.recipient(), a.project(), "COMMENT",
                null, event, "", "Thread rejected", null, "DELIVERY", target);
    }

    private static void verifyOrganizationMessages(Connection c, DeliveryActors a, UUID outsider) throws SQLException {
        String send = ORG_MESSAGE_SEND;
        String read = "SELECT public.epms_organization_message_read(?,?,?,?)";
        String state = ORG_MESSAGE_STATE;
        UUID event = workflowId(c, (String) scalar(c, send, a.manager(), a.recipient().toString(), null,
                false, null, "Independent message"), "eventId");
        assertTrue(((String) scalar(c, read, a.recipient(), false, 100, 0)).contains(event.toString()));
        assertEquals("[]", scalar(c, read, outsider, false, 100, 0));
        expectCollaborationState(c, "42501", state, outsider, event, "READ");
        assertTrue(flag(c, "SELECT (?::jsonb->>'read')::boolean", scalar(c, state, a.recipient(), event, "READ")));
        assertTrue(flag(c, "SELECT NOT (?::jsonb->>'read')::boolean", scalar(c, state, a.recipient(), event, "UNREAD")));
        assertNotNull(scalar(c, state, a.recipient(), event, "ARCHIVE"));
        assertEquals("[]", scalar(c, read, a.recipient(), false, 100, 0));
        assertTrue(((String) scalar(c, read, a.recipient(), true, 100, 0)).contains(event.toString()));
        assertTrue(((String) scalar(c, read, a.manager(), false, 100, 0)).contains(event.toString()));
        assertNotNull(scalar(c, state, a.recipient(), event, "RESTORE"));
        assertNotNull(scalar(c, send, a.recipient(), "", null, false, event, "Direct reply"));
        expectCollaborationState(c, "42501", send, outsider, "", null, false, event, "Unauthorized reply");
        expectCollaborationState(c, "42501", send, a.manager(), "", null, true, null, "Unauthorized broadcast");
        assertNotNull(scalar(c, send, a.manager(), a.recipient() + "," + a.pad(), null, false, null,
                "Explicit group"));
        assertTrue(((String) scalar(c, read, a.pad(), false, 100, 0)).contains("Explicit group"));
        execute(c, "RESET ROLE");
        UUID team = id(c, PARTICIPATION_TEAM, a.participation());
        UUID admin = id(c, """
                SELECT ur.user_id FROM public.security_user_roles ur JOIN public.security_roles r USING(role_id)
                JOIN public.users u USING(user_id) WHERE r.code='ORG_ADMIN' AND u.is_active
                AND ur.revoked_at IS NULL ORDER BY ur.user_id LIMIT 1
                """);
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        UUID teamEvent = workflowId(c, (String) scalar(c, send, a.lead(), "", team, false, null,
                "Team fixture"), "eventId");
        verifyTeamReplyAudience(c, a, outsider, teamEvent);
        assertTrue(((String) scalar(c, read, a.verifier(), false, 100, 0)).contains("Team fixture"));
        assertFalse(((String) scalar(c, read, outsider, false, 100, 0)).contains("Team fixture"));
        UUID broadcast = workflowId(c, (String) scalar(c, send, admin, "", null, true, null,
                "Organization announcement"), "eventId");
        assertTrue(((String) scalar(c, read, a.recipient(), false, 100, 0)).contains(broadcast.toString()));
        expectCollaborationState(c, "42501", send, a.recipient(), "", null, false, broadcast, "Broadcast reply");
        verifyEditedReplyAudiences(c, a, outsider);
    }

    private static void verifyEditedReplyAudiences(Connection c, DeliveryActors a, UUID outsider)
            throws SQLException {
        String send = ORG_MESSAGE_SEND;
        String page = ORG_MESSAGE_PAGE_ALL;
        String candidates = ORG_REPLY_RECIPIENTS;
        String state = ORG_MESSAGE_STATE;
        UUID original = workflowId(c, (String) scalar(c, send, a.manager(), a.recipient() + "," + a.pad(),
                null, false, null, "Private group original"), "eventId");
        String inbox = (String) scalar(c, page, a.recipient(), "INBOX");
        assertTrue(flag(c, """
                SELECT EXISTS(SELECT 1 FROM jsonb_array_elements(?::jsonb) m
                  WHERE m->>'eventId'=? AND jsonb_array_length(m->'replyRecipients')=2)
                """, inbox, original.toString()));
        expectCollaborationState(c, "42501", candidates, outsider, original);
        expectCollaborationState(c, "42501", send, outsider, a.manager().toString(), null, false, original, "Denied");
        String allowed = (String) scalar(c, candidates, a.recipient(), original);
        assertTrue(allowed.contains(a.verifier().toString()));
        assertFalse(allowed.contains(a.recipient().toString()));
        UUID direct = workflowId(c, (String) scalar(c, send, a.recipient(), a.manager().toString(),
                null, false, original, "Sender only reply"), "eventId");
        assertTrue(((String) scalar(c, page, a.manager(), "INBOX")).contains(direct.toString()));
        assertFalse(((String) scalar(c, page, a.pad(), "INBOX")).contains(direct.toString()));
        UUID all = workflowId(c, (String) scalar(c, send, a.recipient(), a.manager() + "," + a.pad(),
                null, false, original, "All participants reply"), "eventId");
        assertTrue(((String) scalar(c, page, a.pad(), "INBOX")).contains(all.toString()));
        UUID edited = workflowId(c, (String) scalar(c, send, a.recipient(), a.manager() + "," + a.verifier(),
                null, false, original, "Edited reply only"), "eventId");
        String addedInbox = (String) scalar(c, page, a.verifier(), "INBOX");
        assertTrue(addedInbox.contains(edited.toString()));
        assertFalse(addedInbox.contains(original.toString()));
        assertFalse(addedInbox.contains("Private group original"));
        assertFalse(((String) scalar(c, page, a.pad(), "INBOX")).contains(edited.toString()));
        assertTrue(((String) scalar(c, page, a.pad(), "INBOX")).contains(original.toString()));
        expectCollaborationState(c, "42501", state, a.verifier(), original, "READ");
        expectCollaborationState(c, "42501", send, a.verifier(), a.manager().toString(),
                null, false, original, "Inaccessible parent");
        expectCollaborationState(c, "22023", send, a.recipient(), a.manager() + "," + a.manager(),
                null, false, original, "Duplicate");
        expectCollaborationState(c, "22023", send, a.recipient(), a.recipient().toString(),
                null, false, original, "Self");
        assertFalse(flag(c, "SELECT has_function_privilege(current_user,"
                + "'public.epms_organization_message_reply_allowed(uuid,uuid,uuid)','EXECUTE')"));
    }

    private static void verifyTeamReplyAudience(Connection c, DeliveryActors a, UUID outsider, UUID event)
            throws SQLException {
        String send = ORG_MESSAGE_SEND;
        String candidates = ORG_REPLY_RECIPIENTS;
        String allowed = (String) scalar(c, candidates, a.verifier(), event);
        assertTrue(allowed.contains(a.lead().toString()));
        assertFalse(allowed.contains(outsider.toString()));
        expectCollaborationState(c, "42501", send, a.verifier(), outsider.toString(), null, false, event,
                "Outside team");
        UUID response = workflowId(c, (String) scalar(c, send, a.verifier(), a.lead().toString(),
                null, false, event, "Team sender reply"), "eventId");
        assertTrue(((String) scalar(c, ORG_MESSAGE_PAGE_ALL,
                a.lead(), "INBOX")).contains(response.toString()));
    }

    private static void verifyPrivateAttachment(Connection c, DeliveryActors a, UUID event) throws SQLException {
        byte[] bytes = "Private attachment".getBytes(java.nio.charset.StandardCharsets.UTF_8);
        UUID attachment = workflowId(c, (String) scalar(c, FILE_UPLOAD, a.manager(), event,
                "evidence.txt", PLAIN_TEXT, bytes), "attachmentId");
        expectCollaborationState(c, "22023", FILE_UPLOAD, a.manager(), event, "../evidence.txt", PLAIN_TEXT, bytes);
        expectCollaborationState(c, "22023", FILE_UPLOAD, a.manager(), event, "evidence.pdf", "application/pdf", bytes);
        expectCollaborationState(c, "42501", FILE_DOWNLOAD, a.recipient(), attachment);
        expectCollaborationState(c, "42501", FILE_SCAN,
                attachment, "0".repeat(64), CLEAN_SCAN, "Unauthorized scan");
        assertTrue(((String) scalar(c, FILE_LIST, a.recipient(), event))
                .contains(QUARANTINED_SCAN));
        execute(c, "RESET ROLE");
        String hash = (String) scalar(c, FILE_HASH,
                attachment);
        expectCollaborationState(c, "22023", FILE_SCAN, attachment, "0".repeat(64), CLEAN_SCAN, SCAN_FIXTURE);
        assertTrue(flag(c, FILE_SCAN,
                attachment, hash, CLEAN_SCAN, SCAN_FIXTURE));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        assertTrue(java.util.Arrays.equals(bytes, (byte[]) scalar(c, FILE_DOWNLOAD, a.recipient(), attachment)));
        expectCollaborationState(c, "42501", FILE_DOWNLOAD, a.pad(), attachment);
        expectCollaborationState(c, "42501",
                "SELECT content FROM public.project_attachment_quarantine WHERE attachment_id=?",
                attachment);
        execute(c, "RESET ROLE");
        assertTrue(flag(c, FILE_ACCESS_COUNT,
                attachment));
        assertTrue(flag(c, FILE_SCAN,
                attachment, hash, INFECTED_SCAN, SCAN_FIXTURE));
        assertTrue(flag(c, FILE_SCAN, attachment, hash, CLEAN_SCAN, SCAN_FIXTURE));
        assertTrue(flag(c, "SELECT count(*)=3 FROM public.project_attachment_scan_history WHERE attachment_id=?",
                attachment));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        String listing = (String) scalar(c, FILE_LIST, a.recipient(), event);
        assertTrue(flag(c, "SELECT ?::jsonb->0->>'status'='INFECTED'", listing));
        expectCollaborationState(c, "42501", FILE_DOWNLOAD, a.recipient(), attachment);
    }

    private static void verifyAttachmentBounds(Connection c, DeliveryActors a, UUID event) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            String filename = "bounded.txt";
            expectCollaborationState(c, "22023", FILE_UPLOAD, a.manager(), event, filename, PLAIN_TEXT,
                    new byte[0]);
            expectCollaborationState(c, "22023", FILE_UPLOAD, a.manager(), event, filename, PLAIN_TEXT,
                    new byte[1_048_577]);
            byte[] content = "Bounded attachment fixture".getBytes(java.nio.charset.StandardCharsets.UTF_8);
            expectCollaborationState(c, "42501", FILE_UPLOAD, a.recipient(), event, filename, PLAIN_TEXT, content);
            for (int index = 1; index < 10; index++) {
                assertNotNull(scalar(c, FILE_UPLOAD, a.manager(), event, filename, PLAIN_TEXT, content));
            }
            expectCollaborationState(c, "22023", FILE_UPLOAD, a.manager(), event, filename, PLAIN_TEXT, content);
            execute(c, "RESET ROLE");
            assertTrue(flag(c, "SELECT count(*)=10 FROM public.project_attachments WHERE event_id=?", event));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        }
    }

    private static void verifyScopedPortfolio(Connection c, DeliveryActors a, UUID outsider) throws SQLException {
        String portfolio = (String) scalar(c, PORTFOLIO, a.manager(), "SEARCH", null, "DELIVERED",
                null, null, null, "NAME", 100, 0);
        assertTrue(portfolio.contains(a.project().toString()));
        assertEquals("[]", scalar(c, PORTFOLIO, outsider, "SEARCH", null, null, null, null, null, "NAME", 100, 0));
        assertFalse(((String) scalar(c, PORTFOLIO, a.manager(), "SEARCH", null, "PLANNED",
                null, null, null, "NAME", 100, 0)).contains(a.project().toString()));
        assertFalse(((String) scalar(c, PORTFOLIO, a.manager(), "SEARCH", null, "DELIVERED",
                null, null, null, "NAME", 100, 100)).contains(a.project().toString()));
        String report = (String) scalar(c, ASSURANCE_REPORT,
                a.manager(), a.project());
        assertTrue(flag(c, "SELECT (?::jsonb->>'deliveryEvents')::integer=1", report));
        assertTrue(flag(c, """
                SELECT (r->'deliveryHistory'->>'trainingRecords')::integer=1
                AND (r->'deliveryHistory'->>'trainingAcknowledgments')::integer=1
                AND (r->'deliveryHistory'->>'handoverRecords')::integer=1
                AND (r->'deliveryHistory'->>'handoverAcknowledgments')::integer=1
                AND (r->'deliveryHistory'->>'criterionAcceptanceRecords')::integer=1
                AND (r->'deliveryHistory'->>'criterionRejectionRecords')::integer=1
                AND (r->'deliveryHistory'->>'externalAcceptanceApprovals')::integer=1
                FROM (SELECT ?::jsonb AS r) v
                """, report));
        verifyDashboardPortfolioScope(c, a, outsider);
        verifyViewerAssignmentScope(c, a, outsider);
        verifyStakeholderAssignmentScope(c, a, outsider);
        verifyPortfolioFilters(c, a, outsider);
        verifyPortfolioPageBounds(c, a);
        expectCollaborationState(c, "42501", ASSURANCE_REPORT, outsider, a.project());
        String csv = (String) scalar(c, PORTFOLIO, a.manager(), "CSV", null, "DELIVERED",
                null, null, null, "NAME", 100, 0);
        assertTrue(csv.contains(a.project().toString()));
        assertFalse(csv.contains(PRIVATE_DISCUSSION_FIXTURE));
        assertFalse(((String) scalar(c, PORTFOLIO, outsider, "CSV", null, null, null, null, null, "NAME", 100, 0))
                .contains(a.project().toString()));
        expectCollaborationState(c, "22023", PORTFOLIO, a.manager(), "SEARCH", null, null,
                null, null, null, "INVALID", 100, 0);
        execute(c, "RESET ROLE");
        assertEquals("\"'=1+1\"", scalar(c, "SELECT public.epms_project_csv_cell(?)", "=1+1"));
        assertTrue(flag(c, "SELECT count(*)=1 FROM public.project_export_history "
                + "WHERE actor_user_id=? AND row_count>=1",
                a.manager()));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
    }

    private static void verifyViewerAssignmentScope(Connection c, DeliveryActors a, UUID outsider)
            throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        String assign = "SELECT public.epms_project_viewer_assign(?,?,?,?,?)";
        String overview = "SELECT public.epms_project_workspace_overview(?,?)";
        String dashboard = "SELECT public.epms_project_dashboard(?,50,0)";
        try {
            execute(c, "RESET ROLE");
            UUID org = id(c, "SELECT organization_id FROM public.projects WHERE project_id=?", a.project());
            UUID viewer = user(c, org, "scopeViewer");
            EmployeeJobFixture.seed(c, viewer, "VIEWER");
            execute(c, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='VIEWER'", viewer);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertTrue(flag(c, "SELECT NOT has_table_privilege(current_user,"
                    + "'public.project_viewer_scope_events','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')"));
            assertTrue(flag(c, "SELECT NOT has_function_privilege(current_user,"
                    + "'public.epms_project_viewer_scope(uuid,uuid)','EXECUTE')"));
            assertFalse(((String) scalar(c, dashboard, viewer)).contains(a.project().toString()));
            expectCollaborationState(c, "42501", overview, viewer, a.project());
            expectCollaborationState(c, "42501", assign, outsider, a.project(), viewer, true, "Denied");
            String candidates = "SELECT public.epms_project_viewer_candidates(?,?,?,?,?)";
            assertFalse(((String) scalar(c, candidates,
                    a.manager(), a.project(), "", 20, 0)).contains(viewer.toString()));
            assertTrue(((String) scalar(c, candidates,
                    a.manager(), a.project(), "scopeViewer", 20, 0)).contains(viewer.toString()));
            assertNotNull(scalar(c, assign, a.manager(), a.project(), viewer, true, "Progress access"));
            assertTrue(((String) scalar(c, candidates,
                    a.manager(), a.project(), "", 20, 0)).contains(viewer.toString()));
            assertTrue(flag(c, """
                    SELECT EXISTS(SELECT 1 FROM jsonb_array_elements(d->'projects') p
                      WHERE p->>'projectId'=?::text AND p->'metrics'='null'::jsonb)
                      AND d->'myTasks'='[]'::jsonb AND d->'reviewTasks'='[]'::jsonb
                    FROM (SELECT public.epms_project_dashboard(?,50,0)::jsonb d) s
                    """, a.project(), viewer));
            assertTrue(flag(c, "SELECT (?::jsonb->>'viewerRead')::boolean",
                    scalar(c, overview, viewer, a.project())));
            expectCollaborationState(c, "42501", ASSURANCE_REPORT, viewer, a.project());
            assertFalse(((String) scalar(c, PORTFOLIO, viewer, "SEARCH", null, null,
                    null, null, null, "NAME", 100, 0)).contains(a.project().toString()));
            expectCollaborationState(c, "42501", assign, viewer, a.project(), viewer, false, "Denied");
            assertNotNull(scalar(c, assign, a.manager(), a.project(), viewer, false, "Withdraw access"));
            assertFalse(((String) scalar(c, candidates,
                    a.manager(), a.project(), "", 20, 0)).contains(viewer.toString()));
            assertTrue(((String) scalar(c, candidates,
                    a.manager(), a.project(), "scopeViewer", 20, 0)).contains(viewer.toString()));
            expectCollaborationState(c, "42501", overview, viewer, a.project());
            assertFalse(((String) scalar(c, dashboard, viewer)).contains(a.project().toString()));
            execute(c, "RESET ROLE");
            assertTrue(flag(c, "SELECT count(*)=2 FROM public.project_viewer_scope_events WHERE viewer_id=?", viewer));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        }
    }

    private static void verifyStakeholderAssignmentScope(Connection c, DeliveryActors a, UUID outsider)
            throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        String assign = "SELECT public.epms_project_stakeholder_assign(?,?,?,?,?)";
        String progress = "SELECT public.epms_stakeholder_projects(?,20,0)";
        try {
            execute(c, "RESET ROLE");
            UUID org = id(c, "SELECT organization_id FROM public.projects WHERE project_id=?", a.project());
            UUID admin = user(c, org, "externalAdmin");
            EmployeeJobFixture.seed(c, admin, "ORG_ADMIN");
            execute(c, "INSERT INTO public.security_user_roles(user_id,role_id) "
                    + "SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", admin);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            UUID external = id(c, "SELECT public.epms_stakeholder_enroll(?,?,?,?,?,?,?)",
                    admin, "Agency", "Representative", UUID.randomUUID() + "@agency.example.invalid",
                    "Receiving Agency", "Test authorization",
                    "$argon2id$v=19$m=65536,t=3,p=1$abcdefghijklmnopqrstuv$abcdefghijklmnopqrstuvwxyz");
            assertFalse(((String) scalar(c, progress, external)).contains(a.project().toString()));
            expectCollaborationState(c, "42501", assign, outsider, a.project(), external, true, "Denied");
            assertNotNull(scalar(c, assign, a.manager(), a.project(), external, true, "Authorized"));
            assertTrue(((String) scalar(c, progress, external)).contains(a.project().toString()));
            expectCollaborationState(c, "42501", ASSURANCE_REPORT, external, a.project());
            UUID message = verifyStakeholderMessages(c, a, outsider, external);
            assertNotNull(scalar(c, assign, a.manager(), a.project(), external, false, "Withdrawal"));
            assertFalse(((String) scalar(c, ORG_MESSAGE_PAGE,
                    external, "INBOX")).contains(message.toString()));
            expectCollaborationState(c, "42501", ORG_MESSAGE_STATE,
                    external, message, "READ");
            expectCollaborationState(c, "42501", ORG_MESSAGE_SEND,
                    external, a.manager().toString(), null, false, null, "Revoked contact");
            assertFalse(((String) scalar(c, progress, external)).contains(a.project().toString()));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        }
    }

    private static UUID verifyStakeholderMessages(Connection c, DeliveryActors a, UUID outsider, UUID external)
            throws SQLException {
        String send = ORG_MESSAGE_SEND;
        String page = ORG_MESSAGE_PAGE;
        String recipients = "SELECT public.epms_organization_message_recipients(?,'',100,0)";
        String unread = "SELECT public.epms_organization_message_unread(?)";
        String state = ORG_MESSAGE_STATE;
        String contacts = (String) scalar(c, recipients, external);
        assertTrue(contacts.contains(a.manager().toString()));
        assertFalse(contacts.contains(outsider.toString()));
        assertFalse(contacts.contains(a.recipient().toString()));
        assertFalse(contacts.contains("email"));
        expectCollaborationState(c, "42501", send, external, outsider.toString(), null, false, null, "Denied");
        expectCollaborationState(c, "42501", send, external, "", null, true, null, "Denied broadcast");
        expectCollaborationState(c, "42501", send, outsider, external.toString(), null, false, null, "Denied");
        expectCollaborationState(c, "42501", send, a.manager(), external + "," + a.recipient(),
                null, false, null, "Denied mixed group");
        UUID message = workflowId(c, (String) scalar(c, send, a.manager(), external.toString(), null,
                false, null, "External direct message"), "eventId");
        assertTrue(((String) scalar(c, page, external, "INBOX")).contains(message.toString()));
        assertFalse(((String) scalar(c, page, external, "SENT")).contains(message.toString()));
        assertTrue(((String) scalar(c, page, a.manager(), "SENT")).contains(message.toString()));
        assertFalse(((String) scalar(c, page, outsider, "INBOX")).contains(message.toString()));
        assertTrue(flag(c, "SELECT (?::jsonb->>'unreadCount')::int=1", scalar(c, unread, external)));
        assertNotNull(scalar(c, state, external, message, "ARCHIVE"));
        assertTrue(flag(c, "SELECT (?::jsonb->>'unreadCount')::int=0", scalar(c, unread, external)));
        assertTrue(((String) scalar(c, page, external, "ARCHIVED")).contains(message.toString()));
        assertNotNull(scalar(c, state, external, message, "RESTORE"));
        assertNotNull(scalar(c, state, external, message, "READ"));
        assertTrue(flag(c, "SELECT (?::jsonb->>'unreadCount')::int=0", scalar(c, unread, external)));
        String replyCandidates = ORG_REPLY_RECIPIENTS;
        String replyContacts = (String) scalar(c, replyCandidates, external, message);
        assertTrue(replyContacts.contains(a.manager().toString()));
        assertFalse(replyContacts.contains(a.recipient().toString()));
        expectCollaborationState(c, "42501", send, a.manager(), a.recipient().toString(), null, false,
                message, "Crossed contact boundary");
        expectCollaborationState(c, "42501", send, a.manager(), external + "," + a.recipient(),
                null, false, message, "Expanded stakeholder reply");
        UUID internalMessage = workflowId(c, (String) scalar(c, send, a.manager(), a.recipient().toString(),
                null, false, null, "Internal parent"), "eventId");
        expectCollaborationState(c, "42501", send, a.manager(), external.toString(), null, false,
                internalMessage, "Stakeholder added to internal reply");
        assertNotNull(scalar(c, send, external, a.manager().toString(), null, false, message, "External reply"));
        assertTrue(((String) scalar(c, page, external, "SENT")).contains("External reply"));
        expectCollaborationState(c, "42501", state, outsider, message, "READ");
        assertFalse(flag(c, "SELECT has_function_privilege(current_user,"
                + "'public.epms_organization_message_pair(uuid,uuid,uuid)','EXECUTE')"));
        return message;
    }

    private static void verifyDashboardPortfolioScope(Connection c, DeliveryActors a, UUID outsider)
            throws SQLException {
        assertFalse(flag(c, """
                SELECT has_function_privilege(current_user,
                    'public.epms_dashboard_task_completion(uuid)','EXECUTE')
                """));
        assertTrue(((String) scalar(c, PORTFOLIO, a.recipient(), "SEARCH", null, "DELIVERED",
                null, null, null, "NAME", 50, 0)).contains(a.project().toString()));
        for (UUID actor : List.of(a.lead(), a.verifier(), a.recipient(), outsider)) {
            String portfolio = (String) scalar(c, PORTFOLIO, actor, "SEARCH", null, "DELIVERED",
                    null, null, null, "NAME", 50, 0);
            assertTrue(flag(c, """
                    SELECT EXISTS(SELECT 1 FROM jsonb_array_elements(d->'projects') p
                                  WHERE p->>'projectId'=?::text)=?
                       AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(d->'projects') p
                                  WHERE p->>'projectId'=?::text AND p->'metrics'<>'null'::jsonb)
                    FROM (SELECT public.epms_project_dashboard(?,50,0)::jsonb AS d) s
                    """, a.project(), portfolio.contains(a.project().toString()), a.project(), actor));
        }
    }

    private static void verifyNativeExportScope(Connection c, DeliveryActors a, UUID outsider) throws SQLException {
        for (String format : List.of("XLSX", "PDF")) {
            String report = (String) scalar(c, PORTFOLIO, a.manager(), format, null, "DELIVERED",
                    null, null, null, "NAME", 100, 0);
            assertTrue(report.contains(a.project().toString()));
            assertEquals("[]", scalar(c, PORTFOLIO, outsider, format, null, null,
                    null, null, null, "NAME", 100, 0));
        }
        execute(c, "RESET ROLE");
        assertTrue(flag(c, "SELECT count(*)=2 FROM public.project_export_history "
                + "WHERE actor_user_id=? AND format_code IN ('XLSX','PDF') AND row_count>=1", a.manager()));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
    }

    private static void verifyGeneralAttachmentRetention(Connection c, DeliveryActors a, UUID outsider)
            throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        String upload = "SELECT public.epms_project_general_attachment_upload(?,?,?,?,?,?)";
        String retention = "SELECT public.epms_project_attachment_retention(?,?,?,?)";
        byte[] bytes = "General attachment fixture".getBytes(java.nio.charset.StandardCharsets.UTF_8);
        try {
            expectCollaborationState(c, "42501", upload, outsider, a.project(), null, "general.txt", PLAIN_TEXT, bytes);
            UUID attachment = workflowId(c, (String) scalar(c, upload, a.manager(), a.project(), null,
                    "general.txt", PLAIN_TEXT, bytes), "attachmentId");
            expectCollaborationState(c, "42501", FILE_DOWNLOAD, a.manager(), attachment);
            expectCollaborationState(c, "42501", retention, a.manager(), attachment, "PURGE", "Not authorized");
            execute(c, "RESET ROLE");
            UUID admin = id(c, """
                    SELECT ur.user_id FROM public.security_user_roles ur JOIN public.security_roles r USING(role_id)
                    JOIN public.users u USING(user_id) WHERE r.code='ORG_ADMIN' AND u.is_active
                    AND ur.revoked_at IS NULL ORDER BY ur.user_id LIMIT 1
                    """);
            String hash = (String) scalar(c, FILE_HASH, attachment);
            verifyScannerLease(c, attachment, hash);
            assertTrue(flag(c, "SELECT public.epms_project_attachment_retention_due(?) IS NULL", attachment));
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertTrue(java.util.Arrays.equals(bytes, (byte[]) scalar(c, FILE_DOWNLOAD, a.manager(), attachment)));
            assertNotNull(scalar(c, retention, admin, attachment, "HOLD", "Audit hold"));
            expectCollaborationState(c, "23514", retention, admin, attachment, "PURGE", "Held");
            assertNotNull(scalar(c, retention, admin, attachment, "RELEASE", "Audit release"));
            expectCollaborationState(c, "23514", retention, admin, attachment, "PURGE", "Not due");
            execute(c, "RESET ROLE");
            assertTrue(flag(c, FILE_SCAN, attachment, hash, INFECTED_SCAN, SCAN_FIXTURE));
            assertTrue(flag(c, "SELECT public.epms_project_attachment_retention_due(?)>clock_timestamp()", attachment));
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            expectCollaborationState(c, "42501", FILE_DOWNLOAD, a.manager(), attachment);
            execute(c, "RESET ROLE");
            execute(c, """
                    INSERT INTO public.project_attachment_scan_history
                    (attachment_id,scanned_sha256,outcome,scanner_reference,occurred_at)
                    VALUES(?,?,'INFECTED','Aged disposable fixture',clock_timestamp()-interval '31 days')
                    """, attachment, hash);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertNotNull(scalar(c, retention, admin, attachment, "HOLD", "Preserve aged evidence"));
            expectCollaborationState(c, "23514", retention, admin, attachment, "PURGE", "Held aged file");
            assertNotNull(scalar(c, retention, admin, attachment, "RELEASE", "Release aged evidence"));
            assertNotNull(scalar(c, retention, admin, attachment, "PURGE", "Authorized expired file"));
            expectCollaborationState(c, "42501", FILE_DOWNLOAD, a.manager(), attachment);
            execute(c, "RESET ROLE");
            assertTrue(flag(c, """
                    SELECT EXISTS(SELECT 1 FROM public.project_attachment_purge_history
                    WHERE attachment_id=? AND classification='INFECTED')
                    AND NOT EXISTS(SELECT 1 FROM public.project_attachment_quarantine WHERE attachment_id=?)
                    """, attachment, attachment));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        }
    }

    private static void verifyScannerLease(Connection c, UUID attachment, String hash) throws SQLException {
        execute(c, "SET SESSION AUTHORIZATION epms_attachment_scanner");
        try {
            UUID token;
            try (PreparedStatement statement = c.prepareStatement(
                    "SELECT attachment_id,token,sha256 FROM public.epms_project_scanner_claim()");
                 ResultSet result = statement.executeQuery()) {
                assertTrue(result.next());
                assertEquals(attachment, result.getObject(1, UUID.class));
                token = result.getObject(2, UUID.class);
                assertEquals(hash, result.getString(3));
                assertFalse(result.next());
            }
            assertTrue(flag(c, "SELECT count(*)=0 FROM public.epms_project_scanner_claim()"));
            String finish = "SELECT public.epms_project_scanner_finish(?,?,?,?)";
            expectCollaborationState(c, "42501", finish, attachment, UUID.randomUUID(), hash, CLEAN_SCAN);
            assertTrue(flag(c, finish, attachment, token, hash, CLEAN_SCAN));
            expectCollaborationState(c, "42501", finish, attachment, token, hash, CLEAN_SCAN);
        } finally {
            execute(c, "RESET SESSION AUTHORIZATION");
        }
    }

    private static void verifyPortfolioFilters(Connection c, DeliveryActors a, UUID outsider) throws SQLException {
        execute(c, "RESET ROLE");
        UUID deliveryTeam = id(c, PARTICIPATION_TEAM,
                a.participation());
        java.sql.Date start = (java.sql.Date) scalar(c, "SELECT start_date FROM public.projects WHERE project_id=?",
                a.project());
        java.sql.Date end = (java.sql.Date) scalar(c, "SELECT end_date FROM public.projects WHERE project_id=?",
                a.project());
        assertNotNull(start);
        assertNotNull(end);
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        assertTrue(((String) scalar(c, PORTFOLIO, a.manager(), "SEARCH", null, "DELIVERED", start, end,
                deliveryTeam, "START", 100, 0)).contains(a.project().toString()));
        assertFalse(((String) scalar(c, PORTFOLIO, a.manager(), "SEARCH", null, "DELIVERED",
                end.toLocalDate().plusDays(1), null, deliveryTeam, "START", 100, 0)).contains(a.project().toString()));
        assertFalse(((String) scalar(c, PORTFOLIO, outsider, "SUMMARY", null, null, start, end,
                deliveryTeam, "NAME", 100, 0)).contains("DELIVERED"));
        assertFalse(((String) scalar(c, PORTFOLIO, a.manager(), "SEARCH", null, null, start, end,
                UUID.randomUUID(), "NAME", 100, 0)).contains(a.project().toString()));
    }

    private static void verifyPortfolioPageBounds(Connection c, DeliveryActors a) throws SQLException {
        String first = (String) scalar(c, PORTFOLIO, a.manager(), "SEARCH", null, "DELIVERED",
                null, null, null, "UPDATED", 1, 0);
        String again = (String) scalar(c, PORTFOLIO, a.manager(), "SEARCH", null, "DELIVERED",
                null, null, null, "UPDATED", 1, 0);
        assertEquals(first, again);
        assertTrue(flag(c, "SELECT jsonb_array_length(?::jsonb)=1", first));
        String second = (String) scalar(c, PORTFOLIO, a.manager(), "SEARCH", null, "DELIVERED",
                null, null, null, "UPDATED", 1, 1);
        assertTrue(flag(c, "SELECT NOT EXISTS(SELECT 1 FROM jsonb_array_elements(?::jsonb) AS x(entry) "
                + "JOIN jsonb_array_elements(?::jsonb) AS y(entry) ON x.entry->>'projectId'=y.entry->>'projectId')",
                first, second));
        expectCollaborationState(c, "22023", PORTFOLIO, a.manager(), "SEARCH", null, null,
                null, null, null, "NAME", 1, 10_001);
        expectCollaborationState(c, "22023", PORTFOLIO, a.manager(), "SEARCH", "x".repeat(201), null,
                null, null, null, "NAME", 1, 0);
    }

    private static void verifyCrossModuleRecipientRevocation(Connection c, DeliveryActors a, UUID securityAdmin,
            UUID event) throws SQLException {
        // Roll back account/lifecycle changes without hiding earlier immutable communication records.
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            UUID notice = id(c, NOTICE_BY_SOURCE_PREFIX
                    + "AND recipient_user_id=?", event, a.recipient());
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            byte[] content = "Revocation fixture".getBytes(java.nio.charset.StandardCharsets.UTF_8);
            UUID attachment = workflowId(c, (String) scalar(c, FILE_UPLOAD, a.manager(), event,
                    "revocation.txt", PLAIN_TEXT, content), "attachmentId");
            execute(c, "RESET ROLE");
            String hash = (String) scalar(c, FILE_HASH, attachment);
            assertTrue(flag(c, FILE_SCAN, attachment, hash, CLEAN_SCAN, SCAN_FIXTURE));
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertTrue(java.util.Arrays.equals(content, (byte[]) scalar(c, FILE_DOWNLOAD, a.recipient(), attachment)));
            assertTrue(((String) scalar(c, NOTICE_INBOX, a.recipient(), 100, 0)).contains(notice.toString()));
            assertNotNull(scalar(c, DISABLE_ACCOUNT,
                    securityAdmin, a.recipient(), "ACCOUNT_SECURITY", "Communication recipient eligibility lost"));
            execute(c, "RESET ROLE");
            execute(c, "SET CONSTRAINTS ALL IMMEDIATE");
            assertTrue(flag(c, "SELECT NOT public.epms_project_collaboration_actor_eligible(?)", a.recipient()));
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            verifyDeniedRecipientSurfaces(c, a, notice, attachment);
            execute(c, "RESET ROLE");
            assertTrue(flag(c, COMM_AUDIENCE_COUNT, event));
            assertTrue(flag(c, FILE_ACCESS_COUNT,
                    attachment));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "RESET ROLE");
        }
        assertTrue(flag(c, "SELECT public.epms_project_collaboration_actor_eligible(?)", a.recipient()));
    }

    private static void verifyDeniedRecipientSurfaces(Connection c, DeliveryActors a, UUID notice, UUID attachment)
            throws SQLException {
        expectCollaborationState(c, "42501", COMM_READ, a.recipient(), a.project(), "COMMENT", 100, 0);
        expectCollaborationState(c, "42501", FILE_DOWNLOAD, a.recipient(), attachment);
        expectCollaborationState(c, "42501", NOTICE_INBOX, a.recipient(), 100, 0);
        expectCollaborationState(c, "42501", NOTICE_RECEIPT, a.recipient(), notice, "ACKNOWLEDGE");
        expectCollaborationState(c, "42501", NOTICE_PREFERENCES, a.recipient(), null, false);
        expectCollaborationState(c, "42501", NOTICE_PREFERENCES, a.recipient(), false, true);
        expectCollaborationState(c, "42501", PORTFOLIO, a.recipient(), "SEARCH", null, null,
                null, null, null, "NAME", 100, 0);
    }

    private static void verifyCrossModuleTeamLoss(Connection c, DeliveryActors a, UUID securityAdmin)
            throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            UUID team = id(c, PARTICIPATION_TEAM,
                    a.participation());
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            UUID event = workflowId(c, (String) scalar(c, COMM_WRITE, a.manager(), a.project(), "MESSAGE",
                    null, null, a.verifier().toString(), TEAM_ELIGIBILITY_FIXTURE, null), "eventId");
            assertTrue(((String) scalar(c, COMM_READ, a.verifier(), a.project(), "MESSAGE", 100, 0))
                    .contains(TEAM_ELIGIBILITY_FIXTURE));
            for (int index = 0; index < 20; index++) {
                if (((Number) scalar(c, NOTICE_DISPATCH, 100)).intValue() == 0) {
                    break;
                }
            }
            execute(c, "RESET ROLE");
            UUID notice = id(c, NOTICE_BY_SOURCE_PREFIX
                    + "AND recipient_user_id=?", event, a.verifier());
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertTrue(((String) scalar(c, NOTICE_INBOX, a.verifier(), 100, 0)).contains(notice.toString()));
            assertNotNull(scalar(c, TEAM_TRANSITION,
                    securityAdmin, team, "INACTIVE", "Cross-module eligibility loss"));
            execute(c, "RESET ROLE");
            execute(c, "SET CONSTRAINTS ALL IMMEDIATE");
            assertFalse(flag(c, "SELECT public.epms_project_communication_visible(?,?)", a.verifier(), event));
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            expectCollaborationState(c, "42501", COMM_READ, a.verifier(), a.project(), "MESSAGE", 100, 0);
            assertFalse(((String) scalar(c, NOTICE_INBOX, a.verifier(), 100, 0)).contains(notice.toString()));
            expectCollaborationState(c, "42501", NOTICE_RECEIPT, a.verifier(), notice, "ACKNOWLEDGE");
            assertFalse(((String) scalar(c, PORTFOLIO, a.verifier(), "SEARCH", null, null,
                    null, null, null, "NAME", 100, 0)).contains(a.project().toString()));
            execute(c, "RESET ROLE");
            assertTrue(flag(c, COMM_AUDIENCE_COUNT, event));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "RESET ROLE");
        }
    }

    private static void verifyDepartmentDoesNotGrantProjectAccess(Connection c, DeliveryActors a, UUID event)
            throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            UUID org = id(c, "SELECT organization_id FROM public.projects WHERE project_id=?", a.project());
            UUID department = id(c, """
                    SELECT department_id FROM public.departments WHERE organization_id=?
                    AND department_code='PROJECT_MANAGEMENT'
                    """, org);
            UUID peer = acceptanceMember(c, org, "departmentPeer");
            execute(c, "UPDATE public.users SET department_id=? WHERE user_id IN (?,?)",
                    department, a.recipient(), peer);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertTrue(((String) scalar(c, COMM_READ, a.recipient(), a.project(), "COMMENT", 100, 0))
                    .contains(PRIVATE_DISCUSSION_FIXTURE));
            expectCollaborationState(c, "42501", COMM_READ, peer, a.project(), "COMMENT", 100, 0);
            expectCollaborationState(c, "42501", FILE_LIST, peer, event);
            assertEquals("[]", scalar(c, NOTICE_INBOX, peer, 100, 0));
            assertFalse(((String) scalar(c, PORTFOLIO, peer, "SEARCH", null, null,
                    null, null, null, "NAME", 100, 0)).contains(a.project().toString()));
            expectCollaborationState(c, "42501", ASSURANCE_REPORT, peer, a.project());
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "RESET ROLE");
        }
    }

    private static void verifyRoutineNotificationPreferences(Connection c, DeliveryActors a, UUID original)
            throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertTrue(((String) scalar(c, NOTICE_PREFERENCES, a.recipient(), null, false))
                    .contains("\"communicationEnabled\": true"));
            scalar(c, NOTICE_PREFERENCES, a.recipient(), false, true);
            scalar(c, NOTICE_PREFERENCES, a.recipient(), false, true);
            expectCollaborationState(c, "22023", NOTICE_PREFERENCES, a.recipient(), null, true);
            UUID suppressed = workflowId(c, (String) scalar(c, COMM_WRITE, a.manager(), a.project(), "COMMENT",
                    null, null, a.recipient().toString(), ROUTINE_PREFERENCE_FIXTURE, null), "eventId");
            UUID mixed = workflowId(c, (String) scalar(c, COMM_WRITE, a.manager(), a.project(), "COMMENT",
                    null, null, a.recipient() + "," + a.verifier(), "Mixed preference fixture", null), "eventId");
            drainProjectNotifications(c);
            execute(c, "RESET ROLE");
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.project_notification_attempts WHERE source_id=?
                    AND outcome='SUPPRESSED' AND next_retry_at IS NULL
                    """, suppressed));
            assertTrue(flag(c, """
                    SELECT count(*)=1 AND bool_and(recipient_user_id=?) FROM public.project_notifications
                    WHERE source_id=?
                    """, a.verifier(), mixed));
            assertTrue(flag(c, "SELECT count(*)=1 FROM public.project_notification_preference_history WHERE user_id=?",
                    a.recipient()));
            assertTrue(flag(c, """
                    SELECT public.epms_project_notification_preference_allows(?,organization_id,'LIFECYCLE','CRITICAL')
                    FROM public.projects WHERE project_id=?
                    """, a.recipient(), a.project()));
            expectCollaborationState(c, "P0001", "UPDATE public.project_notification_preference_history "
                    + "SET communication_enabled=true WHERE FALSE");
            UUID prior = id(c, NOTICE_BY_SOURCE_PREFIX + "AND recipient_user_id=?", original, a.recipient());
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertTrue(((String) scalar(c, NOTICE_INBOX, a.recipient(), 100, 0)).contains(prior.toString()));
            assertTrue(((String) scalar(c, COMM_READ, a.recipient(), a.project(), "COMMENT", 100, 0))
                    .contains(ROUTINE_PREFERENCE_FIXTURE));
            scalar(c, NOTICE_PREFERENCES, a.recipient(), true, true);
            drainProjectNotifications(c);
            execute(c, "RESET ROLE");
            assertTrue(flag(c, NOTICE_ATTEMPT_COUNT, suppressed));
            assertTrue(flag(c, "SELECT NOT EXISTS(SELECT 1 FROM public.project_notifications WHERE source_id=?)",
                    suppressed));
            assertTrue(flag(c, "SELECT count(*)=2 FROM public.project_notification_preference_history WHERE user_id=?",
                    a.recipient()));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "RESET ROLE");
        }
    }

    private static void drainProjectNotifications(Connection c) throws SQLException {
        for (int index = 0; index < 20; index++) {
            if (((Number) scalar(c, NOTICE_DISPATCH, 100)).intValue() == 0) {
                return;
            }
        }
        throw new IllegalStateException("Notification fixture did not drain");
    }

    private static void verifyCollaborationPrivileges(Connection c) throws SQLException {
        assertTrue(flag(c, """
                SELECT NOT has_function_privilege('epms_rbac_runtime',
                    'public.epms_project_attachment_effective_status(uuid)','EXECUTE')
                AND NOT has_function_privilege('epms_app',
                    'public.epms_project_collaboration_actor_eligible(uuid)','EXECUTE')
                AND NOT has_function_privilege('epms_rbac_runtime',
                    'public.epms_project_collaboration_actor_eligible(uuid)','EXECUTE')
                AND NOT has_table_privilege('epms_rbac_runtime','public.project_communication_audience',
                    'SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
                AND NOT has_table_privilege('epms_rbac_runtime','public.project_attachment_scan_history',
                    'SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
                AND NOT has_table_privilege('epms_rbac_runtime','public.project_notification_preference_history',
                    'SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
                AND NOT has_function_privilege('epms_rbac_runtime',
                    'public.epms_project_notification_preference_allows(uuid,uuid,text,text)','EXECUTE')
                AND NOT has_table_privilege('epms_rbac_runtime','public.project_export_history',
                    'SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
                """));
    }

    private static void expectCollaborationState(Connection c, String state, String sql, Object... args)
            throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            SQLException error = assertThrows(SQLException.class, () -> scalar(c, sql, args));
            assertEquals(state, error.getSQLState());
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
        }
    }

    private static void verifyDeliveryNotifications(Connection c, DeliveryActors a) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            UUID source = id(c, "SELECT event_id FROM public.project_lifecycle_notification_events "
                    + "WHERE project_id=? AND event_code='PROJECT_DELIVERED'", a.project());
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            scalar(c, NOTICE_PREFERENCES, a.recipient(), false, true);
            for (int index = 0; index < 20; index++) {
                if (((Number) scalar(c, NOTICE_DISPATCH, 100)).intValue() == 0) {
                    break;
                }
            }
            execute(c, "RESET ROLE");
            UUID notice = id(c, "SELECT notification_id FROM public.project_notifications "
                    + "WHERE source_kind='LIFECYCLE' AND source_id=? AND recipient_user_id=? "
                    + "AND delivery_kind='INITIAL'",
                    source, a.recipient());
            assertTrue(flag(c, """
                    SELECT EXISTS(SELECT 1 FROM public.project_notifications WHERE source_id=? AND recipient_user_id=?)
                    """, source, a.manager()));
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertTrue(flag(c, NOTICE_RECEIPT, a.recipient(), notice, "ACKNOWLEDGE"));
            execute(c, "RESET ROLE");
            assertTrue(flag(c, "SELECT count(*)=2 FROM public.project_notification_receipts "
                    + "WHERE notification_id=?", notice));
            assertTrue(flag(c, LIFECYCLE_STATE, "DELIVERED", a.project()));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "RESET ROLE");
        }
        assertTrue(flag(c, """
                SELECT NOT EXISTS(SELECT 1 FROM public.project_notifications n
                JOIN public.project_notification_sources s
                USING(source_kind,source_id) WHERE s.project_id=? AND s.event_code='PROJECT_DELIVERED')
                """, a.project()));
    }

    private static void verifyCriticalNotificationEscalation(Connection c, DeliveryActors a, long version)
            throws SQLException {
        UUID source = id(c, "SELECT event_id FROM public.project_lifecycle_notification_events WHERE project_id=? "
                + "AND project_version=? AND event_code='PROJECT_HELD' AND severity='CRITICAL'", a.project(), version);
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        for (int index = 0; index < 20; index++) {
            if (((Number) scalar(c, NOTICE_DISPATCH, 100)).intValue() == 0) {
                break;
            }
        }
        execute(c, "RESET ROLE");
        UUID notice = id(c, "SELECT notification_id FROM public.project_notifications "
                + "WHERE source_kind='LIFECYCLE' AND source_id=? AND recipient_user_id=? AND delivery_kind='INITIAL'",
                source, a.manager());
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        assertTrue(flag(c, NOTICE_RECEIPT, a.manager(), notice, "ACKNOWLEDGE"));
        execute(c, "RESET ROLE");
        assertTrue(flag(c, "SELECT public.epms_project_notification_condition_open('LIFECYCLE',?)", source));
        execute(c, "SELECT pg_sleep(1.1)");
        verifyStaleNotificationEscalation(c, source);
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        scalar(c, NOTICE_ESCALATE, 100, 1, 1);
        scalar(c, NOTICE_ESCALATE, 100, 1, 1);
        execute(c, "RESET ROLE");
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_notification_escalations WHERE source_kind='LIFECYCLE'
                AND source_id=? AND stage='UNRESOLVED'
                """, source));
        assertTrue(flag(c, LIFECYCLE_STATE, "ON_HOLD", a.project()));
    }

    private static void verifyStaleNotificationEscalation(Connection c, UUID source) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            execute(c, """
                    INSERT INTO public.project_notification_receipts(notification_id,recipient_user_id,action)
                    SELECT notification_id,recipient_user_id,'ACKNOWLEDGE' FROM public.project_notifications
                    WHERE source_kind='LIFECYCLE' AND source_id=? AND delivery_kind='INITIAL'
                    ON CONFLICT DO NOTHING
                    """, source);
            // Model a previously delivered notice whose recipient is no longer eligible.
            UUID stale = id(c, """
                    INSERT INTO public.project_notifications(organization_id,recipient_user_id,source_kind,
                        source_id,delivery_kind,delivered_at)
                    SELECT s.organization_id,u.user_id,s.source_kind,s.source_id,'INITIAL',
                        clock_timestamp()-interval '2 seconds'
                    FROM public.project_notification_sources s JOIN public.users u USING(organization_id)
                    WHERE s.source_kind='LIFECYCLE' AND s.source_id=?
                    AND NOT public.epms_project_notification_source_scope(u.user_id,s.source_kind,s.source_id,
                        s.organization_id,s.project_id,s.section_id,s.team_id,s.event_code,s.occurred_at)
                    AND NOT EXISTS(SELECT 1 FROM public.project_notifications n WHERE n.source_kind=s.source_kind
                        AND n.source_id=s.source_id AND n.recipient_user_id=u.user_id AND n.delivery_kind='INITIAL')
                    ORDER BY u.user_id LIMIT 1 RETURNING notification_id
                    """, source);
            assertNotNull(stale);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            scalar(c, NOTICE_ESCALATE, 100, 1, 1);
            execute(c, "RESET ROLE");
            assertTrue(flag(c, """
                    SELECT count(*) FILTER (WHERE stage='UNACKNOWLEDGED')=0
                    AND count(*) FILTER (WHERE stage='UNRESOLVED')=1
                    FROM public.project_notification_escalations WHERE source_kind='LIFECYCLE' AND source_id=?
                    """, source));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "RESET ROLE");
        }
    }

    private static UUID beginFinalReview(Connection c, UUID project, UUID manager, UUID pad,
            UUID reviewer, UUID participation, long version) throws SQLException {
        assertNull(scalar(c, FINAL_REVIEW, reviewer, project, "REQUEST", version,
                null, null, "Unauthorized request", null, null));
        UUID review = workflowId(c, (String) scalar(c, FINAL_REVIEW, manager, project, "REQUEST", version,
                null, null, "Request final review", null, null), "reviewId");
        assertNull(scalar(c, FINAL_REVIEW, manager, project, "ASSIGN", version + 1,
                review, participation, "Unauthorized assignment", null, null));
        assertNotNull(scalar(c, FINAL_REVIEW, pad, project, "ASSIGN", version + 1,
                review, participation, "Independent assignment", null, null));
        assertNull(scalar(c, FINAL_REVIEW, manager, project, "APPROVE", version + 2,
                review, null, "Unauthorized approval", null, null));
        return review;
    }

    private static long verifyFinalReviewHold(Connection c, UUID project, UUID manager, UUID securityAdmin,
            UUID team, long version) throws SQLException {
        String transition = TEAM_TRANSITION;
        assertNotNull(scalar(c, transition, securityAdmin, team, "INACTIVE", "Review eligibility loss"));
        execute(c, "RESET ROLE");
        execute(c, "SET CONSTRAINTS public.trg_development_team_loss IMMEDIATE");
        assertTrue(flag(c, """
                SELECT lifecycle_status_code='ON_HOLD' AND resume_status_code='IN_REVIEW' AND version=?
                FROM public.projects WHERE project_id=?
                """, version + 1, project));
        verifyStageHoldEvidence(c, project, "IN_REVIEW", version + 1);
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        expectLifecycleConflict(c, manager, project, "RESUME", version + 1, null);
        assertNotNull(scalar(c, transition, securityAdmin, team, "ACTIVE", "Restore Review Team"));
        verifyRestoredStageResume(c, project, manager, "IN_REVIEW", version + 1);
        return version + 2;
    }

    private static void verifyReviewLeadershipLoss(Connection c, UUID project, UUID reviewer,
            UUID securityAdmin, long version) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            assertNotNull(scalar(c, DISABLE_ACCOUNT,
                    securityAdmin, reviewer, "ACCOUNT_SECURITY", "Independent reviewer eligibility lost"));
            execute(c, "RESET ROLE");
            execute(c, "SET CONSTRAINTS ALL IMMEDIATE");
            assertTrue(flag(c, "SELECT NOT is_active FROM public.users WHERE user_id=?", reviewer));
            verifyStageHoldEvidence(c, project, "IN_REVIEW", version + 1);
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "RESET ROLE");
        }
        assertTrue(flag(c, LIFECYCLE_STATE, "IN_REVIEW", project));
        assertEquals(version, currentVersion(c, project));
        assertTrue(flag(c, "SELECT is_active FROM public.users WHERE user_id=?", reviewer));
        assertTrue(flag(c, """
                SELECT NOT EXISTS(SELECT 1 FROM public.project_status_history
                    WHERE project_id=? AND project_version>?)
                """, project, version));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
    }

    private static void verifyStageHoldEvidence(Connection c, UUID project, String stage, long version)
            throws SQLException {
        assertTrue(flag(c, """
                SELECT lifecycle_status_code='ON_HOLD' AND resume_status_code=? AND version=?
                FROM public.projects WHERE project_id=?
                """, stage, version, project));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_status_history h
                JOIN public.project_eligibility_blocker_history b USING(project_id,project_version)
                JOIN public.project_lifecycle_notification_events n USING(project_id,project_version)
                WHERE h.project_id=? AND h.project_version=? AND h.operation_code='STAGE_HOLD'
                AND h.previous_status_code=? AND h.saved_resume_status_code=? AND h.new_status_code='ON_HOLD'
                AND h.processor_kind='SYSTEM' AND h.changed_by_user_id IS NULL
                AND b.operation_code='OPEN' AND b.blocker_code='EXECUTION_ELIGIBILITY'
                AND b.processor_kind='SYSTEM' AND b.actor_user_id IS NULL
                AND n.event_code='PROJECT_HELD' AND n.severity='CRITICAL'
                AND n.processor_kind='SYSTEM' AND n.actor_user_id IS NULL
                """, project, version, stage, stage));
    }

    private static void verifyRestoredStageResume(Connection c, UUID project, UUID manager, String stage,
            long heldVersion) throws SQLException {
        execute(c, "RESET ROLE");
        execute(c, "SET CONSTRAINTS ALL IMMEDIATE");
        verifyStageHoldEvidence(c, project, stage, heldVersion);
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        scalar(c, "SELECT public.epms_project_system_observe_expirations()");
        execute(c, "RESET ROLE");
        verifyStageHoldEvidence(c, project, stage, heldVersion);
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        assertEquals(heldVersion + 1, scalar(c, LIFECYCLE, manager, project, "RESUME", heldVersion,
                null, "Explicit assurance resume"));
        execute(c, "RESET ROLE");
        assertTrue(flag(c, LIFECYCLE_STATE, stage, project));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_eligibility_blocker_history
                WHERE project_id=? AND project_version=? AND operation_code='RESOLVED'
                AND blocker_code='EXECUTION_ELIGIBILITY' AND actor_user_id=? AND processor_kind='HUMAN'
                """, project, heldVersion + 1, manager));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
    }

    private static void verifyReturnedTeamLoss(Connection c, UUID project, UUID manager, UUID securityAdmin,
            UUID participation, long version) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            execute(c, "RESET ROLE");
            UUID team = id(c, PARTICIPATION_TEAM,
                    participation);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            String transition = TEAM_TRANSITION;
            assertNotNull(scalar(c, transition, securityAdmin, team, "INACTIVE", "Returned Team eligibility lost"));
            execute(c, "RESET ROLE");
            execute(c, "SET CONSTRAINTS ALL IMMEDIATE");
            verifyStageHoldEvidence(c, project, "RETURNED", version + 1);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            expectLifecycleConflict(c, manager, project, "RESUME", version + 1, null);
            assertNotNull(scalar(c, transition, securityAdmin, team, "ACTIVE", "Returned Team restored"));
            verifyRestoredStageResume(c, project, manager, "RETURNED", version + 1);
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "RESET ROLE");
        }
        assertEquals(version, currentVersion(c, project));
        assertTrue(flag(c, LIFECYCLE_STATE, "RETURNED", project));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
    }

    private static void verifyMissingStageTransitionEvidence(Connection c, UUID actor, UUID project,
            String operation, long version) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            execute(c, "RESET ROLE");
            execute(c, "SET LOCAL ROLE epms_rbac_function_owner");
            SQLException denied = assertThrows(SQLException.class, () -> scalar(c,
                    "SELECT public.epms_project_write_lifecycle(?,?,?,?,?,?)", actor, project, operation,
                    version, operation, "Missing workflow evidence"));
            assertEquals("23514", denied.getSQLState());
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "RESET ROLE");
        }
        assertEquals(version, currentVersion(c, project));
        assertTrue(flag(c, """
                SELECT NOT EXISTS(SELECT 1 FROM public.project_status_history WHERE project_id=? AND project_version>?)
                """, project, version));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
    }

    private static void verifyAssuranceHistoryImmutability(Connection c, UUID project) throws SQLException {
        execute(c, "RESET ROLE");
        for (String table : List.of("project_final_review_history", "project_returned_history",
                "project_status_history", "project_eligibility_blocker_history",
                "project_lifecycle_notification_events")) {
            java.sql.Savepoint checkpoint = c.setSavepoint();
            try {
                assertTrue(flag(c, "SELECT NOT has_table_privilege('epms_rbac_runtime',?,"
                        + "'INSERT,UPDATE,DELETE,TRUNCATE')", "public." + table));
                SQLException denied = assertThrows(SQLException.class, () -> execute(c,
                        "DELETE FROM public." + table + " WHERE project_id=?", project));
                assertEquals("P0001", denied.getSQLState());
                assertTrue(denied.getMessage().contains("Project history is append-only"));
            } finally {
                c.rollback(checkpoint);
                c.releaseSavepoint(checkpoint);
            }
        }
    }

    private static long returnFinalReview(Connection c, UUID project, UUID review, UUID manager,
            UUID reviewer, long version) throws SQLException {
        assertNull(scalar(c, FINAL_REVIEW, manager, project, "FINDINGS", version,
                review, null, "Unauthorized findings", "Invalid", "Invalid"));
        assertNotNull(scalar(c, FINAL_REVIEW, reviewer, project, "FINDINGS", version,
                review, null, "Independent findings", "Deficiencies", "Correct evidence"));
        verifyMissingStageTransitionEvidence(c, reviewer, project, "FINAL_REVIEW_RETURN", version + 1);
        assertNotNull(scalar(c, FINAL_REVIEW, reviewer, project, "RETURN", version + 1,
                review, null, "Independent return decision", null, null));
        return version + 2;
    }

    private static void verifyOutstandingTaskReviewGuard(Connection c, UUID project, UUID manager,
            UUID pad, UUID reviewer, UUID participation, long version) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            execute(c, "RESET ROLE");
            UUID development = id(c, "SELECT participation_id FROM public.project_team_participations "
                    + "WHERE project_id=? AND team_function_code='DEVELOPMENT' AND ended_at IS NULL LIMIT 1", project);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            createAssignmentTask(c, project, manager, development, "Outstanding review blocker");
            assertEquals("23514", assertThrows(SQLException.class, () -> beginFinalReview(c, project, manager,
                    pad, reviewer, participation, version)).getSQLState());
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
        }
    }

    private static void verifyReturnedCorrections(Connection c, UUID project, UUID review, UUID manager,
            UUID pad, UUID assessor, UUID participation, UUID securityAdmin, long version) throws SQLException {
        assertNotNull(scalar(c, RETURNED, pad, project, "ASSIGN", version,
                review, participation, null, "Assign Returned Team", null, null));
        verifyReturnedHoldResume(c, project, manager, version + 1);
        verifyReturnedTeamLoss(c, project, manager, securityAdmin, participation, version + 1);
        assertNull(scalar(c, RETURNED, manager, project, "DEFICIENCY", version + 1,
                review, null, null, "Unauthorized deficiency", "Fix evidence", null));
        UUID deficiency = workflowId(c, (String) scalar(c, RETURNED, assessor, project, "DEFICIENCY", version + 1,
                review, null, null, "Missing evidence", "Provide evidence", null), "deficiencyId");
        verifyCorrectiveTask(c, project, manager, assessor, review, deficiency, securityAdmin, version + 2);
        assertNotNull(scalar(c, RETURNED, manager, project, "SUBMIT", version + 2,
                review, null, deficiency, "Corrective response", null, "Evidence A"));
        assertNull(scalar(c, RETURNED, manager, project, "VERIFY", version + 3,
                review, null, deficiency, "Self verification", null, null));
        assertNotNull(scalar(c, RETURNED, assessor, project, "REJECT", version + 3,
                review, null, deficiency, "Insufficient evidence", null, null));
        assertNotNull(scalar(c, RETURNED, manager, project, "SUBMIT", version + 4,
                review, null, deficiency, "Revised correction", null, "Evidence B"));
        assertNotNull(scalar(c, RETURNED, assessor, project, "VERIFY", version + 5,
                review, null, deficiency, "Independent verification", null, null));
        verifyMissingStageTransitionEvidence(c, manager, project, "RETURNED_RESTART", version + 6);
        assertNotNull(scalar(c, RETURNED, manager, project, "RESTART", version + 6,
                review, null, null, "Restart corrected Project", null, null));
    }

    private static void verifyCorrectiveTask(Connection c, UUID project, UUID manager, UUID assessor,
            UUID review, UUID deficiency, UUID securityAdmin, long version) throws SQLException {
        execute(c, "RESET ROLE");
        UUID development = id(c, "SELECT participation_id FROM public.project_team_participations "
                + "WHERE project_id=? AND team_function_code='DEVELOPMENT' AND ended_at IS NULL LIMIT 1", project);
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        String command = "SELECT public.epms_task_definition_linked(?,?,?,?,?,?,?,?,?,?,?,?)";
        java.time.LocalDate start = java.time.LocalDate.of(2027, 3, 1);
        java.time.LocalDate due = java.time.LocalDate.of(2027, 3, 31);
        assertNull(scalar(c, command, manager, "CREATE", project, null, development, null,
                "Unlinked correction", null, null, start, due, null));
        assertNull(scalar(c, command, assessor, "CREATE", project, null, development, null,
                "Unauthorized correction", null, null, start, due, deficiency));
        assertNull(scalar(c, command, manager, "CREATE", project, null, development, null,
                "Unknown deficiency", null, null, start, due, UUID.randomUUID()));
        UUID task = workflowId(c, (String) scalar(c, command, manager, "CREATE", project, null, development,
                null, "Linked correction", null, null, start, due, deficiency), "task_id");
        expectCollaborationState(c, "23514", RETURNED, manager, project, "SUBMIT", version,
                review, null, deficiency, "Premature submission", null, "Evidence");
        verifyCorrectiveExecution(c, project, manager, development, task, securityAdmin);
    }

    private static void verifyCorrectiveExecution(Connection c, UUID project, UUID manager, UUID development,
            UUID task, UUID securityAdmin) throws SQLException {
        execute(c, "RESET ROLE");
        UUID team = id(c, PARTICIPATION_TEAM, development);
        UUID lead = id(c, "SELECT user_id FROM public.team_leadership_assignments "
                + "WHERE team_id=? AND ended_at IS NULL LIMIT 1", team);
        UUID org = id(c, "SELECT organization_id FROM public.projects WHERE project_id=?", project);
        UUID worker = acceptanceMember(c, org, "CorrectiveTaskMember");
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        assertNotNull(scalar(c, "SELECT public.epms_team_command_join_member(?,?,?,?)",
                securityAdmin, team, worker, "Corrective Task fixture"));
        assertNotNull(scalar(c, "SELECT public.epms_task_assignment(?,?,?,?,?,?,?)",
                manager, "ASSIGN", project, task, 0L, worker, null));
        assertNotNull(scalar(c, TASK_TRANSITION, worker, project, task, "START", 1L, null, null));
        assertNotNull(scalar(c, TASK_TRANSITION, worker, project, task, "SUBMIT", 2L, null, null));
        assertNotNull(scalar(c, TASK_TRANSITION, lead, project, task, "APPROVE", 3L, null, null));
    }

    private static void verifyReturnedHoldResume(Connection c, UUID project, UUID manager, long version)
            throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            assertEquals(version + 1, scalar(c, LIFECYCLE, manager, project, "HOLD", version,
                    "OTHER", "Pause correction workflow"));
            assertEquals(version + 2, scalar(c, LIFECYCLE, manager, project, "RESUME", version + 1,
                    null, "Resume correction workflow"));
            execute(c, "RESET ROLE");
            assertTrue(flag(c, LIFECYCLE_STATE, "RETURNED", project));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        }
    }

    private static void verifyExpandedLifecycleHistory(Connection c, UUID project) throws SQLException {
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_eligibility_blocker_history
                WHERE project_id=? AND operation_code='OPEN'
                """, project));
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_eligibility_blocker_history
                WHERE project_id=? AND operation_code='RESOLVED'
                """, project));
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_lifecycle_notification_events
                WHERE project_id=? AND event_code='PROJECT_HELD' AND severity='CRITICAL'
                """, project));
        assertTrue(flag(c, """
                SELECT count(*)=3 FROM public.project_lifecycle_notification_events
                WHERE project_id=? AND event_code='INTERIM_REVIEW_RECORDED'
                """, project));
        assertTrue(flag(c, """
                SELECT NOT has_table_privilege('epms_rbac_runtime',
                    'public.project_eligibility_blocker_history','SELECT,INSERT,UPDATE,DELETE')
                AND NOT has_table_privilege('epms_rbac_runtime',
                    'public.project_lifecycle_notification_events','SELECT,INSERT,UPDATE,DELETE')
                """));
    }

    private static long verifyInterimScenario(Connection c, UUID project, UUID manager, UUID pad,
            UUID reviewer, UUID participation, long version) throws SQLException {
        String request = (String) scalar(c, INTERIM, manager, project, "REQUEST", version,
                null, null, "Review request", null);
        assertNotNull(request);
        UUID review = id(c, "SELECT (?::jsonb->>'reviewId')::uuid", request);
        assertNull(scalar(c, INTERIM, manager, project, "ASSIGN", version + 1,
                review, participation, "Self assign", null));
        assertNotNull(scalar(c, INTERIM, pad, project, "ASSIGN", version + 1,
                review, participation, "Assign independent Team", null));
        verifyDraftFindingWorkflow(c, project, manager, reviewer, review, version + 2);
        assertNull(scalar(c, INTERIM, pad, project, "COMPLETE", version + 2,
                review, null, "Manager override", "Denied"));
        assertNotNull(scalar(c, INTERIM, reviewer, project, "COMPLETE", version + 2,
                review, null, "Independent findings", "Recommendations"));
        String history = (String) scalar(c, INTERIM, manager, project, "READ", null, review, null, null, null);
        assertTrue(history.contains("Independent findings"));
        execute(c, "RESET ROLE");
        assertTrue(flag(c, LIFECYCLE_STATE, "IN_PROGRESS", project));
        assertTrue(flag(c, """
                SELECT count(*)=3 FROM public.project_interim_review_history WHERE project_id=? AND review_id=?
                """, project, review));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        return version + 3;
    }

    private static UUID workflowId(Connection c, String result, String key) throws SQLException {
        assertNotNull(result);
        return id(c, "SELECT (?::jsonb->>?)::uuid", result, key);
    }

    private static void verifyDraftFindingWorkflow(Connection c, UUID project, UUID manager,
            UUID reviewer, UUID review, long version) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            assertNull(scalar(c, FOLLOWUP, manager, project, review, "REVISE", version,
                    null, "Unauthorized", "False findings", "False recommendation"));
            assertNotNull(scalar(c, FOLLOWUP, reviewer, project, review, "REVISE", version,
                    null, "Initial findings", "First draft", "Recommendation"));
            assertNotNull(scalar(c, FOLLOWUP, reviewer, project, review, "REVISE", version + 1,
                    null, "Evidence corrected", "Second draft", "Recommendation"));
            String history = (String) scalar(c, FOLLOWUP, manager, project, review, "READ",
                    null, null, null, null, null);
            assertTrue(history.contains("First draft"));
            assertTrue(history.contains("Second draft"));
            java.sql.Savepoint beforeCompletion = c.setSavepoint();
            try {
                SQLException rejected = assertThrows(SQLException.class, () -> scalar(c, INTERIM,
                        reviewer, project, "COMPLETE", version + 2, review, null, "Unrecorded draft",
                        "Recommendation"));
                assertEquals("23514", rejected.getSQLState());
            } finally {
                c.rollback(beforeCompletion);
                c.releaseSavepoint(beforeCompletion);
            }
            assertNotNull(scalar(c, INTERIM, reviewer, project, "COMPLETE", version + 2,
                    review, null, "Second draft", "Recommendation"));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
        }
    }

    private static void verifyFollowupWorkflow(Connection c, UUID project, UUID manager, UUID pad,
            UUID reviewer, UUID admin, long version) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            execute(c, "RESET ROLE");
            UUID review = id(c, """
                    SELECT review_id FROM public.project_interim_review_history
                    WHERE project_id=? AND operation_code='COMPLETE'
                    """, project);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            UUID clarification = workflowId(c, (String) scalar(c, FOLLOWUP, manager, project, review,
                    "CLARIFY", version, null, "Explain evidence", null, null), "eventId");
            assertNull(scalar(c, FOLLOWUP, pad, project, review, "RESPOND", version + 1,
                    clarification, "Unauthorized response", null, null));
            assertNotNull(scalar(c, FOLLOWUP, reviewer, project, review, "RESPOND", version + 1,
                    clarification, "Evidence explained", null, null));
            UUID amendment = workflowId(c, (String) scalar(c, FOLLOWUP, reviewer, project, review,
                    "PROPOSE_AMENDMENT", version + 2, null, "Additional evidence", "Revised findings",
                    "Revised recommendation"), "eventId");
            String original = (String) scalar(c, FOLLOWUP, manager, project, review, "READ",
                    null, null, null, null, null);
            assertTrue(flag(c, "SELECT ?::jsonb->'effectiveFindings'->>'findings'='Independent findings'", original));
            assertNull(scalar(c, FOLLOWUP, admin, project, review, "APPROVE_AMENDMENT", version + 3,
                    amendment, "Administrative override", null, null));
            assertNotNull(scalar(c, FOLLOWUP, reviewer, project, review, "APPROVE_AMENDMENT", version + 3,
                    amendment, "Lead approval", null, null));
            String effective = (String) scalar(c, FOLLOWUP, manager, project, review, "READ",
                    null, null, null, null, null);
            assertTrue(flag(c, "SELECT ?::jsonb->'effectiveFindings'->>'findings'='Revised findings'", effective));
            UUID escalation = workflowId(c, (String) scalar(c, FOLLOWUP, pad, project, review,
                    "ESCALATE", version + 4, null, "Management dispute", null, null), "eventId");
            assertNotNull(scalar(c, FOLLOWUP, admin, project, review, "READ", null, null, null, null, null));
            assertNotNull(scalar(c, FOLLOWUP, admin, project, review, "ACKNOWLEDGE_ESCALATION", version + 5,
                    escalation, "Escalation reviewed without overriding findings", null, null));
            execute(c, "RESET ROLE");
            assertTrue(flag(c, LIFECYCLE_STATE, "IN_PROGRESS", project));
            assertTrue(flag(c, """
                    SELECT count(*)=6 FROM public.project_interim_followup_history WHERE project_id=?
                    """, project));
            assertTrue(flag(c, """
                    SELECT count(*)=6 FROM public.project_lifecycle_notification_events
                    WHERE project_id=? AND event_code='INTERIM_REVIEW_FOLLOWUP'
                    """, project));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
        }
    }

    private static void verifyRequestAndBlockerWorkflow(Connection c, UUID project, UUID manager, UUID pad,
            UUID admin, UUID reviewer, long version) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            UUID hold = workflowId(c, (String) scalar(c, REQUEST, reviewer, project, "REQUEST", version,
                    null, "HOLD", "OTHER", "Review Team requests hold"), "requestId");
            assertNull(scalar(c, REQUEST, pad, project, "APPROVE", version + 1, hold, null, null, "Denied"));
            assertNotNull(scalar(c, REQUEST, manager, project, "APPROVE", version + 1,
                    hold, null, null, "Approved hold"));
            long afterBlockers = verifyManualBlockerWorkflow(c, project, manager, pad, admin, version + 2);
            UUID cancel = workflowId(c, (String) scalar(c, REQUEST, pad, project, "REQUEST", afterBlockers,
                    null, "CANCEL", "OTHER", "Cancellation requested"), "requestId");
            assertNull(scalar(c, REQUEST, manager, project, "APPROVE", afterBlockers + 1,
                    cancel, null, null, "Denied cancellation"));
            assertNotNull(scalar(c, REQUEST, admin, project, "REJECT", afterBlockers + 1,
                    cancel, null, null, "Continue execution"));
            UUID second = workflowId(c, (String) scalar(c, REQUEST, manager, project, "REQUEST", afterBlockers + 2,
                    null, "CANCEL", "OTHER", "Second cancellation request"), "requestId");
            assertNotNull(scalar(c, REQUEST, admin, project, "APPROVE", afterBlockers + 3,
                    second, null, null, "Authorized cancellation"));
            execute(c, "RESET ROLE");
            assertTrue(flag(c, LIFECYCLE_STATE, "CANCELLED", project));
            assertTrue(flag(c, """
                    SELECT count(*)=6 FROM public.project_lifecycle_request_history WHERE project_id=?
                    """, project));
            assertTrue(flag(c, """
                    SELECT NOT has_table_privilege('epms_rbac_runtime',
                       'public.project_interim_followup_history','SELECT,INSERT,UPDATE,DELETE')
                    AND NOT has_table_privilege('epms_rbac_runtime',
                       'public.project_lifecycle_request_history','SELECT,INSERT,UPDATE,DELETE')
                    AND NOT has_table_privilege('epms_rbac_runtime',
                       'public.project_operational_blocker_history','SELECT,INSERT,UPDATE,DELETE')
                    """));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
        }
    }

    private static long verifyManualBlockerWorkflow(Connection c, UUID project, UUID manager, UUID pad,
            UUID admin, long version) throws SQLException {
        UUID blocker = workflowId(c, (String) scalar(c, BLOCKER, pad, project, "REPORT", version,
                null, manager, "SECURITY", "CRITICAL", true, "IN_PROGRESS", "Verify security evidence",
                "Security concern", null), "blockerId");
        assertNotNull(scalar(c, BLOCKER, manager, project, "REPORT", version + 1,
                null, manager, "OPERATIONAL", "NORMAL", false, "IN_PROGRESS", "Record optional improvement",
                "Nonblocking issue", null));
        expectLifecycleConflict(c, manager, project, "RESUME", version + 2, null);
        assertNotNull(scalar(c, BLOCKER, manager, project, "BEGIN_RESOLUTION", version + 2,
                blocker, null, null, null, null, null, null, "Begin remediation", null));
        assertNotNull(scalar(c, BLOCKER, manager, project, "SUBMIT_EVIDENCE", version + 3,
                blocker, null, null, null, null, null, null, "Submit evidence", "Evidence item A"));
        assertNull(scalar(c, BLOCKER, manager, project, "VERIFY", version + 4,
                blocker, null, null, null, null, null, null, "Self verification", null));
        assertNotNull(scalar(c, BLOCKER, admin, project, "REJECT_EVIDENCE", version + 4,
                blocker, null, null, null, null, null, null, "Insufficient evidence", null));
        assertNotNull(scalar(c, BLOCKER, manager, project, "SUBMIT_EVIDENCE", version + 5,
                blocker, null, null, null, null, null, null, "Revised evidence", "Evidence item B"));
        assertNotNull(scalar(c, BLOCKER, admin, project, "VERIFY", version + 6,
                blocker, null, null, null, null, null, null, "Independent verification", null));
        String history = (String) scalar(c, BLOCKER, manager, project, "READ", null,
                blocker, null, null, null, null, null, null, null, null);
        assertTrue(history.contains("Evidence item A"));
        assertTrue(history.contains("Evidence item B"));
        assertEquals(version + 8, scalar(c, LIFECYCLE, manager, project, "RESUME", version + 7, null, "Resume"));
        return version + 8;
    }

    private static void verifyExecutingLeadershipReplacement(Connection c, UUID project, UUID securityAdmin,
            UUID development, long version) throws SQLException {
        execute(c, "RESET ROLE");
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            UUID org = id(c, "SELECT organization_id FROM public.projects WHERE project_id=?", project);
            UUID former = id(c, """
                    SELECT team_leadership_assignment_id FROM public.team_leadership_assignments
                    WHERE team_id=? AND ended_at IS NULL LIMIT 1
                    """, development);
            UUID candidate = user(c, org, "executingReplacementLead");
            EmployeeJobFixture.seed(c, candidate, "TEAM_LEAD");
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            UUID membership = id(c, "SELECT public.epms_team_command_join_member(?,?,?,?)",
                    securityAdmin, development, candidate, "Join for planned replacement");
            scalar(c, "SELECT public.epms_team_command_end_planned(?,?,?,?,?)",
                    securityAdmin, development, former, membership, "Atomic planned replacement");
            execute(c, "RESET ROLE");
            execute(c, "SET CONSTRAINTS ALL IMMEDIATE");
            assertTrue(flag(c, "SELECT public.epms_project_has_eligible_development(?)", project));
            assertTrue(flag(c, """
                    SELECT lifecycle_status_code='IN_PROGRESS' AND version=? FROM public.projects
                    WHERE project_id=?
                    """, version, project));
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.team_leadership_assignments
                    WHERE team_id=? AND user_id=? AND ended_at IS NULL
                    """, development, candidate));
            assertTrue(flag(c, """
                    SELECT count(*)=0 FROM public.project_eligibility_blocker_history
                    WHERE project_id=? AND project_version>?
                    """, project, version));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        }
    }

    private static long verifyTeamLossScenario(Connection c, UUID project, UUID manager, UUID securityAdmin,
            UUID development, long version) throws SQLException {
        verifyDeferredDevelopmentLoss(c, project, securityAdmin, development, version);
        String transition = TEAM_TRANSITION;
        assertNotNull(scalar(c, transition, securityAdmin, development, "INACTIVE", "Development loss"));
        execute(c, "RESET ROLE");
        assertTrue(flag(c, """
                SELECT lifecycle_status_code='ON_HOLD' AND resume_status_code='IN_PROGRESS' AND version=?
                FROM public.projects WHERE project_id=?
                """, version + 1, project));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        expectLifecycleConflict(c, manager, project, "RESUME", version + 1, null);
        assertNotNull(scalar(c, transition, securityAdmin, development, "ACTIVE", "Restore Team"));
        assertEquals(version + 2, scalar(c, LIFECYCLE, manager, project,
                "RESUME", version + 1, null, "Resolved"));
        return version + 2;
    }

    private static void verifyDeferredDevelopmentLoss(Connection c, UUID project, UUID securityAdmin,
            UUID development, long version) throws SQLException {
        // Disposable transaction fixture: isolate the new deferred fallback from V93's immediate path.
        execute(c, "RESET ROLE");
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            assertTrue(flag(c, "SELECT public.epms_project_has_eligible_development(?)", project));
            assertTrue(flag(c, """
                    SELECT NOT has_function_privilege('epms_rbac_runtime',
                        'public.epms_project_reconcile_development_change(text,jsonb,jsonb)','EXECUTE')
                    AND NOT has_function_privilege('epms_app',
                        'public.epms_project_reconcile_development_loss(uuid,uuid,uuid,uuid,uuid,text)','EXECUTE')
                    """));
            execute(c, "ALTER TABLE public.teams DISABLE TRIGGER trg_project_team_loss_hold");
            execute(c, "SET LOCAL ROLE epms_rbac_runtime");
            assertNotNull(scalar(c, TEAM_TRANSITION,
                    securityAdmin, development, "INACTIVE", "Deferred development loss"));
            execute(c, "RESET ROLE");
            assertTrue(flag(c, LIFECYCLE_STATE, "IN_PROGRESS", project));
            execute(c, "SET CONSTRAINTS public.trg_development_team_loss IMMEDIATE");
            assertTrue(flag(c, """
                    SELECT lifecycle_status_code='ON_HOLD' AND resume_status_code='IN_PROGRESS' AND version=?
                    FROM public.projects WHERE project_id=?
                    """, version + 1, project));
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.project_eligibility_blocker_history
                    WHERE project_id=? AND blocker_code='EXECUTION_ELIGIBILITY' AND operation_code='OPEN'
                    AND project_version=?
                    """, project, version + 1));
            assertTrue(flag(c, """
                    SELECT count(*)=1 FROM public.project_lifecycle_notification_events
                    WHERE project_id=? AND event_code='PROJECT_HELD' AND severity='CRITICAL'
                    AND project_version=?
                    """, project, version + 1));
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
            execute(c, "RESET ROLE");
        }
        assertTrue(flag(c, LIFECYCLE_STATE, "IN_PROGRESS", project));
        assertTrue(flag(c, """
                SELECT count(*)=0 FROM public.project_eligibility_blocker_history
                WHERE project_id=? AND project_version=?
                """, project, version + 1));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
    }

    private static long verifyOperationalManagementVacancy(Connection c, UUID project, UUID manager,
            UUID admin, UUID securityAdmin, UUID recovery, long version) throws SQLException {
        assertNotNull(scalar(c, DISABLE_ACCOUNT,
                securityAdmin, manager, "ACCOUNT_SECURITY", "Operational PM vacancy"));
        execute(c, "RESET ROLE");
        assertTrue(flag(c, """
                SELECT lifecycle_status_code='ON_HOLD' AND resume_status_code='IN_PROGRESS'
                 AND project_manager_user_id IS NULL AND version=? FROM public.projects WHERE project_id=?
                """, version + 2, project));
        execute(c, "SET LOCAL ROLE epms_rbac_runtime");
        assertEquals(version + 3, scalar(c, "SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)",
                admin, "APPOINT_PM", project, version + 2, recovery, "Recover vacancy"));
        assertNull(scalar(c, LIFECYCLE, manager, project, "RESUME", version + 3, null, "Denied"));
        assertEquals(version + 4, scalar(c, LIFECYCLE, recovery, project, "RESUME", version + 3, null, "Resolved"));
        return version + 4;
    }

    private static void expectLifecycleConflict(Connection c, UUID actor, UUID project,
            String operation, long version, String code) throws SQLException {
        java.sql.Savepoint checkpoint = c.setSavepoint();
        try {
            SQLException conflict = assertThrows(SQLException.class, () -> scalar(c, LIFECYCLE,
                    actor, project, operation, version, code, "Rejected"));
            assertEquals("23514", conflict.getSQLState());
        } finally {
            c.rollback(checkpoint);
            c.releaseSavepoint(checkpoint);
        }
    }

    private static void verifyManagerReplacement(Connection c, UUID org, UUID admin, UUID teamAdmin,
            UUID oldManager, UUID creator, UUID project) throws Exception {
        JdbcTemplate jdbc = runtimeJdbc();
        String replace = "SELECT public.epms_project_replace_manager(?, ?, ?, ?, ?)";
        String read = "SELECT public.epms_project_finalized_read(?, ?)";
        UUID candidate = user(c, org, "replacementManager");
        EmployeeJobFixture.seed(c, candidate, "PROJECT_MANAGER");
        UUID conflicting = user(c, org, "replacementConflict");
        EmployeeJobFixture.seed(c, conflicting, "PROJECT_MANAGER");
        UUID ineligible = user(c, org, "replacementIneligible");
        EmployeeJobFixture.seed(c, ineligible, "PROJECT_MANAGER");
        for (UUID actor : List.of(candidate, conflicting)) {
            execute(c, """
                    INSERT INTO public.security_user_roles(user_id,role_id)
                    SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                    """, actor);
        }
        UUID development = id(c, """
                SELECT team_id FROM public.project_team_participations WHERE project_id=?
                AND team_function_code='DEVELOPMENT' AND ended_at IS NULL
                """, project);
        new TeamCommandRepository(jdbc).joinMember(teamAdmin, development, conflicting, "Replacement conflict");
        long version = currentVersion(c, project);
        assertNull(jdbc.queryForObject(replace, Long.class, oldManager, project, version, candidate, "Denied"));
        assertNull(jdbc.queryForObject(replace, Long.class, teamAdmin, project, version, candidate, "Denied"));
        assertEquals(-1L, jdbc.queryForObject(replace, Long.class,
                admin, project, version, conflicting, "Conflict"));
        assertEquals(-1L, jdbc.queryForObject(replace, Long.class,
                admin, project, version, ineligible, "Ineligible"));
        assertEquals(-1L, jdbc.queryForObject(replace, Long.class,
                admin, project, version, oldManager, "Same manager"));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(replace, Long.class,
                admin, project, version, candidate, " "));
        assertEquals(version, currentVersion(c, project));
        assertTrue(flag(c, "SELECT count(*)>=3 FROM public.project_governance_denial_history "
                + "WHERE actor_user_id=? AND operation='REPLACE_PM'", admin));
        UUID previous = id(c, """
                SELECT assignment_id FROM public.project_management_assignments WHERE project_id=?
                AND ended_at IS NULL AND assignment_type='PERMANENT'
                """, project);
        Callable<Long> one = () -> jdbc.queryForObject(replace, Long.class,
                admin, project, version, candidate, "Concurrent planned handover");
        Callable<Long> two = () -> jdbc.queryForObject(replace, Long.class,
                admin, project, version, creator, "Concurrent planned handover");
        assertEquals(List.of("40001", "OK"), race(one, two));
        assertEquals(version + 1, currentVersion(c, project));
        UUID winner = id(c, "SELECT project_manager_user_id FROM public.projects WHERE project_id=?", project);
        assertTrue(List.of(candidate, creator).contains(winner));
        assertNull(jdbc.queryForObject(read, String.class, oldManager, project));
        assertNotNull(jdbc.queryForObject(read, String.class, winner, project));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_manager_replacement_history h
                JOIN public.project_management_assignments a ON a.assignment_id=h.previous_assignment_id
                JOIN public.project_management_assignments b ON b.assignment_id=h.replacement_assignment_id
                WHERE h.project_id=? AND h.actor_user_id=? AND h.project_version=? AND a.assignment_id=?
                AND a.ended_at=b.appointed_at AND a.ended_by_user_id=h.actor_user_id
                AND a.end_reason=h.reason AND b.user_id=? AND b.ended_at IS NULL
                """, project, admin, version + 1, previous, winner));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_management_assignments WHERE project_id=?
                AND assignment_type='PERMANENT' AND ended_at IS NULL
                """, project));
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_governance_denial_history
                WHERE operation='REPLACE_PM' AND actor_user_id IN (?,?)
                """, oldManager, teamAdmin));
        assertThrows(SQLException.class, () -> execute(c,
                "UPDATE public.project_manager_replacement_history SET reason='Rewrite' WHERE project_id=?", project));
        assertThrows(DataAccessException.class, () -> jdbc.update(
                "UPDATE public.project_management_assignments SET end_reason='Rewrite' WHERE assignment_id=?",
                previous));
        verifyReplacementPrivileges(c);
        verifyDraftReplacement(c, admin, oldManager, candidate, replace);
        verifyProjectAlternates(c, org, admin, oldManager, candidate);
    }

    private static final String ALTERNATES = "SELECT public.epms_project_management_alternates(?,?,?,?,?,?,?,?,?,?)";

    private static UUID alternateIncumbent(Connection c, UUID scope, String kind) throws SQLException {
        return id(c, """
                SELECT assignment_id FROM public.project_management_assignments
                WHERE ended_at IS NULL AND assignment_type='PERMANENT'
                AND ((?='PM' AND project_id=?) OR (?='PAD' AND section_id=?))
                """, kind, scope, kind, scope);
    }

    private static String readAlternates(UUID actor, UUID project, String scope) {
        return runtimeJdbc().queryForObject(ALTERNATES, String.class, actor, project, scope, "READ",
                null, null, null, null, null, null);
    }

    private static String designateAlternate(UUID admin, UUID project, String scope, long version,
            UUID incumbent, int priority, UUID target) {
        return runtimeJdbc().queryForObject(ALTERNATES, String.class, admin, project, scope, "DESIGNATE",
                version, incumbent, priority, target, null, "Emergency preparation");
    }

    private static String removeAlternate(UUID admin, UUID project, String scope, long version,
            UUID incumbent, int priority, UUID slot) {
        return runtimeJdbc().queryForObject(ALTERNATES, String.class, admin, project, scope, "REMOVE",
                version, incumbent, priority, null, slot, "Designation withdrawn");
    }

    private static UUID alternateSlot(Connection c, UUID target) throws SQLException {
        return id(c, """
                SELECT assignment_id FROM public.project_management_assignments
                WHERE user_id=? AND assignment_type='ALTERNATE' AND ended_at IS NULL
                """, target);
    }

    private static void verifyProjectAlternates(Connection c, UUID org, UUID admin, UUID manager,
            UUID replacement) throws SQLException {
        JdbcTemplate jdbc = runtimeJdbc();
        UUID project = jdbc.queryForObject("SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)",
                UUID.class, manager, "CREATE", null, null, "Dormant PM fixture", null, null, null, null);
        assertNotNull(project);
        assertEquals(1L, jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)",
                Long.class, admin, "APPOINT_PM", project, 0L, manager, "Initial"));
        UUID incumbent = alternateIncumbent(c, project, "PM");
        UUID candidate = user(c, org, "dormantPmCandidate");
        EmployeeJobFixture.seed(c, candidate, "PROJECT_MANAGER");
        UUID ineligible = user(c, org, "dormantPmIneligible");
        EmployeeJobFixture.seed(c, ineligible, "PROJECT_MANAGER");
        execute(c, """
                INSERT INTO public.security_user_roles(user_id,role_id)
                SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                """, candidate);
        assertNull(readAlternates(candidate, project, "PM"));
        assertNull(designateAlternate(candidate, project, "PM", 1L, incumbent, 1, ineligible));
        assertEquals("B5_CONFLICT", designateAlternate(admin, project, "PM", 1L, incumbent, 1, ineligible));
        assertThrows(DataAccessException.class,
                () -> designateAlternate(admin, project, "PM", 1L, incumbent, 3, candidate));
        assertTrue(designateAlternate(admin, project, "PM", 1L, incumbent, 1, candidate)
                .contains(candidate.toString()));
        UUID slot = alternateSlot(c, candidate);
        assertTrue(flag(c, "SELECT NOT public.epms_project_effective_pm(?,?,'PROJECT_UPDATE')", candidate, project));
        assertNull(jdbc.queryForObject("SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)",
                UUID.class, candidate, "READ", project, null, null, null, null, null, null));
        assertThrows(DataAccessException.class,
                () -> designateAlternate(admin, project, "PM", 1L, incumbent, 2, replacement));
        assertEquals("B5_CONFLICT", designateAlternate(admin, project, "PM", 2L, incumbent, 2, candidate));
        assertTrue(flag(c, "SELECT count(*)>=2 FROM public.project_governance_denial_history "
                + "WHERE actor_user_id=? AND operation='ALTERNATE_CHANGE'", admin));
        assertEquals(3L, jdbc.queryForObject("SELECT public.epms_project_replace_manager(?,?,?,?,?)",
                Long.class, admin, project, 2L, replacement, "Ordinary planned replacement"));
        assertEquals(slot, alternateSlot(c, candidate));
        UUID next = alternateIncumbent(c, project, "PM");
        assertThrows(DataAccessException.class,
                () -> removeAlternate(admin, project, "PM", 3L, incumbent, 1, slot));
        assertTrue(removeAlternate(admin, project, "PM", 3L, next, 1, slot).contains("[]"));
        verifyAlternateHistory(c, slot, admin);
    }

    private static void verifyPadAlternates(Connection c, UUID org, UUID admin, UUID outsider,
            UUID project, UUID other, UUID section) throws SQLException {
        UUID candidate = user(c, org, "dormantPadCandidate");
        EmployeeJobFixture.seed(c, candidate, "PAD_MANAGER");
        UUID second = user(c, org, "dormantPadSecond");
        EmployeeJobFixture.seed(c, second, "PAD_MANAGER");
        UUID incumbent = alternateIncumbent(c, section, "PAD");
        long version = currentVersion(c, project);
        long otherVersion = currentVersion(c, other);
        assertNull(readAlternates(outsider, project, "PAD"));
        assertTrue(designateAlternate(admin, project, "PAD", version, incumbent, 1, candidate)
                .contains(candidate.toString()));
        UUID slot = alternateSlot(c, candidate);
        assertTrue(readAlternates(admin, other, "PAD").contains(slot.toString()));
        assertThrows(DataAccessException.class,
                () -> designateAlternate(admin, other, "PAD", otherVersion, incumbent, 1, second));
        assertTrue(designateAlternate(admin, other, "PAD", otherVersion, incumbent, 2, second)
                .contains(second.toString()));
        assertTrue(flag(c, """
                SELECT NOT public.epms_project_pad_has_authority(?,?,'PROJECT_PAD_OVERSIGHT_READ')
                AND NOT EXISTS (SELECT 1 FROM public.project_pad_role_grant_provenance
                 WHERE management_assignment_id=?)
                """, candidate, section, slot));
        assertTrue(removeAlternate(admin, project, "PAD", version + 1, incumbent, 1, slot)
                .contains(second.toString()));
        verifyAlternateHistory(c, slot, admin);
        UUID secondSlot = alternateSlot(c, second);
        assertTrue(removeAlternate(admin, other, "PAD", otherVersion + 1, incumbent, 2, secondSlot)
                .contains("[]"));
        verifyAlternateHistory(c, secondSlot, admin);
    }

    private static void verifyAlternateHistory(Connection c, UUID slot, UUID admin) throws SQLException {
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_management_alternate_history h
                JOIN public.project_management_assignments m ON m.assignment_id=h.assignment_id
                WHERE h.assignment_id=? AND h.actor_user_id=? AND m.ended_at IS NOT NULL
                """, slot, admin));
        assertThrows(SQLException.class, () -> execute(c,
                "UPDATE public.project_management_alternate_history SET reason='Rewrite' WHERE FALSE"));
        assertThrows(DataAccessException.class, () -> runtimeJdbc().update(
                "UPDATE public.project_management_assignments SET end_reason='Rewrite' WHERE assignment_id=?", slot));
    }

    private static void verifyReplacementPrivileges(Connection c) throws SQLException {
        assertTrue(flag(c, """
                SELECT pg_get_userbyid(proowner)='epms_rbac_function_owner' AND prosecdef
                AND proconfig=ARRAY['search_path=pg_catalog']
                FROM pg_proc WHERE oid='public.epms_project_replace_manager(uuid,uuid,bigint,uuid,text)'::regprocedure
                """));
        assertTrue(flag(c, """
                SELECT has_function_privilege('epms_rbac_runtime',
                 'public.epms_project_replace_manager(uuid,uuid,bigint,uuid,text)','EXECUTE')
                AND NOT has_function_privilege('epms_app',
                 'public.epms_project_replace_manager(uuid,uuid,bigint,uuid,text)','EXECUTE')
                AND NOT has_function_privilege('epms_bootstrap_runtime',
                 'public.epms_project_replace_manager(uuid,uuid,bigint,uuid,text)','EXECUTE')
                AND NOT has_column_privilege('epms_rbac_runtime',
                 'public.project_management_assignments','ended_at','UPDATE')
                AND NOT has_table_privilege('epms_rbac_runtime',
                 'public.project_manager_replacement_history','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
                """));
    }

    private static void verifyDraftReplacement(Connection c, UUID admin, UUID oldManager, UUID candidate,
            String replace) throws SQLException {
        JdbcTemplate jdbc = runtimeJdbc();
        String draft = "SELECT project_id FROM public.epms_project_draft(?, ?, ?, ?, ?, ?, ?, ?, ?)";
        UUID pending = jdbc.queryForObject(draft, UUID.class, oldManager, "CREATE", null, null,
                "Manager replacement draft", null, null, null, null);
        assertNotNull(pending);
        assertEquals(1L, jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?, ?, ?, ?, ?, ?)",
                Long.class, admin, "APPOINT_PM", pending, 0L, oldManager, "Initial"));
        assertEquals(2L, jdbc.queryForObject(replace, Long.class,
                admin, pending, 1L, candidate, "Planned draft handover"));
        assertNull(jdbc.queryForObject(draft, UUID.class, oldManager, "READ", pending, null,
                null, null, null, null, null));
        assertEquals(pending, jdbc.queryForObject(draft, UUID.class, candidate, "READ", pending, null,
                null, null, null, null, null));
        assertTrue(flag(c, """
                SELECT setup_status_code='PENDING_SETUP' AND lifecycle_status_code IS NULL AND version=2
                FROM public.projects WHERE project_id=?
                """, pending));
    }

    private static void verifyOperationalEvidence(Connection c, UUID manager, UUID outsider, UUID project,
            long version) throws SQLException {
        JdbcTemplate jdbc = runtimeJdbc();
        String read = "SELECT public.epms_project_finalized_read(?,?)";
        assertNull(jdbc.queryForObject(read, String.class, outsider, project));
        assertTrue(jdbc.queryForObject(read, String.class, manager, project).contains("PLANNED"));
        UUID criterion = id(c, "SELECT criterion_id FROM public.project_acceptance_criteria WHERE project_id=?",
                project);
        UUID recorder = id(c, """
                SELECT recorder_user_id FROM public.project_external_acceptance_evidence WHERE project_id=?
                ORDER BY project_version DESC LIMIT 1
                """, project);
        assertNotNull(jdbc.queryForObject("SELECT public.epms_project_record_external_evidence(?,?,?,?,?,?,?)",
                String.class, recorder, project, version, criterion, 2L, "External customer", "Operational reference"));
        assertEquals(version + 1, currentVersion(c, project));
        assertTrue(flag(c, "SELECT lifecycle_status_code='PLANNED' FROM public.projects WHERE project_id=?", project));
        assertEquals(version + 2, jdbc.queryForObject(SCHEDULE_VERSION, Long.class, manager, "SAVE", project,
                version + 1, null, "OBJECTIVE", "Operational objective", null, null, false));
    }

    private static void verifyFinalizationRechecksTeamAuthority(Connection c, UUID teamAdmin,
            UUID manager, UUID project, UUID returned) throws SQLException {
        TeamCommandRepository teams = new TeamCommandRepository(runtimeJdbc());
        long version = currentVersion(c, project);
        teams.transition(teamAdmin, returned, "INACTIVE", "Readiness test");
        String report = readiness(manager, project);
        assertTrue(report.contains("INELIGIBLE_TEAM_ALLOCATION"));
        assertTrue(report.contains("RETURN_ASSESSMENT_TEAM_REQUIRED"));
        assertEquals(version, currentVersion(c, project));
        assertThrows(DataAccessException.class, () -> runtimeJdbc().queryForObject(PUBLICATION, String.class,
                manager, "FINALIZE", project, version));
        teams.transition(teamAdmin, returned, "ACTIVE", "Restore eligible Team");
        UUID development = id(c, """
                SELECT team_id FROM public.project_team_participations
                WHERE project_id=? AND team_function_code='DEVELOPMENT' AND ended_at IS NULL
                """, project);
        UUID reviewer = id(c, """
                SELECT l.user_id FROM public.project_team_participations p
                JOIN public.team_leadership_assignments l ON l.team_id=p.team_id AND l.ended_at IS NULL
                WHERE p.project_id=? AND p.team_function_code='REVIEW' AND p.ended_at IS NULL
                """, project);
        // V83 rejects the conflicting membership before publication can encounter it.
        DataAccessException conflict = assertThrows(DataAccessException.class,
                () -> teams.joinMember(teamAdmin, development, reviewer, "Conflict fixture"));
        Throwable cause = conflict.getMostSpecificCause();
        assertTrue(cause instanceof SQLException);
        assertEquals("23514", ((SQLException) cause).getSQLState());
        assertTrue(flag(c, """
                SELECT NOT EXISTS (SELECT 1 FROM public.team_memberships
                    WHERE team_id=? AND user_id=? AND left_at IS NULL)
                """, development, reviewer));
        assertTrue(readiness(manager, project).contains("\"ready\": true"));
        assertEquals(version, currentVersion(c, project));
    }

    private static void verifyFinalizationHistory(Connection c, UUID manager, UUID project, long version)
            throws SQLException {
        assertTrue(flag(c, """
                SELECT setup_status_code='FINALIZED' AND lifecycle_status_code='PLANNED'
                AND version=? AND updated_by_user_id=? FROM public.projects WHERE project_id=?
                """, version + 1, manager, project));
        assertTrue(flag(c, """
                SELECT count(*)=1 AND bool_and(f.previous_version=? AND f.project_version=?
                    AND f.actor_user_id=? AND f.readiness->>'ready'='true'
                    AND f.readiness->>'setupStatus'='PENDING_SETUP'
                    AND h.previous_status_code IS NULL AND h.new_status_code='PLANNED'
                    AND h.changed_by_user_id=f.actor_user_id AND h.changed_at=f.occurred_at)
                FROM public.project_finalization_history f JOIN public.project_status_history h USING(project_id)
                WHERE f.project_id=?
                """, version, version + 1, manager, project));
        assertThrows(SQLException.class, () -> execute(c,
                "UPDATE public.project_finalization_history SET readiness=readiness WHERE project_id=?", project));
        assertThrows(SQLException.class, () -> execute(c,
                "DELETE FROM public.project_status_history WHERE project_id=?", project));
        assertThrows(SQLException.class, () -> execute(c,
                "UPDATE public.projects SET lifecycle_status_code='IN_PROGRESS' WHERE project_id=?", project));
        execute(c, "SET ROLE epms_rbac_function_owner");
        try {
            SQLException denied = assertThrows(SQLException.class, () -> execute(c,
                    "UPDATE public.projects SET lifecycle_status_code='IN_PROGRESS' WHERE project_id=?", project));
            assertEquals("23514", denied.getSQLState());
        } finally {
            execute(c, "RESET ROLE");
        }
        assertEquals(version + 1, currentVersion(c, project));
        assertTrue(flag(c, """
                SELECT lifecycle_status_code='PLANNED' AND resume_status_code IS NULL
                FROM public.projects WHERE project_id=?
                """, project));
        assertTrue(flag(c, "SELECT count(*)=1 FROM public.project_status_history WHERE project_id=?", project));
        assertTrue(flag(c, """
                SELECT has_function_privilege('epms_rbac_runtime','public.epms_project_publish(uuid,text,uuid,bigint)','EXECUTE')
                 AND NOT has_function_privilege('epms_app','public.epms_project_publish(uuid,text,uuid,bigint)','EXECUTE')
                 AND NOT has_function_privilege('epms_bootstrap_runtime','public.epms_project_publish(uuid,text,uuid,bigint)','EXECUTE')
                 AND NOT has_table_privilege('epms_rbac_runtime','public.project_finalization_history','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
                 AND NOT has_column_privilege('epms_rbac_runtime','public.projects','setup_status_code','UPDATE')
                """));
    }

    private static void verifyReconciliationSample(Connection c, UUID teamAdmin, UUID manager, UUID project,
            UUID criterion, UUID team, UUID verifier) throws SQLException {
        JdbcTemplate jdbc = runtimeJdbc();
        TeamCommandRepository teams = new TeamCommandRepository(jdbc);
        long version = currentVersion(c, project);
        long started = System.nanoTime();
        for (int index = 0; index < 32; index++) {
            assertEquals(++version, jdbc.queryForObject(ACCEPTANCE, Long.class, verifier,
                    "VERIFICATION", project, version - 1, criterion, 2L, true, "Scale fixture"));
        }
        long writes = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - started);
        UUID membership = id(c, "SELECT team_membership_id FROM public.team_memberships"
                + " WHERE team_id=? AND user_id=? AND left_at IS NULL", team, verifier);
        started = System.nanoTime();
        teams.leaveMember(teamAdmin, team, membership, "ADMINISTRATIVE", "OTHER", "Scale fixture removal");
        long removal = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - started);
        assertEquals(version, currentVersion(c, project));
        assertEquals("AGREED/PENDING", criterionStatus(manager, project));
        assertTrue(flag(c, """
                SELECT count(*)=32 FROM public.project_acceptance_decision_history h
                JOIN public.project_acceptance_invalidation_history i ON i.decision_event_id=h.event_id
                WHERE h.project_id=? AND h.actor_user_id=? AND h.reason='Scale fixture'
                AND i.cause='DELIVERY_VERIFIER_ELIGIBILITY_LOST'
                """, project, verifier));
        teams.joinMember(teamAdmin, team, verifier, "Scale fixture restore");
        assertEquals("AGREED/PENDING", criterionStatus(manager, project));
        assertEquals(version + 1, jdbc.queryForObject(ACCEPTANCE, Long.class, verifier,
                "VERIFICATION", project, version, criterion, 2L, true, "Fresh scale verification"));
        assertEquals("AGREED/VERIFIED", criterionStatus(manager, project));
        System.out.printf("B4_SAMPLE decisions=32 write_ms=%d removal_ms=%d%n", writes, removal);
    }

    private static UUID recordRaceEvidence(Connection c, UUID actor, UUID project, UUID criterion,
            String reference) throws SQLException {
        assertNotNull(runtimeJdbc().queryForObject(B4_RECORD, String.class, actor, project,
                currentVersion(c, project), criterion, 2L, "Race customer", reference));
        return id(c, "SELECT evidence_id FROM public.project_external_acceptance_evidence"
                + " WHERE project_id=? ORDER BY project_version DESC LIMIT 1", project);
    }

    private static void verifyEvidenceRaces(Connection c, UUID organizationId, UUID teamAdmin, UUID project)
            throws Exception {
        UUID criterion = id(c, "SELECT criterion_id FROM public.project_acceptance_criteria WHERE project_id=?",
                project);
        UUID team = id(c, "SELECT team_id FROM public.project_team_participations"
                + " WHERE project_id=? AND team_function_code='DELIVERY' AND ended_at IS NULL", project);
        TeamCommandRepository teams = new TeamCommandRepository(runtimeJdbc());
        UUID recorder = acceptanceMember(c, organizationId, "raceEvidenceRecorder");
        UUID reviewer = acceptanceMember(c, organizationId, "raceEvidenceReviewer");
        UUID membership = teams.joinMember(teamAdmin, team, recorder, "Race recorder");
        teams.joinMember(teamAdmin, team, reviewer, "Race reviewer");
        UUID evidence = recordRaceEvidence(c, recorder, project, criterion, "Race original");
        UUID replacement = recordRaceEvidence(c, recorder, project, criterion, "Race replacement");
        long version = currentVersion(c, project);
        JdbcTemplate jdbc = runtimeJdbc();
        List<String> result = race(
                () -> { assertNotNull(jdbc.queryForObject(B4_ACTION, String.class, reviewer,
                        "EXTERNAL_EVIDENCE_REVIEW", project, criterion, evidence, version, 2L, true, null, "Race"));
                    return true; },
                () -> { assertNotNull(jdbc.queryForObject(B4_ACTION, String.class, recorder,
                        "EXTERNAL_EVIDENCE_SUPERSEDE", project, criterion, evidence, version, 2L, null,
                        replacement, "Race")); return true; });
        assertEquals(List.of("40001", "OK"), result);
        assertEquals(version + 1, currentVersion(c, project));
        assertTrue(flag(c, "SELECT (SELECT count(*) FROM public.project_external_evidence_review WHERE evidence_id=?)"
                + " + (SELECT count(*) FROM public.project_external_evidence_supersession WHERE evidence_id=?)=1",
                evidence, evidence));
        verifyEvidenceAuthorityRace(c, teamAdmin, project, criterion, team, recorder, membership);
    }

    private static void verifyEvidenceAuthorityRace(Connection c, UUID teamAdmin, UUID project, UUID criterion,
            UUID team, UUID recorder, UUID membership) throws Exception {
        JdbcTemplate jdbc = runtimeJdbc();
        TeamCommandRepository teams = new TeamCommandRepository(jdbc);
        long version = currentVersion(c, project);
        var recorded = new java.util.concurrent.atomic.AtomicBoolean();
        assertEquals(List.of("OK", "OK"), race(
                () -> { recorded.set(jdbc.queryForObject(B4_RECORD, String.class, recorder, project,
                        version, criterion, 2L, "Race customer", "Authority race") != null); return true; },
                () -> { teams.leaveMember(teamAdmin, team, membership, "ADMINISTRATIVE", "OTHER",
                        "Concurrent authority loss"); return true; }));
        assertEquals(version + (recorded.get() ? 1 : 0), currentVersion(c, project));
        assertTrue(flag(c, "SELECT count(*)=? FROM public.project_external_acceptance_evidence"
                + " WHERE project_id=? AND evidence_reference='Authority race'", recorded.get() ? 1 : 0, project));
        assertNull(jdbc.queryForObject(B4_RECORD, String.class, recorder, project, currentVersion(c, project),
                criterion, 2L, "Race customer", "Denied after loss"));
        teams.joinMember(teamAdmin, team, recorder, "Race restoration");
        assertNotNull(jdbc.queryForObject(B4_RECORD, String.class, recorder, project, currentVersion(c, project),
                criterion, 2L, "Race customer", "Fresh authorized evidence"));
        System.out.println("B4_EVIDENCE_RACES completed");
    }

    private static final String EMERGENCY = "SELECT public.epms_project_emergency_succession(?,?,?,?,?,?)";

    private static void verifyEmergencySuccession(Connection c, UUID org, UUID admin, UUID securityAdmin)
            throws Exception {
        UUID manager = user(c, org, "emergencyManager");
        EmployeeJobFixture.seed(c, manager, "PROJECT_MANAGER");
        UUID first = user(c, org, "emergencyFirst");
        EmployeeJobFixture.seed(c, first, "PROJECT_MANAGER");
        UUID second = user(c, org, "emergencySecond");
        EmployeeJobFixture.seed(c, second, "PROJECT_MANAGER");
        for (UUID actor : List.of(manager, first, second)) {
            execute(c, """
                    INSERT INTO public.security_user_roles(user_id,role_id)
                    SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                    """, actor);
        }
        JdbcTemplate jdbc = runtimeJdbc();
        UUID project = jdbc.queryForObject("SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)",
                UUID.class, manager, "CREATE", null, null, "Emergency succession fixture", null, null, null, null);
        assertNotNull(project);
        assertEquals(1L, jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)",
                Long.class, admin, "APPOINT_PM", project, 0L, manager, "Initial"));
        UUID incumbent = alternateIncumbent(c, project, "PM");
        assertNotNull(designateAlternate(admin, project, "PM", 1L, incumbent, 1, first));
        assertNotNull(designateAlternate(admin, project, "PM", 2L, incumbent, 2, second));
        UUID slot = alternateSlot(c, second);
        assertNull(jdbc.queryForObject(EMERGENCY, String.class, second, project, "PM", 3L, incumbent, "Denied"));
        assertEquals("B5_CONFLICT", jdbc.queryForObject(EMERGENCY, String.class,
                admin, project, "PM", 3L, incumbent, "Healthy manager"));
        assertTrue(flag(c, "SELECT count(*)>=1 FROM public.project_governance_denial_history "
                + "WHERE actor_user_id=? AND operation='EMERGENCY_SUCCESSION'", admin));
        UUID firstSlot = alternateSlot(c, first);
        revokeManagementRole(c, securityAdmin, first, "PROJECT_MANAGER");
        assertTrue(flag(c, "SELECT ended_at IS NULL FROM public.project_management_assignments "
                + "WHERE assignment_id=?", firstSlot));
        assertTrue(flag(c, "SELECT NOT public.epms_project_alternate_eligible(?,?,'PM',?)",
                org, project, first));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_alternate_eligibility_events
                WHERE assignment_id=? AND event_code='INELIGIBLE' AND severity='HIGH' AND eligible_count=1
                """, firstSlot));
        assertTrue(flag(c, "SELECT NOT public.epms_project_effective_pm(?,?,'PROJECT_UPDATE')", second, project));
        revokeManagementRole(c, securityAdmin, manager, "PROJECT_MANAGER");
        assertTrue(flag(c, "SELECT outcome='SUCCESSION' FROM public.project_management_revocation_history "
                + "WHERE assignment_id=? AND actor_user_id=?", incumbent, securityAdmin));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(EMERGENCY, String.class,
                admin, project, "PM", 3L, incumbent, "Stale succession"));
        UUID acting = verifyActingHistory(c, project, incumbent, slot, second, 2);
        assertTrue(flag(c, "SELECT ended_at IS NULL FROM public.project_management_assignments "
                + "WHERE assignment_id=?", firstSlot));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_alternate_eligibility_events
                WHERE assignment_id=? AND event_code='COVERAGE_CHANGED'
                 AND severity='CRITICAL' AND eligible_count=0
                """, firstSlot));
        assertTrue(flag(c, "SELECT public.epms_project_effective_pm(?,?,'PROJECT_UPDATE')", second, project));
        assertTrue(flag(c, "SELECT NOT public.epms_project_effective_pm(?,?,'PROJECT_UPDATE')", manager, project));
        assertTrue(readAlternates(admin, project, "PM").contains(acting.toString()));
        long latest = currentVersion(c, project);
        assertEquals(latest + 1, jdbc.queryForObject("SELECT public.epms_project_replace_manager(?,?,?,?,?)",
                Long.class, admin, project, latest, second, "Confirm acting manager permanently"));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_management_assignments WHERE project_id=? AND user_id=?
                 AND assignment_type='PERMANENT' AND ended_at IS NULL
                """, project, second));
        verifyEmergencyPad(c, org, admin, securityAdmin, project, second);
    }

    private static void verifyChangedAlternateEligibility(Connection c, UUID org, UUID admin, UUID securityAdmin)
            throws SQLException {
        UUID incumbentUser = user(c, org, "changedEligibilityManager");
        EmployeeJobFixture.seed(c, incumbentUser, "PROJECT_MANAGER");
        UUID first = user(c, org, "changedEligibilityFirst");
        EmployeeJobFixture.seed(c, first, "PROJECT_MANAGER");
        UUID second = user(c, org, "changedEligibilitySecond");
        EmployeeJobFixture.seed(c, second, "PROJECT_MANAGER");
        for (UUID actor : List.of(incumbentUser, first, second)) {
            execute(c, """
                    INSERT INTO public.security_user_roles(user_id,role_id)
                    SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                    """, actor);
        }
        JdbcTemplate jdbc = runtimeJdbc();
        UUID project = jdbc.queryForObject("SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)",
                UUID.class, incumbentUser, "CREATE", null, null, "Changed successor eligibility", null, null, null, null);
        String initial = "SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)";
        assertEquals(1L, jdbc.queryForObject(initial, Long.class, admin, "APPOINT_PM", project, 0L,
                incumbentUser, "Initial"));
        UUID incumbent = alternateIncumbent(c, project, "PM");
        assertNotNull(designateAlternate(admin, project, "PM", 1L, incumbent, 1, first));
        assertNotNull(designateAlternate(admin, project, "PM", 2L, incumbent, 2, second));
        verifyDormantAlternateAlerts(c, securityAdmin, first);
        UUID section = id(c, """
                SELECT section_id FROM public.project_organizational_sections
                WHERE organization_id=? AND operational_function_code='PROJECT_MANAGEMENT'
                """, org);
        UUID team = changeTeamFixture(c, org, admin, securityAdmin, section, "Succession Eligibility Builders");
        assertEquals(4L, jdbc.queryForObject(initial, Long.class, incumbentUser, "ALLOCATE_TEAM", project, 3L,
                team, "Development assignment"));
        new TeamCommandRepository(jdbc).joinMember(securityAdmin, team, first, "Dormant alternate joins Development");
        assertTrue(flag(c, "SELECT NOT public.epms_project_alternate_eligible(?,?,'PM',?)", org, project, first));
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_alternate_eligibility_events e
                JOIN public.project_management_assignments a USING(assignment_id)
                WHERE a.user_id=? AND a.ended_at IS NULL AND e.event_code='INELIGIBLE'
                AND e.severity='HIGH' AND e.eligible_count=1
                """, first));
        assertTrue(flag(c, "SELECT NOT public.epms_project_effective_pm(?,?,'PROJECT_UPDATE')", first, project));
        UUID slot = alternateSlot(c, second);
        revokeManagementRole(c, securityAdmin, incumbentUser, "PROJECT_MANAGER");
        verifyActingHistory(c, project, incumbent, slot, second, 2);
        assertTrue(flag(c, """
                SELECT NOT public.epms_project_effective_pm(?,?,'PROJECT_UPDATE')
                AND public.epms_project_effective_pm(?,?,'PROJECT_UPDATE')
                """, first, project, second, project));
        assertTrue(flag(c, "SELECT NOT public.epms_project_conflict_exists(?,?,NULL)", org, project));
    }

    private static void verifyDormantAlternateAlerts(Connection c, UUID securityAdmin, UUID alternate)
            throws SQLException {
        UUID slot = alternateSlot(c, alternate);
        revokeManagementRole(c, securityAdmin, alternate, "PROJECT_MANAGER");
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_alternate_eligibility_events e
                JOIN public.project_management_assignments a USING(assignment_id)
                WHERE a.assignment_id=? AND a.ended_at IS NULL AND e.event_code='INELIGIBLE'
                 AND e.severity='HIGH' AND e.eligible_count=1
                """, slot));
        assertNotNull(runtimeJdbc().queryForObject("SELECT public.epms_rbac_assign_role(?,?,?,?)", UUID.class,
                securityAdmin, alternate, "PROJECT_MANAGER", "Restore dormant alternate eligibility"));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_alternate_eligibility_events
                WHERE assignment_id=? AND event_code='RESTORED' AND eligible_count=2
                """, slot));
        assertTrue(flag(c, """
                SELECT NOT has_table_privilege('epms_rbac_runtime',
                    'public.project_alternate_eligibility_events','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
                 AND NOT has_function_privilege('epms_app',
                    'public.epms_project_record_alternate_eligibility(uuid,text,uuid)','EXECUTE')
                """));
        assertThrows(SQLException.class, () -> execute(c,
                "UPDATE public.project_alternate_eligibility_events SET eligible_count=0 WHERE FALSE"));
    }

    private static void revokeManagementRole(Connection c, UUID actor, UUID target, String role) throws SQLException {
        UUID grant = id(c, """
                SELECT a.assignment_id FROM public.security_user_roles a JOIN public.security_roles r USING(role_id)
                WHERE a.user_id=? AND r.code=? AND a.revoked_at IS NULL
                """, target, role);
        assertEquals(grant, runtimeJdbc().queryForObject("SELECT public.epms_rbac_revoke_role(?,?,?)", UUID.class,
                actor, grant, "Emergency acceptance role loss"));
    }

    private static UUID verifyActingHistory(Connection c, UUID project, UUID incumbent, UUID slot,
            UUID successor, int priority) throws SQLException {
        UUID acting = id(c, """
                SELECT h.acting_assignment_id FROM public.project_management_succession_history h
                JOIN public.project_management_assignments a ON a.assignment_id=h.incumbent_assignment_id
                JOIN public.project_management_assignments b ON b.assignment_id=h.alternate_assignment_id
                JOIN public.project_management_assignments m ON m.assignment_id=h.acting_assignment_id
                WHERE h.context_project_id=? AND h.incumbent_assignment_id=? AND h.alternate_assignment_id=?
                AND h.alternate_priority=? AND b.user_id=? AND m.user_id=b.user_id AND m.assignment_type='ACTING'
                AND a.ended_at=m.appointed_at AND b.ended_at=m.appointed_at AND m.ended_at IS NULL
                """, project, incumbent, slot, priority, successor);
        assertThrows(SQLException.class, () -> execute(c,
                "UPDATE public.project_management_succession_history SET reason='Rewrite' WHERE FALSE"));
        assertTrue(flag(c, """
                SELECT NOT has_table_privilege('epms_rbac_runtime',
                 'public.project_management_succession_history','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
                 AND NOT has_function_privilege('epms_app',
                 'public.epms_project_emergency_succession(uuid,uuid,text,bigint,uuid,text)','EXECUTE')
                """));
        return acting;
    }

    private static void verifyEmergencyPad(Connection c, UUID org, UUID admin, UUID securityAdmin,
            UUID project, UUID manager) throws Exception {
        JdbcTemplate jdbc = runtimeJdbc();
        UUID section = id(c, """
                SELECT section_id FROM public.project_organizational_sections WHERE organization_id=?
                 AND operational_function_code='PROJECT_ASSURANCE_DELIVERY'
                """, org);
        UUID incumbent = alternateIncumbent(c, section, "PAD");
        UUID previous = id(c, "SELECT user_id FROM public.project_management_assignments WHERE assignment_id=?",
                incumbent);
        UUID successor = user(c, org, "emergencyPadSuccessor");
        EmployeeJobFixture.seed(c, successor, "PAD_MANAGER");
        long version = currentVersion(c, project);
        assertNotNull(designateAlternate(admin, project, "PAD", version, incumbent, 1, successor));
        UUID slot = alternateSlot(c, successor);
        UUID other = jdbc.queryForObject("SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)",
                UUID.class, manager, "CREATE", null, null, "Emergency PAD second context", null, null, null, null);
        assertNotNull(other);
        revokeManagementRole(c, securityAdmin, previous, "PROJECT_ASSURANCE_DELIVERY_MANAGER");
        assertTrue(flag(c, "SELECT outcome='SUCCESSION' FROM public.project_management_revocation_history "
                + "WHERE assignment_id=? AND actor_user_id=?", incumbent, securityAdmin));
        UUID context = id(c, """
                SELECT context_project_id FROM public.project_management_succession_history
                 WHERE incumbent_assignment_id=?
                """, incumbent);
        UUID acting = verifyActingHistory(c, context, incumbent, slot, successor, 1);
        assertTrue(flag(c, """
                SELECT public.epms_project_pad_has_authority(?,?,'PROJECT_PAD_OVERSIGHT_READ')
                 AND NOT public.epms_project_pad_has_authority(?,?,'PROJECT_PAD_OVERSIGHT_READ')
                 AND EXISTS (SELECT 1 FROM public.project_pad_role_grant_provenance g
                  JOIN public.security_user_roles a ON a.assignment_id=g.role_assignment_id
                  WHERE g.management_assignment_id=? AND a.user_id=? AND a.revoked_at IS NULL)
                """, successor, section, previous, section, acting, successor));
        assertTrue(jdbc.queryForObject("SELECT public.epms_project_read_pad_appointment(?,?)", String.class,
                admin, other).contains(acting.toString()));
        long latest = currentVersion(c, other);
        assertEquals(latest + 1, jdbc.queryForObject("SELECT public.epms_project_replace_pad_manager(?,?,?,?,?,?)",
                Long.class, admin, other, latest, acting, successor, "Confirm acting PAD Manager"));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_management_assignments WHERE section_id=? AND user_id=?
                 AND assignment_type='PERMANENT' AND ended_at IS NULL
                """, section, successor));
    }

    private static void verifySecurityVacancies(Connection c, UUID org, UUID admin, UUID securityAdmin)
            throws SQLException {
        JdbcTemplate jdbc = runtimeJdbc();
        String draft = "SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)";
        String appoint = "SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)";
        UUID incumbent = user(c, org, "vacancyIncumbent");
        EmployeeJobFixture.seed(c, incumbent, "PROJECT_MANAGER");
        UUID candidate = user(c, org, "vacancyRecovery");
        EmployeeJobFixture.seed(c, candidate, "PROJECT_MANAGER");
        UUID dormant = user(c, org, "vacancyDormant");
        EmployeeJobFixture.seed(c, dormant, "PROJECT_MANAGER");
        for (UUID actor : List.of(incumbent, candidate, dormant)) {
            execute(c, """
                    INSERT INTO public.security_user_roles(user_id,role_id)
                    SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                    """, actor);
        }
        UUID project = jdbc.queryForObject(draft, UUID.class, incumbent, "CREATE", null, null,
                "Security vacancy fixture", null, null, null, null);
        assertNotNull(project);
        assertEquals(1L, jdbc.queryForObject(appoint, Long.class, admin, "APPOINT_PM", project, 0L,
                incumbent, "Initial appointment"));
        UUID assignment = alternateIncumbent(c, project, "PM");
        assertNotNull(designateAlternate(admin, project, "PM", 1L, assignment, 1, dormant));
        UUID dormantSlot = alternateSlot(c, dormant);
        revokeManagementRole(c, securityAdmin, dormant, "PROJECT_MANAGER");
        assertNotNull(jdbc.queryForObject(DISABLE_ACCOUNT, UUID.class,
                securityAdmin, incumbent, "ACCOUNT_SECURITY", "Security vacancy"));
        assertTrue(flag(c, """
                SELECT ended_at IS NULL FROM public.project_management_assignments WHERE assignment_id=?
                """, dormantSlot));
        assertTrue(flag(c, "SELECT NOT public.epms_project_effective_pm(?,?,'PROJECT_UPDATE')", dormant, project));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_alternate_eligibility_events
                WHERE assignment_id=? AND event_code='INELIGIBLE' AND severity='CRITICAL' AND eligible_count=0
                """, dormantSlot));
        assertTrue(readAlternates(admin, project, "PM").contains(dormantSlot.toString()));
        assertTrue(flag(c, """
                SELECT NOT u.is_active AND p.project_manager_user_id IS NULL AND p.version=3
                AND m.ended_at IS NOT NULL AND h.outcome='VACANT' AND h.source_kind='ACCOUNT'
                FROM public.projects p JOIN public.project_management_assignments m USING(project_id)
                JOIN public.project_management_revocation_history h USING(assignment_id)
                JOIN public.users u ON u.user_id=m.user_id WHERE p.project_id=? AND m.assignment_id=?
                """, project, assignment));
        execute(c, "UPDATE public.users SET is_active=true WHERE user_id=?", incumbent);
        assertNotNull(jdbc.queryForObject("SELECT public.epms_rbac_assign_role(?,?,?,?)", UUID.class,
                securityAdmin, incumbent, "PROJECT_MANAGER", "Restore role only"));
        assertNull(jdbc.queryForObject(draft, UUID.class, incumbent, "READ", project, null,
                null, null, null, null, null));
        assertNull(jdbc.queryForObject(SCHEDULE_VERSION, Long.class, incumbent, "READ", project,
                null, null, null, null, null, null, null));
        assertNull(jdbc.queryForObject(CRITERIA_VERSION, Long.class, incumbent, "READ", project,
                null, null, null, null, null));
        assertNull(jdbc.queryForObject(CRITERIA_VERSION, Long.class, incumbent, "SAVE", project,
                3L, null, "Forbidden criterion", "Measured result", "Report"));
        assertEquals(3L, currentVersion(c, project));
        assertTrue(flag(c, "SELECT count(*)=0 FROM public.project_acceptance_criteria WHERE project_id=?",
                project));
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_governance_denial_history
                WHERE actor_user_id=? AND operation IN ('CRITERIA_READ','CRITERIA_SAVE')
                """, incumbent));
        assertEquals(4L, jdbc.queryForObject(appoint, Long.class, admin, "APPOINT_PM", project, 3L,
                candidate, "Recover vacancy"));
        assertEquals(4L, jdbc.queryForObject(CRITERIA_VERSION, Long.class, candidate, "READ", project,
                null, null, null, null, null));
        assertNull(jdbc.queryForObject(CRITERIA_VERSION, Long.class, incumbent, "READ", project,
                null, null, null, null, null));
        assertTrue(flag(c, "SELECT ended_at IS NULL FROM public.project_management_assignments "
                + "WHERE assignment_id=?", dormantSlot));
        assertTrue(flag(c, "SELECT NOT public.epms_project_effective_pm(?,?,'PROJECT_UPDATE')", dormant, project));
        assertTrue(flag(c, "SELECT public.epms_project_effective_pm(?,?,'PROJECT_UPDATE')", candidate, project));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject("""
                SELECT public.epms_project_reconcile_management_security(?,?,?,?,?,?)
                """, Object.class, securityAdmin, candidate, UUID.randomUUID(), "ACCOUNT", true, "Unauthorized"));
        assertThrows(SQLException.class, () -> execute(c,
                "DELETE FROM public.project_management_revocation_history WHERE FALSE"));
    }

    private static void verifyTeamChanges(Connection c, UUID org, UUID admin, UUID securityAdmin) throws Exception {
        UUID manager = user(c, org, "teamChangeManager");
        EmployeeJobFixture.seed(c, manager, "PROJECT_MANAGER");
        execute(c, """
                INSERT INTO public.security_user_roles(user_id,role_id)
                SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                """, manager);
        JdbcTemplate jdbc = runtimeJdbc();
        UUID project = jdbc.queryForObject("SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)",
                UUID.class, manager, "CREATE", null, null, "Team change fixture", null, null, null, null);
        String initial = "SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)";
        assertEquals(1L, jdbc.queryForObject(initial, Long.class, admin, "APPOINT_PM", project, 0L, manager, "Initial"));
        UUID section = id(c, """
                SELECT section_id FROM public.project_organizational_sections
                WHERE organization_id=? AND operational_function_code='PROJECT_MANAGEMENT'
                """, org);
        UUID first = changeTeamFixture(c, org, admin, securityAdmin, section, "V81 Alpha Development");
        UUID second = changeTeamFixture(c, org, admin, securityAdmin, section, "V81 Beta Engineering");
        assertEquals(2L, jdbc.queryForObject(initial, Long.class, manager, "ALLOCATE_TEAM", project, 1L, first, "Allocate"));
        UUID prior = id(c, "SELECT participation_id FROM public.project_team_participations WHERE project_id=?", project);
        String change = "SELECT public.epms_project_change_team(?,?,?,?,?,?,?,?)";
        assertNull(jdbc.queryForObject(change, Long.class, admin, project, "REMOVE_TEAM", 2L, prior,
                null, "OTHER", "Denied"));
        assertEquals(-1L, jdbc.queryForObject(change, Long.class, manager, project,
                "REPLACE_TEAM", 2L, prior, first, "REASSIGNMENT", "Same Team"));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_governance_denial_history
                WHERE actor_user_id=? AND operation='REPLACE_TEAM'
                """, manager));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_team_participations
                WHERE project_id=? AND participation_id=? AND ended_at IS NULL
                """, project, prior));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(change, Long.class, manager, project,
                "REMOVE_TEAM", 2L, prior, null, "OTHER", " "));
        assertEquals(2L, currentVersion(c, project));
        Callable<Long> replace = () -> jdbc.queryForObject(change, Long.class, manager, project,
                "REPLACE_TEAM", 2L, prior, second, "REASSIGNMENT", "Replace Team");
        assertEquals(List.of("40001", "OK"), race(replace, replace));
        UUID next = id(c, """
                SELECT participation_id FROM public.project_team_participations WHERE project_id=? AND ended_at IS NULL
                """, project);
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_team_change_history h
                JOIN public.project_team_participations a ON a.participation_id=h.previous_participation_id
                JOIN public.project_team_participations b ON b.participation_id=h.replacement_participation_id
                WHERE h.previous_participation_id=? AND h.replacement_participation_id=? AND h.actor_user_id=?
                AND a.ended_at=b.assigned_at AND b.team_id=? AND a.ended_by_user_id=h.actor_user_id
                """, prior, next, manager, second));
        assertEquals(4L, jdbc.queryForObject(change, Long.class, manager, project, "REMOVE_TEAM", 3L, next,
                null, "OTHER", "Remove Team"));
        assertTrue(flag(c, """
                SELECT count(*)=0 FROM public.project_team_participations WHERE project_id=? AND ended_at IS NULL
                """, project));
        assertThrows(DataAccessException.class, () -> jdbc.update("DELETE FROM public.project_team_change_history WHERE FALSE"));
        assertThrows(SQLException.class, () -> execute(c, "UPDATE public.project_team_change_history SET reason='Rewrite' WHERE FALSE"));
        assertEquals(5L, jdbc.queryForObject(initial, Long.class, manager, "ALLOCATE_TEAM", project, 4L, first,
                "Allocate before archival"));
        verifyAssignedDraftArchival(c, jdbc, project, manager, admin, first);
    }

    private static void verifyAssignedDraftArchival(Connection c, JdbcTemplate jdbc, UUID project,
            UUID manager, UUID admin, UUID team) throws Exception {
        String draft = "SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)";
        assertNull(jdbc.queryForObject(draft, UUID.class, admin, "ARCHIVE", project, 5L,
                null, null, null, null, "Denied"));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(draft, UUID.class, manager,
                "ARCHIVE", project, 4L, null, null, null, null, "Stale"));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(draft, UUID.class, manager,
                "ARCHIVE", project, 5L, null, null, null, null, " "));
        assertEquals(5L, currentVersion(c, project));
        UUID org = id(c, "SELECT organization_id FROM public.projects WHERE project_id=?", project);
        UUID alternate = user(c, org, "archiveDormantAlternate");
        EmployeeJobFixture.seed(c, alternate, "PROJECT_MANAGER");
        execute(c, """
                INSERT INTO public.security_user_roles(user_id,role_id)
                SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                """, alternate);
        assertTrue(designateAlternate(admin, project, "PM", 5L, alternateIncumbent(c, project, "PM"),
                1, alternate).contains(alternate.toString()));
        java.util.concurrent.atomic.AtomicInteger successes = new java.util.concurrent.atomic.AtomicInteger();
        Callable<UUID> archive = () -> {
            UUID result = jdbc.queryForObject(draft, UUID.class, manager, "ARCHIVE", project, 6L,
                    null, null, null, null, "Close assigned draft");
            if (result != null) {
                successes.incrementAndGet();
            }
            return result;
        };
        assertEquals(List.of("OK", "OK"), race(archive, archive));
        assertEquals(1, successes.get());
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_management_assignments
                WHERE project_id=? AND user_id=? AND assignment_type='ALTERNATE'
                AND ended_at IS NOT NULL AND ended_by_user_id=?
                """, project, alternate, manager));
        assertTrue(flag(c, """
                SELECT is_archived AND version=7 AND project_manager_user_id IS NULL
                AND archived_by_user_id=? AND lifecycle_status_code IS NULL
                FROM public.projects WHERE project_id=?
                """, manager, project));
        assertTrue(flag(c, """
                SELECT count(*)=2 FROM public.project_management_assignments WHERE project_id=?
                AND ended_at IS NOT NULL AND ended_by_user_id=? AND end_reason='Close assigned draft'
                """, project, manager));
        assertTrue(flag(c, """
                SELECT count(*)=0 FROM public.project_team_participations WHERE project_id=? AND ended_at IS NULL
                """, project));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_team_participations WHERE project_id=? AND team_id=?
                AND ended_by_user_id=? AND end_comment='Close assigned draft'
                """, project, team, manager));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_draft_history WHERE project_id=? AND actor_user_id=?
                AND operation='ARCHIVE' AND version=7
                """, project, manager));
        assertNull(jdbc.queryForObject(draft, UUID.class, manager, "ARCHIVE", project, 7L,
                null, null, null, null, "Repeat"));
        assertNull(jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)",
                Long.class, admin, "APPOINT_PM", project, 7L, manager, "Reopen"));
    }

    private static UUID changeTeamFixture(Connection c, UUID org, UUID admin, UUID securityAdmin,
            UUID section, String name) throws SQLException {
        TeamCommandRepository teams = new TeamCommandRepository(runtimeJdbc());
        UUID team = teams.create(securityAdmin, name, null, false, "Create Team");
        UUID lead = user(c, org, name.replace(" ", ""));
        EmployeeJobFixture.seed(c, lead, "TEAM_LEAD");
        UUID membership = teams.joinMember(securityAdmin, team, lead, "Join Team");
        teams.assignPermanent(securityAdmin, team, membership, "Appoint lead");
        teams.transition(securityAdmin, team, "ACTIVE", "Activate Team");
        new ProjectCommandRepository(runtimeJdbc()).classifyTeam(admin, team, section, "DEVELOPMENT", -1, "Classify Team");
        return team;
    }

    private static void verifyTemporalManagement(Connection c, UUID org, UUID admin) throws Exception {
        UUID creator = user(c, org, "temporalCreator");
        EmployeeJobFixture.seed(c, creator, "PROJECT_MANAGER");
        execute(c, """
                INSERT INTO public.security_user_roles(user_id,role_id)
                SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                """, creator);
        UUID project = runtimeJdbc().queryForObject(
                "SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)", UUID.class,
                creator, "CREATE", null, null, "Temporal management fixture", null, null, null, null);
        UUID first = user(c, org, "temporalPermanent");
        EmployeeJobFixture.seed(c, first, "PROJECT_MANAGER");
        UUID second = user(c, org, "temporalActing");
        EmployeeJobFixture.seed(c, second, "PROJECT_MANAGER");
        assertEquals(List.of("23514", "OK"), race(
                () -> insertTemporalAppointment(org, project, admin, first, "PERMANENT"),
                () -> insertTemporalAppointment(org, project, admin, second, "ACTING")));
        UUID appointment = id(c, """
                SELECT assignment_id FROM public.project_management_assignments
                WHERE project_id=? AND ended_at IS NULL
                """, project);
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_management_assignments WHERE project_id=? AND ended_at IS NULL
                """, project));
        verifyClosedManagementPeriod(c, appointment, admin);
        verifySnapshotIsolationRejected(org, project, admin, first);
        assertTrue(flag(c, """
                SELECT NOT has_function_privilege('epms_rbac_runtime',
                    'public.epms_project_management_temporal_insert()','EXECUTE')
                AND NOT has_function_privilege('epms_app',
                    'public.epms_project_participation_temporal_insert()','EXECUTE')
                """));
    }

    private static void verifySnapshotIsolationRejected(UUID org, UUID project, UUID actor, UUID target)
            throws SQLException {
        for (int isolation : List.of(Connection.TRANSACTION_REPEATABLE_READ,
                Connection.TRANSACTION_SERIALIZABLE)) {
            try (Connection connection = connect()) {
                connection.setTransactionIsolation(isolation);
                connection.setAutoCommit(false);
                try {
                    execute(connection, "SET LOCAL ROLE epms_rbac_function_owner");
                    SQLException denied = assertThrows(SQLException.class, () -> execute(connection, """
                            INSERT INTO public.project_management_assignments(organization_id,project_id,
                                operational_function_code,user_id,assignment_type,appointed_by_user_id)
                            VALUES (?,?,'PROJECT_MANAGEMENT',?,'PERMANENT',?)
                            """, org, project, target, actor));
                    assertEquals("23514", denied.getSQLState());
                    assertTrue(denied.getMessage().contains("requires Read Committed isolation"));
                } finally {
                    connection.rollback();
                }
            }
        }
    }

    private static Object insertTemporalAppointment(UUID org, UUID project, UUID actor, UUID target, String type) {
        String command = """
                INSERT INTO public.project_management_assignments(organization_id,project_id,
                    operational_function_code,user_id,assignment_type,appointed_by_user_id)
                VALUES (?,?,'PROJECT_MANAGEMENT',?,?,?)
                """;
        // Test-only owner identity, not a new runtime appointment path.
        try (Connection connection = connect()) {
            connection.setAutoCommit(false);
            execute(connection, "SET LOCAL ROLE epms_rbac_function_owner");
            execute(connection, command, org, project, target, type, actor);
            connection.commit();
            return null;
        } catch (SQLException exception) {
            throw new org.springframework.jdbc.UncategorizedSQLException("Temporal fixture", command, exception);
        }
    }

    private static void verifyClosedManagementPeriod(Connection c, UUID appointment, UUID admin) throws SQLException {
        c.setAutoCommit(false);
        try {
            execute(c, "SET LOCAL ROLE epms_rbac_function_owner");
            execute(c, """
                    UPDATE public.project_management_assignments SET ended_at=clock_timestamp(),
                        ended_by_user_id=?,end_reason='Temporal fixture closed' WHERE assignment_id=?
                    """, admin, appointment);
            String prefix = """
                    INSERT INTO public.project_management_assignments(organization_id,project_id,
                        operational_function_code,user_id,assignment_type,appointed_by_user_id,appointed_at)
                    SELECT organization_id,project_id,operational_function_code,user_id,assignment_type,
                        appointed_by_user_id,
                    """;
            String suffix = " FROM public.project_management_assignments WHERE assignment_id=?";
            java.sql.Savepoint rejected = c.setSavepoint();
            try {
                assertEquals("23514", assertThrows(SQLException.class, () ->
                        execute(c, prefix + "appointed_at" + suffix, appointment)).getSQLState());
            } finally {
                c.rollback(rejected);
                c.releaseSavepoint(rejected);
            }
            UUID adjacent = id(c, prefix + "ended_at" + suffix + " RETURNING assignment_id", appointment);
            assertNotEquals(appointment, adjacent);
            assertTrue(flag(c, """
                    SELECT a.ended_at=b.appointed_at FROM public.project_management_assignments a
                    CROSS JOIN public.project_management_assignments b WHERE a.assignment_id=? AND b.assignment_id=?
                    """, appointment, adjacent));
            java.sql.Savepoint reopen = c.setSavepoint();
            try {
                assertEquals("42501", assertThrows(SQLException.class, () -> execute(c, """
                        UPDATE public.project_management_assignments SET ended_at=NULL,ended_by_user_id=NULL,
                            end_reason=NULL WHERE assignment_id=?
                        """, appointment)).getSQLState());
            } finally {
                c.rollback(reopen);
                c.releaseSavepoint(reopen);
            }
        } finally {
            c.rollback();
            c.setAutoCommit(true);
        }
    }
}
