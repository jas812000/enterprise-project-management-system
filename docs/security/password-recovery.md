# Password recovery and transactional email

Recovery is disabled by default. Ordinary email reset and two-person face-to-face assistance are implemented. Privileged accounts cannot use ordinary email-only recovery.

## Recovery controls

- Generate opaque 32-byte random tokens using the existing authentication token generator. Persist SHA-256 token digests only, in a restricted table. Tokens expire five minutes after issuance.
- Normalize the account lookup and protect its audit identifier with the existing HMAC key. Audit requests using account and source digests, not reset secrets. Protect request and completion operations with the existing source limiter.
- Count requests in a rolling 15-minute window. Only the first three eligible requests can issue a link. Requests two and three create alerts; request four and later creates priority audit events. Send priority notification at the threshold, while later attempts remain in the immutable audit trail rather than flooding inboxes. Requests blocked by the source limiter are separately recorded as rate-limit events.
- A token is bound to the credential version and registered email at issuance. At consumption, recheck current role membership, account activity and email, credential version, expiry and single-use state under existing transaction locks. Successful completion invalidates every outstanding recovery token for that account and revokes all persistent sessions in the same transaction as credential update and the mandatory completion audit.
- Reuse the existing password policy and Argon2id encoder. Reject compromised passwords and require a successful password screening decision before recovery; unlike ordinary password changes, recovery does not issue a provisional credential during screening outages.
- A disabled or archived account, an account other than an eligible HUMAN or EXTERNAL_STAKEHOLDER, an inactive organization, an account requiring administrative unlock, or a currently privileged account cannot use this ordinary reset. V188 extends ordinary and assisted recovery to eligible external Stakeholders without granting internal roles. The System Administrator, Organization Administrator, Cybersecurity and Auditor are privileged recovery roles.
- Reject email-only recovery for privileged accounts even when the role was granted after token issuance.

## Mail and notices

A configured Spring Mail sender sends an owner-only reset link, whose token is in the URL fragment rather than the HTTP query string. Other security emails contain event type and reference, never a token or password. Current active System Administrator and Cybersecurity recipients are resolved using the V144 protected function; account owners receive the completion notice as well. Security notices are independent of ordinary notification preferences. Failure to send a reset link invalidates the issued token and creates a delivery-failure audit event. Security notices are queued in the same transaction as their audit event. V146 provides bounded automatic delivery, a two-minute claim lease, authorization rechecks before sending, and exponential retry up to one hour. SMTP delivery is at least once: a crash after SMTP acceptance but before acknowledgement can cause a duplicate. No reset token, password, or recipient email is stored in the queue. The operational security-alert inbox remains outstanding. Email acceptance by SMTP is not proof of delivery to a user's mailbox.

### Local development

`docker compose -f docker/mailpit/compose.yaml up -d` starts a pinned, local-only Mailpit container, binding SMTP on `127.0.0.1:1025` and the web inbox on `127.0.0.1:8025`. Use only disposable synthetic addresses and data. Stop the service after testing. The capture server is not for production use and does not relay mail. Automated tests use simulated delivery and a disposable Mailpit container; no real email is sent.

### Independent containerized development

The full local Compose installation uses its own Mailpit service on a private
network. Its web inbox is http://127.0.0.1:18025; SMTP is not published.
Use the [container operator](../../docker/container/README.md) to explicitly
enable or disable local self-service recovery. The optional local preference
survives stack restart. Recovery links target http://localhost:8088. Mail is
captured locally and not relayed; the Mailpit message store is temporary.
Ordinary email reset remains restricted to eligible accounts; assisted
privileged-account recovery is disabled in this stack. The separate
host-development Mailpit instructions above remain unchanged.

### Transport configuration

