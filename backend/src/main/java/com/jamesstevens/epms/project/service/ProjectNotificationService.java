package com.jamesstevens.epms.project.service;

import com.jamesstevens.epms.project.repository.ProjectNotificationRepository;
import com.jamesstevens.epms.user.repository.UserRepository;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.stereotype.Service;

@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectNotificationService {
    private final ProjectNotificationRepository repository;
    private final UserRepository users;

    public ProjectNotificationService(ProjectNotificationRepository repository, UserRepository users) {
        this.repository = repository;
        this.users = users;
    }

    public String preferences() {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> repository.preferences(actor));
    }

    public String updatePreferences(boolean enabled) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> repository.updatePreferences(actor, enabled));
    }

    public String unread() {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> repository.unread(actor));
    }

    public String inbox(int limit, int offset) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> repository.inbox(actor, limit, offset));
    }

    public boolean read(UUID notification) {
        return receipt(notification, "READ");
    }

    public boolean acknowledge(UUID notification) {
        return receipt(notification, "ACKNOWLEDGE");
    }

    private boolean receipt(UUID notification, String action) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> repository.receipt(actor, notification, action));
    }

    public String failures(int limit, int offset) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> repository.failures(actor, limit, offset));
    }

    public boolean retry(String kind, UUID source) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> repository.retry(actor, kind, source));
    }
}
