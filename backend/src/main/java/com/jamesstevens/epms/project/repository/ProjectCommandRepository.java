package com.jamesstevens.epms.project.repository;

import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.stereotype.Repository;

/** Each protected command is atomic on the restricted RBAC datasource. */
@Repository
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectCommandRepository {
    private final JdbcOperations jdbc;

    public ProjectCommandRepository(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public Long updateTerminology(UUID actor, UUID section, long version, String name,
                                  String title, String description, boolean restore) {
        return jdbc.queryForObject(
                "SELECT public.epms_project_command_section_terminology(?, ?, ?, ?, ?, ?, ?)",
                Long.class, actor, section, version, name, title, description, restore);
    }

    public UUID classifyTeam(UUID actor, UUID team, UUID section, String function,
                             long version, String reason) {
        return jdbc.queryForObject(
                "SELECT public.epms_project_command_team_classification(?, ?, ?, ?, ?, ?)",
                UUID.class, actor, team, section, function, version, reason);
    }
}
