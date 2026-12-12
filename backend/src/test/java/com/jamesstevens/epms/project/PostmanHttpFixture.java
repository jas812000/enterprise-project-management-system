package com.jamesstevens.epms.project;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.assertNotNull;

import com.jamesstevens.epms.organization.dto.CreateOrganizationRequest;
import com.jamesstevens.epms.organization.service.OrganizationService;
import com.jamesstevens.epms.project.repository.ProjectCommandRepository;
import com.jamesstevens.epms.project.repository.ProjectDraftRepository;
import com.jamesstevens.epms.team.repository.TeamCommandRepository;
import com.jamesstevens.epms.user.dto.CreateUserRequest;
import com.jamesstevens.epms.user.entity.UserCredential;
import com.jamesstevens.epms.user.repository.UserCredentialRepository;
import com.jamesstevens.epms.user.service.UserService;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Duration;
import java.time.Instant;
import java.time.LocalDate;
import java.util.UUID;
import java.util.List;
import javax.sql.DataSource;
import org.json.JSONObject;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.testcontainers.service.connection.ServiceConnection;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;

/** Explicit local fixture for real HTTP authentication and business checks; not a default Surefire test. */
@DirtiesContext(classMode = DirtiesContext.ClassMode.AFTER_CLASS)
@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT,
        properties = {"server.address=127.0.0.1", "spring.flyway.enabled=true",
                "epms.rbac.enabled=true", "epms.project.attachments.enabled=true",
                "epms.project.attachments.scanner.enabled=false",
                "epms.team.notifications.automatic.enabled=false"})
@Testcontainers
class PostmanHttpFixture {
    private static final UUID HUMAN = UUID.fromString("0199a000-0000-7000-8000-000000000001");
    private static final Duration DEADLINE = Duration.ofMinutes(10);

    @Container @ServiceConnection
    static PostgreSQLContainer postgres = new PostgreSQLContainer("postgres:18")
            .withInitScript("rbac-test-db-init.sql");

    @DynamicPropertySource
    static void properties(DynamicPropertyRegistry registry) {
        registry.add("epms.rbac.jdbc-url", postgres::getJdbcUrl);
        registry.add("epms.rbac.username", () -> "epms_rbac_runtime");
        registry.add("epms.rbac.password", () -> "rbac-test-only-local-container-password");
        if (Boolean.getBoolean("epms.postman.branding")) {
            registry.add("epms.project.attachments.scanner.enabled", () -> true);
            registry.add("epms.project.attachments.scanner.jdbc-url", postgres::getJdbcUrl);
            registry.add("epms.project.attachments.scanner.username", () -> "epms_attachment_scanner");
            registry.add("epms.project.attachments.scanner.password",
                    () -> "scanner-test-only-local-container-password");
            registry.add("epms.project.attachments.scanner.port", () -> 3311);
            registry.add("epms.project.attachments.scanner.delay-ms", () -> 500);
        }
    }

    @Autowired DataSource dataSource;
    @Autowired JdbcTemplate fixtures;
    @Autowired @Qualifier("rbacJdbcTemplate") JdbcTemplate restricted;
    @Autowired OrganizationService organizations;
    @Autowired UserService users;
    @Autowired UserCredentialRepository credentials;
    @Autowired PasswordEncoder encoder;
    @Autowired PlatformTransactionManager transactions;
    @Autowired TeamCommandRepository teams;
    @Autowired ProjectCommandRepository governance;
    @Autowired ProjectDraftRepository drafts;
    @Value("${local.server.port}") int port;

