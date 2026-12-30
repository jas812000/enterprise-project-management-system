import { useEffect, useState } from 'react';
import type { FormEvent } from 'react';
import { Link, useLocation, useNavigate, useParams } from 'react-router';
import { teamApi, groupedTeamDirectory, TEAM_PAGE_SIZE, ROSTER_PAGE_SIZE, HISTORY_PAGE_SIZE } from '../api/teams';
import type { TeamDirectory, TeamStatus, TeamWorkspace, TeamHistoryEvent, MembershipSort, TeamGroup } from '../api/teams';
import { Button, Field, PageHeading, Status } from '../components/ui';
import { TeamNotifications } from './TeamNotifications';
import { TeamHistoryDetails } from './TeamHistoryDetails';
import { TeamOperations } from './TeamOperations';
import { TeamProjectRelationships } from './TeamProjectRelationships';
import { TeamClassificationForm, TeamProfileForm, teamFailure } from './TeamProfileForm';

const statuses: { value: TeamStatus; label: string }[] = [
  { value: 'PENDING_SETUP', label: 'Pending Setup' }, { value: 'ACTIVE', label: 'Active' },
  { value: 'INACTIVE', label: 'Inactive' }, { value: 'ARCHIVED', label: 'Archived' },
];
function statusLabel(status: TeamStatus) { return statuses.find(item => item.value === status)?.label ?? 'Unknown'; }
function displayCode(value: string) { return value.toLowerCase().split('_').map(word => word.charAt(0).toUpperCase() + word.slice(1)).join(' '); }
function dateLabel(value: string) { return new Date(value).toLocaleString(); }
function joinedDate(value: string) { return new Date(value).toLocaleDateString(); }
function LifecycleStatus({ status }: { status: TeamStatus }) {
  return <span className="team-status" data-status={status}>{statusLabel(status)}</span>;
}
function Pagination({ offset, limit, total, change }: { offset: number; limit: number; total: number; change: (offset: number) => void }) {
  return <div className="team-pagination" role="group" aria-label="Pagination">
    <Button intent="secondary" disabled={offset === 0} onClick={() => change(Math.max(0, offset - limit))}>Previous</Button>
    <span>{total && offset < total ? `${offset + 1}–${Math.min(offset + limit, total)} of ${total}` : total ? `No records on this page (${total} total)` : '0 records'}</span>
    <Button intent="secondary" disabled={offset + limit >= total} onClick={() => change(offset + limit)}>Next</Button>
  </div>;
}

type Filters = { search: string; status: TeamStatus | ''; group: TeamGroup; offset: number };
function DirectoryContent({ filters, changeOffset }: { filters: Filters; changeOffset: (offset: number) => void }) {
  const navigate = useNavigate();
  const [data, setData] = useState<TeamDirectory | null>(null);
  const [error, setError] = useState('');
  const [creating, setCreating] = useState(false);
  const [revision, setRevision] = useState(0);
  useEffect(() => {
    const controller = new AbortController();
    void groupedTeamDirectory(filters.search, filters.status, filters.group, filters.offset, controller.signal).then(result => {
      if (!controller.signal.aborted) setData(result);
    }).catch(cause => { if (!controller.signal.aborted) setError(teamFailure(cause)); });
    return () => controller.abort();
  }, [filters, revision]);
  function reload() { setData(null); setError(''); setCreating(false); setRevision(value => value + 1); }
  if (error) return <section className="panel"><Status error>{error}</Status><Button intent="secondary" onClick={reload}>Reload Teams</Button></section>;
  if (!data) return <Status>Loading Teams…</Status>;
  const counts = [['Total', data.total, 'TOTAL'], ['Active', data.active, 'ACTIVE'], ['Pending Setup', data.pendingSetup, 'PENDING_SETUP'], ['Inactive', data.inactive, 'INACTIVE'], ['Archived', data.archived, 'ARCHIVED']] as const;
  return <>
    <div className="team-toolbar"><Button intent="secondary" onClick={reload}>Reload Teams</Button>{data.canCreate && !creating && <Button intent="primary" onClick={() => setCreating(true)}>Create Team</Button>}</div>
    {creating && data.canCreate && <section className="panel"><TeamProfileForm onCancel={() => setCreating(false)} onSaved={teamId => void navigate(`/teams/${encodeURIComponent(teamId)}`, { state: { notice: 'Team created. Complete its classification, membership and leadership before activation.' } })} /></section>}
    <div className="team-metrics" aria-label="Authorized Team totals">{counts.map(([label, count, status]) => <div className="panel team-metric" data-status={status} key={label}><span>{label}</span><strong>{count}</strong></div>)}</div>
    <section className="panel team-panel"><h2>Team Directory</h2><p>Only Teams within your current authorization are displayed. Totals include all authorized groups.</p>
      {!data.teams.length ? <Status>No matching Teams.</Status> : <ul className="team-directory">{data.teams.map(team => <li key={team.teamId} className="team-card-entry">
        <Link className="team-card-link" aria-label={team.name} to={`/teams/${encodeURIComponent(team.teamId)}`}>
          <div><strong>{team.name}</strong><p>{team.classificationName ?? 'Unclassified'}{team.sectionName ? ` · ${team.sectionName}` : ''}</p><p>{team.memberCount} {team.memberCount === 1 ? 'member' : 'members'}</p></div>
          <LifecycleStatus status={team.lifecycleStatus} /><span aria-hidden="true">›</span>
        </Link>
      </li>)}</ul>}
      <Pagination offset={filters.offset} limit={TEAM_PAGE_SIZE} total={data.matchingTotal} change={changeOffset} />
    </section>
  </>;
}

