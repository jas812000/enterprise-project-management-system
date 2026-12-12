package com.jamesstevens.epms.security.service;

import com.jamesstevens.epms.user.service.UserCredentialService;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.testcontainers.service.connection.ServiceConnection;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.mail.MailSendException;
import org.springframework.mail.SimpleMailMessage;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.when;

/** Disposable PostgreSQL acceptance for the protected ordinary recovery core. */
@SpringBootTest
@Testcontainers
class PasswordRecoveryIntegrationTest {
    private static final String CURRENT = "Fixture current password " + UUID.randomUUID();
    private static final String REPLACEMENT = "Fixture replacement password " + UUID.randomUUID();
    private static final String REQUESTED = "PASSWORD_RECOVERY_REQUESTED";
    private static final String REPEATED = "PASSWORD_RECOVERY_REPEATED";
    private static final String PRIORITY = "PASSWORD_RECOVERY_PRIORITY";
    private static final String PRIVILEGED = "PASSWORD_RECOVERY_PRIVILEGED";

    @Container @ServiceConnection
    static PostgreSQLContainer postgres = new PostgreSQLContainer("postgres:18").withInitScript("test-db-init.sql");

    @Autowired private JdbcTemplate jdbc;
    @Autowired private RecoveryRepository repository;
    @Autowired private UserCredentialService credentials;
    @Autowired private AuthenticationSecurityAuditService audit;
    @Autowired private AuthenticationRateLimitService rateLimit;
    @MockitoBean private PasswordScreeningDecisionService screening;
    private UUID organization;
    private final AuthenticationTokenMaterial tokens = new AuthenticationTokenMaterial();

    private record Account(UUID id, String email) { }

    @BeforeEach
    void prepare() {
        // Isolate each test from prior pending notices; this database is disposable.
        jdbc.update("""
                UPDATE authentication_recovery_notices SET cancelled_at=clock_timestamp(),
                lease_id=NULL,lease_until=NULL WHERE delivered_at IS NULL AND cancelled_at IS NULL
                """);
        when(screening.decide(anyString())).thenReturn(PasswordScreeningDecisionService.Decision.VERIFIED);
        List<UUID> ids = jdbc.queryForList("SELECT organization_id FROM organizations LIMIT 1", UUID.class);
        organization = ids.isEmpty() ? jdbc.queryForObject(
                "INSERT INTO organizations(name) VALUES ('Recovery fixture') RETURNING organization_id", UUID.class)
                : ids.getFirst();
    }

    private Account account(boolean active) {
        String email = UUID.randomUUID() + "@example.invalid";
        UUID id = jdbc.queryForObject("""
                INSERT INTO users(organization_id,account_type_id,first_name,last_name,email,is_active)
                SELECT ?,account_type_id,'Recovery','Fixture',?,? FROM account_types WHERE code='HUMAN'
                RETURNING user_id
                """, UUID.class, organization, email, active);
        credentials.createCredential(id, CURRENT, false);
        return new Account(id, email);
    }

    private void role(Account account, String code) {
        jdbc.update("""
                INSERT INTO security_user_roles(user_id,role_id,granted_by_user_id)
                SELECT ?,role_id,? FROM security_roles WHERE code=?
                """, account.id(), account.id(), code);
    }

    private RecoveryRepository.RequestResult issue(Account account, AuthenticationTokenMaterial.Token token) {
        return repository.request(account.email(), audit.recoveryAccountDigest(account.email()), token.hash(),
                audit.recoveryAccountDigest("synthetic-test-source"));
    }

    @Test
    void rollingWindowLimitsEmailsAndEscalatesEveryAdditionalAttempt() {
        Account account = account(true);
        String[] expected = {REQUESTED, REPEATED, REPEATED, PRIORITY, PRIORITY};
        for (int i=0; i<expected.length; i++) {
            RecoveryRepository.RequestResult result = issue(account, tokens.generate());
            assertEquals(i+1, result.attempts());
            assertEquals(expected[i], result.eventType());
            if (i<3) {
                assertEquals(account.email(), result.deliveryEmail());
            } else {
                assertNull(result.deliveryEmail());
            }
        }
        assertEquals(3, jdbc.queryForObject("""
                SELECT count(*) FROM authentication_recovery_requests WHERE target_user_id=? AND token_hash IS NOT NULL
                """, Integer.class, account.id()));
        assertEquals(2, jdbc.queryForObject("""
                SELECT count(*) FROM authentication_security_events WHERE target_user_id=? AND event_type=?
                """, Integer.class, account.id(), PRIORITY));
        // Move all attempts outside the monitoring window, retaining their exact five-minute lifetimes.
        jdbc.update("""
                UPDATE authentication_recovery_requests SET requested_at=requested_at-interval '16 minutes',
                expires_at=expires_at-interval '16 minutes' WHERE target_user_id=?
                """, account.id());
        assertEquals(1, issue(account, tokens.generate()).attempts());
    }

