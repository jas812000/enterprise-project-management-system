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
                    java.time.Instant.now())) {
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
                boolean allowed = ("/api/auth/me".equals(path) && "GET".equals(request.getMethod()))
                        || ("/api/auth/csrf".equals(path) && "GET".equals(request.getMethod()))
                        || ("/api/auth/change-password".equals(path) && "POST".equals(request.getMethod()))
                        || ("/api/auth/logout".equals(path) && "POST".equals(request.getMethod()));
                if (allowed) {
                    SessionDeadlineEnforcement.recordActivity(session, java.time.Instant.now());
                    continueChain = true;
                } else {
                    response.sendError(HttpServletResponse.SC_FORBIDDEN);
                }
            } else {
                SessionDeadlineEnforcement.recordActivity(session, java.time.Instant.now());
                continueChain = true;
            }
        }
        return continueChain;
    }

    private boolean isPersistentSessionValid(jakarta.servlet.http.HttpSession session, UUID userId) {
        return session.getAttribute(ServletSessionDatabaseAdapter.SESSION_ID_ATTRIBUTE) instanceof UUID sessionId
                && persistentSessions.validate(userId, sessionId);
    }
}
