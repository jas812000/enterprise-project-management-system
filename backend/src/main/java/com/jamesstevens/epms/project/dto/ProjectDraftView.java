package com.jamesstevens.epms.project.dto;

import java.time.LocalDate;
import java.util.UUID;

public record ProjectDraftView(UUID projectId, String name, String description,
                               LocalDate startDate, LocalDate endDate, Long version, Boolean isArchived) { }
