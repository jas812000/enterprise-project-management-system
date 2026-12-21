import { useEffect, useId, useRef, useState } from 'react';
import type { FormEvent, ReactNode } from 'react';
import { useNavigate } from 'react-router';
import { ApiError } from '../api/client';
import { projectsApi, projectStatusLabel, validProjectId } from '../api/projects';
import type { ProjectDescription } from '../api/projects';
import { setupApi } from '../api/projectSetup';
import type { Candidate, CandidateKind, Criterion, DraftFields, ScheduleItem, SetupContext } from '../api/projectSetup';
import { AllocatedTeams, ProjectStatusBadge } from './ProjectPresentation';
import { Button, Field, Status } from '../components/ui';

type Mutation = (action: () => Promise<unknown>, after?: () => void) => Promise<void>;
function problem(cause: unknown) {
  return cause instanceof ApiError && cause.status === 409 ? 'The project changed. Reload and review current information before trying again.'
    : 'The operation could not be confirmed. Reload and review current information before trying again.';
}
function duplicateName(cause:unknown) {
  return cause instanceof ApiError && cause.status===409 && typeof cause.problem==='object' &&
    cause.problem!==null && 'code' in cause.problem && cause.problem.code==='PROJECT_NAME_EXISTS';
}
function useCommand(reload: () => void, allowNameRetry = false) {
  const lock = useRef(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [retryName, setRetryName] = useState(false);
  const execute: Mutation = async (action, after) => {
    if (lock.current) return;
    lock.current = true;
    setBusy(true); setError(''); setRetryName(false);
    try { await action(); (after ?? reload)(); }
    catch (cause) {
      if (allowNameRetry && duplicateName(cause)) {
        setError('A project with this name already exists. Choose a different Project Name.');
        setRetryName(true); lock.current = false;
      } else setError(problem(cause));
      setBusy(false);
    }
  };
  return { execute, disabled: busy || (!!error && !retryName), busy, error };
}
function Loaded<T>({ read, children }: { read: (signal: AbortSignal) => Promise<T>; children: (data: T) => ReactNode }) {
  const [state, setState] = useState<{ value: T } | { error: true } | null>(null);
  const [load] = useState(() => read);
  useEffect(() => {
    const controller = new AbortController();
    void load(controller.signal).then(value => { if (!controller.signal.aborted) setState({ value }); })
      .catch(() => { if (!controller.signal.aborted) setState({ error: true }); });
    return () => controller.abort();
  }, [load]);
  if (!state) return <Status>Loading project setup…</Status>;
  if ('error' in state) return <Status error>Project setup information is unavailable. Reload to try again.</Status>;
  return <>{children(state.value)}</>;
}
function DraftForm({ initial, label, submit, disabled }: { initial?: DraftFields; label: string; submit: (fields: DraftFields) => void; disabled: boolean }) {
  const uid = useId();
  const [name, setName] = useState(initial?.name ?? '');
  const [description, setDescription] = useState(initial?.description ?? '');
  const [start, setStart] = useState(initial?.startDate ?? '');
  const [end, setEnd] = useState(initial?.endDate ?? '');
  const [errors, setErrors] = useState<string[]>([]);
  function save(event: FormEvent) {
    event.preventDefault();
    const problems: string[] = [];
    if (!name.trim()) problems.push('Enter a Project Name.');
    if (!description.trim()) problems.push('Enter a Description.');
    if (start && end && start > end) problems.push('End Date must be on or after Start Date.');
    setErrors(problems);
    if (problems.length) return;
    submit({ name: name.trim(), description: description.trim() || null, startDate: start || null, endDate: end || null });
  }
  return <form noValidate onSubmit={save}><fieldset disabled={disabled}>
    <Field id={uid+'-name'} label="Project Name" required maxLength={200} value={name} onChange={e => setName(e.target.value)} />
    <div className="field"><label htmlFor={uid+'-description'}>Description</label><textarea className="project-description-input" id={uid+'-description'} required rows={4} maxLength={10000} value={description} onChange={e => setDescription(e.target.value)} /></div>
    <Field id={uid+'-start'} label="Start Date" type="date" value={start} onChange={e => setStart(e.target.value)} />
    <Field id={uid+'-end'} label="End Date" type="date" value={end} onChange={e => setEnd(e.target.value)} />
    {errors.length > 0 && <Status error>{errors.map(error => <span className="project-error-line" key={error}>{error}</span>)}</Status>}<div><Button type="submit">{label}</Button></div>
  </fieldset></form>;
}
export function CreateProject({ close }: { close: () => void }) {
  const navigate = useNavigate();
  const command = useCommand(close, true);
  return <section className="panel"><h2>Create New Project</h2>
    <DraftForm label="Create Draft" disabled={command.disabled} submit={fields => void command.execute(async () => {
      const result = await setupApi.create(fields);
      if (!validProjectId(result.projectId)) throw new Error('Invalid project identity');
      void navigate('/projects/'+encodeURIComponent(result.projectId));
    }, () => undefined)} />
    {command.error && <Status error>{command.error}</Status>}
    <Button intent="secondary" disabled={command.busy} onClick={close}>Close Creation Form</Button>
  </section>;
}
function ReasonForm({ label, action, disabled }: { label: string; action: (reason: string) => void; disabled: boolean }) {
  const uid = useId();
  const [reason, setReason] = useState('');
  return <form onSubmit={e => { e.preventDefault(); if (reason.trim()) action(reason.trim()); }}><fieldset disabled={disabled}>
    <Field id={uid} label="Reason" required maxLength={500} value={reason} onChange={e => setReason(e.target.value)} />
    <Button type="submit" intent={label.includes('Archive') || label.includes('Remove') ? 'danger' : 'primary'} disabled={!reason.trim()}>{label}</Button>
  </fieldset></form>;
}
function CandidateForm({ id, kind, label, disabled, apply }: { id: string; kind: CandidateKind; label: string; disabled: boolean; apply: (target: Candidate, reason: string) => void }) {
  const uid = useId();
  const [query, setQuery] = useState('');
  const [search, setSearch] = useState('');
  const [offset, setOffset] = useState(0);
  const [revision, setRevision] = useState(0);
  const [selected, setSelected] = useState<Candidate | null>(null);
  function page(next: number) { setSelected(null); setOffset(next); }
  return <section className="panel"><h3>{label}</h3>
    <form onSubmit={e => { e.preventDefault(); setSearch(query.trim()); page(0); setRevision(n => n+1); }}>
      <Field id={uid} label="Search Candidates" maxLength={200} value={query} onChange={e => setQuery(e.target.value)} disabled={disabled} />
      <Button type="submit" disabled={disabled}>Search Candidates</Button>
    </form>
    <Loaded key={`${offset}-${revision}`} read={signal => setupApi.candidates(id,kind,search,offset,signal)}>{data => <>
      {data.items.length ? <div className="field"><label htmlFor={uid+'-candidate'}>Candidate</label><select id={uid+'-candidate'} disabled={disabled} value={selected?.id ?? ''} onChange={e => setSelected(data.items.find(item => item.id===e.target.value) ?? null)}><option value="">Select Candidate</option>{data.items.map(item => <option key={item.id} value={item.id}>{item.name}{kind==='ASSISTANT' && item.assigned ? ' (assigned)' : ''}</option>)}</select></div> : <Status>No eligible candidates on this page.</Status>}
      <div className="team-pagination"><Button intent="secondary" disabled={!offset || disabled} onClick={() => page(offset-20)}>Previous Candidates</Button><span>{data.total} matching candidates</span><Button intent="secondary" disabled={offset+20>=data.total || offset>=10000 || disabled} onClick={() => page(offset+20)}>Next Candidates</Button></div>
    </>}</Loaded>
    {selected && <ReasonForm key={selected.id} label={kind==='ASSISTANT' ? (selected.assigned ? 'Revoke Assistant Access' : 'Assign Assistant') : label} disabled={disabled} action={reason => apply(selected,reason)} />}
  </section>;
}
function Relationships({ id, context, mutate, disabled }: { id: string; context: SetupContext; mutate: Mutation; disabled: boolean }) {
  const version = context.version;
  return <><h3>Current Appointments and Allocations</h3>{(context.canAppointPm||context.canManage||context.canAllocatePad)&&<p className="project-indented"><strong>Project Manager:</strong> {context.pmName ?? 'Not appointed'}</p>}{(context.canAppointPad||context.canManage||context.canAllocatePad)&&<p className="project-indented"><strong>PAD Manager:</strong> {context.padName ?? 'Not appointed'}</p>}
    {context.canManage && <p className="project-indented"><strong>Acceptance Recipient:</strong> {context.recipientName ?? 'Not Designated'}</p>}
    <AllocatedTeams teams={context.teams} />
    {context.canAppointPm && <CandidateForm id={id} kind="PM" label={context.pmId ? 'Replace Project Manager' : 'Appoint Project Manager'} disabled={disabled} apply={(target,reason) => void mutate(() => setupApi.relationship(id, '/appointments/project-manager'+(context.pmId ? '/replace' : ''),version,target.id,reason))} />}
    {context.canAppointPad && <CandidateForm id={id} kind="PAD" label={context.padAssignmentId ? 'Replace PAD Manager' : 'Appoint PAD Manager'} disabled={disabled} apply={(target,reason) => void mutate(() => setupApi.relationship(id,'/appointments/pad-manager'+(context.padAssignmentId ? '/replace' : ''),version,target.id,reason,context.padAssignmentId ?? undefined))} />}
    {(context.canAllocateDevelopment || context.canAllocatePad) && <><p>Choose an eligible team in Allocate Team, enter a reason, and confirm the allocation.</p><CandidateForm id={id} kind="TEAM" label="Allocate Team" disabled={disabled} apply={(target,reason) => void mutate(() => setupApi.relationship(id,'/team-allocations',version,target.id,reason))} /></>}
    {context.canManage && <><CandidateForm id={id} kind="RECIPIENT" label="Designate Acceptance Recipient" disabled={disabled} apply={(target,reason) => void mutate(() => setupApi.recipient(id,version,target.id,reason))} />
      <CandidateForm id={id} kind="ASSISTANT" label="Project Management Assistants" disabled={disabled} apply={(target,reason) => void mutate(() => setupApi.assistantAssignment(id,target.id,!target.assigned,reason))} /></>}
  </>;
}
function ScheduleForm({ item, save, disabled }: { item?: ScheduleItem; save: (item: Omit<ScheduleItem,'itemId'> & {itemId: string | null}) => void; disabled: boolean }) {
  const uid=useId();
  const [kind,setKind]=useState<ScheduleItem['kind']>(item?.kind ?? 'OBJECTIVE');
  const [title,setTitle]=useState(item?.title ?? '');
  const [desc,setDesc]=useState(item?.description ?? '');
  const [due,setDue]=useState(item?.dueDate ?? '');
  const [completed,setCompleted]=useState(item?.completed ?? false);
  return <form onSubmit={e => { e.preventDefault(); if(title.trim()) save({itemId:item?.itemId ?? null,kind,title:title.trim(),description:desc.trim()||null,dueDate:kind==='OBJECTIVE'?null:due||null,completed:kind==='MILESTONE' && completed}); }}><fieldset disabled={disabled}>
    <label htmlFor={uid+'-kind'}>Item Type</label><select id={uid+'-kind'} value={kind} disabled={!!item} onChange={e=>setKind(e.target.value as ScheduleItem['kind'])}><option value="OBJECTIVE">Objective</option><option value="MILESTONE">Milestone</option></select>
    <Field id={uid+'-title'} label="Title" value={title} required maxLength={200} onChange={e=>setTitle(e.target.value)} />
    <div className="field"><label htmlFor={uid+'-desc'}>Description</label><textarea id={uid+'-desc'} maxLength={10000} value={desc} onChange={e=>setDesc(e.target.value)} /></div>
    {kind==='MILESTONE' && <><Field id={uid+'-due'} label="Due Date" type="date" value={due} onChange={e=>setDue(e.target.value)} /><label><input type="checkbox" checked={completed} onChange={e=>setCompleted(e.target.checked)} />Completed</label></>}
    <div><Button type="submit" disabled={!title.trim()}>{item?'Save Schedule Item':'Add Schedule Item'}</Button></div>
  </fieldset></form>;
}
function Schedule({ id, context, mutate, disabled }: { id: string; context: SetupContext; mutate: Mutation; disabled: boolean }) {
  const [selection, setSelection] = useState<{id:string; mode:'edit'|'remove'} | null>(null);
  const [adding, setAdding] = useState(false);
  return <Loaded read={signal=>setupApi.schedule(id,signal)}>{data=><>
    <h3>Objectives and Milestones</h3>
    {data.items.map(item=><section className="panel" key={item.itemId}><h4>{item.title}</h4>
      <dl className="project-dates"><dt>Item Type</dt><dd>{projectStatusLabel(item.kind)}</dd>{item.kind==='MILESTONE'&&<><dt>Due Date</dt><dd>{item.dueDate ?? 'Not Scheduled'}</dd><dt>Status</dt><dd>{item.completed?'Completed':'Pending'}</dd></>}</dl>
      <h5>Description</h5><p className="project-description">{item.description || 'No Description Provided.'}</p>
      {context.canEdit && <>
        <div className="team-section-nav"><Button intent="secondary" disabled={disabled} onClick={()=>{setAdding(false);setSelection({id:item.itemId,mode:'edit'});}}>Edit</Button><Button intent="danger" disabled={disabled} onClick={()=>{setAdding(false);setSelection({id:item.itemId,mode:'remove'});}}>Remove</Button></div>
        {selection?.id===item.itemId && <>{selection.mode==='edit'?<ScheduleForm item={item} disabled={disabled} save={fields=>void mutate(()=>setupApi.saveSchedule(id,data.version,fields))}/>:<ReasonForm label="Remove Schedule Item" disabled={disabled} action={reason=>void mutate(()=>setupApi.removeSchedule(id,data.version,item.itemId,reason))}/>}<Button intent="secondary" disabled={disabled} onClick={()=>setSelection(null)}>Cancel</Button></>}
      </>}
    </section>)}
    {context.canEdit && <><Button disabled={disabled} onClick={()=>{setSelection(null);setAdding(true);}}>Add Objective or Milestone</Button>{adding&&<section className="panel"><h4>New Objective or Milestone</h4><ScheduleForm disabled={disabled} save={fields=>void mutate(()=>setupApi.saveSchedule(id,data.version,fields))}/><Button intent="secondary" disabled={disabled} onClick={()=>setAdding(false)}>Cancel</Button></section>}</>}
  </>}</Loaded>;
}
function CriterionForm({ item, disabled, save }: { item?: Criterion; disabled:boolean; save:(value:{criterionId:string|null;title:string;measurement:string;evidenceRequirement:string})=>void }) {
  const uid=useId(); const [title,setTitle]=useState(item?.title??''); const [measurement,setMeasurement]=useState(item?.measurement??''); const [evidence,setEvidence]=useState(item?.evidenceRequirement??'');
  return <form onSubmit={e=>{e.preventDefault();if(title.trim()&&measurement.trim()&&evidence.trim())save({criterionId:item?.criterionId??null,title:title.trim(),measurement:measurement.trim(),evidenceRequirement:evidence.trim()});}}><fieldset disabled={disabled}>
    <Field id={uid+'-title'} label="Criterion Title" required maxLength={200} value={title} onChange={e=>setTitle(e.target.value)} />
    <div className="field"><label htmlFor={uid+'-measure'}>Measurement</label><textarea id={uid+'-measure'} required maxLength={10000} value={measurement} onChange={e=>setMeasurement(e.target.value)} /></div>
    <div className="field"><label htmlFor={uid+'-evidence'}>Evidence Requirement</label><textarea id={uid+'-evidence'} required maxLength={10000} value={evidence} onChange={e=>setEvidence(e.target.value)} /></div>
    <div><Button type="submit" disabled={!title.trim()||!measurement.trim()||!evidence.trim()}>{item?'Save Criterion':'Add Criterion'}</Button></div>
  </fieldset></form>;
}
function DecisionForm({ label, disabled, decide, allowApprove = true }: { label:string; disabled:boolean; allowApprove?:boolean; decide:(approved:boolean,reason:string)=>void }) {
  const uid=useId();
  const [decision,setDecision]=useState('');
  const [reason,setReason]=useState('');
  return <form onSubmit={e=>{e.preventDefault();if(decision&&reason.trim())decide(decision==='approve',reason.trim());}}><fieldset disabled={disabled}>
    <label htmlFor={uid+'-decision'}>{label}</label><select id={uid+'-decision'} value={decision} onChange={e=>setDecision(e.target.value)} required><option value="">Choose decision</option><option value="approve" disabled={!allowApprove}>Approve</option><option value="reject">Reject</option></select>
    <Field id={uid+'-reason'} label="Decision Reason" required maxLength={500} value={reason} onChange={e=>setReason(e.target.value)} />
    <div><Button type="submit" disabled={!decision||!reason.trim()}>Submit Decision</Button></div>
  </fieldset></form>;
}
function Criteria({id,context,mutate,disabled}:{id:string;context:SetupContext;mutate:Mutation;disabled:boolean}) {
  const [selection,setSelection]=useState<{id:string;mode:'edit'|'remove'}|null>(null);
  const [adding,setAdding]=useState(false);
  return <Loaded read={signal=>setupApi.criteria(id,signal)}>{data=><>
    <h3>Acceptance Criteria</h3><p>Acceptance Recipient: {context.recipientName ? context.recipientName+' — ' : ''}{data.recipientEligible?'Eligible':data.recipientUserId?'No Longer Eligible':'Not Designated'}</p>
    {data.items.map(item=><section className="panel" key={item.criterionId}><h4>{item.title}</h4><h4 className="project-detail-label">Measurement</h4><p className="project-description">{item.measurement}</p><h4 className="project-detail-label">Evidence Requirement</h4><p className="project-description">{item.evidenceRequirement}</p><div className="project-decision-status"><p><strong>Agreement:</strong> <ProjectStatusBadge value={item.agreementStatus}/></p><p><strong>Verification:</strong> <ProjectStatusBadge value={item.verificationStatus}/></p></div>
      {context.canEdit&&<>
        <div className="team-section-nav"><Button intent="secondary" disabled={disabled} onClick={()=>{setAdding(false);setSelection({id:item.criterionId,mode:'edit'});}}>Edit</Button><Button intent="danger" disabled={disabled} onClick={()=>{setAdding(false);setSelection({id:item.criterionId,mode:'remove'});}}>Remove</Button></div>
        {selection?.id===item.criterionId&&<>{selection.mode==='edit'?<CriterionForm item={item} disabled={disabled} save={fields=>void mutate(()=>setupApi.saveCriterion(id,data.version,fields))}/>:<><p>Withdraw this criterion from active requirements. Its recorded decisions will be retained.</p><ReasonForm label="Remove Criterion" disabled={disabled} action={reason=>void mutate(()=>setupApi.removeCriterion(id,data.version,item.criterionId,reason))}/></>}<Button intent="secondary" disabled={disabled} onClick={()=>setSelection(null)}>Cancel</Button></>}
      </>}
      {context.canAgree&&item.agreementStatus!=='AGREED'&&<DecisionForm label="Recipient Agreement" disabled={disabled} decide={(approved,reason)=>void mutate(()=>setupApi.decideCriterion(id,data.version,item,'agreement',approved,reason))}/>}
      {context.canVerify&&item.verificationStatus!=='VERIFIED'&&<DecisionForm label="Delivery Verification" disabled={disabled} decide={(approved,reason)=>void mutate(()=>setupApi.decideCriterion(id,data.version,item,'verification',approved,reason))}/>}
    </section>)}
    {context.canEdit&&<><Button disabled={disabled} onClick={()=>{setSelection(null);setAdding(true);}}>New Acceptance Criterion</Button>{adding&&<section className="panel"><h4>New Acceptance Criterion</h4><CriterionForm disabled={disabled} save={fields=>void mutate(()=>setupApi.saveCriterion(id,data.version,fields))}/><Button intent="secondary" disabled={disabled} onClick={()=>setAdding(false)}>Cancel</Button></section>}</>}
  </>}</Loaded>;
}
function Proposals({id,context,mutate,disabled}:{id:string;context:SetupContext;mutate:Mutation;disabled:boolean}) {
  return <Loaded read={signal=>setupApi.proposals(id,signal)}>{items=><><h3>Assistant Proposals</h3>
    {!items.length&&<Status>No proposals.</Status>}
    {items.map(item=><section className="panel" key={item.proposal_id}><h4>{item.name}</h4><p className="project-description">{item.description}</p><p>{item.start_date??'No start date'} – {item.end_date??'No end date'}</p><p>{item.decision ? (item.decision.approved?'Approved':'Rejected')+' — '+item.decision.reason : item.base_version===context.version?'Pending decision':'Draft version has changed; do not approve without a new proposal.'}</p>
      {!item.decision&&context.canManage&&<DecisionForm label="Proposal Decision" allowApprove={item.base_version===context.version} disabled={disabled} decide={(approved,reason)=>void mutate(()=>setupApi.decideProposal(id,item.proposal_id,approved,reason))}/>}</section>)}
  </>}</Loaded>;
}
function Ready({id,context,mutate,disabled}:{id:string;context:SetupContext;mutate:Mutation;disabled:boolean}) {
  const [confirmed,setConfirmed]=useState(false);
  return <Loaded read={signal=>setupApi.readiness(id,signal)}>{data=><><h3>Readiness and Finalization</h3><div className="project-indented"><Status success={data.ready} warning={!data.ready}>{data.ready?'Ready for finalization':'Setup is not complete'}</Status></div>
    <h4>Blocking Requirements</h4><ul>{data.blockers.map(item=><li key={item}>{projectStatusLabel(item)}</li>)}</ul><h4>Warnings</h4><ul>{data.warnings.map(item=><li key={item}>{projectStatusLabel(item)}</li>)}</ul>
    {context.canManage&&data.ready&&<><label><input type="checkbox" checked={confirmed} onChange={e=>setConfirmed(e.target.checked)} disabled={disabled}/>Confirm publication to Planned status</label><div><Button disabled={!confirmed||disabled} onClick={()=>void mutate(()=>setupApi.finalize(id,data.version))}>Finalize Project</Button></div></>}
  </>}</Loaded>;
}
function DraftPanel({draft,canEdit,disabled,save,archive}:{draft:ProjectDescription;canEdit:boolean;disabled:boolean;save:(fields:DraftFields)=>void;archive:(reason:string)=>void}) {
  const [mode,setMode]=useState<'view'|'edit'|'archive'>('view');
  return <section className="panel"><h3>Project Draft</h3>
    <dl className="project-dates"><dt>Project Name</dt><dd>{draft.name}</dd><dt>Start Date</dt><dd>{draft.startDate??'Not Scheduled'}</dd><dt>End Date</dt><dd>{draft.endDate??'Not Scheduled'}</dd></dl>
    <h4 className="project-detail-label">Description</h4><p className="project-description">{draft.description||'No Description Provided.'}</p>
    {canEdit&&<><div className="team-section-nav"><Button intent="secondary" disabled={disabled} onClick={()=>setMode('edit')}>Edit Draft</Button><Button intent="danger" disabled={disabled} onClick={()=>setMode('archive')}>Archive Draft</Button></div>
      {mode==='edit'&&<DraftForm initial={draft} disabled={disabled} label="Save Draft" submit={save}/>}
      {mode==='archive'&&<ReasonForm label="Confirm Archive Draft" disabled={disabled} action={archive}/>}
      {mode!=='view'&&<Button intent="secondary" disabled={disabled} onClick={()=>setMode('view')}>Cancel</Button>}
    </>}
  </section>;
}
function SetupContent({id,context,reload,direct=false}:{id:string;context:SetupContext;reload:()=>void;direct?:boolean}) {
  const navigate=useNavigate(); const command=useCommand(reload);
  const tabs=[...(context.canRead?['Draft','Schedule','Readiness']:[]),...(context.canAppointPm||context.canAppointPad||context.canAllocateDevelopment||context.canAllocatePad||context.canManage?['Relationships']:[]),...(context.canRead||context.canAgree||context.canVerify?['Acceptance']:[]),...(context.canReviewProposals?['Assistant Proposals']:[])];
  const [tab,setTab]=useState(direct?'':tabs[0]??'');
  const props={id,context,mutate:command.execute,disabled:command.disabled};
  if (!tabs.length) return null;
  return <section className="panel team-panel" aria-label="Project setup controls"><h2>Project Details</h2><div className="team-section-nav" role="group" aria-label="Setup sections">{tabs.map(name=><Button key={name} intent={tab===name?'primary':'secondary'} aria-pressed={tab===name} disabled={command.disabled} onClick={()=>setTab(name)}>{name}</Button>)}</div>
    {command.error&&<><Status error>{command.error}</Status><Button intent="secondary" onClick={reload}>Reload Setup</Button></>}
    {tab==='Draft'&&context.canRead&&<Loaded read={signal=>projectsApi.draft(id,signal)}>{draft=><DraftPanel draft={draft} canEdit={context.canEdit} disabled={command.disabled} save={fields=>void command.execute(()=>setupApi.save(id,draft.version,fields))} archive={reason=>void command.execute(()=>setupApi.archive(id,draft.version,reason),()=>void navigate('/projects'))}/>}</Loaded>}
    {tab==='Relationships'&&<Relationships {...props}/>}
    {tab==='Schedule'&&<Schedule {...props}/>}
    {tab==='Acceptance'&&<Criteria {...props}/>}
    {tab==='Readiness'&&<Ready {...props}/>}
    {tab==='Assistant Proposals'&&<Proposals {...props}/>}
  </section>;
}
export function ProjectSetup({id,reload,context,direct=false}:{id:string;reload:()=>void;context?:SetupContext;direct?:boolean}) {
  if (context) return <SetupContent id={id} context={context} reload={reload} direct={direct}/>;
  return <Loaded read={signal=>setupApi.context(id,signal)}>{context=><SetupContent id={id} context={context} reload={reload} direct={direct}/>}</Loaded>;
}
export function AssistantDraftProposal({project,reload}:{project:ProjectDescription;reload:()=>void}) {
  const [sent,setSent]=useState(false);const [open,setOpen]=useState(false);const command=useCommand(reload);
  return <section className="panel project-proposal">{sent?<Status success>Proposal submitted for Project Manager review. The draft has not been changed.</Status>:open?<><h3>Propose Draft Changes</h3><DraftForm initial={project} disabled={command.disabled} label="Submit Proposal" submit={fields=>void command.execute(()=>setupApi.propose(project.projectId,project.version,fields),()=>setSent(true))}/><Button intent="secondary" disabled={command.disabled} onClick={()=>setOpen(false)}>Cancel</Button></>:<Button onClick={()=>setOpen(true)}>Propose Draft Changes</Button>}
    {command.error&&<><Status error>{command.error}</Status><Button onClick={reload} intent="secondary">Reload Assigned Project</Button></>}
  </section>;
}
