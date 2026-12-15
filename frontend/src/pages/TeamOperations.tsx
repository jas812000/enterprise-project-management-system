import { useEffect, useRef, useState } from 'react';
import type { FormEvent } from 'react';
import { executeTeamCommand, ROSTER_PAGE_SIZE, teamApi } from '../api/teams';
import type { MembershipCandidates, TeamCommand, TeamWorkspace } from '../api/teams';
import { Button, Field, Status } from '../components/ui';
import { teamFailure } from './TeamProfileForm';

type Section = 'Membership' | 'Leadership' | 'Lifecycle';
type Action = TeamCommand['kind'];
type Option = { value: string; label: string };
const labels: Record<Action, string> = {
  join: 'Add Member', leave: 'Remove Member', appoint: 'Appoint Team Lead', replace: 'End or Replace Leadership',
  designate: 'Designate Emergency Alternate', revoke: 'Revoke Emergency Alternate',
  emergency: 'Initiate Emergency Succession', lifecycle: 'Change Lifecycle Status',
};
function Picker({ id, label, value, options, onChange, optional = false }: {
  id: string; label: string; value: string; options: Option[]; onChange: (value: string) => void; optional?: boolean;
}) {
  return <div className="field"><label htmlFor={id}>{label}</label><select id={id} required={!optional} value={value} onChange={e => onChange(e.target.value)}>
    <option value="">{optional ? 'No replacement' : 'Select an option'}</option>{options.map(option => <option key={option.value} value={option.value}>{option.label}</option>)}
  </select></div>;
}
function CandidatePicker({ teamId, value, onChange }: { teamId: string; value: string; onChange: (value: string) => void }) {
  const [search, setSearch] = useState('');
  const [query, setQuery] = useState({ search: '', offset: 0 });
  const [data, setData] = useState<MembershipCandidates | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    const controller = new AbortController();
    void teamApi.candidates(teamId, query.search, query.offset, controller.signal).then(result => {
      if (!controller.signal.aborted) setData(result);
    }).catch(cause => { if (!controller.signal.aborted) setError(teamFailure(cause)); });
    return () => controller.abort();
  }, [teamId, query]);
  function load(searchText: string, offset: number) {
    onChange(''); setData(null); setError(''); setQuery({ search: searchText, offset });
  }
  return <>
    <Field id="candidate-search" label="Search Personnel" maxLength={200} value={search} onChange={e => setSearch(e.target.value)} />
    <Button intent="primary" onClick={() => load(search.trim(), 0)}>Search Personnel</Button>
    {error ? <Status error>{error}</Status> : !data ? <Status>Loading eligible personnel…</Status> : <>
      <Picker id="command-target" label="Personnel" value={value} onChange={onChange} options={data.candidates.map(candidate => ({ value: candidate.userId, label: `${candidate.displayName} (${candidate.email})` }))} />
      <p>{data.matchingTotal} matching personnel. Only candidates eligible for this Team classification are returned. Final eligibility is checked by the server.</p>
      <div className="team-pagination"><Button intent="secondary" disabled={!query.offset} onClick={() => load(query.search, Math.max(0, query.offset - ROSTER_PAGE_SIZE))}>Previous Personnel</Button>
        <Button intent="secondary" disabled={query.offset + ROSTER_PAGE_SIZE >= data.matchingTotal} onClick={() => load(query.search, query.offset + ROSTER_PAGE_SIZE)}>Next Personnel</Button></div>
    </>}
  </>;
}
function lifecycleOptions(team: TeamWorkspace): Option[] {
  if (team.lifecycleStatus === 'ACTIVE') return [{ value: 'INACTIVE', label: 'Deactivate Team' }];
  if (team.lifecycleStatus === 'PENDING_SETUP' || team.lifecycleStatus === 'INACTIVE') return [
    { value: 'ACTIVE', label: team.lifecycleStatus === 'INACTIVE' ? 'Reactivate Team' : 'Activate Team' }, { value: 'ARCHIVED', label: 'Archive Team' },
  ];
  return [];
}
function CommandForm({ team, action, reload, cancel }: { team: TeamWorkspace; action: Action; reload: (notice?: string) => void; cancel: () => void }) {
  const [target, setTarget] = useState('');
  const [secondary, setSecondary] = useState('');
  const [endType, setEndType] = useState<'VOLUNTARY' | 'ADMINISTRATIVE'>('ADMINISTRATIVE');
  const [reason, setReason] = useState('');
  const [notesScope, setNotesScope] = useState<'' | 'ORGANIZATIONAL' | 'RESTRICTED'>('');
  const membershipAction = action === 'join' || action === 'leave';
  // V172 reserves organizational-note disclosure and emergency commands for administrators.
  const organizationAuthority = team.canViewLifecycle ?? team.canViewAlternates;
  const [confirmed, setConfirmed] = useState(false);
  const [busy, setBusy] = useState(false);
  const [blocked, setBlocked] = useState(false);
  const [error, setError] = useState('');
  const inFlight = useRef(false);
  const members = team.members ?? [];
  const leaders = team.leaders ?? [];
  const alternates = team.canViewAlternates ? team.alternates ?? [] : [];
  const memberOptions = members.filter(member => member.active && !leaders.some(leader => leader.membershipId === member.membershipId))
    .map(member => ({ value: member.membershipId, label: member.displayName }));
  const leaderOptions = leaders.map(leader => ({ value: leader.assignmentId, label: leader.displayName }));
  const availableSlots = [1, 2].filter(priority => !alternates.some(alternate => alternate.priority === priority && alternate.alternateId));
  const memberTarget = action === 'appoint' || action === 'designate';
  const hasTarget = Boolean(target) && (action !== 'leave' && action !== 'designate' && action !== 'emergency' || Boolean(secondary));
  function resetConfirmation() { setConfirmed(false); }
  function changeTarget(value: string) { setTarget(value); resetConfirmation(); }
  function changeSecondary(value: string) { setSecondary(value); resetConfirmation(); }
  function makeCommand(): TeamCommand | null {
    const text = reason.trim();
    if (!hasTarget || !text || !confirmed || (membershipAction && !notesScope)) return null;
    switch (action) {
      case 'join': return notesScope ? { kind: action, userId: target, reason: text, notesScope } : null;
      case 'leave': return notesScope ? { kind: action, membershipId: target, endType, reasonCode: secondary, reason: text, notesScope } : null;
      case 'appoint': return { kind: action, membershipId: target, reason: text };
      case 'replace': return { kind: action, assignmentId: target, replacementMembershipId: secondary || null, reason: text };
      case 'designate': if (secondary === '1' || secondary === '2') return { kind: action, membershipId: target, priority: secondary === '1' ? 1 : 2, reason: text }; return null;
      case 'revoke': return { kind: action, alternateId: target, reason: text };
      case 'emergency': if (secondary === 'EMERGENCY_LEADERSHIP_SUSPENSION' || secondary === 'EMERGENCY_UNAVAILABILITY') return { kind: action, assignmentId: target, type: secondary, reason: text }; return null;
      case 'lifecycle': if (target === 'ACTIVE' || target === 'INACTIVE' || target === 'ARCHIVED') return { kind: action, type: target, reason: text }; return null;
    }
  }
  async function submit(event: FormEvent) {
    event.preventDefault();
    const command = makeCommand();
    if (!command || inFlight.current || blocked) return;
    inFlight.current = true; setBusy(true); setError('');
    try {
      await executeTeamCommand(team.teamId, command);
      reload(`${labels[action]} completed. Reloading Team information.`);
    } catch (cause) {
      setError(teamFailure(cause)); setBlocked(true);
    } finally { inFlight.current = false; setBusy(false); }
  }
  return <form onSubmit={event => void submit(event)} aria-label={labels[action]}>
    <fieldset className="organization-fields" disabled={busy || blocked}><legend>{labels[action]}</legend>
      {action === 'join' && <CandidatePicker teamId={team.teamId} value={target} onChange={changeTarget} />}
      {action === 'leave' && <>
        <p>End any current leadership assignment before removing a member.</p>
        <Picker id="command-target" label="Member" value={target} onChange={changeTarget} options={members.filter(member => !leaders.some(leader => leader.membershipId === member.membershipId)).map(member => ({ value: member.membershipId, label: member.displayName }))} />
        <Picker id="command-end-type" label="Removal Type" value={endType} onChange={value => { setEndType(value === 'VOLUNTARY' ? 'VOLUNTARY' : 'ADMINISTRATIVE'); resetConfirmation(); }} options={[{ value: 'ADMINISTRATIVE', label: 'Administrative' }, { value: 'VOLUNTARY', label: 'Voluntary' }]} />
        <Picker id="command-secondary" label="Removal Reason" value={secondary} onChange={changeSecondary} options={(team.membershipEndReasons ?? []).map(item => ({ value: item.code, label: item.displayName }))} />
      </>}
      {memberTarget && <Picker id="command-target" label="Member" value={target} onChange={changeTarget} options={memberOptions.filter(option => action !== 'designate' || !alternates.some(alternate => alternate.membershipId === option.value))} />}
      {(action === 'replace' || action === 'emergency') && <Picker id="command-target" label="Leadership Assignment" value={target} onChange={changeTarget} options={leaderOptions} />}
      {action === 'replace' && <><p>An active Team must retain eligible leadership. Select a replacement if required.</p><Picker id="command-secondary" label="Replacement Member" optional value={secondary} onChange={changeSecondary} options={memberOptions} /></>}
      {action === 'designate' && <Picker id="command-secondary" label="Alternate Priority" value={secondary} onChange={changeSecondary} options={availableSlots.map(priority => ({ value: String(priority), label: priority === 1 ? 'First Emergency Alternate' : 'Second Emergency Alternate' }))} />}
      {action === 'revoke' && <Picker id="command-target" label="Emergency Alternate" value={target} onChange={changeTarget} options={alternates.flatMap(alternate => alternate.alternateId ? [{ value: alternate.alternateId, label: `${alternate.priority === 1 ? 'First Emergency Alternate' : 'Second Emergency Alternate'}: ${alternate.displayName ?? 'Designated alternate'}` }] : [])} />}
      {action === 'emergency' && <><p>The outgoing leadership assignment ends. An eligible remaining leader stays in authority; otherwise the first, then second emergency alternate is evaluated. If no eligible successor exists, the Team is deactivated. Select the main audit category and describe all circumstances in Reason.</p><Picker id="command-secondary" label="Emergency Type" value={secondary} onChange={changeSecondary} options={[{ value: 'EMERGENCY_LEADERSHIP_SUSPENSION', label: 'Leadership Suspension' }, { value: 'EMERGENCY_UNAVAILABILITY', label: 'Leadership Unavailability' }]} /></>}
      {action === 'lifecycle' && <><Picker id="command-target" label="Lifecycle Action" value={target} onChange={changeTarget} options={lifecycleOptions(team)} />{target === 'ARCHIVED' && <Status error>Archival is permanent, ends current memberships, leadership and alternate assignments, and is blocked while any Project participation remains open. Other Teams and their history are not changed.</Status>}</>}
      {membershipAction && <><Picker id="command-notes-scope" label="Notes Confidentiality" value={notesScope} onChange={value => { setNotesScope(value === 'ORGANIZATIONAL' || value === 'RESTRICTED' ? value : ''); resetConfirmation(); }} options={[...(organizationAuthority ? [{ value: 'ORGANIZATIONAL', label: 'Organizational — administrators may read' }] : []), { value: 'RESTRICTED', label: 'Restricted or mixed security information' }]} /><p>{organizationAuthority ? 'Organizational Notes are immediately available to authorized administrators. Select Restricted for mixed or security-investigation information.' : 'Scoped managers must use Restricted notes. Organizational disclosure requires separate administrator authority.'} Never enter credentials.</p></>}
      <Field id="command-reason" label={membershipAction ? 'Notes' : 'Reason'} required maxLength={500} value={reason} onChange={e => { setReason(e.target.value); resetConfirmation(); }} />
      <div className="field"><label className="team-confirmation"><input type="checkbox" checked={confirmed} onChange={e => setConfirmed(e.target.checked)} /> Confirm This Operation</label></div>
      <div className="organization-actions"><Button intent={action === 'leave' || action === 'revoke' || (action === 'lifecycle' && target === 'ARCHIVED') ? 'danger' : action === 'emergency' || (action === 'lifecycle' && target === 'INACTIVE') ? 'warning' : 'primary'} pending={busy} type="submit" disabled={!hasTarget || !reason.trim() || !confirmed || busy || blocked || (membershipAction && !notesScope)}>Confirm and Submit</Button>{!blocked && <Button intent="secondary" disabled={busy} onClick={cancel}>Cancel Operation</Button>}</div>
    </fieldset>
    {error && <Status error>{error}</Status>}
    {busy && <Status>Submitting operation…</Status>}
    {blocked && <Button intent="secondary" onClick={() => reload()}>Reload Team Before Retrying</Button>}
  </form>;
}
export function TeamOperations({ team, section, reload }: { team: TeamWorkspace; section: Section; reload: (notice?: string) => void }) {
  const [action, setAction] = useState<Action | null>(null);
  if (!team.canManageOperations || !team.canViewRoster || team.lifecycleStatus === 'ARCHIVED') return null;
  const actions: Action[] = section === 'Membership' ? ['join', 'leave'] : section === 'Leadership' ?
    ['appoint', 'replace', ...(team.canViewAlternates ? ['designate', 'revoke'] as const : []), ...((team.canViewLifecycle ?? team.canViewAlternates) ? ['emergency'] as const : [])] : ['lifecycle'];
  return <div><h3>Management Actions</h3>
    {action ? <CommandForm key={action} team={team} action={action} reload={reload} cancel={() => setAction(null)} /> :
      <div className="team-toolbar">{actions.map(item => <Button intent={item === 'leave' || item === 'revoke' ? 'danger' : item === 'emergency' ? 'warning' : 'primary'} key={item} onClick={() => setAction(item)}>{labels[item]}</Button>)}</div>}
  </div>;
}
