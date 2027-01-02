package com.jamesstevens.epms.security.service;

import com.jamesstevens.epms.security.config.RecoveryMailConfiguration;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.mail.SimpleMailMessage;
import org.springframework.mail.javamail.JavaMailSenderImpl;
import org.springframework.mock.env.MockEnvironment;

import static org.junit.jupiter.api.Assertions.*;

class RecoveryMailerTest {
    @Test
    void resetSecretOnlyAppearsInOwnerMessage() {
        List<SimpleMailMessage> messages = new ArrayList<>();
        RecoveryMailer mailer = new RecoveryMailer(messages::add, "epms@example.invalid", "http://127.0.0.1:5173");
        String token = new AuthenticationTokenMaterial().generate().value();
        UUID event = UUID.randomUUID();
        mailer.resetLink("owner@example.invalid", token);
        mailer.securityNotice("security@example.invalid", event, "PASSWORD_RECOVERY_REQUESTED");
        assertEquals(2, messages.size());
        assertArrayEquals(new String[] {"owner@example.invalid"}, messages.getFirst().getTo());
        assertTrue(messages.getFirst().getText().contains("/reset-password#token=" + token));
        assertTrue(messages.getFirst().getText().contains("five minutes"));
        assertArrayEquals(new String[] {"security@example.invalid"}, messages.getLast().getTo());
        assertFalse(messages.getLast().getText().contains(token));
        assertTrue(messages.getLast().getText().contains(event.toString()));
        assertThrows(IllegalArgumentException.class, () -> mailer.resetLink("owner@example.invalid", "invalid"));
        assertThrows(IllegalArgumentException.class, () -> mailer.securityNotice(
                "owner@example.invalid\r\nBcc:other@example.invalid", event, "PASSWORD_RECOVERY_REQUESTED"));
        assertEquals(2, messages.size());
    }

    @Test
    void productionRequiresAuthenticatedTlsAndTrustedOrigin() {
        JavaMailSenderImpl sender = RecoveryMailConfiguration.configuredSender("smtp", "smtp.example.invalid",
                587, "test-user", UUID.randomUUID().toString());
        for (String setting : List.of("mail.smtp.auth", "mail.smtp.starttls.enable", "mail.smtp.starttls.required",
                "mail.smtp.ssl.checkserveridentity")) {
            assertEquals("true", sender.getJavaMailProperties().getProperty(setting));
        }
        assertThrows(IllegalArgumentException.class, () -> RecoveryMailConfiguration.configuredSender(
                "smtp", "smtp.example.invalid", 587, "", ""));
        assertThrows(IllegalArgumentException.class, () -> RecoveryMailConfiguration.configuredSender(
                "local", "smtp.example.invalid", 1025, "", ""));
        assertThrows(IllegalArgumentException.class, () -> RecoveryMailConfiguration.configuredSender(
                "local", "127.0.0.1", 1025, "test-user", UUID.randomUUID().toString()));
        assertThrows(IllegalArgumentException.class, () -> RecoveryMailConfiguration.validatedOrigin(
                "http://epms.example.invalid", false));
        assertThrows(IllegalArgumentException.class, () -> RecoveryMailConfiguration.validatedOrigin(
                "https://epms.example.invalid/path?token=invalid", false));
        assertEquals("https://epms.example.invalid", RecoveryMailConfiguration.validatedOrigin(
                "https://epms.example.invalid/", false));
        assertEquals("http://127.0.0.1:5173", RecoveryMailConfiguration.validatedOrigin(
                "http://127.0.0.1:5173", true));
    }
    @Test
    void containerMailAcceptsOnlyThePrivateMailpitService() {
        JavaMailSenderImpl sender = RecoveryMailConfiguration.configuredSender(
                "container-local", "mailpit", 1025, "", "");
        assertEquals("mailpit", sender.getHost());
        assertEquals(1025, sender.getPort());
        assertEquals("false", sender.getJavaMailProperties().getProperty("mail.smtp.auth"));
        assertEquals("false", sender.getJavaMailProperties().getProperty("mail.smtp.starttls.required"));
        assertThrows(IllegalArgumentException.class, () -> RecoveryMailConfiguration.configuredSender(
                "local", "mailpit", 1025, "", ""));
        assertThrows(IllegalArgumentException.class, () -> RecoveryMailConfiguration.configuredSender(
                "container-local", "smtp.example.invalid", 1025, "", ""));
        assertThrows(IllegalArgumentException.class, () -> RecoveryMailConfiguration.configuredSender(
                "container-local", "mailpit", 25, "", ""));
        assertThrows(IllegalArgumentException.class, () -> RecoveryMailConfiguration.configuredSender(
                "container-local", "mailpit", 1025, "user", "fixture"));
    }

    @Test
    void containerMailRequiresContainerProfileAndLoopbackBrowserOrigin() {
        MockEnvironment environment = new MockEnvironment()
                .withProperty("epms.security.recovery.mail.mode", "container-local")
                .withProperty("epms.security.recovery.mail.host", "mailpit")
                .withProperty("epms.security.recovery.mail.port", "1025")
                .withProperty("epms.security.recovery.mail.from", "epms@example.invalid")
                .withProperty("epms.security.recovery.mail.origin", "http://localhost:8088");
        var configuration = new RecoveryMailConfiguration();
        assertThrows(IllegalArgumentException.class, () -> configuration.recoveryMailer(environment));
        environment.setActiveProfiles("container");
        assertNotNull(configuration.recoveryMailer(environment));
        environment.setProperty("epms.security.recovery.mail.origin", "http://example.invalid");
        assertThrows(IllegalArgumentException.class, () -> configuration.recoveryMailer(environment));
    }

}
