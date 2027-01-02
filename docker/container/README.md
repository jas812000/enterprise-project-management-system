# Local containerized EPMS

This configuration starts a separate local EPMS installation. It is not a public
or production deployment. It does not mount, migrate, stop, or copy the shared
PostgreSQL installation on port 5432. Retain the existing host development
workflow and the separately maintained ClamAV and Mailpit configurations.

## Services

| Service | Internal port | Local host access |
| --- | --- | --- |
| frontend (NGINX and built React application) | 8080 | http://localhost:8088 |
| backend (Java 25, Spring Boot) | 8080 | Private |
| backend management health | 8081 | Container loopback only |
| db (PostgreSQL 18.6) | 5432 | 127.0.0.1:15432, explicit operator only |
| scanner-tls (stunnel) | 3311 | Private |
| clamav | 3310 | Private scanner network only |
| mailpit | 1025, 8025 | http://127.0.0.1:18025 (UI only) |

The backend and frontend use multi-stage builds. The frontend serves compiled
assets and proxies relative API paths; Vite remains the separate development
server. The Docker database volume is mounted at /var/lib/postgresql for the
PostgreSQL 18 image. A second named volume retains scanner signatures. No host
database directory is mounted. Only the three listed loopback ports are
published. The backend, scanner TLS process and NGINX run as non-root users.

The backend trusts a separate container-only TLS certificate with the
scanner-tls DNS identity. Existing loopback scanner transport is unchanged.
The separate container-local recovery mail mode permits only the private Mailpit
service, with no SMTP credentials. Self-service recovery is disabled by
default and can be explicitly enabled for this local-only stack. Assisted
privileged-account recovery remains disabled.

NGINX uses a fixed backend upstream with Docker DNS re-resolution, requiring
NGINX 1.27.3 or newer. The browser-facing API remains accessible; the backend
management port remains private. The TLS client creates an SSL socket directly
and authenticates the configured endpoint before sending scan data.

The reverse proxy does not establish a trusted forwarded client identity. The
existing rate-limiting policy sees the proxy address for the containerized
installation. Public deployment and trusted proxy configuration are separate
production-hardening work.

## Initial setup

Run from the EPMS repository root using the existing Python, PostgreSQL client,
Java/Maven, and Docker Desktop installations. Do not run as root. Do not source
the shared private environment for these container operations.

```sh
python3 docker/container/manage.py prepare
python3 docker/container/manage.py build
python3 docker/container/manage.py initialize-db
python3 docker/container/manage.py up
python3 docker/container/manage.py status
```

The prepare command creates owner-only private files under
~/.config/epms/container, generates independent runtime/migration credentials,
separate authentication HMAC keys and a scanner certificate. Choose and confirm
a new container database administrator passphrase; keep it securely available
for the migration operator. The bootstrap DB role passphrase is separately
prompted during provisioning, not persisted or exported by this utility. Keep
it securely available for the explicit bootstrap. No existing private file is
overwritten or password printed.

Prepare resolves base-image tags to immutable repository digests and retains
the references in the private images.env file. The lock is machine-local and
does not include secret values. Maven uses the committed wrapper/POM; npm uses
npm ci and the committed package lock. Docker image builds may still resolve
operating-system package updates; bit-for-bit builds are not asserted.

Initialize-db provisions only the isolated database and applies the existing V1
through V193 migration inventory through tools/database/migrate.py. Before an
apply, it creates and inventories a dedicated recovery dump in Downloads; no
shared database backup is created. The operator requires the existing explicit
ELEVATE epms confirmation and the new container database administrator
passphrase. The existing migration utility validates migration history and
removes temporary protected-owner privileges. Startup does not run Flyway.
V193 makes the four foundational JPA SELECT permissions migration-managed
(users, organizations, account_types and departments) and assigns the existing
initial-access predicate to the restricted RBAC function owner. Its internal
recipient helper stays unavailable to runtime roles. No direct write privileges,
role membership or blanket table grants are introduced. The operator verifies
these reads and the protected function boundary; startup refuses a missing or
unsafe baseline. The initialize-runtime-access command verifies only; it does
not grant permissions.
For a previously initialized isolated database, use:

