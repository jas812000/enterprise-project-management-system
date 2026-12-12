# Label Backend

V141 installs a Project-scoped catalog, current and historical Task-label associations and append-only label history.
Use the existing RBAC JDBC connection and authenticated actor; no new dependency or database identity is required.

| Method | Path relative to `/api/projects/{project}` | Request |
|---|---|---|
| GET | `/labels` | Includes archived labels |
| POST | `/labels` | name, optional description, colorHex, overrideReason |
| PUT | `/labels/{label}` | version, name, optional description, colorHex, overrideReason |
| POST | `/labels/{label}/archive` | version, reason |
| GET | `/tasks/{task}/labels` | Current associations, including archived labels |
| POST | `/tasks/{task}/labels/{label}` | Task version |
| POST | `/tasks/{task}/labels/{label}/remove` | Task version |
| GET | `/tasks/board?label={label}` | Existing filters and sort remain supported |

Label responses use existing database snake_case JSON conventions. Assignment responses include `task_version`.
Read the latest Task version before modifying associations; each successful mutation increments it. Catalog mutations
increment the label version. Unknown or out-of-scope resources are denied, invalid inputs return HTTP 400, and stale
versions, duplicate assignments/names and prohibited state changes return HTTP 409. CSRF and strict request binding
follow existing Project API conventions. Audit history is protected, not exposed as a new end-user API.

The legacy eight- and nine-argument SQL Board functions remain available. The new ten-argument version filters by label
before computing totals or pagination, preserving the existing Task visibility rules. Label management is exposed through the backend API; a dedicated browser interface is not yet available.

Acceptance must include the existing Project command and authenticated HTTP integration suites plus full Maven verify
and the configured quality gates; this document does not certify results before the suites have executed.
