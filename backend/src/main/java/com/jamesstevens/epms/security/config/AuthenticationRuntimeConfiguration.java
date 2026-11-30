package com.jamesstevens.epms.security.config;

import java.nio.charset.StandardCharsets;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Lazy;
import org.springframework.stereotype.Component;

/** Fail closed during application initialization without disclosing key material. */
@Component
@Lazy(false)
public final class AuthenticationRuntimeConfiguration {
    private static final int MINIMUM_KEY_LENGTH = 32;

    public AuthenticationRuntimeConfiguration(
            @Value("${epms.security.rate-limit.hmac-key:${EPMS_RATE_LIMIT_HMAC_KEY:}}") String rateKey,
            @Value("${epms.security.audit.hmac-key:${EPMS_AUTH_AUDIT_HMAC_KEY:}}") String auditKey) {
        if (rateKey == null || rateKey.isBlank()
                || rateKey.getBytes(StandardCharsets.UTF_8).length < MINIMUM_KEY_LENGTH) {
            throw new IllegalStateException("EPMS_RATE_LIMIT_HMAC_KEY requires at least 32 UTF-8 bytes");
        }
        if (auditKey == null || auditKey.isBlank() || auditKey.length() < MINIMUM_KEY_LENGTH) {
            throw new IllegalStateException("EPMS_AUTH_AUDIT_HMAC_KEY requires at least 32 characters");
        }
        if (rateKey.equals(auditKey)) {
            throw new IllegalStateException("Authentication HMAC keys must be distinct");
        }
    }
}
