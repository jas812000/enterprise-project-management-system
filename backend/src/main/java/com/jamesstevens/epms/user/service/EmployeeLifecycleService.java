package com.jamesstevens.epms.user.service;

import com.jamesstevens.epms.security.service.AuthenticationTokenMaterial;
import com.jamesstevens.epms.security.service.EpmsAuthenticatedPrincipal;
import com.jamesstevens.epms.security.service.RecoveryMailer;
import java.util.Locale;
import java.util.UUID;
import org.springframework.beans.factory.ObjectProvider;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.mail.MailException;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.core.Authentication;
import org.springframework.stereotype.Service;

/** Coordinates protected personnel transitions and independently verified login email changes. */
@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class EmployeeLifecycleService {
    private static final String ISSUED_PREFIX = "ISSUED:";
    private final JdbcOperations jdbc;
    private final ObjectProvider<RecoveryMailer> mailer;
    private final AuthenticationTokenMaterial tokens = new AuthenticationTokenMaterial();

    public EmployeeLifecycleService(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc,
            ObjectProvider<RecoveryMailer> mailer) {
        this.jdbc = jdbc;
        this.mailer = mailer;
    }

    public String change(Authentication authentication, UUID employeeId, Long version, String operation,
            Boolean emergency, String reason) {
        return jdbc.queryForObject("SELECT public.epms_employee_employment_change(?,?,?,?,?,?)", String.class,
                actor(authentication), employeeId, version, operation, emergency, reason);
    }

    public String restoreAccount(Authentication authentication, UUID employeeId, Long version, String operation,
            Boolean emergency, String reason) {
        return jdbc.queryForObject("SELECT public.epms_employee_account_restore(?,?,?,?,?,?)", String.class,
                actor(authentication), employeeId, version, operation, emergency, reason);
    }

    public String submitEmploymentRequest(Authentication authentication, UUID employeeId, Long version,
            String operation, Boolean emergency, String reason) {
        return jdbc.queryForObject("SELECT public.epms_employment_request_submit(?,?,?,?,?,?)", String.class,
                actor(authentication), employeeId, version, operation, emergency, reason);
    }

    public String employmentRequests(Authentication authentication) {
        return jdbc.queryForObject("SELECT public.epms_employment_request_list(?)", String.class,
                actor(authentication));
    }

    public String decideEmploymentRequest(Authentication authentication, UUID requestId, String decision,
            String reason) {
        return jdbc.queryForObject("SELECT public.epms_employment_request_decide(?,?,?,?)", String.class,
                actor(authentication), requestId, decision, reason);
    }

    public String changeHrPosition(Authentication authentication, UUID employeeId, Long version, String position,
            String reason) {
        return jdbc.queryForObject("SELECT public.epms_employee_hr_position_change(?,?,?,?,?)", String.class,
                actor(authentication), employeeId, version, position, reason);
    }

    public String requestEmail(Authentication authentication, UUID employeeId, Long version, String email,
            String reason) {
        UUID userId = actor(authentication);
        RecoveryMailer transport = mailer.getIfAvailable();
        AuthenticationTokenMaterial.Token token = tokens.generate();
        String result = jdbc.queryForObject("SELECT public.epms_employee_email_request(?,?,?,?,?,?)", String.class,
                userId, employeeId, version, email, reason, token.hash());
        if (result != null && result.startsWith(ISSUED_PREFIX)) {
            UUID requestId = UUID.fromString(result.substring(ISSUED_PREFIX.length()));
            result = transport == null ? deliveryFailed(userId, requestId) : deliver(transport, userId, requestId,
                    email, token);
        }
        return result;
    }

    private String deliver(RecoveryMailer transport, UUID userId, UUID requestId, String email,
            AuthenticationTokenMaterial.Token token) {
        String result = "ISSUED";
        try {
            transport.workEmailVerification(email.trim().toLowerCase(Locale.ROOT), token.value());
        } catch (MailException | IllegalArgumentException exception) {
            result = deliveryFailed(userId, requestId);
        }
        return result;
    }

    private String deliveryFailed(UUID userId, UUID requestId) {
        jdbc.queryForObject("SELECT public.epms_employee_email_delivery_failed(?,?)", Object.class, userId, requestId);
        return "MAIL_UNAVAILABLE";
    }

    public String pendingEmail(Authentication authentication) {
        return jdbc.queryForObject("SELECT public.epms_employee_email_pending(?)", String.class,
                actor(authentication));
    }

    public String confirmEmail(Authentication authentication, UUID requestId, String code) {
        byte[] digest;
        try {
            digest = AuthenticationTokenMaterial.hashEncoded(code);
        } catch (IllegalArgumentException exception) {
            digest = new byte[0];
        }
        return jdbc.queryForObject("SELECT public.epms_employee_email_confirm(?,?,?)", String.class,
                actor(authentication), requestId, digest);
    }

    private static UUID actor(Authentication authentication) {
        if (authentication == null || !authentication.isAuthenticated()
                || !(authentication.getPrincipal() instanceof EpmsAuthenticatedPrincipal principal)) {
            throw new AccessDeniedException("Authenticated EPMS principal required");
        }
        return principal.userId();
    }
}
