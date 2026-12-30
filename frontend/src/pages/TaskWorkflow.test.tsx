import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { openCorrections, ReviewerManagement, TaskWorkflow } from './TaskWorkflow';

const card = {task_id:'task',team_id:'dev',team_name:'Dev',title:'Prepare',priority_code:'HIGH',
  start_date:'2027-01-01',due_date:'2027-01-03',version:5,assignee_id:'worker',overdue:false,board_column:'IN_REVIEW',labels:[],
  lifecycle_status_code:'IN_REVIEW'};
async function open(state:string, prior=false, lead=true, recovery=false) {
  const user = userEvent.setup();
  const writes:unknown[] = [];
  const assignments = prior || recovery ? [{user_id:'lead',assigned_at:'2026-12-01',unassigned_at:'2026-12-02',end_reason_code:'TEAM_REPLACEMENT'}] : [];
  const data = {...card,lifecycle_status_code:state,assignee_id:recovery ? null : 'worker'};
  vi.stubGlobal('fetch',vi.fn(async (url:string,init:RequestInit) => {
    const json = (body:unknown) => new Response(JSON.stringify(body),{headers:{'Content-Type':'application/json'}});
    if (url.endsWith('/csrf')) return json({headerName:'X-CSRF',token:'test'});
    if (init.method === 'POST') {
      writes.push([url,JSON.parse(String(init.body))]);
      return json({});
    }
    if (url.includes('/board?')) return json({cards:[card,{...card,task_id:'other',title:'Earlier'},{...card,task_id:'next',title:'New candidate'}],total:3});
    if (url.endsWith('/other')) return json({title:'Earlier'});
    return json({taskId:'task',canReview:lead,assignments,statuses:[],definitions:[],dependencies:[{depends_on_task_id:'other',created_at:'2026-12-02',removed_at:state === 'TO_DO' ? null : '2026-12-03'}]});
  }));
  render(<TaskWorkflow id="alpha" card={data} detail={{...data,participation_id:'part',description:null}}
    lead={lead} manage={lead} actor="lead" status="IN_PROGRESS" busy={false} save={action => {void action();}}
    members={['lead','worker'].map(userId => ({userId,displayName:userId,active:true,membershipId:userId,joinedAt:'2026-12-01'}))}/>);
  await user.click(screen.getByText('Workflow and History'));
  await screen.findByText('Task History');
  return {user,writes};
}
it('excludes previous assignees from approval and return',async () => {
  await open('IN_REVIEW',true);
  expect(screen.queryByText('Approve Task')).toBeNull();
  expect(screen.queryByText('Return for Correction')).toBeNull();
});
it('does not offer management commands to a team member',async () => {
  await open('TO_DO',false,false);
  for (const title of ['Grant Reviewer Access','Add Prerequisite','Cancel Task','Put on Hold'])
    expect(screen.queryByText(title)).toBeNull();
});
it.each([
  ['IN_REVIEW','Approve Task','APPROVE'],['IN_REVIEW','Return for Correction','RETURN'],
  ['IN_PROGRESS','Put on Hold','HOLD'],['ON_HOLD','Resume Task','RESUME'],['TO_DO','Cancel Task','CANCEL'],
])('sends the current version for %s / %s',async (state,title,operation) => {
  const {user,writes} = await open(state);
  await user.click(screen.getByRole('button',{name:title}));
  const button = screen.getByText('Confirm '+title);
  const reason = screen.queryByLabelText('Reason');
  if (reason) await user.selectOptions(reason,'OTHER');
  const input = screen.queryByLabelText('Explanation');
  if (input) {
    await user.click(button);
    expect(writes).toHaveLength(0);
    await user.type(input,'Needs revision');
  }
  await user.click(button);
  expect(writes).toEqual([['/api/projects/alpha/tasks/task/lifecycle',{operation,version:5,
    ...(reason ? {reasonCode:'OTHER'} : {}),...(input ? {comment:'Needs revision'} : {})}]]);
});
it('removes an existing prerequisite with an explanation',async () => {
  const {user,writes} = await open('TO_DO');
  await user.click(screen.getByText('Remove Prerequisite'));
  await screen.findByText('Earlier');
  await user.selectOptions(screen.getByLabelText('Prerequisite Task'),'other');
  await user.type(screen.getByLabelText('Explanation'),'Independent');
  await user.click(screen.getByText('Confirm Remove Prerequisite'));
  expect(writes).toEqual([['/api/projects/alpha/tasks/task/dependencies/remove',{version:5,prerequisiteId:'other',reason:'Independent'}]]);
});
it('recovers an ended assignment using the reassignment endpoint',async () => {
  const {user,writes} = await open('IN_REVIEW',false,true,true);
  await user.click(screen.getByText('Recover Assignment'));
  await user.selectOptions(screen.getByLabelText('Team Member'),'worker');
  await user.type(screen.getByLabelText('Explanation'),'Coverage');
  await user.click(screen.getByText('Confirm Recover Assignment'));
  expect(writes).toEqual([['/api/projects/alpha/tasks/task/reassign',{version:5,assigneeId:'worker',reason:'Coverage'}]]);
});
it('only lists open deficiencies on the current review',() => {
  const issue = {deficiency_id:'a',operation_code:'DEFICIENCY',project_version:1};
  expect(openCorrections([{id:'r',assignment:null,current:true,history:{events:[issue,
    {...issue,operation_code:'SUBMIT',project_version:2},{...issue,deficiency_id:'b'}]}}])).toEqual([{...issue,deficiency_id:'b'}]);
});
it.each(['Grant','Revoke'])('limits %s reviewer requests to the team participation',async verb => {
  const user = userEvent.setup();
  const writes:unknown[] = [];
  vi.stubGlobal('fetch',vi.fn(async (url:string,init:RequestInit) => {
    const json = (body:unknown) => new Response(JSON.stringify(body));
    if (url.endsWith('/csrf')) return json({headerName:'X-CSRF',token:'test'});
    if (init.method==='POST') {writes.push([url,JSON.parse(String(init.body))]);return json({});}
    if (url.includes('/workspace?')) return json({canViewRoster:true,members:[{userId:'worker',displayName:'Jamie',active:true}]});
    return json({taskId:'task',reviewers:verb==='Grant'?[]:[{id:'worker',name:'Jamie',lead:false}]});
  }));
  render(<ReviewerManagement id="alpha" card={{...card,canManage:true,reviewers:verb==='Grant'?[]:[{id:'worker',name:'Jamie',lead:false}],participation_id:'part'}} actor="lead" busy={false} save={action=>{void action();}}/>);
  await user.click(screen.getByRole('button',{name:'View Reviewers'}));
  const title = verb+' Reviewer Access';
  await user.click(await screen.findByText(title));
  await user.selectOptions(screen.getByLabelText('Team Member'),'worker');
  await user.type(screen.getByLabelText('Explanation'),'Coverage');
  await user.click(screen.getByText('Confirm '+title));
  expect(writes).toEqual([['/api/projects/alpha/tasks/reviewers',{operation:verb.toUpperCase(),participationId:'part',reviewerId:'worker',reason:'Coverage'}]]);
});
it('excludes the task itself and existing prerequisites',async () => {
  const {user,writes} = await open('TO_DO');
  await user.click(screen.getByText('Add Prerequisite'));
  await screen.findByRole('option',{name:/New candidate/});
  expect(screen.queryByRole('option',{name:/Earlier/})).toBeNull();
  expect(screen.queryByRole('option',{name:/Prepare/})).toBeNull();
  await user.selectOptions(screen.getByLabelText('Prerequisite Task'),'next');
  await user.click(screen.getByText('Confirm Add Prerequisite'));
  expect(writes).toEqual([['/api/projects/alpha/tasks/task/dependencies',{version:5,prerequisiteId:'next'}]]);
});

