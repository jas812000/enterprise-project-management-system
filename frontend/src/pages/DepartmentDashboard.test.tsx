import { render, screen, within } from '@testing-library/react';
import { MemoryRouter } from 'react-router';
import { expect, it, vi } from 'vitest';
import { DepartmentDashboard, departmentRole, AssignedSummary } from './DepartmentDashboard';
import type { Employee } from '../api/employees';

const person={userId:'a',active:true,archived:false,roles:[]} as unknown as Employee;
it('requires active departmental authority, not just an HR or audit job label',()=>{
  expect(departmentRole({...person,jobCode:'HR_MANAGER'})).toBeNull();
  expect(departmentRole({...person,departmentalPosition:'HR_MANAGER',hrEnabled:true})).toBe('HR_MANAGER');
  expect(departmentRole({...person,jobCode:'AUDITOR'})).toBeNull();
  expect(departmentRole({...person,activeSecurityPosition:'AUDITOR'})).toBe('AUDITOR');
  expect(departmentRole({...person,roles:[{code:'SYSTEM_ADMIN',name:'System Administrator',assignmentId:'s'}]})).toBe('SYSTEM_ADMIN');
});
it('uses protected filtered totals and does not request audit or employment queues as system administrator',async()=>{
  const fetcher=vi.fn<(path:string)=>Promise<Response>>(async ()=>Response.json({matchingTotal:26,employees:[],overview:{total:26,activeAccounts:24,inactiveAccounts:2,activeEmployees:24,suspendedEmployees:2,unassignedDepartment:0,awaitingJob:1,departments:[]}}));
  vi.stubGlobal('fetch',fetcher);
  render(<MemoryRouter><DepartmentDashboard role="SYSTEM_ADMIN"/></MemoryRouter>);
  expect(await screen.findByRole('link',{name:/Active Accounts 24/i})).toHaveAttribute('href','/employees?account=ACTIVE');
  expect(screen.getByRole('link',{name:/Inactive Accounts 2/i})).toHaveAttribute('href','/employees?account=INACTIVE');
  expect(screen.getByLabelText('Account Status')).toBeVisible();
  expect(screen.getByRole('link',{name:'Employees without a Department 0'})).toHaveAttribute('href','/employees?group=without-department');
  expect(screen.getByRole('link',{name:'Awaiting Job Assignment 1'})).toHaveAttribute('href','/employees?group=awaiting-job');
  expect(fetcher.mock.calls.every(([path])=>path.startsWith('/api/employees/filtered?'))).toBe(true);
});
it.each(['HR_MANAGER','HR_GENERALIST','ORG_ADMIN'] as const)('uses only the visible employment queue for %s',async role=>{
  vi.stubGlobal('fetch',vi.fn(async (path:string)=>Response.json(path.endsWith('/employment-requests')?[{canReview:role!=='HR_GENERALIST'}]:{overview:{total:4,activeAccounts:4,inactiveAccounts:0,activeEmployees:4,suspendedEmployees:0,unassignedDepartment:0,awaitingJob:0,departments:[]}})));
  render(<MemoryRouter><DepartmentDashboard role={role}/></MemoryRouter>);
  expect(await screen.findByRole('link',{name:role==='HR_GENERALIST'?/My Pending Requests 1/:/Awaiting My Decision 1/})).toHaveAttribute('href',role==='HR_GENERALIST'?'/employment-requests?scope=mine':'/employment-requests?scope=review');
  expect(await screen.findByRole('link',{name:'View Requests'})).toHaveClass('dash-request-action');
  expect(await screen.findByRole('link',{name:'Active Employees 4'})).toHaveAttribute('href','/employees?group=active-employees');
  expect(screen.getByRole('link',{name:'Suspended Employees 0'})).toHaveAttribute('href','/employees?group=suspended-employees');
  if(role==='HR_GENERALIST') expect(screen.queryByText('Awaiting My Decision')).toBeNull();
  else expect(screen.getByRole('link',{name:'Other Visible Requests 0'})).toHaveAttribute('href','/employment-requests?scope=other');
});
it('keeps department counts and bars inside the compact workforce column',async()=>{
  vi.stubGlobal('fetch',vi.fn(async(path:string)=>Response.json(path.endsWith('/employment-requests')?[]:{overview:{
    total:27,activeAccounts:27,inactiveAccounts:0,activeEmployees:27,suspendedEmployees:0,
    unassignedDepartment:1,awaitingJob:0,departments:[{id:'pad',name:'Project Assurance & Delivery (PAD)',count:5},{id:'pm',name:'Project Management',count:13},{id:null,name:'Unassigned',count:1}],
  }})));
  render(<MemoryRouter><DepartmentDashboard role="ORG_ADMIN"/></MemoryRouter>);
  const heading=await screen.findByRole('heading',{name:'Employees by Department'});
  const column=heading.closest('.dash-personnel-metrics');
  expect(column).toBeVisible();
  expect(screen.getByRole('heading',{name:'Workforce Overview'}).closest('.dash-personnel-metrics')).toBe(column);
  for(const [name,count] of [['Project Assurance & Delivery (PAD)',5],['Project Management',13],['Unassigned',1]] as const){
    const bar=screen.getByRole('progressbar',{name:name+' employee count'});
    expect(column).toContainElement(bar);
    expect(bar).toHaveAttribute('value',String(count));
    expect(bar).toHaveAttribute('max','27');
  }
});
it.each(['AUDITOR','AUDITING_MANAGER'] as const)('charts recorded audit events without project or directory reads for %s',async role=>{
  const fetcher=vi.fn(async (path:string)=>Response.json({matchingTotal:path.includes('operation=DIRECTORY')?15:2,events:[]}));
  vi.stubGlobal('fetch',fetcher);
  render(<MemoryRouter><DepartmentDashboard role={role}/></MemoryRouter>);
  expect(await screen.findByRole('link',{name:/Restrictions Searches 15/})).toHaveAttribute('href','/security-audit?operation=DIRECTORY');
  expect(screen.getByLabelText('Security Events by Type')).toBeVisible();
  expect(fetcher.mock.calls.length).toBe(6);
  expect(fetcher.mock.calls.every(([path])=>path.startsWith('/api/employees/security-audit/filtered?'))).toBe(true);
});
it('does not report a denied request as zero employees',async()=>{
  vi.stubGlobal('fetch',vi.fn(async()=>new Response(null,{status:403})));
  render(<MemoryRouter><DepartmentDashboard role="SYSTEM_ADMIN"/></MemoryRouter>);
  expect(await screen.findByText(/unavailable within your current authorization/)).toBeVisible();
  expect(screen.queryByLabelText('Account Status')).toBeNull();
});
it('labels assistant chart as page-scoped while the tile shows aggregate assignments',()=>{
  render(<MemoryRouter><AssignedSummary data={{total:21,projects:[{projectId:'p',name:'Alpha',status:'PLANNED',startDate:null,endDate:null}]}} to="#assigned-project-list"/></MemoryRouter>);
  expect(screen.getByRole('link',{name:/Assigned Projects 21/})).toBeVisible();
  expect(within(screen.getByLabelText('Status of Displayed Assigned Projects')).getByText('1 (100%)')).toBeVisible();
});
