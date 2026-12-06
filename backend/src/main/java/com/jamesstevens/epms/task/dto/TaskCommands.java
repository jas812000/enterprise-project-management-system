package com.jamesstevens.epms.task.dto;

import com.jamesstevens.epms.project.web.ProjectStrictRequest;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import java.time.LocalDate;
import java.util.UUID;

/** Request contracts for the protected Task definition and assignment commands. */
// Namespace for immutable nested records; no utility methods are needed.
@SuppressWarnings("PMD.MissingStaticMethodInNonInstantiatableClass")
public final class TaskCommands {
    private TaskCommands() { }

    public record Create(@NotNull UUID participationId, @NotBlank @Size(max = 200) String title,
                         @Size(max = 10_000) String description, @Size(max = 20) String priorityCode,
                         @NotNull LocalDate startDate, @NotNull LocalDate dueDate, UUID deficiencyId)
            implements ProjectStrictRequest { }

    public record Update(@NotNull @Min(0) Long version, @NotBlank @Size(max = 200) String title,
                         @Size(max = 10_000) String description, @NotBlank @Size(max = 20) String priorityCode,
                         @NotNull LocalDate startDate, @NotNull LocalDate dueDate) implements ProjectStrictRequest { }

    public record Assign(@NotNull @Min(0) Long version, @NotNull UUID assigneeId) implements ProjectStrictRequest { }

    public record Select(@NotNull @Min(0) Long version) implements ProjectStrictRequest { }

    public record Reassign(@NotNull @Min(0) Long version, @NotNull UUID assigneeId,
                           @NotBlank @Size(max = 2000) String reason) implements ProjectStrictRequest { }

    public record Dependency(@NotNull @Min(0) Long version, @NotNull UUID prerequisiteId)
            implements ProjectStrictRequest { }

    public record Lifecycle(@NotNull @Min(0) Long version, @NotBlank @Size(max = 20) String operation,
                            @Size(max = 50) String reasonCode, @Size(max = 2000) String comment)
            implements ProjectStrictRequest { }

    public record RemoveDependency(@NotNull @Min(0) Long version, @NotNull UUID prerequisiteId,
                                   @NotBlank @Size(max = 2000) String reason) implements ProjectStrictRequest { }

    public record Reviewer(@NotNull UUID participationId, @NotNull UUID reviewerId,
                           @NotBlank @Size(max = 10) String operation, @NotBlank @Size(max = 2000) String reason)
            implements ProjectStrictRequest { }

    public record TimeCreate(@NotNull LocalDate workDate, @NotNull @Min(1) @Max(1440)
                             Integer durationMinutes, @Size(max = 2000) String description)
            implements ProjectStrictRequest { }

    public record TimeUpdate(@NotNull @Min(0) Long version, @NotNull LocalDate workDate,
                             @NotNull @Min(1) @Max(1440) Integer durationMinutes,
                             @Size(max = 2000) String description) implements ProjectStrictRequest { }

    public record DependencyResult(UUID dependencyId) { }
}
