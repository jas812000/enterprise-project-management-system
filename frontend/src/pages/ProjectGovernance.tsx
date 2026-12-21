import { useState } from 'react';
import { Status } from '../components/ui';
import { projectStatusLabel } from '../api/projects';
import { supportApi } from '../api/projectSupport';
import type { Support } from '../api/projectSupport';
import { DecisionForm, SelectPeople, useCommand } from './ProjectSupportShared';
import type { Decision } from './ProjectSupportShared';

const reasonCodes=['REASSIGNMENT','PROJECT_REQUIREMENTS_CHANGED','OTHER'].map(id=>({id,name:projectStatusLabel(id)}));
export function governanceDecisions(context:Support):Decision[] {
  const decisions:Decision[]=[];
  if(!context.active)return decisions;
  for(const management of context.management){
    const name=management.scope==='PM'?'Project Manager':'PAD Manager';
    const path='/management-alternates/'+management.scope;
    const incumbentAssignmentId=management.incumbentAssignmentId;
    if(!incumbentAssignmentId)continue;
    const base={version:context.version,incumbentAssignmentId};
    const replacements=management.candidates.filter(c=>c.canReplace);
    const candidates=management.candidates.filter(c=>c.canDesignate);
    if(replacements.length)decisions.push({title:'Replace '+name,path:'/appointments/'+(management.scope==='PM'?'project-manager':'pad-manager')+'/replace',body:management.scope==='PM'?{version:context.version}:{version:context.version,expectedAssignmentId:incumbentAssignmentId},options:replacements,targetKey:'targetId',confirmation:true});
    for(const priority of [1,2]){
      const slot=management.alternates.find(a=>a.priority===priority);
      if(slot)decisions.push({title:'Remove '+name+' alternate '+priority,path:path+'/remove',body:{...base,priority,alternateAssignmentId:slot.assignmentId},confirmation:true});
      else if(candidates.length)decisions.push({title:'Designate '+name+' alternate '+priority,path:path+'/designate',body:{...base,priority},options:candidates,targetKey:'targetId',confirmation:true});
    }
    if(management.canActivate)decisions.push({title:'Activate emergency '+name+' succession',path:path+'/activate',body:base,confirmation:true});
  }
  for(const team of context.teams){
    const body={version:context.version,participationId:team.participationId};
    if(team.canRemove)decisions.push({title:'Remove '+team.name,path:'/team-allocations/remove',body,reasonCodes,confirmation:true});
    if(team.replacements.length)decisions.push({title:'Replace '+team.name,path:'/team-allocations/replace',body,options:team.replacements,targetKey:'targetTeamId',targetLabel:'Replacement Team',reasonCodes,confirmation:true});
  }
  return decisions;
}
export function ProjectGovernance({id,context,reload}:{id:string;context:Support;reload:()=>void}) {
  const [selection,setSelection]=useState('');
  const command=useCommand(reload);
  const decisions=governanceDecisions(context);
  const decision=decisions[Number(selection)];
  return <section className="team-panel"><h3>Management and Team Governance</h3>
    {context.management.map(m=><div key={m.scope}><h4>{m.scope==='PM'?'Project Manager':'PAD Manager'}</h4><p>{m.incumbentName??'No current appointment'} {m.assignmentType&&' · '+projectStatusLabel(m.assignmentType)}</p>
      <ul>{m.alternates.map(a=><li key={a.assignmentId}>Alternate {a.priority}: {a.name} — {a.eligible?'Eligible':'Ineligible'} (dormant)</li>)}</ul>
    </div>)}
    {context.teams.length>0&&<ul>{context.teams.map(t=><li key={t.participationId}>{t.name} — {projectStatusLabel(t.kind)}</li>)}</ul>}
    {decisions.length?<><SelectPeople label="Governance Action" options={decisions.map((a,i)=>({id:String(i),name:a.title}))} value={selection} onChange={v=>setSelection(v[0]??'')} disabled={command.disabled}/>
      {selection!==''&&decision&&<DecisionForm key={selection} decision={decision} disabled={command.disabled} send={body=>void command.run(()=>supportApi.command(id,decision.path,body))}/>}</>:<Status>No authorized governance actions.</Status>}
    {command.error&&<Status error>{command.error}</Status>}
  </section>;
}
