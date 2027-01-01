# Role-specific dashboards and project visibility

Phase 24 implements role-scoped Dashboard UI using protected server aggregates. Counts and chart percentages refer to the authorized population, not all organization records indiscriminately. Task completion excludes cancelled tasks and is distinct from delivery readiness. Empty charts do not invent data.

## Users and boundaries

| Actor | Scope |
| --- | --- |
| System Administrator | Authorized account/system summary, without implicit project command rights |
| Organization Administrator | Workforce and employment request summary; external Stakeholder directory |
| HR personnel | Authorized employee and employment request summaries |
| Project Manager, Team Lead, Team Member and PAD personnel | Current authorized projects, tasks, teams and delivery data as applicable |
| Project Management Assistant | Assigned project summaries and existing proposal workflow |
| Auditing personnel | Authorized security event summary/history; no implemented audit-case lifecycle |
| Cybersecurity personnel | Authorized security restriction and security event metrics and drilldowns |
| Internal Viewer | Explicitly assigned finalized-project summary and aggregate progress |
| External Stakeholder | Explicitly assigned finalized-project aggregate progress, separate account type |

Project assignment does not confer internal task rights. Revocation removes progress visibility on refresh; security restrictions and independent account deactivation are enforced by server session and account checks. External registration uses organization identity, verified authorization reason and a screened temporary password requiring initial change. Recovery uses the existing email and dual-control assisted flows subject to configuration and eligibility. Production provider readiness is not established by disposable browser fixtures.

## Schema sequence

| Migration | Purpose |
| --- | --- |
| V181 | Protected task metrics |
| V182 | Protected project dashboard |
| V183 | Task, team/workspace and audit projections |
| V184 | Security workspace filtering and aggregate metrics |
| V185 | Role-specific dashboard aggregates and assistant summaries |
| V186 | Internal Viewer assignment and immutable history |
| V187 | Dormant external Stakeholder identity foundation |
| V188 | External Stakeholder activation, project assignment, security/recovery integration |

Use the [migration operator](../../tools/database/README.md). The local Phase 24 acceptance sequence rehearsed V187 and V188 together against V186, then applied both and verified V188 with no pending migrations. No migrations run at normal backend startup.

## API references

See the [OpenAPI working specification](../openapi/epms.openapi.json) and [Postman instructions](../../postman/README.md). The protected portfolio dashboard, employee directory/security filters, Cybersecurity dashboard, Viewer assignment endpoints and external Stakeholder directory, assignment and progress endpoints use authenticated actor scope. OpenAPI and Postman references do not themselves grant permissions or establish complete contract coverage.

## Verification

Automated backend and frontend verification, local quality gates, isolated browser acceptance, recovery point restoration, protected function ownership and privilege cleanup were accepted for the Phase 24 implementation. Final closeout reruns regression and quality checks against the unchanged application source and checks the live schema boundary separately. Keep the audit-case workflow as [a proposed extension](../audit-case-workflow-design.md), not as an implemented dashboard count. Hosted checks and production hardening remain separate.

## Current messaging and display projection (V189–V192)

External Stakeholders can exchange one-to-one messages with their current
authorized effective project managers. Restricted assistants can access personal
messages. Both account types use minimal shared published branding; neither
change grants internal reports, employee directory or notification authority.
See [Browser verification, messages and report exports](verification-messaging-and-reports.md)
for current authorization boundaries.
