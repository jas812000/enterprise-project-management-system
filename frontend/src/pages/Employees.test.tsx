import { render, screen, within, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { Employees, EditEmployee } from './Employees';
import type { Employee } from '../api/employees';
const employee = { userId: 'one', firstName: 'Natalie', lastName: 'Evans', email: 'natalie@example.invalid', employeeNumber: '100', departmentName: 'Operations', supervisorName: 'David Miller', active: true, archived: false, version: 0 };
const onboardingOptions = { departments: [{ id: 'dept', name: 'Operations' }], supervisors: [{ id: 'lead', name: 'David Miller', email: 'lead@example.invalid' }], teams: [{ id: 'team', name: 'Engineering Alpha' }], teamAssignmentAllowed: true };
const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), { status });
it('expands authorized employee information and submits server search', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(path.endsWith('/can-provision') ? json(true) : json({ matchingTotal: 1, employees: [employee] })));
  vi.stubGlobal('fetch', fetcher); render(<Employees />);
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Natalie Evans' }));
  expect(screen.getByText('David Miller')).toBeVisible();
  await user.click(screen.getByRole('button', { name: 'Natalie Evans' }));
  expect(screen.queryByText('David Miller')).not.toBeInTheDocument();
  await user.type(screen.getByLabelText('Search Employees'), 'Natalie');
  await user.click(screen.getByRole('button', { name: 'Search' }));
  await screen.findByRole('button', { name: 'Natalie Evans' });
  expect(fetcher.mock.calls.some(([path]) => String(path).includes('search=Natalie'))).toBe(true);
});
it('does not expose administrative controls when access is denied', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValue(json({}, 403))); render(<Employees />);
  expect(await screen.findByRole('alert')).toHaveTextContent('Access denied');
  expect(screen.queryByRole('button', { name: 'Add Employee' })).not.toBeInTheDocument();
});
it('submits consolidated onboarding as one CSRF-protected multipart command', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(
    path.endsWith('/can-provision') ? json(true) : path.endsWith('/onboarding-options') ? json(onboardingOptions) :
    path.includes('/csrf') ? json({ headerName: 'X-CSRF-TOKEN', token: 'test' }) :
    path.endsWith('/onboard') ? json({ code: 'CREATED', userId: 'new' }, 201) : json({ matchingTotal: 1, employees: [employee] })));
  vi.stubGlobal('fetch', fetcher); render(<Employees />); const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Add Employee' }));
  for (const [label, value] of [['First Name','Test'],['Middle Name','Ann'],['Last Name','Employee'],['Work Email','new@example.invalid'],['Employee Number','E-99'],['Street Address','123 Fixture Street'],['City','Dallas'],['ZIP Code','01234'],['Initial Password','Test-only-example'],['Provisioning Reason','Fixture onboarding']]) await user.type(screen.getByLabelText(label, { exact: true }), value);
  await user.selectOptions(screen.getByLabelText('State', { exact: true }), 'TX');
  await user.selectOptions(screen.getByLabelText('Organizational Supervisor'), 'lead');
  await user.click(screen.getByRole('button', { name: 'Create Employee' }));
  expect(await screen.findByText(/Employee account created/)).toBeVisible();
  const call = fetcher.mock.calls.find(([path]) => String(path).endsWith('/onboard'));
  expect(call?.[1].body).toBeInstanceOf(FormData);
  const body = call?.[1].body as FormData;
  expect(JSON.parse(String(body.get('details')))).toMatchObject({ email: 'new@example.invalid', reason: 'Fixture onboarding',
    official: { firstName: 'Test', lastName: 'Employee', employeeNumber: 'E-99', jobTitle: null, departmentId: null, supervisorUserId: 'lead' },
    identity: { middleName: 'Ann' }, personal: { streetAddress: '123 Fixture Street', state: 'TX', zipCode: '01234' }, teamId: null });
  expect(body.get('password')).toBe('Test-only-example');
  expect(call?.[1].headers.get('X-CSRF-TOKEN')).toBe('test');
  expect(fetcher.mock.calls.filter(([path]) => String(path).endsWith('/onboard'))).toHaveLength(1);
});

