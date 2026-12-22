import { useEffect, useState } from 'react';
import { Link } from 'react-router';
import { request } from '../api/client';
import { supportApi } from '../api/projectSupport';
import { ProjectNotices } from './ProjectInbox';
import { Button, PageHeading, Status } from '../components/ui';
import { useSession } from '../auth/session';
import { acknowledgeViewedCorrections, CORRECTIONS_CHANGED } from '../api/correctionNotifications';
import type { CorrectionInbox, CorrectionNotice } from '../api/correctionNotifications';
import { CorrectionList } from './EmployeeIdentity';
import { TeamNotifications } from './TeamNotifications';
import { CriticalNotifications, useCriticalInbox } from './CriticalNotifications';
import { ActionNotifications, useActionInbox } from './ActionNotifications';

export function useCorrectionInbox(owner: string | undefined, offset = 0, changeOffset?: (value: number) => void) {
  const [result, setResult] = useState<{ owner: string; offset: number; data: CorrectionInbox } | null>(null);
  const [error, setError] = useState(false);
  useEffect(() => {
    if (!owner) return;
    const controller = new AbortController();
    let sequence = 0;
    const reload = () => {
      const current = ++sequence;
      void request<CorrectionInbox>(`/api/employees/correction-inbox?offset=${offset}`, { signal: controller.signal }).then(data => {
        if (!controller.signal.aborted && sequence === current && typeof data?.total === 'number' && Array.isArray(data.items)) {
          if (changeOffset && offset > 0 && offset >= data.total) changeOffset(Math.max(0, Math.floor((data.total - 1) / 5) * 5));
          else setResult({ owner, offset, data });
          setError(false);
        }
      }).catch(() => { if (!controller.signal.aborted && sequence === current) { setResult(null); setError(true); } });
    };
    reload();
    window.addEventListener(CORRECTIONS_CHANGED, reload);
    const interval = window.setInterval(reload, 30000);
    return () => { controller.abort(); window.removeEventListener(CORRECTIONS_CHANGED, reload); window.clearInterval(interval); };
  }, [owner, offset, changeOffset]);
  return { inbox: result?.owner === owner && result?.offset === offset ? result.data : null, error };
}
export function useProjectNoticeCount(owner: string | undefined) {
  const [result,setResult]=useState<{owner:string;count:number}>();
  useEffect(()=>{
    if (!owner) return;
    const c=new AbortController();
    let sequence=0;
    function refresh() {
      const current=++sequence;
      void supportApi.unreadNotices(c.signal).then(value=>{
        if (!c.signal.aborted && sequence===current && Number.isSafeInteger(value.unread) && value.unread>=0)
          setResult({owner:owner!,count:value.unread});
      }).catch(()=>{if (!c.signal.aborted && sequence===current) setResult(undefined);});
    }
    refresh();
    window.addEventListener('epms:project-notices-changed',refresh);
    window.addEventListener('focus',refresh);
    const timer=window.setInterval(refresh,30000);
    return ()=>{c.abort();window.clearInterval(timer);window.removeEventListener('focus',refresh);
      window.removeEventListener('epms:project-notices-changed',refresh);};
  },[owner]);
  return result?.owner===owner ? result?.count ?? 0 : 0;
}
export function NotificationBell({ owner, restricted = false }: { owner: string; restricted?: boolean }) {
  const { inbox } = useCorrectionInbox(restricted ? undefined : owner);
  const critical = useCriticalInbox(restricted ? undefined : owner);
  const { inbox: actions } = useActionInbox(owner);
  const projectCount = useProjectNoticeCount(restricted ? undefined : owner);
  const count = projectCount + (inbox?.total ?? 0) + (critical?.total ?? 0) + (actions?.total ?? 0) + (restricted ? 0 : actions?.teamTotal ?? 0);
  return <Link className="employee-notification-bell" to="/notifications" aria-label={`Notifications${inbox || critical || actions || projectCount ? `, ${count} notices requiring attention` : ''}`}>
    <svg aria-hidden="true" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round"><path d="M18 8a6 6 0 0 0-12 0c0 7-3 7-3 9h18c0-2-3-2-3-9M10 21h4" /></svg>
    {count > 0 && <span className="employee-notification-count">{count}</span>}
  </Link>;
}
function noticeText(item: CorrectionNotice) {
  if (item.kind === 'REVIEW_REQUIRED') return `${item.employeeName} submitted an employee information correction requiring review.`;
  if (item.kind === 'APPROVED') return 'Your employee information correction was approved and applied.';
  if (item.kind === 'DECLINED') return 'Your employee information correction was declined.';
  return 'A previous employee information correction was reviewed.';
}
export function EmployeeNotifications() {
  const { session } = useSession();
  const owner = session.kind === 'authenticated' ? session.user.userId : undefined;
  const [offset, setOffset] = useState(0);
  const [selected, setSelected] = useState<CorrectionNotice | null>(null);
  const [notice, setNotice] = useState('');
  const restricted = session.kind === 'authenticated' && session.user.initialAccessRestricted === true;
  const { inbox, error } = useCorrectionInbox(restricted ? undefined : owner, offset, setOffset);
  const projectCount = useProjectNoticeCount(restricted ? undefined : owner);
  function select(item: CorrectionNotice | null) {
    if (owner && selected && selected.kind !== 'REVIEW_REQUIRED') void acknowledgeViewedCorrections(owner);
    setSelected(item);
  }
  return <><PageHeading>Notifications</PageHeading><ActionNotifications owner={owner} restricted={restricted} />{!restricted && <><CriticalNotifications owner={owner} />
    {projectCount > 0 ? <ProjectNotices/> : <section className="panel personnel-section"><h2>Project and Task Notifications</h2><Link to="/projects/inbox">Open Project Notifications</Link></section>}
    <section className="panel personnel-section"><h2>Employee Information Corrections</h2>
      {notice && <Status success>{notice}</Status>}
      <p>Pending reviews and decisions that you have not acknowledged. Notification previews do not expose requested personal values.</p>
      {error ? <Status error>Notifications are unavailable.</Status> : !inbox ? <Status>Loading notifications…</Status> : <>
        {!inbox.items.length && <p>No pending correction notifications.</p>}
        {inbox.items.map(item => <section className="panel personnel-section" key={item.requestId}>
          <h3>{item.kind === 'REVIEW_REQUIRED' ? 'Pending Employee Correction Request' : 'Correction Decision'}</h3>
          <p>{noticeText(item)}</p><time dateTime={item.occurredAt}>{new Date(item.occurredAt).toLocaleString()}</time>
          <div className="employee-form-actions"><Button intent="secondary" onClick={() => select(selected?.requestId === item.requestId ? null : item)}>
            {selected?.requestId === item.requestId ? 'Close Request' : 'View Request'}</Button></div>
          {selected?.requestId === item.requestId && <CorrectionList key={item.requestId} id={item.employeeId}
            management={item.kind === 'REVIEW_REQUIRED' && item.employeeId !== owner} requestId={item.requestId}
            changed={() => setNotice('Correction decision recorded successfully.')} />}
        </section>)}
        {inbox.total > 0 && <div className="team-pagination"><Button intent="secondary" disabled={offset === 0} onClick={() => { select(null); setOffset(Math.max(0, offset - 5)); }}>Previous</Button>
          <span>{offset + 1}–{Math.min(offset + inbox.items.length, inbox.total)} of {inbox.total}</span><Button intent="secondary" disabled={offset + 5 >= inbox.total} onClick={() => { select(null); setOffset(offset + 5); }}>Next</Button></div>}
      </>}
    </section><TeamNotifications personal /></>}</>;
}
