package com.jamesstevens.epms.team;

import com.jamesstevens.epms.testsupport.EmployeeJobFixture;

import static org.junit.jupiter.api.Assertions.*;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.UUID;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.Test;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;

/** Real PostgreSQL 18 verification of Team schema and privilege isolation. */
@Testcontainers
class TeamPhysicalSchemaIntegrationTest {
    @Container
    static PostgreSQLContainer postgres = new PostgreSQLContainer("postgres:18")
            .withInitScript("rbac-test-db-init.sql");

    @Test
    void lifecycleMembershipAndDormantAlternateDatabaseGuarantees() throws Exception {
        Flyway.configure()
                .dataSource(postgres.getJdbcUrl(), postgres.getUsername(), postgres.getPassword())
                .locations("classpath:db/migration")
                .load().migrate();
        try (Connection connection = DriverManager.getConnection(
                postgres.getJdbcUrl(), postgres.getUsername(), postgres.getPassword());
             Statement sql = connection.createStatement()) {
            assertTrue(value(sql, "SELECT EXISTS(SELECT 1 FROM flyway_schema_history "
                    + "WHERE version='27' AND success)"));
            assertTrue(value(sql, "SELECT NOT has_table_privilege('epms_app', "
                    + "'public.team_leadership_alternates','SELECT,INSERT,UPDATE,DELETE')"));
            assertTrue(value(sql, "SELECT NOT has_table_privilege('epms_rbac_runtime', "
                    + "'public.team_leadership_assignments','INSERT,UPDATE,DELETE')"));
            assertTrue(value(sql, "SELECT NOT has_table_privilege('epms_app', "
                    + "'public.team_leadership_succession_events','INSERT,UPDATE,DELETE')"));
            assertTrue(value(sql, "SELECT NOT EXISTS (SELECT 1 FROM (VALUES"
                    + " ('ORG_ADMIN','OPERATIONAL_ROLE_ASSIGN'),"
                    + " ('ORG_ADMIN','USER_MANAGE'),"
                    + " ('ORG_ADMIN','DEPARTMENT_MANAGE'),"
                    + " ('ORG_ADMIN','PROJECT_READ'),"
                    + " ('PROJECT_MANAGER','PROJECT_READ'),"
                    + " ('PROJECT_MANAGER','PROJECT_CREATE'),"
                    + " ('PROJECT_MANAGER','PROJECT_UPDATE'),"
                    + " ('PROJECT_MANAGER','TASK_ASSIGN'),"
                    + " ('PROJECT_MANAGER','TASK_UPDATE_ASSIGNED'),"
                    + " ('PROJECT_MANAGER','TIMESHEET_SUBMIT_OWN'),"
                    + " ('PROJECT_MANAGER','TIMESHEET_EDIT_OWN_DRAFT'),"
                    + " ('PROJECT_MANAGER','TIMESHEET_READ_TEAM'),"
                    + " ('PROJECT_MANAGER','TIMESHEET_APPROVAL_HISTORY_READ'),"
                    + " ('TEAM_LEAD','PROJECT_READ'),"
                    + " ('TEAM_LEAD','TASK_ASSIGN'),"
                    + " ('TEAM_LEAD','TASK_UPDATE_ASSIGNED'),"
                    + " ('TEAM_LEAD','TIMESHEET_SUBMIT_OWN'),"
                    + " ('TEAM_LEAD','TIMESHEET_EDIT_OWN_DRAFT'),"
                    + " ('TEAM_LEAD','TIMESHEET_READ_TEAM'),"
                    + " ('TEAM_LEAD','TIMESHEET_APPROVE_TEAM'),"
                    + " ('TEAM_LEAD','TIMESHEET_REJECT_TEAM'),"
                    + " ('TEAM_LEAD','TIMESHEET_APPROVAL_HISTORY_READ'),"
                    + " ('ORG_ADMIN','PROJECT_SECTION_TERMINOLOGY_MANAGE'),"
                    + " ('ORG_ADMIN','PROJECT_TEAM_CLASSIFICATION_MANAGE'),"
                    + " ('ORG_ADMIN','PROJECT_MANAGER_APPOINT'),"
                    + " ('ORG_ADMIN','PAD_MANAGER_APPOINT'),"
                    + " ('ORG_ADMIN','PROJECT_MANAGEMENT_ALTERNATE_MANAGE'),"
                    + " ('ORG_ADMIN','PROJECT_GOVERNANCE_DISPUTE_RESOLVE'),"
                    + " ('PROJECT_MANAGER','PROJECT_DEVELOPMENT_TEAM_ALLOCATE'),"
                    + " ('PROJECT_MANAGER','PROJECT_PAD_TEAM_REQUEST'),"
                    + " ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_TEAM_ALLOCATE'),"
                    + " ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_OVERSIGHT_READ'),"
                    + " ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_REVIEW_COORDINATE'),"
                    + " ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_RETURN_COORDINATE'),"
                    + " ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_DELIVERY_COORDINATE'),"
                    + " ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_CLOSEOUT_VERIFY')"
                    + ") expected(role_code,permission_code) WHERE NOT EXISTS ("
                    + " SELECT 1 FROM public.security_role_permissions rp"
                    + " JOIN public.security_roles r USING(role_id)"
                    + " JOIN public.security_permissions p USING(permission_id)"
                    + " WHERE r.code=expected.role_code AND p.code=expected.permission_code"
                    + " AND r.is_active AND p.is_active))"));
            assertTrue(value(sql, "SELECT NOT EXISTS (SELECT 1 FROM public.security_user_roles)"));
            assertTrue(value(sql, "SELECT count(*)=2 FROM public.project_operational_functions"));
            assertTrue(value(sql, "SELECT count(*)=4 FROM public.project_team_functions"));
            assertTrue(value(sql, "SELECT count(*)=3 FROM public.project_team_functions "
                    + "WHERE operational_function_code='PROJECT_ASSURANCE_DELIVERY'"));
            assertTrue(value(sql, "SELECT NOT has_table_privilege('epms_app', "
                    + "'public.project_team_functions','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')"));
            assertThrows(SQLException.class, () -> sql.execute("UPDATE public.project_team_functions "
                    + "SET operational_function_code='PROJECT_MANAGEMENT' WHERE code='REVIEW'"));
            UUID org = id(sql, "INSERT INTO public.organizations(name) "
                    + "VALUES ('Team Schema Test') RETURNING organization_id");
            UUID actor = newUser(sql, org, "actor");
            verifyProjectFoundation(sql, org, actor);
            verifyTerminologyFoundation(sql, org);
            verifyRelationshipFoundation(sql);
            verifyProjectSecurityReconciliation(sql);
            UUID leader = newUser(sql, org, "leader");
            UUID alternate = newUser(sql, org, "alternate");
            UUID third = newUser(sql, org, "third");
            EmployeeJobFixture.seed(connection, leader, "TEAM_LEAD");
            EmployeeJobFixture.seed(connection, alternate, "TEAM_LEAD");
            EmployeeJobFixture.seed(connection, third, "TEAM_LEAD");
            UUID teamA = id(sql, "INSERT INTO public.teams(organization_id,name) VALUES ('"
                    + org + "','Alpha Team') RETURNING team_id");
            UUID teamB = id(sql, "INSERT INTO public.teams(organization_id,name) VALUES ('"
                    + org + "','Beta Team') RETURNING team_id");
            assertTrue(value(sql, "SELECT lifecycle_status='PENDING_SETUP' AND NOT is_active "
                    + "FROM public.teams WHERE team_id='" + teamA + "'"));
            assertThrows(SQLException.class, () -> sql.execute("INSERT INTO public.teams(organization_id,name) "
                    + "VALUES ('" + org + "',' alpha   team ' )"));
            UUID teamC = id(sql, "INSERT INTO public.teams(organization_id,name) VALUES ('"
                    + org + "','Archived Team') RETURNING team_id");
            assertThrows(SQLException.class, () -> sql.execute("UPDATE public.teams SET lifecycle_status='ARCHIVED',is_archived=true, "
                    + "archived_at=clock_timestamp(),archive_reason='Cancelled during setup' "
                    + "WHERE team_id='" + teamC + "'"));
            sql.execute("INSERT INTO public.security_user_roles(user_id,role_id) SELECT '" + actor
                    + "',role_id FROM public.security_roles WHERE code='SYSTEM_ADMIN'");
            id(sql, "SELECT public.epms_team_transition('" + actor + "','" + teamC
                    + "','ARCHIVED','Cancelled during setup')");
            assertThrows(SQLException.class, () -> sql.execute("UPDATE public.teams "
                    + "SET name='Renamed' WHERE team_id='" + teamC + "'"));

            verifyPadRoleFoundation(sql, actor, leader);
            verifySectionCommands(sql, org, actor);
            verifyClassificationCommands(sql, org, actor, teamB, teamC);
            verifyPadAppointmentPredicate(sql, org, actor, teamA, teamB, teamC);

            UUID membership = id(sql, "INSERT INTO public.team_memberships("
                    + "organization_id,team_id,user_id,membership_period_number) VALUES ('"
                    + org + "','" + teamA + "','" + leader + "',1) RETURNING team_membership_id");
            assertThrows(SQLException.class, () -> sql.execute("INSERT INTO public.team_memberships("
                    + "organization_id,team_id,user_id,membership_period_number) VALUES ('"
                    + org + "','" + teamA + "','" + leader + "',2)"));
            assertThrows(SQLException.class, () -> sql.execute("UPDATE public.team_memberships SET "
                    + "left_at=clock_timestamp(),end_type_code='ADMINISTRATIVE', "
                    + "removal_reason_code='TEAM_REASSIGNMENT',removed_by_user_id='" + actor + "' "
                    + "WHERE team_membership_id='" + membership + "'"));
            sql.execute("UPDATE public.team_memberships SET "
                    + "left_at=clock_timestamp(),end_type_code='ADMINISTRATIVE', "
                    + "removal_reason_code='TEAM_REASSIGNMENT',removal_comment='Reassigned', "
                    + "removed_by_user_id='" + actor + "' WHERE team_membership_id='" + membership + "'");
            assertThrows(SQLException.class, () -> sql.execute("UPDATE public.team_memberships SET "
                    + "removal_comment='Tampered' WHERE team_membership_id='" + membership + "'"));

            UUID alternateMembership = id(sql, "INSERT INTO public.team_memberships("
                    + "organization_id,team_id,user_id,membership_period_number) VALUES ('"
                    + org + "','" + teamA + "','" + alternate + "',1) RETURNING team_membership_id");
            UUID thirdMembership = id(sql, "INSERT INTO public.team_memberships("
                    + "organization_id,team_id,user_id,membership_period_number) VALUES ('"
                    + org + "','" + teamA + "','" + third + "',1) RETURNING team_membership_id");
            id(sql, "INSERT INTO public.team_leadership_alternates("
                    + "team_membership_id,organization_id,team_id,user_id,priority,designated_by_user_id) VALUES ('"
                    + alternateMembership + "','"
                    + org + "','" + teamA + "','" + alternate + "',1,'" + actor
                    + "') RETURNING team_leadership_alternate_id");
            id(sql, "INSERT INTO public.team_leadership_alternates("
                    + "team_membership_id,organization_id,team_id,user_id,priority,designated_by_user_id) VALUES ('"
                    + thirdMembership + "','" + org + "','" + teamA + "','" + third + "',2,'" + actor
                    + "') RETURNING team_leadership_alternate_id");
            assertThrows(SQLException.class, () -> sql.execute("INSERT INTO public.team_leadership_alternates("
                    + "team_membership_id,organization_id,team_id,user_id,priority,designated_by_user_id) VALUES ('"
                    + alternateMembership + "','" + org + "','" + teamB + "','" + alternate + "',1,'" + actor + "')"));
            assertThrows(SQLException.class, () -> sql.execute("INSERT INTO public.team_leadership_alternates("
                    + "team_membership_id,organization_id,team_id,user_id,priority,designated_by_user_id) VALUES ('"
                    + membership + "','" + org + "','" + teamA + "','" + leader + "',3,'" + actor + "')"));
            assertTrue(value(sql, "SELECT NOT EXISTS (SELECT 1 FROM public.security_user_roles "
                    + "WHERE user_id='" + alternate + "')"));
        }
    }

