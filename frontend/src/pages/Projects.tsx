import { taskDate } from './TaskBoard';
import { laneStyle } from './TaskBoard';
import { ProjectTasks } from './ProjectTasks';
import { Fragment, useEffect, useRef, useState } from 'react';
import type { FormEvent, ReactNode } from 'react';
import { Link, useNavigate, useParams, useSearchParams } from 'react-router';
import { ApiError } from '../api/client';
import { defaultProjectFilters, PROJECT_MAX_OFFSET, PROJECT_PAGE_SIZE, projectsApi, projectStatuses, projectStatusLabel, validProjectId } from '../api/projects';
import type { AssistantProject, ProjectDescription, ProjectFilters, ProjectOverview, ProjectSummary } from '../api/projects';
import { AssistantDraftProposal, CreateProject, ProjectSetup } from './ProjectSetup';
import { ProjectLifecycle } from './ProjectLifecycle';
import { ProjectSupport } from './ProjectSupport';
import { setupApi } from '../api/projectSetup';
import type { SetupContext } from '../api/projectSetup';
import { supportApi } from '../api/projectSupport';
import { teamApi } from '../api/teams';
import { AllocatedTeams, ProjectStatusBadge, ProjectTiles } from './ProjectPresentation';
import { BackToProjects } from './ProjectSupportShared';
import { Button, Field, PageHeading, Status } from '../components/ui';

