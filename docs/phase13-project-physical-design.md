# Phase 13 physical design — B2.1

Baseline C01 `1f21b0d`; V1–V44 immutable. V45 establishes only fixed functional catalogs; no runtime grants, new RBAC roles, Team reclassification or business commands. Existing Teams retain their prior state. No organization must exist when the migration runs.

## Approved scope reconciliation
Private configurable attachment storage with PostgreSQL metadata, local private filesystem, isolated tests, deployment volume or private object storage; authorization, checksum, quarantine, malware screening and retention. PostgreSQL scoped search and reporting; CSV, XLSX and PDF exports; milestones and review/training/acceptance/AAR scheduling. Preserve append-only comments and separate messaging. Storage provider selection and exact retention rules remain implementation decisions.

## Dependency plan
1. V45 fixed functional catalogs: Project Management and PAD; Development, Review, Return Assessment and Delivery. Catalog rows are reference identities, not organization section instances or Team assignments. Only migration ownership; no ordinary access. No automatic reclassification.
2. Project foundation: separate setup and lifecycle, nullable draft dates, normalized unique names, UUIDv7, optimistic version, terminal history; reconcile logical model before migration.
3. Actual sections and naming overrides: organization FK, stable identifiers, scoped names and audit. Team function classification must not allow managers to bypass PAD independence. Resolve assignment cardinality before enforcing it.
4. Protected RBAC and management scopes, participation and succession: preserve V12 baseline until explicit extension; establish compatibility with shared advisory lock (1832,12) and per-user authentication locks. Immediate revocation and stage-specific readiness; no new permissions by catalog presence.
5. Review/acceptance/closeout: separate interim review, immutable final review cycles, delivery within IN_REVIEW, acceptance before DELIVERED, AAR before COMPLETED. Task deficiencies deferred to Phase 14.
6. Shared notifications, comments, messaging, attachments, reports: preserve Phase 12 boundaries. Design transactional event creation before enabling business operations. No automatic notification activation.

## Acceptance for V45
Fresh migration and staged V41–V45 upgrade, reference counts and mapping constraint, runtime privilege denial, unchanged prior Team/security data, migration checksum registry, full Maven regression and local gates. No claim of operational PAD authorization or lifecycle implementation.

## B2.2 — V46 closed Project persistence
Separate setup and lifecycle catalogs, UUIDv7, same-organization actor/manager references, normalized names (including outer whitespace), version column, nullable draft dates, logical `end_date` as due date, cancellation/archive/completion metadata and hold resume state. The guard intentionally allows only draft creation and denies lifecycle transitions until protected commands exist. No runtime grants. Status history is append-only (including truncate protection); trusted future commands must write it atomically. Completion timestamp generation, optimistic compare-and-set, eligibility, transition enforcement, name similarity review, objectives and acceptance criteria are later command requirements, not enabled by V46. Reason seeds are provisional technical defaults, not a final organizational taxonomy. No task scheduling enforcement or effective PAD authority. Tests cover fresh schema, draft identity, normalized uniqueness, invalid dates, disabled transitions, deletion and runtime privileges; staged upgrade preserves previous data.

## B2.3 — V47 organizational terminology foundation
V47 initializes two default sections for existing organizations, with UUIDv7, same-organization references, normalized section-name uniqueness and version persistence. Fresh organizations created after migration require explicit trusted initialization; B3 must integrate this atomically into organization provisioning before exposing section operations. Naming history is closed to all writes until protected rename commands can write it atomically; fixed V45 catalogs reject mutations. Team classification persistence uses one section/function per Team as a proposed independence boundary; project participation remains many-to-many and existing Teams are not classified automatically. Reclassification policy and historical assignment operations remain to be reconciled before enabling classification writes. All new tables are closed to ordinary runtime roles. No effective PAD roles, naming commands, default restoration or classification commands are enabled.

## B2.4 — V48 closed management and participation foundation
Management appointments use a single scoped relationship table, with Project or PAD section scope, permanent/acting/alternate types, temporal endpoints, same-organization actors and partial unique indexes for current appointments, users and alternate priority. Participation is many-to-many with a current unique Project–Team pair, same-organization classification reference and mandatory end reason/comment; reason seeds are provisional. All relationship writes are blocked until protected operations exist. No RBAC grants or automatic appointments. Historical rows and current projection `projects.project_manager_user_id` must be maintained atomically by future commands. The classification FK intentionally prevents changing a referenced classification; before enabling reclassification, reconcile with historical classification periods. Cross-scope PM/PAD incompatibility, eligibility, overlap prevention for backdated periods, acting/alternate atomic activation, actor authorization, security revocation, history-writing and locking remain B3/B5 requirements. V48 tests verify closed writes, seed counts, empty relationships and runtime denial; positive appointment and participation scenarios must be tested when protected writers are enabled.

