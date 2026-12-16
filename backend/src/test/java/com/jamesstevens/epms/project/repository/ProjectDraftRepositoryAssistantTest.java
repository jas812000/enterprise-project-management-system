package com.jamesstevens.epms.project.repository;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcOperations;

class ProjectDraftRepositoryAssistantTest {
    @Test
    void proposalsQueryPreservesActorProjectAndResult() {
        JdbcOperations jdbc = mock(JdbcOperations.class);
        ProjectDraftRepository repository = new ProjectDraftRepository(jdbc);
        UUID actor = UUID.randomUUID();
        UUID project = UUID.randomUUID();
        String sql = "SELECT public.epms_project_assistant_proposals(?, ?)";
        when(jdbc.queryForObject(sql, String.class, actor, project)).thenReturn("[]");
        assertEquals("[]", repository.assistantProposals(actor, project));
        verify(jdbc).queryForObject(sql, String.class, actor, project);
    }
}
