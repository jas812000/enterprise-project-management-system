package com.jamesstevens.epms.security.web;

import jakarta.servlet.http.HttpSession;
import java.time.Instant;
import java.util.Objects;

/** Fail-closed server-side deadlines for authenticated sessions. */
final class SessionDeadlineEnforcement {
    private static final String START = "EPMS_SESSION_STARTED_AT";
    private static final String AUTH = "EPMS_AUTHENTICATED_AT";
    private static final String ACTIVITY = "EPMS_LAST_ACTIVITY_AT";

    private SessionDeadlineEnforcement() { }

    @SuppressWarnings("PMD.CommentDefaultAccessModifier")
    // Package-private helper for sessions requiring fresh authentication.
    static boolean isWithinDeadlines(HttpSession session, Instant now) {
        return isWithinDeadlines(session, now, false);
    }

    @SuppressWarnings({"PMD.CommentDefaultAccessModifier", "PMD.OnlyOneReturn"})
    static boolean isWithinDeadlines(HttpSession session, Instant now, boolean rolling) {
        Objects.requireNonNull(session);
        Objects.requireNonNull(now);
        Object started = session.getAttribute(START);
        Object authenticated = session.getAttribute(AUTH);
        Object activity = session.getAttribute(ACTIVITY);
        if (!(started instanceof Long start) || !(authenticated instanceof Long auth)
                || !(activity instanceof Long last)) {
            return false;
        }
        try {
            return SessionDeadlinePolicy.evaluate(now, Instant.ofEpochMilli(start),
                    Instant.ofEpochMilli(auth), Instant.ofEpochMilli(last), rolling)
                    == SessionDeadlinePolicy.Result.VALID;
        } catch (IllegalArgumentException | ArithmeticException exception) {
            return false;
        }
    }

    @SuppressWarnings("PMD.CommentDefaultAccessModifier") // Package-private session helper.
    static void recordActivity(HttpSession session, Instant now) {
        session.setAttribute(ACTIVITY, Objects.requireNonNull(now).toEpochMilli());
    }
}
