package com.jamesstevens.epms.organization.service;

import com.jamesstevens.epms.common.exception.ResourceNotFoundException;
import com.jamesstevens.epms.project.service.ProjectServiceSupport;
import com.jamesstevens.epms.user.repository.UserRepository;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.stereotype.Service;

/** Appearance and branding commands scoped to the current authenticated account. */
@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class AppearanceService {
    private final JdbcOperations jdbc;
    private final UserRepository users;

    public AppearanceService(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc, UserRepository users) {
        this.jdbc = jdbc;
        this.users = users;
    }

    public String readPreferences() {
        return preferences(false, null, null, null, null);
    }

    public String updatePreferences(Long version, String theme, String density, String sidebar) {
        return preferences(true, version, theme, density, sidebar);
    }

    private String preferences(boolean update, Long version, String theme, String density, String sidebar) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return allowed(ProjectServiceSupport.execute(() -> jdbc.queryForObject(
                "SELECT public.epms_appearance_preferences(?,?,?,?,?,?)", String.class,
                actor, update, version, theme, density, sidebar)));
    }

    public String displayBranding() {
        UUID actor = ProjectServiceSupport.actorId(users);
        return allowed(ProjectServiceSupport.execute(() -> jdbc.queryForObject(
                "SELECT public.epms_display_branding(?)", String.class, actor)));
    }

    public byte[] displayLogo() {
        UUID actor = ProjectServiceSupport.actorId(users);
        byte[] content = ProjectServiceSupport.execute(() -> jdbc.queryForObject(
                "SELECT public.epms_display_branding_logo(?)", byte[].class, actor));
        if (content == null) {
            throw new ResourceNotFoundException("Organization logo unavailable");
        }
        return content;
    }

    public String readBranding() {
        return branding("READ", null);
    }

    public String updateApplicationName(Long version, String name) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return allowed(ProjectServiceSupport.execute(() -> jdbc.queryForObject(
                "SELECT public.epms_organization_application_name(?,?,?)", String.class, actor, version, name)));
    }

    public String uploadLogo(byte[] content) {
        LogoPngValidator.validate(content);
        return branding("UPLOAD", content);
    }

    public String removeLogo() {
        return branding("REMOVE", null);
    }

    private String branding(String action, byte[] content) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return allowed(ProjectServiceSupport.execute(() -> jdbc.queryForObject(
                "SELECT public.epms_organization_branding(?,?,?)", String.class, actor, action, content)));
    }

    public byte[] logo() {
        UUID actor = ProjectServiceSupport.actorId(users);
        byte[] content = ProjectServiceSupport.execute(() -> jdbc.queryForObject(
                "SELECT public.epms_organization_logo(?)", byte[].class, actor));
        if (content == null) {
            throw new ResourceNotFoundException("Organization logo unavailable");
        }
        return content;
    }

    private static String allowed(String result) {
        if (result == null) {
            throw new AccessDeniedException("Appearance operation denied");
        }
        return result;
    }
}
