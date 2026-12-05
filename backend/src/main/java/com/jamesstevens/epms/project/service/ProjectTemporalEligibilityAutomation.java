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

/** Clock-driven eligibility observation; never impersonates a human actor. */
@Configuration(proxyBeanMethods = false)
@EnableScheduling
@ConditionalOnProperty(name = {"epms.rbac.enabled", "epms.project.eligibility.automatic.enabled"},
        havingValue = "true")
public class ProjectTemporalEligibilityAutomation {
    private static final Logger LOGGER = LoggerFactory.getLogger(ProjectTemporalEligibilityAutomation.class);
    private final JdbcOperations jdbc;

    public ProjectTemporalEligibilityAutomation(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    @Scheduled(fixedDelayString = "${epms.project.eligibility.automatic.fixed-delay-ms:30000}",
            initialDelayString = "${epms.project.eligibility.automatic.initial-delay-ms:30000}")
    public void observeExpirations() {
        try {
            jdbc.queryForObject("SELECT public.epms_project_system_observe_expirations()", Integer.class);
        } catch (DataAccessException exception) {
            LOGGER.warn("Project eligibility observation unavailable; expiration records remain pending");
        }
    }
}
