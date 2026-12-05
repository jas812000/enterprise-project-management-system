package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.dto.ProjectCommunicationRequest;
import com.jamesstevens.epms.project.service.ProjectCollaborationService;
import edu.umd.cs.findbugs.annotations.SuppressFBWarnings;
import jakarta.validation.Valid;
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
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping(value = "/api/projects/{id}/communications", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectCommunicationController {
    private static final String PROJECT = "id";
    private static final String KIND = "kind";
    private final ProjectCollaborationService service;

    @SuppressFBWarnings(value = "EI_EXPOSE_REP2",
            justification = "Spring-managed dependency injection; the collaborator is not owned mutable data.")
    public ProjectCommunicationController(ProjectCollaborationService service) {
        this.service = service;
    }

    @GetMapping("/{kind}")
    public ResponseEntity<String> read(@PathVariable(PROJECT) UUID project, @PathVariable(KIND) String kind,
                                       @RequestParam(name = "limit", defaultValue = "50") int limit,
                                       @RequestParam(name = "offset", defaultValue = "0") int offset) {
        return response(service.read(project, kind.toUpperCase(Locale.ROOT), limit, offset));
    }

    @PostMapping("/{kind}")
    public ResponseEntity<String> write(@PathVariable(PROJECT) UUID project, @PathVariable(KIND) String kind,
                                        @Valid @RequestBody ProjectCommunicationRequest request) {
        return response(service.write(project, kind.toUpperCase(Locale.ROOT), request));
    }

    @GetMapping("/comments/{context}/{targetId}")
    public ResponseEntity<String> comments(@PathVariable(PROJECT) UUID project,
                                            @PathVariable("context") String context,
                                            @PathVariable("targetId") UUID target,
                                            @RequestParam(name = "limit", defaultValue = "50") int limit,
                                            @RequestParam(name = "offset", defaultValue = "0") int offset) {
        return response(service.readComments(project, context.toUpperCase(Locale.ROOT), target, limit, offset));
    }

    @PostMapping("/comments/{context}/{targetId}")
    public ResponseEntity<String> comment(@PathVariable(PROJECT) UUID project,
                                           @PathVariable("context") String context,
                                           @PathVariable("targetId") UUID target,
                                           @Valid @RequestBody ProjectCommunicationRequest request) {
        return response(service.writeComment(project, context.toUpperCase(Locale.ROOT), target, request));
    }

    private static ResponseEntity<String> response(String body) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .contentType(MediaType.APPLICATION_JSON).body(body);
    }
}
