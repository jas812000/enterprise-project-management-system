import { StakeholderAssignments } from "./Stakeholders";
import { taskDate } from './TaskBoard';
import { laneStyle } from './TaskBoard';
import { ProjectTasks } from './ProjectTasks';
import { Fragment, useCallback, useEffect, useRef, useState } from 'react';
import type { FormEvent, ReactNode } from 'react';
import { Link, useLocation, useNavigate, useParams, useSearchParams } from 'react-router';
import { ApiError } from '../api/client';
import { deliveryProject, deliveryProjects, deliveryStages, filteredAssignedProjects, defaultProjectFilters, PROJECT_MAX_OFFSET, PROJECT_PAGE_SIZE, projectsApi, projectStatuses, projectStatusLabel, validProjectId } from '../api/projects';
import type { AssistantProject, DeliveryStage, ProjectStatus, ProjectDescription, ProjectFilters, ProjectOverview, ProjectSummary, ViewerCandidate } from '../api/projects';
import { AssistantDraftProposal, CreateProject, ProjectSetup } from './ProjectSetup';
import { ProjectLifecycle } from './ProjectLifecycle';
import { ProjectSupport } from './ProjectSupport';
import { setupApi } from '../api/projectSetup';
import type { SetupContext } from '../api/projectSetup';
import { supportApi } from '../api/projectSupport';
import { employeeApi } from '../api/employees';
import { teamApi } from '../api/teams';
import { AggregateProgress, AllocatedTeams, ProjectStatusBadge, ProjectTiles } from './ProjectPresentation';
import { BackToProjects } from './ProjectSupportShared';
import { DashboardDonut, statusColors } from '../components/DashboardVisuals';
import { AssignedSummary } from './DepartmentDashboard';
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
function ProjectList({ page, offset, onPage, select, aggregate=false }: { page: Page; offset: number; onPage: (offset: number) => void; select?: (id: string) => void; aggregate?:boolean }) {
  return <><ProjectTiles items={page.projects.map(project => {
    const content = <><span><strong>{project.name}</strong><span className="team-card-subtitle"><ProjectStatusBadge value={project.status}/></span></span>
      <span className="project-card-dates"><strong>Start Date</strong><span>{project.startDate ? taskDate(project.startDate) : 'Not scheduled'}</span><strong>End Date</strong><span>{project.endDate ? taskDate(project.endDate) : 'Not scheduled'}</span></span>{(select || aggregate) && <span className="assigned-project-progress"><AggregateProgress assistant name={project.name} value={project.taskCompletion}/></span>}</>;
    return {id:project.projectId,content:select ? <Button className="team-card-link assigned-project-card" intent="plain" aria-label={project.name} onClick={() => select(project.projectId)}>{content}</Button>
        : <Link tabIndex={0} className="team-card-link" aria-label={project.name} to={`/projects/${encodeURIComponent(project.projectId)}`}>{content}</Link>};
  })}/>
    {(offset > 0 || page.total > PROJECT_PAGE_SIZE) && <div className="team-pagination" role="group" aria-label="Project pagination">
      <Button intent="secondary" disabled={offset === 0} onClick={() => onPage(Math.max(0, offset - PROJECT_PAGE_SIZE))}>Previous Projects</Button>
      <span>Page {Math.floor(offset / PROJECT_PAGE_SIZE) + 1} of {Math.ceil(page.total / PROJECT_PAGE_SIZE)}, {page.total} matching projects</span>
      <Button intent="secondary" disabled={offset + PROJECT_PAGE_SIZE >= page.total || offset + PROJECT_PAGE_SIZE > PROJECT_MAX_OFFSET} onClick={() => onPage(offset + PROJECT_PAGE_SIZE)}>Next Projects</Button>
    </div>}</>;
}
function PortfolioPage({ filters, offset, onPage }: { filters: ProjectFilters; offset: number; onPage: (offset: number) => void }) {
  const [load] = useState(() => (signal: AbortSignal) => projectsApi.portfolio(filters, offset, signal));
  return <Result state={useRead(load)}>{page => <ProjectList page={page} offset={offset} onPage={onPage} />}</Result>;
}
export function Projects() {
  const [query]=useSearchParams();
  const stage=deliveryStages.find(code=>code===query.get('deliveryStage'));
  return stage ? <DeliveryDirectory key={stage} stage={stage}/> : <PortfolioProjects/>;
}
function DeliveryDirectory({stage}:{stage:DeliveryStage}) {
  const [offset,setOffset]=useState(0);
  const [load]=useState(()=>(signal:AbortSignal)=>deliveryProjects(stage,signal));
  return <div className="project-workspace"><PageHeading>{projectStatusLabel(stage)} — Projects</PageHeading>
    <div className="team-section-nav"><Link to="/">Back to Dashboard</Link><Link to="/projects">All Projects</Link></div>
    <section className="panel team-panel"><Result state={useRead(load)}>{projects=><>
      <p>{projects.length} matching projects</p>
      <ProjectList page={{projects:projects.slice(offset,offset+PROJECT_PAGE_SIZE),total:projects.length}} offset={offset} onPage={setOffset}/>
    </>}</Result></section>
  </div>;
}
function ViewerDirectory({offset,onPage}:{offset:number;onPage:(n:number)=>void}) {
  const [load]=useState(()=>(signal:AbortSignal)=>projectsApi.viewerProjects(offset,signal));
  return <Result state={useRead(load)}>{page=><><p>{page.total} authorized projects</p><ProjectList page={page} offset={offset} onPage={onPage} aggregate/></>}</Result>;
}
function PortfolioProjects() {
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
  if (capability.kind==='ready' && capability.value.viewer) return <div className="project-workspace"><PageHeading>Assigned Projects</PageHeading><Link to="/">Back to Dashboard</Link><section className="panel team-panel"><ViewerDirectory key={offset} offset={offset} onPage={setOffset}/></section></div>;
  if (creating && capability.kind === 'ready' && capability.value.canCreate) return <div className="project-workspace"><PageHeading>Projects</PageHeading><Button intent="secondary" onClick={() => setCreating(false)}>Back to Projects</Button><CreateProject close={() => setCreating(false)} /></div>;
  return <div className="project-workspace"><PageHeading>Projects</PageHeading><section className="panel team-panel">
    <div className="team-section-nav"><Button tabIndex={0} intent="secondary" onClick={() => void navigate('/projects/assigned')}>Assigned Projects</Button><Button tabIndex={0} intent="secondary" onClick={() => void navigate('/projects/reports')}>Project Reports</Button><Button tabIndex={0} intent="secondary" onClick={() => void navigate('/projects/inbox')}>Project Notifications</Button></div>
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
function DeliveryProgress({id}:{id:string}) {
  const [load]=useState(() => async (signal:AbortSignal)=>{
    const employee=await employeeApi.self(signal).catch(()=>null);
    if (employee?.jobCode!=='PAD_TEAM_LEAD') return null;
    return deliveryProject(id,signal);
  });
  const state=useRead(load);
  if (state.kind==='error') return <Status error>{state.message}</Status>;
  if (state.kind!=='ready'||!state.value) return null;
  const project=state.value;
  const completion=typeof project.taskCompletion==='number' && Number.isFinite(project.taskCompletion) && project.taskCompletion>=0 && project.taskCompletion<=100 ? project.taskCompletion : null;
  return <section className="panel team-panel dashboard"><h2>Project Progress</h2>
    <AggregateProgress assistant name={project.name} value={completion}/>
    <div className="dashboard-chart-grid"><DashboardDonut title="Task Completion" showEmptyRing centerLabel="Complete" centerValue={completion==null?'Pending':completion+'%'} percentLegend segments={['Completed','Remaining'].map((label,index)=>({label,count:completion==null?0:index===0?completion:100-completion,color:index===0?statusColors.COMPLETED:'#dce2ea'}))}/></div>
    <p>Delivery readiness: {projectStatusLabel(project.deliveryStage??'')}</p>
  </section>;
}
type ViewerSelection = {candidate:ViewerCandidate;enabled:boolean;source:'search'|'assigned'};
function ViewerAssignments({id}:{id:string}) {
  const [query,setQuery]=useState('');
  const [applied,setApplied]=useState('');
  const [searchOffset,setSearchOffset]=useState(0);
  const [assignedOffset,setAssignedOffset]=useState(0);
  const [searchRevision,setSearchRevision]=useState(0);
  const [revision,setRevision]=useState(0);
  const [selected,setSelected]=useState<ViewerSelection|null>(null);
  const [reason,setReason]=useState('');
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState('');
  function clearSelection() {setSelected(null);setReason('');setError('');}
  function clearSearch() {setQuery('');setApplied('');setSearchOffset(0);clearSelection();}
  const dismissEmptySearch=useCallback(()=>{
    setQuery(current=>current.trim()===applied?'':current);
    setApplied('');setSearchOffset(0);
  },[applied]);
  function select(candidate:ViewerCandidate,enabled:boolean,source:ViewerSelection['source']) {
    setSelected({candidate,enabled,source});setReason('');setError('');
  }
  async function submit(event:FormEvent) {
    event.preventDefault();
    if(!selected||!reason.trim()||busy) return;
    setError('');setBusy(true);
    try {
      await projectsApi.viewerAssignment(id,selected.candidate.id,selected.enabled,reason.trim());
      clearSearch();setAssignedOffset(0);setRevision(n=>n+1);
    }
    catch {setError('Viewer assignment could not be changed. Reload to check current authority.');}
    finally {setBusy(false);}
  }
  const confirmation=selected&&<form className="viewer-confirmation" onSubmit={event=>void submit(event)}>
    <h3>{selected.enabled?'Assign':'Revoke'} {selected.candidate.name}</h3>
    <Field id="viewer-reason" label="Reason" required maxLength={500} value={reason} disabled={busy} onChange={e=>setReason(e.target.value)}/>
    <div className="team-section-nav"><Button type="submit" disabled={busy||!reason.trim()}>Confirm {selected.enabled?'Assignment':'Revocation'}</Button><Button intent="secondary" disabled={busy} onClick={clearSearch}>Cancel</Button></div>
    {error&&<Status error>{error}</Status>}
  </form>;
  return <section className="panel team-panel"><h2>Project Viewers</h2>
    <form className="team-toolbar" onSubmit={event=>{event.preventDefault();if(busy)return;clearSelection();setApplied(query.trim());setSearchOffset(0);setSearchRevision(n=>n+1);}}>
      <Field id="viewer-search" label="Search Viewers" value={query} maxLength={200} disabled={busy} onChange={e=>setQuery(e.target.value)}/>
      <Button type="submit" disabled={busy||!query.trim()}>Search</Button>
      {(query||applied)&&<Button intent="secondary" disabled={busy} onClick={clearSearch}>Clear Search</Button>}
    </form>
    {applied&&<ViewerCandidatePage key={'search-'+searchRevision+'-'+searchOffset+'-'+revision}
      id={id} query={applied} offset={searchOffset} busy={busy} onEmptySearch={dismissEmptySearch}
      onPage={n=>{clearSelection();setSearchOffset(n);}} select={(candidate,enabled)=>select(candidate,enabled,'search')}
      confirmation={selected?.source==='search'?confirmation:null}/>}
    <ViewerCandidatePage key={'assigned-'+assignedOffset+'-'+revision}
      id={id} query="" offset={assignedOffset} busy={busy}
      onPage={n=>{clearSelection();setAssignedOffset(n);}} select={(candidate,enabled)=>select(candidate,enabled,'assigned')}
      confirmation={selected?.source==='assigned'?confirmation:null}/>
  </section>;
}
function ViewerCandidatePage({id,query,offset,busy,onPage,select,confirmation,onEmptySearch}:{
  id:string;query:string;offset:number;busy:boolean;onPage:(n:number)=>void;
  select:(candidate:ViewerCandidate,enabled:boolean)=>void;confirmation:ReactNode;onEmptySearch?:()=>void;
}) {
  const [load]=useState(()=>(signal:AbortSignal)=>projectsApi.viewerCandidates(id,query,offset,signal));
  const state=useRead(load);
  const noMatches=Boolean(query)&&state.kind==='ready'&&state.value.viewers.length===0;
  useEffect(()=>{
    if(!noMatches||!onEmptySearch)return;
    const timer=window.setTimeout(onEmptySearch,5000);
    return ()=>window.clearTimeout(timer);
  },[noMatches,onEmptySearch]);
  const heading=query?'Search Results':'Assigned Viewers';
  return <section aria-label={heading} className={query?'viewer-assignment-list':'viewer-assignment-list viewer-assigned-list'}>
    <h3>{heading}{state.kind==='ready'?' ('+state.value.total+')':''}</h3>
    <Result state={state}>{page=><>
      {!page.viewers.length&&(query?<p role="alert" className="epms-feedback viewer-no-matches">No matching Viewers.</p>:<p>No Viewers assigned.</p>)}
      {page.viewers.map(candidate=><div className="viewer-assignment-row" key={candidate.id}>
        <strong>{candidate.name}</strong>
        <span data-tone={!query&&candidate.active?'success':undefined}>{candidate.active?(query?'Already assigned':'Assigned'):candidate.assigned?'Access inactive':'Not assigned'}</span>
        <div className="viewer-assignment-actions">
          {candidate.eligible&&!candidate.active&&(!query||!candidate.assigned)&&<Button disabled={busy} onClick={()=>select(candidate,true)}>Assign Viewer</Button>}
          {!query&&candidate.assigned&&<Button intent="secondary" disabled={busy} onClick={()=>select(candidate,false)}>Revoke Access</Button>}
        </div>
      </div>)}
      {confirmation}
      {(offset>0||offset+20<page.total)&&<div className="team-pagination viewer-assignment-pagination"><Button intent="secondary" disabled={busy||offset===0} onClick={()=>onPage(offset-20)}>Previous</Button><span>{page.total} {query?'matching':'assigned'} Viewers</span><Button intent="secondary" disabled={busy||offset+20>=page.total||offset+20>PROJECT_MAX_OFFSET} onClick={()=>onPage(offset+20)}>Next</Button></div>}
    </>}</Result>
  </section>;
}
function ViewerProgress({project}:{project:ProjectOverview}) {
  return <section className="panel team-panel dashboard"><h2>Project Progress</h2><AggregateProgress assistant name={project.name} value={project.taskCompletion}/></section>;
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
    </section>{project.viewerRead?<ViewerProgress project={project}/>:<>{project.canManageViewers&&<ViewerAssignments id={id}/>} {project.canManageStakeholders&&<StakeholderAssignments id={id}/>} {project.status !== 'PENDING_SETUP' && project.canReadTasks !== true && <DeliveryProgress id={id}/>} {project.status !== 'PENDING_SETUP' && project.canReadTasks !== true && (searchParams.has('task') || searchParams.has('view')) &&
      <Status>Task details are unavailable for this project.</Status>}
    {project.status !== 'PENDING_SETUP' && project.canReadTasks === true && <ProjectTasks key={project.projectId+searchParams.toString()} initialView={searchParams} project={project} initialTask={searchParams.get("task") ?? undefined} />}{project.status === 'PENDING_SETUP' ? <PendingLeadership id={id} reload={reload} /> : <OperationalLeadership id={id} />}
    {project.status !== 'PENDING_SETUP' && showWorkflow && <ProjectLifecycle id={id} reload={reload} />}
    {showSupport && <ProjectSupport id={id} reload={reload}/>}
    {(!showSupport || (project.status !== 'PENDING_SETUP' && !showWorkflow)) && <div className="team-section-nav">
      {project.status !== 'PENDING_SETUP' && !showWorkflow && <Button onClick={openWorkflow}>Open Project Workflow</Button>}
      {!showSupport && <Button intent="secondary" onClick={openSupport}>Open Project Support</Button>}
    </div>}</>}</>}</Result>;
}
export function ProjectDetails() {
  const { projectId = '' } = useParams();
  const location = useLocation();
  const workspace = useRef<HTMLDivElement>(null);
  useEffect(() => { workspace.current?.focus(); }, [projectId]);
  const [workflowProject, setWorkflowProject] = useState('');
  const [supportProject, setSupportProject] = useState('');
  const [revision, setRevision] = useState(0);
  return <div ref={workspace} tabIndex={-1} className="project-workspace"><div className="team-section-nav">{location.state?.fromDashboard && <Link to="/">Back to Dashboard</Link>}<BackToProjects /><Button intent="secondary" onClick={() => setRevision(value => value + 1)}>Reload Project</Button></div>
    {validProjectId(projectId) ? <Overview key={`${projectId}-${revision}`} id={projectId} reload={() => setRevision(value => value + 1)} showWorkflow={workflowProject === projectId} openWorkflow={() => setWorkflowProject(projectId)} showSupport={supportProject===projectId} openSupport={()=>setSupportProject(projectId)} /> : <Status error>Invalid project identifier.</Status>}</div>;
}
function AssignedPage({ offset, onPage, select, showOverview, status, path }: { showOverview?: boolean; offset: number; onPage: (offset: number) => void; select: (id: string) => void; status?:ProjectStatus; path:string }) {
  const [load] = useState(() => async (signal: AbortSignal) => {
    if (status) return filteredAssignedProjects(status,offset,signal);
    const page=await projectsApi.assigned(offset,signal);
    return {...page,allTotal:page.total};
  });
  return <Result state={useRead(load)}>{page => <>{showOverview && (page.allTotal>0||status) && <div className="dashboard"><AssignedSummary data={{...page,total:page.allTotal}} to={path}/></div>}{status && <h3>{projectStatusLabel(status)} — Assigned Projects ({page.total})</h3>}<div id="assigned-project-list"><ProjectList page={page} offset={offset} onPage={onPage} select={select} /></div></>}</Result>;
}
function AssignedDetail({ id, reload }: { id: string; reload: () => void }) {
  const [load] = useState(() => (signal: AbortSignal) => projectsApi.assistant(id, signal));
  return <Result state={useRead(load)}>{(project: AssistantProject) => <><h3>{project.name}</h3><dl className="project-dates"><dt>Status</dt><dd><ProjectStatusBadge value={project.lifecycleStatus ?? project.setupStatus}/></dd><Dates project={project} /></dl><h4>Description</h4><p className="project-description">{project.description || 'No description provided.'}</p><section className="dashboard assigned-project-detail"><h4>Task Completion</h4><AggregateProgress assistant name={project.name} value={project.taskCompletion}/>
    <div className="dashboard-chart-grid"><DashboardDonut title="Task Status Distribution" showEmptyRing segments={['TO_DO','IN_PROGRESS','IN_REVIEW','RETURNED','ON_HOLD','COMPLETED','CANCELLED'].map(code=>({label:projectStatusLabel(code),count:project.taskStatusCounts?.[code]??0,color:statusColors[code]}))}/></div></section>{project.setupStatus === 'PENDING_SETUP' && <AssistantDraftProposal project={project} reload={reload} />}</>}</Result>;
}
export function AssignedProjects({showOverview=false}:{showOverview?:boolean} = {}) {
  const [query,setQuery]=useSearchParams();
  const location=useLocation();
  const status=projectStatuses.find(code=>code===query.get('assignedStatus'));
  const rawOffset=Number(query.get('assignedOffset')??0);
  const offset=Number.isSafeInteger(rawOffset)&&rawOffset>=0&&rawOffset<=PROJECT_MAX_OFFSET&&rawOffset%PROJECT_PAGE_SIZE===0?rawOffset:0;
  const selected=query.get('assignedProject');
  const [revision, setRevision] = useState(0);
  function change(name:string,value:string|null,replace=false) {
    const next=new URLSearchParams(query);
    if (value) next.set(name,value); else next.delete(name);
    setQuery(next,{replace});
  }
  return <section className="panel team-panel"><h2>Assigned Projects</h2>
    <div className="team-section-nav">{selected && <Button intent="secondary" onClick={() => change('assignedProject',null,true)}>Back to Assigned Projects</Button>}
      <Button intent="secondary" onClick={() => setRevision(value => value + 1)}>Reload Assigned Projects</Button></div>
    {selected ? validProjectId(selected)?<AssignedDetail key={`${selected}-${revision}`} id={selected} reload={() => setRevision(value => value + 1)} />:<Status error>Invalid project identifier.</Status> : <AssignedPage showOverview={showOverview} key={`${status}-${offset}-${revision}`} status={status} path={location.pathname} offset={offset} onPage={n=>change('assignedOffset',n?String(n):null)} select={id => { if (validProjectId(id)) change('assignedProject',id); }} />}
  </section>;
}
export function AssignedProjectsPage() {
  return <div className="project-workspace"><PageHeading>Project Management Assistant</PageHeading><BackToProjects /><AssignedProjects showOverview /></div>;
}
