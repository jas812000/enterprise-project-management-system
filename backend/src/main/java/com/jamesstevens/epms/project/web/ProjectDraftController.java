package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.dto.ProjectDraftView;
import com.jamesstevens.epms.project.service.ProjectDraftService;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import java.time.LocalDate;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping("/api/projects")
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectDraftController {
    private final ProjectDraftService drafts;

    public ProjectDraftController(ProjectDraftService drafts) {
        this.drafts = drafts;
    }

    public record CreateRequest(@NotBlank @Size(max = 200) String name,
                                @Size(max = 10_000) String description, LocalDate startDate,
                                LocalDate endDate) implements ProjectStrictRequest { }

    public record SaveRequest(@NotNull @Min(0) Long version, @NotBlank @Size(max = 200) String name,
                              @Size(max = 10_000) String description, LocalDate startDate,
                              LocalDate endDate) implements ProjectStrictRequest { }

    public record ArchiveRequest(@NotNull @Min(0) Long version,
                                 @NotBlank @Size(max = 500) String reason) implements ProjectStrictRequest { }

    @PostMapping
    @ResponseStatus(HttpStatus.CREATED)
    public ProjectDraftView create(@Valid @RequestBody CreateRequest request) {
        return drafts.execute("CREATE", null, null, request.name(), request.description(),
                request.startDate(), request.endDate(), null);
    }

    @GetMapping("/{id}")
    public ProjectDraftView read(@PathVariable("id") UUID projectId) {
        return drafts.execute("READ", projectId, null, null, null, null, null, null);
    }

    @PutMapping("/{id}/setup")
    public ProjectDraftView save(@PathVariable("id") UUID projectId, @Valid @RequestBody SaveRequest request) {
        return drafts.execute("SAVE", projectId, request.version(), request.name(), request.description(),
                request.startDate(), request.endDate(), null);
    }

    @PostMapping("/{id}/archive-draft")
    public ProjectDraftView archive(@PathVariable("id") UUID projectId, @Valid @RequestBody ArchiveRequest request) {
        return drafts.execute("ARCHIVE", projectId, request.version(), null, null, null, null, request.reason());
    }

    public record ScheduleRequest(@NotNull @Min(0) Long version, UUID itemId,
                                  @NotBlank @Size(max = 20) String kind,
                                  @NotBlank @Size(max = 200) String title,
                                  @Size(max = 10_000) String description, LocalDate dueDate,
                                  @NotNull Boolean completed) implements ProjectStrictRequest { }

    @GetMapping(value = "/{id}/schedule", produces = MediaType.APPLICATION_JSON_VALUE)
    public String schedule(@PathVariable("id") UUID projectId) {
        return drafts.schedule("READ", projectId, null, null, null, null, null, null, null);
    }

    @PutMapping(value = "/{id}/schedule", produces = MediaType.APPLICATION_JSON_VALUE)
    public String saveSchedule(@PathVariable("id") UUID projectId, @Valid @RequestBody ScheduleRequest request) {
        return drafts.schedule("SAVE", projectId, request.version(), request.itemId(), request.kind(),
                request.title(), request.description(), request.dueDate(), request.completed());
    }

    public record CriteriaRequest(@NotNull @Min(0) Long version, UUID criterionId,
                                  @NotBlank @Size(max = 200) String title,
                                  @NotBlank @Size(max = 10_000) String measurement,
                                  @NotBlank @Size(max = 10_000) String evidenceRequirement)
            implements ProjectStrictRequest { }

    @GetMapping(value = "/{id}/criteria", produces = MediaType.APPLICATION_JSON_VALUE)
    public String criteria(@PathVariable("id") UUID projectId) {
        return drafts.criteria("READ", projectId, null, null, null, null, null);
    }

    @PutMapping(value = "/{id}/criteria", produces = MediaType.APPLICATION_JSON_VALUE)
    public String saveCriteria(@PathVariable("id") UUID projectId, @Valid @RequestBody CriteriaRequest request) {
        return drafts.criteria("SAVE", projectId, request.version(), request.criterionId(), request.title(),
                request.measurement(), request.evidenceRequirement());
    }

    public record RelationshipRequest(@NotNull @Min(0) Long version, @NotNull UUID targetId,
                                      @NotBlank @Size(max = 500) String reason) implements ProjectStrictRequest { }

    public record RelationshipResult(long version) { }

    @PostMapping("/{id}/appointments/project-manager")
    public RelationshipResult appointProjectManager(@PathVariable("id") UUID projectId,
                                                    @Valid @RequestBody RelationshipRequest request) {
        return new RelationshipResult(drafts.initialRelationship("APPOINT_PM", projectId, request.version(),
                request.targetId(), request.reason()));
    }

    @PostMapping("/{id}/appointments/pad-manager")
    public RelationshipResult appointPadManager(@PathVariable("id") UUID projectId,
                                                @Valid @RequestBody RelationshipRequest request) {
        return new RelationshipResult(drafts.initialRelationship("APPOINT_PAD", projectId, request.version(),
                request.targetId(), request.reason()));
    }

    @PostMapping("/{id}/team-allocations")
    public RelationshipResult allocateTeam(@PathVariable("id") UUID projectId,
                                           @Valid @RequestBody RelationshipRequest request) {
        return new RelationshipResult(drafts.initialRelationship("ALLOCATE_TEAM", projectId, request.version(),
                request.targetId(), request.reason()));
    }

    public record AcceptanceDecisionRequest(@NotNull @Min(0) Long version,
                                            @NotNull @Min(1) Long criterionRevision,
                                            @NotNull Boolean approved,
                                            @NotBlank @Size(max = 500) String reason)
            implements ProjectStrictRequest { }

    @PutMapping(value = "/{id}/acceptance-recipient", produces = MediaType.APPLICATION_JSON_VALUE)
    public String designateRecipient(@PathVariable("id") UUID projectId,
                                     @Valid @RequestBody RelationshipRequest request) {
        return drafts.acceptanceDecision("DESIGNATE", projectId, request.version(), request.targetId(),
                null, null, request.reason());
    }

    @PostMapping(value = "/{id}/criteria/{criterionId}/agreement", produces = MediaType.APPLICATION_JSON_VALUE)
    public String agreeCriterion(@PathVariable("id") UUID projectId, @PathVariable("criterionId") UUID criterionId,
                                 @Valid @RequestBody AcceptanceDecisionRequest request) {
        return drafts.acceptanceDecision("AGREEMENT", projectId, request.version(), criterionId,
                request.criterionRevision(), request.approved(), request.reason());
    }

    @PostMapping(value = "/{id}/criteria/{criterionId}/verification", produces = MediaType.APPLICATION_JSON_VALUE)
    public String verifyCriterion(@PathVariable("id") UUID projectId, @PathVariable("criterionId") UUID criterionId,
                                  @Valid @RequestBody AcceptanceDecisionRequest request) {
        return drafts.acceptanceDecision("VERIFICATION", projectId, request.version(), criterionId,
                request.criterionRevision(), request.approved(), request.reason());
    }

    @PostMapping(value = "/{id}/schedule/{itemId}/remove", produces = MediaType.APPLICATION_JSON_VALUE)
    public String removeScheduleItem(@PathVariable("id") UUID projectId, @PathVariable("itemId") UUID itemId,
                                     @Valid @RequestBody ArchiveRequest request) {
        return drafts.schedule("REMOVE", projectId, request.version(), itemId, null, null,
                request.reason(), null, null);
    }

    public record FinalizeRequest(@NotNull @Min(0) Long version) implements ProjectStrictRequest { }

    @GetMapping(value = "/{id}/readiness", produces = MediaType.APPLICATION_JSON_VALUE)
    public String readiness(@PathVariable("id") UUID projectId) {
        return drafts.publish("READINESS_READ", projectId, null);
    }

    @PostMapping(value = "/{id}/finalize", produces = MediaType.APPLICATION_JSON_VALUE)
    public String finalizeSetup(@PathVariable("id") UUID projectId, @Valid @RequestBody FinalizeRequest request) {
        return drafts.publish("FINALIZE", projectId, request.version());
    }

    public record ExternalEvidenceRequest(@NotNull @Min(0) Long version, @NotNull @Min(1) Long criterionRevision,
                                          @NotBlank @Size(max = 200) String externalRecipient,
                                          @NotBlank @Size(max = 500) String evidenceReference)
            implements ProjectStrictRequest { }

    @PostMapping(value = "/{id}/criteria/{criterionId}/external-evidence", produces = MediaType.APPLICATION_JSON_VALUE)
    public String recordExternalEvidence(
            @PathVariable("id") UUID projectId,
            @PathVariable("criterionId") UUID criterionId,
            @Valid @RequestBody ExternalEvidenceRequest request) {
        return drafts.externalEvidence(projectId, request.version(), criterionId, request.criterionRevision(),
                request.externalRecipient(), request.evidenceReference());
    }
}
