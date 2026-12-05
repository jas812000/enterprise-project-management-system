package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.service.ProjectDraftService;
import com.jamesstevens.epms.project.web.ProjectDraftController.AcceptanceDecisionRequest;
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
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping("/api/projects")
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectExternalEvidenceController {
    private static final String CRITERION_ID = "criterionId";

    private final ProjectDraftService drafts;

    @SuppressFBWarnings(value = "EI_EXPOSE_REP2",
            justification = "Spring injects a managed service; copying it would break dependency injection.")
    public ProjectExternalEvidenceController(ProjectDraftService drafts) {
        this.drafts = drafts;
    }

    public record ExternalEvidenceRequest(@NotNull @Min(0) Long version, @NotNull @Min(1) Long criterionRevision,
                                          @NotBlank @Size(max = 200) String externalRecipient,
                                          @NotBlank @Size(max = 500) String evidenceReference)
            implements ProjectStrictRequest { }

    @PostMapping(value = "/{id}/criteria/{criterionId}/external-evidence", produces = MediaType.APPLICATION_JSON_VALUE)
    public String recordExternalEvidence(
            @PathVariable("id") UUID projectId,
            @PathVariable(CRITERION_ID) UUID criterionId,
            @Valid @RequestBody ExternalEvidenceRequest request) {
        return drafts.externalEvidence(projectId, request.version(), criterionId, request.criterionRevision(),
                request.externalRecipient(), request.evidenceReference());
    }

    @GetMapping(value = "/{id}/criteria/{criterionId}/external-evidence", produces = MediaType.APPLICATION_JSON_VALUE)
    public String evidencePage(@PathVariable("id") UUID projectId, @PathVariable(CRITERION_ID) UUID criterionId,
                               @RequestParam(required = false) Long before,
                               @RequestParam(defaultValue = "50") Integer limit) {
        return drafts.evidencePage(projectId, criterionId, before, limit);
    }

    public record EvidenceSupersessionRequest(@NotNull @Min(0) Long version,
                                              @NotNull @Min(1) Long criterionRevision,
                                              @NotNull UUID replacementId,
                                              @NotBlank @Size(max = 500) String reason)
            implements ProjectStrictRequest { }

    @PostMapping(value = "/{id}/criteria/{criterionId}/external-evidence/{evidenceId}/review",
            produces = MediaType.APPLICATION_JSON_VALUE)
    public String reviewEvidence(@PathVariable("id") UUID projectId, @PathVariable(CRITERION_ID) UUID criterionId,
                                 @PathVariable("evidenceId") UUID evidenceId,
                                 @Valid @RequestBody AcceptanceDecisionRequest request) {
        return drafts.evidenceAction("EXTERNAL_EVIDENCE_REVIEW", projectId, criterionId, evidenceId,
                request.version(), request.criterionRevision(), request.approved(), null, request.reason());
    }

    @PostMapping(value = "/{id}/criteria/{criterionId}/external-evidence/{evidenceId}/supersede",
            produces = MediaType.APPLICATION_JSON_VALUE)
    public String supersedeEvidence(@PathVariable("id") UUID projectId, @PathVariable(CRITERION_ID) UUID criterionId,
                                    @PathVariable("evidenceId") UUID evidenceId,
                                    @Valid @RequestBody EvidenceSupersessionRequest request) {
        return drafts.evidenceAction("EXTERNAL_EVIDENCE_SUPERSEDE", projectId, criterionId, evidenceId,
                request.version(), request.criterionRevision(), null, request.replacementId(), request.reason());
    }
}
