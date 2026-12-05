package com.jamesstevens.epms.project.web;

import com.jamesstevens.epms.project.dto.ProjectWorkflowCommands;
import com.jamesstevens.epms.project.service.ProjectLifecycleService;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import java.time.LocalDate;
import java.time.OffsetDateTime;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.UUID;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.MediaType;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping(value = "/api/projects/{id}", produces = MediaType.APPLICATION_JSON_VALUE)
@ConditionalOnProperty(name = "epms.rbac.enabled", havingValue = "true")
public class ProjectDeliveryController {
    private static final String READ = "READ";
    private static final String PROJECT_ID = "id";
    private static final Set<String> DELIVERY_ACTIONS = Set.of("ASSIGN", "TRAIN", "TRAIN_ACK", "HANDOVER",
            "HANDOVER_ACK", "VERIFY_CRITERION", "ACCEPT_CRITERION", "REJECT_CRITERION", "RECORD_EXTERNAL",
            "APPROVE_EXTERNAL", "REJECT_EXTERNAL", "DELIVER", "AAR_RECORD", "AAR_VERIFY", "COMPLETE");
    private static final Set<String> CALENDAR_ACTIONS = Set.of("SCHEDULE", "CANCEL");

    private final ProjectLifecycleService service;

    public ProjectDeliveryController(ProjectLifecycleService service) {
        this.service = service;
    }

    public record DeliveryRequest(@NotNull @Min(0) Long version, UUID participationId, UUID criterionId,
                                  @Min(1) Long criterionRevision, UUID referenceId,
                                  @NotBlank @Size(max = 500) String reason, @Size(max = 500) String evidence,
                                  @Size(max = 200) String externalRecipient,
                                  @Size(max = 100) List<@NotNull UUID> attendees) implements ProjectStrictRequest {
        public DeliveryRequest {
            if (attendees != null) {
                attendees = List.copyOf(attendees);
            }
        }

        @Override
        public List<UUID> attendees() {
            return attendees == null ? List.of() : List.copyOf(attendees);
        }

        private ProjectWorkflowCommands.Delivery command() {
            return new ProjectWorkflowCommands.Delivery(version, participationId, criterionId, criterionRevision,
                    referenceId, reason, evidence, externalRecipient, attendees);
        }
    }

    public record CalendarRequest(@NotNull @Min(0) Long version, UUID itemId, @Size(max = 40) String kind,
                                  @Size(max = 200) String title, LocalDate scheduledOn,
                                  @NotBlank @Size(max = 500) String reason, OffsetDateTime scheduledAt,
                                  @Size(max = 5) List<@NotNull @Min(1) Integer> reminderMinutes)
            implements ProjectStrictRequest {
        public CalendarRequest {
            if (reminderMinutes != null) {
                reminderMinutes = List.copyOf(reminderMinutes);
            }
        }

        @Override
        public List<Integer> reminderMinutes() {
            return reminderMinutes == null ? List.of() : List.copyOf(reminderMinutes);
        }

        public CalendarRequest(Long version, UUID itemId, String kind, String title,
                               LocalDate scheduledOn, String reason) {
            this(version, itemId, kind, title, scheduledOn, reason, null, null);
        }

        private ProjectWorkflowCommands.CalendarEntry command() {
            String offsets = reminderMinutes == null ? null
                    : String.join(",", reminderMinutes.stream().map(String::valueOf).toList());
            return new ProjectWorkflowCommands.CalendarEntry(version, itemId, kind, title, scheduledOn, reason,
                    scheduledAt, offsets);
        }
    }

    @GetMapping("/delivery")
    public String readDelivery(@PathVariable(PROJECT_ID) UUID project) {
        return service.delivery(project, READ,
                new ProjectWorkflowCommands.Delivery(null, null, null, null, null, null, null, null, null));
    }

    @PostMapping("/delivery/{action}")
    public String delivery(@PathVariable(PROJECT_ID) UUID project, @PathVariable("action") String action,
                           @Valid @RequestBody DeliveryRequest request) {
        return service.delivery(project, operation(action, DELIVERY_ACTIONS), request.command());
    }

    @GetMapping("/calendar")
    public String readCalendar(@PathVariable(PROJECT_ID) UUID project) {
        return service.calendar(project, READ,
                new ProjectWorkflowCommands.CalendarEntry(null, null, null, null, null, null));
    }

    @PostMapping("/calendar/{action}")
    public String calendar(@PathVariable(PROJECT_ID) UUID project, @PathVariable("action") String action,
                           @Valid @RequestBody CalendarRequest request) {
        return service.calendar(project, operation(action, CALENDAR_ACTIONS), request.command());
    }

    private static String operation(String action, Set<String> allowed) {
        String value = action.toUpperCase(Locale.ROOT);
        if (!allowed.contains(value)) {
            throw new IllegalArgumentException("Invalid delivery or calendar action");
        }
        return value;
    }
}
