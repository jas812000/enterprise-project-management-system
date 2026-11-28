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
