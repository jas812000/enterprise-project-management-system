import { useEffect, useState } from 'react';
import { request } from '../api/client';
import { Button, Status } from '../components/ui';

type CriticalNotice = { eventId: string; oldName: string; newName: string; actorName: string; reason: string; occurredAt: string };
type Inbox = { total: number; items: CriticalNotice[] };
const CRITICAL_CHANGED = 'epms:critical-notifications-changed';
export function useCriticalInbox(owner?: string, offset = 0) {
  const [data, setData] = useState<{ owner: string; offset: number; inbox: Inbox } | null>(null);
  useEffect(() => {
    if (!owner) return;
    const controller = new AbortController(); let sequence = 0;
    const reload = () => {
      const revision = ++sequence;
      void request<Inbox>(`/api/organization/critical-notifications?offset=${offset}`, { signal: controller.signal }).then(inbox => {
        if (!controller.signal.aborted && revision === sequence && typeof inbox?.total === 'number' && Array.isArray(inbox.items)) setData({ owner, offset, inbox });
      }).catch(() => { if (!controller.signal.aborted && revision === sequence) setData(null); });
    };
    reload(); window.addEventListener(CRITICAL_CHANGED, reload); const timer = window.setInterval(reload, 30000);
    return () => { controller.abort(); window.removeEventListener(CRITICAL_CHANGED, reload); window.clearInterval(timer); };
  }, [owner, offset]);
  return data && data.owner === owner && data.offset === offset ? data.inbox : null;
}
export function CriticalNotifications({ owner }: { owner?: string }) {
  const [offset, setOffset] = useState(0);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [busy, setBusy] = useState(false);
  const inbox = useCriticalInbox(owner, offset);
  async function acknowledge(eventId: string) {
    if (busy) return; setBusy(true); setError(''); setNotice('');
    try {
      await request(`/api/organization/critical-notifications/${encodeURIComponent(eventId)}/acknowledge`, { method: 'POST', body: {} });
      setNotice('Critical notification acknowledged.'); setOffset(0); window.dispatchEvent(new Event(CRITICAL_CHANGED));
    } catch { setError('Acknowledgment was not confirmed. Reload before trying again.'); } finally { setBusy(false); }
  }
  if (!inbox?.total && !notice && !error) return null;
  return <section className="panel personnel-section"><h2>Critical Organizational Notifications</h2>
    <p>These mandatory notices require explicit acknowledgment and cannot be disabled.</p>{notice && <Status success>{notice}</Status>}{error && <Status error>{error}</Status>}
    {inbox?.items.map(item => <section className="panel personnel-section" key={item.eventId}><h3>Organization Name Changed</h3><Status error>Critical — acknowledgment required</Status>
      <dl className="employee-definition"><dt>Previous Name</dt><dd>{item.oldName}</dd><dt>New Name</dt><dd>{item.newName}</dd><dt>Changed By</dt><dd>{item.actorName}</dd><dt>Change Reason</dt><dd>{item.reason}</dd><dt>Occurred</dt><dd>{new Date(item.occurredAt).toLocaleString()}</dd></dl>
      <Button intent="primary" pending={busy} disabled={busy} onClick={() => void acknowledge(item.eventId)}>Acknowledge Critical Notification</Button></section>)}
    {inbox && inbox.total > 0 && <div className="team-pagination"><Button intent="secondary" disabled={!offset} onClick={() => setOffset(Math.max(0, offset - 5))}>Previous</Button><span>{offset + 1}–{Math.min(offset + inbox.items.length, inbox.total)} of {inbox.total}</span><Button intent="secondary" disabled={offset + 5 >= inbox.total} onClick={() => setOffset(offset + 5)}>Next</Button></div>}
  </section>;
}