## B2.5 — V49 physical and security reconciliation

Review baseline C05 `5fffe37`: V1–V48 registry SHA-256 values match the original collection, supplement and generated migrations. V49 fixes mutable setup/lifecycle catalogs, adds explicit Project truncate protection, and closes status-history INSERT until a protected lifecycle writer exists. Existing UPDATE/DELETE/TRUNCATE history protection remains. No new runtime privileges, extensions or owners. Tests verify migration ownership, PUBLIC ACLs, guard execution restrictions and negative mutation scenarios. The local validator additionally verifies the full migration inventory and registered hashes.

### Outstanding requirements and release prerequisites

| Finding | Required resolution before enabling affected operations | Owning batch |
|---|---|---|
| Current PM projection can diverge from appointment history | Protected atomic assignment/projection writer; active or acting eligibility and revocation; test stale projections | B5 |
| Partial unique indexes constrain current rows only | Enforce nonoverlapping periods per scope/type, alternate priority and user; participation periods per Project/Team; concurrency and historical negative tests | B5 |
| Classification FK pins a single Team/function row | Introduce immutable temporal classification identity before enabling reclassification, preserve old participation references; no auto-classification | B3/B5 |
| Fresh organizations lack default section initialization | Atomic provisioning and default restore, version compare-and-set, append-only naming history | B3 |
| Management assignment scope does not enforce cross-scope incompatibility | PM/PAD incompatibility (including alternates), active HUMAN eligibility, actual authority and separation; strict/conditional conflict policy | B3/B5 |
| Dormant alternate activation conflicts with same-user current unique index | End dormant period and create acting appointment atomically; no planned emergency activation | B5 |
| Reason catalogs provisional; status history reason code has no catalog FK | Reconcile reason taxonomy and protected event validation before transition commands | B6 |
| Status/setup flags, dates and version alone do not implement readiness or terminal lifecycle | Protected finalization and transition commands, atomic history, immutable terminal facts, permitted archival, explicit resume | B4/B6/B7 |
| No effective Project/PAD permissions or API | Explicit protected command grants and scoped reads, no table grants, no implicit admin override | B3 onward |
| Remaining logical entities not yet physical | Schedule/milestones, review cycles, acceptance/closeout, governance, communication and attachments by owning batches | B4–B10 |

### Locking contract for subsequent protected writers

V12/V13/V15 and V28–V43 use shared security advisory transaction lock `(1832,12)`. V42 explicitly acquires this before per-user credential lock `hashtextextended(user_id::text,82302026)` and then user row locks. Project writers that interact with security, Team eligibility or assignments must acquire shared lock first, required per-user locks in deterministic UUID order, then affected rows in a documented deterministic order. Recheck authorization/eligibility after locking; never acquire shared lock while holding per-user or affected row locks in an incompatible order. This is a proposed integration contract to test in B3/B5, not an implemented concurrency guarantee. V38/V39 notification dispatch uses separate `(1832,38)` lock; avoid calling dispatch inline while holding business/security locks. Write durable events transactionally and dispatch separately, with cross-module deadlock/revocation tests in B5/B8. Existing functions remain unchanged. New protected functions must have dedicated reviewed ownership, fixed safe search_path, PUBLIC EXECUTE revoked, narrowly scoped runtime EXECUTE and tests for indirect grants.

Persistent development database application remains separate from disposable acceptance; inspect migration utility target, current inventory, owner/ACL audit and backup before applying. No production or persistent migration is executed by this batch. B2 closes only the intentionally closed physical foundation; operational requirements remain pending in the table above.

## B3.1 — V50 PAD catalog and closed assignment foundation

Adds the approved eighth role and fourteen permission definitions/mappings, preserves V12 grants, blocks all PAD role assignment inserts and excludes PAD from the generic effective permission view. No new runtime table grants or owners. Existing Team visibility and notifications remain unchanged until appointment-scoped integration. See `docs/security/rbac-permission-matrix.md` for the approved catalog extension and remaining activation requirements.

## B3.2 — V51 protected section terminology

Default sections initialize transactionally on organization insertion. A protected RBAC-runtime command requires a current eligible ORG_ADMIN with the terminology permission, checks organization scope and optimistic version under the shared security lock, and appends old/new terminology and actor history atomically. Restoration resets name and title, preserving description. Exact normalized uniqueness remains enforced by V47. The existing restricted RBAC function owner receives narrowly scoped table privileges; temporary migration elevation is recorded in the registry. Runtime identities receive no table grants. Java authenticated actor binding, simultaneous transaction testing, similar-name policy reconciliation and denied-attempt audit integration remain outstanding before operational release.

