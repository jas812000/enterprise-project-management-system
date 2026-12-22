package com.jamesstevens.epms.project.repository;

import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.stereotype.Repository;

@Repository
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectNotificationRepository {
    private static final String PREFERENCES_SQL = "SELECT public.epms_project_notification_preferences(?,?,?)";
    private final JdbcOperations jdbc;

    public ProjectNotificationRepository(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public String preferences(UUID actor) {
        return jdbc.queryForObject(PREFERENCES_SQL,
                String.class, actor, null, false);
    }

    public String updatePreferences(UUID actor, boolean enabled) {
        return jdbc.queryForObject(PREFERENCES_SQL,
                String.class, actor, enabled, true);
    }

    public String unread(UUID actor) {
        return jdbc.queryForObject("SELECT public.epms_project_notification_unread(?)", String.class, actor);
    }

    public String inbox(UUID actor, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_project_notification_inbox(?,?,?)",
                String.class, actor, limit, offset);
    }

    public boolean receipt(UUID actor, UUID notification, String action) {
        return Boolean.TRUE.equals(jdbc.queryForObject("SELECT public.epms_project_notification_receipt(?,?,?)",
                Boolean.class, actor, notification, action));
    }

    public String failures(UUID actor, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_project_notification_failures(?,?,?)",
                String.class, actor, limit, offset);
    }

    public boolean retry(UUID actor, String kind, UUID source) {
        return Boolean.TRUE.equals(jdbc.queryForObject("SELECT public.epms_project_notification_retry(?,?,?)",
                Boolean.class, actor, kind, source));
    }
}
