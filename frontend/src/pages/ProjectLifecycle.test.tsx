import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { ProjectLifecycle } from './ProjectLifecycle';
import type { Workspace } from '../api/projectLifecycle';
import { workflowActions } from '../api/projectLifecycleActions';

const id='12345678-1234-1234-1234-123456789abc';
const target='12345678-1234-1234-1234-123456789def';
const data:Workspace={
  version:9,status:'PLANNED',resumeStatus:null,actorId:id,active:true,pm:false,pad:false,admin:false,lead:false,
  canStart:false,canHold:false,canResume:false,canCancel:false,canRequestInterim:false,canRequestFinal:false,
  deliveryPad:false,closeout:false,deliveryMember:false,deliveryLead:false,recipient:false,deliveryApproved:false,
  deliveryAssignment:null,deliveryAssignmentVersion:null,interim:[],finalReviews:[],returned:[],requests:null,
  blockers:null,delivery:null,teams:[],people:[],holdReasons:[{id:'OTHER',name:'Other'}],cancelReasons:[{id:'OTHER',name:'Other'}],
};
const path='/api/projects/'+id;
const json=(value:unknown,status=200)=>Promise.resolve(new Response(JSON.stringify(value),{status}));
function mock(workspace:Workspace,result=200) {
  const fetcher=vi.fn((url:string,init?:RequestInit)=>{
    if (url==='/api/auth/csrf') return json({headerName:'X-CSRF-TOKEN',parameterName:'_csrf',token:'test'});
    if (url===path+'/lifecycle-workspace') return json(workspace);
    if (init?.method==='POST') return json({version:10},result);
    return json({},404);
  });
  vi.stubGlobal('fetch',fetcher);
  return fetcher;
}
it('starts the project using the protected current revision and CSRF transport',async()=>{
  const fetcher=mock({...data,pm:true,canStart:true});
  const reload=vi.fn();
  render(<ProjectLifecycle id={id} reload={reload}/>);
  const user=userEvent.setup();
  await user.selectOptions(await screen.findByLabelText('Available Action'),'0');
  await user.type(screen.getByLabelText('Reason'),'Ready for execution');
  await user.click(screen.getByRole('button',{name:'Submit Decision'}));
  await waitFor(()=>expect(reload).toHaveBeenCalledOnce());
  expect(fetcher).toHaveBeenCalledWith(path+'/lifecycle/start',expect.objectContaining({
    method:'POST',body:JSON.stringify({reason:'Ready for execution',version:9}),
  }));
});
it('removes all controls after an authorization or stale-version failure',async()=>{
  const fetcher=mock({...data,pm:true,canStart:true},409);
  render(<ProjectLifecycle id={id} reload={()=>undefined}/>);
  const user=userEvent.setup();
  await user.selectOptions(await screen.findByLabelText('Available Action'),'0');
  await user.type(screen.getByLabelText('Reason'),'Ready');
  await user.click(screen.getByRole('button',{name:'Submit Decision'}));
  expect(await screen.findByRole('alert')).toHaveTextContent('project changed');
  expect(screen.queryByRole('button',{name:'Submit Decision'})).not.toBeInTheDocument();
  expect(fetcher.mock.calls.filter(([,init])=>init?.method==='POST')).toHaveLength(1);
});
it('does not infer write authority from a readable project',async()=>{
  const fetcher=mock(data);
  render(<ProjectLifecycle id={id} reload={()=>undefined}/>);
  expect(await screen.findByText(/No authorized actions/)).toBeVisible();
  expect(screen.queryByLabelText('Available Action')).not.toBeInTheDocument();
  expect(fetcher.mock.calls.filter(([,init])=>init?.method==='POST')).toHaveLength(0);
});
it('requires confirmation for cancellation',async()=>{
  mock({...data,admin:true,canCancel:true});
  render(<ProjectLifecycle id={id} reload={()=>undefined}/>);
  const user=userEvent.setup();
  await user.selectOptions(await screen.findByLabelText('Available Action'),'0');
  expect(screen.getByRole('button',{name:'Submit Decision'})).toBeDisabled();
  await user.click(screen.getByLabelText('Confirm This Decision'));
  expect(screen.getByRole('button',{name:'Submit Decision'})).toBeEnabled();
});
it('builds review and returned actions only for the independent current assignee',()=>{
  const final={id:target,current:true,assignment:target,canFindings:true,canDecide:true,history:{events:[{operation_code:'ASSIGN',project_version:1},{operation_code:'FINDINGS',project_version:2}]}};
  const reviewer=workflowActions({...data,status:'IN_REVIEW',finalReviews:[final]});
  expect(reviewer.map(a=>a.path)).toContain('/final-reviews/'+target+'/approve');
  expect(reviewer.map(a=>a.path)).not.toContain('/final-reviews/'+target+'/assign');
  const returned={id:target,current:true,assignment:target,canVerify:true,history:{events:[{operation_code:'SUBMIT',deficiency_id:target,actor_user_id:id}]}};
  expect(workflowActions({...data,status:'RETURNED',returned:[returned]}).map(a=>a.path)).not.toContain('/returned/'+target+'/verify');
});
it('uses the current evidence reference and criterion revision for recipient acceptance',()=>{
  const workspace={...data,status:'IN_REVIEW',recipient:true,deliveryApproved:true,deliveryAssignment:target,deliveryAssignmentVersion:4,
    delivery:{criteria:{items:[{criterionId:target,title:'Acceptance',revision:2,agreementStatus:'AGREED'}]},events:[
      {event_id:id,operation_code:'VERIFY_CRITERION',criterion_id:target,criterion_revision:2,assignment_version:4}]}};
  const action=workflowActions(workspace).find(a=>a.path==='/delivery/accept_criterion');
  expect(action?.body).toEqual({criterionId:target,criterionRevision:2,referenceId:id});
  expect(workflowActions(workspace).some(a=>a.path==='/delivery/deliver')).toBe(false);
});
