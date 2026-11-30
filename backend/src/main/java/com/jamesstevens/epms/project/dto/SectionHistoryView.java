package com.jamesstevens.epms.project.dto;

import java.util.UUID;
import java.time.OffsetDateTime;

/** Authorized governance read projection. */
public record SectionHistoryView(UUID namingHistoryId,
        UUID changedByUserId,
        OffsetDateTime changedAt,
        String oldDisplayName,
        String newDisplayName,
        String oldManagerTitle,
        String newManagerTitle,
        String oldDescription,
        String newDescription,
        boolean similarityOverride,
        String overrideReason,
        String similarityConflicts) {
}
