import { fireEvent, render, screen, within, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { EmployeeCorrections, EmployeeIdentity } from './EmployeeIdentity';
import { EmployeeFields, EditEmployee } from './Employees';
import type { Employee } from '../api/employees';
import { Departments } from './PersonnelPanels';

const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), { status, headers: { 'Content-Type': 'application/json' } });
const identity = { version: 3, middleName: 'Marie', dateOfBirth: '1990-01-02', photo: null };
const csrf = { headerName: 'X-CSRF-TOKEN', token: 'fixture' };
const unassignedEmployee: Employee = {
  userId: 'one', firstName: 'Natalie', lastName: 'Evans', email: 'natalie@example.invalid',
  employeeNumber: null, departmentId: null, departmentName: null,
  supervisorUserId: null, supervisorName: null, active: true, archived: false, version: 3, roles: [],
};

it('displays HR departmental position rather than a manually assigned security role', () => {
  const employee: Employee = { ...unassignedEmployee, departmentId: 'hr', departmentName: 'Human Resources', hrEnabled: true, departmentalPosition: 'HR_GENERALIST' };
  const view = render(<EmployeeFields employee={employee} />);
  expect(screen.getByText('HR Generalist')).toBeVisible();
  expect(screen.queryByText('Human Resources Role')).not.toBeInTheDocument();
  expect(screen.getAllByText('Active').every(item => item.getAttribute('data-positive') === 'true')).toBe(true);
  view.rerender(<EmployeeFields employee={{ ...employee, active: false, hrEnabled: false }} />);
  expect(screen.getAllByText('Inactive').every(item => item.getAttribute('data-positive') === 'false')).toBe(true);
});

it('assigns HR using the protected appointment command after department selection was saved', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(path.includes('/csrf') ? json(csrf) : path.endsWith('/official-options') ? json({ departments: [{ id: 'hr', name: 'Human Resources', departmentCode: 'HUMAN_RESOURCES', jobs: [{ code: 'HR_MANAGER', name: 'HR Manager' }, { code: 'HR_GENERALIST', name: 'HR Generalist' }] }], supervisors: [] }) : json({ code: 'GRANTED' })));
  vi.stubGlobal('fetch', fetcher);
  const saved = vi.fn();
  render(<EditEmployee employee={{ ...unassignedEmployee, departmentId: 'hr', jobCode: null, employmentStatus: 'ACTIVE' }} canAppoint systemAdmin={false} appointmentSaved={saved} cancel={vi.fn()} saved={vi.fn()} />);
  const user = userEvent.setup();
  expect(screen.queryByRole('option', { name: 'Cybersecurity Manager' })).not.toBeInTheDocument();
  await user.selectOptions(await screen.findByLabelText('Job Position'), 'HR_MANAGER');
  await user.type(screen.getByLabelText('Change Reason'), 'Authorized appointment');
  await user.click(screen.getByLabelText('Confirm Assignment Change'));
  await user.click(screen.getByRole('button', { name: 'Save Job Position' }));
  await waitFor(() => expect(saved).toHaveBeenCalledWith('Job position assigned successfully.'));
  const post = fetcher.mock.calls.find(([path]) => String(path).endsWith('/departmental-position'));
  expect(post?.[0]).toBe('/api/employees/one/departmental-position');
  expect(fetcher.mock.calls.some(([path]) => String(path).includes('/api/security/role-assignments'))).toBe(false);
});

it('shows the department editor inside the spaced section', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValue(json([{ id: 'dept', name: 'Engineering', description: null, active: true, version: 1 }])));
  const user = userEvent.setup(); render(<Departments />);
  await user.click(screen.getByRole('button', { name: 'Manage Departments' }));
  await user.click(await screen.findByRole('button', { name: 'Edit Department' }));
  expect(screen.getByLabelText('Department Name').closest('form')).toHaveClass('personnel-section');
  expect(screen.queryByRole('button', { name: 'Add Department' })).not.toBeInTheDocument();
  expect(screen.queryByLabelText('Active Department')).not.toBeInTheDocument();
});

