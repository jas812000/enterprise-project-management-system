# EPMS backend

The Spring Boot backend implements the single-organization EPMS application: organization settings and branding, users, authentication, scoped RBAC, Team, Project, Task and Label operations, collaboration, attachment scanning, calendar, reporting and exports. The React frontend consumes the REST API; not every backend workflow has a dedicated browser screen.

## Prerequisites

- Java 25, the Maven Wrapper and PostgreSQL 18.
- Docker for Testcontainers and the local ClamAV and Mailpit services when needed.
- The private runtime environment containing the existing application and RBAC database credentials and independent authentication HMAC secrets. Never commit credentials.

Dependency versions are authoritative in [pom.xml](pom.xml). Runtime configuration is in [application.properties](src/main/resources/application.properties).

## Database and startup

Follow the [root README](../README.md) for daily database and ClamAV startup and shutdown. Apply reviewed database migrations separately using the [migration operator](../tools/database/README.md). Flyway is disabled in the web runtime, and Hibernate validates the schema. Runtime roles must not have migration or database administrator privileges.

From the EPMS repository root, after PostgreSQL is ready and reviewed migrations are applied:

```sh
cd backend
source ~/.config/epms/env
env -u EPMS_FLYWAY_URL -u EPMS_FLYWAY_USERNAME -u EPMS_FLYWAY_PASSWORD EPMS_RBAC_ENABLED=true ./mvnw spring-boot:run
```

The host-development backend listens at `http://127.0.0.1:8080`. Start the
[frontend](../frontend/README.md) separately. Stop it with Control+C. Do not
bootstrap an initialized database or modify stored credentials directly.

## Containerized backend

The [Dockerfile](Dockerfile) builds the Java 25 application using the committed
Maven wrapper in a JDK stage, then copies the runnable JAR into a JRE stage.
The [container profile](src/main/resources/application-container.properties)
uses the isolated Compose PostgreSQL database, read-only secret files,
restricted runtime identities and private scanner/database/mail networks.
The backend is not host-published; NGINX forwards browser API requests to it.
Its management health endpoint is restricted to container loopback.

Use the [local container operator](../docker/container/README.md) from the
repository root for build, initialization and startup. Flyway remains disabled
in the runtime; the container migration operator uses the separate isolated
database on port 15432. Do not supply the shared private environment or reuse
its passwords for the containerized installation.

## Source layout

- `src/main/java/com/jamesstevens/epms/` — domain entities, repositories, services, controllers and security configuration, grouped by responsibility.
- `src/main/resources/` — application configuration and immutable versioned Flyway migrations.
- `src/test/` — unit, integration, HTTP/security and database-boundary tests.

## Verification

From `backend/`, with Java 25 and Docker available:

```sh
./mvnw verify
```

Testcontainers uses disposable databases, not the persistent EPMS database. Live ClamAV and datasource identity tests are opt-in; follow the [root README](../README.md#backend-verification) for prerequisites and commands. From the repository root, run `sh quality/Local_Scans/run-local-checks.sh` for local Quality Gates. Hosted checks remain required before merging.

## API and security references

- [OpenAPI specification](../docs/openapi/epms.openapi.json) and [Postman](../postman/README.md): routes and safe disposable-fixture verification.
- [RBAC permission matrix](../docs/security/rbac-permission-matrix.md): scoped authority and protected operations.
- [Password recovery and email](../docs/security/password-recovery.md): ordinary email reset, assisted recovery, feature switches and transport.
- [Emergency recovery](../docs/security/emergency-recovery.md): operational readiness and escalation.
- [Secure ClamAV transport](../docs/clamav-secure-transport.md): authenticated TLS and fail-closed scanning.

`HELP.md`, if present, is generated Spring tooling guidance, not the EPMS operational reference.

## Organizational and personnel services

EPMS provides employee directory and onboarding, department and job assignment, employment administration, security restrictions, employee notifications, and scoped Team workspaces. The six permanent departments have stable identities; department membership is separate from a job appointment. Team membership and Project participation are reusable relationships, not implicit global privileges. V170 defines the permanent catalog; V171 separates department and job assignment and protects assistant proposals; V172 protects scoped Team management and reusable Project relationships. Apply migrations only through the migration operator. Project Management Assistants may read assigned Projects and prepare draft proposals; effective Project Manager review is required before a proposal changes the draft.

## Project workspaces

The Projects landing page provides scoped discovery and project creation. Project setup includes appointments, team allocation, schedule, acceptance criteria, recipient designation, readiness and finalization. Assigned Project Management Assistants use a separate directory and proposal workflow. Lifecycle, reviews, delivery, blockers, attachments, communications, inbox, calendar, reporting and governance use protected server operations. Capability flags control presentation, not authorization. The server rechecks resource scope and current authority; versioned commands require the current version. Criterion withdrawal retains historical decisions and evidence. Attachment download remains subject to clean scanning and access checks.

The protected workspace operations and criterion withdrawal are supplied by migrations V173–V177. Apply through the existing migration utility; application startup does not apply migrations. See the [API specification](../docs/openapi/epms.openapi.json).

## Task workspace and browser sessions

Phase 23 extends the protected task board and history endpoints, integrates operator recovery and reviewer access history, and supplies browser inactivity policy/activity and project notification unread-count endpoints. V178 establishes audited organization inactivity policy and explicit browser activity, and projects task history fields according to actor scope. V179 adds task recovery board classifications, corrective deficiency discovery and the recipient-scoped unread count. V180 exposes paginated reviewer delegation history and the scoped reviewer-management capability. No new direct runtime table privileges are introduced for the reviewer history.

The database remains the authority for current eligibility, task lifecycle, dependencies, version checks and scope. Session limits are enforced by the servlet and protected persistent session checks. Review access history is separate from Task workflow history and is restricted to effective Project Managers and eligible leads for current development participations. See the [Task workspace and browser session contracts](../docs/frontend/task-workspace.md) and [OpenAPI](../docs/openapi/epms.openapi.json).

## Dashboard and project visibility (V181–V188)

Protected functions provide role-specific task, project, personnel and security summaries and current authorization checks. Internal Viewer access is explicitly assigned to finalized projects; external Stakeholders use a separate account type, role, directory and protected assignment workflow. V187 establishes dormant external enrollment and V188 enables scoped access, recovery and security restriction parity. Do not grant application roles direct access to assignment or evidence tables. See [Dashboard and project visibility](../docs/frontend/dashboard-and-visibility.md) and [OpenAPI](../docs/openapi/epms.openapi.json).

## Messaging, shared branding and native reports (V189–V192)

V189 adds protected organization inbox/Sent/Archived projections, recipient search
and unread count, including scoped external contacts. V190 protects explicit reply
audiences and prevents disclosure of invisible message history. V191 adds versioned
application-name management; V192 adds minimal published branding for eligible
accounts without granting management access. Report PDF/XLSX uses the current
approved logo and names after protected report authorization. See
[Browser verification, messages and report exports](../docs/frontend/verification-messaging-and-reports.md)
and [branding contracts](../docs/appearance-and-branding.md). The accepted
local schema is V193; the migration operator remains separate from startup.
V193 corrects the protected initial-access predicate owner and four foundational
application SELECT privileges while keeping the internal helper private. No
new direct write permissions are introduced.
