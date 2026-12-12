package com.jamesstevens.epms.security.service;

import com.jamesstevens.epms.user.entity.User;
import com.jamesstevens.epms.user.repository.UserRepository;
import jakarta.servlet.http.HttpServletRequest;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.mail.MailException;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.authentication.AnonymousAuthenticationToken;
import org.springframework.security.core.Authentication;
import org.springframework.stereotype.Service;

/** Session-bound dual-control recovery. Neither administrator receives the reset secret. */
@Service
@ConditionalOnProperty(name = "epms.security.recovery.enabled", havingValue = "true")
public class RecoveryAssistanceService {
    private static final String ASSISTANCE_POLICY = "PASSWORD_RECOVERY_ASSISTANCE";
    private final RecoveryRepository repository;
    private final UserRepository users;
    private final AuthenticationSecurityAuditService audit;
    private final AuthenticationRateLimitService rateLimit;
    private final RecoveryMailer mailer;
    private final AuthenticationTokenMaterial tokens = new AuthenticationTokenMaterial();

    public RecoveryAssistanceService(RecoveryRepository repository, UserRepository users,
            AuthenticationSecurityAuditService audit, AuthenticationRateLimitService rateLimit, RecoveryMailer mailer) {
        this.repository = repository;
        this.users = users;
        this.audit = audit;
        this.rateLimit = rateLimit;
        this.mailer = mailer;
    }

    public boolean available(Authentication authentication) {
        return repository.canAssist(actorId(authentication));
    }

    public UUID start(Authentication authentication, String email, boolean emergency, String reference,
            boolean verified, HttpServletRequest request) {
        UUID actor = actorId(authentication);
        UUID recoveryCase = null;
        if (allowed(request)) {
            String normalized = AuthenticationSecurityAuditService.normalize(email);
            recoveryCase = repository.startAssistance(actor, normalized, audit.recoveryAccountDigest(normalized),
                    emergency ? "EMERGENCY" : "ADMIN_ASSISTED", reference, verified);
        }
        return recoveryCase;
    }

    public RecoveryRepository.AssistanceCase inspect(Authentication authentication, UUID recoveryCase) {
        return repository.inspectAssistance(actorId(authentication), recoveryCase);
    }

    public java.util.List<RecoveryRepository.AssistanceCase> pending(Authentication authentication) {
        UUID actor = actorId(authentication);
        if (!repository.canAssist(actor)) {
            throw new AccessDeniedException("Recovery authority required");
        }
        return repository.pendingAssistance(actor);
    }

    public boolean approve(Authentication authentication, UUID recoveryCase, String reference, boolean verified,
            HttpServletRequest request) {
        UUID actor = actorId(authentication);
        boolean delivered = false;
        if (allowed(request)) {
            AuthenticationTokenMaterial.Token token = tokens.generate();
            String email = repository.approveAssistance(actor, recoveryCase, reference, verified, token.hash());
            if (email != null) {
                try {
                    mailer.resetLink(email, token.value());
                    delivered = true;
                } catch (MailException | IllegalArgumentException exception) {
                    repository.deliveryFailed(token.hash());
                }
            }
        }
        return delivered;
    }

    private boolean allowed(HttpServletRequest request) {
        boolean permitted = rateLimit.consume(request, ASSISTANCE_POLICY).allowed();
        if (!permitted) {
            audit.recordRateLimited(ASSISTANCE_POLICY, rateLimit.sourceDigest(request), request);
        }
        return permitted;
    }

    private UUID actorId(Authentication authentication) {
        if (authentication == null || !authentication.isAuthenticated()
                || authentication instanceof AnonymousAuthenticationToken) {
            throw new AccessDeniedException("Authenticated recovery administrator required");
        }
        User user = users.findByEmailIgnoreCase(authentication.getName())
                .orElseThrow(() -> new AccessDeniedException("Authenticated user unavailable"));
        if (!user.isActive() || user.isArchived()) {
            throw new AccessDeniedException("Inactive actor");
        }
        return user.getUserId();
    }
}