it('updates official information with the version and protected choices', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(path.endsWith('/can-provision') ? json(true) : path.includes('/csrf') ? json({ headerName: 'X-CSRF-TOKEN', token: 'test' }) : path.includes('official-options') ? json({ departments: [{ id: 'dept', name: 'Engineering' }], supervisors: [{ id: 'lead', name: 'David Miller', email: 'lead@example.invalid' }] }) : path.endsWith('/official') ? new Response(null, { status: 204 }) : json({ matchingTotal: 1, employees: [employee] })));
  vi.stubGlobal('fetch', fetcher); render(<Employees />); const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Natalie Evans' }));
  await user.click(screen.getByRole('button', { name: 'Edit Employee Information' }));
  await screen.findByLabelText('First Name');
  expect(screen.queryByLabelText('Job Title')).not.toBeInTheDocument();
  await user.selectOptions(screen.getByLabelText('Organizational Supervisor'), 'lead');
  const officialForm = screen.getByLabelText('First Name').closest('form');
  if (!officialForm) throw new Error('Official employee edit form is missing');
  await user.type(within(officialForm).getByLabelText('Change Reason'), 'Fixture update');
  await user.click(within(officialForm).getByRole('button', { name: 'Save' }));
  await screen.findByRole('button', { name: 'Natalie Evans' });
  const call = fetcher.mock.calls.find(([path]) => String(path).endsWith('/official'));
  expect(JSON.parse(String(call?.[1].body))).toMatchObject({ version: 0, jobTitle: null, departmentId: null, supervisorUserId: 'lead', reason: 'Fixture update' });
  expect(call?.[1].headers.get('X-CSRF-TOKEN')).toBe('test');
});

