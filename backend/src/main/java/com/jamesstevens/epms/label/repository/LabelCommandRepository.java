package com.jamesstevens.epms.label.repository;

import com.jamesstevens.epms.label.dto.LabelCommands;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.stereotype.Repository;

@Repository
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class LabelCommandRepository {
    private static final String CATALOG = "SELECT public.epms_label_catalog(?,?,?,?,?,?,?,?,?,?)";
    private final JdbcOperations jdbc;

    public LabelCommandRepository(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public String list(UUID actor, UUID project) {
        return jdbc.queryForObject(CATALOG, String.class, actor, project, "LIST", null,
                null, null, null, null, null, null);
    }

    public String create(UUID actor, UUID project, LabelCommands.Create request) {
        return jdbc.queryForObject(CATALOG, String.class, actor, project, "CREATE", null, null,
                request.name(), request.description(), request.colorHex(), request.overrideReason(), null);
    }

    public String update(UUID actor, UUID project, UUID label, LabelCommands.Update request) {
        return jdbc.queryForObject(CATALOG, String.class, actor, project, "UPDATE", label, request.version(),
                request.name(), request.description(), request.colorHex(), request.overrideReason(), null);
    }

    public String archive(UUID actor, UUID project, UUID label, LabelCommands.Archive request) {
        return jdbc.queryForObject(CATALOG, String.class, actor, project, "ARCHIVE", label, request.version(),
                null, null, null, null, request.reason());
    }

    public String taskLabels(UUID actor, UUID project, UUID task, String operation, UUID label, Long version) {
        return jdbc.queryForObject("SELECT public.epms_task_label_command(?,?,?,?,?,?)", String.class,
                actor, project, task, operation, label, version);
    }
}
