import { useEffect, useState } from 'react';
import { Link } from 'react-router';
import { employeeApi } from '../api/employees';
import { useSession } from '../auth/session';
import type { FormEvent } from 'react';
import type { SecurityPosition } from '../api/employees';
import { ApiError, request } from '../api/client';
import { Button, Field, PageHeading, Status } from '../components/ui';

export function isSecurityPosition(value: unknown): value is SecurityPosition {
  return value === 'CYBERSECURITY_ANALYST' || value === 'CYBERSECURITY_MANAGER' || value === 'AUDITOR' || value === 'AUDITING_MANAGER';
}
export function securityPositionLabel(value: SecurityPosition) {
  return { CYBERSECURITY_ANALYST: 'Cybersecurity Specialist', CYBERSECURITY_MANAGER: 'Cybersecurity Manager', AUDITOR: 'Auditor', AUDITING_MANAGER: 'Auditing Manager' }[value];
}
function failure(cause: unknown) {
  return cause instanceof ApiError && cause.status === 403 ? 'Your current authority does not permit this operation.' : 'Operation not completed. Reload the current record and review its eligibility before retrying.';
}
type SecurityEmployee = { userId: string; name: string; email: string; active: boolean; archived: boolean; employmentStatus: string; securityRestricted: boolean; version: number; position: SecurityPosition | null; clearance: boolean };
type Directory = { canLift: boolean; matchingTotal: number; employees: SecurityEmployee[] };
const PAGE_SIZE = 20;
function RestrictionEntry({ employee, manager, saved }: { employee: SecurityEmployee; manager: boolean; saved: (message: string) => void }) {
  const [operation, setOperation] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); if (busy || !operation) return;
    const data = new FormData(event.currentTarget);
    const clearance = operation === 'GRANT_CLEARANCE' || operation === 'REVOKE_CLEARANCE';
    const path = clearance ? 'restriction-clearance' : 'security-restriction';
    const reason = String(data.get('reason') ?? '').trim();
    setBusy(true); setError('');
    try {
      const result = await request<{ code: string }>(`/api/employees/${encodeURIComponent(employee.userId)}/${path}`, { method: 'POST', body: clearance ? { version: employee.version, enabled: operation === 'GRANT_CLEARANCE', reason } : { version: employee.version, operation, reason } });
      if (result?.code !== 'APPLIED') throw new Error('Change not confirmed');
      setOperation(''); saved('Security operation applied.');
    } catch (cause) { setError(failure(cause)); } finally { setBusy(false); }
  }
  return <li className="team-card-entry security-directory-entry"><h3>{employee.name}</h3><p>{employee.email}</p>
    <p>Employment: {employee.employmentStatus.charAt(0) + employee.employmentStatus.slice(1).toLowerCase().replaceAll('_', ' ')}. Account: <span className="personnel-status" data-positive={employee.active}>{employee.active ? 'Active' : 'Inactive'}</span>.</p>
    {employee.position && <p>{securityPositionLabel(employee.position)}{employee.clearance ? ' — Restriction clearance granted' : ''}</p>}
    {employee.securityRestricted && <Status error>Security restriction active</Status>}
    <form className="employee-spaced-form" onSubmit={event => void submit(event)}><fieldset disabled={busy}>
      <div className="field"><label htmlFor={`operation-${employee.userId}`}>Security Operation for {employee.name}</label>
      <select id={`operation-${employee.userId}`} required value={operation} onChange={event => setOperation(event.target.value)}><option value="">Select an operation</option>
        {!employee.securityRestricted && !employee.archived && (manager || employee.position !== 'CYBERSECURITY_MANAGER') && <option value="IMPOSE">Impose Security Restriction</option>}
        {employee.securityRestricted && manager && <option value="LIFT">Lift Security Restriction</option>}
        {manager && employee.active && employee.position === 'CYBERSECURITY_ANALYST' && <option value={employee.clearance ? 'REVOKE_CLEARANCE' : 'GRANT_CLEARANCE'}>{employee.clearance ? 'Revoke Restriction Clearance' : 'Grant Restriction Clearance'}</option>}
      </select></div>
      {operation && <><Field id={`reason-${employee.userId}`} name="reason" label="Security Operation Reason" required maxLength={500} />
        <p className="correction-pending-status">{operation === 'IMPOSE' ? 'Immediately blocks sign-in and revokes existing sessions without changing employment or assignments.' : operation === 'LIFT' ? 'Restores access only when the account was previously active and remains eligible.' : 'Changes independent authority to impose restrictions; does not grant authority to lift them.'}</p>
        <label><input type="checkbox" required /> Confirm Security Operation</label><div className="employee-form-actions"><Button intent={operation === 'IMPOSE' ? 'warning' : operation === 'REVOKE_CLEARANCE' ? 'danger' : 'primary'} pending={busy} type="submit">Apply Security Operation</Button></div></>}
    </fieldset>{error && <Status error>{error}</Status>}</form></li>;
}
export function SecurityRestrictions() {
  const [data, setData] = useState<Directory | null>(null);
  const [search, setSearch] = useState('');
  const [query, setQuery] = useState('');
  const [offset, setOffset] = useState(0);
  const [revision, setRevision] = useState(0);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  useEffect(() => {
    const controller = new AbortController();
    void request<Directory>('/api/employees/security-restrictions?' + new URLSearchParams({ search: query, limit: String(PAGE_SIZE), offset: String(offset) }), { signal: controller.signal }).then(value => { if (!controller.signal.aborted) { setData(value); setError(''); } }).catch(cause => { if (!controller.signal.aborted) { setData(null); setError(failure(cause)); } });
    return () => controller.abort();
  }, [query, offset, revision]);
  return <><PageHeading>Security Restrictions</PageHeading><section className="panel">
    <p>Restrictions block access independently of employment and preserve existing assignments. Lifting a restriction does not restore revoked roles or reactivate a Team.</p>
    {error && <Status error>{error}</Status>}{notice && <Status success>{notice}</Status>}
    {data ? <><form className="team-toolbar" onSubmit={event => { event.preventDefault(); setData(null); setQuery(search); setOffset(0); setRevision(value => value + 1); }}><Field id="security-search" label="Search Employees" maxLength={200} value={search} onChange={event => setSearch(event.target.value)} /><Button intent="primary" type="submit">Search</Button></form>
      <ul className="team-directory">{data.employees.map(employee => <RestrictionEntry key={`${employee.userId}-${employee.version}`} employee={employee} manager={data.canLift} saved={message => { setNotice(message); setData(null); setRevision(value => value + 1); }} />)}</ul>
      <p>{data.matchingTotal} matching employees</p><Button intent="secondary" disabled={offset === 0} onClick={() => { setData(null); setOffset(value => Math.max(0, value - PAGE_SIZE)); }}>Previous</Button><Button intent="secondary" disabled={offset + PAGE_SIZE >= data.matchingTotal} onClick={() => { setData(null); setOffset(value => value + PAGE_SIZE); }}>Next</Button></> : !error && <Status>Loading security workspace…</Status>}
  </section></>;
}
type AuditEvent = { eventId: string; actorUserId: string; targetUserId: string | null; operation: string; outcome: string; reason: string | null; occurredAt: string };
export function SecurityAudit() {
  const [data, setData] = useState<{ matchingTotal: number; events: AuditEvent[] } | null>(null);
  const [offset, setOffset] = useState(0);
  const [error, setError] = useState('');
  useEffect(() => {
    const controller = new AbortController();
    void request<{ matchingTotal: number; events: AuditEvent[] }>(`/api/employees/security-audit?limit=${PAGE_SIZE}&offset=${offset}`, { signal: controller.signal }).then(value => { if (!controller.signal.aborted) { setData(value); setError(''); } }).catch(cause => { if (!controller.signal.aborted) { setData(null); setError(failure(cause)); } });
    return () => controller.abort();
  }, [offset]);
  return <><PageHeading>Security Audit</PageHeading><section className="panel"><p>Independent read-only history of departmental appointments, restriction decisions and clearance changes.</p>{error && <Status error>{error}</Status>}
    {data ? <><ul>{data.events.map(event => <li key={event.eventId}><h3>{event.operation.replaceAll('_', ' ')} — {event.outcome}</h3><p>{new Date(event.occurredAt).toLocaleString()}</p><p>Actor: {event.actorUserId}</p><p>Target: {event.targetUserId ?? 'Not applicable'}</p>{event.reason && <p>Reason: {event.reason}</p>}</li>)}</ul><p>{data.matchingTotal} events</p><Button intent="secondary" disabled={offset === 0} onClick={() => { setData(null); setOffset(value => Math.max(0, value - PAGE_SIZE)); }}>Previous</Button><Button intent="secondary" disabled={offset + PAGE_SIZE >= data.matchingTotal} onClick={() => { setData(null); setOffset(value => value + PAGE_SIZE); }}>Next</Button></> : !error && <Status>Loading audit history…</Status>}
  </section></>;
}

