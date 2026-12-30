import { useEffect, useState } from 'react';
import { request } from '../api/client';
import { projectStatusLabel as label } from '../api/projects';
import { lifecycleApi, type Review } from '../api/projectLifecycle';
import {teamApi, ROSTER_PAGE_SIZE, type TeamMember } from '../api/teams';
import { taskApi, type Card, type ReviewTeam, type Detail, type Deficiency, type ReviewerHistoryPage } from '../api/tasks';
import { Button, Status } from '../components/ui';
import { useFeedback } from '../components/useFeedback';

type Reviewer = {id:string;name:string;lead:boolean};
type History = {
  canReview?:boolean; reviewers?:Reviewer[]; dependents?:{id:string;title:string}[];
  taskId: string;
  assignments: {name?:string;end_comment?:string;user_id:string; assigned_at:string; unassigned_at?:string; end_reason_code?:string}[];
  statuses: {actor?:string;previous_status_code?:string;new_status_code:string; changed_at:string; comment?:string; reason_code?:string}[];
  definitions: {version:number; occurred_at:string; snapshot:{title:string}}[];
  dependencies: {title?:string;depends_on_task_id:string; created_at:string; removed_at?:string; removal_reason?:string}[];
};
type Props = {
  children?:React.ReactNode; navigate?:(card:Card)=>void;
  id:string; card:Card; detail:Detail; actor:string; members:TeamMember[]; lead:boolean; manage:boolean;
  status:string; busy:boolean; save:(action:()=>Promise<unknown>)=>void;
};
const titles = {APPROVE:'Approve Task', RETURN:'Return for Correction', HOLD:'Put on Hold', RESUME:'Resume Task',
  CANCEL:'Cancel Task', ADD:'Add Prerequisite', REMOVE:'Remove Prerequisite', GRANT:'Grant Reviewer Access',
  REVOKE:'Revoke Reviewer Access', RECOVER:'Recover Assignment'};
type Operation = keyof typeof titles;
export function openCorrections(reviews:Review[]) {
  const entries = reviews.filter(r => r.current).flatMap(r => r.history?.events ?? [])
    .sort((a,b) => (a.project_version ?? 0) - (b.project_version ?? 0));
  return entries.filter(e => e.operation_code === 'DEFICIENCY' && e.deficiency_id &&
    ['DEFICIENCY','REJECT'].includes(entries.filter(x => x.deficiency_id === e.deficiency_id).at(-1)?.operation_code ?? ''));
}
export function CorrectionField({id,provided}:{id:string;provided?:Deficiency[]}) {
  const [items,setItems] = useState<ReturnType<typeof openCorrections>>();
  const [failed,fail] = useState(false);
  useEffect(() => {
    if (provided !== undefined) return;
    const c = new AbortController();
    void lifecycleApi.workspace(id,c.signal).then(data => {
      if (!c.signal.aborted) setItems(openCorrections(data.returned));
    }).catch(() => { if (!c.signal.aborted) fail(true); });
    return () => c.abort();
  },[id,provided]);
  if (provided !== undefined) return provided.length ? <div className="field"><label htmlFor="task-correction">Open Deficiency</label><select id="task-correction" name="deficiency" required defaultValue=""><option value="">Choose a deficiency</option>{provided.map(e=><option key={e.deficiency_id} value={e.deficiency_id}>{e.required_correction}</option>)}</select></div> : <Status warning>No open deficiencies are available for corrective work.</Status>;
  if (failed) return <Status error>Unable to load project corrections. Reopen the task editor.</Status>;
  if (!items) return <Status>Loading corrections…</Status>;
  if (!items.length) return <Status warning>No open deficiencies are available for corrective work.</Status>;
  return <div className="field"><label htmlFor="task-correction">Open Deficiency</label>
    <select id="task-correction" name="deficiency" required defaultValue=""><option value="">Choose a deficiency</option>
      {items.map((e,i) => <option key={e.deficiency_id} value={e.deficiency_id}>{i+1}. {e.required_correction || e.findings || e.comment || e.category || 'Correction'}</option>)}
    </select></div>;
}

const colors = {APPROVE:'#15803d',RETURN:'#c2410c',HOLD:'#92400e',RESUME:'#15803d',CANCEL:'#b91c1c',
  ADD:'#2563eb',REMOVE:'#c2410c',GRANT:'#0f766e',REVOKE:'#991b1b',RECOVER:'#0f766e',OPEN:'#6d28d9',CLOSE:'#17365d'};
