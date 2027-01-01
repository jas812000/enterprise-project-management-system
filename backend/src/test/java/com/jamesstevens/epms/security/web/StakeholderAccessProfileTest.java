package com.jamesstevens.epms.security.web;

import org.junit.jupiter.api.Test;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class StakeholderAccessProfileTest {
    @Test
    void permitsOnlyIndependentMessagingEndpoints() {
        for (String path : new String[]{"/messages", "/api/messages", "/api/messages/page",
                "/api/messages/recipients", "/api/messages/unread"}) {
            assertTrue(AuthenticatedSessionValidationFilter.stakeholderAccessAllowed(path, "GET"));
        }
        assertTrue(AuthenticatedSessionValidationFilter.stakeholderAccessAllowed("/api/messages", "POST"));
        String state = "/api/messages/11111111-1111-1111-1111-111111111111/state";
        assertTrue(AuthenticatedSessionValidationFilter.stakeholderAccessAllowed(state, "POST"));
        assertFalse(AuthenticatedSessionValidationFilter.stakeholderAccessAllowed(state, "GET"));
        for (String path : new String[]{"/api/messages/anything", "/api/messages/recipients/extra",
                "/api/project-notifications", "/api/project-portfolio/metrics", "/projects/inbox",
                "/api/project-portfolio/export", "/api/project-portfolio/export/xlsx",
                "/api/project-portfolio/export/pdf", "/api/projects/test/tasks/reports/export/pdf",
                "/api/projects/test/tasks/reports/export/xlsx", "/api/messages/invalid/state"}) {
            assertFalse(AuthenticatedSessionValidationFilter.stakeholderAccessAllowed(path, "GET"));
            assertFalse(AuthenticatedSessionValidationFilter.stakeholderAccessAllowed(path, "POST"));
        }
    }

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

    @Test
    void permitsPublishedBrandingDisplayButNotManagement() {
        for (String path : new String[]{"/api/branding/display", "/api/branding/display/logo"}) {
            assertTrue(AuthenticatedSessionValidationFilter.stakeholderAccessAllowed(path, "GET"));
            for (String verb : new String[]{"PUT", "POST", "DELETE"}) {
                assertFalse(AuthenticatedSessionValidationFilter.stakeholderAccessAllowed(path, verb));
            }
        }
        for (String path : new String[]{"/api/organization/branding", "/api/organization/branding/logo",
                "/api/branding/display/private", "/organization"}) {
            assertFalse(AuthenticatedSessionValidationFilter.stakeholderAccessAllowed(path, "GET"));
        }
    }
}
