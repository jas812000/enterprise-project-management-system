package com.jamesstevens.epms.project.dto;

import com.jamesstevens.epms.project.web.ProjectStrictRequest;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import java.util.List;
import java.util.UUID;
import java.util.stream.Collectors;

public record ProjectCommunicationRequest(@NotBlank @Size(max = 4000) String body,
                                          UUID previousId, UUID replyToId,
                                          @Size(max = 500) String reason,
                                          @Size(max = 50) List<@NotNull UUID> recipients)
        implements ProjectStrictRequest {
    public ProjectCommunicationRequest {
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
