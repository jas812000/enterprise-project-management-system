package com.jamesstevens.epms.project.repository;

import com.jamesstevens.epms.project.dto.ManagementAlternateRequest;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.stereotype.Repository;

@Repository
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectManagementAlternateRepository {
    private static final String COMMAND = "SELECT public.epms_project_management_alternates(?,?,?,?,?,?,?,?,?,?)";
    private final JdbcOperations jdbc;

    public ProjectManagementAlternateRepository(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public String read(UUID actor, UUID project, String scope) {
        return jdbc.queryForObject(COMMAND, String.class, actor, project, scope, "READ",
                null, null, null, null, null, null);
    }

    public String change(UUID actor, UUID project, String scope, String operation, ManagementAlternateRequest request) {
        return jdbc.queryForObject(COMMAND, String.class, actor, project, scope, operation,
                request.version(), request.incumbentAssignmentId(), request.priority(), request.targetId(),
                request.alternateAssignmentId(), request.reason());
    }
}
