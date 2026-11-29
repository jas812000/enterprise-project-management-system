package com.jamesstevens.epms.project.service;

import com.jamesstevens.epms.project.dto.SectionTerminologyChange;
import com.jamesstevens.epms.project.dto.TeamClassificationChange;
import com.jamesstevens.epms.project.repository.ProjectCommandRepository;
import com.jamesstevens.epms.user.repository.UserRepository;
import java.util.Objects;
import java.util.Set;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.stereotype.Service;

/** Trusted application entry point; protected SQL commands recheck current authority. */
@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public final class ProjectGovernanceService {
    private static final int MAX_TERMINOLOGY_LENGTH = 150;
    private static final int MAX_REASON_LENGTH = 500;
    private static final Set<String> FUNCTIONS = Set.of(
            "DEVELOPMENT", "REVIEW", "RETURN_ASSESSMENT", "DELIVERY");
    private final ProjectCommandRepository commands;
    private final UserRepository users;

    public ProjectGovernanceService(ProjectCommandRepository commands, UserRepository users) {
        this.commands = Objects.requireNonNull(commands);
        this.users = Objects.requireNonNull(users);
    }

    public Long updateTerminology(UUID section, SectionTerminologyChange change) {
        UUID actor = ProjectServiceSupport.actorId(users);
        validateTerminology(section, change);
        return ProjectServiceSupport.execute(() -> commands.updateTerminology(actor, section,
                change.version(), change.name(), change.title(), change.description(), change.restore()));
    }

    public UUID classifyTeam(UUID team, TeamClassificationChange change) {
        UUID actor = ProjectServiceSupport.actorId(users);
        if (team == null || change == null || change.sectionId() == null || change.version() < -1
                || change.function() == null || !FUNCTIONS.contains(change.function())
                || change.reason() == null || change.reason().isBlank()
                || change.reason().strip().length() > MAX_REASON_LENGTH) {
            throw new IllegalArgumentException("Invalid Project classification request");
        }
        return ProjectServiceSupport.execute(() -> commands.classifyTeam(actor, team,
                change.sectionId(), change.function(), change.version(), change.reason()));
    }

    private static void validateTerminology(UUID section, SectionTerminologyChange change) {
        if (section == null || change == null || change.version() < 0) {
            throw new IllegalArgumentException("Invalid Project terminology request");
        }
        if (change.restore()) {
            if (change.name() != null || change.title() != null || change.description() != null) {
                throw new IllegalArgumentException("Restore does not accept replacement values");
            }
        } else if (!validLabel(change.name()) || !validLabel(change.title())) {
            throw new IllegalArgumentException("Invalid Project name or title");
        }
    }

    private static boolean validLabel(String value) {
        return value != null && !value.isBlank() && value.strip().length() <= MAX_TERMINOLOGY_LENGTH;
    }
}
