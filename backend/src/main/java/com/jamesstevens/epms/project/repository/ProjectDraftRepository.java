package com.jamesstevens.epms.project.repository;

import com.jamesstevens.epms.project.dto.ProjectDraftView;
import java.sql.SQLException;
import java.time.LocalDate;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.dao.DataIntegrityViolationException;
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

    public Long replaceManager(UUID actor, UUID project, Long version, UUID target, String reason) {
        return checkedManagementVersion(jdbc.queryForObject("SELECT public.epms_project_replace_manager(?, ?, ?, ?, ?)",
                Long.class, actor, project, version, target, reason));
    }

    public String padAppointment(UUID actor, UUID project) {
        return jdbc.queryForObject("SELECT public.epms_project_read_pad_appointment(?, ?)",
                String.class, actor, project);
    }

    public Long replacePadManager(UUID actor, UUID project, Long version, UUID expectedAssignment,
                                  UUID target, String reason) {
        return checkedManagementVersion(jdbc.queryForObject(
                "SELECT public.epms_project_replace_pad_manager(?, ?, ?, ?, ?, ?)",
                Long.class, actor, project, version, expectedAssignment, target, reason));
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

    public String evidencePage(UUID actor, UUID project, UUID criterion, Long before, Integer limit) {
        return jdbc.queryForObject("SELECT public.epms_project_external_evidence_read(?, ?, ?, ?, ?)",
                String.class, actor, project, criterion, before, limit);
    }

    public String evidenceAction(UUID actor, String operation, UUID project, UUID criterion, UUID evidence,
                                 Long version, Long revision, Boolean approved, UUID replacement, String reason) {
        return jdbc.queryForObject("SELECT public.epms_project_external_evidence_action(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                String.class, actor, operation, project, criterion, evidence, version, revision,
                approved, replacement, reason);
    }

    public String finalizedProject(UUID actor, UUID project) {
        return jdbc.queryForObject("SELECT public.epms_project_finalized_read(?, ?)", String.class, actor, project);
    }

    public String setupContext(UUID actor, UUID project) {
        return jdbc.queryForObject("SELECT public.epms_project_setup_context(?, ?)", String.class, actor, project);
    }

    public String setupOptions(UUID actor, UUID project, String kind, String query, int offset) {
        return jdbc.queryForObject("SELECT public.epms_project_setup_options(?, ?, ?, ?, ?)",
                String.class, actor, project, kind, query, offset);
    }

    public UUID assistantAssign(UUID actor, UUID project, UUID assistant, Boolean enabled, String reason) {
        return jdbc.queryForObject("SELECT public.epms_project_assistant_assign(?, ?, ?, ?, ?)",
                UUID.class, actor, project, assistant, enabled, reason);
    }

    public String assistantDirectory(UUID actor, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_project_assistant_directory(?,?,?)",
                String.class, actor, limit, offset);
    }

    public String assistantRead(UUID actor, UUID project) {
        return jdbc.queryForObject("SELECT public.epms_project_assistant_read(?, ?)", String.class, actor, project);
    }

    public UUID assistantPropose(UUID actor, UUID project, Long version, String name,
                                String description, LocalDate start, LocalDate end) {
        return jdbc.queryForObject("SELECT public.epms_project_assistant_propose(?, ?, ?, ?, ?, ?, ?)",
                UUID.class, actor, project, version, name, description, start, end);
    }

    public String assistantProposals(UUID actor, UUID project) {
        return jdbc.queryForObject("SELECT public.epms_project_assistant_proposals(?, ?)",
                String.class, actor, project);
    }

    public UUID assistantDecide(UUID actor, UUID project, UUID proposal, Boolean approved, String reason) {
        return jdbc.queryForObject("SELECT public.epms_project_assistant_decide(?, ?, ?, ?, ?)",
                UUID.class, actor, project, proposal, approved, reason);
    }

    private static Long checkedManagementVersion(Long version) {
        if (Long.valueOf(-1L).equals(version)) {
            throw new DataIntegrityViolationException("Project management conflict",
                    new SQLException("Project management rejected", "23514"));
        }
        return version;
    }
}