## B3.3 — V52 protected Team classification

Classification rows become temporal epochs with one current row per Team, monotonically increasing versions and attributed closure. Participation references the exact epoch using its composite foreign key. V52 refuses unexpected preexisting data in the previously closed tables. The protected command requires an eligible ORG_ADMIN and classification permission under the shared security lock; validates the section/function pairing, rejects archived Teams and blocks changed classification while any active participation remains. Initial expected version is -1; no-op requests preserve the current version. Old records cannot be rewritten or deleted. No direct runtime table grants. B5 participation writers must require current epoch and compatible locking, enforce temporal integrity and recheck management conflicts. B3.5 must bind authenticated actor and B3.6 must verify simultaneous transactions and denied-attempt auditing.

## B3.4a — V53 internal PAD appointment authorization

The internal predicate requires current eligible HUMAN account, active PAD role and permission, current section-scoped permanent or acting appointment, and no current incompatible PM designation or effective generic PM/AUDITOR role. An acting appointment suppresses permanent authority while current; an alternate never confers authority. Only the six approved PAD permissions are accepted. No runtime execution grant is introduced. The existing V50 role and V48 relationship write guards remain closed. Positive tests use rollback-only disposable fixtures, not production appointment operations. The predicate takes the shared security lock and reads current authorization; later protected commands must retain that lock throughout mutation. B3.4b must reconcile scoped Team and personal notification reads and authenticated authorization integration; B5 must implement protected role/appointment synchronization, incompatibility on writes, revocation/closure and audit, and verify concurrent behavior. No live effective PAD authority is enabled by V53.

## B3.4b — V54 scoped PAD Team and personal notification reads

V54 adds a fixed `PROJECT_PAD_OVERSIGHT_READ` bridge owned by the protected RBAC function owner. The existing Team command owner (the migrator in deployed installations) can execute this narrow boolean bridge, but cannot execute V53 directly. PUBLIC and all application, RBAC and bootstrap runtime identities cannot invoke the bridge directly. Team profiles include only current nonarchived PAD-classified Teams for an eligible current PAD appointment; the seven existing role scopes remain unchanged. Personal inbox/receipt commands use separate read-only helpers, preserving explicit recipient identity and all ADMIN/TEAM audience restrictions. A personal notice explicitly addressed to a current PAD Manager may refer to another Team; this does not establish oversight of that Team. Dispatch and notification routing remain unchanged, including their separate advisory lock; generation of PAD oversight notices is B8. Existing operation history now explicitly retains the V37 membership/leadership scope for independently held TEAM_LEAD authority instead of inheriting broader PAD profile access. Confidential audit and administrator alerts remain unchanged. B5 must activate protected management appointments before live PAD-specific visibility is available; B3.5 must reconcile Java/HTTP authorization as needed, B3.6 must verify concurrent revocation, and B8 must implement scoped recipient routing.

## B3.4c — V55 management authorization compatibility

V55 adds a protected role-row trigger without changing existing generic RBAC command signatures, effective permission view, account lifecycle operation or appointment writers. V50 still rejects PAD inserts; V55 prevents conversion of other role rows into PAD, reassignment of PAD rows, validity changes and restoration of revoked PAD rows. Existing PAD revocation remains available and preserves the existing audit workflow. Generic PM grants are rejected if the target has any open PAD management designation (including dormant alternates) or unrevoked PAD role. This conservative rule also covers future-dated or expired but unrevoked PAD grants; an authorized cleanup is required before a PM grant. Existing PM grants without those conflicts remain valid. V53 continues to deny effective PAD authority after account eligibility loss, role revocation or incompatible PM authority. Existing protected account lifecycle revokes roles and sessions and records history; it does not yet close Project appointments or activate successors. B5 must add protected appointment writers, bidirectional assignment compatibility and transactional synchronization, ensure no restoration of stale appointments on account reactivation, and integrate Project succession and immutable management history. B3.6 must verify concurrent changes and lock ordering. The new trigger acquires the shared security lock for PM grants; production writers must obtain that lock before role row locks. No live PAD authority is activated by V55.

### B3.5a — Protected Java governance commands

The Project command repository uses the restricted RBAC JDBC template for V51 and V52. The service resolves the authenticated actor from the current user record and validates request values. Database commands retain atomic authorization and mutation; no primary JPA transaction is assumed to control the restricted datasource. REST exposure and protected reads follow in B3.5b.

### B3.5b — Protected governance reads and REST endpoints