    private static void verifyRelationshipFoundation(Statement sql) throws SQLException {
        assertTrue(value(sql, "SELECT count(*)=4 FROM public.project_team_participation_end_reasons"));
        assertTrue(value(sql, "SELECT count(*)=0 FROM public.project_management_assignments"));
        assertTrue(value(sql, "SELECT count(*)=0 FROM public.project_team_participations"));
        assertThrows(SQLException.class, () -> sql.execute("INSERT INTO public.project_management_assignments DEFAULT VALUES"));
        assertThrows(SQLException.class, () -> sql.execute("INSERT INTO public.project_team_participations DEFAULT VALUES"));
        assertThrows(SQLException.class, () -> sql.execute("TRUNCATE public.project_management_assignments"));
        assertThrows(SQLException.class, () -> sql.execute("TRUNCATE public.project_team_participations"));
        assertThrows(SQLException.class, () -> sql.execute("DELETE FROM public.project_team_participation_end_reasons"));
        assertTrue(value(sql, "SELECT NOT has_table_privilege('epms_app', "
                + "'public.project_management_assignments','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')"));
    }

    private static void verifyTerminologyFoundation(Statement sql, UUID org) throws SQLException {
        assertTrue(value(sql, "SELECT count(*)=2 FROM public.project_organizational_sections"));
        assertTrue(value(sql, "SELECT bool_and(uuid_extract_version(section_id)=7 AND version=0) "
                + "FROM public.project_organizational_sections"));
        assertThrows(SQLException.class, () -> sql.execute("UPDATE public.project_organizational_sections "
                + "SET display_name='Changed'"));
        assertThrows(SQLException.class, () -> sql.execute("DELETE FROM public.project_organizational_sections"));
        assertThrows(SQLException.class, () -> sql.execute("TRUNCATE public.project_section_naming_history"));
        assertThrows(SQLException.class, () -> sql.execute("TRUNCATE public.project_team_classifications"));
        assertThrows(SQLException.class, () -> sql.execute("UPDATE public.project_operational_functions "
                + "SET default_display_name='Changed'"));
        assertTrue(value(sql, "SELECT count(*)=0 FROM public.project_team_classifications"));
        assertTrue(value(sql, "SELECT NOT has_table_privilege('epms_app', "
                + "'public.project_organizational_sections','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')"));
    }

