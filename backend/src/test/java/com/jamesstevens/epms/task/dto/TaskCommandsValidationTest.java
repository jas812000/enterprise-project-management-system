package com.jamesstevens.epms.task.dto;

import static org.junit.jupiter.api.Assertions.assertEquals;

import jakarta.validation.Validation;
import jakarta.validation.ValidatorFactory;
import java.time.LocalDate;
import java.util.UUID;
import java.util.Set;
import java.util.stream.Collectors;
import org.junit.jupiter.api.Test;

class TaskCommandsValidationTest {
    private final UUID id = UUID.randomUUID();
    private final LocalDate date = LocalDate.of(2026, 12, 8);

    @Test
    void validCreateBoundary() {
        assertFields(new TaskCommands.Create(id, "A".repeat(200), "B".repeat(10_000), null, date, date, null),
                Set.of());
    }

    @Test
    void invalidCreateFields() {
        assertFields(new TaskCommands.Create(null, " ", "B".repeat(10_001), "A".repeat(21), null, null, null),
                Set.of("participationId", "title", "description", "priorityCode", "startDate", "dueDate"));
    }

    @Test
    void invalidUpdateFields() {
        assertFields(new TaskCommands.Update(-1L, "A".repeat(201), null, " ", date, date), Set.of("version",
                "title", "priorityCode"));
    }

    @Test
    void invalidAssignment() {
        assertFields(new TaskCommands.Assign(null, null), Set.of("version", "assigneeId"));
    }

    @Test
    void invalidReassignment() {
        assertFields(new TaskCommands.Reassign(-1L, null, " "), Set.of("version", "assigneeId", "reason"));
    }

    @Test
    void invalidDependency() {
        assertFields(new TaskCommands.Dependency(-1L, null), Set.of("version", "prerequisiteId"));
    }

    @Test
    void missingRemovalReason() {
        assertFields(new TaskCommands.RemoveDependency(0L, id, " "), Set.of("reason"));
    }

    @Test
    void invalidLifecycle() {
        assertFields(new TaskCommands.Lifecycle(0L, " ", "A".repeat(51), "B".repeat(2001)), Set.of("operation",
                "reasonCode", "comment"));
    }

    @Test
    void invalidReviewer() {
        assertFields(new TaskCommands.Reviewer(null, null, " ", " "), Set.of("participationId", "reviewerId",
                "operation", "reason"));
    }

    @Test
    void minimumTime() {
        assertFields(new TaskCommands.TimeCreate(date, 1, null), Set.of());
    }

    @Test
    void maximumTime() {
        assertFields(new TaskCommands.TimeCreate(date, 1440, null), Set.of());
    }

    @Test
    void belowMinimumTime() {
        assertFields(new TaskCommands.TimeCreate(date, 0, null), Set.of("durationMinutes"));
    }

    @Test
    void aboveMaximumTime() {
        assertFields(new TaskCommands.TimeUpdate(0L, date, 1441, null), Set.of("durationMinutes"));
    }

    @Test
    void missingTimeFields() {
        assertFields(new TaskCommands.TimeUpdate(null, null, null, null), Set.of("version", "workDate",
                "durationMinutes"));
    }

    private static void assertFields(Object request, Set<String> expected) {
        try (ValidatorFactory factory = Validation.buildDefaultValidatorFactory()) {
            Set<String> fields = factory.getValidator().validate(request).stream()
                    .map(violation -> violation.getPropertyPath().toString())
                    .collect(Collectors.toSet());
            assertEquals(expected, fields);
        }
    }
}
