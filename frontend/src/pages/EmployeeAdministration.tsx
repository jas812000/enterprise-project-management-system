import { useEffect, useState } from 'react';
import type { FormEvent } from 'react';
import type { Employee } from '../api/employees';
import { ApiError, request } from '../api/client';
import { validWorkEmail } from '../api/workEmail';
import { Button, Field, Status } from '../components/ui';

const failures: Record<string, string> = {
  DENIED: 'Your current authority does not permit this operation.',
  STALE: 'The employee record changed. Reload before retrying.',
  BLOCKED: 'Change blocked by account or Team dependencies. Resolve leadership, succession or security restrictions first.',
  DIRECT_REPORTS: 'Reassign the employee’s organizational direct reports first.',
  SEPARATED: 'Separated employment records cannot be reactivated.',
  DUPLICATE_EMAIL: 'The proposed work email is already in use.',
  EMAIL_INVALID: 'Enter a complete work email, such as name@example.com.',
  MAIL_UNAVAILABLE: 'Verification delivery is unavailable. No work email change was applied.',
  INVALID: 'The supplied details or requested transition are invalid.',
  EXPIRED: 'The verification request expired. Ask an authorized administrator to initiate another.',
  LOCKED: 'Too many incorrect verification attempts. Request a new verification.',
  RATE_LIMITED: 'Wait before requesting another verification.',
  INVALID_CODE: 'The verification code is incorrect.',
};
function failure(cause: unknown) {
  if (cause instanceof ApiError) {
    const data = cause.problem as { code?: string } | undefined;
    return failures[data?.code ?? ''] ?? (cause.status === 403 ? failures.DENIED : 'Request not completed. Reload before retrying.');
  }
  return 'Request not completed. No successful change has been confirmed.';
}
export function EmploymentAdministration({ employee, saved, account = false, requestOnly = false }: { employee: Employee; saved: (message: string) => void; account?: boolean; requestOnly?: boolean }) {
  const [open, setOpen] = useState(false);
  const [operation, setOperation] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); if (busy || !operation) return;
    const form = new FormData(event.currentTarget);
    setError(''); setBusy(true);
    try {
      const result = await request<{ code: string }>(`/api/employees/${encodeURIComponent(employee.userId)}/${account ? 'account' : requestOnly ? 'employment-requests' : 'employment'}`, { method: 'POST', body: {
        version: employee.version, operation, emergency: form.has('emergency'), reason: String(form.get('reason') ?? '').trim(),
      } });
      if (result?.code !== (requestOnly ? 'REQUESTED' : 'APPLIED')) throw new Error('Change not confirmed');
      setOpen(false); setOperation('');
      saved(requestOnly ? 'Employment request submitted for approval.' : account ? (operation === 'DEACTIVATE_ACCESS' ? 'Account access deactivated.' : 'Baseline account access restored.') : 'Employment status updated successfully.');
    } catch (cause) { setError(requestOnly && cause instanceof ApiError && (cause.problem as { code?: string } | undefined)?.code === 'CONFLICT' ? 'An employment request is already pending for this employee. Resolve it before submitting another.' : failure(cause)); } finally { setBusy(false); }
  }
  return <section className="panel personnel-section"><h3>{account ? 'Account Administration' : requestOnly ? 'Employment Change Request' : 'Employment Administration'}</h3>
    <Button intent="secondary" aria-expanded={open} onClick={() => { setOpen(!open); setError(''); setOperation(''); }}>{account ? (open ? 'Close Account Administration' : 'Manage Account') : (requestOnly ? (open ? 'Close Employment Request' : 'Request Employment Change') : (open ? 'Close Employment Administration' : 'Manage Employment'))}</Button>
    {open && <form className="employee-spaced-form" onSubmit={event => void submit(event)}><fieldset disabled={busy}>
      <label htmlFor={account ? "account-transition" : "employment-transition"}>{account ? "Account Operation" : "Employment Operation"}</label><select id={account ? "account-transition" : "employment-transition"} required value={operation} onChange={event => setOperation(event.target.value)}>
        <option value="">Select an operation</option>
        {!account && (employee.employmentStatus === 'SUSPENDED' || employee.employmentStatus === 'NOT_RECORDED') && <option value="ACTIVATE">Reactivate Employment</option>}
        {!account && employee.employmentStatus === 'ACTIVE' && <option value="SUSPEND">Suspend Employment</option>}
        {!account && employee.employmentStatus !== 'SEPARATED' && <option value="SEPARATE">Separate Employment Permanently</option>}
        {account && !employee.active && !employee.securityRestricted && employee.employmentStatus === 'ACTIVE' && <option value="RESTORE_ACCESS">Restore baseline Member access</option>}
        {account && (employee.active || employee.securityResumePending) && <option value="DEACTIVATE_ACCESS">Deactivate Account Access</option>}
      </select>
      {(operation === 'SUSPEND' || operation === 'SEPARATE' || operation === 'DEACTIVATE_ACCESS') && <><Status warning>Access, existing roles and Team duties will be revoked. Resolve leadership and direct-report obligations before proceeding.</Status>
        <label><input type="checkbox" name="emergency" /> Emergency transition — invoke existing emergency succession safeguards</label></>}
      {account && employee.securityRestricted && <Status warning>Cybersecurity restrictions cannot be lifted here. Deactivation cancels any pending automatic restoration.</Status>}
      {account && operation === 'RESTORE_ACCESS' && <p>Restores baseline access only. Operational roles and Team relationships must be assigned separately.</p>}
      {operation === 'ACTIVATE' && <p>Activating employment does not restore security roles, account access or Team assignments.</p>}
      <Field id={account ? "account-reason" : "employment-reason"} name="reason" label={account ? "Account Change Reason" : "Employment Change Reason"} required maxLength={500} />
      {requestOnly && <p>No employment or account change occurs until an authorized reviewer approves this request.</p>}
      <label><input type="checkbox" required /> Confirm This Operation</label>
      <div className="employee-form-actions"><Button intent={operation === 'SEPARATE' || operation === 'DEACTIVATE_ACCESS' ? 'danger' : operation === 'SUSPEND' ? 'warning' : 'primary'} pending={busy} type="submit">{account ? "Apply Account Change" : requestOnly ? "Submit Employment Request" : "Apply Employment Change"}</Button><Button intent="secondary" onClick={() => setOpen(false)}>Cancel</Button></div>
    </fieldset>{error && <Status error>{error}</Status>}</form>}
  </section>;
}
export function WorkEmailAdministration({ employee }: { employee: Employee }) {
  const [open, setOpen] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); if (busy) return;
    const data = new FormData(event.currentTarget);
    const email = String(data.get('email') ?? '').trim();
    if (!data.has('confirmEmail')) { setError('Confirm the work email change before sending verification.'); return; }
    setError(''); setNotice(''); if (!validWorkEmail(email)) { setError(failures.EMAIL_INVALID); return; }
    setBusy(true);
    try {
      const result = await request<{ code: string }>(`/api/employees/${encodeURIComponent(employee.userId)}/work-email`, { method: 'POST', body: { version: employee.version, email, reason: String(data.get('reason') ?? '').trim() } });
      if (result?.code !== 'ISSUED') throw new Error('Verification delivery not confirmed');
      setNotice('Verification sent to the proposed work email. The existing login remains unchanged until the employee verifies it.'); setOpen(false);
    } catch (cause) { setError(failure(cause)); } finally { setBusy(false); }
  }
  return <section className="personnel-section" aria-label="Change work email"><h4>Current Work Email</h4><p>{employee.email}</p>
    {notice && <Status success>{notice}</Status>}<Button intent="secondary" aria-expanded={open} onClick={() => { setOpen(!open); setError(''); }}>{open ? 'Close Work Email Change' : 'Change Work Email'}</Button>
    {open && <form className="employee-spaced-form" onSubmit={event => void submit(event)}><fieldset disabled={busy}>
      <Field id="new-work-email" name="email" label="New Work Email" type="email" required maxLength={254} />
      <Field id="work-email-reason" name="reason" label="Work Email Change Reason" required maxLength={500} />
      <p className="correction-pending-status">The current login stays active until verification. Successful verification invalidates existing sessions and changes the login address.</p>
      <label><input type="checkbox" name="confirmEmail" required /> Confirm Work Email Change</label>
      <div className="employee-form-actions"><Button intent="primary" pending={busy} type="submit">Send Verification</Button><Button intent="secondary" onClick={() => setOpen(false)}>Cancel</Button></div>
    </fieldset>{error && <Status error>{error}</Status>}</form>}
  </section>;
}
export function OwnWorkEmailVerification({ owner }: { owner: string }) {
  const [pending, setPending] = useState<{ requestId: string; requestedEmail: string; expiresAt: string } | null>(null);
  const [notice, setNotice] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    const controller = new AbortController();
    void request<typeof pending>('/api/employees/me/work-email', { signal: controller.signal }).then(data => {
      if (!controller.signal.aborted && data?.requestId) setPending(data);
    }).catch(() => { if (!controller.signal.aborted) setError('Work email verification is currently unavailable.'); });
    return () => controller.abort();
  }, [owner]);
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); if (busy || !pending) return;
    const code = String(new FormData(event.currentTarget).get('code') ?? '').trim();
    setBusy(true); setError('');
    try {
      const result = await request<{ code: string }>('/api/employees/me/work-email/confirm', { method: 'POST', body: { requestId: pending.requestId, code } });
      if (result?.code !== 'APPLIED') throw new Error('Work email change not confirmed');
      setNotice('Work email verified and updated. Sign in again using the new work email.'); setPending(null);
    } catch (cause) { setError(failure(cause)); } finally { setBusy(false); }
  }
  return <section className="personnel-section"><h3>Work Email Verification</h3>{notice && <><Status success>{notice}</Status><a href="/login">Sign in with new email</a></>}{error && <Status error>{error}</Status>}
    {pending ? <form className="employee-spaced-form" onSubmit={event => void submit(event)}><fieldset disabled={busy}><p>Proposed work email: {pending.requestedEmail}</p>
      <Field id="work-email-code" name="code" label="Verification Code" autoComplete="one-time-code" required maxLength={43} />
      <Button intent="primary" pending={busy} type="submit">Verify Work Email</Button></fieldset></form> : !notice && <p>No pending work email verification.</p>}
  </section>;
}
