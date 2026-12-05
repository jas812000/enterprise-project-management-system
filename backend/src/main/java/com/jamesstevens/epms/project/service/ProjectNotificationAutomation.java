package com.jamesstevens.epms.project.service;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.context.annotation.Configuration;
import org.springframework.dao.DataAccessException;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.scheduling.annotation.EnableScheduling;
import org.springframework.scheduling.annotation.Scheduled;

/** Bounded opt-in processing through the restricted datasource, without human impersonation. */
@Configuration(proxyBeanMethods = false)
@EnableScheduling
@ConditionalOnProperty(name = {"epms.rbac.enabled", "epms.project.notifications.automatic.enabled"},
        havingValue = "true")
public class ProjectNotificationAutomation {
    private static final Logger LOGGER = LoggerFactory.getLogger(ProjectNotificationAutomation.class);
    private static final int BATCH_SIZE = 25;
    private static final int ACKNOWLEDGEMENT_SECONDS = 900;
    private static final int RESOLUTION_SECONDS = 3600;
    private final JdbcOperations jdbc;

    public ProjectNotificationAutomation(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    @Scheduled(fixedDelayString = "${epms.project.notifications.automatic.fixed-delay-ms:30000}",
            initialDelayString = "${epms.project.notifications.automatic.initial-delay-ms:30000}")
    public void processPending() {
        try {
            jdbc.queryForObject("SELECT public.epms_project_system_dispatch_notifications(?)",
                    Integer.class, BATCH_SIZE);
        } catch (DataAccessException exception) {
            LOGGER.warn("Project notification dispatch unavailable; pending work retained");
        }
    }

    @Scheduled(fixedDelayString = "${epms.project.notifications.automatic.fixed-delay-ms:30000}",
            initialDelayString = "${epms.project.notifications.automatic.initial-delay-ms:30000}")
    public void escalatePending() {
        try {
            jdbc.queryForObject("SELECT public.epms_project_system_escalate_notifications(?,?,?)",
                    Integer.class, BATCH_SIZE, ACKNOWLEDGEMENT_SECONDS, RESOLUTION_SECONDS);
        } catch (DataAccessException exception) {
            LOGGER.warn("Project notification escalation unavailable; unresolved work retained");
        }
    }
}
