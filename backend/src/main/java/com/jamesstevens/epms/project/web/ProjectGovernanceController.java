package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.dto.ClassificationView;
import com.jamesstevens.epms.project.dto.GovernanceDenialView;
import com.jamesstevens.epms.project.dto.SectionHistoryView;
import com.jamesstevens.epms.project.dto.SectionTerminologyChange;
import com.jamesstevens.epms.project.dto.SectionView;
import com.jamesstevens.epms.project.dto.TeamClassificationChange;
import com.jamesstevens.epms.project.service.ProjectGovernanceService;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import java.util.List;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

/** Governance endpoints; the service binds the actor and SQL rechecks authority. */
@RestController
@RequestMapping("/api/project-governance")
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectGovernanceController {
    private final ProjectGovernanceService governance;

    public ProjectGovernanceController(ProjectGovernanceService governance) {
        this.governance = governance;
    }

    public record TerminologyRequest(
            @NotNull @Min(0) Long version,
            @Size(max = 150) String name,
            @Size(max = 150) String title,
            String description,
            boolean restore,
            boolean similarityOverride,
            @Size(max = 500) String overrideReason) implements ProjectStrictRequest { }

    public record ClassificationRequest(
            @NotNull UUID sectionId,
            @NotBlank String function,
            @NotNull @Min(-1) Long version,
            @NotBlank @Size(max = 500) String reason) implements ProjectStrictRequest { }

    public record VersionResponse(long version) { }
    public record ClassificationResponse(UUID classificationId) { }

    @GetMapping("/sections")
    public List<SectionView> sections() {
        return governance.sections();
    }

    @GetMapping("/sections/{id}/history")
    public List<SectionHistoryView> sectionHistory(
            @PathVariable("id") UUID sectionId,
            @RequestParam(defaultValue = "50") int limit,
            @RequestParam(defaultValue = "0") int offset) {
        return governance.sectionHistory(sectionId, limit, offset);
    }

    @PutMapping("/sections/{id}/terminology")
    public VersionResponse terminology(
            @PathVariable("id") UUID sectionId,
            @Valid @RequestBody TerminologyRequest request) {
        return new VersionResponse(governance.updateTerminology(
                sectionId, new SectionTerminologyChange(
                        request.version(),
                        request.name(),
                        request.title(),
                        request.description(),
                        request.restore(),
                        request.similarityOverride(),
                        request.overrideReason())));
    }

    @GetMapping("/teams/{id}/classification")
    public List<ClassificationView> classification(
            @PathVariable("id") UUID teamId) {
        return governance.classification(teamId);
    }

    @GetMapping("/teams/{id}/classification/history")
    public List<ClassificationView> classificationHistory(
            @PathVariable("id") UUID teamId,
            @RequestParam(defaultValue = "50") int limit,
            @RequestParam(defaultValue = "0") int offset) {
        return governance.classificationHistory(teamId, limit, offset);
    }

    @PutMapping("/teams/{id}/classification")
    public ClassificationResponse classify(
            @PathVariable("id") UUID teamId,
            @Valid @RequestBody ClassificationRequest request) {
        return new ClassificationResponse(governance.classifyTeam(
                teamId, new TeamClassificationChange(
                        request.sectionId(),
                        request.function(),
                        request.version(),
                        request.reason())));
    }
    @GetMapping("/denials")
    public List<GovernanceDenialView> denials(
            @RequestParam(defaultValue = "50") int limit,
            @RequestParam(defaultValue = "0") int offset) {
        return governance.denials(limit, offset);
    }
}
