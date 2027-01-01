import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { ProjectAttachments } from './ProjectAttachments';
import { ProjectCommunications } from './ProjectCommunications';
import type { Support } from '../api/projectSupport';

const project = 'alpha';
const path = '/api/project-attachments/projects/' + project;
const communications = '/api/projects/' + project + '/communications/';
const now = '2027-01-01T12:00:00Z';
const base: Support = { version: 7, actorId: 'manager', active: true, canCommunicate: true, canUpload: false,
  canAdministerRetention: false, canReport: false, canReadCalendar: false, calendarKinds: [],
  people: [{ id: 'reviewer', name: 'Reviewer' }, { id: 'worker', name: 'Worker' }],
  commentTargets: [{ id: 'milestone', name: 'Selected Milestone', kind: 'MILESTONE', people: [{ id: 'worker', name: 'Worker' }] }], management: [], teams: [] };
const json = (body: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(body), { status }));
function fetchMock(respond: (url: string, init?: RequestInit) => Promise<Response>) {
  const fetcher = vi.fn((url: string, init?: RequestInit) => url === '/api/auth/csrf'
    ? json({ headerName: 'X-CSRF-TOKEN', parameterName: '_csrf', token: 'fixture' }) : respond(url, init));
  vi.stubGlobal('fetch', fetcher);
  return fetcher;
}

it('restricts contextual discussions to the server-provided participant list and exact target', async () => {
  const target = communications + 'comments/MILESTONE/milestone';
  const fetcher = fetchMock((url, init) => url === target && init?.method === 'POST' ? json({}) : json([]));
  const user = userEvent.setup();
  render(<ProjectCommunications id={project} context={base} />);
  await screen.findByLabelText('Recipients (up to 50)');
  await user.selectOptions(screen.getByLabelText('Discussion Context'), 'MILESTONE/milestone');
  const recipients = await screen.findByLabelText('Recipients (up to 50)');
  expect(screen.queryByRole('option', { name: 'Reviewer' })).not.toBeInTheDocument();
  await user.selectOptions(recipients, 'worker');
  await user.type(screen.getByLabelText('Message'), 'Scoped fixture discussion');
  await user.click(screen.getByRole('button', { name: 'Send' }));
  await waitFor(() => expect(fetcher).toHaveBeenCalledWith(target, expect.objectContaining({ method: 'POST',
    body: JSON.stringify({ body: 'Scoped fixture discussion', recipients: ['worker'] }) })));
});

it('keeps inactive project communications read-only', async () => {
  fetchMock(() => json([{ eventId: 'mine', authorId: 'manager', body: 'Existing communication', occurredAt: now }]));
  render(<ProjectCommunications id={project} context={{ ...base, active: false }} />);
  expect(await screen.findByText('Existing communication')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Correct' })).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Send' })).not.toBeInTheDocument();
  await userEvent.click(screen.getByRole('button', { name: 'Messages' }));
  expect(await screen.findByText('Existing communication')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Reply' })).not.toBeInTheDocument();
});

it.each([
  ['empty.txt', '', 'text/plain'],
  ['unsafe..txt', 'fixture', 'text/plain'],
  ['unsupported.bin', 'fixture', 'application/octet-stream'],
])('rejects an invalid attachment (%s) before a mutation or CSRF request', async (name, contents, type) => {
  const fetcher = fetchMock(() => json([]));
  render(<ProjectAttachments path={path} canUpload canRetain={false} />);
  const file = await screen.findByLabelText('Attachment File');
  const user = userEvent.setup({ applyAccept: false });
  await user.upload(file, new File([contents], name, { type }));
  const form = file.closest('form');
  if (!form) throw new Error('Attachment form not found');
  fireEvent.submit(form);
  expect(screen.getByRole('alert')).toHaveTextContent('Choose a PDF, PNG, JPEG or text file');
  expect(fetcher.mock.calls.map(([url]) => url)).toEqual([path]);
});

it('blocks further downloads after a revoked clean-file request until the list is refreshed', async () => {
  let denied = false;
  const item = { attachmentId: 'file', filename: 'review.txt', mediaType: 'text/plain', size: 8, status: 'CLEAN' };
  const fetcher = fetchMock(url => {
    if (url === path) return json(denied ? [] : [item]);
    denied = true;
    return json({}, 403);
  });
  const user = userEvent.setup();
  render(<ProjectAttachments path={path} canUpload={false} canRetain={false} />);
  await screen.findByText('review.txt');
  await user.click(screen.getByRole('button', { name: 'Download' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('unavailable within your current authorization');
  expect(screen.getByRole('button', { name: 'Download' })).toBeDisabled();
  await user.click(screen.getByRole('button', { name: 'Refresh Attachments' }));
  expect(await screen.findByText('No attachments.')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Download' })).not.toBeInTheDocument();
  expect(fetcher.mock.calls.map(([url]) => url)).toEqual([path, '/api/project-attachments/file', path]);
});
