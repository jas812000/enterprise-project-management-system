package com.jamesstevens.epms.project;

import com.jamesstevens.epms.testsupport.EmployeeJobFixture;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.when;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.doCallRealMethod;
import static org.mockito.Mockito.reset;
import static org.springframework.security.test.web.servlet.request.SecurityMockMvcRequestPostProcessors.csrf;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.put;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;

import com.jamesstevens.epms.organization.dto.CreateOrganizationRequest;
import com.jamesstevens.epms.project.repository.ProjectCommandRepository;
import com.jamesstevens.epms.team.repository.TeamCommandRepository;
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
import java.time.OffsetDateTime;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.annotation.DirtiesContext;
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
@DirtiesContext(classMode = DirtiesContext.ClassMode.AFTER_CLASS)
@SpringBootTest
@AutoConfigureMockMvc
@Testcontainers
class ProjectAuthenticatedHttpDatabaseIntegrationTest {
    private static final int EXPIRED_MINUTES = 31;
    private static final int CONCURRENT_WAIT_SECONDS = 20;
    private static final String ADMIN_SESSION_PATH = "/api/security/users/";
    private static final String SESSION_SUFFIX = "/sessions";
    private static final String REVOKE_ALL = "/revoke-all";
    private static final String C23_REASON = "C23 security acceptance";
    private static final String REGISTER = "SELECT public.epms_auth_servlet_register(?,?)";
    private static final String ADMIN_REVOKE = "SELECT public.epms_auth_admin_revoke_audited(?,?,CAST(? AS uuid),?)";
    private static final String GLOBAL_LOCK = "SELECT pg_advisory_xact_lock(1832,12)";
    private static final String OUTAGE_SOCKET_TIMEOUT_SECONDS = "5";
    private static final String OUTAGE_CONNECTION_TIMEOUT_MILLIS = "10000";
    private static final String OUTAGE_VALIDATION_TIMEOUT_MILLIS = "2000";
    private static final int RECOVERY_ATTEMPTS = 3;
    private static final UUID HUMAN = UUID.fromString("0199a000-0000-7000-8000-000000000001");
    private static final String PASSWORD = "Test-Only-Project-Password-123!";
    private static final String ATTACHMENT_FILE_PARAM = "file";
    private static final String ATTACHMENT_TEXT_MEDIA = "text/plain";
    private static final String TASK_EVIDENCE_FILENAME = "task-evidence.txt";
    private static final String ATTACHMENT_QUARANTINED = "QUARANTINED";
    private static final String SECOND_TASK_TITLE = "HTTP Task two";
    private static final String REVISED_TASK_TITLE = "HTTP Task revised";
    private static final String ATTACHMENT_DOWNLOAD_ROOT = "/api/project-attachments/";
    private static final String ROOT = "/api/project-governance";
    private static final String SECTIONS = ROOT + "/sections";
    private static final String CLASSIFICATION = "/classification";
    private static final String HISTORY = "/history";
    private static final String DENIALS = "/denials";
    private static final String C24_REASON = "{\"reason\":\"C24 denial acceptance\"}";
    private static final String RESTORE = "{\"version\":1,\"restore\":true}";
    private static final String RENAME = "{\"version\":0,\"name\":\"Assurance HTTP\",\"title\":\"Assurance Lead\"}";
    private static final String DENIED = "Access to this resource is denied.";
    private static final String CONFLICT = "Project operation conflicts with current data.";
    private static final String TEAMS = "/api/teams";
    private static final String PROFILE = "{\"name\":\"Platform\",\"reason\":\"Create\"}";
    private static final String PROVISION_MEMBER = "/api/security/users/provision-member";
    private static final String PROVISION_EMAIL = "c25-member@example.invalid";
    private static final String PROVISION_BODY = "{\"firstName\":\"Test\",\"lastName\":\"Member\",\"email\":\""
            + PROVISION_EMAIL + "\",\"password\":\"" + PASSWORD + "\",\"reason\":\"C25a acceptance\"}";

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
        registry.add("epms.project.attachments.enabled", () -> "true");
        registry.add("epms.rbac.jdbc-url", postgres::getJdbcUrl);
        registry.add("epms.rbac.username", () -> "epms_rbac_runtime");
        registry.add("epms.rbac.password", () -> "rbac-test-only-local-container-password");
        registry.add("epms.security.audit.hmac-key", () -> "test-only-project-http-audit-key-123456789");
        registry.add("epms.team.notifications.automatic.enabled", () -> "false");
    }

    private int loginSource;

    @Autowired MockMvc mvc;
    @Autowired JdbcTemplate fixtures;
    @Autowired @Qualifier("rbacJdbcTemplate") JdbcTemplate restricted;
    @Autowired OrganizationService organizations;
    @Autowired UserService users;
    @Autowired UserCredentialRepository credentials;
    @MockitoSpyBean PasswordEncoder encoder;
    @Autowired PlatformTransactionManager transactions;
    @MockitoBean PasswordScreeningDecisionService screening;
    @MockitoBean ProvisionalCredentialIssuer provisional;
    @MockitoSpyBean AuthenticatedSessionValidationService sessionValidation;
    @MockitoSpyBean ProjectCommandRepository governanceCommands;

    private UUID createActor(String role) {
        return createActor(role, email(role));
    }

    private UUID createActor(String role, String address) {
        return createActor(role, address, "PROJECT_ASSURANCE_DELIVERY_MANAGER".equals(role) ? "PAD_MANAGER" : role);
    }

    private UUID createActor(String role, String address, String job) {
        UUID created = new TransactionTemplate(transactions).execute(status -> {
            UUID actorId = users.createUser(new CreateUserRequest(null, null, HUMAN,
                    "PG-" + UUID.randomUUID().toString().substring(0, 12),
                    "Project", "Acceptance", address)).userId();
            credentials.saveAndFlush(new UserCredential(actorId, encoder.encode(PASSWORD), "ARGON2ID", false));
            if ("AUDITOR".equals(role)) {
                EmployeeJobFixture.department(fixtures, actorId, "AUDITING");
            } else {
                EmployeeJobFixture.seed(fixtures, actorId, job);
                fixtures.update("""
                        INSERT INTO public.security_user_roles(user_id,role_id)
                        SELECT ?,role_id FROM public.security_roles WHERE code=?
                        """, actorId, role);
            }
            return actorId;
        });
        assertNotNull(created);
        if ("AUDITOR".equals(role)) {
            UUID systemActor = fixtures.queryForObject("SELECT user_id FROM public.users WHERE email=?",
                    UUID.class, email("SYSTEM_ADMIN"));
            Long version = fixtures.queryForObject("SELECT version FROM public.users WHERE user_id=?", Long.class, created);
            assertEquals("GRANTED", restricted.queryForObject(
                    "SELECT public.epms_employee_security_position_change(?,?,?,?,?)", String.class,
                    systemActor, created, version, "AUDITOR", "Fixture protected appointment"));
        }
        return created;
    }

    private static String email(String role) {
        return role.toLowerCase(java.util.Locale.ROOT) + "@example.invalid";
    }

    private MockHttpSession login(String role) throws Exception {
        return loginAddress(email(role));
    }

    private MockHttpSession loginAddress(String address) throws Exception {
        int source = ++loginSource;
        var result = mvc.perform(post("/api/auth/login").with(csrf()).with(request -> {
            request.setRemoteAddr("198.51.100." + source);
            return request;
        })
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
        verifyOrganizationProfile(system, admin, systemActor, orgActor);
        verifyAppearanceHttp(system, admin);
        verifyBrandingHttp(system, admin);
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
        verifyTerminologySimilarity(admin, system, section, orgActor);
        verifyClassification(admin, orgActor, section, team, classification);
        verifyInvalidRequests(admin, section, terminology, classification);
        verifyRoleDenials(system, section, terminology, classification);
        verifyGovernanceDenialHistory(system, admin, systemActor);
        verifyLeadDenial(system, section, team, terminology, classification);
        verifyPadDenial(admin, section, terminology, classification);
        verifyLogout();
        verifyPersistentRevocation(systemActor);
        verifyAdministrativeSessionHttp(system, admin, systemActor);
        verifyMemberProvisioning(system, admin, systemActor, orgActor);
        verifySessionAdminRoleMatrix(system);
        verifyConcurrentSessionCommands(systemActor);
        verifyConcurrentAdministratorRevocation(systemActor);
        verifyCredentialRegistrationRace();
        verifyDatabaseSessionDeadlines();
        verifyDeniedSessionAudit(system, admin, orgActor);
        verifyEffectivePermissionLoss(system);
        verifyHttpCredentialRace();
        verifyAvailabilityFailures(orgActor);
        verifyPhysicalDatabaseInterruption();
        verifyMissingResources(admin, section);
        verifyParticipationConflict(admin, orgActor, section, team, classification);
        verifySessionBoundaries(system, systemActor);
        mvc.perform(get(TEAMS + "/" + team).session(system)).andExpect(status().isOk())
                .andExpect(jsonPath("$.name").value("Platform"));
        verifyProtectedDraftHttp(system);
        verifyInitialAppointmentHttp(system, orgActor, systemActor);
        verifyRestrictedAssistantMessaging();
    }

    private void verifyOrganizationProfile(MockHttpSession system, MockHttpSession admin, UUID actor,
            UUID organizationActor) throws Exception {
        String path = "/api/organization";
        String memberAddress = "profile-member@example.invalid";
        UUID memberId = createActor("MEMBER", memberAddress);
        MockHttpSession member = loginAddress(memberAddress);
        mvc.perform(get(path).session(member)).andExpect(status().isForbidden());
        UUID profileTeam = new TeamCommandRepository(restricted).create(actor, "Profile access fixture", null, false,
                "Establish explicit member scope");
        new TeamCommandRepository(restricted).joinMember(actor, profileTeam, memberId, "Fixture membership");
        String nameOnly = "{\"version\":0,\"name\":\"Updated Organization\",\"description\":\"Test only\","
                + "\"reason\":\"Fixture change\",\"confirmed\":true}";
        String descOnly = "{\"version\":1,\"name\":\"Updated Organization\","
                + "\"description\":\"Synthetic profile\",\"reason\":\"Fixture change\",\"confirmed\":true}";
        String both = "{\"version\":0,\"name\":\"Unauthorized\",\"description\":\"Unauthorized\","
                + "\"reason\":\"Fixture change\",\"confirmed\":true}";
        mvc.perform(get(path)).andExpect(status().isUnauthorized());
        mvc.perform(get(path).session(system)).andExpect(status().isOk())
                .andExpect(jsonPath("$.canEditName").value(true))
                .andExpect(jsonPath("$.canEditDescription").value(false))
                .andExpect(jsonPath("$.canManageTerminology").value(false))
                .andExpect(jsonPath("$.canEditCalendar").value(false));
        mvc.perform(get(path).session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$.canEditName").value(true))
                .andExpect(jsonPath("$.canEditDescription").value(true))
                .andExpect(jsonPath("$.canManageTerminology").value(true))
                .andExpect(jsonPath("$.canEditCalendar").value(true));
        mvc.perform(get(path).session(member)).andExpect(status().isOk())
                .andExpect(jsonPath("$.canEditName").value(false))
                .andExpect(jsonPath("$.canEditDescription").value(false));
        mvc.perform(put(path).session(system).contentType(MediaType.APPLICATION_JSON).content(nameOnly))
                .andExpect(status().isForbidden());
        for (MockHttpSession session : List.of(system, member)) {
            mvc.perform(put(path).session(session).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(both))
                    .andExpect(status().isForbidden());
        }
        mvc.perform(put(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(nameOnly.replace("\"confirmed\":true", "\"confirmed\":false")))
                .andExpect(status().isForbidden());
        mvc.perform(put(path).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":0,\"name\":\"  \"}")).andExpect(status().isBadRequest());
        mvc.perform(put(path).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":0,\"name\":\"Valid\",\"active\":false}"))
                .andExpect(status().isBadRequest());
        mvc.perform(put(path).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(nameOnly))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(1))
                .andExpect(jsonPath("$.name").value("Updated Organization"))
                .andExpect(jsonPath("$.description").value("Test only"));
        assertEquals(actor, fixtures.queryForObject("SELECT updated_by_user_id FROM public.organizations", UUID.class));
        mvc.perform(put(path).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(nameOnly))
                .andExpect(status().isConflict());
        mvc.perform(put(path).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(descOnly))
                .andExpect(status().isForbidden());
        mvc.perform(put(path).session(member).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(descOnly))
                .andExpect(status().isForbidden());
        mvc.perform(put(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(descOnly.replace("Updated Organization", "Renamed by Administrator")))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(2))
                .andExpect(jsonPath("$.name").value("Renamed by Administrator"))
                .andExpect(jsonPath("$.description").value("Synthetic profile"));
        assertEquals(organizationActor, fixtures.queryForObject(
                "SELECT updated_by_user_id FROM public.organizations", UUID.class));
        mvc.perform(get(path).session(member)).andExpect(status().isOk())
                .andExpect(jsonPath("$.version").value(2))
                .andExpect(jsonPath("$.description").value("Synthetic profile"));
        assertEquals(2, fixtures.queryForObject("SELECT count(*) FROM public.organization_profile_history "
                + "WHERE operation='UPDATE'", Integer.class));
        assertEquals(5, fixtures.queryForObject("SELECT count(*) FROM public.organization_profile_history "
                + "WHERE operation='DENIED'", Integer.class));
        assertThrows(org.springframework.dao.DataAccessException.class, () -> restricted.update(
                "UPDATE public.organizations SET name='Unauthorized direct write'"));
        assertThrows(org.springframework.dao.DataAccessException.class, () -> fixtures.update(
                "DELETE FROM public.organization_profile_history"));
    }


    private void verifyAppearanceHttp(MockHttpSession system, MockHttpSession admin) throws Exception {
        String path = "/api/settings/appearance";
        String body = "{\"version\":0,\"theme\":\"DARK\",\"density\":\"COMPACT\",\"sidebar\":\"COLLAPSED\"}";
        mvc.perform(get(path)).andExpect(status().isUnauthorized());
        mvc.perform(get(path).session(system)).andExpect(status().isOk())
                .andExpect(jsonPath("$.theme").value("SYSTEM")).andExpect(jsonPath("$.version").value(0));
        mvc.perform(put(path).session(system).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(put(path).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isOk()).andExpect(jsonPath("$.theme").value("DARK"))
                .andExpect(jsonPath("$.density").value("COMPACT")).andExpect(jsonPath("$.sidebar").value("COLLAPSED"));
        mvc.perform(put(path).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isConflict());
        mvc.perform(get(path).session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$.theme").value("SYSTEM")).andExpect(jsonPath("$.version").value(0));
        mvc.perform(put(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(body.replace("DARK", "INVALID"))).andExpect(status().isBadRequest());
        mvc.perform(put(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(body.replace("{", "{\"userId\":\"" + UUID.randomUUID() + "\",")))
                .andExpect(status().isBadRequest());
        mvc.perform(get(path).session(system)).andExpect(status().isOk()).andExpect(jsonPath("$.version").value(1));
    }

    private void verifyBrandingHttp(MockHttpSession system, MockHttpSession admin) throws Exception {
        String path = "/api/organization/branding";
        String logo = path + "/logo";
        byte[] png = java.util.Base64.getDecoder().decode(
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC");
        mvc.perform(get(path)).andExpect(status().isUnauthorized());
        mvc.perform(get("/api/branding/display")).andExpect(status().isUnauthorized());
        mvc.perform(get("/api/branding/display/logo")).andExpect(status().isUnauthorized());
        mvc.perform(get("/api/branding/display").session(system)).andExpect(status().isOk())
                .andExpect(jsonPath("$.applicationName").value("Enterprise Project Management System"))
                .andExpect(jsonPath("$.canManageLogo").doesNotExist())
                .andExpect(jsonPath("$.applicationNameVersion").doesNotExist());
        mvc.perform(get(path).session(system)).andExpect(status().isOk())
                .andExpect(jsonPath("$.canManageLogo").value(true)).andExpect(jsonPath("$.hasLogo").value(false));
        mvc.perform(get(path).session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$.canManageLogo").value(true));
        mvc.perform(put(path).session(admin).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":0,\"applicationName\":\"Acme Projects\"}")).andExpect(status().isForbidden());
        mvc.perform(put(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":0,\"applicationName\":\"Acme Projects\"}")).andExpect(status().isOk())
                .andExpect(jsonPath("$.applicationName").value("Acme Projects"))
                .andExpect(jsonPath("$.applicationNameVersion").value(1));
        mvc.perform(get(path).session(system)).andExpect(status().isOk())
                .andExpect(jsonPath("$.applicationName").value("Acme Projects"));
        mvc.perform(get("/api/branding/display").session(system)).andExpect(status().isOk())
                .andExpect(jsonPath("$.applicationName").value("Acme Projects"));
        mvc.perform(get("/api/branding/display/logo").session(system)).andExpect(status().isNotFound());
        mvc.perform(put(path).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":1,\"applicationName\":\"Enterprise Project Management System\"}"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.applicationNameVersion").value(2));
        mvc.perform(get(logo).session(admin)).andExpect(status().isNotFound());
        var image = new org.springframework.mock.web.MockMultipartFile("file", "logo.png", "image/png", png);
        mvc.perform(org.springframework.test.web.servlet.request.MockMvcRequestBuilders.multipart(logo)
                .file(image).session(system)).andExpect(status().isForbidden());
        mvc.perform(org.springframework.test.web.servlet.request.MockMvcRequestBuilders.multipart(logo)
                .file(image).session(admin).with(csrf())).andExpect(status().isOk())
                .andExpect(jsonPath("$.status").value("QUARANTINED"));
        var invalid = new org.springframework.mock.web.MockMultipartFile("file", "logo.png", "image/png", new byte[64]);
        mvc.perform(org.springframework.test.web.servlet.request.MockMvcRequestBuilders.multipart(logo)
                .file(invalid).session(system).with(csrf())).andExpect(status().isBadRequest());
        mvc.perform(org.springframework.test.web.servlet.request.MockMvcRequestBuilders.multipart(logo)
                .file(image).session(system).with(csrf())).andExpect(status().isOk())
                .andExpect(jsonPath("$.status").value("QUARANTINED"));
        mvc.perform(get(logo).session(admin)).andExpect(status().isNotFound());
        mvc.perform(org.springframework.test.web.servlet.request.MockMvcRequestBuilders.delete(logo)
                .session(admin).with(csrf())).andExpect(status().isOk())
                .andExpect(jsonPath("$.status").value("NONE"));
        mvc.perform(org.springframework.test.web.servlet.request.MockMvcRequestBuilders.delete(logo)
                .session(system).with(csrf())).andExpect(status().isOk()).andExpect(jsonPath("$.status").value("NONE"));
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

    private void verifyTerminologySimilarity(MockHttpSession admin, MockHttpSession system,
            UUID section, UUID actor) throws Exception {
        String path = SECTIONS + "/" + section + "/terminology";
        String duplicate = "{\"version\":2,\"name\":\"project management\",\"title\":\"Independent Lead\"}";
        String similar = duplicate.replace("project management", "Project Managment");
        String authorized = similar.replace("}", ",\"similarityOverride\":true,\"overrideReason\":\"Acceptance reason\"}");
        mvc.perform(put(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(duplicate)).andExpect(status().isConflict());
        mvc.perform(put(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(similar)).andExpect(status().isConflict());
        mvc.perform(put(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(similar.replace("}", ",\"similarityOverride\":true}"))).andExpect(status().isBadRequest());
        mvc.perform(put(path).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(authorized)).andExpect(status().isForbidden());
        assertThrows(org.springframework.dao.DataAccessException.class, () -> restricted.queryForObject(
                "SELECT public.epms_project_command_section_terminology(?,?,?,?,?,?,?)", Long.class,
                actor, section, 2L, "Project Managment", "Independent Lead", null, false));
        mvc.perform(put(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(authorized)).andExpect(status().isOk()).andExpect(jsonPath("$.version").value(3));
        mvc.perform(get(SECTIONS + "/" + section + HISTORY).session(admin))
                .andExpect(status().isOk()).andExpect(jsonPath("$[0].similarityOverride").value(true))
                .andExpect(jsonPath("$[0].overrideReason").value("Acceptance reason"));
        mvc.perform(put(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":3,\"restore\":true}")).andExpect(status().isOk())
                .andExpect(jsonPath("$.version").value(4));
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

    private void verifyGovernanceDenialHistory(MockHttpSession system, MockHttpSession admin,
            UUID systemActor) throws Exception {
        mvc.perform(get(ROOT + DENIALS).session(admin)).andExpect(status().isForbidden());
        mvc.perform(get(ROOT + DENIALS).session(system)).andExpect(status().isOk())
                .andExpect(jsonPath("$[0].operation").value("DENIAL_HISTORY"));
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT count(DISTINCT operation)=6 FROM public.project_governance_denial_history
                WHERE actor_user_id=? AND operation<>'DENIAL_HISTORY'
                """, Boolean.class, systemActor)));
        mvc.perform(get(ROOT + DENIALS).session(system).param("limit", "1"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.length()").value(1));
    }

    private void verifyRoleDenials(MockHttpSession system, UUID section, String terminology,
            String classification) throws Exception {
        verifyDenied(system, section, terminology, classification);
        for (String role : List.of("PROJECT_MANAGER", "MEMBER", "VIEWER", "AUDITOR")) {
            UUID roleActor = createActor(role);
            if ("MEMBER".equals(role)) {
                UUID systemActor = fixtures.queryForObject("SELECT user_id FROM public.users WHERE email=?",
                        UUID.class, email("SYSTEM_ADMIN"));
                UUID profileTeam = fixtures.queryForObject("SELECT team_id FROM public.teams WHERE name=?",
                        UUID.class, "Profile access fixture");
                new TeamCommandRepository(restricted).joinMember(systemActor, profileTeam, roleActor, "Fixture membership");
            }
            MockHttpSession session = login(role);
            mvc.perform(get("/api/organization").session(session)).andExpect(status().isOk())
                    .andExpect(jsonPath("$.canEditProfile").value(false));
            verifyDenied(session, section, terminology, classification);
        }
    }

    private void verifyLeadDenial(MockHttpSession system, UUID section, UUID team, String terminology,
            String classification) throws Exception {
        String address = "lead-governance@example.invalid";
        UUID actor = createActor("MEMBER", address, "PAD_TEAM_LEAD");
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

    private void verifyPadDenial(MockHttpSession admin, UUID section, String terminology, String classification)
            throws Exception {
        String address = "pad-governance@example.invalid";
        UUID actor = createActor("MEMBER", address, "PAD_MANAGER");
        // PAD management is organization-wide. Establish the single appointment through the real command.
        mvc.perform(post("/api/projects").session(login("PROJECT_MANAGER")).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content("{\"name\":\"HTTP PAD appointment fixture\"}"))
                .andExpect(status().isCreated());
        UUID project = fixtures.queryForObject("SELECT project_id FROM public.projects WHERE name=?",
                UUID.class, "HTTP PAD appointment fixture");
        assertNotNull(project);
        mvc.perform(post("/api/projects/" + project + "/appointments/pad-manager").session(admin).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(relationshipBody(0, actor)))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(1));
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT public.epms_project_pad_has_authority(?,?,'PROJECT_PAD_OVERSIGHT_READ')
                """, Boolean.class, actor, section)));
        verifyDenied(loginAddress(address), section, terminology, classification);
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
                "SELECT public.epms_auth_admin_revoke_audited(?,?,?,?)", Integer.class,
                systemActor, actor, firstId, "Independent session revocation"));
        mvc.perform(get(SECTIONS).session(first)).andExpect(status().isUnauthorized());
        assertTrue(first.isInvalid());
        mvc.perform(get(SECTIONS).session(second)).andExpect(status().isOk());
        assertEquals(1, restricted.queryForObject(
                "SELECT public.epms_auth_admin_revoke_audited(?,?,CAST(NULL AS uuid),?)", Integer.class,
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
                .andExpect(status().isOk()).andExpect(jsonPath("$.length()").value(4))
                .andExpect(jsonPath("$[0].similarityOverride").value(false))
                .andExpect(jsonPath("$[1].similarityOverride").value(true))
                .andExpect(jsonPath("$[1].overrideReason").value("Acceptance reason"))
                .andExpect(jsonPath("$[1].newDisplayName").value("Project Managment"))
                .andExpect(jsonPath("$[2].similarityOverride").value(false))
                .andExpect(jsonPath("$[3].newDisplayName").value("Assurance HTTP"));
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
            fixtures.execute("SET CONSTRAINTS public.trg_alt_eligibility_project_team_participations IMMEDIATE");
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

    private static String sessionPath(UUID user) {
        return ADMIN_SESSION_PATH + user + SESSION_SUFFIX;
    }

    private void verifySessionAdminRoleMatrix(MockHttpSession system) throws Exception {
        String address = "c23-matrix@example.invalid";
        UUID target = createActor("MEMBER", address);
        MockHttpSession targetSession = loginAddress(address);
        String path = sessionPath(target);
        String revoke = path + "/" + persistentId(targetSession) + "/revoke";
        String body = "{\"reason\":\"C23 security acceptance\"}";
        for (String deniedAddress : List.of(email("ORG_ADMIN"), email("PROJECT_MANAGER"), email("MEMBER"),
                email("VIEWER"), email("AUDITOR"), "lead-governance@example.invalid",
                "pad-governance@example.invalid")) {
            MockHttpSession denied = loginAddress(deniedAddress);
            mvc.perform(get(path).session(denied)).andExpect(status().isForbidden());
            mvc.perform(get(path + HISTORY).session(denied)).andExpect(status().isForbidden());
            mvc.perform(get(sessionPath(UUID.randomUUID())).session(denied)).andExpect(status().isForbidden());
            mvc.perform(post(revoke).session(denied).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                    .content(body)).andExpect(status().isForbidden());
            mvc.perform(post(path + REVOKE_ALL).session(denied).with(csrf())
                    .contentType(MediaType.APPLICATION_JSON).content(body)).andExpect(status().isForbidden());
        }
        mvc.perform(get(path).session(system)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(1));
        mvc.perform(get(path + HISTORY).session(system)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(0));
    }

    private OffsetDateTime credentialVersion(UUID actor) {
        return fixtures.queryForObject("SELECT password_changed_at FROM public.user_credentials WHERE user_id=?",
                OffsetDateTime.class, actor);
    }

    private UUID registerSession(UUID actor, OffsetDateTime version) {
        return fixtures.queryForObject(REGISTER, UUID.class, actor, version);
    }

    private int revokeSession(UUID administrator, UUID target, UUID session) {
        return java.util.Objects.requireNonNull(restricted.queryForObject(ADMIN_REVOKE, Integer.class,
                administrator, target, session, C23_REASON));
    }

    private void awaitAdvisoryWait() {
        awaitAdvisoryWait(1);
    }

    private void awaitAdvisoryWait(int expected) {
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3);
        while (System.nanoTime() < deadline) {
            if (java.util.Objects.requireNonNull(fixtures.queryForObject("""
                    SELECT count(*)::integer FROM pg_locks WHERE locktype='advisory' AND NOT granted
                      AND classid=1832 AND objid=12 AND objsubid=2 AND database=(
                        SELECT oid FROM pg_database WHERE datname=current_database())
                    """, Integer.class)) >= expected) {
                return;
            }
            try {
                Thread.sleep(20);
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
                throw new AssertionError("Interrupted waiting for advisory lock", interrupted);
            }
        }
        throw new AssertionError("Concurrent database operation did not wait on the security lock");
    }

    private static <T> T awaitResult(Future<T> result) throws Exception {
        return result.get(CONCURRENT_WAIT_SECONDS, TimeUnit.SECONDS);
    }

    private void verifyConcurrentSessionCommands(UUID administrator) throws Exception {
        UUID actor = createActor("MEMBER", "c23-concurrent@example.invalid");
        OffsetDateTime version = credentialVersion(actor);
        try (var workers = Executors.newFixedThreadPool(2)) {
            Future<Integer> revoke = new TransactionTemplate(transactions).execute(status -> {
                assertNotNull(registerSession(actor, version));
                Future<Integer> pending = workers.submit(() -> revokeSession(administrator, actor, null));
                awaitAdvisoryWait();
                return pending;
            });
            assertEquals(1, awaitResult(revoke));
            UUID previous = registerSession(actor, version);
            assertNotNull(previous);
            Future<UUID> registration = new TransactionTemplate(transactions).execute(status -> {
                fixtures.execute(GLOBAL_LOCK);
                Future<UUID> pending = workers.submit(() -> registerSession(actor, version));
                awaitAdvisoryWait();
                assertEquals(1, fixtures.queryForObject(ADMIN_REVOKE, Integer.class,
                        administrator, actor, null, C23_REASON));
                return pending;
            });
            UUID fresh = awaitResult(registration);
            assertNotNull(fresh);
            assertFalse(Boolean.TRUE.equals(fixtures.queryForObject(
                    "SELECT public.epms_auth_servlet_validate(?,?)", Boolean.class, actor, previous)));
            assertTrue(Boolean.TRUE.equals(fixtures.queryForObject(
                    "SELECT public.epms_auth_servlet_validate(?,?)", Boolean.class, actor, fresh)));
            List<Future<Integer>> attempts = new TransactionTemplate(transactions).execute(status -> {
                fixtures.execute(GLOBAL_LOCK);
                Future<Integer> first = workers.submit(() -> revokeSession(administrator, actor, fresh));
                Future<Integer> second = workers.submit(() -> revokeSession(administrator, actor, fresh));
                awaitAdvisoryWait(2);
                return List.of(first, second);
            });
            assertNotNull(attempts);
            assertEquals(1, awaitResult(attempts.get(0)) + awaitResult(attempts.get(1)));
            assertEquals(1, fixtures.queryForObject("""
                    SELECT count(*)::integer FROM public.authentication_admin_revocation_history
                    WHERE session_id=? AND actor_user_id=? AND target_user_id=?
                    """, Integer.class, fresh, administrator, actor));
        }
    }

    private void verifyConcurrentAdministratorRevocation(UUID administrator) throws Exception {
        UUID target = createActor("MEMBER", "c23-authority-target@example.invalid");
        UUID actor = createActor("SYSTEM_ADMIN", "c23-authority-admin@example.invalid");
        MockHttpSession session = loginAddress("c23-authority-admin@example.invalid");
        UUID targetSession = registerSession(target, credentialVersion(target));
        assertNotNull(targetSession);
        try (var workers = Executors.newSingleThreadExecutor()) {
            Future<Integer> pending = new TransactionTemplate(transactions).execute(status -> {
                fixtures.execute(GLOBAL_LOCK);
                Future<Integer> attempt = workers.submit(() -> revokeSession(actor, target, targetSession));
                awaitAdvisoryWait();
                fixtures.update("""
                        UPDATE public.security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id=?
                        WHERE user_id=? AND revoked_at IS NULL
                        """, administrator, actor);
                return attempt;
            });
            assertEquals(-1, awaitResult(pending));
        }
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject(
                "SELECT public.epms_auth_servlet_validate(?,?)", Boolean.class, target, targetSession)));
        mvc.perform(get(sessionPath(target)).session(session)).andExpect(status().isForbidden());
        mvc.perform(get(sessionPath(target) + HISTORY).session(session)).andExpect(status().isForbidden());
        mvc.perform(post(sessionPath(target) + REVOKE_ALL).session(session).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content("{\"reason\":\"Revoked authority\"}"))
                .andExpect(status().isForbidden());
        assertEquals(0, fixtures.queryForObject("""
                SELECT count(*)::integer FROM public.authentication_admin_revocation_history
                WHERE actor_user_id=? AND target_user_id=?
                """, Integer.class, actor, target));
    }

    private void verifyCredentialRegistrationRace() throws Exception {
        UUID actor = createActor("MEMBER", "c23-credential-race@example.invalid");
        OffsetDateTime version = credentialVersion(actor);
        try (var workers = Executors.newSingleThreadExecutor()) {
            Future<UUID> pending = new TransactionTemplate(transactions).execute(status -> {
                fixtures.execute(GLOBAL_LOCK);
                Future<UUID> attempt = workers.submit(() -> registerSession(actor, version));
                awaitAdvisoryWait();
                fixtures.update("""
                        UPDATE public.user_credentials SET password_changed_at=password_changed_at+interval '1 second'
                        WHERE user_id=?
                        """, actor);
                return attempt;
            });
            assertNull(awaitResult(pending));
        }
        assertNotNull(registerSession(actor, credentialVersion(actor)));
    }

    private void verifyDatabaseSessionDeadlines() throws Exception {
        String address = "c23-deadline@example.invalid";
        createActor("ORG_ADMIN", address);
        MockHttpSession idle = loginAddress(address);
        fixtures.update("""
                UPDATE public.user_auth_sessions SET created_at=clock_timestamp()-interval '2 minutes',
                  last_activity_at=clock_timestamp()-interval '1 minute',
                  idle_expires_at=clock_timestamp()-interval '1 second',
                  absolute_expires_at=clock_timestamp()+interval '6 days' WHERE session_id=?
                """, persistentId(idle));
        mvc.perform(get(SECTIONS).session(idle)).andExpect(status().isUnauthorized());
        MockHttpSession absolute = loginAddress(address);
        fixtures.update("""
                UPDATE public.user_auth_sessions SET created_at=clock_timestamp()-interval '2 minutes',
                  last_activity_at=clock_timestamp()-interval '1 minute',
                  absolute_expires_at=clock_timestamp()-interval '1 second' WHERE session_id=?
                """, persistentId(absolute));
        mvc.perform(get(SECTIONS).session(absolute)).andExpect(status().isUnauthorized());
        MockHttpSession authentication = loginAddress(address);
        fixtures.update("""
                UPDATE public.user_auth_sessions SET created_at=clock_timestamp()-interval '16 minutes',
                  absolute_expires_at=clock_timestamp()+interval '6 days' WHERE session_id=?
                """, persistentId(authentication));
        mvc.perform(get(SECTIONS).session(authentication)).andExpect(status().isOk());
        verifyExplicitActivity(address);
    }

    private void verifyExplicitActivity(String address) throws Exception {
        MockHttpSession activity = loginAddress(address);
        UUID session = persistentId(activity);
        fixtures.update("""
                UPDATE public.user_auth_sessions SET last_activity_at=created_at,
                  idle_expires_at=clock_timestamp()+interval '2 minutes',
                  absolute_expires_at=clock_timestamp()+interval '5 minutes' WHERE session_id=?
                """, session);
        mvc.perform(get(SECTIONS).session(activity)).andExpect(status().isOk());
        mvc.perform(get("/api/settings/session").session(activity)).andExpect(status().isOk())
                .andExpect(jsonPath("$.administrator").value(false));
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT last_activity_at=created_at AND idle_expires_at<absolute_expires_at
                FROM public.user_auth_sessions WHERE session_id=?
                """, Boolean.class, session)));
        mvc.perform(post("/api/settings/session/activity").session(activity).with(csrf()))
                .andExpect(status().isOk());
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT last_activity_at>created_at AND idle_expires_at=absolute_expires_at
                FROM public.user_auth_sessions WHERE session_id=?
                """, Boolean.class, session)));
    }

    private void verifyDeniedSessionAudit(MockHttpSession system, MockHttpSession admin, UUID orgActor)
            throws Exception {
        String address = "c24-denial-target@example.invalid";
        UUID target = createActor("MEMBER", address);
        MockHttpSession targetSession = loginAddress(address);
        String path = sessionPath(target);
        mvc.perform(post(path + REVOKE_ALL).session(admin).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(C24_REASON)).andExpect(status().isForbidden());
        mvc.perform(post(sessionPath(UUID.randomUUID()) + REVOKE_ALL).session(admin).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(C24_REASON)).andExpect(status().isForbidden());
        String audit = sessionPath(orgActor) + DENIALS;
        mvc.perform(get(audit).session(admin)).andExpect(status().isForbidden());
        mvc.perform(get(audit).session(system).param("limit", "2")).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(2))
                .andExpect(jsonPath("$[0].actorUserId").value(orgActor.toString()))
                .andExpect(jsonPath("$[0].targetUserId").doesNotExist())
                .andExpect(jsonPath("$[0].scope").value("ALL"))
                .andExpect(jsonPath("$[0].reason").doesNotExist())
                .andExpect(jsonPath("$[0].sessionId").doesNotExist())
                .andExpect(jsonPath("$[1].targetUserId").value(target.toString()));
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject(
                "SELECT public.epms_auth_servlet_validate(?,?)", Boolean.class, target,
                persistentId(targetSession))));
        assertEquals(0, fixtures.queryForObject("""
                SELECT count(*)::integer FROM public.authentication_admin_revocation_history
                WHERE actor_user_id=? AND target_user_id=?
                """, Integer.class, orgActor, target));
    }

    private void verifyEffectivePermissionLoss(MockHttpSession system) throws Exception {
        UUID target = createActor("MEMBER", "c24-permission-target@example.invalid");
        UUID actor = createActor("SYSTEM_ADMIN", "c24-permission-admin@example.invalid");
        UUID targetSession = registerSession(target, credentialVersion(target));
        assertNotNull(targetSession);
        var blocked = assertThrows(org.springframework.dao.DataAccessException.class, () -> fixtures.update(
                "UPDATE public.security_permissions SET is_active=false WHERE code='SESSION_REVOKE_ADMIN'"));
        assertTrue(blocked.getMostSpecificCause().getMessage().contains("RBAC catalog changes"));
        try (var workers = Executors.newSingleThreadExecutor()) {
            Future<Integer> pending = new TransactionTemplate(transactions).execute(status -> {
                fixtures.execute(GLOBAL_LOCK);
                Future<Integer> attempt = workers.submit(() -> revokeSession(actor, target, targetSession));
                awaitAdvisoryWait();
                // Fault injection in disposable PostgreSQL only. The catalog is closed in production.
                setSessionPermissionForFixture(false);
                return attempt;
            });
            assertEquals(-1, awaitResult(pending));
        } finally {
            new TransactionTemplate(transactions).executeWithoutResult(status -> {
                fixtures.execute(GLOBAL_LOCK);
                setSessionPermissionForFixture(true);
            });
        }
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT p.is_active AND EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid=
                  'public.security_permissions'::regclass AND tgname='trg_rbac_permissions_catalog'
                  AND tgenabled='O') FROM public.security_permissions p WHERE code='SESSION_REVOKE_ADMIN'
                """, Boolean.class)));
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject(
                "SELECT public.epms_auth_servlet_validate(?,?)", Boolean.class, target, targetSession)));
        mvc.perform(get(sessionPath(actor) + DENIALS).session(system)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(1))
                .andExpect(jsonPath("$[0].targetUserId").value(target.toString()));
    }

    private void setSessionPermissionForFixture(boolean active) {
        fixtures.execute("ALTER TABLE public.security_permissions DISABLE TRIGGER trg_rbac_permissions_catalog");
        assertEquals(1, fixtures.update(
                "UPDATE public.security_permissions SET is_active=? WHERE code='SESSION_REVOKE_ADMIN'", active));
        fixtures.execute("SET CONSTRAINTS ALL IMMEDIATE");
        fixtures.execute("ALTER TABLE public.security_permissions ENABLE TRIGGER trg_rbac_permissions_catalog");
    }

    private void verifyHttpCredentialRace() throws Exception {
        String address = "c24-http-credential@example.invalid";
        UUID actor = createActor("MEMBER", address);
        String originalHash = fixtures.queryForObject(
                "SELECT password_hash FROM public.user_credentials WHERE user_id=?", String.class, actor);
        String replacement = "Replacement-Only-C24-Password-456!";
        String changedHash = encoder.encode(replacement);
        var verified = new CountDownLatch(1);
        var release = new CountDownLatch(1);
        int source = ++loginSource;
        doAnswer(invocation -> {
            boolean matches = (Boolean) invocation.callRealMethod();
            if (matches) {
                verified.countDown();
                assertTrue(release.await(CONCURRENT_WAIT_SECONDS, TimeUnit.SECONDS));
            }
            return matches;
        }).when(encoder).matches(org.mockito.ArgumentMatchers.any(CharSequence.class),
                org.mockito.ArgumentMatchers.eq(originalHash));
        try (var workers = Executors.newSingleThreadExecutor()) {
            try {
                Future<Integer> pending = workers.submit(() -> mvc.perform(post("/api/auth/login").with(csrf())
                        .with(request -> {
                            request.setRemoteAddr("198.51.100." + source);
                            return request;
                        }).param("username", address).param("password", PASSWORD))
                        .andReturn().getResponse().getStatus());
                assertTrue(verified.await(CONCURRENT_WAIT_SECONDS, TimeUnit.SECONDS));
                fixtures.update("""
                        UPDATE public.user_credentials SET password_hash=?,
                          password_changed_at=password_changed_at+interval '1 second' WHERE user_id=?
                        """, changedHash, actor);
                release.countDown();
                assertEquals(401, awaitResult(pending));
            } finally {
                release.countDown();
            }
        } finally {
            doCallRealMethod().when(encoder).matches(org.mockito.ArgumentMatchers.any(CharSequence.class),
                    org.mockito.ArgumentMatchers.eq(originalHash));
        }
        assertEquals(0, fixtures.queryForObject("""
                SELECT count(*)::integer FROM public.user_auth_sessions WHERE user_id=?
                """, Integer.class, actor));
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT EXISTS (SELECT 1 FROM public.authentication_security_events
                  WHERE target_user_id=? AND event_type='LOGIN_FAILED' AND outcome='REJECTED')
                AND NOT EXISTS (SELECT 1 FROM public.authentication_security_events
                  WHERE target_user_id=? AND event_type='LOGIN_SUCCEEDED')
                """, Boolean.class, actor, actor)));
        int nextSource = ++loginSource;
        mvc.perform(post("/api/auth/login").with(csrf()).with(request -> {
            request.setRemoteAddr("198.51.100." + nextSource);
            return request;
        }).param("username", address).param("password", replacement)).andExpect(status().isOk());
        assertEquals(1, fixtures.queryForObject("""
                SELECT count(*)::integer FROM public.user_auth_sessions s
                JOIN public.user_credentials c USING(user_id)
                WHERE s.user_id=? AND s.session_kind='SERVLET' AND s.revoked_at IS NULL
                  AND s.credential_version=c.password_changed_at
                """, Integer.class, actor));
    }
    private void verifyMemberProvisioning(MockHttpSession system, MockHttpSession admin,
            UUID systemActor, UUID orgActor) throws Exception {
        mvc.perform(post(PROVISION_MEMBER).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(PROVISION_BODY)).andExpect(status().isUnauthorized());
        mvc.perform(post(PROVISION_MEMBER).session(system).contentType(MediaType.APPLICATION_JSON)
                .content(PROVISION_BODY)).andExpect(status().isForbidden());
        mvc.perform(post(PROVISION_MEMBER).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(PROVISION_BODY)).andExpect(status().isCreated()).andExpect(jsonPath("$.userId").exists());
        verifyProvisionedMember(PROVISION_EMAIL, systemActor);
        mvc.perform(post(PROVISION_MEMBER).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(PROVISION_BODY)).andExpect(status().isConflict());
        String orgEmail = "c25-org-member@example.invalid";
        mvc.perform(post(PROVISION_MEMBER).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(PROVISION_BODY.replace(PROVISION_EMAIL, orgEmail))).andExpect(status().isCreated());
        verifyProvisionedMember(orgEmail, orgActor);
        verifyProvisioningRejections(system);
        verifyProvisioningRollback(systemActor);
        verifyProvisioningPrivilegeBoundary();
        verifyConcurrentMemberProvisioning(systemActor);
        verifyIndependentHttpProvisioning(systemActor, orgActor);
        verifyConcurrentProvisioningAuthorityLoss(systemActor);
    }

    private void verifyProvisionedMember(String address, UUID actor) {
        assertEquals(1, fixtures.queryForObject("""
                SELECT count(*) FROM public.users u JOIN public.user_credentials c USING(user_id)
                JOIN public.security_user_roles a USING(user_id) JOIN public.security_roles r USING(role_id)
                JOIN public.security_role_assignment_history h USING(assignment_id)
                WHERE u.email=? AND u.created_by_user_id=? AND h.actor_user_id=u.created_by_user_id
                AND c.password_algorithm_code='ARGON2ID' AND c.screening_status='VERIFIED'
                AND c.must_change_password AND r.code='MEMBER' AND h.action='GRANT'
                """, Integer.class, address, actor));
    }

    private void verifyProvisioningRejections(MockHttpSession system) throws Exception {
        String rejected = PROVISION_BODY.replace(PROVISION_EMAIL, "c25-rejected@example.invalid");
        // Reuse the actual leadership and PAD appointment fixtures established earlier in this test.
        for (String address : List.of(email("PROJECT_MANAGER"), email("MEMBER"), email("VIEWER"),
                email("AUDITOR"), "lead-governance@example.invalid", "pad-governance@example.invalid")) {
            mvc.perform(post(PROVISION_MEMBER).session(loginAddress(address)).with(csrf())
                    .contentType(MediaType.APPLICATION_JSON).content(rejected)).andExpect(status().isForbidden());
        }
        for (String field : List.of("roleCode", "actorUserId", "organizationId")) {
            mvc.perform(post(PROVISION_MEMBER).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                    .content(rejected.replace("{", "{\"" + field + "\":\"SYSTEM_ADMIN\",")))
                    .andExpect(status().isBadRequest());
        }
        when(screening.decide(anyString())).thenReturn(PasswordScreeningDecisionService.Decision.REJECT_COMPROMISED);
        try {
            mvc.perform(post(PROVISION_MEMBER).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                    .content(rejected)).andExpect(status().isBadRequest());
            when(screening.decide(anyString())).thenReturn(
                    PasswordScreeningDecisionService.Decision.PROVISIONAL_REQUIRED);
            mvc.perform(post(PROVISION_MEMBER).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                    .content(rejected)).andExpect(status().isServiceUnavailable());
        } finally {
            when(screening.decide(anyString())).thenReturn(PasswordScreeningDecisionService.Decision.VERIFIED);
        }
        assertEquals(0, fixtures.queryForObject("SELECT count(*) FROM public.users WHERE email=?",
                Integer.class, "c25-rejected@example.invalid"));
    }

    private void verifyProvisioningRollback(UUID actor) {
        String address = "c25-rollback@example.invalid";
        fixtures.execute("""
                CREATE FUNCTION public.c25_reject_member_fixture() RETURNS trigger LANGUAGE plpgsql AS $$
                BEGIN RAISE EXCEPTION 'C25 injected role failure'; END $$
                """);
        fixtures.execute("""
                CREATE TRIGGER c25_reject_member_fixture BEFORE INSERT ON public.security_user_roles
                FOR EACH ROW EXECUTE FUNCTION public.c25_reject_member_fixture()
                """);
        try {
            assertThrows(org.springframework.dao.DataAccessException.class, () -> restricted.queryForObject(
                    "SELECT public.epms_user_provision_member(?,?,?,?,?,?)", UUID.class, actor,
                    "Rollback", "Fixture", address, encoder.encode(PASSWORD), "C25 rollback"));
            assertEquals(0, fixtures.queryForObject("SELECT count(*) FROM public.users WHERE email=?",
                    Integer.class, address));
        } finally {
            fixtures.execute("DROP TRIGGER c25_reject_member_fixture ON public.security_user_roles");
            fixtures.execute("DROP FUNCTION public.c25_reject_member_fixture()");
        }
    }

    private void verifyProvisioningPrivilegeBoundary() {
        assertEquals(2, fixtures.queryForObject("""
                SELECT count(*)::integer FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
                JOIN pg_roles r ON r.oid=p.proowner
                WHERE n.nspname='public' AND p.proname IN
                  ('epms_user_provisioning_authority','epms_user_provision_member')
                  AND r.rolname='epms_rbac_function_owner' AND p.prosecdef
                  AND 'search_path=pg_catalog'=ANY(p.proconfig)
                  AND has_function_privilege('epms_rbac_runtime',p.oid,'EXECUTE')
                  AND NOT has_function_privilege('epms_app',p.oid,'EXECUTE')
                  AND NOT has_function_privilege('epms_bootstrap_runtime',p.oid,'EXECUTE')
                  AND NOT EXISTS (SELECT 1 FROM pg_roles m WHERE m.rolname='epms_migrator'
                    AND has_function_privilege(m.oid,p.oid,'EXECUTE'))
                  AND NOT EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl,
                    acldefault('f',p.proowner))) a WHERE a.grantee=0 AND a.privilege_type='EXECUTE')
                """, Integer.class));
        assertFalse(Boolean.TRUE.equals(restricted.queryForObject("""
                SELECT has_any_column_privilege(current_user,'public.users','INSERT')
                  OR has_any_column_privilege(current_user,'public.user_credentials','INSERT')
                """, Boolean.class)));
    }

    private String provisionResult(UUID actor, String address, String hash) {
        String outcome = "CREATED";
        try {
            assertNotNull(restricted.queryForObject("SELECT public.epms_user_provision_member(?,?,?,?,?,?)",
                    UUID.class, actor, "Concurrent", "Fixture", address, hash, "C25 concurrency"));
        } catch (org.springframework.dao.DataAccessException failure) {
            if (failure.getMostSpecificCause() instanceof java.sql.SQLException sql) {
                outcome = sql.getSQLState();
            } else {
                throw failure;
            }
        }
        return outcome;
    }

    private void verifyConcurrentMemberProvisioning(UUID actor) throws Exception {
        String address = "c25-concurrent@example.invalid";
        String hash = encoder.encode(PASSWORD);
        try (var workers = Executors.newFixedThreadPool(2)) {
            List<Future<String>> attempts = new TransactionTemplate(transactions).execute(status -> {
                fixtures.execute(GLOBAL_LOCK);
                Future<String> first = workers.submit(() -> provisionResult(actor, address, hash));
                Future<String> second = workers.submit(() -> provisionResult(actor, address, hash));
                awaitAdvisoryWait(2);
                return List.of(first, second);
            });
            assertNotNull(attempts);
            assertEquals(java.util.Set.of("CREATED", "23505"),
                    new java.util.HashSet<>(List.of(awaitResult(attempts.get(0)), awaitResult(attempts.get(1)))));
        }
        verifyProvisionedMember(address, actor);
    }

    private void verifyIndependentHttpProvisioning(UUID systemActor, UUID orgActor) throws Exception {
        MockHttpSession first = login("SYSTEM_ADMIN");
        MockHttpSession second = login("ORG_ADMIN");
        assertFalse(first.getId().equals(second.getId()));
        assertFalse(persistentId(first).equals(persistentId(second)));
        String left = "http-concurrent-left@example.invalid";
        String right = "http-concurrent-right@example.invalid";
        assertEquals(List.of(201, 201), raceProvisioning(first, left, second, right));
        verifyProvisionedMember(left, systemActor);
        verifyProvisionedMember(right, orgActor);
        String duplicate = "http-concurrent-duplicate@example.invalid";
        assertEquals(List.of(201, 409), raceProvisioning(first, duplicate, second, duplicate));
        UUID creator = fixtures.queryForObject("SELECT created_by_user_id FROM public.users WHERE email=?",
                UUID.class, duplicate);
        assertTrue(systemActor.equals(creator) || orgActor.equals(creator));
        verifyProvisionedMember(duplicate, creator);
        assertEquals(1, fixtures.queryForObject("SELECT count(*) FROM public.users WHERE email=?",
                Integer.class, duplicate));
        mvc.perform(get(SECTIONS).session(second)).andExpect(status().isOk());
        mvc.perform(get(ROOT + DENIALS).session(first)).andExpect(status().isOk());
    }

    private List<Integer> raceProvisioning(MockHttpSession first, String left,
            MockHttpSession second, String right) throws Exception {
        java.util.concurrent.CyclicBarrier start = new java.util.concurrent.CyclicBarrier(2);
        java.util.concurrent.ExecutorService workers = Executors.newFixedThreadPool(2);
        try {
            Future<Integer> one = workers.submit(() -> provisionHttp(start, first, left));
            Future<Integer> two = workers.submit(() -> provisionHttp(start, second, right));
            return java.util.stream.Stream.of(awaitResult(one), awaitResult(two)).sorted().toList();
        } finally {
            workers.shutdownNow();
        }
    }

    private int provisionHttp(java.util.concurrent.CyclicBarrier start, MockHttpSession session, String address)
            throws Exception {
        start.await(CONCURRENT_WAIT_SECONDS, TimeUnit.SECONDS);
        return mvc.perform(post(PROVISION_MEMBER).session(session).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(PROVISION_BODY.replace(PROVISION_EMAIL, address)))
                .andReturn().getResponse().getStatus();
    }

    private void verifyConcurrentProvisioningAuthorityLoss(UUID administrator) throws Exception {
        String address = "c25-stale-authority@example.invalid";
        UUID actor = createActor("ORG_ADMIN", "c25-revoked-admin@example.invalid");
        MockHttpSession session = loginAddress("c25-revoked-admin@example.invalid");
        String hash = encoder.encode(PASSWORD);
        try (var workers = Executors.newSingleThreadExecutor()) {
            Future<String> pending = new TransactionTemplate(transactions).execute(status -> {
                fixtures.execute(GLOBAL_LOCK);
                Future<String> attempt = workers.submit(() -> provisionResult(actor, address, hash));
                awaitAdvisoryWait();
                assertEquals(1, fixtures.update("""
                        UPDATE public.security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id=?
                        WHERE user_id=? AND revoked_at IS NULL
                        """, administrator, actor));
                return attempt;
            });
            assertEquals("42501", awaitResult(pending));
        }
        assertEquals(0, fixtures.queryForObject("SELECT count(*) FROM public.users WHERE email=?",
                Integer.class, address));
        mvc.perform(post(PROVISION_MEMBER).session(session)
                .with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(PROVISION_BODY.replace(PROVISION_EMAIL, address))).andExpect(status().isForbidden());
    }

    private void verifySetupWorkspace(MockHttpSession manager, MockHttpSession system, String resource)
            throws Exception {
        mvc.perform(get(resource + "/setup-context").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.canEdit").value(true))
                .andExpect(jsonPath("$.canAppointPm").value(false))
                .andExpect(jsonPath("$.canManage").value(false));
        mvc.perform(get(resource + "/setup-context").session(system)).andExpect(status().isForbidden());
        mvc.perform(get(resource + "/setup-options").param("kind", "PM").session(manager))
                .andExpect(status().isForbidden());
        mvc.perform(get(resource + "/setup-options").param("kind", "bad").session(manager))
                .andExpect(status().isBadRequest());
        MockHttpSession admin = login("ORG_ADMIN");
        mvc.perform(get(resource + "/setup-context").session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$.canAppointPm").value(true))
                .andExpect(jsonPath("$.canEdit").value(false));
        mvc.perform(get(resource).session(admin)).andExpect(status().isForbidden());
        mvc.perform(get(resource + "/setup-options").param("kind", "PM").param("query", "Project")
                .session(admin)).andExpect(status().isOk()).andExpect(jsonPath("$.items").isArray());
        String dashboard = "/api/project-portfolio/dashboard";
        mvc.perform(get(dashboard)).andExpect(status().isUnauthorized());
        mvc.perform(get(dashboard).session(manager).param("limit", "51")).andExpect(status().isBadRequest());
        mvc.perform(get(dashboard).session(manager).param("offset", "-1")).andExpect(status().isBadRequest());
        mvc.perform(get(dashboard).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.projects").isArray()).andExpect(jsonPath("$.calendar").isArray())
                .andExpect(jsonPath("$.myReviews").isNumber()).andExpect(jsonPath("$.unread").isNumber())
                .andExpect(org.springframework.test.web.servlet.result.MockMvcResultMatchers.header()
                        .string("Cache-Control", "no-store"));
        mvc.perform(get("/api/project-portfolio").param("query", "HTTP draft example").session(admin))
                .andExpect(status().isOk()).andExpect(jsonPath("$[0].name").value("HTTP draft example"));
    }

    private void verifyProtectedDraftHttp(MockHttpSession system) throws Exception {
        String address = "b4-draft-manager@example.invalid";
        createActor("PROJECT_MANAGER", address);
        MockHttpSession manager = loginAddress(address);
        String path = "/api/projects";
        String body = "{\"name\":\"HTTP draft example\"}";
        mvc.perform(post(path).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isUnauthorized());
        mvc.perform(post(path).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path).session(manager).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isCreated()).andExpect(jsonPath("$.version").value(0));
        UUID id = fixtures.queryForObject("SELECT project_id FROM public.projects WHERE name=?",
                UUID.class, "HTTP draft example");
        assertNotNull(id);
        mvc.perform(post(path).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(body.replace("HTTP draft example", "http  draft example")))
                .andExpect(status().isConflict()).andExpect(jsonPath("$.code").value("PROJECT_NAME_EXISTS"));
        assertEquals(1, fixtures.queryForObject("SELECT count(*) FROM public.projects WHERE name=?",
                Integer.class, "HTTP draft example"));
        String resource = path + "/" + id;
        mvc.perform(get(resource).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.name").value("HTTP draft example"));
        mvc.perform(get(resource).session(system)).andExpect(status().isForbidden());
        verifySetupWorkspace(manager, system, resource);
        mvc.perform(get(resource + "/readiness")).andExpect(status().isUnauthorized());
        mvc.perform(get(resource + "/readiness").session(system)).andExpect(status().isForbidden());
        mvc.perform(get(resource + "/readiness").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.ready").value(false)).andExpect(jsonPath("$.version").value(0));
        mvc.perform(post(resource + "/finalize").session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":0}")).andExpect(status().isForbidden());
        String update = "{\"version\":0,\"name\":\"HTTP draft revised\",\"startDate\":\"2027-01-01\"}";
        mvc.perform(put(resource + "/setup").session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(update))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(1));
        mvc.perform(put(resource + "/setup").session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(update)).andExpect(status().isConflict());
        String schedule = resource + "/schedule";
        mvc.perform(get(schedule).session(system)).andExpect(status().isForbidden());
        mvc.perform(get(schedule).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.version").value(1)).andExpect(jsonPath("$.items.length()").value(0));
        String objective = "{\"version\":1,\"kind\":\"OBJECTIVE\",\"title\":\"Objective\",\"completed\":false}";
        mvc.perform(put(schedule).session(manager).contentType(MediaType.APPLICATION_JSON).content(objective))
                .andExpect(status().isForbidden());
        mvc.perform(put(schedule).session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(objective))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(2))
                .andExpect(jsonPath("$.items[0].title").value("Objective"));
        mvc.perform(put(schedule).session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(objective)).andExpect(status().isConflict());
        String criteria = resource + "/criteria";
        String criterion = """
                {"version":2,"title":"Criterion","measurement":"Measured result","evidenceRequirement":"Report"}
                """;
        mvc.perform(get(criteria).session(system)).andExpect(status().isForbidden());
        mvc.perform(get(criteria).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.items.length()").value(0));
        mvc.perform(put(criteria).session(manager).contentType(MediaType.APPLICATION_JSON).content(criterion))
                .andExpect(status().isForbidden());
        mvc.perform(put(criteria).session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(criterion))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(3))
                .andExpect(jsonPath("$.items[0].revision").value(1))
                .andExpect(jsonPath("$.items[0].agreementStatus").value("PENDING"))
                .andExpect(jsonPath("$.items[0].verificationStatus").value("PENDING"));
        mvc.perform(put(criteria).session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(criterion)).andExpect(status().isConflict());
        mvc.perform(post(resource + "/archive-draft").session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content("{\"version\":3,\"reason\":\"Test archive\"}"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(4));
        assertEquals(5, fixtures.queryForObject(
                "SELECT count(*) FROM public.project_draft_history WHERE project_id=?", Integer.class, id));
    }

    private void verifyInitialAppointmentHttp(MockHttpSession system, UUID administrator, UUID systemActor)
            throws Exception {
        String creatorAddress = "b4-appointment-creator@example.invalid";
        String managerAddress = "b4-appointed-manager@example.invalid";
        UUID creatorId = createActor("PROJECT_MANAGER", creatorAddress);
        UUID managerId = createActor("PROJECT_MANAGER", managerAddress);
        MockHttpSession creator = loginAddress(creatorAddress);
        MockHttpSession manager = loginAddress(managerAddress);
        String adminAddress = fixtures.queryForObject("SELECT email FROM public.users WHERE user_id=?",
                String.class, administrator);
        MockHttpSession admin = loginAddress(adminAddress);
        mvc.perform(post("/api/projects").session(creator).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content("{\"name\":\"HTTP appointment example\"}"))
                .andExpect(status().isCreated());
        UUID project = fixtures.queryForObject("SELECT project_id FROM public.projects WHERE name=?",
                UUID.class, "HTTP appointment example");
        assertNotNull(project);
        String resource = "/api/projects/" + project;
        String path = resource + "/appointments/project-manager";
        String body = "{\"version\":0,\"targetId\":\"" + managerId + "\",\"reason\":\"Initial\"}";
        mvc.perform(post(path).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path).session(admin).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(1));
        mvc.perform(get(resource).session(creator)).andExpect(status().isForbidden());
        mvc.perform(get(resource).session(manager)).andExpect(status().isOk());
        mvc.perform(post(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isConflict());
        verifyAcceptanceHttp(system, admin, manager, creator, administrator, project);
        verifyCriterionWithdrawalHttp(admin, manager, managerId);
        verifyManagerReplacementHttp(system, admin, manager, creator, project, creatorId);
        verifyPadReplacementHttp(system, admin, creator, project, creatorId);
        verifyManagementAlternateHttp(system, admin, creator, project);
        verifyEmergencySuccessionHttp(system, admin, creator, project, systemActor);
        verifyTeamChangeHttp(system, admin, creator, project);
        verifyPadDeliveryReplacementHttp(system, admin, creator, administrator, systemActor, project);
        verifyDeliveryHttp(creator, system, project);
        verifyNotificationHttp(creator, system, project);
        verifyCollaborationHttp(creator, system, project);
        verifyCancellationHttp(system, admin, creator, project);
    }

    private void verifyCriterionWithdrawalHttp(MockHttpSession admin, MockHttpSession manager, UUID managerId)
            throws Exception {
        mvc.perform(post("/api/projects").session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"name\":\"Criterion withdrawal example\"}")).andExpect(status().isCreated());
        UUID project = fixtures.queryForObject("SELECT project_id FROM public.projects WHERE name=?",
                UUID.class, "Criterion withdrawal example");
        assertNotNull(project);
        String resource = "/api/projects/" + project;
        String criteria = resource + "/criteria";
        mvc.perform(post(resource + "/appointments/project-manager").session(admin).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(relationshipBody(0, managerId)))
                .andExpect(status().isOk());
        String address = "withdrawal-recipient@example.invalid";
        UUID recipientId = createActor("MEMBER", address);
        MockHttpSession recipient = loginAddress(address);
        mvc.perform(put(criteria).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("""
                        {"version":1,"title":"Withdrawable","measurement":"Measured","evidenceRequirement":"Report"}
                        """)).andExpect(status().isOk());
        UUID criterion = fixtures.queryForObject(
                "SELECT criterion_id FROM public.project_acceptance_criteria WHERE project_id=?", UUID.class, project);
        assertNotNull(criterion);
        mvc.perform(put(resource + "/acceptance-recipient").session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(relationshipBody(2, recipientId)))
                .andExpect(status().isOk());
        mvc.perform(post(criteria + "/" + criterion + "/agreement").session(recipient).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(decisionBody(3, 1)))
                .andExpect(status().isOk()).andExpect(jsonPath("$.items[0].agreementStatus").value("AGREED"));
        verifyWithdrawalCommand(manager, recipient, resource, criterion);
    }

    private void verifyWithdrawalCommand(MockHttpSession manager, MockHttpSession recipient, String resource,
            UUID criterion) throws Exception {
        String remove = resource + "/criteria/" + criterion + "/remove";
        String body = "{\"version\":4,\"reason\":\"Superseded requirement\"}";
        mvc.perform(post(remove).session(recipient).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(remove).session(manager).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(remove).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(body.replace("4", "3"))).andExpect(status().isConflict());
        mvc.perform(post(remove).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(5))
                .andExpect(jsonPath("$.items.length()").value(0));
        mvc.perform(get(resource + "/criteria").session(recipient)).andExpect(status().isOk())
                .andExpect(jsonPath("$.items.length()").value(0));
        assertEquals("Superseded requirement", fixtures.queryForObject(
                "SELECT withdrawal_reason FROM public.project_acceptance_criteria WHERE criterion_id=?",
                String.class, criterion));
        assertEquals(1, fixtures.queryForObject(
                "SELECT count(*) FROM public.project_acceptance_decision_history WHERE criterion_id=?",
                Integer.class, criterion));
        assertTrue(mvc.perform(get(resource + "/readiness").session(manager)).andExpect(status().isOk())
                .andReturn().getResponse().getContentAsString().contains("ACCEPTANCE_CRITERION_REQUIRED"));
    }

    private void verifyManagerReplacementHttp(MockHttpSession system, MockHttpSession admin,
            MockHttpSession manager, MockHttpSession creator, UUID project, UUID replacement) throws Exception {
        String resource = "/api/projects/" + project;
        String path = resource + "/appointments/project-manager/replace";
        long version = publicationVersion(project);
        String body = relationshipBody(version, replacement);
        mvc.perform(post(path).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isUnauthorized());
        mvc.perform(post(path).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path).session(admin).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(body.substring(0, body.length() - 1) + ",\"actorUserId\":\"" + replacement + "\"}"))
                .andExpect(status().isBadRequest());
        assertEquals(version, publicationVersion(project));
        mvc.perform(post(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(version + 1));
        mvc.perform(post(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isConflict());
        mvc.perform(get(resource + "/operational").session(manager)).andExpect(status().isForbidden());
        mvc.perform(get(resource + "/operational").session(creator)).andExpect(status().isOk())
                .andExpect(jsonPath("$.projectManagerUserId").value(replacement.toString()))
                .andExpect(jsonPath("$.version").value(version + 1));
    }

    private void verifyPadReplacementHttp(MockHttpSession system, MockHttpSession admin,
            MockHttpSession projectManager, UUID project, UUID conflicting) throws Exception {
        String path = "/api/projects/" + project + "/appointments/pad-manager";
        String replace = path + "/replace";
        UUID previous = fixtures.queryForObject("""
                SELECT assignment_id FROM public.project_management_assignments
                WHERE operational_function_code='PROJECT_ASSURANCE_DELIVERY'
                AND assignment_type='PERMANENT' AND ended_at IS NULL
                """, UUID.class);
        UUID previousUser = fixtures.queryForObject("""
                SELECT user_id FROM public.project_management_assignments WHERE assignment_id=?
                """, UUID.class, previous);
        UUID candidate = createActor("MEMBER", "b5-pad-replacement@example.invalid", "PAD_MANAGER");
        long version = publicationVersion(project);
        String body = padReplacementBody(version, previous, candidate);
        mvc.perform(get(path)).andExpect(status().isUnauthorized());
        mvc.perform(get(path).session(system)).andExpect(status().isForbidden());
        mvc.perform(get(path).session(projectManager)).andExpect(status().isForbidden());
        mvc.perform(get(path).session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$.assignmentId").value(previous.toString()))
                .andExpect(jsonPath("$.version").value(version));
        mvc.perform(post(replace).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isUnauthorized());
        mvc.perform(post(replace).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(replace).session(admin).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(replace).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(relationshipBody(version, candidate))).andExpect(status().isBadRequest());
        mvc.perform(post(replace).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(padReplacementBody(version, previous, conflicting))).andExpect(status().isConflict());
        assertEquals(version, publicationVersion(project));
        mvc.perform(post(replace).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(version + 1));
        mvc.perform(get(path).session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$.userId").value(candidate.toString()));
        mvc.perform(post(replace).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(padReplacementBody(version + 1, previous, previousUser))).andExpect(status().isConflict());
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT NOT public.epms_project_pad_has_authority(?,section_id,'PROJECT_PAD_OVERSIGHT_READ')
                 AND public.epms_project_pad_has_authority(?,section_id,'PROJECT_PAD_OVERSIGHT_READ')
                FROM public.project_management_assignments WHERE assignment_id=?
                """, Boolean.class, previousUser, candidate, previous)));
    }

    private void verifyManagementAlternateHttp(MockHttpSession system, MockHttpSession admin,
            MockHttpSession manager, UUID project) throws Exception {
        String path = "/api/projects/" + project + "/management-alternates/PAD";
        UUID incumbent = fixtures.queryForObject("""
                SELECT assignment_id FROM public.project_management_assignments
                WHERE operational_function_code='PROJECT_ASSURANCE_DELIVERY'
                AND assignment_type='PERMANENT' AND ended_at IS NULL
                """, UUID.class);
        UUID candidate = createActor("MEMBER", "b5-dormant-pad@example.invalid", "PAD_MANAGER");
        long version = publicationVersion(project);
        String body = "{\"version\":" + version + ",\"incumbentAssignmentId\":\"" + incumbent
                + "\",\"priority\":1,\"targetId\":\"" + candidate + "\",\"reason\":\"Emergency preparation\"}";
        mvc.perform(get(path)).andExpect(status().isUnauthorized());
        mvc.perform(get(path).session(system)).andExpect(status().isForbidden());
        mvc.perform(get(path).session(manager)).andExpect(status().isForbidden());
        mvc.perform(get(path).session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$.incumbentAssignmentId").value(incumbent.toString()));
        mvc.perform(post(path + "/designate").session(admin).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path + "/designate").session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(body)).andExpect(status().isForbidden());
        mvc.perform(post(path + "/designate").session(admin).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(body)).andExpect(status().isOk())
                .andExpect(jsonPath("$.alternates[0].userId").value(candidate.toString()))
                .andExpect(jsonPath("$.alternates[0].eligible").value(true));
        mvc.perform(post(path + "/designate").session(admin).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(body)).andExpect(status().isConflict());
        UUID slot = fixtures.queryForObject("""
                SELECT assignment_id FROM public.project_management_assignments
                WHERE user_id=? AND ended_at IS NULL AND assignment_type='ALTERNATE'
                """, UUID.class, candidate);
        String removal = "{\"version\":" + (version + 1) + ",\"incumbentAssignmentId\":\"" + incumbent
                + "\",\"priority\":1,\"alternateAssignmentId\":\"" + slot + "\",\"reason\":\"Withdraw\"}";
        mvc.perform(post(path + "/remove").session(admin).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(removal)).andExpect(status().isOk())
                .andExpect(jsonPath("$.alternates").isEmpty());
        assertEquals(version + 2, publicationVersion(project));
    }

    private static String padReplacementBody(long version, UUID previous, UUID candidate) {
        String body = relationshipBody(version, candidate);
        return body.substring(0, body.length() - 1) + ",\"expectedAssignmentId\":\"" + previous + "\"}";
    }

    private MockHttpSession allocateHttpDelivery(MockHttpSession system, MockHttpSession admin,
            UUID administrator, String resource, UUID project) throws Exception {
        String padAddress = "pad-governance@example.invalid";
        UUID duplicate = createActor("MEMBER", "b4-criteria-pad@example.invalid", "PAD_MANAGER");
        mvc.perform(post(resource + "/appointments/pad-manager").session(admin).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(relationshipBody(1, duplicate)))
                .andExpect(status().isConflict()).andExpect(jsonPath("$.detail").value(CONFLICT));
        assertEquals(1L, fixtures.queryForObject("SELECT version FROM public.projects WHERE project_id=?",
                Long.class, project));
        UUID systemActor = fixtures.queryForObject("SELECT user_id FROM public.users WHERE email=?",
                UUID.class, email("SYSTEM_ADMIN"));
        String deliveryAddress = "b4-criteria-delivery@example.invalid";
        UUID deliveryActor = createActor("MEMBER", deliveryAddress, "PAD_TEAM_LEAD");
        String teamName = "HTTP Criteria Delivery";
        mvc.perform(post(TEAMS).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"name\":\"" + teamName + "\",\"reason\":\"Create\"}"))
                .andExpect(status().isCreated());
        UUID team = fixtures.queryForObject("SELECT team_id FROM public.teams WHERE name=?", UUID.class, teamName);
        assertNotNull(team);
        TeamCommandRepository teams = new TeamCommandRepository(restricted);
        UUID membership = teams.joinMember(systemActor, team, deliveryActor, "Join");
        teams.assignPermanent(systemActor, team, membership, "Lead");
        teams.transition(systemActor, team, "ACTIVE", "Activate");
        UUID section = fixtures.queryForObject("""
                SELECT section_id FROM public.project_organizational_sections
                WHERE operational_function_code='PROJECT_ASSURANCE_DELIVERY'
                """, UUID.class);
        governanceCommands.classifyTeam(administrator, team, section, "DELIVERY", -1, "Classify Delivery");
        mvc.perform(post(resource + "/team-allocations").session(loginAddress(padAddress)).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(relationshipBody(1, team)))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(2));
        return loginAddress(deliveryAddress);
    }

    private static String relationshipBody(long version, UUID target) {
        return "{\"version\":" + version + ",\"targetId\":\"" + target + "\",\"reason\":\"Acceptance\"}";
    }

    private static String decisionBody(long version, long revision) {
        return "{\"version\":" + version + ",\"criterionRevision\":" + revision
                + ",\"approved\":true,\"reason\":\"Criterion acceptance\"}";
    }

    private void verifyAcceptanceHttp(MockHttpSession system, MockHttpSession admin, MockHttpSession manager,
            MockHttpSession formerCreator, UUID administrator, UUID project) throws Exception {
        String resource = "/api/projects/" + project;
        MockHttpSession delivery = allocateHttpDelivery(system, admin, administrator, resource, project);
        String recipientAddress = "b4-criteria-recipient@example.invalid";
        UUID recipientId = createActor("MEMBER", recipientAddress);
        MockHttpSession recipient = loginAddress(recipientAddress);
        String criteria = resource + "/criteria";
        mvc.perform(put(criteria).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("""
                        {"version":2,"title":"Criterion","measurement":"Measured","evidenceRequirement":"Report"}
                        """))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(3));
        UUID criterion = fixtures.queryForObject("SELECT criterion_id FROM public.project_acceptance_criteria WHERE project_id=?",
                UUID.class, project);
        assertNotNull(criterion);
        String designation = resource + "/acceptance-recipient";
        String body = relationshipBody(3, recipientId);
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject(
                "SELECT public.epms_employee_initial_access_restricted(?)", Boolean.class, recipientId)));
        mvc.perform(get(criteria).session(recipient)).andExpect(status().isForbidden());
        mvc.perform(put(designation).session(formerCreator).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(put(designation).session(manager).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(put(designation).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(4))
                .andExpect(jsonPath("$.recipientUserId").value(recipientId.toString()));
        assertFalse(Boolean.TRUE.equals(fixtures.queryForObject(
                "SELECT public.epms_employee_initial_access_restricted(?)", Boolean.class, recipientId)));
        mvc.perform(get(criteria).session(recipient)).andExpect(status().isOk())
                .andExpect(jsonPath("$.items[0].agreementStatus").value("PENDING"));
        mvc.perform(get(resource + "/setup-context").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.recipientName").isNotEmpty());
        verifyHttpCriterionDecisions(manager, recipient, delivery, criteria, criterion);
        verifyScheduleRemovalHttp(manager, formerCreator, resource, project);
        verifyFinalizationHttp(system, manager, formerCreator, delivery, administrator, project, criterion);
    }

    private void verifyHttpCriterionDecisions(MockHttpSession manager, MockHttpSession recipient,
            MockHttpSession delivery, String criteria, UUID criterion) throws Exception {
        String agreement = criteria + "/" + criterion + "/agreement";
        String verification = criteria + "/" + criterion + "/verification";
        mvc.perform(post(agreement).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(decisionBody(4, 1))).andExpect(status().isForbidden());
        mvc.perform(post(agreement).session(recipient).contentType(MediaType.APPLICATION_JSON)
                .content(decisionBody(4, 1))).andExpect(status().isForbidden());
        mvc.perform(post(agreement).session(recipient).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(decisionBody(4, 1))).andExpect(status().isOk())
                .andExpect(jsonPath("$.version").value(5)).andExpect(jsonPath("$.items[0].agreementStatus").value("AGREED"));
        mvc.perform(post(verification).session(recipient).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(decisionBody(5, 1))).andExpect(status().isForbidden());
        mvc.perform(post(verification).session(delivery).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(decisionBody(4, 1))).andExpect(status().isConflict());
        mvc.perform(post(verification).session(delivery).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(decisionBody(5, 1))).andExpect(status().isOk())
                .andExpect(jsonPath("$.version").value(6)).andExpect(jsonPath("$.items[0].verificationStatus").value("VERIFIED"));
        verifyHttpRecipientRoleRestoration(manager, criteria, criterion);
        String revised = """
                {"version":6,"criterionId":"%s","title":"Criterion","measurement":"Revised","evidenceRequirement":"Report"}
                """.formatted(criterion);
        mvc.perform(put(criteria).session(recipient).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(revised))
                .andExpect(status().isForbidden());
        mvc.perform(put(criteria).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(revised))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(7))
                .andExpect(jsonPath("$.items[0].revision").value(2))
                .andExpect(jsonPath("$.items[0].agreementStatus").value("PENDING"))
                .andExpect(jsonPath("$.items[0].verificationStatus").value("PENDING"));
        mvc.perform(post(agreement).session(recipient).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(decisionBody(7, 1))).andExpect(status().isConflict());
    }

    private void verifyHttpRecipientRoleRestoration(MockHttpSession manager, String criteria, UUID criterion)
            throws Exception {
        UUID recipient = fixtures.queryForObject("""
                SELECT r.recipient_user_id FROM public.project_acceptance_recipient_history r
                JOIN public.project_acceptance_criteria c ON c.project_id=r.project_id
                WHERE c.criterion_id=? ORDER BY r.project_version DESC LIMIT 1
                """, UUID.class, criterion);
        UUID actor = fixtures.queryForObject("""
                SELECT u.user_id FROM public.users u JOIN public.security_user_roles a ON a.user_id=u.user_id
                JOIN public.security_roles r ON r.role_id=a.role_id WHERE r.code='SYSTEM_ADMIN'
                AND a.revoked_at IS NULL AND u.is_active AND NOT u.is_archived ORDER BY u.user_id LIMIT 1
                """, UUID.class);
        assertNotNull(actor);
        assertEquals(1, fixtures.update("""
                UPDATE public.security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id=?
                WHERE user_id=? AND revoked_at IS NULL AND role_id=(
                 SELECT role_id FROM public.security_roles WHERE code='MEMBER')
                """, actor, recipient));
        mvc.perform(get(criteria).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.items[0].agreementStatus").value("PENDING"))
                .andExpect(jsonPath("$.items[0].verificationStatus").value("PENDING"));
        assertEquals(1, fixtures.update("""
                INSERT INTO public.security_user_roles(user_id,role_id,granted_by_user_id)
                SELECT ?,role_id,? FROM public.security_roles WHERE code='MEMBER'
                """, recipient, actor));
        mvc.perform(get(criteria).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.version").value(6))
                .andExpect(jsonPath("$.items[0].agreementStatus").value("PENDING"))
                .andExpect(jsonPath("$.items[0].verificationStatus").value("PENDING"));
    }

    private void verifyScheduleRemovalHttp(MockHttpSession manager, MockHttpSession formerCreator,
            String resource, UUID project) throws Exception {
        String schedule = resource + "/schedule";
        mvc.perform(put(schedule).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("""
                        {"version":7,"kind":"OBJECTIVE","title":"Objective","completed":false}
                        """)).andExpect(status().isOk()).andExpect(jsonPath("$.version").value(8));
        mvc.perform(put(schedule).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("""
                        {"version":8,"kind":"MILESTONE","title":"Milestone","completed":false,"dueDate":"2027-04-01"}
                        """)).andExpect(status().isOk()).andExpect(jsonPath("$.version").value(9));
        UUID objective = fixtures.queryForObject("""
                SELECT item_id FROM public.project_schedule_items WHERE project_id=? AND kind='OBJECTIVE'
                """, UUID.class, project);
        UUID milestone = fixtures.queryForObject("""
                SELECT item_id FROM public.project_schedule_items WHERE project_id=? AND kind='MILESTONE'
                """, UUID.class, project);
        String remove = schedule + "/" + objective + "/remove";
        String body = "{\"version\":9,\"reason\":\"Remove objective\"}";
        mvc.perform(post(remove).session(formerCreator).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(remove).session(manager).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(remove).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(10))
                .andExpect(jsonPath("$.items.length()").value(1));
        mvc.perform(post(remove).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isConflict());
        mvc.perform(post(schedule + "/" + milestone + "/remove").session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content("{\"version\":10,\"reason\":\"Remove milestone\"}"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(11));
        mvc.perform(get(schedule).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.items.length()").value(0));
        assertEquals(2, fixtures.queryForObject("""
                SELECT count(*) FROM public.project_schedule_items WHERE project_id=? AND removed_at IS NOT NULL
                """, Integer.class, project));
    }

    private long publicationVersion(UUID project) {
        return fixtures.queryForObject("SELECT version FROM public.projects WHERE project_id=?", Long.class, project);
    }

    private void allocateFinalizationTeamHttp(MockHttpSession manager, MockHttpSession pad, UUID administrator,
            UUID project, String function, String teamName) throws Exception {
        allocatePublicationTeam(manager, pad, administrator, project, function, teamName,
                "publication-" + function.toLowerCase(java.util.Locale.ROOT) + "@example.invalid");
    }

    private void allocatePublicationTeam(MockHttpSession manager, MockHttpSession pad, UUID administrator,
            UUID project, String function, String teamName, String leadAddress) throws Exception {
        UUID systemActor = fixtures.queryForObject("SELECT user_id FROM public.users WHERE email=?",
                UUID.class, email("SYSTEM_ADMIN"));
        UUID lead = createActor("MEMBER", leadAddress,
                "DEVELOPMENT".equals(function) ? "TEAM_LEAD" : "PAD_TEAM_LEAD");
        TeamCommandRepository teams = new TeamCommandRepository(restricted);
        UUID team = teams.create(systemActor, teamName, null, false, "Create publication Team");
        UUID membership = teams.joinMember(systemActor, team, lead, "Join publication Team");
        teams.assignPermanent(systemActor, team, membership, "Appoint lead");
        teams.transition(systemActor, team, "ACTIVE", "Activate publication Team");
        boolean development = "DEVELOPMENT".equals(function);
        UUID section = fixtures.queryForObject("""
                SELECT section_id FROM public.project_organizational_sections WHERE operational_function_code=?
                """, UUID.class, development ? "PROJECT_MANAGEMENT" : "PROJECT_ASSURANCE_DELIVERY");
        governanceCommands.classifyTeam(administrator, team, section, function, -1, "Classify publication Team");
        long version = publicationVersion(project);
        mvc.perform(post("/api/projects/" + project + "/team-allocations").session(development ? manager : pad).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(relationshipBody(version, team)))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(version + 1));
    }

    private void prepareFinalizationHttp(MockHttpSession manager, MockHttpSession delivery, UUID administrator,
            UUID project, UUID criterion) throws Exception {
        String resource = "/api/projects/" + project;
        mvc.perform(put(resource + "/setup").session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("""
                        {"version":11,"name":"HTTP appointment example","description":"Ready for publication",
                         "startDate":"2027-03-01","endDate":"2027-04-30"}
                        """)).andExpect(status().isOk()).andExpect(jsonPath("$.version").value(12));
        mvc.perform(put(resource + "/schedule").session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("""
                        {"version":12,"kind":"OBJECTIVE","title":"Publication objective","completed":false}
                        """)).andExpect(status().isOk()).andExpect(jsonPath("$.version").value(13));
        MockHttpSession pad = loginAddress("pad-governance@example.invalid");
        allocateFinalizationTeamHttp(manager, pad, administrator, project, "DEVELOPMENT", "Publication Engineers");
        allocateFinalizationTeamHttp(manager, pad, administrator, project, "REVIEW", "Independent Publication Reviewers");
        allocateFinalizationTeamHttp(manager, pad, administrator, project, "RETURN_ASSESSMENT", "Publication Deficiency Specialists");
        allocatePublicationTeam(manager, pad, administrator, project, "REVIEW", "Secondary Compliance Assessors",
                "publication-secondary-review@example.invalid");
        long version = publicationVersion(project);
        MockHttpSession recipient = loginAddress("b4-criteria-recipient@example.invalid");
        String criteria = resource + "/criteria/" + criterion;
        mvc.perform(post(criteria + "/agreement").session(recipient).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(decisionBody(version, 2)))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(version + 1));
        mvc.perform(post(criteria + "/verification").session(delivery).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(decisionBody(version + 1, 2)))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(version + 2));
    }

    private void verifyFinalizationHttp(MockHttpSession system, MockHttpSession manager, MockHttpSession formerCreator,
            MockHttpSession delivery, UUID administrator, UUID project, UUID criterion) throws Exception {
        String resource = "/api/projects/" + project;
        String readiness = resource + "/readiness";
        String finalizePath = resource + "/finalize";
        mvc.perform(get(readiness).session(formerCreator)).andExpect(status().isForbidden());
        mvc.perform(get(readiness).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.ready").value(false)).andExpect(jsonPath("$.version").value(11));
        mvc.perform(post(finalizePath).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":11}")).andExpect(status().isConflict());
        assertEquals(11L, publicationVersion(project));
        prepareFinalizationHttp(manager, delivery, administrator, project, criterion);
        long beforeEvidence = publicationVersion(project);
        String evidencePath = resource + "/criteria/" + criterion + "/external-evidence";
        String evidenceBody = """
                {"version":%d,"criterionRevision":2,"externalRecipient":"External customer",
                 "evidenceReference":"Document reference"}
                """.formatted(beforeEvidence);
        mvc.perform(post(evidencePath).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(evidenceBody)).andExpect(status().isForbidden());
        mvc.perform(post(evidencePath).session(delivery).contentType(MediaType.APPLICATION_JSON)
                .content(evidenceBody)).andExpect(status().isForbidden());
        mvc.perform(post(evidencePath).session(delivery).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(evidenceBody)).andExpect(status().isOk())
                .andExpect(jsonPath("$.version").value(beforeEvidence + 1));
        mvc.perform(post(evidencePath).session(delivery).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(evidenceBody)).andExpect(status().isConflict());
        mvc.perform(get(evidencePath).session(manager)).andExpect(status().isForbidden());
        mvc.perform(get(evidencePath).session(delivery)).andExpect(status().isOk())
                .andExpect(jsonPath("$.items[0].externalRecipient").value("External customer"))
                .andExpect(jsonPath("$.items[0].reviewStatus").value("PENDING"));
        UUID evidence = fixtures.queryForObject("""
                SELECT evidence_id FROM public.project_external_acceptance_evidence WHERE project_id=?
                """, UUID.class, project);
        String reviewPath = evidencePath + "/" + evidence + "/review";
        mvc.perform(post(reviewPath).session(delivery).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(decisionBody(beforeEvidence + 1, 2))).andExpect(status().isForbidden());
        verifyEvidenceReviewHttp(delivery, project, evidencePath, evidence, beforeEvidence + 1);
        mvc.perform(get(resource + "/operational").session(manager)).andExpect(status().isForbidden());
        long version = publicationVersion(project);
        String body = "{\"version\":" + version + "}";
        mvc.perform(get(readiness).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.ready").value(true)).andExpect(jsonPath("$.blockers.length()").value(0))
                .andExpect(jsonPath("$.version").value(version));
        assertEquals(version, publicationVersion(project));
        mvc.perform(post(finalizePath).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isUnauthorized());
        mvc.perform(post(finalizePath).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(finalizePath).session(formerCreator).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(finalizePath).session(manager).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(finalizePath).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":" + (version - 1) + "}")).andExpect(status().isConflict());
        mvc.perform(post(finalizePath).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":" + version + ",\"actorUserId\":\"" + administrator + "\"}"))
                .andExpect(status().isBadRequest());
        mvc.perform(post(finalizePath).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isOk()).andExpect(jsonPath("$.setupStatus").value("FINALIZED"))
                .andExpect(jsonPath("$.lifecycleStatus").value("PLANNED"))
                .andExpect(jsonPath("$.readiness.ready").value(true)).andExpect(jsonPath("$.version").value(version + 1));
        mvc.perform(post(finalizePath).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":" + (version + 1) + "}")).andExpect(status().isConflict());
        assertEquals(1, fixtures.queryForObject("SELECT count(*) FROM public.project_finalization_history WHERE project_id=?",
                Integer.class, project));
        verifyTaskCommandsHttp(system, manager, project);
        verifyLifecycleHttp(system, manager, formerCreator, project);
        version = publicationVersion(project) - 1;
        mvc.perform(get(resource + "/schedule").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.version").value(version + 1));
        UUID objective = fixtures.queryForObject("""
                SELECT item_id FROM public.project_schedule_items WHERE project_id=? AND kind='OBJECTIVE'
                AND removed_at IS NULL
                """, UUID.class, project);
        mvc.perform(post(resource + "/schedule/" + objective + "/remove").session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":" + (version + 1) + ",\"reason\":\"Operational removal\"}"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(version + 2));
        mvc.perform(get(resource + "/operational").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.lifecycleStatus").value("IN_PROGRESS"));
        mvc.perform(get(resource + "/operational").session(formerCreator)).andExpect(status().isForbidden());
        mvc.perform(post(evidencePath).session(delivery).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("""
                        {"version":%d,"criterionRevision":2,"externalRecipient":"External customer",
                         "evidenceReference":"Operational reference"}
                        """.formatted(version + 2)))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(version + 3));
    }

    private static String lifecycleReason(long version) {
        return "{\"version\":" + version + ",\"reason\":\"Lifecycle acceptance\"}";
    }

    private static String lifecycleCatalogReason(long version) {
        return "{\"version\":" + version + ",\"reasonCode\":\"OTHER\",\"reason\":\"Lifecycle acceptance\"}";
    }

    private void verifyTaskCommandsHttp(MockHttpSession system, MockHttpSession manager, UUID project)
            throws Exception {
        UUID participation = fixtures.queryForObject("""
                SELECT participation_id FROM public.project_team_participations
                WHERE project_id=? AND team_function_code='DEVELOPMENT' AND ended_at IS NULL
                """, UUID.class, project);
        assertNotNull(participation);
        MockHttpSession lead = loginAddress("publication-development@example.invalid");
        String path = "/api/projects/" + project + "/tasks";
        String body = """
                {"participationId":"%s","title":"HTTP Task one","startDate":"2027-03-01","dueDate":"2027-03-31"}
                """.formatted(participation);
        mvc.perform(post(path).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isUnauthorized());
        mvc.perform(post(path).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path).session(manager).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(body.replace("}", ",\"actorUserId\":\"" + UUID.randomUUID() + "\"}")))
                .andExpect(status().isBadRequest());
        mvc.perform(post(path).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isCreated()).andExpect(jsonPath("$.priority_code").value("MEDIUM"));
        UUID task = fixtures.queryForObject("SELECT task_id FROM public.tasks WHERE project_id=? AND title=?",
                UUID.class, project, "HTTP Task one");
        assertNotNull(task);
        mvc.perform(post(path).session(lead).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(body.replace("HTTP Task one", SECOND_TASK_TITLE).replace("2027-03-01", "2027-03-02")))
                .andExpect(status().isCreated());
        UUID prerequisite = fixtures.queryForObject("SELECT task_id FROM public.tasks WHERE project_id=? AND title=?",
                UUID.class, project, SECOND_TASK_TITLE);
        assertNotNull(prerequisite);
        verifyTaskDefinitionHttp(manager, system, path, task);
        verifyTaskAssignmentHttp(manager, lead, system, path, task, prerequisite);
        verifyTaskReassignmentHttp(manager, project, path, task);
        verifyTaskReviewerHttp(lead, manager, system, path, participation);
        verifyTaskSupportingHttp(manager, system, project, task);
        verifyTaskReportingHttp(manager, system, path);
        verifyTaskLifecycleHttp(manager, system, path, task, prerequisite);
        verifyTaskBoardHttp(manager, system, path, task);
        verifyLabelHttp(manager, lead, system, project, path, body);
    }

    private void verifyLabelHttp(MockHttpSession manager, MockHttpSession lead, MockHttpSession outsider,
            UUID project, String tasks, String taskBody) throws Exception {
        String catalog = "/api/projects/" + project + "/labels";
        String body = "{\"name\":\"Backend category\",\"colorHex\":\"#AABBCC\"}";
        mvc.perform(post(catalog).session(lead).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(catalog).session(manager).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(catalog).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isCreated()).andExpect(jsonPath("$.version").value(0));
        mvc.perform(post(catalog).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"name\":\"Invalid color fixture\",\"colorHex\":\"red\"}"))
                .andExpect(status().isBadRequest());
        UUID label = fixtures.queryForObject("SELECT label_id FROM public.labels WHERE project_id=? AND name=?",
                UUID.class, project, "Backend category");
        assertNotNull(label);
        mvc.perform(get(catalog).session(lead)).andExpect(status().isOk());
        mvc.perform(get(catalog).session(outsider)).andExpect(status().isForbidden());
        mvc.perform(post(catalog).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isConflict());
        mvc.perform(put(catalog + "/" + label).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":0,\"name\":\"Backend category\",\"description\":\"Updated\"}"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(1));
        mvc.perform(put(catalog + "/" + label).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":0,\"name\":\"Backend category\"}"))
                .andExpect(status().isConflict());
        String title = "Label HTTP fixture";
        mvc.perform(post(tasks).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(taskBody.replace("HTTP Task one", title))).andExpect(status().isCreated());
        UUID task = fixtures.queryForObject("SELECT task_id FROM public.tasks WHERE project_id=? AND title=?",
                UUID.class, project, title);
        assertNotNull(task);
        String path = tasks + "/" + task + "/labels";
        String assignment = path + "/" + label;
        String version = "{\"version\":0}";
        mvc.perform(post(assignment).session(outsider).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(version)).andExpect(status().isForbidden());
        mvc.perform(post(assignment).session(lead).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(version)).andExpect(status().isCreated()).andExpect(jsonPath("$.task_version").value(1));
        mvc.perform(get(path).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$[0].label_id").value(label.toString()));
        mvc.perform(get(tasks + "/board").param("label", label.toString()).session(lead))
                .andExpect(status().isOk()).andExpect(jsonPath("$.total").value(1))
                .andExpect(jsonPath("$.cards[0].labels[0].label_id").value(label.toString()));
        mvc.perform(post(assignment + "/remove").session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{}")).andExpect(status().isBadRequest());
        mvc.perform(post(assignment + "/remove").session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(version)).andExpect(status().isConflict());
        mvc.perform(post(assignment + "/remove").session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":1}")).andExpect(status().isOk()).andExpect(jsonPath("$.task_version").value(2));
        mvc.perform(post(catalog + "/" + label + "/archive").session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content("{\"version\":1,\"reason\":\"Retired\"}"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.is_archived").value(true));
        postWorkflow(tasks + "/" + task + "/lifecycle", manager,
                "{\"version\":2,\"operation\":\"CANCEL\",\"reasonCode\":\"OTHER\",\"comment\":\"Close fixture\"}", 200);
        mvc.perform(post(assignment).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":3}")).andExpect(status().isConflict());
    }

    private void verifyTaskReportingHttp(MockHttpSession manager, MockHttpSession outsider, String path)
            throws Exception {
        String reports = path + "/reports";
        mvc.perform(get(reports + "/metrics").session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(reports + "/metrics").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.total").value(2)).andExpect(jsonPath("$.outstanding").value(2));
        verifyTaskSortModes(manager, path);
        String csv = mvc.perform(get(reports + "/export").session(manager)).andExpect(status().isOk())
                .andReturn().getResponse().getContentAsString();
        assertTrue(csv.startsWith("taskId,title,status,startDate,dueDate,team,visibleWorkMinutes"));
        byte[] excel = mvc.perform(get(reports + "/export/xlsx").session(manager)).andExpect(status().isOk())
                .andReturn().getResponse().getContentAsByteArray();
        try (var book = new org.apache.poi.xssf.usermodel.XSSFWorkbook(new java.io.ByteArrayInputStream(excel))) {
            assertEquals("Report Information", book.getSheetName(0));
            assertEquals("taskId", book.getSheet("Data").getRow(0).getCell(0).getStringCellValue());
            assertEquals(2, book.getSheet("Data").getLastRowNum());
        }
        byte[] pdf = mvc.perform(get(reports + "/export/pdf").session(manager)).andExpect(status().isOk())
                .andReturn().getResponse().getContentAsByteArray();
        try (var document = org.apache.pdfbox.Loader.loadPDF(pdf)) {
            assertTrue(new org.apache.pdfbox.text.PDFTextStripper().getText(document).contains("Task Report"));
        }
        for (String extension : List.of("", "/xlsx", "/pdf")) {
            mvc.perform(get(reports + "/export" + extension).session(outsider)).andExpect(status().isForbidden());
        }
    }

    private void verifyTaskSortModes(MockHttpSession manager, String path) throws Exception {
        String board = path + "/board";
        String sort = "sort";
        String title = "$.cards[0].title";
        mvc.perform(get(board).param(sort, "PRIORITY").session(manager))
                .andExpect(status().isOk()).andExpect(jsonPath("$.cards[0].priority_code").value("HIGH"));
        mvc.perform(get(board).param(sort, "DUE").session(manager))
                .andExpect(status().isOk()).andExpect(jsonPath(title).value(SECOND_TASK_TITLE));
        mvc.perform(get(board).param(sort, "START").session(manager))
                .andExpect(status().isOk()).andExpect(jsonPath("$.cards[0].start_date").value("2027-03-01"));
        mvc.perform(get(board).param(sort, "TITLE").session(manager))
                .andExpect(status().isOk()).andExpect(jsonPath(title).value(REVISED_TASK_TITLE));
        mvc.perform(get(board).param(sort, "UPDATED").session(manager))
                .andExpect(status().isOk()).andExpect(jsonPath(title).value(REVISED_TASK_TITLE));
        mvc.perform(get(board).param(sort, "INVALID").session(manager)).andExpect(status().isBadRequest());
    }

    private void verifyTaskSupportingHttp(MockHttpSession manager, MockHttpSession outsider, UUID project, UUID task)
            throws Exception {
        MockHttpSession member = loginAddress("task-http-member@example.invalid");
        String time = "/api/projects/" + project + "/tasks/" + task + "/time-entries";
        mvc.perform(get(time).session(member)).andExpect(status().isOk());
        mvc.perform(get(time).session(outsider)).andExpect(status().isForbidden());
        String body = "{\"workDate\":\"2027-03-01\",\"durationMinutes\":60}";
        mvc.perform(post(time).session(member).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(time).session(member).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isConflict());
        verifyTaskAttachmentHttp(manager, outsider, project, task);
    }

    private void verifyTaskAttachmentHttp(MockHttpSession manager, MockHttpSession outsider, UUID project, UUID task)
            throws Exception {
        String path = "/api/project-attachments/projects/" + project + "/tasks/" + task;
        var file = new org.springframework.mock.web.MockMultipartFile(
                ATTACHMENT_FILE_PARAM, TASK_EVIDENCE_FILENAME, ATTACHMENT_TEXT_MEDIA,
                "Task evidence".getBytes(java.nio.charset.StandardCharsets.UTF_8));
        mvc.perform(org.springframework.test.web.servlet.request.MockMvcRequestBuilders.multipart(path)
                .file(file).session(manager).with(csrf())).andExpect(status().isOk())
                .andExpect(jsonPath("$.status").value(ATTACHMENT_QUARANTINED));
        mvc.perform(get(path).session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(path).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$[0].filename").value(TASK_EVIDENCE_FILENAME));
        String port = System.getProperty("epms.test.clamav.port");
        if (port != null) {
            verifyLiveTaskAttachmentHttp(manager, outsider, path, task, port);
        }
    }

    private void verifyLiveTaskAttachmentHttp(MockHttpSession manager, MockHttpSession outsider,
            String path, UUID task, String port) throws Exception {
        UUID clean = taskAttachmentId(task, TASK_EVIDENCE_FILENAME);
        String signature = "X5O!P%@AP[4\\PZX54(P^)7CC)7}$EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*";
        String filename = "task-antivirus-test.txt";
        var infectedFile = new org.springframework.mock.web.MockMultipartFile(
                ATTACHMENT_FILE_PARAM, filename, ATTACHMENT_TEXT_MEDIA,
                signature.getBytes(java.nio.charset.StandardCharsets.US_ASCII));
        mvc.perform(org.springframework.test.web.servlet.request.MockMvcRequestBuilders.multipart(path)
                .file(infectedFile).session(manager).with(csrf())).andExpect(status().isOk())
                .andExpect(jsonPath("$.status").value(ATTACHMENT_QUARANTINED));
        UUID infected = taskAttachmentId(task, filename);
        String cleanPath = ATTACHMENT_DOWNLOAD_ROOT + clean;
        String infectedPath = ATTACHMENT_DOWNLOAD_ROOT + infected;
        mvc.perform(get(cleanPath).session(manager)).andExpect(status().isForbidden());
        mvc.perform(get(infectedPath).session(manager)).andExpect(status().isForbidden());
        scanTaskAttachments(clean, infected, port);
        var downloaded = mvc.perform(get(cleanPath).session(manager)).andExpect(status().isOk())
                .andReturn().getResponse().getContentAsByteArray();
        assertTrue(java.util.Arrays.equals("Task evidence".getBytes(java.nio.charset.StandardCharsets.UTF_8),
                downloaded));
        mvc.perform(get(cleanPath).session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(infectedPath).session(manager)).andExpect(status().isForbidden());
        mvc.perform(get(infectedPath).session(outsider)).andExpect(status().isForbidden());
    }

    private UUID taskAttachmentId(UUID task, String filename) {
        return fixtures.queryForObject("SELECT attachment_id FROM public.project_attachments "
                + "WHERE task_id=? AND filename=?", UUID.class, task, filename);
    }

    private void scanTaskAttachments(UUID clean, UUID infected, String port) throws InterruptedException {
        try (var context = new org.springframework.context.annotation.AnnotationConfigApplicationContext()) {
            context.getEnvironment().getPropertySources().addFirst(new org.springframework.core.env.MapPropertySource(
                    "task-scanner-test", java.util.Map.of("epms.project.attachments.scanner.enabled", "true",
                            "epms.project.attachments.scanner.jdbc-url", postgres.getJdbcUrl(),
                            "epms.project.attachments.scanner.username", "epms_attachment_scanner",
                            "epms.project.attachments.scanner.password", "scanner-test-only-local-container-password",
                            "epms.project.attachments.scanner.port", port,
                            "epms.project.attachments.scanner.delay-ms", "100")));
            context.register(com.jamesstevens.epms.project.service.ProjectAttachmentScannerAutomation.class);
            context.refresh();
            long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(45);
            while (System.nanoTime() < deadline && !taskScansFinished(clean, infected)) {
                Thread.sleep(100);
            }
            assertTrue(taskScansFinished(clean, infected));
        }
    }

    private boolean taskScansFinished(UUID clean, UUID infected) {
        return Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT public.epms_project_attachment_effective_status(?)='CLEAN'
                AND public.epms_project_attachment_effective_status(?)='INFECTED'
                AND NOT EXISTS(SELECT 1 FROM public.project_attachment_scan_leases WHERE attachment_id IN (?,?))
                """, Boolean.class, clean, infected, clean, infected));
    }

    private void verifyTaskReviewerHttp(MockHttpSession lead, MockHttpSession manager, MockHttpSession outsider,
            String path, UUID participation) throws Exception {
        UUID reviewer = fixtures.queryForObject("SELECT user_id FROM public.users WHERE email=?",
                UUID.class, "task-http-member@example.invalid");
        String body = """
                {"participationId":"%s","reviewerId":"%s","operation":"GRANT","reason":"Review work"}
                """.formatted(participation, reviewer);
        mvc.perform(post(path + "/reviewers").session(outsider).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(body)).andExpect(status().isForbidden());
        mvc.perform(post(path + "/reviewers").session(lead).contentType(MediaType.APPLICATION_JSON)
                .content(body)).andExpect(status().isForbidden());
        mvc.perform(post(path + "/reviewers").session(lead).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(body)).andExpect(status().isOk())
                .andExpect(jsonPath("$.operation_code").value("GRANT"));
        mvc.perform(post(path + "/reviewers").session(lead).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(body.replace("GRANT", "REVOKE")))
                .andExpect(status().isOk()).andExpect(jsonPath("$.operation_code").value("REVOKE"));
        verifyReviewerHistoryHttp(lead, manager, outsider, path, participation);
    }

    private void verifyReviewerHistoryHttp(MockHttpSession lead, MockHttpSession manager, MockHttpSession outsider,
            String path, UUID participation) throws Exception {
        String history = path + "/reviewers/history";
        String scope = participation.toString();
        mvc.perform(get(history).param("participationId", scope).session(outsider))
                .andExpect(status().isForbidden());
        mvc.perform(get(history).param("participationId", scope).session(lead))
                .andExpect(status().isOk()).andExpect(jsonPath("$.total").value(2))
                .andExpect(jsonPath("$.events[0].operation_code").value("REVOKE"));
        mvc.perform(get(history).param("participationId", scope).param("limit", "1").param("offset", "1")
                .session(manager)).andExpect(status().isOk()).andExpect(jsonPath("$.events[0].operation_code")
                .value("GRANT")).andExpect(jsonPath("$.events[0].reason").value("Review work"));
        mvc.perform(get(history).param("participationId", UUID.randomUUID().toString()).session(manager))
                .andExpect(status().isForbidden());
        mvc.perform(get(path + "/board").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.reviewTeams[0].canManage").value(false));
        mvc.perform(get(path + "/board").session(lead)).andExpect(status().isOk())
                .andExpect(jsonPath("$.reviewTeams[0].canManage").value(true));
    }

    private void verifyTaskBoardHttp(MockHttpSession manager, MockHttpSession outsider, String path, UUID task)
            throws Exception {
        mvc.perform(get(path + "/board").session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(path + "/board").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.total").value(0));
        mvc.perform(get(path + "/board").param("includeCancelled", "true").session(manager))
                .andExpect(status().isOk()).andExpect(jsonPath("$.statusCounts.CANCELLED").value(2));
        mvc.perform(get(path + "/" + task + "/history").session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(path + "/" + task + "/history").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.taskId").value(task.toString()));
    }

    private void verifyTaskLifecycleHttp(MockHttpSession manager, MockHttpSession outsider, String path,
            UUID task, UUID prerequisite) throws Exception {
        String command = path + "/" + task + "/lifecycle";
        String hold = "{\"version\":4,\"operation\":\"HOLD\",\"reasonCode\":\"OTHER\",\"comment\":\"Pause\"}";
        postWorkflow(command, outsider, hold, 403);
        mvc.perform(post(command).session(manager).contentType(MediaType.APPLICATION_JSON).content(hold))
                .andExpect(status().isForbidden());
        postWorkflow(command, manager, hold, 200);
        postWorkflow(command, manager, hold, 409);
        mvc.perform(get(path + "/" + task).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.lifecycle_status_code").value("ON_HOLD"))
                .andExpect(jsonPath("$.resume_status_code").value("TO_DO"));
        postWorkflow(command, manager, "{\"version\":5,\"operation\":\"RESUME\"}", 200);
        String cancel = "{\"version\":6,\"operation\":\"CANCEL\",\"reasonCode\":\"OTHER\","
                + "\"comment\":\"Close fixture\"}";
        postWorkflow(command, manager, cancel, 200);
        postWorkflow(path + "/" + prerequisite + "/lifecycle", manager, cancel.replace("6,", "1,"), 200);
        mvc.perform(get(path + "/" + task).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.lifecycle_status_code").value("CANCELLED"));
    }

    private void verifyTaskDefinitionHttp(MockHttpSession manager, MockHttpSession outsider, String path, UUID task)
            throws Exception {
        String resource = path + "/" + task;
        mvc.perform(get(resource).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.task_id").value(task.toString()));
        mvc.perform(get(resource).session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get("/api/projects/" + UUID.randomUUID() + "/tasks/" + task).session(manager))
                .andExpect(status().isForbidden());
        String body = """
                {"version":0,"title":"HTTP Task revised","priorityCode":"HIGH",
                 "startDate":"2027-03-01","dueDate":"2027-04-01"}
                """;
        mvc.perform(put(resource).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(body.replace("2027-04-01", "2028-04-01"))).andExpect(status().isBadRequest());
        mvc.perform(put(resource).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(1));
        mvc.perform(put(resource).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isConflict());
    }

    private void verifyTaskAssignmentHttp(MockHttpSession manager, MockHttpSession lead, MockHttpSession outsider,
            String path, UUID task, UUID prerequisite) throws Exception {
        String resource = path + "/" + task;
        UUID leadId = fixtures.queryForObject("SELECT user_id FROM public.users WHERE email=?", UUID.class,
                "publication-development@example.invalid");
        String select = "{\"version\":1}";
        mvc.perform(post(resource + "/select").session(outsider).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(select)).andExpect(status().isForbidden());
        mvc.perform(post(resource + "/select").session(lead).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(select)).andExpect(status().isOk())
                .andExpect(jsonPath("$.user_id").value(leadId.toString()));
        mvc.perform(post(resource + "/select").session(lead).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(select)).andExpect(status().isConflict());
        String dependency = "{\"version\":2,\"prerequisiteId\":\"" + prerequisite + "\"}";
        mvc.perform(post(resource + "/dependencies").session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(dependency)).andExpect(status().isCreated());
        String assign = "{\"version\":0,\"assigneeId\":\"" + leadId + "\"}";
        assertEquals(List.of(200, 409), raceDifferentWorkflowHttp(path + "/" + prerequisite + "/assign",
                manager, assign, path + "/" + prerequisite + "/select", lead, "{\"version\":0}"));
        assertEquals(1, fixtures.queryForObject("""
                SELECT count(*) FROM public.task_assignments WHERE task_id=? AND unassigned_at IS NULL
                """, Integer.class, prerequisite));
        String cycle = "{\"version\":1,\"prerequisiteId\":\"" + task + "\"}";
        mvc.perform(post(path + "/" + prerequisite + "/dependencies").session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(cycle)).andExpect(status().isConflict());
    }

    private void verifyTaskReassignmentHttp(MockHttpSession manager, UUID project, String path, UUID task)
            throws Exception {
        UUID member = createActor("MEMBER", "task-http-member@example.invalid");
        UUID team = fixtures.queryForObject("""
                SELECT team_id FROM public.project_team_participations
                WHERE project_id=? AND team_function_code='DEVELOPMENT' AND ended_at IS NULL
                """, UUID.class, project);
        UUID securityActor = fixtures.queryForObject("SELECT user_id FROM public.users WHERE email=?",
                UUID.class, email("SYSTEM_ADMIN"));
        new TeamCommandRepository(restricted).joinMember(securityActor, team, member, "Task HTTP fixture");
        String body = """
                {"version":3,"assigneeId":"%s","reason":"Transfer Task"}
                """.formatted(member);
        mvc.perform(post(path + "/" + task + "/reassign").session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(body)).andExpect(status().isOk())
                .andExpect(jsonPath("$.user_id").value(member.toString()));
        assertEquals(2, fixtures.queryForObject("SELECT count(*) FROM public.task_assignments WHERE task_id=?",
                Integer.class, task));
        assertEquals(1, fixtures.queryForObject("""
                SELECT count(*) FROM public.task_assignments WHERE task_id=? AND unassigned_at IS NULL
                """, Integer.class, task));
    }

    private void verifyLifecycleHttp(MockHttpSession system, MockHttpSession manager,
            MockHttpSession outsider, UUID project) throws Exception {
        String resource = "/api/projects/" + project;
        String start = resource + "/lifecycle/start";
        verifyLifecycleWorkspaceHttp(system, manager, outsider, project);
        verifySupportWorkspaceHttp(system, manager, outsider, project);
        long version = publicationVersion(project);
        String body = lifecycleReason(version);
        mvc.perform(post(start).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isUnauthorized());
        mvc.perform(post(start).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(start).session(outsider).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(start).session(manager).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(start).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(body.replace("}", ",\"targetStatus\":\"DELIVERED\"}")))
                .andExpect(status().isBadRequest());
        mvc.perform(post(start).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(version + 1));
        mvc.perform(post(start).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isConflict());
        verifyPositiveTaskTimeHttp(manager, outsider, project);
        verifyInterimReviewHttp(manager, outsider, project);
        verifyHoldResumeHttp(manager, outsider, project);
        verifyOperationalWorkflowHttp(manager, outsider, project);
        verifyFinalAssuranceHttp(manager, outsider, project);
        mvc.perform(get(resource + "/operational").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.lifecycleStatus").value("IN_PROGRESS"));
    }

    private void verifySupportWorkspaceHttp(MockHttpSession system, MockHttpSession manager,
            MockHttpSession outsider, UUID project) throws Exception {
        String path = "/api/project-portfolio/" + project + "/support";
        mvc.perform(get(path)).andExpect(status().isUnauthorized());
        mvc.perform(get(path).session(system)).andExpect(status().isForbidden());
        mvc.perform(get(path).session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(path).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.version").value(publicationVersion(project)))
                .andExpect(jsonPath("$.canCommunicate").value(true))
                .andExpect(jsonPath("$.canUpload").value(true))
                .andExpect(jsonPath("$.canReadCalendar").value(true))
                .andExpect(jsonPath("$.canAdministerRetention").value(false))
                .andExpect(jsonPath("$.management.length()").value(0));
    }

    private void verifyLifecycleWorkspaceHttp(MockHttpSession system, MockHttpSession manager,
            MockHttpSession outsider, UUID project) throws Exception {
        String path = "/api/projects/" + project + "/lifecycle-workspace";
        mvc.perform(get(path)).andExpect(status().isUnauthorized());
        mvc.perform(get(path).session(system)).andExpect(status().isForbidden());
        mvc.perform(get(path).session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(path).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.version").value(publicationVersion(project)))
                .andExpect(jsonPath("$.status").value("PLANNED"))
                .andExpect(jsonPath("$.canStart").value(true))
                .andExpect(jsonPath("$.canCancel").value(false))
                .andExpect(jsonPath("$.interim.length()").value(0));
    }

    private void verifyPositiveTaskTimeHttp(MockHttpSession manager, MockHttpSession outsider, UUID project)
            throws Exception {
        UUID participation = fixtures.queryForObject("""
                SELECT participation_id FROM public.project_team_participations
                WHERE project_id=? AND team_function_code='DEVELOPMENT' AND ended_at IS NULL
                """, UUID.class, project);
        String path = "/api/projects/" + project + "/tasks";
        String body = """
                {"participationId":"%s","title":"HTTP actual work","startDate":"2027-03-01","dueDate":"2027-03-31"}
                """.formatted(participation);
        postWorkflow(path, manager, body, 201);
        UUID task = fixtures.queryForObject("SELECT task_id FROM public.tasks WHERE project_id=? AND title=?",
                UUID.class, project, "HTTP actual work");
        MockHttpSession member = loginAddress("task-http-member@example.invalid");
        String resource = path + "/" + task;
        postWorkflow(resource + "/select", member, "{\"version\":0}", 200);
        postWorkflow(resource + "/lifecycle", member, "{\"version\":1,\"operation\":\"START\"}", 200);
        verifyPositiveTimeMutation(manager, outsider, project, task, resource, member);
        postWorkflow(resource + "/lifecycle", member, "{\"version\":2,\"operation\":\"SUBMIT\"}", 200);
        MockHttpSession lead = loginAddress("publication-development@example.invalid");
        postWorkflow(resource + "/lifecycle", lead, "{\"version\":3,\"operation\":\"APPROVE\"}", 200);
    }

    private void verifyPositiveTimeMutation(MockHttpSession manager, MockHttpSession outsider, UUID project,
            UUID task, String resource, MockHttpSession member) throws Exception {
        java.time.LocalDate date = fixtures.queryForObject("""
                SELECT (clock_timestamp() AT TIME ZONE coalesce((SELECT h.zone_name
                FROM public.project_calendar_timezone_history h JOIN public.projects d USING(organization_id)
                WHERE d.project_id=? ORDER BY h.revision DESC LIMIT 1),'UTC'))::date
                """, java.time.LocalDate.class, project);
        String path = resource + "/time-entries";
        String body = "{\"workDate\":\"" + date + "\",\"durationMinutes\":60}";
        postWorkflow(path, member, body, 201);
        UUID entry = fixtures.queryForObject("SELECT time_entry_id FROM public.time_entries WHERE task_id=?",
                UUID.class, task);
        String update = "{\"version\":0,\"workDate\":\"" + date + "\",\"durationMinutes\":90}";
        mvc.perform(put(path + "/" + entry).session(member).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(update)).andExpect(status().isOk()).andExpect(jsonPath("$.duration_minutes").value(90));
        mvc.perform(put(path + "/" + entry).session(member).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(update)).andExpect(status().isConflict());
        mvc.perform(get(path).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$[0].duration_minutes").value(90));
        mvc.perform(get(path).session(outsider)).andExpect(status().isForbidden());
    }

    private void verifyFinalAssuranceHttp(MockHttpSession manager, MockHttpSession outsider, UUID project)
            throws Exception {
        String root = "/api/projects/" + project;
        String path = root + "/final-reviews";
        MockHttpSession pad = loginAddress("pad-governance@example.invalid");
        MockHttpSession reviewer = loginAddress("publication-review@example.invalid");
        long version = publicationVersion(project);
        postWorkflow(path, outsider, lifecycleReason(version), 403);
        assertEquals(List.of(200, 409), raceWorkflowHttp(path, manager, assuranceManagerSession(project),
                lifecycleReason(version)));
        UUID review = fixtures.queryForObject("""
                SELECT review_id FROM public.project_final_review_history
                WHERE project_id=? AND operation_code='REQUEST'
                """, UUID.class, project);
        String reviewPath = path + "/" + review;
        UUID participation = reviewParticipation(project, "publication-review@example.invalid");
        String assignment = assuranceAssignment(version + 1, participation);
        postWorkflow(reviewPath + "/assign", manager, assignment, 403);
        postWorkflow(reviewPath + "/assign", pad, assignment, 200);
        mvc.perform(get(reviewPath).session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(reviewPath).session(reviewer)).andExpect(status().isOk());
        postWorkflow(reviewPath + "/approve", reviewer, lifecycleReason(version + 2), 409);
        String findings = """
                {"version":%d,"reason":"Independent assessment","findings":"Deficiency found",
                 "recommendations":"Correct documentation"}
                """.formatted(version + 2);
        postWorkflow(reviewPath + "/findings", manager, findings, 403);
        postWorkflow(reviewPath + "/findings", reviewer, findings, 200);
        verifyReviewReassignmentRace(project, review, pad, reviewer, version + 3);
        verifyReturnedAssuranceHttp(manager, outsider, pad, project, review, publicationVersion(project));
    }

    private UUID reviewParticipation(UUID project, String leadAddress) {
        return fixtures.queryForObject("""
                SELECT p.participation_id FROM public.project_team_participations p
                JOIN public.team_memberships m ON m.team_id=p.team_id AND m.left_at IS NULL
                JOIN public.users u ON u.user_id=m.user_id
                WHERE p.project_id=? AND p.team_function_code='REVIEW' AND p.ended_at IS NULL AND u.email=?
                """, UUID.class, project, leadAddress);
    }

    private void verifyReviewReassignmentRace(UUID project, UUID review, MockHttpSession pad,
            MockHttpSession reviewer, long version) throws Exception {
        String path = "/api/projects/" + project + "/final-reviews/" + review;
        UUID replacement = reviewParticipation(project, "publication-secondary-review@example.invalid");
        MockHttpSession successor = loginAddress("publication-secondary-review@example.invalid");
        List<Integer> outcomes = raceDifferentWorkflowHttp(path + "/assign", pad,
                assuranceAssignment(version, replacement), path + "/approve", reviewer, lifecycleReason(version));
        assertTrue(outcomes.equals(List.of(200, 403)) || outcomes.equals(List.of(200, 409)));
        assertEquals(version + 1, publicationVersion(project));
        assertEquals(1, fixtures.queryForObject("""
                SELECT count(*) FROM public.project_final_review_history WHERE review_id=? AND project_version=?
                AND operation_code IN ('ASSIGN','APPROVE')
                """, Integer.class, review, version + 1));
        UUID assigned = fixtures.queryForObject("""
                SELECT participation_id FROM public.project_final_review_history
                WHERE review_id=? AND operation_code='ASSIGN' ORDER BY project_version DESC LIMIT 1
                """, UUID.class, review);
        if (!replacement.equals(assigned)) {
            postWorkflow(path + "/assign", pad, assuranceAssignment(version + 1, replacement), 200);
        }
        verifyFreshReviewAfterReassignment(project, review, reviewer, successor);
    }

    private void verifyFreshReviewAfterReassignment(UUID project, UUID review, MockHttpSession former,
            MockHttpSession successor) throws Exception {
        String path = "/api/projects/" + project + "/final-reviews/" + review;
        long version = publicationVersion(project);
        mvc.perform(get(path).session(former)).andExpect(status().isForbidden());
        postWorkflow(path + "/approve", former, lifecycleReason(version), 403);
        postWorkflow(path + "/approve", successor, lifecycleReason(version), 409);
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT NOT public.epms_project_final_review_approved(?) AND EXISTS (
                    SELECT 1 FROM public.project_final_review_history
                    WHERE review_id=? AND operation_code='FINDINGS' AND findings='Deficiency found')
                """, Boolean.class, project, review)));
        postWorkflow(path + "/findings", successor, """
                {"version":%d,"reason":"Fresh independent review","findings":"New assessment",
                 "recommendations":"Correct both deficiencies"}
                """.formatted(version), 200);
        postWorkflow(path + "/return", successor, lifecycleReason(version + 1), 200);
    }

    private MockHttpSession assuranceManagerSession(UUID project) throws Exception {
        return loginAddress(fixtures.queryForObject("""
                SELECT u.email FROM public.projects p JOIN public.users u ON u.user_id=p.project_manager_user_id
                WHERE p.project_id=?
                """, String.class, project));
    }

    private UUID assuranceParticipation(UUID project, String function) {
        return fixtures.queryForObject("""
                SELECT participation_id FROM public.project_team_participations
                WHERE project_id=? AND team_function_code=? AND ended_at IS NULL
                """, UUID.class, project, function);
    }

    private static String assuranceAssignment(long version, UUID participation) {
        return """
                {"version":%d,"participationId":"%s","reason":"Independent assignment"}
                """.formatted(version, participation);
    }

    private void verifyReturnedAssuranceHttp(MockHttpSession manager, MockHttpSession outsider, MockHttpSession pad,
            UUID project, UUID review, long version) throws Exception {
        String path = "/api/projects/" + project + "/returned/" + review;
        MockHttpSession assessor = loginAddress("publication-return_assessment@example.invalid");
        postWorkflow(path + "/assign", pad, assuranceAssignment(version,
                assuranceParticipation(project, "RETURN_ASSESSMENT")), 200);
        postWorkflow(path + "/restart", manager, lifecycleReason(version + 1), 409);
        UUID first = addReturnedDeficiency(path, assessor, project, "Missing documentation", version + 1);
        UUID second = addReturnedDeficiency(path, assessor, project, "Missing validation", version + 2);
        postWorkflow(path + "/submit", outsider, returnedEvidence(version + 3, first), 403);
        postWorkflow(path + "/submit", manager, returnedEvidence(version + 3, first), 200);
        postWorkflow(path + "/submit", manager, returnedEvidence(version + 4, second), 200);
        verifyDeficiencyRace(path, manager, assessor, project, review, List.of(first, second), version + 5);
        mvc.perform(get(path).session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(path).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.events.length()").value(8));
    }

    private UUID addReturnedDeficiency(String path, MockHttpSession assessor, UUID project,
            String reason, long version) throws Exception {
        postWorkflow(path + "/deficiency", assessor, """
                {"version":%d,"reason":"%s","correction":"Provide corrected documentation"}
                """.formatted(version, reason), 200);
        return fixtures.queryForObject("""
                SELECT deficiency_id FROM public.project_returned_history
                WHERE project_id=? AND operation_code='DEFICIENCY' AND project_version=?
                """, UUID.class, project, version + 1);
    }

    private static String returnedEvidence(long version, UUID deficiency) {
        return """
                {"version":%d,"deficiencyId":"%s","reason":"Correction submitted","evidence":"Corrected document"}
                """.formatted(version, deficiency);
    }

    private static String returnedDecision(long version, UUID deficiency) {
        return """
                {"version":%d,"deficiencyId":"%s","reason":"Independent verification"}
                """.formatted(version, deficiency);
    }

    private void verifyDeficiencyRace(String path, MockHttpSession manager, MockHttpSession assessor,
            UUID project, UUID review, List<UUID> items, long version) throws Exception {
        String verify = path + "/verify";
        postWorkflow(verify, manager, returnedDecision(version, items.getFirst()), 403);
        assertEquals(List.of(200, 409), raceDifferentWorkflowHttp(verify, assessor,
                returnedDecision(version, items.getFirst()), verify,
                loginAddress("publication-return_assessment@example.invalid"),
                returnedDecision(version, items.getLast())));
        assertEquals(version + 1, publicationVersion(project));
        postWorkflow(path + "/restart", manager, lifecycleReason(version + 1), 409);
        UUID verified = fixtures.queryForObject("""
                SELECT deficiency_id FROM public.project_returned_history WHERE review_id=? AND operation_code='VERIFY'
                """, UUID.class, review);
        assertTrue(items.contains(verified));
        UUID remaining = items.getFirst().equals(verified) ? items.getLast() : items.getFirst();
        postWorkflow(verify, assessor, returnedDecision(version + 1, remaining), 200);
        assertEquals(2, fixtures.queryForObject("""
                SELECT count(DISTINCT deficiency_id) FROM public.project_returned_history
                WHERE review_id=? AND operation_code='VERIFY'
                """, Integer.class, review));
        assertEquals(List.of(200, 409), raceWorkflowHttp(path + "/restart", manager, assuranceManagerSession(project),
                lifecycleReason(version + 2)));
        assertEquals(1, fixtures.queryForObject("""
                SELECT count(*) FROM public.project_returned_history WHERE review_id=? AND operation_code='RESTART'
                """, Integer.class, review));
    }

    private void verifyOperationalWorkflowHttp(MockHttpSession manager, MockHttpSession outsider, UUID project)
            throws Exception {
        String path = "/api/projects/" + project;
        MockHttpSession pad = loginAddress("pad-governance@example.invalid");
        long version = publicationVersion(project);
        String request = """
                {"version":%d,"type":"HOLD","reasonCode":"OTHER","reason":"Operational request"}
                """.formatted(version);
        mvc.perform(post(path + "/lifecycle/requests").session(outsider).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(request)).andExpect(status().isForbidden());
        mvc.perform(post(path + "/lifecycle/requests").session(pad).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(request)).andExpect(status().isOk());
        mvc.perform(get(path + "/lifecycle/requests").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.events[0].request_type").value("HOLD"));
        mvc.perform(get(path + "/blockers").session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(path + "/blockers").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.events.length()").value(0));
        MockHttpSession admin = login("ORG_ADMIN");
        verifyWorkflowHoldDecisionHttp(manager, outsider, admin, project, path);
        verifyWorkflowBlockerHttp(manager, outsider, pad, admin, project, path);
        verifyWorkflowCancellationRequestHttp(manager, admin, project, path);
    }

    private void verifyWorkflowHoldDecisionHttp(MockHttpSession manager, MockHttpSession outsider,
            MockHttpSession admin, UUID project, String path) throws Exception {
        UUID request = fixtures.queryForObject("""
                SELECT request_id FROM public.project_lifecycle_request_history
                WHERE project_id=? AND operation_code='REQUEST' AND request_type='HOLD'
                """, UUID.class, project);
        long version = publicationVersion(project);
        String approval = path + "/lifecycle/requests/" + request + "/approve";
        postWorkflow(approval, outsider, lifecycleReason(version), 403);
        assertEquals(List.of(200, 409), raceWorkflowHttp(approval, manager, admin, lifecycleReason(version)));
        assertEquals(version + 1, publicationVersion(project));
        assertEquals(1, fixtures.queryForObject("""
                SELECT count(*) FROM public.project_lifecycle_request_history
                WHERE request_id=? AND operation_code='APPROVE'
                """, Integer.class, request));
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT lifecycle_status_code='ON_HOLD' AND resume_status_code='IN_PROGRESS'
                FROM public.projects WHERE project_id=?
                """, Boolean.class, project)));
    }

    private void verifyWorkflowBlockerHttp(MockHttpSession manager, MockHttpSession outsider,
            MockHttpSession pad, MockHttpSession admin, UUID project, String path) throws Exception {
        UUID responsible = fixtures.queryForObject(
                "SELECT project_manager_user_id FROM public.projects WHERE project_id=?", UUID.class, project);
        long version = publicationVersion(project);
        String report = """
                {"version":%d,"responsibleUserId":"%s","category":"SECURITY","severity":"CRITICAL",
                 "blocking":true,"affectedStage":"IN_PROGRESS","criteria":"Check evidence","reason":"Security issue"}
                """.formatted(version, responsible);
        postWorkflow(path + "/blockers", outsider, report, 403);
        postWorkflow(path + "/blockers", pad, report, 200);
        UUID blocker = fixtures.queryForObject("""
                SELECT blocker_id FROM public.project_operational_blocker_history
                WHERE project_id=? AND operation_code='REPORT'
                """, UUID.class, project);
        String action = path + "/blockers/" + blocker;
        postWorkflow(path + "/lifecycle/resume", manager, lifecycleReason(version + 1), 409);
        postWorkflow(action + "/begin-resolution", manager, lifecycleReason(version + 1), 200);
        String evidence = """
                {"version":%d,"reason":"Submit proof","evidence":"Verified configuration"}
                """.formatted(version + 2);
        postWorkflow(action + "/submit-evidence", manager, evidence, 200);
        postWorkflow(action + "/verify", manager, lifecycleReason(version + 3), 403);
        assertEquals(List.of(200, 409), raceWorkflowHttp(action + "/verify", admin, pad,
                lifecycleReason(version + 3)));
        assertEquals(version + 4, publicationVersion(project));
        assertEquals(1, fixtures.queryForObject("""
                SELECT count(*) FROM public.project_operational_blocker_history
                WHERE blocker_id=? AND state_code='RESOLVED'
                """, Integer.class, blocker));
        postWorkflow(path + "/lifecycle/resume", manager, lifecycleReason(version + 4), 200);
    }

    private void verifyWorkflowCancellationRequestHttp(MockHttpSession manager, MockHttpSession admin,
            UUID project, String path) throws Exception {
        long version = publicationVersion(project);
        String request = """
                {"version":%d,"type":"CANCEL","reasonCode":"OTHER","reason":"Cancellation review"}
                """.formatted(version);
        postWorkflow(path + "/lifecycle/requests", manager, request, 200);
        UUID cancellation = fixtures.queryForObject("""
                SELECT request_id FROM public.project_lifecycle_request_history
                WHERE project_id=? AND operation_code='REQUEST' AND request_type='CANCEL'
                """, UUID.class, project);
        String action = path + "/lifecycle/requests/" + cancellation;
        postWorkflow(action + "/approve", manager, lifecycleReason(version + 1), 403);
        postWorkflow(action + "/reject", admin, lifecycleReason(version + 1), 200);
        assertEquals(version + 2, publicationVersion(project));
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT lifecycle_status_code='IN_PROGRESS' AND resume_status_code IS NULL
                FROM public.projects WHERE project_id=?
                """, Boolean.class, project)));
    }

    private void postWorkflow(String path, MockHttpSession session, String body, int expected) throws Exception {
        mvc.perform(post(path).session(session).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().is(expected));
    }

    private List<Integer> raceWorkflowHttp(String path, MockHttpSession first, MockHttpSession second, String body)
            throws Exception {
        return raceDifferentWorkflowHttp(path, first, body, path, second, body);
    }

    private List<Integer> raceDifferentWorkflowHttp(String firstPath, MockHttpSession first, String firstBody,
            String secondPath, MockHttpSession second, String secondBody) throws Exception {
        java.util.concurrent.CyclicBarrier start = new java.util.concurrent.CyclicBarrier(2);
        try (var workers = Executors.newFixedThreadPool(2)) {
            Future<Integer> one = workers.submit(() -> concurrentWorkflowHttp(start, firstPath, first, firstBody));
            Future<Integer> two = workers.submit(() -> concurrentWorkflowHttp(start, secondPath, second, secondBody));
            return java.util.stream.Stream.of(awaitResult(one), awaitResult(two)).sorted().toList();
        }
    }

    private int concurrentWorkflowHttp(java.util.concurrent.CyclicBarrier start, String path,
            MockHttpSession session, String body) throws Exception {
        start.await(CONCURRENT_WAIT_SECONDS, TimeUnit.SECONDS);
        return mvc.perform(post(path).session(session).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(body)).andReturn().getResponse().getStatus();
    }

    private void verifyInterimReviewHttp(MockHttpSession manager, MockHttpSession outsider, UUID project)
            throws Exception {
        String path = "/api/projects/" + project + "/interim-reviews";
        MockHttpSession pad = loginAddress("pad-governance@example.invalid");
        MockHttpSession reviewer = loginAddress("publication-review@example.invalid");
        long version = publicationVersion(project);
        mvc.perform(post(path).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(lifecycleReason(version))).andExpect(status().isOk())
                .andExpect(jsonPath("$.lifecycleStatus").value("IN_PROGRESS"));
        UUID review = fixtures.queryForObject("""
                SELECT review_id FROM public.project_interim_review_history
                WHERE project_id=? AND operation_code='REQUEST'
                """, UUID.class, project);
        UUID participation = reviewParticipation(project, "publication-review@example.invalid");
        String reviewPath = path + "/" + review;
        String assign = """
                {"version":%d,"participationId":"%s","reason":"Assign review"}
                """.formatted(version + 1, participation);
        mvc.perform(post(reviewPath + "/assign").session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(assign)).andExpect(status().isForbidden());
        mvc.perform(post(reviewPath + "/assign").session(pad).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(assign)).andExpect(status().isOk());
        verifyInterimWorkspaceHttp(manager, pad, reviewer, project, review);
        verifyInterimFindingsHttp(manager, outsider, pad, reviewer, reviewPath, version + 2);
    }

    private void verifyInterimWorkspaceHttp(MockHttpSession manager, MockHttpSession pad,
            MockHttpSession reviewer, UUID project, UUID review) throws Exception {
        String path = "/api/projects/" + project + "/lifecycle-workspace";
        mvc.perform(get(path).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.interim[0].id").value(review.toString()))
                .andExpect(jsonPath("$.interim[0].canComplete").value(false));
        mvc.perform(get(path).session(pad)).andExpect(status().isOk())
                .andExpect(jsonPath("$.interim[0].canAssign").value(true))
                .andExpect(jsonPath("$.interim[0].canComplete").value(false));
        mvc.perform(get(path).session(reviewer)).andExpect(status().isOk())
                .andExpect(jsonPath("$.interim[0].canAssign").value(false))
                .andExpect(jsonPath("$.interim[0].canComplete").value(true));
    }

    private void verifyInterimFindingsHttp(MockHttpSession manager, MockHttpSession outsider, MockHttpSession pad,
            MockHttpSession reviewer, String path, long version) throws Exception {
        String findings = """
                {"version":%d,"findings":"Independent findings","recommendations":"Improve documentation"}
                """.formatted(version);
        mvc.perform(post(path + "/complete").session(pad).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(findings)).andExpect(status().isForbidden());
        mvc.perform(post(path + "/complete").session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(findings)).andExpect(status().isForbidden());
        mvc.perform(post(path + "/complete").session(reviewer).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(findings)).andExpect(status().isOk())
                .andExpect(jsonPath("$.lifecycleStatus").value("IN_PROGRESS"));
        mvc.perform(get(path).session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(path).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.events.length()").value(3))
                .andExpect(jsonPath("$.events[2].comment").value("Independent findings"));
        mvc.perform(get(path).session(reviewer)).andExpect(status().isOk());
        verifyFollowupHttp(manager, outsider, reviewer, path, version + 1);
    }

    private void verifyFollowupHttp(MockHttpSession manager, MockHttpSession outsider, MockHttpSession reviewer,
            String path, long version) throws Exception {
        String followup = path + "/follow-ups";
        mvc.perform(post(followup + "/clarify").session(outsider).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(lifecycleReason(version)))
                .andExpect(status().isForbidden());
        mvc.perform(post(followup + "/clarify").session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(lifecycleReason(version)))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(version + 1));
        mvc.perform(get(followup).session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(followup).session(reviewer)).andExpect(status().isOk())
                .andExpect(jsonPath("$.events.length()").value(1))
                .andExpect(jsonPath("$.effectiveFindings.findings").value("Independent findings"));
        verifyFollowupResponseHttp(manager, reviewer, followup, version + 1);
        verifyFollowupAmendmentHttp(manager, reviewer, followup, version + 2);
    }

    private UUID followupEvent(String path, String operation) {
        String reviewPath = path.substring(0, path.lastIndexOf('/'));
        UUID review = UUID.fromString(reviewPath.substring(reviewPath.lastIndexOf('/') + 1));
        return fixtures.queryForObject("""
                SELECT event_id FROM public.project_interim_followup_history
                WHERE review_id=? AND operation_code=?
                """, UUID.class, review, operation);
    }

    private void verifyFollowupResponseHttp(MockHttpSession manager, MockHttpSession reviewer,
            String path, long version) throws Exception {
        UUID clarification = followupEvent(path, "CLARIFY");
        String response = """
                {"version":%d,"referenceId":"%s","reason":"Evidence explanation"}
                """.formatted(version, clarification);
        postWorkflow(path + "/respond", manager, response, 403);
        MockHttpSession second = loginAddress("publication-review@example.invalid");
        assertEquals(List.of(200, 409), raceWorkflowHttp(path + "/respond", reviewer, second, response));
        assertEquals(1, fixtures.queryForObject("""
                SELECT count(*) FROM public.project_interim_followup_history
                WHERE reference_id=? AND operation_code='RESPOND'
                """, Integer.class, clarification));
    }

    private void verifyFollowupAmendmentHttp(MockHttpSession manager, MockHttpSession reviewer,
            String path, long version) throws Exception {
        String proposal = """
                {"version":%d,"reason":"New evidence","findings":"Amended findings",
                 "recommendations":"Updated recommendation"}
                """.formatted(version);
        postWorkflow(path + "/propose-amendment", manager, proposal, 403);
        postWorkflow(path + "/propose-amendment", reviewer, proposal, 200);
        mvc.perform(get(path).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.effectiveFindings.findings").value("Independent findings"));
        UUID amendment = followupEvent(path, "PROPOSE_AMENDMENT");
        String approval = """
                {"version":%d,"referenceId":"%s","reason":"Formal lead approval"}
                """.formatted(version + 1, amendment);
        postWorkflow(path + "/approve-amendment", manager, approval, 403);
        postWorkflow(path + "/approve-amendment", reviewer, approval, 200);
        postWorkflow(path + "/approve-amendment", reviewer, approval, 409);
        mvc.perform(get(path).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.effectiveFindings.findings").value("Amended findings"));
    }

    private void verifyHoldResumeHttp(MockHttpSession manager, MockHttpSession outsider, UUID project)
            throws Exception {
        String path = "/api/projects/" + project + "/lifecycle";
        long version = publicationVersion(project);
        mvc.perform(post(path + "/hold").session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(lifecycleCatalogReason(version))).andExpect(status().isOk());
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT lifecycle_status_code='ON_HOLD' AND resume_status_code='IN_PROGRESS'
                FROM public.projects WHERE project_id=?
                """, Boolean.class, project)));
        mvc.perform(post(path + "/resume").session(outsider).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(lifecycleReason(version + 1))).andExpect(status().isForbidden());
        mvc.perform(post(path + "/resume").session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(lifecycleReason(version + 1))).andExpect(status().isOk())
                .andExpect(jsonPath("$.version").value(version + 2));
    }

    private void verifyDeliveryHttp(MockHttpSession manager, MockHttpSession outsider, UUID project)
            throws Exception {
        String resource = "/api/projects/" + project;
        MockHttpSession pad = loginAddress("b5-acting-pad@example.invalid");
        MockHttpSession reviewer = loginAddress("publication-secondary-review@example.invalid");
        long version = publicationVersion(project);
        postWorkflow(resource + "/final-reviews", manager, lifecycleReason(version), 200);
        UUID review = fixtures.queryForObject("""
                SELECT review_id FROM public.project_final_review_history WHERE project_id=? AND operation_code='REQUEST'
                ORDER BY project_version DESC LIMIT 1
                """, UUID.class, project);
        String reviewPath = resource + "/final-reviews/" + review;
        UUID participation = reviewParticipation(project, "publication-secondary-review@example.invalid");
        postWorkflow(reviewPath + "/assign", pad, assuranceAssignment(version + 1, participation), 200);
        postWorkflow(reviewPath + "/findings", reviewer, """
                {"version":%d,"reason":"Final assessment","findings":"Requirements satisfied",
                 "recommendations":"Approve delivery"}
                """.formatted(version + 2), 200);
        postWorkflow(reviewPath + "/approve", reviewer, lifecycleReason(version + 3), 200);
        verifyDeliveryCalendarHttp(manager, outsider, project, resource);
        verifyDeliveryEvidenceHttp(manager, outsider, pad, project, resource);
    }

    private void verifyDeliveryCalendarHttp(MockHttpSession manager, MockHttpSession outsider, UUID project,
            String resource) throws Exception {
        String path = resource + "/calendar";
        long version = publicationVersion(project);
        String body = """
                {"version":%d,"kind":"TRAINING","title":"Recipient training","scheduledOn":"2027-03-15",
                 "reason":"Schedule training"}
                """.formatted(version);
        postWorkflow(path + "/schedule", outsider, body, 403);
        assertEquals(List.of(200, 409), raceWorkflowHttp(path + "/schedule", manager,
                assuranceManagerSession(project), body));
        mvc.perform(get(path).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.history.length()").value(1));
        mvc.perform(get(path).session(outsider)).andExpect(status().isForbidden());
    }

    private void verifyDeliveryEvidenceHttp(MockHttpSession manager, MockHttpSession outsider, MockHttpSession pad,
            UUID project, String resource) throws Exception {
        String path = resource + "/delivery";
        MockHttpSession lead = loginAddress("b5-replacement-verifier@example.invalid");
        MockHttpSession recipient = loginAddress("b4-criteria-recipient@example.invalid");
        long version = publicationVersion(project);
        String assignment = assuranceAssignment(version, assuranceParticipation(project, "DELIVERY"));
        postWorkflow(path + "/assign", manager, assignment, 403);
        postWorkflow(path + "/assign", pad, assignment, 200);
        mvc.perform(get(path).session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(path).session(recipient)).andExpect(status().isOk());
        postWorkflow(path + "/deliver", pad, lifecycleReason(version + 1), 409);
        String evidence = """
                {"version":%d,"reason":"Record evidence","evidence":"Operational proof"}
                """;
        mvc.perform(post(path + "/train").session(lead).contentType(MediaType.APPLICATION_JSON)
                .content(evidence.formatted(version + 1))).andExpect(status().isForbidden());
        postWorkflow(path + "/train", lead, evidence.formatted(version + 1), 200);
        postWorkflow(path + "/train_ack", recipient, deliveryReferenceHttp(version + 2,
                latestDeliveryEvent(project, "TRAIN")), 200);
        postWorkflow(path + "/handover", lead, evidence.formatted(version + 3), 200);
        postWorkflow(path + "/handover_ack", recipient, deliveryReferenceHttp(version + 4,
                latestDeliveryEvent(project, "HANDOVER")), 200);
        UUID criterion = fixtures.queryForObject("SELECT criterion_id FROM public.project_acceptance_criteria WHERE project_id=?",
                UUID.class, project);
        Long revision = fixtures.queryForObject("SELECT revision FROM public.project_acceptance_criteria WHERE criterion_id=?",
                Long.class, criterion);
        postWorkflow(path + "/verify_criterion", lead, """
                {"version":%d,"criterionId":"%s","criterionRevision":%d,"reason":"Verify",
                 "evidence":"Operational measurements"}
                """.formatted(version + 5, criterion, revision), 200);
        String acceptance = """
                {"version":%d,"criterionId":"%s","criterionRevision":%d,"referenceId":"%s","reason":"Accept"}
                """.formatted(version + 6, criterion, revision, latestDeliveryEvent(project, "VERIFY_CRITERION"));
        postWorkflow(path + "/accept_criterion", manager, acceptance, 403);
        postWorkflow(path + "/accept_criterion", recipient, acceptance, 200);
        postWorkflow(path + "/deliver", pad, lifecycleReason(version + 7), 200);
        assertEquals("DELIVERED", fixtures.queryForObject("SELECT lifecycle_status_code FROM public.projects WHERE project_id=?",
                String.class, project));
        postWorkflow(path + "/complete", manager, lifecycleReason(version + 8), 409);
    }

    private void verifyNotificationHttp(MockHttpSession manager, MockHttpSession outsider, UUID project)
            throws Exception {
        String path = "/api/project-notifications";
        verifyNotificationPreferencesHttp(path, manager, outsider);
        for (int index = 0; index < 20; index++) {
            Integer count = restricted.queryForObject("SELECT public.epms_project_system_dispatch_notifications(?)",
                    Integer.class, 100);
            if (count == null || count == 0) {
                break;
            }
        }
        UUID notice = fixtures.queryForObject("""
                SELECT n.notification_id FROM public.project_notifications n
                JOIN public.project_notification_sources s USING(source_kind,source_id)
                JOIN public.projects p ON p.project_id=s.project_id
                WHERE p.project_id=? AND n.recipient_user_id=p.project_manager_user_id
                AND s.event_code='PROJECT_DELIVERED' AND n.delivery_kind='INITIAL'
                """, UUID.class, project);
        assertNotNull(notice);
        String inbox = mvc.perform(get(path).param("limit", "100").session(manager))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        assertTrue(inbox.contains(notice.toString()));
        assertFalse(inbox.contains("Operational proof"));
        String outsiderInbox = mvc.perform(get(path).session(outsider)).andExpect(status().isOk())
                .andReturn().getResponse().getContentAsString();
        assertFalse(outsiderInbox.contains(notice.toString()));
        mvc.perform(post(path + "/" + notice + "/acknowledge").session(outsider).with(csrf()))
                .andExpect(status().isForbidden());
        mvc.perform(post(path + "/" + notice + "/acknowledge").session(manager))
                .andExpect(status().isForbidden());
        mvc.perform(post(path + "/" + notice + "/acknowledge").session(manager).with(csrf()))
                .andExpect(status().isOk());
        mvc.perform(get(path + "/dispatch-failures").session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(path).param("limit", "101").session(manager)).andExpect(status().isBadRequest());
        assertEquals(2L, fixtures.queryForObject("SELECT count(*) FROM public.project_notification_receipts "
                + "WHERE notification_id=?", Long.class, notice));
    }

    private void verifyNotificationPreferencesHttp(String path, MockHttpSession manager, MockHttpSession outsider)
            throws Exception {
        String preferences = path + "/preferences";
        String parameter = "communicationEnabled";
        String field = "$.communicationEnabled";
        mvc.perform(get(preferences).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath(field).value(true));
        mvc.perform(post(preferences).param(parameter, "false").session(manager))
                .andExpect(status().isForbidden());
        mvc.perform(post(preferences).param(parameter, "false").session(manager).with(csrf()))
                .andExpect(status().isOk()).andExpect(jsonPath(field).value(false));
        mvc.perform(get(preferences).session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath(field).value(false));
        mvc.perform(get(preferences).session(outsider)).andExpect(status().isOk())
                .andExpect(jsonPath(field).value(true));
        mvc.perform(post(preferences).param(parameter, "true").session(manager).with(csrf()))
                .andExpect(status().isOk()).andExpect(jsonPath(field).value(true));
    }

    private void verifyCollaborationHttp(MockHttpSession manager, MockHttpSession outsider, UUID project)
            throws Exception {
        String path = "/api/projects/" + project + "/communications/message";
        MockHttpSession recipient = loginAddress("b4-criteria-recipient@example.invalid");
        UUID recipientId = fixtures.queryForObject("""
                SELECT recipient_user_id FROM public.project_acceptance_recipient_history WHERE project_id=?
                ORDER BY project_version DESC LIMIT 1
                """, UUID.class, project);
        String body = """
                {"body":"Confidential B9 message","recipients":["%s"]}
                """.formatted(recipientId);
        postWorkflow(path, outsider, body, 403);
        mvc.perform(post(path).session(manager).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        postWorkflow(path, manager, body, 200);
        UUID event = fixtures.queryForObject("SELECT event_id FROM public.project_communications WHERE project_id=? "
                + "AND kind='MESSAGE' AND previous_id IS NULL", UUID.class, project);
        mvc.perform(get(path).session(recipient)).andExpect(status().isOk())
                .andExpect(jsonPath("$[0].body").value("Confidential B9 message"));
        mvc.perform(get(path).session(outsider)).andExpect(status().isForbidden());
        String revision = """
                {"previousId":"%s","body":"Corrected B9 message","reason":"Clarification"}
                """.formatted(event);
        postWorkflow(path, recipient, revision, 403);
        assertEquals(List.of(200, 409), raceWorkflowHttp(path, manager, assuranceManagerSession(project), revision));
        String filePath = "/api/project-attachments/events/" + event;
        var file = new org.springframework.mock.web.MockMultipartFile(
                ATTACHMENT_FILE_PARAM, "evidence.txt", ATTACHMENT_TEXT_MEDIA,
                "Private attachment".getBytes(java.nio.charset.StandardCharsets.UTF_8));
        mvc.perform(org.springframework.test.web.servlet.request.MockMvcRequestBuilders.multipart(filePath)
                .file(file).session(manager).with(csrf())).andExpect(status().isOk())
                .andExpect(jsonPath("$.status").value(ATTACHMENT_QUARANTINED));
        UUID attachment = fixtures.queryForObject(
                "SELECT attachment_id FROM public.project_attachments WHERE event_id=?",
                UUID.class, event);
        mvc.perform(get(filePath).session(recipient)).andExpect(status().isOk())
                .andExpect(jsonPath("$[0].status").value(ATTACHMENT_QUARANTINED));
        mvc.perform(get(ATTACHMENT_DOWNLOAD_ROOT + attachment).session(recipient))
                .andExpect(status().isForbidden());
        mvc.perform(get(filePath).session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(ATTACHMENT_DOWNLOAD_ROOT + attachment).session(outsider))
                .andExpect(status().isForbidden());
        verifyIndependentMessageHttp(manager, recipient, outsider, recipientId);
        verifyPortfolioHttp(manager, outsider, project);
    }

    private void verifyIndependentMessageHttp(MockHttpSession manager, MockHttpSession recipient,
            MockHttpSession outsider, UUID recipientId) throws Exception {
        String path = "/api/messages";
        String body = "{\"body\":\"Independent HTTP message\",\"recipients\":[\"" + recipientId + "\"]}";
        mvc.perform(post(path).session(manager).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        postWorkflow(path, manager, body, 200);
        UUID event = fixtures.queryForObject("SELECT event_id FROM public.project_communications "
                + "WHERE project_id IS NULL AND body='Independent HTTP message'", UUID.class);
        mvc.perform(get(path).session(recipient)).andExpect(status().isOk())
                .andExpect(jsonPath("$[0].eventId").value(event.toString()));
        mvc.perform(get(path).session(outsider)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(0));
        mvc.perform(get(path + "/page").param("box", "INBOX").session(recipient))
                .andExpect(status().isOk()).andExpect(jsonPath("$[0].eventId").value(event.toString()));
        mvc.perform(get(path + "/page").param("box", "SENT").session(manager))
                .andExpect(status().isOk()).andExpect(jsonPath("$[0].eventId").value(event.toString()));
        mvc.perform(get(path + "/unread").session(recipient))
                .andExpect(status().isOk()).andExpect(jsonPath("$.unreadCount").value(1));
        mvc.perform(get(path + "/recipients").session(manager))
                .andExpect(status().isOk());
        String state = path + "/" + event + "/state";
        mvc.perform(post(state).param("action", "READ").session(outsider).with(csrf()))
                .andExpect(status().isForbidden());
        mvc.perform(post(state).param("action", "READ").session(recipient).with(csrf()))
                .andExpect(status().isOk()).andExpect(jsonPath("$.read").value(true));
        mvc.perform(post(state).param("action", "ARCHIVE").session(recipient).with(csrf()))
                .andExpect(status().isOk()).andExpect(jsonPath("$.archived").value(true));
        mvc.perform(get(path).session(recipient)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(0));
        mvc.perform(get(path).param("archived", "true").session(recipient)).andExpect(status().isOk())
                .andExpect(jsonPath("$[0].eventId").value(event.toString()));
        mvc.perform(post(state).param("action", "RESTORE").session(recipient).with(csrf()))
                .andExpect(status().isOk()).andExpect(jsonPath("$.archived").value(false));
        UUID author = fixtures.queryForObject("SELECT author_user_id FROM public.project_communications "
                + "WHERE event_id=?", UUID.class, event);
        verifyEditableReplyHttp(path, event, author, manager, recipient, outsider);
    }

    private void verifyEditableReplyHttp(String path, UUID event, UUID author, MockHttpSession manager,
            MockHttpSession recipient, MockHttpSession outsider) throws Exception {
        mvc.perform(get(path + "/page").param("box", "INBOX").session(recipient))
                .andExpect(status().isOk()).andExpect(jsonPath("$[0].replyRecipients[0].id").value(author.toString()));
        mvc.perform(get(path + "/recipients").param("replyToId", event.toString()).session(recipient))
                .andExpect(status().isOk());
        mvc.perform(get(path + "/recipients").param("replyToId", event.toString()).session(outsider))
                .andExpect(status().isForbidden());
        String reply = """
                {"body":"Explicit HTTP reply","replyToId":"%s","recipients":["%s"]}
                """.formatted(event, author);
        postWorkflow(path, outsider, reply, 403);
        postWorkflow(path, recipient, reply, 200);
        mvc.perform(get(path + "/page").param("box", "INBOX").session(manager))
                .andExpect(status().isOk()).andExpect(jsonPath("$[0].body").value("Explicit HTTP reply"))
                .andExpect(jsonPath("$[0].replyToId").value(event.toString()));
        String empty = """
                {"body":"Empty HTTP reply","replyToId":"%s","recipients":[]}
                """.formatted(event);
        postWorkflow(path, recipient, empty, 400);
        String legacyReply = """
                {"body":"Legacy HTTP reply","replyToId":"%s"}
                """.formatted(event);
        postWorkflow(path, recipient, legacyReply, 200);
        mvc.perform(get(path + "/page").param("box", "INBOX").session(manager))
                .andExpect(status().isOk()).andExpect(jsonPath("$[0].body").value("Legacy HTTP reply"))
                .andExpect(jsonPath("$[0].replyToId").value(event.toString()));
    }

    private void verifyRestrictedAssistantMessaging() throws Exception {
        String senderAddress = "d23r1-sender@example.invalid";
        String replierAddress = "d23r1-replier@example.invalid";
        String assistantAddress = "d23r1-assistant@example.invalid";
        UUID senderId = createActor("MEMBER", senderAddress);
        UUID replierId = createActor("MEMBER", replierAddress);
        UUID assistantId = createActor("MEMBER", assistantAddress, "PROJECT_MANAGEMENT_ASSISTANT");
        MockHttpSession sender = loginAddress(senderAddress);
        MockHttpSession replier = loginAddress(replierAddress);
        MockHttpSession assistant = loginAddress(assistantAddress);
        mvc.perform(get("/api/auth/me").session(assistant)).andExpect(status().isOk())
                .andExpect(jsonPath("$.initialAccessRestricted").value(true));
        mvc.perform(get("/api/branding/display").session(assistant)).andExpect(status().isOk())
                .andExpect(jsonPath("$.applicationName").isString())
                .andExpect(jsonPath("$.canManageLogo").doesNotExist());
        mvc.perform(get("/api/organization/branding").session(assistant)).andExpect(status().isForbidden());
        mvc.perform(put("/api/branding/display").session(assistant).with(csrf())).andExpect(status().isForbidden());
        String path = "/api/messages";
        String page = path + "/page";
        String original = """
                {"body":"D23R1 private original","recipients":["%s"]}
                """.formatted(replierId);
        postWorkflow(path, sender, original, 200);
        UUID event = fixtures.queryForObject("SELECT event_id FROM public.project_communications "
                + "WHERE project_id IS NULL AND body='D23R1 private original'", UUID.class);
        assertNotNull(event);
        mvc.perform(get(path + "/recipients").param("replyToId", event.toString())
                .session(replier)).andExpect(status().isOk());
        String priorReply = """
                {"body":"D23R1 earlier private reply","replyToId":"%s","recipients":["%s"]}
                """.formatted(event, senderId);
        postWorkflow(path, replier, priorReply, 200);
        String editedReply = """
                {"body":"D23R1 edited assistant reply","replyToId":"%s","recipients":["%s","%s"]}
                """.formatted(event, senderId, assistantId);
        postWorkflow(path, replier, editedReply, 200);
        UUID edited = fixtures.queryForObject("SELECT event_id FROM public.project_communications "
                + "WHERE project_id IS NULL AND body='D23R1 edited assistant reply'", UUID.class);
        assertNotNull(edited);
        mvc.perform(get(path + "/unread").session(assistant)).andExpect(status().isOk())
                .andExpect(jsonPath("$.unreadCount").value(1));
        mvc.perform(get(page).param("box", "INBOX").session(assistant)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(1))
                .andExpect(jsonPath("$[0].eventId").value(edited.toString()))
                .andExpect(jsonPath("$[0].body").value("D23R1 edited assistant reply"))
                .andExpect(jsonPath("$[0].threadId").value(edited.toString()))
                .andExpect(jsonPath("$[0].replyToId").doesNotExist());
        verifyRestrictedAssistantBoundaries(path, page, event, edited, assistant);
        String response = """
                {"body":"D23R1 assistant response","replyToId":"%s","recipients":["%s"]}
                """.formatted(edited, replierId);
        postWorkflow(path, assistant, response, 200);
        mvc.perform(get(page).param("box", "SENT").session(assistant)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(1))
                .andExpect(jsonPath("$[0].body").value("D23R1 assistant response"));
        mvc.perform(get(page).param("box", "INBOX").session(replier)).andExpect(status().isOk())
                .andExpect(jsonPath("$[0].body").value("D23R1 assistant response"));
    }

    private void verifyRestrictedAssistantBoundaries(String path, String page, UUID original, UUID edited,
            MockHttpSession assistant) throws Exception {
        mvc.perform(get(path + "/recipients").param("replyToId", original.toString()).session(assistant))
                .andExpect(status().isForbidden());
        mvc.perform(post(path + "/" + original + "/state").param("action", "READ")
                .session(assistant).with(csrf())).andExpect(status().isForbidden());
        String state = path + "/" + edited + "/state";
        mvc.perform(post(state).param("action", "READ").session(assistant))
                .andExpect(status().isForbidden());
        mvc.perform(post(state).param("action", "READ").session(assistant).with(csrf()))
                .andExpect(status().isOk()).andExpect(jsonPath("$.read").value(true));
        mvc.perform(get(path + "/unread").session(assistant)).andExpect(status().isOk())
                .andExpect(jsonPath("$.unreadCount").value(0));
        mvc.perform(get(page).param("box", "ARCHIVED").session(assistant)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(0));
        mvc.perform(get(path + "/recipients").param("replyToId", edited.toString()).session(assistant))
                .andExpect(status().isOk());
        for (String deniedPath : List.of("/api/employees", "/api/project-portfolio/metrics",
                "/api/project-portfolio/export", "/api/project-portfolio/export/xlsx",
                "/api/project-portfolio/export/pdf", "/api/project-notifications", "/api/teams")) {
            mvc.perform(get(deniedPath).session(assistant)).andExpect(status().isForbidden());
        }
    }

    private void verifyPortfolioHttp(MockHttpSession manager, MockHttpSession outsider, UUID project) throws Exception {
        String path = "/api/project-portfolio";
        String result = mvc.perform(get(path).param("status", "DELIVERED").session(manager))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        assertTrue(result.contains(project.toString()));
        assertFalse(result.contains("Confidential B9 message"));
        mvc.perform(get(path).session(outsider)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(0));
        mvc.perform(get(path).param("limit", "101").session(manager)).andExpect(status().isBadRequest());
        mvc.perform(get(path + "/capabilities").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.canCreate").value(true));
        mvc.perform(get(path + "/" + project + "/overview").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.projectId").value(project.toString()))
                .andExpect(jsonPath("$.canReadOperational").value(true))
                .andExpect(jsonPath("$.canReadDraft").value(false))
                .andExpect(jsonPath("$.description").doesNotExist());
        mvc.perform(get(path + "/" + project + "/overview").session(outsider))
                .andExpect(status().isForbidden());
        mvc.perform(get("/api/projects/assistant-projects").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.total").value(0));
        mvc.perform(get(path + "/" + project + "/assurance").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.deliveryEvents").value(1))
                .andExpect(jsonPath("$.deliveryHistory.trainingRecords").isNumber())
                .andExpect(jsonPath("$.deliveryHistory.handoverAcknowledgments").isNumber())
                .andExpect(jsonPath("$.correctionSubmissions").isNumber());
        mvc.perform(get(path + "/" + project + "/assurance").session(outsider)).andExpect(status().isForbidden());
        mvc.perform(get(path + "/calendar").param("from", "2027-03-01").param("to", "2027-03-31").session(manager))
                .andExpect(status().isOk());
        mvc.perform(get(path + "/calendar").param("from", "2027-03-31").param("to", "2027-03-01")
                .session(manager)).andExpect(status().isBadRequest());
        mvc.perform(get(path).param("from", "2027-03-31").param("to", "2027-03-01")
                .session(manager)).andExpect(status().isBadRequest());
        mvc.perform(get(path + "/team-workload").session(manager)).andExpect(status().isOk());
        String csv = mvc.perform(get(path + "/export").param("status", "DELIVERED").session(manager))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        assertTrue(csv.startsWith("projectId,name,status,startDate,endDate"));
        assertTrue(csv.contains(project.toString()));
        assertFalse(csv.contains("Corrected B9 message"));
        mvc.perform(get(path + "/count").session(outsider)).andExpect(status().isOk())
                .andExpect(jsonPath("$.total").value(0));
        mvc.perform(get(path + "/autocomplete").session(outsider)).andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(0));
        mvc.perform(get(path + "/metrics").session(outsider)).andExpect(status().isOk())
                .andExpect(jsonPath("$.total").value(0));
        mvc.perform(get(path + "/count").param("status", "DELIVERED").session(manager))
                .andExpect(status().isOk()).andExpect(jsonPath("$.total").isNumber());
        String matches = mvc.perform(get(path + "/autocomplete").param("status", "DELIVERED").session(manager))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        assertTrue(matches.contains(project.toString()));
        mvc.perform(get(path + "/metrics").session(manager)).andExpect(status().isOk())
                .andExpect(jsonPath("$.delivered").isNumber());
        verifyNativePortfolioHttp(manager, outsider, project, path);
    }

    private void verifyNativePortfolioHttp(MockHttpSession manager, MockHttpSession outsider, UUID project,
            String path) throws Exception {
        byte[] xlsx = mvc.perform(get(path + "/export/xlsx").param("status", "DELIVERED").session(manager))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsByteArray();
        try (var book = new org.apache.poi.xssf.usermodel.XSSFWorkbook(new java.io.ByteArrayInputStream(xlsx))) {
            boolean found = false;
            assertEquals("Report Information", book.getSheetName(0));
            assertEquals("Data", book.getSheetName(1));
            assertEquals("projectId", book.getSheet("Data").getRow(0).getCell(0).getStringCellValue());
            String organization = fixtures.queryForObject("SELECT name FROM public.organizations", String.class);
            assertEquals(organization, book.getSheetAt(0).getRow(2).getCell(1).getStringCellValue());
            assertTrue(book.getSheetAt(0).getRow(5).getCell(1).getStringCellValue().contains("Status: Delivered"));
            for (var row : book.getSheet("Data")) {
                found = found || project.toString().equals(row.getCell(0).getStringCellValue());
            }
            assertTrue(found);
        }
        byte[] pdf = mvc.perform(get(path + "/export/pdf").param("status", "DELIVERED").session(manager))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsByteArray();
        try (var document = org.apache.pdfbox.Loader.loadPDF(pdf)) {
            String content = new org.apache.pdfbox.text.PDFTextStripper().getText(document);
            assertTrue(content.contains(project.toString()));
            assertTrue(content.contains("Project Portfolio Report"));
            assertTrue(content.contains("Status: Delivered"));
            assertFalse(content.contains("Confidential B9 message"));
        }
        byte[] empty = mvc.perform(get(path + "/export/pdf").session(outsider))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsByteArray();
        try (var document = org.apache.pdfbox.Loader.loadPDF(empty)) {
            String text = new org.apache.pdfbox.text.PDFTextStripper().getText(document);
            assertFalse(text.contains(project.toString()));
            assertTrue(text.contains("No matching projects"));
        }
        byte[] emptyExcel = mvc.perform(get(path + "/export/xlsx").session(outsider))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsByteArray();
        try (var book = new org.apache.poi.xssf.usermodel.XSSFWorkbook(new java.io.ByteArrayInputStream(emptyExcel))) {
            assertEquals(0, book.getSheet("Data").getLastRowNum());
        }
    }

    private UUID latestDeliveryEvent(UUID project, String operation) {
        return fixtures.queryForObject("""
                SELECT event_id FROM public.project_delivery_history WHERE project_id=? AND operation_code=?
                ORDER BY project_version DESC LIMIT 1
                """, UUID.class, project, operation);
    }

    private static String deliveryReferenceHttp(long version, UUID event) {
        return """
                {"version":%d,"referenceId":"%s","reason":"Acknowledge"}
                """.formatted(version, event);
    }

    private void verifyCancellationHttp(MockHttpSession system, MockHttpSession admin,
            MockHttpSession manager, UUID project) throws Exception {
        String path = "/api/projects/" + project + "/lifecycle";
        long version = publicationVersion(project);
        String body = lifecycleCatalogReason(version);
        mvc.perform(post(path + "/cancel").session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(body)).andExpect(status().isForbidden());
        mvc.perform(post(path + "/cancel").session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(body)).andExpect(status().isForbidden());
        mvc.perform(post(path + "/cancel").session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(body)).andExpect(status().isOk()).andExpect(jsonPath("$.version").value(version + 1));
        mvc.perform(post(path + "/hold").session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(lifecycleCatalogReason(version + 1))).andExpect(status().isConflict());
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT lifecycle_status_code='CANCELLED' AND cancelled_at IS NOT NULL
                AND cancellation_reason_code='OTHER' AND resume_status_code IS NULL
                FROM public.projects WHERE project_id=?
                """, Boolean.class, project)));
    }

    private void verifyEvidenceReviewHttp(MockHttpSession delivery, UUID project, String path,
            UUID evidence, long version) throws Exception {
        String address = "b4-evidence-reviewer@example.invalid";
        UUID reviewer = createActor("MEMBER", address, "PAD_TEAM_MEMBER");
        UUID systemActor = fixtures.queryForObject("SELECT user_id FROM public.users WHERE email=?",
                UUID.class, email("SYSTEM_ADMIN"));
        UUID team = fixtures.queryForObject("""
                SELECT team_id FROM public.project_team_participations
                WHERE project_id=? AND team_function_code='DELIVERY' AND ended_at IS NULL
                """, UUID.class, project);
        new TeamCommandRepository(restricted).joinMember(systemActor, team, reviewer, "Independent evidence review");
        MockHttpSession reviewSession = loginAddress(address);
        String review = path + "/" + evidence + "/review";
        mvc.perform(post(review).session(reviewSession).contentType(MediaType.APPLICATION_JSON)
                .content(decisionBody(version, 2))).andExpect(status().isForbidden());
        mvc.perform(post(review).session(reviewSession).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(decisionBody(version, 2))).andExpect(status().isOk())
                .andExpect(jsonPath("$.version").value(version + 1));
        mvc.perform(get(path).session(delivery)).andExpect(status().isOk())
                .andExpect(jsonPath("$.items[0].reviewStatus").value("APPROVED"));
        mvc.perform(post(path).session(delivery).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content("""
                        {"version":%d,"criterionRevision":2,"externalRecipient":"External customer",
                         "evidenceReference":"Corrected reference"}
                        """.formatted(version + 1))).andExpect(status().isOk());
        UUID replacement = fixtures.queryForObject("""
                SELECT evidence_id FROM public.project_external_acceptance_evidence WHERE project_id=?
                ORDER BY project_version DESC LIMIT 1
                """, UUID.class, project);
        mvc.perform(post(path + "/" + evidence + "/supersede").session(delivery).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content("""
                        {"version":%d,"criterionRevision":2,"replacementId":"%s","reason":"Correct reference"}
                        """.formatted(version + 2, replacement))).andExpect(status().isOk())
                .andExpect(jsonPath("$.version").value(version + 3));
        mvc.perform(get(path).session(reviewSession)).andExpect(status().isOk())
                .andExpect(jsonPath("$.items[0].reviewStatus").value("PENDING"))
                .andExpect(jsonPath("$.items[1].reviewStatus").value("SUPERSEDED"));
    }

    private void verifyEmergencySuccessionHttp(MockHttpSession system, MockHttpSession admin,
            MockHttpSession manager, UUID project, UUID securityActor) throws Exception {
        String path = "/api/projects/" + project + "/management-alternates/PAD";
        UUID incumbent = fixtures.queryForObject("""
                SELECT assignment_id FROM public.project_management_assignments
                WHERE operational_function_code='PROJECT_ASSURANCE_DELIVERY'
                AND assignment_type='PERMANENT' AND ended_at IS NULL
                """, UUID.class);
        UUID candidate = createActor("MEMBER", "b5-acting-pad@example.invalid", "PAD_MANAGER");
        long version = publicationVersion(project);
        String designation = "{\"version\":" + version + ",\"incumbentAssignmentId\":\"" + incumbent
                + "\",\"priority\":1,\"targetId\":\"" + candidate + "\",\"reason\":\"Emergency preparation\"}";
        mvc.perform(post(path + "/designate").session(admin).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(designation)).andExpect(status().isOk());
        String activation = "{\"version\":" + (version + 1) + ",\"incumbentAssignmentId\":\"" + incumbent
                + "\",\"reason\":\"Verified emergency\"}";
        mvc.perform(post(path + "/activate").with(csrf()).contentType(MediaType.APPLICATION_JSON).content(activation))
                .andExpect(status().isUnauthorized());
        mvc.perform(post(path + "/activate").session(admin).contentType(MediaType.APPLICATION_JSON).content(activation))
                .andExpect(status().isForbidden());
        mvc.perform(post(path + "/activate").session(system).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(activation)).andExpect(status().isForbidden());
        mvc.perform(post(path + "/activate").session(manager).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(activation)).andExpect(status().isForbidden());
        mvc.perform(post(path + "/activate").session(admin).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(activation)).andExpect(status().isConflict());
        assertEquals(version + 1, publicationVersion(project));
        UUID grant = fixtures.queryForObject("""
                SELECT role_assignment_id FROM public.project_pad_role_grant_provenance
                WHERE management_assignment_id=?
                """, UUID.class, incumbent);
        assertNotNull(grant);
        mvc.perform(post("/api/security/role-assignments/" + grant + "/revoke").session(system).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content("{\"reason\":\"Verified emergency\"}"))
                .andExpect(status().isOk());
        assertEquals(1, fixtures.queryForObject("""
                SELECT count(*)::integer FROM public.project_management_revocation_history h
                JOIN public.project_management_succession_history s ON s.incumbent_assignment_id=h.assignment_id
                JOIN public.project_management_assignments a ON a.assignment_id=s.acting_assignment_id
                WHERE h.assignment_id=? AND h.actor_user_id=? AND h.outcome='SUCCESSION'
                AND a.user_id=? AND a.assignment_type='ACTING' AND a.ended_at IS NULL
                """, Integer.class, incumbent, securityActor, candidate));
        mvc.perform(post(path + "/activate").session(admin).with(csrf())
                .contentType(MediaType.APPLICATION_JSON).content(activation)).andExpect(status().isConflict());
        mvc.perform(get(path).session(admin)).andExpect(status().isOk())
                .andExpect(jsonPath("$.incumbentAssignmentId").isNotEmpty());
    }

    private void verifyPadDeliveryReplacementHttp(MockHttpSession system, MockHttpSession admin,
            MockHttpSession manager, UUID administrator, UUID securityActor, UUID project) throws Exception {
        MockHttpSession pad = loginAddress("b5-acting-pad@example.invalid");
        UUID oldParticipation = fixtures.queryForObject("""
                SELECT participation_id FROM public.project_team_participations
                WHERE project_id=? AND team_function_code='DELIVERY' AND ended_at IS NULL
                """, UUID.class, project);
        UUID priorVerifier = fixtures.queryForObject("SELECT user_id FROM public.users WHERE email=?",
                UUID.class, "b4-criteria-delivery@example.invalid");
        UUID newVerifier = createActor("MEMBER", "b5-replacement-verifier@example.invalid", "PAD_TEAM_LEAD");
        UUID section = fixtures.queryForObject("""
                SELECT section_id FROM public.project_organizational_sections
                WHERE operational_function_code='PROJECT_ASSURANCE_DELIVERY'
                """, UUID.class);
        TeamCommandRepository teams = new TeamCommandRepository(restricted);
        UUID newTeam = teams.create(securityActor, "Replacement Handover Specialists", null, false, "Create Team");
        UUID membership = teams.joinMember(securityActor, newTeam, newVerifier, "Join Team");
        teams.assignPermanent(securityActor, newTeam, membership, "Appoint lead");
        teams.transition(securityActor, newTeam, "ACTIVE", "Activate Team");
        governanceCommands.classifyTeam(administrator, newTeam, section, "DELIVERY", -1, "Classify Team");
        String resource = "/api/projects/" + project;
        String path = resource + "/team-allocations/replace";
        long version = publicationVersion(project);
        UUID verification = fixtures.queryForObject("""
                SELECT event_id FROM public.project_acceptance_decision_history
                WHERE project_id=? AND actor_user_id=? AND decision_type='VERIFICATION'
                ORDER BY project_version DESC LIMIT 1
                """, UUID.class, project, priorVerifier);
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject(
                "SELECT public.epms_project_acceptance_decision_current(?)", Boolean.class, verification)));
        Integer evidenceCount = fixtures.queryForObject("""
                SELECT count(*)::integer FROM public.project_external_acceptance_evidence WHERE project_id=?
                """, Integer.class, project);
        String body = """
                {"version":%d,"participationId":"%s","targetTeamId":"%s",
                 "reasonCode":"REASSIGNMENT","reason":"Replace Delivery Team"}
                """.formatted(version, oldParticipation, newTeam);
        mvc.perform(post(path).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path).session(pad).with(csrf()).contentType(MediaType.APPLICATION_JSON)
                .content(body.replace(oldParticipation.toString(), UUID.randomUUID().toString())))
                .andExpect(status().isForbidden());
        assertEquals(version, publicationVersion(project));
        mvc.perform(post(path).session(pad).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isOk()).andExpect(jsonPath("$.version").value(version + 1));
        verifyDeliveryReplacementContinuity(manager, project, verification, newTeam, oldParticipation, evidenceCount);
    }

    private void verifyDeliveryReplacementContinuity(MockHttpSession manager, UUID project, UUID verification,
            UUID newTeam, UUID prior, Integer evidenceCount) throws Exception {
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT NOT public.epms_project_acceptance_decision_current(?) AND EXISTS (
                    SELECT 1 FROM public.project_acceptance_invalidation_history
                    WHERE decision_event_id=? AND cause='DELIVERY_VERIFIER_ELIGIBILITY_LOST')
                """, Boolean.class, verification, verification)));
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT EXISTS (SELECT 1 FROM public.project_team_change_history h
                  JOIN public.project_team_participations a ON a.participation_id=h.previous_participation_id
                  JOIN public.project_team_participations b ON b.participation_id=h.replacement_participation_id
                  WHERE h.project_id=? AND a.participation_id=? AND b.team_id=? AND a.ended_at=b.assigned_at
                  AND b.ended_at IS NULL)
                """, Boolean.class, project, prior, newTeam)));
        assertEquals(evidenceCount, fixtures.queryForObject("""
                SELECT count(*)::integer FROM public.project_external_acceptance_evidence WHERE project_id=?
                """, Integer.class, project));
        assertTrue(Boolean.TRUE.equals(fixtures.queryForObject("""
                SELECT (public.epms_project_acceptance_snapshot(project_id,version)->'items'->0
                        ->>'agreementStatus')='AGREED'
                   AND (public.epms_project_acceptance_snapshot(project_id,version)->'items'->0
                        ->>'verificationStatus')='PENDING'
                FROM public.projects WHERE project_id=?
                """, Boolean.class, project)));
        UUID criterion = fixtures.queryForObject("""
                SELECT criterion_id FROM public.project_acceptance_criteria WHERE project_id=?
                """, UUID.class, project);
        String evidencePath = "/api/projects/" + project + "/criteria/" + criterion + "/external-evidence";
        mvc.perform(get(evidencePath).session(manager)).andExpect(status().isForbidden());
        mvc.perform(get(evidencePath).session(loginAddress("b4-criteria-delivery@example.invalid")))
                .andExpect(status().isForbidden());
        mvc.perform(get(evidencePath).session(loginAddress("b5-replacement-verifier@example.invalid")))
                .andExpect(status().isOk()).andExpect(jsonPath("$.items").isNotEmpty());
    }

    private void verifyTeamChangeHttp(MockHttpSession system, MockHttpSession admin,
            MockHttpSession manager, UUID project) throws Exception {
        UUID participation = fixtures.queryForObject("""
                SELECT participation_id FROM public.project_team_participations
                WHERE project_id=? AND team_function_code='DEVELOPMENT' AND ended_at IS NULL
                """, UUID.class, project);
        long version = publicationVersion(project);
        String path = "/api/projects/" + project + "/team-allocations/remove";
        String body = "{\"version\":" + version + ",\"participationId\":\"" + participation
                + "\",\"reasonCode\":\"OTHER\",\"reason\":\"Remove final Team\"}";
        mvc.perform(post(path).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isUnauthorized());
        mvc.perform(post(path).session(manager).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path).session(system).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path).session(admin).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isForbidden());
        mvc.perform(post(path).session(manager).with(csrf()).contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isConflict());
        assertEquals(version, publicationVersion(project));
    }
}
