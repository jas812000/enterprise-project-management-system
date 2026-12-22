import { useEffect, useState } from 'react';
import { request } from '../api/client';
import { Button, Status } from './ui';
import { useFeedback } from './useFeedback';

const url = '/api/settings/session';
type Policy = { minutes:number; administrator:boolean; started:number; last:number; now:number };
export function remaining(p:Policy) {
  return Math.min(p.started + 7*86400000, p.last + p.minutes*60000) - p.now;
}
export function SessionClock({owner}:{owner:string}) {
  const [seconds, show] = useState<number>();
  const [failed, fail] = useState(false);
  useEffect(() => {
    let deadline = Infinity;
    let last = 0;
    let busy = false;
    let checked = 0;
    const controller = new AbortController();
    const signal = controller.signal;
    const channel = typeof BroadcastChannel === 'function' ? new BroadcastChannel('epms-session-'+owner) : null;
    async function sync(active:boolean) {
      if (busy || signal.aborted) return;
      busy = true;
      const before = Date.now();
      checked = before;
      try {
        const data = await request<Policy>(active ? url+'/activity' : url,{method:active?'POST':'GET',signal});
        if (signal.aborted) return;
        if (!Number.isFinite(remaining(data))) throw new Error('Invalid session clock');
        deadline = before + remaining(data);
        if (active) { last = before; channel?.postMessage('updated'); }
        fail(false);
        if (deadline <= Date.now()) window.dispatchEvent(new Event('epms:session-expired'));
      } catch { if (!signal.aborted) fail(true); }
      finally { busy = false; }
    }
    function refresh() { void sync(false); }
    function stay() { void sync(true); }
    window.addEventListener("epms:stay",stay);
    function activity(e:Event) {
      if (e.isTrusted && document.visibilityState === 'visible' && Date.now()-last >= 10000) void sync(true);
    }
    const events = ['keydown','pointerdown','wheel','touchstart','input'];
    events.forEach(name => window.addEventListener(name,activity,{passive:true}));
    window.addEventListener('epms:policy',refresh);
    channel?.addEventListener('message',refresh);
    refresh();
    const timer = window.setInterval(() => {
      const left = Math.ceil((deadline-Date.now())/1000);
      show(left <= 60 ? Math.max(0,left) : undefined);
      if (left <= 0) {
        window.dispatchEvent(new Event('epms:session-expired'));
        clearInterval(timer);
      } else if (Date.now()-checked >= 30000) refresh();
    },1000);
    return () => {
      controller.abort(); clearInterval(timer); channel?.close();
      window.removeEventListener("epms:stay",stay);
      events.forEach(name => window.removeEventListener(name,activity));
      window.removeEventListener('epms:policy',refresh);
    };
  },[owner]);
  if (seconds === undefined && !failed) return null;
  return <aside className="idle-warning" data-urgency={seconds === undefined ? undefined : seconds <= 10 ? "critical" : seconds <= 30 ? "warning" : "normal"} role="alert">
    {failed && <p>Session timing unavailable. Save your work and check your connection.</p>}
    {seconds !== undefined && <p>Your session expires in {seconds} seconds. Save your work now.</p>}
    <Button onClick={() => window.dispatchEvent(new Event('epms:stay'))}>Stay signed in</Button>
  </aside>;
}

export function IdleSettings() {
  const [policy,set] = useState<Policy>();
  const [message,report] = useFeedback();
  const [busy,pending] = useState(false);
  useEffect(() => {
    const c = new AbortController();
    void request<Policy>(url,{signal:c.signal}).then(p => { if (!c.signal.aborted) set(p); }).catch(() => {});
    return () => c.abort();
  },[]);
  if (!policy?.administrator) return null;
  return <section className="panel"><h2>Session Security</h2><form noValidate onSubmit={e => {
    e.preventDefault();
    if (busy) return;
    const minutes = Number(new FormData(e.currentTarget).get('minutes'));
    if (!Number.isInteger(minutes) || minutes < 2 || minutes > 30) {
      report('Enter a whole number between 2 and 30 minutes.'); return;
    }
    if (minutes === policy.minutes) return;
    pending(true); report('');
    void request<Policy>(url,{method:'PUT',body:minutes}).then(p => {
      set(p); report('Inactivity limit saved.'); window.dispatchEvent(new Event('epms:policy'));
    }).catch(() => report('Unable to change the inactivity limit.')).finally(() => pending(false));
  }}>
    <div className="field"><label htmlFor="minutes">Organization inactivity limit in minutes (2–30)</label>
      <div className="team-section-nav"><input style={{maxWidth:'8rem'}} id="minutes" name="minutes" type="number" min="2" max="30" required defaultValue={policy.minutes}/>
        <Button type="submit" pending={busy}>Save inactivity limit</Button></div></div>
    {message && <Status error={message !== 'Inactivity limit saved.'} success={message === 'Inactivity limit saved.'}>{message}</Status>}
  </form></section>;
}
