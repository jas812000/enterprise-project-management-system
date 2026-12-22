package com.jamesstevens.epms.task.repository;

import com.jamesstevens.epms.task.dto.TaskCommands;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.stereotype.Repository;

@Repository
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class TaskCommandRepository {
    private static final String DEFINITION = "SELECT public.epms_task_definition(?,?,?,?,?,?,?,?,?,?,?)";
    private static final String ASSIGNMENT_SQL = "SELECT public.epms_task_assignment(?,?,?,?,?,?,?)";
    private final JdbcOperations jdbc;

    public TaskCommandRepository(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public String create(UUID actor, UUID project, TaskCommands.Create request) {
        return jdbc.queryForObject("SELECT public.epms_task_definition_linked(?,?,?,?,?,?,?,?,?,?,?,?)",
                String.class, actor, "CREATE", project, null,
                request.participationId(), null, request.title(), request.description(), request.priorityCode(),
                request.startDate(), request.dueDate(), request.deficiencyId());
    }

    public String read(UUID actor, UUID project, UUID task) {
        return jdbc.queryForObject(DEFINITION, String.class, actor, "READ", project, task,
                null, null, null, null, null, null, null);
    }

    public String update(UUID actor, UUID project, UUID task, TaskCommands.Update request) {
        return jdbc.queryForObject(DEFINITION, String.class, actor, "UPDATE", project, task,
                null, request.version(), request.title(), request.description(), request.priorityCode(),
                request.startDate(), request.dueDate());
    }

    public String assignment(UUID actor, UUID project, UUID task, String operation, Long version,
                             UUID assignee, String reason) {
        return jdbc.queryForObject(ASSIGNMENT_SQL, String.class, actor, operation, project, task,
                version, assignee, reason);
    }

    public String transition(UUID actor, UUID project, UUID task, TaskCommands.Lifecycle request) {
        return jdbc.queryForObject("SELECT public.epms_task_lifecycle(?,?,?,?,?,?,?)", String.class,
                actor, project, task, request.operation(), request.version(), request.reasonCode(), request.comment());
    }

    public String reviewer(UUID actor, UUID project, TaskCommands.Reviewer request) {
        return jdbc.queryForObject("SELECT public.epms_task_reviewer_command(?,?,?,?,?,?)", String.class,
                actor, project, request.participationId(), request.operation(), request.reviewerId(), request.reason());
    }

    public String reviewerHistory(UUID actor, UUID project, UUID participation, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_task_reviewer_history(?,?,?,?,?)", String.class,
                actor, project, participation, limit, offset);
    }

    public String createTime(UUID actor, UUID project, UUID task, TaskCommands.TimeCreate request) {
        return jdbc.queryForObject("SELECT public.epms_task_time_write(?,?,?,?,?,?,?,?)", String.class,
                actor, project, task, null, null, request.workDate(), request.durationMinutes(), request.description());
    }

    public String updateTime(UUID actor, UUID project, UUID task, UUID entry, TaskCommands.TimeUpdate request) {
        return jdbc.queryForObject("SELECT public.epms_task_time_write(?,?,?,?,?,?,?,?)", String.class,
                actor, project, task, entry, request.version(), request.workDate(), request.durationMinutes(),
                request.description());
    }

    public String timeEntries(UUID actor, UUID project, UUID task, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_task_time_read(?,?,?,?,?)", String.class,
                actor, project, task, limit, offset);
    }

    public String history(UUID actor, UUID project, UUID task) {
        return jdbc.queryForObject("SELECT public.epms_task_history(?,?,?)", String.class, actor, project, task);
    }

    public String board(UUID actor, UUID project, UUID team, String column, String search,
                        boolean includeCancelled, int limit, int offset, String sort, UUID label) {
        return jdbc.queryForObject("SELECT public.epms_task_board_sorted(?,?,?,?,?,?,?,?,?,?)", String.class,
                actor, project, team, column, search, includeCancelled, limit, offset, sort, label);
    }

    public String report(UUID actor, UUID project, String mode, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_task_report(?,?,?,?,?)", String.class,
                actor, project, mode, limit, offset);
    }

    public UUID removeDependency(UUID actor, UUID project, UUID task, TaskCommands.RemoveDependency request) {
        return jdbc.queryForObject("SELECT public.epms_task_dependency_remove(?,?,?,?,?,?)", UUID.class,
                actor, project, task, request.prerequisiteId(), request.version(), request.reason());
    }

    public UUID addDependency(UUID actor, UUID project, UUID task, TaskCommands.Dependency request) {
        return jdbc.queryForObject("SELECT public.epms_task_dependency_add(?,?,?,?,?)", UUID.class,
                actor, project, task, request.prerequisiteId(), request.version());
    }
}
