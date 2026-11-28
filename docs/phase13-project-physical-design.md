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