    @Test
    void completionIsSingleUseChangesCredentialAndRevokesPersistentSessions() {
        Account account = account(true);
        AuthenticationTokenMaterial.Token first = tokens.generate();
        AuthenticationTokenMaterial.Token other = tokens.generate();
        issue(account, first);
        issue(account, other);
        UUID session = jdbc.queryForObject("""
                SELECT public.epms_auth_servlet_register(user_id,password_changed_at)
                FROM user_credentials WHERE user_id=?
                """, UUID.class, account.id());
        assertNotNull(session);
        UserCredentialService.RecoveryCompletion completed = credentials.recoverPassword(first.hash(), REPLACEMENT);
        assertNotNull(completed);
        assertEquals(account.id(), completed.userId());
        assertNotNull(completed.eventId());
        assertTrue(credentials.verifyPassword(account.id(), REPLACEMENT));
        assertFalse(credentials.verifyPassword(account.id(), CURRENT));
        assertFalse(Boolean.TRUE.equals(jdbc.queryForObject("SELECT public.epms_auth_servlet_validate(?,?)",
                Boolean.class, account.id(), session)));
        assertNotNull(jdbc.queryForObject("SELECT revoked_at FROM user_auth_sessions WHERE session_id=?",
                java.time.OffsetDateTime.class, session));
        assertNull(credentials.recoverPassword(first.hash(), CURRENT));
        assertNull(credentials.recoverPassword(other.hash(), CURRENT));
        assertEquals(1, jdbc.queryForObject("""
                SELECT count(*) FROM authentication_security_events WHERE target_user_id=?
                AND event_type='PASSWORD_RECOVERY_COMPLETED'
                """, Integer.class, account.id()));
    }

    @Test
    void expiryPrivilegedAccountsAndChangedAuthorityCannotResetPasswords() {
        Account ordinary = account(true);
        AuthenticationTokenMaterial.Token expired = tokens.generate();
        issue(ordinary, expired);
        jdbc.update("""
                UPDATE authentication_recovery_requests SET requested_at=requested_at-interval '6 minutes',
                expires_at=expires_at-interval '6 minutes' WHERE token_hash=?
                """, expired.hash());
        assertNull(credentials.recoverPassword(expired.hash(), REPLACEMENT));
        assertEquals(1, jdbc.queryForObject("""
                SELECT count(*) FROM authentication_security_events WHERE target_user_id=?
                AND event_type='PASSWORD_RECOVERY_EXPIRED'
                """, Integer.class, ordinary.id()));
        AuthenticationTokenMaterial.Token beforeGrant = tokens.generate();
        issue(ordinary, beforeGrant);
        role(ordinary, "CYBERSECURITY");
        assertNull(credentials.recoverPassword(beforeGrant.hash(), REPLACEMENT));
        RecoveryRepository.RequestResult rejected = issue(ordinary, tokens.generate());
        assertEquals(PRIVILEGED, rejected.eventType());
        assertNull(rejected.deliveryEmail());
        assertTrue(credentials.verifyPassword(ordinary.id(), CURRENT));
        Account inactive = account(false);
        assertNull(issue(inactive, tokens.generate()).deliveryEmail());
        for (String privilegedRole : List.of("SYSTEM_ADMIN", "ORG_ADMIN", "AUDITOR")) {
            Account privileged = account(true);
            role(privileged, privilegedRole);
            assertEquals(PRIVILEGED, issue(privileged, tokens.generate()).eventType());
            assertNull(issue(privileged, tokens.generate()).deliveryEmail());
        }
    }

    @Test
    void reuseOrScreeningFailureDoesNotConsumeTokenOrChangeCredential() {
        Account account = account(true);
        AuthenticationTokenMaterial.Token token = tokens.generate();
        issue(account, token);
        assertThrows(IllegalArgumentException.class, () -> credentials.recoverPassword(token.hash(), CURRENT));
        when(screening.decide(anyString())).thenReturn(PasswordScreeningDecisionService.Decision.REJECT_COMPROMISED);
        assertThrows(IllegalArgumentException.class, () -> credentials.recoverPassword(token.hash(), REPLACEMENT));
        when(screening.decide(anyString())).thenReturn(PasswordScreeningDecisionService.Decision.PROVISIONAL_REQUIRED);
        assertThrows(IllegalArgumentException.class, () -> credentials.recoverPassword(token.hash(), REPLACEMENT));
        assertTrue(credentials.verifyPassword(account.id(), CURRENT));
        when(screening.decide(anyString())).thenReturn(PasswordScreeningDecisionService.Decision.VERIFIED);
        assertNotNull(credentials.recoverPassword(token.hash(), REPLACEMENT));
    }

    @Test
    void notificationRoutingIsMandatoryAndOnlyOwnerReceivesResetSecret() {
        Account account = account(true);
        Account systemAdmin = account(true);
        Account cybersecurity = account(true);
        Account member = account(true);
        role(systemAdmin, "SYSTEM_ADMIN");
        role(cybersecurity, "CYBERSECURITY");
        role(member, "MEMBER");
        List<SimpleMailMessage> delivered = new ArrayList<>();
        RecoveryMailer mailer = new RecoveryMailer(delivered::add, "epms@example.invalid", "http://127.0.0.1:5173");
        PasswordRecoveryService service = new PasswordRecoveryService(
                repository, credentials, audit, rateLimit, mailer);
        MockHttpServletRequest request = new MockHttpServletRequest();
        request.setRemoteAddr("192.0.2.1");
        service.request(account.email(), request);
        drainNotices(new RecoveryNoticeWorker(jdbc, mailer));
        List<SimpleMailMessage> ownerMessages = delivered.stream().filter(
                message -> account.email().equals(message.getTo()[0])).toList();
        assertEquals(1, ownerMessages.size());
        String link = ownerMessages.getFirst().getText().lines().filter(
                line -> line.contains("/reset-password#token=")).findFirst().orElseThrow();
        String token = link.substring(link.indexOf("#token=")+7);
        assertTrue(delivered.stream().anyMatch(message -> systemAdmin.email().equals(message.getTo()[0])));
        assertTrue(delivered.stream().anyMatch(message -> cybersecurity.email().equals(message.getTo()[0])));
        assertFalse(delivered.stream().anyMatch(message -> member.email().equals(message.getTo()[0])));
        assertFalse(delivered.stream().filter(message -> !account.email().equals(message.getTo()[0]))
                .anyMatch(message -> message.getText().contains(token)));
        delivered.clear();
        assertTrue(service.complete(token, REPLACEMENT, request));
        drainNotices(new RecoveryNoticeWorker(jdbc, mailer));
        for (Account expected : List.of(account, systemAdmin, cybersecurity)) {
            assertTrue(delivered.stream().anyMatch(message -> expected.email().equals(message.getTo()[0])));
        }
        assertFalse(delivered.stream().anyMatch(message -> message.getText().contains(token)));
    }

