import { useId, useState } from 'react';
import type { FormEvent } from 'react';
import { Button, Status } from '../components/ui';
import { downloadFile, supportApi } from '../api/projectSupport';
import type { Attachment } from '../api/projectSupport';
import { DecisionForm, Result, supportError, useCommand, useResource } from './ProjectSupportShared';

function RetentionPanel({attachment,reload,asOf}:{attachment:Attachment;reload:()=>void;asOf:number}) {
  const state=useResource(signal=>supportApi.retention(attachment.attachmentId,signal));
  const command=useCommand(reload);
  const [selected,setSelected]=useState('');
  return <Result state={state}>{data=>{
    const available=data.status==='PURGED'?[]:[data.held?{id:'release-hold',name:'Release retention hold'}:{id:'hold',name:'Place retention hold'},
      ...(!data.held&&data.eligibleAt&&Date.parse(data.eligibleAt)<=asOf?[{id:'purge',name:'Permanently Purge Attachment'}]:[])];
    const choice=available.find(a=>a.id===selected);
    return <><p>Retention hold: {data.held?'Active':'None'} · Eligible for purge: {data.eligibleAt?new Date(data.eligibleAt).toLocaleString():'Not eligible'}</p>
      {available.map(a=><Button key={a.id} intent="secondary" disabled={command.disabled} onClick={()=>setSelected(a.id)}>{a.name}</Button>)}
      {choice&&<DecisionForm key={choice.id} decision={{title:choice.name,path:'',body:{},confirmation:true}} disabled={command.disabled} send={body=>void command.run(()=>supportApi.retentionAction(attachment.attachmentId,choice.id,String(body.reason)))}/>}
      {command.error&&<Status error>{command.error}</Status>}</>;
  }}</Result>;
}
export function ProjectAttachments({path,canUpload,canRetain}:{path:string;canUpload:boolean;canRetain:boolean}) {
  const [revision,setRevision]=useState(0);
  return <AttachmentList key={path+revision} path={path} canUpload={canUpload} canRetain={canRetain} reload={()=>setRevision(x=>x+1)}/>;
}
function AttachmentList({path,canUpload,canRetain,reload}:{path:string;canUpload:boolean;canRetain:boolean;reload:()=>void}) {
  const state=useResource(signal=>supportApi.attachments(path,signal));
  const command=useCommand(reload);
  const [file,setFile]=useState<File|null>(null);
  const [error,setError]=useState('');
  const [retention,setRetention]=useState<{id:string;asOf:number}|null>(null);
  const [downloading,setDownloading]=useState(false);
  const id=useId();
  function upload(e:FormEvent){e.preventDefault();if(!file||command.disabled)return;
    if(file.size<1||file.size>1048576||!['application/pdf','image/png','image/jpeg','text/plain'].includes(file.type)||! /^[A-Za-z0-9][A-Za-z0-9._ -]{0,119}$/.test(file.name)||file.name.includes('..')){setError('Choose a PDF, PNG, JPEG or text file, up to 1 MiB, with a supported filename.');return;}
    setError('');void command.run(()=>supportApi.upload(path,file));}
  async function download(item:Attachment){if(item.status!=='CLEAN'||downloading||error)return;setDownloading(true);try{downloadFile(await supportApi.download(item.attachmentId),item.filename);}catch(cause){setError(supportError(cause));}finally{setDownloading(false);}}
  return <section className="team-panel"><h3>Attachments</h3><Button intent="secondary" disabled={command.busy||downloading} onClick={reload}>Refresh Attachments</Button>
    <Result state={state}>{items=><>{items.length===0?<Status>No attachments.</Status>:<ul className="team-directory">{items.map(a=><li key={a.attachmentId}><div><strong>{a.filename}</strong><p>{a.status} · {a.size.toLocaleString()} bytes</p>
      {a.status!=='CLEAN'&&<p>Download unavailable.</p>}{a.status==='CLEAN'&&<Button disabled={downloading||!!error||command.disabled} onClick={()=>void download(a)}>Download</Button>}
      {canRetain&&<Button intent="secondary" disabled={command.disabled} onClick={()=>setRetention({id:a.attachmentId,asOf:Date.now()})}>Retention Details</Button>}
      {retention?.id===a.attachmentId&&<RetentionPanel key={retention.id+retention.asOf} attachment={a} reload={reload} asOf={retention.asOf}/>}</div></li>)}</ul>}
      {canUpload&&<form className="team-panel" onSubmit={upload}><label htmlFor={id}>Attachment File</label><input id={id} type="file" required accept=".pdf,.png,.jpg,.jpeg,.txt" disabled={command.disabled} onChange={e=>setFile(e.target.files?.[0]??null)}/>
        <p>Files remain quarantined until malware scanning succeeds.</p><div><Button type="submit" disabled={!file||command.disabled}>Upload Attachment</Button></div></form>}</>}</Result>
    {(error||command.error)&&<Status error>{error||command.error}</Status>}</section>;
}