V56 provides explicit current and historical projections through protected RBAC commands. Governance reads initially require the corresponding ORG_ADMIN management permission and current HUMAN account eligibility; no other role gains implicit governance-history access. Missing authorized resources return a sanitized 404; an unclassified Team returns an empty current classification list. History pages have a maximum size of 100 and deterministic ordering. The REST controller uses existing authenticated actor binding, strict JSON DTOs and explicit boxed versions. Real session and CSRF acceptance follows in B3.5c.

### B3.5c authenticated HTTP acceptance

The Project governance acceptance suite uses real form login, session security filters, MVC routing,
restricted JDBC and disposable PostgreSQL through Testcontainers. It exercises the six governance
endpoints, current role and account eligibility, CSRF enforcement, strict payload handling,
optimistic conflicts, history pagination, missing resources and sanitized authorization errors.
The active participation fixture restores the named closed writer guard inside its test transaction;
no production participation writer is enabled. Appointment-specific PAD and Team Lead role matrix
coverage remains assigned to B3.6/B5. Persistent runtime activation was separately verified at V56.

### B3.6a — authorization reconciliation

- Verify all 49 V12/V50 role-permission mappings by exact set comparison.
- Verify the internal V56 governance helper owner, fixed search path and denied execution grants.
- Exercise TEAM_LEAD via protected Team appointment and PAD via isolated permanent appointment fixture; neither grants administrative governance access.
- Verify logout invalidates the servlet session. Independent administrative session revocation and database outage acceptance remain open; logout does not prove either.
- Governance reads remain ORG_ADMIN-only; wider operational reads require approved scoped policies.

### B3.6a continuation — database failure response acceptance

- Authenticated servlet session validation fails closed with a fixed HTTP 503 response when data access or transaction creation fails. The catch does not wrap downstream application execution. A transient failure denies the current request without deliberately revoking the existing session.
- Authenticated HTTP tests inject failures into the real session-validation and governance repository beans after actual login, assert sanitized 503 responses, and verify recovery. These are controlled fault-injection tests, not a physical database outage or connection-pool recovery test.
- Administrative terminology/classification reads remain ORG_ADMIN-only. Existing scoped PAD Team visibility is unchanged. Project-specific PM/PAD operational reads remain subject to B4/B5 resource and appointment authorization; do not grant administrative history access as a substitute.
- Independent administrative servlet session revocation remains open pending an approved durable revocation mechanism consistent with the existing session architecture. Logout and account/credential invalidation are not evidence of independent revocation.

### B3.6a continuation — real disposable database interruption

- The authenticated governance acceptance test pauses its own PostgreSQL Testcontainers container, checks the Docker paused state, exercises an existing authenticated servlet session against the unavailable identity store, asserts the fixed HTTP 503 response, and resumes the container in a finally block. This is a real database service interruption, not Mockito fault injection. It does not exercise a full PostgreSQL shutdown, restart, crash recovery, or persistent database outage.
- The test checks the disposable datasource URL and test-only primary Hikari connection, validation and PostgreSQL socket timeouts before interruption. After resuming it verifies bounded authenticated request recovery, the expected organizational section projection, and restricted RBAC connection usability. Production connection settings remain unchanged.
- Independent administrative servlet session revocation remains open. V16–V24 token session persistence is separate from the servlet authentication path; logout and account or credential invalidation cannot substitute for independent revocation. A durable revocation design and its authorization policy require approval before implementation.

## C19a — V57 administrative session foundation

V57 extends `user_auth_sessions` with immutable-by-runtime session classification. Existing rows default to TOKEN; SERVLET is reserved but constrained closed until protected registration and validation are implemented. The explicit `SESSION_REVOKE_ADMIN` permission is assigned only to SYSTEM_ADMIN (33 permissions, 50 mappings). The restricted administrative command requires a current active HUMAN SYSTEM_ADMIN with the permission, active organization, same-organization target and nonblank reason. Administrative self-revocation is rejected; user logout remains separate. Individual requests require both target and session; null session means all unrevoked sessions of that target. A missing or already-revoked session returns zero without disclosing cross-user membership. The command takes the shared security lock before the target credential lock, then uses the existing session-before-token revocation primitive. Successful revocations append attributed per-session history in the same transaction. History is closed to runtime table access and protected against update, delete and truncate.

This checkpoint deliberately leaves servlet issuance closed. Existing token functions are unchanged. Legacy token revocation, servlet registration and validation (including provisional credentials), credential/account lifecycle integration, authenticated actor binding, administrative API, confidential audit retrieval, denied-attempt durability and concurrency acceptance must be reconciled before servlet activation. The existing legacy token revocation operation is not promoted into an administrative API. No runtime activation or persistent migration is performed by this batch.

### V58 protected servlet session operations (C19b)