it('shows correction before expanding history, with newest events first and no review power',async () => {
  const user = userEvent.setup();
  const data = {...card,lifecycle_status_code:'RETURNED'};
  vi.stubGlobal('fetch',vi.fn(async () => new Response(JSON.stringify({
    taskId:'task',assignments:[],definitions:[],dependencies:[],canReview:false,
    statuses:[{new_status_code:'TO_DO',changed_at:'2026-12-01'},
      {new_status_code:'RETURNED',changed_at:'2026-12-04',actor:'Alex Lead',comment:'Add foreign keys'}]
  }))));
  render(<TaskWorkflow id="alpha" card={data} detail={{...data,participation_id:'part',description:null}}
    actor="worker" members={[]} lead={false} manage={false} status="IN_PROGRESS" busy={false} save={vi.fn()}/>);
  expect(await screen.findByText('Add foreign keys')).toBeVisible();
  await user.click(screen.getByText('Workflow and History'));
  const entries = screen.getAllByRole('listitem');
  expect(entries[0]).toHaveTextContent('Required Correction');
  expect(entries[0]).toHaveTextContent('Alex Lead');
  expect(entries[1]).toHaveTextContent('Task Created');
  expect(screen.queryByText('Approve Task')).toBeNull();
});
it('keeps cancellation read-only even for leads',async () => {
  await open('CANCELLED');
  for (const name of ['Grant Reviewer Access','Put on Hold','Cancel Task','Resume Task','Recover Assignment'])
    expect(screen.queryByText(name)).toBeNull();
});

