package com.jamesstevens.epms.user.service;

import com.jamesstevens.epms.security.service.EpmsAuthenticatedPrincipal;
import com.jamesstevens.epms.security.service.PasswordPolicy;
import com.jamesstevens.epms.security.service.PasswordScreeningDecisionService;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.core.Authentication;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.web.multipart.MultipartFile;

/** Screen credentials and an optional photograph before the single atomic protected database command. */
@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class EmployeeOnboardingService {
    private static final String GRANTED = "GRANTED";
    private static final String CREATED_PREFIX = "CREATED:";
    private static final int MAX_DETAILS = 24_000;
    private final JdbcOperations jdbc;
    private final PasswordEncoder encoder;
    private final PasswordScreeningDecisionService screening;
    private final EmployeePhotoProcessor photos;

    public EmployeeOnboardingService(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc,
            PasswordEncoder encoder, PasswordScreeningDecisionService screening, EmployeePhotoProcessor photos) {
        this.jdbc = jdbc;
        this.encoder = encoder;
        this.screening = screening;
        this.photos = photos;
    }

    public record Result(String code, UUID userId) { }

    public String options(Authentication authentication) {
        String options = jdbc.queryForObject("SELECT public.epms_employee_onboarding_options(?)",
                String.class, actorId(authentication));
        if (options == null) {
            throw new AccessDeniedException("Employee onboarding unavailable");
        }
        return options;
    }

    public Result onboard(Authentication authentication, String details, String rawPassword, MultipartFile photo) {
        UUID actor = actorId(authentication);
        String authority = preflight(actor, null);
        Result result = new Result(authority, null);
        if (GRANTED.equals(authority)) {
            result = prepare(actor, details, rawPassword, photo);
        }
        return result;
    }

    private Result prepare(UUID actor, String details, String rawPassword, MultipartFile photo) {
        Result result;
        if (details == null || details.isBlank() || details.length() > MAX_DETAILS) {
            result = reject(actor, "INVALID");
        } else {
            result = screenAndCreate(actor, details, rawPassword, photo);
        }
        return result;
    }

    private Result screenAndCreate(UUID actor, String details, String rawPassword, MultipartFile photo) {
        String password;
        try {
            password = PasswordPolicy.normalizeAndValidate(rawPassword);
        } catch (IllegalArgumentException exception) {
            password = "";
        }
        Result result;
        if (password.isEmpty()) {
            result = reject(actor, "PASSWORD_LENGTH");
        } else {
            PasswordScreeningDecisionService.Decision decision = screening.decide(password);
            result = switch (decision) {
                case REJECT_COMPROMISED -> reject(actor, "PASSWORD_COMPROMISED");
                case PROVISIONAL_REQUIRED -> reject(actor, "SCREENING_UNAVAILABLE");
                case VERIFIED -> create(actor, details, encoder.encode(password), photo);
            };
        }
        return result;
    }

    private Result create(UUID actor, String details, String hash, MultipartFile photo) {
        EmployeePhotoProcessor.Processed processed = photos.process(photo, photo == null || photo.isEmpty());
        byte[] content = processed.content();
        Result result;
        if (processed.failure() != null) {
            String code = switch (processed.failure()) {
                case "PHOTO_REJECTED", "SCAN_UNAVAILABLE" -> processed.failure();
                default -> "PHOTO_INVALID";
            };
            result = reject(actor, code);
        } else {
            String response = jdbc.queryForObject("SELECT public.epms_employee_onboard(?,?,?,?)",
                    String.class, actor, details, hash, content.length == 0 ? null : content);
            result = response != null && response.startsWith(CREATED_PREFIX)
                    ? new Result("CREATED", UUID.fromString(response.substring(CREATED_PREFIX.length())))
                    : new Result(response == null ? "PROVISIONING_UNAVAILABLE" : response, null);
        }
        return result;
    }

    private String preflight(UUID actor, String failure) {
        return jdbc.queryForObject("SELECT public.epms_employee_onboarding_preflight(?,?)",
                String.class, actor, failure);
    }

    private Result reject(UUID actor, String failure) {
        return new Result(preflight(actor, failure), null);
    }

    private static UUID actorId(Authentication authentication) {
        if (authentication == null || !authentication.isAuthenticated()
                || !(authentication.getPrincipal() instanceof EpmsAuthenticatedPrincipal principal)) {
            throw new AccessDeniedException("Authenticated EPMS principal required");
        }
        return principal.userId();
    }
}
