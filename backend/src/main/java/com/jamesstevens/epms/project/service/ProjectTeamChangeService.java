package com.jamesstevens.epms.project.service;

import com.jamesstevens.epms.project.dto.ProjectTeamChangeRequest;
import com.jamesstevens.epms.project.repository.ProjectTeamChangeRepository;
import com.jamesstevens.epms.user.repository.UserRepository;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.stereotype.Service;

@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectTeamChangeService {
    private final ProjectTeamChangeRepository repository;
    private final UserRepository users;

    public ProjectTeamChangeService(ProjectTeamChangeRepository repository, UserRepository users) {
        this.repository = repository;
        this.users = users;
    }

    public long change(UUID project, String operation, ProjectTeamChangeRequest request) {
        UUID actor = ProjectServiceSupport.actorId(users);
        Long version = ProjectServiceSupport.execute(() -> repository.change(actor, project, operation, request));
        if (version == null) {
            throw new AccessDeniedException("Project Team change denied");
        }
        return version;
    }
}
