package com.jamesstevens.epms.security.web;

import com.jamesstevens.epms.security.service.AuthenticationSecurityAuditService;
import com.jamesstevens.epms.security.service.EpmsAuthenticatedPrincipal;
import com.jamesstevens.epms.security.service.ServletSessionDatabaseAdapter;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import jakarta.servlet.http.HttpSession;
import java.io.IOException;
import java.time.Instant;
import java.util.UUID;
import org.springframework.dao.DataAccessException;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.http.MediaType;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.stereotype.Component;
import org.springframework.transaction.TransactionException;

/** Registers persistent sessions before login success and revokes them before local logout. */
@Component
public class PersistentServletSessionHandler {
    private static final Logger LOGGER = LoggerFactory.getLogger(PersistentServletSessionHandler.class);
    private static final int SESSION_IDLE_SECONDS = 1800;
    private static final String LOGOUT_UNAVAILABLE = "epms.persistentLogoutUnavailable";
    private final ServletSessionDatabaseAdapter sessions;
    private final AuthenticationSecurityAuditService audit;

    public PersistentServletSessionHandler(ServletSessionDatabaseAdapter sessions,
            AuthenticationSecurityAuditService audit) {
        this.sessions = sessions;
        this.audit = audit;
    }

    public void login(HttpServletRequest request, HttpServletResponse response,
            Authentication authentication) throws IOException {
        if (authentication.getPrincipal() instanceof EpmsAuthenticatedPrincipal principal
                && principal.credentialVersion() != null) {
            UUID sessionId = null;
            boolean unavailable = false;
            try {
                sessionId = register(request, principal);
            } catch (RuntimeException failure) { // NOPMD - mandatory audit/registration must fail closed.
                LOGGER.warn("Successful-login security audit or persistent session registration unavailable");
                unavailable = true;
            }
            if (sessionId == null) {
                reject(request, response, unavailable);
            } else {
                bindSession(request, response, principal, sessionId);
            }
        } else {
            reject(request, response, false);
        }
    }

    private UUID register(HttpServletRequest request, EpmsAuthenticatedPrincipal principal) {
        // Do not leave the old database session active when authenticating again in the same browser.
        revokeBoundSession(request.getSession(false));
        UUID sessionId = null;
        if (audit.recordVersionedSuccessfulLogin(principal.userId(), principal.credentialVersion(), request)) {
            sessionId = sessions.register(principal.userId(), principal.credentialVersion());
        }
        return sessionId;
    }

    private static void bindSession(HttpServletRequest request, HttpServletResponse response,
            EpmsAuthenticatedPrincipal principal, UUID sessionId) throws IOException {
        HttpSession session = request.getSession(true);
        session.removeAttribute(AssistedRecoveryController.RECOVERY_SESSION_ATTRIBUTE);
        long now = Instant.now().toEpochMilli();
        session.setAttribute(ServletSessionDatabaseAdapter.SESSION_ID_ATTRIBUTE, sessionId);
        session.setAttribute(ServletSessionDatabaseAdapter.USER_ID_ATTRIBUTE, principal.userId());
        session.setAttribute("EPMS_PASSWORD_CHANGED_AT", principal.credentialVersion().toInstant().toEpochMilli());
        session.setAttribute("EPMS_SESSION_STARTED_AT", now);
        session.setAttribute("EPMS_AUTHENTICATED_AT", now);
        session.setAttribute("EPMS_LAST_ACTIVITY_AT", now);
        session.setMaxInactiveInterval(SESSION_IDLE_SECONDS);
        response.setStatus(HttpServletResponse.SC_OK);
        response.setContentType(MediaType.APPLICATION_JSON_VALUE);
        response.getWriter().write("{\"authenticated\":true}");
    }

    private void revokeBoundSession(HttpSession session) {
        if (session != null
                && session.getAttribute(ServletSessionDatabaseAdapter.SESSION_ID_ATTRIBUTE) instanceof UUID sessionId
                && session.getAttribute(ServletSessionDatabaseAdapter.USER_ID_ATTRIBUTE) instanceof UUID userId) {
            sessions.logout(userId, sessionId);
        }
    }

    public void logout(HttpServletRequest request, HttpServletResponse response, Authentication authentication) {
        try {
            revokeBoundSession(request.getSession(false));
        } catch (DataAccessException | TransactionException failure) {
            LOGGER.warn("Persistent session logout unavailable");
            // Local logout still runs; do not report successful persistent revocation on database failure.
            request.setAttribute(LOGOUT_UNAVAILABLE, Boolean.TRUE);
        }
    }

    public void logoutSuccess(HttpServletRequest request, HttpServletResponse response,
            Authentication authentication) throws IOException {
        if (Boolean.TRUE.equals(request.getAttribute(LOGOUT_UNAVAILABLE))) {
            unavailable(response);
        } else {
            response.setStatus(HttpServletResponse.SC_NO_CONTENT);
        }
    }

    private static void reject(HttpServletRequest request, HttpServletResponse response, boolean unavailable)
            throws IOException {
        SecurityContextHolder.clearContext();
        HttpSession session = request.getSession(false);
        if (session != null) {
            session.invalidate();
        }
        if (unavailable) {
            unavailable(response);
        } else {
            response.setStatus(HttpServletResponse.SC_UNAUTHORIZED);
            response.setContentType(MediaType.APPLICATION_PROBLEM_JSON_VALUE);
            response.getWriter().write("{\"title\":\"Authentication Failed\",\"status\":401,"
                    + "\"detail\":\"Invalid username or password.\"}");
        }
    }

    private static void unavailable(HttpServletResponse response) throws IOException {
        response.setStatus(HttpServletResponse.SC_SERVICE_UNAVAILABLE);
        response.setContentType(MediaType.APPLICATION_PROBLEM_JSON_VALUE);
        response.getWriter().write("{\"title\":\"Authentication Unavailable\",\"status\":503,"
                + "\"detail\":\"Authentication is temporarily unavailable.\"}");
    }
}
