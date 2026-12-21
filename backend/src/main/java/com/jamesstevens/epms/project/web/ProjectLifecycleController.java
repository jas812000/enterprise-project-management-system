package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.dto.ProjectWorkflowCommands;
import com.jamesstevens.epms.project.service.ProjectLifecycleService;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import java.util.Locale;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.CacheControl;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping("/api/projects/{id}")
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectLifecycleController {
    private static final String REVIEW_PATH_VARIABLE = "review";
    private static final String READ_OPERATION = "READ";

    private final ProjectLifecycleService service;

    public ProjectLifecycleController(ProjectLifecycleService service) {
        this.service = service;
    }

    public record VersionResult(long version) { }

    public record ReasonRequest(@NotNull @Min(0) Long version, @NotBlank @Size(max = 500) String reason)
            implements ProjectStrictRequest { }

    public record CatalogReasonRequest(@NotNull @Min(0) Long version, @NotBlank @Size(max = 50) String reasonCode,
                                       @NotBlank @Size(max = 500) String reason) implements ProjectStrictRequest { }

    public record AssignmentRequest(@NotNull @Min(0) Long version, @NotNull UUID participationId,
                                    @NotBlank @Size(max = 500) String reason) implements ProjectStrictRequest { }

    public record FindingsRequest(@NotNull @Min(0) Long version, @NotBlank @Size(max = 500) String findings,
                                   @NotBlank @Size(max = 500) String recommendations)
            implements ProjectStrictRequest { }

    @GetMapping(value = "/lifecycle-workspace", produces = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<String> workspace(@PathVariable("id") UUID project) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(service.workspace(project));
    }

    @PostMapping("/lifecycle/start")
    public VersionResult start(@PathVariable("id") UUID project, @Valid @RequestBody ReasonRequest request) {
        return new VersionResult(service.transition(project, "START", request.version(), null, request.reason()));
    }

    @PostMapping("/lifecycle/hold")
    public VersionResult hold(@PathVariable("id") UUID project, @Valid @RequestBody CatalogReasonRequest request) {
        return new VersionResult(service.transition(project, "HOLD", request.version(),
                request.reasonCode(), request.reason()));
    }

    @PostMapping("/lifecycle/resume")
    public VersionResult resume(@PathVariable("id") UUID project, @Valid @RequestBody ReasonRequest request) {
        return new VersionResult(service.transition(project, "RESUME", request.version(), null, request.reason()));
    }

    @PostMapping("/lifecycle/cancel")
    public VersionResult cancel(@PathVariable("id") UUID project, @Valid @RequestBody CatalogReasonRequest request) {
        return new VersionResult(service.transition(project, "CANCEL", request.version(),
                request.reasonCode(), request.reason()));
    }

    @PostMapping(value = "/interim-reviews", produces = MediaType.APPLICATION_JSON_VALUE)
    public String requestReview(@PathVariable("id") UUID project, @Valid @RequestBody ReasonRequest request) {
        return service.review(project, "REQUEST", request.version(), null, null, request.reason(), null);
    }

    @PostMapping(value = "/interim-reviews/{review}/assign", produces = MediaType.APPLICATION_JSON_VALUE)
    public String assignReview(@PathVariable("id") UUID project, @PathVariable(REVIEW_PATH_VARIABLE) UUID review,
                               @Valid @RequestBody AssignmentRequest request) {
        return service.review(project, "ASSIGN", request.version(), review, request.participationId(),
                request.reason(), null);
    }

    @PostMapping(value = "/interim-reviews/{review}/complete", produces = MediaType.APPLICATION_JSON_VALUE)
    public String completeReview(@PathVariable("id") UUID project, @PathVariable(REVIEW_PATH_VARIABLE) UUID review,
                                 @Valid @RequestBody FindingsRequest request) {
        return service.review(project, "COMPLETE", request.version(), review, null,
                request.findings(), request.recommendations());
    }

    @GetMapping(value = "/interim-reviews/{review}", produces = MediaType.APPLICATION_JSON_VALUE)
    public String readReview(@PathVariable("id") UUID project, @PathVariable(REVIEW_PATH_VARIABLE) UUID review) {
        return service.review(project, READ_OPERATION, null, review, null, null, null);
    }

    public record FollowupRequest(@NotNull @Min(0) Long version, UUID referenceId,
                                  @NotBlank @Size(max = 500) String reason, @Size(max = 500) String findings,
                                  @Size(max = 500) String recommendations) implements ProjectStrictRequest {
        private ProjectWorkflowCommands.Followup command() {
            return new ProjectWorkflowCommands.Followup(version, referenceId, reason, findings, recommendations);
        }
    }

    public record LifecycleRequestBody(@NotNull @Min(0) Long version, @NotBlank @Size(max = 10) String type,
                                       @NotBlank @Size(max = 50) String reasonCode,
                                       @NotBlank @Size(max = 500) String reason) implements ProjectStrictRequest { }

    public record BlockerReport(@NotNull @Min(0) Long version, @NotNull UUID responsibleUserId,
                                @NotBlank @Size(max = 40) String category, @NotBlank @Size(max = 20) String severity,
                                @NotNull Boolean blocking, @NotBlank @Size(max = 20) String affectedStage,
                                @NotBlank @Size(max = 500) String criteria, @NotBlank @Size(max = 500) String reason)
            implements ProjectStrictRequest {
        private ProjectWorkflowCommands.Blocker command() {
            return new ProjectWorkflowCommands.Blocker(version, responsibleUserId, category, severity, blocking,
                    affectedStage, criteria, reason, null);
        }
    }

    public record BlockerAction(@NotNull @Min(0) Long version, UUID responsibleUserId,
                                @NotBlank @Size(max = 500) String reason, @Size(max = 500) String evidence)
            implements ProjectStrictRequest {
        private ProjectWorkflowCommands.Blocker command() {
            return new ProjectWorkflowCommands.Blocker(version, responsibleUserId, null, null, null, null, null,
                    reason, evidence);
        }
    }

    @PostMapping(value = "/interim-reviews/{review}/follow-ups/{action}", produces = MediaType.APPLICATION_JSON_VALUE)
    public String followup(@PathVariable("id") UUID project, @PathVariable(REVIEW_PATH_VARIABLE) UUID review,
                           @PathVariable("action") String action, @Valid @RequestBody FollowupRequest request) {
        return service.followup(project, review, operation(action), request.command());
    }

    @GetMapping(value = "/interim-reviews/{review}/follow-ups", produces = MediaType.APPLICATION_JSON_VALUE)
    public String readFollowups(@PathVariable("id") UUID project, @PathVariable(REVIEW_PATH_VARIABLE) UUID review) {
        return service.followup(project, review, READ_OPERATION,
                ProjectWorkflowCommands.readFollowup());
    }

    @PostMapping(value = "/lifecycle/requests", produces = MediaType.APPLICATION_JSON_VALUE)
    public String requestLifecycle(@PathVariable("id") UUID project, @Valid @RequestBody LifecycleRequestBody request) {
        return service.lifecycleRequest(project, null, "REQUEST", new ProjectWorkflowCommands.LifecycleRequest(
                request.version(), request.type(), request.reasonCode(), request.reason()));
    }

    @PostMapping(value = "/lifecycle/requests/{requestId}/{action}", produces = MediaType.APPLICATION_JSON_VALUE)
    public String decideLifecycle(@PathVariable("id") UUID project, @PathVariable("requestId") UUID requestId,
                                  @PathVariable("action") String action, @Valid @RequestBody ReasonRequest request) {
        return service.lifecycleRequest(project, requestId, operation(action),
                new ProjectWorkflowCommands.LifecycleRequest(request.version(), null, null, request.reason()));
    }

    @GetMapping(value = "/lifecycle/requests", produces = MediaType.APPLICATION_JSON_VALUE)
    public String readLifecycleRequests(@PathVariable("id") UUID project) {
        return service.lifecycleRequest(project, null, READ_OPERATION,
                ProjectWorkflowCommands.readLifecycleRequest());
    }

    @PostMapping(value = "/blockers", produces = MediaType.APPLICATION_JSON_VALUE)
    public String reportBlocker(@PathVariable("id") UUID project, @Valid @RequestBody BlockerReport request) {
        return service.blocker(project, null, "REPORT", request.command());
    }

    @PostMapping(value = "/blockers/{blocker}/{action}", produces = MediaType.APPLICATION_JSON_VALUE)
    public String actOnBlocker(@PathVariable("id") UUID project, @PathVariable("blocker") UUID blocker,
                              @PathVariable("action") String action, @Valid @RequestBody BlockerAction request) {
        return service.blocker(project, blocker, operation(action), request.command());
    }

    @GetMapping(value = "/blockers", produces = MediaType.APPLICATION_JSON_VALUE)
    public String readBlockers(@PathVariable("id") UUID project) {
        return service.blocker(project, null, READ_OPERATION, ProjectWorkflowCommands.readBlocker());
    }

    private static String operation(String action) {
        String value = action.replace('-', '_').toUpperCase(Locale.ROOT);
        if (READ_OPERATION.equals(value) || "REPORT".equals(value) || "REQUEST".equals(value)) {
            throw new IllegalArgumentException("Invalid workflow action");
        }
        return value;
    }
}
