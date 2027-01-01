import { useEffect, useState } from 'react';
import type { ReactNode } from 'react';
import { Link } from 'react-router';
import { request } from '../api/client';
import { teamApi } from '../api/teams';
import { portfolioPath } from '../api/projectSupport';
import { projectStatusLabel as label } from '../api/projects';
import { Button } from '../components/ui';
import { AggregateProgress, ProjectStatusBadge } from './ProjectPresentation';
import { Result, useResource } from './ProjectSupportShared';
import { taskDate } from './TaskBoard';
import { DashboardDonut, chartColors, statusColors } from '../components/DashboardVisuals';
import '../styles/dashboard.css';

type Counts = Record<string, number>;
type Team = { team_id:string; team_name:string; total:number; completed:number; outstanding:number; overdue:number };
type Metrics = { total:number; completed:number; cancelled:number; overdue:number; teams:Team[];
  dashboard:{blocked:number; recoveryRequired:number; unassigned:number; upcoming:number; myOpen:number; statusCounts:Counts;
    teamStatusCounts:{team_id:string; status:string; count:number}[]} };
type Project = {projectId:string; name:string; status:string; endDate:string|null; metrics:Metrics|null;taskCompletion?:number|null;deliveryStage?:string|null};
type Task = {taskId:string; projectId:string; title:string; dueDate:string; status:string};
type Item = {itemId:string; projectId:string; title:string; scheduledOn:string; kind:string};
type Summary = {asOf:string; totalProjects:number; activeProjects:number; completedProjects:number; taskProjects:number;
  total:number; completed:number; cancelled:number; outstanding:number; overdue:number; myOpen:number; myReviews:number;
  blocked:number; unassigned:number; recoveryRequired:number; upcoming:number; unread:number; statusCounts:Counts; projectStatusCounts:Counts;deliveryCounts?:Counts;
  projects:Project[]; myTasks:Task[]; reviewTasks:Task[]; calendar:Item[]};
const size = 5;
const projectUrl = (id:string) => '/projects/' + encodeURIComponent(id);
const taskUrl = (id:string, task:string) => projectUrl(id) + '?task=' + encodeURIComponent(task);
const statuses = ['TO_DO','IN_PROGRESS','IN_REVIEW','RETURNED','ON_HOLD','COMPLETED','CANCELLED'];


function Distribution({counts, title}:{counts:Counts;title:string}) {
  const rows = statuses.filter(code => counts[code] > 0);
  if (!rows.length) return <p>No tasks</p>;
  return <figure aria-label={title}>
    <div className="dash-bar" aria-hidden="true">{rows.map(code =>
      <span key={code} data-code={code} style={{flexGrow:counts[code]}} />)}</div>
    <figcaption className="dash-key">{rows.map(code => <span key={code}>
      <i aria-hidden="true" data-code={code} />{label(code)} <b>{counts[code]}</b></span>)}</figcaption>
  </figure>;
}

function Progress({done,total,name}:{done:number;total:number;name:string}) {
  if (!total) return <p>No tasks to count</p>;
  return <div className="dash-progress">
    <progress aria-label={name+' completion'} value={done} max={total}/>
    <strong>{Math.round(done/total*100)}%</strong>
    <small>{done} of {total} completed</small>
  </div>;
}

function TeamRows({project,metrics}:{project:Project;metrics:Metrics}) {
  const url=projectUrl(project.projectId);
  return <details className="dash-teams"><summary>Team Overview ({metrics.teams.length})</summary>
    {!metrics.teams.length && <p>No authorized development teams.</p>}
    {metrics.teams.map(team=>{
      const counts=Object.fromEntries(metrics.dashboard.teamStatusCounts.filter(row=>row.team_id===team.team_id)
        .map(row=>[row.status,row.count]));
      const filter='&team='+encodeURIComponent(team.team_id);
      return <section key={team.team_id} className="dash-row">
        <div className="dash-line"><h4>{team.team_name}</h4>
          <span>{team.outstanding} open, {team.overdue} overdue</span></div>
        <Progress name={team.team_name} done={team.completed} total={team.completed+team.outstanding}/>
        {team.total>0 && <strong>Task Status Distribution</strong>}
        {team.total>0 && <Distribution title={team.team_name+' task distribution'} counts={counts}/> }
        <div className="dash-links"><Link state={{fromDashboard:true}} to={url+'?view=teams'+filter}>Team Board</Link>
          <Link state={{fromDashboard:true}} to={url+'?view=list'+filter}>Team Task List</Link></div>
      </section>;
    })}
  </details>;
}

