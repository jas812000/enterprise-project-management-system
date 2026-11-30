package com.jamesstevens.epms.project.repository;

import java.util.UUID;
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
        return jdbc.queryForObject(
                "SELECT public.epms_project_command_section_terminology(?, ?, ?, ?, ?, ?, ?, ?, ?)",
                Long.class,
                actor, section, version, name, title, description,
                restore, similarityOverride, overrideReason);
    }

    public UUID classifyTeam(UUID actor, UUID team, UUID section, String function,
                             long version, String reason) {
        return jdbc.queryForObject(
                "SELECT public.epms_project_command_team_classification(?, ?, ?, ?, ?, ?)",
                UUID.class, actor, team, section, function, version, reason);
    }
    public List<SectionView> sections(UUID actor) {
        return jdbc.query("SELECT * FROM public.epms_project_read_sections(?)",
                new DataClassRowMapper<>(SectionView.class), actor);
    }
    public List<SectionHistoryView> sectionHistory(UUID actor, UUID resource, int limit, int offset) {
        return jdbc.query("SELECT * FROM public.epms_project_read_section_history_v62(?, ?, ?, ?)",
                new DataClassRowMapper<>(SectionHistoryView.class), actor, resource, limit, offset);
    }
    public List<ClassificationView> classification(UUID actor, UUID resource) {
        return jdbc.query("SELECT * FROM public.epms_project_read_classification(?, ?)",
                new DataClassRowMapper<>(ClassificationView.class), actor, resource);
    }
    public List<ClassificationView> classificationHistory(UUID actor, UUID resource, int limit, int offset) {
        return jdbc.query("SELECT * FROM public.epms_project_read_classification_history(?, ?, ?, ?)",
                new DataClassRowMapper<>(ClassificationView.class), actor, resource, limit, offset);
    }
}
