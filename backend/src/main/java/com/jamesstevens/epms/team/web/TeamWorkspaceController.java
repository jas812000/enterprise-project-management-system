package com.jamesstevens.epms.team.web;

import com.jamesstevens.epms.team.service.TeamWorkspaceService;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.CacheControl;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

/** Bounded, session-scoped Team workspace reads. */
@RestController
@RequestMapping(value = "/api/teams", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class TeamWorkspaceController {
    private final TeamWorkspaceService workspaceService;

    public TeamWorkspaceController(TeamWorkspaceService workspaceService) {
        this.workspaceService = workspaceService;
    }

    @GetMapping("/directory")
    public ResponseEntity<String> directory(@RequestParam(defaultValue = "") String search,
                                            @RequestParam(defaultValue = "") String status,
                                            @RequestParam(defaultValue = "50") int limit,
                                            @RequestParam(defaultValue = "0") int offset) {
        return response(workspaceService.directory(search, status, limit, offset));
    }

    @GetMapping("/{teamId}/workspace")
    public ResponseEntity<String> workspace(@PathVariable UUID teamId,
                                            @RequestParam(defaultValue = "50") int limit,
                                            @RequestParam(defaultValue = "0") int offset,
                                            @RequestParam(defaultValue = "LAST_NAME") String sort,
                                            @RequestParam(defaultValue = "false") boolean descending) {
        return response(workspaceService.workspace(teamId, limit, offset, sort, descending));
    }

    @GetMapping("/{teamId}/membership-candidates")
    public ResponseEntity<String> candidates(@PathVariable UUID teamId,
                                             @RequestParam(defaultValue = "") String search,
                                             @RequestParam(defaultValue = "50") int limit,
                                             @RequestParam(defaultValue = "0") int offset) {
        return response(workspaceService.candidates(teamId, search, limit, offset));
    }

    private static ResponseEntity<String> response(String body) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(body);
    }
}