The shared session model now has database-generated servlet identifiers, exact credential-version checks, current account and organization eligibility, provisional credential expiry checks, 15-minute authentication validity, idle and absolute deadlines, and idempotent user-bound logout. The servlet API is trusted-backend-only; no HTTP activation occurs here. The existing Java provisional-route restrictions remain mandatory. The legacy token revocation function accepts TOKEN sessions only; protected administrative and Team account lifecycle operations use an internal session-before-token revocation primitive, preserving their existing ACLs. The actual existing Team SECURITY DEFINER command owner is resolved from PostgreSQL metadata, and that owner and the RBAC function owner receive narrow internal revocation execution after ownership transfer; neither runtime login receives that internal grant. Session kind is immutable and tokens cannot attach to servlet sessions. Existing migrations are unchanged. Servlet registration/validation and revocation serialize with the established security and credential locks.

Java registration must run after credential-authentication transactions release their locks, or take the shared security lock before the credential lock, to avoid lock inversion. Java authenticated actor binding, persistent session registration after successful login, session validation on every authenticated request, logout integration, administrative REST operations, confidential audit retrieval, denied-attempt durability and concurrent acceptance remain outstanding. Physical shutdown/crash recovery is not established by the earlier pause/resume acceptance. Do not activate these functions against the persistent environment until the application cutover is accepted.

### C21 — Persistent servlet authentication integration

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

### C22 — Protected administrative session REST operations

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


### C24 — Audited administrative denials and exact security boundaries (V60)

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

## C25a — Protected HUMAN MEMBER provisioning (V61)

- The administrative endpoint accepts only firstName, lastName, email, password and reason.
- SYSTEM_ADMIN and ORG_ADMIN require current USER_MANAGE and OPERATIONAL_ROLE_ASSIGN.
- Screening must be VERIFIED before encoding; no provisional provisioning path is opened.
- The restricted RBAC command rechecks authority and creates the user, credential and MEMBER assignment atomically.
- Creator attribution and the existing immutable role grant history provide the provisioning audit.
- Initial passwords require a change; the existing password-change path must be used before ordinary operations.
- No extra bootstrap, privileged role creation or arbitrary role selection is introduced.
- Persistent V61 application and runtime acceptance remain separate from disposable tests.

### V62 — Protected terminology naming

Section names and management titles are compared separately within the organization. Exact case/whitespace-normalized duplicates are rejected; other similarity warnings reuse the existing Team heuristic (including limited Unicode visual matching). The existing terminology command retains its ORG_ADMIN permission, scope, global advisory lock and optimistic version. The original seven-argument signature delegates to the same checks without override authority. The REST request may supply `similarityOverride: true` and `overrideReason` (1–500 characters); overrides are only valid for an actual similarity conflict and change. The immutable naming history records the reason and conflicting section snapshot. Restore uses the same checks. No change to Team naming, immutable functional identifiers or PAD independence. Existing historical records remain valid. Denied-attempt audit durability and cross-module concurrency remain separate outstanding B3 acceptance requirements.

### B3 governance denial metadata (V63)

Authenticated governance SQL authorization denials are recorded in an immutable organization-scoped history.
The restricted runtime can execute audited wrappers but cannot execute unaudited originals or write audit rows directly.
The JDBC autocommit boundary commits the denial before converting the null outcome to a sanitized HTTP 403.
Security administrators with current session-administration authority can read bounded metadata at
`GET /api/project-governance/denials`; no rejected payload, reason, target identifier or credential is exposed.
An unknown actor cannot produce an attributable record. Anonymous, CSRF and pre-service denials are outside this
database audit scope; infrastructure failures are not misclassified as business denials.

### B4 protected Pending Setup foundation (V64)

Unassigned drafts are created and accessed only by their active HUMAN creator with current PROJECT_MANAGER and operation-specific permission. The shared security transaction lock precedes scope and version checks. Draft creation, saves and archival append attributed immutable snapshots; scope denials append metadata to the existing governance denial ledger. The existing lifecycle and appointment guards remain closed. Assigned-project access, objectives, milestones, criteria, readiness and finalization remain outstanding.


### B4 V65 scheduling foundation (acceptance pending)

Protected creator-scoped Pending Setup objective and milestone upserts share the Project version.
GET and PUT `/api/projects/{id}/schedule` expose a JSON calendar snapshot, with project dates and item dates.
Milestone dates must remain within any defined project bounds; ordinary draft date updates are checked too.
Schedule item mutations append immutable attributed snapshots and project draft revisions. Ordinary project
date changes retain their attributed history in `project_draft_history`. No direct runtime table access.
Appointment-scoped authority, item removal policy, operational scheduling after finalization, and Phase 14
Task dependencies remain outstanding.

## B4 V66 — acceptance criterion definition foundation

