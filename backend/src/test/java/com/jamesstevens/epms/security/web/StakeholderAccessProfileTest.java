package com.jamesstevens.epms.security.web;

import org.junit.jupiter.api.Test;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class StakeholderAccessProfileTest {
    @Test
    void permitsOnlySelfServiceAndReadOnlyExternalProgress() {
        assertTrue(AuthenticatedSessionValidationFilter.stakeholderAccessAllowed("/api/stakeholders/projects", "GET"));
        assertTrue(AuthenticatedSessionValidationFilter.stakeholderAccessAllowed("/api/auth/change-password", "POST"));
        assertTrue(AuthenticatedSessionValidationFilter.stakeholderAccessAllowed(
                "/api/settings/session/activity", "POST"));
        for (String path : new String[]{"/api/employees", "/api/projects", "/api/project-portfolio/dashboard",
                "/api/stakeholders", "/api/stakeholders/project/test/assignments", "/api/auth/admin/users",
                "/api/auth/recovery/assisted/capability", "/api/teams", "/api/stakeholders/projects/"}) {
            assertFalse(AuthenticatedSessionValidationFilter.stakeholderAccessAllowed(path, "GET"));
        }
        assertFalse(AuthenticatedSessionValidationFilter.stakeholderAccessAllowed(
                "/api/stakeholders/projects", "POST"));
    }
}
