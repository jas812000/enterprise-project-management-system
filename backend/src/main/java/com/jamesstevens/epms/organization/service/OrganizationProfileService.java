package com.jamesstevens.epms.organization.service;

import com.jamesstevens.epms.project.service.ProjectServiceSupport;
import com.jamesstevens.epms.user.repository.UserRepository;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.stereotype.Service;

/** Session-bound entry point to the protected Organization profile operation. */
@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class OrganizationProfileService {
    private static final String APPLIED = "APPLIED";
    private final JdbcOperations jdbc;
    private final UserRepository users;

    public OrganizationProfileService(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc,
                                      UserRepository users) {
        this.jdbc = jdbc;
        this.users = users;
    }

    public String read() {
        return execute(false, null, null, null, null, false);
    }

    public String update(Long version, String name, String description, String reason, Boolean confirmed) {
        return execute(true, version, name, description, reason, confirmed);
    }

    public String criticalInbox(int offset) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> jdbc.queryForObject(
                "SELECT public.epms_organization_critical_inbox(?, ?)", String.class, actor, offset));
    }

    public void acknowledgeCritical(UUID eventId) {
        UUID actor = ProjectServiceSupport.actorId(users);
        String code = ProjectServiceSupport.execute(() -> jdbc.queryForObject(
                "SELECT public.epms_organization_critical_ack(?, ?)", String.class, actor, eventId));
        if (!APPLIED.equals(code)) {
            throw new AccessDeniedException("Critical notification unavailable");
        }
    }

    private String execute(boolean update, Long version, String name, String description, String reason,
            Boolean confirmed) {
        UUID actor = ProjectServiceSupport.actorId(users);
        String result = ProjectServiceSupport.execute(() -> jdbc.queryForObject(
                "SELECT public.epms_organization_profile_v2(?, ?, ?, ?, ?, ?, ?)",
                String.class, actor, update, version, name, description, reason, confirmed));
        if (result == null) {
            throw new AccessDeniedException("Organization operation denied");
        }
        return result;
    }
}