Protected draft creators may define and revise acceptance criteria with measurable requirements and evidence definitions. Each successful mutation increments the shared Project version and the changed criterion revision, with immutable attributed snapshots. The API exposes PENDING agreement and verification states only. No customer agreement or Delivery verification mutation is opened: protected recipient designation, initial management appointments and Team allocations must precede those operations. Appointed-manager scope and finalization remain closed. No prior migration is modified.

## B4 V67 — initial relationships (B5 prerequisites)

Initial permanent PM appointment requires ORG_ADMIN authority and an eligible existing PROJECT_MANAGER. The initial PAD Manager is a section-level appointment made by ORG_ADMIN in the context of a pending Project, with atomic role grant provenance and RBAC history. Initial Team allocation uses the current classification epoch and active eligible Team leadership; Development is allocated by the effective PM and PAD Teams by the effective PAD Manager. The shared Project version serializes setup operations. The creator loses draft edit scope after appointment; the effective permanent PM receives scoped draft, schedule and criteria access. Strict Development/Review/Returned membership separation is enforced at allocation, with the Delivery exemption. Assigned draft archival remains closed until protected relationship termination exists. Replacement, succession, later membership conflict remediation, selection justification, PAD support requests and ongoing eligibility workflows remain B5; task-level self-review enforcement is not claimed. Appointment and allocation rows remain append-only in this migration. Every successful relationship operation retains its reason, actor, target, Project version and timestamp in immutable relationship history; the PAD role grant also retains RBAC history. Finalization remains closed.

### B4 V68 — acceptance definition agreement and verification (candidate)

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

### B4 V69 — objective and milestone removal (candidate)

Protected unassigned draft creators retain their V65 scope; assigned Projects require the V67 effective PM
predicate. Removal records actor, reason and time and retains the original row permanently; removed items
are excluded from current schedule and date-bound validation and cannot be updated or resurrected.
The immutable schedule revision records the removed item and resulting active snapshot. Every mutation
uses the common lock and Project version. The new `POST /api/projects/{id}/schedule/{itemId}/remove`
uses version and reason. Schedule mutations are restricted to Pending Setup or finalized PLANNED/IN_PROGRESS;
other finalized states are read-only for an effective PM. The finalized branches are not an authorization
for finalization itself and must be verified end-to-end once lifecycle commands exist. No Task dependencies,
review/training/acceptance/AAR scheduling, or lifecycle transitions are introduced here.

### B4 V70 — permanent recipient eligibility invalidation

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

### B4 V71 — protected Project readiness and finalization (candidate)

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
alternate warnings count current designations; the later B5 succession workflow must implement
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

### B4 V72/V73 — verifier continuity and external evidence intake (candidate)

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

### B4 V74/V75 — confidential evidence review and operational Project reads (candidate)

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
introduced. V67 management replacement and succession remain B5 prerequisites. Tests extend
existing disposable DB and authenticated HTTP publication fixtures for evidence review,
self-review denial, supersession, confidential access and operational reads/intake/scheduling.

### B5 V76 — planned Project Manager replacement (candidate)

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
succession, future lifecycle stages, Team replacement, and new conflict reconciliation remain B5.


### B5 V77 — planned PAD Manager replacement (candidate)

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
remain B5.3–B5.5. Task-level self-review, later lifecycle states and notifications remain deferred.


## B5.3 V78 — protected dormant management alternate designation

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

### B5.4 — V79 protected emergency management succession

- An ORG_ADMIN with the existing scope-specific appointment permission may request emergency activation using the current Project version, incumbent assignment ID and a mandatory reason. The database verifies actual current incumbent authority; a reason alone is not evidence of an emergency. A healthy incumbent requires the planned replacement path.
- Only the first currently eligible designated alternate is selected. The request cannot select a target. Self-activation and stale tokens are rejected. The global security lock and ordered credential locks serialize cross-Project PAD and Project-specific changes.
- The incumbent and consumed alternate periods close in the same transaction as creation of a distinct ACTING appointment. PM authorization requires the Project pointer and active assignment; PAD authority requires a provenance-linked role grant. A prior PAD grant is revoked if still open, and a new acting grant is created and checked against all six PAD permissions.
- The immutable succession history records the incumbent, consumed alternate, acting appointment, original priority, actor, reason, timestamp and context Project version. PAD role history and provenance remain append-only. No direct runtime table grants are added.
- Planned permanent replacement or confirmation of the acting manager by another authorized administrator uses the established replacement endpoints. Remaining dormant alternates keep their original priorities. PAD appointment reads expose assignmentType; alternate reads use the current permanent or acting assignment ID.
- V79 covers Pending Setup and finalized PLANNED Project contexts. If no eligible alternate exists, the explicit operation rejects the request atomically. V80 must integrate security-driven automatic closure, vacant scope handling, account and RBAC reconciliation, and notification production; V79 does not claim those behaviors. Later Project lifecycle support belongs to subsequent workstreams.
- Acceptance: healthy-incumbent rejection, unauthenticated/unauthorized/CSRF rejection, priority fallback, stale and concurrent requests, role provenance, immutable history, acting scope, and planned confirmation through existing protected commands. Persistent deployment requires separately verified migration and privilege cleanup.