export function Teams() {
  const location = useLocation();
  const requested = new URLSearchParams(location.search).get('status');
  const initialStatus = statuses.find(item => item.value === requested)?.value ?? '';
  return <TeamDirectoryPage key={location.search} initialStatus={initialStatus}/>;
}
function TeamDirectoryPage({initialStatus}:{initialStatus:TeamStatus | ''}) {
  const [showNotifications, setShowNotifications] = useState(false);
  const [search, setSearch] = useState('');
  const [status, setStatus] = useState<TeamStatus | ''>(initialStatus);
  const [group, setGroup] = useState<TeamGroup>('');
  const [filters, setFilters] = useState<Filters>({ search: '', status: initialStatus, group: '', offset: 0 });
  function filter(event: FormEvent) { event.preventDefault(); setFilters({ search: search.trim(), status, group, offset: 0 }); }
  return <><PageHeading>Teams</PageHeading>
    <Button intent="secondary" aria-expanded={showNotifications} aria-controls="team-notifications" onClick={() => setShowNotifications(value => !value)}>{showNotifications ? 'Hide Team Notifications' : 'Team Notifications'}</Button>
    <div id="team-notifications">{showNotifications && <TeamNotifications />}</div>
    <form className="team-toolbar" onSubmit={filter} aria-label="Filter Teams">
      <Field id="team-search" label="Search Teams" maxLength={200} value={search} onChange={e => setSearch(e.target.value)} />
      <div className="field"><label htmlFor="team-status-filter">Lifecycle Status</label><select id="team-status-filter" value={status} onChange={e => setStatus(e.target.value as TeamStatus | '')}>
        <option value="">All Statuses</option>{statuses.map(item => <option key={item.value} value={item.value}>{item.label}</option>)}
      </select></div>
      <div className="field"><label htmlFor="team-group-filter">Team Group</label><select id="team-group-filter" value={group} onChange={e => setGroup(e.target.value as TeamGroup)}>
        <option value="">All Authorized Teams</option><option value="DEVELOPMENT">Project Management — Development</option>
        <option value="PAD">Project Assurance &amp; Delivery (PAD)</option><option value="UNCLASSIFIED">Awaiting Classification</option>
      </select></div>
      <Button intent="primary" type="submit">Search</Button><Button intent="secondary" onClick={() => { setSearch(''); setStatus(''); setGroup(''); setFilters({ search: '', status: '', group: '', offset: 0 }); }}>Clear Filters</Button>
    </form>
    <DirectoryContent key={JSON.stringify(filters)} filters={filters} changeOffset={offset => setFilters(previous => ({ ...previous, offset }))} />
  </>;
}

