package com.jamesstevens.epms.security.service;

import java.io.Serial;
import java.time.OffsetDateTime;
import java.util.List;
import java.util.Objects;
import java.util.UUID;
import org.springframework.security.core.userdetails.User;

/** Carries the exact credential version read together with the authenticated password hash. */
public final class EpmsAuthenticatedPrincipal extends User {
    @Serial
    private static final long serialVersionUID = 1L;
    private final UUID authenticatedUserId;
    private final OffsetDateTime authenticatedCredentialVersion;

    public EpmsAuthenticatedPrincipal(String email, String passwordHash, boolean enabled,
            UUID userId, OffsetDateTime credentialVersion) {
        super(email, passwordHash, enabled, true, true, true, List.of());
        this.authenticatedUserId = Objects.requireNonNull(userId);
        this.authenticatedCredentialVersion = credentialVersion;
    }

    public UUID userId() {
        return authenticatedUserId;
    }

    public OffsetDateTime credentialVersion() {
        return authenticatedCredentialVersion;
    }
    /** Preserve Spring Security User's username-based identity contract. */
    @Override
    public boolean equals(Object other) {
        return this == other || super.equals(other);
    }

    @Override
    public int hashCode() {
        return getUsername().hashCode();
    }
}
