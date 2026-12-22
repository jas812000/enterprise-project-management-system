import { render, screen } from '@testing-library/react';
import { MemoryRouter } from 'react-router';
import { expect, it, vi } from 'vitest';
import { NotificationBell } from './EmployeeNotifications';
import { ActionNotifications } from './ActionNotifications';
import userEvent from '@testing-library/user-event';

it('counts protected employee notifications without opening or acknowledging requests', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(new Response(JSON.stringify(path.endsWith('/unread') ? { unread: 2 } : { total: path.includes('critical-notifications') ? 0 : path.includes('action-inbox') ? 1 : 2, items: [] }), { status: 200 })));
  vi.stubGlobal('fetch', fetcher);
  render(<MemoryRouter><NotificationBell owner="reviewer" /></MemoryRouter>);
  expect(await screen.findByRole('link', { name: /5 notices requiring attention/ })).toHaveAttribute('href', '/notifications');
  expect(fetcher.mock.calls.some(([url]) => String(url).includes('/acknowledge'))).toBe(false);
});

it('keeps the email verification action available and never acknowledges it as an informational notice', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(new Response(JSON.stringify(path.endsWith('/me/work-email') ? { requestId: 'mail', requestedEmail: 'fixture@example.invalid', expiresAt: '2027-01-01T00:00:00Z' } : { total: 1, items: [{ eventId: 'mail', kind: 'EMAIL_VERIFY', subject: 'Your account', occurredAt: '2026-01-01T00:00:00Z', actionRequired: true }] }))));
  vi.stubGlobal('fetch', fetcher);
  render(<ActionNotifications owner="employee" restricted />);
  expect(await screen.findByText('Work Email Verification Required')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Acknowledge' })).not.toBeInTheDocument();
  await userEvent.setup().click(screen.getByRole('button', { name: 'Verify Work Email' }));
  expect(await screen.findByLabelText('Verification Code')).toBeVisible();
  expect(fetcher.mock.calls.some(([url]) => String(url).includes('/acknowledge'))).toBe(false);
});
