package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.dto.OrganizationMessageRequest;
import com.jamesstevens.epms.project.service.ProjectCollaborationService;
import edu.umd.cs.findbugs.annotations.SuppressFBWarnings;
import jakarta.validation.Valid;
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
@RequestMapping(value = "/api/messages", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class OrganizationMessageController {
    private final ProjectCollaborationService service;

    @SuppressFBWarnings(value = "EI_EXPOSE_REP2",
            justification = "Spring-managed dependency injection; the collaborator is not owned mutable data.")
    public OrganizationMessageController(ProjectCollaborationService service) {
        this.service = service;
    }

    @GetMapping
    public ResponseEntity<String> inbox(@RequestParam(name = "archived", defaultValue = "false") boolean archived,
                                         @RequestParam(name = "limit", defaultValue = "50") int limit,
                                         @RequestParam(name = "offset", defaultValue = "0") int offset) {
        return response(service.messages(archived, limit, offset));
    }

    @GetMapping("/page")
    public ResponseEntity<String> page(@RequestParam(name = "box", defaultValue = "INBOX") String box,
                                       @RequestParam(name = "limit", defaultValue = "50") int limit,
                                       @RequestParam(name = "offset", defaultValue = "0") int offset) {
        return response(service.messagePage(box, limit, offset));
    }

    @GetMapping("/recipients")
    public ResponseEntity<String> recipients(@RequestParam(name = "query", defaultValue = "") String query,
                                             @RequestParam(name = "limit", defaultValue = "50") int limit,
                                             @RequestParam(name = "offset", defaultValue = "0") int offset,
                                             @RequestParam(name = "replyToId", required = false) UUID reply) {
        return response(reply == null ? service.messageRecipients(query, limit, offset)
                : service.messageReplyRecipients(reply, query, limit, offset));
    }

    @GetMapping("/unread")
    public ResponseEntity<String> unread() {
        return response(service.messageUnread());
    }

    @PostMapping
    public ResponseEntity<String> send(@Valid @RequestBody OrganizationMessageRequest request) {
        return response(service.sendMessage(request));
    }

    @PostMapping("/{eventId}/state")
    public ResponseEntity<String> state(@PathVariable("eventId") UUID event,
                                         @RequestParam("action") String action) {
        return response(service.messageState(event, action));
    }

    private static ResponseEntity<String> response(String body) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .contentType(MediaType.APPLICATION_JSON).body(body);
    }
}
