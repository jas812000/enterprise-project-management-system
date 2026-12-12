# Account appearance and organizational branding

Appearance preferences are stored per authenticated human account. `GET /api/settings/appearance` returns `theme`, `density`, `sidebar` and `version`; before a preference row exists, the values are `SYSTEM`, `COMFORTABLE`, `EXPANDED` and version `0`. `PUT` accepts the same four fields with the last observed version. A stale version returns HTTP 409. Both operations use the current session identity; the request cannot select another user. Values are account preferences, not authentication credentials.

The System Administrator with current system-configuration authority and the current Organization Administrator can each manage the organization logo. Other authenticated human users can read published branding. The application A1 logo remains separate.

| Operation | Contract |
| --- | --- |
| GET `/api/organization/branding` | `hasLogo`, nullable `logoId`, `canManageLogo`, `status` |
| GET `/api/organization/branding/logo` | Published PNG only, or HTTP 404 if unavailable |
| POST `/api/organization/branding/logo` | Multipart `file`, validated PNG, at most 1 MiB and 2048 × 2048 pixels; returns metadata after quarantine |
| DELETE `/api/organization/branding/logo` | Remove the published logo and cancel any pending replacement; returns metadata |

All writes require fresh CSRF. Server-side authorization is authoritative. Uploaded bytes are structurally checked (PNG signature, chunks, CRCs, dimensions and successful bounded decoding). V143 stores one pending candidate and one published logo. The existing opt-in ClamAV worker uses the same dedicated scanner identity, authenticated TLS and claim/finish lease signatures. No new login or credentials are required. Enable and configure that worker using the existing attachment scanner configuration when accepting logo uploads. If it is disabled or unavailable, the candidate cannot become visible.

Only an authenticated clean scanner completion with a matching unexpired lease and content hash may publish a candidate. Publication also rechecks the submitter's system-configuration authority. `QUARANTINED` and `ERROR` are pending states; errors are eligible for retry after one minute. `INFECTED` and `CANCELLED` discard candidate bytes. A rejected or pending replacement never hides the prior clean logo. A newer upload supersedes the pending candidate, invalidating its lease. Published and pending bytes are removed on explicit removal; on successful replacement the old published bytes are replaced. Immutable history retains event attribution, identifiers and content hashes, not previous image bytes. This storage is specific to organization branding and does not change Project, Task or calendar attachment retention rules.

Administrators see the latest candidate state (`NONE`, `QUARANTINED`, `ERROR`, `INFECTED`, `CLEAN`, `CANCELLED`); other users see only `NONE` or `CLEAN` based on published content. The binary response is `image/png` with no-store and nosniff. Do not infer permission from UI state. Existing account/session protections, Project terminology and calendar APIs are unchanged.

The React Appearance and logo-management controls use these contracts. API documentation does not itself establish runtime acceptance.

The User Settings page saves appearance preferences directly to the account. Organizational Branding provides manual status refresh and confirmation before removal. The workspace displays published logos only.
