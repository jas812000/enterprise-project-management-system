package com.jamesstevens.epms.project.service;

import com.jamesstevens.epms.project.dto.ProjectWorkflowCommands;
import com.jamesstevens.epms.project.repository.ProjectLifecycleRepository;
import com.jamesstevens.epms.user.repository.UserRepository;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.stereotype.Service;

@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectLifecycleService {
    private final ProjectLifecycleRepository repository;
    private final UserRepository users;

    public ProjectLifecycleService(ProjectLifecycleRepository repository, UserRepository users) {
        this.repository = repository;
        this.users = users;
    }

    public String workspace(UUID project) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return requireWorkflow(ProjectServiceSupport.execute(() -> repository.workspace(actor, project)));
    }

    public long transition(UUID project, String operation, Long version, String code, String reason) {
        UUID actor = ProjectServiceSupport.actorId(users);
        Long result = ProjectServiceSupport.execute(
                () -> repository.transition(actor, project, operation, version, code, reason));
        if (result == null) {
            throw new AccessDeniedException("Project lifecycle operation denied");
        }
        return result;
    }

    public String review(UUID project, String operation, Long version, UUID review, UUID participation,
                         String comment, String recommendations) {
        UUID actor = ProjectServiceSupport.actorId(users);
        String result = ProjectServiceSupport.execute(
                () -> repository.review(actor, project, operation, version, review, participation,
                        comment, recommendations));
        if (result == null) {
            throw new AccessDeniedException("Project interim review operation denied");
        }
        return result;
    }

    public String followup(UUID project, UUID review, String operation, ProjectWorkflowCommands.Followup command) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return requireWorkflow(ProjectServiceSupport.execute(
                () -> repository.followup(actor, project, review, operation, command)));
    }

    public String lifecycleRequest(UUID project, UUID request, String operation,
                                   ProjectWorkflowCommands.LifecycleRequest command) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return requireWorkflow(ProjectServiceSupport.execute(
                () -> repository.lifecycleRequest(actor, project, request, operation, command)));
    }

    public String blocker(UUID project, UUID blocker, String operation, ProjectWorkflowCommands.Blocker command) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return requireWorkflow(ProjectServiceSupport.execute(
                () -> repository.blocker(actor, project, blocker, operation, command)));
    }

    private static String requireWorkflow(String result) {
        if (result == null) {
            throw new AccessDeniedException("Project workflow operation denied");
        }
        return result;
    }

    public String finalReview(UUID project, UUID review, String operation,
                              ProjectWorkflowCommands.FinalReview command) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return requireWorkflow(ProjectServiceSupport.execute(
                () -> repository.finalReview(actor, project, review, operation, command)));
    }

    public String returned(UUID project, UUID review, String operation, ProjectWorkflowCommands.Returned command) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return requireWorkflow(ProjectServiceSupport.execute(
                () -> repository.returned(actor, project, review, operation, command)));
    }

    public String delivery(UUID project, String operation, ProjectWorkflowCommands.Delivery command) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return requireWorkflow(ProjectServiceSupport.execute(
                () -> repository.delivery(actor, project, operation, command)));
    }

    public String calendar(UUID project, String operation, ProjectWorkflowCommands.CalendarEntry command) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return requireWorkflow(ProjectServiceSupport.execute(
                () -> repository.calendar(actor, project, operation, command)));
    }
}
