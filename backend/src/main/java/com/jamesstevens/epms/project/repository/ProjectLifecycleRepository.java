package com.jamesstevens.epms.project.repository;

import com.jamesstevens.epms.project.dto.ProjectWorkflowCommands;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.stereotype.Repository;

@Repository
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectLifecycleRepository {
    private final JdbcOperations jdbc;

    public ProjectLifecycleRepository(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public String workspace(UUID actor, UUID project) {
        return jdbc.queryForObject("SELECT public.epms_project_lifecycle_workspace(?,?)", String.class,
                actor, project);
    }

    public Long transition(UUID actor, UUID project, String operation, Long version, String code, String reason) {
        return jdbc.queryForObject("SELECT public.epms_project_lifecycle(?,?,?,?,?,?)", Long.class,
                actor, project, operation, version, code, reason);
    }

    public String review(UUID actor, UUID project, String operation, Long version, UUID review,
                         UUID participation, String comment, String recommendations) {
        return jdbc.queryForObject("SELECT public.epms_project_interim_review(?,?,?,?,?,?,?,?)", String.class,
                actor, project, operation, version, review, participation, comment, recommendations);
    }

    public String followup(UUID actor, UUID project, UUID review, String operation,
                           ProjectWorkflowCommands.Followup command) {
        return jdbc.queryForObject("SELECT public.epms_project_interim_followup(?,?,?,?,?,?,?,?,?)", String.class,
                actor, project, review, operation, command.version(), command.referenceId(), command.reason(),
                command.findings(), command.recommendations());
    }

    public String lifecycleRequest(UUID actor, UUID project, UUID request, String operation,
                                   ProjectWorkflowCommands.LifecycleRequest command) {
        return jdbc.queryForObject("SELECT public.epms_project_lifecycle_request(?,?,?,?,?,?,?,?)", String.class,
                actor, project, operation, command.version(), request, command.type(), command.reasonCode(),
                command.reason());
    }

    public String blocker(UUID actor, UUID project, UUID blocker, String operation,
                          ProjectWorkflowCommands.Blocker command) {
        return jdbc.queryForObject("SELECT public.epms_project_operational_blocker(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                String.class, actor, project, operation, command.version(), blocker, command.responsibleUserId(),
                command.category(), command.severity(), command.blocking(), command.affectedStage(),
                command.criteria(), command.reason(), command.evidence());
    }

    public String finalReview(UUID actor, UUID project, UUID review, String operation,
                              ProjectWorkflowCommands.FinalReview command) {
        return jdbc.queryForObject("SELECT public.epms_project_final_review(?,?,?,?,?,?,?,?,?)", String.class,
                actor, project, operation, command.version(), review, command.participationId(), command.reason(),
                command.findings(), command.recommendations());
    }

    public String returned(UUID actor, UUID project, UUID review, String operation,
                           ProjectWorkflowCommands.Returned command) {
        return jdbc.queryForObject("SELECT public.epms_project_returned_workflow(?,?,?,?,?,?,?,?,?,?)", String.class,
                actor, project, operation, command.version(), review, command.participationId(), command.deficiencyId(),
                command.reason(), command.correction(), command.evidence());
    }

    public String delivery(UUID actor, UUID project, String operation, ProjectWorkflowCommands.Delivery command) {
        String attendance = command.attendanceSupplied()
                ? String.join(",", command.attendees().stream().map(UUID::toString).toList()) : null;
        return jdbc.queryForObject("SELECT public.epms_project_delivery(?,?,?,?,?,?,?,?,?,?,?,?)", String.class,
                actor, project, operation, command.version(), command.participationId(), command.criterionId(),
                command.criterionRevision(), command.referenceId(), command.reason(), command.evidence(),
                command.externalRecipient(), attendance);
    }

    public String calendar(UUID actor, UUID project, String operation, ProjectWorkflowCommands.CalendarEntry command) {
        return jdbc.queryForObject("SELECT public.epms_project_operational_calendar(?,?,?,?,?,?,?,?,?,?,?)",
                String.class, actor, project, operation, command.version(), command.itemId(), command.kind(),
                command.title(), command.scheduledOn(), command.reason(), command.scheduledAt(),
                command.reminderMinutes());
    }
}
