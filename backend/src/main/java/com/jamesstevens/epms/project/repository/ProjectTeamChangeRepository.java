package com.jamesstevens.epms.project.repository;

import com.jamesstevens.epms.project.dto.ProjectTeamChangeRequest;
import java.sql.SQLException;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.stereotype.Repository;

@Repository
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectTeamChangeRepository {
    private final JdbcOperations jdbc;

    public ProjectTeamChangeRepository(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public Long change(UUID actor, UUID project, String operation, ProjectTeamChangeRequest request) {
        Long version = jdbc.queryForObject("SELECT public.epms_project_change_team(?,?,?,?,?,?,?,?)", Long.class,
                actor, project, operation, request.version(), request.participationId(), request.targetTeamId(),
                request.reasonCode(), request.reason());
        if (Long.valueOf(-1L).equals(version)) {
            throw new DataIntegrityViolationException("Project Team change conflicts with current data",
                    new SQLException("Project Team change rejected", "23514"));
        }
        return version;
    }
}
