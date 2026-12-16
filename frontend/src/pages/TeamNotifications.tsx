import { useEffect, useRef, useState } from 'react';
import { NOTIFICATION_PAGE_SIZE, teamNotifications } from '../api/teams';
import type { TeamNotification } from '../api/teams';
import { Button, Status } from '../components/ui';
import { teamFailure } from './TeamProfileForm';
import { ApiError } from '../api/client';

function label(code: string) {
  if (code === 'MEMBER_JOIN') return 'New Team Member';
  if (code === 'LEADER_ASSIGN') return 'Team Lead Appointed';
  if (code === 'NO_ELIGIBLE_SUCCESSOR') return 'No Eligible Team Lead Successor';
  return code.toLowerCase().split('_').map(word => word.charAt(0).toUpperCase() + word.slice(1)).join(' ');
}

function NotificationPage({ offset, changeOffset, personal }: { offset: number; changeOffset: (offset: number) => void; personal: boolean }) {
  const [records, setRecords] = useState<TeamNotification[] | null>(null);
  const [error, setError] = useState('');
  const [unavailable, setUnavailable] = useState(false);
  const [notice, setNotice] = useState('');
  const [busy, setBusy] = useState(false);
  const inFlight = useRef(false);
  const [revision, setRevision] = useState(0);
  useEffect(() => {
    const controller = new AbortController();
    void teamNotifications.inbox(offset, controller.signal).then(result => {
      if (!controller.signal.aborted) setRecords(result);
    }).catch(cause => { if (!controller.signal.aborted) { if (personal && cause instanceof ApiError && cause.status === 403) setUnavailable(true); else setError(teamFailure(cause)); } });
    return () => controller.abort();
  }, [offset, revision, personal]);
  function reload() {
    setRecords(null); setError(''); setUnavailable(false); setRevision(value => value + 1);
  }
  async function receipt(id: string, action: 'read' | 'acknowledge') {
    if (inFlight.current) return;
    inFlight.current = true; setBusy(true); setNotice('');
    try {
      await teamNotifications.receipt(id, action);
      setNotice(action === 'read' ? 'Notification marked as read.' : 'Notification acknowledged.');
      reload();
    } catch (cause) {
      setRecords(null); setError(teamFailure(cause));
    } finally { inFlight.current = false; setBusy(false); }
  }
  return <>
    <Button intent="secondary" disabled={busy} onClick={() => { setNotice(''); reload(); }}>Reload Notifications</Button>
    {notice && <Status success>{notice}</Status>}
    {unavailable ? <Status>Team notifications are not available for your current assignment.</Status> : error ? <Status error>{error}</Status> : !records ? <Status>Loading Team notifications…</Status> : <>
      {!records.length ? <Status>No Team notifications on this page.</Status> : <ul className="team-directory">{records.slice(0, NOTIFICATION_PAGE_SIZE).map(record => <li key={record.notificationId}>
        <div><strong>{label(record.kind)}</strong>
          {record.subjectName && record.teamName && (record.kind === 'MEMBER_JOIN' || record.kind === 'LEADER_ASSIGN')
            ? <p>{record.subjectName} {record.kind === 'MEMBER_JOIN' ? 'joined' : 'was appointed Team Lead of'} {record.teamName}.</p>
            : record.teamName && <p>{record.teamName}</p>}
          <p>{record.severity === 'CRITICAL' ? 'Critical — review required' : label(record.severity)} · {record.acknowledgedAt ? 'Acknowledged' : record.readAt ? 'Read' : 'Unread'}</p>
          {record.severity === 'CRITICAL' && <p>Acknowledgement records receipt only. It does not resolve the underlying Team issue.</p>}
          <time dateTime={record.occurredAt}>{new Date(record.occurredAt).toLocaleString()}</time>
          <div className="team-toolbar">
            {!record.readAt && <Button intent="secondary" pending={busy} disabled={busy} onClick={() => void receipt(record.notificationId, 'read')}>Mark as Read</Button>}
            {!record.acknowledgedAt && <Button intent="primary" pending={busy} disabled={busy} onClick={() => void receipt(record.notificationId, 'acknowledge')}>Acknowledge</Button>}
          </div>
        </div>
      </li>)}</ul>}
      {(offset > 0 || records.length > 0) && <div className="team-pagination" role="group" aria-label="Notification pagination"><Button intent="secondary" disabled={busy || offset === 0} onClick={() => changeOffset(Math.max(0, offset - NOTIFICATION_PAGE_SIZE))}>Previous</Button><span>Page {Math.floor(offset / NOTIFICATION_PAGE_SIZE) + 1}</span><Button intent="secondary" disabled={busy || records.length <= NOTIFICATION_PAGE_SIZE} onClick={() => changeOffset(offset + NOTIFICATION_PAGE_SIZE)}>Next</Button></div>}
    </>}
  </>;
}

export function TeamNotifications({ personal = false }: { personal?: boolean }) {
  const [offset, setOffset] = useState(0);
  return <section className={personal ? "panel personnel-section" : "panel team-panel"} aria-label="Personal Team notifications"><h2>Team Notifications</h2><p>Notices addressed to your account. Acknowledgement also marks a notice as read.</p><NotificationPage key={offset} offset={offset} changeOffset={setOffset} personal={personal} /></section>;
}
