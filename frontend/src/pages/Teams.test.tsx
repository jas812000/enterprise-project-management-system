import { render, screen, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Routes, Route } from 'react-router';
import { expect, it, vi } from 'vitest';
import { Teams, TeamDetails } from './Teams';
import { TeamProfileForm } from './TeamProfileForm';
import type { TeamSummary, TeamWorkspace, TeamStatus } from '../api/teams';
import { groupedTeamDirectory } from '../api/teams';

const names = ['Development Alpha', 'Development Bravo', 'Review Team', 'Returned Team', 'Delivery Team'];
const sizes = [7, 6, 6, 5, 6];
const statuses: TeamStatus[] = ['ACTIVE', 'ACTIVE', 'ACTIVE', 'INACTIVE', 'PENDING_SETUP'];
const teams: TeamSummary[] = names.map((name, index) => ({ teamId: `team-${index}`, name, description: null,
  lifecycleStatus: statuses[index], version: 0, classificationCode: ['DEVELOPMENT', 'DEVELOPMENT', 'REVIEW', 'RETURN_ASSESSMENT', 'DELIVERY'][index],
  classificationName: ['Development Team', 'Development Team', 'Review Team', 'Returned Team', 'Delivery Team'][index],
  sectionName: index < 2 ? 'Project Management' : 'Project Assurance & Delivery', memberCount: sizes[index] }));
const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), { status });
function workspace(team: TeamSummary, allowed: boolean): TeamWorkspace {
  const members = Array.from({ length: team.memberCount }, (_, i) => ({ membershipId: `${team.teamId}-m${i}`, userId: `${team.teamId}-u${i}`,
    displayName: `Personnel ${team.teamId}-${i + 1}`, joinedAt: '2026-01-01T00:00:00Z', active: true }));
  return { ...team, sectionId: 'section', classificationVersion: 0, canEditProfile: allowed, canManageOperations: allowed,
    canManageClassification: false, canViewRoster: allowed, canViewHistory: allowed, canViewAlternates: allowed,
    members: allowed ? members : null, leaders: allowed ? [{ assignmentId: 'lead', membershipId: members[0].membershipId,
      userId: members[0].userId, displayName: members[0].displayName, assignmentType: 'PERMANENT', assignedAt: members[0].joinedAt }] : null,
    alternates: allowed ? [] : null, membershipEndReasons: null, classificationOptions: null };
}
function show(path = '/teams', allowed = true) {
  const fetcher = vi.fn((path: string) => {
    const url = new URL(path, 'https://epms.invalid');
    if (url.pathname === '/api/teams/directory') {
      const search = url.searchParams.get('search') ?? '';
      const status = url.searchParams.get('status') ?? '';
      const matching = teams.filter(team => (!status || team.lifecycleStatus === status) && team.name.toLowerCase().includes(search.toLowerCase()));
      return Promise.resolve(json({ canCreate: allowed, total: 5, active: 3, inactive: 1, pendingSetup: 1, archived: 0, matchingTotal: matching.length, teams: matching }));
    }
    const team = teams.find(t => url.pathname === `/api/teams/${t.teamId}/workspace`);
    if (team) return Promise.resolve(json(workspace(team, allowed)));
    return Promise.resolve(json({}, 404));
  });
  vi.stubGlobal('fetch', fetcher);
  render(<MemoryRouter initialEntries={[path]}><Routes><Route path="/teams" element={<Teams />} /><Route path="/teams/:teamId" element={<TeamDetails />} /></Routes></MemoryRouter>);
  return fetcher;
}
it('renders all five Teams and each of the 30 distinct personnel through the membership views', async () => {
  show(); const user = userEvent.setup();
  for (const team of teams) {
    await user.click(await screen.findByRole('link', { name: team.name }));
    await screen.findByRole('heading', { name: team.name });
    await user.click(screen.getByRole('button', { name: 'Membership' }));
    const list = screen.getByRole('list');
    expect(within(list).getAllByRole('listitem')).toHaveLength(team.memberCount);
    for (let i = 1; i <= team.memberCount; i++) expect(within(list).getByText(`Personnel ${team.teamId}-${i}`)).toBeVisible();
    await user.click(screen.getByRole('button', { name: 'Leadership' }));
    expect(screen.getByText(`Personnel ${team.teamId}-1`)).toBeVisible();
    await user.click(screen.getByRole('link', { name: 'Back to Teams' }));
  }
  expect(sizes.reduce((a, b) => a + b, 0)).toBe(30);
}, 20000);
it('filters the directory without changing organization-wide authorized totals', async () => {
  show(); const user = userEvent.setup();
  await screen.findByRole('link', { name: names[0] });
  await user.type(screen.getByLabelText('Search Teams'), 'Bravo');
  await user.selectOptions(screen.getByLabelText('Lifecycle Status'), 'ACTIVE');
  await user.click(screen.getByRole('button', { name: 'Search' }));
  expect(await screen.findByRole('link', { name: names[1] })).toBeVisible();
  expect(screen.queryByRole('link', { name: names[0] })).not.toBeInTheDocument();
  expect(within(screen.getByLabelText('Authorized Team totals')).getByText('5')).toBeVisible();
});
it('does not expose management or roster controls without server capabilities', async () => {
  const fetcher = show('/teams', false); const user = userEvent.setup();
  await user.click(await screen.findByRole('link', { name: names[0] }));
  await screen.findByRole('heading', { name: names[0] });
  expect(screen.queryByRole('button', { name: 'Edit Team Profile' })).not.toBeInTheDocument();
  await user.click(screen.getByRole('button', { name: 'Membership' }));
  expect(screen.getByText(/Personnel details are not available/)).toBeVisible();
  expect(screen.queryByRole('button', { name: 'History' })).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Lifecycle' })).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([path]) => path.includes('/history'))).toBe(false);
});
it('shows a denied workspace without a roster', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValue(json({}, 403)));
  render(<MemoryRouter initialEntries={['/teams/denied']}><Routes><Route path="/teams/:teamId" element={<TeamDetails />} /></Routes></MemoryRouter>);
  expect(await screen.findByRole('alert')).toHaveTextContent('Access denied');
  expect(screen.queryByRole('button', { name: 'Membership' })).not.toBeInTheDocument();
});

