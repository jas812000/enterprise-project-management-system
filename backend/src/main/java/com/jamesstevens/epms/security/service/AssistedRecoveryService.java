package com.jamesstevens.epms.security.service;

import com.jamesstevens.epms.user.repository.UserRepository;
import com.jamesstevens.epms.user.service.UserCredentialService;
import jakarta.servlet.http.HttpServletRequest;
import java.time.OffsetDateTime;
import java.util.List;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.authentication.AnonymousAuthenticationToken;
import org.springframework.security.core.Authentication;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

/** Face-to-face recovery: protected approvals, temporary authentication and isolated change capability. */
@Service
@ConditionalOnProperty(name = {"epms.security.recovery.enabled", "epms.security.recovery.assisted-enabled"},
        havingValue = "true")
public class AssistedRecoveryService {
    private static final String APPROVAL_POLICY = "PASSWORD_RECOVERY_ASSISTANCE";
    private static final String FIRST_STAGE = "FIRST";
    private static final String SECOND_STAGE = "SECOND";
    private static final int MAX_EMAIL_LENGTH = 320;
    private static final int MAX_OFFICER_PASSWORD_LENGTH = 256;
    private final JdbcOperations jdbc;
    private final UserRepository users;
    private final UserCredentialService credentials;
    private final AuthenticationRateLimitService rateLimit;
    private final AuthenticationSecurityAuditService audit;
    private final TemporaryRecoveryPassword passwords = new TemporaryRecoveryPassword();
    private final AuthenticationTokenMaterial tokens = new AuthenticationTokenMaterial();
    private final String dummyHash = passwords.generate().hash();

    public AssistedRecoveryService(JdbcOperations jdbc, UserRepository users, UserCredentialService credentials,
            AuthenticationRateLimitService rateLimit, AuthenticationSecurityAuditService audit) {
        this.jdbc = jdbc;
        this.users = users;
        this.credentials = credentials;
        this.rateLimit = rateLimit;
        this.audit = audit;
    }

    public record Pending(UUID requestId, String targetEmail, String stage, OffsetDateTime approvalDeadline,
            String targetName, String targetRoles, String department, String firstOfficerName,
            String firstOfficerRoles) { }
    public record Approval(String stage, String temporaryPassword, OffsetDateTime expiresAt) {
        @Override public String toString() { return "Approval[REDACTED]"; }
    }
    public record RestrictedSession(String token, OffsetDateTime expiresAt) {
        @Override public String toString() { return "RestrictedSession[REDACTED]"; }
    }
    private record Attempt(UUID requestId, String hash) {
        @Override public String toString() { return "Attempt[REDACTED]"; }
    }

    public boolean available(Authentication authentication) {
        return Boolean.TRUE.equals(jdbc.queryForObject("SELECT public.epms_assisted_officer_available(?)",
                Boolean.class, actor(authentication)));
    }

    public List<Pending> queue(Authentication authentication) {
        if (!available(authentication)) {
            throw new AccessDeniedException("Recovery authority required");
        }
        return jdbc.query("SELECT * FROM public.epms_assisted_recovery_queue_details(?)",
                (rs, row) -> new Pending(rs.getObject("request_id", UUID.class), rs.getString("target_email"),
                        rs.getString("stage"), rs.getObject("approval_deadline", OffsetDateTime.class),
                        rs.getString("target_name"), rs.getString("target_roles"), rs.getString("department"),
                        rs.getString("first_officer_name"), rs.getString("first_officer_roles")),
                actor(authentication));
    }

    @Transactional
    public Approval approve(Authentication authentication, UUID requestId, String stage, String officerPassword,
            boolean verified, HttpServletRequest request) {
        UUID officer = actor(authentication);
        Approval result = null;
        if (allowed(request, APPROVAL_POLICY) && available(authentication)) {
            if (verified && officerPassword != null && officerPassword.length() <= MAX_OFFICER_PASSWORD_LENGTH
                    && credentials.verifyPassword(officer, officerPassword)) {
                result = recordApproval(officer, requestId, stage);
            } else {
                audit.recoveryRejected(rateLimit.sourceDigest(request), "OFFICER_VERIFICATION_REJECTED");
            }
        }
        return result;
    }