    private void drainNotices(RecoveryNoticeWorker worker) {
        int count = jdbc.queryForObject("""
                SELECT count(*) FROM authentication_recovery_notices
                WHERE delivered_at IS NULL AND cancelled_at IS NULL
                """, Integer.class);
        for (int i=0; i<count; i++) {
            worker.deliverOne();
        }
    }

    @Test
    void securityNoticeSurvivesTransportFailureAndRetries() {
        Account owner = account(true);
        Account security = account(true);
        role(security, "CYBERSECURITY");
        RecoveryRepository.RequestResult result = issue(owner, tokens.generate());
        RecoveryMailer failing = new RecoveryMailer(message -> {
            throw new MailSendException("Synthetic transport failure");
        }, "epms@example.invalid", "http://127.0.0.1:5173");
        drainNotices(new RecoveryNoticeWorker(jdbc, failing));
        assertEquals(1, jdbc.queryForObject("""
                SELECT attempts FROM authentication_recovery_notices WHERE event_id=? AND recipient_id=?
                AND delivered_at IS NULL AND next_attempt_at>clock_timestamp() AND lease_id IS NULL
                """, Integer.class, result.eventId(), security.id()));
        jdbc.update("""
                UPDATE authentication_recovery_notices SET next_attempt_at=clock_timestamp()
                WHERE event_id=? AND delivered_at IS NULL
                """, result.eventId());
        List<SimpleMailMessage> delivered = new ArrayList<>();
        RecoveryMailer recovered = new RecoveryMailer(delivered::add,
                "epms@example.invalid", "http://127.0.0.1:5173");
        drainNotices(new RecoveryNoticeWorker(jdbc, recovered));
        assertTrue(delivered.stream().anyMatch(message -> security.email().equals(message.getTo()[0])));
        assertEquals(2, jdbc.queryForObject("""
                SELECT attempts FROM authentication_recovery_notices WHERE event_id=? AND recipient_id=?
                AND delivered_at IS NOT NULL AND lease_id IS NULL
                """, Integer.class, result.eventId(), security.id()));
    }

    @Test
    void revokedRecipientIsNotSentQueuedNoticeAndStaleLeaseCannotAcknowledge() {
        Account owner = account(true);
        Account security = account(true);
        role(security, "CYBERSECURITY");
        RecoveryRepository.RequestResult result = issue(owner, tokens.generate());
        jdbc.update("""
                UPDATE security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id=?
                WHERE user_id=? AND revoked_at IS NULL
                """, security.id(), security.id());
        List<SimpleMailMessage> delivered = new ArrayList<>();
        RecoveryMailer mailer = new RecoveryMailer(delivered::add,
                "epms@example.invalid", "http://127.0.0.1:5173");
        drainNotices(new RecoveryNoticeWorker(jdbc, mailer));
        assertFalse(delivered.stream().anyMatch(message -> security.email().equals(message.getTo()[0])));
        UUID notice = jdbc.queryForObject("""
                SELECT notice_id FROM authentication_recovery_notices WHERE event_id=? AND recipient_id=?
                AND cancelled_at IS NOT NULL AND delivered_at IS NULL
                """, UUID.class, result.eventId(), security.id());
        assertFalse(Boolean.TRUE.equals(jdbc.queryForObject(
                "SELECT public.epms_recovery_notice_finish(?,?,true)", Boolean.class, notice, UUID.randomUUID())));
    }

    @Test
    void failedEmailInvalidatesLinkAndRetainsAuditEvidence() {
        Account account = account(true);
        List<SimpleMailMessage> attempted = new ArrayList<>();
        RecoveryMailer mailer = new RecoveryMailer(message -> {
            attempted.add(message);
            throw new MailSendException("Synthetic transport failure");
        }, "epms@example.invalid", "http://127.0.0.1:5173");
        PasswordRecoveryService service = new PasswordRecoveryService(
                repository, credentials, audit, rateLimit, mailer);
        MockHttpServletRequest request = new MockHttpServletRequest();
        request.setRemoteAddr("192.0.2.2");
        service.request(account.email(), request);
        assertFalse(attempted.isEmpty());
        assertEquals(1, jdbc.queryForObject("""
                SELECT count(*) FROM authentication_recovery_requests WHERE target_user_id=? AND consumed_at IS NOT NULL
                """, Integer.class, account.id()));
        assertEquals(1, jdbc.queryForObject("""
                SELECT count(*) FROM authentication_security_events WHERE target_user_id=?
                AND event_type='PASSWORD_RECOVERY_DELIVERY_FAILED' AND reason='RESET_EMAIL_FAILED'
                """, Integer.class, account.id()));
        assertTrue(credentials.verifyPassword(account.id(), CURRENT));
    }

