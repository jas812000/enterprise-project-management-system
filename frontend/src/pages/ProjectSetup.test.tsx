import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router';
import { expect, it, vi } from 'vitest';
import { AssistantDraftProposal, CreateProject, ProjectSetup } from './ProjectSetup';
const id='12345678-1234-1234-1234-123456789abc';
const target='12345678-1234-1234-1234-123456789def';
const draft={projectId:id,name:'Initial project',description:'Initial description',startDate:null,endDate:null,version:4};
const context={version:4,canRead:false,canEdit:false,canManage:false,canReviewProposals:false,canAppointPm:false,canAppointPad:false,canAllocateDevelopment:false,canAllocatePad:false,canAgree:false,canVerify:false,pmId:null,pmName:null,padAssignmentId:null,padName:null,teams:[]};
const json=(value:unknown,status=200)=>Promise.resolve(new Response(JSON.stringify(value),{status}));
function mock(respond:(url:string,init?:RequestInit)=>Promise<Response>){
  const fetcher=vi.fn((url:string,init?:RequestInit)=>url==='/api/auth/csrf'?json({headerName:'X-CSRF-TOKEN',parameterName:'_csrf',token:'test'}):respond(url,init));
  vi.stubGlobal('fetch',fetcher);
  return fetcher;
}
it('creates a version-free project draft using the protected request',async()=>{
  const fetcher=mock(()=>json(draft,201));
  render(<MemoryRouter><CreateProject close={()=>undefined}/></MemoryRouter>);
  const user=userEvent.setup();
  await user.type(screen.getByLabelText('Project Name'),'New project');
  await user.type(screen.getByLabelText('Description'),'New description');
  await user.click(screen.getByRole('button',{name:'Create Draft'}));
  await waitFor(()=>expect(fetcher.mock.calls.some(([url,init])=>url==='/api/projects'&&init?.method==='POST'&&JSON.parse(String(init.body)).name==='New project')).toBe(true));
});
it('allows an administrator to appoint a candidate without draft editing',async()=>{
  const reload=vi.fn();
  const fetcher=mock(url=>url.endsWith('/setup-context')?json({...context,canAppointPm:true}):url.includes('/setup-options?')?json({total:1,items:[{id:target,name:'Eligible Manager',assigned:false}]}):json({version:5}));
  render(<MemoryRouter><ProjectSetup id={id} reload={reload}/></MemoryRouter>);
  const user=userEvent.setup();
  await user.selectOptions(await screen.findByLabelText('Candidate'),target);
  await user.type(screen.getByLabelText('Reason'),'Authorized appointment');
  await user.click(screen.getByRole('button',{name:'Appoint Project Manager'}));
  await waitFor(()=>expect(reload).toHaveBeenCalledOnce());
  expect(fetcher).toHaveBeenCalledWith('/api/projects/'+id+'/appointments/project-manager',expect.objectContaining({method:'POST',body:JSON.stringify({version:4,targetId:target,reason:'Authorized appointment'})}));
  expect(screen.queryByRole('button',{name:'Save Draft'})).not.toBeInTheDocument();
});
it('submits only a proposal from the assistant workspace',async()=>{
  const fetcher=mock(()=>json(target));
  render(<AssistantDraftProposal project={draft} reload={()=>undefined}/>);
  const user=userEvent.setup();
  expect(screen.queryByLabelText('Project Name')).not.toBeInTheDocument();
  await user.click(screen.getByRole('button',{name:'Propose Draft Changes'}));
  await user.clear(screen.getByLabelText('Project Name'));
  await user.type(screen.getByLabelText('Project Name'),'Proposed name');
  await user.click(screen.getByRole('button',{name:'Submit Proposal'}));
  expect(await screen.findByText(/Proposal submitted for Project Manager review/)).toBeVisible();
  expect(fetcher).toHaveBeenCalledWith('/api/projects/'+id+'/assistant-proposals',expect.objectContaining({method:'POST',body:JSON.stringify({version:4,name:'Proposed name',description:'Initial description',startDate:null,endDate:null})}));
});
it('locks draft changes after an uncertain or stale mutation until reload',async()=>{
  const reload=vi.fn();
  const fetcher=mock((url,init)=>url.endsWith('/setup-context')?json({...context,canRead:true,canEdit:true}):init?.method==='PUT'?json({},409):json(draft));
  render(<MemoryRouter><ProjectSetup id={id} reload={reload}/></MemoryRouter>);
  const user=userEvent.setup();
  expect(await screen.findByRole('button',{name:'Edit Draft'})).toBeEnabled();
  expect(screen.queryByLabelText('Project Name')).not.toBeInTheDocument();
  await user.click(screen.getByRole('button',{name:'Edit Draft'}));
  await user.click(screen.getByRole('button',{name:'Save Draft'}));
  expect(await screen.findByRole('alert')).toHaveTextContent('project changed');
  expect(screen.getByRole('button',{name:'Save Draft'})).toBeDisabled();
  expect(fetcher.mock.calls.filter(([,init])=>init?.method==='PUT')).toHaveLength(1);
  await user.click(screen.getByRole('button',{name:'Reload Setup'}));
  expect(reload).toHaveBeenCalledOnce();
});
it('withholds publication controls until readiness is confirmed',async()=>{
  mock(url=>url.endsWith('/setup-context')?json({...context,canRead:true,canManage:true}):url.endsWith('/readiness')?json({version:4,ready:false,blockers:['OBJECTIVE_REQUIRED'],warnings:[]}):json(draft));
  render(<MemoryRouter><ProjectSetup id={id} reload={()=>undefined}/></MemoryRouter>);
  await userEvent.click(await screen.findByRole('button',{name:'Readiness'}));
  expect(await screen.findByText('Objective Required')).toBeVisible();
  expect(screen.getByText('Setup is not complete')).toHaveAttribute('data-tone','warning');
  expect(screen.queryByRole('button',{name:'Finalize Project'})).not.toBeInTheDocument();
});
it('leaves administrative controls absent after denied setup access',async()=>{
  mock(()=>json({},403));
  render(<MemoryRouter><ProjectSetup id={id} reload={()=>undefined}/></MemoryRouter>);
  expect(await screen.findByRole('alert')).toHaveTextContent('unavailable');
  expect(screen.queryByRole('button',{name:'Relationships'})).not.toBeInTheDocument();
});
it('posts a version-bound schedule item',async()=>{
  const reload=vi.fn();
  const fetcher=mock((url,init)=>url.endsWith('/setup-context')?json({...context,canRead:true,canEdit:true}):init?.method==='PUT'?json({version:5,items:[]}):url.endsWith('/schedule')?json({version:4,items:[]}):json(draft));
  render(<MemoryRouter><ProjectSetup id={id} reload={reload}/></MemoryRouter>);
  const user=userEvent.setup();
  await user.click(await screen.findByRole('button',{name:'Schedule'}));
  await user.click(await screen.findByRole('button',{name:'Add Objective or Milestone'}));
  await user.type(await screen.findByLabelText('Title'),'Objective A');
  await user.click(screen.getByRole('button',{name:'Add Schedule Item'}));
  await waitFor(()=>expect(reload).toHaveBeenCalledOnce());
  expect(fetcher).toHaveBeenCalledWith('/api/projects/'+id+'/schedule',expect.objectContaining({method:'PUT',body:JSON.stringify({version:4,itemId:null,kind:'OBJECTIVE',title:'Objective A',description:null,dueDate:null,completed:false})}));
});
it('saves acceptance criteria with the exact revision-independent request',async()=>{
  const reload=vi.fn();
  const fetcher=mock((url,init)=>url.endsWith('/setup-context')?json({...context,canRead:true,canEdit:true}):init?.method==='PUT'?json({version:5,items:[]}):url.endsWith('/criteria')?json({version:4,items:[],recipientUserId:null,recipientEligible:false}):json(draft));
  render(<MemoryRouter><ProjectSetup id={id} reload={reload}/></MemoryRouter>);
  const user=userEvent.setup();
  await user.click(await screen.findByRole('button',{name:'Acceptance'}));
  await user.click(await screen.findByRole('button',{name:'New Acceptance Criterion'}));
  await user.type(await screen.findByLabelText('Criterion Title'),'Criterion A');
  await user.type(screen.getByLabelText('Measurement'),'Quantity');
  await user.type(screen.getByLabelText('Evidence Requirement'),'Report');
  await user.click(screen.getByRole('button',{name:'Add Criterion'}));
  await waitFor(()=>expect(reload).toHaveBeenCalledOnce());
  expect(fetcher).toHaveBeenCalledWith('/api/projects/'+id+'/criteria',expect.objectContaining({method:'PUT',body:JSON.stringify({version:4,criterionId:null,title:'Criterion A',measurement:'Quantity',evidenceRequirement:'Report'})}));
});
it('reaches finalization only after explicit confirmation and readiness',async()=>{
  const reload=vi.fn();
  const fetcher=mock((url,init)=>url.endsWith('/setup-context')?json({...context,canRead:true,canManage:true}):init?.method==='POST'?json({version:5}):url.endsWith('/readiness')?json({version:4,ready:true,blockers:[],warnings:[]}):json(draft));
  render(<MemoryRouter><ProjectSetup id={id} reload={reload}/></MemoryRouter>);
  const user=userEvent.setup();
  await user.click(await screen.findByRole('button',{name:'Readiness'}));
  const button=await screen.findByRole('button',{name:'Finalize Project'});
  expect(button).toBeDisabled();
  await user.click(screen.getByLabelText('Confirm publication to Planned status'));
  await user.click(button);
  await waitFor(()=>expect(reload).toHaveBeenCalledOnce());
  expect(fetcher).toHaveBeenCalledWith('/api/projects/'+id+'/finalize',expect.objectContaining({method:'POST',body:'{"version":4}'}));
});
it('prevents stale proposal approval but permits rejection with a reason',async()=>{
  const reload=vi.fn();
  const fetcher=mock((url,init)=>{
    if(url.endsWith('/setup-context')) return json({...context,canReviewProposals:true,canManage:true});
    if(url.includes('/setup-options?')) return json({total:0,items:[]});
    if(url.endsWith('/assistant-proposals')) return json([{proposal_id:target,assistant_id:target,base_version:3,name:'Stale idea',description:null,start_date:null,end_date:null,decision:null}]);
    if(url.endsWith('/assistant-proposals/'+target+'/decision')&&init?.method==='POST') return json(target);
    return json({},404);
  });
  render(<MemoryRouter><ProjectSetup id={id} reload={reload}/></MemoryRouter>);
  const user=userEvent.setup();
  await user.click(await screen.findByRole('button',{name:'Assistant Proposals'}));
  const select=await screen.findByLabelText('Proposal Decision');
  expect(within(select).getByRole('option',{name:'Approve'})).toBeDisabled();
  await user.selectOptions(select,'reject');
  await user.type(screen.getByLabelText('Decision Reason'),'Stale version');
  await user.click(screen.getByRole('button',{name:'Submit Decision'}));
  await waitFor(()=>expect(reload).toHaveBeenCalledOnce());
  expect(fetcher).toHaveBeenCalledWith('/api/projects/'+id+'/assistant-proposals/'+target+'/decision',expect.objectContaining({method:'POST',body:JSON.stringify({approved:false,reason:'Stale version'})}));
});

