package com.jamesstevens.epms.project.dto;

import java.util.UUID;

/** Authorized governance read projection. */
public record SectionView(UUID sectionId,
        String operationalFunctionCode,
        String displayName,
        String managerDisplayTitle,
        String description,
        long version) {
}