function ProjectRow({project:p,aggregateOnly=false}:{project:Project;aggregateOnly?:boolean}) {
  const m=p.metrics;
  const url=projectUrl(p.projectId);
  return <article className="dash-row">
    <div className="dash-line"><h3><Link to={url} state={{fromDashboard:true}}>{p.name}</Link></h3><ProjectStatusBadge value={p.status}/></div>
    {p.endDate && <small>Due {taskDate(p.endDate)}</small>}
    {m ? <>
      {m.total>m.cancelled && <strong>Completion of visible tasks</strong>}
      <Progress name={p.name} done={m.completed} total={m.total-m.cancelled}/>
      <p>{m.overdue} overdue, {m.dashboard.blocked} blocked, {m.dashboard.upcoming} due in 7 days (including today)</p>
      <div className="dash-links">
        <Link state={{fromDashboard:true}} to={url+'?view=board'}>Task Board</Link>
        <Link state={{fromDashboard:true}} to={url+'?view=list'}>Task List</Link>
        <Link state={{fromDashboard:true}} to={url+'?view=teams'}>Group by Team</Link>
        {m.cancelled>0 && <Link state={{fromDashboard:true}} to={url+'?view=list&column=CANCELLED'}>Cancelled ({m.cancelled})</Link>}
        {m.dashboard.recoveryRequired>0 && <Link state={{fromDashboard:true}} to={url+'?view=list&column=RECOVERY'}>Recovery ({m.dashboard.recoveryRequired})</Link>}
        {['ON_HOLD','RETURNED','IN_REVIEW'].map(code=>m.dashboard.statusCounts[code]>0 ?
          <Link key={code} state={{fromDashboard:true}} to={url+'?view=list&column='+(code==='IN_REVIEW'?'ACTIVE_REVIEW':code)}>
            {label(code)} ({m.dashboard.statusCounts[code]})</Link> : null)}
      </div>
      <TeamRows metrics={m} project={p}/>
    </> : aggregateOnly || p.taskCompletion!=null ? <AggregateProgress name={p.name} value={p.taskCompletion}/> : <p>Task details are unavailable for this project.</p>}
    {p.deliveryStage && <p>Delivery readiness: {label(p.deliveryStage)}</p>}
  </article>;
}

function Queue({id,title,items,total,today}:{id:string;title:string;items:Task[];total:number;today:string}) {
  return <section className="dash-box" id={id} tabIndex={-1}>
    <h2>{title} ({total})</h2>
    {total>items.length && <p>Showing the first {items.length} by due date.</p>}
    {items.length===0 && <p>No pending tasks.</p>}
    {items.map(t=><Link key={t.taskId} state={{fromDashboard:true}} className="dash-item" to={taskUrl(t.projectId,t.taskId)}>
      <strong>{t.title}</strong><span>{label(t.status)}</span>
      <time className={t.dueDate<today?'dash-late':''} dateTime={t.dueDate}>
        {t.dueDate<today?'Overdue, ':''}{taskDate(t.dueDate)}</time>
    </Link>)}
  </section>;
}

