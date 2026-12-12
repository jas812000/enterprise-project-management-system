# Project physical design and migration reference

This historical design reference records migration-specific boundaries; later migrations may extend the behavior described. V1–V44 remain immutable. V45 establishes only fixed functional catalogs; no runtime grants, new RBAC roles, Team reclassification or business commands. Existing Teams retain their prior state. No organization must exist when the migration runs.

## Approved scope reconciliation
Private configurable attachment storage with PostgreSQL metadata, local private filesystem, isolated tests, deployment volume or private object storage; authorization, checksum, quarantine, malware screening and retention. PostgreSQL scoped search and reporting; CSV, XLSX and PDF exports; milestones and review/training/acceptance/AAR scheduling. Preserve append-only comments and separate messaging. Storage provider selection and exact retention rules remain implementation decisions.

## Dependency plan
1. V45 fixed functional catalogs: Project Management and PAD; Development, Review, Return Assessment and Delivery. Catalog rows are reference identities, not organization section instances or Team assignments. Only migration ownership; no ordinary access. No automatic reclassification.
2. Project foundation: separate setup and lifecycle, nullable draft dates, normalized unique names, UUIDv7, optimistic version, terminal history; reconcile logical model before migration.
3. Actual sections and naming overrides: organization FK, stable identifiers, scoped names and audit. Team function classification must not allow managers to bypass PAD independence. Resolve assignment cardinality before enforcing it.
4. Protected RBAC and management scopes, participation and succession: preserve V12 baseline until explicit extension; establish compatibility with shared advisory lock (1832,12) and per-user authentication locks. Immediate revocation and stage-specific readiness; no new permissions by catalog presence.
5. Review/acceptance/closeout: separate interim review, immutable final review cycles, delivery within IN_REVIEW, acceptance before DELIVERED, AAR before COMPLETED. Task deficiencies belong to Task management.
6. Shared notifications, comments, messaging, attachments, reports: preserve Team security boundaries. Design transactional event creation before enabling business operations. No automatic notification activation.

## Acceptance for V45
Fresh migration and staged V41–V45 upgrade, reference counts and mapping constraint, runtime privilege denial, unchanged prior Team/security data, migration checksum registry, full Maven regression and local gates. No claim of operational PAD authorization or lifecycle implementation.

## V46 closed Project persistence
Separate setup and lifecycle catalogs, UUIDv7, same-organization actor/manager references, normalized names (including outer whitespace), version column, nullable draft dates, logical `end_date` as due date, cancellation/archive/completion metadata and hold resume state. The guard intentionally allows only draft creation and denies lifecycle transitions until protected commands exist. No runtime grants. Status history is append-only (including truncate protection); trusted future commands must write it atomically. Completion timestamp generation, optimistic compare-and-set, eligibility, transition enforcement, name similarity review, objectives and acceptance criteria are later command requirements, not enabled by V46. Reason seeds are provisional technical defaults, not a final organizational taxonomy. No task scheduling enforcement or effective PAD authority. Tests cover fresh schema, draft identity, normalized uniqueness, invalid dates, disabled transitions, deletion and runtime privileges; staged upgrade preserves previous data.

## V47 organizational terminology foundation
V47 initializes two default sections for existing organizations, with UUIDv7, same-organization references, normalized section-name uniqueness and version persistence. Fresh organizations created after migration require explicit trusted initialization; Organization provisioning must integrate this atomically into organization provisioning before exposing section operations. Naming history is closed to all writes until protected rename commands can write it atomically; fixed V45 catalogs reject mutations. Team classification persistence uses one section/function per Team as a proposed independence boundary; project participation remains many-to-many and existing Teams are not classified automatically. Reclassification policy and historical assignment operations remain to be reconciled before enabling classification writes. All new tables are closed to ordinary runtime roles. No effective PAD roles, naming commands, default restoration or classification commands are enabled.

## V48 closed management and participation foundation
Management appointments use a single scoped relationship table, with Project or PAD section scope, permanent/acting/alternate types, temporal endpoints, same-organization actors and partial unique indexes for current appointments, users and alternate priority. Participation is many-to-many with a current unique Project–Team pair, same-organization classification reference and mandatory end reason/comment; reason seeds are provisional. All relationship writes are blocked until protected operations exist. No RBAC grants or automatic appointments. Historical rows and current projection `projects.project_manager_user_id` must be maintained atomically by future commands. The classification FK intentionally prevents changing a referenced classification; before enabling reclassification, reconcile with historical classification periods. Cross-scope PM/PAD incompatibility, eligibility, overlap prevention for backdated periods, acting/alternate atomic activation, actor authorization, security revocation, history-writing and locking remain authorization and management requirements. V48 tests verify closed writes, seed counts, empty relationships and runtime denial; positive appointment and participation scenarios must be tested when protected writers are enabled.

## V49 physical and security reconciliation

Review baseline C05 `5fffe37`: V1–V48 registry SHA-256 values match the original collection, supplement and generated migrations. V49 fixes mutable setup/lifecycle catalogs, adds explicit Project truncate protection, and closes status-history INSERT until a protected lifecycle writer exists. Existing UPDATE/DELETE/TRUNCATE history protection remains. No new runtime privileges, extensions or owners. Tests verify migration ownership, PUBLIC ACLs, guard execution restrictions and negative mutation scenarios. The local validator additionally verifies the full migration inventory and registered hashes.

### Outstanding requirements and release prerequisites

| Finding | Required resolution before enabling affected operations | Responsible capability |
|---|---|---|
| Current PM projection can diverge from appointment history | Protected atomic assignment/projection writer; active or acting eligibility and revocation; test stale projections | management integration |
| Partial unique indexes constrain current rows only | Enforce nonoverlapping periods per scope/type, alternate priority and user; participation periods per Project/Team; concurrency and historical negative tests | management integration |
| Classification FK pins a single Team/function row | Introduce immutable temporal classification identity before enabling reclassification, preserve old participation references; no auto-classification | authorization and management |
| Fresh organizations lack default section initialization | Atomic provisioning and default restore, version compare-and-set, append-only naming history | governance integration |
| Management assignment scope does not enforce cross-scope incompatibility | PM/PAD incompatibility (including alternates), active HUMAN eligibility, actual authority and separation; strict/conditional conflict policy | authorization and management |
| Dormant alternate activation conflicts with same-user current unique index | End dormant period and create acting appointment atomically; no planned emergency activation | management integration |
| Reason catalogs provisional; status history reason code has no catalog FK | Reconcile reason taxonomy and protected event validation before transition commands | lifecycle integration |
| Status/setup flags, dates and version alone do not implement readiness or terminal lifecycle | Protected finalization and transition commands, atomic history, immutable terminal facts, permitted archival, explicit resume | setup, lifecycle and closeout |
| No effective Project/PAD permissions or API | Explicit protected command grants and scoped reads, no table grants, no implicit admin override | protected governance onward |
| Remaining logical entities not yet physical | Schedule/milestones, review cycles, acceptance/closeout, governance, communication and attachments by responsible modules | business module integration |

### Locking contract for subsequent protected writers

V12/V13/V15 and V28–V43 use shared security advisory transaction lock `(1832,12)`. V42 explicitly acquires this before per-user credential lock `hashtextextended(user_id::text,82302026)` and then user row locks. Project writers that interact with security, Team eligibility or assignments must acquire shared lock first, required per-user locks in deterministic UUID order, then affected rows in a documented deterministic order. Recheck authorization/eligibility after locking; never acquire shared lock while holding per-user or affected row locks in an incompatible order. This is a proposed integration contract to test in authorization and management, not an implemented concurrency guarantee. V38/V39 notification dispatch uses separate `(1832,38)` lock; avoid calling dispatch inline while holding business/security locks. Write durable events transactionally and dispatch separately, with cross-module deadlock/revocation tests in management integration/notifications. Existing functions remain unchanged. New protected functions must have dedicated reviewed ownership, fixed safe search_path, PUBLIC EXECUTE revoked, narrowly scoped runtime EXECUTE and tests for indirect grants.

Persistent development database application remains separate from disposable acceptance; inspect migration utility target, current inventory, owner/ACL audit and backup before applying. No production or persistent migration is executed by this migration or verification procedure. The persistence foundation establishes only the intentionally closed physical foundation; operational requirements remain pending in the table above.

## V50 PAD catalog and closed assignment foundation

Adds the approved eighth role and fourteen permission definitions/mappings, preserves V12 grants, blocks all PAD role assignment inserts and excludes PAD from the generic effective permission view. No new runtime table grants or owners. Existing Team visibility and notifications remain unchanged until appointment-scoped integration. See `docs/security/rbac-permission-matrix.md` for the approved catalog extension and remaining activation requirements.

## V51 protected section terminology

Default sections initialize transactionally on organization insertion. A protected RBAC-runtime command requires a current eligible ORG_ADMIN with the terminology permission, checks organization scope and optimistic version under the shared security lock, and appends old/new terminology and actor history atomically. Restoration resets name and title, preserving description. Exact normalized uniqueness remains enforced by V47. The existing restricted RBAC function owner receives narrowly scoped table privileges; temporary migration elevation is recorded in the registry. Runtime identities receive no table grants. Java authenticated actor binding, simultaneous transaction testing, similar-name policy reconciliation and denied-attempt audit integration remain outstanding before operational release.

## V52 protected Team classification

Classification rows become temporal epochs with one current row per Team, monotonically increasing versions and attributed closure. Participation references the exact epoch using its composite foreign key. V52 refuses unexpected preexisting data in the previously closed tables. The protected command requires an eligible ORG_ADMIN and classification permission under the shared security lock; validates the section/function pairing, rejects archived Teams and blocks changed classification while any active participation remains. Initial expected version is -1; no-op requests preserve the current version. Old records cannot be rewritten or deleted. No direct runtime table grants. management integration participation writers must require current epoch and compatible locking, enforce temporal integrity and recheck management conflicts. governance integration must bind authenticated actor and governance integration must verify simultaneous transactions and denied-attempt auditing.

## V53 internal PAD appointment authorization

The internal predicate requires current eligible HUMAN account, active PAD role and permission, current section-scoped permanent or acting appointment, and no current incompatible PM designation or effective generic PM/AUDITOR role. An acting appointment suppresses permanent authority while current; an alternate never confers authority. Only the six approved PAD permissions are accepted. No runtime execution grant is introduced. The existing V50 role and V48 relationship write guards remain closed. Positive tests use rollback-only disposable fixtures, not production appointment operations. The predicate takes the shared security lock and reads current authorization; later protected commands must retain that lock throughout mutation. governance integration must reconcile scoped Team and personal notification reads and authenticated authorization integration; management integration must implement protected role/appointment synchronization, incompatibility on writes, revocation/closure and audit, and verify concurrent behavior. No live effective PAD authority is enabled by V53.