it('requires explicit similar-name review and sends the exact reviewed snapshot', async () => {
  const snapshot = JSON.stringify({ conflicts: [{ id: 'existing', name: 'Development Alpha' }] });
  const fetcher = vi.fn().mockResolvedValueOnce(json({ headerName: 'X-CSRF-TOKEN', token: 'test' }))
    .mockResolvedValueOnce(json({ reviewedConflicts: snapshot }))
    .mockResolvedValueOnce(json({ headerName: 'X-CSRF-TOKEN', token: 'test' }))
    .mockResolvedValueOnce(json({ teamId: 'created' }, 201));
  vi.stubGlobal('fetch', fetcher);
  const saved = vi.fn(); const user = userEvent.setup();
  render(<TeamProfileForm onSaved={saved} onCancel={() => undefined} />);
  await user.type(screen.getByLabelText('Team Name'), 'Development Alphas');
  await user.type(screen.getByLabelText('Reason'), 'Separate group');
  await user.click(screen.getByRole('button', { name: 'Create Team' }));
  expect(await screen.findByRole('heading', { name: 'Similar Team Names' })).toBeVisible();
  expect(screen.getByRole('button', { name: 'Confirm and Save Team' })).toBeDisabled();
  expect(fetcher).toHaveBeenCalledTimes(2);
  await user.click(screen.getByRole('checkbox'));
  await user.click(screen.getByRole('button', { name: 'Confirm and Save Team' }));
  await vi.waitFor(() => expect(saved).toHaveBeenCalledWith('created'));
  expect(JSON.parse(fetcher.mock.calls[3][1].body)).toMatchObject({ name: 'Development Alphas', override: true, reason: 'Separate group', reviewedConflicts: snapshot });
});
it('blocks a stale profile update without an automatic write retry', async () => {
  const fetcher = vi.fn().mockResolvedValueOnce(json({ headerName: 'X-CSRF-TOKEN', token: 'test' }))
    .mockResolvedValueOnce(json({}, 409));
  vi.stubGlobal('fetch', fetcher); const user = userEvent.setup(); const saved = vi.fn();
  render(<TeamProfileForm profile={{ ...teams[0], version: 4 }} onSaved={saved} onCancel={() => undefined} />);
  await user.type(screen.getByLabelText('Description'), 'Revised');
  await user.type(screen.getByLabelText('Reason'), 'Update');
  await user.click(screen.getByRole('button', { name: 'Save Team Profile' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('Reload before trying again');
  expect(screen.getByRole('button', { name: 'Save Team Profile' })).toBeDisabled();
  expect(JSON.parse(fetcher.mock.calls[1][1].body)).toMatchObject({ version: 4, profile: { description: 'Revised' } });
  expect(fetcher).toHaveBeenCalledTimes(2); expect(saved).not.toHaveBeenCalled();
});

// The same five-Team fixture remains the directory and roster regression baseline.
const commandCases = [
  { section: 'Membership', action: 'Add Member', fields: [['Personnel', 'candidate']], path: 'memberships', body: { userId: 'candidate', reason: 'Test operation', notesScope: 'ORGANIZATIONAL' } },
  { section: 'Membership', action: 'Remove Member', fields: [['Member', 'team-0-m1'], ['Removal Reason', 'ADMINISTRATIVE_DECISION']], path: 'memberships/team-0-m1/end', body: { endType: 'ADMINISTRATIVE', reasonCode: 'ADMINISTRATIVE_DECISION', comment: 'Test operation', notesScope: 'ORGANIZATIONAL' } },
  { section: 'Leadership', action: 'Appoint Team Lead', fields: [['Member', 'team-0-m1']], path: 'leadership', body: { membershipId: 'team-0-m1', reason: 'Test operation' } },
  { section: 'Leadership', action: 'End or Replace Leadership', fields: [['Leadership Assignment', 'lead'], ['Replacement Member', 'team-0-m1']], path: 'leadership/lead/end', body: { replacementMembershipId: 'team-0-m1', reason: 'Test operation' } },
  { section: 'Leadership', action: 'Designate Emergency Alternate', fields: [['Member', 'team-0-m1'], ['Alternate Priority', '2']], path: 'alternates', body: { membershipId: 'team-0-m1', priority: 2, reason: 'Test operation' } },
  { section: 'Leadership', action: 'Revoke Emergency Alternate', fields: [['Emergency Alternate', 'alt']], path: 'alternates/alt/revoke', body: { reason: 'Test operation' } },
  { section: 'Leadership', action: 'Initiate Emergency Succession', fields: [['Leadership Assignment', 'lead'], ['Emergency Type', 'EMERGENCY_UNAVAILABILITY']], path: 'leadership/lead/emergency', body: { type: 'EMERGENCY_UNAVAILABILITY', reason: 'Test operation' } },
  { section: 'Lifecycle', action: 'Change Lifecycle Status', fields: [['Lifecycle Action', 'INACTIVE']], path: 'lifecycle', body: { type: 'INACTIVE', reason: 'Test operation' } },
];
function commandFixture(status = 200, team = teams[0], allowed = true) {
  const model = workspace(team, allowed);
  model.membershipEndReasons = allowed ? [{ code: 'ADMINISTRATIVE_DECISION', displayName: 'Administrative Decision' }] : null;
  model.alternates = allowed ? [{ priority: 1, readiness: 'READY', alternateId: 'alt', membershipId: `${team.teamId}-m2`, userId: `${team.teamId}-u2`, displayName: 'Alternate Personnel' }] : null;
  const writes: { path: string; body: unknown; csrf: string | null }[] = [];
  let reads = 0;
  vi.stubGlobal('fetch', vi.fn((path: string, init?: RequestInit) => {
    const url = new URL(path, 'https://epms.invalid');
    if (url.pathname === '/api/auth/csrf') return Promise.resolve(json({ headerName: 'X-CSRF-TOKEN', token: 'test' }));
    if (url.pathname.endsWith('/workspace')) { reads++; return Promise.resolve(json(model)); }
    if (url.pathname.endsWith('/membership-candidates')) return Promise.resolve(json({ matchingTotal: 1, candidates: [{ userId: 'candidate', displayName: 'Candidate Personnel', email: 'candidate@example.invalid' }] }));
    if (init?.method === 'POST') {
      writes.push({ path: url.pathname, body: JSON.parse(String(init.body)), csrf: new Headers(init.headers).get('X-CSRF-TOKEN') });
      if (status === 200) {
        if (url.pathname.endsWith('/memberships')) {
          model.members?.push({ membershipId: 'new-member', userId: 'candidate', displayName: 'Candidate Personnel', joinedAt: '2026-12-01T00:00:00Z', active: true });
          model.memberCount++;
        }
        if (url.pathname.endsWith('/lifecycle')) model.lifecycleStatus = (writes[writes.length - 1].body as { type: TeamStatus }).type;
      }
      if (status === 200 && /\/(end|revoke)$/.test(url.pathname)) return Promise.resolve(new Response(null, { status: 204 }));
      return Promise.resolve(json({ resultId: 'result' }, status));
    }
    return Promise.resolve(json({}, 404));
  }));
  render(<MemoryRouter initialEntries={[`/teams/${team.teamId}`]}><Routes><Route path="/teams/:teamId" element={<TeamDetails />} /></Routes></MemoryRouter>);
  return { writes, reads: () => reads };
}
it.each(commandCases)('submits $action with exact protected command fields and refreshes the workspace', async ({ section, action, fields, path, body }) => {
  const evidence = commandFixture(); const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: section }));
  await user.click(screen.getByRole('button', { name: action }));
  for (const [label, value] of fields) await user.selectOptions(await screen.findByLabelText(label), value);
  if (section === 'Membership') await user.selectOptions(screen.getByLabelText('Notes Confidentiality'), 'ORGANIZATIONAL');
  await user.type(screen.getByLabelText(section === 'Membership' ? 'Notes' : 'Reason'), 'Test operation');
  expect(screen.getByRole('button', { name: 'Confirm and Submit' })).toBeDisabled();
  expect(evidence.writes).toHaveLength(0);
  await user.click(screen.getByRole('checkbox', { name: 'Confirm This Operation' }));
  await user.click(screen.getByRole('button', { name: 'Confirm and Submit' }));
  await screen.findByText(`${action} completed. Reloading Team information.`);
  await vi.waitFor(() => expect(evidence.reads()).toBe(2));
  expect(evidence.writes).toEqual([{ path: `/api/teams/team-0/${path}`, body, csrf: 'test' }]);
  if (action === 'Add Member') expect(await screen.findByText('Candidate Personnel')).toBeVisible();
  if (section === 'Lifecycle') await vi.waitFor(() => expect(screen.getAllByText('Inactive').length).toBeGreaterThan(0));
});
it.each([403, 409, 503])('requires reload after a rejected or uncertain mutation (%s)', async status => {
  const evidence = commandFixture(status); const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Lifecycle' }));
  await user.click(screen.getByRole('button', { name: 'Change Lifecycle Status' }));
  await user.selectOptions(screen.getByLabelText('Lifecycle Action'), 'INACTIVE');
  await user.type(screen.getByLabelText('Reason'), 'Test operation');
  await user.click(screen.getByRole('checkbox'));
  await user.click(screen.getByRole('button', { name: 'Confirm and Submit' }));
  expect(await screen.findByRole('alert')).toBeVisible();
  expect(screen.getByRole('button', { name: 'Confirm and Submit' })).toBeDisabled();
  expect(evidence.writes).toHaveLength(1);
  await user.click(screen.getByRole('button', { name: 'Reload Team Before Retrying' }));
  await screen.findByRole('button', { name: 'Change Lifecycle Status' });
  expect(evidence.writes).toHaveLength(1);
});
it.each([teams[3], teams[4]])('offers activation and archival only for $lifecycleStatus', async team => {
  commandFixture(200, team); const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Lifecycle' }));
  await user.click(screen.getByRole('button', { name: 'Change Lifecycle Status' }));
  const picker = screen.getByLabelText('Lifecycle Action');
  expect(within(picker).getByRole('option', { name: 'Archive Team' })).toBeVisible();
  expect(within(picker).queryByRole('option', { name: 'Deactivate Team' })).not.toBeInTheDocument();
  await user.selectOptions(picker, 'ARCHIVED');
  expect(screen.getByText(/Archival is permanent/)).toBeVisible();
});
it.each([{ team: teams[0], allowed: false }, { team: { ...teams[0], lifecycleStatus: 'ARCHIVED' as const }, allowed: true }])('hides all mutation controls without authority or on archival', async ({ team, allowed }) => {
  const evidence = commandFixture(200, team, allowed); const user = userEvent.setup();
  for (const section of ['Membership', 'Leadership']) {
    await user.click(await screen.findByRole('button', { name: section }));
    expect(screen.queryByRole('heading', { name: 'Management Actions' })).not.toBeInTheDocument();
  }
  expect(evidence.writes).toHaveLength(0);
  if (!allowed) expect(screen.queryByRole('button', { name: 'Lifecycle' })).not.toBeInTheDocument();
});


