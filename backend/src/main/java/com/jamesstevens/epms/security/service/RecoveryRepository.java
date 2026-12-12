package com.jamesstevens.epms.security.service;

import java.time.OffsetDateTime;
import java.util.List;
import java.util.UUID;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.stereotype.Repository;
import org.springframework.transaction.annotation.Propagation;
import org.springframework.transaction.annotation.Transactional;

/** Executes the protected ordinary-account recovery operations. No token plaintext crosses this boundary. */
@Repository
public class RecoveryRepository {
    private static final int DELIVERY_EMAIL_COLUMN = 3;
    private static final int ATTEMPTS_COLUMN = 4;
    private static final int EVENT_TYPE_COLUMN = 5;
    private final JdbcOperations jdbc;

    public RecoveryRepository(JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public record RequestResult(UUID eventId, UUID userId, String deliveryEmail, int attempts, String eventType) { }

    @Transactional(propagation = Propagation.REQUIRES_NEW)
    public RequestResult request(String email, String accountDigest, byte[] tokenDigest, String sourceDigest) {
        return jdbc.queryForObject("SELECT * FROM public.epms_recovery_request(?,?,?,?)",
                (rs, row) -> new RequestResult(rs.getObject(1, UUID.class), rs.getObject(2, UUID.class),
                        rs.getString(DELIVERY_EMAIL_COLUMN), rs.getInt(ATTEMPTS_COLUMN),
                        rs.getString(EVENT_TYPE_COLUMN)),
                email, accountDigest, tokenDigest, sourceDigest);
    }

    @Transactional(propagation = Propagation.REQUIRES_NEW)
    public boolean requestAssisted(String email, String accountDigest, String sourceDigest) {
        return Boolean.TRUE.equals(jdbc.queryForObject("SELECT public.epms_assisted_recovery_request(?,?,?)",
                Boolean.class, email, accountDigest, sourceDigest));
    }

    @Transactional(propagation = Propagation.REQUIRES_NEW)
    public void deliveryFailed(byte[] tokenDigest) {
        jdbc.queryForList("SELECT public.epms_recovery_delivery_failed(?)", tokenDigest);
    }

    public List<String> noticeRecipients(UUID accountOwner) {
        return jdbc.queryForList("SELECT email FROM public.epms_recovery_notice_recipients(CAST(? AS uuid))",
                String.class, accountOwner);
    }
    public record AssistanceCase(UUID caseId, String targetEmail, String mode, OffsetDateTime expiresAt,
            boolean approved, boolean canApprove) { }

    public boolean canAssist(UUID actor) {
        return Boolean.TRUE.equals(jdbc.queryForObject("SELECT public.epms_recovery_assistance_allowed(?)",
                Boolean.class, actor));
    }

    @Transactional(propagation = Propagation.REQUIRES_NEW)
    public UUID startAssistance(UUID actor, String email, String accountDigest, String mode,
            String reference, boolean verified) {
        return jdbc.queryForObject("SELECT public.epms_recovery_assistance_start(?,?,?,?,?,?)", UUID.class,
                actor, email, accountDigest, mode, reference, verified);
    }

    public AssistanceCase inspectAssistance(UUID actor, UUID recoveryCase) {
        return jdbc.query("SELECT * FROM public.epms_recovery_assistance_view(?,?)",
                (rs, row) -> new AssistanceCase(rs.getObject("case_id", UUID.class), rs.getString("target_email"),
                        rs.getString("mode"), rs.getObject("expires_at", OffsetDateTime.class),
                        rs.getBoolean("approved"), rs.getBoolean("can_approve")), actor, recoveryCase)
                .stream().findFirst().orElse(null);
    }

    public List<AssistanceCase> pendingAssistance(UUID actor) {
        return jdbc.query("SELECT * FROM public.epms_recovery_assistance_pending(?)",
                (rs, row) -> new AssistanceCase(rs.getObject("case_id", UUID.class), rs.getString("target_email"),
                        rs.getString("mode"), rs.getObject("expires_at", OffsetDateTime.class),
                        rs.getBoolean("approved"), rs.getBoolean("can_approve")), actor);
    }

    @Transactional(propagation = Propagation.REQUIRES_NEW)
    public String approveAssistance(UUID actor, UUID recoveryCase, String reference, boolean verified,
            byte[] tokenDigest) {
        return jdbc.queryForObject("SELECT public.epms_recovery_assistance_approve(?,?,?,?,?)", String.class,
                actor, recoveryCase, reference, verified, tokenDigest);
    }
}
