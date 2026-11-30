package com.jamesstevens.epms.security.rbac;

import com.jamesstevens.epms.security.service.EpmsAuthenticatedPrincipal;
import java.time.OffsetDateTime;
import java.util.List;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.core.Authentication;
import org.springframework.stereotype.Service;

/** Calls protected session administration functions using only the restricted runtime. */
@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class AdministrativeSessionService {
    private static final int MAX_REASON_LENGTH = 500;
    private final JdbcOperations jdbc;

    public AdministrativeSessionService(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public record SessionView(UUID sessionId, String sessionKind, OffsetDateTime createdAt,
            OffsetDateTime lastActivityAt, OffsetDateTime idleExpiresAt,
            OffsetDateTime absoluteExpiresAt, OffsetDateTime revokedAt) { }

    public record HistoryView(UUID eventId, UUID actorUserId, UUID targetUserId, UUID sessionId,
            String scope, String reason, OffsetDateTime occurredAt) { }

    public List<SessionView> sessions(Authentication authentication, UUID target, int limit, int offset) {
        return jdbc.query("SELECT * FROM public.epms_auth_admin_read_sessions(?,?,?,?)",
                (row, index) -> new SessionView(row.getObject("session_id", UUID.class),
                        row.getString("session_kind"), row.getObject("created_at", OffsetDateTime.class),
                        row.getObject("last_activity_at", OffsetDateTime.class),
                        row.getObject("idle_expires_at", OffsetDateTime.class),
                        row.getObject("absolute_expires_at", OffsetDateTime.class),
                        row.getObject("revoked_at", OffsetDateTime.class)),
                actor(authentication), target, limit, offset);
    }

    public List<HistoryView> history(Authentication authentication, UUID target, int limit, int offset) {
        return jdbc.query("SELECT * FROM public.epms_auth_admin_read_history(?,?,?,?)",
                (row, index) -> new HistoryView(row.getObject("event_id", UUID.class),
                        row.getObject("actor_user_id", UUID.class), row.getObject("target_user_id", UUID.class),
                        row.getObject("session_id", UUID.class), row.getString("scope"), row.getString("reason"),
                        row.getObject("occurred_at", OffsetDateTime.class)),
                actor(authentication), target, limit, offset);
    }

    public int revoke(Authentication authentication, UUID target, UUID session, String reason) {
        UUID actorId = actor(authentication);
        if (reason == null || reason.isBlank() || reason.strip().length() > MAX_REASON_LENGTH) {
            throw new IllegalArgumentException("Invalid revocation reason");
        }
        Integer count = jdbc.queryForObject(
                "SELECT public.epms_auth_admin_revoke(?,?,CAST(? AS uuid),?)", Integer.class,
                actorId, target, session, reason.strip());
        if (count == null) {
            throw new DataAccessResourceFailureException("Missing revocation result");
        }
        return count;
    }

    private static UUID actor(Authentication authentication) {
        if (authentication == null || !authentication.isAuthenticated()
                || !(authentication.getPrincipal() instanceof EpmsAuthenticatedPrincipal principal)) {
            throw new AccessDeniedException("Authenticated EPMS principal required");
        }
        return principal.userId();
    }
}