## V54 scoped PAD Team and personal notification reads

V54 adds a fixed `PROJECT_PAD_OVERSIGHT_READ` bridge owned by the protected RBAC function owner. The existing Team command owner (the migrator in deployed installations) can execute this narrow boolean bridge, but cannot execute V53 directly. PUBLIC and all application, RBAC and bootstrap runtime identities cannot invoke the bridge directly. Team profiles include only current nonarchived PAD-classified Teams for an eligible current PAD appointment; the seven existing role scopes remain unchanged. Personal inbox/receipt commands use separate read-only helpers, preserving explicit recipient identity and all ADMIN/TEAM audience restrictions. A personal notice explicitly addressed to a current PAD Manager may refer to another Team; this does not establish oversight of that Team. Dispatch and notification routing remain unchanged, including their separate advisory lock; generation of PAD oversight notices is notifications. Existing operation history now explicitly retains the V37 membership/leadership scope for independently held TEAM_LEAD authority instead of inheriting broader PAD profile access. Confidential audit and administrator alerts remain unchanged. management integration must activate protected management appointments before live PAD-specific visibility is available; governance integration must reconcile Java/HTTP authorization as needed, governance integration must verify concurrent revocation, and notifications must implement scoped recipient routing.

## V55 management authorization compatibility

V55 adds a protected role-row trigger without changing existing generic RBAC command signatures, effective permission view, account lifecycle operation or appointment writers. V50 still rejects PAD inserts; V55 prevents conversion of other role rows into PAD, reassignment of PAD rows, validity changes and restoration of revoked PAD rows. Existing PAD revocation remains available and preserves the existing audit workflow. Generic PM grants are rejected if the target has any open PAD management designation (including dormant alternates) or unrevoked PAD role. This conservative rule also covers future-dated or expired but unrevoked PAD grants; an authorized cleanup is required before a PM grant. Existing PM grants without those conflicts remain valid. V53 continues to deny effective PAD authority after account eligibility loss, role revocation or incompatible PM authority. Existing protected account lifecycle revokes roles and sessions and records history; it does not yet close Project appointments or activate successors. management integration must add protected appointment writers, bidirectional assignment compatibility and transactional synchronization, ensure no restoration of stale appointments on account reactivation, and integrate Project succession and immutable management history. governance integration must verify concurrent changes and lock ordering. The new trigger acquires the shared security lock for PM grants; production writers must obtain that lock before role row locks. No live PAD authority is activated by V55.

### Protected Java governance commands

The Project command repository uses the restricted RBAC JDBC template for V51 and V52. The service resolves the authenticated actor from the current user record and validates request values. Database commands retain atomic authorization and mutation; no primary JPA transaction is assumed to control the restricted datasource. REST exposure and protected reads follow in governance integration.

### Protected governance reads and REST endpoints

V56 provides explicit current and historical projections through protected RBAC commands. Governance reads initially require the corresponding ORG_ADMIN management permission and current HUMAN account eligibility; no other role gains implicit governance-history access. Missing authorized resources return a sanitized 404; an unclassified Team returns an empty current classification list. History pages have a maximum size of 100 and deterministic ordering. The REST controller uses existing authenticated actor binding, strict JSON DTOs and explicit boxed versions. Real session and CSRF acceptance follows in governance integration.

### authenticated HTTP acceptance

The Project governance acceptance suite uses real form login, session security filters, MVC routing,
restricted JDBC and disposable PostgreSQL through Testcontainers. It exercises the six governance
endpoints, current role and account eligibility, CSRF enforcement, strict payload handling,
optimistic conflicts, history pagination, missing resources and sanitized authorization errors.
The active participation fixture restores the named closed writer guard inside its test transaction;
no production participation writer is enabled. Appointment-specific PAD and Team Lead role matrix
coverage remains assigned to authorization and management verification. Persistent runtime activation was separately verified at V56.

### authorization reconciliation

- Verify all 49 V12/V50 role-permission mappings by exact set comparison.
- Verify the internal V56 governance helper owner, fixed search path and denied execution grants.
- Exercise TEAM_LEAD via protected Team appointment and PAD via isolated permanent appointment fixture; neither grants administrative governance access.
- Verify logout invalidates the servlet session. Independent administrative session revocation and database outage acceptance remain open; logout does not prove either.
- Governance reads remain ORG_ADMIN-only; wider operational reads require approved scoped policies.

### continuation — database failure response acceptance

- Authenticated servlet session validation fails closed with a fixed HTTP 503 response when data access or transaction creation fails. The catch does not wrap downstream application execution. A transient failure denies the current request without deliberately revoking the existing session.
- Authenticated HTTP tests inject failures into the real session-validation and governance repository beans after actual login, assert sanitized 503 responses, and verify recovery. These are controlled fault-injection tests, not a physical database outage or connection-pool recovery test.
- Administrative terminology/classification reads remain ORG_ADMIN-only. Existing scoped PAD Team visibility is unchanged. Project-specific PM/PAD operational reads remain subject to setup and management resource and appointment authorization; do not grant administrative history access as a substitute.
- Independent administrative servlet session revocation remains open pending an approved durable revocation mechanism consistent with the existing session architecture. Logout and account/credential invalidation are not evidence of independent revocation.

### continuation — real disposable database interruption

- The authenticated governance acceptance test pauses its own PostgreSQL Testcontainers container, checks the Docker paused state, exercises an existing authenticated servlet session against the unavailable identity store, asserts the fixed HTTP 503 response, and resumes the container in a finally block. This is a real database service interruption, not Mockito fault injection. It does not exercise a full PostgreSQL shutdown, restart, crash recovery, or persistent database outage.
- The test checks the disposable datasource URL and test-only primary Hikari connection, validation and PostgreSQL socket timeouts before interruption. After resuming it verifies bounded authenticated request recovery, the expected organizational section projection, and restricted RBAC connection usability. Production connection settings remain unchanged.
- Independent administrative servlet session revocation remains open. V16–V24 token session persistence is separate from the servlet authentication path; logout and account or credential invalidation cannot substitute for independent revocation. A durable revocation design and its authorization policy require approval before implementation.

## V57 administrative session foundation

V57 extends `user_auth_sessions` with immutable-by-runtime session classification. Existing rows default to TOKEN; SERVLET is reserved but constrained closed until protected registration and validation are implemented. The explicit `SESSION_REVOKE_ADMIN` permission is assigned only to SYSTEM_ADMIN (33 permissions, 50 mappings). The restricted administrative command requires a current active HUMAN SYSTEM_ADMIN with the permission, active organization, same-organization target and nonblank reason. Administrative self-revocation is rejected; user logout remains separate. Individual requests require both target and session; null session means all unrevoked sessions of that target. A missing or already-revoked session returns zero without disclosing cross-user membership. The command takes the shared security lock before the target credential lock, then uses the existing session-before-token revocation primitive. Successful revocations append attributed per-session history in the same transaction. History is closed to runtime table access and protected against update, delete and truncate.

This checkpoint deliberately leaves servlet issuance closed. Existing token functions are unchanged. Legacy token revocation, servlet registration and validation (including provisional credentials), credential/account lifecycle integration, authenticated actor binding, administrative API, confidential audit retrieval, denied-attempt durability and concurrency acceptance must be reconciled before servlet activation. The existing legacy token revocation operation is not promoted into an administrative API. No runtime activation or persistent migration is performed by this migration or verification procedure.

### V58 protected servlet session operations

The shared session model now has database-generated servlet identifiers, exact credential-version checks, current account and organization eligibility, provisional credential expiry checks, 15-minute authentication validity, idle and absolute deadlines, and idempotent user-bound logout. The servlet API is trusted-backend-only; no HTTP activation occurs here. The existing Java provisional-route restrictions remain mandatory. The legacy token revocation function accepts TOKEN sessions only; protected administrative and Team account lifecycle operations use an internal session-before-token revocation primitive, preserving their existing ACLs. The actual existing Team SECURITY DEFINER command owner is resolved from PostgreSQL metadata, and that owner and the RBAC function owner receive narrow internal revocation execution after ownership transfer; neither runtime login receives that internal grant. Session kind is immutable and tokens cannot attach to servlet sessions. Existing migrations are unchanged. Servlet registration/validation and revocation serialize with the established security and credential locks.

Java registration must run after credential-authentication transactions release their locks, or take the shared security lock before the credential lock, to avoid lock inversion. Java authenticated actor binding, persistent session registration after successful login, session validation on every authenticated request, logout integration, administrative REST operations, confidential audit retrieval, denied-attempt durability and concurrent acceptance remain outstanding. Physical shutdown/crash recovery is not established by the earlier pause/resume acceptance. Do not activate these functions against the persistent environment until the application cutover is accepted.

### Persistent servlet authentication integration

Spring Security captures the user UUID and exact credential timestamp with the password hash in
`EpmsAuthenticatedPrincipal`. Successful login auditing rechecks that credential version before
resetting lockout state. The application JDBC identity calls the protected V58 registration function;
no client-provided session identifier is accepted. Registration must succeed before HTTP 200.
Subsequent authenticated requests require a database-valid servlet session as well as existing
eligibility, local deadline and provisional-password checks. Existing pre-cutover servlet sessions
without a persistent identifier are invalidated and must authenticate again. Logout calls protected
V58 termination before local invalidation; a database failure still invalidates the local session
but returns sanitized HTTP 503 rather than claiming persistent revocation succeeded. Reauthentication
revokes the previous server-bound session before registering a replacement. Administrative HTTP
operations and confidential audit retrieval follow in C22. Concurrent issuance/revocation,
exact persistent deadline boundaries and full session security acceptance follow in C23.

### Protected administrative session REST operations

V59 exposes bounded, deterministic session and revocation history projections to current
SYSTEM_ADMIN accounts with SESSION_REVOKE_ADMIN. Target scope is checked before returning
metadata. No authentication token hashes, password versions or servlet cookie identifiers are
returned. The restricted RBAC runtime executes only protected functions, and the Java service
binds the actor from the authenticated EPMS principal. GET sessions/history and POST individual
revoke/revoke-all are under `/api/security/users/{userId}/sessions`; mutations require CSRF and
mandatory justification. V59 also rejects whitespace-only reasons at the database boundary.
V58 revocation semantics, including self-revocation denial, remain intact.
C23 retains comprehensive concurrent revocation, deadline and persistent runtime acceptance.

