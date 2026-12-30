package com.jamesstevens.epms.user.service;

import com.jamesstevens.epms.security.service.EpmsAuthenticatedPrincipal;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.core.Authentication;
import org.springframework.stereotype.Service;

/** Uses the protected security departmental and restriction procedures. */
@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class EmployeeSecurityService {
    private final JdbcOperations jdbc;

    public EmployeeSecurityService(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public String appoint(Authentication authentication, UUID employeeId, Long version, String position,
            String reason) {
        return jdbc.queryForObject("SELECT public.epms_employee_security_position_change(?,?,?,?,?)", String.class,
                actor(authentication), employeeId, version, position, reason);
    }

    public String restrict(Authentication authentication, UUID employeeId, Long version, String operation,
            String reason) {
        return jdbc.queryForObject("SELECT public.epms_employee_security_restriction_change(?,?,?,?,?)", String.class,
                actor(authentication), employeeId, version, operation, reason);
    }

    public String clearance(Authentication authentication, UUID employeeId, Long version, Boolean enabled,
            String reason) {
        return jdbc.queryForObject("SELECT public.epms_employee_restriction_clearance_change(?,?,?,?,?)", String.class,
                actor(authentication), employeeId, version, enabled, reason);
    }

    public String directory(Authentication authentication, String search, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_employee_security_restriction_directory(?,?,?,?)", String.class,
                actor(authentication), search, limit, offset);
    }

    public String audit(Authentication authentication, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_employee_security_audit(?,?,?)", String.class,
                actor(authentication), limit, offset);
    }

    public String filteredAudit(Authentication authentication, int limit, int offset, String operation,
            String outcome, String from, String until, String sort) {
        return jdbc.queryForObject("SELECT public.epms_employee_security_audit_filtered(?,?,?,?,?,"
                + "?::timestamptz,?::timestamptz,?)", String.class,
                actor(authentication), limit, offset, operation, outcome, from, until, sort);
    }

    public String dashboard(Authentication authentication) {
        return jdbc.queryForObject("SELECT public.epms_employee_cybersecurity_dashboard(?)",
                String.class, actor(authentication));
    }

    private static UUID actor(Authentication authentication) {
        if (authentication == null || !authentication.isAuthenticated()
                || !(authentication.getPrincipal() instanceof EpmsAuthenticatedPrincipal principal)) {
            throw new AccessDeniedException("Authenticated EPMS principal required");
        }
        return principal.userId();
    }
}
