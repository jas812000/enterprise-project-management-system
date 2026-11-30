package com.jamesstevens.epms.security.rbac;

import com.fasterxml.jackson.annotation.JsonCreator;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

/** Administrative session metadata and revocation; SQL checks current authority. */
@RestController
@RequestMapping("/api/security/users/{userId}/sessions")
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class AdministrativeSessionController {

    private static final String USER_ID_PATH_VARIABLE = "userId";
    private final AdministrativeSessionService service;

    public AdministrativeSessionController(AdministrativeSessionService service) {
        this.service = service;
    }

    public record RevocationRequest(String reason) {
        @JsonCreator(mode = JsonCreator.Mode.DELEGATING)
        public static RevocationRequest fromJson(Map<String, Object> fields) {
            if (fields == null || fields.size() != 1 || !(fields.get("reason") instanceof String text)) {
                throw new IllegalArgumentException("Invalid session administration request");
            }
            return new RevocationRequest(text);
        }
    }

    public record RevocationResponse(int revokedCount) { }

    @GetMapping
    public List<AdministrativeSessionService.SessionView> sessions(Authentication authentication,
            @PathVariable(USER_ID_PATH_VARIABLE) UUID userId, @RequestParam(defaultValue = "50") int limit,
            @RequestParam(defaultValue = "0") int offset) {
        return service.sessions(authentication, userId, limit, offset);
    }

    @GetMapping("/history")
    public List<AdministrativeSessionService.HistoryView> history(Authentication authentication,
            @PathVariable(USER_ID_PATH_VARIABLE) UUID userId, @RequestParam(defaultValue = "50") int limit,
            @RequestParam(defaultValue = "0") int offset) {
        return service.history(authentication, userId, limit, offset);
    }

    @GetMapping("/denials")
    public List<AdministrativeSessionService.DenialView> denials(Authentication authentication,
            @PathVariable(USER_ID_PATH_VARIABLE) UUID userId, @RequestParam(defaultValue = "50") int limit,
            @RequestParam(defaultValue = "0") int offset) {
        return service.denials(authentication, userId, limit, offset);
    }

    @PostMapping("/{sessionId}/revoke")
    public RevocationResponse revoke(Authentication authentication, @PathVariable(USER_ID_PATH_VARIABLE) UUID userId,
            @PathVariable("sessionId") UUID sessionId, @RequestBody RevocationRequest request) {
        return new RevocationResponse(service.revoke(authentication, userId, sessionId, request.reason()));
    }

    @PostMapping("/revoke-all")
    public RevocationResponse revokeAll(Authentication authentication, @PathVariable(USER_ID_PATH_VARIABLE) UUID userId,
            @RequestBody RevocationRequest request) {
        return new RevocationResponse(service.revoke(authentication, userId, null, request.reason()));
    }
}
