package com.jamesstevens.epms.security.config;

import com.jamesstevens.epms.security.service.RecoveryMailer;
import java.net.InetAddress;
import java.net.URI;
import java.util.Properties;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.core.env.Environment;
import org.springframework.core.env.Profiles;
import org.springframework.mail.javamail.JavaMailSenderImpl;

/** Explicit transport policy: unauthenticated SMTP is permitted only to local development Mailpit. */
@Configuration(proxyBeanMethods = false)
@ConditionalOnProperty(name = "epms.security.recovery.enabled", havingValue = "true")
public class RecoveryMailConfiguration {
    private static final String PREFIX = "epms.security.recovery.mail.";
    private static final String LOCAL = "local";
    private static final String CONTAINER_LOCAL = "container-local";
    private static final String MAILPIT = "mailpit";
    private static final int MAILPIT_SMTP_PORT = 1025;
    private static final String SMTP = "smtp";
    private static final int MAX_PORT = 65_535;

    @Bean
    public RecoveryMailer recoveryMailer(Environment environment) {
        String mode = environment.getRequiredProperty(PREFIX + "mode");
        String host = environment.getRequiredProperty(PREFIX + "host");
        int port = environment.getRequiredProperty(PREFIX + "port", Integer.class);
        String username = environment.getProperty(PREFIX + "username", "");
        String password = environment.getProperty(PREFIX + "password", "");
        String from = environment.getRequiredProperty(PREFIX + "from");
        if (CONTAINER_LOCAL.equals(mode) && !environment.acceptsProfiles(Profiles.of("container"))) {
            throw new IllegalArgumentException("Container development mail requires the container profile");
        }
        String origin = validatedOrigin(environment.getRequiredProperty(PREFIX + "origin"),
                isDevelopmentMode(mode));
        JavaMailSenderImpl sender = configuredSender(mode, host, port, username, password);
        return new RecoveryMailer(sender::send, from, origin);
    }

    public static JavaMailSenderImpl configuredSender(String mode, String host, int port,
            String username, String password) {
        boolean local = isDevelopmentMode(mode);
        if ((!local && !SMTP.equals(mode)) || host.isBlank() || port < 1 || port > MAX_PORT) {
            throw new IllegalArgumentException("Invalid recovery mail configuration");
        }
        boolean allowedLocalEndpoint = LOCAL.equals(mode) && isLoopback(host)
                || CONTAINER_LOCAL.equals(mode) && MAILPIT.equals(host) && port == MAILPIT_SMTP_PORT;
        if (local && (!allowedLocalEndpoint || !username.isEmpty() || !password.isEmpty())) {
            throw new IllegalArgumentException("Invalid development mail endpoint or credentials");
        }
        if (!local && (username.isBlank() || password.isBlank())) {
            throw new IllegalArgumentException("Authenticated SMTP credentials are required");
        }
        JavaMailSenderImpl sender = new JavaMailSenderImpl();
        sender.setHost(host);
        sender.setPort(port);
        sender.setProtocol(SMTP);
        sender.setDefaultEncoding("UTF-8");
        if (!local) {
            sender.setUsername(username);
            sender.setPassword(password);
        }
        Properties properties = new Properties();
        properties.setProperty("mail.smtp.auth", Boolean.toString(!local));
        properties.setProperty("mail.smtp.starttls.enable", Boolean.toString(!local));
        properties.setProperty("mail.smtp.starttls.required", Boolean.toString(!local));
        properties.setProperty("mail.smtp.ssl.checkserveridentity", Boolean.toString(!local));
        properties.setProperty("mail.smtp.connectiontimeout", "5000");
        properties.setProperty("mail.smtp.timeout", "5000");
        properties.setProperty("mail.smtp.writetimeout", "5000");
        properties.setProperty("mail.debug", "false");
        sender.setJavaMailProperties(properties);
        return sender;
    }

    public static String validatedOrigin(String value, boolean local) {
        URI uri = URI.create(value);
        boolean validScheme = local ? isLoopback(uri.getHost())
                && ("http".equals(uri.getScheme()) || "https".equals(uri.getScheme()))
                : "https".equals(uri.getScheme());
        if (!validScheme || uri.getHost() == null || uri.getRawUserInfo() != null || uri.getRawQuery() != null
                || uri.getRawFragment() != null || !(uri.getPath().isEmpty() || "/".equals(uri.getPath()))) {
            throw new IllegalArgumentException("Invalid recovery link origin");
        }
        return uri.getScheme() + "://" + uri.getRawAuthority();
    }

    private static boolean isDevelopmentMode(String mode) {
        return LOCAL.equals(mode) || CONTAINER_LOCAL.equals(mode);
    }

    private static boolean isLoopback(String host) {
        boolean loopback = "localhost".equals(host);
        if (!loopback && host != null) {
            try {
                // Parse only literals: never resolve an arbitrary hostname to authorize local SMTP.
                loopback = InetAddress.ofLiteral(host).isLoopbackAddress();
            } catch (IllegalArgumentException exception) {
                loopback = false;
            }
        }
        return loopback;
    }
}
