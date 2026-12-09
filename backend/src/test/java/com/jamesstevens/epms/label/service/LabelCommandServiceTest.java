package com.jamesstevens.epms.label.service;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.mockito.Mockito.when;

import com.jamesstevens.epms.label.dto.LabelCommands;
import com.jamesstevens.epms.label.repository.LabelCommandRepository;
import com.jamesstevens.epms.user.entity.User;
import com.jamesstevens.epms.user.repository.UserRepository;
import java.util.List;
import java.util.Optional;
import java.util.UUID;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken;
import org.springframework.security.core.context.SecurityContextHolder;

class LabelCommandServiceTest {
    private final LabelCommandRepository commands = mock(LabelCommandRepository.class);
    private final UserRepository users = mock(UserRepository.class);
    private final LabelCommandService service = new LabelCommandService(commands, users);
    private final UUID actor = UUID.randomUUID();
    private final UUID project = UUID.randomUUID();
    private final UUID task = UUID.randomUUID();
    private final UUID other = UUID.randomUUID();

    @AfterEach
    void clearContext() {
        SecurityContextHolder.clearContext();
    }

    @Test
    void listForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.list(actor, project)).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.list(project));
        assertThrows(AccessDeniedException.class, () -> service.list(project));
    }

    @Test
    void createForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.create(actor, project, new LabelCommands.Create("Label", null, "#AABBCC",
                null))).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.create(project, new LabelCommands.Create("Label", null, "#AABBCC", null)));
        assertThrows(AccessDeniedException.class, () -> service.create(project, new LabelCommands.Create("Label",
                null, "#AABBCC", null)));
    }

    @Test
    void updateForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.update(actor, project, other, new LabelCommands.Update(0L, "Label", null, null,
                null))).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.update(project, other, new LabelCommands.Update(0L, "Label", null, null, null)));
        assertThrows(AccessDeniedException.class, () -> service.update(project, other, new LabelCommands.Update(0L,
                "Label", null, null, null)));
    }

    @Test
    void archiveForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.archive(actor, project, other, new LabelCommands.Archive(0L,
                "Reason"))).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.archive(project, other, new LabelCommands.Archive(0L, "Reason")));
        assertThrows(AccessDeniedException.class, () -> service.archive(project, other, new
                LabelCommands.Archive(0L, "Reason")));
    }

    @Test
    void listTaskLabelsForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.taskLabels(actor, project, task, "LIST", null, null)).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.taskLabels(project, task, "LIST", null, null));
        assertThrows(AccessDeniedException.class, () -> service.taskLabels(project, task, "LIST", null, null));
    }

    @Test
    void assignTaskLabelForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.taskLabels(actor, project, task, "ASSIGN", other, 0L)).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.taskLabels(project, task, "ASSIGN", other, 0L));
        assertThrows(AccessDeniedException.class, () -> service.taskLabels(project, task, "ASSIGN", other, 0L));
    }

    @Test
    void removeTaskLabelForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.taskLabels(actor, project, task, "REMOVE", other, 0L)).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.taskLabels(project, task, "REMOVE", other, 0L));
        assertThrows(AccessDeniedException.class, () -> service.taskLabels(project, task, "REMOVE", other, 0L));
    }

    @Test
    void missingAuthenticationCannotReachRepository() {
        SecurityContextHolder.clearContext();
        assertThrows(AccessDeniedException.class, () -> service.list(project));
        verifyNoInteractions(users, commands);
    }

    @Test
    void unknownActorCannotReachRepository() {
        SecurityContextHolder.getContext().setAuthentication(
                UsernamePasswordAuthenticationToken.authenticated("actor@example.invalid", null, List.of()));
        when(users.findByEmailIgnoreCase("actor@example.invalid")).thenReturn(Optional.empty());
        assertThrows(AccessDeniedException.class, () -> service.list(project));
        verifyNoInteractions(commands);
    }

    @Test
    void inactiveActorCannotReachRepository() {
        authenticate(false, false);
        assertThrows(AccessDeniedException.class, () -> service.list(project));
        verifyNoInteractions(commands);
    }

    @Test
    void archivedActorCannotReachRepository() {
        authenticate(true, true);
        assertThrows(AccessDeniedException.class, () -> service.list(project));
        verifyNoInteractions(commands);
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
