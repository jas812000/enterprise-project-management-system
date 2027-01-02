# Browser verification, messages and report exports

## Verification

Use the existing Vitest, React Testing Library and jsdom stack. From `frontend/`,
run `npm test`, `npm run typecheck`, `npm run lint`, and `npm run build`.
The frontend suite covers the API request/error contract, session restoration and
routing, shared form/feedback interactions, project support, calendar, reporting,
branding image preparation, personal messaging and scoped stakeholder workflows.
Mocked browser tests are not proof of server authorization. Backend HTTP/database
integration tests and manual browser checks against a disposable PostgreSQL fixture
exercise the corresponding authorization and end-to-end behavior. Review the current
test results rather than inferring a coverage percentage or exhaustive role coverage.
The accepted local regression at this checkpoint was 504 frontend tests in 41 files,
787 backend tests passed, four documented opt-in tests skipped, and 10 local quality
scanners with zero findings. Hosted enforcement remains a separate gate.

Manual browser acceptance uses a temporary backend and Vite origin with synthetic
accounts and a disposable database, not the normal EPMS instance. The local
browser launcher and evidence are external to the repository. Do not commit fixture
passwords, generated credentials, downloaded reports or backup dumps. Browser checks
include representative keyboard, Light/Dark and narrow-viewport behavior; they
are not an accessibility certification.

## Calendar

Enter an event's local date and time in the organization's configured IANA time
zone; the browser accepts forms such as 0900, 15:20, 9am and 330pm and sends an
unambiguous instant. Nonexistent/ambiguous daylight-saving times are rejected.
Reminders are positive whole minutes/hours/days, up to 30 days. Timed milestones
display separate Event Type, Date and Time labels, a readable date and the local
zone abbreviation, respecting the saved 12/24-hour preference. Authorization and
the original calendar API contracts are unchanged.

## Separate notifications and messages

The Notifications sidebar and bell are for protected system-generated notifications,
including the Project notification preferences and dispatch failures workspace.
The Messages sidebar and envelope are for personal organization messages with
independent unread counts. Inbox, Sent, Archived, Compose Message, Reply and Reply
All do not grant additional project or directory authority. Read/unread,
archive/restore are personal state; another recipient's state is unchanged.

Current eligible internal actors can send a direct message to one or several
distinct eligible internal recipients (maximum 50, no self-recipient).
External stakeholders can exchange only one-to-one messages with currently authorized
effective project managers with PROJECT_READ for a project within their current
stakeholder scope. No mixed internal/external groups, stakeholder broadcast, or
stakeholder-to-stakeholder directory discovery. Eligible initially restricted
assistants can use personal messages without gaining reports, notifications or
unassigned project access. Current eligibility and audience checks apply on
every read, send, recipient search and state change.

For an internal direct reply, Reply selects the original sender, Reply All selects
the current eligible prior participants other than the actor, and authorized
recipients may be added or removed. Team replies remain scoped to the original
Team. Contact replies involving a stakeholder remain fixed to the other eligible
contact. Broadcasts cannot be replied to. A new recipient only sees the new event;
the earlier event ID is suppressed and the thread ID is projected to a visible
event if the original thread is inaccessible. The server retains per-event
audiences and does not expose earlier bodies. Legacy protected Team and broadcast
send contracts remain available to appropriately authorized API actors, not as
an unrestricted UI or directory.

| Method | Endpoint | Result |
| --- | --- | --- |
| GET | /api/messages | Legacy combined active or archived personal projection |
| GET | /api/messages/page | Folder ALL, INBOX, SENT or ARCHIVED; default INBOX |
| GET | /api/messages/recipients | Eligible recipient id, name and external flag; optional replyToId scopes search |
| GET | /api/messages/unread | unreadCount (unread, unarchived received messages) |
| POST | /api/messages | Send or reply; body and permitted audience; eventId/threadId |
| POST | /api/messages/{eventId}/state?action=READ | READ, UNREAD, ARCHIVE or RESTORE; personal state only |

Page and recipient search defaults are limit 50, offset 0; limit 1–100, offset
nonnegative and recipient query at most 200 characters. All writes require CSRF.
See the [OpenAPI contract](../openapi/epms.openapi.json) for request schemas.

## Shared branding and report presentation

The [branding contract](../appearance-and-branding.md) distinguishes a restricted
management workspace from the minimal shared display identity. The EPMS product
mark and approved palette remain unchanged. Only currently published, clean
organization PNG bytes are used by XLSX and PDF exports. Pending or rejected
images never appear. If no logo exists, report names and content remain intact.

Portfolio reporting uses the selected authorized page and its current name,
status, date, team and sort filters. From a finalized Project, Open Tasks →
Open Task Reports offers independent report pagination (100 rows per page), refresh
and CSV/XLSX/PDF downloads. Closing, refreshing or leaving the workspace resets
its state. The report is not displayed in individual task details. Task board
filters do not change the report; authorized, nonarchived tasks (including
cancelled) are sorted by due date and Task ID. Report metrics respect the same
scope; a failed metrics request does not expose export buttons. Failed downloads
require refresh; closing cancels an in-flight client request.

| Format | Portfolio columns | Task columns |
| --- | --- | --- |
| CSV / Excel Data | projectId,name,status,startDate,endDate | taskId,title,status,startDate,dueDate,team,visibleWorkMinutes |
| PDF | Project ID, Project Name, Status, Start Date, End Date | Task ID, Title, Status, Start Date, Due Date, Team, Visible Work Minutes |

CSV is UTF-8 data only, with no branding metadata. Excel has Report Information
and Data worksheets in that order; report identity, UTC generated time, scope,
limit/offset and row count are in Report Information. Data includes frozen headers,
filters, date cells and numeric work minutes. PDF uses landscape pages, the
established navy/blue palette, human-readable labels and dates, complete UUIDs,
column wrapping and page numbering. Empty authorized results preserve headers,
branding and metadata; PDF shows No matching projects/tasks. Native exports
describe the selected page, not an unrestricted whole-organization export.

Task reports require effective project manager or eligible scoped development
authority. Work minutes are scoped to the actor's own entries unless effective PM
or eligible lead for that task. Viewer, initially restricted assistant and external
stakeholder progress access do not grant internal export rights. A report GET
records export history. Use only synthetic authorized fixtures for export testing.

## Protected migration sequence

V189 implements the organization message workspace and current stakeholder
contact checks; V190 protects explicit reply audiences and history isolation;
V191 adds versioned application-name branding; V192 exposes minimal shared
published branding to eligible accounts. No new direct runtime table grants.
Apply through the existing migration operator with reviewed checksums, isolated
rehearsal, recovery point and temporary owner grants removed and audited. V192
is the messaging and branding checkpoint. Both local databases subsequently
passed migration and audit at V193 with zero pending versions. The independent
[local Docker installation](../../docker/container/README.md) has passed browser
and restart acceptance; production deployment and hardening remain later work.
