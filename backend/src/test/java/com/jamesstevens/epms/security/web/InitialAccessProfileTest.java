package com.jamesstevens.epms.security.web;

import java.util.UUID;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class InitialAccessProfileTest {
    private static final UUID OWNER = UUID.fromString("a78c6b6a-169b-4e21-9691-f9973e3ec4d1");
    private static final UUID OTHER = UUID.fromString("ea2f9ee3-6c84-4c3f-8d95-7aa4f7189601");
    private static final String OWN = "/api/employees/" + OWNER;
    private static final String NOT_OWN = "/api/employees/" + OTHER;

    @Test
    void permitsOnlyAuthenticatedOwnersProfileReads() {
        for (String path : new String[]{"/profile", "/api/employees/me", OWN + "/personal",
                OWN + "/identity", OWN + "/corrections", OWN + "/corrections/" + OTHER}) {
            assertTrue(AuthenticatedSessionValidationFilter.initialAccessAllowed(path, "GET", OWNER), path);
        }
        for (String path : new String[]{NOT_OWN + "/personal", NOT_OWN + "/identity",
                NOT_OWN + "/corrections", NOT_OWN + "/corrections/" + OWNER,
                "/api/employees", "/api/employees/official-options", "/api/team-notifications",
                "/api/employees/security-audit", "/cybersecurity"}) {
            assertFalse(AuthenticatedSessionValidationFilter.initialAccessAllowed(path, "GET", OWNER), path);
        }
    }

    @Test
    void allowsOnlyAssignedAssistantDiscoveryWithinRestrictedProjectAccess() {
        assertTrue(AuthenticatedSessionValidationFilter.initialAccessAllowed(
                "/api/projects/assistant-projects", "GET", OWNER));
        assertFalse(AuthenticatedSessionValidationFilter.initialAccessAllowed(
                "/api/projects/assistant-projects", "POST", OWNER));
        assertFalse(AuthenticatedSessionValidationFilter.initialAccessAllowed(
                "/api/project-portfolio", "GET", OWNER));
        assertFalse(AuthenticatedSessionValidationFilter.initialAccessAllowed(
                "/api/project-portfolio/" + OTHER + "/overview", "GET", OWNER));
        assertFalse(AuthenticatedSessionValidationFilter.initialAccessAllowed(
                "/api/projects/" + OTHER + "/setup", "PUT", OWNER));
    }

    @Test
    void permitsOwnSelfServiceButNeverManagementOrReviewWrites() {
        for (String path : new String[]{OWN + "/personal", OWN + "/photo", OWN + "/corrections",
                "/api/employees/correction-inbox/" + OTHER + "/acknowledge"}) {
            assertTrue(AuthenticatedSessionValidationFilter.initialAccessAllowed(path, "POST", OWNER), path);
        }
        for (String path : new String[]{NOT_OWN + "/personal", NOT_OWN + "/photo", NOT_OWN + "/corrections",
                OWN + "/identity", OWN + "/official", OWN + "/department", OWN + "/job",
                OWN + "/security-departmental-position", OWN + "/corrections/" + OTHER}) {
            assertFalse(AuthenticatedSessionValidationFilter.initialAccessAllowed(path, "POST", OWNER), path);
        }
    }
}
