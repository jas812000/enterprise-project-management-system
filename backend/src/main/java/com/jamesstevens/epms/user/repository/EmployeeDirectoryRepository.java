package com.jamesstevens.epms.user.repository;

import java.util.UUID;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.jdbc.core.JdbcOperations;
import org.springframework.stereotype.Repository;

/** Uses the restricted, autocommit RBAC datasource for protected employee reads. */
@Repository
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class EmployeeDirectoryRepository {
    private final JdbcOperations jdbc;

    public EmployeeDirectoryRepository(@Qualifier("rbacJdbcTemplate") JdbcOperations jdbc) {
        this.jdbc = jdbc;
    }

    public String directory(UUID actor, String search, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_employee_directory(?, ?, ?, ?)",
                String.class, actor, search, limit, offset);
    }

    public String filtered(UUID actor, String search, int limit, int offset, UUID department, String account) {
        return jdbc.queryForObject("SELECT public.epms_employee_directory_filtered(?,?,?,?,false,?,?)",
                String.class, actor, search, limit, offset, department, account);
    }

    public String archive(UUID actor, String search, int limit, int offset) {
        return jdbc.queryForObject("SELECT public.epms_employee_archive(?, ?, ?, ?)",
                String.class, actor, search, limit, offset);
    }

    public String actionInbox(UUID actor, int offset) {
        return jdbc.queryForObject("SELECT public.epms_employee_action_inbox(?, ?)", String.class, actor, offset);
    }

    public String acknowledgeAction(UUID actor, UUID event) {
        return jdbc.queryForObject("SELECT public.epms_employee_action_ack(?, ?)", String.class, actor, event);
    }

    public String self(UUID actor) {
        return jdbc.queryForObject("SELECT public.epms_employee_self(?)", String.class, actor);
    }
    public String officialOptions(UUID actor) {
        return jdbc.queryForObject("SELECT public.epms_employee_official_options(?)", String.class, actor);
    }

    public String editOfficial(UUID actor, UUID target, String body) {
        return jdbc.queryForObject("SELECT public.epms_employee_official_edit(?, ?, ?)",
                String.class, actor, target, body);
    }
    public String changeDepartment(UUID actor, UUID target, long version, UUID department, String reason) {
        return jdbc.queryForObject("SELECT public.epms_employee_department_change(?, ?, ?, ?, ?)",
                String.class, actor, target, version, department, reason);
    }

    public String changeJob(UUID actor, UUID target, long version, String job, String reason) {
        return jdbc.queryForObject("SELECT public.epms_employee_job_change(?, ?, ?, ?, ?)",
                String.class, actor, target, version, job, reason);
    }

    public String departments(UUID actor) {
        return jdbc.queryForObject("SELECT public.epms_department_directory(?)", String.class, actor);
    }

    public String saveDepartment(UUID actor, UUID target, String body) {
        return jdbc.queryForObject("SELECT public.epms_department_save(?, ?, ?)", String.class, actor, target, body);
    }

    public String personal(UUID actor, UUID target) {
        return jdbc.queryForObject("SELECT public.epms_employee_personal_read(?, ?)", String.class, actor, target);
    }

    public String editPersonal(UUID actor, UUID target, String body) {
        return jdbc.queryForObject("SELECT public.epms_employee_personal_edit(?, ?, ?)",
                String.class, actor, target, body);
    }

    public String changeHr(UUID actor, UUID target, Boolean enabled, String reason) {
        return jdbc.queryForObject("SELECT public.epms_employee_hr_change(?, ?, ?, ?)",
                String.class, actor, target, enabled, reason);
    }

    public String identity(UUID actor, UUID target) {
        return jdbc.queryForObject("SELECT public.epms_employee_identity_read(?, ?)", String.class, actor, target);
    }

    public String editIdentity(UUID actor, UUID target, String body) {
        return jdbc.queryForObject("SELECT public.epms_employee_identity_edit(?, ?, ?)",
                String.class, actor, target, body);
    }

    public String photoAuthorization(UUID actor, UUID target) {
        return jdbc.queryForObject("SELECT public.epms_employee_photo_check(?, ?)", String.class, actor, target);
    }

    public String savePhoto(UUID actor, UUID target, long version, byte[] photo, boolean remove, String failure) {
        return jdbc.queryForObject("SELECT public.epms_employee_photo_save(?, ?, ?, ?, ?, ?)",
                String.class, actor, target, version, photo, remove, failure);
    }

    public String corrections(UUID actor, UUID target, int offset) {
        return jdbc.queryForObject("SELECT public.epms_employee_corrections(?, ?, ?)",
                String.class, actor, target, offset);
    }

    public String submitCorrection(UUID actor, UUID target, String body) {
        return jdbc.queryForObject("SELECT public.epms_employee_correction_submit(?, ?, ?)",
                String.class, actor, target, body);
    }

    public String reviewCorrection(UUID actor, UUID target, UUID requestId, String body) {
        return jdbc.queryForObject("SELECT public.epms_employee_correction_review(?, ?, ?, ?)",
                String.class, actor, target, requestId, body);
    }

    public String correctionDetail(UUID actor, UUID target, UUID requestId) {
        return jdbc.queryForObject("SELECT public.epms_employee_correction_detail(?, ?, ?)",
                String.class, actor, target, requestId);
    }

    public String correctionInbox(UUID actor, int offset) {
        return jdbc.queryForObject("SELECT public.epms_employee_correction_inbox(?, ?)",
                String.class, actor, offset);
    }

    public String acknowledgeCorrection(UUID actor, UUID requestId) {
        return jdbc.queryForObject("SELECT public.epms_employee_correction_ack(?, ?)",
                String.class, actor, requestId);
    }

    public String provisioningAuthority(UUID actor) {
        return jdbc.queryForObject("SELECT public.epms_employee_can_provision(?)", String.class, actor);
    }
}
