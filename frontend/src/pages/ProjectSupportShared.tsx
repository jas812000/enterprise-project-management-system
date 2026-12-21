import { useEffect, useId, useState } from 'react';
import type { FormEvent, ReactNode } from 'react';
import { useNavigate } from 'react-router';
import { ApiError } from '../api/client';
import { Button, Status, Field } from '../components/ui';
import type { Person } from '../api/projectSupport';

export function BackToProjects() {
  const navigate = useNavigate();
  return <Button intent="secondary" onClick={() => void navigate('/projects')}>Back to Projects</Button>;
}

export function supportError(cause:unknown) {
  if (cause instanceof ApiError && [401,403,404].includes(cause.status)) return 'This information is unavailable within your current authorization.';
  if (cause instanceof ApiError && cause.status===409) return 'The project changed or the action is not currently permitted. Reload before trying again.';
  return 'Unable to confirm the requested operation. Reload before trying again.';
}
export function useResource<T>(load:(signal:AbortSignal)=>Promise<T>) {
  const [fetcher]=useState(()=>load);
  const [state,setState]=useState<{data?:T;error?:string}>({});
  useEffect(()=>{
    const controller=new AbortController();
    void fetcher(controller.signal).then(data=>{if(!controller.signal.aborted)setState({data});})
      .catch(cause=>{if(!controller.signal.aborted)setState({error:supportError(cause)});});
    return ()=>controller.abort();
  },[fetcher]);
  return state;
}
export function Result<T>({state,children}:{state:{data?:T;error?:string};children:(data:T)=>ReactNode}) {
  if(state.error)return <Status error>{state.error}</Status>;
  if(state.data===undefined)return <Status>Loading…</Status>;
  return <>{children(state.data)}</>;
}
export function useCommand(reload:()=>void) {
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState('');
  async function run(action:()=>Promise<unknown>) {
    if(busy||error)return;
    setBusy(true);
    try{await action();reload();}catch(cause){setError(supportError(cause));}
    finally{setBusy(false);}
  }
  return {busy,error,disabled:busy||!!error,run};
}
export function Pagination({offset,size,onPage}:{offset:number;size:number;onPage:(offset:number)=>void}) {
  return <div className="team-pagination"><Button intent="secondary" disabled={!offset} onClick={()=>onPage(Math.max(0,offset-20))}>Previous Page</Button><span>Page {offset/20+1}</span><Button intent="secondary" disabled={size<20||offset>=10000} onClick={()=>onPage(offset+20)}>Next Page</Button></div>;
}
export function SelectPeople({label,options,value,onChange,multiple=false,disabled=false}:{label:string;options:Person[];value:string|string[];onChange:(values:string[])=>void;multiple?:boolean;disabled?:boolean}) {
  const id=useId();
  return <div className="field"><label htmlFor={id}>{label}</label><select id={id} required multiple={multiple} disabled={disabled} value={value} onChange={e=>onChange(Array.from(e.target.selectedOptions,o=>o.value).filter(Boolean))}>
    {!multiple&&<option value="">Select…</option>}{options.map(o=><option key={o.id} value={o.id}>{o.name}</option>)}
  </select></div>;
}
export type Decision={title:string;path:string;body:Record<string,unknown>;options?:Person[];targetKey?:string;targetLabel?:string;reasonCodes?:Person[];confirmation?:boolean};
export function DecisionForm({decision,disabled,send}:{decision:Decision;disabled:boolean;send:(payload:Record<string,unknown>)=>void}) {
  const id=useId();const [reason,setReason]=useState('');const [target,setTarget]=useState('');const [code,setCode]=useState('');const [confirmed,setConfirmed]=useState(false);
  function submit(e:FormEvent){e.preventDefault();if(disabled||!reason.trim()||(decision.options&&!target)||(decision.reasonCodes&&!code)||(decision.confirmation&&!confirmed))return;
    send({...decision.body,reason:reason.trim(),...(decision.targetKey?{[decision.targetKey]:target}:{}),...(decision.reasonCodes?{reasonCode:code}:{})});}
  return <form className="team-panel" onSubmit={submit}>
    {decision.options&&<SelectPeople label={decision.targetLabel??'Candidate'} options={decision.options} value={target} onChange={v=>setTarget(v[0]??'')} disabled={disabled}/>}
    {decision.reasonCodes&&<SelectPeople label="Reason Category" options={decision.reasonCodes} value={code} onChange={v=>setCode(v[0]??'')} disabled={disabled}/>}
    <Field id={id} label="Reason" required maxLength={500} value={reason} onChange={e=>setReason(e.target.value)} disabled={disabled}/>
    {decision.confirmation&&<label><input type="checkbox" checked={confirmed} onChange={e=>setConfirmed(e.target.checked)} disabled={disabled}/> Confirm {decision.title.toLowerCase()}</label>}
    <div><Button type="submit" disabled={disabled||!!decision.confirmation&&!confirmed}>{decision.title}</Button></div>
  </form>;
}
