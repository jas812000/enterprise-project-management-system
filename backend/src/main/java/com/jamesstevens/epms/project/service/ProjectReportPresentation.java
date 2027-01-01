package com.jamesstevens.epms.project.service;

import com.jamesstevens.epms.common.exception.ResourceNotFoundException;
import com.jamesstevens.epms.organization.service.AppearanceService;
import com.jamesstevens.epms.project.dto.ProjectPortfolioQuery;
import com.jamesstevens.epms.project.service.ProjectNativeExports.ReportInformation;
import edu.umd.cs.findbugs.annotations.SuppressFBWarnings;
import java.io.IOException;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.Locale;
import java.util.Objects;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.stereotype.Service;
import tools.jackson.databind.json.JsonMapper;

/** Adds the current published branding only after the caller has obtained its authorized report page. */
@Service
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectReportPresentation {
    private static final DateTimeFormatter GENERATED_AT = DateTimeFormatter
            .ofPattern("MMM d, uuuu 'at' HH:mm 'UTC'", Locale.US).withZone(ZoneOffset.UTC);
    private static final String ANY_FILTER = "Any";
    private final AppearanceService appearance;

    @SuppressFBWarnings(value = "EI_EXPOSE_REP2",
            justification = "Spring-managed dependency injection; the collaborator is not owned mutable data.")
    public ProjectReportPresentation(AppearanceService appearance) {
        this.appearance = appearance;
    }

    private record PublishedIdentity(String organizationName, String applicationName, boolean hasLogo,
                                     UUID logoId) { }

    public byte[] portfolio(String page, String format, ProjectPortfolioQuery query) throws IOException {
        PublishedIdentity identity = identity();
        String scope = "Current authorized page | Name: " + any(query.query())
                + " | Status: " + (query.status() == null ? ANY_FILTER
                        : ProjectNativeExports.displayStatus(query.status()))
                + " | From: " + filterDate(query.from())
                + " | To: " + filterDate(query.endDate())
                + " | Team: " + Objects.toString(query.teamId(), ANY_FILTER)
                + " | Sort: " + ProjectNativeExports.displayStatus(query.sort());
        ReportInformation information = information(identity, scope, query.limit(), query.offset());
        return ProjectNativeExports.render(page, format, information, publishedLogo(identity));
    }

    public byte[] tasks(String page, String format, UUID project, int limit, int offset) throws IOException {
        PublishedIdentity identity = identity();
        String scope = "Current authorized page | Project ID: " + project + " | Sort: Due date";
        ReportInformation information = information(identity, scope, limit, offset);
        return ProjectNativeExports.renderTasks(page, format, information, publishedLogo(identity));
    }

    private PublishedIdentity identity() throws IOException {
        return JsonMapper.builder().build().readValue(appearance.displayBranding(), PublishedIdentity.class);
    }

    private byte[] publishedLogo(PublishedIdentity identity) {
        byte[] logo = new byte[0];
        if (identity.hasLogo()) {
            try {
                logo = appearance.displayLogo();
            } catch (ResourceNotFoundException ignored) {
                // An administrator can remove the published logo between these two protected reads.
            }
        }
        return logo;
    }

    private static ReportInformation information(PublishedIdentity identity, String scope, int limit, int offset) {
        return new ReportInformation(identity.organizationName(), identity.applicationName(),
                GENERATED_AT.format(Instant.now()), scope, limit, offset);
    }

    private static String filterDate(LocalDate value) {
        return value == null ? ANY_FILTER : ProjectNativeExports.displayDate(value.toString());
    }

    private static String any(String value) {
        return value == null || value.isBlank() ? ANY_FILTER : value;
    }
}
