package com.jamesstevens.epms.project;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.when;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.reset;
import static org.springframework.security.test.web.servlet.request.SecurityMockMvcRequestPostProcessors.csrf;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.put;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;

import com.jamesstevens.epms.organization.dto.CreateOrganizationRequest;
import com.jamesstevens.epms.project.repository.ProjectCommandRepository;
import com.jamesstevens.epms.security.service.AuthenticatedSessionValidationService;
import com.jamesstevens.epms.security.service.ServletSessionDatabaseAdapter;
import com.jamesstevens.epms.organization.service.OrganizationService;
import com.jamesstevens.epms.security.service.PasswordScreeningDecisionService;
import com.jamesstevens.epms.security.service.ProvisionalCredentialIssuer;
import com.jamesstevens.epms.user.dto.CreateUserRequest;
import com.jamesstevens.epms.user.entity.UserCredential;
import com.jamesstevens.epms.user.repository.UserCredentialRepository;
import com.jamesstevens.epms.user.service.UserService;
import com.zaxxer.hikari.HikariDataSource;
import java.time.Instant;
import java.time.Duration;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.testcontainers.service.connection.ServiceConnection;
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc;
import org.springframework.http.MediaType;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.transaction.CannotCreateTransactionException;
import org.springframework.test.context.bean.override.mockito.MockitoSpyBean;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.mock.web.MockHttpSession;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;
import org.testcontainers.DockerClientFactory;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;

/** Real login and protected Project governance HTTP operations in disposable PostgreSQL. */
@SpringBootTest
@AutoConfigureMockMvc
@Testcontainers
class ProjectAuthenticatedHttpDatabaseIntegrationTest {
    private static final int EXPIRED_MINUTES = 31;
    private static final String OUTAGE_SOCKET_TIMEOUT_SECONDS = "5";
    private static final String OUTAGE_CONNECTION_TIMEOUT_MILLIS = "10000";
    private static final String OUTAGE_VALIDATION_TIMEOUT_MILLIS = "2000";
    private static final int RECOVERY_ATTEMPTS = 3;
    private static final UUID HUMAN = UUID.fromString("0199a000-0000-7000-8000-000000000001");
    private static final String PASSWORD = "Test-Only-Project-Password-123!";
    private static final String ROOT = "/api/project-governance";
    private static final String SECTIONS = ROOT + "/sections";
    private static final String CLASSIFICATION = "/classification";
    private static final String HISTORY = "/history";
    private static final String RESTORE = "{\"version\":1,\"restore\":true}";
    private static final String RENAME = "{\"version\":0,\"name\":\"Assurance HTTP\",\"title\":\"Assurance Lead\"}";
    private static final String DENIED = "Access to this resource is denied.";
    private static final String CONFLICT = "Project operation conflicts with current data.";
    private static final String TEAMS = "/api/teams";
    private static final String PROFILE = "{\"name\":\"Platform\",\"reason\":\"Create\"}";
    @Container @ServiceConnection
    static PostgreSQLContainer postgres = new PostgreSQLContainer("postgres:18")
            .withInitScript("rbac-test-db-init.sql");

    @DynamicPropertySource
    static void properties(DynamicPropertyRegistry registry) {
        registry.add("spring.flyway.enabled", () -> "true");
        // Test-only bounds: a paused database must not leave the HTTP request waiting indefinitely.
        registry.add("spring.datasource.hikari.data-source-properties[socketTimeout]",
                () -> OUTAGE_SOCKET_TIMEOUT_SECONDS);
        registry.add("spring.datasource.hikari.connection-timeout", () -> OUTAGE_CONNECTION_TIMEOUT_MILLIS);
        registry.add("spring.datasource.hikari.validation-timeout", () -> OUTAGE_VALIDATION_TIMEOUT_MILLIS);
        registry.add("epms.rbac.enabled", () -> "true");
        registry.add("epms.rbac.jdbc-url", postgres::getJdbcUrl);
        registry.add("epms.rbac.username", () -> "epms_rbac_runtime");
        registry.add("epms.rbac.password", () -> "rbac-test-only-local-container-password");
        registry.add("epms.security.audit.hmac-key", () -> "test-only-project-http-audit-key-123456789");
        registry.add("epms.team.notifications.automatic.enabled", () -> "false");
    }

