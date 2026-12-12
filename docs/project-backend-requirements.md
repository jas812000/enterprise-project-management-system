# Project backend requirements

This reference describes Project business requirements and acceptance criteria. The implemented services, protected database commands, and API contract determine current behavior. Applied migrations remain immutable.

## 13.01 Foundation
Single organization; Java 25, Spring Boot 4.1.1, PostgreSQL 18.6, Flyway. Preserve UUIDv7, normalized organization-wide name uniqueness, optimistic versioning, immutable historical attribution and protected command boundaries. Runtime accounts must not gain DDL or unrestricted protected-table mutation access. V45 is the next expected migration. Review migration prerequisites and protected owners; never edit applied migrations. Preserve established shared security advisory lock and per-user authentication lock ordering; verify compatibility before implementation.

Acceptance: fresh install and staged upgrade, ownership and privilege audit, concurrent operations, invalid inputs and direct unauthorized writes rejected.

## 13.02 Setup and finalization
Pending Setup is separate from lifecycle. Save incomplete data repeatedly, retaining data across sessions/restarts; failed finalization preserves saved data. Require unique name, description, objectives, valid start/due dates, eligible Project Manager, eligible Development Team(s), independently allocated Review/Returned/Delivery Teams with eligible leadership and membership, sufficient independent reviewers, mutually agreed acceptance criteria and evidence requirements, and compliant conflict policy. Detailed Tasks not mandatory. Missing alternates and optional planning/resource concerns are warnings. Finalization explicitly authorized by PM, rechecks requirements transactionally and enters PLANNED atomically with actor/time/readiness history. Abandoned drafts may be archived, not normally deleted. Project setup UI requirements: Save, visible disabled Finalize Setup until ready, missing-requirement explanations, confirmation, unsaved-change warning; server remains authoritative.

Acceptance: incomplete save/reload, failed and concurrent finalization, every blocker and warning, unauthorized/stale requests, successful atomic finalization.

## 13.03 Lifecycle
| State | Permitted next states |
|---|---|
| PLANNED | IN_PROGRESS, ON_HOLD, CANCELLED |
| IN_PROGRESS | IN_REVIEW, ON_HOLD, CANCELLED |
| IN_REVIEW | RETURNED, DELIVERED, ON_HOLD, CANCELLED |
| RETURNED | IN_PROGRESS, ON_HOLD, CANCELLED |
| DELIVERED | COMPLETED, ON_HOLD, CANCELLED |
| ON_HOLD | Previous lifecycle state, CANCELLED |
| COMPLETED | None |
| CANCELLED | None |

Pending Setup finalizes to PLANNED. Hold/cancellation available in nonterminal lifecycle with standardized reasons and explanatory comments; preserve original resume state and resolve all blocking conditions before explicit authorized resumption. Returned and Delivered never interact; every formal return goes through development and renewed review. Delivery preparation, training and acceptance occur during IN_REVIEW after independent approval; not a new lifecycle status. Archive separately. All transitions authorized, recorded and atomic. Exact planned hold/cancel authority and reason catalog to be mapped in design; ORG_ADMIN cancellation was proposed, not independently confirmed.

Acceptance: positive and negative transition matrix, repeated return cycles, hold/resume, terminal rejection, no skipped review or acceptance, history and concurrency.

## 13.04–13.05 Participation and scheduling
Many-to-many temporal Project–Team participation; distinct functional purpose per assignment, active eligible Teams; individuals may belong to multiple Teams. Finalization requires each mandatory function; later eligibility depends on current stage/activity. Future-stage loss warns, current-stage loss blocks affected operations and places Project on hold if work cannot safely continue. Planned removal needs replacement or authorized resolution, reason/comment and history; emergency security revocation immediate, even without replacement. Evaluate shared Team loss separately for each Project; notify affected leadership. No automatic resume; all blockers resolved and authorization revalidated. Terminal states preserved. Prevent invalid dates; completion date only at completion; preserve schedule revisions. Milestones, reviews, training, delivery, acceptance and AAR scheduling proposed supporting scope. Task scheduling enforces Task dates within Project range and requires Project extension before dependent Task extension.

Acceptance: temporal membership and participation, concurrent loss/removal and revocation, multiple blockers, warning vs suspension, date boundaries; Task-dependent behavior requires Task integration tests.

