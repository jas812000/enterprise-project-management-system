package com.jamesstevens.epms.security.web;

import com.jamesstevens.epms.security.service.AssistedRecoveryService;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import java.io.IOException;
import org.jspecify.annotations.NonNull;
import org.springframework.beans.factory.ObjectProvider;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.web.filter.OncePerRequestFilter;

/** Routes the single sign-in form using server-side credential state after CSRF and rate limiting. */
public class UnifiedRecoveryLoginFilter extends OncePerRequestFilter {
    private final ObjectProvider<AssistedRecoveryService> recovery;

    public UnifiedRecoveryLoginFilter(ObjectProvider<AssistedRecoveryService> recovery) {
        super();
        this.recovery = recovery;
    }

    @Override
    protected boolean shouldNotFilter(@NonNull HttpServletRequest request) {
        return !("POST".equals(request.getMethod()) && "/api/auth/login".equals(request.getServletPath()));
    }

    @Override
    protected void doFilterInternal(@NonNull HttpServletRequest request,
            @NonNull HttpServletResponse response, @NonNull FilterChain chain)
            throws ServletException, IOException {
        boolean handled = false;
        try {
            AssistedRecoveryService service = recovery.getIfAvailable();
            String email = request.getParameter("username");
            if (service != null && service.requiresTemporaryAuthentication(email)) {
                handleRecovery(request, response, service, email);
                handled = true;
            }
        } catch (RuntimeException unavailable) { // NOPMD - Fail closed if recovery state or audit cannot be read.
            logger.warn("Unified recovery authentication unavailable");
            respond(response, HttpServletResponse.SC_SERVICE_UNAVAILABLE,
                    "{\"title\":\"Authentication Unavailable\",\"status\":503}");
            handled = true;
        }
        if (!handled) {
            chain.doFilter(request, response);
        }
    }

    private static void handleRecovery(HttpServletRequest request, HttpServletResponse response,
            AssistedRecoveryService service, String email) throws IOException {
        if (AssistedRecoveryController.normalAuthentication(SecurityContextHolder.getContext().getAuthentication())) {
            respond(response, HttpServletResponse.SC_FORBIDDEN,
                    "{\"title\":\"Access Denied\",\"status\":403}");
        } else {
            AssistedRecoveryController.invalidate(request);
            AssistedRecoveryService.RestrictedSession restricted =
                    service.authenticateAfterRateLimit(email, request.getParameter("password"), request);
            if (restricted == null) {
                respond(response, HttpServletResponse.SC_UNAUTHORIZED,
                        "{\"type\":\"about:blank\",\"title\":\"Authentication Failed\",\"status\":401,"
                        + "\"detail\":\"Invalid username or password.\"}");
            } else {
                AssistedRecoveryController.Deadline deadline =
                        AssistedRecoveryController.openRestrictedSession(request, restricted);
                respond(response, HttpServletResponse.SC_OK,
                        "{\"authenticated\":false,\"recoveryRequired\":true,\"expiresAt\":\""
                        + deadline.expiresAt() + "\"}");
            }
        }
    }

    private static void respond(HttpServletResponse response, int status, String body) throws IOException {
        response.setHeader("Cache-Control", "no-store");
        response.setStatus(status);
        response.setContentType(status == HttpServletResponse.SC_OK ? "application/json" : "application/problem+json");
        response.getWriter().write(body);
    }
}
