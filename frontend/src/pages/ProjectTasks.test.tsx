import { act, render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { ProjectTasks } from './ProjectTasks';

const project = { projectId: 'alpha', name: 'Alpha', status: 'PLANNED' as const, startDate: '2027-01-01',
  endDate: '2027-03-01', canReadOperational: true, canReadDraft: false, canEditDraft: false };
const card = { task_id: 'task', team_id: 'dev', team_name: 'Development', title: 'Prepare release', labels: [],
  version: 3, lifecycle_status_code: 'TO_DO', start_date: '2027-01-02', due_date: '2027-02-01', priority_code: 'HIGH' };

async function open(status = 200, version = 3, assigned = false) {
  const user = userEvent.setup();
  const writes: unknown[] = [];
  vi.stubGlobal('fetch', vi.fn(async (url: string, init: RequestInit) => {
    const json = (value: unknown, code = 200) => new Response(JSON.stringify(value), { status: code });
    if (url.endsWith('/csrf')) return json({ headerName: 'X-CSRF', token: 'test' });
    if (init.method !== 'GET') {
      writes.push([url, init.method, JSON.parse(String(init.body))]);
      return json({}, status);
    }
    if (url.includes('/board?')) return json({ total: 1, cards: [{ ...card, assignee_id: assigned ? 'other' : null }] }, status === 403 ? 403 : 200);
    if (url.endsWith('/reports/metrics')) return json({ total: 1 });
    if (url.endsWith('/support')) return json({ actorId: 'me', teams: [{ participationId: 'part', name: 'Dev', kind: 'DEVELOPMENT' }] });
    if (url.includes('/workspace?')) return json({ canViewRoster: true, members: [{ active: true, userId: 'me', displayName: 'Alex' }] });
    return json({ ...card, participation_id: 'part', version });
  }));
  render(<ProjectTasks project={project} />);
  await user.click(screen.getByText('Open Tasks'));
  return { user, writes };
}

it('keeps controls hidden on a denied board', async () => {
  await open(403);
  expect(await screen.findByRole('alert')).toHaveTextContent('unavailable');
  expect(screen.queryByText('Create Task')).toBeNull();
  expect(screen.queryByRole('button', { name: 'Open Task Reports' })).toBeNull();
});
it('blocks editing when the list is stale', async () => {
  const { user } = await open(200, 4);
  await user.click(await screen.findByText(/Prepare release/));
  expect(await screen.findByRole('alert')).toHaveTextContent('changed');
  expect(screen.queryByText('Edit Task')).toBeNull();
});
it('creates with a development participation and project dates', async () => {
  const { user, writes } = await open();
  await user.click(await screen.findByText('Create Task'));
  await user.selectOptions(screen.getByLabelText('Development Team'), 'part');
  await user.type(screen.getByLabelText('Task Title'), 'Plan');
  await user.type(screen.getByLabelText('Start Date'), '2027-01-02');
  await user.type(screen.getByLabelText('Due Date'), '2027-01-05');
  await user.click(screen.getByText('Save Task'));
  await screen.findByText('Task saved.');
  expect(writes).toEqual([['/api/projects/alpha/tasks', 'POST', { title: 'Plan', description: '', priorityCode: 'MEDIUM',
    startDate: '2027-01-02', dueDate: '2027-01-05', participationId: 'part' }]]);
});
it('keeps unsaved edits after a version conflict', async () => {
  const { user, writes } = await open(409);
  await user.click(await screen.findByText(/Prepare release/));
  await user.click(await screen.findByText('Edit Task'));
  await user.type(screen.getByLabelText('Task Title'), ' now');
  await user.click(screen.getByText('Save Task'));
  expect(await screen.findByRole('alert')).toHaveTextContent('Reload tasks');
  expect(screen.getByLabelText('Task Title')).toHaveValue('Prepare release now');
  expect(writes).toEqual([['/api/projects/alpha/tasks/task', 'PUT', expect.objectContaining({ version: 3, title: 'Prepare release now' })]]);
});
it.each(['select','assign','reassign'])('sends the version for %s', async action => {
  const { user, writes } = await open(200, 3, action === 'reassign');
  await user.click(await screen.findByText(/Prepare release/));
  if (action === 'select') await user.click(await screen.findByText('Assign to Me'));
  else {
    expect(screen.queryByLabelText('Team Member')).toBeNull();
    await user.click(await screen.findByText(action === 'assign' ? 'Assign Task' : 'Reassign Task'));
    await user.selectOptions(await screen.findByLabelText('Team Member'), 'me');
    if (action === 'reassign') {
      expect(screen.getByText('Reassign Task')).toBeDisabled();
      await user.type(screen.getByLabelText('Reassignment Reason'), 'Coverage');
    }
    await user.click(screen.getByText(action === 'assign' ? 'Assign Task' : 'Reassign Task'));
  }
  await screen.findByText('Task saved.');
  expect(writes).toEqual([['/api/projects/alpha/tasks/task/' + action, 'POST', { version: 3,
    ...(action === 'select' ? {} : { assigneeId: 'me' }), ...(action === 'reassign' ? { reason: 'Coverage' } : {}) }]]);
});

it('shows both project date limits without submitting', async () => {
  const {user, writes} = await open();
  await user.click(await screen.findByText('Create Task'));
  await user.type(screen.getByLabelText('Start Date'), '2026-12-31');
  await user.type(screen.getByLabelText('Due Date'), '2027-03-02');
  await user.click(screen.getByText('Save Task'));
  expect(screen.getByText(/before the project start date/)).toBeVisible();
  expect(screen.getByText(/after the project end date/)).toBeVisible();
  expect(writes).toHaveLength(0);
});
it('claims through the existing versioned selection endpoint', async () => {
  const {user, writes} = await open();
  await user.click(await screen.findByRole('button', {name:/Assign to Me/}));
  await screen.findByText('Task saved.');
  expect(writes).toEqual([['/api/projects/alpha/tasks/task/select','POST',{version:3}]]);
});

it.each(['CANCELLED','ALL','ON_HOLD','RETURNED'])('requests the scoped %s filter',async status => {
  const {user} = await open();
  await user.selectOptions(await screen.findByLabelText('Task Status'),status);
  await user.click(screen.getByText('Apply Filters'));
  const calls = vi.mocked(fetch).mock.calls.map(c=>String(c[0])).filter(u=>u.includes('/board?'));
  const params = new URL(calls.at(-1)!,'https://example.invalid').searchParams;
  expect(params.get('column')).toBe(status==='ALL'?null:status);
  expect(params.has('includeCancelled')).toBe(['ALL','CANCELLED'].includes(status));
});

it('retains a denied board result after transient feedback would expire',async()=>{
  vi.useFakeTimers({toFake:['setTimeout','clearTimeout']});
  try {
    vi.stubGlobal('fetch',vi.fn(async()=>new Response('{}',{status:403})));
    await act(async()=>{render(<ProjectTasks project={project} initialView={new URLSearchParams('view=board')}/>);});
    expect(screen.getByRole('alert')).toHaveTextContent('unavailable');
    await act(async()=>{await vi.advanceTimersByTimeAsync(6000);});
    expect(screen.getByRole('alert')).toHaveTextContent('unavailable');
    expect(screen.queryByText('Loading tasks…')).toBeNull();
  } finally {vi.useRealTimers();}
});

it.each([['TO_DO','Start Task','START'],['RETURNED','Restart Task','RESTART'],['IN_PROGRESS','Submit for Review','SUBMIT']])(
  'uses the current assignment and version for detail action %s',async (status,title,operation)=>{
    const item={...card,lifecycle_status_code:status,assignee_id:'me',participation_id:'part'};
    const writes:unknown[]=[];
    vi.stubGlobal('fetch',vi.fn(async(url:string,init:RequestInit)=>{
      if(url.endsWith('/csrf')) return Response.json({headerName:'X-CSRF',token:'test'});
      if(init.method==='POST'){writes.push([url,JSON.parse(String(init.body))]);return Response.json({});}
      if(url.includes('/board?')) return Response.json({total:1,cards:[item]});
      if(url.endsWith('/support')) return Response.json({actorId:'me',teams:[]});
      if(url.includes('/workspace?')) return Response.json({canViewRoster:false});
      return Response.json(item);
    }));
    render(<ProjectTasks project={{...project,status:'IN_PROGRESS'}} initialView={new URLSearchParams('view=list')}/>);
    await userEvent.click(await screen.findByText('Prepare release'));
    await userEvent.click(await screen.findByRole('button',{name:title}));
    await screen.findByText('Task saved.');
    expect(writes).toEqual([['/api/projects/alpha/tasks/task/lifecycle',{operation,version:3}]]);
  });


it('opens the independent task report only from a readable task workspace', async () => {
  const { user } = await open();
  const button = await screen.findByRole('button', { name: 'Open Task Reports' });
  expect(vi.mocked(fetch).mock.calls.map(c => String(c[0]))).not.toContain('/api/projects/alpha/tasks/reports/metrics');
  await user.click(button);
  expect(await screen.findByRole('button', { name: 'Export PDF' })).toBeEnabled();
  expect(vi.mocked(fetch).mock.calls.map(c => String(c[0]))).toContain('/api/projects/alpha/tasks/reports/metrics');
  await user.click(screen.getByRole('button', { name: 'Close Task Reports' }));
  expect(screen.queryByRole('button', { name: 'Export PDF' })).toBeNull();
});
