# Organizational Profile and settings

Each EPMS instance contains a single organization. The authenticated Organization
screen exposes the existing profile and available settings without exposing creation,
deletion, activation or user-account administration.

- `GET /api/organization`: active authenticated human users can read the profile.
  The server returns current name-edit, description-edit, terminology, calendar-read and calendar-edit
  capabilities. The browser uses these to present controls, not to enforce security.
- `PUT /api/organization`: allows name changes with current SYSTEM_ADMIN and SECURITY_CONFIG_MANAGE,
  ORG_ADMIN, or an active Human Resources Manager departmental appointment.
  Description changes require ORG_ADMIN or an active Human Resources appointment
  (Manager or Generalist). Supply name, description, expected version and a change
  reason; a name change also requires explicit confirmation. Name changes generate
  mandatory critical notifications for active System Administrators, Organization
  Administrators and Cybersecurity personnel.
  Retain uneditable fields unchanged. Unauthorized changes are rejected atomically. The name is required and at most 200 characters. A stale version returns 409.
  No-op updates preserve the version. A successful change updates attribution and
  timestamps and writes immutable history. Unauthorized update attempts by an active
  actor are recorded without recording the proposed payload.
- Project section terminology uses the existing protected `/api/project-governance/sections`
  and terminology update endpoints, including version checks, restore defaults and
  explicit similarity overrides. Current ORG_ADMIN with the applicable permission is required.
- Calendar timezone uses `/api/project-calendar-settings`. An active human user with
  a current active role may read; only current ORG_ADMIN with PROJECT_READ may update.
  The existing timezone command validates the PostgreSQL timezone catalog and records
  a revision, but does not accept an expected revision; concurrent writes can supersede
  one another. Reload before editing. No new calendar authorization is introduced.

All mutations use fresh CSRF tokens and authenticated session cookies. Permissions
are checked at the protected database operation, not inferred from browser identity.
The restricted RBAC runtime may execute the protected profile functions, including
the field-specific authorization implemented by V162, but may not directly write
profile history or the Organization table. The original internal Organization JPA
service is retained; no new public creation or deletion endpoints are introduced.

## Operational section terminology

Project Management coordinates assigned projects and Development Teams. Project
Assurance & Delivery (PAD) coordinates independent Review, Returned and Delivery
Teams. The two functions remain peers under ORG_ADMIN. The configured display names,
manager titles and descriptions do not change functional classifications, permissions,
team relationships, historical references or lifecycle rules. The screen explains these
responsibilities even when an organization uses custom display names. Restoring defaults
resets the name and title but preserves the saved description. Similarity overrides
require an actual conflict and a recorded reason; exact duplicates are not permitted.

## Verification

The frontend uses the existing Vite proxy and shared Fetch client. The disposable
PostgreSQL HTTP integration test exercises profile authorization, version conflicts,
validation, CSRF, attribution and immutable history. See the root README for local
startup and frontend verification commands. User-account administration remains a
separate interface requirement.

The Calendar Settings dropdown lists runtime-supported IANA timezone identifiers,
UTC and any saved identifier, with the UTC offset for the current date. An older
identifier may have an unavailable offset in some browsers. The submitted value is
only the timezone identifier; PostgreSQL still validates it. Daylight saving
changes do not require editing the saved timezone.

The Organizational Profile heading explains the field-specific authority. The
Generalist may edit the description but cannot rename the Organization. An
authorized Manager or Organization Administrator can execute a confirmed rename
directly. The timezone selection initializes from the saved organization setting;
when no setting exists, the dropdown displays its selection prompt rather than
guessing from the browser location.

## Human Resources approval boundaries

Human Resources authority comes from an active departmental appointment, not a job
title or a separately assignable business security role. The internal role
projection is not an appointment mechanism.

| Operation | Generalist | Manager / Organization Administrator |
| --- | --- | --- |
| Routine onboarding and ordinary employee information | Direct within existing protected limits | Direct within existing protected limits |
| Ordinary employee correction | Review another employee's request; no self-review | Review another employee's request; no self-review |
| Work email change | Initiate protected verification for an eligible employee | Initiate protected verification for an eligible employee |
| Employment suspension, separation or reactivation | Submit a request | Execute or independently approve an eligible request |
| Organization description | Direct with reason | Direct with reason |
| Organization name | Denied | Direct with reason and confirmation |
| HR appointment or removal | Denied | Organization Administrator only |

The employment request and decision operations use the protected employment lifecycle.
A request alone does not change employment or account status. Email initiation is
not email confirmation: the employee must complete the protected verification.
Account activation and independent security restrictions are separate concerns.

Organization branding and the account-specific appearance contract are described in [appearance and branding](appearance-and-branding.md). The System Administrator and Organization Administrator manage organization logos; other users see only the clean published image.

## Browser editing and display branding

Organization name, description, terminology, time zone, application name and logo
are presented as saved read-only values with authorized Edit controls. Cancel
does not save. Empty or whitespace-only required names disable Save; existing
reason, confirmation, version and permission rules remain. Application identity
and the current published logo are described in [branding](appearance-and-branding.md).
