package com.jamesstevens.epms.task;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;
import java.util.List;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;

@Testcontainers
class TaskPhysicalSchemaIntegrationTest {
    private static final List<String> TABLES = List.of(
            "task_lifecycle_statuses", "task_priorities", "task_hold_reasons", "task_cancellation_reasons",
            "assignment_end_reasons", "tasks", "task_assignments", "task_dependencies", "task_status_history");
    private static final List<String> ROLES = List.of(
            "epms_app", "epms_rbac_runtime", "epms_bootstrap_runtime", "epms_rbac_function_owner",
            "epms_bootstrap_owner", "epms_auth_function_owner", "epms_attachment_scanner");

    @Container
    static PostgreSQLContainer postgres = new PostgreSQLContainer("postgres:18")
            .withInitScript("rbac-test-db-init.sql");

    @BeforeAll
    static void migrate() {
        for (String version : List.of("61", "67", "70", "128")) {
            Flyway.configure().dataSource(postgres.getJdbcUrl(), postgres.getUsername(), postgres.getPassword())
                    .locations("classpath:db/migration").target(version).load().migrate();
        }
        Flyway.configure().dataSource(postgres.getJdbcUrl(), postgres.getUsername(), postgres.getPassword())
                .locations("classpath:db/migration").target("128").load().validate();
    }

    @Test
    void catalogsAndDefaultsMatchApprovedPolicy() throws SQLException {
        try (Connection connection = connect()) {
            assertEquals("TO_DO,IN_PROGRESS,IN_REVIEW,RETURNED,ON_HOLD,COMPLETED,CANCELLED", scalar(connection,
                    "SELECT string_agg(code,',' ORDER BY sort_order) FROM public.task_lifecycle_statuses"));
            assertEquals("LOW,MEDIUM,HIGH,CRITICAL", scalar(connection,
                    "SELECT string_agg(code,',' ORDER BY sort_order) FROM public.task_priorities"));
            assertTrue(flag(connection, "SELECT column_default LIKE '%MEDIUM%' FROM information_schema.columns "
                    + "WHERE table_schema='public' AND table_name='tasks' AND column_name='priority_code'"));
            assertTrue(flag(connection, "SELECT count(*)=0 FROM public.tasks"));
        }
    }

    @Test
    void foundationIsClosedToApplicationAndDirectWrites() throws SQLException {
        try (Connection connection = connect()) {
            for (String table : TABLES) {
                for (String role : ROLES) {
                    for (String privilege : List.of("SELECT", "INSERT", "UPDATE", "DELETE", "TRUNCATE")) {
                        try (var query = connection.prepareStatement("SELECT has_table_privilege(?,?,?)")) {
                            query.setString(1, role);
                            query.setString(2, "public." + table);
                            query.setString(3, privilege);
                            try (var result = query.executeQuery()) {
                                assertTrue(result.next());
                                assertFalse(result.getBoolean(1), role + " " + table + " " + privilege);
                            }
                        }
                    }
                }
            }
            try (var statement = connection.createStatement()) {
                SQLException insert = assertThrows(SQLException.class, () -> statement.execute(
                        "INSERT INTO public.task_priorities(code,display_name,sort_order) VALUES ('X','X',99)"));
                assertEquals("42501", insert.getSQLState());
                SQLException update = assertThrows(SQLException.class, () -> statement.execute(
                        "UPDATE public.task_priorities SET display_name='Changed' WHERE code='MEDIUM'"));
                assertEquals("42501", update.getSQLState());
                SQLException delete = assertThrows(SQLException.class, () -> statement.execute(
                        "DELETE FROM public.task_status_history"));
                assertEquals("42501", delete.getSQLState());
                SQLException truncate = assertThrows(SQLException.class, () -> statement.execute(
                        "TRUNCATE public.task_status_history"));
                assertEquals("42501", truncate.getSQLState());
            }
        }
    }

    @Test
    void structuralConstraintsAreInstalled() throws SQLException {
        try (Connection connection = connect()) {
            assertTrue(flag(connection, "SELECT count(*)=5 FROM pg_constraint WHERE "
                    + "conrelid='public.tasks'::regclass AND convalidated AND conname IN "
                    + "('ck_task_dates','ck_task_resume','ck_task_completion',"
                    + "'ck_task_cancellation','ck_task_archival')"));
            assertTrue(flag(connection, "SELECT indisunique AND indisvalid AND indpred IS NOT NULL "
                    + "FROM pg_index WHERE indexrelid='public.ux_task_current_assignment'::regclass"));
            assertTrue(flag(connection, "SELECT count(*)=1 FROM pg_constraint "
                    + "WHERE conrelid='public.tasks'::regclass AND "
                    + "confrelid='public.project_team_participations'::regclass AND convalidated"));
            assertTrue(flag(connection, "SELECT count(*)=2 FROM pg_constraint "
                    + "WHERE conrelid='public.task_dependencies'::regclass AND "
                    + "confrelid='public.tasks'::regclass AND convalidated"));
        }
    }

    private static Connection connect() throws SQLException {
        return DriverManager.getConnection(postgres.getJdbcUrl(), postgres.getUsername(), postgres.getPassword());
    }

    private static String scalar(Connection connection, String sql) throws SQLException {
        try (var statement = connection.createStatement(); var result = statement.executeQuery(sql)) {
            assertTrue(result.next());
            return result.getString(1);
        }
    }

    private static boolean flag(Connection connection, String sql) throws SQLException {
        try (var statement = connection.createStatement(); var result = statement.executeQuery(sql)) {
            assertTrue(result.next());
            return result.getBoolean(1);
        }
    }
}