## 13.06–13.09 Management and PAD
Project Management and Project Assurance & Delivery (PAD) are peer functions under ORG_ADMIN. PM manages assigned Projects and Development Teams; PAD Manager manages independent Review, Returned and Delivery Teams and allocates them across Projects. Each Team retains Team leadership and membership rules. Teams are reusable across Projects. PM requests PAD support; PAD Manager allocates; Team Leads assign individual work. No manager may override review or bypass lifecycle; both monitor assigned Projects and escalate disputes. Document disputes, joint resolution and escalation to ORG_ADMIN; no automatic bypass. Add scoped PAD manager authorization, proposed identifier PROJECT_ASSURANCE_DELIVERY_MANAGER, reconcile existing 35 baseline mappings and role administration in physical design; no automatic inheritance or human RBAC for service accounts. PM manages multiple Projects, one permanent PM per Project; one permanent PAD Manager per section. ORG_ADMIN appoints managers. Active nonarchived HUMAN eligibility. PM/PAD manager appointments mutually exclusive, including incompatible alternate designations. Up to two emergency alternates, two preferred; dormant scoped authorization, first eligible emergency-only activation, acting until permanent replacement, no self-appointment/activation, atomic planned replacement, immediate revocation. Lockout/vacation/session expiry do not automatically trigger succession. No PM replacement: affected nonterminal Project on hold. No PAD replacement: block operations requiring PAD management, allow unaffected authorized work. Warnings for missing alternates; critical alerts for no replacement. Notify ORG_ADMIN and affected managers/leads, respecting confidentiality. Preserve Team-specific succession rules; don't impose one-Team leadership cardinality on PM management assignments.

Acceptance: real-session cross-resource authorization, appointment and succession, dormant permissions, incompatible roles, emergency vs planned, revocation freshness, cross-module concurrency and no global shutdown on PAD loss.

## 13.10 Configurable names (NC01–NC14)
ORG_ADMIN may rename sections, management display titles, Teams and descriptions during setup and operations; restore default section/title labels. Immutable IDs, functional classifications, roles, lifecycle and security. Preserve name uniqueness/similarity controls, optimistic versions, audit actor/time/old/new names, historical references and PAD independence.

Acceptance: renaming does not change permissions or relationships; unauthorized, duplicate and stale changes rejected; history preserved.

## 13.11 Conflicts (COI01–COI12) and PAD selection
Strict default prohibits PM management of Projects involving any Development Team they belong to or lead. Conditional alternative only with ORG_ADMIN project-specific approval, justification, independent oversight and visible warning; no unrestricted option. No self-approval, no bypass of PAD independence, no concurrent PM/PAD management appointments. Delivery membership exempt from development conflict restriction; all normal eligibility and authorization apply. Recheck appointments, memberships, participation and policy changes; stricter policy identifies existing conflicts and requires resolution. Initial PAD Review/Returned selection enhanced scrutiny, preference for qualified unassigned personnel; existing membership not automatic disqualification; assess involvement, qualification, conflict and justify lower-priority choices. Delivery standard eligibility. Initial PAD Team Lead appointment by PAD Manager with ORG_ADMIN approval. Retain selection and assignment history. Restrict/reassign newly conflicted personnel. No self-review. Exact conflict predicates and exception oversight authority must be specified in design, not inferred solely from team membership.

Acceptance: strict rejection for ordinary membership and leadership; conditional approval and audit; policy tightening, cross-project access, later membership changes, delivery exemption, self-review prevention.

## 13.12–13.14 Review and return
Internal Team reviews requested by any authorized Team member, governed by Team procedures; deficiencies documented within Tasks, correction and verification handled within Team, no automatic Project transition or PAD involvement. Task management owns Task review and deficiency lifecycle; no separate duplicate Project deficiency lifecycle. PM can request interim independent PAD review while IN_PROGRESS; findings recorded, no automatic state change. Formal final review by PAD Review Team; pass enables delivery operations, failure enters RETURNED. Returned Team documents deficiencies and required corrective outcomes; PM coordinates corrective Tasks, all formal returns go to IN_PROGRESS. Repeated review cycles permitted; preserve findings, decisions, actors and timestamps. Independent approval cannot be bypassed or self-approved. Returned Project deficiencies link to corrective Tasks.

Acceptance: internal/interim/final separation, interim state preservation, authorized rejection and correction handoff, renewed review required, immutable cycles, no self-approval.

## 13.15–13.18 Delivery, acceptance and closeout (AC01–AC08, AF01–AF13, CL01–CL18)
Delivery Team conducts handover, applicable training and acceptance coordination; record evidence. Mutually agreed criteria specify evidence, not a universal format. Revisions require documented mutual agreement, no unilateral weakening. Authorized recipient accepts against criteria; only successful acceptance permits DELIVERED. Before acceptance retain IN_REVIEW and separate delivery progress. Rejection blocks DELIVERED, records reason and requires joint assessment by PAD Manager, PM and Delivery Team Lead; record participants and resolution plan; additional experts as needed. Product defects requiring development follow formal IN_REVIEW -> RETURNED -> IN_PROGRESS flow; training/delivery issues may be resolved without return. Scope changes require authorized change process; unresolved disputes escalate to ORG_ADMIN. No bypass of review or acceptance. Preserve acceptance attempts and evidence history.

