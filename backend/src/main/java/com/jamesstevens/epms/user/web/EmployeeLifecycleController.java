package com.jamesstevens.epms.user.web;

import com.jamesstevens.epms.user.service.EmployeeLifecycleService;
import com.jamesstevens.epms.project.web.ProjectStrictRequest;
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
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping(value = "/api/employees", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class EmployeeLifecycleController {
    private final EmployeeLifecycleService lifecycle;

    public EmployeeLifecycleController(EmployeeLifecycleService lifecycle) {
        this.lifecycle = lifecycle;
    }

    public record Transition(Long version, String operation, Boolean emergency, String reason)
            implements ProjectStrictRequest { }
    public record DepartmentalAppointment(Long version, String position, String reason)
            implements ProjectStrictRequest { }
    public record EmailRequest(Long version, String email, String reason) implements ProjectStrictRequest { }
    public record EmailConfirmation(UUID requestId, String code) implements ProjectStrictRequest {
        @Override
        public String toString() {
            return "EmailConfirmation[REDACTED]";
        }
    }
    public record EmploymentDecision(String decision, String reason) implements ProjectStrictRequest { }
    public record Result(String code) { }

    @PostMapping("/{employeeId}/employment-requests")
    public ResponseEntity<Result> submitEmploymentRequest(Authentication authentication, @PathVariable UUID employeeId,
            @RequestBody Transition request) {
        return response(lifecycle.submitEmploymentRequest(authentication, employeeId, request.version(),
                request.operation(), request.emergency(), request.reason()));
    }

    @GetMapping("/employment-requests")
    public ResponseEntity<String> employmentRequests(Authentication authentication) {
        String result = lifecycle.employmentRequests(authentication);
        return result == null
                ? ResponseEntity.status(HttpStatus.FORBIDDEN).cacheControl(CacheControl.noStore()).build()
                : ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(result);
    }

    @PostMapping("/employment-requests/{requestId}/decision")
    public ResponseEntity<Result> decideEmploymentRequest(Authentication authentication, @PathVariable UUID requestId,
            @RequestBody EmploymentDecision request) {
        return response(lifecycle.decideEmploymentRequest(authentication, requestId, request.decision(),
                request.reason()));
    }

    @PostMapping("/{employeeId}/employment")
    public ResponseEntity<Result> transition(Authentication authentication, @PathVariable UUID employeeId,
            @RequestBody Transition request) {
        return response(lifecycle.change(authentication, employeeId, request.version(), request.operation(),
                request.emergency(), request.reason()));
    }

    @PostMapping("/{employeeId}/account")
    public ResponseEntity<Result> restoreAccount(Authentication authentication, @PathVariable UUID employeeId,
            @RequestBody Transition request) {
        return response(lifecycle.restoreAccount(authentication, employeeId, request.version(), request.operation(),
                request.emergency(), request.reason()));
    }

    @PostMapping("/{employeeId}/departmental-position")
    public ResponseEntity<Result> changeHrPosition(Authentication authentication, @PathVariable UUID employeeId,
            @RequestBody DepartmentalAppointment request) {
        return response(lifecycle.changeHrPosition(authentication, employeeId, request.version(), request.position(),
                request.reason()));
    }

    @PostMapping("/{employeeId}/work-email")
    public ResponseEntity<Result> requestEmail(Authentication authentication, @PathVariable UUID employeeId,
            @RequestBody EmailRequest request) {
        return response(lifecycle.requestEmail(authentication, employeeId, request.version(), request.email(),
                request.reason()));
    }

    @GetMapping("/me/work-email")
    public ResponseEntity<String> pendingEmail(Authentication authentication) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(lifecycle.pendingEmail(authentication));
    }

    @PostMapping("/me/work-email/confirm")
    public ResponseEntity<Result> confirmEmail(Authentication authentication, @RequestBody EmailConfirmation request) {
        return response(lifecycle.confirmEmail(authentication, request.requestId(), request.code()));
    }

    private static ResponseEntity<Result> response(String code) {
        HttpStatus status = switch (code) {
            case "APPLIED", "ISSUED", "GRANTED", "REQUESTED", "APPROVED", "REJECTED" -> HttpStatus.OK;
            case "DENIED" -> HttpStatus.FORBIDDEN;
            case "STALE", "CONFLICT", "BLOCKED", "DIRECT_REPORTS", "SEPARATED", "DUPLICATE_EMAIL" ->
                    HttpStatus.CONFLICT;
            case "MAIL_UNAVAILABLE" -> HttpStatus.SERVICE_UNAVAILABLE;
            case "RATE_LIMITED", "LOCKED" -> HttpStatus.TOO_MANY_REQUESTS;
            default -> HttpStatus.BAD_REQUEST;
        };
        return ResponseEntity.status(status).cacheControl(CacheControl.noStore()).body(new Result(code));
    }
}
