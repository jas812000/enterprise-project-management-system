package com.jamesstevens.epms.security.service;

import java.time.OffsetDateTime;
import java.util.UUID;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.stereotype.Repository;

/** Executes only the V58 protected servlet session functions as the application runtime. */
@Repository
public class ServletSessionDatabaseAdapter {
    public static final String SESSION_ID_ATTRIBUTE = "EPMS_PERSISTENT_SESSION_ID";
    public static final String USER_ID_ATTRIBUTE = "EPMS_PERSISTENT_USER_ID";
    private final JdbcOperations jdbc;

    public ServletSessionDatabaseAdapter(JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public UUID register(UUID userId, OffsetDateTime credentialVersion) {
        return jdbc.queryForObject("SELECT public.epms_auth_servlet_register(?, ?)",
                UUID.class, userId, credentialVersion);
    }

    public boolean validate(UUID userId, UUID sessionId) {
        return Boolean.TRUE.equals(jdbc.queryForObject("SELECT public.epms_auth_servlet_validate(?, ?)",
                Boolean.class, userId, sessionId));
    }

    public boolean touch(UUID userId, UUID sessionId) {
        return Boolean.TRUE.equals(jdbc.queryForObject("SELECT public.epms_browser_activity(?, ?)",
                Boolean.class, userId, sessionId));
    }

    public void logout(UUID userId, UUID sessionId) {
        jdbc.queryForObject(
                "SELECT public.epms_auth_servlet_logout(?, ?)",
                Boolean.class, userId, sessionId);
    }
}
