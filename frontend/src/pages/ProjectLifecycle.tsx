import { useEffect, useId, useState } from 'react';
import type { FormEvent } from 'react';
import { ApiError } from '../api/client';
import { lifecycleApi } from '../api/projectLifecycle';
import type { Event, ExternalEvidence, History, Workspace } from '../api/projectLifecycle';
import { eventVersion, workflowActions } from '../api/projectLifecycleActions';
import type { Action, Group } from '../api/projectLifecycleActions';
import { projectStatusLabel } from '../api/projects';
import { Button, Field, Status } from '../components/ui';

const groups: Group[] = ['Lifecycle','Interim Reviews','Final Reviews','Returned Corrections','Delivery and Closeout','Blockers'];

function message(error: unknown) {
  if (error instanceof ApiError) {
    if ([401,403,404].includes(error.status)) return 'Project workflow is unavailable within your current authorization. Reload project.';
    if (error.status===409) return 'The project changed or the requested transition is not currently permitted. Reload project before trying again.';
    if (error.status===400) return 'The submitted information was not accepted. Reload project and review the requirements.';
  }
  return 'Unable to confirm the project operation. Reload project before retrying.';
}
function HistoryView({ history, title }: { history: History | null | undefined; title: string }) {
  const events=history?.events ?? [];
  return <details><summary>{title} ({events.length})</summary>
    {events.length ? <ol className="team-directory">{events.map((event,index)=><li key={event.event_id ?? index}>
      <div><strong>{projectStatusLabel(event.operation_code ?? event.operation ?? 'Event')}</strong>
        {event.state_code && <p>{projectStatusLabel(event.state_code)}</p>}
        {event.category && <p>{projectStatusLabel(event.category)} · {projectStatusLabel(event.severity ?? '')}</p>}
        {(event.reason || event.comment) && <p>{event.reason ?? event.comment}</p>}
        {event.findings && <p>Findings: {event.findings}</p>}
        {event.recommendations && <p>Recommendations: {event.recommendations}</p>}
        {event.required_correction && <p>Required correction: {event.required_correction}</p>}
        {event.criteria && <p>Resolution criteria: {event.criteria}</p>}
        {event.evidence && <p>Evidence: {event.evidence}</p>}
        <EventTime event={event}/>
      </div>
    </li>)}</ol> : <Status>No recorded events.</Status>}
  </details>;
}
function EventTime({event}: {event: Event}) {
  const timestamp=event.occurred_at ?? event.occurredAt;
  const date=timestamp ? new Date(timestamp) : null;
  return <small>Project revision {eventVersion(event)}{date && !Number.isNaN(date.valueOf()) ? ' · '+date.toLocaleString() : ''}</small>;
}
function Histories({data,group}: {data: Workspace;group:Group}) {
  switch(group) {
    case 'Lifecycle': return data.requests && <HistoryView title="Lifecycle request history" history={data.requests}/>;
    case 'Interim Reviews': return <>{data.interim.map((r,index)=><div key={r.id}>
      {r.history && <HistoryView title={'Interim review '+(index+1)} history={r.history}/>}
      {r.followup && <HistoryView title={'Follow-up history '+(index+1)} history={r.followup}/>}
    </div>)}</>;
    case 'Final Reviews': return <>{data.finalReviews.map((r,index)=><HistoryView key={r.id} title={'Final review '+(index+1)} history={r.history}/>)}</>;
    case 'Returned Corrections': return <>{data.returned.map((r,index)=><HistoryView key={r.id} title={'Returned assessment '+(index+1)} history={r.history}/>)}</>;
    case 'Delivery and Closeout': return data.delivery && <><HistoryView title="Delivery and closeout history" history={data.delivery}/>
      <h3>Acceptance Criteria</h3><ul>{data.delivery.criteria.items.map(c=><li key={c.criterionId}>{c.title} · {projectStatusLabel(c.agreementStatus)}</li>)}</ul></>;
    case 'Blockers': return data.blockers && <HistoryView title="Blocker history" history={data.blockers}/>;
  }
}
function CommandForm({action,submit,disabled}: {action:Action;submit:(body:Record<string,unknown>)=>void;disabled:boolean}) {
  const prefix=useId();
  const [confirmed,setConfirmed]=useState(false);
  function onSubmit(event:FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (disabled || (action.confirmation && !confirmed)) return;
    const form=new FormData(event.currentTarget);
    const body={...action.body};
    for (const field of action.fields) {
      if (field.boolean) body[field.key]=form.get(field.key)==='true';
      else if (field.multiple) body[field.key]=form.getAll(field.key).map(String);
      else {
        const value=String(form.get(field.key)??'').trim();
        if (!value) return;
        body[field.key]=value;
      }
    }
    submit(body);
  }
  return <form className="team-panel" onSubmit={onSubmit}>
    <h3>{action.title}</h3>
    {action.fields.map(field=>{
      const id=prefix+field.key;
      if (field.options || field.boolean) return <div className="field" key={field.key}>
        <label htmlFor={id}>{field.label}</label>
        <select id={id} name={field.key} required multiple={field.multiple} disabled={disabled} defaultValue={field.multiple?[]:''}>
          {!field.multiple && <option value="">Select an option</option>}
          {(field.options??[{id:'true',name:'Yes'},{id:'false',name:'No'}]).map(o=><option key={o.id} value={o.id}>{o.name}</option>)}
        </select>
      </div>;
      return <Field key={field.key} id={id} name={field.key} label={field.label} required maxLength={field.max} disabled={disabled}/>;
    })}
    {action.confirmation && <div className="field"><label><input type="checkbox" checked={confirmed} onChange={e=>setConfirmed(e.target.checked)} disabled={disabled}/> Confirm This Decision</label></div>}
    <Button type="submit" disabled={disabled||(action.confirmation&&!confirmed)}>Submit Decision</Button>
  </form>;
}
function EvidenceDecision({id,action,submit,disabled}: {id:string;action:Action;submit:(body:Record<string,unknown>)=>void;disabled:boolean}) {
  const [result,setResult]=useState<{data?:ExternalEvidence;error?:string}>({});
  const evidenceId=action.evidence?.id;
  const criterion=action.evidence?.criterion;
  const before=action.evidence?.before;
  useEffect(()=>{
    if (!evidenceId || !criterion || !before) return;
    const controller=new AbortController();
    void lifecycleApi.evidence(id,criterion,before,controller.signal).then(page=>{
      if (controller.signal.aborted) return;
      const current=page.items.find(item=>item.evidenceId===evidenceId && item.reviewStatus==='PENDING');
      setResult(current?{data:current}:{error:'The external evidence is unavailable or no longer pending.'});
    }).catch(cause=>{if (!controller.signal.aborted) setResult({error:message(cause)});});
    return ()=>controller.abort();
  },[id,evidenceId,criterion,before]);
  if (result.error) return <Status error>{result.error}</Status>;
  if (!result.data) return <Status>Loading confidential evidence…</Status>;
  return <><dl className="project-dates"><dt>External recipient</dt><dd>{result.data.externalRecipient}</dd><dt>Evidence reference</dt><dd>{result.data.evidenceReference}</dd></dl>
    <CommandForm action={action} submit={submit} disabled={disabled}/></>;
}
export function ProjectLifecycle({id,reload}: {id:string;reload:()=>void}) {
  const [state,setState]=useState<{data?:Workspace;error?:string}>({});
  const [group,setGroup]=useState<Group>('Lifecycle');
  const [selected,setSelected]=useState('');
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState('');
  const [blocked,setBlocked]=useState(false);
  useEffect(()=>{
    const controller=new AbortController();
    void lifecycleApi.workspace(id,controller.signal).then(data=>{
      if (!controller.signal.aborted) setState({data});
    }).catch(cause=>{
      if (!controller.signal.aborted) setState({error:message(cause)});
    });
    return ()=>controller.abort();
  },[id]);
  const data=state.data;
  if (state.error) return <Status error>{state.error}</Status>;
  if (!data) return <Status>Loading project workflow…</Status>;
  if (blocked) return <><Status error>{error || 'Project operation submitted. Reload to verify the new state.'}</Status><Button onClick={reload}>Reload Workflow</Button></>;
  const actions=workflowActions(data).filter(action=>action.group===group);
  const action=actions.find((_,index)=>String(index)===selected);
  async function submit(body:Record<string,unknown>) {
    if (!data || !action || busy || blocked) return;
    setBusy(true);
    try {
      await lifecycleApi.command(id,action.path,{...body,version:data.version});
      setBlocked(true);
      reload();
    } catch(cause) {
      setError(message(cause));
      setBlocked(true);
    } finally { setBusy(false); }
  }
  return <section className="panel team-panel"><h2>Project Workflow</h2>
    <div className="team-section-nav" role="group" aria-label="Workflow sections">{groups.map(item=><Button key={item} intent={group===item?'primary':'secondary'} disabled={busy} onClick={()=>{setGroup(item);setSelected('');}}>{item}</Button>)}</div>
    <h3>{group}</h3>
    <Histories data={data} group={group}/>
    {actions.length ? <>
      <div className="field"><label htmlFor="workflow-action">Available Action</label><select id="workflow-action" value={selected} disabled={busy} onChange={e=>setSelected(e.target.value)}>
        <option value="">Select an action</option>{actions.map((a,index)=><option key={index} value={index}>{a.title}</option>)}
      </select></div>
      {action && (action.evidence ? <EvidenceDecision key={group+selected} id={id} action={action} disabled={busy} submit={body=>void submit(body)}/> : <CommandForm key={group+selected} action={action} disabled={busy} submit={body=>void submit(body)}/>)}
      {busy && <Status>Submitting project decision…</Status>}
    </> : <Status>No authorized actions for this section and current project stage.</Status>}
  </section>;
}