While DELIVERED, PM coordinates mandatory structured AAR and administrative closeout. AAR captures planned/actual outcomes, successes, improvements, lessons, recommendations, participants, supporting evidence, dates and attribution. Applicable leadership participates (PM, Development leads, PAD Manager, Review/Delivery leads, Returned lead if returned); authorized acting leaders may fulfill duties. Other personnel/recipient/ORG_ADMIN as appropriate. PAD verifies delivery-related obligations. PM authorizes completion after system checks mandatory closeout obligations and AAR; future improvements nonblocking. Automatically record completion date and immutable history; no reopening; archive separately; authorized historical access. Task closeout checks are an integration dependency.

Acceptance: cannot deliver without acceptance, training/evidence as agreed, rejection joint assessment, repeat acceptance, cannot complete without AAR/mandatory obligations, terminal history.

## 13.19 Shared notifications (NT01–NT20)
Shared infrastructure with module-specific event and recipient rules, preserving Team notification security and behavior. Durable transactional event creation, relationship-based recipients, retry/recovery, idempotency, informational/action-required/warning/critical classifications, critical acknowledgement separate from resolution, escalation, confidentiality, routine preferences, mandatory alerts non-disableable, history and historical names, opt-in automation unchanged. Notify relevant PM/PAD/Team leaders/personnel for lifecycle, reviews, return, delivery, acceptance, AAR, succession, eligibility and readiness events. Security-sensitive details restricted. Future external channels same authorization; external email requires production authorization and transport controls. No rewrite of applied migrations or unrelated Team features.

Acceptance: transaction rollback, retry/duplicate handling, scoped recipients, revoked access, preference enforcement, acknowledgement/resolution, recovery and Team regression.

## 13.20–13.21 Communications (CM01–CM16)
Separate contextual comments, internal messages and notifications. Comments on Project, milestone, review, return, delivery, acceptance and AAR; Task and timesheet comments follow their respective domain rules. Append-only, no edit/delete/soft-delete or threaded replies; corrections and clarifications append referencing original, preserve author/time. Formal decisions separate. Messaging independent shared organizational capability: authorized individuals, multiple individuals, Teams/group conversations, restricted broadcast, original content/author/time, read/unread, personal archive without deletion, no editing or ordinary deletion, attachments subject to controls. Preserve historical recipients; later membership doesn't automatically grant old conversations; immediate ineligibility revocation, confidentiality, flood/abuse protection, restricted audited privileged access, no admin blanket access. Messages never replace formal operations. New-message notifications reuse shared system. Exceptional lawful disposal subject to approved retention governance; no normal-user deletion. Messaging requires protected backend authorization, contextual interfaces and production security controls.

Acceptance: original immutable records, corrections, no comment threads, authorized direct/group/Team messaging, recipient history, member join/leave and revocation, broadcast and privileged-access denial, archive preserves history, notification integration.

## 13.22–13.24 Supporting scope — proposed, confirm remaining details
Private configurable attachment storage with PostgreSQL metadata, SHA-256, authenticated access, malware screening before release, size/type limits, versions/retention; exact technology not approved. Search and reporting scoped to authorized Projects including counts/autocomplete; proposed reports on status, schedule, overdue, Teams, leadership, review, delivery, acceptance, AAR and conflicts. Proposed CSV/Excel/PDF exports with same access controls. Proposed milestones and operational scheduling per 13.05. SF01–SF20 not explicitly approved as a whole; CM approval supersedes comment-related clauses. Confirm remaining supporting scope before implementing those features.

Acceptance: malicious uploads quarantined, authorization for metadata/content, integrity and retention; search/count/export isolation; report accuracy; schedule history. Storage, retention and export design decisions outstanding.

## 13.25–13.26 Service, verification and release
Strict DTOs, explicit mapping, authenticated actors, sanitized errors, concurrency/version controls, scoped history and no unauthorized enumeration; no client ownership/audit fields. Focused unit, PostgreSQL protected-command, service, real-login HTTP/CSRF/revocation, concurrency and cross-module regression, Maven test/verify, fresh install/upgrade, privilege and live datasource audit, applicable local gates and required GitHub check.

## Cross-module requirements

Project workflows depend on Task scheduling, dependencies, reviews, corrective work, closeout, labels, communication, calendar and reporting. Production deployment requires tested recovery objectives, appropriate scoped authorization, secure log retention and protected external communications.
