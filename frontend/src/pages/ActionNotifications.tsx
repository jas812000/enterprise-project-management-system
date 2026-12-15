import { useEffect, useState } from 'react';
import { request } from '../api/client';
import { Button, Status } from '../components/ui';
import { EmploymentRequestQueue } from './EmploymentRequestQueue';
import { OwnWorkEmailVerification } from './EmployeeAdministration';

type Notice = { eventId: string; kind: string; subject: string; operation: string | null; occurredAt: string; actionRequired: boolean };
type Inbox = { total: number; teamTotal?: number; items: Notice[] };
const CHANGED = 'epms:employee-actions-changed';
export function useActionInbox(owner: string | undefined, offset = 0) {
  const [result, setResult] = useState<{ owner: string; offset: number; data: Inbox } | null>(null);
  const [error, setError] = useState(false);
  useEffect(() => {
    if (!owner) return;
    const controller = new AbortController();
    let sequence = 0;
    const reload = () => {
      const current = ++sequence;
      void request<Inbox>(`/api/employees/action-inbox?offset=${offset}`, { signal: controller.signal }).then(data => {
        if (!controller.signal.aborted && current === sequence) {
          if (typeof data?.total === 'number' && Array.isArray(data.items)) { setResult({ owner, offset, data }); setError(false); }
          else { setResult(null); setError(true); }
        }
      }).catch(() => { if (!controller.signal.aborted && current === sequence) { setResult(null); setError(true); } });
    };
    reload();
    window.addEventListener(CHANGED, reload);
    window.addEventListener('focus', reload);
    const interval = window.setInterval(reload, 30000);
    return () => { controller.abort(); window.removeEventListener(CHANGED, reload); window.removeEventListener('focus', reload); window.clearInterval(interval); };
  }, [owner, offset]);
  return { inbox: result && result.owner === owner && result.offset === offset ? result.data : null, error };
}
const labels: Record<string, string> = { EMPLOYMENT_REVIEW: 'Employment Request Requires Review', EMPLOYMENT_DECISION: 'Employment Request Decision', EMAIL_VERIFY: 'Work Email Verification Required', EMAIL_CHANGED: 'Work Email Updated', POSITION_CHANGED: 'Department and Job Position Updated', ACCOUNT_EMPLOYMENT: 'Employment or Account Status Updated', SECURITY_CHANGE: 'Security Status Updated', ROLE_CHANGED: 'Security Role Updated', PERSONNEL_CHANGED: 'Employee Information Updated' };
const operations: Record<string, string> = { SUSPEND: 'Suspend employment', ACTIVATE: 'Reactivate employment', SEPARATE: 'Separate employment', APPROVED: 'Approved', REJECTED: 'Rejected', CYBERSECURITY_ANALYST: 'Cybersecurity Specialist', CYBERSECURITY_MANAGER: 'Cybersecurity Manager', AUDITING_MANAGER: 'Auditing Manager', AUDITOR: 'Auditor', HR_GENERALIST: 'Human Resources Generalist', HR_MANAGER: 'Human Resources Manager', NONE: 'Position removed', IMPOSE: 'Restriction imposed', LIFT: 'Restriction lifted', CLEARANCE_GRANT: 'Restriction clearance granted', CLEARANCE_REVOKE: 'Restriction clearance revoked', GRANT: 'Role assigned', REVOKE: 'Role removed', DEACTIVATE_ACCESS: 'Account access deactivated', RESTORE_ACCESS: 'Baseline account access restored', ACTIVATE_ACCESS: 'Baseline account access activated' };
export function ActionNotifications({ owner, restricted }: { owner?: string; restricted: boolean }) {
  const [offset, setOffset] = useState(0);
  const [open, setOpen] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const [failed, setFailed] = useState(false);
  const { inbox, error } = useActionInbox(owner, offset);
  async function acknowledge(eventId: string) {
    setBusy(true); setFailed(false); setMessage('');
    try { await request(`/api/employees/action-inbox/${encodeURIComponent(eventId)}/acknowledge`, { method: 'POST' }); setMessage('Notification acknowledged.'); setOffset(0); }
    catch { setFailed(true); setMessage('Notification could not be acknowledged.'); }
    finally { setBusy(false); }
  }
  return <section className="panel personnel-section"><h2>Employee and Account Notifications</h2>
    <p>Action-required notices remain until the underlying request is resolved. Informational notices require acknowledgement.</p>
    {message && <Status error={failed} success={!failed}>{message}</Status>}
    {error ? <Status error>Employee notifications are unavailable.</Status> : !inbox ? <Status>Loading employee notifications…</Status> : <>
      {inbox.items.length === 0 && <p>No employee or account notices requiring attention.</p>}
      {inbox.items.map(item => <section className="panel personnel-section" key={item.eventId}>
        <h3>{labels[item.kind] ?? 'Employee Notification'}</h3>
        <p className={item.actionRequired ? 'correction-pending-status' : undefined}>{item.actionRequired ? 'Action required' : 'Informational'} · {item.subject}</p>
        {item.operation && <p>{operations[item.operation] ?? 'Status changed'}</p>}
        {item.kind === 'EMAIL_VERIFY' && <p>Your existing email remains active until you verify the proposed address.</p>}
        <time dateTime={item.occurredAt}>{new Date(item.occurredAt).toLocaleString()}</time>
        <div className="employee-form-actions">
          {item.actionRequired && <Button intent="secondary" aria-expanded={open === item.eventId} onClick={() => setOpen(open === item.eventId ? null : item.eventId)}>{open === item.eventId ? 'Close' : item.kind === 'EMAIL_VERIFY' ? 'Verify Work Email' : 'Review Employment Request'}</Button>}
          {!item.actionRequired && <Button intent="primary" pending={busy} disabled={busy} onClick={() => void acknowledge(item.eventId)}>Acknowledge</Button>}
        </div>
        {open === item.eventId && item.kind === 'EMAIL_VERIFY' && owner && <OwnWorkEmailVerification owner={owner} />}
        {open === item.eventId && item.kind === 'EMPLOYMENT_REVIEW' && !restricted && <EmploymentRequestQueue initialOpen requestId={item.eventId} saved={value => { setMessage(value); setFailed(false); setOpen(null); setOffset(0); }} />}
      </section>)}
      {(offset > 0 || inbox.total > 5) && <div className="team-pagination"><Button intent="secondary" disabled={offset === 0} onClick={() => { setOpen(null); setOffset(Math.max(0, offset - 5)); }}>Previous</Button><span>{offset + 1}–{Math.min(offset + inbox.items.length, inbox.total)} of {inbox.total}</span><Button intent="secondary" disabled={offset + 5 >= inbox.total} onClick={() => { setOpen(null); setOffset(offset + 5); }}>Next</Button></div>}
    </>}
  </section>;
}
