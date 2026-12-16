package com.jamesstevens.epms.team;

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
import org.springframework.dao.DataAccessException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;

@Testcontainers
class TeamWorkspaceIntegrationTest {
    @Container
    static PostgreSQLContainer postgres = new PostgreSQLContainer("postgres:18")
            .withInitScript("rbac-test-db-init.sql");

    private static String runtimePassword;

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
        }
    }

    private static JdbcTemplate runtimeJdbc() {
        return new JdbcTemplate(new DriverManagerDataSource(postgres.getJdbcUrl(),
                "epms_rbac_runtime", runtimePassword));
    }

    @Test
    void workspaceReadsAreScopedAndKeepRuntimeTableAccessClosed() throws SQLException {
        try (Connection c = connect()) {
            UUID org = id(c, "INSERT INTO public.organizations(name) VALUES ('Workspace test') RETURNING organization_id");
            UUID admin = user(c, org, "WorkspaceAdmin");
            UUID outsider = user(c, org, "WorkspaceOutsider");
            execute(c, "INSERT INTO public.security_user_roles(user_id,role_id) SELECT ?,role_id FROM public.security_roles WHERE code='SYSTEM_ADMIN'", admin);
            TeamCommandRepository commands = new TeamCommandRepository(runtimeJdbc());
            JdbcTemplate jdbc = runtimeJdbc();
            String[] names = {"Engineering Alpha", "Infrastructure", "Quality Review", "Correction", "Delivery"};
            int[] counts = {7, 6, 6, 5, 6};
            UUID firstTeam = null;
            UUID firstMember = null;
            UUID firstMembership = null;
            UUID alternateMembership = null;
            for (int i = 0; i < names.length; i++) {
                UUID team = commands.create(admin, names[i], null, false, "Workspace fixture");
                for (int j = 0; j < counts[i]; j++) {
                    UUID member = user(c, org, "Fixture" + i + "Member" + j);
                    EmployeeJobFixture.seed(c, member, "TEAM_LEAD");
                    UUID membership = commands.joinMember(admin, team, member, "Workspace fixture");
                    if (i == 0 && j == 1) {
                        alternateMembership = membership;
                    }
                    if (i == 0 && j == 0) {
                        firstTeam = team;
                        firstMember = member;
                        firstMembership = membership;
                        execute(c, "INSERT INTO public.security_user_roles(user_id,role_id) SELECT ?,role_id FROM public.security_roles WHERE code='MEMBER'", member);
                    }
                }
                assertEquals(counts[i], jdbc.queryForObject("SELECT jsonb_array_length((public.epms_team_ui_workspace(?,?,100,0)::jsonb)->'members')", Integer.class, admin, team));
            }
            assertEquals(5, jdbc.queryForObject("SELECT (public.epms_team_ui_directory(?,'','',2,0)::jsonb->>'total')::integer", Integer.class, admin));
            assertEquals(2, jdbc.queryForObject("SELECT jsonb_array_length(public.epms_team_ui_directory(?,'','',2,0)::jsonb->'teams')", Integer.class, admin));
            assertEquals(1, jdbc.queryForObject("SELECT (public.epms_team_ui_directory(?,'Engineering','',10,0)::jsonb->>'matchingTotal')::integer", Integer.class, admin));
            assertEquals(1, jdbc.queryForObject("SELECT (public.epms_team_ui_directory(?,'','',10,0)::jsonb->>'total')::integer", Integer.class, firstMember));
            assertEquals(Boolean.TRUE, jdbc.queryForObject("SELECT (public.epms_team_ui_workspace(?,?,10,0)::jsonb->>'canViewRoster')::boolean", Boolean.class, firstMember, firstTeam));
            assertEquals(7, jdbc.queryForObject("SELECT jsonb_array_length(public.epms_team_ui_workspace(?,?,10,0)::jsonb->'members')", Integer.class, firstMember, firstTeam));
            assertNotNull(firstMembership);
            assertNotNull(alternateMembership);
            UUID leaderMembership = id(c, """
                    SELECT team_membership_id FROM public.team_memberships WHERE team_id=?
                    AND team_membership_id NOT IN (?,?) ORDER BY team_membership_id LIMIT 1
                    """, firstTeam, firstMembership, alternateMembership);
            UUID leadership = commands.assignPermanent(admin, firstTeam, leaderMembership, "Fixture leadership");
            UUID alternate = commands.designateAlternate(admin, firstTeam, alternateMembership, (short) 1,
                    "Fixture alternate");
            assertEquals(leadership.toString(), jdbc.queryForObject("""
                    SELECT public.epms_team_ui_workspace(?,?,10,0)::jsonb->'leaders'->0->>'assignmentId'
                    """, String.class, admin, firstTeam));
            assertEquals(alternate.toString(), jdbc.queryForObject("""
                    SELECT public.epms_team_ui_workspace(?,?,10,0)::jsonb->'alternates'->0->>'alternateId'
                    """, String.class, admin, firstTeam));
            assertEquals(Boolean.TRUE, jdbc.queryForObject("""
                    SELECT (public.epms_team_ui_workspace(?,?,10,0)::jsonb->'alternates')='null'::jsonb
                    """, Boolean.class, firstMember, firstTeam));
            UUID candidate = user(c, org, "WorkspaceCandidate");
            assertEquals(0, jdbc.queryForObject("""
                    SELECT (public.epms_team_ui_membership_candidates(?,?,'WorkspaceCandidate',10,0)::jsonb
                    ->>'matchingTotal')::integer
                    """, Integer.class, admin, firstTeam));
            EmployeeJobFixture.seed(c, candidate, "MEMBER");
            assertEquals(1, jdbc.queryForObject("""
                    SELECT (public.epms_team_ui_membership_candidates(?,?,'WorkspaceCandidate',10,0)::jsonb
                    ->>'matchingTotal')::integer
                    """, Integer.class, admin, firstTeam));
            assertEquals(candidate.toString(), jdbc.queryForObject("""
                    SELECT public.epms_team_ui_membership_candidates(?,?,'WorkspaceCandidate',10,0)::jsonb
                    ->'candidates'->0->>'userId'
                    """, String.class, admin, firstTeam));
            assertEquals(2, jdbc.queryForObject("""
                    SELECT jsonb_array_length(public.epms_team_ui_workspace(?,?,2,2)::jsonb->'members')
                    """, Integer.class, admin, firstTeam));
            assertEquals(0, jdbc.queryForObject("""
                    SELECT (public.epms_team_ui_membership_candidates(?,?,'Fixture0Member0',10,0)::jsonb
                    ->>'matchingTotal')::integer
                    """, Integer.class, admin, firstTeam));
            assertNull(jdbc.queryForObject("SELECT public.epms_team_ui_workspace(?,?,10,0)",
                    String.class, admin, UUID.randomUUID()));
            final UUID scopedTeam = firstTeam;
            final UUID scopedMember = firstMember;
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject("SELECT public.epms_team_ui_membership_candidates(?,?,'',10,0)", String.class, scopedMember, scopedTeam));
            assertThrows(DataAccessException.class, () -> jdbc.queryForObject("SELECT public.epms_team_ui_directory(?,'','',10,0)", String.class, outsider));
            verifyRefinement(c, jdbc, org, admin, firstMember, firstTeam);
            assertFalse(flag(c, "SELECT has_table_privilege('epms_rbac_runtime','public.team_memberships','SELECT')"));
            assertFalse(flag(c, "SELECT has_function_privilege('epms_rbac_runtime','public.epms_team_ui_profile_scope(uuid,uuid)','EXECUTE')"));
            assertFalse(flag(c, "SELECT has_function_privilege('epms_app','public.epms_team_ui_directory(uuid,text,text,integer,integer)','EXECUTE')"));
        }
    }

    private static void verifyRefinement(Connection c, JdbcTemplate jdbc, UUID org, UUID admin, UUID member,
                                         UUID team) throws SQLException {
        UUID orgAdmin = user(c, org, "DisclosureAdmin");
        execute(c, "INSERT INTO public.security_user_roles(user_id,role_id) SELECT ?,role_id FROM public.security_roles WHERE code='ORG_ADMIN'", orgAdmin);
        verifySortedRoster(jdbc, admin, member, team);
        verifyReviewedHistory(c, jdbc, admin, orgAdmin, member, team);
        verifyNotificationProjection(jdbc, admin, member);
        verifyOrganizationalMembershipNotes(c, jdbc, org, admin, orgAdmin, member, team);
    }

    private static void verifySortedRoster(JdbcTemplate jdbc, UUID admin, UUID member, UUID team) {
        assertEquals("Fixture0Member0", jdbc.queryForObject("""
                SELECT public.epms_team_ui_workspace(?,?,1,0,'FIRST_NAME',false)::jsonb->'members'->0->>'firstName'
                """, String.class, admin, team));
        assertEquals("Fixture0Member5", jdbc.queryForObject("""
                SELECT public.epms_team_ui_workspace(?,?,1,1,'FIRST_NAME',true)::jsonb->'members'->0->>'firstName'
                """, String.class, admin, team));
        assertEquals("Fixture0Member6", jdbc.queryForObject("""
                SELECT public.epms_team_ui_workspace(?,?,1,0,'JOINED_AT',true)::jsonb->'members'->0->>'firstName'
                """, String.class, member, team));
        assertFalse(Boolean.TRUE.equals(jdbc.queryForObject("""
                SELECT (public.epms_team_ui_workspace(?,?,10,0)::jsonb->>'canViewHistory')::boolean
                """, Boolean.class, member, team)));
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject("""
                SELECT public.epms_team_ui_workspace(?,?,1,0,'UNSUPPORTED',false)
                """, String.class, admin, team));
    }

    private static void verifyReviewedHistory(Connection c, JdbcTemplate jdbc, UUID admin, UUID orgAdmin,
                                              UUID member, UUID team) throws SQLException {
        UUID event = id(c, """
                SELECT event_id FROM public.team_operation_events WHERE team_id=? AND operation='MEMBER_JOIN'
                AND target_user_id=?
                """, team, member);
        String rawReason = (String) scalar(c, "SELECT reason FROM public.team_operation_events WHERE event_id=?", event);
        String read = "SELECT public.epms_team_command_confidential_event(?,?,?,'OPERATION','Review fixture')";
        String before = jdbc.queryForObject(read, String.class, orgAdmin, team, event);
        assertNotNull(before);
        assertTrue(before.contains("UNCLASSIFIED"));
        assertFalse(before.contains(rawReason));
        assertNull(jdbc.queryForObject(read, String.class, member, team, event));
        String release = "SELECT public.epms_team_history_review(?,?,?,'OPERATION','ORG_ADMIN','RELEASE',?,'Review fixture')";
        assertFalse(Boolean.TRUE.equals(jdbc.queryForObject(release, Boolean.class, orgAdmin, team, event, "Forbidden release")));
        assertTrue(Boolean.TRUE.equals(jdbc.queryForObject(release, Boolean.class, admin, team, event, "Reviewed staffing information")));
        String approved = jdbc.queryForObject(read, String.class, orgAdmin, team, event);
        assertNotNull(approved);
        assertTrue(approved.contains("Reviewed staffing information"));
        assertFalse(approved.contains(rawReason));
        assertTrue(Boolean.TRUE.equals(jdbc.queryForObject("""
                SELECT public.epms_team_history_review(?,?,?,'OPERATION','ORG_ADMIN','WITHHOLD',NULL,'Withhold fixture')
                """, Boolean.class, admin, team, event)));
        String withheld = jdbc.queryForObject(read, String.class, orgAdmin, team, event);
        assertNotNull(withheld);
        assertTrue(withheld.contains("WITHHOLD"));
        assertFalse(withheld.contains("Reviewed staffing information"));
        assertEquals(rawReason, scalar(c, "SELECT reason FROM public.team_operation_events WHERE event_id=?", event));
        assertEquals(3L, scalar(c, "SELECT count(*) FROM public.team_history_disclosure_decisions WHERE requested_event_id=?", event));
        assertThrows(SQLException.class, () -> execute(c, "UPDATE public.team_history_disclosure_decisions SET excerpt='altered' WHERE requested_event_id=?", event));
        assertThrows(SQLException.class, () -> execute(c, "DELETE FROM public.team_history_disclosure_decisions WHERE requested_event_id=?", event));
        assertThrows(SQLException.class, () -> execute(c, "TRUNCATE public.team_history_disclosure_decisions"));
        assertThrows(DataAccessException.class, () -> jdbc.queryForList("SELECT * FROM public.team_history_disclosure_decisions"));
    }

    private static void verifyOrganizationalMembershipNotes(Connection c, JdbcTemplate jdbc, UUID org, UUID admin,
                                                             UUID orgAdmin, UUID member, UUID team) throws SQLException {
        UUID candidate = user(c, org, "OrganizationalNotes");
        EmployeeJobFixture.seed(c, candidate, "MEMBER");
        String join = "SELECT public.epms_team_command_join_member_organizational(?,?,?,?)";
        assertThrows(DataAccessException.class, () -> jdbc.queryForObject(join, UUID.class, member, team, candidate, "Denied"));
        UUID membership = jdbc.queryForObject(join, UUID.class, orgAdmin, team, candidate, "Confidential staffing notes");
        assertNotNull(membership);
        UUID joined = id(c, "SELECT event_id FROM public.team_operation_events WHERE team_id=? AND target_user_id=? AND operation='MEMBER_JOIN'", team, candidate);
        String read = "SELECT public.epms_team_command_confidential_event(?,?,?,'OPERATION','Test authorized read')";
        assertTrue(jdbc.queryForObject(read, String.class, orgAdmin, team, joined).contains("Confidential staffing notes"));
        assertNull(jdbc.queryForObject(read, String.class, member, team, joined));
        jdbc.queryForObject("SELECT public.epms_team_command_leave_member_organizational(?,?,?,?,?,?)", Object.class,
                admin, team, membership, "ADMINISTRATIVE", "TEAM_REASSIGNMENT", "Confidential personnel removal notes");
        UUID left = id(c, "SELECT event_id FROM public.team_operation_events WHERE team_id=? AND target_user_id=? AND operation='MEMBER_LEAVE'", team, candidate);
        assertTrue(jdbc.queryForObject(read, String.class, orgAdmin, team, left).contains("Confidential personnel removal notes"));
        assertEquals("Confidential personnel removal notes", scalar(c, "SELECT reason FROM public.team_operation_events WHERE event_id=?", left));
        assertFalse(flag(c, "SELECT has_function_privilege('epms_rbac_runtime','public.epms_team_history_classify_membership(uuid,uuid,uuid,text,uuid[],text)','EXECUTE')"));
    }

    private static void verifyNotificationProjection(JdbcTemplate jdbc, UUID admin, UUID member) {
        jdbc.queryForObject("SELECT public.epms_team_command_dispatch_notifications(?,100)", Integer.class, admin);
        assertTrue(Boolean.TRUE.equals(jdbc.queryForObject("""
                SELECT EXISTS (SELECT 1 FROM public.epms_team_ui_notification_inbox(?,100,0)
                 WHERE kind='MEMBER_JOIN' AND subject_name='Fixture0Member0 Test' AND team_name='Engineering Alpha')
                """, Boolean.class, member)));
        assertFalse(Boolean.TRUE.equals(jdbc.queryForObject("""
                SELECT EXISTS (SELECT 1 FROM public.epms_team_ui_notification_inbox(?,100,0)
                 WHERE kind IN ('ALTERNATE_DESIGNATE','ALTERNATE_REVOKE','LEADERSHIP_CHANGED') AND subject_name IS NOT NULL)
                """, Boolean.class, member)));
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
