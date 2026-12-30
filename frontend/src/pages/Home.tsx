import { useEffect, useState } from 'react';
import { employeeApi } from '../api/employees';
import { CybersecurityWorkspace } from './SecurityRestrictions';
import { Dashboard } from './Dashboard';
import { DepartmentDashboard, departmentRole } from './DepartmentDashboard';
import type { DepartmentRole } from './DepartmentDashboard';
import { OrganizationBranding } from '../appearance/Branding';
import { PageHeading } from '../components/ui';
import { AssignedProjects } from './Projects';
import { useSession } from '../auth/session';
export function Home() {
  const { session } = useSession();
  const owner = session.kind === 'authenticated' ? session.user.userId : undefined;
  const [access,setAccess] = useState<{owner:string;cyber:boolean;pad:boolean;role:DepartmentRole|null;job:string|null}|null>(null);
  useEffect(()=>{
    if(!owner || session.kind !== 'authenticated') return;
    const controller = new AbortController();
    void employeeApi.self(controller.signal).then(employee=>{
      if(!controller.signal.aborted) setAccess({owner,cyber: employee.activeSecurityPosition==='CYBERSECURITY_MANAGER'||employee.activeSecurityPosition==='CYBERSECURITY_ANALYST',pad: ['PAD_MANAGER','PAD_TEAM_LEAD','PAD_TEAM_MEMBER'].includes(employee.jobCode??''),role:departmentRole(employee),job:employee.jobCode??null});
    }).catch(()=>{if(!controller.signal.aborted)setAccess({owner,cyber:false,pad:false,role:null,job:null});});
    return ()=>controller.abort();
  },[owner,session]);
  if (session.kind !== 'authenticated') return null;
  if (access?.owner !== owner) return <p>Loading Dashboard…</p>;
  if (session.user.initialAccessRestricted && access?.owner === owner && access?.job==='PROJECT_MANAGEMENT_ASSISTANT') return <><PageHeading>Project Management Assistant Dashboard</PageHeading><AssignedProjects showOverview key={owner}/></>;
  if (!session.user.initialAccessRestricted && access?.owner === owner && access?.cyber) return <CybersecurityWorkspace key={owner}/>;
  if (!session.user.initialAccessRestricted && access?.owner === owner && access?.role) return <><OrganizationBranding /><DepartmentDashboard key={owner} role={access.role}/></>;
  if (!session.user.initialAccessRestricted) return <><OrganizationBranding /><Dashboard key={session.user.userId} pad={access?.pad===true} padLead={access?.job==='PAD_TEAM_LEAD'} viewer={access?.job==='VIEWER'} /></>;
  return <><PageHeading>Welcome to EPMS</PageHeading><p>Enterprise Project Management System</p>
    <section className="panel"><h2>Your Workspace</h2><p>Your account is active. Operational access is available after an authorized assignment. You can use Home, My Profile, Settings, About and personal notifications. Reload after an administrator assigns access.</p></section>
    <AssignedProjects showOverview key={session.user.userId} /></>;
}
