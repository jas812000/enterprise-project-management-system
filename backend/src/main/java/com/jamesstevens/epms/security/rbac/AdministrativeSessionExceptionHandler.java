package com.jamesstevens.epms.security.rbac;

import java.sql.SQLException;
import org.springframework.core.Ordered;
import org.springframework.core.annotation.Order;
import org.springframework.dao.DataAccessException;
import org.springframework.http.HttpStatus;
import org.springframework.http.ProblemDetail;
import org.springframework.http.converter.HttpMessageNotReadableException;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;
import org.springframework.web.method.annotation.MethodArgumentTypeMismatchException;

/** Never disclose SQL, credentials or raw exception text to the caller. */
@Order(Ordered.HIGHEST_PRECEDENCE)
@RestControllerAdvice(assignableTypes = AdministrativeSessionController.class)
public class AdministrativeSessionExceptionHandler {

    private static final String SQLSTATE_INSUFFICIENT_PRIVILEGE = "42501";
    private static final String SQLSTATE_INVALID_PARAMETER = "22023";

    @ExceptionHandler({IllegalArgumentException.class, HttpMessageNotReadableException.class,
            MethodArgumentTypeMismatchException.class})
    public ProblemDetail invalid() {
        return ProblemDetail.forStatusAndDetail(HttpStatus.BAD_REQUEST, "Invalid session administration request.");
    }

    @ExceptionHandler(AccessDeniedException.class)
    public ProblemDetail denied() {
        return ProblemDetail.forStatusAndDetail(HttpStatus.FORBIDDEN, "Session administration denied.");
    }

    @ExceptionHandler(DataAccessException.class)
    public ProblemDetail database(DataAccessException exception) {
        Throwable cause = exception.getMostSpecificCause();

        ProblemDetail response = ProblemDetail.forStatusAndDetail(
                HttpStatus.SERVICE_UNAVAILABLE,
                "Session administration unavailable.");

        if (cause instanceof SQLException sql) {
            if (SQLSTATE_INSUFFICIENT_PRIVILEGE.equals(sql.getSQLState())) {
                response = denied();
            } else if (SQLSTATE_INVALID_PARAMETER.equals(sql.getSQLState())) {
                response = invalid();
            }
        }

        return response;
    }
}
