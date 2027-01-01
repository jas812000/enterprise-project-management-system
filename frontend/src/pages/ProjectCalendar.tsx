import { useId, useState } from 'react';
import type { FormEvent } from 'react';
import { Button, Field, Status } from '../components/ui';
import { projectStatusLabel } from '../api/projects';
import { projectAttachmentPath, supportApi } from '../api/projectSupport';
import type { CalendarItem, Support } from '../api/projectSupport';
import { DecisionForm, Result, SelectPeople, useCommand, useResource } from './ProjectSupportShared';
import { ProjectAttachments } from './ProjectAttachments';
import { calendarInstant, calendarTime, reminderOffset } from './CalendarTime';

function eventDate(value:string) { return new Intl.DateTimeFormat('en-US', {dateStyle:'full',timeZone:'UTC'}).format(new Date(value+'T00:00:00Z')); }

export function ProjectCalendar({id,context,reload}:{id:string;context:Support;reload:()=>void}) {
  const clock=localStorage.getItem('epms-clock-'+context.actorId)==='24'?'h23':'h12';
  const state=useResource(signal=>supportApi.calendar(id,signal));
  const zone=useResource(supportApi.timezone);
  const command=useCommand(reload);
  const [editing,setEditing]=useState<CalendarItem|null>(null);
  const [open,setOpen]=useState(false);const [cancel,setCancel]=useState<CalendarItem|null>(null);const [attachments,setAttachments]=useState('');
  return <section className="team-panel"><h3>Project Calendar</h3>
    <Result state={zone}>{data=><p>Organizational time zone: {data.timezone??'Not configured'}</p>}</Result>
    <Result state={state}>{calendar=>{
      const latest=[...new Map(calendar.history.map(h=>[h.item_id,h])).values()].filter(h=>h.operation_code!=='CANCEL');
      return <><ul className="team-directory">{calendar.milestones.map(m=><li key={m.item_id}><div><strong>{m.title}</strong><p><strong>Event Type:</strong> Milestone</p><p><strong>Date:</strong> {eventDate(m.due_date)}</p></div></li>)}
      {latest.map(item=><li key={item.item_id}><div><strong>{item.title}</strong><p><strong>Event Type:</strong> {projectStatusLabel(item.kind)}</p><p><strong>Date:</strong> {eventDate(item.scheduled_on)}</p>{item.scheduled_at&&<p><strong>Time:</strong> {new Date(item.scheduled_at).toLocaleTimeString('en-US', {timeZone:item.zone_name??zone.data?.timezone??undefined,hour:'2-digit',minute:'2-digit',hourCycle:clock,timeZoneName:'short'})}</p>}<div className="team-section-nav">
      {context.calendarKinds.includes(item.kind)&&<><Button disabled={command.disabled||!zone.data} onClick={()=>{setEditing(item);setOpen(true);setCancel(null);}}>Reschedule</Button><Button intent="danger" disabled={command.disabled} onClick={()=>{setCancel(item);setOpen(false);}}>Cancel Event</Button></>}
      <Button intent="secondary" onClick={()=>setAttachments(item.item_id)}>Event Attachments</Button></div>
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
  const [time,setTime]=useState(item?.scheduled_at&&zone?calendarTime(item.scheduled_at,zone):'');
  const [reminders,setReminders]=useState((item?.reminder_minutes??[1440,60]).map(n=>({amount:String(n%1440===0?n/1440:n%60===0?n/60:n), unit:n%1440===0?'days':n%60===0?'hours':'minutes'})));const [reason,setReason]=useState('');const [error,setError]=useState('');
  function submit(e:FormEvent){e.preventDefault();if(disabled||!reason.trim()||!title.trim()||!kind||!date)return;
    let instant:string|undefined;let offsets:number[]=[];
    try {
      if(time.trim()){
        if(!zone)throw new Error('The organizational time zone is not configured.');
        instant=calendarInstant(date,time,zone);
        offsets=reminders.map(r=>reminderOffset(r.amount,r.unit));
        if(new Set(offsets).size!==offsets.length)throw new Error('Choose distinct reminder times.');
      }
    } catch(cause) {setError(cause instanceof Error?cause.message:'Invalid event time.');return;}
    setError('');send({...(item?{itemId:item.item_id}:{}),kind,title:title.trim(),scheduledOn:date,reason:reason.trim(),...(instant?{scheduledAt:instant,reminderMinutes:offsets}:{})});}
  return <form className="team-panel" onSubmit={submit}><SelectPeople label="Event Type" options={(item?[item.kind]:kinds).map(id=>({id,name:projectStatusLabel(id)}))} value={kind} onChange={v=>setKind(v[0]??'')} disabled={disabled||!!item}/>
    <Field id={field+'title'} label="Event Title" required maxLength={200} value={title} onChange={e=>setTitle(e.target.value)} disabled={disabled}/>
    <Field id={field+'date'} label="Event Date" type="date" required value={date} onChange={e=>setDate(e.target.value)} disabled={disabled}/>
    {zone&&<><Field id={field+'time'} label="Event Time (Optional)" placeholder="9am, 0900 or 3:30pm" value={time} onChange={e=>setTime(e.target.value)} disabled={disabled}/>
      {time.trim()&&<fieldset><legend>Reminders before event</legend>
        {reminders.map((r,index)=><div key={index} className="team-section-nav">
          <Field id={field+'reminder'+index} label={'Reminder '+(index+1)} type="number" min={1} max={r.unit==='days'?30:r.unit==='hours'?720:43200} step={1} value={r.amount} onChange={e=>setReminders(old=>old.map((value,i)=>i===index?{...value,amount:e.target.value}:value))} disabled={disabled}/>
          <div className="field"><label htmlFor={field+'unit'+index}>Unit {index+1}</label><select id={field+'unit'+index} value={r.unit} disabled={disabled} onChange={e=>setReminders(old=>old.map((value,i)=>i===index?{...value,unit:e.target.value}:value))}><option value="days">Days</option><option value="hours">Hours</option>{r.unit==='minutes'&&<option value="minutes">Minutes (existing)</option>}</select></div>
          <Button intent="secondary" disabled={disabled} onClick={()=>setReminders(old=>old.filter((_,i)=>i!==index))}>Remove Reminder {index+1}</Button>
        </div>)}
        <Button intent="secondary" disabled={disabled||reminders.length>=5} onClick={()=>setReminders(old=>[...old,{amount:'1',unit:'days'}])}>Add Reminder</Button>
      </fieldset>}</>}
    <Field id={field+'reason'} label="Reason" maxLength={500} required value={reason} onChange={e=>setReason(e.target.value)} disabled={disabled}/>
    {error&&<Status error>{error}</Status>}<div><Button type="submit" disabled={disabled}>Save Calendar Event</Button></div>
  </form>;
}