    @Test
    void protectedTablesAndFunctionsRetainRestrictedCallerBoundary() {
        for (String role : List.of("epms_app", "epms_rbac_runtime", "epms_bootstrap_runtime",
                "epms_attachment_scanner")) {
            for (String privilege : List.of("SELECT", "INSERT", "UPDATE", "DELETE")) {
                assertFalse(Boolean.TRUE.equals(jdbc.queryForObject("""
                        SELECT has_table_privilege(CAST(? AS name),'public.authentication_recovery_requests',?)
                        """, Boolean.class, role, privilege)));
                assertFalse(Boolean.TRUE.equals(jdbc.queryForObject("""
                        SELECT has_table_privilege(CAST(? AS name),'public.authentication_recovery_notices',?)
                        """, Boolean.class, role, privilege)));
            }
        }
        for (String signature : List.of("public.epms_recovery_request(text,text,bytea,text)",
                "public.epms_recovery_consume(bytea)", "public.epms_recovery_delivery_failed(bytea)",
                "public.epms_recovery_notice_recipients(uuid)", "public.epms_recovery_notice_claim()",
                "public.epms_recovery_notice_finish(uuid,uuid,boolean)")) {
            assertTrue(Boolean.TRUE.equals(jdbc.queryForObject("""
                    SELECT pg_get_userbyid(p.proowner)='epms_auth_function_owner' AND p.prosecdef
                    AND p.proconfig @> ARRAY['search_path=pg_catalog']::text[]
                    AND has_function_privilege('epms_app',p.oid,'EXECUTE')
                    AND NOT has_function_privilege('epms_rbac_runtime',p.oid,'EXECUTE')
                    AND NOT has_function_privilege('epms_bootstrap_runtime',p.oid,'EXECUTE')
                    AND NOT has_function_privilege('epms_attachment_scanner',p.oid,'EXECUTE')
                    AND NOT EXISTS (SELECT 1 FROM aclexplode(p.proacl) a
                        WHERE a.grantee=0 AND a.privilege_type='EXECUTE')
                    FROM pg_proc p WHERE p.oid=CAST(? AS regprocedure)
                    """, Boolean.class, signature)));
        }
    }
    private UUID assistedCase(Account initiator, Account target, String mode, boolean verified) {
        return repository.startAssistance(initiator.id(), target.email(), audit.recoveryAccountDigest(target.email()),
                mode, "fixture-ticket", verified);
    }

    @Test
    void verifiedAssistedRecoveryRequiresTwoCurrentIndependentAdministrators() {
        Account initiator = account(true);
        Account approver = account(true);
        Account target = account(true);
        Account member = account(true);
        role(initiator, "CYBERSECURITY");
        role(approver, "SYSTEM_ADMIN");
        role(target, "ORG_ADMIN");
        assertNull(issue(target, tokens.generate()).deliveryEmail());
        assertNull(assistedCase(member, target, "ADMIN_ASSISTED", true));
        assertNull(assistedCase(initiator, initiator, "ADMIN_ASSISTED", true));
        assertNull(assistedCase(initiator, target, "ADMIN_ASSISTED", false));
        UUID recoveryCase = assistedCase(initiator, target, "ADMIN_ASSISTED", true);
        assertNotNull(recoveryCase);
        assertNull(repository.inspectAssistance(member.id(), recoveryCase));
        assertFalse(repository.inspectAssistance(initiator.id(), recoveryCase).canApprove());
        assertTrue(repository.inspectAssistance(approver.id(), recoveryCase).canApprove());
        assertTrue(repository.pendingAssistance(approver.id()).stream().anyMatch(c -> c.caseId().equals(recoveryCase)));
        assertFalse(repository.pendingAssistance(initiator.id()).stream().anyMatch(c -> c.caseId().equals(recoveryCase)));
        assertFalse(repository.pendingAssistance(target.id()).stream().anyMatch(c -> c.caseId().equals(recoveryCase)));
        assertTrue(repository.pendingAssistance(member.id()).isEmpty());
        assertNull(repository.approveAssistance(initiator.id(), recoveryCase, "fixture", true, tokens.generate().hash()));
        assertNull(repository.approveAssistance(target.id(), recoveryCase, "fixture", true, tokens.generate().hash()));
        assertNull(repository.approveAssistance(approver.id(), recoveryCase, "fixture", false, tokens.generate().hash()));
        AuthenticationTokenMaterial.Token approved = tokens.generate();
        assertEquals(target.email(), repository.approveAssistance(approver.id(), recoveryCase,
                "independent-ticket", true, approved.hash()));
        assertNull(repository.approveAssistance(approver.id(), recoveryCase, "fixture", true, tokens.generate().hash()));
        assertFalse(repository.pendingAssistance(approver.id()).stream().anyMatch(c -> c.caseId().equals(recoveryCase)));
        assertNotNull(credentials.recoverPassword(approved.hash(), REPLACEMENT));
        assertTrue(credentials.verifyPassword(target.id(), REPLACEMENT));
        assertNull(credentials.recoverPassword(approved.hash(), CURRENT));
        assertEquals("ADMIN_ASSISTED", jdbc.queryForObject("""
                SELECT reason FROM authentication_security_events WHERE target_user_id=?
                AND event_type='PASSWORD_RECOVERY_COMPLETED'
                """, String.class, target.id()));
    }

