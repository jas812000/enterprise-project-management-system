import { useEffect, useState } from 'react';
import { Link } from 'react-router';
import { employeeApi } from '../api/employees';
import { useSession } from '../auth/session';
import type { FormEvent } from 'react';
import type { SecurityPosition } from '../api/employees';
import { ApiError, request } from '../api/client';
import { Button, Field, PageHeading, Status } from '../components/ui';
import { DashboardDonut, chartColors } from '../components/DashboardVisuals';

export function isSecurityPosition(value: unknown): value is SecurityPosition {
  return value === 'CYBERSECURITY_ANALYST' || value === 'CYBERSECURITY_MANAGER' || value === 'AUDITOR' || value === 'AUDITING_MANAGER';
}
export function securityPositionLabel(value: SecurityPosition) {
  return { CYBERSECURITY_ANALYST: 'Cybersecurity Specialist', CYBERSECURITY_MANAGER: 'Cybersecurity Manager', AUDITOR: 'Auditor', AUDITING_MANAGER: 'Auditing Manager' }[value];
}
function failure(cause: unknown) {
  return cause instanceof ApiError && cause.status === 403 ? 'Your current authority does not permit this operation.' : 'Operation not completed. Reload the current record and review its eligibility before retrying.';
}
type SecurityEmployee = { userId: string; name: string; email: string; active: boolean; archived: boolean; employmentStatus: string; accountType?: string; securityRestricted: boolean; version: number; position: SecurityPosition | null; clearance: boolean };
type Directory = { canLift: boolean; matchingTotal: number; employees: SecurityEmployee[] };
const PAGE_SIZE = 20;
function useTimedMessage(message: string, clear: (value: string) => void) {
  useEffect(() => {
    if (!message) return;
    const timer = window.setTimeout(() => clear(''), 5000);
    return () => window.clearTimeout(timer);
  }, [message, clear]);
}
function Feedback({ message, error = false }: { message: string; error?: boolean }) {
  return message ? <div className="security-feedback"><Status error={error} success={!error}>{message}</Status></div> : null;
}
const operationLabels: Record<string, string> = {
  APPOINT: 'Appointment', DIRECTORY: 'Restrictions Search', CLEARANCE_GRANT: 'Restriction Clearance Grant',
  CLEARANCE_REVOKE: 'Restriction Clearance Revocation', IMPOSE: 'Impose Security Restriction', LIFT: 'Lift Security Restriction',
};
const titleCase = (value: string) => value.toLowerCase().replaceAll('_', ' ').replace(/\b\w/g, letter => letter.toUpperCase());
function auditTitle(operation: string, outcome: string) {
  if (operation === 'DIRECTORY' && (outcome === 'APPLIED' || outcome === 'GRANTED')) return 'Restrictions Search';
  if (outcome === 'APPLIED') {
    if (operation === 'IMPOSE') return 'Security Restriction — Imposed';
    if (operation === 'LIFT') return 'Security Restriction — Lifted';
    if (operation === 'CLEARANCE_GRANT') return 'Restriction Clearance — Granted';
    if (operation === 'CLEARANCE_REVOKE') return 'Restriction Clearance — Revoked';
  }
  return (operationLabels[operation] ?? titleCase(operation)) + ' — ' + titleCase(outcome);
}

