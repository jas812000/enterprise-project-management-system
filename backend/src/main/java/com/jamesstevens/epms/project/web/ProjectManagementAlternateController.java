package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.dto.ManagementAlternateRequest;
import com.jamesstevens.epms.project.dto.ManagementSuccessionRequest;
import com.jamesstevens.epms.project.service.ProjectManagementAlternateService;
import jakarta.validation.Valid;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.MediaType;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping("/api/projects/{id}/management-alternates/{scope}")
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectManagementAlternateController {
    private static final String SCOPE = "scope";
    private final ProjectManagementAlternateService service;

    public ProjectManagementAlternateController(ProjectManagementAlternateService service) {
        this.service = service;
    }

    @GetMapping(produces = MediaType.APPLICATION_JSON_VALUE)
    public String read(@PathVariable("id") UUID project, @PathVariable(SCOPE) String scope) {
        return service.read(project, scope);
    }

    @PostMapping(value = "/designate", produces = MediaType.APPLICATION_JSON_VALUE)
    public String designate(@PathVariable("id") UUID project, @PathVariable(SCOPE) String scope,
                            @Valid @RequestBody ManagementAlternateRequest request) {
        return service.change(project, scope, "DESIGNATE", request);
    }

    @PostMapping(value = "/remove", produces = MediaType.APPLICATION_JSON_VALUE)
    public String remove(@PathVariable("id") UUID project, @PathVariable(SCOPE) String scope,
                         @Valid @RequestBody ManagementAlternateRequest request) {
        return service.change(project, scope, "REMOVE", request);
    }

    @PostMapping(value = "/activate", produces = MediaType.APPLICATION_JSON_VALUE)
    public String activate(@PathVariable("id") UUID project, @PathVariable(SCOPE) String scope,
                           @Valid @RequestBody ManagementSuccessionRequest request) {
        return service.activate(project, scope, request);
    }
}