For the host-development or approved non-container runtime, the recovery service and custom mail configuration activate only when `EPMS_PASSWORD_RECOVERY_ENABLED=true`; enable only in an approved environment. Defaults leave recovery disabled. Production transport requires authenticated SMTP and mandatory STARTTLS with certificate hostname verification. The configured public origin must be HTTPS; local development permits only loopback HTTP/HTTPS origins. Keep mail credentials in the existing private environment/configuration outside Git. No credentials are committed. The application does not derive the reset-link origin from an HTTP Host header.

| Environment variable | Purpose |
| --- | --- |
| EPMS_PASSWORD_RECOVERY_ENABLED | Defaults to false; enable only under approved operational safeguards |
| EPMS_RECOVERY_MAIL_MODE | `local` or `smtp` |
| EPMS_RECOVERY_MAIL_HOST | Loopback for local; organization-configured SMTP host for production |
| EPMS_RECOVERY_MAIL_PORT | SMTP port |
| EPMS_RECOVERY_MAIL_USERNAME | Required for authenticated production mode |
| EPMS_RECOVERY_MAIL_PASSWORD | Required for authenticated production mode; keep private |
| EPMS_RECOVERY_MAIL_FROM | Approved sender mailbox |
| EPMS_RECOVERY_MAIL_ORIGIN | Trusted application origin; HTTPS for production |

For assisted recovery also set `EPMS_ASSISTED_RECOVERY_ENABLED=true` in the approved private runtime environment. Both switches default to false. Do not enable production recovery until the [emergency recovery policy](emergency-recovery.md) prerequisites have been met.

## Face-to-face assisted recovery

1. The account owner selects Forgot Password, then Assisted Account Recovery, and submits the registered email. The first approval must occur within 15 minutes of request creation.
2. An eligible officer opens Account Recovery, selects the request under Awaiting First Approval, independently verifies the owner face-to-face, confirms the attestation and enters their own current password. No temporary password is displayed.
3. A different eligible officer opens the request under Awaiting Independent Second Approval, independently verifies the owner face-to-face and re-enters their own current password. The second approval must occur within 15 minutes of the first. The queue displays the generated recovery reference, identity details, roles, department when assigned and first officer details. No manually entered verification reference is required.
4. The second officer sees a randomly generated 12-character temporary password once, communicates it face-to-face and selects Close Temporary Password. Closing the display does not revoke the credential. EPMS stores only the Argon2id hash, revokes existing sessions and invalidates outstanding reset links upon issuance. Never email, copy into a ticket or log the credential.
5. The owner uses the ordinary Sign In page. The server chooses the credential type from stored recovery state. The temporary password expires in three minutes, is single-use and is invalidated after three incorrect attempts. Successful authentication opens only Establish Permanent Password, with a five-minute nonrenewable restricted session. Cancel Recovery signs out. Set a compliant 15–128 character permanent password and then sign in normally. Expiration requires a new independently authorized request.

Organization Administrators may assist ordinary accounts only. System Administrators and Cybersecurity officers may assist ordinary or privileged accounts subject to current authorization and independence. Nobody may approve their own recovery. Two independent eligible Cybersecurity officers can recover the sole System Administrator. Approval operations require CSRF, fresh officer password confirmation and source rate limiting. The server enforces eligibility and stage deadlines; the browser countdown is informational. Failed or expired requests must not be bypassed.

The older email-assisted administration routes are unavailable when face-to-face assistance is enabled; use the supported face-to-face workflow. Email-only self-service remains available for eligible ordinary accounts. Recovery emails other than the ordinary self-service reset link are informational and contain no credential or actionable recovery link. The reset link expires five minutes after issuance, not opening. EPMS records independent attestations but cannot establish that actual human identity verification took place.

If two eligible officers are unavailable, stop and escalate according to the [emergency recovery policy](emergency-recovery.md). Offline last-resort recovery is not implemented. Production authenticated SMTP/TLS, mailbox control and independently verified staffing remain deployment prerequisites.

A successful email password reset displays the confirmation and redirects to Sign In after five seconds. The user must authenticate with the new password; no authenticated session is created by the confirmation page.
