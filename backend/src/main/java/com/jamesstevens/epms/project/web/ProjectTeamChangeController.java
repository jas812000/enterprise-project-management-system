package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.dto.ProjectTeamChangeRequest;
import com.jamesstevens.epms.project.service.ProjectTeamChangeService;
import jakarta.validation.Valid;
import java.util.Map;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping("/api/projects/{id}/team-allocations")
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectTeamChangeController {
    private final ProjectTeamChangeService service;

    public ProjectTeamChangeController(ProjectTeamChangeService service) {
        this.service = service;
    }

    @PostMapping("/remove")
    public Map<String, Long> remove(@PathVariable("id") UUID project,
                                    @Valid @RequestBody ProjectTeamChangeRequest request) {
        return Map.of("version", service.change(project, "REMOVE_TEAM", request));
    }

    @PostMapping("/replace")
    public Map<String, Long> replace(@PathVariable("id") UUID project,
                                     @Valid @RequestBody ProjectTeamChangeRequest request) {
        return Map.of("version", service.change(project, "REPLACE_TEAM", request));
    }
}
