package com.jamesstevens.epms.project.service;

import com.jamesstevens.epms.project.dto.OrganizationMessageRequest;
import com.jamesstevens.epms.project.dto.ProjectCommunicationRequest;
import com.jamesstevens.epms.project.dto.ProjectPortfolioQuery;
import com.jamesstevens.epms.project.repository.ProjectCollaborationRepository;
import com.jamesstevens.epms.user.repository.UserRepository;
import edu.umd.cs.findbugs.annotations.SuppressFBWarnings;
import java.time.LocalDate;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.stereotype.Service;

@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectCollaborationService {
    private final ProjectCollaborationRepository repository;
    private final UserRepository users;

    @SuppressFBWarnings(value = "EI_EXPOSE_REP2",
            justification = "Spring-managed dependency injection; the collaborator is not owned mutable data.")
    public ProjectCollaborationService(ProjectCollaborationRepository repository, UserRepository users) {
        this.repository = repository;
        this.users = users;
    }

    public String write(UUID project, String kind, ProjectCommunicationRequest request) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.write(actor, project, kind, request));
    }

    public String read(UUID project, String kind, int limit, int offset) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.read(actor, project, kind, limit, offset));
    }

    public String writeComment(UUID project, String context, UUID target, ProjectCommunicationRequest request) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.writeComment(actor, project, context, target, request));
    }

    public String readComments(UUID project, String context, UUID target, int limit, int offset) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.readComments(actor, project, context, target,
                limit, offset));
    }

    public String sendMessage(OrganizationMessageRequest request) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.sendMessage(actor, request));
    }

    public String messages(boolean archived, int limit, int offset) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.messages(actor, archived, limit, offset));
    }

    public String messagePage(String box, int limit, int offset) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.messagePage(actor, box, limit, offset));
    }

    public String messageRecipients(String query, int limit, int offset) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.messageRecipients(actor, query, limit, offset));
    }

    public String messageReplyRecipients(UUID reply, String query, int limit, int offset) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(
                () -> repository.messageReplyRecipients(actor, reply, query, limit, offset));
    }

    public String messageUnread() {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.messageUnread(actor));
    }

    public String messageState(UUID event, String action) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.messageState(actor, event, action));
    }

    public String upload(UUID event, String filename, String media, byte[] content) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.upload(actor, event, filename, media, content));
    }

    public String attachments(UUID event) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.attachments(actor, event));
    }

    public String uploadGeneral(UUID project, UUID item, String filename, String media, byte[] content) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.uploadGeneral(actor, project, item,
                filename, media, content));
    }

    public String generalAttachments(UUID project, UUID item) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.generalAttachments(actor, project, item));
    }

    public String uploadTask(UUID project, UUID task, String filename, String media, byte[] content) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.uploadTask(actor, project, task,
                filename, media, content));
    }

    public String taskAttachments(UUID project, UUID task) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.taskAttachments(actor, project, task));
    }

    public String retention(UUID attachment, String action, String reason) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.retention(actor, attachment, action, reason));
    }

    public String timezone(String zone) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.timezone(actor, zone));
    }

    public byte[] download(UUID attachment) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.download(actor, attachment));
    }

    public String viewerCandidates(UUID project, String query, int limit, int offset) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.viewerCandidates(actor, project, query, limit, offset));
    }

    public String viewerAssignment(UUID project, UUID target, boolean enabled, String reason) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(
                () -> repository.viewerAssignment(actor, project, target, enabled, reason));
    }

    public String dashboard(int limit, int offset) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.dashboard(actor, limit, offset));
    }

    public String portfolio(String mode, ProjectPortfolioQuery query) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.portfolio(actor, mode, query));
    }

    public String workspaceCapabilities() {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.workspaceCapabilities(actor));
    }

    public String workspaceOverview(UUID project) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.workspaceOverview(actor, project));
    }

    public String supportWorkspace(UUID project) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.supportWorkspace(actor, project));
    }

    public String assuranceReport(UUID project) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.assuranceReport(actor, project));
    }

    public String calendar(LocalDate from, LocalDate endDate, int limit, int offset) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.calendar(actor, from, endDate, limit, offset));
    }

    public String workload(LocalDate from, LocalDate endDate, int limit, int offset) {
        UUID actor = actor();
        return ProjectServiceSupport.execute(() -> repository.workload(actor, from, endDate, limit, offset));
    }

    private UUID actor() {
        return ProjectServiceSupport.actorId(users);
    }
}