    private static void verifyProjectFoundation(Statement sql, UUID org, UUID actor) throws SQLException {
        assertTrue(value(sql, "SELECT count(*)=8 FROM public.project_lifecycle_statuses"));
        assertTrue(value(sql, "SELECT count(*)=2 FROM public.project_setup_statuses"));
        String prefix = "INSERT INTO public.projects(organization_id,created_by_user_id,"
                + "updated_by_user_id,name) VALUES ('" + org + "','" + actor + "','" + actor + "',";
        UUID project = id(sql, prefix + "'Foundation Project') RETURNING project_id");
        String filter = " WHERE project_id='" + project + "'";
        assertTrue(value(sql, "SELECT setup_status_code='PENDING_SETUP' AND lifecycle_status_code IS NULL "
                + "AND start_date IS NULL AND end_date IS NULL FROM public.projects" + filter));
        assertTrue(value(sql, "SELECT uuid_extract_version(project_id)=7 FROM public.projects" + filter));
        assertThrows(SQLException.class, () -> sql.execute(prefix + "' foundation   project ')"));
        assertThrows(SQLException.class, () -> sql.execute("UPDATE public.projects SET "
                + "start_date='2027-02-01',end_date='2027-01-01'" + filter));
        assertThrows(SQLException.class, () -> sql.execute("UPDATE public.projects SET "
                + "setup_status_code='FINALIZED',lifecycle_status_code='PLANNED',"
                + "start_date='2027-01-01',end_date='2027-02-01'" + filter));
        assertThrows(SQLException.class, () -> sql.execute("DELETE FROM public.projects" + filter));
        assertThrows(SQLException.class, () -> sql.execute("TRUNCATE public.project_status_history"));
        assertTrue(value(sql, "SELECT NOT has_table_privilege('epms_app',"
                + "'public.projects','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')"));
    }

