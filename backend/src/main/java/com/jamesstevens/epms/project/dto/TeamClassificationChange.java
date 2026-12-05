package com.jamesstevens.epms.project.dto;

import java.util.UUID;

/** Version -1 identifies a Team without a current classification. */
public record TeamClassificationChange(UUID sectionId, String function, long version, String reason) {
}
