package com.jamesstevens.epms.security.rbac;

import java.util.Map;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

/** Restricted administrative entry point; existing session authentication and CSRF apply. */
@RestController
@RequestMapping("/api/security/users")
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class MemberProvisioningController {
    private final MemberProvisioningService service;

    public MemberProvisioningController(MemberProvisioningService service) {
        this.service = service;
    }

    public record ProvisionedUser(UUID userId) { }

    @PostMapping("/provision-member")
    public ResponseEntity<ProvisionedUser> provision(Authentication authentication,
            @RequestBody Map<String, Object> request) {
        return ResponseEntity.status(HttpStatus.CREATED).body(new ProvisionedUser(service.provision(authentication,
                request)));
    }
}