it.each(['lead','worker'])('displays authorized dependency links and reserves correction callouts for the assignee (%s)', async actor => {
  const data={...card,blocked:true,lifecycle_status_code:'RETURNED',assignee_id:'worker'};
  vi.stubGlobal('fetch',vi.fn(async () => new Response(JSON.stringify({
    taskId:'task',assignments:[],definitions:[],canReview:false,
    dependencies:[{depends_on_task_id:'earlier',title:'Earlier task',created_at:'2026-12-01'}],
    dependents:[{id:'later',title:'Later task'}],
    statuses:[{new_status_code:'RETURNED',changed_at:'2026-12-04',actor:'Alex Lead',comment:'Add foreign keys'}]
  }))));
  render(<TaskWorkflow id="alpha" card={data} detail={{...data,participation_id:'part',description:null}}
    actor={actor} members={[]} lead={actor==='lead'} manage={actor==='lead'} status="IN_PROGRESS" busy={false} save={vi.fn()}/>);
  expect(await screen.findByRole('link',{name:'Earlier task'})).toHaveAttribute('href','/projects/alpha?task=earlier');
  const warning=screen.getByText('Blocked by unfinished prerequisites.');
  expect(warning).toHaveAttribute('role','alert');
  expect(warning).toHaveAttribute('data-tone','warning');
  expect(warning.parentElement).toHaveClass('task-prerequisite-warning');
  for (const label of ['Active Reviewers','Prerequisites','Dependent Tasks'])
    expect(screen.getByText(label).tagName).toBe('DT');
  expect(screen.getByRole('link',{name:'Later task'})).toHaveAttribute('href','/projects/alpha?task=later');
  expect(Boolean(screen.queryByText('Add foreign keys'))).toBe(actor==='worker');
  await userEvent.click(screen.getByText('Workflow and History'));
  expect(screen.getAllByText('Add foreign keys')).toHaveLength(actor==='worker'?2:1);
});

it('shows reviewer history on demand with named actors and read-only project manager controls',async () => {
  const user = userEvent.setup();
  const fetcher = vi.fn(async (url:string) => new Response(JSON.stringify({total:21,events:[{
    event_id:'internal-event-id',operation_code:url.endsWith('offset=20')?'GRANT':'REVOKE',
    reason:url.endsWith('offset=20')?'Temporary coverage':'Coverage finished',
    occurred_at:'2026-12-21T18:00:00Z',reviewer_name:'Jamie Member',actor_name:'Alex Lead'
  }]})));
  vi.stubGlobal('fetch',fetcher);
  render(<ReviewerManagement id="alpha" card={{...card,canManage:false,participation_id:'part',
    reviewers:[{id:'lead',name:'Alex Lead',lead:true}]}} actor="manager" busy={false} save={vi.fn()}/>);
  expect(fetcher).not.toHaveBeenCalled();
  await user.click(screen.getByRole('button',{name:'View Reviewers'}));
  expect(screen.getByText('Active Reviewers').tagName).toBe('DT');
  expect(screen.getByText('Alex Lead (Team Lead)')).toBeVisible();
  expect(screen.queryByText('Grant Reviewer Access')).toBeNull();
  expect(screen.queryByText('Revoke Reviewer Access')).toBeNull();
  await user.click(screen.getByRole('button',{name:'View Reviewer Access History'}));
  expect(await screen.findByText('Coverage finished')).toBeVisible();
  expect(screen.getByText('Reviewer Access Revoked')).toBeVisible();
  expect(screen.getByText('Jamie Member')).toBeVisible();
  expect(screen.getByText('Alex Lead')).toBeVisible();
  expect(screen.queryByText('internal-event-id')).toBeNull();
  await user.click(screen.getByRole('button',{name:'Next History Page'}));
  expect(await screen.findByText('Temporary coverage')).toBeVisible();
  expect(screen.getByText('Reviewer Access Granted')).toBeVisible();
  await user.click(screen.getByRole('button',{name:'Close Reviewer Access History'}));
  expect(screen.queryByText('Temporary coverage')).toBeNull();
  await user.click(screen.getByRole('button',{name:'Close Reviewers'}));
  expect(screen.queryByText('Active Reviewers')).toBeNull();
});