it('shows authorized sanitized history with event source and timestamp', async () => {
  const fetcher = show('/teams/team-0');
  const original = fetcher.getMockImplementation()!;
  fetcher.mockImplementation(path => path.includes('/history?') ? Promise.resolve(json([{ eventId: 'event-1', sourceKind: 'OPERATION', eventKind: 'MEMBER_ADDED', occurredAt: '2026-01-01T00:00:00Z' }])) : original(path));
  const user = userEvent.setup();
  await screen.findByRole('heading', { name: names[0] });
  await user.click(screen.getByRole('button', { name: 'History' }));
  expect(await screen.findByText('Member Added')).toBeVisible();
  expect(screen.getByText('Operation')).toBeVisible();
  expect(fetcher.mock.calls.some(([path]) => path.includes('/confidential'))).toBe(false);
});
it('loads personal notifications only on demand and refreshes after receipts', async () => {
  const fetcher = show();
  const original = fetcher.getMockImplementation()!;
  const record = { notificationId: 'notice-1', teamId: 'team-0', kind: 'MEMBER_ADDED', severity: 'INFO', occurredAt: '2026-01-01T00:00:00Z', readAt: null as string | null, acknowledgedAt: null as string | null };
  fetcher.mockImplementation(path => {
    if (path.includes('/csrf')) return Promise.resolve(json({ headerName: 'X-CSRF-TOKEN', token: 'test' }));
    if (path.endsWith('/notice-1/read')) { record.readAt = record.occurredAt; return Promise.resolve(new Response(null, { status: 204 })); }
    if (path.endsWith('/notice-1/acknowledge')) { record.readAt = record.occurredAt; record.acknowledgedAt = record.occurredAt; return Promise.resolve(new Response(null, { status: 204 })); }
    if (path.includes('/api/team-notifications?')) return Promise.resolve(json([record]));
    return original(path);
  });
  const user = userEvent.setup();
  await screen.findByRole('link', { name: names[0] });
  expect(fetcher.mock.calls.some(([path]) => path.includes('/team-notifications'))).toBe(false);
  await user.click(screen.getByRole('button', { name: 'Team Notifications' }));
  await user.click(await screen.findByRole('button', { name: 'Mark as Read' }));
  expect(await screen.findByText('Info · Read')).toBeVisible();
  await user.click(screen.getByRole('button', { name: 'Acknowledge' }));
  expect(await screen.findByText('Info · Acknowledged')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Acknowledge' })).not.toBeInTheDocument();
});
it('hides personal notification records after a receipt is denied and requires reload', async () => {
  const fetcher = show(); const original = fetcher.getMockImplementation()!;
  fetcher.mockImplementation(path => {
    if (path.includes('/csrf')) return Promise.resolve(json({ headerName: 'X-CSRF-TOKEN', token: 'test' }));
    if (path.endsWith('/notice-1/read')) return Promise.resolve(json({}, 403));
    if (path.includes('/api/team-notifications?')) return Promise.resolve(json([{ notificationId: 'notice-1', teamId: 'team-0', kind: 'MEMBER_ADDED', severity: 'INFO', occurredAt: '2026-01-01T00:00:00Z', readAt: null, acknowledgedAt: null }]));
    return original(path);
  });
  const user = userEvent.setup();
  await user.click(screen.getByRole('button', { name: 'Team Notifications' }));
  await user.click(await screen.findByRole('button', { name: 'Mark as Read' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('Access denied');
  expect(screen.queryByText('Member Added')).not.toBeInTheDocument();
  expect(screen.getByRole('button', { name: 'Reload Notifications' })).toBeEnabled();
  expect(fetcher.mock.calls.filter(([path]) => path.endsWith('/notice-1/read'))).toHaveLength(1);
});

it('requests server-side roster sorting and renders joined dates without times', async () => {
  const fetcher = show('/teams/team-0'); const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Membership' }));
  expect(screen.getAllByText(`Joined ${new Date('2026-01-01T00:00:00Z').toLocaleDateString()}`)).toHaveLength(7);
  await user.selectOptions(screen.getByLabelText('Sort Membership'), 'JOINED_AT');
  await user.click(await screen.findByRole('button', { name: 'Ascending' }));
  await screen.findByRole('button', { name: 'Descending' });
  expect(fetcher.mock.calls.some(([path]) => path.includes('sort=JOINED_AT') && path.includes('descending=true') && path.includes('offset=0'))).toBe(true);
});
it('lets a scoped member read the roster but not history, lifecycle or management controls', async () => {
  const model = { ...workspace(teams[0], true), canEditProfile: false, canManageOperations: false,
    canViewHistory: false, canViewAlternates: false, canViewLifecycle: false, alternates: null };
  vi.stubGlobal('fetch', vi.fn().mockResolvedValue(json(model)));
  render(<MemoryRouter initialEntries={['/teams/team-0']}><Routes><Route path="/teams/:teamId" element={<TeamDetails />} /></Routes></MemoryRouter>);
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Membership' }));
  expect(screen.getByText('Personnel team-0-1')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Add Member' })).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'History' })).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Lifecycle' })).not.toBeInTheDocument();
});
it('loads authorized details without a second approval and displays only returned fields', async () => {
  const fetcher = show('/teams/team-0'); const original = fetcher.getMockImplementation()!;
  const requests: string[] = [];
  fetcher.mockImplementation((path: string) => {
    requests.push(path);
    if (path.includes('/csrf')) return Promise.resolve(json({ headerName: 'X-CSRF-TOKEN', token: 'test' }));
    if (path.includes('/history?')) return Promise.resolve(json([{ eventId: 'event-1', sourceKind: 'OPERATION', eventKind: 'MEMBER_JOIN', occurredAt: '2026-01-01T00:00:00Z' }]));
    if (path.endsWith('/confidential')) return Promise.resolve(json({ eventId: 'event-1', eventKind: 'MEMBER_JOIN', occurredAt: '2026-01-01T00:00:00Z', targetName: 'Test Member', disclosureStatus: 'UNCLASSIFIED' }));
    return original(path);
  });
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'History' }));
  await user.click(await screen.findByRole('button', { name: 'View Event Details' }));
  expect(screen.getByRole('button', { name: 'View Recorded Details' })).toBeEnabled();
  expect(requests.some(path => path.endsWith('/confidential'))).toBe(false);
  await user.click(screen.getByRole('button', { name: 'View Recorded Details' }));
  expect(await screen.findByText('Test Member')).toBeVisible();
  expect(screen.getByText('Restricted pending authorized review.')).toBeVisible();
  expect(screen.queryByText('Original Notes')).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Append Disclosure Decision' })).not.toBeInTheDocument();
});
it('shows organizational notes returned for the exact selected event without asking for approval', async () => {
  const fetcher = show('/teams/team-0'); const original = fetcher.getMockImplementation()!;
  fetcher.mockImplementation((path: string) => {
    if (path.includes('/csrf')) return Promise.resolve(json({ headerName: 'X-CSRF-TOKEN', token: 'test' }));
    if (path.includes('/history?')) return Promise.resolve(json([{ eventId: 'event-note', sourceKind: 'OPERATION', eventKind: 'MEMBER_LEAVE', occurredAt: '2026-01-01T00:00:00Z' }]));
    if (path.endsWith('/event-note/confidential')) return Promise.resolve(json({ eventId: 'event-note', eventKind: 'MEMBER_LEAVE', occurredAt: '2026-01-01T00:00:00Z', reason: 'Organizational removal notes', disclosureStatus: 'RELEASE' }));
    return original(path);
  });
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'History' }));
  await user.click(await screen.findByRole('button', { name: 'View Event Details' }));
  await user.click(screen.getByRole('button', { name: 'View Recorded Details' }));
  expect(await screen.findByText('Organizational removal notes')).toBeVisible();
  expect(screen.getByText('Event ID: event-note')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Append Disclosure Decision' })).not.toBeInTheDocument();
});
it('displays a named notification only when a protected projection returns the name', async () => {
  const fetcher = show(); const original = fetcher.getMockImplementation()!;
  fetcher.mockImplementation(path => path.includes('/api/team-notifications?') ? Promise.resolve(json([
    { notificationId: 'notice-1', teamId: 'team-0', kind: 'MEMBER_JOIN', severity: 'INFO', occurredAt: '2026-01-01T00:00:00Z', readAt: null, acknowledgedAt: null, teamName: 'Engineering Alpha', subjectName: 'Test Member' },
    { notificationId: 'notice-2', teamId: 'team-0', kind: 'LEADER_ASSIGN', severity: 'INFO', occurredAt: '2026-01-01T00:00:00Z', readAt: null, acknowledgedAt: null, teamName: 'Engineering Alpha', subjectName: null }
  ])) : original(path));
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Team Notifications' }));
  expect(await screen.findByText('Test Member joined Engineering Alpha.')).toBeVisible();
  expect(screen.getByText('Team Lead Appointed')).toBeVisible();
  expect(screen.queryByText(/null was appointed/)).not.toBeInTheDocument();
});


