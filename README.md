# Enterprise Project Management System

![EPMS A1 Structured E](frontend/src/assets/epms-a1-light.png)

The Enterprise Project Management System (EPMS) is an organization-based project management application being developed as a portfolio-quality full-stack system using modern enterprise Java technologies.

EPMS is a single-organization application: each deployed instance serves one organization. Organization, user, security, Team, Project, Task and Label backend capabilities are implemented. The React frontend provides session authentication, password recovery, Organization settings, account appearance preferences, employee and department administration, and scoped Team workspaces. Scoped Project browser workflows are implemented. The scoped Task browser workspace supports task boards, lifecycle, dependencies, assignment recovery and reviewer administration. Dedicated Label administration and production deployment remain in development.

## Technology Stack

The following technologies support the implemented application and its development
workflow. Planned technologies are listed separately; they are not claims of
completed functionality.

### Backend development

| Technology | Purpose in EPMS |
| --- | --- |
| Java 25 LTS | Primary backend language for typed domain models, business services and secure application logic. |
| Spring Boot (see `backend/pom.xml`) | Application framework providing configuration, dependency injection and REST service infrastructure. |
| Spring MVC | HTTP request routing, REST controllers and response handling. |
| Spring Security | Authentication, session protection, CSRF protection and scoped authorization. |
| Jakarta Bean Validation / Hibernate Validator | Validates incoming request data before business operations. |
| Jackson | Serializes and deserializes JSON API messages. |
| Spring Boot Actuator | Provides application health and operational endpoints. |
| Maven and Maven Wrapper | Manage dependencies, compile Java, execute tests and package the application with a reproducible build entry point. |

### Database and persistence

| Technology | Purpose in EPMS |
| --- | --- |
| PostgreSQL 18 | Persistent relational database for application data, integrity constraints, transactions and protected SQL operations. |
| Spring Data JPA | Repository abstraction for entity-based persistence. |
| Hibernate ORM | Maps Java entities to relational tables and validates the mapped schema. |
| PostgreSQL JDBC driver | Connects Java services to PostgreSQL, including protected database operations. |
| HikariCP | Manages database connection pools, including separated restricted datasources. |
| Flyway | Maintains versioned SQL migrations and validates their checksums. Migrations run independently of the web application under a dedicated database identity. |
| Python 3 | Supports database administration, migration management, development automation and quality reporting. |

### Security and document processing

| Technology | Purpose in EPMS |
| --- | --- |
| ClamAV | Open-source antivirus engine that scans uploaded Project, Task and calendar event attachments, and organization logos, for malware. |
| Stunnel | Provides the authenticated TLS endpoint for encrypted attachment transfers between EPMS and the local ClamAV environment. |
| Bouncy Castle | Cryptographic provider used by Spring Security's Argon2 password hashing implementation. |
| Apache POI | Produces native Microsoft Excel (.xlsx) report exports. |
| Apache PDFBox | Produces native PDF report exports. |

#### ClamAV — antivirus and malware detection

ClamAV reduces the risk of distributing malicious files through EPMS. Uploaded
attachments enter quarantine before scanning; authorized download access requires
a clean scan result and the applicable access permissions.

- **Implementation:** ClamAV runs in a dedicated Docker Compose environment (image
  `clamav/clamav:1.5`). Stunnel terminates authenticated TLS at `127.0.0.1:3311`
  and forwards requests on the dedicated Docker network. The raw clamd port
  is not published to the host. Java trusts only the configured local scanner
  certificate and verifies the endpoint identity before sending attachment bytes.
  See [Secure ClamAV operation](docs/clamav-secure-transport.md).
- **Database security:** The attachment scanning worker uses a separate restricted
  database identity, `epms_attachment_scanner`. It does not require database
  administrator privileges. Automated scanning is opt-in through private runtime
  configuration; starting the container alone does not enable the worker.
- **Clean result:** The attachment may become available to authorized users.
- **Infected result:** Download access remains blocked.
- **Error or unavailable scanner:** EPMS fails closed; the attachment remains
  quarantined rather than being treated as clean.
- **Maintenance:** FreshClam updates malware signatures automatically. Scanner
  readiness must be confirmed after startup or initialization.

