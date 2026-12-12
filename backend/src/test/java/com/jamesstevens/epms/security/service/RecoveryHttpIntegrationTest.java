package com.jamesstevens.epms.security.service;

import com.jamesstevens.epms.user.service.UserCredentialService;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.testcontainers.service.connection.ServiceConnection;
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.TestPropertySource;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.test.web.servlet.MockMvc;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.*;
import static org.mockito.Mockito.*;
import static org.springframework.security.test.web.servlet.request.SecurityMockMvcRequestPostProcessors.csrf;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

@SpringBootTest
@AutoConfigureMockMvc
@Testcontainers
@TestPropertySource(properties = "epms.security.recovery.enabled=true")
class RecoveryHttpIntegrationTest {
    @Container @ServiceConnection
    static PostgreSQLContainer postgres = new PostgreSQLContainer("postgres:18").withInitScript("test-db-init.sql");
    @Autowired MockMvc mvc;
    @Autowired JdbcTemplate jdbc;
    @Autowired UserCredentialService credentials;
    @MockitoBean RecoveryMailer mailer;
    @MockitoBean PasswordScreeningDecisionService screening;

    @Test
    void recoveryRequiresCsrfAndAdministrativeRoutesRequireAuthentication() throws Exception {
        mvc.perform(get("/api/auth/recovery/status")).andExpect(status().isOk())
                .andExpect(jsonPath("$.enabled").value(true));
        mvc.perform(post("/api/auth/recovery/request").contentType("application/json")
                .content("{\"email\":\"unknown@example.invalid\"}")).andExpect(status().isForbidden());
        mvc.perform(post("/api/auth/recovery/complete").contentType("application/json")
                .content("{}")).andExpect(status().isForbidden());
        mvc.perform(get("/api/auth/recovery/administration")).andExpect(status().isUnauthorized());
        mvc.perform(post("/api/auth/recovery/administration/cases").with(csrf())
                .contentType("application/json").content("{}")).andExpect(status().isUnauthorized());
    }

    @Test
    void ordinaryRecoveryHasGenericResponseAndConsumesHttpTokenOnlyOnce() throws Exception {
        when(screening.decide(anyString())).thenReturn(PasswordScreeningDecisionService.Decision.VERIFIED);
        UUID organization = jdbc.queryForList("SELECT organization_id FROM organizations", UUID.class).stream()
                .findFirst().orElseGet(() -> jdbc.queryForObject(
                        "INSERT INTO organizations(name) VALUES('Recovery HTTP fixture') RETURNING organization_id",
                        UUID.class));
        String email = UUID.randomUUID() + "@example.invalid";
        UUID account = jdbc.queryForObject("""
                INSERT INTO users(organization_id,account_type_id,first_name,last_name,email,is_active)
                SELECT ?,account_type_id,'HTTP','Fixture',?,true FROM account_types WHERE code='HUMAN'
                RETURNING user_id
                """, UUID.class, organization, email);
        String current = "Fixture current password " + UUID.randomUUID();
        String replacement = "Fixture replacement password " + UUID.randomUUID();
        credentials.createCredential(account, current, false);
        mvc.perform(post("/api/auth/recovery/request").with(csrf()).contentType("application/json")
                .content("{\"email\":\"unknown@example.invalid\"}")).andExpect(status().isAccepted())
                .andExpect(content().string(""));
        mvc.perform(post("/api/auth/recovery/request").with(csrf()).contentType("application/json")
                .content("{\"email\":\"" + email + "\"}")).andExpect(status().isAccepted())
                .andExpect(content().string(""));
        org.mockito.ArgumentCaptor<String> token = org.mockito.ArgumentCaptor.forClass(String.class);
        verify(mailer).resetLink(eq(email), token.capture());
        String body = "{\"token\":\"" + token.getValue() + "\",\"newPassword\":\"" + replacement + "\"}";
        mvc.perform(post("/api/auth/recovery/complete").with(csrf()).contentType("application/json")
                .content(body)).andExpect(status().isNoContent());
        assertTrue(credentials.verifyPassword(account, replacement));
        mvc.perform(post("/api/auth/recovery/complete").with(csrf()).contentType("application/json")
                .content(body)).andExpect(status().isBadRequest());
    }
}
