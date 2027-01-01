# EPMS API reference and smoke workflow

The [OpenAPI working specification](../docs/openapi/epms.openapi.json) describes explicit application routes. It is a draft, not a verified complete API contract. `x-verification-pending` identifies known gaps. The collection includes reference requests and a separate authentication smoke folder.

Import the collection and environment into Postman. Use a separate local EPMS instance connected to a disposable database with a synthetic account, not the shared development database. Verify datasource identity independently before setting `isolatedTestConfirmed` to `YES`. Clear the cookie jar for the test host before running the smoke folder. Enter credentials locally; never export populated environments or cookies. Run only the authentication smoke folder. Stop on failed requests and clear cookies after testing. Reference requests require explicit opt-in and manually supplied bodies/identifiers; they are not an executable end-to-end suite. Never run all reference folders.

OpenAPI does not enforce permissions. Existing EPMS security and database commands remain authoritative.

The optional **Scoped project smoke** folder requires an already-prepared finalized project with a synthetic effective project manager account. Set `project` and `preparedProjectFixture=YES` only for that disposable fixture. It performs scoped reads and a deliberately invalid label request expected to return 400, then logs out. It does not create a fixture. The source inventory, request models and SQL-derived label/board response models do not replace runtime verification. Other database JSON schemas and endpoint-specific authorization remain draft items. A skipped request is not a passed test. The reference folders require explicit per-run opt-in and are not a complete automated functional suite. Disable redirect following; do not export populated credentials or cookies.

The optional Task smoke folder requires an authorized synthetic actor and a known task belonging to the prepared project. Set `task` and `preparedTaskFixture=YES` for that isolated instance only. The project smoke also checks portfolio, metrics, attachment metadata and notifications. Reference folders additionally require `referenceRequestName` to exactly match the manually selected request name; reset the opt-in variables after use. The current workflows are not a complete functional test suite and do not provision data.

## Manual functional examples

These requests are intentionally not a single automatic runner sequence. Use a disposable database with synthetic users, a finalized project, eligible task and appropriate role membership. For write examples use a current authenticated cookie session and fresh CSRF token, established through the manually selected reference CSRF/login/CSRF requests. Set `referenceRequestName` to the exact request title and enable the isolated-reference guard. Run one example at a time. For an outsider example, log out and authenticate as a synthetic actor with no applicable resource permission. For the duplicate label example first create the same unique `labelName`; for time-entry creation use an assigned actor and a valid work date within the task/project rules. The quarantine download test requires a file that is still quarantined (a live scanner may change its status). Only exercise that case with a deterministic quarantined fixture. Export requests create export history, even though they use GET. Never use the persistent development database for these examples. Reset guard variables and clear cookies when done.

The example requests are based on existing HTTP integration test expectations, not newly executed collection results. Actual positive and negative fixture setup and execution are still required. Confidential history, notification dispatch and state-changing administrative operations require particular care; reference requests are not a permission grant.

## Isolated real HTTP authentication fixture

The environment intentionally has no default server URL. The request guard accepts only an explicitly confirmed loopback address (127.0.0.1) on a non-default port from 1024 through 65535, excluding 8080. This guard is not proof of database isolation.

The explicit Maven test `PostmanHttpFixture` starts a real HTTP server on a random loopback port with a disposable PostgreSQL Testcontainers database, verifies datasource identity before seeding a synthetic user, and publishes temporary fixture coordinates to a private review directory supplied by the local validation driver. The driver executes only the authentication smoke folder using Postman CLI. Never run the fixture with persistent datasource overrides. The fixture is not included in default Surefire discovery because Postman CLI is a separate local development tool. Its eight HTTP requests must all execute successfully; a skipped request is not evidence. No production database credentials or real user data are needed.

Additional scoped project/task, attachments, exports and administrative workflows require separate prepared fixtures and contract reconciliation. Authentication smoke success is not complete API acceptance.

## Disposable business acceptance workflow

The business folder contains 120 named HTTP requests, including login/logout as prerequisites and positive/negative operations across Team, Project, Task, Label, collaboration, attachment quarantine, time entry, notification preferences, search and reporting. It is disabled unless `preparedBusinessFixture=YES` and the loopback isolation guard passes. The explicit test fixture starts on a random loopback port, verifies both datasource URLs against its disposable PostgreSQL container, creates synthetic actors, and prepares the Project using existing protected commands. The driver supplies a private temporary environment, runs only the business folder with Postman CLI and requires every expected request and assertion in sequence. It does not enable general reference requests. The fixture additionally verifies selected final database records. No persistent datasource or real credentials should be used.

The multipart request includes only a synthetic text payload. Automatic attachment scanning is disabled in this fixture to make quarantine assertions deterministic; the existing live scanner regression separately verifies real clean/infected scanning. Binary export headers are checked by Postman and native document contents remain covered by existing integration tests. Use the Newman-compatible JSON reporter option with Postman CLI; Newman itself is not required. The CLI runs locally with no account login.

Representative business acceptance is not proof of every endpoint, nested historical projection, authorization combination or error branch. Refer to the source implementation and outstanding contract notes until reviewed.

## Organization profile reference

The OrganizationProfileController reference folder contains GET and PUT requests. Use only a verified disposable fixture and the existing reference opt-in. Read the current version first; for PUT, authenticate with the applicable name or description authority, refresh CSRF, and supply `name`, `description`, `version`, `reason` and `confirmed` in `OrganizationProfileController_update_body`. Keep unauthorized fields unchanged; set `confirmed` to true for a name change. System Administrators with the applicable permission, Organization Administrators and active Human Resources Managers can change the name. Organization Administrators and active Human Resources Managers and Generalists can change the description. An authenticated actor lacking the applicable field authority must receive 403 on an unauthorized update; a stale authorized version must receive 409. The existing calendar and terminology reference requests retain their own role requirements. The new profile references are not part of the historical 120-request business workflow.