type Page = { projects: ProjectSummary[]; total: number };
type ReadState<T> = { kind: 'loading' } | { kind: 'ready'; value: T } | { kind: 'error'; message: string };
function failure(cause: unknown) {
  if (cause instanceof ApiError && [403, 404].includes(cause.status)) return 'Project information is unavailable within your current authorization.';
  return 'Unable to load project information. Try again.';
}
function useRead<T>(load: (signal: AbortSignal) => Promise<T>) {
  const [state, setState] = useState<ReadState<T>>({ kind: 'loading' });
  useEffect(() => {
    const controller = new AbortController();
    void load(controller.signal).then(value => {
      if (!controller.signal.aborted) setState({ kind: 'ready', value });
    }).catch(cause => {
      if (!controller.signal.aborted) setState({ kind: 'error', message: failure(cause) });
    });
    return () => controller.abort();
  }, [load]);
  return state;
}
function Result<T>({ state, children }: { state: ReadState<T>; children: (value: T) => ReactNode }) {
  if (state.kind === 'loading') return <Status>Loading projects…</Status>;
  if (state.kind === 'error') return <Status error>{state.message}</Status>;
  return <>{children(state.value)}</>;
}
function Dates({ project }: { project: Pick<ProjectSummary, 'startDate' | 'endDate'> }) {
  return <><dt>Start Date</dt><dd>{project.startDate ? taskDate(project.startDate) : 'Not scheduled'}</dd><dt>End Date</dt><dd>{project.endDate ? taskDate(project.endDate) : 'Not scheduled'}</dd></>;
}
function ProjectList({ page, offset, onPage, select }: { page: Page; offset: number; onPage: (offset: number) => void; select?: (id: string) => void }) {
  return <><ProjectTiles items={page.projects.map(project => {
    const content = <><span><strong>{project.name}</strong><span className="team-card-subtitle"><ProjectStatusBadge value={project.status}/></span></span>
      <span className="project-card-dates"><strong>Start Date</strong><span>{project.startDate ? taskDate(project.startDate) : 'Not scheduled'}</span><strong>End Date</strong><span>{project.endDate ? taskDate(project.endDate) : 'Not scheduled'}</span></span></>;
    return {id:project.projectId,content:select ? <Button className="team-card-link" intent="plain" aria-label={project.name} onClick={() => select(project.projectId)}>{content}</Button>
        : <Link tabIndex={0} className="team-card-link" aria-label={project.name} to={`/projects/${encodeURIComponent(project.projectId)}`}>{content}</Link>};
  })}/>
    <div className="team-pagination" role="group" aria-label="Project pagination">
      <Button intent="secondary" disabled={offset === 0} onClick={() => onPage(Math.max(0, offset - PROJECT_PAGE_SIZE))}>Previous Projects</Button>
      <span>Page {Math.floor(offset / PROJECT_PAGE_SIZE) + 1} · {page.total} matching projects</span>
      <Button intent="secondary" disabled={offset + PROJECT_PAGE_SIZE >= page.total || offset + PROJECT_PAGE_SIZE > PROJECT_MAX_OFFSET} onClick={() => onPage(offset + PROJECT_PAGE_SIZE)}>Next Projects</Button>
    </div></>;
}
function PortfolioPage({ filters, offset, onPage }: { filters: ProjectFilters; offset: number; onPage: (offset: number) => void }) {
  const [load] = useState(() => (signal: AbortSignal) => projectsApi.portfolio(filters, offset, signal));
  return <Result state={useRead(load)}>{page => <ProjectList page={page} offset={offset} onPage={onPage} />}</Result>;
}
export function Projects() {
  const navigate = useNavigate();
  const [creating, setCreating] = useState(false);
  const capability = useRead(projectsApi.capabilities);
  const [filters, setFilters] = useState(defaultProjectFilters);
  const [applied, setApplied] = useState(defaultProjectFilters);
  const [offset, setOffset] = useState(0);
  const [revision, setRevision] = useState(0);
  const [error, setError] = useState('');
  function apply(event: FormEvent) {
    event.preventDefault();
    if (filters.from && filters.to && filters.from > filters.to) { setError('The start of the date range must not follow its end.'); return; }
    setError(''); setApplied({ ...filters, query: filters.query.trim() }); setOffset(0); setRevision(value => value + 1);
  }
  if (creating && capability.kind === 'ready' && capability.value.canCreate) return <div className="project-workspace"><PageHeading>Projects</PageHeading><Button intent="secondary" onClick={() => setCreating(false)}>Back to Projects</Button><CreateProject close={() => setCreating(false)} /></div>;
  return <div className="project-workspace"><PageHeading>Projects</PageHeading><section className="panel team-panel">
    <div className="team-section-nav"><Button tabIndex={0} intent="secondary" onClick={() => void navigate('/projects/assigned')}>Assigned Projects</Button><Button tabIndex={0} intent="secondary" onClick={() => void navigate('/projects/reports')}>Project Reports</Button><Button tabIndex={0} intent="secondary" onClick={() => void navigate('/projects/inbox')}>Project Inbox</Button></div>
    {capability.kind === 'ready' && capability.value.canCreate && <Button onClick={() => setCreating(true)}>Create New Project</Button>}
    <form className="team-toolbar" onSubmit={apply}>
      <Field id="project-search" label="Project Name" value={filters.query} maxLength={200} onChange={event => setFilters({ ...filters, query: event.target.value })} />
      <div className="field"><label htmlFor="project-status">Status</label><select id="project-status" value={filters.status} onChange={event => setFilters({ ...filters, status: event.target.value as ProjectFilters['status'] })}><option value="">All Statuses</option>{projectStatuses.map(status => <option key={status} value={status}>{projectStatusLabel(status)}</option>)}</select></div>
      <Field id="project-from" label="From Date" type="date" value={filters.from} onChange={event => setFilters({ ...filters, from: event.target.value })} />
      <Field id="project-to" label="To Date" type="date" value={filters.to} onChange={event => setFilters({ ...filters, to: event.target.value })} />
      <div className="field"><label htmlFor="project-sort">Sort By</label><select id="project-sort" value={filters.sort} onChange={event => setFilters({ ...filters, sort: event.target.value as ProjectFilters['sort'] })}><option value="NAME">Name</option><option value="START">Start Date</option><option value="UPDATED">Recently Updated</option></select></div>
      <Button type="submit">Search Projects</Button><Button intent="secondary" onClick={() => { setFilters(defaultProjectFilters); setApplied(defaultProjectFilters); setOffset(0); setError(''); setRevision(value => value + 1); }}>Clear Filters</Button>
    </form>{error && <Status error>{error}</Status>}
    <PortfolioPage key={`${offset}-${revision}`} filters={applied} offset={offset} onPage={setOffset} />
  </section></div>;
}
function Description({ projectId, mode }: { projectId: string; mode: 'draft' | 'operational' }) {
  const [load] = useState(() => (signal: AbortSignal) => projectsApi[mode](projectId, signal));
  return <Result state={useRead(load)}>{(project: ProjectDescription) => <><h3>Description</h3><p className="project-description">{project.description || 'No description provided.'}</p></>}</Result>;
}
function TeamLeadership({ id }: { id: string }) {
  const [load] = useState(() => (signal: AbortSignal) => teamApi.workspace(id, 0, signal));
  const state = useRead(load);
  return <span className="project-team-leader">Team Lead: {state.kind === 'ready' && Array.isArray(state.value.leaders) ? state.value.leaders.map(leader => leader.displayName).join(', ') || 'No Current Team Lead' : 'Team Leadership Not Available'}</span>;
}
function PendingLeadership({ id, reload }: { id: string; reload: () => void }) {
  const [load] = useState(() => (signal: AbortSignal) => setupApi.context(id, signal));
  const state = useRead(load);
  if (state.kind !== 'ready') return null;
  const c: SetupContext = state.value;
  return <>{(c.canAppointPm || c.canAppointPad || c.canManage || c.canAllocatePad || c.teams?.length > 0) && <section className="panel team-panel"><h2>Project Leadership</h2><dl className="project-dates">
    {(c.canAppointPm || c.canManage || c.canAllocatePad) && <><dt>Project Manager</dt><dd>{c.pmName ?? 'Not Appointed'}</dd></>}
    {(c.canAppointPad || c.canManage || c.canAllocatePad) && <><dt>PAD Manager</dt><dd>{c.padName ?? 'Not Appointed'}</dd></>}
    {c.canManage&&<><dt>Acceptance Recipient</dt><dd>{c.recipientName??'Not Designated'}</dd></>}
  </dl><AllocatedTeams teams={c.teams??[]} detail={team=><TeamLeadership id={team.id}/>}/></section>}
    <ProjectSetup id={id} reload={reload} context={c} direct />
  </>;
}
function OperationalLeadership({ id }: { id: string }) {
  const [load] = useState(() => (signal: AbortSignal) => supportApi.context(id, signal));
  const state = useRead(load);
  if (state.kind !== 'ready') return null;
  const management = state.value.management ?? [];
  const teams = state.value.teams ?? [];
  if (!management.length && !teams.length) return null;
  return <section className="panel team-panel"><h2>Project Leadership</h2><dl className="project-dates">
    {management.map(m => <Fragment key={m.scope}><dt>{m.scope === 'PM' ? 'Project Manager' : 'PAD Manager'}</dt><dd>{m.incumbentName ?? 'Not Appointed'}</dd></Fragment>)}
  </dl><AllocatedTeams teams={teams.map(t=>({id:t.participationId,name:t.name,function:t.kind}))}/></section>;
}
function Overview({ id, reload, showWorkflow, openWorkflow, showSupport, openSupport }: { id: string; reload: () => void; showWorkflow: boolean; openWorkflow: () => void; showSupport: boolean; openSupport: () => void }) {
  const [searchParams] = useSearchParams();
  const [load] = useState(() => (signal: AbortSignal) => projectsApi.overview(id, signal));
  return <Result state={useRead(load)}>{(project: ProjectOverview) => <><PageHeading>{project.name}</PageHeading>
    <section className="panel team-panel"><h2>Overview</h2><dl className="project-dates"><dt>Status</dt><dd>{project.status === 'IN_PROGRESS'
      ? <span className="project-decision-badge" style={{...laneStyle(project.status), color:'inherit'}}>{projectStatusLabel(project.status)}</span>
      : <ProjectStatusBadge value={project.status}/>}</dd><Dates project={project} /></dl>
      {project.canReadDraft === true && <Description projectId={id} mode="draft" />}
      {project.canReadDraft !== true && project.canReadOperational === true && <Description projectId={id} mode="operational" />}
    </section>{project.status !== 'PENDING_SETUP' && <ProjectTasks key={searchParams.get("task") ?? ""} project={project} initialTask={searchParams.get("task") ?? undefined} />}{project.status === 'PENDING_SETUP' ? <PendingLeadership id={id} reload={reload} /> : <OperationalLeadership id={id} />}<div className="team-section-nav">
      {project.status !== 'PENDING_SETUP' && !showWorkflow && <Button onClick={openWorkflow}>Open Project Workflow</Button>}
      {!showSupport && <Button intent="secondary" onClick={openSupport}>Open Project Support</Button>}
    </div>{project.status !== 'PENDING_SETUP' && (showWorkflow ? <ProjectLifecycle id={id} reload={reload} /> : null)}{showSupport ? <ProjectSupport id={id} reload={reload}/> : null}</>}</Result>;
}
export function ProjectDetails() {
  const { projectId = '' } = useParams();
  const workspace = useRef<HTMLDivElement>(null);
  useEffect(() => { workspace.current?.focus(); }, [projectId]);
  const [workflowProject, setWorkflowProject] = useState('');
  const [supportProject, setSupportProject] = useState('');
  const [revision, setRevision] = useState(0);
  return <div ref={workspace} tabIndex={-1} className="project-workspace"><div className="team-section-nav"><BackToProjects /><Button intent="secondary" onClick={() => setRevision(value => value + 1)}>Reload Project</Button></div>
    {validProjectId(projectId) ? <Overview key={`${projectId}-${revision}`} id={projectId} reload={() => setRevision(value => value + 1)} showWorkflow={workflowProject === projectId} openWorkflow={() => setWorkflowProject(projectId)} showSupport={supportProject===projectId} openSupport={()=>setSupportProject(projectId)} /> : <Status error>Invalid project identifier.</Status>}</div>;
}
function AssignedPage({ offset, onPage, select }: { offset: number; onPage: (offset: number) => void; select: (id: string) => void }) {
  const [load] = useState(() => (signal: AbortSignal) => projectsApi.assigned(offset, signal));
  return <Result state={useRead(load)}>{page => <ProjectList page={page} offset={offset} onPage={onPage} select={select} />}</Result>;
}
function AssignedDetail({ id, reload }: { id: string; reload: () => void }) {
  const [load] = useState(() => (signal: AbortSignal) => projectsApi.assistant(id, signal));
  return <Result state={useRead(load)}>{(project: AssistantProject) => <><h3>{project.name}</h3><dl className="project-dates"><dt>Status</dt><dd><ProjectStatusBadge value={project.lifecycleStatus ?? project.setupStatus}/></dd><Dates project={project} /></dl><h4>Description</h4><p className="project-description">{project.description || 'No description provided.'}</p>{project.setupStatus === 'PENDING_SETUP' && <AssistantDraftProposal project={project} reload={reload} />}</>}</Result>;
}
export function AssignedProjects() {
  const [offset, setOffset] = useState(0);
  const [selected, setSelected] = useState<string | null>(null);
  const [revision, setRevision] = useState(0);
  return <section className="panel team-panel"><h2>Assigned Projects</h2>
    <div className="team-section-nav">{selected && <Button intent="secondary" onClick={() => setSelected(null)}>Back to Assigned Projects</Button>}
      <Button intent="secondary" onClick={() => setRevision(value => value + 1)}>Reload Assigned Projects</Button></div>
    {selected ? <AssignedDetail key={`${selected}-${revision}`} id={selected} reload={() => setRevision(value => value + 1)} /> : <AssignedPage key={`${offset}-${revision}`} offset={offset} onPage={setOffset} select={id => { if (validProjectId(id)) setSelected(id); }} />}
  </section>;
}
export function AssignedProjectsPage() {
  return <div className="project-workspace"><PageHeading>Project Management Assistant</PageHeading><BackToProjects /><AssignedProjects /></div>;
}
