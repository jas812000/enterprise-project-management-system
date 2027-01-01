import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router';
import { expect, it, vi } from 'vitest';
import { ProjectInbox } from './ProjectInbox';

const path = '/api/project-notifications';
const now = '2027-01-01T12:00:00Z';
const notice = { notificationId: 'notice', projectId: 'alpha', taskId: 'task', eventCode: 'TASK_RETURNED',
  severity: 'HIGH', deliveredAt: now, readAt: null, acknowledgedAt: null };
const json = (body: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(body), { status }));
function show(respond: (url: string, init?: RequestInit) => Promise<Response>) {
  const fetcher = vi.fn((url: string, init?: RequestInit) => url === '/api/auth/csrf'
    ? json({ headerName: 'X-CSRF-TOKEN', parameterName: '_csrf', token: 'fixture' }) : respond(url, init));
  vi.stubGlobal('fetch', fetcher);
  render(<MemoryRouter><ProjectInbox /></MemoryRouter>);
  return fetcher;
}

it('keeps notification read and acknowledgement separate and preserves the task link', async () => {
  let read = false, acknowledged = false;
  const fetcher = show((url, init) => {
    if (url.startsWith(path + '?')) return json([{ ...notice, readAt: read ? now : null, acknowledgedAt: acknowledged ? now : null }]);
    if (url === path + '/notice/read' && init?.method === 'POST') { read = true; return json({}); }
    if (url === path + '/notice/acknowledge' && init?.method === 'POST') { acknowledged = true; return json({}); }
    return json({}, 404);
  });
  const user = userEvent.setup();
  expect(await screen.findByRole('link', { name: 'Open Task' })).toHaveAttribute('href', '/projects/alpha?task=task');
  expect(fetcher.mock.calls.some(([,init]) => init?.method === 'POST')).toBe(false);
  await user.click(screen.getByRole('button', { name: 'Mark Read' }));
  await waitFor(() => expect(screen.queryByRole('button', { name: 'Mark Read' })).not.toBeInTheDocument());
  expect(await screen.findByRole('button', { name: 'Acknowledge' })).toBeEnabled();
  await user.click(screen.getByRole('button', { name: 'Acknowledge' }));
  expect(await screen.findByText('Acknowledged')).toBeVisible();
  expect(fetcher.mock.calls.filter(([,init]) => init?.method === 'POST').map(([url]) => url)).toEqual([path + '/notice/read', path + '/notice/acknowledge']);
});

it('updates routine notification preferences only after the protected command succeeds', async () => {
  let enabled = true;
  const fetcher = show((url, init) => {
    if (url.startsWith(path + '?')) return json([]);
    if (url === path + '/preferences') return json({ communicationEnabled: enabled });
    if (url === path + '/preferences?communicationEnabled=false' && init?.method === 'POST') { enabled = false; return json({}); }
    return json({}, 404);
  });
  const user = userEvent.setup();
  await screen.findByText('No notifications.');
  await user.click(screen.getByRole('button', { name: 'Preferences' }));
  expect(await screen.findByText('Routine communication notifications: Enabled')).toBeVisible();
  await user.click(screen.getByRole('button', { name: 'Disable Routine Communications' }));
  expect(await screen.findByText('Routine communication notifications: Disabled')).toBeVisible();
  expect(fetcher).toHaveBeenCalledWith(path + '/preferences?communicationEnabled=false', expect.objectContaining({ method: 'POST' }));
});

it('does not expose delivery-retry controls to a denied user', async () => {
  show(url => url.startsWith(path + '/dispatch-failures?') ? json({}, 403) : json([]));
  await screen.findByText('No notifications.');
  await userEvent.click(screen.getByRole('button', { name: 'Dispatch Failures' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('unavailable within your current authorization');
  expect(screen.queryByRole('button', { name: 'Retry Delivery' })).not.toBeInTheDocument();
});

it('keeps personal messages outside the project notifications workspace', async () => {
  const fetcher = show(url => url.startsWith(path + '?') ? json([]) : json({}, 404));
  expect(await screen.findByText('No notifications.')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Message Inbox' })).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Archived Messages' })).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([url]) => url.startsWith('/api/messages'))).toBe(false);
});
