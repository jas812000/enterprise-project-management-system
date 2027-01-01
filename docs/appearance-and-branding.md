# Account appearance and organizational branding

Appearance preferences are stored per authenticated human account. `GET /api/settings/appearance` returns `theme`, `density`, `sidebar` and `version`; before a preference row exists, the values are `SYSTEM`, `COMFORTABLE`, `EXPANDED` and version `0`. `PUT` accepts the same four fields with the last observed version. A stale version returns HTTP 409. Both operations use the current session identity; the request cannot select another user. Values are account preferences, not authentication credentials.

The System Administrator with current system-configuration authority and the current Organization Administrator can each manage the organization logo. Eligible ordinary human users may read the management projection if their session permits Organization access. Restricted assistants and external stakeholders use the minimal display projection, not the management endpoints. The application A1 product logo remains separate.

| Operation | Contract |
| --- | --- |
| GET `/api/organization/branding` | `organizationName`, `applicationName`, `applicationNameVersion`, `hasLogo`, nullable `logoId`, `canManageLogo`, `status` |
| PUT `/api/organization/branding` | Versioned application name: `applicationName` and `version`; returns management metadata |
| GET `/api/branding/display` | Minimal shared identity: `organizationName`, `applicationName`, `hasLogo`, nullable `logoId` |
| GET `/api/branding/display/logo` | Published PNG only, or HTTP 404 if unavailable |
| GET `/api/organization/branding/logo` | Published PNG only, or HTTP 404 if unavailable |
| POST `/api/organization/branding/logo` | Multipart `file`, validated PNG, at most 1 MiB and 2048 × 2048 pixels; returns metadata after quarantine |
| DELETE `/api/organization/branding/logo` | Remove the published logo and cancel any pending replacement; returns metadata |

All writes require fresh CSRF. Server-side authorization is authoritative. Uploaded bytes are structurally checked (PNG signature, chunks, CRCs, dimensions and successful bounded decoding). V143 stores one pending candidate and one published logo. The existing opt-in ClamAV worker uses the same dedicated scanner identity, authenticated TLS and claim/finish lease signatures. No new login or credentials are required. Enable and configure that worker using the existing attachment scanner configuration when accepting logo uploads. If it is disabled or unavailable, the candidate cannot become visible.

Only an authenticated clean scanner completion with a matching unexpired lease and content hash may publish a candidate. Publication also rechecks the submitter's system-configuration authority. `QUARANTINED` and `ERROR` are pending states; errors are eligible for retry after one minute. `INFECTED` and `CANCELLED` discard candidate bytes. A rejected or pending replacement never hides the prior clean logo. A newer upload supersedes the pending candidate, invalidating its lease. Published and pending bytes are removed on explicit removal; on successful replacement the old published bytes are replaced. Immutable history retains event attribution, identifiers and content hashes, not previous image bytes. This storage is specific to organization branding and does not change Project, Task or calendar attachment retention rules.

Administrators see the latest candidate state (`NONE`, `QUARANTINED`, `ERROR`, `INFECTED`, `CLEAN`, `CANCELLED`); other users see only `NONE` or `CLEAN` based on published content. The binary response is `image/png` with no-store and nosniff. Do not infer permission from UI state. Existing account/session protections, Project terminology and calendar APIs are unchanged.

The React Appearance and logo-management controls use these contracts. API documentation does not itself establish runtime acceptance.

The User Settings page saves appearance preferences directly to the account. Organizational Branding provides manual status refresh and confirmation before removal. The workspace displays published logos only.

V191 adds an application name (default Enterprise Project Management System),
trimmed, nonblank, at most 100 characters and without control characters. A stale
version is rejected; successful changes retain history and leave the logo unchanged.
The current name version is applicationNameVersion in the management response.
V192 exposes the minimal read-only display identity to eligible active,
nonarchived, non-security-restricted human and external stakeholder accounts.
The session filter still denies restricted management and organization operations.
The header/footer use the customized name; the approved organization name/logo
appear in the appropriate dashboard. Native reports take only the published branding.

In the browser, choose PNG, JPEG or WebP (maximum 20 MiB, each dimension
64–8192 pixels, at most 32 million pixels). Transparent or near-invisible
outer margins are automatically trimmed; opaque backgrounds are retained.
The prepared preview preserves aspect ratio, shrinks as necessary to at most
2048 × 2048 pixels and 1 MiB and warns if document resolution is low.
A transparent PNG is recommended. An invisible logo is rejected. Only the
prepared static PNG reaches the existing server validator and quarantine scanner;
browser preparation does not weaken the backend upload limits.
Success feedback is compact, green and clears after five seconds.
