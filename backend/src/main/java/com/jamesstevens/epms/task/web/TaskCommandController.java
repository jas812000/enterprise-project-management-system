package com.jamesstevens.epms.task.web;

import com.jamesstevens.epms.task.dto.TaskCommands;
import com.jamesstevens.epms.task.service.TaskCommandService;
import edu.umd.cs.findbugs.annotations.SuppressFBWarnings;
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
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping(value = "/api/projects/{project}/tasks", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class TaskCommandController {
    private static final String PROJECT = "project";
    private static final String TASK = "task";
    private final TaskCommandService service;

    @SuppressFBWarnings(value = "EI_EXPOSE_REP2",
            justification = "Spring injects a managed service; copying it would break dependency injection.")
    public TaskCommandController(TaskCommandService service) {
        this.service = service;
    }

    @PostMapping
    @ResponseStatus(HttpStatus.CREATED)
    public String create(@PathVariable(PROJECT) UUID project, @Valid @RequestBody TaskCommands.Create request) {
        return service.create(project, request);
    }

    @GetMapping("/{task}")
    public String read(@PathVariable(PROJECT) UUID project, @PathVariable(TASK) UUID task) {
        return service.read(project, task);
    }

    @PutMapping("/{task}")
    public String update(@PathVariable(PROJECT) UUID project, @PathVariable(TASK) UUID task,
                         @Valid @RequestBody TaskCommands.Update request) {
        return service.update(project, task, request);
    }

    @PostMapping("/{task}/assign")
    public String assign(@PathVariable(PROJECT) UUID project, @PathVariable(TASK) UUID task,
                         @Valid @RequestBody TaskCommands.Assign request) {
        return service.assign(project, task, request);
    }

    @PostMapping("/{task}/select")
    public String select(@PathVariable(PROJECT) UUID project, @PathVariable(TASK) UUID task,
                         @Valid @RequestBody TaskCommands.Select request) {
        return service.select(project, task, request);
    }

    @PostMapping("/{task}/reassign")
    public String reassign(@PathVariable(PROJECT) UUID project, @PathVariable(TASK) UUID task,
                           @Valid @RequestBody TaskCommands.Reassign request) {
        return service.reassign(project, task, request);
    }

    @PostMapping("/{task}/lifecycle")
    public String transition(@PathVariable(PROJECT) UUID project, @PathVariable(TASK) UUID task,
                             @Valid @RequestBody TaskCommands.Lifecycle request) {
        return service.transition(project, task, request);
    }

    @PostMapping("/reviewers")
    public String reviewer(@PathVariable(PROJECT) UUID project, @Valid @RequestBody TaskCommands.Reviewer request) {
        return service.reviewer(project, request);
    }

    @GetMapping("/reviewers/history")
    public String reviewerHistory(@PathVariable(PROJECT) UUID project, @RequestParam UUID participationId,
                                  @RequestParam(defaultValue = "20") int limit,
                                  @RequestParam(defaultValue = "0") int offset) {
        return service.reviewerHistory(project, participationId, limit, offset);
    }

    @PostMapping("/{task}/time-entries")
    @ResponseStatus(HttpStatus.CREATED)
    public String createTime(@PathVariable(PROJECT) UUID project, @PathVariable(TASK) UUID task,
                             @Valid @RequestBody TaskCommands.TimeCreate request) {
        return service.createTime(project, task, request);
    }

    @PutMapping("/{task}/time-entries/{entry}")
    public String updateTime(@PathVariable(PROJECT) UUID project, @PathVariable(TASK) UUID task,
                             @PathVariable("entry") UUID entry, @Valid @RequestBody TaskCommands.TimeUpdate request) {
        return service.updateTime(project, task, entry, request);
    }

    @GetMapping("/{task}/time-entries")
    public String timeEntries(@PathVariable(PROJECT) UUID project, @PathVariable(TASK) UUID task,
                              @RequestParam(defaultValue = "50") int limit,
                              @RequestParam(defaultValue = "0") int offset) {
        return service.timeEntries(project, task, limit, offset);
    }

    @GetMapping("/{task}/history")
    public String history(@PathVariable(PROJECT) UUID project, @PathVariable(TASK) UUID task) {
        return service.history(project, task);
    }

    @GetMapping("/board")
    public String board(@PathVariable(PROJECT) UUID project, @RequestParam(required = false) UUID team,
                        @RequestParam(required = false) String column, @RequestParam(required = false) String search,
                        @RequestParam(defaultValue = "false") boolean includeCancelled,
                        @RequestParam(defaultValue = "100") int limit, @RequestParam(defaultValue = "0") int offset,
                        @RequestParam(defaultValue = "DUE") String sort,
                        @RequestParam(required = false) UUID label) {
        return service.board(project, team, column, search, includeCancelled, limit, offset, sort, label);
    }

    @PostMapping("/{task}/dependencies/remove")
    public TaskCommands.DependencyResult removeDependency(@PathVariable(PROJECT) UUID project,
            @PathVariable(TASK) UUID task, @Valid @RequestBody TaskCommands.RemoveDependency request) {
        return service.removeDependency(project, task, request);
    }

    @PostMapping("/{task}/dependencies")
    @ResponseStatus(HttpStatus.CREATED)
    public TaskCommands.DependencyResult addDependency(@PathVariable(PROJECT) UUID project,
            @PathVariable(TASK) UUID task, @Valid @RequestBody TaskCommands.Dependency request) {
        return service.addDependency(project, task, request);
    }
}