### C23 additional acceptance (V59)

The authenticated Project database acceptance exercises all eight role categories for session
administration, concurrent protected session registration/revocation with observed advisory
lock contention, competing revocations and single audit attribution, administrator role
revocation while a protected command waits, stale credential registration, and database
idle, absolute and authentication deadline rejection plus bounded activity extension.
The existing V57–V59 disposable upgrade, token, provisional, lifecycle and outage regression
remain mandatory. Persistent runtime activation and any additional denied-attempt audit or
permission-specific race requirements are tracked separately until independently verified.


### Audited administrative denials and exact security boundaries (V60)

- Administrative revocation uses an audited protected entry point. Authorization denial rolls
  back the nested business operation and records a minimal actor-scoped event; the HTTP
  adapter requires autocommit before invoking the function and maps the committed -1 to 403.
- The original revocation function is internal-only for runtime callers. Existing successful
  revocation semantics, lock order and permission catalog remain intact.
- `GET /api/security/users/{userId}/sessions/denials` lists attempts by the indicated actor,
  not attempts against that user. It is confidential, paginated and checks current authority.
- Unknown or out-of-organization target identifiers are not retained. No raw reason,
  session identifier, credentials or token material is stored in the denial history.
- Coverage includes denial persistence after an HTTP rejection, immutable history,
  test-only effective permission loss during contention, exact database deadline equality, and
  the HTTP credential verification/change race. Permission fault injection is restricted to
  disposable PostgreSQL; its catalog trigger and permission state are restored.
- Malformed requests, anonymous or CSRF
  rejection before the controller, and infrastructure failures are not denial audit events.
- Persistent V60 installation and application startup require separate local verification.

## Protected HUMAN MEMBER provisioning (V61)

- The administrative endpoint accepts only firstName, lastName, email, password and reason.
- SYSTEM_ADMIN and ORG_ADMIN require current USER_MANAGE and OPERATIONAL_ROLE_ASSIGN.
- Screening must be VERIFIED before encoding; no provisional provisioning path is opened.
- The restricted RBAC command rechecks authority and creates the user, credential and MEMBER assignment atomically.
- Creator attribution and the existing immutable role grant history provide the provisioning audit.
- Initial passwords require a change; the existing password-change path must be used before ordinary operations.
- No extra bootstrap, privileged role creation or arbitrary role selection is introduced.
- Persistent V61 application and runtime acceptance remain separate from disposable tests.

### V62 — Protected terminology naming

Section names and management titles are compared separately within the organization. Exact case/whitespace-normalized duplicates are rejected; other similarity warnings reuse the existing Team heuristic (including limited Unicode visual matching). The existing terminology command retains its ORG_ADMIN permission, scope, global advisory lock and optimistic version. The original seven-argument signature delegates to the same checks without override authority. The REST request may supply `similarityOverride: true` and `overrideReason` (1–500 characters); overrides are only valid for an actual similarity conflict and change. The immutable naming history records the reason and conflicting section snapshot. Restore uses the same checks. No change to Team naming, immutable functional identifiers or PAD independence. Existing historical records remain valid. Denied-attempt audit durability and cross-module concurrency remain separate outstanding governance integration acceptance requirements.

### governance denial metadata (V63)

Authenticated governance SQL authorization denials are recorded in an immutable organization-scoped history.
The restricted runtime can execute audited wrappers but cannot execute unaudited originals or write audit rows directly.
The JDBC autocommit boundary commits the denial before converting the null outcome to a sanitized HTTP 403.
Security administrators with current session-administration authority can read bounded metadata at
`GET /api/project-governance/denials`; no rejected payload, reason, target identifier or credential is exposed.
An unknown actor cannot produce an attributable record. Anonymous, CSRF and pre-service denials are outside this
database audit scope; infrastructure failures are not misclassified as business denials.

### protected Pending Setup foundation (V64)

Unassigned drafts are created and accessed only by their active HUMAN creator with current PROJECT_MANAGER and operation-specific permission. The shared security transaction lock precedes scope and version checks. Draft creation, saves and archival append attributed immutable snapshots; scope denials append metadata to the existing governance denial ledger. The existing lifecycle and appointment guards remain closed. Assigned-project access, objectives, milestones, criteria, readiness and finalization remain outstanding.


### V65 scheduling foundation (acceptance pending)

Protected creator-scoped Pending Setup objective and milestone upserts share the Project version.
GET and PUT `/api/projects/{id}/schedule` expose a JSON calendar snapshot, with project dates and item dates.
Milestone dates must remain within any defined project bounds; ordinary draft date updates are checked too.
Schedule item mutations append immutable attributed snapshots and project draft revisions. Ordinary project
date changes retain their attributed history in `project_draft_history`. No direct runtime table access.
Appointment-scoped authority, item removal policy, operational scheduling after finalization, and
Task dependencies remain outstanding.

## V66 — acceptance criterion definition foundation

Protected draft creators may define and revise acceptance criteria with measurable requirements and evidence definitions. Each successful mutation increments the shared Project version and the changed criterion revision, with immutable attributed snapshots. The API exposes PENDING agreement and verification states only. No customer agreement or Delivery verification mutation is opened: protected recipient designation, initial management appointments and Team allocations must precede those operations. Appointed-manager scope and finalization remain closed. No prior migration is modified.

## V67 — initial relationships (management prerequisites)

Initial permanent PM appointment requires ORG_ADMIN authority and an eligible existing PROJECT_MANAGER. The initial PAD Manager is a section-level appointment made by ORG_ADMIN in the context of a pending Project, with atomic role grant provenance and RBAC history. Initial Team allocation uses the current classification epoch and active eligible Team leadership; Development is allocated by the effective PM and PAD Teams by the effective PAD Manager. The shared Project version serializes setup operations. The creator loses draft edit scope after appointment; the effective permanent PM receives scoped draft, schedule and criteria access. Strict Development/Review/Returned membership separation is enforced at allocation, with the Delivery exemption. Assigned draft archival remains closed until protected relationship termination exists. Replacement, succession, later membership conflict remediation, selection justification, PAD support requests and ongoing eligibility workflows remain management integration; task-level self-review enforcement is not claimed. Appointment and allocation rows remain append-only in this migration. Every successful relationship operation retains its reason, actor, target, Project version and timestamp in immutable relationship history; the PAD role grant also retains RBAC history. Finalization remains closed.

### V68 — acceptance definition agreement and verification (candidate)

During Pending Setup, an effective appointed PM designates one eligible internal HUMAN MEMBER
with PROJECT_READ who is not current Project management, PAD management, or an allocated Team member.
This explicit designation confers only the criterion agreement action, not general Project write access.
Current eligible Delivery Team members with MEMBER or TEAM_LEAD and PROJECT_READ may verify
criterion measurability and evidence requirements; neither PM nor PAD management may substitute for them.
The V67 Development/Delivery overlap exemption is retained. Decisions have mandatory reasons and are
bound to the exact criterion revision and recipient designation. Material definition changes and recipient
replacement make prior decisions historical; identical definition saves retain the criterion revision.
The current projection reports PENDING when no applicable decision or eligible recipient exists.
Historical decisions remain attributed and immutable. External recipients/evidence recording, final acceptance,
review transitions, finalization, replacement management authority, and durable personnel-loss invalidation
beyond the current eligibility projection remain separate requirements. No new global permission mappings.

REST: PUT `/api/projects/{id}/acceptance-recipient` with version, targetId and reason;
POST `/api/projects/{id}/criteria/{criterionId}/agreement` or `/verification` with version,
criterionRevision, approved and reason. Existing criteria GET returns the decision projection.

### V69 — objective and milestone removal (candidate)

Protected unassigned draft creators retain their V65 scope; assigned Projects require the V67 effective PM
predicate. Removal records actor, reason and time and retains the original row permanently; removed items
are excluded from current schedule and date-bound validation and cannot be updated or resurrected.
The immutable schedule revision records the removed item and resulting active snapshot. Every mutation
uses the common lock and Project version. The new `POST /api/projects/{id}/schedule/{itemId}/remove`
uses version and reason. Schedule mutations are restricted to Pending Setup or finalized PLANNED/IN_PROGRESS;
other finalized states are read-only for an effective PM. The finalized branches are not an authorization
for finalization itself and must be verified end-to-end once lifecycle commands exist. No Task dependencies,
review/training/acceptance/AAR scheduling, or lifecycle transitions are introduced here.

### V70 — permanent recipient eligibility invalidation

Acceptance decisions remain immutable. Loss of recipient eligibility invalidates both agreement
and verification decisions through a separate append-only ledger. Current projections never
fall back to older decisions; restoration requires new decisions. The existing security lock
serializes account, role, membership and Project relationship changes with decision commands.
A current MEMBER grant must cover the original decision time continuously, including expiry.
The cutover requires reconfirmation of all pre-V70 decisions because earlier transient losses
cannot be reliably reconstructed. Security invalidation does not increment the Project version;
future finalization must recheck readiness under the same lock. Trigger evidence records the
source relation and time; existing protected operation histories retain actor attribution.
No direct runtime ledger access is granted. Delivery verifier eligibility-loss invalidation
(independent of recipient eligibility) and external recipient evidence remain separate requirements.

### V71 — protected Project readiness and finalization (candidate)

`GET /api/projects/{id}/readiness` returns the current version, setup/lifecycle status,
`ready`, machine-readable `blockers`, and nonblocking `warnings`. An eligible unassigned
creator may inspect readiness; assigned Projects require the effective PM. Publication via
`POST /api/projects/{id}/finalize` accepts the expected Project version only. Identity is
resolved by the existing authenticated service. Only the effective appointed PM with
PROJECT_UPDATE may publish. All requirements are recomputed under the shared security lock
and Project row lock, including the V70 acceptance projection and current latest Delivery
verifier authority. Failed requests preserve the saved draft. A stale version conflicts;
unauthorized requests return the existing sanitized denial and scoped metadata audit.

Mandatory description, valid Project dates, at least one retained objective, current eligible
PM and PAD Manager, all four eligible current Team classification allocations, independence
checks and accepted/verified criteria block publication when absent. At least one eligible
independent non-manager reviewer is the initial technical minimum; a higher staffing policy
is not introduced. Missing or undated milestones and fewer than two management/Team alternate
slots are warnings; detailed Tasks are not a prerequisite. Milestones with dates must fall
within Project dates. V67's Development/Delivery overlap exemption is preserved. Management
alternate warnings count current designations; the later management succession workflow must implement
full alternate eligibility, appointment and reassignment. Other optional resource-planning
warnings require their own data model. No new global RBAC permission mappings are added.

