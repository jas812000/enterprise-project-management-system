import { useEffect, useState } from 'react';
import type { FormEvent } from 'react';
import { CORRECTIONS_CHANGED } from '../api/correctionNotifications';
import { Link, useInRouterContext } from 'react-router';
import { PersonalInformation } from './PersonnelPanels';
import { EmploymentRequestQueue } from './EmploymentRequestQueue';
import { EmploymentAdministration, WorkEmailAdministration } from './EmployeeAdministration';
import { EmployeeCorrections, PersonnelStatus } from './EmployeeIdentity';
import { ApiError, request } from '../api/client';
import { employeeApi, EMPLOYEE_PAGE_SIZE } from '../api/employees';
import type { DepartmentOption, Employee, EmployeeDirectory, OfficialOptions } from '../api/employees';
import { Button, Field, PageHeading, Status } from '../components/ui';
import { AddEmployee } from './EmployeeOnboarding';
import type { OnboardingOptions } from '../api/employees';

export function EmployeeFields({ employee }: { employee: Employee }) {
  return <dl className="employee-definition">
    <dt>Employee Number</dt><dd>{employee.employeeNumber ?? 'Not assigned'}</dd>
    <dt>Name</dt><dd>{employee.firstName} {employee.lastName}</dd>
    <dt>Work Email</dt><dd>{employee.email}</dd>
    <dt>Department</dt><dd>{employee.departmentName ?? 'Not assigned'}</dd>
    <dt>Organizational Supervisor</dt><dd>{employee.supervisorName ?? 'Not assigned'}</dd>
    <dt>Job Position</dt><dd>{positionLabel(currentJob(employee))}</dd>
    <dt>Work Phone</dt><dd>{employee.workPhone ?? 'Not assigned'}{employee.workPhoneExtension ? ` ext. ${employee.workPhoneExtension}` : ''}</dd>
    <dt>Employment Start Date</dt><dd>{employee.employmentStartDate ?? 'Not assigned'}</dd>
    <dt>Employment Type</dt><dd>{employee.employmentType ?? 'Not assigned'}</dd>
    <dt>Account Status</dt><dd><PersonnelStatus positive={employee.active && !employee.archived}>{employee.active && !employee.archived ? 'Active' : 'Inactive'}</PersonnelStatus></dd>
    {employee.securityRestricted && <><dt>Security Restriction</dt><dd><PersonnelStatus positive={false}>Restricted</PersonnelStatus></dd></>}
    {employee.departmentalPosition && <><dt>Departmental Access</dt><dd><PersonnelStatus positive={employee.hrEnabled === true || !!employee.activeSecurityPosition}>{employee.hrEnabled || employee.activeSecurityPosition ? 'Active' : 'Inactive'}</PersonnelStatus></dd></>}
    {employee.employmentStatus && <><dt>Employment Status</dt><dd><PersonnelStatus positive={employee.employmentStatus === 'ACTIVE'}>{employee.employmentStatus === 'NOT_RECORDED' ? 'Not recorded' : employee.employmentStatus.charAt(0) + employee.employmentStatus.slice(1).toLowerCase()}</PersonnelStatus></dd></>}
    {employee.roles && <><dt>Security Roles</dt><dd>{employee.roles.map(role => role.name).join(', ') || 'None'}</dd></>}
  </dl>;
}
function failure(cause: unknown) {
  return cause instanceof ApiError && cause.status === 403 ? 'Access denied. Employee administration is not available to your account.' : 'Employee request could not be completed. Reload before retrying.';
}
const jobLabels: Record<string, string> = {
  SYSTEM_ADMIN: 'System Administrator', ORG_ADMIN: 'Organization Administrator',
  HR_MANAGER: 'HR Manager', HR_GENERALIST: 'HR Generalist',
  CYBERSECURITY_MANAGER: 'Cybersecurity Manager', CYBERSECURITY_ANALYST: 'Cybersecurity Specialist',
  AUDITING_MANAGER: 'Auditing Manager', AUDITOR: 'Auditor', PROJECT_MANAGER: 'Project Manager',
  PROJECT_MANAGEMENT_ASSISTANT: 'Project Management Assistant', TEAM_LEAD: 'Team Lead', MEMBER: 'Team Member',
  VIEWER: 'Viewer', PAD_MANAGER: 'PAD Manager', PAD_TEAM_LEAD: 'PAD Team Lead', PAD_TEAM_MEMBER: 'PAD Team Member',
};
function currentJob(employee: Employee) {
  return employee.jobCode === undefined ? employee.departmentalPosition ?? null : employee.jobCode;
}
function positionLabel(position: string | null) { return position ? jobLabels[position] ?? 'Unknown job position' : 'Not assigned'; }
function mayAppoint(code: string, canAppoint: boolean, systemAdmin: boolean) {
  if (['HR_MANAGER', 'HR_GENERALIST'].includes(code)) return canAppoint;
  if (['SYSTEM_ADMIN', 'ORG_ADMIN', 'CYBERSECURITY_MANAGER', 'CYBERSECURITY_ANALYST', 'AUDITING_MANAGER', 'AUDITOR'].includes(code)) return systemAdmin;
  return canAppoint || systemAdmin;
}
export function EditEmployee({ employee, cancel, saved, canAppoint, systemAdmin, appointmentSaved }: { employee: Employee; cancel: () => void; saved: () => void; canAppoint: boolean; systemAdmin: boolean; appointmentSaved: (message: string) => void }) {
  const job = currentJob(employee);
  const [department, setDepartment] = useState(employee.departmentId ?? '');
  const [position, setPosition] = useState(job ?? '');
  const [options, setOptions] = useState<OfficialOptions | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [blocked, setBlocked] = useState(false);
  const selected = options?.departments.find(item => item.id === department);
  const departmentChange = department !== (employee.departmentId ?? '');
  const jobChange = !departmentChange && position !== (job ?? '');
  const assignmentChange = departmentChange || jobChange;
  const eligible = employee.active && !employee.archived && !employee.securityRestricted && employee.employmentStatus === 'ACTIVE';
  const permittedJob = job ? mayAppoint(job, canAppoint, systemAdmin) : Boolean(position && mayAppoint(position, canAppoint, systemAdmin));
  const specializedRemoval = Boolean(job && ['HR_MANAGER', 'HR_GENERALIST', 'CYBERSECURITY_MANAGER', 'CYBERSECURITY_ANALYST', 'AUDITING_MANAGER', 'AUDITOR'].includes(job));
  const validJobChange = jobChange && Boolean(department) && permittedJob && (job ? position === '' && (eligible || specializedRemoval) : eligible && Boolean(selected?.jobs?.some(item => item.code === position)));
  const validDepartmentChange = departmentChange && !job && (!department || Boolean(selected));
  const jobSelectionDisabled = departmentChange || blocked || (job
    ? !mayAppoint(job, canAppoint, systemAdmin) || (!eligible && !specializedRemoval)
    : !eligible || !selected?.jobs?.some(item => mayAppoint(item.code, canAppoint, systemAdmin)));
  useEffect(() => {
    const controller = new AbortController();
    void employeeApi.officialOptions(controller.signal).then(result => {
      if (!controller.signal.aborted && Array.isArray(result?.departments) && Array.isArray(result?.supervisors)) setOptions(result);
    }).catch(cause => { if (!controller.signal.aborted) setError(failure(cause)); });
    return () => controller.abort();
  }, []);
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (busy || blocked || !options) return;
    const form = new FormData(event.currentTarget);
    const value = (key: string) => String(form.get(key) ?? '').trim();
    const optional = (key: string) => value(key) || null;
    setBusy(true); setError('');
    try {
      if (assignmentChange) {
        if (!form.has('confirmAssignment') || (!validDepartmentChange && !validJobChange)) throw new Error('Confirm a valid assignment change.');
        if (validDepartmentChange) {
          await employeeApi.changeDepartment(employee.userId, employee.version, department || null, value('reason'));
          appointmentSaved('Department updated successfully. Reloaded record is required before assigning a job.');
        } else {
          const code = job ?? position;
          const specialized = ['HR_MANAGER', 'HR_GENERALIST'].includes(code) ? 'departmental-position' :
            ['CYBERSECURITY_MANAGER', 'CYBERSECURITY_ANALYST', 'AUDITING_MANAGER', 'AUDITOR'].includes(code) ? 'security-departmental-position' : null;
          if (specialized) {
            const result = await request<{ code: string }>(`/api/employees/${encodeURIComponent(employee.userId)}/${specialized}`, { method: 'POST', body: { version: employee.version, position: position || 'NONE', reason: value('reason') } });
            if (result?.code !== 'GRANTED') throw new Error('Appointment not confirmed');
          } else {
            await employeeApi.changeJob(employee.userId, employee.version, position || 'NONE', value('reason'));
          }
          appointmentSaved(job ? 'Job position removed. Department retained.' : 'Job position assigned successfully.');
        }
        return;
      }
      await employeeApi.editOfficial(employee.userId, {
        version: employee.version, firstName: value('firstName'), lastName: value('lastName'),
        employeeNumber: optional('employeeNumber'), departmentId: employee.departmentId ?? null,
        supervisorUserId: optional('supervisorUserId'), jobTitle: employee.jobTitle ?? null,
        workPhone: optional('workPhone'), workPhoneExtension: optional('workPhoneExtension'),
        employmentStartDate: optional('employmentStartDate'), employmentType: optional('employmentType'), reason: value('reason'),
      });
      saved();
    } catch (cause) {
      setBlocked(true);
      setError(cause instanceof ApiError && cause.status === 409 ? 'Change blocked. Resolve current roles, job or Team duties and reload the employee before retrying.' : failure(cause));
    } finally { setBusy(false); }
  }
  return <section className="panel"><h3>Edit Employee Information</h3>
    <p>Department, job, account status and Team assignments are independent. Save one assignment change at a time. A job must be removed before a department transfer. Work email changes require employee verification.</p>
    {employee.active && !employee.archived && <WorkEmailAdministration employee={employee} />}
    {error && <Status error>{error}</Status>}
    {!options ? <><p>Employee choices are loading or unavailable.</p><Button intent="secondary" onClick={cancel}>Cancel</Button></> :
      <form className="employee-spaced-form" onSubmit={event => void submit(event)}><fieldset disabled={busy}>
        <div className="field"><label htmlFor="official-department">Department</label><select id="official-department" name="departmentId" value={department} disabled={Boolean(job) || blocked} onChange={event => { setDepartment(event.target.value); setPosition(''); }}>
          <option value="">No Department Assigned</option>
          {employee.departmentId && !options.departments.some(item => item.id === employee.departmentId) && <option value={employee.departmentId}>{employee.departmentName ?? 'Current department'} (unavailable)</option>}
          {options.departments.map(item => <option key={item.id} value={item.id}>{item.name}</option>)}
        </select></div>
        {department && <div className="field"><label htmlFor="official-position">Job Position</label><select id="official-position" value={position} disabled={jobSelectionDisabled} onChange={event => setPosition(event.target.value)}>
          <option value="">{job ? 'Remove job position' : 'Not assigned'}</option>
          {job && !selected?.jobs?.some(item => item.code === job) && <option value={job}>{positionLabel(job)}</option>}
          {selected?.jobs?.map(item => <option key={item.code} value={item.code} disabled={job ? item.code !== job : !mayAppoint(item.code, canAppoint, systemAdmin)}>{item.name}</option>)}
        </select>{jobSelectionDisabled && selected?.jobs?.length ? <div className="employee-job-choices"><p>Available Job Positions</p><ul>{selected.jobs.map(item => <li key={item.code}>{item.name}</li>)}</ul>{!departmentChange && <p>Job assignment is not available for your current authority or this employee’s eligibility.</p>}</div> : null}{departmentChange && <p>Save the department first. Authorized job assignment is available after reloading.</p>}</div>}
        {assignmentChange && <><p className="correction-pending-status">Only this assignment change will be saved. Removing a job does not restore prior permissions. Existing duties may block the change.</p><label className="employee-assignment-confirm"><input type="checkbox" name="confirmAssignment" required /> Confirm Assignment Change</label></>}
        <fieldset disabled={assignmentChange} hidden={assignmentChange}>
        <Field id="official-first" name="firstName" label="First Name" required maxLength={100} defaultValue={employee.firstName} />
        <Field id="official-last" name="lastName" label="Last Name" required maxLength={100} defaultValue={employee.lastName} />
        <Field id="official-number" name="employeeNumber" label="Employee Number" maxLength={50} defaultValue={employee.employeeNumber ?? ''} />
        <div className="field"><label htmlFor="official-supervisor">Organizational Supervisor</label><select id="official-supervisor" name="supervisorUserId" defaultValue={employee.supervisorUserId ?? ''}>
          <option value="">Not assigned</option>
          {employee.supervisorUserId && !options.supervisors.some(item => item.id === employee.supervisorUserId) && <option value={employee.supervisorUserId}>{employee.supervisorName ?? 'Current supervisor'} (unavailable)</option>}
          {options.supervisors.filter(item => item.id !== employee.userId).map(item => <option key={item.id} value={item.id}>{item.name} — {item.email}</option>)}
        </select></div>
        <Field id="official-phone" name="workPhone" label="Work Phone" type="tel" maxLength={50} defaultValue={employee.workPhone ?? ''} />
        <Field id="official-extension" name="workPhoneExtension" label="Work Phone Extension" maxLength={20} defaultValue={employee.workPhoneExtension ?? ''} />
        <Field id="official-start" name="employmentStartDate" label="Employment Start Date" type="date" defaultValue={employee.employmentStartDate ?? ''} />
        <div className="field"><label htmlFor="official-type">Employment Type</label><select id="official-type" name="employmentType" defaultValue={employee.employmentType ?? ''}>
          <option value="">Not assigned</option>
          {employee.employmentType && !['Full-time', 'Part-time', 'Contract', 'Temporary', 'Intern'].includes(employee.employmentType) && <option value={employee.employmentType}>{employee.employmentType}</option>}
          {['Full-time', 'Part-time', 'Contract', 'Temporary', 'Intern'].map(type => <option key={type} value={type}>{type}</option>)}
        </select></div>
        </fieldset>
        <Field id="official-reason" name="reason" label="Change Reason" required maxLength={500} />
        <div className="employee-form-actions"><Button intent={jobChange && job && !position ? 'danger' : 'primary'} pending={busy} pendingLabel="Saving…" type="submit" disabled={blocked || (assignmentChange && !validDepartmentChange && !validJobChange)}>{departmentChange ? 'Save Department' : jobChange ? 'Save Job Position' : 'Save'}</Button><Button intent="secondary" onClick={cancel}>Cancel</Button></div>
      </fieldset></form>}
  </section>;
}
const workforceGroups: Record<string,string> = {
  'without-department':'Employees without a Department',
  'awaiting-job':'Awaiting Job Assignment',
  'active-employees':'Active Employees',
  'suspended-employees':'Suspended Employees',
};
async function poolDirectory(search: string, offset: number, pool: string, signal: AbortSignal): Promise<EmployeeDirectory> {
  const employees: Employee[] = [];
  const seen = new Set<string>();
  let total = 0;
  do {
    const page = Object.hasOwn(workforceGroups,pool)
      ? await request<EmployeeDirectory>('/api/employees/filtered?'+new URLSearchParams({search,offset:String(employees.length),limit:'100',account:'ALL'}),{signal})
      : await employeeApi.directory(search, employees.length, signal, 100);
    if (employees.length === 0) total = page.matchingTotal;
    if (total !== page.matchingTotal || (!page.employees.length && employees.length < total)) throw new Error('Directory changed during loading');
    for (const employee of page.employees) {
      if (seen.has(employee.userId)) throw new Error('Directory changed during loading');
      seen.add(employee.userId); employees.push(employee);
    }
    if (employees.length > total) throw new Error('Directory changed during loading');
  } while (employees.length < total);
  const matching = employees.filter(employee => {
    if (employee.archived || employee.employmentStatus === 'SEPARATED') return false;
    if (pool === 'without-department') return !employee.departmentId;
    if (pool === 'awaiting-job') return !!employee.departmentId && !employee.jobCode;
    if (pool === 'active-employees') return employee.employmentStatus === 'ACTIVE';
    if (pool === 'suspended-employees') return employee.employmentStatus === 'SUSPENDED';
    return !currentJob(employee) && (pool === 'general' ? !employee.departmentId : employee.departmentId === pool);
  });
  return { matchingTotal: matching.length, employees: matching.slice(offset, offset + EMPLOYEE_PAGE_SIZE) };
}
function Directory({ viewerId, search, offset, changeOffset, created, onNotice, archive, pool, changePool, departmentFilter, accountFilter, changeDepartmentFilter, changeAccountFilter, openEmployment }: { openEmployment?: boolean; viewerId?: string; archive: boolean; departmentFilter: string; accountFilter: string; changeDepartmentFilter: (value: string) => void; changeAccountFilter: (value: string) => void; pool: string; changePool: (pool: string) => void; search: string; offset: number; changeOffset: (offset: number) => void; created: () => void; onNotice: (message: string) => void }) {
  const [data, setData] = useState<EmployeeDirectory | null>(null);
  const [departments, setDepartments] = useState<DepartmentOption[]>([]);
  const [error, setError] = useState('');
  const [expanded, setExpanded] = useState<string | null>(null);
  const [canAppoint, setCanAppoint] = useState(false);
  const [canManageEmployment, setCanManageEmployment] = useState(false);
  const [systemAdmin, setSystemAdmin] = useState(false);
  const [canRequestEmployment, setCanRequestEmployment] = useState(false);
  const [canReviewEmployment, setCanReviewEmployment] = useState(false);
  const [adding, setAdding] = useState(false);
  const [onboarding, setOnboarding] = useState<OnboardingOptions | null>(null);
  const [editing, setEditing] = useState<string | null>(null);
  const [revision, setRevision] = useState(0);
  const inRouter = useInRouterContext();
  useEffect(() => {
    const reloadCorrections = () => setRevision(value => value + 1);
    window.addEventListener(CORRECTIONS_CHANGED, reloadCorrections);
    return () => window.removeEventListener(CORRECTIONS_CHANGED, reloadCorrections);
  }, []);
  useEffect(() => {
    const controller = new AbortController();
    void employeeApi.self(controller.signal).then(value => {
      if (!controller.signal.aborted) {
        const system = value?.roles?.some(role => role.code === 'SYSTEM_ADMIN') === true;
        const organization = value?.roles?.some(role => role.code === 'ORG_ADMIN') === true;
        setSystemAdmin(system); setCanAppoint(organization);
        setCanRequestEmployment(value?.departmentalPosition === 'HR_GENERALIST' && value.hrEnabled === true);
        setCanReviewEmployment(organization || (value?.departmentalPosition === 'HR_MANAGER' && value.hrEnabled === true));
        setCanManageEmployment(system || organization || (value?.departmentalPosition === 'HR_MANAGER' && value.hrEnabled === true));
      }
    }).catch(() => { if (!controller.signal.aborted) { setSystemAdmin(false); setCanAppoint(false); setCanManageEmployment(false); setCanRequestEmployment(false); setCanReviewEmployment(false); } });
    void employeeApi.onboardingOptions(controller.signal).then(result => {
      if (!controller.signal.aborted) setOnboarding(Array.isArray(result?.departments) && Array.isArray(result?.supervisors) && Array.isArray(result?.teams) ? result : null);
    }).catch(() => { if (!controller.signal.aborted) setOnboarding(null); });
    if (!archive) void employeeApi.officialOptions(controller.signal).then(result => {
      if (!controller.signal.aborted && Array.isArray(result?.departments)) setDepartments(result.departments);
    }).catch(() => { if (!controller.signal.aborted) setDepartments([]); });
    void (archive ? employeeApi.archive(search, offset, controller.signal) : pool ? poolDirectory(search, offset, pool, controller.signal) : departmentFilter || accountFilter !== 'ALL' ? request<EmployeeDirectory>('/api/employees/filtered?' + new URLSearchParams({search, offset: String(offset), limit: String(EMPLOYEE_PAGE_SIZE), account: accountFilter, ...(departmentFilter ? {department: departmentFilter} : {})}), {signal: controller.signal}) : employeeApi.directory(search, offset, controller.signal)).then(result => {
      if (!controller.signal.aborted) setData(result);
    }).catch(cause => { if (!controller.signal.aborted) setError(failure(cause)); });
    return () => controller.abort();
  }, [search, offset, revision, archive, pool, departmentFilter, accountFilter]);
  function reload() { setData(null); setError(''); setExpanded(null); setEditing(null); setRevision(v => v + 1); }
  function reloadEmployment() { setData(null); setError(''); setEditing(null); setRevision(v => v + 1); }
  if (error) return <section className="panel"><Status error>{error}</Status><Button intent="secondary" onClick={reload}>Reload Employees</Button></section>;
  if (!data) return <Status>Loading Employees…</Status>;
  return <>{!archive && <div className="field employee-group-filter"><label htmlFor="employee-pool">Employee Group</label><select id="employee-pool" value={pool} onChange={event => changePool(event.target.value)}>
    <option value="">All Current Employees</option><option value="general">Unassigned Employees</option>
    {Object.entries(workforceGroups).map(([code,name])=><option key={code} value={code}>{name}</option>)}
    {pool && pool !== 'general' && !Object.hasOwn(workforceGroups,pool) && !departments.some(item => item.id === pool) && <option value={pool}>Selected Department</option>}
    {departments.map(item => <option key={item.id} value={item.id}>{item.name} — Awaiting Job Assignment</option>)}
  </select></div>}{!archive && !pool && <div className="team-toolbar">
    <div className="field"><label htmlFor="directory-department">Department</label><select id="directory-department" value={departmentFilter} onChange={event => changeDepartmentFilter(event.target.value)}><option value="">All Departments</option>{departmentFilter && !departments.some(item => item.id === departmentFilter) && <option value={departmentFilter}>Selected Department</option>}{departments.map(item => <option key={item.id} value={item.id}>{item.name}</option>)}</select></div>
    <div className="field"><label htmlFor="directory-account">Account Status</label><select id="directory-account" value={accountFilter} onChange={event => changeAccountFilter(event.target.value)}><option value="ALL">All Accounts</option><option value="ACTIVE">Active Accounts</option><option value="INACTIVE">Inactive Accounts</option></select></div>
    </div>}<div className="team-toolbar"><Button intent="secondary" onClick={reload}>Reload Employees</Button>{!archive && inRouter && <Link className="team-navigation-button" to="/notifications">Pending Correction Requests</Link>}{!archive && onboarding && !adding && <Button intent="primary" onClick={() => setAdding(true)}>Add Employee</Button>}</div>
    {!archive && onboarding && adding && <AddEmployee options={onboarding} cancel={() => setAdding(false)} saved={() => { setAdding(false); reload(); created(); }} />}
    {!archive && (canRequestEmployment || canReviewEmployment) && (inRouter ? <Link className="team-navigation-button" to="/employment-requests">View Employment Requests</Link> : <EmploymentRequestQueue key={revision} initialOpen={openEmployment} saved={message => { reloadEmployment(); onNotice(message); }} />)}
    <section className="panel team-panel"><h2>{archive ? 'Employee Archive' : pool === 'general' ? 'Unassigned Employees' : Object.hasOwn(workforceGroups,pool) ? workforceGroups[pool] : pool ? `${departments.find(item => item.id === pool)?.name ?? 'Department'} — Awaiting Job Assignment` : 'Employee Directory'}</h2><p>{data.matchingTotal} matching employees · Last Name, First Name</p>
      {data.employees.length === 0 ? <Status>No matching employees.</Status> : <ul className="team-directory">{data.employees.map(employee => {
        const open = expanded === employee.userId;
        const name = `${employee.firstName} ${employee.lastName}`;
        return <li key={employee.userId} className="team-card-entry"><button type="button" className="team-member-toggle" aria-label={name} aria-expanded={open} aria-controls={`employee-${employee.userId}`} onClick={() => { setExpanded(open ? null : employee.userId); setEditing(null); }}>
          <span><strong>{name}</strong><span className="team-card-subtitle">{employee.departmentName ?? 'Unassigned Employees'} · {positionLabel(currentJob(employee))}</span></span><span><PersonnelStatus positive={employee.active && !employee.archived}>{employee.active && !employee.archived ? 'Active Account' : 'Inactive Account'}</PersonnelStatus> {open ? '⌃' : '⌄'}</span>
        </button><div className="team-inline-detail" id={`employee-${employee.userId}`} hidden={!open}>{open && <><EmployeeFields employee={employee} />
          {!archive && !employee.archived && employee.userId !== viewerId && editing !== employee.userId && <div className="employee-form-actions"><Button intent="primary" onClick={() => setEditing(employee.userId)}>Edit Employee Information</Button></div>}
          {!archive && editing === employee.userId && <EditEmployee employee={employee} canAppoint={canAppoint} systemAdmin={systemAdmin} appointmentSaved={message => { reloadEmployment(); onNotice(message); if (pool) changePool(''); }} cancel={() => setEditing(null)} saved={() => { reload(); onNotice('Employee information saved successfully.'); }} />}
          {!archive && employee.userId !== viewerId && !employee.archived && <><PersonalInformation id={employee.userId} management /><EmployeeCorrections id={employee.userId} management /></>}
          {!archive && (canManageEmployment || canRequestEmployment) && employee.userId !== viewerId && !employee.archived && employee.employmentStatus !== 'SEPARATED' && employee.employmentStatus && (systemAdmin || (!employee.departmentalPosition && !employee.roles?.some(role => ['SYSTEM_ADMIN','ORG_ADMIN','AUDITOR','CYBERSECURITY'].includes(role.code)))) && <EmploymentAdministration requestOnly={!canManageEmployment && canRequestEmployment} employee={employee} saved={message => { reloadEmployment(); onNotice(message); }} />}
          {!archive && systemAdmin && employee.userId !== viewerId && !employee.archived && employee.employmentStatus === 'ACTIVE' && (!employee.securityRestricted || employee.securityResumePending) && <EmploymentAdministration account employee={employee} saved={message => { reloadEmployment(); onNotice(message); }} />}
        </>}</div></li>;
      })}</ul>}
      <div className="team-pagination" role="group" aria-label="Pagination"><Button intent="secondary" disabled={offset === 0} onClick={() => changeOffset(Math.max(0, offset - EMPLOYEE_PAGE_SIZE))}>Previous</Button><span>{data.employees.length ? `${offset + 1}–${offset + data.employees.length} of ${data.matchingTotal}` : '0 records'}</span><Button intent="secondary" disabled={offset + EMPLOYEE_PAGE_SIZE >= data.matchingTotal} onClick={() => changeOffset(offset + EMPLOYEE_PAGE_SIZE)}>Next</Button></div>
    </section></>;
}
export function Employees({ viewerId, initialAccount='ALL', initialPool='', openEmployment=false }: { viewerId?: string; initialAccount?: string; initialPool?: string; openEmployment?: boolean } = {}) {
  const [input, setInput] = useState('');
  const [search, setSearch] = useState('');
  const [offset, setOffset] = useState(0);
  const [notice, setNotice] = useState('');
  const [archive, setArchive] = useState(false);
  const [pool, setPool] = useState(Object.hasOwn(workforceGroups,initialPool)?initialPool:'');
  const [departmentFilter, setDepartmentFilter] = useState('');
  const [accountFilter, setAccountFilter] = useState(['ACTIVE','INACTIVE'].includes(initialAccount)?initialAccount:'ALL');
  function filter(event: FormEvent) { event.preventDefault(); setSearch(input.trim()); setOffset(0); }
  return <><PageHeading>Employees</PageHeading>{notice && <Status success>{notice}</Status>}
    <div className="team-toolbar" role="group" aria-label="Employee records"><Button intent={archive ? "secondary" : "primary"} aria-pressed={!archive} onClick={() => { setArchive(false); setPool(''); setOffset(0); }}>Current Employees</Button><Button intent={archive ? "primary" : "secondary"} aria-pressed={archive} onClick={() => { setArchive(true); setOffset(0); }}>Employee Archive</Button></div>
    <form className="team-toolbar" onSubmit={filter}><Field id="employee-search" label="Search Employees" value={input} maxLength={200} onChange={event => setInput(event.target.value)} /><Button intent="primary" type="submit">Search</Button><Button intent="secondary" onClick={() => { setInput(''); setSearch(''); setDepartmentFilter(''); setAccountFilter('ALL'); setOffset(0); }}>Clear Search</Button></form>
    <Directory openEmployment={openEmployment} viewerId={viewerId} key={JSON.stringify([search, offset, archive, pool, departmentFilter, accountFilter])} pool={pool} departmentFilter={departmentFilter} accountFilter={accountFilter} changeDepartmentFilter={value => {setDepartmentFilter(value);setOffset(0);}} changeAccountFilter={value => {setAccountFilter(value);setOffset(0);}} changePool={value => { setPool(value); setDepartmentFilter(''); setAccountFilter('ALL'); setOffset(0); }} archive={archive} search={search} offset={offset} changeOffset={setOffset} onNotice={setNotice} created={() => { setNotice('Employee account created. The employee appears under Unassigned Employees.'); setPool('general'); setInput(''); setSearch(''); setOffset(0); }} />
  </>;
}
