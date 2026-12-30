import { useState } from 'react';
import type { FormEvent } from 'react';
import { Link, useSearchParams } from 'react-router';
import { PortfolioCalendar } from './PortfolioCalendar';
import { ProjectStatusBadge, ProjectTiles } from './ProjectPresentation';
import type { ProjectSummary } from '../api/projects';
import { request } from '../api/client';
import { defaultProjectFilters,projectStatuses,projectStatusLabel } from '../api/projects';
import { downloadFile,portfolioPath } from '../api/projectSupport';
import { Button,Field,PageHeading,Status } from '../components/ui';
import { BackToProjects,Pagination,Result,supportError,useResource } from './ProjectSupportShared';
const metricNames:Record<string,string>={total:'Total projects',overdue:'Overdue',onHold:'On hold',completed:'Completed',inReview:'In review',returned:'Returned',delivered:'Delivered',cancelled:'Cancelled'};
type Workload={teamId:string;teamName:string;status:string;projects:number};
type Filter={query:string;status:string;from:string;to:string};
function query(filters:Filter,offset:number){return new URLSearchParams({...Object.fromEntries(Object.entries(filters).filter(([,v])=>v)),sort:'NAME',limit:'20',offset:String(offset)}).toString();}
export function ProjectReports() {
  const [params]=useSearchParams();
  const [draft,setDraft]=useState<Filter>({query:defaultProjectFilters.query,status:'',from:'',to:''});
  const [filters,setFilters]=useState(draft);const [offset,setOffset]=useState(0);const [revision,setRevision]=useState(0);const [mode,setMode]=useState(params.get('view')==='calendar'?'Calendar':'Portfolio');const [error,setError]=useState('');
  function apply(e:FormEvent){e.preventDefault();if(draft.from&&draft.to&&draft.from>draft.to){setError('Select a valid date range.');return;}setError('');setFilters({...draft,query:draft.query.trim()});setOffset(0);setRevision(x=>x+1);}
  return <><PageHeading>Project Reports</PageHeading><BackToProjects /><section className="panel team-panel">
    <div className="team-section-nav">{['Portfolio','Calendar','Team Workload'].map(t=><Button key={t} intent={t===mode?'primary':'secondary'} onClick={()=>{setMode(t);setOffset(0);}}>{t}</Button>)}</div>
    {mode!=='Calendar'&&<form className="team-toolbar" onSubmit={apply}>{mode==='Portfolio'&&<><Field id="report-name" label="Project Name" maxLength={200} value={draft.query} onChange={e=>setDraft({...draft,query:e.target.value})}/>
      <div className="field"><label htmlFor="report-status">Status</label><select id="report-status" value={draft.status} onChange={e=>setDraft({...draft,status:e.target.value})}><option value="">All Statuses</option>{projectStatuses.map(s=><option key={s} value={s}>{projectStatusLabel(s)}</option>)}</select></div></>}
      <Field id="report-from" label="From Date" type="date" value={draft.from} onChange={e=>setDraft({...draft,from:e.target.value})}/><Field id="report-to" label="To Date" type="date" value={draft.to} onChange={e=>setDraft({...draft,to:e.target.value})}/>
      <Button type="submit">Apply Report Filters</Button>
      <Button intent="secondary" onClick={()=>{
        const empty={query:'',status:'',from:'',to:''};
        setDraft(empty);setFilters(empty);setOffset(0);setError('');setRevision(n=>n+1);
      }}>Clear Filters</Button>
    </form>}{mode!=='Calendar'&&error&&<Status error>{error}</Status>}
    {mode==='Portfolio'?<PortfolioReport key={revision+'-'+offset} filters={filters} offset={offset} onPage={setOffset}/>:mode==='Calendar'?<PortfolioCalendar/>:<WorkloadReport key={revision+'-'+offset} filters={filters} offset={offset} onPage={setOffset}/>}
  </section></>;
}
function PortfolioReport({filters,offset,onPage}:{filters:Filter;offset:number;onPage:(v:number)=>void}) {
  const q=query(filters,offset);
  const state=useResource(async signal=>{const [metrics,rows]=await Promise.all([request<Record<string,number>>(portfolioPath+'/metrics?'+q,{signal}),request<ProjectSummary[]>(portfolioPath+'?'+q,{signal})]);return {metrics,rows};});
  const [busy,setBusy]=useState(false);const [error,setError]=useState('');
  async function save(format:'csv'|'xlsx'|'pdf'){if(busy||error)return;setBusy(true);try{downloadFile(await request<Blob>(portfolioPath+'/export'+(format==='csv'?'':'/'+format)+'?'+q,{response:'blob'}),'project-portfolio.'+format);}catch(cause){setError(supportError(cause));}finally{setBusy(false);}}
  return <Result state={state}>{data=><><dl className="project-dates">{Object.entries(metricNames).map(([key,name])=><div key={key}><dt>{name}</dt><dd>{data.metrics[key]??0}</dd></div>)}</dl>
    <ProjectTiles items={data.rows.map(r=>({id:r.projectId,content:<Link className="team-card-link" aria-label={r.name} to={'/projects/'+encodeURIComponent(r.projectId)}><span><strong>{r.name}</strong><span className="team-card-subtitle"><ProjectStatusBadge value={r.status}/></span></span></Link>}))}/>
    <Pagination offset={offset} size={data.rows.length} onPage={onPage}/>
    <p>Export the current authorized page.</p><div className="team-section-nav">{(['csv','xlsx','pdf'] as const).map(format=><Button key={format} intent="secondary" disabled={busy||!!error} onClick={()=>void save(format)}>Export {format.toUpperCase()}</Button>)}</div>{error&&<Status error>{error}</Status>}</>}</Result>;
}
function WorkloadReport({filters,offset,onPage}:{filters:Filter;offset:number;onPage:(v:number)=>void}) {
  const state=useResource(signal=>request<Workload[]>(portfolioPath+'/team-workload?'+query({...filters,query:'',status:''},offset),{signal}));
  return <Result state={state}>{items=><><ul>{items.map(i=><li key={i.teamId+i.status}>{i.teamName} — {projectStatusLabel(i.status)}: {i.projects} {i.projects===1?'project':'projects'}</li>)}</ul>{!items.length&&<Status>No matching workload records.</Status>}<Pagination offset={offset} size={items.length} onPage={onPage}/></>}</Result>;
}
