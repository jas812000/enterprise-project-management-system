package com.jamesstevens.epms.security.service;

import com.jamesstevens.epms.testsupport.EmployeeJobFixture;

import com.jamesstevens.epms.user.service.UserCredentialService;
import java.util.UUID;
import org.json.JSONObject;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.testcontainers.service.connection.ServiceConnection;
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.mock.web.MockHttpSession;
import org.springframework.test.context.TestPropertySource;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.test.web.servlet.MockMvc;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.when;
import static org.springframework.security.test.web.servlet.request.SecurityMockMvcRequestPostProcessors.csrf;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

@SpringBootTest
@AutoConfigureMockMvc
@Testcontainers
@TestPropertySource(properties = {"epms.security.recovery.enabled=true",
        "epms.security.recovery.assisted-enabled=true"})
class AssistedRecoveryHttpIntegrationTest {
    private static final String BASE = "/api/auth/recovery/assisted";
    private static final String CURRENT = "Disposable credential " + UUID.randomUUID();
    @Container @ServiceConnection
    static PostgreSQLContainer postgres = new PostgreSQLContainer("postgres:18").withInitScript("test-db-init.sql");
    @Autowired MockMvc mvc;
    @Autowired JdbcTemplate jdbc;
    @Autowired UserCredentialService credentials;
    @MockitoBean RecoveryMailer mailer;
    @MockitoBean PasswordScreeningDecisionService screening;

    private String account(UUID organization, String role) {
        String email = UUID.randomUUID() + "@example.invalid";
        UUID id = jdbc.queryForObject("""
                INSERT INTO users(organization_id,account_type_id,first_name,last_name,email,is_active)
                SELECT ?,account_type_id,'Assisted','Fixture',?,true FROM account_types WHERE code='HUMAN'
                RETURNING user_id
                """, UUID.class, organization, email);
        credentials.createCredential(id, CURRENT, false);
        if ("ORG_ADMIN".equals(role)) {
            EmployeeJobFixture.seed(jdbc, id, "ORG_ADMIN");
        } else if ("CYBERSECURITY".equals(role)) {
            EmployeeJobFixture.seed(jdbc, id, "CYBERSECURITY_ANALYST");
        }
        jdbc.update("""
                INSERT INTO security_user_roles(user_id,role_id,granted_by_user_id)
                SELECT ?,role_id,? FROM security_roles WHERE code=?
                """, id, id, role);
        if ("CYBERSECURITY".equals(role)) {
            jdbc.queryForObject("SELECT public.epms_employee_security_department(?,?,'CYBERSECURITY')",
                    UUID.class, organization, id);
            jdbc.update("""
                    INSERT INTO public.employee_security_positions(user_id,organization_id,department_id,position_code,assignment_id)
                    SELECT u.user_id,u.organization_id,u.department_id,'CYBERSECURITY_ANALYST',a.assignment_id
                    FROM public.users u JOIN public.security_user_roles a USING(user_id)
                    JOIN public.security_roles r USING(role_id) WHERE u.user_id=? AND r.code='CYBERSECURITY'
                    """, id);
        }
        return email;
    }

    private MockHttpSession login(String email, String password) throws Exception {
        return (MockHttpSession) mvc.perform(post("/api/auth/login").servletPath("/api/auth/login").with(csrf())
                .param("username", email).param("password", password))
                .andExpect(status().isOk()).andReturn().getRequest().getSession(false);
    }

    private String jsonApproval(String stage) {
        return jsonApproval(stage, CURRENT);
    }

    private String jsonApproval(String stage, String password) {
        return new JSONObject().put("stage", stage).put("officerPassword", password)
                .put("identityVerified", true).toString();
    }