    @Test
    void emergencyRecoveryWorksWithoutAnotherSystemAdminAndRechecksAuthority() {
        Account initiator = account(true);
        Account approver = account(true);
        Account target = account(true);
        Account member = account(true);
        role(initiator, "CYBERSECURITY");
        role(approver, "CYBERSECURITY");
        role(target, "SYSTEM_ADMIN");
        assertNull(assistedCase(initiator, member, "EMERGENCY", true));
        UUID recoveryCase = assistedCase(initiator, target, "EMERGENCY", true);
        assertNotNull(recoveryCase);
        AuthenticationTokenMaterial.Token approved = tokens.generate();
        assertEquals(target.email(), repository.approveAssistance(approver.id(), recoveryCase,
                "independent-ticket", true, approved.hash()));
        jdbc.update("""
                UPDATE security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id=?
                WHERE user_id=? AND revoked_at IS NULL
                """, initiator.id(), approver.id());
        assertNull(credentials.recoverPassword(approved.hash(), REPLACEMENT));
        assertTrue(credentials.verifyPassword(target.id(), CURRENT));
        Account otherApprover = account(true);
        role(otherApprover, "CYBERSECURITY");
        UUID secondCase = assistedCase(initiator, target, "EMERGENCY", true);
        assertNotNull(secondCase);
        AuthenticationTokenMaterial.Token secondToken = tokens.generate();
        assertEquals(target.email(), repository.approveAssistance(otherApprover.id(), secondCase,
                "independent-ticket", true, secondToken.hash()));
        assertNotNull(credentials.recoverPassword(secondToken.hash(), REPLACEMENT));
        assertEquals("EMERGENCY", jdbc.queryForObject("""
                SELECT reason FROM authentication_security_events WHERE target_user_id=?
                AND event_type='PASSWORD_RECOVERY_COMPLETED'
                """, String.class, target.id()));
    }

    @Test
    void assistedRecoveryPreservesDeadlineRateLimitAndAccountEligibility() {
        Account initiator = account(true);
        Account approver = account(true);
        Account target = account(true);
        Account inactive = account(false);
        role(initiator, "CYBERSECURITY");
        role(approver, "CYBERSECURITY");
        assertNull(assistedCase(initiator, inactive, "ADMIN_ASSISTED", true));
        UUID recoveryCase = assistedCase(initiator, target, "ADMIN_ASSISTED", true);
        assertNotNull(recoveryCase);
        jdbc.update("""
                UPDATE authentication_recovery_assistance SET initiated_at=initiated_at-interval '16 minutes',
                expires_at=expires_at-interval '16 minutes' WHERE case_id=?
                """, recoveryCase);
        assertNull(repository.approveAssistance(approver.id(), recoveryCase, "fixture", true, tokens.generate().hash()));
        UUID currentCase = assistedCase(initiator, target, "ADMIN_ASSISTED", true);
        assertNotNull(currentCase);
        issue(target, tokens.generate());
        issue(target, tokens.generate());
        issue(target, tokens.generate());
        assertNull(repository.approveAssistance(approver.id(), currentCase, "fixture", true, tokens.generate().hash()));
        assertEquals(1, jdbc.queryForObject("""
                SELECT count(*) FROM authentication_security_events WHERE target_user_id=?
                AND event_type='PASSWORD_RECOVERY_PRIORITY'
                """, Integer.class, target.id()));
        assertFalse(Boolean.TRUE.equals(jdbc.queryForObject("""
                SELECT has_table_privilege('epms_app','public.authentication_recovery_assistance','SELECT')
                """, Boolean.class)));
    }

    @Test
    void assistedInitiationCreatesOneUnverifiedRequestAndNotifiesOnlyEligibleOfficers() {
        Account target = account(true);
        Account officer = account(true);
        Account ordinary = account(true);
        role(target, "ORG_ADMIN");
        role(officer, "CYBERSECURITY");
        String source = audit.recoveryAccountDigest("synthetic-assisted-source");
        String digest = audit.recoveryAccountDigest(target.email());
        assertTrue(repository.requestAssisted(target.email(), digest, source));
        assertFalse(repository.requestAssisted(target.email(), digest, source));
        String unknown = UUID.randomUUID() + "@example.invalid";
        assertFalse(repository.requestAssisted(unknown, audit.recoveryAccountDigest(unknown), source));
        assertEquals(1, jdbc.queryForObject("SELECT count(*) FROM authentication_assisted_recovery_requests WHERE target_user_id=?",
                Integer.class, target.id()));
        assertEquals(0, jdbc.queryForObject("SELECT count(*) FROM authentication_recovery_requests WHERE target_user_id=? AND token_hash IS NOT NULL",
                Integer.class, target.id()));
        List<UUID> recipients = jdbc.queryForList("""
                SELECT n.recipient_id FROM authentication_recovery_notices n
                JOIN authentication_security_events e USING(event_id)
                WHERE e.target_user_id=? AND e.event_type='PASSWORD_RECOVERY_ASSISTANCE_REQUESTED'
                """, UUID.class, target.id());
        assertTrue(recipients.contains(officer.id()));
        assertFalse(recipients.contains(target.id()));
        assertFalse(recipients.contains(ordinary.id()));
    }

