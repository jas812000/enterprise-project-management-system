package com.jamesstevens.epms.project.dto;

import com.jamesstevens.epms.project.web.ProjectStrictRequest;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import java.util.UUID;

public record ManagementAlternateRequest(@NotNull @Min(0) Long version,
                                         @NotNull UUID incumbentAssignmentId,
                                         @NotNull @Min(1) @Max(2) Integer priority,
                                         UUID targetId, UUID alternateAssignmentId,
                                         @NotBlank @Size(max = 500) String reason) implements ProjectStrictRequest { }