function RestrictionEntry({ employee, manager, saved }: { employee: SecurityEmployee; manager: boolean; saved: (message: string) => void }) {
  const [operation, setOperation] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  useTimedMessage(error, setError);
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
      setOperation(''); saved(auditTitle(operation === 'GRANT_CLEARANCE' ? 'CLEARANCE_GRANT' : operation === 'REVOKE_CLEARANCE' ? 'CLEARANCE_REVOKE' : operation, 'APPLIED') + '.');
    } catch (cause) { setError(failure(cause)); } finally { setBusy(false); }
  }
  return <li className="team-card-entry security-directory-entry"><h3>{employee.name}</h3><p>{employee.email}</p>
    {employee.accountType==='EXTERNAL_STAKEHOLDER'?<p>Account type: External Stakeholder</p>:<p>Employment: {employee.employmentStatus.charAt(0) + employee.employmentStatus.slice(1).toLowerCase().replaceAll('_', ' ')}</p>}
    <p>Account: <span className="personnel-status" data-positive={employee.active}>{employee.active ? 'Active' : 'Inactive'}</span></p>
    {employee.position && <p>{securityPositionLabel(employee.position)}{employee.clearance ? ' — Restriction Clearance Granted' : ''}</p>}
    {employee.securityRestricted && <span className="security-restricted-badge">Security Restriction Active</span>}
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
    </fieldset><Feedback message={error} error /></form></li>;
}
export function SecurityRestrictions() {
  const [data, setData] = useState<Directory | null>(null);
  const [search, setSearch] = useState('');
  const [query, setQuery] = useState('');
  const [offset, setOffset] = useState(0);
  const [revision, setRevision] = useState(0);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [loading, setLoading] = useState(false);
  useTimedMessage(error, setError);
  useTimedMessage(notice, setNotice);
  useEffect(() => {
    if (!query) return;
    const controller = new AbortController();
    void request<Directory>('/api/employees/security-restrictions?' + new URLSearchParams({ search: query, limit: String(PAGE_SIZE), offset: String(offset) }), { signal: controller.signal }).then(value => { if (!controller.signal.aborted) { setData(value); setError(''); setLoading(false); } }).catch(cause => { if (!controller.signal.aborted) { setData(null); setError(failure(cause)); setLoading(false); } });
    return () => controller.abort();
  }, [query, offset, revision]);
  function load() { setData(null); setLoading(true); setError(''); setRevision(value => value + 1); }
  return <><PageHeading>Security Restrictions</PageHeading><section className="panel">
    <p>Restrictions block access independently of employment and preserve existing assignments. Lifting a restriction does not restore revoked roles or reactivate a Team.</p>
    <Feedback message={error} error /><Feedback message={notice} />
    <form className="team-toolbar" onSubmit={event => { event.preventDefault(); if (!search.trim()) return; setQuery(search.trim()); setOffset(0); setNotice(''); load(); }}>
      <Field id="security-search" label="Search Employees" maxLength={200} value={search} onChange={event => setSearch(event.target.value)} />
      <Button intent="primary" type="submit" disabled={!search.trim() || loading}>Search</Button>
      <Button intent="secondary" onClick={() => {setSearch('');setQuery('');setData(null);setOffset(0);setError('');setNotice('');setLoading(false);}}>Clear Search</Button>
    </form>
    {!query && <p>Enter an employee name or work email to find a security record.</p>}
    {loading && <Status>Loading security records…</Status>}
    {data && <>{data.employees.length === 0 ? <p>No matching employees.</p> : <ul className="team-directory">{data.employees.map(employee => <RestrictionEntry key={`${employee.userId}-${employee.version}`} employee={employee} manager={data.canLift} saved={message => { setNotice(message); load(); }} />)}</ul>}
      <p>{data.matchingTotal} {data.matchingTotal === 1 ? 'matching employee' : 'matching employees'}</p>
      <div className="team-pagination" role="group" aria-label="Security directory pages"><Button intent="secondary" disabled={offset === 0} onClick={() => {setOffset(value => Math.max(0,value-PAGE_SIZE));load();}}>Previous</Button><span>Page {1+Math.floor(offset/PAGE_SIZE)}</span><Button intent="secondary" disabled={offset + PAGE_SIZE >= data.matchingTotal} onClick={() => {setOffset(value => value+PAGE_SIZE);load();}}>Next</Button></div></>}
  </section></>;
}
type AuditEvent = { eventId: string; actorUserId: string; actorName?: string | null; targetName?: string | null; targetUserId: string | null; operation: string; outcome: string; reason: string | null; occurredAt: string; previousPosition?: string | null; positionCode?: string | null; beforeRestricted?: boolean | null; afterRestricted?: boolean | null };
const defaultFilters = {operation: '', outcome: '', from: '', until: '', sort: 'NEWEST'};
function dateBoundary(value: string, next: boolean) {
  const date = new Date(value + 'T00:00:00');
  if (next) date.setDate(date.getDate() + 1);
  return date.toISOString();
}
export function SecurityAudit({initialOperation=''}:{initialOperation?:string} = {}) {
  const initial = {...defaultFilters,operation:Object.hasOwn(operationLabels,initialOperation)?initialOperation:''};
  const [data, setData] = useState<{ matchingTotal: number; events: AuditEvent[] } | null>(null);
  const [offset, setOffset] = useState(0);
  const [error, setError] = useState('');
  const [draft, setDraft] = useState(initial);
  const [filters, setFilters] = useState(initial);
  const [revision, setRevision] = useState(0);
  const dateInvalid = !!draft.from && !!draft.until && draft.from > draft.until;
  useTimedMessage(error, setError);
  useEffect(() => {
    const controller = new AbortController();
    const params = new URLSearchParams({limit: String(PAGE_SIZE), offset: String(offset), operation: filters.operation, outcome: filters.outcome, sort: filters.sort});
    if (filters.from) params.set('from', dateBoundary(filters.from, false));
    if (filters.until) params.set('until', dateBoundary(filters.until, true));
    void request<{ matchingTotal: number; events: AuditEvent[] }>('/api/employees/security-audit/filtered?' + params, { signal: controller.signal }).then(value => { if (!controller.signal.aborted) { setData(value); setError(''); } }).catch(cause => { if (!controller.signal.aborted) { setData(null); setError(failure(cause)); } });
    return () => controller.abort();
  }, [offset, filters, revision]);
  function apply(next: typeof defaultFilters) { setData(null); setOffset(0); setFilters(next); setRevision(value => value+1); setError(''); }
  return <><PageHeading>Security Audit</PageHeading><section className="panel security-audit-panel"><p>Independent read-only history of departmental appointments, restriction decisions and clearance changes.</p>
    <form className="team-toolbar security-audit-filters" onSubmit={event => {event.preventDefault(); if (!dateInvalid) apply(draft);}}>
      <div className="field"><label htmlFor="audit-operation">Event Type</label><select id="audit-operation" value={draft.operation} onChange={event => setDraft({...draft,operation:event.target.value})}><option value="">All Event Types</option>{Object.entries(operationLabels).map(([code,label]) => <option key={code} value={code}>{code === 'IMPOSE' ? 'Restriction Imposed' : code === 'LIFT' ? 'Restriction Lifted' : code === 'CLEARANCE_GRANT' ? 'Clearance Granted' : code === 'CLEARANCE_REVOKE' ? 'Clearance Revoked' : label}</option>)}</select></div>
      <div className="field"><label htmlFor="audit-outcome">Outcome</label><select id="audit-outcome" value={draft.outcome} onChange={event => setDraft({...draft,outcome:event.target.value})}><option value="">All Outcomes</option>{['GRANTED','APPLIED','DENIED','BLOCKED','INVALID','CONFLICT','STALE','MIGRATED'].map(code => <option key={code} value={code}>{titleCase(code)}</option>)}</select></div>
      <Field id="audit-from" label="From Date" type="date" value={draft.from} onChange={event => setDraft({...draft,from:event.target.value})}/>
      <Field id="audit-until" label="To Date" type="date" value={draft.until} onChange={event => setDraft({...draft,until:event.target.value})}/>
      <div className="field"><label htmlFor="audit-sort">Sort By</label><select id="audit-sort" value={draft.sort} onChange={event => setDraft({...draft,sort:event.target.value})}><option value="NEWEST">Newest First</option><option value="OLDEST">Oldest First</option><option value="OPERATION">Event Type</option><option value="OUTCOME">Outcome</option></select></div>
      <div className="security-audit-actions"><Button intent="primary" type="submit" disabled={dateInvalid}>Apply Filters</Button><Button intent="secondary" onClick={()=>{setDraft(defaultFilters);apply(defaultFilters);}}>Clear Filters</Button></div>
    </form>
    {dateInvalid && <p role="alert">To Date must be on or after From Date.</p>}<Feedback message={error} error />
    {data ? <>
      <p>Actor means the person who performed the action. Target means the affected user. Names reflect current records.</p>
      <p>Restrictions Search records the employee lookup and its result. Denied searches are also recorded. It does not change permissions or accounts.</p>
      <p>{data.matchingTotal} {data.matchingTotal===1?'event':'events'}</p>
      {!data.events.length && <p>No matching audit events.</p>}
      {data.events.map(event => <article className="audit-entry" key={event.eventId}>
        <h3>{auditTitle(event.operation,event.outcome)}</h3>
        <time dateTime={event.occurredAt}>{new Date(event.occurredAt).toLocaleString()}</time>
        <p><strong>Actor:</strong> {event.actorName || 'Name unavailable'}</p>
        <p><strong>Target:</strong> {event.targetUserId ? event.targetName || 'Name unavailable' : 'Not applicable'}</p>
        <p><strong>{event.operation === 'DIRECTORY' ? 'Comment:' : 'Reason:'}</strong> {event.reason || (event.operation === 'DIRECTORY' ? 'Search terms were not recorded' : 'No reason recorded')}</p>
        <details><summary>View Technical Identifiers</summary>
          <p><strong>Event ID:</strong> {event.eventId}</p>
          <p><strong>Actor ID:</strong> {event.actorUserId}</p>
          {event.targetUserId && <p><strong>Target ID:</strong> {event.targetUserId}</p>}
          <p><strong>Operation Code:</strong> {event.operation}</p><p><strong>Outcome Code:</strong> {event.outcome}</p>
          <p><strong>Recorded Timestamp:</strong> {event.occurredAt}</p>
          {event.previousPosition && <p><strong>Previous Position:</strong> {event.previousPosition}</p>}
          {event.positionCode && <p><strong>Position Code:</strong> {event.positionCode}</p>}
          {typeof event.beforeRestricted === 'boolean' && <p><strong>Previously Restricted:</strong> {event.beforeRestricted ? 'Yes' : 'No'}</p>}
          {typeof event.afterRestricted === 'boolean' && <p><strong>Restricted After Operation:</strong> {event.afterRestricted ? 'Yes' : 'No'}</p>}
        </details>
      </article>)}
      {(offset>0 || data.matchingTotal>PAGE_SIZE) && <div className="team-pagination" role="group" aria-label="Audit pages">
        <Button intent="secondary" disabled={offset===0} onClick={()=>{setData(null);setOffset(value=>Math.max(0,value-PAGE_SIZE));}}>Previous</Button>
        <span>Page {1+Math.floor(offset/PAGE_SIZE)}</span>
        <Button intent="secondary" disabled={offset+PAGE_SIZE>=data.matchingTotal} onClick={()=>{setData(null);setOffset(value=>value+PAGE_SIZE);}}>Next</Button>
      </div>}
    </> : !error && <p>Apply filters or reload to retrieve audit history.</p>}
  </section></>;
}
const cyberMetrics = [
  ['Cybersecurity Employees', 'cyberEmployees'], ['Active Cybersecurity Accounts', 'activeCyberAccounts'],
  ['Inactive Cybersecurity Accounts', 'inactiveCyberAccounts'], ['Cybersecurity Managers', 'cyberManagers'],
  ['Cybersecurity Specialists', 'cyberSpecialists'], ['Awaiting Cybersecurity Appointment', 'awaitingAppointment'],
  ['Restricted Accounts', 'restrictedAccounts'], ['Restricted Cybersecurity Accounts', 'restrictedCyberAccounts'],
  ['Cleared Specialists', 'clearedSpecialists'],
  ['Active Specialists Without Clearance', 'unclearedSpecialists'],
] as const;
type CyberMetric = typeof cyberMetrics[number][1];
type CyberSummary = Record<CyberMetric, number | null> & { people: Record<CyberMetric, string[] | null> };
function CybersecurityMetrics() {
  const [data,setData] = useState<CyberSummary | null>(null);
  const [selected,setSelected] = useState<CyberMetric | null>(null);
  const [failed,setFailed] = useState(false);
  const [revision,setRevision] = useState(0);
  useEffect(()=>{
    const controller = new AbortController();
    void request<CyberSummary>('/api/employees/cybersecurity-dashboard',{signal:controller.signal}).then(value=>{if(!controller.signal.aborted){setData(value);setFailed(false);}}).catch(()=>{if(!controller.signal.aborted){setData(null);setFailed(true);}});
    return ()=>controller.abort();
  },[revision]);
  const visible = cyberMetrics.filter(([,key]) => data?.[key] != null);
  const selection = visible.find(([,key]) => key === selected);
  const select = (key: CyberMetric) => setSelected(previous => previous === key ? null : key);
  const segment = (label: string, key: CyberMetric, color: string) => ({label, count: data?.[key] ?? 0, color, onSelect: () => select(key)});
  return <section className="panel security-overview"><div className="dashboard-section-actions"><h2>Overview</h2><Button intent="secondary" onClick={()=>{setData(null);setSelected(null);setFailed(false);setRevision(value=>value+1);}}>Refresh Dashboard</Button></div>
    {failed ? <Status error>Cybersecurity metrics are unavailable to your current account.</Status> : !data ? <Status>Loading cybersecurity metrics…</Status> : <>
      <div className="dashboard-metric-grid" data-columns={Math.ceil(visible.length/2)}>
        {visible.map(([label,key]) => <button key={key} className="dashboard-metric-tile" type="button" aria-expanded={selected===key} onClick={()=>select(key)}>
          <span>{label}</span><strong>{data[key]}</strong>
        </button>)}
      </div>
      {selection && <section className="dashboard-metric-details" aria-label={selection[0]+' — Employees'}>
        <div className="dashboard-section-actions"><h3>{selection[0]} — Employees</h3><Button intent="secondary" onClick={()=>setSelected(null)}>Close</Button></div>
        {data.people[selection[1]]?.length ? <ul>{data.people[selection[1]]?.map((name,index)=><li key={index}>{name}</li>)}</ul> : <p>No matching employees.</p>}
      </section>}
      <div className="dashboard-chart-grid">
        <DashboardDonut title="Cybersecurity Account Status" segments={[segment('Active','activeCyberAccounts',chartColors[1]),segment('Inactive','inactiveCyberAccounts',chartColors[4])]}/>
        {data.clearedSpecialists != null && data.unclearedSpecialists != null && <DashboardDonut title="Active Specialist Clearance" segments={[segment('Cleared','clearedSpecialists',chartColors[1]),segment('Without Clearance','unclearedSpecialists',chartColors[2])]}/>}
      </div>
    </>}
  </section>;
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
  return <><PageHeading>Cybersecurity Dashboard</PageHeading>{cyber && <CybersecurityMetrics />}<section className="panel security-dashboard-workspace"><h2>Security Workspace</h2>
    {!current ? <Status>Loading authorized security access…</Status> : !cyber ? <Status error>Access denied. Cybersecurity appointment required.</Status> : <>
      <p>{current.position === 'CYBERSECURITY_MANAGER' ? 'Cybersecurity Manager' : 'Cybersecurity Specialist'}</p>
      {canRestrict ? <Link className="team-navigation-button" to="/security-restrictions">Security Restrictions</Link> : <p>Restriction authority has not been granted. An authorized Cybersecurity Manager must grant clearance before you can impose restrictions.</p>}
      <p>Account Recovery is available only when your account has the corresponding authorization.</p>
    </>}
  </section></>;
}
