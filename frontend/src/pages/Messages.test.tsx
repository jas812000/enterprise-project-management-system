import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router';
import { expect, it, vi } from 'vitest';
import { MessageIndicator, MessageWorkspace, messageDate, useMessageAccess } from './Messages';
import { NotificationBell } from './EmployeeNotifications';
import type { Message, Recipient } from '../api/messages';

const base = '/api/messages';
const owner = 'recipient';
const moment = '2027-01-15T15:00:00Z';
const initial: Message = { eventId: 'fixture-message', threadId: 'thread', authorId: 'manager',
  authorName: 'Taylor Manager', body: 'Please review Project Alpha.', replyToId: null, scope: 'DIRECT',
  teamId: null, occurredAt: moment, read: false, archived: false, recipients: [], contactReply: false, replyRecipients: [] };
const json = (value: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(value), { status }));
const manager: Recipient = { id: 'manager', name: 'Taylor Manager', external: false };
const contacts: Recipient[] = [
  { id: 'jamie', name: 'Jamie Member', external: false },
  { id: 'avery', name: 'Avery Viewer', external: false },
  { id: 'drew', name: 'Drew Deliverylead', external: false },
  { id: 'casey', name: 'Casey Bennett', external: true },
];
type FixtureOptions = { external?: boolean; denied?: boolean; noRecipients?: boolean; recipients?: Recipient[];
  group?: boolean; contact?: boolean; broadcast?: boolean };
function TestMessageIndicator({ owner }: { owner: string }) {
  const access = useMessageAccess(owner);
  return <MessageIndicator count={access?.kind === 'allowed' ? access.count : undefined} />;
}
function show({ external = false, denied = false, noRecipients = false, recipients, group = false,
  contact = false, broadcast = false }: FixtureOptions = {}) {
  let incoming = { ...initial, contactReply: contact, scope: broadcast ? 'BROADCAST' : 'DIRECT',
    replyRecipients: broadcast ? [] : group ? [manager, contacts[1], contacts[2]] : [manager] };
  const sent: Message[] = [];
  const fetcher = vi.fn((url: string, init?: RequestInit) => {
    const parsed = new URL(url, 'https://epms.invalid');
    if (url === '/api/auth/csrf') return json({ headerName: 'X-CSRF-TOKEN', parameterName: '_csrf', token: 'fixture' });
    if (url === base + '/unread') return json({ unreadCount: !incoming.archived && !incoming.read ? 1 : 0 });
    if (parsed.pathname === base + '/page') {
      const box = parsed.searchParams.get('box');
      return json(box === 'SENT' ? sent : box === 'ARCHIVED' ? (incoming.archived ? [incoming] : []) :
        (incoming.archived ? [] : [incoming]));
    }
    if (parsed.pathname === base + '/recipients') {
      const query = parsed.searchParams.get('query') ?? '';
      const offset = Number(parsed.searchParams.get('offset') ?? 0);
      const reply = parsed.searchParams.get('replyToId');
      const available = reply ? (contact ? [manager] : [manager, ...contacts.filter(person => !person.external)]) : recipients;
      const visible = available ? available.filter(person => person.name.toLowerCase().includes(query.toLowerCase())) : [manager];
      return json(noRecipients ? [] : visible.slice(offset, offset + 20));
    }
    if (url === base && init?.method === 'POST') {
      if (denied) return json({}, 403);
      const data = JSON.parse(String(init.body)) as { body: string; replyToId?: string; recipients?: string[] };
      sent.unshift({ ...initial, eventId: 'sent-' + sent.length, authorId: owner, authorName: 'Recipient User',
        body: data.body, read: true, replyToId: data.replyToId ?? null,
        recipients: data.recipients ? data.recipients.map(id => {
          const person = (data.replyToId ? [manager, ...contacts] : recipients ?? [manager]).find(item => item.id === id)!;
          return { id: person.id, name: person.name };
        }) : [{ id: manager.id, name: manager.name }] });
      return json({ eventId: sent[0].eventId, threadId: 'thread' });
    }
    if (parsed.pathname === base + '/fixture-message/state' && init?.method === 'POST') {
      const action = parsed.searchParams.get('action');
      if (denied) return json({}, 403);
      if (action === 'READ' || action === 'UNREAD') incoming = { ...incoming, read: action === 'READ' };
      if (action === 'ARCHIVE' || action === 'RESTORE') incoming = { ...incoming, archived: action === 'ARCHIVE' };
      return json({ eventId: incoming.eventId, read: incoming.read, archived: incoming.archived });
    }
    return json({}, 404);
  });
  vi.stubGlobal('fetch', fetcher);
  render(<MemoryRouter><TestMessageIndicator owner={owner} /><MessageWorkspace owner={owner} external={external} /></MemoryRouter>);
  return fetcher;
}

