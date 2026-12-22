package com.jamesstevens.epms.task.service;

import com.jamesstevens.epms.project.service.ProjectServiceSupport;
import com.jamesstevens.epms.task.dto.TaskCommands;
import com.jamesstevens.epms.task.repository.TaskCommandRepository;
import com.jamesstevens.epms.user.repository.UserRepository;
import edu.umd.cs.findbugs.annotations.SuppressFBWarnings;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.stereotype.Service;

@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class TaskCommandService {
    private final TaskCommandRepository commands;
    private final UserRepository users;

    @SuppressFBWarnings(value = "EI_EXPOSE_REP2",
            justification = "Spring injects managed repositories; copying them would break dependency injection.")
    public TaskCommandService(TaskCommandRepository commands, UserRepository users) {
        this.commands = commands;
        this.users = users;
    }

    public String create(UUID project, TaskCommands.Create request) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> commands.create(actor, project, request)));
    }

    public String read(UUID project, UUID task) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> commands.read(actor, project, task)));
    }

    public String update(UUID project, UUID task, TaskCommands.Update request) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> commands.update(actor, project, task, request)));
    }

    public String assign(UUID project, UUID task, TaskCommands.Assign request) {
        return assignment(project, task, "ASSIGN", request.version(), request.assigneeId(), null);
    }

    public String select(UUID project, UUID task, TaskCommands.Select request) {
        return assignment(project, task, "SELECT", request.version(), null, null);
    }

    public String reassign(UUID project, UUID task, TaskCommands.Reassign request) {
        return assignment(project, task, "REASSIGN", request.version(), request.assigneeId(), request.reason());
    }

    private String assignment(UUID project, UUID task, String operation, Long version, UUID assignee, String reason) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(
                () -> commands.assignment(actor, project, task, operation, version, assignee, reason)));
    }

    public String transition(UUID project, UUID task, TaskCommands.Lifecycle request) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> commands.transition(actor, project, task, request)));
    }

    public String reviewer(UUID project, TaskCommands.Reviewer request) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> commands.reviewer(actor, project, request)));
    }

    public String reviewerHistory(UUID project, UUID participation, int limit, int offset) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(
                () -> commands.reviewerHistory(actor, project, participation, limit, offset)));
    }

    public String createTime(UUID project, UUID task, TaskCommands.TimeCreate request) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> commands.createTime(actor, project, task, request)));
    }

    public String updateTime(UUID project, UUID task, UUID entry, TaskCommands.TimeUpdate request) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> commands.updateTime(actor, project, task, entry,
                request)));
    }

    public String timeEntries(UUID project, UUID task, int limit, int offset) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> commands.timeEntries(actor, project, task,
                limit, offset)));
    }

    public String history(UUID project, UUID task) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> commands.history(actor, project, task)));
    }

    public String board(UUID project, UUID team, String column, String search, boolean includeCancelled,
                        int limit, int offset, String sort, UUID label) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> commands.board(actor, project, team, column, search,
                includeCancelled, limit, offset, sort, label)));
    }

    public String report(UUID project, String mode, int limit, int offset) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> commands.report(actor, project, mode, limit, offset)));
    }

    public TaskCommands.DependencyResult removeDependency(UUID project, UUID task,
                                                          TaskCommands.RemoveDependency request) {
        UUID actor = ProjectServiceSupport.actorId(users);
        UUID result = authorized(ProjectServiceSupport.execute(() -> commands.removeDependency(actor, project,
                task, request)));
        return new TaskCommands.DependencyResult(result);
    }

    public TaskCommands.DependencyResult addDependency(UUID project, UUID task, TaskCommands.Dependency request) {
        UUID actor = ProjectServiceSupport.actorId(users);
        UUID result = authorized(ProjectServiceSupport.execute(() -> commands.addDependency(actor, project, task,
                request)));
        return new TaskCommands.DependencyResult(result);
    }

    private static <T> T authorized(T result) {
        if (result == null) {
            throw new AccessDeniedException("Task operation denied");
        }
        return result;
    }
}
