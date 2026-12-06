package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.service.ProjectCollaborationService;
import edu.umd.cs.findbugs.annotations.SuppressFBWarnings;
import java.io.IOException;
import java.io.InputStream;
import java.util.UUID;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.CacheControl;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.multipart.MultipartFile;

@RestController
@RequestMapping("/api/project-attachments")
@ConditionalOnProperty(name = {"epms.rbac.enabled", "epms.project.attachments.enabled"}, havingValue = "true")
public class ProjectAttachmentController {
    private static final int MAX_BYTES = 1_048_576;
    private static final String EVENT = "eventId";
    private static final String PROJECT = "projectId";
    private static final String ITEM = "itemId";
    private static final String ATTACHMENT = "attachmentId";
    private static final String FILE_PARAM = "file";
    private final ProjectCollaborationService service;

    @SuppressFBWarnings(value = "EI_EXPOSE_REP2",
            justification = "Spring-managed dependency injection; the collaborator is not owned mutable data.")
    public ProjectAttachmentController(ProjectCollaborationService service) {
        this.service = service;
    }

    @PostMapping(value = "/events/{eventId}", consumes = MediaType.MULTIPART_FORM_DATA_VALUE,
            produces = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<String> upload(@PathVariable(EVENT) UUID event,
                                         @RequestParam(FILE_PARAM) MultipartFile file) throws IOException {
        return json(service.upload(event, file.getOriginalFilename(), file.getContentType(), bytes(file)));
    }

    @GetMapping(value = "/events/{eventId}", produces = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<String> list(@PathVariable(EVENT) UUID event) {
        return json(service.attachments(event));
    }

    @PostMapping(value = "/projects/{projectId}", consumes = MediaType.MULTIPART_FORM_DATA_VALUE)
    public ResponseEntity<String> uploadProject(@PathVariable(PROJECT) UUID project,
                                                @RequestParam(FILE_PARAM) MultipartFile file) throws IOException {
        return json(service.uploadGeneral(project, null, file.getOriginalFilename(),
                file.getContentType(), bytes(file)));
    }

    @GetMapping("/projects/{projectId}")
    public ResponseEntity<String> listProject(@PathVariable(PROJECT) UUID project) {
        return json(service.generalAttachments(project, null));
    }

    @PostMapping(value = "/projects/{projectId}/calendar/{itemId}", consumes = MediaType.MULTIPART_FORM_DATA_VALUE)
    public ResponseEntity<String> uploadCalendar(@PathVariable(PROJECT) UUID project, @PathVariable(ITEM) UUID item,
                                                 @RequestParam(FILE_PARAM) MultipartFile file) throws IOException {
        return json(service.uploadGeneral(project, item, file.getOriginalFilename(),
                file.getContentType(), bytes(file)));
    }

    @GetMapping("/projects/{projectId}/calendar/{itemId}")
    public ResponseEntity<String> listCalendar(@PathVariable(PROJECT) UUID project, @PathVariable(ITEM) UUID item) {
        return json(service.generalAttachments(project, item));
    }

    @PostMapping(value = "/projects/{projectId}/tasks/{taskId}", consumes = MediaType.MULTIPART_FORM_DATA_VALUE)
    public ResponseEntity<String> uploadTask(@PathVariable(PROJECT) UUID project, @PathVariable("taskId") UUID task,
                                             @RequestParam(FILE_PARAM) MultipartFile file) throws IOException {
        return json(service.uploadTask(project, task, file.getOriginalFilename(), file.getContentType(), bytes(file)));
    }

    @GetMapping("/projects/{projectId}/tasks/{taskId}")
    public ResponseEntity<String> listTask(@PathVariable(PROJECT) UUID project, @PathVariable("taskId") UUID task) {
        return json(service.taskAttachments(project, task));
    }

    public record RetentionRequest(@NotBlank @Size(max = 500) String reason) implements ProjectStrictRequest { }

    @GetMapping("/{attachmentId}/retention")
    public ResponseEntity<String> retention(@PathVariable(ATTACHMENT) UUID attachment) {
        return json(service.retention(attachment, "READ", null));
    }

    @PostMapping("/{attachmentId}/hold")
    public ResponseEntity<String> hold(@PathVariable(ATTACHMENT) UUID attachment,
                                       @Valid @RequestBody RetentionRequest request) {
        return json(service.retention(attachment, "HOLD", request.reason()));
    }

    @PostMapping("/{attachmentId}/release-hold")
    public ResponseEntity<String> release(@PathVariable(ATTACHMENT) UUID attachment,
                                          @Valid @RequestBody RetentionRequest request) {
        return json(service.retention(attachment, "RELEASE", request.reason()));
    }

    @PostMapping("/{attachmentId}/purge")
    public ResponseEntity<String> purge(@PathVariable(ATTACHMENT) UUID attachment,
                                        @Valid @RequestBody RetentionRequest request) {
        return json(service.retention(attachment, "PURGE", request.reason()));
    }

    private static byte[] bytes(MultipartFile file) throws IOException {
        if (file.isEmpty() || file.getSize() > MAX_BYTES) {
            throw new IllegalArgumentException("Invalid attachment size");
        }
        try (InputStream input = file.getInputStream()) {
            byte[] content = input.readNBytes(MAX_BYTES + 1);
            if (content.length == 0 || content.length > MAX_BYTES) {
                throw new IllegalArgumentException("Invalid attachment size");
            }
            return content;
        }
    }

    @GetMapping(value = "/{attachmentId}", produces = MediaType.APPLICATION_OCTET_STREAM_VALUE)
    public ResponseEntity<byte[]> download(@PathVariable(ATTACHMENT) UUID attachment) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .header(HttpHeaders.CONTENT_DISPOSITION, "attachment; filename=project-attachment.bin")
                .header("X-Content-Type-Options", "nosniff")
                .contentType(MediaType.APPLICATION_OCTET_STREAM).body(service.download(attachment));
    }

    private static ResponseEntity<String> json(String body) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .contentType(MediaType.APPLICATION_JSON).body(body);
    }
}