    @Test
    void independentRecoveryUsesOnlyRestrictedSessionAndConsumesTheTemporaryCredential() throws Exception {
        when(screening.decide(anyString())).thenReturn(PasswordScreeningDecisionService.Decision.VERIFIED);
        UUID organization = jdbc.queryForList("SELECT organization_id FROM organizations", UUID.class).stream()
                .findFirst().orElseGet(() -> jdbc.queryForObject(
                        "INSERT INTO organizations(name) VALUES('Assisted HTTP fixture') RETURNING organization_id",
                        UUID.class));
        String owner = account(organization, "MEMBER");
        MockHttpSession oldSession = login(owner, CURRENT);
        MockHttpSession first = login(account(organization, "ORG_ADMIN"), CURRENT);
        MockHttpSession second = login(account(organization, "CYBERSECURITY"), CURRENT);
        mvc.perform(get(BASE + "/queue")).andExpect(status().isUnauthorized());
        mvc.perform(post(BASE + "/sign-in").contentType("application/json").content("{}"))
                .andExpect(status().isForbidden());
        mvc.perform(post("/api/auth/recovery/request").with(csrf()).contentType("application/json")
                .content(new JSONObject().put("email", owner).put("assisted", true).toString()))
                .andExpect(status().isAccepted()).andExpect(content().string(""));
        UUID request = jdbc.queryForObject("""
                SELECT a.request_id FROM authentication_assisted_recovery_requests a JOIN users u
                 ON a.target_user_id=u.user_id WHERE u.email=?
                """, UUID.class, owner);
        // A normally authenticated Member must receive a sanitized denial, not the global 500 response.
        mvc.perform(get(BASE + "/queue").session(oldSession)).andExpect(status().isForbidden())
                .andExpect(content().contentTypeCompatibleWith("application/problem+json"))
                .andExpect(jsonPath("$.type").value("about:blank"))
                .andExpect(jsonPath("$.title").value("Forbidden"))
                .andExpect(jsonPath("$.status").value(403))
                .andExpect(jsonPath("$.detail").value("Access to this resource is denied."));
        mvc.perform(get(BASE + "/capability").session(oldSession)).andExpect(status().isOk())
                .andExpect(jsonPath("$.canAssist").value(false));
        String approve = BASE + "/queue/" + request + "/approve";
        mvc.perform(get(BASE + "/queue").session(first)).andExpect(status().isOk())
                .andExpect(jsonPath("$[0].targetName").value("Assisted Fixture"))
                .andExpect(jsonPath("$[0].targetRoles").value("Member"));
        mvc.perform(post(approve).session(first).with(csrf()).contentType("application/json")
                .content(jsonApproval("FIRST", "Invalid officer confirmation"))).andExpect(status().isConflict());
        mvc.perform(get(BASE + "/queue").session(first)).andExpect(jsonPath("$[0].stage").value("FIRST"));
        mvc.perform(post(approve).session(first).with(csrf()).contentType("application/json")
                .content(jsonApproval("FIRST"))).andExpect(status().isOk())
                .andExpect(jsonPath("$.stage").value("FIRST"));
        mvc.perform(post(approve).session(first).with(csrf()).contentType("application/json")
                .content(jsonApproval("SECOND"))).andExpect(status().isConflict());
        mvc.perform(get(BASE + "/queue").session(second)).andExpect(status().isOk())
                .andExpect(jsonPath("$[0].firstOfficerName").value("Assisted Fixture"));
        mvc.perform(post(approve).session(second).with(csrf()).contentType("application/json")
                .content(jsonApproval("SECOND", "Invalid officer confirmation"))).andExpect(status().isConflict());
        mvc.perform(get(BASE + "/queue").session(second)).andExpect(jsonPath("$[0].stage").value("SECOND"));
        String result = mvc.perform(post(approve).session(second).with(csrf()).contentType("application/json")
                .content(jsonApproval("SECOND"))).andExpect(status().isOk()).andReturn()
                .getResponse().getContentAsString();
        String temporary = new JSONObject(result).getString("temporaryPassword");
        assertEquals(12, temporary.length());
        mvc.perform(get("/api/auth/me").session(oldSession)).andExpect(status().isUnauthorized());
        mvc.perform(post("/api/auth/login").servletPath("/api/auth/login").with(csrf())
                .param("username", owner).param("password", CURRENT))
                .andExpect(status().isUnauthorized());
        MockHttpSession restricted = (MockHttpSession) mvc.perform(post("/api/auth/login")
                .servletPath("/api/auth/login").with(csrf())
                .param("username", owner).param("password", temporary)).andExpect(status().isOk())
                .andExpect(jsonPath("$.authenticated").value(false))
                .andExpect(jsonPath("$.recoveryRequired").value(true))
                .andExpect(jsonPath("$.expiresAt").isString())
                .andReturn().getRequest().getSession(false);
        assertNotNull(restricted);
        mvc.perform(get(BASE + "/session").session(restricted)).andExpect(status().isOk());
        mvc.perform(get("/api/auth/me").session(restricted)).andExpect(status().isUnauthorized());
        mvc.perform(get(BASE + "/queue").session(restricted)).andExpect(status().isUnauthorized());
        mvc.perform(post("/api/auth/login").servletPath("/api/auth/login").with(csrf())
                .param("username", owner).param("password", temporary))
                .andExpect(status().isUnauthorized());
        String permanent = "Disposable replacement " + UUID.randomUUID();
        mvc.perform(post(BASE + "/change-password").session(restricted).with(csrf())
                .contentType("application/json").content(new JSONObject().put("newPassword", permanent).toString()))
                .andExpect(status().isNoContent());
        assertNotNull(login(owner, permanent));
    }
}
