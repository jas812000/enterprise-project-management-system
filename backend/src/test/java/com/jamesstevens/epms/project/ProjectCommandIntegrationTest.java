package com.jamesstevens.epms.project;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.jamesstevens.epms.project.dto.GovernanceDenialView;
import com.jamesstevens.epms.project.repository.ProjectCommandRepository;
import com.jamesstevens.epms.team.repository.TeamCommandRepository;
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
import org.junit.jupiter.api.Test;
import org.springframework.dao.DataAccessException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;

@Testcontainers
class ProjectCommandIntegrationTest {

    private static final String B4_RECORD = "SELECT public.epms_project_record_external_evidence(?,?,?,?,?,?,?)";
    private static final String B4_ACTION = "SELECT public.epms_project_external_evidence_action(?,?,?,?,?,?,?,?,?,?)";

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
        try (Connection c = connect()) {
            execute(c, "ALTER ROLE epms_rbac_runtime PASSWORD '" + runtimePassword + "'");
        }
    }

    private static JdbcTemplate runtimeJdbc() {
        return new JdbcTemplate(new DriverManagerDataSource(postgres.getJdbcUrl() + "&socketTimeout=20",
                "epms_rbac_runtime", runtimePassword));
    }

    @Test
    void restrictedCommandsEnforceCurrentAuthorityAndVersions() throws Exception {
        try (Connection c = connect()) {
            UUID org = id(c, """
                    INSERT INTO public.organizations(name) VALUES ('Governance test') RETURNING organization_id
                    """);
            UUID admin = user(c, org, "admin");
            UUID outsider = user(c, org, "outsider");
            UUID teamAdmin = user(c, org, "teamAdmin");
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
        assertTrue(flag(c, "SELECT count(*)=17 FROM public.project_notification_event_types"));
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
        execute(c, """
                INSERT INTO public.security_user_roles(user_id,role_id)
                SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'
                """, actor);
        long before = ((Number) scalar(c,
                "SELECT version FROM public.project_organizational_sections WHERE section_id=?", section)).longValue();
        List<String> results = race(
                () -> runtimeJdbc().queryForObject("SELECT public.epms_team_command_disable_account(?,?,?,?)",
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

    private static void verifyConcurrentDrafts(Connection c, UUID organizationId) throws Exception {
        UUID creator = user(c, organizationId, "concurrentDraftCreator");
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
        UUID outsider = user(c, org, "draftOutsider");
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
        UUID outsider = user(c, organizationId, "scheduleOutsider");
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
        UUID outsider = user(c, organizationId, "criteriaOutsider");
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
        execute(c, """
                INSERT INTO public.security_user_roles(user_id,role_id)
                SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'
                """, admin);
        UUID creator = user(c, organizationId, "relationshipCreator");
        UUID manager = user(c, organizationId, "relationshipManager");
        UUID assurance = user(c, organizationId, "relationshipAssurance");
        UUID leader = user(c, organizationId, "relationshipLeader");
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
        UUID alternate = user(c, org, "padReplacementContender");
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
            UUID previousUser, UUID winner, UUID section, UUID project) throws SQLException {
        JdbcTemplate jdbc = runtimeJdbc();
        UUID assignment = id(c, """
                SELECT assignment_id FROM public.project_management_assignments
                WHERE section_id=? AND user_id=? AND ended_at IS NULL
                """, section, winner);
        UUID grant = id(c, """
                SELECT role_assignment_id FROM public.project_pad_role_grant_provenance
                WHERE management_assignment_id=?
                """, assignment);
        assertEquals(grant, jdbc.queryForObject("SELECT public.epms_rbac_revoke_role(?,?,?)", UUID.class,
                securityAdmin, grant, "Revoke incumbent authority"));
        long version = currentVersion(c, project);
        assertTrue(flag(c, "SELECT ended_at IS NOT NULL FROM public.project_management_assignments "
                + "WHERE assignment_id=?", assignment));
        assertEquals(version + 1, jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?,?,?,?,?,?)",
                Long.class, admin, "APPOINT_PAD", project, version, previousUser, "Explicit vacancy recovery"));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.security_role_assignment_history
                WHERE assignment_id=? AND action='REVOKE'
                """, grant));
        assertTrue(flag(c, """
                SELECT NOT public.epms_project_pad_has_authority(?,?,'PROJECT_PAD_OVERSIGHT_READ')
                 AND public.epms_project_pad_has_authority(?,?,'PROJECT_PAD_OVERSIGHT_READ')
                """, winner, section, previousUser, section));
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
        UUID overlap = teams.joinMember(teamAdmin, development, reviewLeader, "Overlap fixture");
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(command, Long.class, manager,
                "ALLOCATE_TEAM", project, 3L, development, "Conflicting reviewer"));
        teams.leaveMember(teamAdmin, development, overlap, "ADMINISTRATIVE", "OTHER", "Remove overlap");
        assertEquals(4L, jdbc.queryForObject(command, Long.class, manager, "ALLOCATE_TEAM", project,
                3L, development, "Allocate development"));
        assertTrue(flag(c, """
                SELECT count(*)=1 FROM public.project_team_participations WHERE project_id=?
                AND team_id=? AND assigned_by_user_id=? AND team_function_code='DEVELOPMENT'
                """, project, development, manager));
        verifySubsequentMembershipConflicts(c, organizationId, teamAdmin, manager, development, reviewTeam, lead,
                reviewLeader);
    }

    private static void verifySubsequentMembershipConflicts(Connection c, UUID org, UUID teamAdmin,
            UUID manager, UUID development, UUID review, UUID developmentLead, UUID reviewLead) throws Exception {
        TeamCommandRepository teams = new TeamCommandRepository(runtimeJdbc());
        assertThrows(DataAccessException.class,
                () -> teams.joinMember(teamAdmin, development, manager, "PM conflict after allocation"));
        assertThrows(DataAccessException.class,
                () -> teams.joinMember(teamAdmin, development, reviewLead, "Reviewer conflict after allocation"));
        assertThrows(DataAccessException.class,
                () -> teams.joinMember(teamAdmin, review, developmentLead, "Developer conflict after allocation"));
        assertTrue(flag(c, """
                SELECT count(*)=3 FROM public.project_governance_denial_history
                WHERE actor_user_id=? AND operation='TEAM_JOIN_PROJECT_CONFLICT'
                """, teamAdmin));
        assertThrows(DataAccessException.class, () -> runtimeJdbc().update(
                "DELETE FROM public.project_governance_denial_history WHERE FALSE"));
        UUID candidate = user(c, org, "concurrentIndependenceMember");
        assertEquals(List.of("23514", "OK"), race(
                () -> teams.joinMember(teamAdmin, development, candidate, "Concurrent development join"),
                () -> teams.joinMember(teamAdmin, review, candidate, "Concurrent review join")));
        assertTrue(flag(c, """
                SELECT count(*)=4 FROM public.project_governance_denial_history
                WHERE actor_user_id=? AND operation='TEAM_JOIN_PROJECT_CONFLICT'
                """, teamAdmin));
        UUID membership = id(c, "SELECT team_membership_id FROM public.team_memberships"
                + " WHERE user_id=? AND left_at IS NULL", candidate);
        UUID firstTeam = id(c, "SELECT team_id FROM public.team_memberships WHERE team_membership_id=?", membership);
        UUID secondTeam = firstTeam.equals(development) ? review : development;
        teams.leaveMember(teamAdmin, firstTeam, membership, "ADMINISTRATIVE", "OTHER", "Resolve conflict");
        assertNotNull(teams.joinMember(teamAdmin, secondTeam, candidate, "Join after closure"));
        assertTrue(flag(c, "SELECT count(*)=1 FROM public.team_memberships WHERE user_id=? AND left_at IS NULL",
                candidate));
        assertTrue(flag(c, "SELECT count(*)=1 FROM public.team_memberships WHERE user_id=? AND left_at IS NOT NULL",
                candidate));
        assertTrue(flag(c, """
                SELECT NOT has_function_privilege('epms_rbac_runtime',
                    'public.epms_project_conflict_exists(uuid,uuid,uuid)','EXECUTE')
                AND NOT has_function_privilege('epms_app','public.epms_project_conflict_insert_guard()','EXECUTE')
                """));
    }

    private static UUID acceptanceMember(Connection c, UUID organizationId, String name) throws SQLException {
        UUID member = user(c, organizationId, name);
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
        assertNotNull(jdbc.queryForObject("SELECT public.epms_team_command_disable_account(?,?,?,?)", UUID.class,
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
        UUID grant = jdbc.queryForObject("SELECT public.epms_rbac_assign_role(?,?,?,?)", UUID.class,
                securityAdmin, recipient, "MEMBER", "Restore recipient role");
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
        // Exercise the V69 operational scheduling route on a genuinely finalized Project.
        UUID objective = id(c, """
                SELECT item_id FROM public.project_schedule_items WHERE project_id=? AND kind='OBJECTIVE'
                AND removed_at IS NULL
                """, project);
        assertEquals(version + 2, jdbc.queryForObject(SCHEDULE_VERSION, Long.class, manager, "REMOVE", project,
                version + 1, objective, null, null, "Operational removal", null, null));
        assertTrue(flag(c, "SELECT lifecycle_status_code='PLANNED' FROM public.projects WHERE project_id=?", project));
        assertTrue(flag(c, "SELECT removed_at IS NOT NULL FROM public.project_schedule_items WHERE item_id=?", objective));
        verifyOperationalEvidence(c, manager, formerCreator, project, version + 2);
        verifyEvidenceRaces(c, organizationId, teamAdmin, project);
        verifyManagerReplacement(c, organizationId, admin, teamAdmin, manager, formerCreator, project);

    }

    private static void verifyManagerReplacement(Connection c, UUID org, UUID admin, UUID teamAdmin,
            UUID oldManager, UUID creator, UUID project) throws Exception {
        JdbcTemplate jdbc = runtimeJdbc();
        String replace = "SELECT public.epms_project_replace_manager(?, ?, ?, ?, ?)";
        String read = "SELECT public.epms_project_finalized_read(?, ?)";
        UUID candidate = user(c, org, "replacementManager");
        UUID conflicting = user(c, org, "replacementConflict");
        UUID ineligible = user(c, org, "replacementIneligible");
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
        UUID ineligible = user(c, org, "dormantPmIneligible");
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
        UUID second = user(c, org, "dormantPadSecond");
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
        UUID first = user(c, org, "emergencyFirst");
        UUID second = user(c, org, "emergencySecond");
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
        assertTrue(flag(c, "SELECT ended_at IS NOT NULL FROM public.project_management_assignments "
                + "WHERE assignment_id=?", firstSlot));
        assertTrue(flag(c, "SELECT NOT public.epms_project_effective_pm(?,?,'PROJECT_UPDATE')", second, project));
        revokeManagementRole(c, securityAdmin, manager, "PROJECT_MANAGER");
        assertTrue(flag(c, "SELECT outcome='SUCCESSION' FROM public.project_management_revocation_history "
                + "WHERE assignment_id=? AND actor_user_id=?", incumbent, securityAdmin));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(EMERGENCY, String.class,
                admin, project, "PM", 3L, incumbent, "Stale succession"));
        UUID acting = verifyActingHistory(c, project, incumbent, slot, second, 2);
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
        UUID first = user(c, org, "changedEligibilityFirst");
        UUID second = user(c, org, "changedEligibilitySecond");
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
        UUID section = id(c, """
                SELECT section_id FROM public.project_organizational_sections
                WHERE organization_id=? AND operational_function_code='PROJECT_MANAGEMENT'
                """, org);
        UUID team = changeTeamFixture(c, org, admin, securityAdmin, section, "Succession Eligibility Builders");
        assertEquals(4L, jdbc.queryForObject(initial, Long.class, incumbentUser, "ALLOCATE_TEAM", project, 3L,
                team, "Development assignment"));
        new TeamCommandRepository(jdbc).joinMember(securityAdmin, team, first, "Dormant alternate joins Development");
        assertTrue(flag(c, "SELECT NOT public.epms_project_alternate_eligible(?,?,'PM',?)", org, project, first));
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
        UUID candidate = user(c, org, "vacancyRecovery");
        for (UUID actor : List.of(incumbent, candidate)) {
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
        assertNotNull(jdbc.queryForObject("SELECT public.epms_team_command_disable_account(?,?,?,?)", UUID.class,
                securityAdmin, incumbent, "ACCOUNT_SECURITY", "Security vacancy"));
        assertTrue(flag(c, """
                SELECT NOT u.is_active AND p.project_manager_user_id IS NULL AND p.version=2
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
        assertEquals(3L, jdbc.queryForObject(appoint, Long.class, admin, "APPOINT_PM", project, 2L,
                candidate, "Recover vacancy"));
        assertTrue(flag(c, "SELECT public.epms_project_effective_pm(?,?,'PROJECT_UPDATE')", candidate, project));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject("""
                SELECT public.epms_project_reconcile_management_security(?,?,?,?,?,?)
                """, Object.class, securityAdmin, candidate, UUID.randomUUID(), "ACCOUNT", true, "Unauthorized"));
        assertThrows(SQLException.class, () -> execute(c,
                "DELETE FROM public.project_management_revocation_history WHERE FALSE"));
    }

    private static void verifyTeamChanges(Connection c, UUID org, UUID admin, UUID securityAdmin) throws Exception {
        UUID manager = user(c, org, "teamChangeManager");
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
        UUID membership = teams.joinMember(securityAdmin, team, lead, "Join Team");
        teams.assignPermanent(securityAdmin, team, membership, "Appoint lead");
        teams.transition(securityAdmin, team, "ACTIVE", "Activate Team");
        new ProjectCommandRepository(runtimeJdbc()).classifyTeam(admin, team, section, "DEVELOPMENT", -1, "Classify Team");
        return team;
    }

    private static void verifyTemporalManagement(Connection c, UUID org, UUID admin) throws Exception {
        UUID creator = user(c, org, "temporalCreator");
        execute(c, """
                INSERT INTO public.security_user_roles(user_id,role_id)
                SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'
                """, creator);
        UUID project = runtimeJdbc().queryForObject(
                "SELECT project_id FROM public.epms_project_draft(?,?,?,?,?,?,?,?,?)", UUID.class,
                creator, "CREATE", null, null, "Temporal management fixture", null, null, null, null);
        UUID first = user(c, org, "temporalPermanent");
        UUID second = user(c, org, "temporalActing");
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
