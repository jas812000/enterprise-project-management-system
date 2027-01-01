import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { StakeholderAssignments, StakeholderDashboard } from './Stakeholders';

const project = 'alpha';
const path = '/api/stakeholders/project/' + project + '/assignments';
const candidate = { id: 'external', name: 'Agency Representative', agency: 'Receiving Agency', eligible: true };
const json = (value: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(value), { status }));
function show(allowed = true) {
  let assigned = false;
  const fetcher = vi.fn((url: string, init?: RequestInit) => {
    if (url === '/api/auth/csrf') return json({ headerName: 'X-CSRF-TOKEN', parameterName: '_csrf', token: 'fixture' });
    if (url === path + '/external' && init?.method === 'PUT') {
      if (!allowed) return json({}, 403);
      assigned = (JSON.parse(String(init.body)) as { enabled: boolean }).enabled;
      return json({});
    }
    const search = new URL(url, 'https://fixture.invalid').searchParams.get('query');
    const viewers = search || assigned ? [{ ...candidate, assigned, active: assigned }] : [];
    return json({ total: viewers.length, viewers });
  });
  vi.stubGlobal('fetch', fetcher);
  render(<StakeholderAssignments id={project} />);
  return fetcher;
}
async function select() {
  const user = userEvent.setup();
  await screen.findByText('No Stakeholders assigned.');
  await user.type(screen.getByLabelText('Search Stakeholders'), 'Agency');
  await user.click(screen.getByRole('button', { name: 'Search' }));
  await user.click(await screen.findByRole('button', { name: 'Assign Stakeholder' }));
  return user;
}

it('assigns and subsequently revokes a Stakeholder with a reason, refreshing only the assigned list', async () => {
  const fetcher = show();
  const user = await select();
  const confirm = screen.getByRole('button', { name: 'Confirm Assignment' });
  expect(confirm).toBeDisabled();
  await user.type(screen.getByLabelText('Reason'), 'Fixture grant');
  await user.click(confirm);
  expect(await screen.findByRole('heading', { name: 'Assigned Stakeholders (1)' })).toBeVisible();
  expect(screen.getByLabelText('Search Stakeholders')).toHaveValue('');
  expect(screen.queryByRole('heading', { name: 'Search Results' })).not.toBeInTheDocument();
  await user.click(screen.getByRole('button', { name: 'Revoke Stakeholder' }));
  await user.type(screen.getByLabelText('Reason'), 'Fixture withdrawal');
  await user.click(screen.getByRole('button', { name: 'Confirm Revocation' }));
  expect(await screen.findByText('No Stakeholders assigned.')).toBeVisible();
  expect(fetcher.mock.calls.filter(([url, init]) => url === path + '/external' && init?.method === 'PUT').map(([,init]) => JSON.parse(String(init?.body)))).toEqual([
    { enabled: true, reason: 'Fixture grant' }, { enabled: false, reason: 'Fixture withdrawal' },
  ]);
});

it('does not display a confirmed grant after the server denies the Stakeholder assignment', async () => {
  show(false);
  const user = await select();
  await user.type(screen.getByLabelText('Reason'), 'Denied fixture grant');
  await user.click(screen.getByRole('button', { name: 'Confirm Assignment' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('Stakeholder assignment could not be changed');
  expect(screen.getByText('No Stakeholders assigned.')).toBeVisible();
});

it('removes previously visible aggregate progress after a revoked Stakeholder refresh', async () => {
  const fetcher = vi.fn()
    .mockImplementationOnce(() => json({ total: 1, statusCounts: { IN_PROGRESS: 1 }, projects: [{ projectId: project, name: 'Project Alpha', status: 'IN_PROGRESS', taskCompletion: 20 }] }))
    .mockImplementationOnce(() => json({ total: 0, statusCounts: {}, projects: [] }));
  vi.stubGlobal('fetch', fetcher);
  render(<StakeholderDashboard />);
  expect(await screen.findByRole('heading', { name: 'Project Alpha' })).toBeVisible();
  await userEvent.click(screen.getByRole('button', { name: 'Refresh Dashboard' }));
  expect(await screen.findByText('No projects assigned.')).toBeVisible();
  expect(screen.queryByRole('heading', { name: 'Project Alpha' })).not.toBeInTheDocument();
  await waitFor(() => expect(fetcher).toHaveBeenCalledTimes(2));
});
