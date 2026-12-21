import type { Event, Option, Workspace } from './projectLifecycle';
import { projectStatusLabel as label } from './projects';

export type Group = 'Lifecycle' | 'Interim Reviews' | 'Final Reviews' | 'Returned Corrections' | 'Delivery and Closeout' | 'Blockers';
export type Input = { key: string; label: string; options?: Option[]; multiple?: boolean; max?: number; boolean?: boolean };
export type Action = { group: Group; title: string; path: string; body: Record<string, unknown>; fields: Input[]; confirmation?: boolean; evidence?: { id: string; criterion: string; before: number } };
const text = (key: string, name: string, max = 500): Input => ({ key, label: name, max });
const select = (key: string, name: string, options: Option[], multiple = false): Input => ({ key, label: name, options, multiple });
const enumOptions = (values: string[]): Option[] => values.map(id => ({ id, name: label(id) }));
const op = (event: Event) => event.operation_code ?? event.operation ?? '';
export const eventVersion = (event: Event) => event.project_version ?? event.version ?? 0;
const desc = (event: Event) => event.reason ?? event.comment ?? label(op(event));
const latest = (events: Event[], key: keyof Event) => [...new Map(events.filter(e => e[key]).map(e => [e[key], e])).values()];
const has = (events: Event[], operation: string) => events.some(event => op(event) === operation);
const evs = (history: { events: Event[] } | null | undefined) => history?.events ?? [];
const encode = encodeURIComponent;
const findings = [text('findings','Findings'), text('recommendations','Recommendations')];
export function workflowActions(w: Workspace): Action[] {
  const actions: Action[] = [];
  let group: Group = 'Lifecycle';
  function add(allowed: boolean | undefined, title: string, path: string, fields: Input[] = [], body: Record<string, unknown> = {}, confirmation = false, reason = true, evidence?: Action['evidence']) {
    if (allowed && fields.every(field => !field.options || field.options.length > 0)) {
      actions.push({ group, title, path, body, fields: [...fields,...(reason ? [text('reason','Reason')] : [])], confirmation, evidence });
    }
  }
  const stage = w.status;
  const effectiveStage = stage === 'ON_HOLD' ? w.resumeStatus : stage;
  const executing = stage === 'IN_PROGRESS';
  const reviewing = stage === 'IN_REVIEW';
  const returned = stage === 'RETURNED';
  const delivered = stage === 'DELIVERED';
  const teams = (kind: string, except?: string | null) => w.teams.filter(t => t.kind === kind && t.id !== except);
  add(w.canStart,'Start Project','/lifecycle/start');
  add(w.canHold,'Place Project on Hold','/lifecycle/hold',[select('reasonCode','Hold Reason',w.holdReasons)],{},true);
  add(w.canResume,'Resume Project','/lifecycle/resume');
  add(w.canCancel,'Cancel Project','/lifecycle/cancel',[select('reasonCode','Cancellation Reason',w.cancelReasons)],{},true);
  const requests = evs(w.requests);
  for (const type of ['HOLD','CANCEL']) {
    const pending = latest(requests,'request_id').filter(e => op(e) === 'REQUEST' && e.request_type === type);
    add(w.active && !pending.length && (type === 'HOLD' ? stage !== 'ON_HOLD' && (w.pad || w.lead) : w.pm || w.pad),
      'Request ' + label(type).toLowerCase(),'/lifecycle/requests',[select('reasonCode','Request Reason',type === 'HOLD' ? w.holdReasons : w.cancelReasons)],{ type });
    for (const e of pending) {
      const permitted = w.active && (type === 'HOLD' ? w.pm || w.admin : w.admin) && e.actor_user_id !== w.actorId;
      for (const decision of ['approve','reject']) add(permitted,label(decision)+' '+label(type).toLowerCase()+' request: '+desc(e),
        '/lifecycle/requests/'+encode(String(e.request_id))+'/'+decision,[],{},decision==='approve');
    }
  }
  group = 'Interim Reviews';
  add(w.canRequestInterim,'Request Interim Review','/interim-reviews');
  w.interim.forEach((r,index) => {
    const title = ' · Interim review '+(index+1);
    const path = '/interim-reviews/'+encode(r.id);
    add(r.canAssign,'Assign Review Team'+title,path+'/assign',[select('participationId','Review Team',teams('REVIEW',r.assignment))]);
    add(r.canComplete,'Complete Interim Review'+title,path+'/complete',findings,{},true,false);
    if (!executing || !r.followup) return;
    const follow = evs(r.followup);
    const followPath = path+'/follow-ups/';
    add(r.canClarify,'Request Clarification'+title,followPath+'clarify');
    add(r.canClarify,'Escalate Review'+title,followPath+'escalate');
    add(r.canRespond && !r.complete,'Revise Findings'+title,followPath+'revise',findings);
    add(r.canRespond && !!r.complete && !follow.some(e=>op(e)==='PROPOSE_AMENDMENT'&&!follow.some(x=>x.reference_id===e.event_id)),
      'Propose Amendment'+title,followPath+'propose-amendment',findings);
    for (const e of follow.filter(e => e.event_id && !follow.some(x=>x.reference_id===e.event_id))) {
      const body = { referenceId: e.event_id };
      if (op(e)==='CLARIFY') add(r.canRespond,'Respond to Clarification: '+desc(e)+title,followPath+'respond',[],body);
      if (op(e)==='ESCALATE') add(r.canAcknowledge,'Acknowledge Escalation: '+desc(e)+title,followPath+'acknowledge-escalation',[],body);
      if (op(e)==='PROPOSE_AMENDMENT' && e.participation_id===r.assignment && e.actor_user_id!==w.actorId) {
        add(r.canAmend,'Approve Amendment: '+desc(e)+title,followPath+'approve-amendment',[],body,true);
        add(r.canAmend,'Reject Amendment: '+desc(e)+title,followPath+'reject-amendment',[],body);
      }
    }
  });
  group = 'Final Reviews';
  add(w.canRequestFinal,'Request Final Review','/final-reviews');
  w.finalReviews.forEach((r,index)=>{
    const events = evs(r.history);
    const path = '/final-reviews/'+encode(r.id);
    const title = ' · Final review '+(index+1);
    if (!r.current || has(events,'RETURN')) return;
    const assignment = events.filter(e=>op(e)==='ASSIGN').at(-1);
    const decided = !!assignment && events.some(e=>op(e)==='APPROVE'&&eventVersion(e)>eventVersion(assignment));
    const assessed = !!assignment && events.some(e=>op(e)==='FINDINGS'&&eventVersion(e)>eventVersion(assignment));
    add(r.canAssign && (assignment ? effectiveStage==='IN_REVIEW' : executing),'Assign Final Review Team'+title,path+'/assign',[select('participationId','Review Team',teams('REVIEW',r.assignment))]);
    add(reviewing && !decided && r.canFindings,'Record Final Findings'+title,path+'/findings',findings);
    add(reviewing && !decided && assessed && r.canDecide,'Approve Final Review'+title,path+'/approve',[],{},true);
    add(reviewing && !decided && assessed && r.canDecide,'Return Project for Correction'+title,path+'/return',[],{},true);
  });
  group = 'Returned Corrections';
  w.returned.forEach((r,index)=>{
    const events=evs(r.history);
    const path='/returned/'+encode(r.id);
    const title=' · Returned review '+(index+1);
    if (!r.current || has(events,'RESTART')) return;
    add(effectiveStage==='RETURNED' && r.canAssign,'Assign Returned Assessment Team'+title,path+'/assign',[select('participationId','Assessment Team',teams('RETURN_ASSESSMENT',r.assignment))]);
    add(returned && r.canDeficiency,'Record Deficiency'+title,path+'/deficiency',[text('correction','Required Correction')]);
    const deficiencies=latest(events,'deficiency_id');
    for (const e of deficiencies) {
      const body={ deficiencyId:e.deficiency_id };
      const original=events.find(x=>x.deficiency_id===e.deficiency_id&&op(x)==='DEFICIENCY');
      const detail=': '+(original?.required_correction ?? desc(e))+title;
      add(returned && r.canSubmit && ['DEFICIENCY','REJECT'].includes(op(e)),'Submit Correction'+detail,path+'/submit',[text('evidence','Correction Evidence')],body);
      const verify = returned && r.canVerify && op(e)==='SUBMIT' && e.actor_user_id!==w.actorId;
      add(verify,'Verify Correction'+detail,path+'/verify',[],body,true);
      add(verify,'Reject Correction'+detail,path+'/reject',[],body);
    }
    add(returned && r.canRestart && deficiencies.length>0 && deficiencies.every(e=>op(e)==='VERIFY'),'Restart Execution'+title,path+'/restart',[],{},true);
  });
  group='Delivery and Closeout';
  if (w.delivery) {
    const path='/delivery/';
    const events=evs(w.delivery).filter(e=>e.assignment_version===w.deliveryAssignmentVersion);
    const assigned=!!w.deliveryAssignment && reviewing;
    const deliveryReady=effectiveStage==='IN_REVIEW' && w.deliveryApproved;
    add(deliveryReady && w.deliveryPad,'Assign Delivery Team',path+'assign',[select('participationId','Delivery Team',teams('DELIVERY',w.deliveryAssignment))]);
    add(assigned && w.deliveryMember,'Record Training',path+'train',[text('evidence','Training Evidence')]);
    add(assigned && w.deliveryLead,'Record Handover',path+'handover',[text('evidence','Handover Evidence')]);
    for (const operation of ['TRAIN','HANDOVER']) {
      const e=events.filter(e=>op(e)===operation).at(-1);
      add(assigned && w.recipient && !!e && !events.some(x=>x.reference_event_id===e.event_id),'Acknowledge '+label(operation).toLowerCase(),path+operation.toLowerCase()+'_ack',[],{referenceId:e?.event_id},true);
    }
    for (const criterion of w.delivery.criteria.items.filter(c=>c.agreementStatus==='AGREED')) {
      const body={criterionId:criterion.criterionId,criterionRevision:criterion.revision};
      const ce=events.filter(e=>e.criterion_id===criterion.criterionId && e.criterion_revision===criterion.revision);
      const proof=ce.filter(e=>op(e)==='VERIFY_CRITERION').at(-1);
      add(assigned && w.deliveryMember,'Verify Criterion: '+criterion.title,path+'verify_criterion',[text('evidence','Verification Evidence')],body);
      if (proof) {
        add(assigned && w.recipient,'Accept Criterion: '+criterion.title,path+'accept_criterion',[],{...body,referenceId:proof.event_id},true);
        add(assigned && w.recipient,'Reject Criterion: '+criterion.title,path+'reject_criterion',[],{...body,referenceId:proof.event_id});
        add(assigned && w.deliveryMember,'Record External Acceptance: '+criterion.title,path+'record_external',[text('externalRecipient','External Recipient',200),text('evidence','Evidence Reference')],{...body,referenceId:proof.event_id});
      }
      const external=ce.filter(e=>op(e)==='RECORD_EXTERNAL').at(-1);
      if (external?.external_evidence_id && external.actor_user_id!==w.actorId && !ce.some(e=>e.reference_event_id===external.event_id)) {
        const evidence={id:external.external_evidence_id,criterion:criterion.criterionId,before:eventVersion(external)+1};
        add(assigned && w.deliveryMember,'Approve External Acceptance: '+criterion.title,path+'approve_external',[],{...body,referenceId:external.event_id},true,true,evidence);
        add(assigned && w.deliveryMember,'Reject External Acceptance: '+criterion.title,path+'reject_external',[],{...body,referenceId:external.event_id},true,true,evidence);
      }
    }
    add(assigned && w.deliveryPad,'Deliver Project',path+'deliver',[],{},true);
    add(delivered && w.pm,'Record after-action review',path+'aar_record',[text('evidence','After-action review evidence'),select('attendees','Attendees',w.people.filter(p=>p.attendee),true)]);
    const aar=events.filter(e=>op(e)==='AAR_RECORD').at(-1);
    add(delivered && w.closeout && !!aar && !events.some(e=>e.reference_event_id===aar.event_id),'Verify after-action review',path+'aar_verify',[],{referenceId:aar?.event_id},true);
    add(delivered && w.pm && !!aar && events.some(e=>op(e)==='AAR_VERIFY'&&e.reference_event_id===aar.event_id),'Complete Project',path+'complete',[],{},true);
  }
  group='Blockers';
  const people=w.people.filter(p=>p.blocker);
  add(w.active && !!w.blockers,'Report Blocker','/blockers',[
    select('responsibleUserId','Responsible Person',people),
    select('category','Category',enumOptions(['MANAGEMENT','TEAM','SECURITY','RESOURCE','EXTERNAL_DEPENDENCY','FINANCIAL','TECHNICAL','OPERATIONAL'])),
    select('severity','Severity',enumOptions(['NORMAL','HIGH','CRITICAL'])),{ key:'blocking',label:'Blocks Affected Stage',boolean:true },
    select('affectedStage','Affected Stage',enumOptions(['PLANNED','IN_PROGRESS','IN_REVIEW','RETURNED','DELIVERED'])),text('criteria','Resolution Criteria')]);
  for (const e of latest(evs(w.blockers),'blocker_id')) {
    const path='/blockers/'+encode(String(e.blocker_id))+'/';
    const detail=': '+(e.criteria ?? desc(e));
    const responsible=e.responsible_user_id===w.actorId;
    const manager=w.pm||w.pad||w.admin;
    const independent=!['SECURITY','FINANCIAL'].includes(e.category??'')&&e.severity!=='CRITICAL'||(!responsible&&e.actor_user_id!==w.actorId);
    add(w.active && responsible && e.state_code==='OPEN','Begin Blocker Resolution'+detail,path+'begin-resolution');
    add(w.active && responsible && e.state_code==='IN_RESOLUTION','Submit Blocker Evidence'+detail,path+'submit-evidence',[text('evidence','Resolution Evidence')]);
    add(w.active && manager && ['OPEN','IN_RESOLUTION'].includes(e.state_code??''),'Reassign Blocker'+detail,path+'reassign',[select('responsibleUserId','Responsible Person',people)]);
    add(w.active && manager && independent && e.state_code==='PENDING_VERIFICATION','Verify Blocker Resolution'+detail,path+'verify',[],{},true);
    add(w.active && manager && independent && e.state_code==='PENDING_VERIFICATION','Reject Blocker Evidence'+detail,path+'reject-evidence');
  }
  return actions;
}
