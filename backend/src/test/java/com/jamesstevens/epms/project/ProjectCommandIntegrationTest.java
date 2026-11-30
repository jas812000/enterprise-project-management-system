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
        return new JdbcTemplate(new DriverManagerDataSource(postgres.getJdbcUrl(),
                "epms_rbac_runtime", runtimePassword));
    }

    @Test
    void restrictedCommandsEnforceCurrentAuthorityAndVersions() throws SQLException {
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