function tone(key:keyof typeof colors) { return {backgroundColor:colors[key],color:'#fff'}; }
const pathFor = (id:string) => '/api/projects/'+encodeURIComponent(id)+'/tasks';

export function ReviewerManagement({id,card,actor,busy,save}:Pick<Props,'id'|'actor'|'busy'|'save'> & {card:ReviewTeam}) {
  const [open,toggle] = useState(false);
  const [historyOpen,toggleHistory] = useState(false);
  const [mode,set] = useState<'GRANT'|'REVOKE'>();
  const [info,load] = useState<{members:TeamMember[]; reviewers:Reviewer[]}>();
  const [error,report] = useFeedback();
  useEffect(() => {
    if (!open || !card.canManage) return;
    const c = new AbortController();
    const signal = c.signal;
    async function read() {
      const members:TeamMember[] = [];
      for (let at=0; !signal.aborted; at+=ROSTER_PAGE_SIZE) {
        const t = await teamApi.workspace(card.team_id,at,signal);
        if (!t.canViewRoster || !t.members) throw Error();
        members.push(...t.members.filter(m => m.active));
        if (t.members.length < ROSTER_PAGE_SIZE || at+ROSTER_PAGE_SIZE >= t.memberCount) break;
      }
      if (!signal.aborted) load({members,reviewers:card.reviewers});
    }
    void read().catch(() => { if (!signal.aborted) report('Unable to verify team reviewers. Reload tasks.'); });
    return () => c.abort();
  },[id,card,open,report]);
  const options = info?.members.filter(m => m.userId !== actor &&
    (mode === 'REVOKE' ? info.reviewers.some(r => !r.lead && r.id===m.userId) : !info.reviewers.some(r => r.id===m.userId)));
  return <section className="team-panel">
    <dl className="project-dates task-facts"><dt>Team</dt><dd>{card.team_name}</dd></dl>
    <Button style={tone('CLOSE')} aria-expanded={open} onClick={() => {
      toggle(!open); set(undefined); toggleHistory(false); report('');
    }}>{open?'Close Reviewers':'View Reviewers'}</Button>
    {open && <><dl className="project-dates task-facts"><dt>Active Reviewers</dt><dd>{names(card.reviewers)}</dd></dl>
      {card.canManage && info && <>
      <div className="task-actions">{(['GRANT','REVOKE'] as const).map(op =>
        <Button key={op} disabled={busy} style={tone(op)} onClick={() => {set(op);report('');}}>{titles[op]}</Button>)}</div>
      {mode && <form key={mode} noValidate onSubmit={e => {
        e.preventDefault();
        const data = new FormData(e.currentTarget);
        const reviewerId = String(data.get('target') ?? '');
        const reason = String(data.get('comment') ?? '').trim();
        if (!reviewerId || !reason) {report('Choose a team member and enter an explanation.');return;}
        report('');
        save(() => request(pathFor(id)+'/reviewers',{method:'POST',body:{operation:mode,participationId:card.participation_id,reviewerId,reason}}));
      }}>
        <label className="field">Team Member<select name="target" required defaultValue=""><option value="">Choose a team member</option>
          {options?.map(m => <option key={m.userId} value={m.userId}>{m.displayName}</option>)}</select></label>
        {!options?.length && <Status warning>No eligible team members for this action.</Status>}
        <label className="field">Explanation<textarea name="comment" rows={4} required maxLength={2000}/></label>
        <div className="task-actions"><Button type="submit" style={tone(mode)} disabled={!options?.length || busy}>Confirm {titles[mode]}</Button>
          <Button style={tone('CLOSE')} disabled={busy} onClick={() => {set(undefined);report('');}}>Close Action</Button></div>
      </form>}</>}
      {error && <Status error>{error}</Status>}
      <div className="task-actions"><Button style={tone('OPEN')} aria-expanded={historyOpen}
        onClick={()=>toggleHistory(!historyOpen)}>{historyOpen?'Close Reviewer Access History':'View Reviewer Access History'}</Button></div>
      {historyOpen && <ReviewerHistory id={id} participation={card.participation_id} actor={actor}/>}
    </>}
  </section>;
}
const HISTORY_PAGE_SIZE = 20;
function ReviewerHistory({id,participation,actor}:{id:string;participation:string;actor:string}) {
  const [offset,setOffset] = useState(0);
  const [page,setPage] = useState<ReviewerHistoryPage>();
  const [failed,fail] = useState(false);
  useEffect(() => {
    const c = new AbortController();
    void taskApi.reviewerHistory(id,participation,HISTORY_PAGE_SIZE,offset,c.signal).then(result => {
      if (!c.signal.aborted) setPage(result);
    }).catch(() => {if (!c.signal.aborted) fail(true);});
    return () => c.abort();
  },[id,participation,offset]);
  function move(next:number) {setPage(undefined);fail(false);setOffset(next);}
  return <section aria-label="Reviewer access history"><h4>Reviewer Access History</h4>
    {failed ? <Status error>Reviewer access history is unavailable. Close and reopen the history to retry.</Status> :
      !page ? <Status>Loading reviewer access history…</Status> : <>
      {!page.total ? <p>No reviewer access changes recorded.</p> :
        <ol className="task-events">{page.events.map(e=><li key={e.event_id}
          style={{borderInlineStartColor:colors[e.operation_code]}}>
          <strong>{e.operation_code==='GRANT'?'Reviewer Access Granted':'Reviewer Access Revoked'}</strong><br/>
          <time dateTime={e.occurred_at}>{stamp(e.occurred_at,actor)}</time>
          <dl><div><dt>Reviewer</dt><dd>{e.reviewer_name}</dd></div>
            <div><dt>Performed By</dt><dd>{e.actor_name}</dd></div>
            <div><dt>Explanation</dt><dd>{e.reason}</dd></div></dl>
        </li>)}</ol>}
      {page.total>HISTORY_PAGE_SIZE && <div className="task-actions">
        <Button disabled={offset===0} onClick={()=>move(offset-HISTORY_PAGE_SIZE)}>Previous History Page</Button>
        <span>{offset+1}–{Math.min(offset+HISTORY_PAGE_SIZE,page.total)} of {page.total}</span>
        <Button disabled={offset+HISTORY_PAGE_SIZE>=page.total} onClick={()=>move(offset+HISTORY_PAGE_SIZE)}>Next History Page</Button>
      </div>}
    </>}
  </section>;
}
function names(rows:Reviewer[]) {
  return rows.map(r => r.name+(r.lead?' (Team Lead)':' (Delegated)')).join(', ') || 'None';
}
function stamp(date:string,actor:string) {
  return new Date(date).toLocaleString('en-US',{month:'short',day:'numeric',year:'numeric',hour:'numeric',minute:'2-digit',
    second:'2-digit',hourCycle:localStorage.getItem('epms-clock-'+actor)==='24'?'h23':'h12'});
}
type Entry = {date:string; title:string; color:string; fields:[string,string|null|undefined][]};
function timeline(h:History,card:Card,actor:string,members:TeamMember[]) {
  const rows:Entry[] = [];
  let submitted = false;
  for (const s of h.statuses) {
    const code = s.new_status_code;
    const resumed = s.previous_status_code === 'ON_HOLD' && code !== 'CANCELLED';
    const returned = code === 'RETURNED' && !resumed && s.reason_code !== 'ASSIGNMENT_RECOVERY';
    const title = resumed ? 'Task Resumed' : code === 'TO_DO' ? 'Task Created' :
      code === 'RETURNED' ? (returned ? 'Returned for Correction' : 'Assignment Recovered') :
      code === 'IN_REVIEW' ? (submitted ? 'Resubmitted for Review':'Submitted for Review') :
      code === 'IN_PROGRESS' ? (s.previous_status_code === 'RETURNED'?'Task Restarted':'Task Started') :
      code === 'ON_HOLD' ? 'Task Put on Hold' : 'Task '+label(code);
    if (code === 'IN_REVIEW') submitted=true;
    const by = returned || code==='COMPLETED' ? 'Reviewed By' : code==='IN_REVIEW' && !resumed ? 'Submitted By':'Performed By';
    rows.push({date:s.changed_at,title,color:resumed ? colors.RESUME : ({
      COMPLETED:colors.APPROVE,RETURNED:colors.CANCEL,CANCELLED:colors.CANCEL,IN_REVIEW:colors.OPEN,
      IN_PROGRESS:colors.RETURN,ON_HOLD:colors.HOLD} as Record<string,string>)[code] ?? '#64748b',
      fields:[[by,s.actor],['Task Title',title==='Task Created' ? h.definitions.find(d=>d.version===0)?.snapshot.title || card.title : null],
        ['Reason',s.reason_code && label(s.reason_code)],[returned?'Required Correction':code==='CANCELLED'?'Explanation':'Comment',s.comment]]});
  }
  for (const a of h.assignments) {
    rows.push({date:a.assigned_at,title:'Task Assigned',color:colors.ADD,fields:[['Assigned To',a.name ||
      members.find(m=>m.userId===a.user_id)?.displayName || (actor===a.user_id?'Me':'Former member')]]});
    if (a.unassigned_at) rows.push({date:a.unassigned_at,title:'Assignment Ended',color:colors.HOLD,
      fields:[['Reason',a.end_reason_code && label(a.end_reason_code)],['Explanation',a.end_comment]]});
  }
  for (const d of h.definitions) if (d.version>0) rows.push({date:d.occurred_at,title:'Task Updated',color:colors.ADD,fields:[['Task Title',d.snapshot.title]]});
  for (const d of h.dependencies) {
    rows.push({date:d.created_at,title:'Prerequisite Added',color:colors.ADD,fields:[['Task',d.title]]});
    if (d.removed_at) rows.push({date:d.removed_at,title:'Prerequisite Removed',color:colors.REMOVE,fields:[['Task',d.title],['Reason',d.removal_reason]]});
  }
  return rows.reverse().sort((a,b) => Date.parse(b.date)-Date.parse(a.date));
}