Publication atomically inserts an immutable attributed finalization event with the readiness
snapshot and prior/resulting Project version, changes PENDING_SETUP to FINALIZED and lifecycle
NULL to PLANNED, increments the shared version once, and records the initial status history.
The old invoker foundation guard accepts only this exact protected owner transition with matching
history; the status insert guard permits only its attributed initial PLANNED event. The original
identity, archival, delete, truncate and history mutation protections remain. All subsequent
lifecycle transitions remain closed. V69 schedule reads and allowed PLANNED mutations are
exercised against a real finalized Project. General finalized Project reads, subsequent lifecycle
transitions, stage-specific eligibility remediation and Task dependencies are separate work.
The V70 recipient invalidation policy is unchanged. Independent permanent Delivery verifier
eligibility loss/regrant invalidation is still outstanding; V71 checks current verifier eligibility
but cannot reconstruct temporary historical losses. External recipient evidence remains outstanding.

### V72/V73 — verifier continuity and external evidence intake (candidate)

V72 preserves recipient agreement when only verification authority is lost. The existing
invalidation ledger records verification loss, and reconciliation runs before and after
security and relationship changes. Current verification requires continuous membership,
allocation, classification and an eligible role grant dating to the decision. Pre-V72
verification decisions require reconfirmation; original history and agreements are preserved.
V73 records confidential external identity and evidence reference, authenticated recorder,
criterion revision, Project version and timestamp. Only eligible Delivery personnel may
record evidence on pending setup Projects. The write advances the Project version and
creates draft history. Evidence is not an authenticated agreement or verification, is not
returned by general reads, and does not change readiness or lifecycle. External evidence
review, scoped retrieval, actual document storage and operational-stage acceptance remain
separate requirements; this migration does not authorize an external-recipient substitute.

### V74/V75 — confidential evidence review and operational Project reads (candidate)

V74 provides criterion-scoped paginated evidence reads for currently eligible allocated
Delivery personnel only, with immutable access history and a minimal denial audit. Review
requires a different currently eligible Delivery actor, a current criterion revision and
mandatory reason; one immutable decision per evidence record. A later recorded replacement
on the same criterion and current revision can supersede an earlier record with mandatory
reason, by its authenticated recorder. Supersession is append-only and forward-version-only;
original evidence and reviews remain historical. Stale and superseded records are explicitly
identified and no evidence review changes authenticated agreement, verification or readiness.
The policy uses existing Delivery authority, not a new global role. Independent external
identity validation, document storage and delivery-stage acceptance remain separate work.
V75 enables effective appointed PM finalized Project metadata reads and allows evidence intake
in finalized PLANNED/IN_PROGRESS, retaining all V73 version and criterion checks. No lifecycle
transition, new global permission, actual delivery acceptance or management replacement is
introduced. V67 management replacement and succession remain management prerequisites. Tests extend
existing disposable DB and authenticated HTTP publication fixtures for evidence review,
self-review denial, supersession, confidential access and operational reads/intake/scheduling.

### V76 — planned Project Manager replacement (candidate)

V76 enables a planned replacement by an eligible ORG_ADMIN with the existing
PROJECT_MANAGER_APPOINT permission, for PENDING_SETUP and finalized PLANNED Projects.
The existing PM role remains global; the outgoing manager loses this Project's appointment,
not unrelated role grants or other Project assignments. The replacement must be an eligible
HUMAN with current PM read/update/allocation authority, no PAD management assignment, no
Development Team membership on this Project and no self-appointment. Existing acting or
alternate periods block this command until their protected succession handling is implemented.
The shared security lock precedes sorted credential locks and row locks; stale versions fail.
The prior permanent period closes once with attributed reason and an identical boundary time
for the new permanent period. Projection, version, draft snapshot and replacement audit are
atomic. V70/V72 acceptance invalidation continues to reconcile eligibility changes. History is
append-only; runtime direct table writes remain prohibited. No lifecycle transition is enabled.
The authenticated POST /api/projects/{id}/appointments/project-manager/replace reuses the
strict relationship request DTO, existing error mapping and restricted datasource.
Disposable PostgreSQL and HTTP fixtures cover authorization, conflict, stale writes, race,
projection/history, former manager access, CSRF and actor spoofing. PAD replacement, emergency
succession, future lifecycle stages, Team replacement, and new conflict reconciliation remain management integration.


### V77 — planned PAD Manager replacement (candidate)

The existing permanent PAD appointment covers the organization-wide section. V77 retains the
V67 context-Project command convention, with a separate current appointment read and replacement
command. Only ORG_ADMIN with PAD_MANAGER_APPOINT may read the replacement token or perform the
handover. Pending Setup and finalized PLANNED contexts are supported; other lifecycle states and
archived Projects are not opened. Expected appointment ID and context Project version are both
mandatory; a different context Project cannot bypass the section-wide stale-appointment check.
The shared security lock precedes ordered credential locks and row locks. Candidate eligibility
retains V67 active HUMAN, PM/AUDITOR and PAD conflict protections, and forbids self-appointment.
The outgoing permanent assignment closes once, its provenanced role grant is revoked if still
unrevoked, and the replacement receives a new assignment and exactly one provenanced grant.
A previously revoked grant is retained without duplicate REVOKE history; explicit authorized
reappointment is not automatic succession. All six existing PAD permissions must resolve for the
replacement before commit. Only the context Project's version is advanced. Role grant/revocation,
assignment periods, Project snapshot and immutable replacement event are one transaction.
GET /api/projects/{id}/appointments/pad-manager returns the current token and Project version;
POST on the /replace suffix requires expectedAssignmentId, targetId, version and reason.
Runtime roles retain no direct history or management mutation grants. Existing PM, Team and
lifecycle protections remain unchanged. Tests exercise cross-Project replacement races, stale
requests, provenance, already-revoked grant handling, privilege boundaries and authenticated HTTP.
Emergency alternate designation, automatic succession and security-triggered appointment closure
remain alternate designation, succession and revocation. Task-level self-review, later lifecycle states and notifications remain deferred.


## V78 — protected dormant management alternate designation

The ORG_ADMIN appointment permissions protect PM (Project) and PAD (section) alternate reads,
designations and removals through the existing Pending Setup / finalized PLANNED context.
Slots 1 and 2 retain immutable assignment IDs and period history. A change requires a current
permanent incumbent token, the context Project version and an exact empty/occupied slot token.
The global security lock serializes PAD changes across Projects; no runtime table grants are added.
The designation never grants an RBAC role or acting authority. PM candidates already require the
underlying PM permissions and must not have a Development membership conflict on that Project.
PAD candidates must be active HUMAN users without incompatible PM, PAD or AUDITOR authority.
An eligible dormant PAD assignment does not disqualify itself in the read-time eligibility check.
The operation records an immutable actor/reason/version event; the closed period cannot be rewritten.
Planned replacement retains unrelated dormant slots; an alternate selected for a permanent appointment
must first be explicitly removed from its dormant slot. No automatic activation is enabled.
Read-time eligibility is advisory and must be rechecked at activation. V79/V80 must implement acting
appointments, immediate security revocation, stale designation reconciliation, vacancy handling and
notifications. Until then do not treat an alternate as an operational emergency successor.

### V79 protected emergency management succession

- An ORG_ADMIN with the existing scope-specific appointment permission may request emergency activation using the current Project version, incumbent assignment ID and a mandatory reason. The database verifies actual current incumbent authority; a reason alone is not evidence of an emergency. A healthy incumbent requires the planned replacement path.
- Only the first currently eligible designated alternate is selected. The request cannot select a target. Self-activation and stale tokens are rejected. The global security lock and ordered credential locks serialize cross-Project PAD and Project-specific changes.
- The incumbent and consumed alternate periods close in the same transaction as creation of a distinct ACTING appointment. PM authorization requires the Project pointer and active assignment; PAD authority requires a provenance-linked role grant. A prior PAD grant is revoked if still open, and a new acting grant is created and checked against all six PAD permissions.
- The immutable succession history records the incumbent, consumed alternate, acting appointment, original priority, actor, reason, timestamp and context Project version. PAD role history and provenance remain append-only. No direct runtime table grants are added.
- Planned permanent replacement or confirmation of the acting manager by another authorized administrator uses the established replacement endpoints. Remaining dormant alternates keep their original priorities. PAD appointment reads expose assignmentType; alternate reads use the current permanent or acting assignment ID.
- V79 covers Pending Setup and finalized PLANNED Project contexts. If no eligible alternate exists, the explicit operation rejects the request atomically. V80 must integrate security-driven automatic closure, vacant scope handling, account and RBAC reconciliation, and notification production; V79 does not claim those behaviors. Later Project lifecycle support belongs to subsequent workstreams.
- Acceptance: healthy-incumbent rejection, unauthenticated/unauthorized/CSRF rejection, priority fallback, stale and concurrent requests, role provenance, immutable history, acting scope, and planned confirmation through existing protected commands. Persistent deployment requires separately verified migration and privilege cleanup.

### V80 — Security-driven management revocation (security reconciliation)

Existing protected RBAC and Team account-lifecycle commands reconcile management periods in the same transaction, with the shared security lock and a private restricted-owner reconciliation function. Emergency loss selects an eligible dormant alternate or records a vacancy. Planned account departure closes invalid assignments without automatic activation; this proposed policy requires business review before persistent deployment. Explicit role revocation is treated as a security event when management eligibility is lost. Historical appointment closure prevents restoration through role regrant or draft creator fallback. Vacancy recovery uses protected ORG_ADMIN appointment operations; finalized recovery is limited to PLANNED projects with previous appointment history. The immutable revocation history is a future notification integration source, not delivered notifications. This migration remains subject to disposable database acceptance and management integration security/concurrency reconciliation.

### V81 — protected Project Team removal and replacement

Project Managers manage Development participation; PAD Managers manage Review, Returned and Delivery participation. The protected command closes the exact current participation once and records actor, reason, version and optional replacement. Replacement uses the same Team function and validates eligibility and independence under the shared security lock. Existing acceptance continuity triggers remain active. Pending Setup and finalized PLANNED are the only supported contexts; removing the last required function from a finalized Project is rejected. This is a conservative candidate policy pending review; later lifecycle operations, automatic security-driven Team reconciliation and full temporal acceptance remain separate requirements.