    @Test
    void serveDisposableAuthenticationFixture() throws Exception {
        String directory = System.getProperty("epms.postman.fixture-dir");
        assertTrue(directory != null && !directory.isBlank(), "Explicit fixture directory required");
        Path work = Path.of(directory).toRealPath();
        assertTrue(work.startsWith(Path.of(System.getProperty("user.home"), "Downloads").toRealPath()));
        assertTrue(port >= 1024 && port != 8080);
        try (var connection = dataSource.getConnection()) {
            assertEquals(postgres.getJdbcUrl(), connection.getMetaData().getURL(), "Wrong fixture database");
        }
        var restrictedSource = restricted.getDataSource();
        assertNotNull(restrictedSource);
        try (var connection = restrictedSource.getConnection()) {
            assertEquals(postgres.getJdbcUrl(), connection.getMetaData().getURL(), "Wrong restricted database");
        }
        assertEquals("epms_rbac_runtime", restricted.queryForObject("SELECT current_user", String.class));
        assertEquals(0L, fixtures.queryForObject("SELECT count(*) FROM public.organizations", Long.class));
        boolean branding = Boolean.getBoolean("epms.postman.branding");
        organizations.createOrganization(new CreateOrganizationRequest(
                branding ? "Acme Enterprises" : "Postman isolated acceptance",
                branding ? "Fictional engineering and project delivery organization." : "Synthetic"));
        boolean business = Boolean.getBoolean("epms.postman.business");
        JSONObject data = business ? prepareBusiness() : authenticationData();
        data.put("baseUrl", "http://127.0.0.1:" + port);
        Path temporary = Files.createTempFile(work, "fixture-", ".json",
                PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")));
        Path ready = work.resolve("fixture-ready.json");
        try {
            Files.writeString(temporary, data.toString());
            Files.move(temporary, ready, StandardCopyOption.ATOMIC_MOVE);
            Instant deadline = Instant.now().plus(DEADLINE);
            Path stop = work.resolve("fixture-stop");
            while (!Files.exists(stop) && (branding || Instant.now().isBefore(deadline))) {
                Thread.sleep(200);
            }
            assertTrue(Files.exists(stop), "Local fixture driver did not finish before timeout");
            assertEquals("PASS", Files.readString(stop), "Postman acceptance driver did not pass");
            if (business) {
                verifyBusinessState(data);
            }
        } finally {
            Files.deleteIfExists(temporary);
            Files.deleteIfExists(ready);
        }
    }

    private static final String MEMBER = "MEMBER";
    private static final String REASON = "Synthetic HTTP acceptance";
    private static final String PROJECT_NAME = "Postman operational project";
    private static final String TASK_TITLE = "Postman task revised";
    private static final String LABEL_NAME = "Postman category";
    private static final String PROJECT_VERSION_SQL = "SELECT version FROM public.projects WHERE project_id=?";
    private record Actor(UUID id, String address, String password) { }
    private record BusinessActors(Actor system, Actor admin, Actor manager, Actor pad, Actor worker,
                                  Actor lead, Actor delivery, Actor recipient, Actor outsider, Actor teamMember) { }
    private record Allocation(UUID development, UUID review, UUID returned, UUID delivery) { }

    private JSONObject authenticationData() {
        Actor actor = actor(MEMBER);
        JSONObject data = new JSONObject().put("username", actor.address()).put("password", actor.password());
        if (Boolean.getBoolean("epms.postman.authentication-ui")) {
            Actor mandatory = actor(MEMBER, true);
            data.put("userId", actor.id().toString());
            loginData(data, "mandatory", mandatory);
            loginData(data, "administrator", actor("SYSTEM_ADMIN"));
            if (Boolean.getBoolean("epms.postman.branding")) {
                loginData(data, "organizationAdministrator", actor("ORG_ADMIN"));
            }
            loginData(data, "manual", actor(MEMBER, true));
        }
        return data;
    }

    private static String brandingName(String role, boolean mandatory) {
        if (mandatory) {
            return "Password Review";
        }
        return switch (role) {
            case "SYSTEM_ADMIN" -> "System Administrator";
            case "ORG_ADMIN" -> "Organization Administrator";
            default -> "Member";
        };
    }

    private Actor actor(String role) {
        return actor(role, false);
    }

    private Actor actor(String role, boolean mustChangePassword) {
        String address = "postman-" + UUID.randomUUID() + "@example.invalid";
        String password = "Fixture!Aa7-" + UUID.randomUUID();
        UUID id = new TransactionTemplate(transactions).execute(status -> {
            UUID actorId = users.createUser(new CreateUserRequest(null, null, HUMAN,
                    "PM-" + UUID.randomUUID().toString().substring(0, 12),
                    Boolean.getBoolean("epms.postman.branding") ? "Acme" : "Postman",
                    Boolean.getBoolean("epms.postman.branding") ? brandingName(role, mustChangePassword) : "Fixture",
                    address)).userId();
            credentials.saveAndFlush(new UserCredential(actorId, encoder.encode(password), "ARGON2ID", mustChangePassword));
            fixtures.update("""
                    INSERT INTO public.security_user_roles(user_id,role_id)
                    SELECT ?,role_id FROM public.security_roles WHERE code=?
                    """, actorId, role);
            return actorId;
        });
        assertNotNull(id);
        return new Actor(id, address, password);
    }

    private JSONObject prepareBusiness() {
        var a = new BusinessActors(actor("SYSTEM_ADMIN"), actor("ORG_ADMIN"), actor("PROJECT_MANAGER"),
                actor(MEMBER), actor(MEMBER), actor(MEMBER), actor(MEMBER), actor(MEMBER),
                actor(MEMBER), actor(MEMBER));
        Allocation allocation = prepareTeams(a);
        LocalDate today = fixtures.queryForObject("SELECT CURRENT_DATE", LocalDate.class);
        assertNotNull(today);
        UUID project = prepareProject(a, allocation, PROJECT_NAME, today, true);
        UUID other = prepareProject(a, allocation, "Foreign catalog fixture", today, false);
        assertEquals("FINALIZED", new JSONObject(drafts.publish(a.manager().id(), "FINALIZE", other,
                version(other))).getString("setupStatus"));
        String foreign = restricted.queryForObject("SELECT public.epms_label_catalog(?,?,?,?,?,?,?,?,?,?)",
                String.class, a.manager().id(), other, "CREATE", null, null, "Foreign category",
                null, null, null, null);
        UUID participation = fixtures.queryForObject("""
                SELECT participation_id FROM public.project_team_participations
                WHERE project_id=? AND team_id=? AND ended_at IS NULL
                """, UUID.class, project, allocation.development());
        assertNotNull(participation);
        LocalDate workDate = fixtures.queryForObject("""
                SELECT (clock_timestamp() AT TIME ZONE coalesce((SELECT h.zone_name
                FROM public.project_calendar_timezone_history h JOIN public.projects d USING(organization_id)
                WHERE d.project_id=? ORDER BY h.revision DESC LIMIT 1),'UTC'))::date
                """, LocalDate.class, project);
        assertNotNull(workDate);
        JSONObject result = new JSONObject().put("project", project.toString())
                .put("projectVersion", version(project)).put("participation", participation.toString())
                .put("foreignProject", other.toString()).put("foreignLabel", new JSONObject(foreign).getString("label_id"))
                .put("workDate", workDate.toString()).put("dueDate", today.plusDays(20).toString())
                .put("teamMemberId", a.teamMember().id().toString()).put("recipientId", a.recipient().id().toString());
        loginData(result, "system", a.system());
        loginData(result, "manager", a.manager());
        loginData(result, "worker", a.worker());
        loginData(result, "lead", a.lead());
        loginData(result, "recipient", a.recipient());
        loginData(result, "outsider", a.outsider());
        return result;
    }

    private static void loginData(JSONObject result, String key, Actor actor) {
        result.put(key + "Username", actor.address()).put(key + "Password", actor.password())
                .put(key + "Id", actor.id().toString());
    }

    private Allocation prepareTeams(BusinessActors a) {
        UUID development = classifiedTeam(a, a.lead(), "Software Builders", "DEVELOPMENT");
        assertNotNull(teams.joinMember(a.system().id(), development, a.worker().id(), REASON));
        UUID review = classifiedTeam(a, actor(MEMBER), "Compliance Inspectors", "REVIEW");
        UUID returned = classifiedTeam(a, actor(MEMBER), "Deficiency Analysts", "RETURN_ASSESSMENT");
        UUID delivery = classifiedTeam(a, a.delivery(), "Customer Handover Specialists", "DELIVERY");
        return new Allocation(development, review, returned, delivery);
    }

    private UUID classifiedTeam(BusinessActors a, Actor lead, String name, String function) {
        UUID team = teams.create(a.system().id(), name, null, false, REASON);
        assertNotNull(team);
        UUID membership = teams.joinMember(a.system().id(), team, lead.id(), REASON);
        assertNotNull(teams.assignPermanent(a.system().id(), team, membership, REASON));
        assertNotNull(teams.transition(a.system().id(), team, "ACTIVE", REASON));
        UUID section = fixtures.queryForObject("""
                SELECT section_id FROM public.project_organizational_sections WHERE operational_function_code=?
                """, UUID.class, "DEVELOPMENT".equals(function) ? "PROJECT_MANAGEMENT" : "PROJECT_ASSURANCE_DELIVERY");
        assertNotNull(governance.classifyTeam(a.admin().id(), team, section, function, -1, REASON));
        return team;
    }

    private UUID prepareProject(BusinessActors a, Allocation allocation, String name, LocalDate today,
                                boolean appointPad) {
        UUID manager = a.manager().id();
        var draft = drafts.execute(manager, "CREATE", null, null, name, REASON,
                today.minusDays(2), today.plusDays(30), null);
        assertNotNull(draft);
        UUID project = draft.projectId();
        relationship(a.admin().id(), "APPOINT_PM", project, manager);
        if (appointPad) {
            relationship(a.admin().id(), "APPOINT_PAD", project, a.pad().id());
        }
        relationship(manager, "ALLOCATE_TEAM", project, allocation.development());
        for (UUID team : List.of(allocation.review(), allocation.returned(), allocation.delivery())) {
            relationship(a.pad().id(), "ALLOCATE_TEAM", project, team);
        }
        completeCriteria(a, project);
        assertTrue(new JSONObject(drafts.publish(manager, "READINESS_READ", project, null)).getBoolean("ready"),
                "Synthetic project must satisfy actual publication requirements");
        return project;
    }

    private void completeCriteria(BusinessActors a, UUID project) {
        UUID manager = a.manager().id();
        assertNotNull(drafts.schedule(manager, "SAVE", project, version(project), null, "OBJECTIVE",
                "Acceptance objective", null, null, false));
        assertNotNull(drafts.criteria(manager, "SAVE", project, version(project), null,
                "Measured result", "Verified test result", "Test evidence"));
        UUID criterion = fixtures.queryForObject("""
                SELECT criterion_id FROM public.project_acceptance_criteria WHERE project_id=?
                """, UUID.class, project);
        assertNotNull(drafts.acceptanceDecision(manager, "DESIGNATE", project, version(project),
                a.recipient().id(), null, null, REASON));
        assertNotNull(drafts.acceptanceDecision(a.recipient().id(), "AGREEMENT", project, version(project),
                criterion, 1L, true, REASON));
        assertNotNull(drafts.acceptanceDecision(a.delivery().id(), "VERIFICATION", project, version(project),
                criterion, 1L, true, REASON));
    }

    private void relationship(UUID actor, String operation, UUID project, UUID target) {
        long before = version(project);
        assertEquals(before + 1, drafts.initialRelationship(actor, operation, project, before, target, REASON));
    }

    private long version(UUID project) {
        Long value = fixtures.queryForObject(PROJECT_VERSION_SQL, Long.class, project);
        assertNotNull(value);
        return value;
    }

    private void verifyBusinessState(JSONObject data) {
        UUID project = UUID.fromString(data.getString("project"));
        assertEquals("IN_PROGRESS", fixtures.queryForObject("""
                SELECT lifecycle_status_code FROM public.projects WHERE project_id=?
                """, String.class, project));
        UUID task = fixtures.queryForObject("SELECT task_id FROM public.tasks WHERE project_id=? AND title=?",
                UUID.class, project, TASK_TITLE);
        assertNotNull(task);
        assertEquals("COMPLETED", fixtures.queryForObject("SELECT lifecycle_status_code FROM public.tasks WHERE task_id=?",
                String.class, task));
        assertEquals(90, fixtures.queryForObject("SELECT duration_minutes FROM public.time_entries WHERE task_id=?",
                Integer.class, task));
        assertEquals(Boolean.TRUE, fixtures.queryForObject("SELECT is_archived FROM public.labels WHERE project_id=? AND name=?",
                Boolean.class, project, LABEL_NAME));
        assertEquals(0L, fixtures.queryForObject("SELECT count(*) FROM public.task_labels WHERE task_id=? AND removed_at IS NULL",
                Long.class, task));
        assertEquals(1L, fixtures.queryForObject("""
                SELECT count(*) FROM public.project_attachments a JOIN public.project_attachment_quarantine q USING(attachment_id)
                WHERE a.task_id=? AND NOT EXISTS (SELECT 1 FROM public.project_attachment_scan_history s WHERE s.attachment_id=a.attachment_id)
                """, Long.class, task));
    }
}
