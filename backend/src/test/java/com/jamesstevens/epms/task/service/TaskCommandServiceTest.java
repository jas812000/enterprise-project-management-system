package com.jamesstevens.epms.task.service;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.mockito.Mockito.when;

import com.jamesstevens.epms.task.dto.TaskCommands;
import com.jamesstevens.epms.task.repository.TaskCommandRepository;
import com.jamesstevens.epms.user.entity.User;
import com.jamesstevens.epms.user.repository.UserRepository;
import java.time.LocalDate;
import java.util.List;
import java.util.Optional;
import java.util.UUID;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken;
import org.springframework.security.core.context.SecurityContextHolder;

class TaskCommandServiceTest {
    private final TaskCommandRepository commands = mock(TaskCommandRepository.class);
    private final UserRepository users = mock(UserRepository.class);
    private final TaskCommandService service = new TaskCommandService(commands, users);
    private final UUID actor = UUID.randomUUID();
    private final UUID project = UUID.randomUUID();
    private final UUID task = UUID.randomUUID();
    private final UUID other = UUID.randomUUID();
    private final LocalDate date = LocalDate.of(2026, 12, 8);

    @AfterEach
    void clearContext() {
        SecurityContextHolder.clearContext();
    }

    @Test
    void createForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.create(actor, project, new TaskCommands.Create(other, "Task", null, null, date, date,
                null))).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.create(project, new TaskCommands.Create(other, "Task", null, null, date, date,
                null)));
        assertThrows(AccessDeniedException.class, () -> service.create(project, new TaskCommands.Create(other,
                "Task", null, null, date, date, null)));
    }

    @Test
    void readForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.read(actor, project, task)).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.read(project, task));
        assertThrows(AccessDeniedException.class, () -> service.read(project, task));
    }

    @Test
    void updateForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.update(actor, project, task, new TaskCommands.Update(0L, "Task", null, "MEDIUM", date,
                date))).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.update(project, task, new TaskCommands.Update(0L, "Task", null, "MEDIUM", date,
                date)));
        assertThrows(AccessDeniedException.class, () -> service.update(project, task, new TaskCommands.Update(0L,
                "Task", null, "MEDIUM", date, date)));
    }

    @Test
    void assignForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.assignment(actor, project, task, "ASSIGN", 0L, other,
                null)).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.assign(project, task, new TaskCommands.Assign(0L, other)));
        assertThrows(AccessDeniedException.class, () -> service.assign(project, task, new TaskCommands.Assign(0L,
                other)));
    }

    @Test
    void selectForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.assignment(actor, project, task, "SELECT", 0L, null, null)).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.select(project, task, new TaskCommands.Select(0L)));
        assertThrows(AccessDeniedException.class, () -> service.select(project, task, new TaskCommands.Select(0L)));
    }

    @Test
    void reassignForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.assignment(actor, project, task, "REASSIGN", 0L, other,
                "Reason")).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.reassign(project, task, new TaskCommands.Reassign(0L, other, "Reason")));
        assertThrows(AccessDeniedException.class, () -> service.reassign(project, task, new
                TaskCommands.Reassign(0L, other, "Reason")));
    }

    @Test
    void transitionForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.transition(actor, project, task, new TaskCommands.Lifecycle(0L, "START", null,
                null))).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.transition(project, task, new TaskCommands.Lifecycle(0L, "START", null, null)));
        assertThrows(AccessDeniedException.class, () -> service.transition(project, task, new
                TaskCommands.Lifecycle(0L, "START", null, null)));
    }

    @Test
    void reviewerForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.reviewer(actor, project, new TaskCommands.Reviewer(task, other, "GRANT",
                "Reason"))).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.reviewer(project, new TaskCommands.Reviewer(task, other, "GRANT", "Reason")));
        assertThrows(AccessDeniedException.class, () -> service.reviewer(project, new TaskCommands.Reviewer(task,
                other, "GRANT", "Reason")));
    }

    @Test
    void reviewerHistoryForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.reviewerHistory(actor, project, task, 20, 0)).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.reviewerHistory(project, task, 20, 0));
        assertThrows(AccessDeniedException.class, () -> service.reviewerHistory(project, task, 20, 0));
    }

    @Test
    void createTimeForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.createTime(actor, project, task, new TaskCommands.TimeCreate(date, 30,
                null))).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.createTime(project, task, new TaskCommands.TimeCreate(date, 30, null)));
        assertThrows(AccessDeniedException.class, () -> service.createTime(project, task, new
                TaskCommands.TimeCreate(date, 30, null)));
    }

    @Test
    void updateTimeForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.updateTime(actor, project, task, other, new TaskCommands.TimeUpdate(0L, date, 30,
                null))).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.updateTime(project, task, other, new TaskCommands.TimeUpdate(0L, date, 30,
                null)));
        assertThrows(AccessDeniedException.class, () -> service.updateTime(project, task, other, new
                TaskCommands.TimeUpdate(0L, date, 30, null)));
    }

    @Test
    void timeEntriesForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.timeEntries(actor, project, task, 10, 2)).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.timeEntries(project, task, 10, 2));
        assertThrows(AccessDeniedException.class, () -> service.timeEntries(project, task, 10, 2));
    }

    @Test
    void historyForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.history(actor, project, task)).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.history(project, task));
        assertThrows(AccessDeniedException.class, () -> service.history(project, task));
    }

    @Test
    void boardForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.board(actor, project, other, "TO_DO", "search", true, 10, 2, "DUE",
                task)).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.board(project, other, "TO_DO", "search", true, 10, 2, "DUE", task));
        assertThrows(AccessDeniedException.class, () -> service.board(project, other, "TO_DO", "search", true, 10,
                2, "DUE", task));
    }

    @Test
    void reportForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.report(actor, project, "SUMMARY", 10, 2)).thenReturn("{}").thenReturn(null);
        assertEquals("{}", service.report(project, "SUMMARY", 10, 2));
        assertThrows(AccessDeniedException.class, () -> service.report(project, "SUMMARY", 10, 2));
    }

    @Test
    void addDependencyForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.addDependency(actor, project, task, new TaskCommands.Dependency(0L,
                other))).thenReturn(other).thenReturn(null);
        assertEquals(other, service.addDependency(project, task, new TaskCommands.Dependency(0L,
                other)).dependencyId());
        assertThrows(AccessDeniedException.class, () -> service.addDependency(project, task, new
                TaskCommands.Dependency(0L, other)));
    }

    @Test
    void removeDependencyForwardsActorAndRejectsDeniedResult() {
        authenticate(true, false);
        when(commands.removeDependency(actor, project, task, new TaskCommands.RemoveDependency(0L, other,
                "Reason"))).thenReturn(other).thenReturn(null);
        assertEquals(other, service.removeDependency(project, task, new TaskCommands.RemoveDependency(0L, other,
                "Reason")).dependencyId());
        assertThrows(AccessDeniedException.class, () -> service.removeDependency(project, task, new
                TaskCommands.RemoveDependency(0L, other, "Reason")));
    }

    @Test
    void missingAuthenticationCannotReachRepository() {
        SecurityContextHolder.clearContext();
        assertThrows(AccessDeniedException.class, () -> service.read(project, task));
        verifyNoInteractions(users, commands);
    }

    @Test
    void unknownActorCannotReachRepository() {
        SecurityContextHolder.getContext().setAuthentication(
                UsernamePasswordAuthenticationToken.authenticated("actor@example.invalid", null, List.of()));
        when(users.findByEmailIgnoreCase("actor@example.invalid")).thenReturn(Optional.empty());
        assertThrows(AccessDeniedException.class, () -> service.read(project, task));
        verifyNoInteractions(commands);
    }

    @Test
    void inactiveActorCannotReachRepository() {
        authenticate(false, false);
        assertThrows(AccessDeniedException.class, () -> service.read(project, task));
        verifyNoInteractions(commands);
    }

    @Test
    void archivedActorCannotReachRepository() {
        authenticate(true, true);
        assertThrows(AccessDeniedException.class, () -> service.read(project, task));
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
