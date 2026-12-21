import { useId, useState } from 'react';
import type { FormEvent } from 'react';
import { Button, Field, Status } from '../components/ui';
import { projectStatusLabel } from '../api/projects';
import { projectAttachmentPath, supportApi } from '../api/projectSupport';
import type { CalendarItem, Support } from '../api/projectSupport';
import { DecisionForm, Result, SelectPeople, useCommand, useResource } from './ProjectSupportShared';
import { ProjectAttachments } from './ProjectAttachments';

export function ProjectCalendar({id,context,reload}:{id:string;context:Support;reload:()=>void}) {
  const state=useResource(signal=>supportApi.calendar(id,signal));
  const zone=useResource(supportApi.timezone);
  const command=useCommand(reload);
  const [editing,setEditing]=useState<CalendarItem|null>(null);
  const [open,setOpen]=useState(false);const [cancel,setCancel]=useState<CalendarItem|null>(null);const [attachments,setAttachments]=useState('');
  return <section className="team-panel"><h3>Project Calendar</h3>
    <Result state={zone}>{data=><p>Organizational time zone: {data.timezone??'Not configured'}</p>}</Result>
    <Result state={state}>{calendar=>{
      const latest=[...new Map(calendar.history.map(h=>[h.item_id,h])).values()].filter(h=>h.operation_code!=='CANCEL');
      return <><ul className="team-directory">{calendar.milestones.map(m=><li key={m.item_id}><div><strong>{m.title}</strong><p>Milestone · {m.due_date}</p></div></li>)}
      {latest.map(item=><li key={item.item_id}><div><strong>{item.title}</strong><p>{projectStatusLabel(item.kind)} · {item.scheduled_on}{item.scheduled_at&&' · '+new Date(item.scheduled_at).toLocaleString()}</p>
      {context.calendarKinds.includes(item.kind)&&<><Button intent="secondary" disabled={command.disabled} onClick={()=>{setEditing(item);setOpen(true);setCancel(null);}}>Reschedule</Button><Button intent="secondary" disabled={command.disabled} onClick={()=>{setCancel(item);setOpen(false);}}>Cancel Event</Button></>}
      <Button intent="secondary" onClick={()=>setAttachments(item.item_id)}>Event Attachments</Button>
      {attachments===item.item_id&&<ProjectAttachments path={projectAttachmentPath(id)+'/calendar/'+encodeURIComponent(item.item_id)} canUpload={context.canUpload} canRetain={context.canAdministerRetention}/>}</div></li>)}</ul>
      {!latest.length&&!calendar.milestones.length&&<Status>No calendar entries.</Status>}
      {context.calendarKinds.length>0&&<Button disabled={command.disabled} onClick={()=>{setEditing(null);setOpen(true);setCancel(null);}}>Schedule Event</Button>}
      {open&&<CalendarForm key={editing?.item_id??'new'} item={editing} kinds={context.calendarKinds} zone={zone.data?.timezone??null} disabled={command.disabled} send={payload=>void command.run(()=>supportApi.command(id,'/calendar/schedule',{...payload,version:calendar.version}))}/>}
      {cancel&&<DecisionForm key={cancel.item_id} decision={{title:'Cancel '+cancel.title,path:'',body:{version:calendar.version,itemId:cancel.item_id},confirmation:true}} disabled={command.disabled} send={body=>void command.run(()=>supportApi.command(id,'/calendar/cancel',body))}/>}
      {command.error&&<Status error>{command.error}</Status>}</>;
    }}</Result>
  </section>;
}
function CalendarForm({item,kinds,zone,disabled,send}:{item:CalendarItem|null;kinds:string[];zone:string|null;disabled:boolean;send:(body:Record<string,unknown>)=>void}) {
  const field=useId();const [kind,setKind]=useState(item?.kind??'');const [title,setTitle]=useState(item?.title??'');const [date,setDate]=useState(item?.scheduled_on??'');
  const [instant,setInstant]=useState(item?.scheduled_at??'');const [reminders,setReminders]=useState(item?.reminder_minutes?.join(',')??'1440,60');const [reason,setReason]=useState('');const [error,setError]=useState('');
  function submit(e:FormEvent){e.preventDefault();if(disabled||!reason.trim()||!title.trim()||!kind||!date)return;
    const offsets=reminders.trim()?reminders.split(',').map(x=>Number(x.trim())):[];
    if(instant&&(!zone||!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:\d{2})$/.test(instant)||!Number.isFinite(Date.parse(instant))||offsets.length>5||offsets.some(x=>!Number.isInteger(x)||x<1||x>43200)||new Set(offsets).size!==offsets.length)){setError('Enter a time with its UTC offset and up to five distinct reminder offsets between 1 and 43200 minutes.');return;}
    setError('');send({...(item?{itemId:item.item_id}:{}),kind,title:title.trim(),scheduledOn:date,reason:reason.trim(),...(instant?{scheduledAt:instant,reminderMinutes:offsets}:{})});}
  return <form className="team-panel" onSubmit={submit}><SelectPeople label="Event Type" options={(item?[item.kind]:kinds).map(id=>({id,name:projectStatusLabel(id)}))} value={kind} onChange={v=>setKind(v[0]??'')} disabled={disabled||!!item}/>
    <Field id={field+'title'} label="Event Title" required maxLength={200} value={title} onChange={e=>setTitle(e.target.value)} disabled={disabled}/>
    <Field id={field+'date'} label="Event Date" type="date" required value={date} onChange={e=>setDate(e.target.value)} disabled={disabled}/>
    {zone&&<><Field id={field+'time'} label="Optional Time with UTC Offset (YYYY-MM-DDTHH:mm:ss±HH:mm)" placeholder="2027-01-15T09:00:00-06:00" value={instant} onChange={e=>setInstant(e.target.value)} disabled={disabled}/>
      {instant&&<Field id={field+'reminders'} label="Reminder Minutes Before Event (Comma Separated)" value={reminders} onChange={e=>setReminders(e.target.value)} disabled={disabled}/>}</>}
    <Field id={field+'reason'} label="Reason" maxLength={500} required value={reason} onChange={e=>setReason(e.target.value)} disabled={disabled}/>
    {error&&<Status error>{error}</Status>}<div><Button type="submit" disabled={disabled}>Save Calendar Event</Button></div>
  </form>;
}