    private static void verifyProjectSecurityReconciliation(Statement sql) throws SQLException {
        assertThrows(SQLException.class, () -> sql.execute("UPDATE public.project_setup_statuses "
                + "SET display_name=display_name WHERE code='PENDING_SETUP'"));
        assertThrows(SQLException.class, () -> sql.execute("UPDATE public.project_lifecycle_statuses "
                + "SET display_name=display_name WHERE code='PLANNED'"));
        assertThrows(SQLException.class, () -> sql.execute("DELETE FROM public.project_lifecycle_statuses "
                + "WHERE code='PLANNED'"));
        assertThrows(SQLException.class, () -> sql.execute("INSERT INTO public.project_setup_statuses "
                + "(code,display_name,sort_order) VALUES ('UNAPPROVED','Unapproved',30)"));
        assertThrows(SQLException.class, () -> sql.execute("TRUNCATE public.projects CASCADE"));
        assertThrows(SQLException.class, () -> sql.execute("INSERT INTO public.project_status_history "
                + "(organization_id,project_id,new_status_code) SELECT organization_id,project_id,'PLANNED' "
                + "FROM public.projects"));
        assertTrue(value(sql, "SELECT count(*)=2 FROM public.project_setup_statuses"));
        assertTrue(value(sql, "SELECT count(*)=8 FROM public.project_lifecycle_statuses"));
        assertTrue(value(sql, "SELECT count(*)=0 FROM public.project_status_history"));
    }

    private static void verifyPadRoleFoundation(Statement sql, UUID actor, UUID target) throws SQLException {
        assertTrue(value(sql, "SELECT EXISTS (SELECT 1 FROM public.security_roles "
                + "WHERE code='PROJECT_ASSURANCE_DELIVERY_MANAGER' AND is_active)"));
        assertTrue(value(sql, "SELECT NOT EXISTS (SELECT 1 FROM (VALUES"
                    + " ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_TEAM_ALLOCATE'),"
                    + " ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_OVERSIGHT_READ'),"
                    + " ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_REVIEW_COORDINATE'),"
                    + " ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_RETURN_COORDINATE'),"
                    + " ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_DELIVERY_COORDINATE'),"
                    + " ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_CLOSEOUT_VERIFY')"
                    + ") expected(role_code,permission_code) WHERE NOT EXISTS ("
                    + " SELECT 1 FROM public.security_role_permissions rp"
                    + " JOIN public.security_roles r USING(role_id)"
                    + " JOIN public.security_permissions p USING(permission_id)"
                    + " WHERE r.code=expected.role_code AND p.code=expected.permission_code"
                    + " AND r.is_active AND p.is_active))"));
        assertTrue(value(sql, "SELECT count(*)=6 FROM public.security_role_permissions rp "
                + "JOIN public.security_roles r USING(role_id) "
                + "WHERE r.code='PROJECT_ASSURANCE_DELIVERY_MANAGER'"));
        SQLException direct = assertThrows(SQLException.class, () -> sql.execute(
                "INSERT INTO public.security_user_roles(user_id,role_id) SELECT '" + target
                + "',role_id FROM public.security_roles WHERE code='PROJECT_ASSURANCE_DELIVERY_MANAGER'"));
        assertEquals("42501", direct.getSQLState());
        sql.execute("SET ROLE epms_rbac_runtime");
        try {
            SQLException generic = assertThrows(SQLException.class, () -> sql.execute(
                    "SELECT public.epms_rbac_assign_role('" + actor + "','" + target
                    + "','PROJECT_ASSURANCE_DELIVERY_MANAGER','Unauthorized PAD assignment')"));
            assertEquals("42501", generic.getSQLState());
        } finally {
            sql.execute("RESET ROLE");
        }
        assertTrue(value(sql, "SELECT NOT EXISTS (SELECT 1 FROM public.security_user_roles x "
                + "JOIN public.security_roles r USING(role_id) "
                + "WHERE r.code='PROJECT_ASSURANCE_DELIVERY_MANAGER')"));
        assertTrue(value(sql, "SELECT NOT EXISTS (SELECT 1 FROM public.security_effective_user_permissions "
                + "WHERE permission_code LIKE 'PROJECT_PAD_%')"));
    }

    private static void verifySectionCommands(Statement sql, UUID org, UUID unauthorized) throws SQLException {
        UUID admin = newUser(sql, org, "terminology-admin");
        sql.execute("INSERT INTO public.security_user_roles(user_id,role_id) SELECT '" + admin
                + "',role_id FROM public.security_roles WHERE code='ORG_ADMIN'");
        UUID section = id(sql, "SELECT section_id FROM public.project_organizational_sections "
                + "WHERE operational_function_code='PROJECT_MANAGEMENT'");
        String command = "SELECT public.epms_project_command_section_terminology_audited('";
        String edit = "','" + section + "',0,'Engineering Management','Engineering Manager','Description',false,false,NULL)";
        sql.execute("SET ROLE epms_rbac_runtime");
        try {
            assertTrue(value(sql, command + unauthorized + edit + " IS NULL"));
            assertTrue(value(sql, command + admin + edit + "=1"));
            assertEquals("40001", assertThrows(SQLException.class,
                    () -> sql.execute(command + admin + edit)).getSQLState());
            assertTrue(value(sql, command + admin + "','" + section
                    + "',1,NULL,NULL,NULL,true,false,NULL)=2"));
        } finally {
            sql.execute("RESET ROLE");
        }
        assertTrue(value(sql, "SELECT count(*)=2 AND bool_and(changed_by_user_id='" + admin
                + "') FROM public.project_section_naming_history"));
        assertTrue(value(sql, "SELECT s.version=2 AND s.display_name=f.default_display_name "
                + "AND s.manager_display_title=f.default_manager_title AND s.description='Description' "
                + "FROM public.project_organizational_sections s JOIN public.project_operational_functions f "
                + "ON f.code=s.operational_function_code WHERE s.section_id='" + section + "'"));
        assertThrows(SQLException.class, () -> sql.execute("DELETE FROM public.project_section_naming_history"));
    }

    private static String classificationCommand(UUID actor, UUID team, UUID section,
                                                String function, long version) {
        return "SELECT public.epms_project_command_team_classification_audited('" + actor + "','" + team
                + "','" + section + "','" + function + "'," + version + ",'Classification test')";
    }

