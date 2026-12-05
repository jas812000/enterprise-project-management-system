package com.jamesstevens.epms.project.dto;

import com.jamesstevens.epms.project.web.ProjectStrictRequest;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import java.util.List;
import java.util.UUID;
import java.util.stream.Collectors;

/** Exactly one audience: explicit recipients, Team, administrative broadcast or prior message. */
public record OrganizationMessageRequest(@NotBlank @Size(max = 4000) String body,
                                         @Size(max = 50) List<@NotNull UUID> recipients,
                                         UUID teamId, boolean broadcast, UUID replyToId)
        implements ProjectStrictRequest {
    public OrganizationMessageRequest {
        recipients = recipients == null ? List.of() : List.copyOf(recipients);
    }

    @Override
    public List<UUID> recipients() {
        return List.copyOf(recipients);
    }

    public String audience() {
        return recipients.stream().map(UUID::toString).collect(Collectors.joining(","));
    }
}
