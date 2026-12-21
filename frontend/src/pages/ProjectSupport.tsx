import { useState } from 'react';
import { Button, Field, Status } from '../components/ui';
import { projectAttachmentPath, supportApi } from '../api/projectSupport';
import { ProjectAttachments } from './ProjectAttachments';
import { ProjectCommunications } from './ProjectCommunications';
import { ProjectGovernance } from './ProjectGovernance';
import { ProjectCalendar } from './ProjectCalendar';
import { Result, useCommand, useResource } from './ProjectSupportShared';
const labels=['Final reviews','Final approvals','Deficiencies','Verified deficiencies','Delivery events','After-action reviews','Verified after-action reviews'];
const keys=['finalReviews','finalApprovals','deficiencies','verifiedDeficiencies','deliveryEvents','aarRecords','aarVerifications'];

function Assurance({id}:{id:string}) {
  const state=useResource(signal=>supportApi.assurance(id,signal));
  return <Result state={state}>{data=><dl className="project-dates">{keys.map((key,i)=><div key={key}><dt>{labels[i]}</dt><dd>{data[key]??'Unavailable'}</dd></div>)}</dl>}</Result>;
}
function TimezoneSettings({reload}:{reload:()=>void}) {
  const state=useResource(supportApi.timezone);
  const [value,setValue]=useState('');
  const command=useCommand(reload);
  return <Result state={state}>{data=><form className="team-panel" onSubmit={e=>{e.preventDefault();if(value.trim())void command.run(()=>supportApi.setTimezone(value.trim()));}}>
    <h3>Organizational Calendar Time Zone</h3><p>Current: {data.timezone??'Not configured'}</p>
    <Field id="project-timezone" label="IANA Time Zone" placeholder="America/Chicago" required maxLength={100} value={value} onChange={e=>setValue(e.target.value)} disabled={command.disabled}/>
    <div><Button type="submit" disabled={command.disabled}>Save Time Zone</Button></div>{command.error&&<Status error>{command.error}</Status>}</form>}</Result>;
}
export function ProjectSupport({id,reload}:{id:string;reload:()=>void}) {
  const state=useResource(signal=>supportApi.context(id,signal));
  const [tab,setTab]=useState('');
  return <section className="panel team-panel"><h2>Project Support</h2>
    <Result state={state}>{context=>{
      const tabs=[...(context.canCommunicate?['Attachments','Communications']:[]),...(context.management.length||context.teams.length?['Governance']:[]),
      ...(context.canReadCalendar?['Calendar']:[]),...(context.canReport?['Assurance']:[]),...(context.canAdministerRetention?['Calendar Settings']:[])];
      const current=tabs.includes(tab)?tab:tabs[0];
      return tabs.length?<><div className="team-section-nav">{tabs.map(t=><Button key={t} intent={t===current?'primary':'secondary'} onClick={()=>setTab(t)}>{t}</Button>)}</div>
        {current==='Attachments'&&<ProjectAttachments path={projectAttachmentPath(id)} canUpload={context.canUpload} canRetain={context.canAdministerRetention}/>}
        {current==='Communications'&&<ProjectCommunications id={id} context={context}/>}
        {current==='Governance'&&<ProjectGovernance id={id} context={context} reload={reload}/>}
        {current==='Calendar'&&<ProjectCalendar id={id} context={context} reload={reload}/>}
        {current==='Assurance'&&<Assurance id={id}/>}
        {current==='Calendar Settings'&&<TimezoneSettings reload={reload}/>}
      </>:<Status>No supporting workspace actions are available.</Status>;
    }}</Result>
  </section>;
}