    @Test
    void noticeClaimReadsOnlyRequiredAuditColumns() {
        for (String column : List.of("event_id", "correlation_id", "reason")) {
            assertTrue(Boolean.TRUE.equals(jdbc.queryForObject("""
                    SELECT has_column_privilege('epms_auth_function_owner',
                     'public.authentication_security_events', ?, 'SELECT')
                    """, Boolean.class, column)));
        }
        assertFalse(Boolean.TRUE.equals(jdbc.queryForObject("""
                SELECT has_table_privilege('epms_auth_function_owner',
                 'public.authentication_security_events', 'SELECT')
                """, Boolean.class)));
        assertFalse(Boolean.TRUE.equals(jdbc.queryForObject("""
                SELECT has_column_privilege('epms_auth_function_owner',
                 'public.authentication_security_events', 'account_lookup_hmac', 'SELECT')
                """, Boolean.class)));
    }

    @Test
    void assistedNoticeWorkerDeliversCurrentStageAndCancelsIneligibleRecipients() {
        Account owner = account(true);
        Account first = account(true);
        Account second = account(true);
        Account revoked = account(true);
        role(first, "ORG_ADMIN");
        role(second, "CYBERSECURITY");
        role(revoked, "CYBERSECURITY");
        UUID request = requestForTemporaryRecovery(owner);
        List<SimpleMailMessage> delivered = new ArrayList<>();
        RecoveryMailer mailer = new RecoveryMailer(delivered::add,
                "epms@example.invalid", "http://127.0.0.1:5173");
        RecoveryNoticeWorker worker = new RecoveryNoticeWorker(jdbc, mailer);
        drainNotices(worker);
        assertTrue(delivered.stream().anyMatch(message -> first.email().equals(message.getTo()[0])));
        assertTrue(delivered.stream().anyMatch(message -> second.email().equals(message.getTo()[0])));
        assertFalse(delivered.stream().anyMatch(message -> owner.email().equals(message.getTo()[0])));
        delivered.clear();
        assertTrue(stagedApproval(first, request, "FIRST"));
        jdbc.update("""
                UPDATE security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id=? WHERE user_id=?
                """, revoked.id(), revoked.id());
        drainNotices(worker);
        assertTrue(delivered.stream().anyMatch(message -> second.email().equals(message.getTo()[0])));
        assertFalse(delivered.stream().anyMatch(message -> first.email().equals(message.getTo()[0])));
        assertFalse(delivered.stream().anyMatch(message -> revoked.email().equals(message.getTo()[0])));
        assertFalse(delivered.stream().anyMatch(message -> owner.email().equals(message.getTo()[0])));
        assertTrue(delivered.stream().noneMatch(message -> message.getText().contains("/reset-password")));
        assertEquals(1, jdbc.queryForObject("""
                SELECT count(*) FROM authentication_recovery_notices n
                JOIN authentication_security_events e USING(event_id)
                WHERE e.correlation_id=? AND e.reason='AWAITING_SECOND_APPROVAL'
                 AND n.recipient_id=? AND n.cancelled_at IS NOT NULL AND n.delivered_at IS NULL
                """, Integer.class, request, revoked.id()));
    }

    @Test
    void stagedApprovalsRestrictOrganizationAdministratorsAndRequireIndependentOfficers() {
        Account owner = account(true);
        Account orgAdmin = account(true);
        Account cyber = account(true);
        Account privileged = account(true);
        role(orgAdmin, "ORG_ADMIN");
        role(cyber, "CYBERSECURITY");
        role(privileged, "SYSTEM_ADMIN");
        assertTrue(repository.requestAssisted(owner.email(), audit.recoveryAccountDigest(owner.email()),
                audit.recoveryAccountDigest("staged-source")));
        assertTrue(repository.requestAssisted(privileged.email(), audit.recoveryAccountDigest(privileged.email()),
                audit.recoveryAccountDigest("staged-source")));
        UUID ordinaryRequest = jdbc.queryForObject("""
                SELECT request_id FROM authentication_assisted_recovery_requests WHERE target_user_id=?
                """, UUID.class, owner.id());
        UUID privilegedRequest = jdbc.queryForObject("""
                SELECT request_id FROM authentication_assisted_recovery_requests WHERE target_user_id=?
                """, UUID.class, privileged.id());
        assertFalse(stagedApproval(orgAdmin, privilegedRequest, "FIRST"));
        assertFalse(stagedApproval(owner, ordinaryRequest, "FIRST"));
        assertFalse(stagedApproval(cyber, ordinaryRequest, "SECOND"));
        assertTrue(stagedApproval(orgAdmin, ordinaryRequest, "FIRST"));
        assertFalse(stagedApproval(orgAdmin, ordinaryRequest, "SECOND"));
        assertTrue(stagedApproval(cyber, ordinaryRequest, "SECOND"));
        assertFalse(stagedApproval(cyber, ordinaryRequest, "SECOND"));
        assertEquals(0, jdbc.queryForObject("""
                SELECT count(*) FROM authentication_recovery_requests WHERE target_user_id=? AND token_hash IS NOT NULL
                """, Integer.class, owner.id()));
        assertFalse(Boolean.TRUE.equals(jdbc.queryForObject("""
                SELECT has_function_privilege('epms_app',
                 'public.epms_assisted_recovery_authorize(uuid,uuid,text,text,boolean)','EXECUTE')
                """, Boolean.class)));
    }

