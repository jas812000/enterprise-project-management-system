import { useState } from 'react';
import { Link } from 'react-router';
import { supportApi } from '../api/projectSupport';
import { projectStatusLabel } from '../api/projects';
import { Button,PageHeading,Status } from '../components/ui';
import { BackToProjects,Pagination,Result,useCommand,useResource } from './ProjectSupportShared';
export function ProjectInbox() {
  const [tab,setTab]=useState('Notifications');const [offset,setOffset]=useState(0);const [revision,setRevision]=useState(0);
  const refresh=()=>setRevision(x=>x+1);
  return <><PageHeading>Project Notifications</PageHeading><BackToProjects /><section className="panel team-panel">
    <div className="team-section-nav">{['Notifications','Preferences','Dispatch Failures'].map(t=><Button key={t} intent={tab===t?'primary':'secondary'} onClick={()=>{setTab(t);setOffset(0);}}>{t}</Button>)}<Button intent="secondary" onClick={refresh}>Refresh Notifications</Button></div>
    {tab==='Notifications'?<Notices key={offset+':'+revision} offset={offset} onPage={setOffset} reload={refresh}/>:tab==='Preferences'?<Preferences key={revision} reload={refresh}/>:<Failures key={offset+':'+revision} offset={offset} onPage={setOffset} reload={refresh}/>}
  </section></>;
}
export function ProjectNotices() {
  const [offset,setOffset]=useState(0);
  const [revision,setRevision]=useState(0);
  const refresh=()=>setRevision(n=>n+1);
  return <section className="panel personnel-section"><h2>Project and Task Notifications</h2>
    <div className="team-section-nav"><Link to="/projects/inbox">Project notification settings</Link>
      <Button intent="secondary" onClick={refresh}>Refresh Notifications</Button></div>
    <Notices key={offset+':'+revision} offset={offset} onPage={setOffset} reload={refresh}/>
  </section>;
}
function Notices({offset,onPage,reload}:{offset:number;onPage:(n:number)=>void;reload:()=>void}) {
  const state=useResource(signal=>supportApi.notices(offset,signal));const command=useCommand(reload);
  return <Result state={state}>{items=><><ul className="team-directory">{items.map(n=><li key={n.notificationId}><div><strong>{projectStatusLabel(n.eventCode)}</strong><p>{projectStatusLabel(n.severity)}, {new Date(n.deliveredAt).toLocaleString()}</p>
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
  return <Result state={state}>{items=><><ul className="team-directory">{items.map(f=><li key={f.sourceKind+f.sourceId}><div><strong>{projectStatusLabel(f.eventCode)}</strong><p>{f.outcome}, {new Date(f.attemptedAt).toLocaleString()}</p><Button disabled={command.disabled} onClick={()=>void command.run(()=>supportApi.retry(f.sourceKind,f.sourceId))}>Retry Delivery</Button></div></li>)}</ul>{!items.length&&<Status>No dispatch failures.</Status>}<Pagination offset={offset} size={items.length} onPage={onPage}/>{command.error&&<Status error>{command.error}</Status>}</>}</Result>;
}