it('opens received messages, updates the separate unread indicator, replies and shows sent messages', async () => {
  const fetcher = show();
  const user = userEvent.setup();
  const indicator = await screen.findByRole('link', { name: 'Messages, 1 unread message' });
  expect(indicator).toHaveAttribute('href', '/messages');
  expect(await screen.findByRole('button', { name: 'Open Message' })).toBeVisible();
  expect(screen.queryByText(initial.body)).not.toBeInTheDocument();
  await user.click(screen.getByRole('button', { name: 'Open Message' }));
  const messageBody = await screen.findByRole('region', { name: 'Message body' });
  expect(within(messageBody).getByText(initial.body)).toBeVisible();
  expect(messageBody).toHaveClass('message-content');
  expect(within(messageBody).queryByRole('button')).not.toBeInTheDocument();
  expect(await screen.findByRole('link', { name: 'Messages, 0 unread messages' })).toBeVisible();
  await user.click(await screen.findByRole('button', { name: 'Reply' }));
  expect(screen.getByRole('button', { name: 'Send Reply' })).toBeDisabled();
  expect(screen.getByText('Only selected recipients receive your reply. New recipients cannot access earlier messages.')).toBeVisible();
  expect(within(messageBody).queryByRole('textbox')).not.toBeInTheDocument();
  await user.type(screen.getByLabelText('Reply Text'), 'Review received.');
  await user.click(screen.getByRole('button', { name: 'Send Reply' }));
  expect(await screen.findByText('Reply sent.')).toBeVisible();
  await user.click(screen.getByRole('button', { name: 'Sent' }));
  expect(await screen.findByText('To: Taylor Manager')).toBeVisible();
  await user.click(screen.getByRole('button', { name: 'Open Message' }));
  expect(await screen.findByText('Review received.')).toBeVisible();
  expect(fetcher).toHaveBeenCalledWith(base, expect.objectContaining({
    method: 'POST', body: JSON.stringify({ replyToId: initial.eventId, body: 'Review received.', recipients: ['manager'] }),
  }));
  expect(fetcher.mock.calls.some(([url]) => url.startsWith('/api/project-notifications'))).toBe(false);
});

