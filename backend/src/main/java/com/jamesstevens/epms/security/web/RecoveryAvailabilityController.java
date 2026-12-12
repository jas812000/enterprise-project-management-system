package com.jamesstevens.epms.security.web;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

/** Advertises only the global recovery configuration, never account information. */
@RestController
public final class RecoveryAvailabilityController {
    private final boolean enabled;
    private final boolean assistedEnabled;

    public RecoveryAvailabilityController(@Value("${epms.security.recovery.enabled:false}") boolean enabled,
            @Value("${epms.security.recovery.assisted-enabled:false}") boolean assistedEnabled) {
        this.enabled = enabled;
        this.assistedEnabled = assistedEnabled;
    }

    public record Availability(boolean enabled, boolean assistedEnabled) { }

    @GetMapping("/api/auth/recovery/status")
    public Availability status() {
        return new Availability(enabled, enabled && assistedEnabled);
    }
}
