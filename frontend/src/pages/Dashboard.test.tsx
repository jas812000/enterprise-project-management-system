import { render, screen, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router';
import { expect, it, vi } from 'vitest';
import { Dashboard } from './Dashboard';
import { ProjectTasks } from './ProjectTasks';

const team = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
const statusCounts = { COMPLETED: 1, CANCELLED: 1, IN_REVIEW: 1 };
const project = { projectId: 'alpha', name: 'Alpha', status: 'IN_PROGRESS' as const,
  startDate: '2027-01-01', endDate: '2027-03-01', canReadOperational: true, canReadDraft: false, canEditDraft: false };
const metrics = { total: 3, completed: 1, cancelled: 1, overdue: 1,
  teams: [{ team_id: team, team_name: 'Development', total: 3, outstanding: 1, completed: 1, overdue: 1 }],
  dashboard: { statusCounts, blocked: 0, recoveryRequired: 0, upcoming: 0,
    teamStatusCounts: Object.entries(statusCounts).map(([status,count]) => ({team_id:team,status,count})) } };
const task = { taskId:'one', projectId:'alpha', title:'Review schema', dueDate:'2027-01-01', status:'IN_REVIEW' };
const data = { asOf:'2027-01-02', totalProjects:1, activeProjects:1, completedProjects:0, taskProjects:1,
  total:3, myOpen:0, myReviews:1, overdue:1, blocked:0, unassigned:0, recoveryRequired:0, upcoming:0, unread:2,
  statusCounts, projectStatusCounts:{IN_PROGRESS:1}, projects:[{...project,metrics}], myTasks:[], reviewTasks:[task],
  calendar:[{itemId:'two',projectId:'alpha',kind:'TASK_DEADLINE',title:'Test API',scheduledOn:'2027-01-03'}] };
function show(value:unknown) {
  const fetcher=vi.fn< (path:string,options:RequestInit)=>Promise<Response> >().mockImplementation(async ()=>Response.json(value));
  vi.stubGlobal('fetch',fetcher);
  render(<MemoryRouter><Dashboard/></MemoryRouter>);
  return fetcher;
}
it('uses a scoped read and excludes cancelled work from both completion bars', async ()=>{
  const fetcher=show(data);
  expect(await screen.findByLabelText('Alpha completion')).toHaveAttribute('max','2');
  expect(fetcher).toHaveBeenCalledWith('/api/project-portfolio/dashboard?limit=5&offset=0',
    expect.objectContaining({method:'GET',cache:'no-store'}));
  await userEvent.click(screen.getByText(/Team Overview/));
  expect(screen.getByLabelText('Development completion')).toHaveAttribute('value','1');
  expect(screen.getAllByText('50%')).toHaveLength(2);
  expect(screen.getByText('Team Board')).toHaveAttribute('href','/projects/alpha?view=teams&team='+team);
  expect(screen.getByText('Cancelled (1)')).toHaveAttribute('href','/projects/alpha?view=list&column=CANCELLED');
  expect(screen.getByText('Review schema').closest('a')).toHaveAttribute('href','/projects/alpha?task=one');
  expect(screen.getByText('Test API').closest('a')).toHaveAttribute('href','/projects/alpha?task=two');
  expect(screen.getByText('Open Calendar')).toHaveAttribute('href','/projects/reports?view=calendar');
});
it('keeps aggregate counts separate from project pages and personal previews',async ()=>{
  const fetcher=show({...data,totalProjects:6,myOpen:13,myTasks:[{...task,title:'My task'}]});
  await userEvent.click(await screen.findByText('Next Projects'));
  expect(await screen.findByText('Page 2 of 2')).toBeVisible();
  expect(fetcher.mock.calls[1][0]).toMatch(/offset=5$/);
  expect(screen.getByText('My Open Tasks (13)')).toBeVisible();
  expect(screen.getByText('My task').closest('a')).toHaveAttribute('href','/projects/alpha?task=one');
  expect(screen.getByText('Next Projects')).toBeDisabled();
});
it('hides task sections when project access excludes task metrics',async ()=>{
  show({...data,taskProjects:0,projects:[{...project,metrics:null}],calendar:[]});
  expect(await screen.findByText('Alpha')).toBeVisible();
  expect(screen.queryByText('Task Board')).toBeNull();
  expect(screen.queryByText('Review schema')).toBeNull();
});
it('does not display fake progress for empty projects',async ()=>{
  show({...data,projects:[{...project,metrics:{...metrics,total:0,cancelled:0,completed:0,teams:[]}}]});
  expect(await screen.findByText('No tasks to count')).toBeVisible();
  expect(screen.queryByRole('progressbar')).toBeNull();
});
it('supports an empty portfolio',async ()=>{
  show({...data,totalProjects:0,activeProjects:0,completedProjects:0,taskProjects:0,projectStatusCounts:{},projects:[],calendar:[]});
  expect(await screen.findByText('Browse Projects')).toHaveAttribute('href','/projects');
  expect(screen.getByText('Active Projects')).toHaveTextContent('0');
  expect(screen.queryByLabelText('Project Status Distribution')).toBeNull();
  expect(screen.getByText('No authorized finalized projects.')).toBeVisible();
  expect(screen.queryByText('View Teams')).toBeNull();
  expect(screen.getByText('Active Projects').closest('[data-layout]')).toContainElement(screen.getByText('Upcoming Deadlines & Events'));
  expect(screen.queryByLabelText('Task Status Distribution')).toBeNull();
});
it('removes previously visible data on denied refresh',async ()=>{
  const fetcher=show(data);
  await screen.findByText('Alpha');
  fetcher.mockResolvedValueOnce(Response.json({},{status:403}));
  await userEvent.click(screen.getByText('Refresh Dashboard'));
  expect(await screen.findByRole('alert')).toHaveTextContent('unavailable');
  expect(screen.queryByText('Alpha')).toBeNull();
});
it.each(['view=list&column=CANCELLED','view=teams&team='+team,'view=list&column=RECOVERY','view=board&team=bad&column=bad&includeCancelled=true'])('limits dashboard board parameters for %s',async query=>{
  const fetcher=vi.fn(async (path:string)=>Response.json(path.includes('/board?')?{total:0,cards:[]}:{teams:[]}));
  vi.stubGlobal('fetch',fetcher);
  render(<ProjectTasks project={project} initialView={new URLSearchParams(query)}/>);
  await screen.findByText('Clear Filters');
  const url=fetcher.mock.calls[0][0];
  if(query.includes('CANCELLED')) expect(url).toContain('column=CANCELLED&includeCancelled=true');
  else if(query.includes('RECOVERY')) expect(url).toContain('column=RECOVERY');
  else if(query.includes(team)){
    expect(url).toContain('team='+team);
    expect(screen.getByRole('button',{name:/Group by Team/})).toHaveAttribute('aria-pressed','true');
    await userEvent.click(screen.getByText('Clear Filters'));
    await screen.findByText('No active tasks found.');
    expect(screen.queryByText(/Team filter active/)).toBeNull();
  } else expect(url).not.toMatch(/team=|column=|includeCancelled/);
});

it('keeps a visible empty team without inventing any task counts',async()=>{
  show({...data,projects:[{...project,metrics:{...metrics,teams:[...metrics.teams,
    {team_id:'empty',team_name:'Bravo',total:0,completed:0,outstanding:0,overdue:0}]}}]});
  await userEvent.click(await screen.findByText('Team Overview (2)'));
  expect(screen.getByText('Bravo')).toBeVisible();
  expect(screen.queryByLabelText('Bravo completion')).toBeNull();
  expect(screen.getByLabelText('Alpha completion')).toHaveAttribute('max','2');
});

it('charts the full authorized portfolio, not the current project page, and hides restricted task charts',async()=>{
  show({...data,totalProjects:6,taskProjects:0,projectStatusCounts:{IN_PROGRESS:4,RETURNED:2},projects:[{...project,metrics:null}]});
  const chart=await screen.findByLabelText('Project Status Distribution');
  expect(chart).toHaveTextContent('4 (67%)');
  expect(chart).toHaveTextContent('2 (33%)');
  expect(screen.queryByLabelText('Task Status Distribution')).toBeNull();
});

it('shows scoped team summaries when a PAD user has no projects',async()=>{
  vi.stubGlobal('fetch',vi.fn(async(path:string)=>Response.json(path.startsWith('/api/teams/directory?')
    ? {total:1,active:1,inactive:0,matchingTotal:1,teams:[{teamId:'delivery',name:'PAD Delivery',lifecycleStatus:'ACTIVE',memberCount:2}]}
    : {...data,totalProjects:0,activeProjects:0,completedProjects:0,taskProjects:0,projectStatusCounts:{},projects:[],calendar:[]})));
  render(<MemoryRouter><Dashboard pad/></MemoryRouter>);
  expect(await screen.findByText('PAD Delivery')).toHaveAttribute('href','/teams/delivery');
  expect(screen.getByText('Visible Teams')).toHaveTextContent('1');
  const teams=screen.getByText('Project Assurance & Delivery — Teams').closest('section')!;
  const progress=screen.getByText('Project Progress Overview').closest('section')!;
  expect(teams.compareDocumentPosition(progress)&Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
  expect(screen.getByText('View Teams')).toHaveAttribute('href','/teams');
  expect(screen.queryByLabelText('Project Status Distribution')).toBeNull();
  expect(screen.queryByLabelText('Task Status Distribution')).toBeNull();
});

it('places scoped project and calendar panels in two compact rows',async()=>{
  show({...data,taskProjects:0,projects:[{...project,metrics:null}],calendar:[]});
  const projectLink=await screen.findByText('Alpha');
  const top=screen.getByText('Active Projects').closest('[data-layout]');
  const details=screen.getByText('Graphical Summary').closest('[data-layout]');
  expect(top).toHaveAttribute('data-layout','overview');
  expect(top).toContainElement(screen.getByText('Upcoming Deadlines & Events'));
  expect(details).toHaveAttribute('data-layout','progress');
  expect(details).toContainElement(projectLink);
  expect(screen.queryByText('Task Attention')).toBeNull();
  expect(screen.queryByText('Completion excludes cancelled tasks.')).toBeNull();
});

it('retains the task dashboard layout when task metrics are authorized',async()=>{
  show(data);
  await screen.findByText('Alpha');
  expect(screen.getByText('Active Projects').closest('[data-layout]')).toBeNull();
  expect(screen.getByText('Upcoming Deadlines & Events').closest('.dash-grid')).toContainElement(screen.getByText('Task Attention'));
  expect(screen.getByLabelText('Task Status Distribution')).toBeVisible();
});

it('keeps independently authorized PAD team information when project access fails',async()=>{
  vi.stubGlobal('fetch',vi.fn(async(path:string)=>path.startsWith('/api/teams/directory?')
    ? Response.json({total:1,active:1,inactive:0,matchingTotal:1,teams:[{teamId:'delivery',name:'PAD Delivery',lifecycleStatus:'ACTIVE',memberCount:2}]})
    : Response.json({},{status:403})));
  render(<MemoryRouter><Dashboard pad/></MemoryRouter>);
  expect(await screen.findByRole('alert')).toHaveTextContent('unavailable');
  expect(await screen.findByText('PAD Delivery')).toHaveAttribute('href','/teams/delivery');
  expect(screen.queryByText('Active Projects')).toBeNull();
});

it('shows an empty delivery pipeline for a PAD team lead without projects',async()=>{
  const fetcher=vi.fn(async (path:string)=>Response.json(path.startsWith('/api/teams/directory?')
    ? {total:1,active:1,inactive:0,pendingSetup:0,archived:0,matchingTotal:1,teams:[{teamId:'delivery',name:'PAD Delivery',lifecycleStatus:'ACTIVE',memberCount:2}]}
    : {...data,totalProjects:0,activeProjects:0,completedProjects:0,taskProjects:0,projectStatusCounts:{},projects:[],calendar:[],deliveryCounts:{}}));
  vi.stubGlobal('fetch',fetcher);
  render(<MemoryRouter><Dashboard pad padLead/></MemoryRouter>);
  expect(await screen.findByText('Project Delivery Pipeline')).toBeVisible();
  expect(screen.queryByLabelText('Authorized Team Status')).toBeNull();
  expect(await screen.findByText('PAD Delivery')).toBeVisible();
  expect(screen.queryByLabelText('Project Status Distribution')).toBeNull();
});

it('shows authorized stakeholder aggregate completion without task shortcuts',async()=>{
  vi.stubGlobal('fetch',vi.fn(async()=>Response.json({...data,taskProjects:0,projects:[{...project,metrics:null,taskCompletion:40}],calendar:[]})));
  render(<MemoryRouter><Dashboard viewer/></MemoryRouter>);
  expect(await screen.findByLabelText('Alpha task completion')).toHaveAttribute('value','40');
  const chart=screen.getByLabelText('Project Status Distribution');
  expect(within(chart).getByText('1 (100%)')).toBeVisible();
  expect(screen.queryByText('Task Board')).toBeNull();
});

it('displays zero-count project statuses and a separate delivery-stage chart',async()=>{
  vi.stubGlobal('fetch',vi.fn(async(path:string)=>Response.json(path.startsWith('/api/teams/directory?')
    ? {total:0,active:0,inactive:0,matchingTotal:0,teams:[]}
    : {...data,taskProjects:0,projects:[{...project,metrics:null,taskCompletion:25,deliveryStage:'AWAITING_ASSURANCE'}],calendar:[],deliveryCounts:{AWAITING_ASSURANCE:1}})));
  render(<MemoryRouter><Dashboard pad padLead/></MemoryRouter>);
  const delivery=await screen.findByLabelText('Delivery Stage Distribution');
  expect(delivery).toHaveTextContent('Ready For Delivery');
  expect(delivery).toHaveTextContent('Delivered');
  const projectChart=screen.getByLabelText('Project Status Distribution');
  expect(projectChart).toHaveTextContent('Planned');
  expect(projectChart).toHaveTextContent('Completed');
  expect(projectChart).toHaveTextContent('Delivered');
  expect(screen.queryByText('Task Board')).toBeNull();
});

it('charts every authorized project, not just the current page of the delivery portfolio',async()=>{
  vi.stubGlobal('fetch',vi.fn(async(path:string)=>Response.json(path.startsWith('/api/teams/directory?')
    ? {total:0,active:0,inactive:0,matchingTotal:0,teams:[]}
    : {...data,totalProjects:6,activeProjects:2,completedProjects:1,taskProjects:0,
        projectStatusCounts:{IN_PROGRESS:2,PLANNED:1,COMPLETED:1,DELIVERED:1,ON_HOLD:1},
        deliveryCounts:{AWAITING_ASSURANCE:3,READY_FOR_DELIVERY:1,DELIVERED:1,ON_HOLD:1},
        projects:Array.from({length:5},(_,i)=>({...project,projectId:'p'+i,name:'Authorized '+i,metrics:null})),calendar:[]})));
  render(<MemoryRouter><Dashboard pad padLead/></MemoryRouter>);
  const pipeline=await screen.findByLabelText('Delivery Stage Distribution');
  const chart=screen.getByLabelText('Project Status Distribution');
  expect(within(pipeline).getByText('3 (50%)')).toBeVisible();
  expect(within(chart).getByText('2 (33%)')).toBeVisible();
  expect(within(pipeline).getByText('6')).toBeVisible();
  expect(within(chart).getByText('6')).toBeVisible();
  expect(screen.getByText('Page 1 of 2')).toBeVisible();
});

it('links all delivery stages and team tiles to their exact directories, including zeros',async()=>{
  vi.stubGlobal('fetch',vi.fn(async(path:string)=>Response.json(path.startsWith('/api/teams/directory?')
    ? {total:1,active:1,inactive:0,matchingTotal:1,teams:[]}
    : {...data,taskProjects:0,projects:[{...project,metrics:null,taskCompletion:25,deliveryStage:'AWAITING_ASSURANCE'}],calendar:[],deliveryCounts:{AWAITING_ASSURANCE:1}})));
  render(<MemoryRouter><Dashboard pad padLead/></MemoryRouter>);
  await screen.findByText('Project Delivery Pipeline');
  for(const stage of ['AWAITING_ASSURANCE','AWAITING_DELIVERY_ASSIGNMENT','DELIVERY_IN_PROGRESS','READY_FOR_DELIVERY','DELIVERED','ON_HOLD','CANCELLED']) {
    const link=screen.getAllByRole('link').find(item=>item.getAttribute('href')==='/projects?deliveryStage='+stage);
    expect(link).toBeVisible();
  }
  expect(await screen.findByRole('link',{name:/Visible Teams/})).toHaveAttribute('href','/teams');
  expect(screen.getByRole('link',{name:/^Active Teams 1$/})).toHaveAttribute('href','/teams?status=ACTIVE');
  expect(screen.getByRole('link',{name:/Inactive Teams/})).toHaveAttribute('href','/teams?status=INACTIVE');
});