it('makes the complete Team card a single accessible navigation link', async () => {
  show(); const user = userEvent.setup();
  const card = await screen.findByRole('link', { name: names[0] });
  expect(within(card).getByText('7 members')).toBeVisible();
  await user.click(within(card).getByText('7 members'));
  expect(await screen.findByRole('heading', { name: names[0] })).toBeVisible();
});

it('expands membership information within the selected member card and closes the previous card', async () => {
  show('/teams/team-0'); const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Membership' }));
  const first = await screen.findByRole('button', { name: /^Personnel team-0-1 Joined .+ Active Account$/ });
  const second = screen.getByRole('button', { name: /^Personnel team-0-2 Joined .+ Active Account$/ });
  await user.click(first);
  expect(first).toHaveAttribute('aria-expanded', 'true');
  const firstCard = first.closest('li')!;
  expect(within(firstCard).getByRole('heading', { name: 'Team Membership Information' })).toBeVisible();
  expect(within(firstCard).getByText('Current Team Leadership')).toBeVisible();
  await user.click(second);
  expect(first).toHaveAttribute('aria-expanded', 'false');
  expect(within(firstCard).queryByRole('heading', { name: 'Team Membership Information' })).not.toBeInTheDocument();
  expect(second).toHaveAttribute('aria-expanded', 'true');
  await user.click(second);
  expect(second).toHaveAttribute('aria-expanded', 'false');
});

