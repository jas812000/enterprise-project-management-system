package com.jamesstevens.epms.security.web;

import com.jamesstevens.epms.security.service.RecoveryAssistanceService;
import com.jamesstevens.epms.security.service.RecoveryRepository.AssistanceCase;
import jakarta.servlet.http.HttpServletRequest;
import java.util.UUID;
import java.util.function.BiFunction;
import java.util.function.Predicate;
import org.springframework.boot.autoconfigure.condition.ConditionalOnExpression;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

/** Protected administrative operations. The authenticated session supplies the actor identity. */
@RestController
@RequestMapping("/api/auth/recovery/administration")
@ConditionalOnExpression("${epms.security.recovery.enabled:false} && !${epms.security.recovery.assisted-enabled:false}")
public final class RecoveryAssistanceController {
    private final Predicate<Authentication> assistanceAllowed;
    private final StartCase startCase;
    private final BiFunction<Authentication, UUID, AssistanceCase> inspectCase;
    private final ApproveCase approveCase;
    private final java.util.function.Function<Authentication, java.util.List<AssistanceCase>> pendingCases;

    public RecoveryAssistanceController(RecoveryAssistanceService service) {
        this.assistanceAllowed = service::available;
        this.startCase = service::start;
        this.inspectCase = service::inspect;
        this.approveCase = service::approve;
        this.pendingCases = service::pending;
    }

    @FunctionalInterface
    private interface StartCase {
        UUID start(Authentication actor, String email, boolean emergency, String reference,
                boolean verified, HttpServletRequest request);
    }
    @FunctionalInterface
    private interface ApproveCase {
        boolean approve(Authentication actor, UUID recoveryCase, String reference, boolean verified,
                HttpServletRequest request);
    }
    public record Capability(boolean canAssist) { }
    public record StartRequest(String email, boolean emergency, String verificationReference,
            boolean identityVerified) {
        @Override public String toString() { return "StartRequest[REDACTED]"; }
    }
    public record ApprovalRequest(String verificationReference, boolean identityVerified) {
        @Override public String toString() { return "ApprovalRequest[REDACTED]"; }
    }
    public record CaseReference(UUID caseId) { }

    @GetMapping
    public Capability capability(Authentication authentication) {
        return new Capability(assistanceAllowed.test(authentication));
    }

    @GetMapping("/cases")
    public ResponseEntity<java.util.List<AssistanceCase>> pending(Authentication authentication) {
        return ResponseEntity.ok().cacheControl(org.springframework.http.CacheControl.noStore())
                .body(pendingCases.apply(authentication));
    }

    @PostMapping("/cases")
    public ResponseEntity<CaseReference> start(@RequestBody StartRequest body, Authentication authentication,
            HttpServletRequest request) {
        UUID recoveryCase = startCase.start(authentication, body.email(), body.emergency(),
                body.verificationReference(), body.identityVerified(), request);
        return recoveryCase == null ? ResponseEntity.status(HttpStatus.CONFLICT).build()
                : ResponseEntity.status(HttpStatus.CREATED).body(new CaseReference(recoveryCase));
    }

    @GetMapping("/cases/{caseId}")
    public ResponseEntity<AssistanceCase> inspect(@PathVariable UUID caseId, Authentication authentication) {
        AssistanceCase recoveryCase = inspectCase.apply(authentication, caseId);
        return recoveryCase == null ? ResponseEntity.status(HttpStatus.NOT_FOUND).build()
                : ResponseEntity.ok(recoveryCase);
    }

    @PostMapping("/cases/{caseId}/approve")
    public ResponseEntity<Void> approve(@PathVariable UUID caseId, @RequestBody ApprovalRequest body,
            Authentication authentication, HttpServletRequest request) {
        boolean approved = approveCase.approve(authentication, caseId, body.verificationReference(),
                body.identityVerified(), request);
        return approved ? ResponseEntity.noContent().build() : ResponseEntity.status(HttpStatus.CONFLICT).build();
    }
}