## Appearance and branding reference

The AppearanceController reference folder includes nine operations. Use the existing disposable-fixture and single-request opt-in guards. For preferences, retrieve the current version and supply a synthetic request body. For logo submission, select a synthetic PNG manually. The scanner must be configured before publication can be observed. Do not run these reference requests against the persistent development database.

Organization profile editing follows the field-specific permissions documented in [profile](../docs/organization-profile.md). Branding administrators manage application name and logo; restricted accounts use the minimal display endpoints only.

Recovery reference requests must use disposable accounts and explicit opt-in. The supported face-to-face workflow requires two independent eligible officers, each confirming their current password; the temporary password is conveyed in person, then used on the ordinary Sign In page. Ordinary email recovery uses a five-minute single-use link. Never persist reset tokens or temporary passwords in Postman. See [password recovery](../docs/security/password-recovery.md) for current behavior and configuration.

## Employee assignments and Project Management Assistant references

The seven added reference requests are individually opted in, not part of the historical smoke or business runner. Set `referenceRequestName` to the exact selected title, `allowReferenceRequests=I_HAVE_VERIFIED_ISOLATED_TEST_DATA`, and use a verified disposable loopback fixture. Supply the `gEmployeeId`, `gDepartmentId`, `gEmployeeVersion`, `gJobCode`, `gProjectId`, `gAssistantId`, `gProjectVersion` and `gProposalId` variables as needed. For the existing official-information reference, set `gCurrentDepartmentJson` and `gCurrentJobTitleJson` to the current JSON values (including quotes for strings, or null). Use current record versions, an independent authorized actor, synthetic data and a fresh CSRF token for writes. Department removal uses JSON null; job removal uses NONE. Specialized HR/security appointments retain their distinct endpoints. The effective Project Manager assigns assistants and reviews proposals; an eligible assigned assistant reads its scoped Project and submits a pending draft proposal. Approval is a separate manager operation and rechecks current scope and version. Do not run the reference folder as a sequence. Reset opt-in variables and clear cookies after use.

## Project workspace references

The Project workspace reference folder adds eight individually guarded requests for capabilities, overview, assistant discovery, setup context/options, lifecycle, support and criterion withdrawal. Supply synthetic project and criterion identifiers and the current project version for withdrawal. Use a verified disposable fixture, fresh CSRF for writes and the existing exact request-name opt-in. These are reference requests, not an extension of the automated business acceptance sequence. Their independent execution is not claimed.

## Task workspace and browser session references (V178–V180)

The additional seven individually guarded reference requests cover session policy read/update/activity, Project unread count, reviewer access history, recovery board filtering and projected Task history. Use an isolated V180 synthetic fixture, the existing loopback guard, exact referenceRequestName and allowReferenceRequests=I_HAVE_VERIFIED_ISOLATED_TEST_DATA. Set gProjectId, gTaskParticipationId and gTaskId to authorized fixture identifiers as needed. For the inactivity policy update, set gIdleMinutes to an unquoted integer between 2 and 30; authenticate as an active System Administrator and obtain fresh CSRF. Activity POST also requires CSRF. Reviewer history uses an authorized effective PM or eligible development lead; ordinary members are denied. The activity request is an explicit mutation even though it has no JSON body. The new references are not an extension of the eight-request authentication or 120-request business acceptance sequences and have not been independently executed. Source and representative automated/browser acceptance are documented in [Task workspace and browser session contracts](../docs/frontend/task-workspace.md). Reset opt-in variables and clear cookies afterward.

## Dashboard, Viewer and external Stakeholder references (V181–V188)

Use a disposable isolated fixture only, with the collection's loopback guard and isolatedTestConfirmed=YES. The ProjectPortfolioController and External Stakeholders reference folders require allowReferenceRequests=I_HAVE_VERIFIED_ISOLATED_TEST_DATA and referenceRequestName matching the single request title. Set projectId, viewerId or stakeholderId to authorized fixture identifiers, and stakeholderTemporaryPassword only in a local/private variable; never export it. Use the Organization Administrator for external registration/directory/deactivation, the effective Project Manager for assignment changes, and the external account for its aggregate progress. Complete first-use password change and obtain fresh CSRF for writes. Deactivation requires the current version. Do not run the folders as a sequence. Reset opt-in variables and clear cookies on completion. Reference request presence is not a claim of independent Postman execution.

## Personal messages, shared branding and native report references (V189–V192)

The OrganizationMessageController reference folder now contains six operations.
Use the exact request-name guard, verified isolated fixture and local variables.
For send, supply OrganizationMessageController_send_body as JSON: body and an
authorized recipient list, or replyToId with optional explicit recipients.
For state, supply the visible event ID and action. For recipients, supply
messageRecipientQuery and optionally append replyToId for an eligible visible
reply. For branding PUT, use AppearanceController_saveApplicationName_body
with applicationName and version from the management response. Display GETs
must not disclose management details to initially restricted assistants or
stakeholders. Logo POST remains multipart prepared PNG only.

The existing task and portfolio export requests return data-only CSV, branded
XLSX and PDF as documented in [browser verification and reporting](../docs/frontend/verification-messaging-and-reports.md).
Use an isolated fixture; export GETs record history. The six added reference
requests do not alter the existing automated smoke/business folders and have
not been independently executed in Postman. Reset opt-ins and clear cookies.