it('uses recipient discovery, protects sends with CSRF, and confirms only the completed command', async () => {
  const fetcher = show({ external: true });
  const user = userEvent.setup();
  await user.click(screen.getByRole('button', { name: 'Compose Message' }));
  expect(screen.getByText('You can message authorized project contacts only.')).toBeVisible();
  await user.type(screen.getByLabelText('Search Recipients'), 'Taylor & PM');
  await user.click(screen.getByRole('button', { name: 'Search' }));
  await user.selectOptions(await screen.findByLabelText('Recipient'), 'manager');
  expect(screen.getByRole('button', { name: 'Send Message' })).toBeDisabled();
  await user.type(screen.getByLabelText('Message'), 'Please confirm the milestone.');
  await user.click(screen.getByRole('button', { name: 'Send Message' }));
  expect(await screen.findByText('Message sent.')).toBeVisible();
  expect(await screen.findByText('To: Taylor Manager')).toBeVisible();
  expect(fetcher).toHaveBeenCalledWith(base + '/recipients?query=Taylor+%26+PM&limit=20&offset=0', expect.anything());
  const call = fetcher.mock.calls.find(([url, init]) => url === base && init?.method === 'POST');
  expect(call?.[1]?.body).toBe(JSON.stringify({ recipients: ['manager'], body: 'Please confirm the milestone.' }));
  expect(new Headers(call?.[1]?.headers).get('X-CSRF-TOKEN')).toBe('fixture');
  expect(fetcher.mock.calls.some(([url]) => /^\/api\/(employees|projects|project-notifications)/.test(url))).toBe(false);
});

it('archives and restores using only the protected event id and preserves read state', async () => {
  const fetcher = show();
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Mark Read' }));
  await user.click(await screen.findByRole('button', { name: 'Mark Unread' }));
  await user.click(await screen.findByRole('button', { name: 'Archive' }));
  expect(await screen.findByText('No messages.')).toBeVisible();
  expect(await screen.findByRole('link', { name: 'Messages, 0 unread messages' })).toBeVisible();
  await user.click(screen.getByRole('button', { name: 'Archived' }));
  expect(await screen.findByText('From: Taylor Manager')).toBeVisible();
  await user.click(screen.getByRole('button', { name: 'Restore' }));
  await waitFor(() => expect(screen.queryByText('From: Taylor Manager')).not.toBeInTheDocument());
  await user.click(screen.getByRole('button', { name: 'Inbox' }));
  expect(await screen.findByText('Unread')).toBeVisible();
  expect(fetcher.mock.calls.filter(([, init]) => init?.method === 'POST').map(([url]) => url)).toEqual(
    ['READ', 'UNREAD', 'ARCHIVE', 'RESTORE'].map(action => base + '/' + initial.eventId + '/state?action=' + action));
});

it('does not offer a recipient or send button after search finds no authorized contacts', async () => {
  show({ external: true, noRecipients: true });
  await userEvent.click(screen.getByRole('button', { name: 'Compose Message' }));
  expect(await screen.findByText('No authorized recipients found.')).toBeVisible();
  expect(screen.getByRole('button', { name: 'Send Message' })).toBeDisabled();
  expect(screen.queryByLabelText('Recipient')).not.toBeInTheDocument();
});