it('does not offer official self editing', async () => {
  vi.stubGlobal('fetch', vi.fn().mockImplementation((path: string) => Promise.resolve(path.endsWith('/can-provision') ? json(true) : json({ matchingTotal: 1, employees: [employee] }))));
  render(<Employees viewerId="one" />);
  await userEvent.setup().click(await screen.findByRole('button', { name: 'Natalie Evans' }));
  expect(screen.queryByRole('button', { name: 'Edit Employee Information' })).not.toBeInTheDocument();
});
it('explains short initial passwords before provisioning', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(path.endsWith('/can-provision') ? json(true) : path.endsWith('/onboarding-options') ? json(onboardingOptions) : json({ matchingTotal: 1, employees: [employee] })));
  vi.stubGlobal('fetch', fetcher); render(<Employees />); const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Add Employee' }));
  for (const [label, value] of [['First Name','Test'],['Last Name','Employee'],['Work Email','new@example.invalid'],['Initial Password','short'],['Provisioning Reason','Fixture onboarding']]) await user.type(screen.getByLabelText(label), value);
  await user.click(screen.getByRole('button', { name: 'Create Employee' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('15 to 128 characters');
  expect(fetcher.mock.calls.some(([path]) => String(path).endsWith('/onboard'))).toBe(false);
});

it('allows delegated HR onboarding without exposing Team assignment or HR grant controls', async () => {
  vi.stubGlobal('fetch', vi.fn().mockImplementation((path: string) => Promise.resolve(
    path.endsWith('/can-provision') ? json(false) : path.endsWith('/onboarding-options') ? json({ ...onboardingOptions, teams: [], teamAssignmentAllowed: false }) : json({ matchingTotal: 1, employees: [employee] }))));
  render(<Employees />);
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Natalie Evans' }));
  expect(screen.getByRole('button', { name: 'Edit Employee Information' })).toBeVisible();
  expect(screen.queryByText(/Human Resources Authority/)).not.toBeInTheDocument();
  await user.click(await screen.findByRole('button', { name: 'Add Employee' }));
  expect(screen.queryByLabelText('Initial Team (Optional)')).not.toBeInTheDocument();
  expect(screen.getByText(/The employee will appear under Unassigned Employees/)).toBeVisible();
});
it('shows specific duplicate email feedback without claiming success', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(path.endsWith('/can-provision') ? json(true) :
    path.endsWith('/onboarding-options') ? json(onboardingOptions) : path.includes('/csrf') ? json({ headerName: 'X-CSRF-TOKEN', token: 'test' }) :
    path.endsWith('/onboard') ? new Response(JSON.stringify({ code: 'DUPLICATE_EMAIL' }), { status: 409, headers: { 'Content-Type': 'application/json' } }) : json({ matchingTotal: 1, employees: [employee] })));
  vi.stubGlobal('fetch', fetcher); render(<Employees />); const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Add Employee' }));
  for (const [label, value] of [['First Name','Test'],['Last Name','Employee'],['Work Email','new@example.invalid'],['Initial Password','Test-only-example'],['Provisioning Reason','Fixture onboarding']]) await user.type(screen.getByLabelText(label), value);
  await user.click(screen.getByRole('button', { name: 'Create Employee' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('An employee already has this work email');
  expect(screen.getByRole('alert')).toHaveAttribute('data-tone', 'error');
  expect(screen.queryByText(/Employee account created/)).not.toBeInTheDocument();
  expect(screen.getByLabelText('Initial Password')).toHaveValue('');
});
it('loads private employee information only on explicit request', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(
    path.endsWith('/can-provision') ? json(true) : path.endsWith('/personal')
      ? json({ version: 0, details: { preferredName: 'Nat' } }) : path.endsWith('/identity')
        ? json({ version: 0, middleName: null, dateOfBirth: null, photo: null }) : json({ matchingTotal: 1, employees: [employee] })));
  vi.stubGlobal('fetch', fetcher); render(<Employees />);
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Natalie Evans' }));
  expect(fetcher.mock.calls.some(([path]) => String(path).endsWith('/personal'))).toBe(false);
  await user.click(screen.getByRole('button', { name: 'View Personal Information' }));
  expect(await screen.findByText('Nat')).toBeVisible();
  expect(screen.queryByLabelText('Preferred Name')).not.toBeInTheDocument();
  await user.click(screen.getByRole('button', { name: /^Edit$/ }));
  expect(screen.getByLabelText('Preferred Name')).toHaveValue('Nat');
  expect(screen.getByLabelText('State')).toBeVisible();
  await user.click(screen.getByRole('button', { name: 'Cancel' }));
  expect(screen.queryByLabelText('Preferred Name')).not.toBeInTheDocument();
  await user.click(screen.getByRole('button', { name: 'Close Personal Information' }));
  expect(screen.queryByLabelText('Preferred Name')).not.toBeInTheDocument();
});

it('rejects an incomplete work email before sending onboarding data', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(path.endsWith('/can-provision') ? json(true) :
    path.endsWith('/onboarding-options') ? json(onboardingOptions) : json({ matchingTotal: 1, employees: [employee] })));
  vi.stubGlobal('fetch', fetcher); render(<Employees />); const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Add Employee' }));
  for (const [label, value] of [['First Name','Test'],['Last Name','Employee'],['Work Email','browser-onboard3@example'],['Initial Password','Test-only-example'],['Provisioning Reason','Fixture']]) await user.type(screen.getByLabelText(label), value);
  await user.click(screen.getByRole('button', { name: 'Create Employee' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('complete domain');
  expect(screen.getByRole('alert')).toHaveAttribute('data-tone', 'error');
  expect(fetcher.mock.calls.some(([path]) => String(path).endsWith('/onboard'))).toBe(false);
});


it('places verified work email administration inside employee editing without nesting forms', async () => {
  const activeEmployee = { ...employee, employmentStatus: 'ACTIVE' };
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(
    path.endsWith('/can-provision') ? json(true) : path.includes('/csrf') ? json({ headerName: 'X-CSRF-TOKEN', token: 'test' }) :
    path.includes('official-options') ? json(onboardingOptions) : path.endsWith('/work-email') ? json({ code: 'ISSUED' }) :
    json({ matchingTotal: 1, employees: [activeEmployee] })));
  vi.stubGlobal('fetch', fetcher); render(<Employees />); const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Natalie Evans' }));
  expect(screen.queryByRole('button', { name: 'Change Work Email' })).not.toBeInTheDocument();
  await user.click(screen.getByRole('button', { name: 'Edit Employee Information' }));
  const edit = screen.getByRole('heading', { name: 'Edit Employee Information' }).closest('section');
  if (!edit) throw new Error('Employee editing section is missing');
  await user.click(within(edit).getByRole('button', { name: 'Change Work Email' }));
  await user.type(within(edit).getByLabelText('New Work Email'), 'verified@example.invalid');
  await user.type(within(edit).getByLabelText('Work Email Change Reason'), 'Fixture change');
  expect(edit.querySelector('form form')).toBeNull();
  await user.click(within(edit).getByLabelText('Confirm Work Email Change'));
  await user.click(within(edit).getByRole('button', { name: 'Send Verification' }));
  expect(await within(edit).findByText(/Verification sent to the proposed work email/)).toHaveAttribute('data-tone', 'success');
  const call = fetcher.mock.calls.find(([path]) => String(path).endsWith('/work-email'));
  expect(JSON.parse(String(call?.[1].body))).toEqual({ version: 0, email: 'verified@example.invalid', reason: 'Fixture change' });
  expect(within(edit).getByText('natalie@example.invalid')).toBeVisible();
});

