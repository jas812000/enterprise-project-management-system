package com.jamesstevens.epms.user.service;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.mockito.Mockito.when;

import com.jamesstevens.epms.security.service.EpmsAuthenticatedPrincipal;
import com.jamesstevens.epms.security.service.PasswordScreeningDecisionService;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken;
import org.springframework.security.core.Authentication;
import org.springframework.security.crypto.password.PasswordEncoder;

class EmployeeOnboardingServiceTest {
    private static final String PRECHECK = "SELECT public.epms_employee_onboarding_preflight(?,?)";
    private static final String PASSWORD = "Fixture-only-valid-length";
    private final JdbcOperations jdbc = mock(JdbcOperations.class);
    private final PasswordEncoder encoder = mock(PasswordEncoder.class);
    private final PasswordScreeningDecisionService screening = mock(PasswordScreeningDecisionService.class);
    private final EmployeePhotoProcessor photos = mock(EmployeePhotoProcessor.class);
    private final EmployeeOnboardingService service = new EmployeeOnboardingService(jdbc, encoder, screening, photos);
    private final UUID actor = UUID.randomUUID();

    @Test
    void deniedActorCannotTriggerPasswordOrPhotographProcessing() {
        when(jdbc.queryForObject(PRECHECK, String.class, actor, null)).thenReturn("DENIED");
        assertEquals("DENIED", service.onboard(authentication(), "{}", PASSWORD, null).code());
        verifyNoInteractions(encoder, screening, photos);
    }

    @Test
    void invalidLengthCompromisedAndUnavailablePasswordsAreRejectedWithDistinctCodes() {
        when(jdbc.queryForObject(PRECHECK, String.class, actor, null)).thenReturn("GRANTED");
        when(jdbc.queryForObject(PRECHECK, String.class, actor, "PASSWORD_LENGTH")).thenReturn("PASSWORD_LENGTH");
        when(jdbc.queryForObject(PRECHECK, String.class, actor, "PASSWORD_COMPROMISED"))
                .thenReturn("PASSWORD_COMPROMISED");
        when(jdbc.queryForObject(PRECHECK, String.class, actor, "SCREENING_UNAVAILABLE"))
                .thenReturn("SCREENING_UNAVAILABLE");
        assertEquals("PASSWORD_LENGTH", service.onboard(authentication(), "{}", "short", null).code());
        when(screening.decide(PASSWORD)).thenReturn(PasswordScreeningDecisionService.Decision.REJECT_COMPROMISED);
        assertEquals("PASSWORD_COMPROMISED", service.onboard(authentication(), "{}", PASSWORD, null).code());
        when(screening.decide(PASSWORD)).thenReturn(PasswordScreeningDecisionService.Decision.PROVISIONAL_REQUIRED);
        assertEquals("SCREENING_UNAVAILABLE", service.onboard(authentication(), "{}", PASSWORD, null).code());
        verifyNoInteractions(encoder, photos);
    }

    private Authentication authentication() {
        EpmsAuthenticatedPrincipal principal = new EpmsAuthenticatedPrincipal("fixture@example.invalid",
                "fixture-hash", true, actor, null);
        return UsernamePasswordAuthenticationToken.authenticated(principal, null, principal.getAuthorities());
    }
}
