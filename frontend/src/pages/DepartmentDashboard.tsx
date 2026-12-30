import { useEffect, useState } from 'react';
import { Link } from 'react-router';
import { request } from '../api/client';
import type { Employee } from '../api/employees';
import type { ProjectSummary } from '../api/projects';
import { projectsApi, projectStatusLabel } from '../api/projects';
import { Button } from '../components/ui';
import { DashboardDonut, chartColors, statusColors } from '../components/DashboardVisuals';
import { AggregateProgress } from './ProjectPresentation';
import { Result, useResource } from './ProjectSupportShared';
import '../styles/dashboard.css';

export type DepartmentRole = 'SYSTEM_ADMIN' | 'ORG_ADMIN' | 'HR_MANAGER' | 'HR_GENERALIST' | 'AUDITOR' | 'AUDITING_MANAGER' | 'PROJECT_MANAGEMENT_ASSISTANT';
const titles: Record<DepartmentRole,string> = {
  SYSTEM_ADMIN:'System Administrator', ORG_ADMIN:'Organization Administrator', HR_MANAGER:'HR Manager',
  HR_GENERALIST:'HR Generalist', AUDITOR:'Auditor', AUDITING_MANAGER:'Auditing Manager',
  PROJECT_MANAGEMENT_ASSISTANT:'Project Management Assistant',
};
export function departmentRole(employee: Employee): DepartmentRole | null {
  if (employee.activeSecurityPosition === 'AUDITOR' || employee.activeSecurityPosition === 'AUDITING_MANAGER') return employee.activeSecurityPosition;
  if (employee.roles?.some(role => role.code === 'SYSTEM_ADMIN')) return 'SYSTEM_ADMIN';
  if (employee.roles?.some(role => role.code === 'ORG_ADMIN')) return 'ORG_ADMIN';
  if (employee.hrEnabled && (employee.departmentalPosition === 'HR_MANAGER' || employee.departmentalPosition === 'HR_GENERALIST')) return employee.departmentalPosition;
  if (employee.jobCode === 'PROJECT_MANAGEMENT_ASSISTANT') return employee.jobCode;
  return null;
}
type Metric = {label:string;count:number;to:string;color:string};
function Metrics({items}:{items:Metric[]}) {
  return <div className="dash-cards">{items.map(item=><Link key={item.label} to={item.to} aria-label={item.label+" "+item.count}>{item.label}<b>{item.count}</b></Link>)}</div>;
}
async function count(path:string,signal:AbortSignal) {
  const value=await request<{matchingTotal:number}>(path,{signal});
  if (!Number.isSafeInteger(value?.matchingTotal) || value.matchingTotal<0) throw new Error('Invalid total');
  return value.matchingTotal;
}
type Personnel = {total:number;activeAccounts:number;inactiveAccounts:number;activeEmployees:number;suspendedEmployees:number;unassignedDepartment:number;awaitingJob:number;departments:{id:string|null;name:string;count:number}[]};
function PersonnelOverview({system}:{system:boolean}) {
  const state=useResource(async signal=>{
    const result=await request<{overview:Personnel}>('/api/employees/filtered?search=&offset=0&limit=1&account=ALL',{signal});
    if (!result?.overview || !Array.isArray(result.overview.departments)) throw new Error('Invalid personnel summary');
    return result.overview;
  });
  return <section className="dash-box"><h2>Current Employee Accounts</h2>
    <Result state={state}>{data=>{
      const items=[
        {label:'Active Accounts',count:data.activeAccounts,to:'/employees?account=ACTIVE',color:chartColors[1]},
        {label:'Inactive Accounts',count:data.inactiveAccounts,to:'/employees?account=INACTIVE',color:chartColors[4]},
      ];
      return <><Metrics items={[{label:'Total Employee Accounts',count:data.total,to:'/employees',color:chartColors[0]},...items]}/>
        <div className="dash-grid dash-personnel">
          <DashboardDonut title="Account Status" segments={items}/>
          <section className="dash-personnel-metrics"><h3>{system?'Account Setup':'Workforce Overview'}</h3>
            <dl>{[
              {name:'Employees without a Department',n:data.unassignedDepartment,group:'without-department'},
              {name:'Awaiting Job Assignment',n:data.awaitingJob,group:'awaiting-job'},
              ...(system?[]:[{name:'Active Employees',n:data.activeEmployees,group:'active-employees'},
                {name:'Suspended Employees',n:data.suspendedEmployees,group:'suspended-employees'}]),
            ].map(({name,n,group})=><div className="dash-line" key={group}><dt>{name}</dt><dd><Link aria-label={name+' '+n} to={'/employees?group='+group}>{n}</Link></dd></div>)}</dl>
            {!system && <><h3>Employees by Department</h3>{data.departments.map(department=><div key={department.id??'unassigned'} className="dash-row"><div className="dash-line"><span>{department.name}</span><strong>{department.count}</strong></div><progress aria-label={department.name+' employee count'} value={department.count} max={Math.max(data.total,1)}/></div>)}</>}
          </section>
        </div></>;
    }}</Result>
  </section>;
}
function EmploymentOverview({generalist=false}:{generalist?:boolean}) {
  const state=useResource(signal=>request<{canReview:boolean}[]>('/api/employees/employment-requests',{signal}));
  return <section className="dash-box"><h2>Employment Requests</h2>
    <Result state={state}>{items=><>
      <p>{items.length===100?'First 100 pending requests visible to your account': 'Pending requests visible to your account'}</p>
      <Metrics items={[
        ...(generalist?[]:[{label:'Awaiting My Decision',count:items.filter(item=>item.canReview).length,to:'/employment-requests?scope=review',color:chartColors[2]}]),
        {label:generalist?'My Pending Requests':'Other Visible Requests',count:items.filter(item=>!item.canReview).length,to:'/employment-requests?scope='+(generalist?'mine':'other'),color:chartColors[0]},
      ]}/>
      <Link className="team-navigation-button dash-request-action" to="/employment-requests">View Requests</Link>
    </>}</Result>
  </section>;
}
const operations = [
  ['APPOINT','Appointments'],['DIRECTORY','Restrictions Searches'],['IMPOSE','Restriction Decisions'],
  ['LIFT','Restriction Lift Decisions'],['CLEARANCE_GRANT','Clearance Grant Decisions'],['CLEARANCE_REVOKE','Clearance Revocation Decisions'],
];
function AuditOverview() {
  const state=useResource(signal=>Promise.all(operations.map(async ([operation,label],index)=>({
    label,count:await count('/api/employees/security-audit/filtered?'+new URLSearchParams({limit:'1',offset:'0',operation,outcome:'',sort:'NEWEST'}),signal),
    to:'/security-audit?operation='+operation,color:chartColors[index],
  }))));
  return <section className="dash-box"><div className="dash-line"><h2>Security Audit Overview</h2><Link to="/security-audit">Security Audit</Link></div>
    <p>Recorded security events, including unsuccessful attempts. These are not assigned audit cases.</p>
    <Result state={state}>{items=><><Metrics items={items}/><div className="dashboard-chart-grid"><DashboardDonut title="Security Events by Type" segments={items}/></div></>}</Result>
  </section>;
}
export function AssignedSummary({data,to}:{data:{projects:ProjectSummary[];total:number;statusCounts?:Record<string,number>};to:string}) {
  const counts:Record<string,number>={...data.statusCounts};
  if (!data.statusCounts) for (const project of data.projects) counts[project.status]=(counts[project.status]??0)+1;
  return <><Metrics items={[{label:'Assigned Projects',count:data.total,to,color:chartColors[0]},...Object.entries(data.statusCounts??{}).map(([code,count])=>({label:projectStatusLabel(code),count,to:to+'?assignedStatus='+encodeURIComponent(code),color:statusColors[code]??chartColors[5]}))]}/>
    {data.total>0 ? <div className="dashboard-chart-grid"><DashboardDonut title={!data.statusCounts&&data.total>data.projects.length?'Status of Displayed Assigned Projects':'Assigned Project Status'} segments={Object.entries(counts).map(([code,n])=>({label:projectStatusLabel(code),count:n,color:statusColors[code]??chartColors[5]}))}/></div>:<p>No assigned projects.</p>}
  </>;
}
function AssistantOverview() {
  const state=useResource(signal=>projectsApi.assigned(0,signal));
  return <section className="dash-box"><div className="dash-line"><h2>Assigned Project Overview</h2><Link to="/projects/assigned">Assigned Projects</Link></div>
    <Result state={state}>{data=><><AssignedSummary data={data} to="/projects/assigned"/>{data.projects.map(project=><article className="dash-row" key={project.projectId}><h3>{project.name}</h3><AggregateProgress assistant name={project.name} value={project.taskCompletion}/></article>)}</>}</Result>
  </section>;
}
export function DepartmentDashboard({role}:{role:DepartmentRole}) {
  const [revision,setRevision]=useState(0);
  useEffect(()=>{
    const refresh=()=>setRevision(value=>value+1);
    window.addEventListener('focus',refresh);
    return ()=>window.removeEventListener('focus',refresh);
  },[]);
  return <div className="dashboard">
    <div className="dashboard-section-actions"><h1>{titles[role]} Dashboard</h1><Button intent="secondary" onClick={()=>setRevision(value=>value+1)}>Refresh Dashboard</Button></div>
    <div className="dash-stack" key={role+'-'+revision}>
      {role==='AUDITOR'||role==='AUDITING_MANAGER' ? <AuditOverview/> : role==='PROJECT_MANAGEMENT_ASSISTANT' ? <AssistantOverview/> :
        <><PersonnelOverview system={role==='SYSTEM_ADMIN'}/>{role!=='SYSTEM_ADMIN' && <EmploymentOverview generalist={role==='HR_GENERALIST'}/>}<section className="dash-box"><h2>Workspace</h2><div className="dash-links"><Link to="/employees">Employee Records</Link><Link to="/organization">Organization</Link><Link to="/notifications">Notifications</Link>{role==='ORG_ADMIN'&&<Link to="/stakeholders">External Stakeholders</Link>}</div></section></>}
    </div>
  </div>;
}
