import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { MemoryRouter } from 'react-router';
import { EmploymentRequestsPage, EmploymentRequestQueue } from './EmploymentRequestQueue';
import { EmploymentAdministration } from './EmployeeAdministration';
import type { Employee } from '../api/employees';
const json = (value: unknown) => new Response(JSON.stringify(value), { status: 200 });
it('submits a generalist request without calling the direct employment command', async () => {
  const employee = { userId: 'employee', version: 3, active: true, employmentStatus: 'ACTIVE' } as Employee;
  const saved = vi.fn();
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(path === '/api/auth/csrf'
    ? json({ token: 'fixture', headerName: 'X-CSRF-TOKEN' }) : json({ code: 'REQUESTED' })));
  vi.stubGlobal('fetch', fetcher);
  render(<EmploymentAdministration requestOnly employee={employee} saved={saved} />);
  const user = userEvent.setup();
  await user.click(screen.getByRole('button', { name: 'Request Employment Change' }));
  await user.selectOptions(screen.getByLabelText('Employment Operation'), 'SUSPEND');
  await user.type(screen.getByLabelText('Employment Change Reason'), 'Fixture reason');
  await user.click(screen.getByLabelText('Confirm This Operation'));
  await user.click(screen.getByRole('button', { name: 'Submit Employment Request' }));
  await waitFor(() => expect(saved).toHaveBeenCalledWith('Employment request submitted for approval.'));
  expect(fetcher.mock.calls.some(([path]) => path === '/api/employees/employee/employment-requests')).toBe(true);
  expect(fetcher.mock.calls.some(([path]) => path === '/api/employees/employee/employment')).toBe(false);
});
it('shows a pending request without review controls for a generalist', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValue(json([{ requestId: 'r', targetName: 'Employee Example', requesterName: 'HR Example', operation: 'SUSPEND', emergency: false, reason: 'Fixture', canReview: false }])));
  render(<EmploymentRequestQueue saved={vi.fn()} />);
  await userEvent.click(screen.getByRole('button', { name: 'View Employment Requests' }));
  expect(await screen.findByText('Employee Example: Suspend Employment')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Submit Decision' })).not.toBeInTheDocument();
});

it('opens the dedicated requests queue without loading the employee directory', async () => {
  const fetcher=vi.fn(async()=>json([
    {requestId:'r',targetName:'Employee Example',requesterName:'HR Example',operation:'SUSPEND',reason:'Fixture',requestedAt:'2026-12-28T10:00:00Z',canReview:true},
    {requestId:'s',targetName:'Other Employee',requesterName:'HR Example',operation:'ACTIVATE',reason:'Fixture',requestedAt:'2026-12-27T10:00:00Z',canReview:false},
  ]));
  vi.stubGlobal('fetch',fetcher);
  render(<MemoryRouter initialEntries={['/employment-requests?scope=review']}><EmploymentRequestsPage/></MemoryRouter>);
  expect(await screen.findByText('Employee Example: Suspend Employment')).toBeVisible();
  expect(screen.queryByText('Other Employee: Reactivate Employment')).toBeNull();
  expect(screen.getByRole('button',{name:'Submit Decision'})).toBeVisible();
  expect(fetcher.mock.calls).toHaveLength(1);
});

it.each(['other','mine'])('opens the exact non-review request scope %s',async scope=>{
  vi.stubGlobal('fetch',vi.fn(async()=>json([
    {requestId:'r',targetName:'Review Target',requesterName:'HR Example',operation:'SUSPEND',reason:'Fixture',canReview:true},
    {requestId:'s',targetName:'Own Target',requesterName:'HR Example',operation:'ACTIVATE',reason:'Fixture',canReview:false},
  ])));
  render(<MemoryRouter initialEntries={['/employment-requests?scope='+scope]}><EmploymentRequestsPage/></MemoryRouter>);
  expect(await screen.findByText('Own Target: Reactivate Employment')).toBeVisible();
  expect(screen.getByRole('heading',{name:scope==='mine'?'My Pending Requests':'Other Visible Requests'})).toBeVisible();
  expect(screen.queryByText('Review Target: Suspend Employment')).toBeNull();
  expect(screen.queryByRole('button',{name:'Submit Decision'})).toBeNull();
});
it.each([['review','No employment requests awaiting your decision.'],['other','No other visible pending employment requests.'],['mine','No pending requests submitted by you.']])('shows the exact empty scope %s',async(scope,message)=>{
  vi.stubGlobal('fetch',vi.fn(async()=>json([])));
  render(<MemoryRouter initialEntries={['/employment-requests?scope='+scope]}><EmploymentRequestsPage/></MemoryRouter>);
  expect(await screen.findByText(message)).toBeVisible();
});
