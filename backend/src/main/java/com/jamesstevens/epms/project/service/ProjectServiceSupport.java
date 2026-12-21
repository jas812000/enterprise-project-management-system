package com.jamesstevens.epms.project.service;

import com.jamesstevens.epms.common.exception.ResourceConflictException;
import com.jamesstevens.epms.common.exception.ResourceNotFoundException;
import com.jamesstevens.epms.user.entity.User;
import com.jamesstevens.epms.user.repository.UserRepository;
import java.sql.SQLException;
import java.util.UUID;
import java.util.function.Supplier;
import org.springframework.dao.DataAccessException;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.authentication.AnonymousAuthenticationToken;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.context.SecurityContextHolder;

/** Shared trusted actor resolution and sanitized database failure translation. */
public final class ProjectServiceSupport {
    public static final String PROJECT_NAME_EXISTS = "PROJECT_NAME_EXISTS";

    private ProjectServiceSupport() {
    }

    public static UUID actorId(UserRepository users) {
        Authentication authentication = SecurityContextHolder.getContext().getAuthentication();

        if (authentication == null || !authentication.isAuthenticated()
                || authentication instanceof AnonymousAuthenticationToken) {
            throw new AccessDeniedException("Authenticated EPMS user required");
        }

        User user = users.findByEmailIgnoreCase(authentication.getName())
                .orElseThrow(() -> new AccessDeniedException("Authenticated user unavailable"));

        if (!user.isActive() || user.isArchived()) {
            throw new AccessDeniedException("Inactive actor");
        }

        return user.getUserId();
    }

    public static <T> T execute(Supplier<T> action) {
        try {
            return action.get();
        } catch (DataAccessException exception) {
            throw translate(exception, false);
        }
    }

    public static <T> T executeDraftCreate(Supplier<T> action) {
        try {
            return action.get();
        } catch (DataAccessException exception) {
            throw translate(exception, true);
        }
    }

    private static RuntimeException translate(DataAccessException exception, boolean creating) {
        RuntimeException translated =
                new DataAccessResourceFailureException("Project operation unavailable");

        Throwable cause = exception;

        while (cause != null) {
            if (cause instanceof SQLException sql && sql.getSQLState() != null) {
                translated = switch (sql.getSQLState()) {
                    case "42501" ->
                            new AccessDeniedException("Project operation denied");
                    case "P0002" ->
                            new ResourceNotFoundException("Governance resource unavailable");
                    case "22023" ->
                            new IllegalArgumentException("Invalid Project operation");
                    case "23505" -> creating && sql.getMessage() != null
                            && sql.getMessage().contains("\"ux_projects_org_normalized_name\"")
                            ? new ResourceConflictException(PROJECT_NAME_EXISTS)
                            : new ResourceConflictException("Project operation conflicts with current data");
                    case "23514", "40001" ->
                            new ResourceConflictException("Project operation conflicts with current data");
                    default ->
                            new DataAccessResourceFailureException("Project operation unavailable");
                };

                break;
            }

            cause = cause.getCause();
        }

        return translated;
    }
}