### V82 — protected temporal participation history

Management and Team participation periods use half-open `[start,end)` intervals. V82 validates existing history before enabling new constraints; it rejects inconsistent history without rewriting it. Finite timestamps and attributed closures are required. In one management scope, permanent and acting incumbent periods cannot overlap; overlapping same-person assignments and duplicate alternate-priority periods are also prohibited. Different dormant alternate priorities may coexist with each other and an incumbent. Team participation periods cannot overlap for the same Project and Team, even after reclassification; distinct Teams and Projects retain their existing reuse rules. Exact adjacent handovers and zero-duration closed periods remain valid. V79/V81 immutable closure and existing audit records remain authoritative. The existing shared security lock serializes relationship writes; new temporal checks require the application's default Read Committed isolation (PostgreSQL Read Uncommitted has the same semantics). Snapshot-isolated insertion is rejected rather than evaluated against stale history. A temporal check violation remains compatible with V80's emergency vacancy fallback. No new extension, public API, direct runtime grant or lifecycle transition is introduced. Cross-scope and membership conflict reconciliation, complete history read/reporting surfaces and wider operational acceptance remain separate requirements. The legacy V53 regression fixture explicitly verifies overlap rejection before simulating an impossible state in a rolled-back disposable transaction to retain defensive predicate coverage.

### V83 — Project independence reconciliation

V83 checks open effective PM/PAD appointments and open Project Team participation against current membership in both directions. New management appointments, Team allocations/replacements and membership insertions cannot introduce PM membership in a managed Development Team, simultaneous effective PM/PAD appointments, or shared Development and Review/Returned membership on a Project. Delivery remains exempt from the latter restriction. Dormant alternates remain subject to existing designation and activation eligibility checks; V83 does not grant dormant authority or automatically remove alternate designations when membership changes. Existing conflicts cause migration failure, without changing historical records. All insertion paths share the established security advisory lock and Read Committed snapshot restriction; closure is not blocked by independence checks. A check violation rolls back the conflicting operation without changing existing authority or membership. Existing protected command authorization and audit mechanisms remain intact; durable audit of rejected cross-module membership attempts and additional appointment/activation/HTTP tests remain consolidated acceptance work. No public function grants, dependency or new API introduced.

### V84 — Assigned draft archival

Extends the existing protected draft ARCHIVE operation, retaining effective Project Manager authorization, version checks, mandatory reason and the unassigned creator boundary. Atomically closes all open Project-scoped management appointments (including dormant alternates) and Team participation periods, clears the current PM pointer and archives the draft with its existing immutable draft history. Closure reason uses the existing OTHER participation code and mandatory archive comment. Existing V70/V72 reconciliation triggers remain active. PAD section-wide appointments, organization-level grants, Team membership, and historical evidence are not removed. Archived Project relationship inserts are rejected; existing archived records with open relationships cause migration failure instead of silent repair. A vacant formerly assigned draft remains unavailable to its historical creator; a separate administrative recovery policy is not introduced. Historical access for formerly assigned managers and dedicated archival reason catalog review remain consolidated acceptance items.

### V85–V87 — Coordinated foundations

V85 adds an independent archive postcondition rejecting archival with open Project-scoped appointments or participation. It does not close management integration: durable denial audit, HTTP/PAD/alternate coverage, concurrency and isolation compatibility remain open. V86 defines and enforces the approved lifecycle adjacency matrix, including hold/resume to the saved state; V71 continues to deny all operational transitions beyond initial finalization. V87 adds a restricted, immutable notification event catalog; codes are candidate internal identifiers, not recipient policies. No notifications are emitted. Routing, authorization, transport and event coverage reconciliation remain future work.

### V88 — Cross-module denial auditing and archival acceptance

The protected Team join command catches only the V83 independence check violation, rolls back its attempted membership and success events, records a confidential Project governance denial, and returns a null sentinel. The repository translates the sentinel to SQLSTATE 23514 after the standalone database command returns. Other check violations are rethrown. Audit durability requires the existing standalone restricted datasource transaction boundary; caller-controlled outer rollback is not autonomous audit. Tests verify committed denial counts, runtime audit mutation denial, concurrent archival and dormant alternate closure. management integration remains open for other denied-operation paths, additional HTTP/PAD/evidence and succession coverage, isolation and policy reconciliation, and persistent runtime acceptance.

### V89 — Project Team conflict denial auditing

Preserve the V81 protected Team command and audit selected business conflict rejections in its exception subtransaction. Return -1 only for recognized check violations, null for authorization denial, and a nonnegative version on success. The repository translates -1 to SQLSTATE 23514 after the standalone command returns. No new runtime privilege or audit catalog operation is introduced. Stale versions and malformed requests retain their original exceptions. Tests verify durable replacement rejection, unchanged active participation, and explicit rejection of snapshot-isolated management insertion. Outer transaction rollback remains outside the durable audit guarantee. management integration remains open for remaining policy reconciliation, positive HTTP/PAD, acceptance continuity, succession and integrated acceptance evidence.

### V90 — Management integration acceptance

Management commands audit recognized check violations inside an exception subtransaction, after retaining the global lock. Authorization denials retain null, numeric success versions remain nonnegative, and text success is JSON. The dedicated conflict sentinel is translated to SQLSTATE 23514 by the restricted JDBC repository after the standalone command returns. Malformed requests, stale versions, unexpected failures and unsupported transaction isolation are not translated to success or concealed. No new role grants, direct audit access or changes to earlier migrations are required. An outer transaction rollback is outside the durable audit guarantee; command services must retain their standalone transaction boundary.

management integration traceability and residual policy decisions:

| Requirement | Implementation/evidence | Acceptance boundary |
| --- | --- | --- |
| Permanent/acting PM and PAD; scoped authority and role provenance | V76/V77/V79/V80; ProjectCommandIntegrationTest replacement, emergency, vacancy, revocation and HTTP tests | PM scope Project; PAD scope organization section. Former manager loses current access. Historical personal access is not granted by default. |
| Dormant alternate priority and eligibility | V78–V80/V83; existing role-revocation test plus verifyChangedAlternateEligibility | No effective authority before activation, ineligible first candidate skipped, second selected. Dormant membership conflict does not end designation automatically; recheck before activation. |
| Independence | V67/V76–V83; membership conflict, assignment and replacement tests | Reject conflicting Development vs Review/Return relationships; no new exception authority. Delivery is not globally mutually exclusive; recipient/verifier separation remains enforced. |
| Project Team allocation, temporal history and loss of verification continuity | V70/V72/V81/V82/V89; verifyPadDeliveryReplacementHttp and verifyDeliveryReplacementContinuity | Authorized acting PAD replacement, other roles denied, old verification invalidated, agreement and historical external evidence preserved. |
| Rejected membership, allocation and management commands | V63/V88–V90; SQL and HTTP denial tests | Durable after standalone commit for explicit known conflicts/authorization denials. Pre-service rejection, malformed input, stale version, unsupported isolation and outer rollback are not promised durable business-conflict audit events. |
| Archival | V84/V85/V88; concurrent archival and dormant closure tests | Terminal draft archival; closes Project relationships, preserves global roles and section PAD. No creator fallback for a previously assigned vacant Project. |
| Temporal/concurrency | V82/V83/V89; shared lock, version races and snapshot isolation rejection | Read Committed supported; snapshot-isolation relationship insert rejected rather than unsafe compatibility. |
| Final acceptance | Focused/full Maven, strict Quality Gates and independent persistent verification | Local integration tests cover actual known commands; persistent migration and policy sign-off remain required. |

Policy review: the conservative existing behavior is retained without silently granting exceptions, historical access or expanded lifecycle actions. Confirm whether justified independence exceptions are allowed, whether a dormant alternate should be withdrawn rather than skipped when newly conflicting, whether former managers need separately authorized historical access, whether Read Committed-only insertion is acceptable, and whether planned/security-driven departures, last Delivery removal and archival reason catalogs need further requirements. The approved emergency-only activation and immediate security revocation remain unchanged. lifecycle integration owns operational lifecycle transitions and notifications owns routing/delivery; delivery and closeout owns final delivery acceptance and closeout. The candidate is not formal management integration closure until the requirements and residual decisions are accepted.

### Lifecycle foundation acceptance (V86/V90 baseline)

lifecycle integration adds regression coverage for the existing transition predicate (280 input combinations, including all saved-state resumptions, null and unknown inputs, terminal states, and cancellation), enabled trigger and restricted runtime privilege checks. The V71 finalization history test additionally attempts a matrix-legal PLANNED to IN_PROGRESS update as the protected function owner and requires rejection with SQLSTATE 23514, unchanged version/state and unchanged status history. No new migration or runtime authority is introduced. Acceptance is pending the focused/full disposable database tests and strict Quality Gates.

Lifecycle integration must introduce protected execution, interim review and hold/resume/cancel commands together with command-specific authorization, locking, optimistic versions, history and explicit saved-state immutability while on hold. V86 alone does not prevent changing the saved resume state in an unchanged ON_HOLD row; operational HOLD remains unreachable under V71. Lifecycle integration then add final review, returned deficiencies and transition security; lifecycle integration reconciles the complete lifecycle. Delivery and completion business gates remain delivery and closeout. No direct runtime mutation or history insertion is authorized by this migration or verification procedure.


### Operational lifecycle, interim review and recovery (V91–V93)

V91 extends existing append-only Project status history with the previous and resulting version, operation and saved resume state for operational events. Publication history is unchanged. An operational transition requires a matching history event, current authority, the V86 adjacency predicate, exact allowed field changes and optimistic version. The private writer is not executable by runtime roles. The new command cannot set a client-supplied target status. Cancellation metadata and HOLD resume state cannot be edited independently of a transition. START/RESUME recheck the current execution-stage PM, Development Team allocation/classification/leadership, and independence conditions. Finalization prerequisites were already evaluated at publication; future-stage eligibility and recipient evidence remain stage-specific rather than global execution gates. Read Committed is required for new runtime commands. Final review, Returned correction, Delivery and completion transitions remain closed.

V92 records immutable interim review REQUEST, ASSIGN and COMPLETE events. PM requests, current PAD Manager allocates or reassigns an incomplete review to an eligible independent Review Team, and a currently eligible member of the latest assigned Team records findings and recommendations. The requester, coordinating manager and Development Team members cannot complete the review. All mutations are versioned and require IN_PROGRESS, without changing lifecycle state. Read is restricted to the current PM, effective PAD Manager and eligible members of the latest assigned Team; former authority alone is insufficient. Team Lead individual Task allocation belongs to Task management; this is Team-level allocation and consolidated interim findings, not a final acceptance decision. No review can be completed twice or reassigned after completion. No client-supplied actor or audit metadata. Exact review assignment/report authority is a candidate interpretation of 13.12 and must be confirmed.

