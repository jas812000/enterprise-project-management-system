import { fireEvent,render,screen,waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect,it,vi } from 'vitest';
import { ProjectSupport } from './ProjectSupport';
import { governanceDecisions } from './ProjectGovernance';
import { ProjectCommunications } from './ProjectCommunications';
import { ProjectAttachments } from './ProjectAttachments';
import type { Support } from '../api/projectSupport';

const id='12345678-1234-1234-1234-123456789abc';
const person='12345678-1234-1234-1234-123456789def';
const base:Support={version:7,actorId:id,active:true,canCommunicate:false,canUpload:false,
  canAdministerRetention:false,canReport:false,canReadCalendar:false,calendarKinds:[],people:[],commentTargets:[],management:[],teams:[]};
const json=(data:unknown,status=200)=>Promise.resolve(new Response(JSON.stringify(data),{status}));
function fetchMock(respond:(url:string,init?:RequestInit)=>Promise<Response>){
  const f=vi.fn((url:string,init?:RequestInit)=>url==='/api/auth/csrf'?json({headerName:'X-CSRF-TOKEN',parameterName:'_csrf',token:'test'}):respond(url,init));
  vi.stubGlobal('fetch',f);return f;
}
it('does not expose controls for an unauthorized support workspace',async()=>{
  fetchMock(()=>json({},403));
  render(<ProjectSupport id={id} reload={()=>undefined}/>);
  expect(await screen.findByRole('alert')).toHaveTextContent('unavailable');
  expect(screen.queryByRole('button',{name:'Governance'})).not.toBeInTheDocument();
});
it('uses server-provided governance capabilities and exact version and participation tokens',()=>{
  const actions=governanceDecisions({...base,teams:[{participationId:person,name:'Delivery',kind:'DELIVERY',canRemove:false,replacements:[{id,name:'Alternate team'}]}]});
  expect(actions).toHaveLength(1);
  expect(actions[0]).toMatchObject({path:'/team-allocations/replace',body:{version:7,participationId:person},targetKey:'targetTeamId'});
  expect(governanceDecisions({...base,active:false})).toEqual([]);
});
it('does not provide downloads for quarantined or infected files',async()=>{
  fetchMock(()=>json([{attachmentId:id,filename:'review.pdf',size:200,status:'QUARANTINED',mediaType:'application/pdf'},{attachmentId:person,filename:'bad.pdf',size:200,status:'INFECTED',mediaType:'application/pdf'}]));
  render(<ProjectAttachments path={'/api/project-attachments/projects/'+id} canUpload={false} canRetain={false}/>);
  expect(await screen.findByText('review.pdf')).toBeVisible();
  expect(screen.getAllByText('Download unavailable.')).toHaveLength(2);
  expect(screen.queryByRole('button',{name:'Download'})).not.toBeInTheDocument();
});
it('submits multipart upload to the protected attachment endpoint',async()=>{
  const path='/api/project-attachments/projects/'+id;
  const f=fetchMock((url,init)=>url===path?json(init?.method==='POST'?{status:'QUARANTINED'}:[]):json({},404));
  const user=userEvent.setup();
  render(<ProjectAttachments path={path} canUpload canRetain={false}/>);
  const input=await screen.findByLabelText('Attachment File') as HTMLInputElement;
  const selected=new File(['review'],'review.txt',{type:'text/plain'});
  await user.upload(input,selected);
  expect(input.files?.[0]).toBe(selected);
  expect(screen.getByRole('button',{name:'Upload Attachment'})).toBeEnabled();
  const form=input.closest('form');
  if(!form)throw new Error('Attachment form not found');
  fireEvent.submit(form);
  await waitFor(()=>expect(f.mock.calls.filter(([url,init])=>url===path&&init?.method==='POST')).toHaveLength(1));
  const post=f.mock.calls.find(([url,init])=>url===path&&init?.method==='POST')?.[1];
  expect(post?.body).toBeInstanceOf(FormData);
  const body=post?.body as FormData;
  expect(body.get('file')).toMatchObject({name:'review.txt',type:'text/plain',size:6});
  expect(new Headers(post?.headers).get('X-CSRF-TOKEN')).toBe('test');
  expect(new Headers(post?.headers).has('Content-Type')).toBe(false);
});
it('sends an explicitly addressed private project discussion',async()=>{
  const path='/api/projects/'+id+'/communications/comment';
  const f=fetchMock((url,init)=>url===path||url.startsWith(path+'?')?json(init?.method==='POST'?{}:[]):json({},404));
  const user=userEvent.setup();
  render(<ProjectCommunications id={id} context={{...base,canCommunicate:true,people:[{id:person,name:'Reviewer'}]}}/>);
  await user.selectOptions(await screen.findByLabelText('Recipients (up to 50)'),person);
  await user.type(screen.getByLabelText('Message'),'Review the proposal');
  await user.click(screen.getByRole('button',{name:'Send'}));
  await waitFor(()=>expect(f).toHaveBeenCalledWith(path,expect.objectContaining({method:'POST',body:JSON.stringify({body:'Review the proposal',recipients:[person]})})));
});

it.each([
  {label:'expired and not held',held:false,eligibleAt:'2000-01-01T00:00:00Z',status:'CLEAN',allowed:true},
  {label:'expired but held',held:true,eligibleAt:'2000-01-01T00:00:00Z',status:'CLEAN',allowed:false},
  {label:'future eligibility',held:false,eligibleAt:'2999-01-01T00:00:00Z',status:'CLEAN',allowed:false},
  {label:'no eligibility date',held:false,eligibleAt:null,status:'CLEAN',allowed:false},
  {label:'already purged',held:false,eligibleAt:'2000-01-01T00:00:00Z',status:'PURGED',allowed:false},
])('restricts purge controls for $label',async({held,eligibleAt,status,allowed})=>{
  const path='/api/project-attachments/projects/'+id;
  fetchMock(url=>url===path?json([{attachmentId:id,filename:'review.pdf',size:200,status,mediaType:'application/pdf'}]):
    url==='/api/project-attachments/'+id+'/retention'?json({held,eligibleAt,status}):json({},404));
  const user=userEvent.setup();
  render(<ProjectAttachments path={path} canUpload={false} canRetain/>);
  await user.click(await screen.findByRole('button',{name:'Retention Details'}));
  expect(await screen.findByText(/Retention hold:/)).toBeVisible();
  const purge=screen.queryByRole('button',{name:'Permanently Purge Attachment'});
  if(allowed)expect(purge).toBeEnabled();else expect(purge).not.toBeInTheDocument();
});
