import {registry} from './workspace-connectors';

type Row=Record<string,any>;
type Request={request_id:string;prompt:string;agent:'answer'|'analyze';tool:'crossref_work'|'datacite_record';doi:string;max_output_tokens:number;consent:true};
const uuid=(value:unknown)=>typeof value==='string'&&/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/.test(value);
const sha=(value:unknown)=>typeof value==='string'&&/^[a-f0-9]{64}$/.test(value);
const doiPattern=/^10\.[0-9]{4,9}\/[A-Za-z0-9][A-Za-z0-9._():;-]{0,159}$/;
function text(parent:HTMLElement,value:string,tag='p'){const node=document.createElement(tag);node.textContent=value;parent.append(node);return node;}
function bounded(value:unknown,maximum:number,minimum=1){if(typeof value!=='string'||value.length<minimum||value.length>maximum)throw Error();return value;}
function count(value:unknown,maximum:number,minimum=0){if(!Number.isSafeInteger(value)||Number(value)<minimum||Number(value)>maximum)throw Error();return value as number;}

function reply(value:Row,workspace:string,actor:string,request:Request){
  if(value?.workspace_id!==workspace||value.actor_id!==actor||value.request_id!==request.request_id)throw Error();
  const received=value.response,result=received?.result;
  if(!result||result.model!=='thinkframe-local'||result.cost_status!=='local_no_provider_charge'||
      !['stop','length'].includes(result.finish_reason)||!Array.isArray(received.documents)||received.documents.length||
      !Array.isArray(received.memory_ids)||received.memory_ids.length||received.data_profile!=null)throw Error();
  bounded(result.text,32768);count(result.prompt_tokens,4096);count(result.completion_tokens,request.max_output_tokens,1);
  if(result.steps!==undefined){
    if(!Array.isArray(result.steps)||result.steps.length<1||result.steps.length>4)throw Error();
    count(result.total_prompt_tokens,16384);count(result.total_completion_tokens,1280,1);
    for(const step of result.steps){
      if(!step||!['chat','draft','review','finalize','answer','analyze','compose','outline','critique'].includes(step.role))throw Error();
      bounded(step.text,1800,0);count(step.prompt_tokens,4096);count(step.completion_tokens,512,1);
    }
    if(result.incomplete_tasks!==undefined&&(!Array.isArray(result.incomplete_tasks)||result.incomplete_tasks.length>3||
        result.incomplete_tasks.some((id:unknown)=>typeof id!=='string'||!/^[a-z][a-z0-9_-]{0,23}$/.test(id))))throw Error();
  }
  if(received.tool_activity!=null){
    const activity=received.tool_activity,data=activity.data;
    if(activity.tool!==request.tool||activity.agent!==request.agent||!uuid(activity.invocation_id)||
        !data||data.doi!==request.doi||!sha(data.snapshot))throw Error();
    bounded(data.title,300);if(data.authors!==undefined)bounded(data.authors,286);
    if(data.publisher!==undefined)bounded(data.publisher,140);
    if(data.year!==undefined)count(data.year,9999,1000);
  }
  return received as Row;
}

