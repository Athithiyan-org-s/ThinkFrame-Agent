'use client';

import { useState } from 'react';
import type { Version } from '@/lib/library';
import { contentSchema } from '@/lib/library';
import { toolNames } from '@/lib/workflows';
import ObjectiveIntakePanel from './objective-intake-panel';
import ProjectLibrary from './project-library';

type Content = Version['content'];
type Plan = Extract<Content, {plan: unknown}>['plan'];
type Agent = Extract<Content, {objective: string}>;
type Artifact = Extract<Content, {text: string}>;

export default function LibraryStudio({workspace, section}: {workspace:string; section:string}) {
  const [kind,setKind] = useState<Version['kind']>(section==='workflows'?'workflow':section.startsWith('agent')?'agent':'artifact');
  const [agent,setAgent] = useState<Agent>({objective:'',max_output:256});
  const [artifact,setArtifact] = useState<Artifact>({studio:'documents',text:''});
  const [plan,setPlan] = useState<Plan>([{id:'step1',tool:'text_stats',input:''}]);
  const policy = agent.policy ?? {roles:[],parallelism:1,support_tokens:256};
  const content = kind==='workflow'?{plan}:kind==='agent'?agent:artifact;
  function open(value:Content){
    if ('text' in value) setArtifact(value);
    else if ('plan' in value) setPlan(value.plan);
    else setAgent(value);
  }
  function change(i:number,node:Plan[number]){
    setPlan(plan.map((old,index)=>index===i?node:old));
  }
  return <section className="app-page">
    <h2>{section==='projects'?'Projects':section==='library'?'Workspace library':section==='workflows'?'Workflow designer':section==='agent-teams'?'Agent teams':'Agent builder'}</h2>
    {(section==='library'||section==='projects') && <label>Collection
      <select value={kind} onChange={e=>setKind(e.target.value as Version['kind'])}>
        <option value="artifact">Artifacts and project board</option><option value="agent">Agents</option><option value="workflow">Workflows</option>
      </select></label>}
    {kind==='artifact' && <fieldset><legend>Artifact editor</legend>
      <label>Studio<select value={artifact.studio} onChange={e=>setArtifact({...artifact,studio:e.target.value as Artifact['studio']})}>
        {['documents','creative','research','coding','data'].map(s=><option key={s}>{s}</option>)}
      </select></label>
      <label>Content<textarea rows={10} value={artifact.text} maxLength={12000} onChange={e=>setArtifact({...artifact,text:e.target.value})}/></label>
    </fieldset>}
    {kind==='agent' && <>
      <fieldset><legend>Agent instructions</legend>
        <label>Objective<textarea rows={5} maxLength={2000} value={agent.objective} onChange={e=>setAgent({...agent,objective:e.target.value})}/></label>
        <label>Answer tokens<input type="number" min={1} max={512} value={agent.max_output} onChange={e=>setAgent({...agent,max_output:Number(e.target.value)})}/></label>
        <p>Select support roles in execution order. Leave all unchecked for a single agent.</p>
        {(['analyze','outline','compose','critique'] as const).map(role=><label key={role}>
          <input type="checkbox" checked={policy.roles.includes(role)} onChange={e=>setAgent({...agent,policy:{...policy,
            roles:e.target.checked?[...policy.roles,role]:policy.roles.filter(r=>r!==role)}})}/>{role}
        </label>)}
        <p>{[...policy.roles,'answer'].join(' → ')}</p>
        <label>Support token budget<input type="number" min={0} max={768} value={policy.support_tokens}
          onChange={e=>setAgent({...agent,policy:{...policy,support_tokens:Number(e.target.value)}})}/></label>
        <label><input type="checkbox" checked={policy.parallelism===2} onChange={e=>setAgent({...agent,policy:{...policy,parallelism:e.target.checked?2:1}})}/>Allow two concurrent roles</label>
      </fieldset>
      <p>Save the team configuration below. Objective intake accepts the instruction text separately and applies its own execution policy.</p>
      <ObjectiveIntakePanel workspace={workspace} draft={agent.objective} origin="agent_studio"/>
    </>}
    {kind==='workflow' && <>
      <p>Build and version a plan. Execution requires an enabled workflow worker and authorized tools.</p>
      {plan.map((node,i)=><fieldset key={node.id}><legend>{node.id}</legend>
        <label>Tool<select value={node.tool} onChange={e=>change(i,{...node,tool:e.target.value as typeof node.tool})}>
          {toolNames.map(t=><option key={t}>{t}</option>)}</select></label>
        <label>Source<select value={node.from_node??''} onChange={e=>change(i,{...node,from_node:e.target.value||undefined,input:e.target.value?undefined:''})}>
          <option value="">Fixed input</option>{plan.slice(0,i).map(n=><option key={n.id}>{n.id}</option>)}</select></label>
        {!node.from_node && <label>Input{node.tool==='knowledge_search'?' (JSON query object)':node.tool==='media_info'?' (hex bytes)':''}
          <textarea value={node.input??''} maxLength={8192} onChange={e=>change(i,{...node,input:e.target.value})}/></label>}
        {node.when && <p>When {node.when.node}.{node.when.field} matches {JSON.stringify(node.when.matches)} <button onClick={()=>change(i,{...node,when:undefined})}>Remove condition</button></p>}
      </fieldset>)}
      <button disabled={plan.length>=8} onClick={()=>{
        let n=plan.length+1;
        while(plan.some(node=>node.id==='step'+n)) n++;
        setPlan([...plan,{id:'step'+n,tool:'text_stats',input:''}]);
      }}>Add step</button>
      <button disabled={plan.length===1} onClick={()=>setPlan(plan.slice(0,-1))}>Remove last step</button>
    </>}
    {!contentSchema.safeParse(content).success && <p role="status">Complete the editor fields and check input formats before saving.</p>}
    <ProjectLibrary standalone key={kind} workspaceId={workspace} kind={kind} disabled={false} read={()=>content} open={open}/>
  </section>;
}