it('expands only the clicked history entry in place without bypassing audited read', async () => {
  const fetcher = show('/teams/team-0'); const original = fetcher.getMockImplementation()!;
  fetcher.mockImplementation(path => path.includes('/history?') ? Promise.resolve(json([
    { eventId: 'event-first', sourceKind: 'OPERATION', eventKind: 'MEMBER_JOIN', occurredAt: '2026-01-02T00:00:00Z' },
    { eventId: 'event-second', sourceKind: 'OPERATION', eventKind: 'MEMBER_LEAVE', occurredAt: '2026-01-01T00:00:00Z' }
  ])) : original(path));
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'History' }));
  const [first, second] = await screen.findAllByRole('button', { name: 'View Event Details' });
  await user.click(first);
  expect(first).toHaveAttribute('aria-expanded', 'true');
  expect(within(first.closest('li')!).getByText('Event ID: event-first')).toBeVisible();
  expect(screen.queryByText('Event ID: event-second')).not.toBeInTheDocument();
  await user.click(second);
  expect(first).toHaveAttribute('aria-expanded', 'false');
  expect(within(second.closest('li')!).getByText('Event ID: event-second')).toBeVisible();
  expect(screen.queryByText('Event ID: event-first')).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([path]) => path.endsWith('/confidential'))).toBe(false);
  await user.click(screen.getByRole('button', { name: 'Close Event Details' }));
  expect(second).toHaveAttribute('aria-expanded', 'false');
});


