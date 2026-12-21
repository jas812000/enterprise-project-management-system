package com.jamesstevens.epms.project.service;

import com.jamesstevens.epms.project.dto.ProjectDraftView;
import com.jamesstevens.epms.project.repository.ProjectDraftRepository;
import com.jamesstevens.epms.user.repository.UserRepository;
import edu.umd.cs.findbugs.annotations.SuppressFBWarnings;
import java.time.LocalDate;
import java.util.UUID;
import java.util.function.Supplier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.stereotype.Service;

@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectDraftService {
    private final ProjectDraftRepository drafts;
    private final UserRepository users;

    @SuppressFBWarnings(value = "EI_EXPOSE_REP2",
            justification = "Spring injects managed repositories; copying them would break dependency injection.")
    public ProjectDraftService(ProjectDraftRepository drafts, UserRepository users) {
        this.drafts = drafts;
        this.users = users;
    }

    public String setupContext(UUID project) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> drafts.setupContext(actor, project));
    }

    public String setupOptions(UUID project, String kind, String query, int offset) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> drafts.setupOptions(actor, project, kind, query, offset));
    }

    public UUID assistantAssign(UUID project, UUID assistant, Boolean enabled, String reason) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> drafts.assistantAssign(actor, project, assistant, enabled, reason));
    }

    public String assistantDirectory(int limit, int offset) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> drafts.assistantDirectory(actor, limit, offset));
    }

    public String assistantRead(UUID project) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> drafts.assistantRead(actor, project));
    }

    public UUID assistantPropose(UUID project, Long version, String name, String description,
                                LocalDate start, LocalDate end) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> drafts.assistantPropose(actor, project, version,
                name, description, start, end));
    }

    public String assistantProposals(UUID project) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> drafts.assistantProposals(actor, project));
    }

    public UUID assistantDecide(UUID project, UUID proposal, Boolean approved, String reason) {
        UUID actor = ProjectServiceSupport.actorId(users);
        return ProjectServiceSupport.execute(() -> drafts.assistantDecide(actor, project, proposal, approved, reason));
    }

    public ProjectDraftView execute(String operation, UUID project, Long version, String name,
                                    String description, LocalDate start, LocalDate end, String reason) {
        UUID actor = ProjectServiceSupport.actorId(users);
        Supplier<ProjectDraftView> action = () -> drafts.execute(actor, operation,
                project, version, name, description, start, end, reason);
        ProjectDraftView view = "CREATE".equals(operation)
                ? ProjectServiceSupport.executeDraftCreate(action) : ProjectServiceSupport.execute(action);
        if (view == null || view.projectId() == null) {
            throw new AccessDeniedException("Project draft operation denied");
        }
        return view;
    }

    public String schedule(String operation, UUID project, Long version, UUID item, String kind,
                           String title, String description, LocalDate dueDate, Boolean completed) {
        UUID actor = ProjectServiceSupport.actorId(users);
        String result = ProjectServiceSupport.execute(() -> drafts.schedule(actor, operation, project, version,
                item, kind, title, description, dueDate, completed));
        if (result == null) {
            throw new AccessDeniedException("Project schedule operation denied");
        }
        return result;
    }

    public String criteria(String operation, UUID project, Long version, UUID criterion,
                           String title, String measurement, String evidence) {
        UUID actor = ProjectServiceSupport.actorId(users);
        String result = ProjectServiceSupport.execute(() -> drafts.criteria(actor, operation, project, version,
                criterion, title, measurement, evidence));
        if (result == null) {
            throw new AccessDeniedException("Project criteria operation denied");
        }
        return result;
    }

    public Long initialRelationship(String operation, UUID project, Long version, UUID target, String reason) {
        UUID actor = ProjectServiceSupport.actorId(users);
        Long result = ProjectServiceSupport.execute(() -> drafts.initialRelationship(actor, operation,
                project, version, target, reason));
        if (result == null) {
            throw new AccessDeniedException("Project relationship operation denied");
        }
        return result;
    }

    public Long replaceManager(UUID project, Long version, UUID target, String reason) {
        UUID actor = ProjectServiceSupport.actorId(users);
        Long result = ProjectServiceSupport.execute(() -> drafts.replaceManager(actor, project, version,
                target, reason));
        if (result == null) {
            throw new AccessDeniedException("Project manager replacement denied");
        }
        return result;
    }

    public String padAppointment(UUID project) {
        UUID actor = ProjectServiceSupport.actorId(users);
        String result = ProjectServiceSupport.execute(() -> drafts.padAppointment(actor, project));
        if (result == null) {
            throw new AccessDeniedException("PAD appointment read denied");
        }
        return result;
    }

    public Long replacePadManager(UUID project, Long version, UUID expectedAssignment, UUID target, String reason) {
        UUID actor = ProjectServiceSupport.actorId(users);
        Long result = ProjectServiceSupport.execute(() -> drafts.replacePadManager(actor, project, version,
                expectedAssignment, target, reason));
        if (result == null) {
            throw new AccessDeniedException("PAD manager replacement denied");
        }
        return result;
    }

    public String acceptanceDecision(String operation, UUID project, Long version, UUID target,
                                     Long revision, Boolean approved, String reason) {
        UUID actor = ProjectServiceSupport.actorId(users);
        String result = ProjectServiceSupport.execute(() -> drafts.acceptanceDecision(actor, operation,
                project, version, target, revision, approved, reason));
        if (result == null) {
            throw new AccessDeniedException("Project acceptance operation denied");
        }
        return result;
    }

    public String publish(String operation, UUID project, Long version) {
        UUID actor = ProjectServiceSupport.actorId(users);
        String result = ProjectServiceSupport.execute(() -> drafts.publish(actor, operation, project, version));
        if (result == null) {
            throw new AccessDeniedException("Project publication operation denied");
        }
        return result;
    }

    public String externalEvidence(UUID project, Long version, UUID criterion, Long revision,
                                   String recipient, String reference) {
        UUID actor = ProjectServiceSupport.actorId(users);
        String result = ProjectServiceSupport.execute(() -> drafts.externalEvidence(actor, project, version,
                criterion, revision, recipient, reference));
        if (result == null) {
            throw new AccessDeniedException("Project evidence operation denied");
        }
        return result;
    }

    public String evidencePage(UUID project, UUID criterion, Long before, Integer limit) {
        UUID actor = ProjectServiceSupport.actorId(users);
        String result = ProjectServiceSupport.execute(() -> drafts.evidencePage(actor, project, criterion,
                before, limit));
        if (result == null) {
            throw new AccessDeniedException("Project evidence operation denied");
        }
        return result;
    }

    public String evidenceAction(String operation, UUID project, UUID criterion, UUID evidence, Long version,
                                 Long revision, Boolean approved, UUID replacement, String reason) {
        UUID actor = ProjectServiceSupport.actorId(users);
        String result = ProjectServiceSupport.execute(() -> drafts.evidenceAction(actor, operation, project,
                criterion, evidence, version, revision, approved, replacement, reason));
        if (result == null) {
            throw new AccessDeniedException("Project evidence operation denied");
        }
        return result;
    }

    public String finalizedProject(UUID project) {
        UUID actor = ProjectServiceSupport.actorId(users);
        String result = ProjectServiceSupport.execute(() -> drafts.finalizedProject(actor, project));
        if (result == null) {
            throw new AccessDeniedException("Project read denied");
        }
        return result;
    }
}
