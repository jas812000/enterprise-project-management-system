package com.jamesstevens.epms.project.service;

import com.zaxxer.hikari.HikariConfig;
import com.zaxxer.hikari.HikariDataSource;
import jakarta.annotation.PreDestroy;
import java.util.Map;
import java.util.UUID;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.context.annotation.Configuration;
import org.springframework.dao.DataAccessException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.scheduling.annotation.EnableScheduling;
import org.springframework.scheduling.annotation.Scheduled;

/** Opt-in scanner scheduler using a separate bounded database connection. */
@Configuration(proxyBeanMethods = false)
@EnableScheduling
@ConditionalOnProperty(name = "epms.project.attachments.scanner.enabled", havingValue = "true")
public final class ProjectAttachmentScannerAutomation {
    private static final Logger LOGGER = LoggerFactory.getLogger(ProjectAttachmentScannerAutomation.class);
    private static final int QUERY_TIMEOUT = 15;
    private final HikariDataSource pool;
    private final JdbcTemplate jdbc;
    private final ProjectClamAvClient scanner;

    public ProjectAttachmentScannerAutomation(
            @Value("${epms.project.attachments.scanner.jdbc-url}") String url,
            @Value("${epms.project.attachments.scanner.username}") String username,
            @Value("${epms.project.attachments.scanner.password}") String password,
            @Value("${epms.project.attachments.scanner.port:3310}") int port) {
        if (!"epms_attachment_scanner".equals(username)) {
            throw new IllegalStateException("Dedicated attachment scanner identity required");
        }
        HikariConfig config = new HikariConfig();
        config.setJdbcUrl(url);
        config.setUsername(username);
        config.setPassword(password);
        config.setMaximumPoolSize(1);
        config.setPoolName("epms-attachment-scanner");
        pool = new HikariDataSource(config);
        jdbc = new JdbcTemplate(pool);
        jdbc.setQueryTimeout(QUERY_TIMEOUT);
        scanner = new ProjectClamAvClient(port);
    }

    @Scheduled(fixedDelayString = "${epms.project.attachments.scanner.delay-ms:5000}")
    public void processPending() {
        try {
            for (Map<String, Object> claim : jdbc.queryForList("SELECT * FROM public.epms_project_scanner_claim()")) {
                byte[] content = (byte[]) claim.get("content");
                String outcome = scanner.scan(content);
                jdbc.queryForObject("SELECT public.epms_project_scanner_finish(?,?,?,?)", Boolean.class,
                        (UUID) claim.get("attachment_id"), (UUID) claim.get("token"), claim.get("sha256"), outcome);
            }
        } catch (DataAccessException exception) {
            LOGGER.warn("Attachment scanning unavailable; quarantine retained");
        }
    }

    @PreDestroy
    /* default */ void closePool() {
        pool.close();
    }
}