### V80 — Security-driven management revocation (B5.5 candidate)

Existing protected RBAC and Team account-lifecycle commands reconcile management periods in the same transaction, with the shared security lock and a private restricted-owner reconciliation function. Emergency loss selects an eligible dormant alternate or records a vacancy. Planned account departure closes invalid assignments without automatic activation; this proposed policy requires business review before persistent deployment. Explicit role revocation is treated as a security event when management eligibility is lost. Historical appointment closure prevents restoration through role regrant or draft creator fallback. Vacancy recovery uses protected ORG_ADMIN appointment operations; finalized recovery is limited to PLANNED projects with previous appointment history. The immutable revocation history is a future notification integration source, not delivered notifications. This migration remains subject to disposable database acceptance and B5.5 security/concurrency reconciliation.

### V81 — protected Project Team removal and replacement

Project Managers manage Development participation; PAD Managers manage Review, Returned and Delivery participation. The protected command closes the exact current participation once and records actor, reason, version and optional replacement. Replacement uses the same Team function and validates eligibility and independence under the shared security lock. Existing acceptance continuity triggers remain active. Pending Setup and finalized PLANNED are the only supported contexts; removing the last required function from a finalized Project is rejected. This is a conservative candidate policy pending review; later lifecycle operations, automatic security-driven Team reconciliation and full temporal acceptance remain separate requirements.

### V82 — protected temporal participation history

Management and Team participation periods use half-open `[start,end)` intervals. V82 validates existing history before enabling new constraints; it rejects inconsistent history without rewriting it. Finite timestamps and attributed closures are required. In one management scope, permanent and acting incumbent periods cannot overlap; overlapping same-person assignments and duplicate alternate-priority periods are also prohibited. Different dormant alternate priorities may coexist with each other and an incumbent. Team participation periods cannot overlap for the same Project and Team, even after reclassification; distinct Teams and Projects retain their existing reuse rules. Exact adjacent handovers and zero-duration closed periods remain valid. V79/V81 immutable closure and existing audit records remain authoritative. The existing shared security lock serializes relationship writes; new temporal checks require the application's default Read Committed isolation (PostgreSQL Read Uncommitted has the same semantics). Snapshot-isolated insertion is rejected rather than evaluated against stale history. A temporal check violation remains compatible with V80's emergency vacancy fallback. No new extension, public API, direct runtime grant or lifecycle transition is introduced. Cross-scope and membership conflict reconciliation, complete history read/reporting surfaces and wider operational acceptance remain separate requirements. The legacy V53 regression fixture explicitly verifies overlap rejection before simulating an impossible state in a rolled-back disposable transaction to retain defensive predicate coverage.

### V83 — Project independence reconciliation

V83 checks open effective PM/PAD appointments and open Project Team participation against current membership in both directions. New management appointments, Team allocations/replacements and membership insertions cannot introduce PM membership in a managed Development Team, simultaneous effective PM/PAD appointments, or shared Development and Review/Returned membership on a Project. Delivery remains exempt from the latter restriction. Dormant alternates remain subject to existing designation and activation eligibility checks; V83 does not grant dormant authority or automatically remove alternate designations when membership changes. Existing conflicts cause migration failure, without changing historical records. All insertion paths share the established security advisory lock and Read Committed snapshot restriction; closure is not blocked by independence checks. A check violation rolls back the conflicting operation without changing existing authority or membership. Existing protected command authorization and audit mechanisms remain intact; durable audit of rejected cross-module membership attempts and additional appointment/activation/HTTP tests remain consolidated acceptance work. No public function grants, dependency or new API introduced.

### V84 — Assigned draft archival

Extends the existing protected draft ARCHIVE operation, retaining effective Project Manager authorization, version checks, mandatory reason and the unassigned creator boundary. Atomically closes all open Project-scoped management appointments (including dormant alternates) and Team participation periods, clears the current PM pointer and archives the draft with its existing immutable draft history. Closure reason uses the existing OTHER participation code and mandatory archive comment. Existing V70/V72 reconciliation triggers remain active. PAD section-wide appointments, organization-level grants, Team membership, and historical evidence are not removed. Archived Project relationship inserts are rejected; existing archived records with open relationships cause migration failure instead of silent repair. A vacant formerly assigned draft remains unavailable to its historical creator; a separate administrative recovery policy is not introduced. Historical access for formerly assigned managers and dedicated archival reason catalog review remain consolidated acceptance items.

