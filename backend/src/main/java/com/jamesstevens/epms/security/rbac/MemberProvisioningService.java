package com.jamesstevens.epms.security.rbac;

import com.jamesstevens.epms.security.service.EpmsAuthenticatedPrincipal;
import com.jamesstevens.epms.security.service.PasswordPolicy;
import com.jamesstevens.epms.security.service.PasswordScreeningDecisionService;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.core.Authentication;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;

/** Creates only HUMAN MEMBER accounts through the protected atomic command. */
@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class MemberProvisioningService {
    private static final int MAX_NAME = 100;
    private static final int MAX_EMAIL = 320;
    private static final int MAX_REASON = 500;
    private static final Set<String> FIELDS = Set.of("firstName", "lastName", "email", "password", "reason");
    private final JdbcOperations jdbc;
    private final PasswordEncoder encoder;
    private final PasswordScreeningDecisionService screening;

    public MemberProvisioningService(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc,
            PasswordEncoder encoder, PasswordScreeningDecisionService screening) {
        this.jdbc = jdbc;
        this.encoder = encoder;
        this.screening = screening;
    }

    public UUID provision(Authentication authentication, Map<String, Object> request) {
        if (authentication == null || !authentication.isAuthenticated()
                || !(authentication.getPrincipal() instanceof EpmsAuthenticatedPrincipal principal)) {
            throw new AccessDeniedException("Authenticated EPMS principal required");
        }
        UUID actor = principal.userId();
        jdbc.queryForObject("SELECT public.epms_user_provisioning_authority(?)", UUID.class, actor);
        if (request == null || !request.keySet().equals(FIELDS)) {
            throw new IllegalArgumentException("Invalid provisioning request");
        }
        String first = field(request, "firstName", MAX_NAME);
        String last = field(request, "lastName", MAX_NAME);
        String email = field(request, "email", MAX_EMAIL).toLowerCase(Locale.ROOT);
        String reason = field(request, "reason", MAX_REASON);
        if (!email.matches("[^\\s@]+@[^\\s@]+")) {
            throw new IllegalArgumentException("Invalid email");
        }
        if (!(request.get("password") instanceof String raw)) {
            throw new IllegalArgumentException("Password required");
        }
        String password = PasswordPolicy.normalizeAndValidate(raw);
        PasswordScreeningDecisionService.Decision decision = screening.decide(password);
        if (decision == PasswordScreeningDecisionService.Decision.REJECT_COMPROMISED) {
            throw new IllegalArgumentException("Password rejected");
        }
        if (decision != PasswordScreeningDecisionService.Decision.VERIFIED) {
            throw new DataAccessResourceFailureException("Password screening unavailable");
        }
        UUID result = jdbc.queryForObject("SELECT public.epms_user_provision_member(?,?,?,?,?,?)", UUID.class,
                actor, first, last, email, encoder.encode(password), reason);
        if (result == null) {
            throw new DataAccessResourceFailureException("Missing provisioning result");
        }
        return result;
    }

    private static String field(Map<String, Object> request, String key, int maximum) {
        if (!(request.get(key) instanceof String value) || value.isBlank() || value.strip().length() > maximum) {
            throw new IllegalArgumentException("Invalid provisioning field");
        }
        return value.strip();
    }
}
