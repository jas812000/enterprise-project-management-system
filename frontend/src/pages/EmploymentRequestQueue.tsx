import { useEffect, useState } from 'react';
import type { FormEvent } from 'react';
import { request } from '../api/client';
import { Button, Field, Status } from '../components/ui';

type PendingEmployment = { requestId: string; targetName: string; requesterName: string; operation: string;
  emergency: boolean; reason: string; requestedAt: string; canReview: boolean };
const operationLabels: Record<string, string> = { ACTIVATE: 'Reactivate Employment', SUSPEND: 'Suspend Employment', SEPARATE: 'Separate Employment Permanently' };
export function EmploymentRequestQueue({ saved, initialOpen = false, requestId }: { saved: (message: string) => void; initialOpen?: boolean; requestId?: string }) {
  const [open, setOpen] = useState(initialOpen);
  const [items, setItems] = useState<PendingEmployment[] | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [decisions, setDecisions] = useState<Record<string, string>>({});
  useEffect(() => {
    if (!open) return;
    const controller = new AbortController();
    void request<PendingEmployment[]>('/api/employees/employment-requests', { signal: controller.signal })
      .then(result => { if (!controller.signal.aborted) setItems(requestId ? result.filter(item => item.requestId === requestId) : result); })
      .catch(() => { if (!controller.signal.aborted) setError('Employment requests are unavailable.'); });
    return () => controller.abort();
  }, [open, requestId]);
  async function decide(event: FormEvent<HTMLFormElement>, item: PendingEmployment) {
    event.preventDefault(); if (busy) return;
    const data = new FormData(event.currentTarget);
    const decision = String(data.get('decision'));
    setBusy(true); setError('');
    try {
      const result = await request<{ code: string }>(`/api/employees/employment-requests/${encodeURIComponent(item.requestId)}/decision`, {
        method: 'POST', body: { decision, reason: String(data.get('reason') ?? '').trim() },
      });
      if (result?.code !== decision) throw new Error('Decision not confirmed');
      setItems(previous => previous?.filter(row => row.requestId !== item.requestId) ?? []);
      saved(decision === 'APPROVED' ? 'Employment request approved and applied.' : 'Employment request rejected.');
    } catch { setError('Decision not confirmed. Reload and check current authority, employee status and dependencies.'); }
    finally { setBusy(false); }
  }
  return <section className="panel"><h3>Employment Requests</h3>
    <Button intent="secondary" aria-expanded={open} onClick={() => { setOpen(!open); setItems(null); setError(''); setDecisions({}); }}>{open ? 'Close Employment Requests' : 'View Employment Requests'}</Button>
    {open && <>{error && <Status error>{error}</Status>}{!items ? <p>Loading requests…</p> : items.length === 0 ? <p>No pending employment requests.</p> : <ul className="team-directory">{items.map(item => <li key={item.requestId} className="team-card-entry">
      <h4>{item.targetName}: {operationLabels[item.operation] ?? item.operation}</h4><p>Requested by {item.requesterName}</p><p>{item.reason}</p>{item.emergency && <p>Emergency transition requested.</p>}
      {item.canReview && <form className="employee-spaced-form" onSubmit={event => void decide(event, item)}><fieldset disabled={busy}>
        <label htmlFor={`decision-${item.requestId}`}>Decision</label><select id={`decision-${item.requestId}`} name="decision" required value={decisions[item.requestId] ?? ''} onChange={event => { const value = event.target.value; setDecisions(previous => ({ ...previous, [item.requestId]: value })); }}><option value="">Select decision</option><option value="APPROVED">Approve and apply</option><option value="REJECTED">Reject</option></select>
        <Field id={`reason-${item.requestId}`} name="reason" label="Decision Reason" required maxLength={500} />
        <p className="correction-pending-status">Approval applies the requested employment transition and may revoke access and Team assignments. Rejection leaves employment unchanged.</p><label><input type="checkbox" required /> Confirm Decision</label><div className="employee-form-actions"><Button intent={decisions[item.requestId] === 'APPROVED' ? 'success' : decisions[item.requestId] === 'REJECTED' ? 'danger' : 'primary'} pending={busy} type="submit">Submit Decision</Button></div>
      </fieldset></form>}
    </li>)}</ul>}</>}
  </section>;
}