export function workspaceResearch(parent:HTMLElement,workspace:string,actor:string,
  bridge:(resource:string,payload:Row)=>Promise<Row>,isCurrent:()=>boolean,onDraft:(draft:string)=>void){
  const group=document.createElement('fieldset');parent.append(group);
  text(group,'Research with a public DOI','legend');
  text(group,'Review one public bibliographic lookup and a local answer. Only the DOI goes to the selected metadata provider. The question and model processing stay local; saved documents and memories are excluded from this request.');
  const selection=document.createElement('select');selection.add(new Option('Crossref','crossref'));selection.add(new Option('DataCite','datacite'));
  text(group,'Metadata provider','label').append(selection);
  const role=document.createElement('select');role.add(new Option('Answer','answer'));role.add(new Option('Analyst','analyze'));
  text(group,'Permitted specialist','label').append(role);
  const doi=document.createElement('input');doi.maxLength=173;doi.autocomplete='off';doi.spellcheck=false;
  text(group,'Exact public DOI','label').append(doi);
  const prompt=document.createElement('textarea');prompt.maxLength=4000;prompt.autocomplete='off';prompt.spellcheck=false;
  text(group,'Local research question','label').append(prompt);
  const output=document.createElement('input');output.type='number';output.min='1';output.max='512';output.value='256';
  text(group,'Maximum output tokens per answer','label').append(output);
  const notice=text(group,'Refresh connector configuration before reviewing a lookup.');notice.setAttribute('role','status');
  const review=document.createElement('section'),result=document.createElement('section'),history=document.createElement('section');
  let busy=false,configured:Row|undefined,reviewed:Request|undefined;
  const current=()=>group.isConnected&&isCurrent();
  function button(parent:HTMLElement,label:string,action:()=>void){const button=document.createElement('button');button.type='button';button.textContent=label;button.onclick=action;parent.append(button);return button;}
  function discard(){reviewed=undefined;review.replaceChildren();}
  async function request(operation:()=>Promise<void>){
    if(busy||!current())return;busy=true;group.disabled=true;
    try{await operation();}catch{
      if(current()){discard();result.replaceChildren();configured=undefined;notice.textContent='Request or outcome unconfirmed. No automatic retry was sent. Read retained connector activity before choosing whether to review a new request.';}
    }finally{if(current()){busy=false;group.disabled=false;}}
  }
  async function configuration(){
    const provider=selection.value;
    const view=registry(await bridge('connectors',{connector_id:provider,offset:0}),workspace,actor,provider);
    if(!current()||selection.value!==provider)throw Error();
    configured=view.entries[0];history.replaceChildren();
    text(history,'Retained provider activity','h4');
    text(history,'These are bounded caller journal observations, not independent provider usage receipts or proof that an unknown request did not run.');
    for(const event of view.history)text(history,`${event.created_at} · ${event.event.replaceAll('_',' ')} · ${event.evidence_source.replaceAll('_',' ')} · ${event.id}`);
    if(!view.history.length)text(history,'No retained entries on this page.');
    if(!view.history_complete)text(history,'More retained activity is available in Integrations.');
    return configured;
  }
  function available(entry:Row|undefined){return entry?.definition.operator_enabled===true&&entry.definition.capabilities.some((row:Row)=>row.id==='public_doi_record'&&row.operator_enabled===true);}
  button(group,'Refresh configuration and activity',()=>void request(async()=>{
    discard();const entry=await configuration();
    notice.textContent=available(entry)?'This workspace is configured for this public lookup. Local model readiness and current workspace policy are checked by the backend at execution.':'This provider is not configured for a public DOI lookup in this workspace.';
  }));
  button(group,'Review exact research request',()=>{
    if(busy||!current())return;discard();result.replaceChildren();
    const max=Number(output.value),value=doi.value.trim();
    if(!available(configured)||!doiPattern.test(value)||!prompt.value.trim()||new TextEncoder().encode(prompt.value).length>4000||!Number.isInteger(max)||max<1||max>512){
      notice.textContent='Refresh an enabled provider, enter a supported DOI and a question of at most 4,000 UTF-8 bytes, and choose 1–512 output tokens.';return;
    }
    const exact:Request={request_id:crypto.randomUUID(),prompt:prompt.value,agent:role.value as Request['agent'],
      tool:selection.value==='datacite'?'datacite_record':'crossref_work',doi:value,max_output_tokens:max,consent:true};
    reviewed=Object.freeze(exact);
    text(review,'Confirm the reviewed lookup','h4');
    text(review,`Actor ${actor}\nWorkspace ${workspace}\nProvider ${selection.selectedOptions[0].text}\nDOI ${exact.doi}\nPermitted specialist ${exact.agent}\nMaximum output tokens ${max}`,'pre');
    text(review,exact.prompt,'pre');
    text(review,'The selected specialist may request this DOI once during this local execution. Metadata is untrusted bibliographic evidence; it does not establish research findings. This permission is consumed for this request and is not retained for another objective.');
    const consent=document.createElement('input');consent.type='checkbox';text(review,'I approve this exact DOI lookup and local question','label').prepend(consent);
    const apply=button(review,'Send reviewed request',()=>{
      if(!current()||busy||!consent.checked||reviewed!==exact)return;
      discard();doi.value='';notice.textContent='Submitted; waiting for the backend response…';
      void request(async()=>{
        const response=reply(await bridge('researchContext',exact),workspace,actor,exact);
        if(!current())return;
        result.replaceChildren();const answer=response.result,activity=response.tool_activity;
        text(result,answer.incomplete_tasks?.length?'Local answer with incomplete tasks':answer.finish_reason==='length'?'Local answer reached its output limit':'Local answer','h4');
        text(result,answer.text,'pre');
        text(result,`Reported input tokens: ${answer.total_prompt_tokens??answer.prompt_tokens}. Reported output tokens: ${answer.total_completion_tokens??answer.completion_tokens}. Local processing; no model-provider charge is reported.`);
        if(answer.incomplete_tasks?.length)text(result,'Incomplete tasks: '+answer.incomplete_tasks.join(', '));
        if(activity){
          text(result,activity.data.title,'h4');
          text(result,[activity.data.authors,activity.data.publisher,activity.data.year,activity.data.doi].filter(value=>value!==undefined).join(' · '));
          text(result,'Metadata digest '+activity.data.snapshot+' · Tool invocation '+activity.invocation_id);
        }else text(result,'No citation was returned. The selected specialist was not used; no provider lookup is claimed.');
        button(result,'Copy answer into the studio draft',()=>{if(current()&&!busy)onDraft(answer.text);});
        button(result,'Export this answer and citation',()=>{
          if(!current()||busy)return;
          const payload=answer.text+(activity?'\n\nBibliographic metadata\n'+JSON.stringify(activity.data,null,2)+'\nTool invocation '+activity.invocation_id:'');
          const link=document.createElement('a');link.download='thinkframe-research.txt';link.href=URL.createObjectURL(new Blob([payload],{type:'text/plain;charset=utf-8'}));
          result.append(link);link.click();link.remove();setTimeout(()=>URL.revokeObjectURL(link.href),30000);
        });
        notice.textContent='Server response confirmed for this request. Save a studio version explicitly if you want to retain the answer. No lookup permission remains for another request.';
        configured=undefined;
      });
    });
    apply.disabled=true;consent.onchange=()=>{apply.disabled=!consent.checked;};
    button(review,'Discard this review',discard);
  });
  for(const control of [selection,role,doi,prompt,output])control.addEventListener('input',()=>{discard();result.replaceChildren();});
  selection.addEventListener('change',()=>{configured=undefined;history.replaceChildren();notice.textContent='Refresh configuration for this provider.';});
  group.append(review,result,history);
}