    @Autowired MockMvc mvc;
    @Autowired JdbcTemplate fixtures;
    @Autowired @Qualifier("rbacJdbcTemplate") JdbcTemplate restricted;
    @Autowired OrganizationService organizations;
    @Autowired UserService users;
    @Autowired UserCredentialRepository credentials;
    @Autowired PasswordEncoder encoder;
    @Autowired PlatformTransactionManager transactions;
    @MockitoBean PasswordScreeningDecisionService screening;
    @MockitoBean ProvisionalCredentialIssuer provisional;
    @MockitoSpyBean AuthenticatedSessionValidationService sessionValidation;
    @MockitoSpyBean ProjectCommandRepository governanceCommands;

    private UUID createActor(String role) {
        return createActor(role, email(role));
    }

    private UUID createActor(String role, String address) {
        return new TransactionTemplate(transactions).execute(status -> {
            UUID actorId = users.createUser(new CreateUserRequest(null, null, HUMAN,
                    "PG-" + UUID.randomUUID().toString().substring(0, 12),
                    "Project", "Acceptance", address)).userId();
            credentials.saveAndFlush(new UserCredential(actorId, encoder.encode(PASSWORD), "ARGON2ID", false));
            fixtures.update("""
                    INSERT INTO public.security_user_roles(user_id,role_id)
                    SELECT ?,role_id FROM public.security_roles WHERE code=?
                    """, actorId, role);
            return actorId;
        });
    }

    private static String email(String role) {
        return role.toLowerCase(java.util.Locale.ROOT) + "@example.invalid";
    }

    private MockHttpSession login(String role) throws Exception {
        return loginAddress(email(role));
    }

    private MockHttpSession loginAddress(String address) throws Exception {
        var result = mvc.perform(post("/api/auth/login").with(csrf())
                .param("username", address).param("password", PASSWORD))
                .andExpect(status().isOk()).andReturn();
        var session = (MockHttpSession) result.getRequest().getSession(false);
        assertNotNull(session);
        assertNotNull(session.getAttribute("EPMS_PASSWORD_CHANGED_AT"));
        assertNotNull(session.getAttribute(ServletSessionDatabaseAdapter.SESSION_ID_ATTRIBUTE));
        return session;
    }

    @Test
    void realLoginAndGovernanceAcceptance() throws Exception {
        when(screening.decide(anyString())).thenReturn(PasswordScreeningDecisionService.Decision.VERIFIED);
        organizations.createOrganization(new CreateOrganizationRequest("HTTP Project acceptance", "Test only"));
        UUID systemActor = createActor("SYSTEM_ADMIN");
        UUID orgActor = createActor("ORG_ADMIN");
        assertEquals("epms_rbac_runtime", restricted.queryForObject("SELECT current_user", String.class));
        MockHttpSession system = login("SYSTEM_ADMIN");
        MockHttpSession admin = login("ORG_ADMIN");
        UUID section = fixtures.queryForObject("""
                SELECT section_id FROM public.project_organizational_sections
                WHERE operational_function_code='PROJECT_ASSURANCE_DELIVERY'
                """, UUID.class);
        assertNotNull(section);
        UUID team = createTeam(system);
        String terminology = SECTIONS + "/" + section + "/terminology";
        String classification = ROOT + "/teams/" + team + CLASSIFICATION;
        verifyAnonymous(terminology, classification);
        verifyTerminology(admin, section, terminology);
        verifyClassification(admin, orgActor, section, team, classification);
        verifyInvalidRequests(admin, section, terminology, classification);
        verifyRoleDenials(system, section, terminology, classification);
        verifyLeadDenial(system, section, team, terminology, classification);
        verifyPadDenial(orgActor, section, terminology, classification);
        verifyLogout();
        verifyPersistentRevocation(systemActor);
        verifyAdministrativeSessionHttp(system, admin, systemActor);
        verifyAvailabilityFailures(orgActor);
        verifyPhysicalDatabaseInterruption();
        verifyMissingResources(admin, section);
        verifyParticipationConflict(admin, orgActor, section, team, classification);
        verifySessionBoundaries(system, systemActor);
        mvc.perform(get(TEAMS + "/" + team).session(system)).andExpect(status().isOk())
                .andExpect(jsonPath("$.name").value("Platform"));
    }