it('reloads the expanded employee after one confirmed suspension and removes the invalid action', async () => {
  let current = { ...employee, employmentStatus: 'ACTIVE' };
  const fetcher = vi.fn().mockImplementation((path: string) => {
    if (path === '/api/employees/me') return Promise.resolve(json({ ...employee, userId: 'manager', departmentalPosition: 'HR_MANAGER', hrEnabled: true, roles: [] }));
    if (path.endsWith('/can-provision')) return Promise.resolve(json(true));
    if (path.includes('/csrf')) return Promise.resolve(json({ headerName: 'X-CSRF-TOKEN', token: 'test' }));
    if (path.endsWith('/employment')) { current = { ...current, active: false, employmentStatus: 'SUSPENDED', version: 2 }; return Promise.resolve(json({ code: 'APPLIED' })); }
    return Promise.resolve(json({ matchingTotal: 1, employees: [current] }));
  });
  vi.stubGlobal('fetch', fetcher); render(<Employees />); const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Natalie Evans' }));
  await user.click(await screen.findByRole('button', { name: 'Manage Employment' }));
  await user.selectOptions(screen.getByLabelText('Employment Operation'), 'SUSPEND');
  await user.type(screen.getByLabelText('Employment Change Reason'), 'Fixture suspension');
  await user.click(screen.getByLabelText('Confirm This Operation'));
  await user.click(screen.getByRole('button', { name: 'Apply Employment Change' }));
  expect(await screen.findByText('Suspended', { exact: true })).toBeVisible();
  expect(screen.getByText('Inactive', { exact: true })).toBeVisible();
  expect(fetcher.mock.calls.filter(([path]) => String(path).endsWith('/employment'))).toHaveLength(1);
  await user.click(await screen.findByRole('button', { name: 'Manage Employment' }));
  expect(screen.queryByRole('option', { name: 'Suspend Employment' })).not.toBeInTheDocument();
  expect(screen.getByRole('option', { name: 'Reactivate Employment' })).toBeInTheDocument();
});

it('does not expose direct employment management to an HR Generalist', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => {
    if (path === '/api/employees/me') return Promise.resolve(json({ ...employee, userId: 'generalist', departmentalPosition: 'HR_GENERALIST', hrEnabled: true, roles: [] }));
    return Promise.resolve(json({ matchingTotal: 1, employees: [{ ...employee, employmentStatus: 'ACTIVE' }] }));
  });
  vi.stubGlobal('fetch', fetcher); render(<Employees />);
  await userEvent.setup().click(await screen.findByRole('button', { name: 'Natalie Evans' }));
  expect(screen.getByRole('button', { name: 'Edit Employee Information' })).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Manage Employment' })).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([path]) => path === '/api/employees/me')).toBe(true);
});