export function TaskWorkflow(props:Props) {
  const [open,toggle] = useState(false);
  const [history,setHistory] = useState<History>();
  const [failed,fail] = useState(false);
  const [linkError,report] = useFeedback();
  const {id,card,actor,members,busy,navigate} = props;
  useEffect(() => {
    const c = new AbortController();
    void request<History>(pathFor(id)+'/'+encodeURIComponent(card.task_id)+'/history',{signal:c.signal}).then(h => {
      if (h.taskId !== card.task_id || ![h.statuses,h.assignments,h.definitions,h.dependencies].every(Array.isArray)) throw Error();
      if (!c.signal.aborted) setHistory(h);
    }).catch(() => { if (!c.signal.aborted) fail(true); });
    return () => c.abort();
  },[id,card.task_id]);
  const events = history ? timeline(history,card,actor,members) : [];
  const current = card.lifecycle_status_code;
  const highlight = current==='RETURNED' && actor && actor===card.assignee_id && !card.recovery_required ?
    events.find(e=>e.title==='Returned for Correction') : undefined;
  function entry(e:Entry) {
    return <><strong>{e.title}</strong><br/><time dateTime={e.date}>{stamp(e.date,actor)}</time>
      <dl>{e.fields.map(([key,value])=>value ? <div key={key}><dt><strong>{key}</strong></dt><dd>{value}</dd></div>:null)}</dl></>;
  }
  async function visit(key:string,title:string) {
    report('');
    try {
      const signal = new AbortController().signal;
      for (let at=0;;at+=25) {
        const page = await taskApi.page(id,at,signal,'&includeCancelled=true&search='+encodeURIComponent(title));
        const found = page.cards.find(t=>t.task_id===key);
        if (found && navigate) {navigate(found);return;}
        if (!page.cards.length || at+25 >= page.total) break;
      }
    } catch { /* Fall through to the scoped availability message. */ }
    report('This linked task is unavailable. Reload tasks to refresh access.');
  }
  function taskLink(key:string,title:string) {
    return <a key={key} href={'/projects/'+encodeURIComponent(id)+'?task='+encodeURIComponent(key)}
      onClick={e=>{if (navigate && !e.ctrlKey && !e.metaKey && !e.shiftKey && !e.altKey) {e.preventDefault();if (!busy) void visit(key,title);}}}>{title}</a>;
  }
  return <section>
    {highlight && <div className="task-callout" style={{borderInlineStartColor:highlight.color}}>{entry(highlight)}</div>}
    {card.blocked && !['CANCELLED','COMPLETED'].includes(current) && (
      <div className="task-prerequisite-warning">
        <Status warning>Blocked by unfinished prerequisites.</Status>
      </div>
    )}
    {history && <dl className="project-dates task-facts">
      <dt>Active Reviewers</dt><dd>{names(history.reviewers ?? [])}</dd>
      <dt>Prerequisites</dt><dd className="task-links">
        {history.dependencies.filter(d=>!d.removed_at && d.title).map(d=>
          taskLink(d.depends_on_task_id,d.title!))}
        {!history.dependencies.some(d=>!d.removed_at && d.title) && (card.blocked ? 'Prerequisite details unavailable within your access.' : 'No prerequisites listed.')}</dd>
      <dt>Dependent Tasks</dt><dd className="task-links">
        {history.dependents?.map(d=>taskLink(d.id,d.title))}
        {!history.dependents?.length && 'No dependent tasks listed.'}</dd>
    </dl>}
    {linkError && <Status error>{linkError}</Status>}
    <div className="task-actions">{props.children}<Button style={tone('OPEN')} disabled={busy} aria-expanded={open}
      onClick={()=>toggle(!open)}>{open?'Close Workflow and History':'Workflow and History'}</Button></div>
    {failed && <Status error>Task history is unavailable. Reload tasks to retry.</Status>}
    {open && !history && !failed && <Status>Loading task history…</Status>}
    {open && history && <><WorkflowPanel {...props} history={history}/><h4>Task History</h4>
      <ol className="task-events" aria-label="Task history timeline">{events.map((e,i)=>
        <li key={e.date+'-'+i} style={{borderInlineStartColor:e.color}}>{entry(e)}</li>)}</ol></>}
  </section>;
}

