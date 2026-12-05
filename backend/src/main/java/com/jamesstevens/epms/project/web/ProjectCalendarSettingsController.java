package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.service.ProjectCollaborationService;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;
import java.util.function.UnaryOperator;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.CacheControl;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping(value = "/api/project-calendar-settings", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public final class ProjectCalendarSettingsController {
    private final UnaryOperator<String> timezoneOperation;

    public ProjectCalendarSettingsController(ProjectCollaborationService service) {
        this.timezoneOperation = service::timezone;
    }

    public record TimezoneRequest(@NotBlank @Size(max = 100) String timezone) implements ProjectStrictRequest { }

    @GetMapping
    public ResponseEntity<String> read() {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(timezoneOperation.apply(null));
    }

    @PostMapping
    public ResponseEntity<String> update(@Valid @RequestBody TimezoneRequest request) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .body(timezoneOperation.apply(request.timezone()));
    }
}
