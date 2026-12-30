import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { StakeholderAdministration, StakeholderAssignments, StakeholderDashboard } from './Stakeholders';

const json = (value: unknown) => Promise.resolve(new Response(JSON.stringify(value), { status: 200 }));

it('displays only aggregate external project progress', async () => {
  vi.stubGlobal('fetch', vi.fn(() => json({ total: 1, statusCounts: { IN_PROGRESS: 1 },
    projects: [{ projectId: 'alpha', name: 'Project Alpha', status: 'IN_PROGRESS', taskCompletion: 20 }] })));
  render(<StakeholderDashboard />);
  const project = await screen.findByRole('heading', { name: 'Project Alpha' });
  expect(project).toBeVisible();
  expect(project.closest('.stakeholder-dashboard')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Open Tasks' })).not.toBeInTheDocument();
});

it('clears stakeholder search and assignment confirmation on cancel', async () => {
  const candidate = { id: 'external', name: 'Agency Representative', agency: 'Receiving Agency',
    assigned: false, active: false, eligible: true };
  vi.stubGlobal('fetch', vi.fn((url: string) => json(url.includes('query=Agency')
    ? { total: 1, viewers: [candidate] } : { total: 0, viewers: [] })));
  const user = userEvent.setup();
  render(<StakeholderAssignments id="alpha" />);
  await screen.findByText('No Stakeholders assigned.');
  await user.type(screen.getByLabelText('Search Stakeholders'), 'Agency');
  await user.click(screen.getByRole('button', { name: /^Search$/ }));
  await user.click(await screen.findByRole('button', { name: 'Assign Stakeholder' }));
  await user.click(screen.getByRole('button', { name: 'Cancel' }));
  expect(screen.getByLabelText('Search Stakeholders')).toHaveValue('');
  expect(screen.queryByText('Search Results')).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Confirm Assignment' })).not.toBeInTheDocument();
});

it('filters the directory by organization and keeps actions in compact rows', async () => {
  const harbor = { id: 'casey', name: 'Casey Bennett', agency: 'Harbor Services Agency',
    email: 'casey@example.invalid', active: true, restricted: false, version: 0 };
  const summit = { ...harbor, id: 'alex', name: 'Alex Adams', agency: 'Summit Research Institute' };
  const fetcher = vi.fn((url: string) => json({ organizations: [harbor.agency, summit.agency],
    total: url.includes('organization=Harbor') ? 1 : 2,
    stakeholders: url.includes('organization=Harbor') ? [harbor] : [summit, harbor] }));
  vi.stubGlobal('fetch', fetcher);
  const user = userEvent.setup();
  render(<StakeholderAdministration />);
  const alexName = await screen.findByText('Alex Adams');
  expect(alexName.closest('.stakeholder-directory-row')).toBeVisible();
  expect(alexName.closest('.stakeholder-directory-panel')).toBeVisible();
  await user.selectOptions(screen.getByLabelText('Filter by Organization'), harbor.agency);
  expect(await screen.findByRole('heading', { name: 'Registered Stakeholders (1)' })).toBeVisible();
  expect(screen.queryByText('Alex Adams')).not.toBeInTheDocument();
  expect(screen.getByRole('button', { name: 'Deactivate' })).toBeVisible();
  expect(fetcher.mock.calls.some(([url]) => url.includes('organization=Harbor+Services+Agency'))).toBe(true);
  await user.click(screen.getByRole('button', { name: 'Add Stakeholder' }));
  expect(screen.getByLabelText('Organization Email')).toBeVisible();
});

it('shows assigned stakeholder count and keeps revoke with the assigned row', async () => {
  vi.stubGlobal('fetch', vi.fn(() => json({ total: 2, viewers: [{ id: 'casey', name: 'Casey Bennett',
    agency: 'Harbor Services Agency', assigned: true, active: true, eligible: true },
    { id: 'jordan', name: 'Jordan Ellis', agency: 'Harbor Services Agency',
      assigned: true, active: false, eligible: false }] })));
  render(<StakeholderAssignments id="alpha" />);
  expect(await screen.findByRole('heading', { name: 'Assigned Stakeholders (2)' })).toBeVisible();
  const assigned = screen.getByText('Assigned', { exact: true });
  const unavailable = screen.getByText('Access Unavailable', { exact: true });
  expect(assigned).toHaveAttribute('data-tone', 'success');
  expect(unavailable).toHaveAttribute('data-tone', 'danger');
  for (const status of [assigned, unavailable]) {
    const row = status.closest('.stakeholder-assignment-row');
    expect(row).toBeVisible();
    expect(row?.querySelector('button')).toHaveTextContent('Revoke Stakeholder');
  }
  expect(screen.getAllByText('Harbor Services Agency')).toHaveLength(2);
});