    private static void verifyClassificationCommands(Statement sql, UUID org, UUID unauthorized,
                                                     UUID team, UUID archived) throws SQLException {
        UUID admin = newUser(sql, org, "classification-admin");
        sql.execute("INSERT INTO public.security_user_roles(user_id,role_id) SELECT '" + admin
                + "',role_id FROM public.security_roles WHERE code='ORG_ADMIN'");
        UUID development = id(sql, "SELECT section_id FROM public.project_organizational_sections "
                + "WHERE operational_function_code='PROJECT_MANAGEMENT'");
        UUID pad = id(sql, "SELECT section_id FROM public.project_organizational_sections "
                + "WHERE operational_function_code='PROJECT_ASSURANCE_DELIVERY'");
        UUID first;
        sql.execute("SET ROLE epms_rbac_runtime");
        try {
            assertTrue(value(sql, classificationCommand(unauthorized, team, development, "DEVELOPMENT", -1)
                    + " IS NULL"));
            assertTrue(value(sql, classificationCommand(admin, archived, development, "DEVELOPMENT", -1)
                    + " IS NULL"));
            assertEquals("22023", assertThrows(SQLException.class, () -> sql.execute(
                    classificationCommand(admin, team, development, "REVIEW", -1))).getSQLState());
            first = id(sql, classificationCommand(admin, team, development, "DEVELOPMENT", -1));
            assertEquals(first, id(sql, classificationCommand(admin, team, development, "DEVELOPMENT", 0)));
            assertEquals("40001", assertThrows(SQLException.class, () -> sql.execute(
                    classificationCommand(admin, team, pad, "REVIEW", -1))).getSQLState());
        } finally {
            sql.execute("RESET ROLE");
        }
        verifyClassificationParticipation(sql, org, admin, team, pad, first);
        assertThrows(SQLException.class, () -> sql.execute("UPDATE public.project_team_classifications "
                + "SET classification_reason='Tampered' WHERE classification_id='" + first + "'"));
        assertThrows(SQLException.class, () -> sql.execute("DELETE FROM public.project_team_classifications"));
    }

    private static void verifyClassificationParticipation(Statement sql, UUID org, UUID admin,
                                                          UUID team, UUID pad, UUID first) throws SQLException {
        UUID project = id(sql, "SELECT project_id FROM public.projects WHERE organization_id='" + org + "'");
        // Test-only fixture: isolate classification constraints from Project setup commands.
        Connection connection = sql.getConnection();
        connection.setAutoCommit(false);
        try {
            sql.execute("ALTER TABLE public.project_team_participations DISABLE TRIGGER trg_project_participation_closed");
            UUID participation = id(sql, "INSERT INTO public.project_team_participations(organization_id,project_id,"
                    + "team_id,team_function_code,classification_id,assigned_by_user_id) VALUES ('" + org + "','"
                    + project + "','" + team + "','DEVELOPMENT','" + first + "','" + admin
                    + "') RETURNING participation_id");
            sql.execute("SET CONSTRAINTS public.trg_alt_eligibility_project_team_participations IMMEDIATE");
            sql.execute("ALTER TABLE public.project_team_participations ENABLE TRIGGER trg_project_participation_closed");
            connection.commit();
            connection.setAutoCommit(true);
            sql.execute("SET ROLE epms_rbac_runtime");
            try {
                assertEquals("23514", assertThrows(SQLException.class, () -> sql.execute(
                        classificationCommand(admin, team, pad, "REVIEW", 0))).getSQLState());
            } finally {
                sql.execute("RESET ROLE");
            }
            String close = "UPDATE public.project_team_participations SET ended_at=clock_timestamp(),"
                    + "ended_by_user_id='" + admin + "',end_reason_code='REASSIGNMENT',end_comment='Fixture ended' "
                    + "WHERE participation_id='" + participation + "'";
            assertEquals("42501", assertThrows(SQLException.class, () -> sql.executeUpdate(close)).getSQLState());
            // Fixture only: use the existing function-owner identity with all closure guards enabled.
            connection.setAutoCommit(false);
            sql.execute("SET LOCAL ROLE epms_rbac_function_owner");
            assertEquals(1, sql.executeUpdate(close));
            verifyParticipationTemporalGuard(sql, participation);
            connection.commit();
        } finally {
            if (!connection.getAutoCommit()) {
                connection.rollback();
                connection.setAutoCommit(true);
            }
        }
        sql.execute("SET ROLE epms_rbac_runtime");
        try {
            assertNotEquals(first, id(sql, classificationCommand(admin, team, pad, "REVIEW", 0)));
        } finally {
            sql.execute("RESET ROLE");
        }
        assertTrue(value(sql, "SELECT count(*)=2 AND count(*) FILTER (WHERE ended_at IS NULL)=1 "
                + "FROM public.project_team_classifications WHERE team_id='" + team + "'"));
        assertTrue(value(sql, "SELECT c.ended_at IS NOT NULL AND c.team_function_code='DEVELOPMENT' "
                + "FROM public.project_team_participations p JOIN public.project_team_classifications c "
                + "ON c.classification_id=p.classification_id WHERE p.classification_id='" + first + "'"));
    }

