package com.jamesstevens.epms.security.rbac;

import com.jamesstevens.epms.security.service.PasswordScreeningDecisionService;
import com.jamesstevens.epms.security.service.ProvisionalCredentialIssuer;
import com.jamesstevens.epms.security.service.AuthenticatedSessionValidationService;
import com.jamesstevens.epms.security.service.ServletSessionDatabaseAdapter;
import com.jamesstevens.epms.user.entity.User;
import com.jamesstevens.epms.user.entity.UserCredential;
import com.jamesstevens.epms.user.repository.UserRepository;
import com.jamesstevens.epms.user.service.EmployeeDirectoryService;
import com.jamesstevens.epms.user.repository.UserCredentialRepository;
import java.time.OffsetDateTime;
import java.util.Optional;
import org.junit.jupiter.api.BeforeEach;
import org.springframework.mock.web.MockHttpSession;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.boot.testcontainers.service.connection.ServiceConnection;
import org.springframework.http.MediaType;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.test.web.servlet.MockMvc;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;
import static org.mockito.ArgumentMatchers.*;
import static org.mockito.Mockito.*;
import static org.springframework.security.test.web.servlet.request.SecurityMockMvcRequestPostProcessors.*;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

/** Real filter chain with authenticated test principals and a mocked administration boundary. */
@DirtiesContext(classMode = DirtiesContext.ClassMode.AFTER_CLASS)
@SpringBootTest
@AutoConfigureMockMvc
@Testcontainers
class RbacAuthenticatedHttpIntegrationTest {
    @Container @ServiceConnection
    static PostgreSQLContainer postgres = new PostgreSQLContainer("postgres:18")
            .withInitScript("rbac-test-db-init.sql");

    @DynamicPropertySource
    static void properties(DynamicPropertyRegistry registry) {
        registry.add("spring.flyway.enabled", () -> "true");
        registry.add("epms.rbac.enabled", () -> "true");
        registry.add("epms.rbac.jdbc-url", postgres::getJdbcUrl);
        registry.add("epms.rbac.username", () -> "epms_rbac_runtime");
        registry.add("epms.rbac.password", () -> "rbac-test-only-local-container-password");
        registry.add("epms.security.audit.hmac-key", () -> "test-only-http-rbac-hmac-key-123456789");
    }

    @Autowired MockMvc mvc;
    @MockitoBean RbacAdministrationService administration;
    @MockitoBean EmployeeDirectoryService employeeDirectory;
    @MockitoBean PasswordScreeningDecisionService screening;
    @MockitoBean ProvisionalCredentialIssuer provisional;
    @MockitoBean AuthenticatedSessionValidationService sessionValidation;
    @MockitoBean ServletSessionDatabaseAdapter persistentSessions;
    @MockitoBean UserRepository userRepository;
    @MockitoBean UserCredentialRepository credentialRepository;
    private static final String ACTOR_EMAIL = "admin@example.test";
    private static final OffsetDateTime PASSWORD_CHANGED = OffsetDateTime.parse("2026-11-01T12:00:00Z");

    @BeforeEach
    void validAuthenticatedSession() {
        User actor = mock(User.class);
        UserCredential credential = mock(UserCredential.class);
        UUID actorId = UUID.fromString("a78c6b6a-169b-4e21-9691-f9973e3ec4d1");
        when(sessionValidation.isEligible(ACTOR_EMAIL)).thenReturn(true);
        when(persistentSessions.validate(org.mockito.ArgumentMatchers.any(UUID.class),
                org.mockito.ArgumentMatchers.any(UUID.class))).thenReturn(true);
        when(userRepository.findByEmailIgnoreCase(ACTOR_EMAIL)).thenReturn(Optional.of(actor));
        when(actor.getUserId()).thenReturn(actorId);
        when(credentialRepository.findByUserId(actorId)).thenReturn(Optional.of(credential));
        when(credential.getPasswordChangedAt()).thenReturn(PASSWORD_CHANGED);
        when(credential.getScreeningStatus()).thenReturn("VERIFIED");
        when(credential.isMustChangePassword()).thenReturn(false);
    }

    private static MockHttpSession authenticatedSession() {
        MockHttpSession session = new MockHttpSession();
        session.setAttribute(ServletSessionDatabaseAdapter.SESSION_ID_ATTRIBUTE, UUID.randomUUID());
        session.setAttribute("EPMS_PASSWORD_CHANGED_AT", PASSWORD_CHANGED.toInstant().toEpochMilli());
        long now = java.time.Instant.now().toEpochMilli();
        session.setAttribute("EPMS_SESSION_STARTED_AT", now);
        session.setAttribute("EPMS_AUTHENTICATED_AT", now);
        session.setAttribute("EPMS_LAST_ACTIVITY_AT", now);
        return session;
    }