it('allows management to edit legal identity fields with version and reason', async () => {
  const fetcher = vi.fn().mockImplementation((path: string, init?: RequestInit) => Promise.resolve(
    path.includes('/csrf') ? json(csrf) : init?.method === 'POST' ? new Response(null, { status: 204 }) : json(identity)));
  vi.stubGlobal('fetch', fetcher); const user = userEvent.setup(); render(<EmployeeIdentity id="one" management />);
  expect(await screen.findByText('Marie')).toBeVisible();
  await user.click(screen.getByRole('button', { name: 'Edit Identity Information' }));
  await user.clear(screen.getByLabelText('Middle Name')); await user.type(screen.getByLabelText('Middle Name'), 'Ann');
  await user.type(screen.getByLabelText('Identity Change Reason'), 'Correct official record');
  await user.click(screen.getByRole('button', { name: 'Save Identity Information' }));
  expect(await screen.findByText('Identity information saved successfully.')).toBeVisible();
  const post = fetcher.mock.calls.find(([path, init]) => String(path).endsWith('/identity') && init?.method === 'POST');
  expect(JSON.parse(String(post?.[1]?.body))).toEqual({ version: 3, middleName: 'Ann', dateOfBirth: '1990-01-02', reason: 'Correct official record' });
  expect(screen.queryByLabelText('Middle Name')).not.toBeInTheDocument();
});

