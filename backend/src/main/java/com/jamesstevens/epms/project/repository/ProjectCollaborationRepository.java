package com.jamesstevens.epms.project.repository;

import com.jamesstevens.epms.project.dto.OrganizationMessageRequest;
import com.jamesstevens.epms.project.dto.ProjectCommunicationRequest;
import com.jamesstevens.epms.project.dto.ProjectPortfolioQuery;
import java.time.LocalDate;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.stereotype.Repository;

@Repository
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectCollaborationRepository {
    private final JdbcOperations jdbc;

    public ProjectCollaborationRepository(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public String write(UUID actor, UUID project, String kind, ProjectCommunicationRequest request) {
        return jdbc.queryForObject("SELECT public.epms_project_communication_write(?,?,?,?,?,?,?,?)",
                String.class, actor, project, kind, request.previousId(), request.replyToId(),
                request.audience(), request.body(), request.reason());
    }

    public String read(UUID actor, UUID project, String kind, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_project_communication_read(?,?,?,?,?)",
                String.class, actor, project, kind, limit, offset);
    }

    public String writeComment(UUID actor, UUID project, String context, UUID target,
                               ProjectCommunicationRequest request) {
        return jdbc.queryForObject("SELECT public.epms_project_communication_write_context(?,?,?,?,?,?,?,?,?,?)",
                String.class, actor, project, "COMMENT", request.previousId(), request.replyToId(),
                request.audience(), request.body(), request.reason(), context, target);
    }

    public String readComments(UUID actor, UUID project, String context, UUID target, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_project_communication_read_context(?,?,?,?,?,?,?)",
                String.class, actor, project, "COMMENT", limit, offset, context, target);
    }

    public String sendMessage(UUID actor, OrganizationMessageRequest request) {
        return jdbc.queryForObject("SELECT public.epms_organization_message_send(?,?,?,?,?,?)",
                String.class, actor, request.audience(), request.teamId(), request.broadcast(),
                request.replyToId(), request.body());
    }

    public String messages(UUID actor, boolean archived, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_organization_message_read(?,?,?,?)",
                String.class, actor, archived, limit, offset);
    }

    public String messagePage(UUID actor, String box, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_organization_message_page(?,?,?,?)",
                String.class, actor, box, limit, offset);
    }

    public String messageRecipients(UUID actor, String query, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_organization_message_recipients(?,?,?,?)",
                String.class, actor, query, limit, offset);
    }

    public String messageReplyRecipients(UUID actor, UUID reply, String query, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_organization_message_reply_recipients(?,?,?,?,?)",
                String.class, actor, reply, query, limit, offset);
    }

    public String messageUnread(UUID actor) {
        return jdbc.queryForObject("SELECT public.epms_organization_message_unread(?)", String.class, actor);
    }

    public String messageState(UUID actor, UUID event, String action) {
        return jdbc.queryForObject("SELECT public.epms_message_personal_state(?,?,?)",
                String.class, actor, event, action);
    }

    public String upload(UUID actor, UUID event, String filename, String media, byte[] content) {
        return jdbc.queryForObject("SELECT public.epms_project_attachment_upload(?,?,?,?,?)",
                String.class, actor, event, filename, media, content);
    }

    public String attachments(UUID actor, UUID event) {
        return jdbc.queryForObject("SELECT public.epms_project_attachment_list(?,?)", String.class, actor, event);
    }

    public String uploadGeneral(UUID actor, UUID project, UUID item, String filename,
                                String media, byte[] content) {
        return jdbc.queryForObject("SELECT public.epms_project_general_attachment_upload(?,?,?,?,?,?)",
                String.class, actor, project, item, filename, media, content);
    }

    public String generalAttachments(UUID actor, UUID project, UUID item) {
        return jdbc.queryForObject("SELECT public.epms_project_general_attachment_list(?,?,?)",
                String.class, actor, project, item);
    }

    public String uploadTask(UUID actor, UUID project, UUID task, String filename, String media, byte[] content) {
        return jdbc.queryForObject("SELECT public.epms_task_attachment_upload(?,?,?,?,?,?)",
                String.class, actor, project, task, filename, media, content);
    }

    public String taskAttachments(UUID actor, UUID project, UUID task) {
        return jdbc.queryForObject("SELECT public.epms_task_attachment_list(?,?,?)",
                String.class, actor, project, task);
    }

    public String retention(UUID actor, UUID attachment, String action, String reason) {
        return jdbc.queryForObject("SELECT public.epms_project_attachment_retention(?,?,?,?)",
                String.class, actor, attachment, action, reason);
    }

    public String timezone(UUID actor, String zone) {
        return jdbc.queryForObject("SELECT public.epms_project_calendar_timezone(?,?)",
                String.class, actor, zone);
    }

    public byte[] download(UUID actor, UUID attachment) {
        return jdbc.queryForObject("SELECT public.epms_project_attachment_download(?,?)",
                byte[].class, actor, attachment);
    }

    public String viewerCandidates(UUID actor, UUID project, String query, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_project_viewer_candidates(?,?,?,?,?)",
                String.class, actor, project, query, limit, offset);
    }

    public String viewerAssignment(UUID actor, UUID project, UUID target, boolean enabled, String reason) {
        return jdbc.queryForObject("SELECT public.epms_project_viewer_assign(?,?,?,?,?)",
                String.class, actor, project, target, enabled, reason);
    }

    public String dashboard(UUID actor, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_project_dashboard(?,?,?)",
                String.class, actor, limit, offset);
    }

    public String portfolio(UUID actor, String mode, ProjectPortfolioQuery query) {
        return jdbc.queryForObject("SELECT public.epms_project_portfolio(?,?,?,?,?,?,?,?,?,?)",
                String.class, actor, mode, query.query(), query.status(), query.from(), query.endDate(),
                query.teamId(), query.sort(), query.limit(), query.offset());
    }

    public String workspaceCapabilities(UUID actor) {
        return jdbc.queryForObject("SELECT public.epms_project_workspace_capabilities(?)", String.class, actor);
    }

    public String workspaceOverview(UUID actor, UUID project) {
        return jdbc.queryForObject("SELECT public.epms_project_workspace_overview(?,?)", String.class, actor, project);
    }

    public String supportWorkspace(UUID actor, UUID project) {
        return jdbc.queryForObject("SELECT public.epms_project_support_workspace(?,?)", String.class, actor, project);
    }

    public String assuranceReport(UUID actor, UUID project) {
        return jdbc.queryForObject("SELECT public.epms_project_assurance_report(?,?)", String.class, actor, project);
    }

    public String calendar(UUID actor, LocalDate from, LocalDate endDate, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_project_portfolio_calendar(?,?,?,?,?)",
                String.class, actor, from, endDate, limit, offset);
    }

    public String workload(UUID actor, LocalDate from, LocalDate endDate, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_project_team_workload(?,?,?,?,?)",
                String.class, actor, from, endDate, limit, offset);
    }
}