it('reports all actual invalid draft fields without sending a request', async () => {
  const fetcher=mock(()=>json(draft,201));
  render(<MemoryRouter><CreateProject close={()=>undefined}/></MemoryRouter>);
  const user=userEvent.setup();
  await user.click(screen.getByRole('button',{name:'Create Draft'}));
  expect(screen.getByRole('alert')).toHaveTextContent('Enter a Project Name.');
  expect(screen.getByRole('alert')).toHaveTextContent('Enter a Description.');
  fireEvent.change(screen.getByLabelText('Start Date'),{target:{value:'2027-02-01'}});
  fireEvent.change(screen.getByLabelText('End Date'),{target:{value:'2027-01-01'}});
  await user.click(screen.getByRole('button',{name:'Create Draft'}));
  expect(screen.getByRole('alert')).toHaveTextContent('Enter a Project Name.');
  expect(screen.getByRole('alert')).toHaveTextContent('End Date must be on or after Start Date.');
  expect(screen.getByRole('alert').querySelectorAll('.project-error-line')).toHaveLength(3);
  await user.type(screen.getByLabelText('Project Name'),'Valid name');
  await user.click(screen.getByRole('button',{name:'Create Draft'}));
  expect(screen.getByRole('alert')).toHaveTextContent('Enter a Description.');
  await user.type(screen.getByLabelText('Description'),'Valid description');
  fireEvent.change(screen.getByLabelText('Start Date'),{target:{value:'2027-02-01'}});
  fireEvent.change(screen.getByLabelText('End Date'),{target:{value:'2027-01-01'}});
  await user.click(screen.getByRole('button',{name:'Create Draft'}));
  expect(screen.getByRole('alert')).toHaveTextContent('End Date must be on or after Start Date.');
  expect(fetcher).not.toHaveBeenCalled();
});