V93 enables the restricted lifecycle command and extends existing management integration management replacement, alternate, recovery, succession and Team replacement operations to nonterminal finalized Projects, without editing V1–V90. Immediate PM security revocation still closes authority; eligible emergency succession is attempted, otherwise the verified V80 vacancy path clears the pointer and places the Project on HOLD. An eligible replacement can be appointed while ON_HOLD, but explicit resume is required. Verified Team ACTIVE-to-INACTIVE events place affected IN_PROGRESS Projects on HOLD if a current Development allocation is no longer eligible. Each Project is checked separately under the shared lock. The selected conservative execution gate requires all open Development allocations to be eligible. Reactivation does not automatically resume. Future-stage Review/Returned/Delivery Team losses do not automatically halt development; operations requiring those functions are blocked and later notification/operational integration remains lifecycle integration/notifications/integration verification. Terminal lifecycle states are not reopened. Management and Team records remain historical; cancellation does not archive or delete them.

Candidate policy requiring explicit ratification before persistent deployment (13.03): current effective PM starts, holds and resumes; current ORG_ADMIN with existing PROJECT_READ may cancel, with no SYSTEM_ADMIN business authority and no PM cancellation authority. This uses a command-specific role predicate, not new generic permissions. Existing hold/cancellation reason catalogs are used with mandatory comments. Resume from PLANNED or IN_PROGRESS requires current execution eligibility and explicit reason; future-state resumption must be opened only with the corresponding lifecycle integration/lifecycle integration/delivery and closeout stage-specific gates. Resolution of manually reported blockers is attested by the authorized PM's reason; a separately modeled blocker register and broader security-loss reconciliation are not implemented. The automatic Development Team loss trigger observes protected lifecycle changes; comprehensive role expiry, other eligibility loss and repeated return cycles remain lifecycle integration/lifecycle integration/integration verification. Notification routing and delivery remain notifications. No new Maven dependencies, broad runtime DML, or direct history access.

Acceptance additions: race HOLD and reject stale version; check immutable saved state even under protected owner; execute START and independent review request/assignment/completion; deny self-review, wrong scope and actor injection; check real HTTP/CSRF; verified Team loss, blocked resume, Team recovery and explicit resume; security vacancy, eligible manager appointment and explicit resume; terminal cancellation, history and metadata; existing management integration HTTP regressions exercise operational states. Require disposable PostgreSQL focused/full Maven and strict local Quality Gates before acceptance. Policy ratification, persistent upgrade/validation and actual local test results remain required; no claim that candidate has already passed them.

### Expanded lifecycle design — partial implementation (V94–V96)

V94 expands HOLD/resume authority to ORG_ADMIN, requires a current independent Review Team leadership appointment for interim completion, and allows execution with at least one eligible Development Team subject to existing independence checks. V95 records system-verifiable blocker episodes for automatic HOLD and verifies eligibility on resolution at explicit resume. V96 persists transactional lifecycle and interim review events without notification delivery. All new history is confidential and append-only.

Outstanding: full eligibility-loss reconciliation across mutation paths; dormant alternate eligibility warnings and designation retention; review clarification, findings revision and completed-review amendments; HOLD/cancel request workflows; manual blocker register and independent evidence verification; comprehensive stage-specific gate framework; alert escalation/deduplication/restoration; HTTP and concurrency coverage for new operations. Do not deploy or mark Lifecycle integration accepted until these requirements are implemented and tested. Future-stage business gates and notification delivery remain in their approved later workstreams.

### V97 — Dormant management alternate eligibility alerts (eligibility alerts)

Direct account/role eligibility loss retains dormant Project/PAD management alternate designations; existing activation rechecks remain mandatory. Deferred reconciliation observes final transaction state after account, role, membership and participation/management assignment writes. Confidential append-only events record ineligibility, coverage changes and restoration, with HIGH or CRITICAL severity and source-row provenance; repeated unchanged conditions are suppressed. The new event history is not yet routed through notifications. Existing vacancy-driven slot closure, time-only eligibility expiry, broader role/catalog changes, Team Lead alternate alerts and comprehensive Development Team eligibility reconciliation remain outstanding. No automatic resume or activation is introduced. V97 is a partial candidate, not complete lifecycle integration acceptance.

### V98 — Management vacancy and dormant alternate retention (vacancy reconciliation)

Security-driven vacancy preserves unused dormant PM/PAD alternate periods, including ineligible slots. Existing emergency selection consumes only the eligible selected slot and retains priority ordering, role checks, history, locks and no-self-activation checks. A vacant scope can be recovered through the existing ORG_ADMIN appointment operation with an eligible candidate who has no open slot in that scope. Appointing a retained alternate through the normal workflow requires explicit slot removal after an incumbent exists; direct appointment of an existing slot is not enabled by this migration. V97 alerts remain confidential. No automatic resume is introduced. PM integration coverage checks priority-two succession, critical coverage after selection, vacancy with no eligible successor, and independent recovery without deleting the retained slot. PAD-specific vacancy regression, temporal reconciliation, Team leadership and broader execution eligibility remain outstanding.

### V99 — Deferred Development Team eligibility reconciliation

V99 adds a private, resource-scoped eligibility-loss reconciler. Existing V97 deferred
triggers are reused for attributed account, role, membership and participation losses;
additional deferred triggers cover leadership closure, classification closure and Team
lifecycle loss. The existing immediate Team lifecycle guard remains intact. Final-state
checks use the V94 Development Team predicate and invoke the existing protected
TEAM_HOLD writer only when no eligible Development Team remains. Lifecycle versioning,
blocker history and CRITICAL event creation remain transactional and deduplicated by
the state transition. No automatic resume is introduced.

Candidate coverage: deferred Team loss, protected function privileges, blocker/event
recording and rollback; full regression required locally. Additional direct tests for
each mutation path, replacement concurrency, temporal expiration, actorless reconciliation,
Team Lead alternate alerts, restoration before resume and remaining succession requirements
are not complete in this migration. Existing immediate Team-loss semantics are unchanged.

### V100 — Temporal eligibility observation

The protected system sweep observes elapsed PM, PAD and Team Lead role grants and records immutable role-expiration events and affected management, leadership and executing Project relationships. V97 alternate eligibility is reevaluated on every sweep. The existing current-time permission predicates remain authoritative even before the sweep. No role or relationship is revoked by the observer. The opt-in Spring scheduler uses the existing RBAC runtime connection and accepts no user or actor identity. Enable `epms.project.eligibility.automatic.enabled=true` together with `epms.rbac.enabled=true`; initial and fixed delays default to 30000 ms.

Automatic vacancy remediation and HOLD on clock-only loss remain open: existing lifecycle and management history require an attributable actor, so V100 records SYSTEM observations rather than impersonating one. The protected human remediation paths remain unchanged. Notification delivery remains notifications.

### V101–V102: Team alternate coverage and temporal system reconciliation

V101 records confidential, immutable Team alternate coverage snapshots, with HIGH for one eligible alternate and CRITICAL for zero. Dormant emergency-deactivation designations remain historical/live slots but ended memberships cannot convey authority. V102 extends the V100 opt-in reconciliation sweep with protected SYSTEM-attributed PM succession, vacancy HOLD and execution eligibility observations. No synthetic human actor is used; expiration provenance links automatic management changes to observed expired grants. A recovered Project still requires an explicit authorized resume. Existing appointment-linked PAD and Team Lead roles are indefinite; their security-driven command paths remain in effect. The scheduler must be explicitly enabled for continuous observation. Deferred mutation triggers and periodic sweeps observe coverage changes; actual notification routing/delivery belongs to notifications.

Candidate acceptance includes retained alternate priority, temporal vacancy HOLD, system attribution, explicit resume, confidential Team coverage, restoration, idempotency and transaction rollback. Dedicated concurrent succession races, PAD recovery acceptance and operational scheduler deployment remain to be verified.

## V102 consolidated execution acceptance candidate

Integration verification: retain V1–V102 unchanged. Extend the existing Project integration fixture to cover PAD vacancy with two ineligible dormant designations, reject ineligible appointment, restore one designation and race two authorized recovery requests. Verify one permanent appointment, one linked grant, retained unused slot and original history. Exercise protected atomic final Team Lead replacement while a Project executes, flush deferred constraints and verify unchanged lifecycle/version and no blocker. Race two independent runtime expiration sweeps against a committed PM vacancy fixture; verify exactly one acting successor and retained unused alternate. Exercise the actual opt-in Spring scheduler against disposable PostgreSQL using the restricted RBAC JDBC connection and verify disabled startup, repeated scheduled expiration observations and SYSTEM provenance.

The scheduler remains opt-in for persistent environments; enable only as part of approved deployment using `epms.rbac.enabled=true` and `epms.project.eligibility.automatic.enabled=true`. Full Maven and strict Quality Gates are required in this migration or verification procedure. Local disposable acceptance is distinct from persistent deployment and final lifecycle integration acceptance. No new migration or runtime grants.

### acceptance correction R1

The first consolidated run exposed cross-test fixture contamination: a committed concurrent-sweep test created the single organization before other methods attempted to create theirs. Each Project command test now uses a separate database cloned from the fully migrated, empty Testcontainers template. Privileged fixture connections and restricted runtime connections, including scheduler and worker threads, use the same per-method database. Test methods run sequentially; explicit concurrent worker operations are unchanged. All databases are disposable and removed with the container. The production single-organization constraint, security functions, migrations and assertions remain unchanged.


### coordinated candidate — V103–V105

- V103: independent interim follow-up histories, clarification response, draft finding revisions, completed-review
  amendment proposal and lead decision, and management escalation with ORG_ADMIN acknowledgment. Effective findings
  remain unchanged until approval. Interim lifecycle remains IN_PROGRESS; direct completion cannot bypass recorded draft revisions.
- V104: PAD/assigned Team Lead HOLD requests and PM/PAD cancellation requests. PM or ORG_ADMIN decides HOLD;
  ORG_ADMIN decides cancellation. The protected lifecycle writer executes approvals atomically; rejection does not transition.
