# EPMS documentation

This index organizes the technical references maintained with EPMS. The
[root README](../README.md) provides project overview and setup guidance.
Historical design notes are identified as such; implemented controllers,
services, migrations and tests remain the authoritative implementation.

## Requirements and domain model

- [Business requirements](business-requirements.md)
- [Domain rules](domain-rules.md)
- [Project backend requirements](project-backend-requirements.md)

## Database design and operations

- [Logical database design](logical-database-design.md)
- [Database naming conventions](database-naming-conventions.md)
- [Database decision register](database-decision-register.md)
- [Database migration operations](database-migration-operations.md)
- [Project physical design](project-physical-design.md) — design reference.
- [Migration utility](../tools/database/README.md)

## API and module references

- [Organization profile and settings](organization-profile.md) — profile permissions, concurrency and settings contracts.

- [Team REST API](team-rest-api.md) — historical endpoint reference with current V172 scope guidance; see OpenAPI for the consolidated route reference.
- [Team profile command boundary](team-profile-command-boundary.md)
- [Team profile service boundary](team-profile-service-boundary.md)
- [Team operations service boundary](team-operations-service-boundary.md)
- [Team business service acceptance](team-business-service-acceptance.md) — historical reference.
- [Label backend](label-backend.md) — implementation reference.

## Security and operational behavior

- [Password recovery and transactional email](security/password-recovery.md) — protected core, transport configuration and activation restrictions.

- [Emergency recovery policy](security/emergency-recovery.md) — operational prerequisites and escalation.
- [RBAC permission matrix](security/rbac-permission-matrix.md)
- [Initial system administrator bootstrap](security/initial-system-admin-bootstrap-operator.md)
- [Team notifications and audit boundary](team-notification-and-audit-boundary.md)
- [Secure ClamAV transport](clamav-secure-transport.md)

## Development and verification

- [Local Docker container operation](../docker/container/README.md) — independent installation, private configuration, migration, bootstrap, recovery and lifecycle.
- [Backend development](../backend/README.md)
- [Frontend development](../frontend/README.md)
- [Developer rules](developer-rules.md)
- [Quality Gates Framework](../quality/README.md)

Internal release reports, progress trackers, temporary scripts and superseded
milestone notes are maintained outside the repository. Current requirements,
security decisions, API contracts and reproducible procedures remain versioned.

- [OpenAPI working specification](openapi/epms.openapi.json) and [Postman usage](../postman/README.md).

- [Account appearance and organizational branding](appearance-and-branding.md) — protected settings, logo validation and scanning contracts.

- [Branding and Appearance Standard](frontend/branding-and-appearance.md)

- [Employee security restrictions](security/employee-security-restrictions.md) — departmental appointments, account restrictions and personnel boundaries.

- [Project workspaces](../frontend/README.md#project-workspaces) — browser workflows and protected API integration.

- [Task workspace and browser session contracts](frontend/task-workspace.md) — Phase 23 protected task workspace, reviewer history, notification attention and session policy (V178–V180).

- [Dashboard and project visibility](frontend/dashboard-and-visibility.md) — Phase 24 dashboards, Viewer and external Stakeholder scope, V181–V188.
- [Auditing work queue — proposed extension](audit-case-workflow-design.md) — future case workflow, separate from implemented security event history.

- [Browser verification, messages and report exports](frontend/verification-messaging-and-reports.md) — current frontend regression, calendar, scoped messaging, report presentation and V189–V192.
