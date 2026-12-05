package com.jamesstevens.epms.project.dto;

import java.util.UUID;
import java.time.OffsetDateTime;

/** Authorized governance read projection. */
public record ClassificationView(UUID classificationId,
        UUID teamId,
        UUID sectionId,
        String operationalFunctionCode,
        String teamFunctionCode,
        long version,
        UUID classifiedByUserId,
        OffsetDateTime classifiedAt,
        String classificationReason,
        OffsetDateTime endedAt,
        UUID endedByUserId,
        String endReason) {
}