    private UUID createTeam(MockHttpSession system) throws Exception {
        mvc.perform(post(TEAMS).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(PROFILE)).andExpect(status().isCreated());
        UUID team = fixtures.queryForObject("SELECT team_id FROM public.teams WHERE name='Platform'", UUID.class);
        assertNotNull(team);
        return team;
    }

    private void verifyAnonymous(String terminology, String classification) throws Exception {
        for (String path : List.of(SECTIONS, terminology.replace("/terminology", HISTORY),
                classification, classification + HISTORY)) {
            mvc.perform(get(path)).andExpect(status().isUnauthorized());
        }
        for (String path : List.of(terminology, classification)) {
            mvc.perform(put(path).with(csrf()).contentType(MediaType.APPLICATION_JSON).content("{}"))
                    .andExpect(status().isUnauthorized());
        }
    }

    private void verifyTerminology(MockHttpSession admin, UUID section, String terminology) throws Exception {
        String history = SECTIONS + "/" + section + HISTORY;
        mvc.perform(get(SECTIONS).session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(2));
        mvc.perform(get(history).session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(0));
        mvc.perform(put(terminology).session(admin).contentType(MediaType.APPLICATION_JSON).content(RENAME))
                .andExpect(status().isForbidden());
        mvc.perform(put(terminology).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(RENAME)).andExpect(status().isOk()).andExpect(jsonPath("$.version").value(1));
        mvc.perform(put(terminology).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(RENAME)).andExpect(status().isConflict()).andExpect(jsonPath("$.detail").value(CONFLICT));
        mvc.perform(put(terminology).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(RESTORE)).andExpect(status().isOk()).andExpect(jsonPath("$.version").value(2));
        mvc.perform(get(history).session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(2));
        mvc.perform(get(history).session(admin).param("limit", "1").param("offset", "1"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.length()").value(1))
                .andExpect(jsonPath("$[0].newDisplayName").value("Assurance HTTP"));
    }

    private static String classificationBody(UUID section, String function, int version) {
        return "{\"sectionId\":\"" + section + "\",\"function\":\"" + function
                + "\",\"version\":" + version + ",\"reason\":\"HTTP acceptance\"}";
    }

    private void verifyClassification(MockHttpSession admin, UUID actor, UUID section, UUID team,
            String path) throws Exception {
        String initial = classificationBody(section, "REVIEW", -1);
        mvc.perform(get(path).session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(0));
        mvc.perform(put(path).session(admin).contentType(MediaType.APPLICATION_JSON).content(initial))
                .andExpect(status().isForbidden());
        mvc.perform(put(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(initial)).andExpect(status().isOk()).andExpect(jsonPath("$.classificationId").isNotEmpty());
        mvc.perform(get(path).session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$[0].teamId").value(team.toString()))
                .andExpect(jsonPath("$[0].classifiedByUserId").value(actor.toString()))
                .andExpect(jsonPath("$[0].teamFunctionCode").value("REVIEW"));
        mvc.perform(put(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(classificationBody(section, "DELIVERY", -1)))
                .andExpect(status().isConflict()).andExpect(jsonPath("$.detail").value(CONFLICT));
        mvc.perform(put(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(classificationBody(section, "DELIVERY", 0))).andExpect(status().isOk());
        mvc.perform(get(path).session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$[0].teamFunctionCode").value("DELIVERY"))
                .andExpect(jsonPath("$[0].version").value(1));
        mvc.perform(get(path + HISTORY).session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(2))
                .andExpect(jsonPath("$[1].teamFunctionCode").value("REVIEW"))
                .andExpect(jsonPath("$[1].endedAt").isNotEmpty());
        mvc.perform(get(path + HISTORY).session(admin).param("limit", "1").param("offset", "1"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.length()").value(1))
                .andExpect(jsonPath("$[0].teamFunctionCode").value("REVIEW"));
    }

    private void verifyInvalidRequests(MockHttpSession admin, UUID section, String terminology,
            String classification) throws Exception {
        for (String body : List.of("{}", "{", "{\"restore\":true}",
                "{\"version\":2,\"restore\":true,\"actorUserId\":null}")) {
            mvc.perform(put(terminology).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                    .content(body)).andExpect(status().isBadRequest());
        }
        String valid = classificationBody(section, "REVIEW", 1);
        for (String body : List.of("{}", "{", valid.replace(",\"version\":1", ""),
                valid.replace("}", ",\"actorUserId\":null}"), classificationBody(section, "DEVELOPMENT", 1))) {
            mvc.perform(put(classification).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                    .content(body)).andExpect(status().isBadRequest());
        }
        for (String path : List.of(terminology.replace("/terminology", HISTORY), classification + HISTORY)) {
            mvc.perform(get(path).session(admin).param("limit", "101")).andExpect(status().isBadRequest());
            mvc.perform(get(path).session(admin).param("offset", "-1")).andExpect(status().isBadRequest());
        }
    }

    private void verifyRoleDenials(MockHttpSession system, UUID section, String terminology,
            String classification) throws Exception {
        verifyDenied(system, section, terminology, classification);
        for (String role : List.of("PROJECT_MANAGER", "MEMBER", "VIEWER", "AUDITOR")) {
            createActor(role);
            verifyDenied(login(role), section, terminology, classification);
        }
    }

    private void verifyLeadDenial(MockHttpSession system, UUID section, UUID team, String terminology,
            String classification) throws Exception {
        String address = "lead-governance@example.invalid";
        UUID actor = createActor("MEMBER", address);
        String path = TEAMS + "/" + team;
        mvc.perform(post(path + "/memberships").session(system).with(csrf())
                .contentType(MediaType.APPLICATION_JSON)
                .content("{\"userId\":\"" + actor + "\",\"reason\":\"Join\"}"))
                .andExpect(status().isOk());
        UUID membership = fixtures.queryForObject("""
                SELECT team_membership_id FROM public.team_memberships WHERE team_id=? AND user_id=?
                """, UUID.class, team, actor);
        assertNotNull(membership);
        mvc.perform(post(path + "/leadership").session(system).with(csrf())
                .contentType(MediaType.APPLICATION_JSON)
                .content("{\"membershipId\":\"" + membership + "\",\"reason\":\"Appoint\"}"))
                .andExpect(status().isOk());
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT EXISTS (SELECT 1 FROM public.security_user_roles ur
                JOIN public.security_roles r USING(role_id)
                WHERE ur.user_id=? AND r.code='TEAM_LEAD' AND ur.revoked_at IS NULL)
                """, Boolean.class, actor)));
        verifyDenied(loginAddress(address), section, terminology, classification);
    }

    private void verifyPadDenial(UUID administrator, UUID section, String terminology, String classification)
            throws Exception {
        String address = "pad-governance@example.invalid";
        UUID actor = createActor("MEMBER", address);
        seedPadAppointment(actor, administrator, section);
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT public.epms_project_pad_has_authority(?,?,'PROJECT_PAD_OVERSIGHT_READ')
                """, Boolean.class, actor, section)));
        verifyDenied(loginAddress(address), section, terminology, classification);
    }

    private void seedPadAppointment(UUID actor, UUID administrator, UUID section) {
        assertEquals(postgres.getJdbcUrl(), fixtures.execute((org.springframework.jdbc.core.ConnectionCallback<String>)
                connection -> connection.getMetaData().getURL()));
        new TransactionTemplate(transactions).executeWithoutResult(status -> {
            fixtures.execute("ALTER TABLE public.security_user_roles DISABLE TRIGGER trg_pad_assignment_closed");
            fixtures.update("""
                    INSERT INTO public.security_user_roles(user_id,role_id)
                    SELECT ?,role_id FROM public.security_roles WHERE code='PROJECT_ASSURANCE_DELIVERY_MANAGER'
                    """, actor);
            fixtures.execute("SET CONSTRAINTS ALL IMMEDIATE");
            fixtures.execute("ALTER TABLE public.security_user_roles ENABLE TRIGGER trg_pad_assignment_closed");
            fixtures.execute("ALTER TABLE public.project_management_assignments "
                    + "DISABLE TRIGGER trg_project_management_closed");
            fixtures.update("""
                    INSERT INTO public.project_management_assignments(organization_id,section_id,
                    operational_function_code,user_id,assignment_type,appointed_by_user_id)
                    SELECT organization_id,section_id,operational_function_code,?,'PERMANENT',?
                    FROM public.project_organizational_sections WHERE section_id=?
                    """, actor, administrator, section);
            fixtures.execute("ALTER TABLE public.project_management_assignments "
                    + "ENABLE TRIGGER trg_project_management_closed");
        });
    }

    private void verifyAvailabilityFailures(UUID administrator) throws Exception {
        MockHttpSession session = login("ORG_ADMIN");
        mvc.perform(get(SECTIONS).session(session)).andExpect(status().isOk());
        try {
            doThrow(new DataAccessResourceFailureException("private database diagnostic"))
                    .when(sessionValidation).isEligible(email("ORG_ADMIN"));
            verifyAuthenticationUnavailable(session);
            doThrow(new CannotCreateTransactionException("private transaction diagnostic"))
                    .when(sessionValidation).isEligible(email("ORG_ADMIN"));
            verifyAuthenticationUnavailable(session);
        } finally {
            reset(sessionValidation);
        }
        // A transient outage does not revoke an otherwise eligible session.
        assertFalse(session.isInvalid());
        mvc.perform(get(SECTIONS).session(session)).andExpect(status().isOk());
        try {
            doThrow(new DataAccessResourceFailureException("private database diagnostic"))
                    .when(governanceCommands).sections(administrator);
            mvc.perform(get(SECTIONS).session(session)).andExpect(status().isServiceUnavailable())
                    .andExpect(jsonPath("$.detail").value("Project operation unavailable."));
        } finally {
            reset(governanceCommands);
        }
        mvc.perform(get(SECTIONS).session(session)).andExpect(status().isOk());
    }

    /** Stop the disposable database process from responding, without changing its data or port mapping. */
    private void verifyPhysicalDatabaseInterruption() throws Exception {
        assertEquals(postgres.getJdbcUrl(), fixtures.execute((org.springframework.jdbc.core.ConnectionCallback<String>)
                connection -> connection.getMetaData().getURL()));
        assertTrue(fixtures.getDataSource() instanceof HikariDataSource);
        HikariDataSource pool = (HikariDataSource) fixtures.getDataSource();
        assertEquals(OUTAGE_SOCKET_TIMEOUT_SECONDS, pool.getDataSourceProperties().getProperty("socketTimeout"));
        assertEquals(Long.parseLong(OUTAGE_CONNECTION_TIMEOUT_MILLIS), pool.getConnectionTimeout());
        assertEquals(Long.parseLong(OUTAGE_VALIDATION_TIMEOUT_MILLIS), pool.getValidationTimeout());
        MockHttpSession session = login("ORG_ADMIN");
        mvc.perform(get(SECTIONS).session(session)).andExpect(status().isOk());
        var docker = DockerClientFactory.instance().client();
        String containerId = postgres.getContainerId();
        assertFalse(Boolean.TRUE.equals(docker.inspectContainerCmd(containerId).exec().getState().getPaused()));
        try {
            docker.pauseContainerCmd(containerId).exec();
            assertTrue(Boolean.TRUE.equals(docker.inspectContainerCmd(containerId).exec().getState().getPaused()));
            verifyAuthenticationUnavailable(session);
            assertFalse(session.isInvalid());
        } finally {
            if (Boolean.TRUE.equals(docker.inspectContainerCmd(containerId).exec().getState().getPaused())) {
                docker.unpauseContainerCmd(containerId).exec();
            }
        }
        assertFalse(Boolean.TRUE.equals(docker.inspectContainerCmd(containerId).exec().getState().getPaused()));
        verifyDatabaseRecovery(session);
        assertEquals("epms_rbac_runtime", restricted.queryForObject("SELECT current_user", String.class));
    }

    private void verifyDatabaseRecovery(MockHttpSession session) throws Exception {
        // Allow the primary pool to reconnect; only a temporary 503 is retryable.
        for (int attempt = 1; attempt <= RECOVERY_ATTEMPTS; attempt++) {
            var result = mvc.perform(get(SECTIONS).session(session)).andReturn();
            int responseStatus = result.getResponse().getStatus();
            if (responseStatus == org.springframework.http.HttpStatus.OK.value()) {
                jsonPath("$.length()").value(2).match(result);
                return;
            }
            assertEquals(org.springframework.http.HttpStatus.SERVICE_UNAVAILABLE.value(), responseStatus);
            jsonPath("$.detail").value("Authentication is temporarily unavailable.").match(result);
        }
        org.junit.jupiter.api.Assertions.fail("Database did not recover within bounded connection attempts");
    }

    private void verifyAuthenticationUnavailable(MockHttpSession session) throws Exception {
        mvc.perform(get(SECTIONS).session(session)).andExpect(status().isServiceUnavailable())
                .andExpect(jsonPath("$.detail").value("Authentication is temporarily unavailable."));
    }

    private void verifyLogout() throws Exception {
        MockHttpSession session = login("ORG_ADMIN");
        mvc.perform(get(SECTIONS).session(session)).andExpect(status().isOk());
        UUID persistentId = persistentId(session);
        mvc.perform(post("/api/auth/logout").session(session).with(csrf()))
                .andExpect(status().isNoContent());
        assertEquals("LOGOUT", fixtures.queryForObject(
                "SELECT revocation_reason FROM public.user_auth_sessions WHERE session_id=?",
                String.class, persistentId));
        assertTrue(session.isInvalid());
        mvc.perform(get(SECTIONS)).andExpect(status().isUnauthorized());
    }

    private void verifyAdministrativeSessionHttp(MockHttpSession system, MockHttpSession admin,
            UUID systemActor) throws Exception {
        String address = "session-admin-http@example.invalid";
        UUID actor = createActor("ORG_ADMIN", address);
        MockHttpSession first = loginAddress(address);
        MockHttpSession second = loginAddress(address);
        String path = "/api/security/users/" + actor + "/sessions";
        String revoke = path + "/" + persistentId(first) + "/revoke";
        String request = "{\"reason\":\"Administrative HTTP acceptance\"}";
        mvc.perform(get(path)).andExpect(status().isUnauthorized());
        mvc.perform(get(path).session(admin)).andExpect(status().isForbidden());
        mvc.perform(get(path + HISTORY).session(admin)).andExpect(status().isForbidden());
        String missing = "/api/security/users/" + UUID.randomUUID() + "/sessions";
        mvc.perform(get(missing).session(admin)).andExpect(status().isForbidden());
        mvc.perform(get(missing).session(system)).andExpect(status().isForbidden());
        mvc.perform(get(missing + HISTORY).session(system)).andExpect(status().isForbidden());
        mvc.perform(post(path + "/revoke-all").session(admin).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(request)).andExpect(status().isForbidden());
        mvc.perform(post(revoke).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(request)).andExpect(status().isForbidden());
        mvc.perform(get(path).session(system)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(2))
                .andExpect(jsonPath("$[0].sessionKind").value("SERVLET"))
                .andExpect(jsonPath("$[0].credentialVersion").doesNotExist())
                .andExpect(jsonPath("$[0].tokenHash").doesNotExist());
        mvc.perform(get(path + "?limit=1&offset=1").session(system)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(1));
        mvc.perform(get(path + "?limit=0").session(system)).andExpect(status().isBadRequest());
        mvc.perform(post(revoke).session(system).contentType(MediaType.APPLICATION_JSON).content(request))
                .andExpect(status().isForbidden());
        mvc.perform(post(revoke).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"reason\":\" \"}")).andExpect(status().isBadRequest());
        mvc.perform(post(revoke).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"reason\":\"test\",\"actorUserId\":\"" + actor + "\"}"))
                .andExpect(status().isBadRequest());
        mvc.perform(post(revoke).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"reason\":123}")).andExpect(status().isBadRequest());
        mvc.perform(post(revoke).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(request)).andExpect(status().isOk()).andExpect(jsonPath("$.revokedCount").value(1));
        mvc.perform(get(SECTIONS).session(first)).andExpect(status().isUnauthorized());
        mvc.perform(get(SECTIONS).session(second)).andExpect(status().isOk());
        mvc.perform(post(revoke).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(request)).andExpect(status().isOk()).andExpect(jsonPath("$.revokedCount").value(0));
        mvc.perform(post(path + "/revoke-all").session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(request)).andExpect(status().isOk()).andExpect(jsonPath("$.revokedCount").value(1));
        mvc.perform(get(SECTIONS).session(second)).andExpect(status().isUnauthorized());
        mvc.perform(get(path + HISTORY).session(system)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(2))
                .andExpect(jsonPath("$[0].targetUserId").value(actor.toString()))
                .andExpect(jsonPath("$[0].actorUserId").value(systemActor.toString()))
                .andExpect(jsonPath("$[0].scope").value("ALL"))
                .andExpect(jsonPath("$[1].scope").value("INDIVIDUAL"))
                .andExpect(jsonPath("$[0].reason").value("Administrative HTTP acceptance"));
    }

    private static UUID persistentId(MockHttpSession session) {
        return (UUID) session.getAttribute(ServletSessionDatabaseAdapter.SESSION_ID_ATTRIBUTE);
    }

    private void verifyPersistentRevocation(UUID systemActor) throws Exception {
        String address = "session-revocation@example.invalid";
        UUID actor = createActor("ORG_ADMIN", address);
        MockHttpSession first = loginAddress(address);
        MockHttpSession second = loginAddress(address);
        UUID firstId = persistentId(first);
        UUID secondId = persistentId(second);
        assertFalse(firstId.equals(secondId));
        assertEquals("SERVLET", fixtures.queryForObject(
                "SELECT session_kind FROM public.user_auth_sessions WHERE session_id=?", String.class, firstId));
        assertEquals(1, restricted.queryForObject(
                "SELECT public.epms_auth_admin_revoke(?,?,?,?)", Integer.class,
                systemActor, actor, firstId, "Independent session revocation"));
        mvc.perform(get(SECTIONS).session(first)).andExpect(status().isUnauthorized());
        assertTrue(first.isInvalid());
        mvc.perform(get(SECTIONS).session(second)).andExpect(status().isOk());
        assertEquals(1, restricted.queryForObject(
                "SELECT public.epms_auth_admin_revoke(?,?,CAST(NULL AS uuid),?)", Integer.class,
                systemActor, actor, "All remaining sessions"));
        mvc.perform(get(SECTIONS).session(second)).andExpect(status().isUnauthorized());
        assertTrue(second.isInvalid());
        MockHttpSession missing = loginAddress(address);
        missing.removeAttribute(ServletSessionDatabaseAdapter.SESSION_ID_ATTRIBUTE);
        mvc.perform(get(SECTIONS).session(missing)).andExpect(status().isUnauthorized());
        assertTrue(missing.isInvalid());
    }

    private void verifyDenied(MockHttpSession session, UUID section, String terminology, String classification)
            throws Exception {
        for (String path : List.of(SECTIONS, terminology.replace("/terminology", HISTORY),
                classification, classification + HISTORY, SECTIONS + "/" + UUID.randomUUID() + HISTORY)) {
            mvc.perform(get(path).session(session)).andExpect(status().isForbidden())
                    .andExpect(jsonPath("$.detail").value(DENIED));
        }
        mvc.perform(put(terminology).session(session).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(RENAME)).andExpect(status().isForbidden()).andExpect(jsonPath("$.detail").value(DENIED));
        mvc.perform(put(classification).session(session).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(classificationBody(section, "REVIEW", 1)))
                .andExpect(status().isForbidden()).andExpect(jsonPath("$.detail").value(DENIED));
    }

    private void verifyMissingResources(MockHttpSession admin, UUID section) throws Exception {
        for (String path : List.of(SECTIONS + "/" + UUID.randomUUID() + HISTORY,
                ROOT + "/teams/" + UUID.randomUUID() + CLASSIFICATION,
                ROOT + "/teams/" + UUID.randomUUID() + CLASSIFICATION + HISTORY)) {
            mvc.perform(get(path).session(admin)).andExpect(status().isNotFound())
                    .andExpect(jsonPath("$.detail").value("Governance resource unavailable."));
        }
        mvc.perform(get(SECTIONS + "/" + section + HISTORY).session(admin))
                .andExpect(status().isOk()).andExpect(jsonPath("$.length()").value(2));
    }

    private void verifyParticipationConflict(MockHttpSession admin, UUID actor, UUID section, UUID team,
            String path) throws Exception {
        // The production participation writer is intentionally closed until B5.
        // Create only a disposable fixture, with the exact guard restored before commit.
        assertEquals(postgres.getJdbcUrl(), fixtures.execute((org.springframework.jdbc.core.ConnectionCallback<String>)
                connection -> connection.getMetaData().getURL()));
        new TransactionTemplate(transactions).executeWithoutResult(status -> {
            UUID project = fixtures.queryForObject("""
                    INSERT INTO public.projects(organization_id,created_by_user_id,updated_by_user_id,name)
                    SELECT organization_id,?,?, 'HTTP participation fixture' FROM public.users WHERE user_id=?
                    RETURNING project_id
                    """, UUID.class, actor, actor, actor);
            assertNotNull(project);
            fixtures.execute("ALTER TABLE public.project_team_participations "
                    + "DISABLE TRIGGER trg_project_participation_closed");
            fixtures.update("""
                    INSERT INTO public.project_team_participations(organization_id,project_id,team_id,
                    team_function_code,classification_id,assigned_by_user_id)
                    SELECT organization_id,?,team_id,team_function_code,classification_id,?
                    FROM public.project_team_classifications WHERE team_id=? AND ended_at IS NULL
                    """, project, actor, team);
            fixtures.execute("ALTER TABLE public.project_team_participations "
                    + "ENABLE TRIGGER trg_project_participation_closed");
        });
        mvc.perform(put(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(classificationBody(section, "REVIEW", 1)))
                .andExpect(status().isConflict()).andExpect(jsonPath("$.detail").value(CONFLICT));
        mvc.perform(get(path + HISTORY).session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(2));
    }

    private void verifySessionBoundaries(MockHttpSession system, UUID systemActor) throws Exception {
        MockHttpSession expired = login("ORG_ADMIN");
        long old = Instant.now().minus(Duration.ofMinutes(EXPIRED_MINUTES)).toEpochMilli();
        expired.setAttribute("EPMS_SESSION_STARTED_AT", old);
        expired.setAttribute("EPMS_AUTHENTICATED_AT", old);
        expired.setAttribute("EPMS_LAST_ACTIVITY_AT", old);
        mvc.perform(get(SECTIONS).session(expired)).andExpect(status().isUnauthorized());
        assertTrue(expired.isInvalid());
        MockHttpSession stale = login("ORG_ADMIN");
        stale.setAttribute("EPMS_PASSWORD_CHANGED_AT", 0L);
        mvc.perform(get(SECTIONS).session(stale)).andExpect(status().isUnauthorized());
        assertTrue(stale.isInvalid());
        verifyRoleRevocation(systemActor);
        verifyAccountDisable(system, "deactivate@example.invalid", "ACCOUNT_SECURITY", false);
        verifyAccountDisable(system, "archive@example.invalid", "PLANNED_ARCHIVAL", true);
    }

    private void verifyRoleRevocation(UUID systemActor) throws Exception {
        String address = "revoked@example.invalid";
        UUID actor = createActor("ORG_ADMIN", address);
        MockHttpSession session = loginAddress(address);
        mvc.perform(get(SECTIONS).session(session)).andExpect(status().isOk());
        fixtures.update("""
                UPDATE public.security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id=?
                WHERE user_id=? AND revoked_at IS NULL
                """, systemActor, actor);
        mvc.perform(get(SECTIONS).session(session)).andExpect(status().isForbidden())
                .andExpect(jsonPath("$.detail").value(DENIED));
    }

    private void verifyAccountDisable(MockHttpSession system, String address, String type, boolean archived)
            throws Exception {
        UUID actor = createActor("ORG_ADMIN", address);
        MockHttpSession session = loginAddress(address);
        mvc.perform(get(SECTIONS).session(session)).andExpect(status().isOk());
        mvc.perform(post("/api/security/users/" + actor + "/lifecycle").session(system).with(csrf())
                .contentType(MediaType.APPLICATION_JSON)
                .content("{\"type\":\"" + type + "\",\"reason\":\"HTTP security acceptance\"}"))
                .andExpect(status().isOk());
        assertFalse(Boolean.TRUE.equals(fixtures.queryForObject(
                "SELECT is_active FROM public.users WHERE user_id=?", Boolean.class, actor)));
        assertEquals(archived, fixtures.queryForObject(
                "SELECT is_archived FROM public.users WHERE user_id=?", Boolean.class, actor));
        mvc.perform(get(SECTIONS).session(session)).andExpect(status().isUnauthorized());
        assertTrue(session.isInvalid());
    }
}
