package com.jamesstevens.epms.security.service;

import com.jamesstevens.epms.security.config.RecoveryMailConfiguration;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.mail.javamail.JavaMailSenderImpl;
import org.testcontainers.containers.GenericContainer;
import org.testcontainers.containers.wait.strategy.Wait;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.utility.DockerImageName;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Real SMTP transport to a disposable local capture server; no real email recipients. */
@Testcontainers
class RecoveryMailpitIntegrationTest {
    @Container
    static GenericContainer<?> mailpit = new GenericContainer<>(DockerImageName.parse("axllent/mailpit:v1.34.0"))
            .withExposedPorts(1025, 8025).waitingFor(Wait.forHttp("/api/v1/messages").forPort(8025));

    @Test
    void sendsRecoveryAndSecurityMailToLocalCapture() throws Exception {
        JavaMailSenderImpl sender = RecoveryMailConfiguration.configuredSender("local", mailpit.getHost(),
                mailpit.getMappedPort(1025), "", "");
        RecoveryMailer mailer = new RecoveryMailer(sender::send, "epms@example.invalid", "http://127.0.0.1:5173");
        mailer.resetLink("owner@example.invalid", new AuthenticationTokenMaterial().generate().value());
        mailer.securityNotice("security@example.invalid", UUID.randomUUID(), "PASSWORD_RECOVERY_REQUESTED");
        try (HttpClient client = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(5)).build()) {
            URI inbox = URI.create("http://" + mailpit.getHost() + ":" + mailpit.getMappedPort(8025)
                    + "/api/v1/messages");
            HttpResponse<String> response = client.send(HttpRequest.newBuilder(inbox)
                    .timeout(Duration.ofSeconds(10)).GET().build(), HttpResponse.BodyHandlers.ofString());
            assertEquals(200, response.statusCode());
            assertTrue(response.body().contains("EPMS Password Recovery"));
            assertTrue(response.body().contains("EPMS Security Notification"));
            assertTrue(response.body().contains("owner@example.invalid"));
            assertTrue(response.body().contains("security@example.invalid"));
        }
    }
}
