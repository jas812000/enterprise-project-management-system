package com.jamesstevens.epms.security.config;

import org.junit.jupiter.api.Test;
import org.springframework.boot.test.context.runner.ApplicationContextRunner;
import static org.junit.jupiter.api.Assertions.*;

class AuthenticationRuntimeConfigurationTest {
    private static final String RATE = "epms.security.rate-limit.hmac-key=";
    private static final String AUDIT = "epms.security.audit.hmac-key=";
    private static final String RATE_FIXTURE = "r".repeat(32);
    private static final String AUDIT_FIXTURE = "a".repeat(32);
    private final ApplicationContextRunner runner = new ApplicationContextRunner()
            .withUserConfiguration(AuthenticationRuntimeConfiguration.class);

    @Test void validIndependentKeysStartContext() {
        runner.withPropertyValues(RATE + RATE_FIXTURE, AUDIT + AUDIT_FIXTURE)
                .run(context -> assertNull(context.getStartupFailure()));
    }

    @Test void missingRateKeyFailsStartup() {
        rejected("", AUDIT_FIXTURE, "EPMS_RATE_LIMIT_HMAC_KEY");
    }

    @Test void shortRateKeyFailsStartup() {
        rejected("r".repeat(31), AUDIT_FIXTURE, "EPMS_RATE_LIMIT_HMAC_KEY");
    }

    @Test void missingAuditKeyFailsStartup() {
        rejected(RATE_FIXTURE, "", "EPMS_AUTH_AUDIT_HMAC_KEY");
    }

    @Test void shortAuditKeyFailsStartup() {
        rejected(RATE_FIXTURE, "a".repeat(31), "EPMS_AUTH_AUDIT_HMAC_KEY");
    }

    @Test void blankKeysFailStartup() {
        rejected(" ".repeat(32), AUDIT_FIXTURE, "EPMS_RATE_LIMIT_HMAC_KEY");
        rejected(RATE_FIXTURE, " ".repeat(32), "EPMS_AUTH_AUDIT_HMAC_KEY");
    }

    @Test void sharedKeyFailsStartup() {
        rejected(RATE_FIXTURE, RATE_FIXTURE, "must be distinct");
    }

    private void rejected(String rate, String audit, String expected) {
        runner.withPropertyValues(RATE + rate, AUDIT + audit).run(context -> {
            Throwable failure = context.getStartupFailure();
            assertNotNull(failure);
            while (failure.getCause() != null) {
                failure = failure.getCause();
            }
            assertInstanceOf(IllegalStateException.class, failure);
            assertTrue(failure.getMessage().contains(expected));
            assertFalse(failure.getMessage().contains(RATE_FIXTURE));
            assertFalse(failure.getMessage().contains(AUDIT_FIXTURE));
        });
    }
}
