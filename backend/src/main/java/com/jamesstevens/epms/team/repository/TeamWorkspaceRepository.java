package com.jamesstevens.epms.team.repository;

import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.stereotype.Repository;

/** Fixed protected workspace reads on the restricted datasource. */
@Repository
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class TeamWorkspaceRepository {
    private final JdbcOperations jdbc;

    public TeamWorkspaceRepository(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public String directory(UUID actor, String search, String status, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_team_ui_directory(?, ?, ?, ?, ?)",
                String.class, actor, search, status, limit, offset);
    }

    public String workspace(UUID actor, UUID team, int limit, int offset, String sort, boolean descending) {
        return jdbc.queryForObject("SELECT public.epms_team_ui_workspace(?, ?, ?, ?, ?, ?)",
                String.class, actor, team, limit, offset, sort, descending);
    }

    public String candidates(UUID actor, UUID team, String search, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_team_ui_membership_candidates(?, ?, ?, ?, ?)",
                String.class, actor, team, search, limit, offset);
    }
}
