package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.service.ProjectNotificationService;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.CacheControl;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping(value = "/api/project-notifications", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectNotificationController {
    private static final String NOTIFICATION = "notificationId";
    private final ProjectNotificationService service;

    public ProjectNotificationController(ProjectNotificationService service) {
        this.service = service;
    }

    @GetMapping("/preferences")
    public ResponseEntity<String> preferences() {
        return privateResponse(service.preferences());
    }

    @PostMapping("/preferences")
    public ResponseEntity<String> updatePreferences(@RequestParam("communicationEnabled") boolean enabled) {
        return privateResponse(service.updatePreferences(enabled));
    }

    @GetMapping("/unread")
    public ResponseEntity<String> unread() {
        return privateResponse(service.unread());
    }

    @GetMapping
    public ResponseEntity<String> inbox(@RequestParam(name = "limit", defaultValue = "50") int limit,
                                        @RequestParam(name = "offset", defaultValue = "0") int offset) {
        return privateResponse(service.inbox(limit, offset));
    }

    @PostMapping("/{notificationId}/read")
    public boolean read(@PathVariable(NOTIFICATION) UUID notification) {
        return service.read(notification);
    }

    @PostMapping("/{notificationId}/acknowledge")
    public boolean acknowledge(@PathVariable(NOTIFICATION) UUID notification) {
        return service.acknowledge(notification);
    }

    @GetMapping("/dispatch-failures")
    public ResponseEntity<String> failures(@RequestParam(name = "limit", defaultValue = "50") int limit,
                                           @RequestParam(name = "offset", defaultValue = "0") int offset) {
        return privateResponse(service.failures(limit, offset));
    }

    @PostMapping("/dispatch-failures/{sourceKind}/{sourceId}/retry")
    public boolean retry(@PathVariable("sourceKind") String kind, @PathVariable("sourceId") UUID source) {
        return service.retry(kind, source);
    }

    private static ResponseEntity<String> privateResponse(String body) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .contentType(MediaType.APPLICATION_JSON).body(body);
    }
}
