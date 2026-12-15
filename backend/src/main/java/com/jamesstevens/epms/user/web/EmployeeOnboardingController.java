package com.jamesstevens.epms.user.web;

import com.jamesstevens.epms.user.service.EmployeeOnboardingService;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.CacheControl;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.multipart.MultipartFile;

@RestController
@RequestMapping(value = "/api/employees", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class EmployeeOnboardingController {
    private final EmployeeOnboardingService service;

    public EmployeeOnboardingController(EmployeeOnboardingService service) {
        this.service = service;
    }

    @GetMapping("/onboarding-options")
    public ResponseEntity<String> options(Authentication authentication) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(service.options(authentication));
    }

    @PostMapping(value = "/onboard", consumes = MediaType.MULTIPART_FORM_DATA_VALUE)
    public ResponseEntity<EmployeeOnboardingService.Result> onboard(Authentication authentication,
            @RequestParam String details, @RequestParam String password,
            @RequestParam(required = false) MultipartFile photo) {
        EmployeeOnboardingService.Result result = service.onboard(authentication, details, password, photo);
        HttpStatus status = switch (result.code()) {
            case "CREATED" -> HttpStatus.CREATED;
            case "DENIED", "TEAM_DENIED" -> HttpStatus.FORBIDDEN;
            case "DUPLICATE_EMAIL", "DUPLICATE_EMPLOYEE_NUMBER", "DEPARTMENT_UNAVAILABLE",
                    "SUPERVISOR_UNAVAILABLE", "TEAM_UNAVAILABLE" -> HttpStatus.CONFLICT;
            case "SCREENING_UNAVAILABLE", "SCAN_UNAVAILABLE", "PROVISIONING_UNAVAILABLE" ->
                    HttpStatus.SERVICE_UNAVAILABLE;
            default -> HttpStatus.BAD_REQUEST;
        };
        return ResponseEntity.status(status).cacheControl(CacheControl.noStore()).body(result);
    }
}
