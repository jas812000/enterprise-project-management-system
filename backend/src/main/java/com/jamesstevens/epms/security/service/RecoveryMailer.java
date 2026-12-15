package com.jamesstevens.epms.security.service;

import jakarta.mail.internet.AddressException;
import jakarta.mail.internet.InternetAddress;
import java.util.Objects;
import java.util.UUID;
import java.util.function.Consumer;
import org.springframework.mail.SimpleMailMessage;

/** Reset secrets are included only in account-owner messages, never in security notices. */
public final class RecoveryMailer {
    private final Consumer<SimpleMailMessage> transport;
    private final String from;
    private final String origin;

    public RecoveryMailer(Consumer<SimpleMailMessage> transport, String from, String origin) {
        this.transport = Objects.requireNonNull(transport);
        this.from = mailbox(from);
        this.origin = Objects.requireNonNull(origin);
    }

    public void resetLink(String recipient, String token) {
        AuthenticationTokenMaterial.hashEncoded(token);
        send(recipient, "EPMS Password Recovery", "A password reset was requested for your EPMS account.\n\n"
                + "Open this link within five minutes:\n" + origin + "/reset-password#token=" + token
                + "\n\nIf you did not request this, ignore the link and contact your security administrator.");
    }

    public void workEmailVerification(String recipient, String token) {
        AuthenticationTokenMaterial.hashEncoded(token);
        send(recipient, "EPMS Work Email Verification", "A work email change was requested.\n"
                + "Sign in using your current work email and open My Profile.\n"
                + "Enter this verification code within 15 minutes: " + token
                + "\nIf you did not expect this change, contact your administrator.");
    }

    public void securityNotice(String recipient, UUID eventReference, String eventType) {
        String eventLabel = switch (eventType) {
            case "PASSWORD_RECOVERY_REQUESTED" -> "Password recovery requested";
            case "PASSWORD_RECOVERY_REPEATED" -> "Repeated password recovery requests";
            case "PASSWORD_RECOVERY_PRIORITY" -> "Priority: repeated password recovery requests";
            case "PASSWORD_RECOVERY_PRIVILEGED" -> "Priority: privileged account recovery requested";
            case "PASSWORD_RECOVERY_COMPLETED" -> "Password recovery completed";
            case "PASSWORD_RECOVERY_ASSISTANCE_REQUESTED" ->
                    "Assisted account recovery awaiting independent approval; open Account Recovery";
            case "PASSWORD_RECOVERY_ADMIN_ASSISTED" -> "Identity-verified recovery initiated";
            case "PASSWORD_RECOVERY_EMERGENCY" -> "Priority: emergency recovery initiated";
            case "PASSWORD_RECOVERY_APPROVED" -> "Independent account recovery approval recorded";
            default -> throw new IllegalArgumentException("Unsupported recovery notification");
        };
        String subject = eventLabel.startsWith("Priority:")
                ? "EPMS Priority Security Alert" : "EPMS Security Notification";
        send(recipient, subject, "Security event: " + eventLabel
                + "\nReference: " + eventReference + "\nReview the security audit history."
                + "\nIf this activity is unexpected, contact your security administrator.");
    }

    private void send(String recipient, String subject, String body) {
        SimpleMailMessage message = new SimpleMailMessage();
        message.setFrom(from);
        message.setTo(mailbox(recipient));
        message.setSubject(subject);
        message.setText(body);
        transport.accept(message);
    }

    private static String mailbox(String value) {
        if (value == null || value.indexOf('\r') >= 0 || value.indexOf('\n') >= 0) {
            throw new IllegalArgumentException("Invalid mailbox");
        }
        try {
            InternetAddress address = new InternetAddress(value, true);
            address.validate();
            if (address.isGroup() || address.getPersonal() != null || !value.equals(address.getAddress())) {
                throw new IllegalArgumentException("Invalid mailbox");
            }
            return value;
        } catch (AddressException exception) {
            // The service catches this failure without logging recipient data.
            throw new IllegalArgumentException("Invalid mailbox", exception);
        }
    }
}
