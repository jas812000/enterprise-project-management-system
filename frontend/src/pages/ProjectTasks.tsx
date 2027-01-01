import { CorrectionField, TaskWorkflow, ReviewerManagement } from './TaskWorkflow';
import { TaskBoard, moveFor, taskDate, taskStatus } from './TaskBoard';
import { TaskReports } from './TaskReports';
import { useEffect, useState } from 'react';
import { ApiError } from '../api/client';
import { projectStatusLabel as label, type ProjectOverview } from '../api/projects';
import { supportApi, type Team } from '../api/projectSupport';
import { teamApi, ROSTER_PAGE_SIZE, type TeamMember } from '../api/teams';
import { taskApi, type Card, type ReviewTeam, type Detail, type Deficiency } from '../api/tasks';
import { useFeedback } from '../components/useFeedback';
import { Button, Field, Status } from '../components/ui';

function control(color: string) {
  return { backgroundColor: color, borderColor: color, color: '#fff' };
}

type Save = (action: () => Promise<unknown>) => void;
function message(error: unknown) {
  if (error instanceof ApiError) {
    if ([409, 412].includes(error.status)) return 'The task may have changed. Reload tasks before trying again.';
    if ([403, 404].includes(error.status)) return 'This task or action is unavailable for your account.';
    if ([400,422].includes(error.status)) return 'Check required fields, the current task status and any unfinished prerequisites.';
    if (error.status === 0) return 'Connection lost. Reload tasks to check whether your changes were saved.';
  }
  return 'The request failed. Check the task status, dates and permissions, then reload tasks.';
}

function initialFilters(params?: URLSearchParams) {
  const team=params?.get('team') ?? '';
  const column=params?.get('column') ?? '';
  const filters=new URLSearchParams();
  if (/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(team)) filters.set('team',team);
  if (['ACTIVE_REVIEW','ON_HOLD','RETURNED','CANCELLED','RECOVERY'].includes(column)) filters.set('column',column);
  if (column==='CANCELLED') filters.set('includeCancelled','true');
  return filters.toString() ? '&'+filters.toString() : '';
}

export function ProjectTasks({ project, initialTask, initialView }: {
  project: ProjectOverview; initialTask?:string; initialView?:URLSearchParams
}) {
  const view=initialView?.get('view') ?? '';
  useEffect(()=>{
    if (initialTask || ['teams','board','list'].includes(view)) {
      document.getElementById('project-task-entry')?.focus();
    }
  },[initialTask,view]);
  const [grouped, group] = useState(view==='teams');
  const [list, showList] = useState(view==='list');
  const [query, filter] = useState(()=>initialFilters(initialView));
  const [open, setOpen] = useState(Boolean(initialTask) || ['teams','board','list'].includes(view));
  const [revision, refresh] = useState(0);
  const [offset, move] = useState(0);
  const [saved, confirm] = useState(false);
  useEffect(() => {
    if (!saved) return;
    const timer = window.setTimeout(() => confirm(false), 5000);
    return () => window.clearTimeout(timer);
  }, [saved, revision]);
  function reload(success = false, next = offset) {
    confirm(success);
    move(next);
    refresh(n => n + 1);
  }
  return <section className="panel team-panel" aria-label="Project tasks">
    <div className="team-section-nav">
      <Button id="project-task-entry" aria-expanded={open} onClick={() => { setOpen(!open); confirm(false); }}>{open ? 'Close Tasks' : 'Open Tasks'}</Button>
    </div>
    {open && <><h2>Tasks</h2>{saved && <Status success>Task saved.</Status>}
      <TaskList {...{ grouped, group, list, showList, query, filter }} key={revision} project={project} initialTask={revision===0 ? initialTask : undefined} offset={offset} reload={reload} /></>}
  </section>;
}

async function activeMember(teamId: string, actor: string, signal: AbortSignal) {
  for (let offset = 0; !signal.aborted; offset += ROSTER_PAGE_SIZE) {
    const team = await teamApi.workspace(teamId, offset, signal);
    if (!team.canViewRoster || !team.members) return false;
    if (team.members.some(m => m.active && m.userId === actor)) return true;
    if (team.members.length < ROSTER_PAGE_SIZE || offset + ROSTER_PAGE_SIZE >= team.memberCount) break;
  }
  return false;
}

type ListProps = { grouped: boolean; group: (v: boolean) => void; list: boolean; showList: (v: boolean) => void;
  initialTask?:string; query: string; filter: (v: string) => void; project: ProjectOverview; offset: number; reload: (success?: boolean, next?: number) => void };