    private static void verifyParticipationTemporalGuard(Statement sql, UUID participation) throws SQLException {
        Connection connection = sql.getConnection();
        String prefix = "INSERT INTO public.project_team_participations(organization_id,project_id,team_id,"
                + "team_function_code,classification_id,assigned_by_user_id,assigned_at) SELECT organization_id,"
                + "project_id,team_id,team_function_code,classification_id,assigned_by_user_id,";
        String from = " FROM public.project_team_participations WHERE participation_id='" + participation + "'";
        java.sql.Savepoint rejected = connection.setSavepoint();
        try {
            assertEquals("23514", assertThrows(SQLException.class, () -> sql.execute(
                    prefix + "assigned_at" + from)).getSQLState());
        } finally {
            connection.rollback(rejected);
            connection.releaseSavepoint(rejected);
        }
        java.sql.Savepoint adjacent = connection.setSavepoint();
        try {
            UUID next = id(sql, prefix + "ended_at" + from + " RETURNING participation_id");
            assertNotEquals(participation, next);
            assertTrue(value(sql, "SELECT count(*)=1 FROM public.project_team_participations"
                    + " WHERE participation_id='" + next + "' AND ended_at IS NULL"));
        } finally {
            // Keep the surrounding classification test's closed-participation fixture intact.
            connection.rollback(adjacent);
            connection.releaseSavepoint(adjacent);
        }
    }

    private static boolean padAuthority(Statement sql, UUID user, UUID section) throws SQLException {
        return value(sql, "SELECT public.epms_project_pad_has_authority('" + user + "','" + section
                + "','PROJECT_PAD_OVERSIGHT_READ')");
    }

    private static void padRoleFixture(Statement sql, UUID user) throws SQLException {
        EmployeeJobFixture.seed(sql.getConnection(), user, "PAD_MANAGER");
        sql.execute("INSERT INTO public.security_user_roles(user_id,role_id) SELECT '" + user
                + "',role_id FROM public.security_roles WHERE code='PROJECT_ASSURANCE_DELIVERY_MANAGER'");
    }

    private static void padAppointmentFixture(Statement sql, UUID org, UUID section, UUID user,
                                              UUID admin, String type, String priority) throws SQLException {
        sql.execute("INSERT INTO public.project_management_assignments(organization_id,section_id,"
                + "operational_function_code,user_id,assignment_type,alternate_priority,appointed_by_user_id) "
                + "VALUES ('" + org + "','" + section + "','PROJECT_ASSURANCE_DELIVERY','" + user + "','"
                + type + "'," + priority + ",'" + admin + "')");
    }

    private static void verifyPadAppointmentPredicate(Statement sql, UUID org, UUID admin,
                                                      UUID unclassified, UUID review, UUID archived) throws SQLException {
        UUID pad = id(sql, "SELECT section_id FROM public.project_organizational_sections "
                + "WHERE operational_function_code='PROJECT_ASSURANCE_DELIVERY'");
        UUID development = id(sql, "SELECT section_id FROM public.project_organizational_sections "
                + "WHERE operational_function_code='PROJECT_MANAGEMENT'");
        assertFalse(padAuthority(sql, admin, pad));
        // Disposable fixture only: rollback restores all rows and production guards.
        Connection connection = sql.getConnection();
        connection.setAutoCommit(false);
        try {
            UUID permanent = newUser(sql, org, "pad-permanent");
            UUID acting = newUser(sql, org, "pad-acting");
            UUID alternate = newUser(sql, org, "pad-alternate");
            sql.execute("ALTER TABLE public.security_user_roles DISABLE TRIGGER trg_pad_assignment_closed");
            sql.execute("ALTER TABLE public.project_management_assignments DISABLE TRIGGER trg_project_management_closed");
            sql.execute("ALTER TABLE public.project_management_assignments "
                    + "DISABLE TRIGGER trg_project_management_period_guard");
            padRoleFixture(sql, permanent);
            padRoleFixture(sql, acting);
            padRoleFixture(sql, alternate);
            assertFalse(padAuthority(sql, permanent, pad));
            assertPadReadDenied(sql, "SELECT * FROM public.epms_team_command_profiles('"
                    + permanent + "',NULL,10,0)");
            padAppointmentFixture(sql, org, pad, permanent, admin, "PERMANENT", "NULL");
            padAppointmentFixture(sql, org, pad, alternate, admin, "ALTERNATE", "1");
            assertTrue(padAuthority(sql, permanent, pad));
            assertFalse(padAuthority(sql, permanent, development));
            assertFalse(padAuthority(sql, alternate, pad));
            assertFalse(value(sql, "SELECT public.epms_project_pad_has_authority('" + permanent + "','"
                    + pad + "','PAD_MANAGER_APPOINT')"));
            java.sql.Savepoint overlap = connection.setSavepoint();
            try {
                assertEquals("23514", assertThrows(SQLException.class, () ->
                        padAppointmentFixture(sql, org, pad, acting, admin, "ACTING", "NULL")).getSQLState());
            } finally {
                connection.rollback(overlap);
                connection.releaseSavepoint(overlap);
            }
            // Legacy V53 predicate fixture only: exercise defensive behavior for an impossible
            // simultaneous incumbent state. All changes, including this DDL, are rolled back.
            sql.execute("SET CONSTRAINTS "
                    + "public.trg_alt_eligibility_project_management_assignments IMMEDIATE");
            sql.execute("ALTER TABLE public.project_management_assignments "
                    + "DISABLE TRIGGER trg_project_management_temporal_insert");
            padAppointmentFixture(sql, org, pad, acting, admin, "ACTING", "NULL");
            sql.execute("ALTER TABLE public.project_management_assignments "
                    + "ENABLE TRIGGER trg_project_management_temporal_insert");
            assertTrue(padAuthority(sql, acting, pad));
            assertTrue(padProfileVisible(sql, acting, review));
            verifyPadAccountLifecycle(sql, admin, acting, pad);
            java.sql.Savepoint compatibility = connection.setSavepoint();
            try {
                verifyManagementRoleCompatibility(sql, org, admin, permanent, acting, alternate);
            } finally {
                connection.rollback(compatibility);
                connection.releaseSavepoint(compatibility);
            }
            assertFalse(padAuthority(sql, permanent, pad));
            assertPadReadDenied(sql, "SELECT * FROM public.epms_team_command_profiles('"
                    + permanent + "',NULL,10,0)");
            sql.execute("UPDATE public.project_management_assignments SET ended_at=clock_timestamp(),"
                    + "ended_by_user_id='" + admin + "',end_reason='Fixture closed' WHERE user_id='" + acting + "'");
            assertFalse(padAuthority(sql, acting, pad));
            assertTrue(padAuthority(sql, permanent, pad));
            verifyPadReadScope(sql, org, admin, permanent, alternate, unclassified, review, archived);
            sql.execute("UPDATE public.security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id='"
                    + admin + "' WHERE user_id='" + permanent + "' AND role_id=(SELECT role_id"
                    + " FROM public.security_roles WHERE code='PROJECT_ASSURANCE_DELIVERY_MANAGER')");
            assertFalse(padAuthority(sql, permanent, pad));
            assertFalse(padProfileVisible(sql, permanent, review));
            assertTrue(padProfileVisible(sql, permanent, unclassified));
        } finally {
            connection.rollback();
            connection.setAutoCommit(true);
        }
        assertTrue(value(sql, "SELECT NOT has_function_privilege('epms_rbac_runtime',"
                + "'public.epms_project_pad_has_authority(uuid,uuid,text)','EXECUTE')"));
    }

