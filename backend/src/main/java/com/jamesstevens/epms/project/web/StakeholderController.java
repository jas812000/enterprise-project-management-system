package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.service.ProjectServiceSupport;
import com.jamesstevens.epms.security.service.PasswordPolicy;
import com.jamesstevens.epms.security.service.PasswordScreeningDecisionService;
import com.jamesstevens.epms.user.repository.UserRepository;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Email;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.CacheControl;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

/** Separate external identity and aggregate progress; all business scope is resolved by protected SQL. */
@RestController
@RequestMapping(value = "/api/stakeholders", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class StakeholderController {
    private static final String DIRECTORY_SQL = "SELECT public.epms_stakeholder_directory(?,?,?,?,?)";

    private final JdbcOperations jdbc;
    private final UserRepository users;
    private final PasswordEncoder encoder;
    private final PasswordScreeningDecisionService screening;

    public StakeholderController(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc, UserRepository users,
            PasswordEncoder encoder, PasswordScreeningDecisionService screening) {
        this.jdbc = jdbc;
        this.users = users;
        this.encoder = encoder;
        this.screening = screening;
    }

    public record Enrollment(@NotBlank @Size(max = 100) String firstName,
            @NotBlank @Size(max = 100) String lastName, @NotBlank @Email @Size(max = 320) String email,
            @NotBlank @Size(max = 200) String agency, @NotBlank @Size(max = 500) String reason,
            @NotBlank String password) implements ProjectStrictRequest { }

    public record Assignment(@NotNull Boolean enabled, @NotBlank @Size(max = 500) String reason)
            implements ProjectStrictRequest { }

    public record Deactivation(@NotNull Long version, @NotBlank @Size(max = 500) String reason)
            implements ProjectStrictRequest { }

    @GetMapping
    public ResponseEntity<String> directory(@RequestParam(defaultValue = "") String query,
            @RequestParam(defaultValue = "20") int limit, @RequestParam(defaultValue = "0") int offset,
            @RequestParam(defaultValue = "") String organization) {
        return json(DIRECTORY_SQL, actor(), query, limit, offset, organization);
    }

    @PostMapping
    public ResponseEntity<String> enroll(@Valid @RequestBody Enrollment body) {
        UUID actorId = actor();
        // Protected authority preflight before performing external screening or hashing.
        ProjectServiceSupport.execute(() -> jdbc.queryForObject(
                DIRECTORY_SQL, String.class, actorId, "", 1, 0, ""));
        String password = PasswordPolicy.normalizeAndValidate(body.password());
        if (screening.decide(password) != PasswordScreeningDecisionService.Decision.VERIFIED) {
            throw new IllegalArgumentException("Password screening did not approve the credential");
        }
        UUID stakeholderId = ProjectServiceSupport.execute(() -> jdbc.queryForObject(
                "SELECT public.epms_stakeholder_enroll(?,?,?,?,?,?,?)", UUID.class,
                actorId, body.firstName(), body.lastName(), body.email(), body.agency(), body.reason(),
                encoder.encode(password)));
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body("{\"userId\":\"" + stakeholderId + "\"}");
    }

    @PostMapping("/{target}/deactivate")
    public ResponseEntity<String> deactivate(@PathVariable UUID target, @Valid @RequestBody Deactivation body) {
        return json("SELECT public.epms_stakeholder_deactivate(?,?,?,?)",
                actor(), target, body.version(), body.reason());
    }

    @GetMapping("/projects")
    public ResponseEntity<String> projects(@RequestParam(defaultValue = "20") int limit,
            @RequestParam(defaultValue = "0") int offset) {
        return json("SELECT public.epms_stakeholder_projects(?,?,?)", actor(), limit, offset);
    }

    @GetMapping("/project/{project}/assignments")
    public ResponseEntity<String> candidates(@PathVariable UUID project, @RequestParam(defaultValue = "") String query,
            @RequestParam(defaultValue = "20") int limit, @RequestParam(defaultValue = "0") int offset) {
        return json("SELECT public.epms_project_stakeholder_candidates(?,?,?,?,?)", actor(), project, query,
                limit, offset);
    }

    @PutMapping("/project/{project}/assignments/{target}")
    public ResponseEntity<String> assign(@PathVariable UUID project, @PathVariable UUID target,
            @Valid @RequestBody Assignment body) {
        return json("SELECT public.epms_project_stakeholder_assign(?,?,?,?,?)", actor(), project, target,
                body.enabled(), body.reason());
    }

    private UUID actor() {
        return ProjectServiceSupport.actorId(users);
    }

    private ResponseEntity<String> json(String sql, Object... args) {
        String value = ProjectServiceSupport.execute(() -> jdbc.queryForObject(sql, String.class, args));
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(value);
    }
}
