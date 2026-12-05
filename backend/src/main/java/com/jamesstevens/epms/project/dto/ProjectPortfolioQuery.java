package com.jamesstevens.epms.project.dto;

import java.time.LocalDate;
import java.util.UUID;
import org.springframework.format.annotation.DateTimeFormat;
import org.springframework.web.bind.annotation.BindParam;

public record ProjectPortfolioQuery(String query, String status,
                                    @DateTimeFormat(iso = DateTimeFormat.ISO.DATE) LocalDate from,
                                    @BindParam("to")
                                    @DateTimeFormat(iso = DateTimeFormat.ISO.DATE) LocalDate endDate,
                                    UUID teamId, String sort, Integer limit, Integer offset) {
    private static final Integer DEFAULT_LIMIT = 50;
    private static final Integer DEFAULT_OFFSET = 0;

    public ProjectPortfolioQuery {
        sort = sort == null ? "NAME" : sort;
        limit = limit == null ? DEFAULT_LIMIT : limit;
        offset = offset == null ? DEFAULT_OFFSET : offset;
    }
}
