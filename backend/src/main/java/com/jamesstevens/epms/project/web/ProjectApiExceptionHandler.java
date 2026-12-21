package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.common.exception.ResourceConflictException;
import com.jamesstevens.epms.common.exception.ResourceNotFoundException;
import com.jamesstevens.epms.label.web.LabelCommandController;
import com.jamesstevens.epms.project.service.ProjectServiceSupport;
import com.jamesstevens.epms.organization.web.OrganizationProfileController;
import com.jamesstevens.epms.task.web.TaskCommandController;
import com.jamesstevens.epms.task.web.TaskReportController;
import org.springframework.core.Ordered;
import org.springframework.core.annotation.Order;
import org.springframework.dao.DataAccessException;
import org.springframework.http.HttpStatus;
import org.springframework.http.ProblemDetail;
import org.springframework.http.converter.HttpMessageNotReadableException;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;

/** Fixed public errors; global MVC validation handling remains in place. */
@Order(Ordered.HIGHEST_PRECEDENCE)
@RestControllerAdvice(assignableTypes = {
        ProjectGovernanceController.class,
        ProjectDraftController.class,
        ProjectExternalEvidenceController.class,
        ProjectPadManagementController.class,
        ProjectManagementAlternateController.class,
        ProjectTeamChangeController.class,
        ProjectLifecycleController.class,
        ProjectAssuranceController.class,
        ProjectDeliveryController.class,
        ProjectNotificationController.class,
        ProjectCommunicationController.class,
        OrganizationMessageController.class,
        OrganizationProfileController.class,
        ProjectCalendarSettingsController.class,
        ProjectAttachmentController.class,
        ProjectPortfolioController.class,
        LabelCommandController.class,
        TaskCommandController.class,
        TaskReportController.class
})
public class ProjectApiExceptionHandler {
    @ExceptionHandler({IllegalArgumentException.class, HttpMessageNotReadableException.class})
    public ProblemDetail invalid() {
        return ProblemDetail.forStatusAndDetail(HttpStatus.BAD_REQUEST, "Invalid Project request.");
    }

    @ExceptionHandler(AccessDeniedException.class)
    public ProblemDetail denied() {
        return ProblemDetail.forStatusAndDetail(HttpStatus.FORBIDDEN, "Access to this resource is denied.");
    }

    @ExceptionHandler(ResourceNotFoundException.class)
    public ProblemDetail missing() {
        return ProblemDetail.forStatusAndDetail(HttpStatus.NOT_FOUND, "Governance resource unavailable.");
    }

    @ExceptionHandler(ResourceConflictException.class)
    public ProblemDetail conflict(ResourceConflictException exception) {
        final ProblemDetail problem;
        if (ProjectServiceSupport.PROJECT_NAME_EXISTS.equals(exception.getMessage())) {
            problem = ProblemDetail.forStatusAndDetail(HttpStatus.CONFLICT,
                    "A project with this name already exists. Choose a different Project Name.");
            problem.setProperty("code", ProjectServiceSupport.PROJECT_NAME_EXISTS);
        } else {
            problem = ProblemDetail.forStatusAndDetail(HttpStatus.CONFLICT,
                    "Project operation conflicts with current data.");
        }
        return problem;
    }

    @ExceptionHandler(DataAccessException.class)
    public ProblemDetail unavailable() {
        return ProblemDetail.forStatusAndDetail(HttpStatus.SERVICE_UNAVAILABLE, "Project operation unavailable.");
    }
}
