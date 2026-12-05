package com.jamesstevens.epms.project;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;

import com.jamesstevens.epms.project.dto.ProjectWorkflowCommands;
import com.jamesstevens.epms.project.repository.ProjectLifecycleRepository;
import com.jamesstevens.epms.project.service.ProjectLifecycleService;
import com.jamesstevens.epms.project.web.ProjectDeliveryController;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import org.springframework.jdbc.core.JdbcOperations;

class ProjectDeliveryAttendeesTest {
    private static ProjectWorkflowCommands.Delivery command(List<UUID> attendees) {
        return new ProjectWorkflowCommands.Delivery(0L, null, null, null, null,
                "Reason", null, null, attendees);
    }

    private static ProjectDeliveryController.DeliveryRequest request(List<UUID> attendees) {
        return new ProjectDeliveryController.DeliveryRequest(0L, null, null, null, null,
                "Reason", null, null, attendees);
    }

    @Test
    void optionalAttendanceUsesEmptyAccessorsAndPreservesPresence() {
        assertEquals(List.of(), command(null).attendees());
        assertEquals(List.of(), request(null).attendees());
        assertEquals(List.of(), command(List.of()).attendees());
        assertEquals(List.of(), request(List.of()).attendees());
        assertFalse(command(null).attendanceSupplied());
        assertTrue(command(List.of()).attendanceSupplied());
    }

    @Test
    void requestMappingPreservesAttendancePresence() {
        UUID project = UUID.randomUUID();
        ProjectLifecycleService service = mock(ProjectLifecycleService.class);
        ProjectDeliveryController controller = new ProjectDeliveryController(service);
        controller.delivery(project, "HANDOVER", request(null));
        controller.delivery(project, "AAR_RECORD", request(List.of()));
        ArgumentCaptor<ProjectWorkflowCommands.Delivery> omitted =
                ArgumentCaptor.forClass(ProjectWorkflowCommands.Delivery.class);
        ArgumentCaptor<ProjectWorkflowCommands.Delivery> supplied =
                ArgumentCaptor.forClass(ProjectWorkflowCommands.Delivery.class);
        verify(service).delivery(eq(project),
                eq("HANDOVER"), omitted.capture());
        verify(service).delivery(eq(project),
                eq("AAR_RECORD"), supplied.capture());
        assertFalse(omitted.getValue().attendanceSupplied());
        assertTrue(supplied.getValue().attendanceSupplied());
    }

    @Test
    void repositoryPreservesAttendanceParameter() {
        JdbcOperations jdbc = mock(JdbcOperations.class);
        ProjectLifecycleRepository repository = new ProjectLifecycleRepository(jdbc);
        UUID actor = UUID.randomUUID();
        UUID project = UUID.randomUUID();
        UUID attendee = UUID.randomUUID();
        String sql = "SELECT public.epms_project_delivery(?,?,?,?,?,?,?,?,?,?,?,?)";
        repository.delivery(actor, project, "HANDOVER", command(null));
        repository.delivery(actor, project, "AAR_RECORD", command(List.of()));
        repository.delivery(actor, project, "AAR_RECORD", command(List.of(attendee)));
        verify(jdbc).queryForObject(sql, String.class, actor, project, "HANDOVER", 0L,
                null, null, null, null, "Reason", null, null, (String) null);
        verify(jdbc).queryForObject(sql, String.class, actor, project, "AAR_RECORD", 0L,
                null, null, null, null, "Reason", null, null, "");
        verify(jdbc).queryForObject(sql, String.class, actor, project, "AAR_RECORD", 0L,
                null, null, null, null, "Reason", null, null, attendee.toString());
    }

    @Test
    void attendanceIsDefensivelyCopiedAndImmutable() {
        UUID attendee = UUID.randomUUID();
        List<UUID> source = new ArrayList<>(List.of(attendee));
        var delivery = command(source);
        var input = request(source);
        source.clear();
        assertEquals(List.of(attendee), delivery.attendees());
        assertEquals(List.of(attendee), input.attendees());
        assertThrows(UnsupportedOperationException.class, () -> delivery.attendees().clear());
        assertThrows(UnsupportedOperationException.class, () -> input.attendees().clear());
    }

    @Test
    void attendancePreservesOrderAndMultiplicity() {
        UUID first = UUID.randomUUID();
        UUID second = UUID.randomUUID();
        List<UUID> ordered = List.of(second, first, second);
        assertEquals(ordered, command(ordered).attendees());
        assertEquals(ordered, request(ordered).attendees());
    }

    @Test
    void calendarReminderMappingPreservesOmittedEmptyAndConfiguredValues() {
        UUID project = UUID.randomUUID();
        var service = mock(ProjectLifecycleService.class);
        var controller = new ProjectDeliveryController(service);
        var omitted = new ProjectDeliveryController.CalendarRequest(0L, null, "REVIEW", "Review",
                null, "Reason", null, null);
        var empty = new ProjectDeliveryController.CalendarRequest(0L, null, "REVIEW", "Review",
                null, "Reason", null, List.of());
        List<Integer> offsets = new ArrayList<>(List.of(1440, 60));
        var configured = new ProjectDeliveryController.CalendarRequest(0L, null, "REVIEW", "Review",
                null, "Reason", null, offsets);
        offsets.clear();
        assertEquals(List.of(), omitted.reminderMinutes());
        assertEquals(List.of(), empty.reminderMinutes());
        assertEquals(List.of(1440, 60), configured.reminderMinutes());
        assertThrows(UnsupportedOperationException.class, () -> configured.reminderMinutes().clear());
        controller.calendar(project, "SCHEDULE", omitted);
        controller.calendar(project, "SCHEDULE", empty);
        controller.calendar(project, "SCHEDULE", configured);
        var captor = ArgumentCaptor.forClass(ProjectWorkflowCommands.CalendarEntry.class);
        verify(service, org.mockito.Mockito.times(3)).calendar(eq(project), eq("SCHEDULE"), captor.capture());
        var mapped = captor.getAllValues();
        assertEquals(null, mapped.get(0).reminderMinutes());
        assertEquals("", mapped.get(1).reminderMinutes());
        assertEquals("1440,60", mapped.get(2).reminderMinutes());
    }

    @Test
    void nullAttendanceElementsAreRejected() {
        List<UUID> invalid = Arrays.asList(UUID.randomUUID(), null);
        assertThrows(NullPointerException.class, () -> command(invalid));
        assertThrows(NullPointerException.class, () -> request(invalid));
    }
}
