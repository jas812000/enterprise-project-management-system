package com.jamesstevens.epms.project;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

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
        }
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

    private static List<String> race(Callable<?> first, Callable<?> second) throws Exception {
        CyclicBarrier barrier = new CyclicBarrier(2);
        ExecutorService executor = Executors.newFixedThreadPool(2);
        try {
            Future<String> one = executor.submit(() -> outcome(barrier, first));
            Future<String> two = executor.submit(() -> outcome(barrier, second));
            return java.util.stream.Stream.of(one.get(30, TimeUnit.SECONDS), two.get(30, TimeUnit.SECONDS))
                    .sorted().toList();
        } finally {
            executor.shutdownNow();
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
                .map(event -> event.operation()).distinct().count());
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
}
