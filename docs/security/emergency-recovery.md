# EPMS emergency administrative recovery

## 1. Scope and current limitations

This document governs administrative account lockout, not restoration of a lost server or database. It supplements [Password recovery and transactional email](password-recovery.md) and describes the current face-to-face recovery workflow.

Offline last-resort administrative recovery is not currently supported. A protected offline recovery mechanism, verified staffing, and verified production email delivery are prerequisites for production recovery activation. Both recovery feature switches remain disabled by default. Do not enable public production recovery until the prerequisites in this document are satisfied.

## 2. Supported recovery paths

| Scenario | Authorized recovery path |
| --- | --- |
| Eligible ordinary account with access to registered email | Self-service email recovery; five-minute, single-use reset link. |
| Ordinary account requiring face-to-face recovery | Two independent eligible officers; Organization Administrators, System Administrators or Cybersecurity personnel, subject to current authority. |
| Privileged account requiring recovery | Two independent eligible System Administrators or Cybersecurity personnel; Organization Administrators are excluded. |
| Sole System Administrator cannot sign in | Two other independently authenticated, eligible Cybersecurity officers. |
| Fewer than two eligible, independently accessible officers | Stop and escalate; no supported offline recovery mechanism is available. |

Neither officer may be the account owner. The first officer cannot approve the second stage. An Organization Administrator, System Administrator, Cybersecurity officer or Auditor is a privileged recovery target. Disabled or archived accounts and administrative unlocks remain subject to the existing account lifecycle rules.

### Face-to-face recovery

1. The account owner prepares a new permanent password, requests Assisted Account Recovery through Forgot Password and meets both officers independently.
2. The first eligible officer opens Account Recovery, reviews the generated case reference and account details, verifies the person's identity in person using the organization's approved identity-verification procedure, confirms the attestation and re-enters their own current EPMS password.
3. A different eligible officer independently repeats the identity verification and password confirmation within the 15-minute independent approval window. The first officer must never receive the temporary credential.
4. EPMS issues a one-time 12-character temporary password with a three-minute lifetime and a maximum of three failed attempts. Only the second officer sees the issued password and communicates it directly to the owner face-to-face. Close the temporary-password display after communication; closing the display does not cancel the credential.
5. The owner signs in through the single Sign In page. A valid temporary credential opens only a five-minute restricted password-change session. The owner establishes a permanent password and signs in again normally. Neither officer receives the permanent password.
6. Review EPMS audit events and security notifications. If temporary authentication or the restricted session expires, follow a new independently authorized recovery process. Do not repeatedly retry rejected approvals or bypass rate limits.

An officer's password confirms the officer's own identity; it does not independently establish the account owner's identity. EPMS records the generated recovery reference, officer identities and attestations. It does not store identity documents or proof of a physical encounter. The organization must establish the actual identity-verification method before production activation.

## 3. Interim escalation when normal recovery is unavailable

This is an incident-containment and escalation procedure, not a working offline account-reset mechanism.

1. Record the incident reference, affected account, observed symptoms, and available authorized personnel without recording passwords or recovery tokens.
2. Confirm whether two eligible officers can independently authenticate through the normal workflow. If not, stop approval attempts and keep recovery disabled where it has not been enabled.
3. Notify the organization's designated security incident authority and infrastructure/database custodians. Preserve relevant audit history, application logs, migration history and existing backups. Protect the evidence from unauthorized access.
4. Identify an existing verified, restorable backup and assess the scope of the incident. Do not restore over live data merely to reset an account. A full restore is a separate, authorized incident decision and may lose later transactions; it is not an approved password-reset workaround.
5. Do not directly edit credential tables, grant application privileges to circumvent approval, invent a master password, use another person's account, or approve an email-only privileged reset. Do not use ad hoc SQL as an account recovery procedure.
6. Resume the normal assisted workflow only when two independently authorized officers are available. Otherwise escalate the incident to the designated security incident authority; no supported last-resort account reset is currently available. Keep the incident open until access is restored through an approved path and reviewed.

## 4. Production recovery prerequisites

- Establish at least two independently accessible System Administrators and two Cybersecurity officers as the recommended staffing baseline, with two independently designated emergency custodians. Verify actual availability, independence, identity checks and current authority; synthetic accounts do not demonstrate operational readiness.
- Design a protected offline recovery utility outside the public web interface. Require authorized infrastructure access and two independent emergency custodians. Enforce dual control; do not merely rely on a single operator asserting that another person approved. Do not introduce a universal password, public recovery endpoint or single-person privileged bypass.
- Verify database integrity and suitable recovery coverage before execution. Restrict recovery to a designated eligible System Administrator account. Use protected, narrowly scoped operations; revoke previous sessions, invalidate outstanding recovery credentials and require a permanent password change before application access. Record mandatory security audit history without credential secrets.
- Test the utility against a disposable database, including loss of all interactive recovery officers, missing or duplicate authorization, expired or invalid authorization, unauthorized targets, failed operations, replay, concurrent use, session revocation and successful restricted recovery. Verify denied and failed operations leave no unauthorized credential or privilege changes.
- Test backup restoration independently and document incident authorization, evidence retention, escalation, emergency access and post-recovery review. Define deployment-specific procedures and test them before activation.
- Verify authenticated production SMTP, encrypted transport and certificate validation, approved sender and trusted HTTPS application origin, real mailbox delivery and control, retry/alert behavior, and secret-free informational security notices. Mailpit is local capture, not production delivery evidence. Verify production password-screening integration.
- Verify operational documentation, audit and authorization controls, and security tests before production activation. Do not enable public production recovery until these prerequisites have been met.

## 5. Email notification policy

EPMS is the authoritative location for reviewing, approving and resolving activity. Security notifications are informational and contain tracking references. A reference identifies a case or audit event; it conveys no approval authority. Temporary passwords, permanent passwords and assisted-recovery reset links are never emailed. The approved exception is the five-minute reset link sent to the registered mailbox of an eligible ordinary account during self-service recovery.
