package com.jamesstevens.epms.security.service;

import com.jamesstevens.epms.user.service.UserCredentialService;
import jakarta.servlet.http.HttpServletRequest;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.mail.MailException;
import org.springframework.stereotype.Service;

/** Ordinary-account recovery core. Public routes remain intentionally absent until privileged recovery is complete. */
@Service
@ConditionalOnProperty(name = "epms.security.recovery.enabled", havingValue = "true")
public class PasswordRecoveryService {
    private static final int MAX_EMAIL_LENGTH = 320;
    private final RecoveryRepository repository;
    private final UserCredentialService credentials;
    private final AuthenticationSecurityAuditService audit;
    private final AuthenticationRateLimitService rateLimit;
    private final RecoveryMailer mailer;
    private final AuthenticationTokenMaterial tokens = new AuthenticationTokenMaterial();

    public PasswordRecoveryService(RecoveryRepository repository, UserCredentialService credentials,
            AuthenticationSecurityAuditService audit, AuthenticationRateLimitService rateLimit, RecoveryMailer mailer) {
        this.repository = repository;
        this.credentials = credentials;
        this.audit = audit;
        this.rateLimit = rateLimit;
        this.mailer = mailer;
    }

    /** Does not return account existence, eligibility, or recipient details to a caller. */
    public void request(String rawEmail, HttpServletRequest request) {
        if (allowed(request, "PASSWORD_RECOVERY")) {
            String email = AuthenticationSecurityAuditService.normalize(rawEmail);
            if (email.isEmpty() || email.length() > MAX_EMAIL_LENGTH) {
                rejected(request, "INVALID_REQUEST");
            } else {
                AuthenticationTokenMaterial.Token token = tokens.generate();
                RecoveryRepository.RequestResult result = repository.request(email, audit.recoveryAccountDigest(email),
                        token.hash(), rateLimit.sourceDigest(request));
                if (result.deliveryEmail() != null) {
                    try {
                        mailer.resetLink(result.deliveryEmail(), token.value());
                    } catch (MailException | IllegalArgumentException exception) {
                        repository.deliveryFailed(token.hash());
                    }
                }
                // Security notices are queued transactionally by V146, independently of SMTP availability.
            }
        }
    }

    /** Creates an unverified request only; does not change credentials or issue a reset link. */
    public void requestAssisted(String rawEmail, HttpServletRequest request) {
        if (allowed(request, "PASSWORD_RECOVERY")) {
            String email = AuthenticationSecurityAuditService.normalize(rawEmail);
            if (email.isEmpty() || email.length() > MAX_EMAIL_LENGTH) {
                rejected(request, "INVALID_REQUEST");
            } else {
                repository.requestAssisted(email, audit.recoveryAccountDigest(email), rateLimit.sourceDigest(request));
            }
        }
    }

    /** Completes only an ordinary account; the protected operation rechecks privilege at consumption time. */
    public boolean complete(String rawToken, String newPassword, HttpServletRequest request) {
        boolean completed = false;
        if (allowed(request, "PASSWORD_RECOVERY_COMPLETE")) {
            try {
                byte[] digest = AuthenticationTokenMaterial.hashEncoded(rawToken);
                UserCredentialService.RecoveryCompletion completion = credentials.recoverPassword(digest, newPassword);
                if (completion != null) {
                    completed = true;
                }
            } catch (IllegalArgumentException exception) {
                rejected(request, "INVALID_TOKEN_OR_PASSWORD");
            }
        }
        return completed;
    }

    private boolean allowed(HttpServletRequest request, String policy) {
        boolean permitted = rateLimit.consume(request, policy).allowed();
        if (!permitted) {
            audit.recordRateLimited(policy, rateLimit.sourceDigest(request), request);
        }
        return permitted;
    }

    private void rejected(HttpServletRequest request, String reason) {
        audit.recoveryRejected(rateLimit.sourceDigest(request), reason);
    }

}
