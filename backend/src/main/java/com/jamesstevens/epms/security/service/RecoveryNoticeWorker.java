package com.jamesstevens.epms.security.service;

import java.util.List;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.mail.MailException;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

/** Delivers durable security notices without retaining reset secrets or logging SMTP errors. */
@Component
@ConditionalOnProperty(name = "epms.security.recovery.enabled", havingValue = "true")
public class RecoveryNoticeWorker {
    private static final int EVENT_COLUMN = 3;
    private static final int TYPE_COLUMN = 4;
    private static final int EMAIL_COLUMN = 5;
    private final JdbcOperations jdbc;
    private final RecoveryMailer mailer;

    public RecoveryNoticeWorker(JdbcOperations jdbc, RecoveryMailer mailer) {
        this.jdbc = jdbc;
        this.mailer = mailer;
    }

    private record Notice(UUID noticeId, UUID lease, UUID event, String type, String email) { }

    /** Claim and acknowledgement are separate committed statements; SMTP is outside a transaction. */
    @Scheduled(fixedDelayString = "${epms.security.recovery.notice-interval-ms:5000}")
    public void deliverOne() {
        List<Notice> notices = jdbc.query("SELECT * FROM public.epms_recovery_notice_claim()",
                (rs, row) -> new Notice(rs.getObject(1, UUID.class), rs.getObject(2, UUID.class),
                        rs.getObject(EVENT_COLUMN, UUID.class), rs.getString(TYPE_COLUMN), rs.getString(EMAIL_COLUMN)));
        if (!notices.isEmpty()) {
            Notice notice = notices.getFirst();
            boolean delivered = false;
            try {
                mailer.securityNotice(notice.email(), notice.event(), notice.type());
                delivered = true;
            } catch (MailException | IllegalArgumentException exception) {
                // Record a fixed failure category in the protected finish operation, not exception content.
                delivered = false;
            } finally {
                jdbc.queryForObject("SELECT public.epms_recovery_notice_finish(?,?,?)", Boolean.class,
                        notice.noticeId(), notice.lease(), delivered);
            }
        }
    }
}