```sh
python3 docker/container/manage.py initialize-runtime-access
```

If an incomplete credential set, unexpected container/volume, migration
failure or recovery journal is detected, stop and reconcile the isolated
installation. Do not delete volumes, regenerate passwords, repair migration
history or redirect the commands to the shared database.

The explicit initial administrator bootstrap is a separate action, using the
reviewed CLI, a one-off operator container and the isolated data network:

```sh
python3 docker/container/manage.py bootstrap
```

On a fresh isolated installation, this command first checks whether an active
organization exists. Migrations create the schema and catalogs, not the
organization record. If the installation is empty, the operator prompts for
the initial organization name and creates it with the separate container DB
administrator in a single transaction. The existing database triggers seed
the six permanent departments and two project organizational sections. An
existing valid organization is retained without changes; an inconsistent
installation is rejected. This prerequisite is not automatic startup.

Next, the original restricted bootstrap CLI prompts for the bootstrap DB role
password and the new administrator information. It enforces its existing
one-time policy. The CLI does not receive application, migration or
administrator database credentials. Password screening must be available.
The one-time administrator bootstrap is never part of automatic startup.

## Optional local password recovery

Recovery remains disabled by default. To explicitly enable the existing
self-service Forgot Password workflow for development, run:

```sh
python3 docker/container/manage.py enable-recovery
```

The preference is stored in the owner-only container configuration and retained
across restart. Only the backend is reconciled against the existing image;
the database and scanner volumes are not recreated. Mail is delivered solely
to the private Mailpit service (UI at http://127.0.0.1:18025), never to external
recipients. Recovery links point to http://localhost:8088. The existing CSRF,
rate-limit, screening and reset eligibility rules still apply. Privileged
accounts cannot use ordinary email reset; assisted recovery remains disabled.

To disable local recovery again:

```sh
python3 docker/container/manage.py disable-recovery
```

Refreshing the sign-in page reflects the selected recovery setting.

## Subsequent operation

```sh
python3 docker/container/manage.py up
python3 docker/container/manage.py status
python3 docker/container/manage.py stop
```

After changes to application code, use the build command before up. If the
reviewed source includes pending migrations supported by this operator, stop
the stack before initialize-db. It starts only the isolated database as needed,
verifies target and roles, creates a backup before apply and audits the result.
For the reviewed V193 release, do not change older migration files or expand the
version inventory manually. Run build before up after source changes.

Stop does
not remove containers or volumes; it does not stop unrelated Docker projects.
The named volumes and private HMAC keys/credentials are retained. This is a
development deployment; preserve suitable backups separately. Do not use
`docker compose down -v` on data you intend to retain.

If you prefer native Compose commands, the operator supplies the project name,
private image-lock file, host UID/GID and private configuration directory
explicitly. Use the operator commands above to avoid accidentally omitting the
isolated database and security checks.

The existing iMac development address remains 127.0.0.1:5173. Use localhost:8088
for the containerized installation to avoid mixing browser session cookies.
Within either browser origin, tabs of the same browser profile share session
cookies. Use separate browsers or profiles to test different accounts at once.

## Verified local acceptance

The isolated database and the separately maintained shared database were
validated at V193 with no pending migrations. Local automated and browser
verification covered:

- Sign-in, current-user/session validation, logout and CSRF/access boundaries.
- Initial organization and administrator bootstrap; employee provisioning,
  assignments and mandatory password changes.
- Clean logo publication through ClamAV, eligible ordinary password recovery
  captured by Mailpit, development Team and Project draft creation, messaging
  and replies, and native CSV, Excel and PDF exports.
- Stopping and restarting all six services without removing the database
  volume; identical persisted acceptance records and successful authentication
  afterward. The shared database remained unchanged by the container restart.

The Mailpit inbox is temporary capture storage; it is not a persistent mail
archive. Production deployment is not certified by this local acceptance.
The existing CI gates remain required for pull requests.
