package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.dto.ProjectWorkflowCommands;
import com.jamesstevens.epms.project.service.ProjectLifecycleService;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import java.util.Locale;
import java.util.Set;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.MediaType;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping(value = "/api/projects/{id}", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectAssuranceController {
    private static final String REVIEW_VARIABLE = "review";
    private static final String READ = "READ";
    private static final Set<String> FINAL_ACTIONS = Set.of("ASSIGN", "FINDINGS", "APPROVE", "RETURN");
    private static final Set<String> RETURNED_ACTIONS = Set.of("ASSIGN", "DEFICIENCY", "SUBMIT", "VERIFY",
            "REJECT", "RESTART");

    private final ProjectLifecycleService service;

    public ProjectAssuranceController(ProjectLifecycleService service) {
        this.service = service;
    }

    public record FinalReviewRequest(@NotNull @Min(0) Long version, UUID participationId,
                                     @NotBlank @Size(max = 500) String reason, @Size(max = 500) String findings,
                                     @Size(max = 500) String recommendations) implements ProjectStrictRequest {
        private ProjectWorkflowCommands.FinalReview command() {
            return new ProjectWorkflowCommands.FinalReview(version, participationId, reason, findings, recommendations);
        }
    }

    public record ReturnedRequest(@NotNull @Min(0) Long version, UUID participationId, UUID deficiencyId,
                                  @NotBlank @Size(max = 500) String reason, @Size(max = 500) String correction,
                                  @Size(max = 500) String evidence) implements ProjectStrictRequest {
        private ProjectWorkflowCommands.Returned command() {
            return new ProjectWorkflowCommands.Returned(version, participationId, deficiencyId, reason, correction,
                    evidence);
        }
    }

    @PostMapping("/final-reviews")
    public String request(@PathVariable("id") UUID project,
                          @Valid @RequestBody ProjectLifecycleController.ReasonRequest request) {
        return service.finalReview(project, null, "REQUEST",
                new ProjectWorkflowCommands.FinalReview(request.version(), null, request.reason(), null, null));
    }

    @PostMapping("/final-reviews/{review}/{action}")
    public String finalReview(@PathVariable("id") UUID project, @PathVariable(REVIEW_VARIABLE) UUID review,
                              @PathVariable("action") String action, @Valid @RequestBody FinalReviewRequest request) {
        return service.finalReview(project, review, operation(action, FINAL_ACTIONS), request.command());
    }

    @GetMapping("/final-reviews/{review}")
    public String readFinal(@PathVariable("id") UUID project, @PathVariable(REVIEW_VARIABLE) UUID review) {
        return service.finalReview(project, review, READ,
                new ProjectWorkflowCommands.FinalReview(null, null, null, null, null));
    }

    @PostMapping("/returned/{review}/{action}")
    public String returned(@PathVariable("id") UUID project, @PathVariable(REVIEW_VARIABLE) UUID review,
                           @PathVariable("action") String action, @Valid @RequestBody ReturnedRequest request) {
        return service.returned(project, review, operation(action, RETURNED_ACTIONS), request.command());
    }

    @GetMapping("/returned/{review}")
    public String readReturned(@PathVariable("id") UUID project, @PathVariable(REVIEW_VARIABLE) UUID review) {
        return service.returned(project, review, READ,
                new ProjectWorkflowCommands.Returned(null, null, null, null, null, null));
    }

    private static String operation(String action, Set<String> allowed) {
        String value = action.toUpperCase(Locale.ROOT);
        if (!allowed.contains(value)) {
            throw new IllegalArgumentException("Invalid assurance action");
        }
        return value;
    }
}
