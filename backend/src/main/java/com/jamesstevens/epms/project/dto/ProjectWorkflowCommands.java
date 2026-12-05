package com.jamesstevens.epms.project.dto;

import java.time.LocalDate;
import java.time.OffsetDateTime;
import java.util.List;
import java.util.UUID;

/** Immutable parameters for protected Project workflow commands. */
public final class ProjectWorkflowCommands {
    private ProjectWorkflowCommands() { }

    public static Followup readFollowup() {
        return new Followup(null, null, null, null, null);
    }

    public static LifecycleRequest readLifecycleRequest() {
        return new LifecycleRequest(null, null, null, null);
    }

    public static Blocker readBlocker() {
        return new Blocker(null, null, null, null, null, null, null, null, null);
    }

    public record Followup(Long version, UUID referenceId, String reason, String findings, String recommendations) { }

    public record LifecycleRequest(Long version, String type, String reasonCode, String reason) { }

    public record Blocker(Long version, UUID responsibleUserId, String category, String severity,
                          Boolean blocking, String affectedStage, String criteria, String reason, String evidence) { }

    public record FinalReview(Long version, UUID participationId, String reason,
                              String findings, String recommendations) { }

    public record Returned(Long version, UUID participationId, UUID deficiencyId,
                           String reason, String correction, String evidence) { }

    public record Delivery(Long version, UUID participationId, UUID criterionId, Long criterionRevision,
                           UUID referenceId, String reason, String evidence, String externalRecipient,
                           List<UUID> attendees) {
        public Delivery {
            if (attendees != null) {
                attendees = List.copyOf(attendees);
            }
        }

        @Override
        public List<UUID> attendees() {
            return attendees == null ? List.of() : List.copyOf(attendees);
        }

        /** Distinguishes omitted attendance from an explicitly supplied empty list. */
        public boolean attendanceSupplied() {
            return attendees != null;
        }
    }

    public record CalendarEntry(Long version, UUID itemId, String kind, String title,
                                LocalDate scheduledOn, String reason, OffsetDateTime scheduledAt,
                                String reminderMinutes) {
        public CalendarEntry(Long version, UUID itemId, String kind, String title,
                             LocalDate scheduledOn, String reason) {
            this(version, itemId, kind, title, scheduledOn, reason, null, null);
        }
    }
}