function Content({data:d,offset,move,padTeams,padLead=false,viewer=false}:{data:Summary;padLead?:boolean;viewer?:boolean;offset:number;move:(n:number)=>void;padTeams?:ReactNode}) {
  const hasTasks=d.taskProjects>0;
  const deliveryStages=["AWAITING_ASSURANCE","AWAITING_DELIVERY_ASSIGNMENT","DELIVERY_IN_PROGRESS","READY_FOR_DELIVERY","DELIVERED","ON_HOLD","CANCELLED"];
  const deliverySegments=deliveryStages.map((stage,i)=>({stage,label:label(stage),count:d.deliveryCounts?.[stage]??0,color:[chartColors[0],chartColors[5],chartColors[3],chartColors[1],'#0d9488',chartColors[2],chartColors[6]][i]}));
  const pipeline=padLead && d.deliveryCounts ? <section className="dash-box"><h2>Project Delivery Pipeline</h2><div className="dash-pipeline-layout"><div className="dash-cards">{deliverySegments.map(stage=><Link to={'/projects?deliveryStage='+stage.stage} key={stage.stage} aria-label={stage.label+' '+stage.count}>{stage.label}<b>{stage.count}</b></Link>)}</div><DashboardDonut title="Delivery Stage Distribution" segments={deliverySegments}/></div></section>:null;
  const cards=<div className="dash-cards">
      <a href="#dash-projects">Active Projects<b>{d.activeProjects ?? 0}</b><small>{d.completedProjects ?? 0} completed, {d.totalProjects} total</small></a>
      {hasTasks && <>
        <a href="#dash-mine">My Open Tasks<b>{d.myOpen}</b><small>Assigned to me</small></a>
        <a href="#dash-attention" data-tone="danger">Overdue Tasks<b>{d.overdue}</b><small>Across visible tasks</small></a>
        <a href="#dash-review" data-tone="warning">Awaiting My Review<b>{d.myReviews}</b><small>Eligible reviews</small></a>
      </>}
    </div>;
  const charts=<section className="dash-box dash-chart-summary" data-charts={hasTasks ? 2 : 1}>
      <h2>Graphical Summary</h2>
      <div className="dashboard-chart-grid">
        <DashboardDonut title="Project Status Distribution" segments={Object.entries(padLead||viewer ? {...Object.fromEntries(["PLANNED","IN_PROGRESS","IN_REVIEW","RETURNED","ON_HOLD","COMPLETED","DELIVERED","CANCELLED"].map(code=>[code,0])),...d.projectStatusCounts} : d.projectStatusCounts ?? {}).sort(([a],[b])=>a.localeCompare(b)).map(([code,count])=>({label:label(code),count,color:statusColors[code]??'#64748b'}))}/>
        {hasTasks && <DashboardDonut title="Task Status Distribution" segments={statuses.map(code=>({label:label(code),count:d.statusCounts[code]??0,color:statusColors[code]}))}/>}
      </div>
    </section>;
  const progress=<section className="dash-box" id="dash-projects" tabIndex={-1}>
          <div className="dash-line"><h2>Project Progress Overview</h2>{d.totalProjects>0 && <Link to="/projects">All Projects</Link>}</div>
          {(hasTasks||viewer||padLead) && <p>Task completion excludes cancelled tasks; delivery readiness is assessed separately.</p>}
          {d.projects.map(p=><ProjectRow key={p.projectId} project={p} aggregateOnly={viewer||padLead}/>)}
          {!d.projects.length && <p>{d.totalProjects === 0 ? 'No authorized finalized projects.' : 'No more projects on this page.'}</p>}
          {d.totalProjects === 0 && <div className="dash-links"><Link to="/projects">Browse Projects</Link>{padTeams && <Link to="/teams">View Teams</Link>}</div>}
          {(offset>0 || offset+size<d.totalProjects) && <div className="dash-line">
            <Button intent="secondary" disabled={!offset} onClick={()=>move(offset-size)}>Previous Projects</Button>
            <span role="status">Page {offset/size+1} of {Math.ceil(d.totalProjects/size)}</span>
            <Button intent="secondary" disabled={offset+size>=d.totalProjects} onClick={()=>move(offset+size)}>Next Projects</Button>
          </div>}
        </section>;
  const calendar=<section className="dash-box"><h2>Upcoming Deadlines &amp; Events</h2>
          <p>Next 7 days, including today, up to 10 events</p>
          {!d.calendar.length && <p>No upcoming events.</p>}
          {d.calendar.map(e=><Link state={{fromDashboard:true}} className="dash-item" key={e.itemId}
            to={e.kind==='TASK_DEADLINE'?taskUrl(e.projectId,e.itemId):projectUrl(e.projectId)}>
            <strong>{e.title}</strong><span>{label(e.kind)}</span><time dateTime={e.scheduledOn}>{taskDate(e.scheduledOn)}</time>
          </Link>)}
        </section>;
  return <>
    <div className="dash-line"><span>As of {taskDate(d.asOf)}</span>
      <div className="dash-links"><Link to="/projects/inbox">Project Notifications ({d.unread} unread)</Link>
        <Link to="/projects/reports?view=calendar">Open Calendar</Link>
        <Link to="/projects/reports">Reports &amp; Exports</Link></div></div>
    {pipeline}
    {hasTasks ? <>
      {cards}
      {charts}
      <div className="dash-grid">
        <div className="dash-stack">
          {progress}
          <Queue id="dash-mine" title="My Open Tasks" items={d.myTasks} total={d.myOpen} today={d.asOf}/>
        </div>
        <div className="dash-stack">
          <section className="dash-box" id="dash-attention" tabIndex={-1}>
          <h2>Task Attention</h2>
          <dl>{Object.entries({'Overdue':d.overdue,'Blocked':d.blocked,'Unassigned':d.unassigned,
            'Recovery required':d.recoveryRequired,'Due in the next 7 days':d.upcoming}).map(([name,count])=>
            <div className="dash-line" key={name}><dt>{name}</dt><dd className={name==='Overdue' && count?'dash-late':''}>{count}</dd></div>)}</dl>
          <small>A task can appear in several attention categories.</small>
          <h3>Task Status Distribution ({d.total})</h3>
          <Distribution title="Portfolio task distribution" counts={d.statusCounts}/>
          </section>
          <Queue id="dash-review" title="Awaiting My Review" items={d.reviewTasks} total={d.myReviews} today={d.asOf}/>
          {calendar}
        </div>
      </div>
      {padTeams}
    </> : <div className="dash-compact">
      <div className="dash-compact-row" data-layout="overview">
        {cards}
        {calendar}
      </div>
      {d.totalProjects>0 ? <>
        <div className="dash-compact-row" data-layout="progress">
          {charts}
          {progress}
        </div>
        {padTeams}
      </> : <>
        {padTeams}
        {progress}
      </>}
    </div>}
  </>;
}