const sections = ['Overview', 'Membership', 'Leadership', 'Projects', 'Lifecycle', 'History'] as const;
type Section = typeof sections[number];
function Overview({ team, reload }: { team: TeamWorkspace; reload: (notice?: string) => void }) {
  const [editing, setEditing] = useState(false);
  const [classifying, setClassifying] = useState(false);
  return <><section className="panel team-panel"><h2>Overview</h2>
    <dl className="team-definition"><dt>Team Name</dt><dd>{team.name}</dd><dt>Description</dt><dd>{team.description ?? 'No description'}</dd>
      <dt>Classification</dt><dd>{team.classificationName ?? 'Unclassified'}</dd><dt>Organizational Function</dt><dd>{team.sectionName ?? 'Not assigned'}</dd>
      <dt>Lifecycle Status</dt><dd><LifecycleStatus status={team.lifecycleStatus} /></dd><dt>Current Membership</dt><dd>{team.memberCount} {team.memberCount === 1 ? 'member' : 'members'}</dd>
      {team.canViewRoster && <><dt>Current Leadership</dt><dd>{team.leaders?.length ? team.leaders.map(leader => leader.displayName).join(', ') : 'Not assigned'}</dd></>}
    </dl>
    {!team.classificationCode && <Status>Awaiting classification by an authorized Organization Administrator. Manager-created PAD Teams cannot accept members before independent classification.</Status>}
    {!team.canManageOperations && team.lifecycleStatus !== 'ARCHIVED' && <p>Management actions are unavailable within your current Team scope. Shared development Teams may require organization-level coordination.</p>}
    {team.canEditProfile && !editing && <Button intent="primary" onClick={() => setEditing(true)}>Edit Team Profile</Button>}
    {team.canEditProfile && editing && <TeamProfileForm profile={team} onCancel={() => setEditing(false)} onSaved={() => reload('Team profile saved.')} />}
  </section>{team.canManageClassification && <section className="panel"><h2>Team Classification</h2>
    <p>Current classification: {team.classificationName ?? 'Unclassified'}</p>
    {!classifying && <Button intent="primary" onClick={() => setClassifying(true)}>Edit Classification</Button>}
    {classifying && <><TeamClassificationForm team={team} onSaved={() => reload('Team classification saved.')} />
      <Button intent="secondary" onClick={() => setClassifying(false)}>Cancel Classification Edit</Button></>}
  </section>}</>;
}
function Membership({ team, offset, changeOffset, reload, sort, descending, changeSort }: {
  team: TeamWorkspace; offset: number; changeOffset: (value: number) => void; reload: (notice?: string) => void;
  sort: MembershipSort; descending: boolean; changeSort: (sort: MembershipSort, descending: boolean) => void;
}) {
  const [expandedMember, setExpandedMember] = useState<string | null>(null);
  return <section className="panel team-panel"><h2>Membership</h2><p>{team.memberCount} current members</p><p>Employees may belong to more than one Team. Ending a membership affects only this Team.</p>
    {!team.canViewRoster ? <p>Personnel details are not available within your current Team scope.</p> : <>
      <div className="team-toolbar"><div className="field"><label htmlFor="membership-sort">Sort Membership</label>
      <select id="membership-sort" value={sort} onChange={e => changeSort(e.target.value as MembershipSort, descending)}>
        <option value="LAST_NAME">Last Name</option><option value="FIRST_NAME">First Name</option><option value="JOINED_AT">Date Joined</option>
      </select></div><Button intent="secondary" onClick={() => changeSort(sort, !descending)}>{descending ? 'Descending' : 'Ascending'}</Button></div>
      {!team.members?.length ? <p>No current members on this page.</p> : <ul className="team-directory">{team.members.map(member => <li key={member.membershipId} className="team-card-entry">
        <button type="button" className="team-member-toggle"
          aria-label={`${member.displayName} Joined ${joinedDate(member.joinedAt)} ${member.active ? 'Active Account' : 'Inactive Account'}`}
          aria-expanded={expandedMember === member.membershipId}
          aria-controls={`member-details-${member.membershipId}`} onClick={() => setExpandedMember(current => current === member.membershipId ? null : member.membershipId)}>
          <span><strong>{member.displayName}</strong><span className="team-card-subtitle">Joined {joinedDate(member.joinedAt)}</span></span>
          <span>{member.active ? 'Active Account' : 'Inactive Account'}</span><span aria-hidden="true">{expandedMember === member.membershipId ? '⌃' : '⌄'}</span>
        </button>
        <div id={`member-details-${member.membershipId}`} hidden={expandedMember !== member.membershipId} className="team-inline-detail">
          {expandedMember === member.membershipId && <><h3>Team Membership Information</h3><dl className="team-definition">
            <dt>Name</dt><dd>{member.displayName}</dd><dt>Team</dt><dd>{team.name}</dd>
            <dt>Joined</dt><dd>{joinedDate(member.joinedAt)}</dd><dt>Account Status</dt><dd>{member.active ? 'Active' : 'Inactive'}</dd>
            <dt>Current Team Leadership</dt><dd>{team.leaders?.map(leader => leader.displayName).join(', ') || 'Not assigned'}</dd>
          </dl></>}
        </div>
      </li>)}</ul>}
      <Pagination offset={offset} limit={ROSTER_PAGE_SIZE} total={team.memberCount} change={changeOffset} />
    </>}
    <TeamOperations team={team} section="Membership" reload={reload} />
  </section>;
}
function Leadership({ team, offset, changeOffset, reload }: { team: TeamWorkspace; offset: number; changeOffset: (value: number) => void; reload: (notice?: string) => void }) {
  return <section className="panel team-panel"><h2>Leadership</h2><p>An employee can lead only one Team at a time. Other eligible memberships may remain active. The server checks the job, account and current leadership assignments.</p>
    {!team.canViewRoster ? <p>Leadership details are not available within your current Team scope.</p> : <>
      <h3>Current Team Leads</h3>{!team.leaders?.length ? <p>No current leadership assignments.</p> : <ul className="team-directory">{team.leaders.map(leader => <li key={leader.assignmentId}><div><strong>{leader.displayName}</strong><p>Assigned {dateLabel(leader.assignedAt)}</p></div><span>{displayCode(leader.assignmentType)}</span></li>)}</ul>}
    </>}
    {team.canViewAlternates && <><h3>Emergency Alternates</h3><p>Emergency alternates have no Team Lead authority until activated. The first alternate is evaluated before the second; the server rechecks eligibility. If no eligible leader or successor remains, the Team is deactivated.</p><ul className="team-directory">{team.alternates?.map(alternate => <li key={alternate.priority}><div><strong>{alternate.priority === 1 ? 'First Emergency Alternate' : 'Second Emergency Alternate'}</strong><p>{alternate.displayName ?? 'Not designated'}</p></div><span>{displayCode(alternate.readiness)}</span></li>)}</ul></>}
    {team.canManageOperations && team.canViewRoster && team.memberCount > ROSTER_PAGE_SIZE && <Pagination offset={offset} limit={ROSTER_PAGE_SIZE} total={team.memberCount} change={changeOffset} />}
    <TeamOperations team={team} section="Leadership" reload={reload} />
  </section>;
}
function Lifecycle({ team, reload }: { team: TeamWorkspace; reload: (notice?: string) => void }) {
  return <section className="panel team-panel"><h2>Lifecycle</h2><p>Archival preserves history and is blocked while any Project participation remains open. Project completion does not delete a reusable Team.</p><p>Current status: <LifecycleStatus status={team.lifecycleStatus} /></p>
    {team.lifecycleStatus === 'PENDING_SETUP' && <p>Complete the required Team setup and eligible leadership before activation.</p>}
    {team.lifecycleStatus === 'ACTIVE' && <p>An Active Team must retain eligible leadership. Deactivate an Active Team before archival.</p>}
    {team.lifecycleStatus === 'INACTIVE' && <p>Reactivation requires eligible leadership.</p>}
    {team.lifecycleStatus === 'ARCHIVED' && <p>Archived Teams cannot be reactivated or modified.</p>}
    <TeamOperations team={team} section="Lifecycle" reload={reload} />
  </section>;
}
function HistoryPage({ team, offset, changeOffset }: { team: TeamWorkspace; offset: number; changeOffset: (value: number) => void }) {
  const teamId = team.teamId;
  const [events, setEvents] = useState<TeamHistoryEvent[] | null>(null);
  const [selected, setSelected] = useState<TeamHistoryEvent | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    const controller = new AbortController();
    void teamApi.history(teamId, offset, controller.signal).then(result => { if (!controller.signal.aborted) setEvents(result); })
      .catch(cause => { if (!controller.signal.aborted) setError(teamFailure(cause)); });
    return () => controller.abort();
  }, [teamId, offset]);
  if (error) return <Status error>{error}</Status>;
  if (!events) return <Status>Loading Team history…</Status>;
  return <>{events.length ? <ul className="team-directory">{events.map(event => {
    const open = selected?.eventId === event.eventId && selected.sourceKind === event.sourceKind;
    const detailId = `history-${event.sourceKind}-${event.eventId}`;
    return <li key={detailId}>
      <div><strong>{displayCode(event.eventKind)}</strong><p>{displayCode(event.sourceKind)}</p></div>
      <time dateTime={event.occurredAt}>{dateLabel(event.occurredAt)}</time>
      <Button intent="secondary" aria-expanded={open} aria-controls={detailId} onClick={() => setSelected(open ? null : event)}>{open ? 'Hide Event Details' : 'View Event Details'}</Button>
      <div id={detailId} className="team-inline-detail" hidden={!open}>
        {open && <TeamHistoryDetails team={team} event={event} onClose={() => setSelected(null)} />}
      </div>
    </li>;
  })}</ul> : <p>No history on this page.</p>}
    <div className="team-pagination"><Button intent="secondary" disabled={!offset} onClick={() => changeOffset(Math.max(0, offset - HISTORY_PAGE_SIZE))}>Previous</Button><span>Page {Math.floor(offset / HISTORY_PAGE_SIZE) + 1}</span><Button intent="secondary" disabled={events.length < HISTORY_PAGE_SIZE} onClick={() => changeOffset(offset + HISTORY_PAGE_SIZE)}>Next</Button></div></>;
}
function History({ team }: { team: TeamWorkspace }) {
  const [offset, setOffset] = useState(0);
  return <section className="panel team-panel"><h2>History</h2>{team.canViewHistory ? <HistoryPage key={offset} team={team} offset={offset} changeOffset={setOffset} /> : <p>Team history is not available within your current permissions.</p>}</section>;
}
function WorkspaceContent({ teamId, section, setSection, offset, changeOffset, reload, sort, descending, changeSort }: {
  teamId: string; section: Section; setSection: (section: Section) => void; offset: number; changeOffset: (value: number) => void; reload: (notice?: string) => void;
  sort: MembershipSort; descending: boolean; changeSort: (sort: MembershipSort, descending: boolean) => void;
}) {
  const [team, setTeam] = useState<TeamWorkspace | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    const controller = new AbortController();
    void teamApi.workspace(teamId, offset, controller.signal, sort, descending).then(result => { if (!controller.signal.aborted) setTeam(result); })
      .catch(cause => { if (!controller.signal.aborted) setError(teamFailure(cause)); });
    return () => controller.abort();
  }, [teamId, offset, sort, descending]);
  if (error) return <Status error>{error}</Status>;
  if (!team) return <Status>Loading Team…</Status>;
  const visible = sections.filter(item => item === 'History' ? team.canViewHistory : item === 'Lifecycle' ? (team.canViewLifecycle || team.canManageOperations) : true);
  const current = visible.includes(section) ? section : 'Overview';
  return <><PageHeading>{team.name}</PageHeading><p>{team.classificationName ?? 'Unclassified'} · <LifecycleStatus status={team.lifecycleStatus} /></p>
    <div className="team-section-nav" role="group" aria-label="Team detail sections">{visible.map(item => <Button intent={item === current ? "primary" : "secondary"} key={item} aria-pressed={item === current} onClick={() => setSection(item)}>{item}</Button>)}</div>
    {current === 'Overview' && <Overview team={team} reload={reload} />}
    {current === 'Membership' && <Membership team={team} offset={offset} changeOffset={changeOffset} reload={reload} sort={sort} descending={descending} changeSort={changeSort} />}
    {current === 'Leadership' && <Leadership team={team} offset={offset} changeOffset={changeOffset} reload={reload} />}
    {current === 'Projects' && <TeamProjectRelationships teamId={team.teamId} />}
    {current === 'Lifecycle' && <Lifecycle team={team} reload={reload} />}
    {current === 'History' && <History team={team} />}
  </>;
}
function TeamDetailsContent({ teamId }: { teamId: string }) {
  const [section, setSection] = useState<Section>('Overview');
  const [sort, setSort] = useState<MembershipSort>('LAST_NAME');
  const [descending, setDescending] = useState(false);
  function changeSort(value: MembershipSort, desc: boolean) { setSort(value); setDescending(desc); setOffset(0); }
  const [offset, setOffset] = useState(0);
  const [revision, setRevision] = useState(0);
  const location = useLocation();
  const [notice, setNotice] = useState(typeof location.state?.notice === 'string' ? location.state.notice : '');
  function reload(message?: string) { setNotice(message ?? ''); setOffset(0); setRevision(value => value + 1); }
  return <><div className="team-toolbar"><Link className="team-navigation-button" to="/teams">Back to Teams</Link><Button intent="secondary" onClick={() => reload()}>Reload Team</Button></div>
    {notice && <Status success>{notice}</Status>}
    <WorkspaceContent key={`${revision}-${offset}-${sort}-${descending}`} teamId={teamId} section={section} setSection={setSection} offset={offset} changeOffset={setOffset} reload={reload} sort={sort} descending={descending} changeSort={changeSort} />
  </>;
}
export function TeamDetails() {
  const { teamId } = useParams();
  return teamId ? <TeamDetailsContent key={teamId} teamId={teamId} /> : <Status error>Team unavailable.</Status>;
}
