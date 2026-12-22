import { useState } from 'react';
import { Link } from 'react-router';
import { supportApi } from '../api/projectSupport';
import { projectStatusLabel } from '../api/projects';
import { Button,PageHeading,Status } from '../components/ui';
import { BackToProjects,Pagination,Result,useCommand,useResource } from './ProjectSupportShared';
export function ProjectInbox() {
  const [tab,setTab]=useState('Notifications');const [offset,setOffset]=useState(0);const [revision,setRevision]=useState(0);
  const refresh=()=>setRevision(x=>x+1);
  return <><PageHeading>Project Notifications and Messages</PageHeading><BackToProjects /><section className="panel team-panel">
    <div className="team-section-nav">{['Notifications','Preferences','Dispatch Failures','Message Inbox','Archived Messages'].map(t=><Button key={t} intent={tab===t?'primary':'secondary'} onClick={()=>{setTab(t);setOffset(0);}}>{t}</Button>)}<Button intent="secondary" onClick={refresh}>Refresh Inbox</Button></div>
    {tab==='Notifications'?<Notices key={offset+':'+revision} offset={offset} onPage={setOffset} reload={refresh}/>:tab==='Preferences'?<Preferences key={revision} reload={refresh}/>:tab==='Dispatch Failures'?<Failures key={offset+':'+revision} offset={offset} onPage={setOffset} reload={refresh}/>:<Messages key={tab+offset+':'+revision} archived={tab==='Archived Messages'} offset={offset} onPage={setOffset} reload={refresh}/>}
  </section></>;
}
export function ProjectNotices() {
  const [offset,setOffset]=useState(0);
  const [revision,setRevision]=useState(0);
  const refresh=()=>setRevision(n=>n+1);
  return <section className="panel personnel-section"><h2>Project and Task Notifications</h2>
    <div className="team-section-nav"><Link to="/projects/inbox">Project notification settings and messages</Link>
      <Button intent="secondary" onClick={refresh}>Refresh Inbox</Button></div>
    <Notices key={offset+':'+revision} offset={offset} onPage={setOffset} reload={refresh}/>
  </section>;
}
function Notices({offset,onPage,reload}:{offset:number;onPage:(n:number)=>void;reload:()=>void}) {
  const state=useResource(signal=>supportApi.notices(offset,signal));const command=useCommand(reload);
  return <Result state={state}>{items=><><ul className="team-directory">{items.map(n=><li key={n.notificationId}><div><strong>{projectStatusLabel(n.eventCode)}</strong><p>{projectStatusLabel(n.severity)} · {new Date(n.deliveredAt).toLocaleString()}</p>
    {n.projectId&&<Link to={'/projects/'+encodeURIComponent(n.projectId)+(n.taskId?'?task='+encodeURIComponent(n.taskId):'')}>{n.taskId?'Open Task':'Open Project'}</Link>}
    <div className="team-section-nav">{!n.readAt&&<Button intent="secondary" disabled={command.disabled} onClick={()=>void command.run(()=>supportApi.receipt(n.notificationId,'read'))}>Mark Read</Button>}
    {!n.acknowledgedAt&&<Button disabled={command.disabled} onClick={()=>void command.run(()=>supportApi.receipt(n.notificationId,'acknowledge'))}>Acknowledge</Button>}
    </div>{n.acknowledgedAt&&<p>Acknowledged</p>}</div></li>)}</ul>{!items.length&&<Status>No notifications.</Status>}<Pagination offset={offset} size={items.length} onPage={onPage}/>{command.error&&<Status error>{command.error}</Status>}</>}</Result>;
}
function Preferences({reload}:{reload:()=>void}) {
  const state=useResource(supportApi.preferences);const command=useCommand(reload);
  return <Result state={state}>{data=><><p>Routine communication notifications: {data.communicationEnabled?'Enabled':'Disabled'}</p><Button disabled={command.disabled} onClick={()=>void command.run(()=>supportApi.setPreferences(!data.communicationEnabled))}>{data.communicationEnabled?'Disable':'Enable'} Routine Communications</Button>{command.error&&<Status error>{command.error}</Status>}</>}</Result>;
}
function Failures({offset,onPage,reload}:{offset:number;onPage:(n:number)=>void;reload:()=>void}) {
  const state=useResource(signal=>supportApi.failures(offset,signal));const command=useCommand(reload);
  return <Result state={state}>{items=><><ul className="team-directory">{items.map(f=><li key={f.sourceKind+f.sourceId}><div><strong>{projectStatusLabel(f.eventCode)}</strong><p>{f.outcome} · {new Date(f.attemptedAt).toLocaleString()}</p><Button disabled={command.disabled} onClick={()=>void command.run(()=>supportApi.retry(f.sourceKind,f.sourceId))}>Retry Delivery</Button></div></li>)}</ul>{!items.length&&<Status>No dispatch failures.</Status>}<Pagination offset={offset} size={items.length} onPage={onPage}/>{command.error&&<Status error>{command.error}</Status>}</>}</Result>;
}
function Messages({archived,offset,onPage,reload}:{archived:boolean;offset:number;onPage:(n:number)=>void;reload:()=>void}) {
  const state=useResource(signal=>supportApi.messages(archived,offset,signal));const command=useCommand(reload);const [reply,setReply]=useState('');const [body,setBody]=useState('');
  return <Result state={state}>{items=><><ul className="team-directory">{items.map(m=><li key={m.eventId}><div><strong>{projectStatusLabel(m.scope??'Message')}</strong><p>{new Date(m.occurredAt).toLocaleString()}</p><p className="project-description">{m.body}</p>
    <div className="team-section-nav"><Button intent="secondary" disabled={command.disabled} onClick={()=>void command.run(()=>supportApi.messageState(m.eventId,m.read?'UNREAD':'READ'))}>{m.read?'Mark Unread':'Mark Read'}</Button>
    <Button intent="secondary" disabled={command.disabled} onClick={()=>void command.run(()=>supportApi.messageState(m.eventId,archived?'RESTORE':'ARCHIVE'))}>{archived?'Restore':'Archive'}</Button>
    {!archived&&m.scope!=='BROADCAST'&&<Button intent="secondary" disabled={command.disabled} onClick={()=>{setReply(m.eventId);setBody('');}}>Reply</Button>}
    </div>{reply===m.eventId&&<form onSubmit={e=>{e.preventDefault();if(body.trim())void command.run(()=>supportApi.messageReply(m.eventId,body.trim()));}}><div className="field"><label htmlFor="organization-reply">Reply Text</label><textarea id="organization-reply" value={body} onChange={e=>setBody(e.target.value)} maxLength={4000} required disabled={command.disabled}/></div><Button type="submit" disabled={command.disabled}>Send Reply</Button></form>}</div></li>)}</ul>
    {!items.length&&<Status>No messages.</Status>}<Pagination offset={offset} size={items.length} onPage={onPage}/>{command.error&&<Status error>{command.error}</Status>}</>}</Result>;
}
