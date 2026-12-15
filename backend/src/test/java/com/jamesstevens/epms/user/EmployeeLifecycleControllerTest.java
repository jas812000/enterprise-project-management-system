package com.jamesstevens.epms.user;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import com.jamesstevens.epms.user.service.EmployeeLifecycleService;
import com.jamesstevens.epms.user.web.EmployeeLifecycleController;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.core.Authentication;

class EmployeeLifecycleControllerTest {
    private final EmployeeLifecycleService lifecycle = mock(EmployeeLifecycleService.class);
    private final Authentication authentication = mock(Authentication.class);
    private final EmployeeLifecycleController controller = new EmployeeLifecycleController(lifecycle);

    @Test
    void deniedQueueReturnsForbiddenWithoutBodyAndNoStore() {
        when(lifecycle.employmentRequests(authentication)).thenReturn(null);
        ResponseEntity<String> result = controller.employmentRequests(authentication);
        assertEquals(HttpStatus.FORBIDDEN, result.getStatusCode());
        assertNull(result.getBody());
        assertEquals("no-store", result.getHeaders().getCacheControl());
    }

    @Test
    void authorizedQueueReturnsUnchangedBodyAndNoStore() {
        String payload = "[]";
        when(lifecycle.employmentRequests(authentication)).thenReturn(payload);
        ResponseEntity<String> result = controller.employmentRequests(authentication);
        assertEquals(HttpStatus.OK, result.getStatusCode());
        assertEquals(payload, result.getBody());
        assertEquals("no-store", result.getHeaders().getCacheControl());
    }

    @Test
    void decisionPreservesRequestArgumentsAndResponse() {
        UUID requestId = UUID.randomUUID();
        String decision = "APPROVED";
        String reason = "Independent review completed";
        when(lifecycle.decideEmploymentRequest(authentication, requestId, decision, reason)).thenReturn(decision);
        var result = controller.decideEmploymentRequest(authentication, requestId,
                new EmployeeLifecycleController.EmploymentDecision(decision, reason));
        assertEquals(HttpStatus.OK, result.getStatusCode());
        assertEquals(new EmployeeLifecycleController.Result(decision), result.getBody());
        assertEquals("no-store", result.getHeaders().getCacheControl());
        verify(lifecycle).decideEmploymentRequest(authentication, requestId, decision, reason);
    }
}
