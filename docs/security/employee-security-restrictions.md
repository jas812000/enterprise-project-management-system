# Employee security departmental appointments and restrictions

Cybersecurity and Auditing are departmental responsibilities, not ordinary
project or Team roles. Existing CYBERSECURITY and AUDITOR grants remain
internal compatibility projections. A System Administrator with privileged
assignment authority appoints or removes these positions. A protected
appointment may replace baseline Member access; other conflicting roles or
Team duties must be resolved first. Removal never restores old privileges.

An active Cybersecurity Manager can impose or lift an independent restriction.
A Manager can explicitly grant or revoke an active Cybersecurity Specialist's
restriction clearance. A cleared Specialist can impose but not lift a restriction
and cannot restrict a Manager. No actor can operate on their own account.
Auditors have independent read-only access to security decision history.

A security restriction blocks account access and revokes sessions and tokens
without revoking existing role or Team assignments. If the last eligible Team
lead is restricted, the Team becomes inactive; no automatic alternate promotion
or Team reactivation occurs. Clearing a restriction restores only the account
access held before the restriction, if employment is still active and access
was not independently disabled. Previously inactive accounts stay inactive.
Permanent employment actions remain independent and may revoke assignments.
Account restoration cannot bypass a restriction. Legacy permanent account
lifecycle commands remain separate from the new temporary restriction.

Existing active, unconflicted Cybersecurity and Auditor role grants are mapped
to departmental appointments during V165. No manager authority or Specialist
clearance is inferred. Conflicting, dormant or ambiguous grants stop the
migration for explicit reconciliation. Do not edit old migration checksums.

The protected roster and decision history return uncached responses. All
commands require a current employee version, a reason, a separate authenticated
actor and CSRF protection. Review the corresponding OpenAPI and disposable
Postman examples. Never execute destructive acceptance requests on real
employee records. Live migration and browser acceptance occur after recovery
and automated validation.


## Account administration and baseline access

System Administrators may deactivate an eligible account independently from employment status, using the existing permanent lifecycle command. It closes operational roles, Team duties and sessions; it does not suspend employment. Deactivation of a temporarily restricted account cancels automatic resume but cannot lift the restriction. Activation requires active employment, no active restriction and no retained operational relationships; it establishes baseline Member access only. Existing roles are never silently restored.

The current account response reports `initialAccessRestricted`. Provisioned or administratively restored employees with no effective non-Member role or open nonarchived Team membership may access only Home, Settings and About, including their own password, appearance and verified work email settings. The server re-evaluates this on each authenticated request. Reload the application after an authorized assignment; navigation is not an authorization boundary. Existing accounts without provisioning or restoration evidence are not silently reclassified.

Pending work email proof is superseded on loss of access (including temporary restriction); a new verification is required after access is restored. Employment and permanent deactivation continue to use existing protected Team, leadership, project and session reconciliation. Direct reports subject to temporary restrictions must still be reassigned before employment suspension or separation. A restriction must not disable the last eligible System Administrator.

### API and interface reconciliation

OpenAPI now lists the Employee Directory, Employee Onboarding, Employee Lifecycle, Employee Security and Team Workspace operations. Postman includes lifecycle command examples and read-only workspace references. Complex personnel writes (including onboarding/photo uploads) require the appropriate disposable fixture data and current CSRF token; do not execute reference requests against real employee records. Browser acceptance includes initial restricted navigation, direct URL denial, account deactivation/activation, the restriction/deactivation/lift sequence, email verification after access loss, and existing employment/Team workflows.

## Department, archive and action notifications

Department selection in the employee editor exposes only the positions permitted for that department and the current administrator. V171 separates department membership and job appointment. Department changes require the current employee version and a reason; existing jobs and conflicting active relationships must be resolved first. Specialized HR and security appointment commands retain their own authority checks. Ordinary employee information is saved separately. Cybersecurity Specialist retains the stable `CYBERSECURITY_ANALYST` identifier. Auditing Manager uses the same independent read-only audit role as Auditor; no new management or security mutation authority is granted.

The Employee Archive is a separate protected, paginated read of separated or archived employee records, not a file export. Current employees exclude those records. Historical data is retained.

Employee action notifications reuse the existing bell and notification page. Pending email verification and employment review notices are derived from current protected business state. Informational receipts are durable and recipient-specific. The cutover timestamp prevents replay of all older informational history; pending actions remain discoverable regardless of creation date. The bell also counts unacknowledged authorized Team notices. A restricted initial-access account may open the bell and handle its own account notices without access to operational areas. No security reasons, verification codes or requested personal values appear in notification previews.

External messaging is not introduced by this change; work email verification uses its existing delivery mechanism. Notification counts refresh after relevant writes, when the browser gains focus, and periodically. The database performs current authorization checks; opening or acknowledging a pending action cannot resolve it.
