package com.jamesstevens.epms.project.dto;

import java.time.OffsetDateTime;
import java.util.UUID;

/** Restricted security metadata; never includes rejected request payloads. */
public record GovernanceDenialView(UUID eventId, UUID actorUserId, String operation, OffsetDateTime occurredAt) { }
