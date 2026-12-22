package com.jamesstevens.epms.security.web;

import com.jamesstevens.epms.project.service.ProjectServiceSupport;
import com.jamesstevens.epms.security.service.ServletSessionDatabaseAdapter;
import com.jamesstevens.epms.user.repository.UserRepository;
import jakarta.servlet.http.HttpSession;
import java.time.Instant;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.server.ResponseStatusException;

@RestController
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
@RequestMapping(value = "/api/settings/session", produces = MediaType.APPLICATION_JSON_VALUE)
public class BrowserSessionController {
    private final UserRepository users;
    private final JdbcOperations policy;
    private final ServletSessionDatabaseAdapter sessions;

    public BrowserSessionController(UserRepository users, @Qualifier("rbacJdbcTemplate") JdbcOperations policy,
            ServletSessionDatabaseAdapter sessions) {
        this.users = users;
        this.policy = policy;
        this.sessions = sessions;
    }

    @GetMapping
    public String read(HttpSession session) {
        return settings(session, null);
    }

    @PutMapping
    public String update(HttpSession session, @RequestBody int minutes) {
        if (minutes < 2 || minutes > SessionDeadlinePolicy.IDLE_LIMIT.toMinutes()) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST);
        }
        return settings(session, minutes);
    }

    @PostMapping("/activity")
    public String activity(HttpSession session) {
        UUID actor = ProjectServiceSupport.actorId(users);
        Object bound = session.getAttribute(ServletSessionDatabaseAdapter.SESSION_ID_ATTRIBUTE);
        Instant now = Instant.now();
        if (!(bound instanceof UUID identifier) || !sessions.touch(actor, identifier)) {
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED);
        }
        SessionDeadlineEnforcement.recordActivity(session, now);
        return settings(session, null);
    }

    private String settings(HttpSession session, Integer minutes) {
        String result = policy.queryForObject("""
                SELECT (public.epms_browser_policy(?,?)::jsonb ||
                    jsonb_build_object('last',?::bigint,'started',?::bigint,'now',?::bigint))::text
                """, String.class, ProjectServiceSupport.actorId(users), minutes,
                session.getAttribute("EPMS_LAST_ACTIVITY_AT"), session.getAttribute("EPMS_SESSION_STARTED_AT"),
                System.currentTimeMillis());
        if (result == null) {
            throw new ResponseStatusException(HttpStatus.FORBIDDEN);
        }
        return result;
    }
}