it('retains an unsent draft when the server revokes recipient permission', async () => {
  show({ external: true, denied: true });
  const user = userEvent.setup();
  await user.click(screen.getByRole('button', { name: 'Compose Message' }));
  await user.selectOptions(await screen.findByLabelText('Recipient'), 'manager');
  await user.type(screen.getByLabelText('Message'), 'Unsent text');
  await user.click(screen.getByRole('button', { name: 'Send Message' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('unavailable within your current authorization');
  expect(screen.getByLabelText('Message')).toHaveValue('Unsent text');
  expect(screen.queryByText('Message sent.')).not.toBeInTheDocument();
});

it('does not add message unread totals to the existing notification count', async () => {
  const fetcher = vi.fn((url: string) => json(url === base + '/unread' ? { unreadCount: 7 } :
    url === '/api/project-notifications/unread' ? { unread: 2 } : { total: 0, items: [] }));
  vi.stubGlobal('fetch', fetcher);
  render(<MemoryRouter><NotificationBell owner={owner} /><TestMessageIndicator owner={owner} /></MemoryRouter>);
  expect(await screen.findByRole('link', { name: 'Messages, 7 unread messages' })).toBeVisible();
  expect(await screen.findByRole('link', { name: 'Notifications, 2 notices requiring attention' })).toBeVisible();
  expect(fetcher.mock.calls.some(([url]) => url.includes('/state?'))).toBe(false);
});

it('hides a message reply action for an archived message', async () => {
  show();
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Archive' }));
  await screen.findByText('No messages.');
  await user.click(screen.getByRole('button', { name: 'Archived' }));
  const row = (await screen.findByText('From: Taylor Manager')).closest('li')!;
  await user.click(within(row).getByRole('button', { name: 'Open Message' }));
  expect(await screen.findByText(initial.body)).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Reply' })).not.toBeInTheDocument();
});

it('formats readable dates and respects the current user clock preference', () => {
  const key = 'epms-clock-' + owner;
  try {
    localStorage.setItem(key, '12');
    expect(messageDate(moment, owner)).toMatch(/January 15, 2027.*[AP]M/);
    localStorage.setItem(key, '24');
    expect(messageDate(moment, owner)).toContain('January 15, 2027');
    expect(messageDate(moment, owner)).not.toMatch(/[AP]M/);
  } finally {
    localStorage.removeItem(key);
  }
});

it('retains multiple internal recipients across searches, prevents duplicates, removes selections and sends once', async () => {
  const fetcher = show({ recipients: contacts });
  const user = userEvent.setup();
  await user.click(screen.getByRole('button', { name: 'Compose Message' }));
  const search = screen.getByLabelText('Search Recipients');
  await user.selectOptions(await screen.findByLabelText('Recipient'), 'jamie');
  expect(screen.getByRole('option', { name: 'Jamie Member' })).toBeDisabled();
  await user.type(search, 'Avery');
  await user.click(screen.getByRole('button', { name: 'Search' }));
  await user.selectOptions(await screen.findByLabelText('Recipient'), 'avery');
  await user.clear(search);
  await user.type(search, 'Drew');
  await user.click(screen.getByRole('button', { name: 'Search' }));
  await user.selectOptions(await screen.findByLabelText('Recipient'), 'drew');
  const selected = screen.getByRole('list', { name: 'Selected recipients' });
  expect(within(selected).getAllByRole('listitem')).toHaveLength(3);
  expect(selected).toHaveTextContent('Jamie Member');
  expect(selected).toHaveTextContent('Avery Viewer');
  expect(selected).toHaveTextContent('Drew Deliverylead');
  await user.click(within(selected).getByRole('button', { name: 'Remove Drew Deliverylead' }));
  expect(within(selected).getAllByRole('listitem')).toHaveLength(2);
  await user.selectOptions(screen.getByLabelText('Recipient'), 'drew');
  expect(within(selected).getAllByRole('listitem')).toHaveLength(3);
  expect(screen.getByRole('button', { name: 'Send Message' })).toBeDisabled();
  await user.type(screen.getByLabelText('Message'), 'Group update');
  await user.click(screen.getByRole('button', { name: 'Send Message' }));
  expect(await screen.findByText('Message sent.')).toBeVisible();
  expect(await screen.findByText('To: Jamie Member, Avery Viewer, Drew Deliverylead')).toBeVisible();
  const sends = fetcher.mock.calls.filter(([url, init]) => url === base && init?.method === 'POST');
  expect(sends).toHaveLength(1);
  expect(JSON.parse(String(sends[0][1]?.body))).toEqual({ recipients: ['jamie', 'avery', 'drew'], body: 'Group update' });
});

it('keeps an external recipient separate from internal audiences in either selection order', async () => {
  show({ recipients: contacts });
  const user = userEvent.setup();
  await user.click(screen.getByRole('button', { name: 'Compose Message' }));
  const select = await screen.findByLabelText('Recipient');
  await user.selectOptions(select, 'jamie');
  expect(screen.getByRole('option', { name: 'Casey Bennett' })).toBeDisabled();
  await user.click(screen.getByRole('button', { name: 'Remove Jamie Member' }));
  expect(screen.getByRole('option', { name: 'Casey Bennett' })).toBeEnabled();
  await user.selectOptions(select, 'casey');
  expect(screen.getByRole('option', { name: 'Jamie Member' })).toBeDisabled();
  expect(screen.getByRole('option', { name: 'Avery Viewer' })).toBeDisabled();
  expect(screen.getByText('Only one recipient may be selected when messaging a stakeholder.')).toBeVisible();
  await user.click(screen.getByRole('button', { name: 'Remove Casey Bennett' }));
  expect(screen.getByRole('option', { name: 'Jamie Member' })).toBeEnabled();
  expect(screen.getByRole('button', { name: 'Send Message' })).toBeDisabled();
});

it('restricts a stakeholder to a single authorized contact, allowing a deliberate replacement', async () => {
  const other: Recipient = { id: 'other', name: 'Second Authorized Manager', external: false };
  show({ external: true, recipients: [manager, other] });
  const user = userEvent.setup();
  await user.click(screen.getByRole('button', { name: 'Compose Message' }));
  const select = await screen.findByLabelText('Recipient');
  await user.selectOptions(select, manager.id);
  expect(screen.getByRole('option', { name: other.name })).toBeDisabled();
  await user.click(screen.getByRole('button', { name: 'Remove Taylor Manager' }));
  await user.selectOptions(select, other.id);
  const selected = screen.getByRole('list', { name: 'Selected recipients' });
  expect(within(selected).getAllByRole('listitem')).toHaveLength(1);
  expect(selected).toHaveTextContent(other.name);
});

it('preserves selected recipients across pagination and enforces the existing 50-person cap', async () => {
  const recipients = Array.from({ length: 51 }, (_, i) => ({ id: 'employee-' + i, name: 'Employee ' + i, external: false }));
  show({ recipients });
  const user = userEvent.setup();
  await user.click(screen.getByRole('button', { name: 'Compose Message' }));
  const composer = screen.getByRole('heading', { name: 'Compose Message' }).closest('section')!;
  for (let i = 0; i < 50; i += 1) {
    if (i === 20 || i === 40) {
      await user.click(within(composer).getByRole('button', { name: 'Next Page' }));
    }
    const select = await within(composer).findByLabelText('Recipient');
    expect(within(select).getByRole('option', { name: 'Employee ' + i })).toBeEnabled();
    fireEvent.change(select, { target: { value: 'employee-' + i } });
  }
  const selected = screen.getByRole('list', { name: 'Selected recipients' });
  expect(within(selected).getAllByRole('listitem')).toHaveLength(50);
  expect(screen.getByText('Recipient limit reached.')).toBeVisible();
  expect(screen.getByRole('option', { name: 'Employee 50' })).toBeDisabled();
  await user.click(within(selected).getByRole('button', { name: 'Remove Employee 0' }));
  expect(screen.getByRole('option', { name: 'Employee 50' })).toBeEnabled();
  expect(within(selected).getAllByRole('listitem')).toHaveLength(49);
}, 20000);

it('replies to the original sender only even when there are other original recipients', async () => {
  const fetcher = show({ group: true });
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Open Message' }));
  await user.click(await screen.findByRole('button', { name: 'Reply' }));
  const selected = screen.getByRole('list', { name: 'Selected recipients' });
  expect(within(selected).getAllByRole('listitem')).toHaveLength(1);
  expect(selected).toHaveTextContent(manager.name);
  await user.type(screen.getByLabelText('Reply Text'), 'Sender only');
  await user.click(screen.getByRole('button', { name: 'Send Reply' }));
  expect(await screen.findByText('Reply sent.')).toBeVisible();
  expect(fetcher).toHaveBeenCalledWith(base, expect.objectContaining({
    method: 'POST', body: JSON.stringify({ replyToId: initial.eventId, body: 'Sender only', recipients: ['manager'] }),
  }));
});

it('reply all selects the sender and other authorized participants and allows an exact edited audience', async () => {
  const fetcher = show({ group: true });
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Open Message' }));
  await user.click(await screen.findByRole('button', { name: 'Reply All' }));
  const selected = screen.getByRole('list', { name: 'Selected recipients' });
  expect(within(selected).getAllByRole('listitem')).toHaveLength(3);
  await user.click(within(selected).getByRole('button', { name: 'Remove Avery Viewer' }));
  const search = screen.getByLabelText('Search Recipients');
  await user.type(search, 'Jamie');
  await user.click(screen.getByRole('button', { name: 'Search' }));
  await user.selectOptions(await screen.findByLabelText('Recipient'), 'jamie');
  expect(selected).not.toHaveTextContent('Avery Viewer');
  expect(selected).toHaveTextContent('Jamie Member');
  expect(screen.getByRole('option', { name: 'Jamie Member' })).toBeDisabled();
  expect(fetcher.mock.calls.some(([url]) => url.includes('replyToId=' + initial.eventId))).toBe(true);
  await user.type(screen.getByLabelText('Reply Text'), 'Edited audience');
  await user.click(screen.getByRole('button', { name: 'Send Reply' }));
  expect(await screen.findByText('Reply sent.')).toBeVisible();
  expect(fetcher).toHaveBeenCalledWith(base, expect.objectContaining({
    method: 'POST', body: JSON.stringify({ replyToId: initial.eventId, body: 'Edited audience',
      recipients: ['manager', 'drew', 'jamie'] }),
  }));
});

it('prevents sending an empty reply audience, and Reply All sends all original recipients unchanged', async () => {
  const fetcher = show({ group: true });
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Open Message' }));
  await user.click(await screen.findByRole('button', { name: 'Reply' }));
  await user.type(screen.getByLabelText('Reply Text'), 'No recipient');
  await user.click(screen.getByRole('button', { name: 'Remove Taylor Manager' }));
  expect(screen.getByRole('button', { name: 'Send Reply' })).toBeDisabled();
  await user.click(screen.getByRole('button', { name: 'Cancel Reply' }));
  await user.click(screen.getByRole('button', { name: 'Reply All' }));
  await user.type(screen.getByLabelText('Reply Text'), 'All recipients');
  await user.click(screen.getByRole('button', { name: 'Send Reply' }));
  expect(await screen.findByText('Reply sent.')).toBeVisible();
  expect(fetcher).toHaveBeenCalledWith(base, expect.objectContaining({
    method: 'POST', body: JSON.stringify({ replyToId: initial.eventId, body: 'All recipients',
      recipients: ['manager', 'avery', 'drew'] }),
  }));
});

it('keeps a stakeholder reply fixed to its original authorized contact', async () => {
  const fetcher = show({ external: true, contact: true });
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Open Message' }));
  expect(screen.queryByRole('button', { name: 'Reply All' })).not.toBeInTheDocument();
  await user.click(await screen.findByRole('button', { name: 'Reply' }));
  expect(screen.getByRole('list', { name: 'Selected recipients' })).toHaveTextContent(manager.name);
  expect(screen.queryByLabelText('Search Recipients')).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Remove Taylor Manager' })).not.toBeInTheDocument();
  await user.type(screen.getByLabelText('Reply Text'), 'Contact reply');
  await user.click(screen.getByRole('button', { name: 'Send Reply' }));
  expect(await screen.findByText('Reply sent.')).toBeVisible();
  expect(fetcher).toHaveBeenCalledWith(base, expect.objectContaining({
    method: 'POST', body: JSON.stringify({ replyToId: initial.eventId, body: 'Contact reply', recipients: ['manager'] }),
  }));
});

it('does not show reply controls for a broadcast', async () => {
  show({ broadcast: true });
  await userEvent.click(await screen.findByRole('button', { name: 'Open Message' }));
  expect(await screen.findByText(initial.body)).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Reply' })).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Reply All' })).not.toBeInTheDocument();
});
