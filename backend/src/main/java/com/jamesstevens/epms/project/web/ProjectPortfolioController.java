package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.dto.ProjectPortfolioQuery;
import com.jamesstevens.epms.project.service.ProjectCollaborationService;
import com.jamesstevens.epms.project.service.ProjectNativeExports;
import java.io.IOException;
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
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping(value = "/api/project-portfolio", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectPortfolioController {
    private static final String EXCEL_MEDIA = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet";
    private final ProjectCollaborationService service;

    @SuppressFBWarnings(value = "EI_EXPOSE_REP2",
            justification = "Spring-managed dependency injection; the collaborator is not owned mutable data.")
    public ProjectPortfolioController(ProjectCollaborationService service) {
        this.service = service;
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
    public ResponseEntity<String> workspaceOverview(@PathVariable("projectId") UUID project) {
        return json(service.workspaceOverview(project));
    }

    @GetMapping("/count")
    public ResponseEntity<String> count(@ModelAttribute ProjectPortfolioQuery query) {
        return json(service.portfolio("COUNT", query));
    }

    @GetMapping("/autocomplete")
    public ResponseEntity<String> autocomplete(@ModelAttribute ProjectPortfolioQuery query) {
        return json(service.portfolio("AUTOCOMPLETE", query));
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
        byte[] bytes = ProjectNativeExports.render(service.portfolio(format, query), format);
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .header(HttpHeaders.CONTENT_DISPOSITION, "attachment; filename=project-portfolio." + extension)
                .header("X-Content-Type-Options", "nosniff")
                .contentType(MediaType.parseMediaType(media)).body(bytes);
    }

    @GetMapping("/{projectId}/support")
    public ResponseEntity<String> supportWorkspace(@PathVariable("projectId") UUID project) {
        return json(service.supportWorkspace(project));
    }

    @GetMapping("/{projectId}/assurance")
    public ResponseEntity<String> report(@PathVariable("projectId") UUID project) {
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