    private Approval recordApproval(UUID officer, UUID requestId, String stage) {
        Approval result = null;
        String reference = requestId + "-" + stage;
        if (FIRST_STAGE.equals(stage)) {
            boolean accepted = Boolean.TRUE.equals(jdbc.queryForObject(
                    "SELECT public.epms_assisted_first(?,?,?,?)", Boolean.class, officer, requestId,
                    reference, true));
            if (accepted) {
                result = new Approval(FIRST_STAGE, null, null);
            }
        } else if (SECOND_STAGE.equals(stage)) {
            TemporaryRecoveryPassword.Material temporary = passwords.generate();
            OffsetDateTime expiry = jdbc.queryForObject("SELECT public.epms_assisted_issue(?,?,?,?,?)",
                    OffsetDateTime.class, officer, requestId, reference, true, temporary.hash());
            if (expiry != null) {
                result = new Approval(SECOND_STAGE, temporary.value(), expiry);
            }
        }
        return result;
    }

    /** Select the credential family on the server, without revealing account state to callers. */
    public boolean requiresTemporaryAuthentication(String email) {
        String normalized = AuthenticationSecurityAuditService.normalize(email);
        return !normalized.isEmpty() && normalized.length() <= MAX_EMAIL_LENGTH
                && Boolean.TRUE.equals(jdbc.queryForObject(
                        "SELECT public.epms_assisted_requires_temporary(?)", Boolean.class, normalized));
    }

    /** The lookup, Argon2 verification and claim share one transaction and account lock. */
    @Transactional
    public RestrictedSession authenticate(String email, String password, HttpServletRequest request) {
        return allowed(request, "LOGIN") ? authenticateAfterRateLimit(email, password, request) : null;
    }

    /** Called only after the existing login rate-limit filter has admitted the request. */
    @Transactional
    public RestrictedSession authenticateAfterRateLimit(String email, String password, HttpServletRequest request) {
        RestrictedSession result = null;
        String normalized = AuthenticationSecurityAuditService.normalize(email);
        List<Attempt> attempts = normalized.isEmpty() || normalized.length() > MAX_EMAIL_LENGTH ? List.of()
                : jdbc.query("SELECT * FROM public.epms_assisted_attempt(?)",
                        (rs, row) -> new Attempt(rs.getObject("request_id", UUID.class),
                                rs.getString("temporary_hash")), normalized);
        Attempt attempt = attempts.isEmpty() ? null : attempts.getFirst();
        boolean matched = passwords.matches(password, attempt == null ? dummyHash : attempt.hash());
        if (attempt != null) {
            AuthenticationTokenMaterial.Token token = tokens.generate();
            OffsetDateTime expiry = jdbc.queryForObject("SELECT public.epms_assisted_claim(?,?,?)",
                    OffsetDateTime.class, attempt.requestId(), matched, token.hash());
            if (expiry != null) {
                result = new RestrictedSession(token.value(), expiry);
            }
        } else {
            audit.recoveryRejected(rateLimit.sourceDigest(request), "TEMPORARY_AUTHENTICATION_REJECTED");
        }
        return result;
    }

    public OffsetDateTime deadline(String token) {
        return token == null ? null : jdbc.query("SELECT expires_at FROM public.epms_assisted_session(?,false)",
                (rs, row) -> rs.getObject("expires_at", OffsetDateTime.class),
                AuthenticationTokenMaterial.hashEncoded(token)).stream().findFirst().orElse(null);
    }

    public boolean complete(String token, String password, HttpServletRequest request) {
        return token != null && allowed(request, "CHANGE_PASSWORD")
                && credentials.completeAssistedPassword(AuthenticationTokenMaterial.hashEncoded(token), password);
    }

    private boolean allowed(HttpServletRequest request, String policy) {
        boolean permitted = rateLimit.consume(request, policy).allowed();
        if (!permitted) {
            audit.recordRateLimited(policy, rateLimit.sourceDigest(request), request);
        }
        return permitted;
    }

    private UUID actor(Authentication authentication) {
        if (authentication == null || !authentication.isAuthenticated()
                || authentication instanceof AnonymousAuthenticationToken) {
            throw new AccessDeniedException("Authenticated recovery officer required");
        }
        return users.findByEmailIgnoreCase(authentication.getName())
                .filter(user -> user.isActive() && !user.isArchived())
                .orElseThrow(() -> new AccessDeniedException("Inactive actor")).getUserId();
    }
}
