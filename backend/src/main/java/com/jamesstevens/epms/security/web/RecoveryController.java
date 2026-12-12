package com.jamesstevens.epms.security.web;

import com.jamesstevens.epms.security.service.PasswordRecoveryService;
import jakarta.servlet.http.HttpServletRequest;
import java.util.function.BiConsumer;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

/** Public recovery operations retain the existing CSRF and source-rate protection. */
@RestController
@RequestMapping("/api/auth/recovery")
@ConditionalOnProperty(name = "epms.security.recovery.enabled", havingValue = "true")
public final class RecoveryController {
    private final BiConsumer<String, HttpServletRequest> requestRecovery;
    private final Completion completeRecovery;
    private final BiConsumer<String, HttpServletRequest> requestAssisted;
    private final boolean assistedEnabled;

    public RecoveryController(PasswordRecoveryService service,
            @Value("${epms.security.recovery.assisted-enabled:false}") boolean assistedEnabled) {
        this.assistedEnabled = assistedEnabled;
        this.requestAssisted = service::requestAssisted;
        this.requestRecovery = service::request;
        this.completeRecovery = service::complete;
    }

    @FunctionalInterface
    private interface Completion {
        boolean complete(String token, String password, HttpServletRequest request);
    }

    public record RequestEmail(String email, boolean assisted) {
        @Override public String toString() { return "RequestEmail[REDACTED]"; }
    }
    public record ResetPassword(String token, String newPassword) {
        @Override public String toString() { return "ResetPassword[REDACTED]"; }
    }

    @PostMapping("/request")
    public ResponseEntity<Void> request(@RequestBody RequestEmail body, HttpServletRequest request) {
        if (body.assisted()) {
            if (assistedEnabled) {
                requestAssisted.accept(body.email(), request);
            }
        } else {
            requestRecovery.accept(body.email(), request);
        }
        return ResponseEntity.accepted().build();
    }

    @PostMapping("/complete")
    public ResponseEntity<Void> complete(@RequestBody ResetPassword body, HttpServletRequest request) {
        boolean completed = completeRecovery.complete(body.token(), body.newPassword(), request);
        if (completed) {
            jakarta.servlet.http.HttpSession session = request.getSession(false);
            if (session != null) {
                session.invalidate();
            }
            org.springframework.security.core.context.SecurityContextHolder.clearContext();
        }
        return completed ? ResponseEntity.noContent().build() : ResponseEntity.badRequest().build();
    }
}