    private boolean stagedApproval(Account actor, UUID request, String stage) {
        return Boolean.TRUE.equals(jdbc.queryForObject("SELECT public.epms_assisted_recovery_authorize(?,?,?,?,?)",
                Boolean.class, actor.id(), request, stage, "TEST-IDENTITY", true));
    }
    @Test
    void temporaryCredentialIssueIsAtomicRevokesSessionsAndRequiresTwoOfficers() {
        Account owner = account(true);
        Account first = account(true);
        Account second = account(true);
        role(first, "ORG_ADMIN");
        role(second, "CYBERSECURITY");
        UUID session = jdbc.queryForObject("""
                SELECT public.epms_auth_servlet_register(user_id,password_changed_at)
                FROM user_credentials WHERE user_id=?
                """, UUID.class, owner.id());
        assertNotNull(session);
        AuthenticationTokenMaterial.Token oldLink = tokens.generate();
        assertEquals(owner.email(), issue(owner, oldLink).deliveryEmail());
        UUID request = requestForTemporaryRecovery(owner);
        TemporaryRecoveryPassword.Material temporary = new TemporaryRecoveryPassword().generate();
        assertNull(issueTemporary(second, request, temporary.hash()));
        assertTrue(stagedApproval(first, request, "FIRST"));
        assertNull(issueTemporary(first, request, temporary.hash()));
        assertNotNull(issueTemporary(second, request, temporary.hash()));
        assertNull(issueTemporary(second, request, temporary.hash()));
        assertEquals("RECOVERY_REQUIRED", jdbc.queryForObject("""
                SELECT screening_status FROM user_credentials WHERE user_id=?
                """, String.class, owner.id()));
        assertFalse(Boolean.TRUE.equals(jdbc.queryForObject("SELECT public.epms_auth_servlet_validate(?,?)",
                Boolean.class, owner.id(), session)));
        assertNull(jdbc.queryForObject("""
                SELECT public.epms_auth_servlet_register(user_id,password_changed_at)
                FROM user_credentials WHERE user_id=?
                """, UUID.class, owner.id()));
        assertNull(credentials.recoverPassword(oldLink.hash(), REPLACEMENT));
        assertEquals(temporary.hash(), jdbc.queryForObject("""
                SELECT temporary_hash FROM authentication_assisted_credentials WHERE request_id=?
                """, String.class, request));
        assertFalse(Boolean.TRUE.equals(jdbc.queryForObject("""
                SELECT has_table_privilege('epms_app','public.authentication_assisted_credentials','SELECT')
                """, Boolean.class)));
        assertTrue(Boolean.TRUE.equals(jdbc.queryForObject("""
                SELECT has_function_privilege('epms_app',
                 'public.epms_assisted_issue(uuid,uuid,text,boolean,text)','EXECUTE')
                """, Boolean.class)));
    }

    @Test
    void temporaryCredentialAllowsThreeFailuresThenRequiresNewRecovery() {
        Account owner = account(true);
        Account first = account(true);
        Account second = account(true);
        role(first, "CYBERSECURITY");
        role(second, "CYBERSECURITY");
        UUID request = requestForTemporaryRecovery(owner);
        assertTrue(stagedApproval(first, request, "FIRST"));
        assertNotNull(issueTemporary(second, request, new TemporaryRecoveryPassword().generate().hash()));
        for (int i = 0; i < 3; i++) {
            assertNotNull(jdbc.queryForObject("SELECT temporary_hash FROM public.epms_assisted_attempt(?)",
                    String.class, owner.email()));
            assertNull(claimTemporary(request, false, tokens.generate().hash()));
        }
        assertEquals(3, jdbc.queryForObject("""
                SELECT failed_attempts FROM authentication_assisted_credentials WHERE request_id=?
                """, Integer.class, request));
        assertTrue(jdbc.queryForList("SELECT * FROM public.epms_assisted_attempt(?)", owner.email()).isEmpty());
        assertNull(claimTemporary(request, true, tokens.generate().hash()));
        assertNotNull(requestForTemporaryRecovery(owner));
    }

    @Test
    void temporaryCredentialIsConsumedOnceAndRestrictedCapabilityExpiresWithoutSliding() {
        Account owner = account(true);
        Account first = account(true);
        Account second = account(true);
        role(first, "CYBERSECURITY");
        role(second, "CYBERSECURITY");
        UUID request = requestForTemporaryRecovery(owner);
        assertTrue(stagedApproval(first, request, "FIRST"));
        TemporaryRecoveryPassword generator = new TemporaryRecoveryPassword();
        TemporaryRecoveryPassword.Material temporary = generator.generate();
        assertNotNull(issueTemporary(second, request, temporary.hash()));
        String hash = jdbc.queryForObject("SELECT temporary_hash FROM public.epms_assisted_attempt(?)",
                String.class, owner.email());
        assertTrue(generator.matches(temporary.value(), hash));
        byte[] digest = tokens.generate().hash();
        java.time.OffsetDateTime deadline = claimTemporary(request, true, digest);
        assertNotNull(deadline);
        assertNull(claimTemporary(request, true, tokens.generate().hash()));
        assertTrue(jdbc.queryForList("SELECT * FROM public.epms_assisted_attempt(?)", owner.email()).isEmpty());
        assertEquals(deadline, jdbc.queryForObject("SELECT expires_at FROM public.epms_assisted_session(?,false)",
                java.time.OffsetDateTime.class, digest));
        assertEquals(owner.id(), jdbc.queryForObject("SELECT user_id FROM public.epms_assisted_session(?,false)",
                UUID.class, digest));
        // Preserve the exact three- and five-minute intervals, moving the disposable fixture into the past.
        jdbc.update("""
                UPDATE authentication_assisted_credentials SET issued_at=issued_at-interval '6 minutes',
                 expires_at=expires_at-interval '6 minutes',consumed_at=consumed_at-interval '6 minutes',
                 session_expires_at=session_expires_at-interval '6 minutes' WHERE request_id=?
                """, request);
        assertTrue(jdbc.queryForList("SELECT * FROM public.epms_assisted_session(?,false)", digest).isEmpty());
        assertTrue(jdbc.queryForList("SELECT * FROM public.epms_assisted_session(?,true)", digest).isEmpty());
    }