it('displays saved schedule entries read-only until editing is explicitly requested',async()=>{
  const item={itemId:target,kind:'OBJECTIVE',title:'Customer Meeting',description:'Discuss requirements',dueDate:null,completed:false};
  mock(url=>url.endsWith('/setup-context')?json({...context,canRead:true,canEdit:true}):url.endsWith('/schedule')?json({version:4,items:[item]}):json(draft));
  render(<MemoryRouter><ProjectSetup id={id} reload={()=>undefined}/></MemoryRouter>);
  const user=userEvent.setup();
  await user.click(await screen.findByRole('button',{name:'Schedule'}));
  expect(await screen.findByText('Customer Meeting')).toBeVisible();
  expect(screen.queryByLabelText('Title')).not.toBeInTheDocument();
  await user.click(screen.getByRole('button',{name:'Edit'}));
  expect(screen.getByLabelText('Title')).toHaveValue('Customer Meeting');
  expect(screen.queryByLabelText('Due Date')).not.toBeInTheDocument();
});

it('withdraws a decided criterion only after explicit selection and reason',async()=>{
  const item={criterionId:target,title:'Manual',measurement:'Document',evidenceRequirement:'PDF',revision:1,agreementStatus:'AGREED',verificationStatus:'VERIFIED'};
  const reload=vi.fn();
  const fetcher=mock((url,init)=>url.endsWith('/setup-context')?json({...context,canRead:true,canEdit:true}):init?.method==='POST'?json({version:5,items:[]}):url.endsWith('/criteria')?json({version:4,items:[item],recipientUserId:target,recipientEligible:true}):json(draft));
  render(<MemoryRouter><ProjectSetup id={id} reload={reload}/></MemoryRouter>);
  const user=userEvent.setup();
  await user.click(await screen.findByRole('button',{name:'Acceptance'}));
  expect(await screen.findByText('Manual')).toBeVisible();
  expect(screen.queryByLabelText('Criterion Title')).not.toBeInTheDocument();
  await user.click(screen.getByRole('button',{name:'Remove'}));
  expect(screen.getByRole('button',{name:'Remove Criterion'})).toBeDisabled();
  await user.type(screen.getByLabelText('Reason'),'Superseded requirement');
  await user.click(screen.getByRole('button',{name:'Remove Criterion'}));
  await waitFor(()=>expect(reload).toHaveBeenCalledOnce());
  expect(fetcher).toHaveBeenCalledWith('/api/projects/'+id+'/criteria/'+target+'/remove',expect.objectContaining({method:'POST',body:JSON.stringify({version:4,reason:'Superseded requirement'})}));
});