function TaskList({ project, offset, reload, grouped, group, list, showList, query, filter, initialTask }: ListProps) {
  const id = project.projectId;
  const [eligible, setEligible] = useState<string[]>([]);
  const [actor, setActor] = useState('');
  const params = new URLSearchParams(query);
  const forcedList = params.has('includeCancelled');
  const [page, setPage] = useState<{ cards: Card[]; total: number; reviewTeams?:ReviewTeam[]; openDeficiencies?:Deficiency[] }>();
  const [teams, setTeams] = useState<Team[]>([]);
  const [choice, choose] = useState<Card | 'new'>();
  const [loadError, setLoadError] = useState('');
  const [error, fail] = useFeedback();
  const [busy, pending] = useState(false);
  const writable = ['PLANNED', 'IN_PROGRESS', 'RETURNED'].includes(project.status);
  useEffect(() => {
    const controller = new AbortController();
    const signal = controller.signal;
    void taskApi.page(id, offset, signal, query).then(result => {
      if (signal.aborted) return;
      setPage(result);
      if (initialTask) {
        void taskApi.read(id,initialTask,signal).then(async detail=>{
          for (let at=0; !signal.aborted; at+=25) {
            const linked=await taskApi.page(id,at,signal,'&includeCancelled=true&search='+encodeURIComponent(detail.title));
            const target=linked.cards.find(c=>c.task_id===initialTask);
            if (target && !signal.aborted) {choose(target);return;}
            if (at+25>=linked.total || !linked.cards.length) break;
          }
          if (!signal.aborted) fail('This linked task is unavailable.');
        }).catch(()=>{if (!signal.aborted) fail('This linked task is unavailable.');});
      }
      if (writable || project.status === 'ON_HOLD') {
        void supportApi.context(id, signal).then(context => {
          if (signal.aborted) return;
          setActor(context.actorId);
          if (writable) {
            const ids = new Set(result.cards.filter(c => !c.assignee_id && c.lifecycle_status_code === 'TO_DO').map(c => c.team_id));
            for (const teamId of ids) {
              void activeMember(teamId, context.actorId, signal).then(ok => {
                if (ok && !signal.aborted) setEligible(previous => [...previous, teamId]);
              }).catch(() => { /* Unverified membership cannot claim a card. */ });
            }
          }
          setTeams(context.teams.filter(t => t.kind === 'DEVELOPMENT'));
        }).catch(() => { if (!signal.aborted) fail('Team options are unavailable. Reload tasks to retry.'); });
      }
    }).catch(e => { if (!signal.aborted) setLoadError(message(e)); });
    return () => controller.abort();
  }, [id, offset, writable, project.status, query, initialTask, fail]);
  const save: Save = action => {
    if (busy) return;
    pending(true);
    fail('');
    void action().then(() => reload(true, choice === 'new' ? 0 : offset))
      .catch(e => { pending(false); fail(message(e)); });
  };
  return <>
    {!choice && page?.reviewTeams?.length ?
      <details className="panel team-panel"><summary><strong>Reviewer Management</strong></summary>
        {page.reviewTeams.map(c => <ReviewerManagement key={c.team_id} card={c} {...{id,actor,save,busy}}/>)}</details> : null}
    <div className="team-section-nav">
      <Button style={control('#17365d')} disabled={busy} intent="secondary" onClick={() => reload()}>Reload Tasks</Button>
      {choice && <Button style={control('#17365d')} disabled={busy} intent="secondary" onClick={() => { choose(undefined); fail(''); }}>Back to Task List</Button>}
      {!choice && writable && teams.length > 0 && <Button disabled={busy} onClick={() => choose('new')}>Create Task</Button>}
    </div>
    {error && <Status error>{error}</Status>}
    {project.status === "ON_HOLD" && <Status warning>New tasks cannot be created while the project is on hold.</Status>}
    {!page && (loadError ? <Status error>{loadError}</Status> : <Status>Loading tasks…</Status>)}
    {page && !choice && <>
      <TaskReports project={id} />
      {params.has('team') && <p>Team filter active for {page.cards[0]?.team_name ?? 'Selected team'}. Clear Filters to see all teams.</p>}
      <p>{page.total ? (offset + 1) + '–' + (offset + page.cards.length) + ' of ' + page.total + ' tasks' : query ? 'No tasks match these filters.' : 'No active tasks found.'}</p>
      <form className="team-section-nav" onSubmit={e => {
        e.preventDefault();
        const data = new FormData(e.currentTarget);
        const next = new URLSearchParams();
        const team=params.get('team');
        if (team) next.set('team',team);
        for (const name of ['search','sort','column']) {
          const value = String(data.get(name) ?? '').trim();
          if (value) next.set(name,value);
        }
        if (['ALL','CANCELLED'].includes(next.get('column') ?? '')) next.set('includeCancelled','true');
        if (next.get('column') === 'ALL') next.delete('column');
        filter('&' + next.toString());
        reload(false,0);
      }}>
        <Field id="task-query" label="Search Tasks" name="search" maxLength={200} defaultValue={params.get('search') ?? ''} />
        <div className="field"><label htmlFor="task-sort">Sort Tasks</label>
          <select id="task-sort" name="sort" defaultValue={params.get('sort') ?? 'DUE'}>
            {['DUE','START','PRIORITY','TITLE','UPDATED'].map(v => <option key={v} value={v}>{label(v)}</option>)}
          </select></div>
        <div className="field"><label htmlFor="task-column">Task Status</label>
          <select id="task-column" name="column" defaultValue={params.get('column') ?? (forcedList ? 'ALL' : '')}>
            {Object.entries({'':'All Active Tasks',ACTIVE_AWAITING:'Awaiting Assignment',RECOVERY:'Assignment Recovery Required',ACTIVE_ASSIGNED:'Assigned',
              ACTIVE_PROGRESS:'In Progress',ON_HOLD:'On Hold',ACTIVE_REVIEW:'In Review',RETURNED:'Returned for Correction',
              COMPLETED:'Completed',CANCELLED:'Cancelled',ALL:'All Tasks Including Cancelled'}).map(([value,name]) =>
              <option key={value} value={value}>{name}</option>)}
          </select></div>
        <div className="team-section-nav">
        <Button type="submit" disabled={busy}>Apply Filters</Button>
        <Button style={control('#9a4709')} disabled={busy} intent="secondary" onClick={() => { filter(''); reload(false,0); }}>Clear Filters</Button>
        {!forcedList && <Button style={control('#0f766e')} intent="secondary" onClick={() => showList(!list)}>{list ? 'Show Board' : 'Show List'}</Button>}
        {!forcedList && !list && <Button style={control(grouped ? '#4c1d95' : '#6d28d9')} intent="secondary" aria-pressed={grouped} onClick={() => group(!grouped)}>{grouped && <span aria-hidden="true">✓ </span>}Group by Team</Button>}
        </div>
      </form>
      {!forcedList && !list && page.total > 25 && <p>Column counts reflect this page.</p>}

      {forcedList && <h3>{params.get('column') === 'CANCELLED' ? 'Cancelled Tasks' : 'All Tasks Including Cancelled'}</h3>}
      <TaskBoard {...{ eligible, actor, grouped, busy, choose }} list={list || forcedList} cards={page.cards} status={project.status}
        move={(card, operation) => save(() => operation === 'SELECT'
          ? taskApi.assign(id, card, {action:'select'}) : taskApi.transition(id, card, operation))} />
      <div className="team-section-nav">
        {offset > 0 && <Button disabled={busy} onClick={() => reload(false, offset - 25)}>Previous Tasks</Button>}
        {offset + 25 < page.total && <Button disabled={busy} onClick={() => reload(false, offset + 25)}>Next Tasks</Button>}
      </div>
    </>}
    {choice === 'new' ? <Editor {...{ project, teams, busy, save }} deficiencies={page?.openDeficiencies} /> :
      choice && <TaskDetail key={choice.task_id} {...{ project, teams, busy, save, writable, choose }} card={choice} deficiencies={page?.openDeficiencies} />}
  </>;
}

