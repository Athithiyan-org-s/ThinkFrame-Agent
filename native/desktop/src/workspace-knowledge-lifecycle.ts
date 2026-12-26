import {confirmedKnowledgeLifecycle,knowledgeCompareTime,type KnowledgeRow as Row} from './knowledge-lifecycle-contracts';

function text(parent:HTMLElement,value:string,tag='p'){const element=document.createElement(tag);element.textContent=value;parent.append(element);return element;}
function details(parent:HTMLElement,label:string,value:unknown){const element=document.createElement('details');parent.append(element);text(element,label,'summary');text(element,JSON.stringify(value,null,2),'pre');}
const uuid=(value:string)=>/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(value);

export function workspaceKnowledgeLifecycle(parent:HTMLElement,workspace:string,actor:string,bridge:(command:Row)=>Promise<Row>,isCurrent:()=>boolean){
  let report:Row|undefined,review:{source:Row;command:Row}|undefined,recovery:Row|undefined,before:Row|undefined,pages:(Row|undefined)[]=[],busy=false;
  let kind='document',identifier='',expiry='',ordinal='0';
  const current=()=>parent.isConnected&&isCurrent();
  const notice=text(parent,'');notice.setAttribute('role','status');const controls=document.createElement('fieldset');parent.append(controls);
  function button(node:HTMLElement,label:string,action:()=>Promise<void>|void){const element=document.createElement('button');element.type='button';element.textContent=label;element.onclick=()=>{if(!busy&&current())void action();};node.append(element);return element;}
  function field(node:HTMLElement,label:string,value:string,change:(value:string)=>void){const element=document.createElement('input');element.value=value;element.autocomplete='off';element.spellcheck=false;element.oninput=()=>change(element.value);text(node,label,'label').append(element);return element;}
  function source(node:HTMLElement,value:Row){
    text(node,value.label+' · '+value.source_kind+' · '+value.state,'h4');text(node,'Source '+value.source_id+' · Author '+value.author_id);
    text(node,`Lifecycle revision ${value.lifecycle_revision} · ${value.visibility} · ${value.chunk_count} chunks`);
    text(node,'Source SHA-256 '+value.source_digest);text(node,'Created '+value.created_at+' · Expires '+value.expires_at);
    text(node,'Retention ceiling '+value.retention_ceiling+' · 90 days from creation');
  }
  async function send(command:Row){
    if(busy||!current())return;
    const mutation=['retention','forget'].includes(command.action),oldRecovery=recovery;
    if(command.action!=='list'&&(!uuid(command.source_id)||!['document','memory'].includes(command.source_kind))){notice.textContent='Use an exact valid source kind and UUID.';return;}
    if(mutation&&(!review||review.command.command_id!==command.command_id||recovery))return;
    busy=true;controls.disabled=true;notice.textContent='Reading authoritative source metadata and receipts…';
    if(mutation)recovery={source_kind:command.source_kind,source_id:command.source_id,command_id:command.command_id};
    review=undefined;
    try{
      const raw=await bridge(command);if(!current())return;
      const value=await confirmedKnowledgeLifecycle(raw,workspace,actor,command);if(!current())return;
      report=value;if(value.source){kind=value.source.source_kind;identifier=value.source.source_id;expiry=value.source.expires_at;}
      if(mutation||command.action==='read'&&value.source_id===oldRecovery?.source_id&&value.source_kind===oldRecovery?.source_kind||
        value.history.some((row:Row)=>row.command_id===oldRecovery?.command_id))recovery=undefined;
      render();notice.textContent=mutation?'Exact command receipt confirmed. The displayed source is current server state; a later change may differ from that receipt.':
        'Current source metadata and retained evidence loaded. No execution or hosted transfer was authorized.';
    }catch{
      if(current()){report=undefined;review=undefined;render();notice.textContent=mutation?
        'Change outcome unconfirmed. Read current source metadata or recent history before another change. No mutation was retried.':
        'Source data is unavailable, expired, deleted or the session changed. Read the source list or a known source again.';}
    }finally{if(current()){busy=false;controls.disabled=false;}}
  }
  const list=()=>send({action:'list',consent:false,...(before?{before}:{})});
  function read(sourceKind:string,id:string){return send({action:'read',source_kind:sourceKind,source_id:id,consent:false});}
  function prepare(value:Row,action:'retention'|'forget'){
    if(!value.editable||recovery||value.lifecycle_revision>=2147483647)return;
    const command:Row={action,source_kind:value.source_kind,source_id:value.source_id,source_digest:value.source_digest,
      expected_revision:value.lifecycle_revision,command_id:crypto.randomUUID(),consent:true};
    if(action==='retention'){
      if(value.state!=='live'||!Number.isFinite(Date.parse(expiry))||/\.[0-9]{7,}/.test(expiry)||!/(Z|[+-]\d{2}:\d{2})$/.test(expiry)||Date.parse(expiry)<=Date.now()||
        knowledgeCompareTime(expiry,value.retention_ceiling)>0||knowledgeCompareTime(expiry,value.expires_at)===0){
        notice.textContent='Choose a different future expiry with its timezone, within this source’s reported retention ceiling.';return;
      }
      command.expires_at=expiry;
    }
    review={source:value,command};render();
  }
  function render(){
    controls.replaceChildren();text(controls,'Knowledge source lifecycle','h3');text(controls,'Actor '+actor+' · Workspace '+workspace);
    text(controls,'Read retained metadata, exact document citations and caller-scoped history. Lifecycle access remains governed by backend membership when new ingestion is disabled.');
    button(controls,'Read first page',()=>{before=undefined;pages=[];return list();});
    const menu=document.createElement('select');for(const name of ['document','memory'])menu.add(new Option(name,name));menu.value=kind;menu.onchange=()=>{kind=menu.value;};text(controls,'Known source kind','label').append(menu);
    field(controls,'Known source UUID',identifier,value=>{identifier=value;});button(controls,'Read exact source',()=>read(kind,identifier));
    if(recovery){const target=recovery;text(controls,'Unconfirmed command '+target.command_id+' · '+target.source_kind+' '+target.source_id);
      text(controls,'Read current metadata or recent command history before another change. This request is not retried automatically.');
      button(controls,'Read affected source',()=>read(target.source_kind,target.source_id));button(controls,'Read recent command history',()=>{before=undefined;pages=[];return list();});}
    if(report){
      if(report.action==='list'){
        text(controls,'Retained sources','h3');text(controls,'At most 50 sources per page, newest first. Expired sources provide metadata only.');
        if(!report.sources.length)text(controls,'No visible retained sources on this page.');
        for(const value of report.sources){const card=document.createElement('article');controls.append(card);source(card,value);button(card,'Read metadata and lifecycle',()=>read(value.source_kind,value.source_id));}
        if(pages.length)button(controls,'Previous page',()=>{before=pages.pop();return list();});
        if(report.next_cursor){const next=report.next_cursor;button(controls,'Older sources',()=>{pages.push(before);before=next;return list();});}
      }
      if(report.source){
        const value=report.source,card=document.createElement('article');controls.append(card);text(card,'Current source','h3');source(card,value);
        if(value.state==='expired')text(card,'Expired content cannot be cited or retained again. Metadata and an authorized deletion request remain available.');
        button(card,'Read current source again',()=>read(value.source_kind,value.source_id));
        if(value.source_kind==='document'&&value.state==='live'){
          const number=field(card,'Chunk ordinal (zero based)',ordinal,value=>{ordinal=value;});number.type='number';number.min='0';number.max=String(value.chunk_count-1);number.step='1';
          button(card,'Read and verify exact chunk',()=>{
            const index=Number(ordinal);if(!Number.isInteger(index)||index<0||index>=value.chunk_count){notice.textContent='Choose a reported chunk ordinal.';return;}
            return send({action:'citation',source_kind:'document',source_id:value.source_id,ordinal:index,consent:false});
          });text(card,'Offsets count Unicode codepoints in the immutable normalized document. Reading a citation does not authorize inference or hosted context transfer.');
        }
        if(value.editable&&!recovery&&value.lifecycle_revision<2147483647){
          if(value.state==='live'){field(card,'New expiry with timezone',expiry,value=>{expiry=value;review=undefined;});button(card,'Review retention change',()=>prepare(value,'retention'));}
          button(card,'Review permanent original deletion',()=>prepare(value,'forget'));
          text(card,'Original deletion does not erase independently retained model or provider outputs. Their approved retention remains separate.');
        }
      }else if(report.action!=='list')text(controls,'No current source is returned. Any receipt below describes the accepted historical command, not an available source.');
      if(report.citation){const value=report.citation;text(controls,'Verified retained citation','h3');text(controls,value.content,'blockquote');
        text(controls,`Chunk ${value.ordinal} · Unicode codepoints [${value.start_character}, ${value.end_character}) · Expires ${value.expires_at}`);
        text(controls,'Document revision '+value.revision+' · Content SHA-256 '+value.content_digest);}
      if(report.receipt){text(controls,report.reused?'Original receipt for this command ID confirmed.':'This exact command receipt is confirmed.');details(controls,'Confirmed historical receipt',report.receipt);}
      text(controls,'Recent caller history','h3');text(controls,'Latest 50 content-free lifecycle receipts for this actor and workspace. This bounded history is not a complete archive.');
      for(const value of report.history)details(controls,value.action+' · '+value.source_kind+' · '+value.created_at,value);
    }
    if(review){const exact=review,section=document.createElement('section');controls.append(section);text(section,'Confirm exact source change','h3');source(section,exact.source);details(section,'Exact reviewed command',exact.command);
      text(section,exact.command.action==='retention'?'Set retention to '+exact.command.expires_at:'Permanently delete this original document or memory and its source payload.');
      const consent=document.createElement('input');consent.type='checkbox';text(section,'I confirm this exact source, revision and change','label').prepend(consent);
      button(section,'Confirm reviewed change',async()=>{if(!consent.checked)return;consent.checked=false;await send(exact.command);});
      button(section,'Keep current source',()=>{review=undefined;render();});}
  }
  render();void list();return {read};
}
