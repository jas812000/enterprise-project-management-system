package com.jamesstevens.epms.label.service;

import com.jamesstevens.epms.label.dto.LabelCommands;
import com.jamesstevens.epms.label.repository.LabelCommandRepository;
import com.jamesstevens.epms.project.service.ProjectServiceSupport;
import com.jamesstevens.epms.user.repository.UserRepository;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.stereotype.Service;

@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class LabelCommandService {
    private final LabelCommandRepository commands;
    private final UserRepository users;

    public LabelCommandService(LabelCommandRepository commands, UserRepository users) {
        this.commands = commands;
        this.users = users;
    }

    public String list(UUID project) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> commands.list(actor, project)));
    }

    public String create(UUID project, LabelCommands.Create request) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> commands.create(actor, project, request)));
    }

    public String update(UUID project, UUID label, LabelCommands.Update request) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> commands.update(actor, project, label, request)));
    }

    public String archive(UUID project, UUID label, LabelCommands.Archive request) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> commands.archive(actor, project, label, request)));
    }

    public String taskLabels(UUID project, UUID task, String operation, UUID label, Long version) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(
                () -> commands.taskLabels(actor, project, task, operation, label, version)));
    }

    private static String authorized(String result) {
        if (result == null) {
            throw new AccessDeniedException("Label operation denied");
        }
        return result;
    }
}
