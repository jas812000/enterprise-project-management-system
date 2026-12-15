package com.jamesstevens.epms.user.web;

import java.sql.SQLException;
import org.springframework.core.annotation.Order;
import org.springframework.dao.DataAccessException;
import org.springframework.http.HttpStatus;
import org.springframework.http.ProblemDetail;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;

/** Sanitizes employee read failures; never logs request or database parameter values. */
@Order(0)
@RestControllerAdvice(assignableTypes = {EmployeeDirectoryController.class, EmployeeOnboardingController.class,
        EmployeeLifecycleController.class})
public class EmployeeDirectoryExceptionHandler {
    private static final String SQLSTATE_INSUFFICIENT_PRIVILEGE = "42501";
    private static final String SQLSTATE_INVALID_PARAMETER = "22023";
    private static final String SQLSTATE_UNIQUE_VIOLATION = "23505";

    @ExceptionHandler(IllegalArgumentException.class)
    public ResponseEntity<ProblemDetail> invalid() {
        return problem(HttpStatus.BAD_REQUEST);
    }

    @ExceptionHandler(AccessDeniedException.class)
    public ResponseEntity<ProblemDetail> forbidden() {
        return problem(HttpStatus.FORBIDDEN);
    }

    @ExceptionHandler(DataAccessException.class)
    public ResponseEntity<ProblemDetail> database(DataAccessException failure) {
        Throwable cause = failure;
        HttpStatus status = HttpStatus.SERVICE_UNAVAILABLE;
        while (cause != null) {
            if (cause instanceof SQLException sql) {
                String state = sql.getSQLState();
                if (SQLSTATE_INSUFFICIENT_PRIVILEGE.equals(state)) {
                    status = HttpStatus.FORBIDDEN;
                    break;
                }
                if (SQLSTATE_INVALID_PARAMETER.equals(state)) {
                    status = HttpStatus.BAD_REQUEST;
                    break;
                }
                if (SQLSTATE_UNIQUE_VIOLATION.equals(state)) {
                    status = HttpStatus.CONFLICT;
                    break;
                }
            }
            cause = cause.getCause();
        }
        return problem(status);
    }

    private static ResponseEntity<ProblemDetail> problem(HttpStatus status) {
        return ResponseEntity.status(status).body(ProblemDetail.forStatusAndDetail(status,
                "Employee request could not be completed."));
    }
}
