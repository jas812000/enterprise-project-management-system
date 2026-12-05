package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.service.ProjectDraftService;
import edu.umd.cs.findbugs.annotations.SuppressFBWarnings;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.MediaType;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

/** Planned section-wide PAD handover within the protected Project command boundary. */
@RestController
@RequestMapping("/api/projects/{id}/appointments/pad-manager")
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectPadManagementController {
    private final ProjectDraftService drafts;

    @SuppressFBWarnings(value = "EI_EXPOSE_REP2",
            justification = "Spring injects a managed service; copying it would break dependency injection.")
    public ProjectPadManagementController(ProjectDraftService drafts) {
        this.drafts = drafts;
    }

    public record ReplacementRequest(@NotNull @Min(0) Long version, @NotNull UUID expectedAssignmentId,
                                     @NotNull UUID targetId, @NotBlank @Size(max = 500) String reason)
            implements ProjectStrictRequest { }

    public record ReplacementResult(long version) { }

    @GetMapping(produces = MediaType.APPLICATION_JSON_VALUE)
    public String read(@PathVariable("id") UUID projectId) {
        return drafts.padAppointment(projectId);
    }

    @PostMapping("/replace")
    public ReplacementResult replace(@PathVariable("id") UUID projectId,
                                     @Valid @RequestBody ReplacementRequest request) {
        return new ReplacementResult(drafts.replacePadManager(projectId, request.version(),
                request.expectedAssignmentId(), request.targetId(), request.reason()));
    }
}
