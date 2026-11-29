package com.jamesstevens.epms.project;

import com.jamesstevens.epms.common.exception.GlobalExceptionHandler;
import com.jamesstevens.epms.project.service.ProjectGovernanceService;
import com.jamesstevens.epms.project.web.ProjectApiExceptionHandler;
import com.jamesstevens.epms.project.web.ProjectGovernanceController;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.http.MediaType;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.put;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

class ProjectGovernanceControllerTest {
    @Test
    void rejectsMissingVersionAndUnknownActor() throws Exception {
        ProjectGovernanceService service = mock(ProjectGovernanceService.class);
        MockMvc mvc = MockMvcBuilders.standaloneSetup(new ProjectGovernanceController(service))
                .setControllerAdvice(new ProjectApiExceptionHandler(), new GlobalExceptionHandler()).build();
        String path = "/api/project-governance/sections/" + UUID.randomUUID() + "/terminology";
        mvc.perform(put(path).contentType(MediaType.APPLICATION_JSON)
                .content("{\"restore\":true}")).andExpect(status().isBadRequest());
        mvc.perform(put(path).contentType(MediaType.APPLICATION_JSON)
                .content("{\"version\":0,\"restore\":true,\"actor\":\"forged\"}"))
                .andExpect(status().isBadRequest());
        verifyNoInteractions(service);
    }
}
