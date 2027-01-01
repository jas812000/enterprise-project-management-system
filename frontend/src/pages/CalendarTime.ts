// Convert user-entered wall time using the organization's IANA time zone, not the browser zone.
function parts(instant:number,zone:string):number[] {
  const values=new Intl.DateTimeFormat('en-US',{timeZone:zone,year:'numeric',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',hourCycle:'h23'}).formatToParts(instant);
  return ['year','month','day','hour','minute'].map(key=>Number(values.find(p=>p.type===key)?.value));
}
export function calendarTime(instant:string,zone:string):string {
  const [, , , h,m]=parts(Date.parse(instant),zone);
  return String(h).padStart(2,'0')+':'+String(m).padStart(2,'0');
}
export function calendarInstant(date:string,input:string,zone:string):string {
  const value=input.trim().toLowerCase().replace(/\s+/g,'');
  const match=/^(\d{1,2})(?::?(\d{2}))?(am|pm)?$/.exec(value);
  if(!match)throw new Error('Enter a valid time, such as 0900, 15:20, 9am or 330pm.');
  let h=Number(match[1]);const m=Number(match[2]??0);
  if(match[3]){
    if(h<1||h>12)throw new Error('Enter a valid 12-hour time.');
    h=h%12+(match[3]==='pm'?12:0);
  }
  if(h>23||m>59)throw new Error('Enter a valid time.');
  const [y,month,d]=date.split('-').map(Number);
  const wall=Date.UTC(y,month-1,d,h,m);
  if(!Number.isFinite(wall)||new Date(wall).toISOString().slice(0,10)!==date)throw new Error('Enter a valid event date.');
  const candidates=new Set<number>();
  // Sample offsets on both sides of daylight-saving transitions.
  for(const delta of [-86400000,0,86400000]){
    const probe=wall+delta;
    const [py,pm,pd,ph,pmin]=parts(probe,zone);
    const offset=Date.UTC(py,pm-1,pd,ph,pmin)-probe;
    const candidate=wall-offset;
    if(parts(candidate,zone).join(',')===[y,month,d,h,m].join(','))candidates.add(candidate);
  }
  if(candidates.size!==1)throw new Error('This time is unavailable or ambiguous due to daylight saving. Choose another time.');
  return new Date([...candidates][0]).toISOString();
}
export function reminderOffset(amount:string,unit:string):number {
  const multiplier=unit==='days'?1440:unit==='hours'?60:unit==='minutes'?1:0;
  const value=Number(amount)*multiplier;
  if(!/^\d+$/.test(amount)||!Number.isInteger(value)||value<1||value>43200)throw new Error('Choose positive reminder amounts up to 30 days.');
  return value;
}