it('reveals archive reason only after Archive Draft and sends it only on confirmation',async()=>{
  const f=mock(url=>url.endsWith('/setup-context')?json({...context,canRead:true,canEdit:true}):json(draft));
  render(<MemoryRouter><ProjectSetup id={id} reload={()=>undefined}/></MemoryRouter>);
  const user=userEvent.setup();
  await user.click(await screen.findByRole('button',{name:'Archive Draft'}));
  expect(screen.getByRole('button',{name:'Confirm Archive Draft'})).toBeDisabled();
  await user.type(screen.getByLabelText('Reason'),'Duplicate draft');
  await user.click(screen.getByRole('button',{name:'Confirm Archive Draft'}));
  await waitFor(()=>expect(f).toHaveBeenCalledWith('/api/projects/'+id+'/archive-draft',expect.objectContaining({method:'POST',body:JSON.stringify({version:4,reason:'Duplicate draft'})})));
});
it('shows completed decision statuses on separate read-only rows',async()=>{
  const item={criterionId:target,title:'Manual',measurement:'Document',evidenceRequirement:'PDF',revision:1,agreementStatus:'AGREED',verificationStatus:'VERIFIED'};
  mock(url=>url.endsWith('/setup-context')?json({...context,canAgree:true,canVerify:true}):json({version:4,items:[item],recipientUserId:target,recipientEligible:true}));
  render(<MemoryRouter><ProjectSetup id={id} reload={()=>undefined}/></MemoryRouter>);
  expect(await screen.findByText('Approved')).toHaveAttribute('data-tone','success');
  expect(screen.getByText('Verified')).toHaveAttribute('data-tone','success');
  expect(screen.queryByRole('button',{name:'Submit Decision'})).not.toBeInTheDocument();
});

it('allows a corrected name after a confirmed duplicate without losing the description',async()=>{
  let attempts=0;
  mock(()=>++attempts===1?Promise.resolve(new Response(JSON.stringify({code:'PROJECT_NAME_EXISTS'}),{status:409,headers:{'Content-Type':'application/problem+json'}})):json(draft,201));
  render(<MemoryRouter><CreateProject close={()=>undefined}/></MemoryRouter>);
  const user=userEvent.setup();
  const description='Prepare a comprehensive instruction manual, validate it with the customer, and retain the approved reference copy for operational delivery.';
  await user.type(screen.getByLabelText('Project Name'),'Project Bravo');
  await user.type(screen.getByLabelText('Description'),description);
  await user.click(screen.getByRole('button',{name:'Create Draft'}));
  const duplicate = await screen.findByRole('alert');
  expect(duplicate).toHaveTextContent('already exists');
  expect(duplicate).toHaveAttribute('data-tone','error');
  expect(duplicate).toHaveClass('epms-feedback');
  expect(screen.getByLabelText('Description')).toHaveValue(description);
  await user.clear(screen.getByLabelText('Project Name'));
  await user.type(screen.getByLabelText('Project Name'),'Project Delta');
  await user.click(screen.getByRole('button',{name:'Create Draft'}));
  await waitFor(()=>expect(attempts).toBe(2));
});