/** The department workspace does not grant any security operation. */
export function CybersecurityWorkspace() {
  const { session } = useSession();
  const owner = session.kind === 'authenticated' ? session.user.userId : undefined;
  const [access, setAccess] = useState<{ owner: string; position: SecurityPosition | null; clearance: boolean } | null>(null);
  useEffect(() => {
    if (!owner) return;
    const controller = new AbortController();
    void employeeApi.self(controller.signal).then(employee => {
      if (!controller.signal.aborted) setAccess({ owner, position: employee.activeSecurityPosition ?? null, clearance: employee.restrictionClearance === true });
    }).catch(() => { if (!controller.signal.aborted) setAccess({ owner, position: null, clearance: false }); });
    return () => controller.abort();
  }, [owner]);
  const current = access?.owner === owner ? access : null;
  const cyber = current?.position === 'CYBERSECURITY_MANAGER' || current?.position === 'CYBERSECURITY_ANALYST';
  const canRestrict = current?.position === 'CYBERSECURITY_MANAGER' || (current?.position === 'CYBERSECURITY_ANALYST' && current.clearance);
  return <><PageHeading>Cybersecurity</PageHeading><section className="panel"><h2>Security Workspace</h2>
    {!current ? <Status>Loading authorized security access…</Status> : !cyber ? <Status error>Access denied. Cybersecurity appointment required.</Status> : <>
      <p>{current.position === 'CYBERSECURITY_MANAGER' ? 'Cybersecurity Manager' : 'Cybersecurity Specialist'}</p>
      {canRestrict ? <Link className="team-navigation-button" to="/security-restrictions">Security Restrictions</Link> : <p>Restriction authority has not been granted. An authorized Cybersecurity Manager must grant clearance before you can impose restrictions.</p>}
      <p>Account Recovery is available only when your account has the corresponding authorization.</p>
    </>}
  </section></>;
}
