package com.jamesstevens.epms.testsupport;

import jakarta.persistence.EntityManager;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.transaction.support.TransactionSynchronizationManager;

import java.util.UUID;
import java.util.function.Function;
import java.util.function.ToIntFunction;

/** Test-only cleanup of unchanged automatically initialized sections. */
public final class OrganizationFixtureCleanup {
    private static final String GUARD = """
            SELECT CASE WHEN to_regnamespace('epms_test_fixture') IS NOT NULL
                AND EXISTS (SELECT 1 FROM pg_roles WHERE rolname = current_user AND rolsuper)
                THEN 1 ELSE 0 END
            """;
    private static final String TABLE = "public.project_organizational_sections";
    private static final String TRIGGER = "trg_project_section_foundation_guard";

    private OrganizationFixtureCleanup() { }

    public static void removeDefaultSections(JdbcTemplate jdbc, UUID organizationId) {
        if (!TransactionSynchronizationManager.isActualTransactionActive()) {
            throw new IllegalStateException("Fixture cleanup requires a transaction");
        }
        remove(organizationId, sql -> jdbc.queryForObject(sql, Integer.class),
                jdbc::update);
    }

    public static void removeDefaultSections(EntityManager manager, UUID organizationId) {
        if (!manager.isJoinedToTransaction()) {
            throw new IllegalStateException("Fixture cleanup requires a transaction");
        }
        removeUsingEntityManager(manager, organizationId);
    }

    /** Cleanup using an explicitly managed resource-local transaction. */
    public static void removeDefaultSectionsResourceLocal(EntityManager manager, UUID organizationId) {
        if (!manager.getTransaction().isActive()) {
            throw new IllegalStateException("Fixture cleanup requires a resource-local transaction");
        }
        removeUsingEntityManager(manager, organizationId);
    }

    private static void removeUsingEntityManager(EntityManager manager, UUID organizationId) {
        remove(organizationId, sql -> ((Number) manager.createNativeQuery(sql)
                .getSingleResult()).intValue(), sql -> manager.createNativeQuery(sql).executeUpdate());
    }

    private static void remove(UUID organizationId, Function<String, Integer> query,
                               ToIntFunction<String> execute) {
        if (!Integer.valueOf(1).equals(query.apply(GUARD))) {
            throw new IllegalStateException("Not a disposable test fixture database");
        }
        // UUID.toString() contains only hexadecimal digits and hyphens.
        String scope = " WHERE organization_id = '" + organizationId + "'::uuid";
        execute.applyAsInt("LOCK TABLE " + TABLE + " IN ACCESS EXCLUSIVE MODE");
        int count = query.apply("SELECT count(*)::integer FROM " + TABLE + scope);
        int defaults = query.apply("""
                SELECT count(*)::integer FROM public.project_organizational_sections s
                JOIN public.project_operational_functions f ON f.code = s.operational_function_code
                """ + scope + " AND s.version = 0 AND s.description IS NULL"
                + " AND s.display_name = f.default_display_name"
                + " AND s.manager_display_title = f.default_manager_title");
        if (count != 2 || defaults != 2) {
            throw new IllegalStateException("Fixture sections are not unchanged defaults");
        }
        execute.applyAsInt("ALTER TABLE " + TABLE + " DISABLE TRIGGER " + TRIGGER);
        int removed = execute.applyAsInt("DELETE FROM " + TABLE + scope);
        execute.applyAsInt("ALTER TABLE " + TABLE + " ENABLE TRIGGER " + TRIGGER);
        if (removed != 2) {
            throw new IllegalStateException("Unexpected fixture cleanup count");
        }
        String departments = "public.departments";
        String guard = "trg_permanent_department_guard";
        execute.applyAsInt("LOCK TABLE " + departments + " IN ACCESS EXCLUSIVE MODE");
        int departmentCount = query.apply("SELECT count(*)::integer FROM " + departments + scope);
        int unchanged = query.apply("SELECT count(*)::integer FROM public.departments d "
                + "JOIN public.employee_department_catalog c USING(department_code)" + scope
                + " AND d.version=0 AND d.description IS NULL AND d.name=c.default_name"
                + " AND d.is_active AND NOT d.is_archived");
        if (departmentCount != 6 || unchanged != 6) {
            throw new IllegalStateException("Fixture departments are not unchanged defaults");
        }
        execute.applyAsInt("ALTER TABLE " + departments + " DISABLE TRIGGER " + guard);
        int removedDepartments = execute.applyAsInt("DELETE FROM " + departments + scope);
        execute.applyAsInt("ALTER TABLE " + departments + " ENABLE TRIGGER " + guard);
        if (removedDepartments != 6) {
            throw new IllegalStateException("Unexpected department fixture cleanup count");
        }
    }
}
