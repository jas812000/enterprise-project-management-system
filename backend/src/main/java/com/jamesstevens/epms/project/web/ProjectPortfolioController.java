package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.dto.ProjectPortfolioQuery;
import com.jamesstevens.epms.project.service.ProjectCollaborationService;
import com.jamesstevens.epms.project.service.ProjectReportPresentation;
import java.io.IOException;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import edu.umd.cs.findbugs.annotations.SuppressFBWarnings;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.CacheControl;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.ModelAttribute;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping(value = "/api/project-portfolio", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectPortfolioController {
    private static final String PROJECT_ID = "projectId";
    private static final String EXCEL_MEDIA = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet";
    private final ProjectCollaborationService service;
    private final ProjectReportPresentation presentation;

    @SuppressFBWarnings(value = "EI_EXPOSE_REP2",
            justification = "Spring-managed dependency injection; the collaborator is not owned mutable data.")
    public ProjectPortfolioController(ProjectCollaborationService service, ProjectReportPresentation presentation) {
        this.service = service;
        this.presentation = presentation;
    }

    @GetMapping
    public ResponseEntity<String> search(@ModelAttribute ProjectPortfolioQuery query) {
        return json(service.portfolio("SEARCH", query));
    }

    @GetMapping("/capabilities")
    public ResponseEntity<String> workspaceCapabilities() {
        return json(service.workspaceCapabilities());
    }

    @GetMapping("/{projectId}/overview")
    public ResponseEntity<String> workspaceOverview(@PathVariable(PROJECT_ID) UUID project) {
        return json(service.workspaceOverview(project));
    }

    @GetMapping("/{projectId}/viewers")
    public ResponseEntity<String> viewerCandidates(@PathVariable(PROJECT_ID) UUID project,
            @RequestParam(name = "query", defaultValue = "") String query,
            @RequestParam(name = "limit", defaultValue = "20") int limit,
            @RequestParam(name = "offset", defaultValue = "0") int offset) {
        return json(service.viewerCandidates(project, query, limit, offset));
    }

    public record ViewerAssignmentRequest(@NotNull Boolean enabled,
            @NotBlank @Size(max = 500) String reason) implements ProjectStrictRequest { }

    @PutMapping("/{projectId}/viewers/{viewerId}")
    public ResponseEntity<String> viewerAssignment(@PathVariable(PROJECT_ID) UUID project,
            @PathVariable("viewerId") UUID target, @Valid @RequestBody ViewerAssignmentRequest request) {
        return json(service.viewerAssignment(project, target, request.enabled(), request.reason()));
    }

    @GetMapping("/count")
    public ResponseEntity<String> count(@ModelAttribute ProjectPortfolioQuery query) {
        return json(service.portfolio("COUNT", query));
    }

    @GetMapping("/autocomplete")
    public ResponseEntity<String> autocomplete(@ModelAttribute ProjectPortfolioQuery query) {
        return json(service.portfolio("AUTOCOMPLETE", query));
    }

    @GetMapping("/dashboard")
    public ResponseEntity<String> dashboard(
            @org.springframework.web.bind.annotation.RequestParam(name = "limit", defaultValue = "10") int limit,
            @org.springframework.web.bind.annotation.RequestParam(name = "offset", defaultValue = "0") int offset) {
        return json(service.dashboard(limit, offset));
    }

    @GetMapping("/metrics")
    public ResponseEntity<String> metrics(@ModelAttribute ProjectPortfolioQuery query) {
        return json(service.portfolio("METRICS", query));
    }

    @GetMapping("/summary")
    public ResponseEntity<String> summary(@ModelAttribute ProjectPortfolioQuery query) {
        return json(service.portfolio("SUMMARY", query));
    }

    @GetMapping(value = "/export", produces = "text/csv")
    public ResponseEntity<String> export(@ModelAttribute ProjectPortfolioQuery query) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .header(HttpHeaders.CONTENT_DISPOSITION, "attachment; filename=project-portfolio.csv")
                .header("X-Content-Type-Options", "nosniff")
                .contentType(MediaType.parseMediaType("text/csv;charset=UTF-8")).body(service.portfolio("CSV", query));
    }

    @GetMapping(value = "/export/xlsx", produces = EXCEL_MEDIA)
    public ResponseEntity<byte[]> excel(@ModelAttribute ProjectPortfolioQuery query) throws IOException {
        return nativeExport(query, "XLSX", EXCEL_MEDIA, "xlsx");
    }

    @GetMapping(value = "/export/pdf", produces = MediaType.APPLICATION_PDF_VALUE)
    public ResponseEntity<byte[]> pdf(@ModelAttribute ProjectPortfolioQuery query) throws IOException {
        return nativeExport(query, "PDF", MediaType.APPLICATION_PDF_VALUE, "pdf");
    }

    private ResponseEntity<byte[]> nativeExport(ProjectPortfolioQuery query, String format, String media,
                                                  String extension) throws IOException {
        byte[] bytes = presentation.portfolio(service.portfolio(format, query), format, query);
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .header(HttpHeaders.CONTENT_DISPOSITION, "attachment; filename=project-portfolio." + extension)
                .header("X-Content-Type-Options", "nosniff")
                .contentType(MediaType.parseMediaType(media)).body(bytes);
    }

    @GetMapping("/{projectId}/support")
    public ResponseEntity<String> supportWorkspace(@PathVariable(PROJECT_ID) UUID project) {
        return json(service.supportWorkspace(project));
    }

    @GetMapping("/{projectId}/assurance")
    public ResponseEntity<String> report(@PathVariable(PROJECT_ID) UUID project) {
        return json(service.assuranceReport(project));
    }

    @GetMapping("/calendar")
    public ResponseEntity<String> calendar(@ModelAttribute ProjectPortfolioQuery query) {
        return json(service.calendar(query.from(), query.endDate(), query.limit(), query.offset()));
    }

    @GetMapping("/team-workload")
    public ResponseEntity<String> workload(@ModelAttribute ProjectPortfolioQuery query) {
        return json(service.workload(query.from(), query.endDate(), query.limit(), query.offset()));
    }

    private static ResponseEntity<String> json(String body) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .contentType(MediaType.APPLICATION_JSON).body(body);
    }
}