Malware scanning reduces risk but does not guarantee that a file is harmless.
See [Daily Development Procedures](#daily-development-procedures) for startup,
shutdown and status checks, and [Live attachment malware scanning](#live-attachment-malware-scanning)
for acceptance testing and troubleshooting.

### Automated testing

| Technology | Purpose in EPMS |
| --- | --- |
| JUnit Jupiter | Executes automated unit and integration tests, including negative and boundary cases. |
| Mockito | Substitutes or observes dependencies to verify isolated service behavior. |
| Spring Boot Test / MockMvc | Verifies application contexts, HTTP request handling and security boundaries. |
| Testcontainers | Creates disposable PostgreSQL instances for realistic integration and migration tests without modifying the persistent EPMS database. |
| Maven Surefire | Executes the backend test suite and produces test reports. |
| Docker Desktop | Provides the local container runtime for Testcontainers, malware scanning and the independent full EPMS installation. |

### Quality assurance and continuous integration

The [Quality Gates Framework](quality/README.md) coordinates automated static
analysis, security scanning and reports. Local checks are advisory; the required
GitHub Actions quality gate enforces the pull request policy. The configured
scope and enforcement rules differ between local and CI execution.

Semgrep and Pylint findings at normalized medium severity or above fail the CI
quality gate, including native warning messages. Low and informational
findings remain non-blocking under these severity rules; scanner execution
failures remain subject to the existing fail-closed policy. Local checks
remain advisory. GitHub branch protection requires successful quality
gate and backend verification checks before merging into `main`.

The separate **Backend Verification** GitHub Actions workflow runs Maven
`clean verify` with Java 25, isolated PostgreSQL Testcontainers and the
existing authenticated ClamAV service. It runs on pull requests to `main`
and pushes to `main`, with no production database credentials. The live
scanner tests are enabled; the local-only live datasource identity audit
is intentionally excluded. Test failures, missing reports and unexpected
skips fail the backend check. Both `quality-gate` and `backend-verify`
are mandatory GitHub Actions status checks on `main`.

Branch protection requires pull requests and up-to-date branches,
prohibits administrator bypass, and prevents force pushes and deletion
of `main`. Controlled acceptance testing verified that medium-severity
quality findings and backend test failures independently block merges.

| Tool | Purpose | Local status |
| --- | --- | --- |
| TruffleHog | Detects potentially exposed credentials and secrets. | Enabled |
| Gitleaks | Detects secret patterns in source and Git history. | Enabled |
| Checkstyle | Checks Java coding conventions against configured rules. | Enabled |
| PMD | Identifies problematic Java source patterns and maintainability issues. | Enabled |
| SpotBugs | Analyzes compiled Java bytecode for potential defects. | Enabled |
| Pylint | Analyzes Python code for quality and maintainability issues. | Enabled |
| Bandit | Identifies common Python security weaknesses. | Enabled |
| Trivy | Detects known dependency vulnerabilities and other configured security findings. | Enabled |
| HTMLHint | Checks HTML source against configured rules. | Enabled |
| Stylelint | Checks CSS and related stylesheets against configured rules. | Enabled |

GitHub Actions automates CI validation and pull request checks. Git and GitHub
provide version control, feature branches and reviewed pull requests. For exact
scanner configuration and execution instructions, see the Quality Gates
documentation rather than assuming that every scanner runs in both environments.

### API documentation and verification

| Technology | Purpose in EPMS |
| --- | --- |
| OpenAPI 3.1.1 | Static, machine-readable API description of 273 explicit operations. |
| Postman Collection v2.1 | Saved reference requests and isolated authentication and business workflows. |
| OpenAPI Spec Validator 0.9.0 | Development-only formal specification validation in an isolated Python environment. |
| Postman CLI 1.97.3 | Development-only execution of actual HTTP requests and assertions. |

- [OpenAPI specification](docs/openapi/epms.openapi.json)
- [Postman collection](postman/EPMS.postman_collection.json)
- [Sanitized environment template](postman/EPMS.local.postman_environment.json)
- [Postman usage and isolation instructions](postman/README.md)

The automated workflows use a temporary Spring Boot HTTP server and disposable
PostgreSQL test data, not the persistent development database. Never populate
shared collection or environment files with real credentials. The API uses
session authentication and CSRF protection, not JWT bearer authentication.
The specification documents 273 operations, retaining prior source-specific review evidence and identifying additional Project workspace references. The specification
retains operation-level `x-verification-pending` limitations and classifies
them in `x-verification-scope`; these include additional source/branch detail
that was not exhaustively reviewed and runtime variants not independently
executed. The `x-contract-source-index` is source navigation, not an exhaustive
permission matrix. Representative runtime verification is not exhaustive.
The reconciliation corrects identified contract discrepancies without
changing production application code. Independent execution of newly added reference requests is not claimed.
Mandatory pull request CI checks remain required before merge.

### Frontend development

| Technology | Purpose in EPMS |
| --- | --- |
| React 19 and TypeScript | Typed components, state and business screens. |
| Node.js 24, npm and Vite | Reproducible frontend dependencies, development server and production build. |
| React Router | Application navigation and protected workspace routes. |
| Native CSS and Fetch | Responsive styling and same-origin API integration. |
| Vitest, React Testing Library and jsdom | Component, behavior and integration-contract tests. |
| ESLint | TypeScript and React source checks. |

### Local application containerization

| Technology | Purpose in EPMS |
| --- | --- |
| Docker and Docker Compose | Build and coordinate a separate six-service local EPMS installation with its own database, networking, secrets and volumes. |
| NGINX | Serves the compiled React application and proxies same-origin API requests to the private Spring Boot service. |
| Eclipse Temurin | Java 25 JDK build and JRE runtime images for the backend. |
| Mailpit | Captures synthetic password recovery email inside the local development environment; no delivery to external recipients. |

The [container operation guide](docker/container/README.md) documents first-time
setup, runtime boundaries, optional password recovery and safe shutdown.

### Planned technologies and integrations

| Technology | Intended purpose |
| --- | --- |
| Kubernetes | Container orchestration and deployment management for production deployment. |

The full local Docker Compose installation has been implemented and verified.
Production deployment and Kubernetes orchestration remain planned work.

## Application capabilities and limitations

The backend implements organization and user persistence, authentication and scoped RBAC, Team leadership and lifecycle, Project and Task workflows, labels, collaboration, attachments, notifications, calendar data, time tracking, reporting and exports. The browser interface currently supports Sign In, password changes, account recovery, Organization profile, terminology, calendar settings, branding and appearance preferences. Employee and department administration, scoped Team management and personal notifications are also available in the browser. Project browser workspaces include discovery, setup, lifecycle, collaboration, calendar, reporting and governance. The Task workspace supports scoped board/list discovery, team grouping, task definition, assignment, lifecycle, dependencies, reviewer management and protected chronological history. Session inactivity settings and actionable notification counts are integrated with the browser. Dedicated Label administration, Task time-entry and other specialized Task operations remain API-backed.

Recovery is disabled by default. Ordinary email recovery and two-person face-to-face assistance are implemented, including sole-System-Administrator recovery by two eligible Cybersecurity officers. Production activation requires verified staffing, SMTP/TLS and emergency operational readiness. See [password recovery](docs/security/password-recovery.md) and [emergency recovery](docs/security/emergency-recovery.md).

Use the independent migration operator before starting the backend. Local tests, API checks and Quality Gates supplement the required hosted checks; they do not establish complete endpoint coverage or production readiness.

## Repository Structure

- [`backend/`](backend/README.md) — Spring Boot backend application
- [`frontend/`](frontend/README.md) — React frontend application
- `database/` — Database-related scripts and resources
- `docs/` — Project documentation
- `tools/database/` — Independent Flyway operator, migration prerequisites and tests
- `quality/` — EPMS installation of the portable Quality Gates Framework
- `diagrams/` — Editable diagrams and exported images
- [`docker/container/`](docker/container/README.md) — independent local application operator and operating guide
- `compose.yaml` — six-service local EPMS Compose definition
- `docker/clamav/` and `docker/mailpit/` — separate host-development services
- `kubernetes/` — Kubernetes configuration
- `postman/` — Postman API collections
- `.github/` — GitHub configuration and workflows

## Run EPMS with Docker locally

The existing host development workflow below remains supported. The containerized
installation is independent and can run alongside it; it uses a different
database, configuration, service names and browser origin.

| Component | Host development | Independent container installation |
| --- | --- | --- |
| Browser | http://127.0.0.1:5173 | http://localhost:8088 |
| Backend | http://127.0.0.1:8080 | Private; NGINX proxies API requests |
| PostgreSQL | 127.0.0.1:5432 | 127.0.0.1:15432 (operator only) |
| ClamAV TLS | 127.0.0.1:3311 | Private scanner-tls service |
| Mailpit UI | http://127.0.0.1:8025, when started | http://127.0.0.1:18025 |

From the repository root, with Docker Desktop running, perform first-time setup
using the [container operation guide](docker/container/README.md). It explains
independent credentials, migration backups, explicit initial organization and
administrator bootstrap. Do not source the shared environment for container
operations. For an already initialized installation:

```sh
python3 docker/container/manage.py up
python3 docker/container/manage.py status
```

Open http://localhost:8088. Stop only this Compose project with:

```sh
python3 docker/container/manage.py stop
```

The named database and malware signature volumes and private configuration are
retained. Rebuild images after reviewed application source changes; use the
container operator for migrations, not ad hoc grants or automatic startup
migration. Do not remove volumes to troubleshoot a retained installation.

Use the same browser profile for one account at a time. Separate browser
profiles or browsers allow independent role-based acceptance test sessions.

This is a local development installation, not an internet-facing deployment.
The three published host ports bind to loopback; the backend and scanner
endpoints are private. Production proxy identity, HTTPS, external mail,
secret management, operational backups and orchestration require separate
deployment design and verification.

## Daily Development Procedures

The iMac and MacBook Pro use the same EPMS source code on DevDrive
and the same PostgreSQL database on the encrypted DevDatabase volume.

### Starting the Workday

1. Connect the external SSD and unlock DevDatabase if prompted.
2. Start Docker Desktop and wait until Docker is running.
3. Start the shared PostgreSQL database:

   ```zsh
   python3 /Volumes/DevDatabase/database.py start
   ```

4. Start the secure ClamAV and stunnel services from the repository root:

   ```sh
   EPMS_SCANNER_UID="$(id -u)" EPMS_SCANNER_GID="$(id -g)" docker compose -f docker/clamav/compose.yaml up -d
   ```

5. Confirm PostgreSQL is running and the expected Flyway version is reported:

   ```zsh
   python3 /Volumes/DevDatabase/database.py status
   ```

6. Verify ClamAV readiness:

   ```sh
   docker inspect --format '{{.State.Health.Status}}' epms-clamav-secure
   python3 docker/clamav/probe.py
   ```

   Expect `healthy` and `PASS: authenticated TLS PONG`. If the scanner is initializing or updating its
   signatures, repeat the readiness check before attachment scanning or live tests.
   See [Live attachment malware scanning](#live-attachment-malware-scanning)
   for troubleshooting.
7. Open IntelliJ and begin development.

### Starting the Spring Boot backend

Run from the backend directory after PostgreSQL has started and all reviewed
migrations have been applied separately. For the shared macOS installation:

```zsh
cd /Volumes/DevDrive/code/web/fullstack/epms/backend
pwd
source ~/.config/epms/env
env -u EPMS_FLYWAY_URL -u EPMS_FLYWAY_USERNAME -u EPMS_FLYWAY_PASSWORD \
    EPMS_RBAC_ENABLED=true ./mvnw spring-boot:run
```

Stop Spring Boot with Control+C. The local endpoint is `http://127.0.0.1:8080`.
Other installations must use their equivalent backend directory and private
runtime configuration.

Required runtime configuration:

- Application database: `EPMS_DB_USERNAME` (`epms_app`) and `EPMS_DB_PASSWORD`.
- Restricted RBAC database: existing RBAC JDBC URL, `EPMS_RBAC_USERNAME`
  (`epms_rbac_runtime`) and `EPMS_RBAC_PASSWORD`.
- Independent random authentication secrets: `EPMS_RATE_LIMIT_HMAC_KEY`
  (at least 32 UTF-8 bytes) and `EPMS_AUTH_AUDIT_HMAC_KEY` (at least 32 characters).

Retain secrets across restarts in an owner-readable/writable private environment
file; never expose them in source control, logs or command-line arguments.
On the shared macOS installation, `~/.config/epms/env` points to
`/Volumes/DevDatabase/config/epms/env`. Do not export bootstrap database passwords.
Flyway remains disabled in the web runtime.

### Starting and verifying the React frontend

From the repository root, with the local Spring Boot backend running:

```sh
cd frontend
npm ci
npm run dev
```

Open `http://127.0.0.1:5173`. The Vite development proxy forwards `/api`
requests to `http://127.0.0.1:8080` by default. Session cookies and fresh
CSRF tokens are used; browser storage is not used for credentials.
Use `npm test`, `npm run typecheck`, `npm run lint` and `npm run build`
for frontend verification. See [frontend instructions](frontend/README.md)
and [Organization profile and settings](docs/organization-profile.md).

### Local account setup and troubleshooting

Use the [initial administrator bootstrap operator contract](docs/security/initial-system-admin-bootstrap-operator.md)
only for a new, uninitialized database and with explicit authorization. Never
repeat bootstrap on an initialized database.

An authorized administrator provisions accounts through the protected
`POST /api/security/users/provision-member` endpoint with authentication and CSRF
protection. Supply first name, last name, unique email, initial password and reason.
Every newly provisioned account starts as MEMBER, even if intended for another role.
Complete the mandatory password change with a different password before ordinary
access. Assign additional authorized roles separately through the protected
`POST /api/security/role-assignments` endpoint; use fresh authentication to verify
assigned authority. Never insert users or credentials manually or bypass
compromised-password screening. Local test accounts may use `example.com`.

HTTP 401: check credentials and account lockout state. HTTP 409 during provisioning:
the account may already exist; do not repeat creation blindly. HTTP 503: check
runtime configuration, database connectivity and sanitized security diagnostics.
Missing, insufficient or identical HMAC keys prevent startup. Never disclose
secrets or weaken privileges to troubleshoot. See the migration operations guide
for database boundary verification.

### Ending the Workday

1. Save all changes and finish running tests and Quality Gates.
2. Stop the Vite frontend and Spring Boot backend with Control+C in their respective terminals, then close IntelliJ. If Mailpit was started for isolated testing, stop it using `docker compose -f docker/mailpit/compose.yaml stop`.
3. Stop ClamAV:

   ```sh
   docker compose -f docker/clamav/compose.yaml stop
   ```

4. Shut down the shared PostgreSQL database:

   ```zsh
   python3 /Volumes/DevDatabase/database.py stop
   ```

5. Confirm that PostgreSQL has stopped cleanly.
6. Safely eject all volumes on the external SSD before disconnecting it.

**Important:** Never disconnect the external SSD while PostgreSQL is
running. Do not start PostgreSQL through Homebrew services.

### Service Status (Optional)

PostgreSQL status and current Flyway version:

```zsh
python3 /Volumes/DevDatabase/database.py status
```

ClamAV container status:

```sh
docker compose -f docker/clamav/compose.yaml ps -a
```

ClamAV readiness (when running):

```sh
docker inspect --format '{{.State.Health.Status}}' epms-clamav-secure
python3 docker/clamav/probe.py
```

## Documentation

See the [EPMS documentation index](docs/README.md) for business
requirements, database design, API references, security and
developer guidance.

### Developer migration tooling

- [Migration utility](tools/database/README.md) — read-only preflight, approved
  migrations, temporary privilege cleanup and audit reporting.
- [Developer Rules](docs/developer-rules.md) — mandatory migration and security
  procedures.

From the repository root, use `python3 tools/database/migrate.py --dry-run`,
then `--apply --backup-confirmed` after reviewing the target, pending SQL and
restorable backup. The utility uses the existing independent Flyway configuration.

### Backend verification

From the repository root, use the Java 25 Maven wrapper:

```sh
cd backend
./mvnw verify
```

Integration tests require Docker and use disposable PostgreSQL databases. The
standard verification may skip the opt-in live scanner and datasource checks.

#### Live attachment malware scanning

For live Project and Task attachment acceptance, start the secure local scanner
services if stopped. Provision the per-machine certificate first as described in
[Secure ClamAV operation](docs/clamav-secure-transport.md). From the EPMS repository root:

```sh
docker compose -f docker/clamav/compose.yaml ps -a
EPMS_SCANNER_UID="$(id -u)" EPMS_SCANNER_GID="$(id -g)" docker compose -f docker/clamav/compose.yaml up -d
```

Verify readiness before beginning Maven tests:

```sh
docker inspect --format '{{.State.Health.Status}}' epms-clamav-secure
python3 docker/clamav/probe.py
```

Expected responses are `healthy` and `PASS: authenticated TLS PONG`. A TCP connection alone does not
establish scanner readiness. Initial startup may include signature updates.
If readiness fails, inspect `docker compose -f docker/clamav/compose.yaml logs --tail 30` before testing.
Connection refused generally indicates an unavailable listener; an `ERROR` scan
result instead of `CLEAN` may indicate scanner unavailability. EPMS fails closed:
attachments remain quarantined when scanning cannot establish a clean result.
Do not bypass scanning or expose the local scanner port to external networks.

From the backend directory, with ClamAV ready:

```sh
./mvnw -Depms.test.clamav.port=3311 verify
```

The live datasource audit is separately opt-in and must target only the reviewed
local configuration. From the backend directory, with the shared PostgreSQL
instance running and the existing private environment sourced:

```sh
source ~/.config/epms/env
./mvnw -Dtest=LiveDatasourceIdentityOptInTest -Depms.live.audit=true test
```

Never print or commit the private environment. From the repository root, execute
local Quality Gates using the established launcher:

```sh
sh quality/Local_Scans/run-local-checks.sh
```

See [Quality Gates](quality/README.md) for scanner procedures.

### Routine migrations

From the EPMS repository root, after reviewing the pending migration declarations:

```zsh
python3 tools/database/migrate.py --dry-run

python3 tools/database/migrate.py --apply --backup-confirmed
```

Confirm a restorable backup before using `--backup-confirmed`. The apply operation
performs post-migration validation and privilege auditing.

### Specialized security migrations

When a reviewed migration requires protected function ownership privileges:

```zsh
python3 tools/database/migrate.py --apply --backup-confirmed --allow-elevation --admin-user james_stevens
```

The utility requires explicit authorization and prompts for the administrator
password without displaying it when temporary elevation is necessary. Verify
cleanup; if cleanup fails, follow the recovery journal and audit before continuing.
Never permanently elevate application or migration roles for convenience.

### Account appearance and organization branding

The protected backend supports per-account appearance preferences and quarantined organization logo management. See [appearance and branding contracts](docs/appearance-and-branding.md). The application logo is independent of organization branding. The existing opt-in attachment scanner must be configured and healthy before a submitted logo can be published. Frontend appearance integration is verified separately.

### Application appearance

EPMS uses the approved A1 branding, shared appearance themes and account-level display preferences. See [Branding and Appearance](docs/frontend/branding-and-appearance.md). Organization logos are independently managed and scanned before publication.

Organization profile editing follows the field-specific permissions in [Organization profile](docs/organization-profile.md). Current System and Organization Administrators may manage application name and logo. Eligible accounts share the published branding; restricted assistants and stakeholders do not receive access to the management workspace.

See [RBAC policy](docs/security/rbac-permission-matrix.md) for authorization, [password recovery](docs/security/password-recovery.md) for configuration and local mail testing, and [emergency recovery](docs/security/emergency-recovery.md) for production prerequisites.

## Organizational and Team administration

EPMS provides employee directory and onboarding, department and job assignment, employment administration, security restrictions, employee notifications, and scoped Team workspaces. The six permanent departments have stable identities; department membership is separate from a job appointment. Team membership and Project participation are reusable relationships, not implicit global privileges. See [current authorization and appointment rules](docs/security/rbac-permission-matrix.md) and the [Team API](docs/team-rest-api.md).

## Role-specific dashboards and project progress

Phase 24 introduces role-scoped dashboards with protected project, task, workforce and security aggregates, navigation to authorized detailed workspaces, and separate internal Viewer and external Stakeholder progress views. An external Stakeholder represents an organization receiving a project; the account is not an employee and has no internal task, personnel or project command authority. Authorized managers control project-specific visibility. Authentication and recovery safeguards remain applicable.

The local Phase 24 migration sequence is V181–V188. Use the independent migration operator; do not migrate on application startup. See [Dashboard and project visibility](docs/frontend/dashboard-and-visibility.md) for scope, migration and verification details. Audit-case management, distinct from security event history, remains a proposed extension.

## Browser verification, messaging and report presentation

Separate Notifications and Messages workspaces retain independent unread counts.
Organization messages support multiple eligible internal recipients, sender-only
replies and scoped Reply All. External stakeholder contacts remain one-to-one
with authorized effective project managers. Published organization and application
names and clean logo are shared across eligible accounts, including restricted
assistants and stakeholders. Portfolio and Task reports provide native CSV, Excel
and PDF downloads within current authorization. Both accepted local databases
are at V193 with zero pending migrations. V189–V192 established messaging and
shared branding; V193 corrects restricted initial-access function ownership and
foundational application reads. See [Browser verification, messages and report exports](docs/frontend/verification-messaging-and-reports.md)
for behavior, limitations and verification. The frontend regression suite contains
504 passing tests at the accepted checkpoint. Existing hosted gates remain required;
frontend CI/CD and production deployment are later milestones.
