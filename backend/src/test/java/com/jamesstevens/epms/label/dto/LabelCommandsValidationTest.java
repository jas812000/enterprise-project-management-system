package com.jamesstevens.epms.label.dto;

import static org.junit.jupiter.api.Assertions.assertEquals;

import jakarta.validation.Validation;
import jakarta.validation.ValidatorFactory;
import java.util.Set;
import java.util.stream.Collectors;
import org.junit.jupiter.api.Test;

class LabelCommandsValidationTest {

    @Test
    void validCreateBoundary() {
        assertFields(new LabelCommands.Create("A".repeat(100), "B".repeat(10_000), "#aAbBcC", "C".repeat(500)),
                Set.of());
    }

    @Test
    void invalidCreateFields() {
        assertFields(new LabelCommands.Create(" ", "B".repeat(10_001), "red", "C".repeat(501)), Set.of("name",
                "description", "colorHex", "overrideReason"));
    }

    @Test
    void nameTooLong() {
        assertFields(new LabelCommands.Create("A".repeat(101), null, null, null), Set.of("name"));
    }

    @Test
    void negativeUpdateVersion() {
        assertFields(new LabelCommands.Update(-1L, "Label", null, null, null), Set.of("version"));
    }

    @Test
    void missingArchiveFields() {
        assertFields(new LabelCommands.Archive(null, " "), Set.of("version", "reason"));
    }

    @Test
    void archiveReasonLimit() {
        assertFields(new LabelCommands.Archive(0L, "A".repeat(2001)), Set.of("reason"));
    }

    @Test
    void validAssignment() {
        assertFields(new LabelCommands.Assignment(0L), Set.of());
    }

    @Test
    void missingAssignmentVersion() {
        assertFields(new LabelCommands.Assignment(null), Set.of("version"));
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
