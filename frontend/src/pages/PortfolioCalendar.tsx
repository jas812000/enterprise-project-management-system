import { useState } from 'react';
import { Link } from 'react-router';
import { request } from '../api/client';
import { PROJECT_MAX_OFFSET, PROJECT_PAGE_SIZE, projectStatusLabel } from '../api/projects';
import type { ProjectSummary } from '../api/projects';
import { portfolioPath } from '../api/projectSupport';
import { Button, Status } from '../components/ui';
import { ProjectStatusBadge } from './ProjectPresentation';
import { Result, useResource } from './ProjectSupportShared';

type View='Year'|'Month'|'Week'|'Day';
type Event={itemId:string;projectId:string;kind:string;title:string;scheduledOn:string;scheduledAt?:string;timezone?:string};
const views:View[]=['Year','Month','Week','Day'];
const weekdays=['Sunday','Monday','Tuesday','Wednesday','Thursday','Friday','Saturday'];
const date=(year:number,month:number,day:number)=>new Date(year,month,day,12);
const plus=(d:Date,n:number)=>date(d.getFullYear(),d.getMonth(),d.getDate()+n);
const monthStart=(d:Date)=>date(d.getFullYear(),d.getMonth(),1);
const weekStart=(d:Date)=>plus(d,-d.getDay());
const key=(d:Date)=>[d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-');
const monthName=(d:Date)=>d.toLocaleDateString('en-US',{month:'long',year:'numeric'});
function range(view:View,d:Date):[Date,Date] {
  if(view==='Year')return [date(d.getFullYear(),0,1),date(d.getFullYear(),11,31)];
  if(view==='Month')return [monthStart(d),date(d.getFullYear(),d.getMonth()+1,0)];
  if(view==='Week')return [weekStart(d),plus(weekStart(d),6)];
  return [d,d];
}
async function pages<T>(path:string,from:string,to:string,signal:AbortSignal) {
  const rows:T[]=[];
  for(let offset=0;offset<=PROJECT_MAX_OFFSET;offset+=PROJECT_PAGE_SIZE){
    const q=new URLSearchParams({from,to,limit:String(PROJECT_PAGE_SIZE),offset:String(offset),sort:'NAME'});
    const page=await request<T[]>(path+'?'+q,{signal});
    rows.push(...page);
    if(page.length<PROJECT_PAGE_SIZE)return {rows,truncated:false};
  }
  return {rows,truncated:true};
}
export function PortfolioCalendar() {
  const [view,setView]=useState<View>('Month');
  const [anchor,setAnchor]=useState(()=>new Date());
  const [from,to]=range(view,anchor);
  function move(n:number) {
    setAnchor(old=>view==='Year'?date(old.getFullYear()+n,old.getMonth(),1):view==='Month'?date(old.getFullYear(),old.getMonth()+n,1):plus(old,n*(view==='Week'?7:1)));
  }
  const label=view==='Year'?String(anchor.getFullYear()):view==='Month'?monthName(anchor):view==='Week'?key(from)+' – '+key(to):anchor.toLocaleDateString('en-US',{dateStyle:'full'});
  return <section className="project-calendar"><div className="team-section-nav" role="group" aria-label="Calendar View">{views.map(item=><Button key={item} intent={view===item?'primary':'secondary'} aria-pressed={view===item} onClick={()=>setView(item)}>{item}</Button>)}</div>
    <div className="team-section-nav"><Button intent="secondary" aria-label="Previous Calendar Period" onClick={()=>move(-1)}>‹</Button><Button intent="secondary" onClick={()=>setAnchor(new Date())}>Today</Button><Button intent="secondary" aria-label="Next Calendar Period" onClick={()=>move(1)}>›</Button></div>
    <h3>{label}</h3><CalendarData key={view+key(from)} view={view} from={from} to={to}/>
  </section>;
}
function CalendarData({view,from,to}:{view:View;from:Date;to:Date}) {
  const state=useResource(async signal=>{
    const [projects,events]=await Promise.all([pages<ProjectSummary>(portfolioPath,key(from),key(to),signal),pages<Event>(portfolioPath+'/calendar',key(from),key(to),signal)]);
    return {projects:projects.rows.filter(p=>p.startDate&&p.endDate),events:events.rows,truncated:projects.truncated||events.truncated};
  });
  return <Result state={state}>{data=><>
    {data.truncated&&<Status warning>Calendar results reached the server reporting limit. Select a shorter period to see remaining entries.</Status>}
    {!data.projects.length&&!data.events.length&&<Status>No scheduled projects or events in this period.</Status>}
    {view==='Year'?Array.from({length:12},(_,month)=>{const first=date(from.getFullYear(),month,1);return <section key={month}><h4>{monthName(first)}</h4><CalendarGrid from={first} to={date(first.getFullYear(),month+1,0)} {...data}/></section>;}) : view==='Week'||view==='Day'?<DetailedCalendar from={from} to={to} {...data} day={view==='Day'}/>:<CalendarGrid from={from} to={to} {...data}/>}
  </>}</Result>;
}
function CalendarGrid({from,to,projects,events,day=false}:{from:Date;to:Date;projects:ProjectSummary[];events:Event[];day?:boolean}) {
  const weeks:Date[]=[];
  for(let current=day?from:weekStart(from);current<=to;current=plus(current,7))weeks.push(current);
  const count=day?1:7;
  return <div className="project-calendar-scroll"><div className={day?'project-calendar-grid calendar-day':'project-calendar-grid'}>
    <div className="calendar-week">{(day?[weekdays[from.getDay()]]:weekdays).map(name=><strong key={name}>{name}</strong>)}</div>
    {weeks.map(week=>{
      const cells=Array.from({length:count},(_,i)=>key(plus(week,i)));
      const visible=cells.filter(d=>d>=key(from)&&d<=key(to));
      const first=visible[0],last=visible[visible.length-1];
      return <div className="calendar-week calendar-week-content" key={key(week)}>
        {cells.map(d=><div className="calendar-date" key={d}>{visible.includes(d)?Number(d.slice(-2)):''}</div>)}
        {projects.filter(p=>p.startDate&&p.endDate&&p.startDate<=last&&p.endDate>=first).map(p=>{
          const start=cells.findIndex(d=>d>=first&&d>=p.startDate!);
          const end=cells.reduce((result,d,i)=>d<=last&&d<=p.endDate!?i:result,-1);
          return <Link key={p.projectId} className="calendar-project-bar" to={'/projects/'+encodeURIComponent(p.projectId)} style={{gridColumn:(start+1)+' / '+(end+2)}} title={p.name+', '+p.startDate+' – '+p.endDate}>{p.name}</Link>;
        })}
        {events.filter(e=>e.scheduledOn>=first&&e.scheduledOn<=last).map(e=><Link key={e.itemId} className="calendar-event" style={{gridColumn:cells.indexOf(e.scheduledOn)+1}} to={'/projects/'+encodeURIComponent(e.projectId)+(e.kind==='TASK_DEADLINE'?'?task='+encodeURIComponent(e.itemId):'')} title={e.title}>{e.title}{e.scheduledAt&&', '+new Date(e.scheduledAt).toLocaleTimeString([], {hour:'numeric',minute:'2-digit'})}</Link>)}
      </div>;
    })}
  </div></div>;
}

function eventTime(event:Event) {
  if(!event.scheduledAt)return 'All day';
  try {
    return new Intl.DateTimeFormat('en-US',{hour:'numeric',minute:'2-digit',timeZone:event.timezone,timeZoneName:'short'}).format(new Date(event.scheduledAt));
  } catch { return 'Time unavailable'; }
}
function DetailedCalendar({from,to,projects,events,day}:{from:Date;to:Date;projects:ProjectSummary[];events:Event[];day:boolean}) {
  const days=Array.from({length:day?1:7},(_,i)=>plus(from,i));
  const inRange=projects.filter(p=>p.startDate&&p.endDate&&p.startDate<=key(to)&&p.endDate>=key(from));
  return <>
    <h4>Scheduled Projects</h4>
    <CalendarGrid from={from} to={to} projects={inRange} events={[]} day={day}/>
    {inRange.map(p=><div className="calendar-project-detail" key={p.projectId}><strong>{p.name}</strong><ProjectStatusBadge value={p.status}/><span>{p.startDate} – {p.endDate}</span></div>)}
    <h4>Daily Schedule</h4>
    <div className="project-calendar-scroll"><div className={day?'calendar-agenda calendar-agenda-day':'calendar-agenda'}>
      {days.map(d=>{
        const scheduled=events.filter(e=>e.scheduledOn===key(d)).sort((a,b)=>(a.scheduledAt??'').localeCompare(b.scheduledAt??''));
        return <section key={key(d)} className="calendar-agenda-cell"><h5>{d.toLocaleDateString('en-US',{weekday:'long',month:'short',day:'numeric'})}</h5>
          {!scheduled.length&&<p>No scheduled events.</p>}
          {scheduled.map(e=><Link className="calendar-agenda-event" key={e.itemId} to={'/projects/'+encodeURIComponent(e.projectId)+(e.kind==='TASK_DEADLINE'?'?task='+encodeURIComponent(e.itemId):'')}>
            <strong>{eventTime(e)}</strong><span>{e.title}</span><span>{projectStatusLabel(e.kind)}</span><span>{projects.find(p=>p.projectId===e.projectId)?.name??'View Project'}</span>
          </Link>)}
        </section>;
      })}
    </div></div>
  </>;
}
