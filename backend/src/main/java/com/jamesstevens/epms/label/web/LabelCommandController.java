package com.jamesstevens.epms.label.web;

import com.jamesstevens.epms.label.dto.LabelCommands;
import com.jamesstevens.epms.label.service.LabelCommandService;
import jakarta.validation.Valid;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping(value = "/api/projects/{project}", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class LabelCommandController {
    private static final String PROJECT = "project";
    private static final String LABEL = "label";
    private static final String TASK = "task";
    private final LabelCommandService service;

    public LabelCommandController(LabelCommandService service) {
        this.service = service;
    }

    @GetMapping("/labels")
    public String list(@PathVariable(PROJECT) UUID project) {
        return service.list(project);
    }

    @PostMapping("/labels")
    @ResponseStatus(HttpStatus.CREATED)
    public String create(@PathVariable(PROJECT) UUID project, @Valid @RequestBody LabelCommands.Create request) {
        return service.create(project, request);
    }

    @PutMapping("/labels/{label}")
    public String update(@PathVariable(PROJECT) UUID project, @PathVariable(LABEL) UUID label,
                         @Valid @RequestBody LabelCommands.Update request) {
        return service.update(project, label, request);
    }

    @PostMapping("/labels/{label}/archive")
    public String archive(@PathVariable(PROJECT) UUID project, @PathVariable(LABEL) UUID label,
                          @Valid @RequestBody LabelCommands.Archive request) {
        return service.archive(project, label, request);
    }

    @GetMapping("/tasks/{task}/labels")
    public String taskLabels(@PathVariable(PROJECT) UUID project, @PathVariable(TASK) UUID task) {
        return service.taskLabels(project, task, "LIST", null, null);
    }

    @PostMapping("/tasks/{task}/labels/{label}")
    @ResponseStatus(HttpStatus.CREATED)
    public String assign(@PathVariable(PROJECT) UUID project, @PathVariable(TASK) UUID task,
                         @PathVariable(LABEL) UUID label, @Valid @RequestBody LabelCommands.Assignment request) {
        return service.taskLabels(project, task, "ASSIGN", label, request.version());
    }

    @PostMapping("/tasks/{task}/labels/{label}/remove")
    public String remove(@PathVariable(PROJECT) UUID project, @PathVariable(TASK) UUID task,
                         @PathVariable(LABEL) UUID label, @Valid @RequestBody LabelCommands.Assignment request) {
        return service.taskLabels(project, task, "REMOVE", label, request.version());
    }
}