it('separates account restoration from employment administration', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => {
    if (path === '/api/employees/me') return Promise.resolve(json({ ...employee, userId: 'admin', roles: [{ code: 'SYSTEM_ADMIN' }] }));
    return Promise.resolve(json({ matchingTotal: 1, employees: [{ ...employee, active: false, employmentStatus: 'ACTIVE' }] }));
  });
  vi.stubGlobal('fetch', fetcher); render(<Employees />); const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Natalie Evans' }));
  await user.click(await screen.findByRole('button', { name: 'Manage Employment' }));
  expect(screen.queryByRole('option', { name: 'Restore baseline Member access' })).not.toBeInTheDocument();
  await user.click(screen.getByRole('button', { name: 'Manage Account' }));
  expect(screen.getByLabelText('Account Operation')).toBeVisible();
  expect(screen.getByRole('option', { name: 'Restore baseline Member access' })).toBeVisible();
});

it('offers independent account deactivation without changing employment', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => {
    if (path === '/api/employees/me') return Promise.resolve(json({ ...employee, userId: 'admin', roles: [{ code: 'SYSTEM_ADMIN' }] }));
    return Promise.resolve(json({ matchingTotal: 1, employees: [{ ...employee, active: true, employmentStatus: 'ACTIVE' }] }));
  });
  vi.stubGlobal('fetch', fetcher); render(<Employees />); const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Natalie Evans' }));
  await user.click(await screen.findByRole('button', { name: 'Manage Account' }));
  expect(screen.getByRole('option', { name: 'Deactivate Account Access' })).toBeVisible();
  expect(screen.queryByRole('option', { name: 'Suspend Employment' })).not.toBeInTheDocument();
});

