package com.jamesstevens.epms.security.web;

import java.util.Optional;
import java.util.UUID;
import com.jamesstevens.epms.security.service.ServletSessionDatabaseAdapter;
import com.jamesstevens.epms.user.entity.User;
import com.jamesstevens.epms.user.entity.UserCredential;
import com.jamesstevens.epms.security.service.AuthenticatedSessionValidationService;
import com.jamesstevens.epms.user.repository.UserRepository;
import com.jamesstevens.epms.user.repository.UserCredentialRepository;

import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

import org.springframework.security.authentication.AnonymousAuthenticationToken;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.stereotype.Component;
import org.springframework.dao.DataAccessException;
import org.springframework.transaction.TransactionException;
import org.springframework.web.filter.OncePerRequestFilter;
import org.jspecify.annotations.NonNull;

import java.io.IOException;
import java.util.Objects;

@Component
public class AuthenticatedSessionValidationFilter
        extends OncePerRequestFilter {

    private static final String HTTP_GET = "GET";
    private static final String HTTP_POST = "POST";
    private static final String APPEARANCE_PATH = "/api/settings/appearance";

    private final AuthenticatedSessionValidationService validationService;
    private final UserRepository userRepository;
    private final UserCredentialRepository credentialRepository;
    private final ServletSessionDatabaseAdapter persistentSessions;

    public AuthenticatedSessionValidationFilter(
            AuthenticatedSessionValidationService validationService,
            UserRepository userRepository,
            UserCredentialRepository credentialRepository,
            ServletSessionDatabaseAdapter persistentSessions) {
        super();
        this.validationService = Objects.requireNonNull(validationService);
        this.userRepository = Objects.requireNonNull(userRepository);
        this.credentialRepository = Objects.requireNonNull(credentialRepository);
        this.persistentSessions = Objects.requireNonNull(persistentSessions);
    }

    private static boolean isProvisionalAccessDenied(UserCredential credential) {
        return !com.jamesstevens.epms.security.service.ProvisionalCredentialAccess
                .isAuthenticationAllowed(credential, java.time.Instant.now());
    }

    @Override
    protected void doFilterInternal(
            @NonNull HttpServletRequest request,
            @NonNull HttpServletResponse response,
            @NonNull FilterChain filterChain)
            throws ServletException, IOException {

        Authentication authentication =
                SecurityContextHolder.getContext().getAuthentication();
        boolean continueChain = authentication == null
                || !authentication.isAuthenticated()
                || authentication instanceof AnonymousAuthenticationToken;
        if (!continueChain) {
            try {
                continueChain = validateAuthenticatedSession(request, response, authentication);
            } catch (DataAccessException | TransactionException failure) {
                // Do not treat an unavailable identity store as a valid session.
                SecurityContextHolder.clearContext();
                response.setStatus(HttpServletResponse.SC_SERVICE_UNAVAILABLE);
                response.setContentType("application/problem+json");
                response.getWriter().write("{\"title\":\"Authentication Unavailable\",\"status\":503,"
                        + "\"detail\":\"Authentication is temporarily unavailable.\"}");
                return;
            }
        }
        if (continueChain) {
            filterChain.doFilter(request, response);
        }
    }

    @SuppressWarnings("PMD.ConfusingTernary") // Explicit negative checks deny invalid sessions.
    private boolean validateAuthenticatedSession(HttpServletRequest request, HttpServletResponse response,
            Authentication authentication) throws IOException {
        boolean continueChain = false;
        boolean ineligible = !validationService.isEligible(authentication.getName());
        if (ineligible) {
            SecurityContextHolder.clearContext();
            jakarta.servlet.http.HttpSession session = request.getSession(false);
            if (session != null) {
                session.invalidate();
            }
            response.setStatus(HttpServletResponse.SC_UNAUTHORIZED);
            response.setContentType("application/problem+json");
            response.getWriter().write(
                    "{\"type\":\"about:blank\","
                            + "\"title\":\"Authentication Required\","
                            + "\"status\":401,"
                            + "\"detail\":\"Authentication is required.\"}"
            );
        } else {
            Optional<User> user = userRepository.findByEmailIgnoreCase(authentication.getName());
            Optional<UserCredential> credential = user.flatMap(
                    account -> credentialRepository.findByUserId(account.getUserId()));
            jakarta.servlet.http.HttpSession session = request.getSession(false);
            if (credential.isEmpty() || session == null
                    || !(session.getAttribute("EPMS_PASSWORD_CHANGED_AT") instanceof Long issuedAt)
                    || issuedAt != credential.get().getPasswordChangedAt().toInstant().toEpochMilli()) {
                SecurityContextHolder.clearContext();
                if (session != null) {
                    session.invalidate();
                }
                response.sendError(HttpServletResponse.SC_UNAUTHORIZED);
            } else if (!SessionDeadlineEnforcement.isWithinDeadlines(session,
                    java.time.Instant.now(), !credential.get().isMustChangePassword())) {
                SecurityContextHolder.clearContext();
                session.invalidate();
                response.sendError(HttpServletResponse.SC_UNAUTHORIZED);
            } else if (isProvisionalAccessDenied(credential.get())) {
                SecurityContextHolder.clearContext();
                session.invalidate();
                response.sendError(HttpServletResponse.SC_UNAUTHORIZED);
            } else if (!isPersistentSessionValid(session, user.orElseThrow().getUserId())) {
                SecurityContextHolder.clearContext();
                session.invalidate();
                response.sendError(HttpServletResponse.SC_UNAUTHORIZED);
            } else if (credential.get().isMustChangePassword()) {
                String path = request.getServletPath();
                boolean allowed = ("/api/auth/me".equals(path) && HTTP_GET.equals(request.getMethod()))
                        || ("/api/auth/csrf".equals(path) && HTTP_GET.equals(request.getMethod()))
                        || ("/api/auth/change-password".equals(path) && HTTP_POST.equals(request.getMethod()))
                        || ("/api/auth/logout".equals(path) && HTTP_POST.equals(request.getMethod()));
                if (allowed) {
                    SessionDeadlineEnforcement.recordActivity(session, java.time.Instant.now());
                    continueChain = true;
                } else {
                    response.sendError(HttpServletResponse.SC_FORBIDDEN);
                }
            } else if (user.orElseThrow().isExternalStakeholder()
                    && !stakeholderAccessAllowed(request.getRequestURI().substring(request.getContextPath().length()),
                            request.getMethod())) {
                response.sendError(HttpServletResponse.SC_FORBIDDEN);
            } else if (userRepository.initialAccessRestricted(user.orElseThrow().getUserId())
                    && !initialAccessAllowed(request.getRequestURI().substring(request.getContextPath().length()),
                            request.getMethod(), user.orElseThrow().getUserId())) {
                response.setStatus(HttpServletResponse.SC_FORBIDDEN);
                response.setContentType("application/problem+json");
                response.getWriter().write("{\"type\":\"about:blank\",\"title\":\"Forbidden\","
                        + "\"status\":403,\"detail\":\"Access to this resource is denied.\"}");
            } else {
                continueChain = true;
            }
        }
        return continueChain;
    }

    // Only the protected personal messaging workspace, not project collaboration or directory APIs.
    private static boolean organizationMessageAccessAllowed(String path, String method) {
        return switch (method) {
            case HTTP_GET -> switch (path) {
                case "/messages", "/api/messages", "/api/messages/page", "/api/messages/recipients",
                        "/api/messages/unread" -> true;
                default -> false;
            };
            case HTTP_POST -> "/api/messages".equals(path)
                    || path.matches("/api/messages/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-"
                            + "[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/state");
            case null, default -> false;
        };
    }

    /* default */ static boolean stakeholderAccessAllowed(String path, String method) {
        return organizationMessageAccessAllowed(path, method) || switch (method) {
            case HTTP_GET -> switch (path) {
                case "/api/auth/me", "/api/auth/csrf", "/api/auth/recovery/status",
                        "/api/branding/display", "/api/branding/display/logo",
                        "/api/settings/session", APPEARANCE_PATH, "/api/stakeholders/projects",
                        "/", "/index.html", "/settings", "/about", "/access-denied", "/change-password",
                        "/favicon.ico" -> true;
                default -> path.startsWith("/assets/");
            };
            case HTTP_POST -> "/api/auth/logout".equals(path) || "/api/auth/change-password".equals(path)
                    || "/api/settings/session/activity".equals(path);
            case "PUT" -> APPEARANCE_PATH.equals(path);
            case null, default -> false;
        };
    }

    // Essential self-service and protected personal messaging only. No business API prefix grants.
    /* default */ static boolean initialAccessAllowed(String path, String method, UUID owner) {
        String ownProfile = "/api/employees/" + owner;
        return organizationMessageAccessAllowed(path, method) || switch (method) {
            case HTTP_GET -> switch (path) {
                case "/api/auth/me", "/api/auth/csrf", "/api/auth/recovery/status",
                        "/api/branding/display", "/api/branding/display/logo",
                        "/api/auth/recovery/assisted/capability",
                        "/api/settings/session", APPEARANCE_PATH, "/api/employees/me/work-email",
                        "/api/employees/action-inbox", "/api/employees/me", "/profile",
                        "/api/projects/assistant-projects" -> true;
                default -> "/".equals(path) || "/index.html".equals(path) || "/settings".equals(path)
                        || "/about".equals(path) || "/access-denied".equals(path) || "/change-password".equals(path)
                        || "/notifications".equals(path)
                        || (ownProfile + "/personal").equals(path) || (ownProfile + "/identity").equals(path)
                        || (ownProfile + "/corrections").equals(path)
                        || path.matches(ownProfile + "/corrections/[0-9a-fA-F-]{36}")
                        || path.startsWith("/assets/") || "/favicon.ico".equals(path)
                        || path.matches("/api/projects/[0-9a-fA-F-]{36}/assistant-project");
            };
            case HTTP_POST -> "/api/settings/session/activity".equals(path)
                    || "/api/auth/logout".equals(path) || "/api/auth/change-password".equals(path)
                    || "/api/employees/me/work-email/confirm".equals(path)
                    || (ownProfile + "/personal").equals(path) || (ownProfile + "/photo").equals(path)
                    || (ownProfile + "/corrections").equals(path)
                    || path.matches("/api/employees/correction-inbox/[0-9a-fA-F-]{36}/acknowledge")
                    || path.matches("/api/employees/action-inbox/[0-9a-fA-F-]{36}/acknowledge")
                    || path.matches("/api/projects/[0-9a-fA-F-]{36}/assistant-proposals");
            case "PUT" -> APPEARANCE_PATH.equals(path);
            default -> false;
        };
    }

    private boolean isPersistentSessionValid(jakarta.servlet.http.HttpSession session, UUID userId) {
        return session.getAttribute(ServletSessionDatabaseAdapter.SESSION_ID_ATTRIBUTE) instanceof UUID sessionId
                && persistentSessions.validate(userId, sessionId);
    }
}
