package com.jamesstevens.epms.task.web;

import com.jamesstevens.epms.project.service.ProjectReportPresentation;
import com.jamesstevens.epms.task.service.TaskCommandService;
import edu.umd.cs.findbugs.annotations.SuppressFBWarnings;
import java.io.IOException;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.CacheControl;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping(value = "/api/projects/{project}/tasks/reports", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class TaskReportController {
    private static final String PROJECT = "project";
    private static final String PAGE_SIZE = "100";
    private static final String PAGE_START = "0";
    private static final String EXCEL_MEDIA = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet";
    private final TaskCommandService service;
    private final ProjectReportPresentation presentation;

    @SuppressFBWarnings(value = "EI_EXPOSE_REP2",
            justification = "Spring-managed service reference; copying it would break dependency injection.")
    public TaskReportController(TaskCommandService service, ProjectReportPresentation presentation) {
        this.service = service;
        this.presentation = presentation;
    }

    @GetMapping("/metrics")
    public ResponseEntity<String> metrics(@PathVariable(PROJECT) UUID project) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(service.report(project, "METRICS", 1, 0));
    }

    @GetMapping(value = "/export", produces = "text/csv")
    public ResponseEntity<String> csv(@PathVariable(PROJECT) UUID project,
            @RequestParam(defaultValue = PAGE_SIZE) int limit, @RequestParam(defaultValue = PAGE_START) int offset) {
        return attachment("csv", "text/csv;charset=UTF-8").body(service.report(project, "CSV", limit, offset));
    }

    @GetMapping(value = "/export/xlsx", produces = EXCEL_MEDIA)
    public ResponseEntity<byte[]> excel(@PathVariable(PROJECT) UUID project,
            @RequestParam(defaultValue = PAGE_SIZE) int limit, @RequestParam(defaultValue = PAGE_START) int offset)
            throws IOException {
        return attachment("xlsx", EXCEL_MEDIA).body(presentation.tasks(
                service.report(project, "XLSX", limit, offset), "XLSX", project, limit, offset));
    }

    @GetMapping(value = "/export/pdf", produces = MediaType.APPLICATION_PDF_VALUE)
    public ResponseEntity<byte[]> pdf(@PathVariable(PROJECT) UUID project,
            @RequestParam(defaultValue = PAGE_SIZE) int limit, @RequestParam(defaultValue = PAGE_START) int offset)
            throws IOException {
        return attachment("pdf", MediaType.APPLICATION_PDF_VALUE).body(presentation.tasks(
                service.report(project, "PDF", limit, offset), "PDF", project, limit, offset));
    }

    private static ResponseEntity.BodyBuilder attachment(String extension, String media) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .header(HttpHeaders.CONTENT_DISPOSITION, "attachment; filename=task-report." + extension)
                .header("X-Content-Type-Options", "nosniff").contentType(MediaType.parseMediaType(media));
    }
}