    private static void verifyManagementRoleCompatibility(Statement sql, UUID org, UUID admin,
                                                          UUID permanent, UUID acting, UUID alternate)
            throws SQLException {
        UUID unrelated = newUser(sql, org, "management-unrelated");
        EmployeeJobFixture.department(sql.getConnection(), unrelated, "PROJECT_MANAGEMENT");
        UUID memberRole = id(sql, "INSERT INTO public.security_user_roles(user_id,role_id) SELECT '"
                + unrelated + "',role_id FROM public.security_roles WHERE code='MEMBER' RETURNING assignment_id");
        assertPadReadDenied(sql, "UPDATE public.security_user_roles SET role_id=(SELECT role_id"
                + " FROM public.security_roles WHERE code='PROJECT_ASSURANCE_DELIVERY_MANAGER')"
                + " WHERE assignment_id='" + memberRole + "'");
        sql.execute("SET LOCAL ROLE epms_rbac_runtime");
        try {
            for (UUID target : new UUID[]{permanent, acting, alternate}) {
                assertPadReadDenied(sql, "SELECT public.epms_rbac_assign_role('" + admin + "','"
                        + target + "','PROJECT_MANAGER','Incompatible management fixture')");
            }
            id(sql, "SELECT public.epms_rbac_assign_role('" + admin + "','" + unrelated
                    + "','PROJECT_MANAGER','Compatible management fixture')");
        } finally {
            sql.execute("RESET ROLE");
        }
        // An open alternate designation remains incompatible even without its PAD role.
        sql.execute("UPDATE public.security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id='"
                + admin + "' WHERE user_id='" + alternate + "'");
        assertPadReadDenied(sql, "INSERT INTO public.security_user_roles(user_id,role_id) SELECT '"
                + alternate + "',role_id FROM public.security_roles WHERE code='PROJECT_MANAGER'");
        assertPadReadDenied(sql, "UPDATE public.security_user_roles SET revoked_at=NULL,revoked_by_user_id=NULL"
                + " WHERE user_id='" + alternate + "'");
    }

    private static void verifyPadAccountLifecycle(Statement sql, UUID admin, UUID acting, UUID pad)
            throws SQLException {
        Connection connection = sql.getConnection();
        for (String operation : new String[]{"PLANNED_DEACTIVATION", "PLANNED_ARCHIVAL"}) {
            java.sql.Savepoint point = connection.setSavepoint();
            try {
                id(sql, "SELECT public.epms_team_disable_account('" + admin + "','" + acting + "','"
                        + operation + "','PAD lifecycle fixture')");
                assertFalse(padAuthority(sql, acting, pad));
                assertTrue(value(sql, "SELECT NOT is_active FROM public.users WHERE user_id='" + acting + "'"));
                assertTrue(value(sql, "SELECT NOT EXISTS (SELECT 1 FROM public.security_user_roles"
                        + " WHERE user_id='" + acting + "' AND revoked_at IS NULL)"));
                assertTrue(value(sql, "SELECT EXISTS (SELECT 1 FROM public.security_role_assignment_history"
                        + " WHERE target_user_id='" + acting + "' AND action='REVOKE')"));
                assertPadReadDenied(sql, "SELECT * FROM public.epms_team_command_profiles('"
                        + acting + "',NULL,10,0)");
            } finally {
                connection.rollback(point);
                connection.releaseSavepoint(point);
            }
            assertTrue(padAuthority(sql, acting, pad));
        }
    }

    private static boolean padProfileVisible(Statement sql, UUID user, UUID team) throws SQLException {
        return value(sql, "SELECT EXISTS (SELECT 1 FROM public.epms_team_command_profiles('"
                + user + "','" + team + "',1,0))");
    }

    private static void assertPadReadDenied(Statement sql, String command) throws SQLException {
        Connection connection = sql.getConnection();
        java.sql.Savepoint point = connection.setSavepoint();
        try {
            assertEquals("42501", assertThrows(SQLException.class, () -> sql.execute(command)).getSQLState());
        } finally {
            connection.rollback(point);
            connection.releaseSavepoint(point);
        }
    }