it('keeps own legal identity read-only but permits bounded photo upload', async () => {
  const fetcher = vi.fn().mockImplementation((path: string, init?: RequestInit) => Promise.resolve(
    path.includes('/csrf') ? json(csrf) : init?.method === 'POST' ? new Response(null, { status: 204 }) : json(identity)));
  vi.stubGlobal('fetch', fetcher); const user = userEvent.setup(); render(<EmployeeIdentity id="one" management={false} />);
  expect(await screen.findByText('Marie')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Edit Identity Information' })).not.toBeInTheDocument();
  await user.click(screen.getByRole('button', { name: 'Add Photograph' }));
  const input = screen.getByLabelText<HTMLInputElement>('Profile Photograph');
  const form = input.closest('form');
  if (!form) throw new Error('Photograph form missing');
  // jsdom's native validity check does not see user-event's simulated FileList.
  // Exercise the actual submit handler, including its explicit missing-file check.
  fireEvent.submit(form);
  expect(await screen.findByText('Select a supported photograph no larger than 25 MB.')).toBeVisible();
  expect(fetcher.mock.calls.some(([path]) => String(path).endsWith('/photo'))).toBe(false);
  const selected = new File(['fixture'], 'photo.png', { type: 'image/png' });
  await user.upload(input, selected);
  expect(input.files?.[0]).toBe(selected);
  fireEvent.submit(form);
  expect(await screen.findByText('Profile photograph saved successfully.')).toBeVisible();
  const post = fetcher.mock.calls.find(([path]) => String(path).endsWith('/photo'));
  const body = post?.[1]?.body as FormData;
  expect(body.get('version')).toBe('3');
  expect(body.get('remove')).toBe('false');
  const uploaded = body.get('photo');
  expect(uploaded).toBeInstanceOf(File);
  expect(uploaded).toMatchObject({ name: 'photo.png', type: 'image/png', size: selected.size });
  expect(new Headers(post?.[1]?.headers).get('X-CSRF-TOKEN')).toBe('fixture');
  expect(new Headers(post?.[1]?.headers).has('Content-Type')).toBe(false);
});

it('lets an employee submit a correction but not review it', async () => {
  const fetcher = vi.fn().mockImplementation((path: string, init?: RequestInit) => Promise.resolve(
    path.includes('/csrf') ? json(csrf) : init?.method === 'POST' ? new Response(null, { status: 204 }) : json({ total: 0, requests: [] })));
  vi.stubGlobal('fetch', fetcher); const user = userEvent.setup(); render(<EmployeeCorrections id="one" />);
  expect(fetcher).not.toHaveBeenCalled();
  await user.click(screen.getByRole('button', { name: 'View Correction Requests' }));
  await user.click(screen.getByRole('button', { name: 'Request Information Correction' }));
  await user.selectOptions(screen.getByLabelText('Information to Correct'), 'jobTitle');
  await user.type(screen.getByLabelText('Requested Correction'), 'Engineer');
  await user.type(screen.getByLabelText('Correction Reason'), 'Position changed');
  await user.click(screen.getByRole('button', { name: 'Submit Correction Request' }));
  expect(await screen.findByText('Correction request submitted successfully.')).toBeVisible();
  const post = fetcher.mock.calls.find(([path, init]) => String(path).endsWith('/corrections') && init?.method === 'POST');
  expect(JSON.parse(String(post?.[1]?.body))).toEqual({ field: 'jobTitle', requestedValue: 'Engineer', reason: 'Position changed' });
  expect(screen.queryByRole('button', { name: 'Review Correction' })).not.toBeInTheDocument();
});

it('allows management to decline with reason and no official edit', async () => {
  const data = { total: 1, requests: [{ requestId: 'request-one', field: 'jobTitle', requestedValue: 'Engineer', hasSnapshot: true, originalValue: 'Team Member', currentValue: 'Team Member', reason: 'Fixture', createdAt: '2026-12-13T12:00:00Z', status: 'PENDING', reviewReason: null, reviewedAt: null }] };
  const fetcher = vi.fn().mockImplementation((path: string, init?: RequestInit) => Promise.resolve(
    path.includes('/csrf') ? json(csrf) : init?.method === 'POST' ? new Response(null, { status: 204 }) : json(data)));
  vi.stubGlobal('fetch', fetcher); const user = userEvent.setup(); render(<EmployeeCorrections id="one" management />);
  await user.click(screen.getByRole('button', { name: 'View Correction Requests' }));
  await user.click(await screen.findByRole('button', { name: 'Review Correction' }));
  const form = screen.getByLabelText('Review Reason').closest('form');
  if (!form) throw new Error('Review form missing');
  expect(within(form).getByRole('button', { name: 'Approve and Apply Correction' })).toBeDisabled();
  expect(within(form).getByText(/separate authorized assignment workflow/)).toBeVisible();
  await user.type(within(form).getByLabelText('Review Reason'), 'Not verified');
  await user.click(within(form).getByRole('button', { name: 'Decline' }));
  expect(await screen.findByText('Correction declined.')).toBeVisible();
  const post = fetcher.mock.calls.find(([path, init]) => String(path).endsWith('/corrections/request-one') && init?.method === 'POST');
  expect(JSON.parse(String(post?.[1]?.body))).toEqual({ decision: 'DECLINED', reason: 'Not verified' });
  expect(screen.queryByRole('button', { name: 'Request Information Correction' })).not.toBeInTheDocument();
});

it('shows an explicit approve-and-apply action with original and current values', async () => {
  const data = { total: 1, requests: [{ requestId: 'name-request', field: 'lastName', requestedValue: 'Evans-Smith',
    originalValue: 'Evans', currentValue: 'Evans', hasSnapshot: true, reason: 'Legal correction',
    createdAt: '2026-12-14T12:00:00Z', status: 'PENDING', reviewReason: null, reviewedAt: null }] };
  const fetcher = vi.fn().mockImplementation((path: string, init?: RequestInit) => Promise.resolve(
    path.includes('/csrf') ? json(csrf) : init?.method === 'POST' ? new Response(null, { status: 204 }) : json(data)));
  vi.stubGlobal('fetch', fetcher); const user = userEvent.setup(); render(<EmployeeCorrections id="one" management />);
  await user.click(screen.getByRole('button', { name: 'View Correction Requests' }));
  await user.click(await screen.findByRole('button', { name: 'Review Correction' }));
  expect(screen.getByText('Current Value')).toBeVisible();
  await user.type(screen.getByLabelText('Review Reason'), 'Verified legal name');
  await user.click(screen.getByRole('button', { name: 'Approve and Apply Correction' }));
  expect(await screen.findByText('Correction approved and applied.')).toBeVisible();
  const post = fetcher.mock.calls.find(([path, init]) => String(path).endsWith('/corrections/name-request') && init?.method === 'POST');
  expect(JSON.parse(String(post?.[1]?.body))).toEqual({ decision: 'APPROVED', reason: 'Verified legal name' });
});

it('acknowledges a viewed decision only when the employee closes its section', async () => {
  const data = { total: 1, requests: [{ requestId: 'own-request', field: 'lastName', requestedValue: 'Evans-Smith',
    originalValue: 'Evans', currentValue: 'Evans-Smith', hasSnapshot: true, reason: 'Legal correction',
    createdAt: '2026-12-14T12:00:00Z', status: 'APPROVED', reviewReason: 'Verified', reviewedAt: null }] };
  const fetcher = vi.fn().mockImplementation((path: string, init?: RequestInit) => Promise.resolve(
    path.includes('/csrf') ? json(csrf) : init?.method === 'POST' ? new Response(null, { status: 204 }) : json(data)));
  vi.stubGlobal('fetch', fetcher); const user = userEvent.setup(); render(<EmployeeCorrections id="owner-receipt" />);
  await user.click(screen.getByRole('button', { name: 'View Correction Requests' }));
  expect(await screen.findByText('Approved')).toBeVisible();
  expect(fetcher.mock.calls.some(([path]) => String(path).endsWith('/acknowledge'))).toBe(false);
  await user.click(screen.getByRole('button', { name: 'Close Correction Requests' }));
  await vi.waitFor(() => expect(fetcher.mock.calls.some(([path]) => String(path).endsWith('/own-request/acknowledge'))).toBe(true));
});
