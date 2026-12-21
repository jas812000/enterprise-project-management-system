import { useId, useState } from 'react';
import type { FormEvent } from 'react';
import { Button, Field, Status } from '../components/ui';
import { supportApi, eventAttachmentPath } from '../api/projectSupport';
import type { Communication, Person, Support } from '../api/projectSupport';
import { Pagination, Result, SelectPeople, useCommand, useResource } from './ProjectSupportShared';
import { ProjectAttachments } from './ProjectAttachments';

export function ProjectCommunications({id,context}:{id:string;context:Support}) {
  const [kind,setKind]=useState('comment');const [contextKey,setContextKey]=useState('');const [offset,setOffset]=useState(0);const [revision,setRevision]=useState(0);
  const selected=context.commentTargets.find(t=>t.kind+'/'+t.id===contextKey);
  const endpoint=kind==='comment'&&selected?'comments/'+selected.kind+'/'+encodeURIComponent(selected.id):kind;
  return <section className="team-panel"><h3>Project Communications</h3>
    <div className="team-section-nav"><Button intent={kind==='comment'?'primary':'secondary'} onClick={()=>{setKind('comment');setOffset(0);}}>Discussions</Button><Button intent={kind==='message'?'primary':'secondary'} onClick={()=>{setKind('message');setOffset(0);}}>Messages</Button><Button intent="secondary" onClick={()=>setRevision(x=>x+1)}>Refresh Communications</Button></div>
     {kind==='comment'&&context.commentTargets.length>0&&<div className="field"><label htmlFor="discussion-context">Discussion Context</label><select id="discussion-context" value={contextKey} onChange={e=>{setContextKey(e.target.value);setOffset(0);}}><option value="">General project discussion</option>{context.commentTargets.map(t=><option key={t.kind+'/'+t.id} value={t.kind+'/'+t.id}>{t.name}</option>)}</select></div>}
    <CommunicationPage key={endpoint+offset+revision} id={id} context={context} kind={kind} endpoint={endpoint} recipientsAvailable={kind==='comment'&&selected?selected.people:context.people} offset={offset} onPage={setOffset} reload={()=>setRevision(x=>x+1)}/>
  </section>;
}
function CommunicationPage({id,context,kind,endpoint,recipientsAvailable,offset,onPage,reload}:{id:string;context:Support;kind:string;endpoint:string;recipientsAvailable:Person[];offset:number;onPage:(n:number)=>void;reload:()=>void}) {
  const state=useResource(signal=>supportApi.communications(id,endpoint,offset,signal));
  const command=useCommand(reload);
  const [target,setTarget]=useState<{event:Communication;action:'reply'|'correct'}|null>(null);
  const [recipients,setRecipients]=useState<string[]>([]);const [body,setBody]=useState('');const [reason,setReason]=useState('');const [openAttachments,setOpenAttachments]=useState('');
  const field=useId();
  function submit(e:FormEvent){e.preventDefault();if(command.disabled||!context.active||!body.trim()||(!target&&(!recipients.length||recipients.length>50))||(target?.action==='correct'&&!reason.trim()))return;
    void command.run(()=>supportApi.communicate(id,endpoint,{body:body.trim(),...(target?target.action==='reply'?{replyToId:target.event.eventId}:{previousId:target.event.eventId,reason:reason.trim()}:{recipients})}));}
  const name=(author:string)=>author===context.actorId?'You':context.people.find(p=>p.id===author)?.name??'Project participant';
  return <Result state={state}>{items=><><ul className="team-directory">{items.map(e=><li key={e.eventId}><div><strong>{name(e.authorId)}</strong> · {new Date(e.occurredAt).toLocaleString()}<p className="project-description">{e.body}</p>
    {e.correctionReason&&<p>Correction: {e.correctionReason}</p>}{e.replyToId&&<p>Reply to earlier message</p>}
    {context.active&&kind==='message'&&<Button intent="secondary" disabled={command.disabled} onClick={()=>{setTarget({event:e,action:'reply'});setBody('');setReason('');}}>Reply</Button>}
    {context.active&&e.authorId===context.actorId&&!items.some(x=>x.previousId===e.eventId)&&<Button intent="secondary" disabled={command.disabled} onClick={()=>{setTarget({event:e,action:'correct'});setBody(e.body);setReason('');}}>Correct</Button>}
    <Button intent="secondary" onClick={()=>setOpenAttachments(e.eventId)}>Message Attachments</Button>
    {openAttachments===e.eventId&&<ProjectAttachments path={eventAttachmentPath(e.eventId)} canUpload={context.canUpload&&e.authorId===context.actorId} canRetain={context.canAdministerRetention}/>}</div></li>)}</ul>
    {items.length===0&&<Status>No communications in this view.</Status>}<Pagination offset={offset} size={items.length} onPage={onPage}/>
    {context.active&&(target||recipientsAvailable.length>0)&&<form className="team-panel" onSubmit={submit}><h4>{target?target.action==='reply'?'Reply to message':'Correct communication':kind==='message'?'New project message':'New discussion'}</h4>
      {target?<><p>Original: {target.event.body}</p><Button intent="secondary" disabled={command.disabled} onClick={()=>{setTarget(null);setBody('');setReason('');}}>Cancel {target.action}</Button></>:<SelectPeople label="Recipients (up to 50)" options={recipientsAvailable} value={recipients} onChange={setRecipients} multiple disabled={command.disabled}/>}
      <div className="field"><label htmlFor={field}>Message</label><textarea id={field} maxLength={4000} required value={body} onChange={e=>setBody(e.target.value)} disabled={command.disabled}/></div>
      {target?.action==='correct'&&<Field id={field+'reason'} label="Correction Reason" maxLength={500} required value={reason} onChange={e=>setReason(e.target.value)} disabled={command.disabled}/>}
      <div><Button type="submit" disabled={command.disabled||recipients.length>50&&!target}>Send</Button></div></form>}
    {command.error&&<Status error>{command.error}</Status>}</>}</Result>;
}
