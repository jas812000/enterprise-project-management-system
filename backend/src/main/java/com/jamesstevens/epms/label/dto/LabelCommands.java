package com.jamesstevens.epms.label.dto;

import com.jamesstevens.epms.project.web.ProjectStrictRequest;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Pattern;
import jakarta.validation.constraints.Size;

/** Immutable requests for the protected Label operations. */
@SuppressWarnings("PMD.MissingStaticMethodInNonInstantiatableClass")
public final class LabelCommands {
    private LabelCommands() { }

    public record Create(@NotBlank @Size(max = 100) String name, @Size(max = 10_000) String description,
                         @Pattern(regexp = "^#[0-9A-Fa-f]{6}$") String colorHex,
                         @Size(max = 500) String overrideReason) implements ProjectStrictRequest { }

    public record Update(@NotNull @Min(0) Long version, @NotBlank @Size(max = 100) String name,
                         @Size(max = 10_000) String description, @Pattern(regexp = "^#[0-9A-Fa-f]{6}$") String colorHex,
                         @Size(max = 500) String overrideReason) implements ProjectStrictRequest { }

    public record Archive(@NotNull @Min(0) Long version, @NotBlank @Size(max = 2000) String reason)
            implements ProjectStrictRequest { }

    public record Assignment(@NotNull @Min(0) Long version) implements ProjectStrictRequest { }
}
