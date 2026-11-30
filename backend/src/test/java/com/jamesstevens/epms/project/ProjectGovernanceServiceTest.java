package com.jamesstevens.epms.project;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.mockito.Mockito.when;

import com.jamesstevens.epms.common.exception.ResourceConflictException;
import com.jamesstevens.epms.project.dto.SectionTerminologyChange;
import com.jamesstevens.epms.project.dto.TeamClassificationChange;
import com.jamesstevens.epms.project.repository.ProjectCommandRepository;
import com.jamesstevens.epms.project.service.ProjectGovernanceService;
import com.jamesstevens.epms.user.entity.User;
import com.jamesstevens.epms.user.repository.UserRepository;
import java.sql.SQLException;
import java.util.List;
import java.util.Optional;
import java.util.UUID;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken;
import org.springframework.security.core.context.SecurityContextHolder;

class ProjectGovernanceServiceTest {
    private final ProjectCommandRepository commands = mock(ProjectCommandRepository.class);
    private final UserRepository users = mock(UserRepository.class);
    private final ProjectGovernanceService service = new ProjectGovernanceService(commands, users);
    private final UUID actor = UUID.randomUUID();
    private final UUID section = UUID.randomUUID();
    private final UUID team = UUID.randomUUID();
    private final SectionTerminologyChange rename = new SectionTerminologyChange(0, "Delivery", "Manager", null, false);
    private final TeamClassificationChange classify = new TeamClassificationChange(section, "REVIEW", -1, "Initial");

    @AfterEach
    void clearContext() {
        SecurityContextHolder.clearContext();
    }

    @Test
    void unauthenticatedActorCannotReachCommands() {
        assertThrows(AccessDeniedException.class, () -> service.updateTerminology(section, rename));
        assertThrows(AccessDeniedException.class, () -> service.classifyTeam(team, classify));
        verifyNoInteractions(commands, users);
    }

    @Test
    void inactiveActorCannotReachCommands() {
        authenticate(false, false);
        assertThrows(AccessDeniedException.class, () -> service.classifyTeam(team, classify));
        verifyNoInteractions(commands);
    }

    @Test
    void archivedActorCannotReachCommands() {
        authenticate(true, true);
        assertThrows(AccessDeniedException.class, () -> service.updateTerminology(section, rename));
        verifyNoInteractions(commands);
    }

    @Test
    void forwardsTrustedActorAndOperationValues() {
        authenticate(true, false);
        UUID classification = UUID.randomUUID();
        when(commands.updateTerminology(actor, section, 0, "Delivery", "Manager", null, false, false, null)).thenReturn(1L);
        when(commands.classifyTeam(actor, team, section, "REVIEW", -1, "Initial")).thenReturn(classification);
        assertEquals(1L, service.updateTerminology(section, rename));
        assertEquals(classification, service.classifyTeam(team, classify));
        when(commands.updateTerminology(actor, section, 1, null, null, null, true, false, null)).thenReturn(2L);
        assertEquals(2L, service.updateTerminology(section, new SectionTerminologyChange(1, null, null, null, true)));
    }

    @Test
    void rejectsInvalidRequestsBeforeCommands() {
        authenticate(true, false);
        assertThrows(IllegalArgumentException.class, () -> service.updateTerminology(section,
                new SectionTerminologyChange(0, "Name", null, null, true)));
        assertThrows(IllegalArgumentException.class, () -> service.updateTerminology(section,
                new SectionTerminologyChange(-1, "Name", "Title", null, false)));
        assertThrows(IllegalArgumentException.class, () -> service.classifyTeam(team,
                new TeamClassificationChange(section, "UNKNOWN", -1, "Initial")));
        assertThrows(IllegalArgumentException.class, () -> service.classifyTeam(team,
                new TeamClassificationChange(section, "REVIEW", -2, "Initial")));
        assertThrows(IllegalArgumentException.class, () -> service.classifyTeam(team,
                new TeamClassificationChange(section, "REVIEW", -1, " ")));
        verifyNoInteractions(commands);
    }

    @Test
    void translatesDatabaseErrorsWithoutExposingSql() {
        authenticate(true, false);
        when(commands.classifyTeam(actor, team, section, "REVIEW", -1, "Initial"))
                .thenThrow(failure("42501"), failure("22023"), failure("23505"), failure("23514"),
                        failure("40001"), failure("08006"));
        assertThrows(AccessDeniedException.class, () -> service.classifyTeam(team, classify));
        assertThrows(IllegalArgumentException.class, () -> service.classifyTeam(team, classify));
        for (int index = 0; index < 3; index++) {
            ResourceConflictException error = assertThrows(ResourceConflictException.class,
                    () -> service.classifyTeam(team, classify));
            assertEquals("Project operation conflicts with current data", error.getMessage());
        }
        DataAccessResourceFailureException error = assertThrows(DataAccessResourceFailureException.class,
                () -> service.classifyTeam(team, classify));
        assertEquals("Project operation unavailable", error.getMessage());
    }

    private static DataIntegrityViolationException failure(String state) {
        return new DataIntegrityViolationException("private SQL", new SQLException("private SQL", state));
    }

    private void authenticate(boolean active, boolean archived) {
        String email = "actor@example.invalid";
        SecurityContextHolder.getContext().setAuthentication(
                UsernamePasswordAuthenticationToken.authenticated(email, null, List.of()));
        User user = mock(User.class);
        when(user.isActive()).thenReturn(active);
        when(user.isArchived()).thenReturn(archived);
        when(user.getUserId()).thenReturn(actor);
        when(users.findByEmailIgnoreCase(email)).thenReturn(Optional.of(user));
    }
}
