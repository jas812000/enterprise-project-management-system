package com.jamesstevens.epms.user.web;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.mockito.Mockito.when;

import com.jamesstevens.epms.user.service.EmployeeDirectoryService;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.http.HttpStatus;
import org.springframework.security.core.Authentication;

class EmployeeJobControllerContractTest {
    private final EmployeeDirectoryService service = mock(EmployeeDirectoryService.class);
    private final EmployeeDirectoryController controller = new EmployeeDirectoryController(service);
    private final Authentication authentication = mock(Authentication.class);
    private final UUID employee = UUID.randomUUID();

    @Test
    void missingVersionRejectsWithoutCallingService() {
        var response = controller.changeJob(authentication, employee,
                new EmployeeDirectoryController.JobChange(null, "VIEWER", "Reviewed"));
        assertEquals(HttpStatus.BAD_REQUEST, response.getStatusCode());
        assertEquals("no-store", response.getHeaders().getCacheControl());
        verifyNoInteractions(service);
    }

    @Test
    void validVersionForwardsUnchangedAndPreservesSuccess() {
        when(service.changeJob(authentication, employee, 4L, "VIEWER", "Reviewed")).thenReturn("GRANTED");
        var response = controller.changeJob(authentication, employee,
                new EmployeeDirectoryController.JobChange(4L, "VIEWER", "Reviewed"));
        assertEquals(HttpStatus.NO_CONTENT, response.getStatusCode());
        assertEquals("no-store", response.getHeaders().getCacheControl());
        verify(service).changeJob(authentication, employee, 4L, "VIEWER", "Reviewed");
    }

    @Test
    void serviceDenialRemainsForbidden() {
        when(service.changeJob(authentication, employee, 4L, "VIEWER", "Reviewed")).thenReturn("DENIED");
        var response = controller.changeJob(authentication, employee,
                new EmployeeDirectoryController.JobChange(4L, "VIEWER", "Reviewed"));
        assertEquals(HttpStatus.FORBIDDEN, response.getStatusCode());
        assertEquals("no-store", response.getHeaders().getCacheControl());
        verify(service).changeJob(authentication, employee, 4L, "VIEWER", "Reviewed");
    }

    @Test
    void removingJobPreservesNullJobCodeAndConflict() {
        when(service.changeJob(authentication, employee, 4L, null, "Reviewed")).thenReturn("CONFLICT");
        var response = controller.changeJob(authentication, employee,
                new EmployeeDirectoryController.JobChange(4L, null, "Reviewed"));
        assertEquals(HttpStatus.CONFLICT, response.getStatusCode());
        assertEquals("no-store", response.getHeaders().getCacheControl());
        verify(service).changeJob(authentication, employee, 4L, null, "Reviewed");
    }
}