    @Test void baselineAccessRejectsBusinessRequestsEvenWithCsrf() throws Exception {
        when(userRepository.initialAccessRestricted(any(UUID.class))).thenReturn(true);
        mvc.perform(get("/api/auth/me").session(authenticatedSession()).with(user(ACTOR_EMAIL)))
                .andExpect(status().isOk()).andExpect(jsonPath("$.initialAccessRestricted").value(true));
        mvc.perform(get("/api/employees").session(authenticatedSession()).with(user(ACTOR_EMAIL)))
                .andExpect(status().isForbidden())
                .andExpect(content().contentTypeCompatibleWith(MediaType.APPLICATION_PROBLEM_JSON))
                .andExpect(jsonPath("$.detail").value("Access to this resource is denied."));
        mvc.perform(post("/api/security/role-assignments").session(authenticatedSession()).with(user(ACTOR_EMAIL))
                .with(csrf()).contentType(MediaType.APPLICATION_JSON).content("{}"))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.status").value(403))
                .andExpect(jsonPath("$.detail").value("Access to this resource is denied."));
        verifyNoInteractions(administration);
    }

    @Test void restrictedProfileUsesOwnerBoundRoutesEvenWithCsrf() throws Exception {
        UUID owner = UUID.fromString("a78c6b6a-169b-4e21-9691-f9973e3ec4d1");
        UUID other = UUID.fromString("ea2f9ee3-6c84-4c3f-8d95-7aa4f7189601");
        when(userRepository.initialAccessRestricted(owner)).thenReturn(true);
        when(employeeDirectory.self(any())).thenReturn("{}");
        when(employeeDirectory.personal(any(), eq(owner))).thenReturn("{}");
        when(employeeDirectory.editPersonal(any(), eq(owner), eq("{}"))).thenReturn("GRANTED");
        mvc.perform(get("/api/employees/me").session(authenticatedSession()).with(user(ACTOR_EMAIL)))
                .andExpect(status().isOk());
        mvc.perform(get("/api/employees/{id}/personal", owner)
                .session(authenticatedSession()).with(user(ACTOR_EMAIL))).andExpect(status().isOk());
        mvc.perform(get("/api/employees/{id}/personal", other)
                .session(authenticatedSession()).with(user(ACTOR_EMAIL))).andExpect(status().isForbidden());
        mvc.perform(post("/api/employees/{id}/personal", owner).session(authenticatedSession())
                .with(user(ACTOR_EMAIL)).with(csrf()).contentType(MediaType.APPLICATION_JSON).content("{}"))
                .andExpect(status().isNoContent());
        mvc.perform(post("/api/employees/{id}/personal", other).session(authenticatedSession())
                .with(user(ACTOR_EMAIL)).with(csrf()).contentType(MediaType.APPLICATION_JSON).content("{}"))
                .andExpect(status().isForbidden());
        mvc.perform(post("/api/employees/{id}/job", owner).session(authenticatedSession())
                .with(user(ACTOR_EMAIL)).with(csrf()).contentType(MediaType.APPLICATION_JSON).content("{}"))
                .andExpect(status().isForbidden());
        verify(employeeDirectory).self(any());
        verify(employeeDirectory).personal(any(), eq(owner));
        verify(employeeDirectory).editPersonal(any(), eq(owner), eq("{}"));
        verifyNoMoreInteractions(employeeDirectory);
    }

    @Test void authenticatedAssignmentWithCsrfReachesController() throws Exception {
        UUID target = UUID.randomUUID();
        UUID assignment = UUID.randomUUID();
        when(administration.assign(any(), eq(target), eq("PROJECT_MANAGER"), eq("approved")))
                .thenReturn(assignment);
        mvc.perform(post("/api/security/role-assignments")
                .session(authenticatedSession()).with(user(ACTOR_EMAIL)).with(csrf())
                .contentType(MediaType.APPLICATION_JSON)
                .content("{\"targetUserId\":\"" + target + "\",\"roleCode\":\"PROJECT_MANAGER\",\"reason\":\"approved\"}"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.assignmentId").value(assignment.toString()));
        verify(administration).assign(any(), eq(target), eq("PROJECT_MANAGER"), eq("approved"));
    }

    @Test void authenticatedAssignmentWithoutCsrfIsForbidden() throws Exception {
        mvc.perform(post("/api/security/role-assignments")
                .session(authenticatedSession()).with(user(ACTOR_EMAIL))
                .contentType(MediaType.APPLICATION_JSON)
                .content("{\"targetUserId\":\"" + UUID.randomUUID() + "\",\"roleCode\":\"PROJECT_MANAGER\",\"reason\":\"approved\"}"))
                .andExpect(status().isForbidden());
        verifyNoInteractions(administration);
    }

    @Test void authenticatedRevocationWithCsrfReachesController() throws Exception {
        UUID assignment = UUID.randomUUID();
        UUID result = UUID.randomUUID();
        when(administration.revoke(any(), eq(assignment), eq("approved"))).thenReturn(result);
        mvc.perform(post("/api/security/role-assignments/{id}/revoke", assignment)
                .session(authenticatedSession()).with(user(ACTOR_EMAIL)).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content("{\"reason\":\"approved\"}"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.assignmentId").value(result.toString()));
        verify(administration).revoke(any(), eq(assignment), eq("approved"));
    }
}