    @Test
    void expiredTemporaryCredentialAndRevokedApproverCannotAuthenticate() {
        Account owner = account(true);
        Account first = account(true);
        Account second = account(true);
        role(first, "CYBERSECURITY");
        role(second, "CYBERSECURITY");
        UUID request = requestForTemporaryRecovery(owner);
        assertTrue(stagedApproval(first, request, "FIRST"));
        assertNotNull(issueTemporary(second, request, new TemporaryRecoveryPassword().generate().hash()));
        jdbc.update("""
                UPDATE authentication_assisted_credentials SET issued_at=issued_at-interval '4 minutes',
                 expires_at=expires_at-interval '4 minutes' WHERE request_id=?
                """, request);
        assertTrue(jdbc.queryForList("SELECT * FROM public.epms_assisted_attempt(?)", owner.email()).isEmpty());
        assertNull(claimTemporary(request, true, tokens.generate().hash()));
        UUID next = requestForTemporaryRecovery(owner);
        assertTrue(stagedApproval(first, next, "FIRST"));
        assertNotNull(issueTemporary(second, next, new TemporaryRecoveryPassword().generate().hash()));
        jdbc.update("""
                UPDATE security_user_roles SET revoked_at=clock_timestamp(),revoked_by_user_id=? WHERE user_id=?
                """, second.id(), second.id());
        assertTrue(jdbc.queryForList("SELECT * FROM public.epms_assisted_attempt(?)", owner.email()).isEmpty());
        assertNull(claimTemporary(next, true, tokens.generate().hash()));
    }

    @Test
    void restrictedCompletionRequiresScreeningAndConsumesCapabilityWithPasswordUpdate() {
        Account owner = account(true);
        Account first = account(true);
        Account second = account(true);
        role(first, "CYBERSECURITY");
        role(second, "CYBERSECURITY");
        UUID request = requestForTemporaryRecovery(owner);
        assertTrue(stagedApproval(first, request, "FIRST"));
        assertNotNull(issueTemporary(second, request, new TemporaryRecoveryPassword().generate().hash()));
        byte[] digest = tokens.generate().hash();
        assertNotNull(claimTemporary(request, true, digest));
        assertThrows(IllegalArgumentException.class, () -> credentials.completeAssistedPassword(digest, CURRENT));
        assertFalse(jdbc.queryForList("SELECT * FROM public.epms_assisted_session(?,false)", digest).isEmpty());
        when(screening.decide(anyString())).thenReturn(PasswordScreeningDecisionService.Decision.REJECT_COMPROMISED);
        assertThrows(IllegalArgumentException.class, () -> credentials.completeAssistedPassword(digest, REPLACEMENT));
        when(screening.decide(anyString())).thenReturn(PasswordScreeningDecisionService.Decision.VERIFIED);
        assertTrue(credentials.completeAssistedPassword(digest, REPLACEMENT));
        assertFalse(credentials.completeAssistedPassword(digest, CURRENT));
        assertTrue(credentials.verifyPassword(owner.id(), REPLACEMENT));
        assertEquals("VERIFIED", jdbc.queryForObject("SELECT screening_status FROM user_credentials WHERE user_id=?",
                String.class, owner.id()));
        assertEquals(1, jdbc.queryForObject("""
                SELECT count(*) FROM authentication_security_events WHERE target_user_id=?
                 AND event_type='PASSWORD_RECOVERY_COMPLETED' AND reason='FACE_TO_FACE_ASSISTED'
                """, Integer.class, owner.id()));
    }

    private UUID requestForTemporaryRecovery(Account owner) {
        assertTrue(repository.requestAssisted(owner.email(), audit.recoveryAccountDigest(owner.email()),
                audit.recoveryAccountDigest("temporary-fixture-source")));
        return jdbc.queryForObject("""
                SELECT request_id FROM authentication_assisted_recovery_requests WHERE target_user_id=?
                 AND second_officer IS NULL ORDER BY requested_at DESC LIMIT 1
                """, UUID.class, owner.id());
    }

    private java.time.OffsetDateTime issueTemporary(Account officer, UUID request, String hash) {
        return jdbc.queryForObject("SELECT public.epms_assisted_issue(?,?,?,?,?)", java.time.OffsetDateTime.class,
                officer.id(), request, "TEMP-IDENTITY", true, hash);
    }

    private java.time.OffsetDateTime claimTemporary(UUID request, boolean matches, byte[] digest) {
        return jdbc.queryForObject("SELECT public.epms_assisted_claim(?,?,?)", java.time.OffsetDateTime.class,
                request, matches, digest);
    }
}
