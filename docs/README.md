# EPMS documentation

This index organizes the technical references maintained with EPMS. The
[root README](../README.md) provides project overview and setup guidance.
Historical design notes are identified as such; implemented controllers,
services, migrations and tests remain the authoritative implementation.

## Requirements and domain model

- [Business requirements](business-requirements.md)
- [Domain rules](domain-rules.md)
- [Project backend requirements](phase13-project-backend-requirements.md)

## Database design and operations

- [Logical database design](logical-database-design.md)
- [Database naming conventions](database-naming-conventions.md)
- [Database decision register](database-decision-register.md)
- [Database migration operations](database-migration-operations.md)
- [Project physical design](phase13-project-physical-design.md) — design reference.
- [Migration utility](../tools/database/README.md)

## API and module references

- [Team REST API](team-rest-api.md) — existing endpoint reference, subject to
  reconciliation against the implemented API before the consolidated specification.
- [Team profile command boundary](team-profile-command-boundary.md)
- [Team profile service boundary](team-profile-service-boundary.md)
- [Team operations service boundary](team-operations-service-boundary.md)
- [Team business service acceptance](team-business-service-acceptance.md) — historical reference.
- [Label backend](phase15-label-backend.md) — implementation reference.

## Security and operational behavior

- [RBAC permission matrix](security/rbac-permission-matrix.md)
- [Initial system administrator bootstrap](security/initial-system-admin-bootstrap-operator.md)
- [Team notifications and audit boundary](team-notification-and-audit-boundary.md)
- [Secure ClamAV transport](clamav-secure-transport.md)

## Development and verification

- [Developer rules](developer-rules.md)
- [Quality Gates Framework](../quality/README.md)

Internal release reports, progress trackers, temporary scripts and superseded
milestone notes are maintained outside the repository. Current requirements,
security decisions, API contracts and reproducible procedures remain versioned.

- [OpenAPI working specification](openapi/epms.openapi.json) and [Postman usage](../postman/README.md).
