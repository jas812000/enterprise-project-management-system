package com.jamesstevens.epms.project.repository;

import com.jamesstevens.epms.project.dto.ProjectDraftView;
import java.time.LocalDate;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.DataClassRowMapper;
import org.springframework.stereotype.Repository;
import org.springframework.jdbc.core.JdbcOperations;

@Repository
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectDraftRepository {
    private final JdbcOperations jdbc;

    public ProjectDraftRepository(
            @Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public ProjectDraftView execute(UUID actor, String operation, UUID project, Long version,
                                    String name, String description, LocalDate start, LocalDate end, String reason) {
        return jdbc.queryForObject("SELECT * FROM public.epms_project_draft(?, ?, ?, ?, ?, ?, ?, ?, ?)",
                new DataClassRowMapper<>(ProjectDraftView.class), actor, operation, project, version,
                name, description, start, end, reason);
    }

    public String schedule(UUID actor, String operation, UUID project, Long version,
                           UUID item, String kind, String title, String description,
                           LocalDate dueDate, Boolean completed) {
        return jdbc.queryForObject("SELECT items FROM public.epms_project_schedule(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                String.class, actor, operation, project, version, item, kind, title, description, dueDate, completed);
    }

    public String criteria(UUID actor, String operation, UUID project, Long version,
                           UUID criterion, String title, String measurement, String evidence) {
        return jdbc.queryForObject("SELECT items FROM public.epms_project_criteria(?, ?, ?, ?, ?, ?, ?, ?)",
                String.class, actor, operation, project, version, criterion, title, measurement, evidence);
    }

    public Long initialRelationship(UUID actor, String operation, UUID project, Long version,
                                    UUID target, String reason) {
        return jdbc.queryForObject("SELECT public.epms_project_initial_relationship(?, ?, ?, ?, ?, ?)",
                Long.class, actor, operation, project, version, target, reason);
    }

    public String acceptanceDecision(UUID actor, String operation, UUID project, Long version,
                                     UUID target, Long revision, Boolean approved, String reason) {
        return jdbc.queryForObject("SELECT public.epms_project_acceptance_decision(?, ?, ?, ?, ?, ?, ?, ?)",
                String.class, actor, operation, project, version, target, revision, approved, reason);
    }

    public String publish(UUID actor, String operation, UUID project, Long version) {
        return jdbc.queryForObject("SELECT public.epms_project_publish(?, ?, ?, ?)",
                String.class, actor, operation, project, version);
    }

    public String externalEvidence(UUID actor, UUID project, Long version, UUID criterion,
                                   Long revision, String recipient, String reference) {
        return jdbc.queryForObject("SELECT public.epms_project_record_external_evidence(?, ?, ?, ?, ?, ?, ?)",
                String.class, actor, project, version, criterion, revision, recipient, reference);
    }
}
