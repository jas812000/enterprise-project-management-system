package com.jamesstevens.epms.project.service;

import com.jamesstevens.epms.project.dto.ManagementAlternateRequest;
import com.jamesstevens.epms.project.dto.ManagementSuccessionRequest;
import com.jamesstevens.epms.project.repository.ProjectManagementAlternateRepository;
import com.jamesstevens.epms.user.repository.UserRepository;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.stereotype.Service;

@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectManagementAlternateService {
    private final ProjectManagementAlternateRepository repository;
    private final UserRepository users;

    public ProjectManagementAlternateService(ProjectManagementAlternateRepository repository, UserRepository users) {
        this.repository = repository;
        this.users = users;
    }

    public String read(UUID project, String scope) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> repository.read(actor, project, scope)));
    }

    public String change(UUID project, String scope, String operation, ManagementAlternateRequest request) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> repository.change(actor, project, scope,
                operation, request)));
    }

    private static String authorized(String result) {
        if (result == null) {
            throw new AccessDeniedException("Management alternate operation denied");
        }
        return result;
    }

    public String activate(UUID project, String scope, ManagementSuccessionRequest request) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return authorized(ProjectServiceSupport.execute(() -> repository.activate(actor, project, scope, request)));
    }
}