    private static void verifyPadReadScope(Statement sql, UUID org, UUID admin, UUID permanent,
                                          UUID alternate, UUID unclassified, UUID review, UUID archived)
            throws SQLException {
        UUID developmentTeam = padDevelopmentFixture(sql, org);
        UUID dispatch = id(sql, "INSERT INTO public.team_notification_dispatches(organization_id,team_id,"
                + "lifecycle_event_id,processor_kind) SELECT '" + org + "','" + archived
                + "',event_id,'SYSTEM' FROM public.team_lifecycle_events WHERE team_id='" + archived
                + "' AND to_status='ARCHIVED' RETURNING dispatch_id");
        UUID own = padNoticeFixture(sql, org, dispatch, permanent);
        UUID other = padNoticeFixture(sql, org, dispatch, alternate);
        sql.execute("SET LOCAL ROLE epms_rbac_runtime");
        try {
            assertTrue(padProfileVisible(sql, permanent, review));
            assertFalse(padProfileVisible(sql, permanent, unclassified));
            assertFalse(padProfileVisible(sql, permanent, developmentTeam));
            assertFalse(padProfileVisible(sql, permanent, archived));
            assertTrue(value(sql, "SELECT count(*)=1 AND bool_and(team_id='" + review
                    + "') FROM public.epms_team_command_profiles('" + permanent + "',NULL,10,0)"));
            assertPadReadDenied(sql, "SELECT * FROM public.epms_team_command_profiles('"
                    + alternate + "',NULL,10,0)");
            assertTrue(value(sql, "SELECT count(*)=1 AND bool_and(notification_id='" + own
                    + "') FROM public.epms_team_command_notification_inbox('" + permanent + "',10,0)"));
            sql.execute("SELECT public.epms_team_command_notification_receipt('" + permanent + "','"
                    + own + "','ACKNOWLEDGE')");
            assertPadReadDenied(sql, "SELECT public.epms_team_command_notification_receipt('" + permanent
                    + "','" + other + "','READ')");
            assertPadReadDenied(sql, "SELECT * FROM public.epms_team_command_notification_inbox('"
                    + alternate + "',10,0)");
            assertPadReadDenied(sql, "SELECT * FROM public.epms_team_command_security_alerts('"
                    + permanent + "',false,10,0)");
            assertPadReadDenied(sql, "SELECT * FROM public.epms_team_command_operation_history('"
                    + permanent + "','" + review + "',10,0)");
        } finally {
            sql.execute("RESET ROLE");
        }
        assertTrue(value(sql, "SELECT count(*)=2 FROM public.team_notification_receipts WHERE notification_id='"
                + own + "' AND recipient_user_id='" + permanent + "'"));
        verifyPadDualRoleHistory(sql, admin, permanent, unclassified, review);
    }

    private static UUID padDevelopmentFixture(Statement sql, UUID org) throws SQLException {
        UUID classifier = newUser(sql, org, "pad-read-classifier");
        sql.execute("INSERT INTO public.security_user_roles(user_id,role_id) SELECT '" + classifier
                + "',role_id FROM public.security_roles WHERE code='ORG_ADMIN'");
        UUID team = id(sql, "INSERT INTO public.teams(organization_id,name) VALUES ('"
                + org + "','PAD read Development fixture') RETURNING team_id");
        UUID section = id(sql, "SELECT section_id FROM public.project_organizational_sections"
                + " WHERE operational_function_code='PROJECT_MANAGEMENT'");
        id(sql, classificationCommand(classifier, team, section, "DEVELOPMENT", -1));
        return team;
    }

    private static UUID padNoticeFixture(Statement sql, UUID org, UUID dispatch, UUID user) throws SQLException {
        return id(sql, "INSERT INTO public.team_notifications(dispatch_id,organization_id,recipient_user_id,"
                + "audience,kind,severity) VALUES ('" + dispatch + "','" + org + "','" + user
                + "','PERSONAL','TEAM_ARCHIVED','INFO') RETURNING notification_id");
    }

    private static void verifyPadDualRoleHistory(Statement sql, UUID admin, UUID user,
                                                UUID ownTeam, UUID unrelatedPad) throws SQLException {
        sql.execute("SET LOCAL ROLE epms_rbac_runtime");
        try {
            UUID membership = id(sql, "SELECT public.epms_team_command_join_member('" + admin + "','"
                    + ownTeam + "','" + user + "','PAD dual role fixture')");
            id(sql, "SELECT public.epms_team_command_assign_permanent('" + admin + "','" + ownTeam + "','"
                    + membership + "','PAD dual role fixture')");
            assertTrue(padProfileVisible(sql, user, ownTeam));
            assertTrue(padProfileVisible(sql, user, unrelatedPad));
            assertTrue(value(sql, "SELECT EXISTS (SELECT 1 FROM public.epms_team_command_operation_history('"
                    + user + "','" + ownTeam + "',10,0))"));
            assertPadReadDenied(sql, "SELECT * FROM public.epms_team_command_operation_history('"
                    + user + "','" + unrelatedPad + "',10,0)");
        } finally {
            sql.execute("RESET ROLE");
        }
    }

    private static UUID newUser(Statement statement, UUID org, String prefix) throws SQLException {
        return id(statement, "INSERT INTO public.users(organization_id,account_type_id,"
                + "first_name,last_name,email) SELECT '" + org + "',account_type_id,'"
                + prefix + "','Test','" + prefix + UUID.randomUUID()
                + "@example.invalid' FROM public.account_types WHERE code='HUMAN' RETURNING user_id");
    }

    private static UUID id(Statement statement, String sql) throws SQLException {
        try (ResultSet rs = statement.executeQuery(sql)) {
            assertTrue(rs.next());
            return rs.getObject(1, UUID.class);
        }
    }

    private static boolean value(Statement statement, String sql) throws SQLException {
        try (ResultSet rs = statement.executeQuery(sql)) {
            assertTrue(rs.next());
            return rs.getBoolean(1);
        }
    }
}
