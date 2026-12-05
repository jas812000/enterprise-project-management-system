package com.jamesstevens.epms.project.dto;

/** Complete terminology replacement, or restoration of the default name and title. */
public record SectionTerminologyChange(long version, String name, String title,
                                       String description, boolean restore,
                                       boolean similarityOverride, String overrideReason) {
    public SectionTerminologyChange(long version, String name, String title, String description, boolean restore) {
        this(version, name, title, description, restore, false, null);
    }
}
