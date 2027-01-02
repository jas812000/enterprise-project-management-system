# EPMS frontend

React, TypeScript and Vite provide the browser interface for the single-organization EPMS application. The Spring Boot server remains authoritative for authentication, business rules and authorization.

## Start the frontend

Requires Node.js 24 and npm. Start the database and backend first using the [backend instructions](../backend/README.md). From the repository root:

```sh
cd frontend
npm ci
npm run dev
```

Open `http://127.0.0.1:5173`. Vite listens on loopback and forwards `/api` to `http://127.0.0.1:8080` by default. For a different local backend origin, copy `.env.example` to `.env.local` and configure `EPMS_BACKEND_URL`. The proxy accepts only loopback HTTP(S) origins. Stop Vite with Control+C. Production hosting must provide equivalent same-origin API routing; the Vite development server is not a production server.

## Containerized frontend

The [Dockerfile](Dockerfile) uses Node.js 24 and `npm ci` to build the React
assets, then copies the build into an unprivileged NGINX image.
[nginx.conf](nginx.conf) serves the SPA, forwards relative API requests to the
private backend and exposes a frontend health path. No Vite development server
runs in this container. Use the [container operator](../docker/container/README.md)
to build and start both application services. Open http://localhost:8088.

The server-managed authentication cookie is shared among tabs in the same
browser profile. Sign out before switching accounts there, or use independent
browser profiles or browsers to test several roles concurrently. Do not share
cookies or credentials between profiles.

## Implemented browser functionality

- Sign In, session restoration, sign-out, required and voluntary password changes, accessible clear and password-visibility controls.
- Forgot Password when enabled: ordinary email reset and two-person face-to-face assistance. Eligible officers use the Account Recovery queue; each review expands within its request card. Temporary credentials use the regular Sign In page and open only a restricted password-change session. See [password recovery](../docs/security/password-recovery.md).
- Home, About EPMS, protected navigation and user-facing role names.
- Read-only Organization profile with authorized Edit controls, project terminology, manager titles and Calendar Settings with timezone identifiers and date-specific UTC offsets. Versioned profile and terminology writes require current versions; the calendar API does not use this version contract. Reload organization after conflicting or uncertain writes.
- Account appearance preferences: Light, Dark or System theme; Comfortable or Compact density; expanded or collapsed sidebar. Organization logo uploads are quarantined and require a clean scan before publication. See [branding and appearance](../docs/frontend/branding-and-appearance.md).

Organization name and description editing follow the field-specific permissions in [Organization profile](../docs/organization-profile.md). Application name and logo management are restricted to authorized administrators. Eligible accounts see shared published branding, including restricted assistants and stakeholders. The server rechecks permissions for every operation. Employee and Department administration and scoped Team workspaces are implemented. Scoped Project browser workflows are implemented. Scoped Task browser workflows are implemented; dedicated Label administration and specialized Task operations such as time entry and attachment management remain API-backed.

## Security and integration

The API client uses server-managed session cookies and obtains a fresh CSRF token before each mutation. Writes are not automatically retried. Credentials, reset tokens and temporary recovery passwords must not be persisted in browser storage or logs. Recovery features default to disabled and must only be enabled under the documented operational safeguards. Use disposable accounts and Mailpit for local email verification.

## Verification

From `frontend/`:

```sh
npm test
npm run typecheck
npm run lint
npm run build
```

Vitest, React Testing Library and jsdom cover components and interaction contracts; TypeScript checks static types, ESLint checks source, and the production build creates the deployable browser assets in `dist/`. Run repository [Quality Gates](../quality/README.md) for integrated scanner checks. Browser acceptance and backend integration testing supplement these tests.

## Employee and Team workspaces

EPMS provides employee directory and onboarding, department and job assignment, employment administration, security restrictions, employee notifications, and scoped Team workspaces. The six permanent departments have stable identities; department membership is separate from a job appointment. Team membership and Project participation are reusable relationships, not implicit global privileges.

Department selection precedes job selection. Development and PAD Team management use server-provided capabilities; PAD classification must precede membership. Multiple memberships remain independent; leadership is restricted to one Team. The Projects tab reports finalized Project relationships within its reporting scope; an empty list does not establish that a Team has no open draft participation. The server enforces archival restrictions independently of that view.

## Project workspaces

The Projects landing page provides scoped discovery and project creation. Project setup includes appointments, team allocation, schedule, acceptance criteria, recipient designation, readiness and finalization. Assigned Project Management Assistants use a separate directory and proposal workflow. Lifecycle, reviews, delivery, blockers, attachments, communications, inbox, calendar, reporting and governance use protected server operations. Capability flags control presentation, not authorization. The server rechecks resource scope and current authority; versioned commands require the current version. Criterion withdrawal retains historical decisions and evidence. Attachment download remains subject to clean scanning and access checks.

## Task workspaces

Open Tasks from a finalized Project. Use the five-column task board, team grouping, list view, search, sort and status filters, including On Hold, Cancelled and assignment recovery. Date-only values retain their calendar date. Task timestamps follow the user's device-local 12/24-hour preference.

Authorized managers and development leads can create ordinary or deficiency-linked corrective tasks, edit eligible definitions, assign or reassign eligible employees and manage prerequisites and lifecycle actions within their scope. Eligible members can select/start/restart work and submit it for review. Review decisions require an eligible lead or delegated reviewer who has not been assigned that task. An assignment that loses eligibility is highlighted in Awaiting; recovery is explicit, not a silent reassignment. Completed and cancelled records retain readable history.

Task details show current reviewers, prerequisites, dependents, completion attribution and correction instructions. Workflow history is a protected, role-scoped chronological presentation. Reviewer Management is per active development participation: authorized project managers can view delegation history, and eligible team leads can grant/revoke reviewer access for their own allocated team while lifecycle conditions allow. Links, controls and drag/drop use server-derived data; all commands are reauthorized by the server. See [Task workspace and browser session contracts](../docs/frontend/task-workspace.md).

The organization inactivity limit defaults to 30 minutes and can be set to whole minutes from 2 to 30 by an active System Administrator under Settings. The browser warns in the final minute (golden yellow at 30 seconds, red at 10 seconds); Stay signed in records activity but cannot extend the seven-day absolute deadline. Background reads do not count as activity. Session expiry and access decisions remain server-enforced. The notification bell shows a protected unread count; available task notifications link to authorized tasks.

## Role-specific dashboards

Dashboard metrics and drilldowns use current authorized server responses. Account status, workforce counts, project/task status and delivery-stage summaries vary by role. Internal Viewers receive assigned-project aggregate progress. External Stakeholders sign in to their separate Dashboard with Messages, Settings and About; they cannot navigate to internal employee or task workspaces. Organization Administrators manage external registration and deactivation in External Stakeholders. Effective Project Managers manage Viewer and Stakeholder assignments separately on eligible projects. Initial password change, recovery and session security use the shared authentication interface. See [Dashboard and project visibility](../docs/frontend/dashboard-and-visibility.md).

## Browser verification, messages and exports

Read [Browser verification, messages and report exports](../docs/frontend/verification-messaging-and-reports.md)
for the messaging and reporting behavior and V192 test baseline. The container
installation has subsequently been verified at V193. Messages and Notifications are
separate workspaces. The task report workspace is inside the authorized task list,
independent of task board filters. Reports use the approved shared organization
branding and never grant additional resource scope. Browser image preparation
accepts PNG, JPEG and WebP; only the prepared bounded PNG is sent for scanning.