const catalog = [
  { id: 'management', name: 'Management', departmentCode: 'MANAGEMENT', jobs: [{ code: 'SYSTEM_ADMIN', name: 'System Administrator' }, { code: 'ORG_ADMIN', name: 'Organization Administrator' }] },
  { id: 'hr', name: 'People Operations', departmentCode: 'HUMAN_RESOURCES', jobs: [{ code: 'HR_MANAGER', name: 'HR Manager' }, { code: 'HR_GENERALIST', name: 'HR Generalist' }] },
  { id: 'cyber', name: 'Cybersecurity', departmentCode: 'CYBERSECURITY', jobs: [{ code: 'CYBERSECURITY_MANAGER', name: 'Cybersecurity Manager' }, { code: 'CYBERSECURITY_ANALYST', name: 'Cybersecurity Specialist' }] },
  { id: 'audit', name: 'Auditing', departmentCode: 'AUDITING', jobs: [{ code: 'AUDITING_MANAGER', name: 'Auditing Manager' }, { code: 'AUDITOR', name: 'Auditor' }] },
  { id: 'pm', name: 'Project Management', departmentCode: 'PROJECT_MANAGEMENT', jobs: [{ code: 'PROJECT_MANAGER', name: 'Project Manager' }, { code: 'PROJECT_MANAGEMENT_ASSISTANT', name: 'Project Management Assistant' }, { code: 'TEAM_LEAD', name: 'Team Lead' }, { code: 'MEMBER', name: 'Team Member' }, { code: 'VIEWER', name: 'Viewer' }] },
  { id: 'pad', name: 'Project Assurance & Delivery (PAD)', departmentCode: 'PROJECT_ASSURANCE_DELIVERY', jobs: [{ code: 'PAD_MANAGER', name: 'PAD Manager' }, { code: 'PAD_TEAM_LEAD', name: 'PAD Team Lead' }, { code: 'PAD_TEAM_MEMBER', name: 'PAD Team Member' }] },
];
const poolEmployee: Employee = { ...employee, departmentId: null, departmentName: null, supervisorUserId: null, jobCode: null, employmentStatus: 'ACTIVE' };
function assignmentFetcher() {
  return vi.fn().mockImplementation((path: string) => Promise.resolve(path.endsWith('/official-options') ? json({ departments: catalog, supervisors: [] }) : path.endsWith('/csrf') ? json({ headerName: 'X-CSRF-TOKEN', token: 'fixture' }) : path.endsWith('/security-departmental-position') || path.endsWith('/departmental-position') ? json({ code: 'GRANTED' }) : new Response(null, { status: 204 })));
}
it('shows six real departments to personnel staff and saves department alone before a job', async () => {
  const saved = vi.fn(); const fetcher = assignmentFetcher(); vi.stubGlobal('fetch', fetcher);
  render(<EditEmployee employee={poolEmployee} canAppoint={false} systemAdmin={false} appointmentSaved={saved} cancel={vi.fn()} saved={vi.fn()} />);
  const user = userEvent.setup(); const department = await screen.findByLabelText('Department');
  expect(within(department).getAllByRole('option')).toHaveLength(7);
  expect(screen.queryByLabelText('Job Position')).not.toBeInTheDocument();
  await user.selectOptions(department, 'hr');
  expect(screen.getByLabelText('Job Position')).toBeDisabled();
  expect(screen.getByRole('option', { name: 'HR Manager' })).toBeInTheDocument();
  expect(screen.queryByRole('option', { name: 'Cybersecurity Manager' })).not.toBeInTheDocument();
  await user.type(screen.getByLabelText('Change Reason'), 'Authorized department assignment');
  await user.click(screen.getByLabelText('Confirm Assignment Change'));
  await user.click(screen.getByRole('button', { name: 'Save Department' }));
  await waitFor(() => expect(saved).toHaveBeenCalled());
  const call = fetcher.mock.calls.find(([path]) => path === '/api/employees/one/department');
  expect(JSON.parse(String(call?.[1].body))).toEqual({ version: 0, departmentId: 'hr', reason: 'Authorized department assignment' });
  expect(fetcher.mock.calls.some(([path]) => String(path).endsWith('/job') || String(path).endsWith('/departmental-position'))).toBe(false);
});
it.each([{ department: 'audit', code: 'AUDITING_MANAGER', label: 'Auditing Manager', hidden: 'Cybersecurity Manager' }, { department: 'cyber', code: 'CYBERSECURITY_ANALYST', label: 'Cybersecurity Specialist', hidden: 'Auditing Manager' }])('submits the protected $code only after department assignment', async ({ department, code, label, hidden }) => {
  const saved = vi.fn(); const fetcher = assignmentFetcher(); vi.stubGlobal('fetch', fetcher);
  render(<EditEmployee employee={{ ...poolEmployee, departmentId: department, version: 1 }} canAppoint={false} systemAdmin appointmentSaved={saved} cancel={vi.fn()} saved={vi.fn()} />);
  const user = userEvent.setup(); const job = await screen.findByLabelText('Job Position');
  expect(screen.getByRole('option', { name: label })).toBeInTheDocument();
  expect(screen.queryByRole('option', { name: hidden })).not.toBeInTheDocument();
  await user.selectOptions(job, code);
  await user.type(screen.getByLabelText('Change Reason'), 'Fixture job assignment');
  await user.click(screen.getByLabelText('Confirm Assignment Change'));
  await user.click(screen.getByRole('button', { name: 'Save Job Position' }));
  await waitFor(() => expect(saved).toHaveBeenCalled());
  const call = fetcher.mock.calls.find(([path]) => path === '/api/employees/one/security-departmental-position');
  expect(JSON.parse(String(call?.[1].body))).toMatchObject({ position: code, version: 1 });
  expect(fetcher.mock.calls.some(([path]) => String(path).endsWith('/department'))).toBe(false);
});
it('uses the canonical operational job command and permits Viewer', async () => {
  const saved = vi.fn(); const fetcher = assignmentFetcher(); vi.stubGlobal('fetch', fetcher);
  render(<EditEmployee employee={{ ...poolEmployee, departmentId: 'pm', version: 2 }} canAppoint systemAdmin={false} appointmentSaved={saved} cancel={vi.fn()} saved={vi.fn()} />);
  const user = userEvent.setup(); await user.selectOptions(await screen.findByLabelText('Job Position'), 'VIEWER');
  await user.type(screen.getByLabelText('Change Reason'), 'Read-only appointment'); await user.click(screen.getByLabelText('Confirm Assignment Change'));
  await user.click(screen.getByRole('button', { name: 'Save Job Position' })); await waitFor(() => expect(saved).toHaveBeenCalled());
  const call = fetcher.mock.calls.find(([path]) => path === '/api/employees/one/job');
  expect(JSON.parse(String(call?.[1].body))).toEqual({ version: 2, jobCode: 'VIEWER', reason: 'Read-only appointment' });
});
it('removes a job without transferring the department', async () => {
  const saved = vi.fn(); const fetcher = assignmentFetcher(); vi.stubGlobal('fetch', fetcher);
  render(<EditEmployee employee={{ ...poolEmployee, departmentId: 'pm', jobCode: 'TEAM_LEAD', version: 4 }} canAppoint systemAdmin={false} appointmentSaved={saved} cancel={vi.fn()} saved={vi.fn()} />);
  const user = userEvent.setup(); expect(await screen.findByLabelText('Department')).toBeDisabled();
  await user.selectOptions(screen.getByLabelText('Job Position'), ''); await user.type(screen.getByLabelText('Change Reason'), 'End position');
  await user.click(screen.getByLabelText('Confirm Assignment Change')); await user.click(screen.getByRole('button', { name: 'Save Job Position' }));
  await waitFor(() => expect(saved).toHaveBeenCalledWith('Job position removed. Department retained.'));
  expect(JSON.parse(String(fetcher.mock.calls.find(([path]) => path === '/api/employees/one/job')?.[1].body))).toEqual({ version: 4, jobCode: 'NONE', reason: 'End position' });
});
it('filters General and Department pools independently of pagination and excludes appointed or separated records', async () => {
  const people = [poolEmployee, { ...poolEmployee, userId: 'two', firstName: 'Department', departmentId: 'pm' }, { ...poolEmployee, userId: 'three', firstName: 'Assigned', departmentId: 'pm', jobCode: 'MEMBER' }, { ...poolEmployee, userId: 'four', firstName: 'Separated', employmentStatus: 'SEPARATED' }];
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(path.endsWith('/official-options') ? json({ departments: catalog, supervisors: [] }) : path.includes('/api/employees?') ? json({ matchingTotal: 4, employees: new URL(path, 'https://epms.invalid').searchParams.get('offset') === '2' ? people.slice(2) : people.slice(0,2) }) : json({})));
  vi.stubGlobal('fetch', fetcher); render(<Employees />); const user = userEvent.setup();
  await user.selectOptions(await screen.findByLabelText('Employee Group'), 'general');
  await screen.findByRole('heading', { name: 'Unassigned Employees' });
  expect(await screen.findByRole('button', { name: 'Natalie Evans' })).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Department Evans' })).not.toBeInTheDocument();
  await screen.findByRole('option', { name: 'Project Management — Awaiting Job Assignment' });
  await user.selectOptions(screen.getByLabelText('Employee Group'), 'pm');
  expect(await screen.findByRole('button', { name: 'Department Evans' })).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Assigned Evans' })).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([path]) => String(path).includes('offset=2'))).toBe(true);
});
it('requests archive records separately and exposes no edit controls', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(path.includes('/archive?') ? json({ matchingTotal: 1, employees: [{ ...employee, archived: true, active: false, employmentStatus: 'SEPARATED' }] }) : json({ matchingTotal: 0, employees: [] })));
  vi.stubGlobal('fetch', fetcher); render(<Employees />);
  const user = userEvent.setup();
  await user.click(screen.getByRole('button', { name: 'Employee Archive' }));
  await user.click(await screen.findByRole('button', { name: 'Natalie Evans' }));
  expect(screen.queryByRole('button', { name: 'Edit Employee Information' })).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([path]) => path.includes('/archive?'))).toBe(true);
});

