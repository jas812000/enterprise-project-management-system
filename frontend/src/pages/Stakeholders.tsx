import { useEffect, useState } from 'react';
import { request } from '../api/client';
import { Button, Field, PageHeading, Status } from '../components/ui';
import { projectStatusLabel, type ProjectSummary } from '../api/projects';
import { DashboardDonut, statusColors, chartColors } from '../components/DashboardVisuals';
import { AggregateProgress } from './ProjectPresentation';
import { Result, useResource } from './ProjectSupportShared';

type ExternalAccount = {id:string;name:string;email:string;agency:string;active:boolean;restricted:boolean;version:number};
type Candidate = {id:string;name:string;agency:string;active:boolean;assigned:boolean;eligible:boolean};
const pageSize=20;
function Pager({offset,total,onChange}:{offset:number;total:number;onChange:(n:number)=>void}) {
  return <div className="team-pagination"><Button intent="secondary" disabled={!offset} onClick={()=>onChange(offset-pageSize)}>Previous</Button>
    <span>{total} records</span><Button intent="secondary" disabled={offset+pageSize>=total} onClick={()=>onChange(offset+pageSize)}>Next</Button></div>;
}
export function StakeholderDashboard() {
  const [revision,setRevision]=useState(0);
  const [offset,setOffset]=useState(0);
  return <div className="dashboard stakeholder-dashboard"><div className="dashboard-section-actions"><PageHeading>Stakeholder Dashboard</PageHeading><Button intent="secondary" onClick={()=>setRevision(n=>n+1)}>Refresh Dashboard</Button></div>
    <ExternalProgress key={revision+'-'+offset} offset={offset} onPage={setOffset}/></div>;
}
function ExternalProgress({offset,onPage}:{offset:number;onPage:(n:number)=>void}) {
  const state=useResource(signal=>request<{total:number;statusCounts:Record<string,number>;projects:ProjectSummary[]}>(`/api/stakeholders/projects?limit=20&offset=${offset}`,{signal}));
  return <section className="dash-box"><h2>Project Progress Overview</h2><Result state={state}>{data=><>
    <p>{data.total} authorized {data.total===1?'project':'projects'}</p><div className="stakeholder-status-chart"><DashboardDonut title="Project Status Distribution" showEmptyRing segments={Object.entries(data.statusCounts).map(([code,count])=>({label:projectStatusLabel(code),count,color:statusColors[code]??chartColors[5]}))}/></div>{!data.total&&<p>No projects assigned.</p>}
    {data.projects.map(project=><section className="dash-row" key={project.projectId}><div className="dash-line"><h3>{project.name}</h3><strong>{projectStatusLabel(project.status)}</strong></div>
      <AggregateProgress name={project.name} value={project.taskCompletion}/></section>)}
    {data.total>pageSize&&<Pager offset={offset} total={data.total} onChange={onPage}/>}</>}</Result></section>;
}
const empty={firstName:'',lastName:'',email:'',agency:'',reason:'',password:''};
export function StakeholderAdministration() {
  const [query,setQuery]=useState('');
  const [applied,setApplied]=useState('');
  const [organization,setOrganization]=useState('');
  const [revision,setRevision]=useState(0);
  const [offset,setOffset]=useState(0);
  const [form,setForm]=useState(empty);
  const [enrolling,setEnrolling]=useState(false);
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState('');
  const [selected,setSelected]=useState<ExternalAccount|null>(null);
  const [reason,setReason]=useState('');
  async function save() {
    setBusy(true);setError('');
    try {
      if(selected) await request(`/api/stakeholders/${selected.id}/deactivate`,{method:'POST',body:{version:selected.version,reason}});
      else await request('/api/stakeholders',{method:'POST',body:form});
      setSelected(null);setReason('');setForm(empty);setEnrolling(false);setOffset(0);setRevision(n=>n+1);
    } catch {setError('Stakeholder operation rejected. Check current authority and supplied information.');}
    finally {setBusy(false);}
  }
  return <><PageHeading>External Stakeholders</PageHeading><section className="panel team-panel stakeholder-directory-panel">
    <form className="team-toolbar" onSubmit={e=>{e.preventDefault();setApplied(query.trim());setOffset(0);setRevision(n=>n+1);}}>
      <Field id="stakeholder-directory-search" label="Search Stakeholders" value={query} onChange={e=>setQuery(e.target.value)} maxLength={200}/>
      <Button type="submit">Search</Button><Button intent="secondary" onClick={()=>{setQuery('');setApplied('');setOrganization('');setOffset(0);setRevision(n=>n+1);}}>Clear Search</Button>
    </form><ExternalDirectory key={applied+'-'+organization+'-'+revision+'-'+offset} query={applied} organization={organization} onOrganization={value=>{setOrganization(value);setOffset(0);}} offset={offset} onPage={setOffset} onSelect={v=>{setSelected(v);setEnrolling(false);setReason('');setError('');}} onEnroll={()=>{setEnrolling(true);setSelected(null);setError('');}}/>
    {enrolling&&<form onSubmit={e=>{e.preventDefault();void save();}}><h2>Register Stakeholder</h2>
      <Field id="stakeholder-first" label="First Name" required maxLength={100} value={form.firstName} onChange={e=>setForm({...form,firstName:e.target.value})}/>
      <Field id="stakeholder-last" label="Last Name" required maxLength={100} value={form.lastName} onChange={e=>setForm({...form,lastName:e.target.value})}/>
      <Field id="stakeholder-email" label="Organization Email" type="email" required maxLength={320} value={form.email} onChange={e=>setForm({...form,email:e.target.value})}/>
      <Field id="stakeholder-agency" label="Organization" required maxLength={200} value={form.agency} onChange={e=>setForm({...form,agency:e.target.value})}/>
      <Field id="stakeholder-reason" label="Authorization Reason" required maxLength={500} value={form.reason} onChange={e=>setForm({...form,reason:e.target.value})}/>
      <Field id="stakeholder-password" label="Temporary Password" type="password" required autoComplete="new-password" value={form.password} onChange={e=>setForm({...form,password:e.target.value})}/>
      <p>Verify the representative and organization email before registration. Share the temporary credential using the approved secure process.</p>
      <div className="team-section-nav"><Button type="submit" disabled={busy}>Register Stakeholder</Button><Button intent="secondary" disabled={busy} onClick={()=>{setEnrolling(false);setForm(empty);setError('');}}>Cancel</Button></div>
    </form>}
    {selected&&<form onSubmit={e=>{e.preventDefault();void save();}}><h2>Deactivate {selected.name}</h2><Field id="stakeholder-deactivate-reason" label="Reason" required maxLength={500} value={reason} onChange={e=>setReason(e.target.value)}/>
      <div className="team-section-nav"><Button type="submit" disabled={busy}>Confirm Deactivation</Button><Button intent="secondary" disabled={busy} onClick={()=>{setSelected(null);setReason('');setError('');}}>Cancel</Button></div></form>}
    {error&&<Status error>{error}</Status>}
  </section></>;
}
function ExternalDirectory({query,organization,onOrganization,offset,onPage,onSelect,onEnroll}:{query:string;organization:string;onOrganization:(value:string)=>void;offset:number;onPage:(n:number)=>void;onSelect:(a:ExternalAccount)=>void;onEnroll:()=>void}) {
  const state=useResource(signal=>request<{total:number;organizations:string[];stakeholders:ExternalAccount[]}>(`/api/stakeholders?${new URLSearchParams({query,organization,limit:'20',offset:String(offset)})}`,{signal}));
  return <Result state={state}>{data=><><div className="team-toolbar stakeholder-directory-toolbar"><label>Filter by Organization
      <select value={organization} onChange={event=>onOrganization(event.target.value)}>
        <option value="">All Organizations</option>{data.organizations.map(name=><option key={name} value={name}>{name}</option>)}
      </select></label><Button onClick={onEnroll}>Add Stakeholder</Button></div><h2>Registered Stakeholders ({data.total})</h2>
    {!data.total&&<p>No matching Stakeholders.</p>}{data.stakeholders.map(a=><div className="stakeholder-directory-row" key={a.id}><strong>{a.name}</strong><span>{a.agency}</span><span>{a.email}</span>
      <span>{a.restricted?'Security Restricted':a.active?'Active':'Inactive'}</span><div>{(a.active||a.restricted)&&<Button intent="secondary" onClick={()=>onSelect(a)}>Deactivate</Button>}</div></div>)}
    <Pager offset={offset} total={data.total} onChange={onPage}/></>}</Result>;
}
export function StakeholderAssignments({id}:{id:string}) {
  const [query,setQuery]=useState(''); const [applied,setApplied]=useState('');
  const [searchOffset,setSearchOffset]=useState(0); const [assignedOffset,setAssignedOffset]=useState(0);
  const [revision,setRevision]=useState(0);
  const [selected,setSelected]=useState<{candidate:Candidate;enabled:boolean}|null>(null);
  const [reason,setReason]=useState('');const [busy,setBusy]=useState(false);const [error,setError]=useState('');
  function clear(){setQuery('');setApplied('');setSearchOffset(0);setSelected(null);setReason('');setError('');}
  async function save(){if(!selected)return;setBusy(true);setError('');
    try{await request(`/api/stakeholders/project/${id}/assignments/${selected.candidate.id}`,{method:'PUT',body:{enabled:selected.enabled,reason}});clear();setAssignedOffset(0);setRevision(n=>n+1);}
    catch{setError('Stakeholder assignment could not be changed.');}finally{setBusy(false);}}
  const select=(candidate:Candidate,enabled:boolean)=>{setSelected({candidate,enabled});setReason('');setError('');};
  return <section className="panel team-panel"><h2>Project Stakeholders</h2><form className="team-toolbar" onSubmit={e=>{e.preventDefault();setSelected(null);setApplied(query.trim());setSearchOffset(0);setRevision(n=>n+1);}}>
    <Field id="stakeholder-search" label="Search Stakeholders" value={query} maxLength={200} onChange={e=>setQuery(e.target.value)}/><Button type="submit" disabled={!query.trim()||busy}>Search</Button>
    {(query||applied)&&<Button intent="secondary" onClick={clear} disabled={busy}>Clear Search</Button>}</form>
    {applied&&<CandidatePage key={'search'+revision+searchOffset} id={id} query={applied} offset={searchOffset} onPage={setSearchOffset} select={select} clear={clear}/>}
    <CandidatePage key={'assigned'+revision+assignedOffset} id={id} query="" offset={assignedOffset} onPage={setAssignedOffset} select={select}/>
    {selected&&<form className="viewer-confirmation" onSubmit={e=>{e.preventDefault();void save();}}><h3>{selected.enabled?'Assign':'Revoke'} {selected.candidate.name}</h3>
      <Field id="stakeholder-assignment-reason" label="Reason" value={reason} required maxLength={500} onChange={e=>setReason(e.target.value)}/>
      <div className="team-section-nav"><Button type="submit" disabled={busy||!reason.trim()}>Confirm {selected.enabled?'Assignment':'Revocation'}</Button><Button intent="secondary" disabled={busy} onClick={clear}>Cancel</Button></div>
      {error&&<Status error>{error}</Status>}</form>}
  </section>;
}
function CandidatePage({id,query,offset,onPage,select,clear}:{id:string;query:string;offset:number;onPage:(n:number)=>void;select:(a:Candidate,b:boolean)=>void;clear?:()=>void}) {
  const state=useResource(signal=>request<{total:number;viewers:Candidate[]}>(`/api/stakeholders/project/${id}/assignments?${new URLSearchParams({query,limit:'20',offset:String(offset)})}`,{signal}));
  const emptyResult=!!query&&state.data?.total===0;
  useEffect(()=>{if(!emptyResult||!clear)return;const timer=window.setTimeout(clear,5000);return()=>window.clearTimeout(timer);},[emptyResult,clear]);
  return <section className={'stakeholder-assignment-list'+(query?'':' viewer-assigned-list')}><Result state={state}>{data=><><h3>{query?'Search Results':'Assigned Stakeholders ('+data.total+')'}</h3>
    {!data.total&&(query?<p role="alert" className="epms-feedback viewer-no-matches">No matching Stakeholders.</p>:<p>No Stakeholders assigned.</p>)}
    {data.viewers.map(a=><div key={a.id} className="stakeholder-assignment-row"><strong>{a.name}</strong><span>{a.agency}</span><span className="stakeholder-assignment-status" data-tone={a.assigned?(a.active?'success':'danger'):'neutral'}>{a.assigned?(a.active?'Assigned':'Access Unavailable'):'Not assigned'}</span>
      <div>{a.assigned?<Button intent="secondary" onClick={()=>select(a,false)}>Revoke Stakeholder</Button>:a.eligible&&<Button onClick={()=>select(a,true)}>Assign Stakeholder</Button>}</div></div>)}
    {data.total>20&&<Pager total={data.total} offset={offset} onChange={onPage}/>}</>}</Result></section>;
}