function Snapshot({offset,move,padTeams,padLead,viewer}:{offset:number;padLead?:boolean;viewer?:boolean;move:(n:number)=>void;padTeams?:ReactNode}) {
  const state=useResource(async signal=>{
    const d=await request<Summary>(portfolioPath+'/dashboard?limit='+size+'&offset='+offset,{signal});
    if (!d || ![d.projects,d.myTasks,d.reviewTasks,d.calendar].every(Array.isArray) || !d.asOf)
      throw new Error('Invalid dashboard response');
    return d;
  });
  return <>
    <Result state={state}>{data=><Content data={data} offset={offset} move={move} padTeams={padTeams} padLead={padLead} viewer={viewer}/>}</Result>
    {state.error && padTeams}
  </>;
}

function PadTeams() {
  const state=useResource(signal=>teamApi.directory('', '', 0, signal));
  return <section className="dash-box dash-pad-teams">
    <div className="dash-line"><h2>Project Assurance &amp; Delivery — Teams</h2><Link to="/teams">All Teams</Link></div>
    <Result state={state}>{data=><>
      <div className="dash-cards">
        <Link to="/teams" aria-label={'Visible Teams '+data.total}>Visible Teams<b>{data.total}</b></Link>
        <Link to="/teams?status=ACTIVE" aria-label={'Active Teams '+data.active}>Active Teams<b>{data.active}</b></Link>
        <Link to="/teams?status=INACTIVE" aria-label={'Inactive Teams '+data.inactive}>Inactive Teams<b>{data.inactive}</b></Link>
      </div>
      <div id="dash-pad-teams" className="dash-stack">
        {data.teams.length===0 && <p>No authorized teams.</p>}
        {data.matchingTotal>data.teams.length && <p>Showing the first {data.teams.length} of {data.matchingTotal} teams.</p>}
        {data.teams.map(team=><div className="dash-line" key={team.teamId}>
          <Link to={'/teams/'+encodeURIComponent(team.teamId)}>{team.name}</Link>
          <span>{label(team.lifecycleStatus)} · {team.memberCount} members</span>
        </div>)}
      </div>
    </>}</Result>
  </section>;
}

export function Dashboard({pad=false,padLead=false,viewer=false}:{pad?:boolean;padLead?:boolean;viewer?:boolean}) {
  const [offset,move]=useState(0);
  const [version,update]=useState(0);
  useEffect(()=>{
    function refresh(){update(v=>v+1);}
    window.addEventListener('epms:project-notices-changed',refresh);
    window.addEventListener('focus',refresh);
    return ()=>{
      window.removeEventListener('epms:project-notices-changed',refresh);
      window.removeEventListener('focus',refresh);
    };
  },[]);
  return <div className="dashboard">
    <div className="dash-line"><h1>{viewer?'Viewer Dashboard':'Dashboard'}</h1>
      <Button intent="secondary" onClick={()=>update(v=>v+1)}>Refresh Dashboard</Button></div>
    <Snapshot key={offset+'-'+version} offset={offset} move={move} padLead={padLead} viewer={viewer} padTeams={pad ? <PadTeams/> : undefined}/>
  </div>;
}