- V105: scoped manual blocker reporting, assignment/reassignment, resolution and evidence, verification/rejection,
  append-only history and applicable-stage blocking. Security, financial and CRITICAL verification must be independent.
  Existing eligibility blockers are not editable by manual commands. Resume remains explicit; unsupported future stages fail closed.
- All new operations reuse the global advisory lock, Project optimistic version, role predicates, denial auditing and
  transactional notification recording. Runtime has EXECUTE on protected entry points, not direct history table access.
- Manual blocker reporting and responsibility are limited to eligible PM, PAD, ORG_ADMIN or assigned Team Leads;
  verification is PM/PAD/ORG_ADMIN. Lead may approve a completed-review amendment they proposed, since the approved
  policy requires independent review authority and formal lead approval, not a second Review Team Lead. No external delivery yet.
- Lifecycle integration will implement and test IN_REVIEW/RETURNED transition and resume gates; DELIVERED gates belong to delivery and closeout.
  This is a candidate, not evidence of acceptance. Dedicated concurrent new-command and scheduler/persistent deployment
  acceptance must be verified before formal closure. notifications owns external notification delivery and recipient routing.

### V103–V105 correction R1

The first focused run exposed a PL/pgSQL identifier collision in V103: the follow-up history row variable `r` shadowed the security grant alias `r`, causing SQLSTATE 42703 when evaluating `r.role_id`. Rename the row variable to `v_reference` and the grant alias to `grant_row`; preserve the complete authorization predicate and the existing denial tests. V103 is not persistently applied (persistent schema remains V90); update only its candidate checksum. V104 and V105 are unchanged. Local focused retest remains required.

### V103-V105 consolidated local acceptance candidate

The corrected V103 migration and the unchanged V104/V105 migrations passed focused local validation (22/22, reported by the developer). This batch adds acceptance tests without changing production source or migration checksums. The existing authenticated HTTP fixture now checks concurrent clarification responses, competing HOLD approvals and competing independent blocker verification, plus amendment approval, cancellation request rejection, denial and explicit resume. The existing database fixture checks rollback of all three workflow histories and their notification events. Full Maven verification and strict Quality Gates are required for this candidate. Future-stage resume gates and persistent deployment remain deferred to the established checkpoints.

### candidate — final review, Returned correction and transition security (V106–V108)

V106 adds a separate immutable final-review cycle. An effective PM requests final review during execution; current PAD assigns an eligible independent Review Team. The first assignment enters IN_REVIEW atomically; a pending request alone does not leave IN_PROGRESS. Members of the assigned Review Team record findings and recommendations; the actual eligible Review Team Lead records APPROVE or RETURN, requiring findings after the latest assignment. APPROVE is not delivery or recipient acceptance and leaves IN_REVIEW for delivery and closeout. Reassignment with a mandatory reason preserves earlier findings/decisions but invalidates their effectiveness and requires fresh independent findings. A returned review cycle cannot be reused. A new cycle can begin after verified correction restarts execution.

V107 records Returned Team assignments, distinct deficiencies, mandatory corrective action, developer/PM evidence submissions and independent Returned Team Lead verification or rejection. The PM may restart only to IN_PROGRESS after at least one deficiency and verification of every recorded deficiency, current correction eligibility and cleared applicable blockers. The originating evidence and decisions remain immutable. A lead cannot verify their own submission. Assignments and history are scoped to the Project and current independent team authority. Current PM, PAD, ORG_ADMIN and appropriate assigned Team personnel can read within scope; historical read access does not grant authority to modify. Team-level responsibility is established; individual Task assignment belongs to Task management.

V108 extends the existing guarded status writer, history constraint, transition evidence, denial audit, notification events and eligibility reconciliation. The new lifecycle transitions require matching immutable workflow evidence at the exact next Project version, with current actor, source/target and prerequisites. The ordinary lifecycle endpoint still allows only START/HOLD/RESUME/CANCEL. Final review and Returned stages have distinct eligibility predicates and applicable manual blocker gates; a Returned resume requires an assigned eligible assessment Team. Deficiencies are required to restart rather than to resume an early-stage assessment. Current-stage eligibility losses trigger SYSTEM-attributed HOLD through the existing deferred mutation paths and scheduled reconciliation, with a durable blocker and critical notification event; restoration never auto-resumes. Clock-only PM expiry reconciliation now includes IN_REVIEW and RETURNED. The original actor remains recorded in the underlying source mutation; automated HOLD is attributed to SYSTEM, not an invented administrator. Entry into RETURNED with unavailable Development eligibility records the return and immediately holds in the same transaction, retaining the saved RETURNED state. DELIVERED/COMPLETED transitions and DELIVERED resume gates remain closed until delivery and closeout.

Candidate coverage: database review/return/restart/re-review, favorable decision without delivery, role denial, scoped history privileges, review-stage eligibility loss/HOLD/restore/resume, Returned HOLD/resume, rejection/resubmission/verification and rollback of workflow/event records. HTTP tests cover concurrent request and restart, unauthorized actions, prerequisite rejection and scoped reads. Full Maven regression, strict gates and complete requirements reconciliation remain required before lifecycle integration acceptance; focused plus strict gates are provided for this migration or verification procedure. Dedicated concurrent review reassignment/decision and multi-deficiency verification races, broader mutation-path coverage, audit source traceability for each automatic stage-loss event, and persistent runtime verification remain consolidated acceptance items. No persistent deployment, Git changes or external notification delivery is performed by the installer.


### consolidated lifecycle acceptance candidate

No new migration is introduced: V1–V108 and their checksums remain unchanged. This batch extends the existing disposable PostgreSQL and authenticated HTTP tests. A second independent Review Team is allocated during setup; competing PAD reassignment and prior lead approval at one Project version must produce one successful event. Fresh independent findings are required after reassignment, and the prior Team loses current review access. Two Returned deficiencies are separately submitted and verified; competing verification commands serialize and an unverified deficiency blocks restart. The database scenario also covers reviewer account deactivation, Returned Team loss, SYSTEM-attributed HOLD, matching blocker and critical event history, explicit resume after restoration, rollback, direct transition rejection without workflow evidence, and protected history immutability. Full Maven verification and strict Quality Gates are required in one acceptance run. Persistent database V90 remains untouched; V91–V108 deployment and scheduler activation/runtime verification are separate authorized operations. DELIVERED/COMPLETED, delivery evidence and DELIVERED resume gates remain delivery and closeout; notification routing/delivery remain notifications. The tests correlate automatic HOLD evidence by Project/version, not an independent source-event foreign key. Final completion depends on local results and the authorized persistent checkpoint.


## coordinated delivery and closeout candidate (V109–V111)

Operational delivery evidence is separate from setup-time acceptance decisions. V109 binds records to the current approved final review, Delivery Team assignment, recipient designation and criterion revision. Training and handover require acknowledgement. Criterion verification requires current agreement and new evidence; acceptance is by the designated recipient or recorded external evidence with independent Delivery review. Re-verification invalidates older operational acceptance. AAR requires scoped attendance, recorded lessons and independent PAD verification before completion. V110 preserves schedule revisions and cancellations, enforcing project date bounds. V111 extends protected lifecycle gates, automatic eligibility HOLD, explicit resume, terminal completion, and transactional notification records. The existing V1–V108 migrations remain unchanged.

Candidate authority decisions for review: PAD assigns Delivery and records DELIVERED; assigned Delivery members record training, verify criteria and record external evidence; the actual Delivery lead records handover; designated recipient acknowledges and accepts or rejects; a separate eligible assigned Delivery member decides external evidence; PM records AAR and completes, PAD verifies AAR. These are proposed mappings to existing scoped permissions, not newly approved policy. AAR attendance requires active PM, PAD, Development lead, Review representative, Delivery representative, and Return Assessment representative when a return occurred. Calendar changes are restricted to current PM or applicable PAD authority. Evidence references are text; attachment storage remains communications; notification routing and delivery remain notifications. Calendar does not synchronize an external calendar. Persistent deployment and scheduler enablement are deferred.

Acceptance candidate: database lifecycle through COMPLETED with internal and external evidence, rejection and renewed verification, eligibility HOLD and explicit resume in delivery/closeout, mandatory AAR and rollback; authenticated HTTP Delivery flow and concurrent scheduling. Run full Maven and strict Quality Gates locally; these are not yet executed for this candidate. Additional edge cases may be identified by acceptance.

### R1 criteria authority regression correction

V111 originally extended V68 rather than the later V80 criteria function and thereby dropped the historical management assignment check. Restore the V80 check for never-assigned draft creators, explicitly limit that fallback to PENDING_SETUP, and retain the new operational read stages and scoped recipient/Delivery authority. A restored PM role without a current appointment does not restore Project authority. The existing vacancy test now verifies denied reads, denied writes, preserved project version, unchanged criteria, denial audit and authorized replacement reads. V111 is not persistently applied; V1–V110 are unchanged.

The original full test run also reported an independent PostgreSQL Testcontainers JDBC startup timeout in RbacLastAdministratorConcurrencyIntegrationTest. Do not weaken that test or treat infrastructure failure as a pass. The R1 validator runs both failed classes first and proceeds to full regression and strict Quality Gates only after both pass.


## consolidated Project notification candidate (V112–V113)

V112 reconciles the immutable Project notification catalog (29 event identifiers) and committed lifecycle, finalization, archival, management replacement, succession/vacancy, participation, and eligibility histories into a protected, read-only source view. V113 adds append-only notification delivery attempts, recipient inboxes, READ/ACKNOWLEDGE receipts, and bounded two-stage critical escalation. Acknowledgment does not resolve a blocker or restore eligibility. The existing authoritative business histories retain resolution evidence; successful notification delivery never mutates Project state. Failures roll back recipient inserts within a separate delivery subtransaction while recording an attempt; retry after 30 seconds uses bounded exponential backoff (maximum five automatic attempts; authorized ORG_ADMIN can explicitly retry). Source and recipient identities form a uniqueness boundary, so concurrent dispatch/retry is serialized with the shared security lock.

Candidate routing policy: current, event-time eligible ORG_ADMIN, current effective PM/PAD for applicable scope, actual eligible participating Team Leads (function-filtered for assurance events), and designated eligible recipients for delivery events. Dormant identities, actor identities, security reasons, evidence, and private comments are never placed in the inbox. Management alternate metadata is restricted to the relevant management scope and ORG_ADMIN. SYSTEM_ADMIN has no implicit Project business read. New appointees do not receive historical notices merely by inheriting a role. Former or ineligible recipients lose inbox/receipt access; immutable delivery history stays protected. Routing is deliberately conservative and requires business review before persistent enablement, particularly notice recipients on assignment removal and delivery-specific subevents. Project in-app delivery is not external email/SMS/push; those transports would need explicit channel/provider requirements. The opt-in scheduler uses the trusted restricted RBAC connection and never a human identity. Default acknowledgement/unresolved escalation thresholds are 15/60 minutes; no automatic resolution. Timing and routing defaults are candidate implementation decisions, not newly approved policy.