it('does not retry a stale department assignment or claim success', async () => {
  const saved = vi.fn(); const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(path.endsWith('/official-options') ? json({ departments: catalog, supervisors: [] }) : path.endsWith('/csrf') ? json({ headerName: 'X-CSRF-TOKEN', token: 'fixture' }) : new Response(null, { status: 409 })));
  vi.stubGlobal('fetch', fetcher);
  render(<EditEmployee employee={poolEmployee} canAppoint systemAdmin={false} appointmentSaved={saved} cancel={vi.fn()} saved={vi.fn()} />);
  const user = userEvent.setup(); await user.selectOptions(await screen.findByLabelText('Department'), 'pm');
  await user.type(screen.getByLabelText('Change Reason'), 'Department assignment'); await user.click(screen.getByLabelText('Confirm Assignment Change'));
  await user.click(screen.getByRole('button', { name: 'Save Department' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('reload the employee');
  expect(screen.getByRole('button', { name: 'Save Department' })).toBeDisabled(); expect(saved).not.toHaveBeenCalled();
  expect(fetcher.mock.calls.filter(([path]) => String(path).endsWith('/department'))).toHaveLength(1);
});

it('shows Auditing jobs as readable choices without permitting personnel-only appointments', async () => {
  const fetcher = assignmentFetcher(); vi.stubGlobal('fetch', fetcher);
  render(<EditEmployee employee={{ ...poolEmployee, departmentId: 'audit', version: 1 }} canAppoint={false} systemAdmin={false} appointmentSaved={vi.fn()} cancel={vi.fn()} saved={vi.fn()} />);
  const job = await screen.findByLabelText('Job Position');
  expect(job).toBeDisabled();
  expect(await screen.findByText('Available Job Positions')).toBeVisible();
  expect(screen.getByText('Auditing Manager', { selector: 'li' })).toBeVisible();
  expect(screen.getByText('Auditor', { selector: 'li' })).toBeVisible();
  expect(screen.queryByText('Cybersecurity Manager', { selector: 'li' })).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Save Job Position' })).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([path]) => String(path).endsWith('/job') || String(path).endsWith('/security-departmental-position'))).toBe(false);
});

it('combines department and account status in server directory filters', async () => {
  const fetcher=vi.fn(async (path:string)=>path.includes('official-options') ? json({departments:[{id:'cyber',name:'Cybersecurity'}],supervisors:[]}) : json({matchingTotal:0,employees:[]}));
  vi.stubGlobal('fetch',fetcher);
  render(<Employees />);
  const user=userEvent.setup();
  await screen.findByRole('option',{name:'Cybersecurity'});
  await user.selectOptions(screen.getByLabelText('Department'),'cyber');
  await user.selectOptions(await screen.findByLabelText('Account Status'),'INACTIVE');
  await waitFor(()=>expect(fetcher.mock.calls.some(([path])=>path.includes('/filtered?')&&path.includes('department=cyber')&&path.includes('account=INACTIVE'))).toBe(true));
});

it.each([
  ['without-department','NoDept Evans','Assigned Evans'],
  ['awaiting-job','NoJob Evans','Assigned Evans'],
  ['active-employees','Assigned Evans','Suspended Evans'],
  ['suspended-employees','Suspended Evans','Assigned Evans'],
])('opens the matching protected workforce group %s',async (group,visible,hidden)=>{
  const employees=[
    {...employee,userId:'n',firstName:'NoDept',departmentId:null,jobCode:'SYSTEM_ADMIN',employmentStatus:'ACTIVE'},
    {...employee,userId:'j',firstName:'NoJob',departmentId:'dept',jobCode:null,employmentStatus:'ACTIVE'},
    {...employee,userId:'a',firstName:'Assigned',departmentId:'dept',jobCode:'MEMBER',employmentStatus:'ACTIVE'},
    {...employee,userId:'s',firstName:'Suspended',departmentId:'dept',jobCode:'MEMBER',employmentStatus:'SUSPENDED'},
  ];
  const fetcher=vi.fn(async (path:string)=>path.includes('/filtered?')
    ? json({matchingTotal:4,employees}) : json({},403));
  vi.stubGlobal('fetch',fetcher);
  render(<Employees initialPool={group}/>);
  expect(await screen.findByRole('button',{name:visible})).toBeVisible();
  expect(screen.queryByRole('button',{name:hidden})).toBeNull();
  expect(screen.getByLabelText('Employee Group')).toHaveValue(group);
  expect(fetcher.mock.calls.some(([path])=>path.includes('/filtered?'))).toBe(true);
});