type Props = { project: ProjectOverview; teams: Team[]; busy: boolean; save: Save };
function Editor({ project, teams, busy, save, task, cancel, deficiencies }: Props & { task?: Detail; cancel?: () => void; deficiencies?:Deficiency[] }) {
  const [issues, report] = useState<string[]>([]);
  const [start, change] = useState(task?.start_date ?? '');
  return <form noValidate className="team-panel" onSubmit={event => {
    event.preventDefault();
    const data = new FormData(event.currentTarget);
    const get = (key: string) => String(data.get(key) ?? '').trim();
    const corrective = !task && project.status === 'RETURNED';
    const fields = { ...(corrective ? {deficiencyId:get('deficiency')} : {}), title: get('title'), description: get('description'), priorityCode: get('priority'), startDate: start, dueDate: get('due') };
    const errors: string[] = [];
    if (corrective && !get('deficiency')) errors.push('Choose an open deficiency for this corrective task.');
    if (!task && !get('team')) errors.push('Choose a development team.');
    if (!fields.title) errors.push('Enter a task title.');
    for (const [name, date] of [['Start Date', start], ['Due Date', fields.dueDate]] as const) {
      if (!date) errors.push('Enter a valid ' + name + '.');
      else if (project.startDate && date < project.startDate)
        errors.push(name + ' cannot be before the project start date of ' + taskDate(project.startDate) + '.');
      else if (project.endDate && date > project.endDate)
        errors.push(name + ' cannot be after the project end date of ' + taskDate(project.endDate) + '.');
    }
    if (start && fields.dueDate && fields.dueDate < start)
      errors.push('Due Date must be on or after the task start date of ' + taskDate(start) + '.');
    report(errors);
    if (errors.length) return;
    save(() => task ? taskApi.update(project.projectId, task.task_id, task.version, fields)
      : taskApi.create(project.projectId, get('team'), fields));
  }}>
    <h3>{task ? 'Edit Task' : 'New Task'}</h3>
    {!task && <div className="field"><label htmlFor="task-team">Development Team</label>
      <select id="task-team" name="team" required defaultValue=""><option value="">Choose a team</option>
        {teams.map(t => <option key={t.participationId} value={t.participationId}>{t.name}</option>)}</select></div>}
    {!task && project.status === 'RETURNED' && <CorrectionField id={project.projectId} provided={deficiencies}/>}
    <Field id="task-title"  name="title" label="Task Title" required pattern=".*\S.*" maxLength={200} defaultValue={task?.title} />
    <div className="field"><label htmlFor="task-description">Description</label>
      <textarea id="task-description" name="description" rows={4} maxLength={10000} defaultValue={task?.description ?? ''} /></div>
    <div className="field"><label htmlFor="task-priority">Priority</label>
      <select id="task-priority" name="priority" defaultValue={task?.priority_code ?? 'MEDIUM'}>
        {['LOW','MEDIUM','HIGH','CRITICAL'].map(value => <option key={value} value={value}>{label(value)}</option>)}</select></div>
    <Field id="task-start" label="Start Date" type="date" required value={start} min={project.startDate ?? undefined}
      max={project.endDate ?? undefined} onChange={e => change(e.target.value)} />
    <Field id="task-due" label="Due Date" type="date" name="due" required defaultValue={task?.due_date}
      min={start && (!project.startDate || start > project.startDate) ? start : project.startDate ?? undefined} max={project.endDate ?? undefined} />
    {issues.map(issue => <Status key={issue} error>{issue}</Status>)}
    <div className="team-section-nav">
      <Button type="submit" pending={busy} pendingLabel="Saving…">Save Task</Button>
      {cancel && <Button style={control('#9a4709')} intent="secondary" disabled={busy} onClick={cancel}>Cancel Edit</Button>}
    </div>
  </form>;
}

