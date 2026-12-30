import { useState } from 'react';
import type { ReactNode } from 'react';
import { Button, Status } from '../components/ui';
import { projectStatusLabel } from '../api/projects';

export function ProjectStatusBadge({value}:{value:string}) {
  const tone=['AGREED','APPROVED','VERIFIED','COMPLETED'].includes(value)?'success':value==='PENDING'?'warning':['PENDING_SETUP','REJECTED','NOT_VERIFIED'].includes(value)?'danger':'neutral';
  return <span className="project-decision-badge" data-tone={tone}>{value==='AGREED'?'Approved':projectStatusLabel(value)}</span>;
}

const PROJECT_TILES_PER_PAGE=3;

export function ProjectTiles({items}:{items:{id:string;content:ReactNode}[]}) {
  const [start,setStart]=useState(0);
  const pageCount=Math.ceil(items.length/PROJECT_TILES_PER_PAGE);
  const first=Math.min(start,Math.max(0,(pageCount-1)*PROJECT_TILES_PER_PAGE));
  if (!items.length) return <Status>No authorized projects on this page.</Status>;
  return <div className="project-tile-strip">
    <ul className="project-tiles">{items.slice(first,first+PROJECT_TILES_PER_PAGE).map(item=><li key={item.id} className="team-card-entry">{item.content}</li>)}</ul>
    {pageCount>1&&<div className="project-tile-pagination" role="group" aria-label="Project tile pages">
      <p className="project-tile-count" role="status">{first+1}–{Math.min(first+PROJECT_TILES_PER_PAGE,items.length)} of {items.length} projects on this page</p>
      <div className="project-tile-controls">
        <Button intent="secondary" aria-label="Previous Project Tiles" disabled={first===0} onClick={()=>setStart(first-PROJECT_TILES_PER_PAGE)}>‹</Button>
        {Array.from({length:pageCount},(_,i)=><Button key={i} intent={i*PROJECT_TILES_PER_PAGE===first?'primary':'secondary'} aria-label={'Project Tile Page '+(i+1)} aria-current={i*PROJECT_TILES_PER_PAGE===first?'page':undefined} onClick={()=>setStart(i*PROJECT_TILES_PER_PAGE)}>{i+1}</Button>)}
        <Button intent="secondary" aria-label="Next Project Tiles" disabled={first+PROJECT_TILES_PER_PAGE>=items.length} onClick={()=>setStart(first+PROJECT_TILES_PER_PAGE)}>›</Button>
      </div>
    </div>}
  </div>;
}

export function AllocatedTeams({teams,detail}:{teams:{id:string;name:string;function:string}[];detail?:(team:{id:string;name:string;function:string})=>ReactNode}) {
  const groups=Array.from(new Set(teams.map(team=>team.function)));
  return <section className="project-allocated"><h4>Allocated Project Teams</h4>
    {!groups.length&&<p>No Teams Allocated or Visible.</p>}
    {groups.map(kind=><div className="project-team-group" key={kind}><h5>{projectStatusLabel(kind)} Team(s)</h5><ul className={teams.filter(team=>team.function===kind).length===1?'project-single-team':undefined}>{teams.filter(team=>team.function===kind).map(team=><li key={team.id}><span>{team.name}</span>{detail&&detail(team)}</li>)}</ul></div>)}
  </section>;
}

export function AggregateProgress({name,value,assistant=false}:{name:string;value?:number|null;assistant?:boolean}) {
  if (value==null || !Number.isFinite(value) || value<0 || value>100) return assistant ? <span className="dash-progress"><span className="dash-pending-track" aria-hidden="true"/><strong>Task Completion: Pending</strong></span> : <span>Task completion: Not yet measurable</span>;
  return <span className="dash-progress"><progress aria-label={name+' task completion'} value={value} max={100}/><strong>{value}% task completion</strong></span>;
}