communications communication/attachment persistence is not inherently dependent on notifications; integrated communication notifications should use this single protected delivery boundary. Do not invent a second delivery system. communications retains its existing storage, access, file security and audit requirements. Persistent deployment, scheduler activation, notification payload/recipient policy review, broader event-specific confidentiality and recovery testing, and communications integration remain separate acceptance requirements. V1–V111 are unchanged.


## coordinated candidate (V114–V117)

V114 records immutable comments and messages with explicit historical audience, replies and reasoned author-only corrections. Every read and new write rechecks current project scope; prior participation alone is insufficient. Existing project versions and lifecycle states are not changed by communications. A correction cannot replace its audience. V116 integrates normal, body-free communication notices into the existing V113 dispatch, inbox and receipt functions through source-aware recipient checks, excluding nonparticipants and message authors. Existing notifications sources retain their previous routing.

V115 is a **proposed** bounded private PostgreSQL quarantine, using immutable metadata and separate bytea content, size and MIME/signature validation, SHA-256, per-event/project quotas, append-only scan and download history, owner-only scanner attestation, fail-closed download, and opt-in attachment HTTP endpoints. Approval is required before installation because persistent storage and retention are policy-sensitive. The 1 MiB file / 10-file event / 100 MiB project limits are proposed. The candidate does NOT include a live malware scanner, scanner service role, retention/purge mechanism, filesystem or object storage, or arbitrary card/calendar-event attachment linkage. Scanner integration and retention policy are outstanding; never enable attachment upload in persistent runtime until approved and scanner service verified. Test-only scan attestations are not actual malware scans.

V117 adds scoped project metadata search, status/date/team filters, stable bounded pages, management-only portfolio summaries and assurance counts, calendar projections, team project counts and audited CSV with spreadsheet-formula escaping. It deliberately excludes private communication/attachment content, security reasons and sensitive evidence. CSV is a bounded page, not an unlimited organization export. Native XLSX and PDF formats, broader authorized reporting matrix, task-dependent reporting, realistic performance and concurrency acceptance remain outstanding. No new third-party storage, scanning or document-generation library is silently added. This is a coordinated implementation candidate, not formal communications/reporting acceptance.

## V118 — Notification escalation eligibility and retry acceptance

Unacknowledged escalation considers only currently eligible initial recipients, using the V116 source-specific scope; unresolved escalation remains based on the open operational condition, independent of acknowledgment. Existing thresholds, authorization boundaries and immutable histories remain unchanged. Acceptance extends the failed-delivery scenario to five attempts, exhausted automatic retry, concurrent manual recovery, role revocation/regrant and historical receipt preservation; a rollback-isolated stale-recipient fixture verifies that only unresolved escalation remains. Local validation is required. Full recipient matrix and other remaining communications/reporting requirements are not closed by this migration.

## V119 — Coordinated notification, communication and reporting hardening and integrated acceptance

Communication participation and notification source selection now explicitly require a currently active HUMAN with a current active RBAC role, consistent with V113 entry-point authentication. Existing historical audience rows, assignment checks, event timing, retry limits, and escalation policies are not rewritten. Attachment metadata and retrieval use the same effective status: an INFECTED result is permanent for the existing immutable blob; later CLEAN attestations cannot hide it. Missing, size-mismatched or digest-mismatched clean bytes fail closed. A private status helper has no runtime execute grant. Reporting retains V117 authorization and adds aggregate-only history counts for interim review, returned correction and delivery evidence, without exposing evidence text or private communications. New indexes support bounded communication pages and project quota calculations; no performance benchmark is claimed.

Acceptance adds historical due/not-due retry fixtures with real automatic dispatch and production backoff calculation, attachment infection precedence, scoped date/team filtering, expanded report totals, and Department scope plus protected account/Team eligibility changes across communication, notification, attachment and portfolio surfaces. All fixtures are disposable or rollback-isolated. Local Maven and strict Quality Gates must pass before V119 deployment. Scanner integration, retention policy, general card/event attachment target model, notification preferences/reminders, full native XLSX/PDF exports, representative-scale performance, complete requirement traceability, persistent runtime, and backup restoration rehearsal are not closed by this migration. No new dependencies or external services are selected without approval.

## V120 — Routine communication notification preferences

Self-service preferences are actor-scoped, default enabled, and append-only. Only NORMAL COMMUNICATION dispatch honors the preference; all lifecycle, management, high and critical notices remain mandatory. Existing notices and audience membership are unchanged. All eligible recipients opting out is a terminal SUPPRESSED attempt, not a delivery error. Mixed audiences receive notices only when opted in. No-recipient and failure retries retain the existing schedule. Re-enabling does not replay suppressed history. Authenticated endpoints GET and POST /api/project-notifications/preferences use the current session actor, and POST requires CSRF. The database serialization boundary coordinates preference updates with dispatch. No change to notification scope or historical receipt access. Additional rollback-isolated tests cover per-file size and per-event quota bounds, hash attestation mismatch, uploader scope, deterministic portfolio pages and invalid query bounds, and preference denial after account revocation. Local regression, strict scanners and complete Maven verification are required. Calendar dates do not encode times; calendar reminders, external malware scanner, retention/hold/purge, general attachment targets, native XLSX/PDF and full cross-module acceptance remain outstanding.

### V121–V126 coordinated collaboration extension (candidate; acceptance required)

* V121 uses a separate `epms_attachment_scanner` LOGIN role. Only the scanner claim and
  completion functions are exposed to it. Claims are bounded to one attachment, expire after
  two minutes and bind completion to a token and the stored content hash. ERROR stays
  quarantined and retries no sooner than one minute. The existing owner-only fixture
  attestation is not granted to the scanner or application runtime.
* V122 extends the existing attachment table with Project and operational-calendar scope;
  private communication attachments retain their original historical audience. The existing
  size/type limits and aggregate Project quota apply. Calendar attachments follow existing
  event-specific visibility and become inaccessible when the event is cancelled.
* V123 retains metadata, immutable holds and permanent deletion evidence when content is
  purged. Retention starts at the recorded Project terminal timestamp for CLEAN content and
  the first INFECTED attestation for infected content. An ORG_ADMIN with existing PROJECT_READ
  authority must explicitly authorize every hold/release/purge with a reason. No automatic
  purge is enabled. Existing database backups are managed separately from live content purge.
* V124 keeps immutable calendar revisions. An authorized organizational administrator
  configures an IANA timezone through `/api/project-calendar-settings`. The timestamp must
  match the event's date in that zone. Untimed events have no reminders. Timed events default
  to 1440 and 60 minutes before the event; an explicit empty list disables reminders.
  Explicit offsets identify instants across daylight-saving changes. Timezone changes are
  prospective; existing revisions retain their original zone/instant. Only current event
  revisions are eligible for pending reminders; the existing notification dispatch and
  deduplication mechanism is reused. A cancelled event does not deliver pending reminders.
* V125 creates native portfolio page exports via Apache POI and Apache PDFBox; the SQL
  authorization is the existing reporting scope, not the wider search scope. Export
  history records authorized export-data requests, not successful HTTP delivery.
* V126 asserts restricted scanner access to database objects and rechecks that boundary
  before claim/completion. No existing applied migration was modified.

#### Operator configuration (review before activation)

Provision the scanner role as administrator, separately from Flyway, using the existing
restricted-role procedure and a unique password entered interactively. The scanner must
not be a member of any other role. Configure a private loopback-only clamd endpoint on
127.0.0.1:3310, verify current signature data and EICAR detection before enabling scanning.
Do not expose clamd TCP to the network. The opt-in Spring properties are:

- `epms.project.attachments.scanner.enabled=true`
- `epms.project.attachments.scanner.jdbc-url` (the existing local EPMS database)
- `epms.project.attachments.scanner.username=epms_attachment_scanner`
- `epms.project.attachments.scanner.password` (from the protected environment, never Git)
- `epms.project.attachments.scanner.port=3310`
- `epms.project.attachments.scanner.delay-ms=5000`

Retain the existing attachment and notification automation enablement settings. Existing
content remains quarantined unless attested clean. The scanner uses the same Spring
scheduling pattern as existing protected automation, with a separate dedicated connection.
Before enabling native exports, review resolved direct/transitive dependencies, Apache
LICENSE/NOTICE and the PDFBox bundled font license. The candidate versions are POI 6.0.0
and PDFBox 3.0.8. PDFs fail rather than silently substitute an unsupported glyph.
The local test package requires actual scanner checks, strict quality gates, regression,
and dependency review. Do not mark notifications–integration verification complete merely because source installation passes.


## Project integration (V127)

V127 closes the remaining communication and portfolio implementation gaps. Historical Project discussions and message
records remain immutable. New contextual comments cannot reply to another comment; corrections retain their original
resource and audience. Context routes are `/api/projects/{id}/communications/comments/{context}/{targetId}`.
Independent internal messaging uses `/api/messages`, supporting explicit individual/group recipients, current Team
membership and ORG_ADMIN broadcasts. Replies cannot enlarge the original audience. Read/unread and archive/restore
are personal state, not message deletion. Independent messages do not add a new attachment storage scope.
The existing attachment storage and scan controls remain restricted to Project resources. Portfolio count and autocomplete
reuse search authorization, while metrics and exports reuse reporting authorization. All outputs are bounded by existing
page limits. No new service, database role or runtime library is introduced by V127.

The pre-existing ClamAV service must be available locally on port 3310. Enable the existing notification scheduler and
scanner in the private environment (`EPMS_PROJECT_NOTIFICATIONS_AUTOMATIC_ENABLED=true`,
`EPMS_PROJECT_ATTACHMENTS_SCANNER_ENABLED=true`, and `EPMS_PROJECT_ATTACHMENTS_SCANNER_PASSWORD` supplied by the
operator). The scanner URL and username default to the existing local database and restricted scanner role. Never commit
credentials. Configure the organizational calendar timezone through the existing administrator endpoint before scheduling
a timed event. Local validation uses disposable PostgreSQL instances; the persistent database migration uses the existing
migration utility with a backup. Final acceptance is recorded only after execution succeeds.
