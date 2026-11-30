
package com.jamesstevens.epms.security.rbac;

import com.jamesstevens.epms.security.service.EpmsAuthenticatedPrincipal;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.time.OffsetDateTime;
import java.util.List;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.jdbc.core.ConnectionCallback;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.core.Authentication;
import org.springframework.stereotype.Service;

/** Calls protected session administration functions using only the restricted runtime. */
@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class AdministrativeSessionService {
    private static final int MAX_REASON_LENGTH = 500;
    private static final int DENIED_RESULT = -1;

    private static final int ACTOR_PARAMETER_INDEX = 1;
    private static final int TARGET_PARAMETER_INDEX = 2;
    private static final int SESSION_PARAMETER_INDEX = 3;
    private static final int REASON_PARAMETER_INDEX = 4;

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

    public record DenialView(UUID eventId, UUID actorUserId, UUID targetUserId,
                             String scope, OffsetDateTime occurredAt) { }

    public List<DenialView> denials(Authentication authentication, UUID subject, int limit, int offset) {
        return jdbc.query("SELECT * FROM public.epms_auth_admin_read_denials(?,?,?,?)",
                (row, index) -> new DenialView(row.getObject("event_id", UUID.class),
                        row.getObject("actor_user_id", UUID.class), row.getObject("target_user_id", UUID.class),
                        row.getString("scope"), row.getObject("occurred_at", OffsetDateTime.class)),
                actor(authentication), subject, limit, offset);
    }

    public int revoke(Authentication authentication, UUID target, UUID session, String reason) {
        UUID actorId = actor(authentication);

        if (reason == null || reason.isBlank() || reason.strip().length() > MAX_REASON_LENGTH) {
            throw new IllegalArgumentException("Invalid revocation reason");
        }

        Integer count = executeAuditedRevocation(actorId, target, session, reason.strip());

        if (count != null && count == DENIED_RESULT) {
            throw new AccessDeniedException("Session administration denied");
        }

        if (count == null || count < 0) {
            throw new DataAccessResourceFailureException("Missing revocation result");
        }

        return count;
    }

    private Integer executeAuditedRevocation(UUID actorId, UUID target, UUID session, String reason) {
        return jdbc.execute((ConnectionCallback<Integer>) connection -> {
            // The denial must commit before the service throws AccessDeniedException.
            if (!connection.getAutoCommit()) {
                throw new DataAccessResourceFailureException("Session administration requires autocommit");
            }

            try (PreparedStatement statement = connection.prepareStatement(
                    "SELECT public.epms_auth_admin_revoke_audited(?,?,CAST(? AS uuid),?)")) {

                statement.setObject(ACTOR_PARAMETER_INDEX, actorId);
                statement.setObject(TARGET_PARAMETER_INDEX, target);
                statement.setObject(SESSION_PARAMETER_INDEX, session);
                statement.setString(REASON_PARAMETER_INDEX, reason);

                try (ResultSet result = statement.executeQuery()) {
                    if (!result.next()) {
                        throw new DataAccessResourceFailureException("Missing audited revocation result");
                    }

                    return result.getObject(1, Integer.class);
                }
            }
        });
    }

    private static UUID actor(Authentication authentication) {
        if (authentication == null || !authentication.isAuthenticated()
                || !(authentication.getPrincipal() instanceof EpmsAuthenticatedPrincipal principal)) {
            throw new AccessDeniedException("Authenticated EPMS principal required");
        }

        return principal.userId();
    }
}