it('filters Development and PAD independently without changing authorized totals', async () => {
  show(); const user = userEvent.setup();
  await screen.findByRole('link', { name: names[0] });
  await user.selectOptions(screen.getByLabelText('Team Group'), 'PAD');
  await user.click(screen.getByRole('button', { name: 'Search' }));
  expect(await screen.findByRole('link', { name: names[2] })).toBeVisible();
  expect(screen.queryByRole('link', { name: names[0] })).not.toBeInTheDocument();
  expect(within(screen.getByLabelText('Authorized Team totals')).getByText('5')).toBeVisible();
});
it('allows scoped lifecycle operations but not administrator-only emergency or organizational notes', async () => {
  const model = { ...workspace(teams[0], true), canViewLifecycle: false, canViewAlternates: false, alternates: null };
  vi.stubGlobal('fetch', vi.fn((path: string) => Promise.resolve(json(path.includes('membership-candidates') ? { matchingTotal: 0, candidates: [] } : model))));
  render(<MemoryRouter initialEntries={['/teams/team-0']}><Routes><Route path="/teams/:teamId" element={<TeamDetails />} /></Routes></MemoryRouter>);
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Lifecycle' }));
  expect(screen.getByRole('button', { name: 'Change Lifecycle Status' })).toBeVisible();
  await user.click(screen.getByRole('button', { name: 'Leadership' }));
  expect(screen.queryByRole('button', { name: 'Initiate Emergency Succession' })).not.toBeInTheDocument();
  await user.click(screen.getByRole('button', { name: 'Membership' }));
  await user.click(screen.getByRole('button', { name: 'Add Member' }));
  expect(screen.queryByRole('option', { name: /Organizational —/ })).not.toBeInTheDocument();
  expect(screen.getByRole('option', { name: /Restricted or mixed/ })).toBeVisible();
});
it('shows only independently authorized project participations using the exact Team filter', async () => {
  const fetcher = vi.fn((path: string) => Promise.resolve(json(path.includes('/api/project-portfolio') ? [
    { projectId: 'first', name: 'Northern infrastructure', status: 'PLANNED', startDate: null, endDate: null },
    { projectId: 'second', name: 'Southern integration', status: 'IN_PROGRESS', startDate: null, endDate: null },
  ] : workspace(teams[0], true))));
  vi.stubGlobal('fetch', fetcher);
  render(<MemoryRouter initialEntries={['/teams/team-0']}><Routes><Route path="/teams/:teamId" element={<TeamDetails />} /></Routes></MemoryRouter>);
  const user = userEvent.setup(); await user.click(await screen.findByRole('button', { name: 'Projects' }));
  expect(await screen.findByText('Northern infrastructure')).toBeVisible();
  expect(screen.getByText('Southern integration')).toBeVisible();
  const calls = fetcher.mock.calls.map(([url]) => url).filter(url => url.includes('/api/project-portfolio'));
  expect(calls).toHaveLength(1);
  expect(new URL(calls[0], 'https://epms.invalid').searchParams.get('teamId')).toBe('team-0');
  expect(screen.getByText(/not an archival eligibility check/)).toBeVisible();
});
it('does not interpret denied project reporting as proof that a Team is unused', async () => {
  vi.stubGlobal('fetch', vi.fn((path: string) => Promise.resolve(path.includes('/api/project-portfolio') ? json({}, 403) : json(workspace(teams[0], true)))));
  render(<MemoryRouter initialEntries={['/teams/team-0']}><Routes><Route path="/teams/:teamId" element={<TeamDetails />} /></Routes></MemoryRouter>);
  await userEvent.setup().click(await screen.findByRole('button', { name: 'Projects' }));
  expect(await screen.findByText('Project reporting is not available within your current authorization.')).toBeVisible();
  expect(screen.queryByText(/No authorized current Project participations/)).not.toBeInTheDocument();
});

