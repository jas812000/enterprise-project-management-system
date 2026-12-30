# Auditing work queue — proposed extension

Security audit events remain immutable records of actions and outcomes. An audit case is a separate managed unit of work, optionally referring to one or more authorized evidence records. Event counts are never case counts.

Proposed lifecycle: Assigned / Pending, In Progress, Awaiting Review, Completed, Cancelled. Auditing Manager creates/assigns/reassigns cases, reviews findings and closes cases; Auditor works on assigned cases. No case author grants themselves authorization or approves their own work. Decide who may initiate referrals, close/reopen cases, and access evidence before implementing. Departmental appointment, same-organization scope, active employment and account, revocation freshness, evidence-level scope, immutable assignment and transition history, optimistic concurrency and denial tests are required. No independent Cybersecurity, HR, or project mutation permissions are conferred.

Dashboard extension: Auditing Manager sees authorized case totals and workload; Auditor sees assigned case totals, upcoming deadlines and status distribution. Use persisted case and history data only. Preserve the existing Security Audit Overview separately. Add isolated positive and negative lifecycle, cross-organization, reassignment, revocation, and browser acceptance tests before enabling the feature.

## Integration and release gates

Keep cases in a separate bounded module and API from Security Audit; use the established PostgreSQL protected-function ownership and role boundary, append-only case history, and Spring session-derived actors. Proposed record fields: case identifier, organization, subject, scope/type, priority, assigned auditor, status, opened/due/closed timestamps, version and evidence references. Dashboard counts must be scoped server-side and must not disclose evidence contents or employee details. An auditor whose appointment is revoked loses access immediately; open cases remain available to an authorized manager for reassignment.

Proposed readiness sequence: approve the authority matrix and evidence policy; create migration and protected commands/queries; add manager assignment and auditor work queues; connect dashboard counts and filtered lists; rehearse migration and verify authorization, lifecycle, audit history, and cross-organization isolation. Until then, show recorded security events only. This document is the design baseline, not an implemented case workflow.

## Separate project visibility

Internal Viewer authorization is implemented by F2.2A (V186). External Stakeholders represent receiving organizations; distinct identity and assignment workflows are implemented by F2.2B–C (V187–V188). Neither grants audit-case authority. The audit-case workflow remains a separate design and is not implemented here.
