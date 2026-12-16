package com.jamesstevens.epms.testsupport;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.UUID;
import org.springframework.jdbc.core.ConnectionCallback;
import org.springframework.jdbc.core.JdbcTemplate;

/** Establishes explicit job eligibility for legacy integration-test setup only. */
public final class EmployeeJobFixture {
    private EmployeeJobFixture() { }

    public static void seed(JdbcTemplate jdbc, UUID userId, String jobCode) {
        jdbc.execute((ConnectionCallback<Void>) connection -> {
            seed(connection, userId, jobCode);
            return null;
        });
    }

    public static void department(JdbcTemplate jdbc, UUID userId, String code) {
        jdbc.execute((ConnectionCallback<Void>) connection -> {
            department(connection, userId, code);
            return null;
        });
    }

    /** Set up an existing department pool without granting a job or any role. */
    public static void department(Connection connection, UUID userId, String code) throws SQLException {
        requireDisposable(connection);
        try (PreparedStatement statement = connection.prepareStatement("""
                UPDATE public.users u SET department_id=d.department_id
                FROM public.departments d WHERE d.organization_id=u.organization_id
                  AND d.department_code=? AND u.user_id=? AND NOT u.is_archived
                  AND NOT EXISTS (SELECT 1 FROM public.employee_job_assignments j WHERE j.user_id=u.user_id)
                """)) {
            statement.setString(1, code);
            statement.setObject(2, userId);
            if (statement.executeUpdate() != 1) {
                throw new SQLException("Cannot prepare department fixture: " + code);
            }
        }
    }

    private static void requireDisposable(Connection connection) throws SQLException {
        try (PreparedStatement guard = connection.prepareStatement("""
                SELECT to_regnamespace('epms_test_fixture') IS NOT NULL
                    AND EXISTS (SELECT 1 FROM pg_roles WHERE rolname=current_user AND rolsuper)
                """); ResultSet result = guard.executeQuery()) {
            if (!result.next() || !result.getBoolean(1)) {
                throw new SQLException("Not a disposable privileged fixture connection");
            }
        }
    }

    public static void seed(Connection connection, UUID userId, String jobCode) throws SQLException {
        requireDisposable(connection);
        try (PreparedStatement statement = connection.prepareStatement("""
                SELECT job_code FROM public.employee_job_assignments WHERE user_id=?
                """)) {
            statement.setObject(1, userId);
            try (ResultSet result = statement.executeQuery()) {
                if (result.next()) {
                    if (!jobCode.equals(result.getString(1))) {
                        throw new SQLException("Conflicting canonical fixture job: " + jobCode);
                    }
                    return;
                }
            }
        }
        // Retain existing role-grant setup and assertions. This helper grants no roles.
        boolean originalAutoCommit = connection.getAutoCommit();
        java.sql.Savepoint savepoint = null;
        try {
            if (originalAutoCommit) {
                connection.setAutoCommit(false);
            } else {
                savepoint = connection.setSavepoint();
            }
            try (PreparedStatement statement = connection.prepareStatement("""
                    UPDATE public.users u SET department_id=d.department_id,job_title=c.display_name
                    FROM public.departments d JOIN public.employee_job_catalog c USING(department_code)
                    WHERE u.user_id=? AND c.job_code=? AND NOT u.is_archived
                    AND u.organization_id=d.organization_id
                    AND (u.department_id IS NULL OR u.department_id=d.department_id)
                    AND NOT EXISTS (SELECT 1 FROM public.employee_job_assignments j WHERE j.user_id=u.user_id)
                    """)) {
                statement.setObject(1, userId);
                statement.setString(2, jobCode);
                if (statement.executeUpdate() != 1) {
                    throw new SQLException("Missing or conflicting canonical test job: " + jobCode);
                }
            }
            try (PreparedStatement statement = connection.prepareStatement("""
                    INSERT INTO public.employee_job_assignments(user_id,organization_id,department_id,job_code)
                    SELECT user_id,organization_id,department_id,? FROM public.users WHERE user_id=?
                    """)) {
                statement.setString(1, jobCode);
                statement.setObject(2, userId);
                if (statement.executeUpdate() != 1) {
                    throw new SQLException("Canonical fixture job insert failed");
                }
            }
            if (originalAutoCommit) {
                connection.commit();
            } else {
                connection.releaseSavepoint(savepoint);
            }
        } catch (SQLException failure) {
            if (originalAutoCommit) {
                connection.rollback();
            } else if (savepoint != null) {
                connection.rollback(savepoint);
            }
            throw failure;
        } finally {
            if (originalAutoCommit) {
                connection.setAutoCommit(true);
            }
        }
    }
}