function WorkflowPanel({id,card,detail,actor,members,manage,status,busy,save,history}:Props & {history:History}) {
  const [issue,warn] = useFeedback();
  const [op,choose] = useState<Operation>();
  const [choices,load] = useState<{task_id:string; title:string; team_name?:string}[]>([]);
  const [page,setPage] = useState(0);
  const [more,next] = useState(false);
  const [lookupError,lookupFail] = useState(false);
  const base = '/api/projects/' + encodeURIComponent(id) + '/tasks';
  const item = base + '/' + encodeURIComponent(card.task_id);
  useEffect(() => {
    if (!history || (op !== 'ADD' && op !== 'REMOVE')) return;
    const c = new AbortController();
    const signal = c.signal;
    async function options(h:History) {
      const active = h.dependencies.filter(d => !d.removed_at).map(d => d.depends_on_task_id);
      if (op === 'REMOVE') {
        const list = await Promise.all(active.slice(page,page+25).map(async task => {
          const result = await taskApi.read(id,task,signal);
          return {task_id:task,title:result.title};
        }));
        if (!signal.aborted) { load(list); next(active.length > page+25); }
      } else {
        const result = await taskApi.page(id,page,signal,'&sort=TITLE');
        if (!signal.aborted) {
          load(result.cards.filter(t => t.task_id !== card.task_id && !active.includes(t.task_id)));
          next(result.total > page+25);
        }
      }
    }
    void options(history).catch(() => { if (!signal.aborted) lookupFail(true); });
    return () => c.abort();
  },[op,page,history,id,card.task_id]);
  const state = detail.lifecycle_status_code;
  const active = !['CANCELLED','COMPLETED'].includes(state);
  const execution = status === 'IN_PROGRESS' || (status === 'RETURNED' && detail.deficiency_event_id);
  const planning = execution || status === 'PLANNED';
  const actions:Operation[] = [];
  const previous = history.assignments.at(-1);
  const recovery = !card.assignee_id && previous?.unassigned_at &&
    ['SECURITY_INELIGIBILITY','TEAM_REPLACEMENT'].includes(previous.end_reason_code ?? '');
  if (state === 'IN_REVIEW' && execution && card.assignee_id && actor && history.canReview === true
    && !history.assignments.some(a => a.user_id === actor) && actor !== card.assignee_id) actions.push('APPROVE','RETURN');
  if (manage && active && planning) {
    actions.push(state === 'ON_HOLD' ? 'RESUME' : 'HOLD','CANCEL');
    if (state === 'TO_DO' && !recovery) {
      actions.push('ADD');
      if (history.dependencies.some(d => !d.removed_at)) actions.push('REMOVE');
    }
  }
  if (manage && active && recovery && (planning || status === 'ON_HOLD')) actions.push('RECOVER');

  const selected = op && actions.includes(op) ? op : undefined;
  const people = selected === 'RECOVER';
  const dependency = selected === 'ADD' || selected === 'REMOVE';
  const reasons = selected === 'HOLD' || selected === 'CANCEL';
  const required = selected !== 'ADD' && selected !== 'APPROVE' && selected !== 'RESUME';
  function resetPage(offset:number) { setPage(offset); load([]); next(false); lookupFail(false); }
  function submit(data:FormData) {
    if (!selected || busy) return;
    const get = (key:string) => String(data.get(key) ?? '').trim();
    const comment = get('comment');
    const target = get('target');
    const version = detail.version;
    if ((people || dependency) && !target) {warn(people?'Choose a team member.':'Choose a prerequisite task.');return;}
    if (reasons && !get('reason')) {warn('Choose a reason.');return;}
    if (required && !comment) {warn('Enter an explanation.');return;}
    warn('');
    const post = (url:string,body:unknown) => request(url,{method:'POST',body});
    if (selected === 'RECOVER') save(() => taskApi.assign(id,card,{action:'reassign',assigneeId:target,reason:comment}));

    else if (dependency) save(() => post(item+'/dependencies'+(selected === 'REMOVE' ? '/remove' : ''),
      {version,prerequisiteId:target,...(selected === 'REMOVE' ? {reason:comment} : {})}));
    else save(() => post(item+'/lifecycle',{version,operation:selected,...(reasons ? {reasonCode:get('reason')} : {}),...(comment ? {comment} : {})}));
  }
  return <div className="team-panel">
    {actions.includes('APPROVE') && <p>Only a team lead or delegated reviewer who has never been assigned this task may review it. EPMS verifies access when you submit.</p>}
    {([['APPROVE','RETURN'],['HOLD','RESUME','CANCEL'],['ADD','REMOVE'],['RECOVER']] as Operation[][]).map(group =>
      group.some(a=>actions.includes(a)) && <div className="task-actions" key={group[0]}>{group.filter(a=>actions.includes(a)).map(action =>
        <Button key={action} style={tone(action)} disabled={busy} onClick={()=>{warn('');resetPage(0);choose(action);}}>{titles[action]}</Button>)}</div>)}
    {selected && <form noValidate key={selected} className="team-panel" onSubmit={e => { e.preventDefault(); submit(new FormData(e.currentTarget)); }}>
      <h4>{titles[selected]}</h4>
      {selected === 'CANCEL' && <Status warning>Cancelling this task removes it from the active task board. Its details and history will remain available through the Cancelled task filter. This action cannot be undone.</Status>}
      {people && <div className="field"><label htmlFor="workflow-person">Team Member</label>

        <select id="workflow-person" name="target" required defaultValue=""><option value="">Choose a team member</option>
          {members.map(m => <option key={m.userId} value={m.userId}>{m.displayName}</option>)}
        </select></div>}
      {dependency && <div className="field"><label htmlFor="workflow-task">Prerequisite Task</label>
        <select key={page} id="workflow-task" name="target" required defaultValue=""><option value="">Choose a prerequisite</option>
          {choices.map(t => <option key={t.task_id} value={t.task_id}>{t.title}{t.team_name && ' — '+t.team_name}</option>)}</select>
        {lookupError && <Status error>Could not load prerequisite options.</Status>}
        <div className="team-section-nav">{page>0 && <Button onClick={() => resetPage(page-25)}>Previous Options</Button>}
          {more && <Button onClick={() => resetPage(page+25)}>More Options</Button>}</div></div>}
      {reasons && <div className="field"><label htmlFor="workflow-reason">Reason</label>
        <select id="workflow-reason" name="reason" required defaultValue=""><option value="">Choose a reason</option>
          {['ADMINISTRATIVE_DECISION','RESOURCE_UNAVAILABLE',selected === 'HOLD' ? 'SECURITY_RESTRICTION' : 'SCOPE_CHANGE','OTHER'].map(r =>
            <option key={r} value={r}>{label(r)}</option>)}</select></div>}
      {selected !== 'ADD' && <div className="field"><label htmlFor="workflow-comment">{required ? 'Explanation' : 'Comment (optional)'}</label>
        <textarea id="workflow-comment" name="comment" maxLength={2000} required={required} rows={3}
          onInput={e => e.currentTarget.setCustomValidity(required && !e.currentTarget.value.trim() ? 'Enter an explanation.' : '')}/></div>}
      {issue && <Status error>{issue}</Status>}
      <div className="task-actions"><Button style={tone(selected)} type="submit" pending={busy} intent={selected === 'CANCEL' ? 'danger' : 'primary'}>Confirm {titles[selected]}</Button>
        <Button style={tone('CLOSE')} intent="secondary" disabled={busy} onClick={() => choose(undefined)}>Close Action</Button></div>
    </form>}
  </div>;
}
