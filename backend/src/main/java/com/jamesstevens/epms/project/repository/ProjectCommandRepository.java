package com.jamesstevens.epms.project.repository;

import java.sql.SQLException;
import java.util.UUID;
import org.springframework.dao.DataAccessResourceFailureException;
import com.jamesstevens.epms.project.dto.GovernanceDenialView;
import java.util.List;
import org.springframework.jdbc.core.DataClassRowMapper;
import com.jamesstevens.epms.project.dto.SectionView;
import com.jamesstevens.epms.project.dto.SectionHistoryView;
import com.jamesstevens.epms.project.dto.ClassificationView;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.stereotype.Repository;

/** Each protected command is atomic on the restricted RBAC datasource. */
@Repository
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectCommandRepository {
    private final JdbcOperations jdbc;

    public ProjectCommandRepository(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public Long updateTerminology(UUID actor, UUID section, long version, String name,
                                  String title, String description, boolean restore,
                                  boolean similarityOverride, String overrideReason) {
        return requireAllowed(jdbc.queryForObject(
                "SELECT public.epms_project_command_section_terminology_audited("
                        + "?, ?, ?, ?, ?, ?, ?, ?, ?)",
                Long.class,
                actor, section, version, name, title, description,
                restore, similarityOverride, overrideReason));
    }

    public UUID classifyTeam(UUID actor, UUID team, UUID section, String function,
                             long version, String reason) {
        return requireAllowed(jdbc.queryForObject(
                "SELECT public.epms_project_command_team_classification_audited(?, ?, ?, ?, ?, ?)",
                UUID.class, actor, team, section, function, version, reason));
    }
    public List<SectionView> sections(UUID actor) {
        return requireRows(jdbc.query("SELECT * FROM public.epms_project_read_sections_audited(?)",
                denialAware(SectionView.class), actor));
    }
    public List<SectionHistoryView> sectionHistory(UUID actor, UUID resource, int limit, int offset) {
        return requireRows(jdbc.query("SELECT * FROM public.epms_project_read_section_history_v62_audited(?, ?, ?, ?)",
                denialAware(SectionHistoryView.class), actor, resource, limit, offset));
    }
    public List<ClassificationView> classification(UUID actor, UUID resource) {
        return requireRows(jdbc.query("SELECT * FROM public.epms_project_read_classification_audited(?, ?)",
                denialAware(ClassificationView.class), actor, resource));
    }
    public List<ClassificationView> classificationHistory(UUID actor, UUID resource, int limit, int offset) {
        return requireRows(jdbc.query(
                "SELECT * FROM public.epms_project_read_classification_history_audited(?, ?, ?, ?)",
                denialAware(ClassificationView.class), actor, resource, limit, offset));
    }
    public List<GovernanceDenialView> denials(UUID actor, int limit, int offset) {
        return requireRows(jdbc.query("SELECT * FROM public.epms_project_read_denials(?, ?, ?)",
                denialAware(GovernanceDenialView.class), actor, limit, offset));
    }

    private static <T> org.springframework.jdbc.core.RowMapper<T> denialAware(Class<T> type) {
        DataClassRowMapper<T> mapper = new DataClassRowMapper<>(type);
        return (rs, row) -> rs.getObject(1) == null ? null : mapper.mapRow(rs, row);
    }

    private static <T> List<T> requireRows(List<T> rows) {
        if (rows.stream().anyMatch(java.util.Objects::isNull)) {
            throw denied();
        }
        return rows;
    }

    private static <T> T requireAllowed(T result) {
        if (result == null) {
            throw denied();
        }
        return result;
    }

    private static DataAccessResourceFailureException denied() {
        return new DataAccessResourceFailureException("Project operation denied",
                new SQLException("Project operation denied", "42501"));
    }
}