it('finds matching PAD Teams beyond the first authorized directory page', async () => {
  const first = Array.from({ length: 10 }, (_, index) => ({ ...teams[0], teamId: `dev-${index}` }));
  const fetcher = vi.fn((path: string) => Promise.resolve(json({ canCreate: false, total: 11, active: 11, inactive: 0, pendingSetup: 0, archived: 0, matchingTotal: 11,
    teams: new URL(path, 'https://epms.invalid').searchParams.get('offset') === '10' ? [teams[2]] : first })));
  vi.stubGlobal('fetch', fetcher);
  const result = await groupedTeamDirectory('', '', 'PAD', 0);
  expect(result.teams).toEqual([teams[2]]);
  expect(result.matchingTotal).toBe(1);
  expect(result.total).toBe(11);
  expect(fetcher).toHaveBeenCalledTimes(2);
});

it.each(['ACTIVE','INACTIVE'] as const)('opens the dashboard team filter %s directly',async status=>{
  show('/teams?status='+status);
  const matching=teams.filter(team=>team.lifecycleStatus===status);
  await screen.findByRole('link',{name:matching[0].name});
  expect(screen.getByLabelText('Lifecycle Status')).toHaveValue(status);
  for (const team of teams) {
    if (team.lifecycleStatus===status) expect(screen.getByRole('link',{name:team.name})).toBeVisible();
    else expect(screen.queryByRole('link',{name:team.name})).toBeNull();
  }
});
