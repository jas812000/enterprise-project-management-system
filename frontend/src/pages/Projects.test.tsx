import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes, useNavigate } from 'react-router';
import { expect, it, vi } from 'vitest';
import { AssignedProjects, ProjectDetails, Projects } from './Projects';

const id = '12345678-1234-1234-1234-123456789abc';
const summary = { projectId: id, name: 'Project Alpha', status: 'PENDING_SETUP', startDate: '2027-01-01', endDate: null };
const overview = { ...summary, canReadDraft: false, canEditDraft: false, canReadOperational: false };
const json = (value: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(value), { status }));
function show(path: string, respond: (path: string) => Promise<Response>) {
  const fetcher = vi.fn(respond);
  vi.stubGlobal('fetch', fetcher);
  render(<MemoryRouter initialEntries={[path]}><Routes><Route path="/projects" element={<Projects />} /><Route path="/projects/:projectId" element={<ProjectDetails />} /><Route path="/" element={<AssignedProjects showOverview />} /></Routes></MemoryRouter>);
  return fetcher;
}
it('loads the scoped portfolio, submits filters, pages and opens a limited overview', async () => {
  const fetcher = show('/projects', url => {
    if (url.includes('/capabilities')) return json({ canCreate: false });
    if (url.includes('/overview')) return json(overview);
    if (url.includes('/setup-context')) return json({}, 403);
    if (url.includes('/count?')) return json({ total: 21 });
    return json([summary]);
  });
  const user = userEvent.setup();
  await screen.findByRole('link', { name: summary.name });
  const assigned = screen.getByRole('button', { name: 'Assigned Projects' });
  assigned.focus();
  await user.tab();
  expect(screen.getByRole('button', { name: 'Project Reports' })).toHaveFocus();
  await user.tab();
  expect(screen.getByRole('button', { name: 'Project Notifications' })).toHaveFocus();
  await user.type(screen.getByLabelText('Project Name'), 'Alpha & Beta');
  await user.selectOptions(screen.getByLabelText('Status'), 'PENDING_SETUP');
  await user.selectOptions(screen.getByLabelText('Sort By'), 'UPDATED');
  await user.click(screen.getByRole('button', { name: 'Search Projects' }));
  await waitFor(() => expect(fetcher.mock.calls.some(([url]) => url.includes('query=Alpha+%26+Beta') && url.includes('status=PENDING_SETUP') && url.includes('sort=UPDATED'))).toBe(true));
  await user.click(await screen.findByRole('button', { name: 'Next Projects' }));
  await screen.findByText('Page 2 of 2, 21 matching projects');
  expect(screen.getByRole('button', { name: 'Next Projects' })).toBeDisabled();
  await user.click(screen.getByText('Jan 1, 2027'));
  expect(await screen.findByRole('heading', { name: summary.name })).toBeVisible();
  expect(screen.queryByText(/authorized to edit/)).not.toBeInTheDocument();
  expect(screen.queryByRole('heading', { name: 'Project Setup' })).not.toBeInTheDocument();
  expect(screen.getByRole('button', { name: 'Back to Projects' })).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Edit Project' })).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([url]) => url === '/api/projects/' + id)).toBe(false);
});
it('reads draft details only when authorized and clears previously shown data on denied reload', async () => {
  let revoked = false;
  const fetcher = show('/projects/' + id, url => {
    if (url.endsWith('/setup-context')) return json({}, 403);
    if (url.endsWith('/overview')) return revoked ? json({}, 403) : json({ ...overview, canReadDraft: true, canEditDraft: true });
    return json({ ...summary, description: 'Private draft description', version: 1 });
  });
  expect(await screen.findByText('Private draft description')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Edit Project' })).not.toBeInTheDocument();
  expect(fetcher).toHaveBeenCalledWith('/api/projects/' + id, expect.objectContaining({ method: 'GET' }));
  revoked = true;
  await userEvent.click(screen.getByRole('button', { name: 'Reload Project' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('current authorization');
  expect(screen.queryByText('Private draft description')).not.toBeInTheDocument();
});
it('loads operational descriptions only through the operational endpoint', async () => {
  const fetcher = show('/projects/' + id, url => url.endsWith('/overview')
    ? json({ ...overview, status: 'PLANNED', canReadOperational: true }) : json({ ...summary, description: 'Operational description', version: 1 }));
  expect(await screen.findByText('Operational description')).toBeVisible();
  expect(fetcher).toHaveBeenCalledWith('/api/projects/' + id + '/operational', expect.anything());
  expect(fetcher).not.toHaveBeenCalledWith('/api/projects/' + id, expect.anything());
});
it('uses only assistant discovery and detail APIs in the assigned workspace', async () => {
  let revoked = false;
  const fetcher = show('/', url => url.includes('assistant-projects?')
    ? json({ total: 1, projects: [summary] })
    : revoked ? json({}, 403) : json({ ...summary, description: 'Assistant description', version: 1, setupStatus: 'PENDING_SETUP', lifecycleStatus: null }));
  await userEvent.click(await screen.findByRole('button', { name: summary.name }));
  expect(await screen.findByText('Assistant description', { selector: 'p.project-description' })).toBeVisible();
  expect(screen.queryByRole('textbox', { name: 'Description' })).not.toBeInTheDocument();
  await userEvent.click(screen.getByRole('button',{name:'Propose Draft Changes'}));
  expect(screen.getByRole('textbox', { name: 'Description' })).toHaveValue('Assistant description');
  expect(fetcher.mock.calls.map(([url]) => url)).toEqual(['/api/projects/assistant-projects?limit=20&offset=0', '/api/projects/' + id + '/assistant-project']);
  revoked = true;
  await userEvent.click(screen.getByRole('button', { name: 'Reload Assigned Projects' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('current authorization');
  expect(screen.queryByText('Assistant description', { selector: 'p.project-description' })).not.toBeInTheDocument();
  expect(screen.queryByRole('textbox', { name: 'Description' })).not.toBeInTheDocument();
});
it('rejects malformed direct project identifiers before HTTP', () => {
  const fetcher = show('/projects/invalid', () => json({}));
  expect(screen.getByRole('alert')).toHaveTextContent('Invalid project identifier');
  expect(fetcher).not.toHaveBeenCalled();
});
it('shows empty and unavailable portfolios without exposing management controls', async () => {
  show('/projects', url => url.includes('/capabilities') ? json({ canCreate: false }) : url.includes('/count?') ? json({ total: 0 }) : json([]));
  expect(await screen.findByText('No authorized projects on this page.')).toBeVisible();
  expect(screen.queryByText(/authorized to create/)).not.toBeInTheDocument();
});
it('does not render a denied portfolio as an empty successful result', async () => {
  show('/projects', () => json({}, 403));
  expect(await screen.findByRole('alert')).toHaveTextContent('current authorization');
  expect(screen.queryByText('No authorized projects on this page.')).not.toBeInTheDocument();
});

it('opens the overview with scoped leadership and opens authorized sections directly', async () => {
  const fetcher = show('/projects', url => {
    if (url.endsWith('/capabilities')) return json({ canCreate: false });
    if (url.endsWith('/overview')) return json(overview);
    if (url.endsWith('/setup-context')) return json({ version: 1, canAppointPm: true, pmName: 'Taylor Manager', canAppointPad: true, padName: 'Cameron Assurance', teams: [] });
    if (url.includes('/setup-options?')) return json({ total: 0, items: [] });
    if (url.includes('/count?')) return json({ total: 1 });
    return json([summary]);
  });
  const user = userEvent.setup();
  const card = await screen.findByRole('link', { name: summary.name });
  screen.getByRole('button', { name: 'Clear Filters' }).focus();
  await user.tab();
  expect(card).toHaveFocus();
  await user.keyboard('{Enter}');
  expect(await screen.findByText('Taylor Manager')).toBeVisible();
  expect(screen.getByText('Cameron Assurance')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Create New Project' })).not.toBeInTheDocument();
  screen.getByRole('button', { name: 'Reload Project' }).focus();
  await user.tab();
  expect(screen.getByRole('button', { name: 'Relationships' })).toHaveFocus();
  await user.keyboard('{Enter}');
  expect(await screen.findByRole('heading', { name: 'Current Appointments and Allocations' })).toBeVisible();
  expect(fetcher.mock.calls.some(([url]) => url.endsWith('/setup-context'))).toBe(true);
});

it('refuses an unauthorized project before loading leadership or edit controls', async () => {
  const fetcher = show('/projects/' + id, () => json({}, 403));
  expect(await screen.findByRole('alert')).toHaveTextContent('current authorization');
  expect(screen.queryByRole('button', { name: 'Edit Project' })).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([url]) => url.endsWith('/setup-context'))).toBe(false);
});

it('creates a draft directly from the landing page and opens its overview', async () => {
  const fetcher = show('/projects', url => {
    if (url.endsWith('/capabilities')) return json({ canCreate: true });
    if (url === '/api/auth/csrf') return json({ headerName: 'X-CSRF-TOKEN', parameterName: '_csrf', token: 'test' });
    if (url === '/api/projects') return json({ projectId: id }, 201);
    if (url.endsWith('/overview')) return json(overview);
    if (url.endsWith('/setup-context')) return json({ version: 1, canEdit: true, canRead: true, teams: [] });
    if (url.includes('/count?')) return json({ total: 0 });
    return json([]);
  });
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Create New Project' }));
  await user.type(screen.getByLabelText('Project Name'), 'Project Alpha');
  await user.type(screen.getByLabelText('Description'), 'Acceptance project');
  await user.click(screen.getByRole('button', { name: 'Create Draft' }));
  expect(await screen.findByRole('heading', { name: summary.name })).toBeVisible();
  expect(await screen.findByRole('button', { name: 'Draft' })).toBeVisible();
  expect(fetcher).toHaveBeenCalledWith('/api/projects', expect.objectContaining({ method: 'POST' }));
});

it('does not load setup mutations for a finalized project', async () => {
  const fetcher = show('/projects/' + id, url => url.endsWith('/overview') ? json({ ...overview, status: 'PLANNED' }) : json({ management: [], teams: [] }));
  expect(await screen.findByRole('button', { name: 'Open Project Workflow' })).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Edit Project' })).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([url]) => url.endsWith('/setup-context'))).toBe(false);
});

it.each(['Workflow','Support'])('places the remaining button after open Project %s', async first=>{
  const other=first==='Workflow'?'Support':'Workflow';
  show('/projects/'+id,url=>url.endsWith('/overview')?json({...overview,status:'RETURNED',canReadTasks:false}):
    url.endsWith('/lifecycle-workspace')?json({status:'RETURNED',interim:[],finalReviews:[],returned:[],teams:[],people:[],requests:null,blockers:null}):json({},403));
  await userEvent.click(await screen.findByText('Open Project '+first));
  const heading=await screen.findByRole('heading',{name:'Project '+first});
  const button=screen.getByText('Open Project '+other);
  expect(heading.compareDocumentPosition(button)&Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
  expect(screen.queryByText('Open Tasks')).toBeNull();
  await userEvent.click(button);
  expect((await screen.findByText('Project Workflow')).compareDocumentPosition(screen.getByText('Project Support'))&Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
});
it('offers tasks only with explicit access and keeps them closed initially',async()=>{
  show('/projects/'+id,url=>url.endsWith('/overview')?json({...overview,status:'IN_PROGRESS',canReadTasks:true}):json({},403));
  expect(await screen.findByText('Open Tasks')).toHaveAttribute('aria-expanded','false');
});

it('shows scoped per-project assistant progress and task status aggregate on detail',async()=>{
  const finalized={...summary,status:'IN_PROGRESS',taskCompletion:25};
  show('/',url=>url.includes('assistant-projects?')?json({total:2,projects:[finalized,{...summary,projectId:'22345678-1234-1234-1234-123456789abc',name:'Project Bravo'}]})
    :json({...finalized,description:'Scoped description',version:1,setupStatus:'FINALIZED',lifecycleStatus:'IN_PROGRESS',taskStatusCounts:{COMPLETED:1,TO_DO:2,IN_REVIEW:1,CANCELLED:1}}));
  expect(await screen.findByLabelText('Project Alpha task completion')).toHaveAttribute('value','25');
  expect(screen.getByText('Task Completion: Pending')).toBeVisible();
  await userEvent.click(screen.getByRole('button',{name:'Project Alpha'}));
  expect(await screen.findByLabelText('Task Status Distribution')).toBeVisible();
  expect(screen.getByText('Cancelled')).toBeVisible();
  expect(screen.getByText('To Do')).toBeVisible();
  expect(screen.queryByText('Task Board')).toBeNull();
});

it('renders a neutral empty task status circle for an assigned pending project',async()=>{
  const bravo={...summary,name:'Project Bravo'};
  show('/',url=>url.includes('assistant-projects?')?json({total:1,projects:[bravo]})
    :json({...bravo,description:'Pending setup',version:1,setupStatus:'PENDING_SETUP',lifecycleStatus:null,taskCompletion:null,taskStatusCounts:{}}));
  await userEvent.click(await screen.findByRole('button',{name:'Project Bravo'}));
  const chart=await screen.findByLabelText('Task Status Distribution');
  expect(chart.querySelector('.dashboard-donut[data-empty="true"]')).toHaveTextContent('0Total');
  expect(chart).not.toHaveTextContent('No data available.');
  expect(screen.getByText('Task Completion: Pending')).toBeVisible();
  expect(chart).not.toHaveTextContent('0%');
});

function HistoryControls() {
  const navigate=useNavigate();
  return <><button onClick={()=>void navigate(-1)}>Browser Back</button><button onClick={()=>void navigate(1)}>Browser Forward</button></>;
}
it('filters assigned projects across server pages and restores the list using browser history',async()=>{
  const bravo={...summary,projectId:'12345678-1234-1234-1234-123456789abd',name:'Project Bravo',status:'IN_PROGRESS'};
  const others=Array.from({length:20},(_,index)=>({...summary,projectId:'12345678-1234-1234-1234-'+String(index).padStart(12,'0'),name:'Pending '+index}));
  const fetcher=vi.fn((url:string)=>url.includes('assistant-projects?')?json({projects:url.includes('offset=20')?[bravo]:others,total:21,statusCounts:{PENDING_SETUP:20,IN_PROGRESS:1}}):json({...bravo,description:'Authorized detail',setupStatus:'FINALIZED',lifecycleStatus:'IN_PROGRESS'}));
  vi.stubGlobal('fetch',fetcher);
  render(<MemoryRouter initialEntries={['/']}><HistoryControls/><AssignedProjects showOverview/></MemoryRouter>);
  const user=userEvent.setup();
  await user.click(await screen.findByRole('link',{name:'In Progress 1'}));
  await user.click(await screen.findByRole('button',{name:'Project Bravo'}));
  expect(await screen.findByText('Authorized detail')).toBeVisible();
  await user.click(screen.getByRole('button',{name:'Browser Back'}));
  expect(await screen.findByRole('button',{name:'Project Bravo'})).toBeVisible();
  expect(screen.getByRole('heading',{name:'In Progress — Assigned Projects (1)'})).toBeVisible();
  expect(screen.queryByRole('button',{name:'Pending 0'})).toBeNull();
  await user.click(screen.getByRole('button',{name:'Browser Forward'}));
  expect(await screen.findByText('Authorized detail')).toBeVisible();
  await user.click(screen.getByRole('button',{name:'Back to Assigned Projects'}));
  expect(await screen.findByRole('button',{name:'Project Bravo'})).toBeVisible();
  await user.click(screen.getByRole('link',{name:'Assigned Projects 21'}));
  expect(await screen.findByRole('button',{name:'Pending 0'})).toBeVisible();
  expect(fetcher.mock.calls.some(([url])=>url.includes('offset=20'))).toBe(true);
});
it('matches a delivery stage across all scoped dashboard pages and excludes unrelated projects',async()=>{
  const first=Array.from({length:50},(_,index)=>({...summary,projectId:'p'+index,name:'Other '+index,deliveryStage:'ON_HOLD'}));
  const selected={...summary,status:'IN_PROGRESS',deliveryStage:'AWAITING_ASSURANCE',taskCompletion:20};
  const fetcher=show('/projects?deliveryStage=AWAITING_ASSURANCE',url=>json({totalProjects:51,deliveryCounts:{ON_HOLD:50,AWAITING_ASSURANCE:1},projects:url.includes('offset=50')?[selected]:first}));
  expect(await screen.findByRole('link',{name:summary.name})).toBeVisible();
  expect(screen.getByText('1 matching projects')).toBeVisible();
  expect(screen.queryByRole('link',{name:'Other 0'})).toBeNull();
  expect(fetcher.mock.calls.some(([url])=>url.includes('offset=50'))).toBe(true);
});
it('opens a zero-count delivery stage and does not substitute other projects',async()=>{
  show('/projects?deliveryStage=DELIVERED',()=>json({totalProjects:1,deliveryCounts:{AWAITING_ASSURANCE:1},projects:[{...summary,deliveryStage:'AWAITING_ASSURANCE'}]}));
  expect(await screen.findByText('0 matching projects')).toBeVisible();
  expect(screen.queryByRole('link',{name:summary.name})).toBeNull();
});
it('shows only authorized aggregate delivery progress on direct project navigation',async()=>{
  const fetcher=show('/projects/'+id,url=>url.endsWith('/overview')?json({...overview,status:'IN_PROGRESS',canReadTasks:false}):url.endsWith('/me')?json({jobCode:'PAD_TEAM_LEAD'}):url.includes('/dashboard?')?json({totalProjects:1,deliveryCounts:{AWAITING_ASSURANCE:1},projects:[{...summary,status:'IN_PROGRESS',deliveryStage:'AWAITING_ASSURANCE',taskCompletion:20}]}):json({},403));
  expect(await screen.findByLabelText('Task Completion')).toHaveTextContent('20%');
  expect(screen.getByLabelText('Task Completion')).toHaveTextContent('80%');
  expect(screen.getByText('Delivery readiness: Awaiting Assurance')).toBeVisible();
  expect(screen.getByLabelText(summary.name+' task completion')).toHaveAttribute('value','20');
  expect(fetcher.mock.calls.some(([url])=>url.includes('/tasks'))).toBe(false);
});
it('does not display progress for a delivery lead without an assigned delivery stage',async()=>{
  const fetcher=show('/projects/'+id,url=>url.endsWith('/overview')?json({...overview,status:'IN_PROGRESS',canReadTasks:false}):url.endsWith('/me')?json({jobCode:'PAD_TEAM_LEAD'}):url.includes('/dashboard?')?json({totalProjects:1,deliveryCounts:{},projects:[{...summary,taskCompletion:90,deliveryStage:null}]}):json({},403));
  await screen.findByRole('heading',{name:summary.name});
  await waitFor(()=>expect(fetcher.mock.calls.some(([url])=>url.includes('/dashboard?'))).toBe(true));
  expect(screen.queryByLabelText('Task Completion')).toBeNull();
});

it('shows only aggregate Viewer project information and rejects revoked overview access', async () => {
  let revoked = false;
  const fetcher = show('/projects', url => {
    if (url.endsWith('/capabilities')) return json({canCreate:false,viewer:true});
    if (url.includes('/dashboard?')) return json({totalProjects:1,projects:[{...summary,status:'IN_PROGRESS',taskCompletion:20}]});
    if (url.endsWith('/overview')) return revoked ? json({},403) : json({...overview,status:'IN_PROGRESS',viewerRead:true,taskCompletion:20,canReadTasks:false});
    return json({},403);
  });
  expect(await screen.findByRole('link',{name:summary.name})).toBeVisible();
  expect(screen.getByRole('progressbar',{name:'Project Alpha task completion'})).toHaveValue(20);
  await userEvent.click(screen.getByRole('link',{name:summary.name}));
  expect(await screen.findByRole('heading',{name:'Project Progress'})).toBeVisible();
  expect(screen.queryByRole('button',{name:'Open Project Workflow'})).not.toBeInTheDocument();
  expect(screen.queryByRole('button',{name:'Open Project Support'})).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([url])=>url.includes('/tasks')||url.includes('/operational'))).toBe(false);
  revoked = true;
  await userEvent.click(screen.getByRole('button',{name:'Reload Project'}));
  expect(await screen.findByRole('alert')).toBeVisible();
  expect(screen.queryByRole('progressbar')).not.toBeInTheDocument();
});
it('lists assigned Viewers by default, removes a revoked Viewer, and supports explicit reassignment', async () => {
  let assigned = true;
  let reject = false;
  const candidate = {id:'87654321-1234-1234-1234-123456789abc',name:'Avery Viewer',eligible:true};
  const fetcher = show('/projects/'+id,url=>{
    if(url.endsWith('/overview'))return json({...overview,status:'IN_PROGRESS',canManageViewers:true});
    if(url.endsWith('/csrf'))return json({headerName:'X-CSRF-TOKEN',token:'test-token'});
    if(url.includes('/viewers?')){
      const query = new URL(url,'https://epms.invalid').searchParams.get('query');
      const viewers = assigned || query === 'Avery' ? [{...candidate,assigned,active:assigned}] : [];
      return json({total:viewers.length,viewers});
    }
    if(url.endsWith('/viewers/'+candidate.id)){
      if(reject)return json({},403);
      assigned = !assigned;
      return json({eventId:'test',assigned});
    }
    return json({},403);
  });
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button',{name:'Revoke Access'}));
  expect(screen.getByRole('button',{name:'Confirm Revocation'})).toBeDisabled();
  await user.type(screen.getByLabelText('Reason'),'Withdraw access');
  reject = true;
  await user.click(screen.getByRole('button',{name:'Confirm Revocation'}));
  expect(await screen.findByText('Viewer assignment could not be changed. Reload to check current authority.')).toBeVisible();
  expect(screen.getByText('Avery Viewer')).toBeVisible();
  reject = false;
  await user.click(screen.getByRole('button',{name:'Confirm Revocation'}));
  expect(await screen.findByText('No Viewers assigned.')).toBeVisible();
  expect(screen.queryByText('Avery Viewer')).not.toBeInTheDocument();
  await user.type(screen.getByLabelText('Search Viewers'),'Avery');
  await user.click(screen.getByRole('button',{name:'Search'}));
  expect(await screen.findByText('Not assigned')).toBeVisible();
  await user.click(screen.getByRole('button',{name:'Clear Search'}));
  expect(await screen.findByText('No Viewers assigned.')).toBeVisible();
  await user.type(screen.getByLabelText('Search Viewers'),'Avery');
  await user.click(screen.getByRole('button',{name:'Search'}));
  await user.click(await screen.findByRole('button',{name:'Assign Viewer'}));
  expect(screen.getByRole('button',{name:'Confirm Assignment'})).toBeDisabled();
  await user.type(screen.getByLabelText('Reason'),'Restore progress access');
  await user.click(screen.getByRole('button',{name:'Confirm Assignment'}));
  expect(await screen.findByRole('button',{name:'Revoke Access'})).toBeVisible();
  expect(screen.getByLabelText('Search Viewers')).toHaveValue('');
  expect(screen.queryByRole('region',{name:'Search Results'})).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([url])=>url.includes('query=Avery'))).toBe(true);
});
it('resets an active Viewer search after revocation', async () => {
  let assigned = true;
  show('/projects/'+id,url=>{
    if(url.endsWith('/overview'))return json({...overview,status:'IN_PROGRESS',canManageViewers:true});
    if(url.endsWith('/csrf'))return json({headerName:'X-CSRF-TOKEN',token:'test-token'});
    if(url.includes('/viewers?')){
      const query = new URL(url,'https://epms.invalid').searchParams.get('query');
      const viewers = assigned || query === 'Avery' ? [{id:'viewer-id',name:'Avery Viewer',eligible:true,assigned,active:assigned}] : [];
      return json({total:viewers.length,viewers});
    }
    if(url.endsWith('/viewers/viewer-id')){assigned=false;return json({eventId:'test',assigned});}
    return json({},403);
  });
  const user = userEvent.setup();
  await screen.findByRole('button',{name:'Revoke Access'});
  await user.type(screen.getByLabelText('Search Viewers'),'Avery');
  await user.click(screen.getByRole('button',{name:'Search'}));
  expect(await within(screen.getByRole('region',{name:'Search Results'})).findByText('Already assigned')).toBeVisible();
  await user.click(within(screen.getByRole('region',{name:'Assigned Viewers'})).getByRole('button',{name:'Revoke Access'}));
  await user.type(screen.getByLabelText('Reason'),'Withdraw access');
  await user.click(screen.getByRole('button',{name:'Confirm Revocation'}));
  expect(await screen.findByText('No Viewers assigned.')).toBeVisible();
  expect(screen.queryByText('Avery Viewer')).not.toBeInTheDocument();
  expect(screen.getByLabelText('Search Viewers')).toHaveValue('');
});

it.each([0,1,2])('keeps %i assigned Viewers visible with and without search results',async count=>{
  const candidates=['Avery Viewer','Blake Viewer','Cora Viewer'].map((name,index)=>({
    id:'viewer-'+index,name,eligible:true,assigned:index<count,active:index<count,
  }));
  const fetcher=show('/projects/'+id,url=>{
    if(url.endsWith('/overview'))return json({...overview,status:'IN_PROGRESS',canManageViewers:true});
    if(url.includes('/viewers?')){
      const query=new URL(url,'https://epms.invalid').searchParams.get('query');
      const viewers=query==='Viewer'?candidates:query?[]:candidates.filter(candidate=>candidate.assigned);
      return json({total:viewers.length,viewers});
    }
    return json({},403);
  });
  const user=userEvent.setup();
  const assigned=await screen.findByRole('region',{name:'Assigned Viewers'});
  expect(await within(assigned).findByRole('heading',{name:'Assigned Viewers ('+count+')'})).toBeVisible();
  expect(within(assigned).queryAllByRole('button',{name:'Revoke Access'})).toHaveLength(count);
  const assignedStatuses=within(assigned).queryAllByText('Assigned',{exact:true});
  expect(assignedStatuses).toHaveLength(count);
  for(const status of assignedStatuses) expect(status).toHaveAttribute('data-tone','success');
  if(count===0){
    const empty=within(assigned).getByText('No Viewers assigned.');
    expect(empty).toBeVisible();
    expect(empty).not.toHaveAttribute('role','alert');
  }
  expect(screen.queryByRole('region',{name:'Search Results'})).not.toBeInTheDocument();
  await user.type(screen.getByLabelText('Search Viewers'),'Viewer');
  await user.click(screen.getByRole('button',{name:'Search'}));
  const results=screen.getByRole('region',{name:'Search Results'});
  expect(await within(results).findByRole('heading',{name:'Search Results (3)'})).toBeVisible();
  expect(results.compareDocumentPosition(assigned)&Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
  expect(within(results).queryAllByText('Already assigned')).toHaveLength(count);
  expect(within(results).queryAllByRole('button',{name:'Assign Viewer'})).toHaveLength(3-count);
  expect(within(results).queryByRole('button',{name:'Revoke Access'})).not.toBeInTheDocument();
  expect(within(assigned).queryAllByRole('button',{name:'Revoke Access'})).toHaveLength(count);
  await user.click(screen.getByRole('button',{name:'Clear Search'}));
  expect(screen.queryByRole('region',{name:'Search Results'})).not.toBeInTheDocument();
  expect(screen.getByLabelText('Search Viewers')).toHaveValue('');
  expect(within(assigned).getByRole('heading',{name:'Assigned Viewers ('+count+')'})).toBeVisible();
  await user.type(screen.getByLabelText('Search Viewers'),'Unknown');
  await user.click(screen.getByRole('button',{name:'Search'}));
  const noMatches=await within(screen.getByRole('region',{name:'Search Results'})).findByRole('alert');
  expect(noMatches).toHaveTextContent('No matching Viewers.');
  expect(noMatches).toHaveClass('epms-feedback','viewer-no-matches');
  expect(noMatches).toBeVisible();
  expect(within(assigned).getByRole('heading',{name:'Assigned Viewers ('+count+')'})).toBeVisible();
  expect(fetcher.mock.calls.filter(([url])=>url.includes('/viewers?')&&!new URL(url,'https://epms.invalid').searchParams.get('query'))).toHaveLength(1);
});

it.each(['assignment','revocation'])('cancels Viewer %s and clears the search without changing existing assignments',async action=>{
  const candidates=[
    {id:'avery-id',name:'Avery Viewer',eligible:true,assigned:true,active:true},
    {id:'blake-id',name:'Blake Viewer',eligible:true,assigned:false,active:false},
  ];
  const fetcher=show('/projects/'+id,url=>{
    if(url.endsWith('/overview'))return json({...overview,status:'IN_PROGRESS',canManageViewers:true});
    if(url.includes('/viewers?')){
      const query=new URL(url,'https://epms.invalid').searchParams.get('query');
      const viewers=query?candidates:candidates.filter(candidate=>candidate.assigned);
      return json({total:viewers.length,viewers});
    }
    return json({},403);
  });
  const user=userEvent.setup();
  const assigned=await screen.findByRole('region',{name:'Assigned Viewers'});
  expect(await within(assigned).findByRole('heading',{name:'Assigned Viewers (1)'})).toBeVisible();
  await user.type(screen.getByLabelText('Search Viewers'),'Viewer');
  await user.click(screen.getByRole('button',{name:'Search'}));
  const results=screen.getByRole('region',{name:'Search Results'});
  expect(await within(results).findByRole('heading',{name:'Search Results (2)'})).toBeVisible();
  await user.click(action==='assignment'
    ?within(results).getByRole('button',{name:'Assign Viewer'})
    :within(assigned).getByRole('button',{name:'Revoke Access'}));
  await user.type(screen.getByLabelText('Reason'),'Discard this reason');
  await user.click(screen.getByRole('button',{name:'Cancel'}));
  expect(screen.queryByRole('region',{name:'Search Results'})).not.toBeInTheDocument();
  expect(screen.getByLabelText('Search Viewers')).toHaveValue('');
  expect(screen.queryByLabelText('Reason')).not.toBeInTheDocument();
  expect(within(assigned).getByRole('heading',{name:'Assigned Viewers (1)'})).toBeVisible();
  expect(within(assigned).getByText('Avery Viewer')).toBeVisible();
  expect(screen.queryByText('Blake Viewer')).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([url])=>/\/viewers\/(avery|blake)-id/.test(url))).toBe(false);
});

it.each(['unchanged','replacement typed','replacement submitted'])(
  'dismisses empty Viewer search safely after five seconds: %s',async scenario=>{
    const candidates=[
      {id:'avery-id',name:'Avery Viewer',eligible:true,assigned:true,active:true},
      {id:'blake-id',name:'Blake Viewer',eligible:true,assigned:true,active:true},
      {id:'cora-id',name:'Cora Viewer',eligible:true,assigned:false,active:false},
    ];
    const fetcher=show('/projects/'+id,url=>{
      if(url.endsWith('/overview'))return json({...overview,status:'IN_PROGRESS',canManageViewers:true});
      if(url.includes('/viewers?')){
        const query=new URL(url,'https://epms.invalid').searchParams.get('query');
        const viewers=query==='Unknown'?[]:query==='Cora'?[candidates[2]]:candidates.filter(candidate=>candidate.assigned);
        return json({total:viewers.length,viewers});
      }
      return json({},403);
    });
    const assigned=await screen.findByRole('region',{name:'Assigned Viewers'});
    expect(await within(assigned).findByRole('heading',{name:'Assigned Viewers (2)'})).toBeVisible();
    const input=screen.getByLabelText('Search Viewers');
    vi.useFakeTimers({toFake:['setTimeout','clearTimeout']});
    try {
      await act(async()=>{
        fireEvent.change(input,{target:{value:'Unknown'}});
      });
      await act(async()=>{fireEvent.click(screen.getByRole('button',{name:'Search'}));});
      expect(screen.getByRole('alert')).toHaveTextContent('No matching Viewers.');
      expect(screen.getByRole('alert')).toHaveClass('epms-feedback','viewer-no-matches');
      await act(async()=>{await vi.advanceTimersByTimeAsync(4999);});
      expect(screen.getByRole('alert')).toBeVisible();
      expect(input).toHaveValue('Unknown');
      if(scenario!=='unchanged'){
        await act(async()=>{fireEvent.change(input,{target:{value:'Cora'}});});
      }
      if(scenario==='replacement submitted'){
        await act(async()=>{fireEvent.click(screen.getByRole('button',{name:'Search'}));});
        expect(within(screen.getByRole('region',{name:'Search Results'})).getByText('Cora Viewer')).toBeVisible();
      }
      await act(async()=>{await vi.advanceTimersByTimeAsync(1);});
      expect(screen.queryByText('No matching Viewers.')).not.toBeInTheDocument();
      expect(input).toHaveValue(scenario==='unchanged'?'':'Cora');
      if(scenario==='replacement submitted'){
        expect(within(screen.getByRole('region',{name:'Search Results'})).getByText('Cora Viewer')).toBeVisible();
      }else{
        expect(screen.queryByRole('region',{name:'Search Results'})).not.toBeInTheDocument();
      }
      expect(within(assigned).getByRole('heading',{name:'Assigned Viewers (2)'})).toBeVisible();
      expect(within(assigned).getByText('Avery Viewer')).toBeVisible();
      expect(within(assigned).getByText('Blake Viewer')).toBeVisible();
      expect(fetcher.mock.calls.some(([url])=>/\/viewers\/(avery|blake|cora)-id/.test(url))).toBe(false);
    }finally{vi.useRealTimers();}
  });