### V85–V87 — Coordinated foundations

V85 adds an independent archive postcondition rejecting archival with open Project-scoped appointments or participation. It does not close B5.10: durable denial audit, HTTP/PAD/alternate coverage, concurrency and isolation compatibility remain open. V86 defines and enforces the approved lifecycle adjacency matrix, including hold/resume to the saved state; V71 continues to deny all operational transitions beyond initial finalization. V87 adds a restricted, immutable notification event catalog; codes are candidate internal identifiers, not recipient policies. No notifications are emitted. Routing, authorization, transport and event coverage reconciliation remain future work.

### V88 — Cross-module denial auditing and archival acceptance

The protected Team join command catches only the V83 independence check violation, rolls back its attempted membership and success events, records a confidential Project governance denial, and returns a null sentinel. The repository translates the sentinel to SQLSTATE 23514 after the standalone database command returns. Other check violations are rethrown. Audit durability requires the existing standalone restricted datasource transaction boundary; caller-controlled outer rollback is not autonomous audit. Tests verify committed denial counts, runtime audit mutation denial, concurrent archival and dormant alternate closure. B5.10 remains open for other denied-operation paths, additional HTTP/PAD/evidence and succession coverage, isolation and policy reconciliation, and persistent runtime acceptance.

### V89 — Project Team conflict denial auditing

Preserve the V81 protected Team command and audit selected business conflict rejections in its exception subtransaction. Return -1 only for recognized check violations, null for authorization denial, and a nonnegative version on success. The repository translates -1 to SQLSTATE 23514 after the standalone command returns. No new runtime privilege or audit catalog operation is introduced. Stale versions and malformed requests retain their original exceptions. Tests verify durable replacement rejection, unchanged active participation, and explicit rejection of snapshot-isolated management insertion. Outer transaction rollback remains outside the durable audit guarantee. B5.10 remains open for remaining policy reconciliation, positive HTTP/PAD, acceptance continuity, succession and integrated acceptance evidence.

### V90 — Consolidated B5 acceptance candidate

Management commands audit recognized check violations inside an exception subtransaction, after retaining the global lock. Authorization denials retain null, numeric success versions remain nonnegative, and text success is JSON. The dedicated conflict sentinel is translated to SQLSTATE 23514 by the restricted JDBC repository after the standalone command returns. Malformed requests, stale versions, unexpected failures and unsupported transaction isolation are not translated to success or concealed. No new role grants, direct audit access or changes to earlier migrations are required. An outer transaction rollback is outside the durable audit guarantee; command services must retain their standalone transaction boundary.

B5 traceability and residual policy decisions:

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

Policy review: the conservative existing behavior is retained without silently granting exceptions, historical access or expanded lifecycle actions. Confirm whether justified independence exceptions are allowed, whether a dormant alternate should be withdrawn rather than skipped when newly conflicting, whether former managers need separately authorized historical access, whether Read Committed-only insertion is acceptable, and whether planned/security-driven departures, last Delivery removal and archival reason catalogs need further requirements. The approved emergency-only activation and immediate security revocation remain unchanged. B6 owns operational lifecycle transitions and B8 owns routing/delivery; B7 owns final delivery acceptance and closeout. The candidate is not formal B5 closure until the requirements and residual decisions are accepted.

### B6.1 — Lifecycle foundation acceptance (V86/V90 baseline)

B6.1 adds regression coverage for the existing transition predicate (280 input combinations, including all saved-state resumptions, null and unknown inputs, terminal states, and cancellation), enabled trigger and restricted runtime privilege checks. The V71 finalization history test additionally attempts a matrix-legal PLANNED to IN_PROGRESS update as the protected function owner and requires rejection with SQLSTATE 23514, unchanged version/state and unchanged status history. No new migration or runtime authority is introduced. Acceptance is pending the focused/full disposable database tests and strict Quality Gates.

B6.2/B6.3/B6.6 must introduce protected execution, interim review and hold/resume/cancel commands together with command-specific authorization, locking, optimistic versions, history and explicit saved-state immutability while on hold. V86 alone does not prevent changing the saved resume state in an unchanged ON_HOLD row; operational HOLD remains unreachable under V71. B6.4/B6.5/B6.7 then add final review, returned deficiencies and transition security; B6.8 reconciles the complete lifecycle. Delivery and completion business gates remain B7. No direct runtime mutation or history insertion is authorized by this batch.
