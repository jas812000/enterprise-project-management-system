import { render, screen, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { TeamNotifications } from './TeamNotifications';

it('displays five notices per page and does not offer an empty next page', async () => {
  const records = Array.from({ length: 6 }, (_, index) => ({ notificationId: `n${index}`, kind: 'MEMBER_JOIN', severity: 'INFO', teamName: `Team ${index + 1}`, subjectName: 'Fixture', occurredAt: '2026-12-14T08:00:00Z', readAt: null, acknowledgedAt: null }));
  vi.stubGlobal('fetch', vi.fn().mockImplementation((path: string) => Promise.resolve(new Response(JSON.stringify(path.includes('offset=5') ? records.slice(5) : records), { status: 200, headers: { 'Content-Type': 'application/json' } }))));
  render(<TeamNotifications />); const user = userEvent.setup();
  const region = await screen.findByRole('region', { name: 'Personal Team notifications' });
  expect(await within(region).findAllByText('New Team Member')).toHaveLength(5);
  expect(within(region).getByRole('button', { name: 'Previous' })).toBeDisabled();
  await user.click(within(region).getByRole('button', { name: 'Next' }));
  expect(await within(region).findAllByText('New Team Member')).toHaveLength(1);
  expect(within(region).getByRole('button', { name: 'Next' })).toBeDisabled();
  expect(within(region).getByRole('button', { name: 'Previous' })).toBeEnabled();
});

it('uses matching personal notification panel width and treats unavailable Team scope as informational', async () => {
  vi.stubGlobal('fetch', vi.fn().mockImplementation(() => Promise.resolve(new Response(null, { status: 403 }))));
  render(<TeamNotifications personal />);
  const region = await screen.findByRole('region', { name: 'Personal Team notifications' });
  expect(region).toHaveClass('panel', 'personnel-section');
  expect(region).not.toHaveClass('team-panel');
  expect(await within(region).findByText('Team notifications are not available for your current assignment.')).toBeVisible();
  expect(within(region).queryByRole('alert')).not.toBeInTheDocument();
});


it('distinguishes critical Team notification receipt from issue resolution', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response(JSON.stringify([{ notificationId: 'critical', kind: 'NO_ELIGIBLE_SUCCESSOR', severity: 'CRITICAL', teamName: 'Development Alpha', occurredAt: '2026-12-14T08:00:00Z', readAt: null, acknowledgedAt: null }]), { status: 200 })));
  render(<TeamNotifications />);
  expect(await screen.findByText('No Eligible Team Lead Successor')).toBeVisible();
  expect(screen.getByText(/Critical — review required/)).toBeVisible();
  expect(screen.getByText(/does not resolve the underlying Team issue/)).toBeVisible();
});
