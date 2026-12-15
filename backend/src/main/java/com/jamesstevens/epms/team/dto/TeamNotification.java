package com.jamesstevens.epms.team.dto;

import java.time.OffsetDateTime;
import java.util.UUID;

/** Recipient-scoped metadata and permitted current personnel labels; no confidential reasons. */
public record TeamNotification(UUID notificationId, UUID teamId, String kind, String severity,
                               OffsetDateTime occurredAt, OffsetDateTime readAt, OffsetDateTime acknowledgedAt,
                               String teamName, String subjectName) {
    public TeamNotification(UUID notificationId, UUID teamId, String kind, String severity,
                            OffsetDateTime occurredAt, OffsetDateTime readAt, OffsetDateTime acknowledgedAt) {
        this(notificationId, teamId, kind, severity, occurredAt, readAt, acknowledgedAt, null, null);
    }
}
