package com.jamesstevens.epms.project.web;

import com.fasterxml.jackson.annotation.JsonAnySetter;

/** Reject undeclared JSON properties on Project commands without echoing untrusted input. */
public interface ProjectStrictRequest {
    @JsonAnySetter
    default void rejectUnknownProperty(String propertyName, Object value) {
        throw new IllegalArgumentException("Unknown Project request property.");
    }
}
