package com.jamesstevens.epms.user.web;

import com.jamesstevens.epms.user.service.EmployeeDirectoryService;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.CacheControl;
import org.springframework.http.MediaType;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.multipart.MultipartFile;

/** Protected employee reads and official personnel updates. */
@RestController
@RequestMapping(value = "/api/employees", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class EmployeeDirectoryController {
    private final EmployeeDirectoryService service;

    public EmployeeDirectoryController(EmployeeDirectoryService service) {
        this.service = service;
    }

    @GetMapping
    public ResponseEntity<String> directory(Authentication authentication,
            @RequestParam(defaultValue = "") String search,
            @RequestParam(defaultValue = "50") int limit,
            @RequestParam(defaultValue = "0") int offset) {
        return response(service.directory(authentication, search, limit, offset));
    }

    @GetMapping("/filtered")
    public ResponseEntity<String> filtered(Authentication authentication,
            @RequestParam(defaultValue = "") String search,
            @RequestParam(defaultValue = "50") int limit,
            @RequestParam(defaultValue = "0") int offset,
            @RequestParam(required = false) UUID department,
            @RequestParam(defaultValue = "ALL") String account) {
        return response(service.filtered(authentication, search, limit, offset, department, account));
    }

    @GetMapping("/archive")
    public ResponseEntity<String> archive(Authentication authentication,
            @RequestParam(defaultValue = "") String search,
            @RequestParam(defaultValue = "50") int limit,
            @RequestParam(defaultValue = "0") int offset) {
        return response(service.archive(authentication, search, limit, offset));
    }

    @GetMapping("/action-inbox")
    public ResponseEntity<String> actionInbox(Authentication authentication,
            @RequestParam(defaultValue = "0") int offset) {
        return response(service.actionInbox(authentication, offset));
    }

    @PostMapping("/action-inbox/{eventId}/acknowledge")
    public ResponseEntity<Void> acknowledgeAction(Authentication authentication, @PathVariable UUID eventId) {
        return commandResponse(service.acknowledgeAction(authentication, eventId));
    }

    @GetMapping("/me")
    public ResponseEntity<String> self(Authentication authentication) {
        return response(service.self(authentication));
    }

    @GetMapping("/official-options")
    public ResponseEntity<String> officialOptions(Authentication authentication) {
        return response(service.officialOptions(authentication));
    }

    @PostMapping(value = "/{employeeId}/official", consumes = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<Void> editOfficial(Authentication authentication, @PathVariable UUID employeeId,
            @RequestBody String body) {
        String result = service.editOfficial(authentication, employeeId, body);
        return commandResponse(result);
    }

    public record DepartmentChange(long version, UUID departmentId, String reason) { }

    @PostMapping(value = "/{employeeId}/department", consumes = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<Void> changeDepartment(Authentication authentication, @PathVariable UUID employeeId,
            @RequestBody DepartmentChange change) {
        return commandResponse(service.changeDepartment(authentication, employeeId, change.version(),
                change.departmentId(), change.reason()));
    }

    public record JobChange(Long version, String jobCode, String reason) { }

    @PostMapping(value = "/{employeeId}/job", consumes = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<Void> changeJob(Authentication authentication, @PathVariable UUID employeeId,
            @RequestBody JobChange change) {
        String result = change.version() == null ? "INVALID"
                : service.changeJob(authentication, employeeId, change.version(), change.jobCode(), change.reason());
        return commandResponse(result);
    }

    @GetMapping("/departments")
    public ResponseEntity<String> departments(Authentication authentication) {
        return response(service.departments(authentication));
    }

    @PostMapping(value = "/departments", consumes = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<String> createDepartment(Authentication authentication, @RequestBody String body) {
        return departmentResponse(service.saveDepartment(authentication, null, body));
    }

    @PostMapping(value = "/departments/{id}", consumes = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<String> updateDepartment(Authentication authentication,
            @PathVariable("id") UUID departmentId,
            @RequestBody String body) {
        return departmentResponse(service.saveDepartment(authentication, departmentId, body));
    }

    @GetMapping("/{id}/personal")
    public ResponseEntity<String> personal(Authentication authentication,
            @PathVariable("id") UUID employeeId) {
        return response(service.personal(authentication, employeeId));
    }

    @PostMapping(value = "/{id}/personal", consumes = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<Void> editPersonal(Authentication authentication,
            @PathVariable("id") UUID employeeId,
            @RequestBody String body) {
        return commandResponse(service.editPersonal(authentication, employeeId, body));
    }

    @PostMapping(value = "/{id}/hr", consumes = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<Void> changeHr(Authentication authentication,
            @PathVariable("id") UUID employeeId,
            @RequestBody HrChange body) {
        return commandResponse(service.changeHr(authentication, employeeId, body.enabled(), body.reason()));
    }

    @GetMapping("/can-provision")
    public ResponseEntity<String> provisioningAuthority(Authentication authentication) {
        return response(service.provisioningAuthority(authentication));
    }

    @GetMapping("/{employeeId}/identity")
    public ResponseEntity<String> identity(Authentication authentication, @PathVariable UUID employeeId) {
        return response(service.identity(authentication, employeeId));
    }

    @PostMapping(value = "/{employeeId}/identity", consumes = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<Void> editIdentity(Authentication authentication, @PathVariable UUID employeeId,
            @RequestBody String body) {
        return commandResponse(service.editIdentity(authentication, employeeId, body));
    }

    @PostMapping(value = "/{employeeId}/photo", consumes = MediaType.MULTIPART_FORM_DATA_VALUE)
    public ResponseEntity<String> savePhoto(Authentication authentication, @PathVariable UUID employeeId,
            @RequestParam long version, @RequestParam(defaultValue = "false") boolean remove,
            @RequestParam(required = false) MultipartFile photo) {
        String result = service.savePhoto(authentication, employeeId, version, remove, photo);
        return switch (result) {
            case "PHOTO_REJECTED" -> ResponseEntity.badRequest().cacheControl(CacheControl.noStore())
                    .body("{\"code\":\"PHOTO_REJECTED\"}");
            case "SCAN_UNAVAILABLE" -> ResponseEntity.status(HttpStatus.SERVICE_UNAVAILABLE)
                    .cacheControl(CacheControl.noStore()).body("{\"code\":\"SCAN_UNAVAILABLE\"}");
            default -> ResponseEntity.status(commandResponse(result).getStatusCode())
                    .cacheControl(CacheControl.noStore()).build();
        };
    }

    @GetMapping("/{employeeId}/corrections")
    public ResponseEntity<String> corrections(Authentication authentication, @PathVariable UUID employeeId,
            @RequestParam(defaultValue = "0") int offset) {
        return response(service.corrections(authentication, employeeId, offset));
    }

    @PostMapping(value = "/{employeeId}/corrections", consumes = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<Void> submitCorrection(Authentication authentication, @PathVariable UUID employeeId,
            @RequestBody String body) {
        return commandResponse(service.submitCorrection(authentication, employeeId, body));
    }

    @PostMapping(value = "/{employeeId}/corrections/{requestId}", consumes = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<String> reviewCorrection(Authentication authentication, @PathVariable UUID employeeId,
            @PathVariable UUID requestId, @RequestBody String body) {
        String result = service.reviewCorrection(authentication, employeeId, requestId, body);
        return switch (result) {
            case "VERIFICATION_REQUIRED" -> ResponseEntity.status(HttpStatus.CONFLICT)
                    .cacheControl(CacheControl.noStore()).body("{\"code\":\"VERIFICATION_REQUIRED\"}");
            default -> ResponseEntity.status(commandResponse(result).getStatusCode())
                    .cacheControl(CacheControl.noStore()).build();
        };
    }

    @GetMapping("/{employeeId}/corrections/{requestId}")
    public ResponseEntity<String> correctionDetail(Authentication authentication, @PathVariable UUID employeeId,
            @PathVariable UUID requestId) {
        return response(service.correctionDetail(authentication, employeeId, requestId));
    }

    @GetMapping("/correction-inbox")
    public ResponseEntity<String> correctionInbox(Authentication authentication,
            @RequestParam(defaultValue = "0") int offset) {
        return response(service.correctionInbox(authentication, offset));
    }

    @PostMapping("/correction-inbox/{requestId}/acknowledge")
    public ResponseEntity<Void> acknowledgeCorrection(Authentication authentication, @PathVariable UUID requestId) {
        return commandResponse(service.acknowledgeCorrection(authentication, requestId));
    }

    public record HrChange(Boolean enabled, String reason) { }

    private static ResponseEntity<String> departmentResponse(String result) {
        return switch (result) {
            case "DEPARTMENT_STALE", "DEPARTMENT_ASSIGNED", "DEPARTMENT_DUPLICATE" ->
                    ResponseEntity.status(HttpStatus.CONFLICT).cacheControl(CacheControl.noStore())
                            .body("{\"code\":\"" + result + "\"}");
            default -> ResponseEntity.status(commandResponse(result).getStatusCode())
                    .cacheControl(CacheControl.noStore()).build();
        };
    }

    private static ResponseEntity<Void> commandResponse(String result) {
        HttpStatus status = switch (result) {
            case "GRANTED" -> HttpStatus.NO_CONTENT;
            case "DENIED" -> HttpStatus.FORBIDDEN;
            case "INVALID" -> HttpStatus.BAD_REQUEST;
            case "CONFLICT", "VERIFICATION_REQUIRED" -> HttpStatus.CONFLICT;
            default -> HttpStatus.SERVICE_UNAVAILABLE;
        };
        return ResponseEntity.status(status).cacheControl(CacheControl.noStore()).build();
    }

    private static ResponseEntity<String> response(String body) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(body);
    }
}
