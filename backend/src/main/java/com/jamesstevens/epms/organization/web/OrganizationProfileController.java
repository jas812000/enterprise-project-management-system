package com.jamesstevens.epms.organization.web;

import com.jamesstevens.epms.organization.service.OrganizationProfileService;
import com.jamesstevens.epms.project.web.ProjectStrictRequest;
import jakarta.validation.Valid;
import java.util.UUID;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.CacheControl;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping(value = "/api/organization", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class OrganizationProfileController {
    private final OrganizationProfileService profiles;

    public OrganizationProfileController(OrganizationProfileService profiles) {
        this.profiles = profiles;
    }

    public record ProfileRequest(@NotNull @Min(0) Long version,
                                 @NotBlank @Size(max = 200) String name,
                                 String description, @NotBlank @Size(max = 500) String reason,
                                 @NotNull Boolean confirmed) implements ProjectStrictRequest { }

    @GetMapping
    public ResponseEntity<String> read() {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(profiles.read());
    }

    @PutMapping
    public ResponseEntity<String> update(@Valid @RequestBody ProfileRequest request) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .body(profiles.update(request.version(), request.name(), request.description(),
                        request.reason(), request.confirmed()));
    }
    @GetMapping("/critical-notifications")
    public ResponseEntity<String> criticalInbox(@RequestParam(defaultValue = "0") int offset) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(profiles.criticalInbox(offset));
    }

    @PostMapping("/critical-notifications/{eventId}/acknowledge")
    public ResponseEntity<Void> acknowledgeCritical(@PathVariable UUID eventId) {
        profiles.acknowledgeCritical(eventId);
        return ResponseEntity.noContent().cacheControl(CacheControl.noStore()).build();
    }
}