function TaskDetail(props: Props & { card: Card; writable: boolean; choose:(c:Card)=>void; deficiencies?:Deficiency[] }) {
  const { project, teams, busy, save, card } = props;
  const [detail, load] = useState<Detail>();
  const [members, roster] = useState<TeamMember[]>([]);
  const [error, fail] = useState('');
  const [assigning, toggle] = useState(false);
  const [editing, edit] = useState(false);
  const [person, select] = useState('');
  const [reason, explain] = useState('');
  const [actor, identify] = useState('');
  const [lead, leadership] = useState(false);
  useEffect(() => {
    const controller = new AbortController();
    const signal = controller.signal;
    async function read() {
      const task = await taskApi.read(project.projectId, card.task_id, signal);
      if (signal.aborted) return;
      if (task.task_id !== card.task_id || task.version !== card.version) {
        fail('This task changed. Reload tasks to see its latest version.');
        return;
      }
      load(task);
      const people: TeamMember[] = [];
      const context = await supportApi.context(project.projectId, signal);
      if (signal.aborted) return;
      identify(context.actorId);
      for (let offset = 0; !signal.aborted; offset += ROSTER_PAGE_SIZE) {
        const team = await teamApi.workspace(card.team_id, offset, signal);
        if (signal.aborted) return;
        if (!team.canViewRoster || !team.members) return;
        leadership(Boolean(team.leaders?.some(l => l.userId === context.actorId)));
        people.push(...team.members.filter(m => m.active));
        if (team.members.length < ROSTER_PAGE_SIZE || offset + ROSTER_PAGE_SIZE >= team.memberCount) break;
      }
      if (!signal.aborted) roster(people);
    }
    void read().catch(e => { if (!signal.aborted) fail(message(e)); });
    return () => controller.abort();
  }, [project.projectId, card]);
  if (!detail) return error ? <Status error>{error}</Status> : <Status>Loading task…</Status>;
  const writable = props.writable && (project.status !== 'RETURNED' || Boolean(detail.deficiency_event_id));
  const manage = lead || teams.some(t => t.participationId === detail.participation_id);
  const available = writable && !card.recovery_required && !card.assignee_id && card.lifecycle_status_code === 'TO_DO';
  const transition = writable && !card.blocked ? moveFor(card,actor,project.status) : undefined;
  const canEdit = writable && manage && ['TO_DO','IN_PROGRESS','RETURNED'].includes(card.lifecycle_status_code);
  const canAssign = manage && (available || (card.assignee_id && (writable || project.status === 'ON_HOLD')
    && !['COMPLETED','CANCELLED','IN_REVIEW'].includes(card.lifecycle_status_code)));
  const assignee = members.find(m => m.userId === card.assignee_id);
  if (editing) return <Editor {...props} task={detail} cancel={() => edit(false)} />;
  return <>
    <h3>{detail.title}</h3>

    <p>{detail.description || 'No description provided.'}</p>
    <dl className="project-dates task-facts">
      <dt>Team</dt><dd>{card.team_name}</dd>
      {detail.deficiency_event_id && <><dt>Corrective Task</dt><dd>{props.deficiencies?.find(d=>
        d.event_id===detail.deficiency_event_id)?.required_correction || 'Project deficiency'}</dd></>}
      {card.lifecycle_status_code === 'COMPLETED' ? <><dt>Completed By</dt><dd>{card.completed_by || 'Unavailable'}</dd></> : <><dt>Assigned To</dt><dd>{card.recovery_required ? 'Recovery required' : card.assignee_id ? assignee?.displayName ?? 'Assigned' : 'Unassigned'}</dd></>}
      <dt>Status</dt><dd>{taskStatus(card)}</dd>
      <dt>Priority</dt><dd>{label(detail.priority_code)}</dd>
      <dt>Start Date</dt><dd>{taskDate(detail.start_date)}</dd><dt>Due Date</dt><dd>{taskDate(detail.due_date)}</dd>
    </dl>
    {error && <Status warning>Team information is unavailable.</Status>}
    {!assigning && <TaskWorkflow id={project.projectId} status={project.status} navigate={props.choose}
      {...{card,detail,actor,members,lead,manage,busy,save}}>
      {transition && <Button style={control('#2563eb')} disabled={busy}
        onClick={()=>save(()=>taskApi.transition(project.projectId,card,transition.operation))}>{transition.title}</Button>}
      {canAssign && members.length > 0 && !assigning && <Button style={control('#0f766e')} intent="secondary" disabled={busy}
        onClick={() => toggle(true)}>{card.assignee_id ? 'Reassign Task' : 'Assign Task'}</Button>}
      {canEdit && !assigning && <Button style={control('#2563eb')} disabled={busy} onClick={() => edit(true)}>Edit Task</Button>}
      {!assigning && available && members.some(m => m.userId === actor) &&
        <Button style={control('#0f766e')} disabled={busy} onClick={() => save(() => taskApi.assign(project.projectId, card, { action: 'select' }))}>Assign to Me</Button>}
    </TaskWorkflow>}
    {assigning && canAssign && members.length > 0 && <div style={{display:"grid", gap:"1rem"}}>
      <div className="field"><label htmlFor="task-person">Team Member</label>
        <select id="task-person" value={person} onChange={e => select(e.target.value)}>
          <option value="">Choose a team member</option>
          {members.filter(m => m.userId !== card.assignee_id).map(m => <option key={m.userId} value={m.userId}>{m.displayName}</option>)}
        </select></div>
      {card.assignee_id && <Field id="task-reason" label="Reassignment Reason" maxLength={2000} value={reason} onChange={e => explain(e.target.value)} />}
      <div className="team-section-nav"><Button style={control('#0f766e')} disabled={!person || Boolean(card.assignee_id && !reason.trim())} pending={busy}
        onClick={() => save(() => taskApi.assign(project.projectId, card, card.assignee_id
          ? { action: 'reassign', assigneeId: person, reason: reason.trim() }
          : { action: 'assign', assigneeId: person }))}>{card.assignee_id ? 'Reassign Task' : 'Assign Task'}</Button>
        <Button style={control('#9a4709')} intent="secondary" disabled={busy} onClick={() => { toggle(false); select(''); explain(''); }}>Cancel</Button></div>
    </div>}
  </>;
}
