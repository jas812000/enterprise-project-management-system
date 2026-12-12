package com.jamesstevens.epms.security.web;

import com.jamesstevens.epms.security.service.AssistedRecoveryService;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpSession;
import java.time.OffsetDateTime;
import java.util.List;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.CacheControl;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.authentication.AnonymousAuthenticationToken;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

/** Restricted recovery is deliberately not a normal Spring Security authenticated session. */
@RestController
@RequestMapping("/api/auth/recovery/assisted")
@ConditionalOnProperty(name = {"epms.security.recovery.enabled", "epms.security.recovery.assisted-enabled"},
        havingValue = "true")
public class AssistedRecoveryController {
    public static final String RECOVERY_SESSION_ATTRIBUTE = "EPMS_RESTRICTED_RECOVERY_TOKEN";
    private static final int RECOVERY_SESSION_SECONDS = 300;
    private final AssistedRecoveryService service;

    public AssistedRecoveryController(AssistedRecoveryService service) {
        this.service = service;
    }

    public record Capability(boolean canAssist) { }
    public record ApprovalRequest(String stage, String officerPassword, boolean identityVerified) {
        @Override public String toString() { return "ApprovalRequest[REDACTED]"; }
    }
    public record TemporaryLogin(String email, String password) {
        @Override public String toString() { return "TemporaryLogin[REDACTED]"; }
    }
    public record PermanentPassword(String newPassword) {
        @Override public String toString() { return "PermanentPassword[REDACTED]"; }
    }
    public record Deadline(OffsetDateTime expiresAt) { }

    @GetMapping("/capability")
    public ResponseEntity<Capability> capability(Authentication authentication) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .body(new Capability(service.available(authentication)));
    }

    @GetMapping("/queue")
    public ResponseEntity<List<AssistedRecoveryService.Pending>> queue(Authentication authentication) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(service.queue(authentication));
    }

    @PostMapping("/queue/{requestId}/approve")
    public ResponseEntity<AssistedRecoveryService.Approval> approve(@PathVariable UUID requestId,
            @RequestBody ApprovalRequest body, Authentication authentication, HttpServletRequest request) {
        AssistedRecoveryService.Approval approval = service.approve(authentication, requestId, body.stage(),
                body.officerPassword(), body.identityVerified(), request);
        return approval == null
                ? ResponseEntity.status(HttpStatus.CONFLICT).cacheControl(CacheControl.noStore()).build()
                : ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(approval);
    }

    @PostMapping("/sign-in")
    public ResponseEntity<Deadline> signIn(@RequestBody TemporaryLogin body, Authentication authentication,
            HttpServletRequest request) {
        ResponseEntity<Deadline> response;
        if (normalAuthentication(authentication)) {
            response = ResponseEntity.status(HttpStatus.FORBIDDEN).build();
        } else {
            // A prior restricted session must be discarded before another credential is tried.
            invalidate(request);
            AssistedRecoveryService.RestrictedSession restricted =
                    service.authenticate(body.email(), body.password(), request);
            if (restricted == null) {
                response = ResponseEntity.status(HttpStatus.UNAUTHORIZED).cacheControl(CacheControl.noStore()).build();
            } else {
                response = ResponseEntity.ok().cacheControl(CacheControl.noStore())
                        .body(openRestrictedSession(request, restricted));
            }
        }
        return response;
    }

    @GetMapping("/session")
    public ResponseEntity<Deadline> status(Authentication authentication, HttpServletRequest request) {
        boolean normal = normalAuthentication(authentication);
        OffsetDateTime expiry = normal ? null : service.deadline(token(request));
        if (!normal && expiry == null && token(request) != null) {
            invalidate(request);
        }
        return expiry == null
                ? ResponseEntity.status(HttpStatus.UNAUTHORIZED).cacheControl(CacheControl.noStore()).build()
                : ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(new Deadline(expiry));
    }

    @PostMapping("/change-password")
    public ResponseEntity<Void> changePassword(@RequestBody PermanentPassword body, Authentication authentication,
            HttpServletRequest request) {
        ResponseEntity<Void> response;
        if (normalAuthentication(authentication) || token(request) == null) {
            response = ResponseEntity.status(HttpStatus.UNAUTHORIZED).build();
        } else if (service.deadline(token(request)) == null) {
            invalidate(request);
            response = ResponseEntity.status(HttpStatus.UNAUTHORIZED).build();
        } else if (service.complete(token(request), body.newPassword(), request)) {
            invalidate(request);
            response = ResponseEntity.noContent().cacheControl(CacheControl.noStore()).build();
        } else {
            response = ResponseEntity.badRequest().cacheControl(CacheControl.noStore()).build();
        }
        return response;
    }

    /* default */ static Deadline openRestrictedSession(HttpServletRequest request,
            AssistedRecoveryService.RestrictedSession restricted) {
        HttpSession session = request.getSession(true);
        session.setAttribute(RECOVERY_SESSION_ATTRIBUTE, restricted.token());
        session.setMaxInactiveInterval(RECOVERY_SESSION_SECONDS);
        return new Deadline(restricted.expiresAt());
    }

    /* default */ static boolean normalAuthentication(Authentication authentication) {
        return authentication != null && authentication.isAuthenticated()
                && !(authentication instanceof AnonymousAuthenticationToken);
    }

    private static String token(HttpServletRequest request) {
        HttpSession session = request.getSession(false);
        return session != null && session.getAttribute(RECOVERY_SESSION_ATTRIBUTE) instanceof String token
                ? token : null;
    }

    /* default */ static void invalidate(HttpServletRequest request) {
        HttpSession session = request.getSession(false);
        if (session != null) {
            session.invalidate();
        }
        SecurityContextHolder.clearContext();
    }
}
