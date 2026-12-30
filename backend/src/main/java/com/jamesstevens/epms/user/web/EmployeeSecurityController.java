package com.jamesstevens.epms.user.web;

import com.jamesstevens.epms.project.web.ProjectStrictRequest;
import com.jamesstevens.epms.user.service.EmployeeSecurityService;
import edu.umd.cs.findbugs.annotations.SuppressFBWarnings;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.CacheControl;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping(value = "/api/employees", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class EmployeeSecurityController {
    private final EmployeeSecurityService security;

    @SuppressFBWarnings(value = "EI_EXPOSE_REP2",
            justification = "Spring injects a managed service; copying it would break dependency injection.")
    public EmployeeSecurityController(EmployeeSecurityService security) {
        this.security = security;
    }

    public record Appointment(Long version, String position, String reason) implements ProjectStrictRequest { }
    public record Restriction(Long version, String operation, String reason) implements ProjectStrictRequest { }
    public record Clearance(Long version, Boolean enabled, String reason) implements ProjectStrictRequest { }
    public record Result(String code) { }

    @PostMapping("/{employeeId}/security-departmental-position")
    public ResponseEntity<Result> appoint(Authentication authentication, @PathVariable UUID employeeId,
            @RequestBody Appointment request) {
        return response(security.appoint(authentication, employeeId, request.version(), request.position(),
                request.reason()));
    }

    @PostMapping("/{employeeId}/security-restriction")
    public ResponseEntity<Result> restrict(Authentication authentication, @PathVariable UUID employeeId,
            @RequestBody Restriction request) {
        return response(security.restrict(authentication, employeeId, request.version(), request.operation(),
                request.reason()));
    }

    @PostMapping("/{employeeId}/restriction-clearance")
    public ResponseEntity<Result> clearance(Authentication authentication, @PathVariable UUID employeeId,
            @RequestBody Clearance request) {
        return response(security.clearance(authentication, employeeId, request.version(), request.enabled(),
                request.reason()));
    }

    @GetMapping("/security-restrictions")
    public ResponseEntity<String> directory(Authentication authentication,
            @RequestParam(defaultValue = "") String search, @RequestParam(defaultValue = "20") int limit,
            @RequestParam(defaultValue = "0") int offset) {
        return protectedRead(security.directory(authentication, search, limit, offset));
    }

    @GetMapping("/security-audit")
    public ResponseEntity<String> audit(Authentication authentication, @RequestParam(defaultValue = "20") int limit,
            @RequestParam(defaultValue = "0") int offset) {
        return protectedRead(security.audit(authentication, limit, offset));
    }

    @GetMapping("/security-audit/filtered")
    public ResponseEntity<String> filteredAudit(Authentication authentication,
            @RequestParam(defaultValue = "20") int limit, @RequestParam(defaultValue = "0") int offset,
            @RequestParam(defaultValue = "") String operation, @RequestParam(defaultValue = "") String outcome,
            @RequestParam(required = false) java.time.Instant from,
            @RequestParam(required = false) java.time.Instant until,
            @RequestParam(defaultValue = "NEWEST") String sort) {
        ResponseEntity<String> result;
        if (from != null && until != null && !from.isBefore(until)) {
            result = ResponseEntity.badRequest().cacheControl(CacheControl.noStore()).build();
        } else {
            result = protectedRead(security.filteredAudit(authentication, limit, offset, operation, outcome,
                    from == null ? null : from.toString(), until == null ? null : until.toString(), sort));
        }
        return result;
    }

    @GetMapping("/cybersecurity-dashboard")
    public ResponseEntity<String> dashboard(Authentication authentication) {
        return protectedRead(security.dashboard(authentication));
    }

    private static ResponseEntity<String> protectedRead(String result) {
        return result == null
                ? ResponseEntity.status(HttpStatus.FORBIDDEN).cacheControl(CacheControl.noStore()).build()
                : ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(result);
    }

    private static ResponseEntity<Result> response(String code) {
        HttpStatus status = switch (code) {
            case "APPLIED", "GRANTED" -> HttpStatus.OK;
            case "DENIED" -> HttpStatus.FORBIDDEN;
            case "STALE", "CONFLICT", "BLOCKED" -> HttpStatus.CONFLICT;
            default -> HttpStatus.BAD_REQUEST;
        };
        return ResponseEntity.status(status).cacheControl(CacheControl.noStore()).body(new Result(code));
    }
}
