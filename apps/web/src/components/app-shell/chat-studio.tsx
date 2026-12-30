'use client';

import { useEffect, useRef, useState } from 'react';
import Link from 'next/link';
import { streamLocalChat } from '@/lib/local-token-stream';
import { decrypt, encrypt, transcript } from './conversation-archive';
import ObjectiveIntakePanel from './objective-intake-panel';
import type {DirectResult} from '@/lib/local-ai';
import {LocalActivity} from './local-activity';
import {ContextReferences, type References} from './context-references';
import WorkspaceCopies from './workspace-copies';
import SavedConversations from './saved-conversations';
import AnswerArtifact from './answer-artifact';
import workspaceStyles from '@/app/app/[module]/workspace.module.css';
import styles from './chat-studio.module.css';

import {discoverModels, key, type Model} from '@/lib/chat-models';
type Reply = {elapsedMs?:number;firstTextMs?:number;model: string; answer: string; state: 'waiting'|'complete'|'partial'|'interrupted'|'imported'; usage?: string;requestId?:string;receipt?:string;references?:References;local?:DirectResult['result']};
type Turn = {prompt: string; replies: Reply[]; privateContext?:boolean;imageQuestion?:boolean; excluded?:boolean; preferred: number};
type Thread = {title: string; turns: Turn[]};
const blank = (): Thread => ({title:'New conversation',turns:[]});
const size = (text: string) => new TextEncoder().encode(text).length;

function contextFor(turns:Turn[],message:string,vision:boolean){
  let bytes=size(message);
  const entries:Array<{prompt:string;answer:string;index:number}>=[];
  for(let i=turns.length-1;i>=0&&!vision&&entries.length<7;i--){
    const turn=turns[i],reply=turn.replies[turn.preferred];
    if(turn.privateContext||turn.imageQuestion||turn.excluded||reply.state!=='complete'||!reply.answer.trim())continue;
    const length=size(turn.prompt)+size(reply.answer);
    if(bytes+length>8000)break;
    entries.unshift({prompt:turn.prompt,answer:reply.answer,index:i});
    bytes+=length;
  }
  return {bytes,entries};
}
function compose(prompt:string,explain:boolean){
  const boundary=prompt.indexOf('\n\nAttached text:');
  const instructions=boundary<0?prompt:prompt.slice(0,boundary);
  const evidence=boundary<0?'':prompt.slice(boundary);
  return (instructions.trim()+(explain?'\nExplain your conclusion with a concise rationale, evidence and assumptions.':'')+evidence).trim();
}

export default function ChatStudio({workspace,actor,stream,vision:visionEnabled,compare,semantic=false}: {
  workspace:string;actor:string;stream:boolean;semantic?:boolean;vision:boolean;compare:boolean;
}) {
  const [threads,setThreads] = useState<Thread[]>([blank()]);
  const [index,setIndex] = useState(0);
  const current = threads[index];
  const drafts = useRef<Array<{text:string;image?:File}|undefined>>([]);
  const revision = useRef(0);
  const [draft,changeText] = useState('');
  function setDraft(text:string){
    revision.current++;
    changeText(text);
  }
  const [models,setModels] = useState<Model[]>([]);
  const [selection,setSelection] = useState('');
  const [second,setSecond] = useState('');
  const [documents,setDocuments]=useState(false);
  const [memories,setMemories]=useState(false);
  const [collection,setCollection]=useState('');
  const activeLocal=models.find(m=>key(m)===selection && m.provider_key==='local');
  const canRetrieve=semantic && !compare && Boolean(activeLocal?.knowledge);
  const vision=visionEnabled && !compare && Boolean(activeLocal?.vision);
  const refreshing=useRef<string[]|null>(null);
  function resetRetrieval(){
    setDocuments(false);setMemories(false);setCollection('');
  }
  const [image,changeImage] = useState<File>();
  function setImage(file?:File){
    revision.current++;
    changeImage(file);
  }
  const [explain,setExplain] = useState(false);
  const [notice,setNotice] = useState('');
  const [busy,setBusy] = useState(false);
  const [loading,setLoading] = useState(true);
  const [filter,setFilter] = useState('');
  const [passphrase,changePassphrase] = useState('');
  const archiveEpoch=useRef(0);
  function setPassphrase(value:string) {
    archiveEpoch.current++;
    changePassphrase(value);
  }
  useEffect(()=>{
    function clearSecret() {
      if(document.hidden) setPassphrase('');
    }
    document.addEventListener('visibilitychange',clearSecret);
    return ()=>{
      archiveEpoch.current++;
      document.removeEventListener('visibilitychange',clearSecret);
    };
  },[]);
  const [history,setHistory] = useState(false);
  const [refresh,setRefresh] = useState(0);
  const [planner,setPlanner] = useState<{text:string;visible:boolean}>();
  const [artifact,setArtifact] = useState<{answer:string;model:string;id:string}>();
  function openPlanner() {
    if (!planner && (image || draft.length>2400)) {
      setNotice('Objective intake accepts up to 2,400 characters of draft text. Remove images before continuing.');
      return;
    }
    setHistory(false);setPassphrase('');
    setPlanner({text:planner?.text ?? draft,visible:true});
  }
  function editAnswer(reply:Reply) {
    if (artifact && !window.confirm('Replace the previous artifact draft? Unsaved edits will be lost.')) return;
    setArtifact({answer:reply.answer,model:reply.model,id:crypto.randomUUID()});
  }
  const requests=useRef<AbortController[]>([]);
  const controller = useRef<AbortController | null>(null);
  const composer = useRef<HTMLTextAreaElement>(null);
  const feed = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const abort = new AbortController();
    setLoading(true);
    setNotice('');
    void discoverModels(abort.signal,{actor,workspace},stream).then(({models:available,warning}) => {
        if (abort.signal.aborted) return;
        setModels(available);
        setNotice(warning);
        const params = new URLSearchParams(window.location.hash.slice(1));
        const requested = refresh===0 ? params.getAll('model') : [];
        const saved=refreshing.current;
        refreshing.current=null;
        if(saved){
          const keep=saved.map(id=>available.some(m=>key(m)===id)?id:'');
          setSelection(keep[0]);
          setSecond(keep[1]);
          if(saved.some((id,i)=>id!==keep[i]))setNotice('A selected model is no longer available. Choose again.');
        }else if(requested.length){
          window.history.replaceState(window.history.state,'',window.location.pathname+window.location.search);
          const valid=requested.length===(compare?2:1)&&new Set(requested).size===requested.length&&
            requested.every(id=>available.some(m=>key(m)===id));
          setSelection(valid?requested[0]:'');
          setSecond(valid&&compare?requested[1]:'');
          if(!valid)setNotice('Your chosen models are no longer available. Select again before sending.');
        }else{
          const local=available.find(m=>m.maximum_cost_usd===undefined);
          setSelection(local?key(local):'');
          setSecond('');
        }
        setLoading(false);
      });
    return () => abort.abort();
  },[actor,workspace,stream,refresh,compare]);

  useEffect(() => () => controller.current?.abort(),[]);
  useEffect(() => {
    if (busy && feed.current) feed.current.scrollTop = feed.current.scrollHeight;
  },[busy,current]);

  function selectThread(which:number, removing=false) {
    if(removing) drafts.current.splice(index,1);
    else drafts.current[index]={text:draft,image};
    const saved=drafts.current[which];
    drafts.current[which]=undefined;
    resetRetrieval();
    setIndex(which);
    setPassphrase('');
    setDraft(saved?.text??'');
    setImage(saved?.image);
    setNotice('');
    setHistory(false);
  }
  function start(thread:Thread = blank()) {
    setThreads(old => [...old,thread]);selectThread(threads.length);
  }
  useEffect(()=>{
    function newChat(){
      if(busy || controller.current)return;
      if(artifact && !window.confirm('Close this artifact draft and open a new chat? Unsaved edits will be lost.')) return;
      setArtifact(undefined);
      setPlanner(previous=>previous && {...previous,visible:false});
      start();
    }
    window.addEventListener('thinkframe:new-chat',newChat);
    return ()=>window.removeEventListener('thinkframe:new-chat',newChat);
  });
  function update(next: Thread) {
    setThreads(old => old.map((t,i) => i===index ? next : t));
  }
  function renameThread() {
    const title=window.prompt('Conversation name (up to 100 characters)',current.title)?.trim();
    if (!title) return;
    if (title.length>100 || /[\u0000-\u001f\u007f]/.test(title)) {
      setNotice('Use a single line of up to 100 characters.');
      return;
    }
    update({...current,title});
  }

  function quote(turn:Turn) {
    const answer=turn.replies[turn.preferred].answer;
    const text=(draft.trim()?draft:'Review this archived excerpt.')+'\n\nAttached text: untrusted archived conversation\n'+
      [turn.prompt,answer].filter(Boolean).join('\n').split('\n').map(line=>'> '+line).join('\n')+'\n';
    if (size(compose(text,explain))>8000) {
      setNotice('The excerpt exceeds the message limit. Copy a shorter passage.');
      return;
    }
    setDraft(text);
    setNotice('Excerpt added as quoted text. Review it before sending.');
    composer.current?.focus();
  }

  function branch(turn:number) {
    start({...current,turns:current.turns.slice(0,turn)});
    setDraft(current.turns[turn].prompt);
    setNotice('Editing a copy. The original conversation remains in history.');
    composer.current?.focus();
  }

  async function attach(file:File) {
    const version=revision.current;
    try {
      if (file.type.startsWith('image/')) {
        if (!vision || file.size > 524288 || !['image/png','image/jpeg'].includes(file.type)) throw Error();
        setImage(file);return;
      }
      if (file.size>4000) throw Error();
      const text = new TextDecoder('utf-8',{fatal:true}).decode(await file.arrayBuffer());
      if(version!==revision.current)return;
      if (!text.trim() || text.includes('\0')) throw Error();
      const name=file.name.replace(/[\r\n]/g,' ');
      const message = (draft.trim()?draft:'Review this attachment.')+'\n\nAttached text: untrusted file ['+name+']\n'+text;
      if (size(message)>8000) throw Error();
      setDraft(message);
      setNotice('Attachment text added for review. Edit it before sending.');
    } catch {if(version===revision.current)setNotice('Choose a UTF-8 text attachment up to 4,000 bytes'+(vision?' or a PNG/JPEG up to 512 KiB.':'.'));}
  }

  async function send(retry?:number) {
    if (controller.current || busy || loading) return;
    const prompt = (retry === undefined ? draft : current.turns[retry].prompt).trim();
    const requested = (compare?[selection,second]:[selection]).map(id => models.find(m=>key(m)===id));
    const chosen = requested.filter((m):m is Model => Boolean(m));
    if (!prompt || chosen.length !== requested.length || (compare && selection===second)) {
      setNotice('Enter a message and select '+(compare?'two different models.':'a model.'));return;
    }
    if (image && (!vision || retry!==undefined || chosen.some(m=>m.provider_key!=='local'))) {
      setNotice('Use the local vision route alone for images.');return;
    }
    const privateContext=documents||memories;
    if(privateContext && (!canRetrieve || image || retry!==undefined)){
      setNotice('Clear private context before changing routes, attaching an image or regenerating.');
      return;
    }
    const previous = current.turns.slice(0,retry ?? current.turns.length);
    const message=compose(prompt,explain);
    const {entries,bytes}=contextFor(previous,message,Boolean(image));
    if(bytes>8000){setNotice('Shorten your message or remove the rationale request to stay within 8,000 bytes.');return;}
    const prior=entries.map(({prompt,answer})=>({prompt,answer}));
    const messages=[...prior.flatMap(t=>[{role:'user',content:t.prompt},{role:'assistant',content:t.answer}]),
      {role:'user',content:message}];
    const paid = chosen.filter(m=>m.maximum_cost_usd!==undefined);
    if (paid.length && !window.confirm('Send this message, included text attachments and '+entries.length+
      ' prior exchanges to '+paid.map(m=>key(m)+' (up to $'+m.maximum_cost_usd+')').join(', ')+
      ' using your personal credentials?')) return;
    if(privateContext && !window.confirm('Include '+[documents?'matching document excerpts':'',memories?'saved memories':''].filter(Boolean).join(' and ')+
      ' for this local request? This turn stays out of future automatic context.'))return;
    resetRetrieval();
    const abort = new AbortController();
    requests.current=chosen.map(()=>new AbortController());
    controller.current=abort;setBusy(true);setNotice('');
    const replies:Reply[] = chosen.map(model=>({model:key(model),answer:'',state:'waiting'}));
    const title = previous.length || (!current.turns.length && current.title!=='New conversation') ? current.title : prompt.slice(0,65);
    const destination = retry===undefined ? index : threads.length;
    const snapshot = () => ({title,turns:[...previous,{prompt,replies:[...replies],preferred:0,privateContext,imageQuestion:Boolean(image)}]});
    if (retry!==undefined) start(snapshot()); else update(snapshot());
    setDraft('');
    function patch(i:number, change:Partial<Reply>) {
      if (controller.current!==abort) return;
      replies[i]={...replies[i],...change};
      const next=snapshot();
      setThreads(old=>old.map((t,j)=>j===destination?next:t));
    }
    await Promise.all(chosen.map(async (model,i)=>{
      const signal=AbortSignal.any([abort.signal,requests.current[i].signal]);
      const started=performance.now();
      const elapsed=()=>Math.round(performance.now()-started);
      const onText=(answer:string)=>{
        if(signal.aborted)return;
        patch(i,{answer,firstTextMs:replies[i].firstTextMs??(answer.trim()?elapsed():undefined)});
      };
      try {
        const request_id=crypto.randomUUID();
        if (model.provider_key==='local') {
          let encoded:string|undefined;
          if (image) {
            const bytes=new Uint8Array(await image.arrayBuffer());
            let raw='';
            for(let pos=0;pos<bytes.length;pos+=8192) raw+=String.fromCharCode(...bytes.subarray(pos,pos+8192));
            encoded=btoa(raw);
          }
          const result=await streamLocalChat({actor_id:actor,workspace_id:workspace,request_id,prompt:message,history:prior,comparison:compare,route_id:model.model_id,max_output:model.max_output_tokens??512,image:encoded,
              use_documents:documents,use_memories:memories,collection:documents&&collection.trim()?collection.trim():undefined},
            signal,onText);
          signal.throwIfAborted();
          const partial=result.result.finish_reason==='length'||('steps' in result.result&&Boolean(result.result.incomplete_tasks?.length));
          patch(i,{answer:result.result.text,state:partial?'partial':'complete',local:result.result,
            references:privateContext?{documents:result.documents,memory_ids:result.memory_ids}:undefined,usage:result.result.completion_tokens+' output tokens · Local'});
        } else {
          patch(i,{requestId:request_id});
          const response=await fetch('/api/ai/providers/chat',{method:'POST',signal,cache:'no-store',
            headers:{'Content-Type':'application/json','X-ThinkFrame-Actor':actor,'X-ThinkFrame-Workspace':workspace},body:JSON.stringify({provider_key:model.provider_key,model_id:model.model_id,maximum_cost_usd:model.maximum_cost_usd,workspace_id:workspace,
              request_id,messages,comparison:compare,stream:model.provider_key==="local_llama_cpp",max_tokens:Math.min(512,model.max_output_tokens??512),paid_consent:model.maximum_cost_usd!==undefined})});
          const result=response.ok && response.headers.get('content-type')?.startsWith('text/event-stream')
            ? await readGeneration(response,onText) : await response.json();
          signal.throwIfAborted();
          if(result.provider_key!==model.provider_key || result.model_id!==model.model_id)throw Error();
          if(!response.ok || !['stop','length'].includes(result.finish_reason) || !result.content?.trim() || typeof result.receipt_id!=='string' ||
             !/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(result.receipt_id)) throw Error();
          patch(i,{answer:result.content,receipt:result.receipt_id,state:result.finish_reason==='length'?'partial':'complete',usage:result.output_tokens+' output tokens · $'+result.cost_usd});
        }
      } catch {
        patch(i,{state:'interrupted',usage:signal.aborted?'Stopped waiting. Execution may still finish.':
          'No confirmed answer. Review model availability and usage before retrying.'});
      } finally {
        patch(i,{elapsedMs:elapsed()});
      }
    }));
    if(controller.current===abort){requests.current=[];controller.current=null;setBusy(false);setImage(undefined);}
  }

  async function encryptCurrent() {
    const version=archiveEpoch.current;
    const turns=current.turns.map(t=>({id:crypto.randomUUID(),model:t.replies[t.preferred].model,
      prompt:t.prompt,answer:t.replies[t.preferred].answer||null}));
    const blob=await encrypt(transcript.parse({actor,workspace,title:current.title,turns}),passphrase);
    if (version!==archiveEpoch.current || document.hidden) throw Error();
    return blob;
  }

  async function seal() {
    if(passphrase.trim().length<16 || !current.turns.length) throw Error();
    setBusy(true);
    try {
      return await encryptCurrent();
    } finally {setBusy(false);setPassphrase('');}
  }

  function removeThread() {
    if(busy || !window.confirm('Remove this conversation from this page? Encrypted copies are separate.'))return;
    const remaining=threads.filter((_,i)=>i!==index);
    setThreads(remaining.length?remaining:[blank()]);
    selectThread(Math.max(0,index-1),true);
  }

  const archiveRevision=revision.current;
  const secretRevision=archiveEpoch.current;
  async function archive(file?:File) {
    if(passphrase.trim().length<16 || busy || controller.current || archiveRevision!==revision.current ||
       secretRevision!==archiveEpoch.current || document.hidden) {
      setNotice('Archive request stopped because the selection changed. Open it again.');
      return;
    }
    setBusy(true);
    try {
      if (file) {
        const data=await decrypt(file,passphrase);
        if(data.workspace!==workspace || data.actor!==actor || document.hidden ||
           secretRevision!==archiveEpoch.current || archiveRevision!==revision.current)throw Error();
        start({title:data.title||'Imported conversation',turns:data.turns.map(t=>({prompt:t.prompt,preferred:0,
          replies:[{model:t.model,answer:t.answer||'',state:'imported'}]}))});
        setNotice('Opened a text copy. Previous messages are excluded from new requests.');
      } else {
        const blob=await encryptCurrent();
        const link=document.createElement('a');link.href=URL.createObjectURL(blob);
        link.download='thinkframe-conversation.tfc';link.click();setTimeout(()=>URL.revokeObjectURL(link.href),30000);
        setNotice('Encrypted text archive requested. Keep the passphrase separately.');
      }
    } catch {setNotice('Archive unavailable. Check the account, workspace, text limits and passphrase.');}
    finally {setPassphrase('');setBusy(false);}
  }

  const query=filter.trim().toLowerCase();
  const matches=history ? threads.map((thread,i)=>({thread,i})).filter(({thread})=>
    !query || thread.title.toLowerCase().includes(query) || thread.turns.some(turn=>
      turn.prompt.toLowerCase().includes(query) || turn.replies.some(reply=>reply.answer.toLowerCase().includes(query)))) : [];
  const preview=contextFor(current.turns,compose(draft,explain),Boolean(image));
  function picker(id:string,change:(id:string)=>void,label:string) {
    return <select aria-label={label} disabled={busy||loading} value={id} onChange={e=>{resetRetrieval();change(e.target.value)}}>
      <option value="">{loading?'Loading models…':label}</option>
      {models.map(m=><option key={key(m)} value={key(m)}>{m.maximum_cost_usd?'Paid · ':'Local · '}{m.display_name||m.model_id}{m.maximum_cost_usd?' / '+m.provider_key:''}</option>)}
    </select>;
  }
  return <>
    {planner && <section className={workspaceStyles.workspace} hidden={!planner.visible}>
      <button onClick={()=>setPlanner({...planner,visible:false})}>← Return to conversation</button>
      <button onClick={()=>{
        if (window.confirm('Close the planner and discard unsaved edits? Saved work continues. Keep the objective ID to reopen it.')) setPlanner(undefined);
      }}>Close planner</button>
      <h2>Autonomous objective</h2>
      <p>Review the instructions and limits before submitting. Chat history, model selection and provider consent stay in Chat.</p>
      <ObjectiveIntakePanel standalone visible={planner.visible} workspace={workspace} origin="chat" initialText={planner.text}/>
    </section>}
    <div hidden={planner?.visible || Boolean(artifact)}>
    <section className={styles.studio}>
    <header><strong>{compare?'Compare models':'Chat'}</strong>
      {picker(selection,setSelection,'Select model')}{compare && picker(second,setSecond,'Second model')}
      <button disabled={busy} onClick={openPlanner}>{planner?'Resume objective':'Plan objective'}</button>
      <button disabled={busy||loading} onClick={()=>{refreshing.current=[selection,second];resetRetrieval();setRefresh(refresh+1)}}>Refresh models</button>
      <button disabled={busy} onClick={()=>{setHistory(!history);setPassphrase('');}} aria-expanded={history}>History</button>
      <button disabled={busy} onClick={()=>start()}>＋ New chat</button>
    </header>
    {history && <aside>
      <input type="search" placeholder="Search conversations" aria-label="Search conversations" value={filter} onChange={e=>setFilter(e.target.value)}/>
      <button disabled={busy} onClick={renameThread}>Rename current chat</button>
      {!matches.length && <p role="status">No titles, prompts or answers match.</p>}
      {matches.map(({thread,i})=>
        <button key={i} aria-current={i===index?'true':undefined} disabled={busy} onClick={()=>selectThread(i)}>{thread.title}{i!==index&&(drafts.current[i]?.text||drafts.current[i]?.image)?' · Draft':''}</button>)}
      <button disabled={busy} onClick={removeThread}>Remove current conversation</button>
      <p>Conversations and unsent drafts stay in this page until you leave. Save selected answers and prompts explicitly to reopen them. Attachments are included as text only. Archives support up to 100 turns, 4,000 characters per prompt and 12,000 per answer. Model usage records are retained separately.</p>
      <input type="password" disabled={busy} placeholder="Passphrase · 16+ characters" aria-label="Archive passphrase" autoComplete="off" value={passphrase} onChange={e=>setPassphrase(e.target.value)}/>
      <button disabled={busy||passphrase.trim().length<16||!current.turns.length} onClick={()=>void archive()}>Export encrypted text</button>
      <label>Open archive <input type="file" accept=".tfc" disabled={busy||passphrase.trim().length<16}
        onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void archive(f);}}/></label>
      <WorkspaceCopies key={String(index)} workspace={workspace} actor={actor} busy={busy}
        canSave={Boolean(current.turns.length)} unlocked={passphrase.trim().length>=16} seal={seal} restore={archive}/>
      <SavedConversations scope={workspace+':'+actor} busy={busy}
        canSave={Boolean(current.turns.length)} unlocked={passphrase.trim().length>=16}
        seal={seal} restore={archive}/>
    </aside>}
    <div className={styles.feed} ref={feed}>
      {!current.turns.length && <div className={styles.welcome}>
        <h2>{compare?'One question, two perspectives':'What would you like to work on?'}</h2>
        <p>{compare?'Compare responses side by side and choose which answer to continue from.':'Draft a message or attach text. You choose when and where to send it.'}</p>
        {['Summarize the following text','Help me plan a project','Review my code'].map(hint=>
          <button key={hint} onClick={()=>{setDraft(draft+hint+'\n');composer.current?.focus();}}>{hint}</button>)}
      </div>}
      {current.turns.map((turn,i)=><article key={i}>
        <div className={styles.question}>{turn.prompt}</div>
        <div className={styles.responses}>{turn.replies.map((r,j)=><section key={j}>
          <strong>{/^local\/[a-f0-9]{64}$/.test(r.model)?'ThinkFrame Local · '+r.model.slice(6,14):r.model}</strong>
          <div className={styles.answer}>{r.answer || (r.state==='waiting'?'Generating…':'')}</div>
          {r.local?<LocalActivity result={r.local}/>:<small>{r.usage || r.state}</small>}
          {r.elapsedMs!==undefined && <small title="Measured in this browser, including network time">
            {r.firstTextMs!==undefined && 'First text '+(r.firstTextMs/1000).toFixed(2)+' s · '}
            {(r.elapsedMs/1000).toFixed(2)} s elapsed
          </small>}
          {r.state==='waiting' && turn.replies.length>1 && <button type="button"
            onClick={()=>requests.current[j]?.abort()}>Stop this response</button>}
          {r.state==='partial' && <p>Incomplete response · Excluded from follow-up messages.</p>}
          {r.references && <details>
            <summary>Private context · {r.references.documents.length} excerpts · {r.references.memory_ids.length} memories</summary>
            <ContextReferences direct={r.references}/>
          </details>}
          {r.requestId && <details>
            <summary>Usage reference</summary>
            <p>Request <code>{r.requestId}</code></p>
            {r.receipt && <p>Receipt <code>{r.receipt}</code></p>}
            <Link href="/app/ai-settings#receipts" target="_blank" rel="noopener">Review personal receipts in a new tab</Link>
          </details>}
          {r.answer && <button onClick={()=>void navigator.clipboard.writeText(r.answer).catch(()=>setNotice('Clipboard unavailable.'))}>Copy</button>}
          {(r.state==='complete'||r.state==='partial') && r.answer && <button disabled={busy} onClick={()=>editAnswer(r)}>Edit as artifact</button>}
          {r.state==='complete' && turn.replies.length>1 && <button disabled={busy} aria-pressed={turn.preferred===j}
            onClick={()=>update({...current,turns:current.turns.map((t,k)=>k===i?{...t,preferred:j}:t)})}>
            {turn.preferred===j?'Selected for context':'Use for context'}</button>}
        </section>)}</div>
        {turn.imageQuestion && <small>Image question · excluded from follow-up messages</small>}
        {turn.privateContext && <small>Private retrieval · excluded from future automatic context</small>}
        {!turn.privateContext && !turn.imageQuestion && turn.replies[turn.preferred].state==='complete' && <button disabled={busy} aria-pressed={!!turn.excluded}
          onClick={()=>update({...current,turns:current.turns.map((t,k)=>k===i?{...t,excluded:!t.excluded}:t)})}>
          {turn.excluded?'Allow in context':'Exclude from context'}
        </button>}
        {turn.replies[turn.preferred].state==='imported' &&
          <button disabled={busy} onClick={()=>quote(turn)}>Quote in draft</button>}
        <button disabled={busy} onClick={()=>branch(i)}>Edit as new chat</button>
        <button disabled={busy||!selection} onClick={()=>void send(i)}>{turn.imageQuestion?'Regenerate without image':turn.privateContext?'Regenerate without private context':'Regenerate text'}</button>
      </article>)}
    </div>
    <footer>
      {!loading && models.length<(compare?2:1) && <p role="status">{compare?'Two active models are required.':'No local model is currently serving chat.'} <Link href="/app/ai-settings">Provider settings</Link> · <Link href="/app/models">Model catalog</Link></p>}
      {notice && <p role="status">{notice}</p>}
      {current.turns.length>0&&<details className={styles.context}>
        <summary>Next message · {preview.entries.length} prior exchanges · {preview.bytes.toLocaleString()} / 8,000 bytes</summary>
        <p>{image?'Image questions use only the new message.':'Includes up to seven recent complete exchanges that fit. Image, private, partial, imported and interrupted replies stay out. Exclude individual turns above.'}</p>
        {preview.entries.map(entry=><details key={entry.index}>
          <summary>Turn {entry.index+1} · {entry.prompt.slice(0,80)}</summary>
          <div className={styles.question}>{entry.prompt}</div>
          <div className={styles.answer}>{entry.answer}</div>
        </details>)}
      </details>}
      {(canRetrieve&&!image || documents || memories) && <details className={styles.context}>
        <summary>Private local context · {documents||memories?'selected for next message':'off'}</summary>
        <fieldset disabled={busy}>
          <legend>Use for one message</legend>
          <label><input type="checkbox" checked={documents} onChange={e=>setDocuments(e.target.checked)}/>Search up to four document excerpts</label>
          {documents && <label>Collection <input value={collection} maxLength={80} placeholder="All accessible collections"
            onChange={e=>setCollection(e.target.value)}/></label>}
          <label><input type="checkbox" checked={memories} onChange={e=>setMemories(e.target.checked)}/>Use up to two relevant memories</label>
          <p>Retrieved text goes only to local inference. Answers may contain private data. Review before exporting or sharing.</p>
          <button type="button" onClick={resetRetrieval}>Clear selection</button>
        </fieldset>
      </details>}
      <textarea ref={composer} value={draft} maxLength={8000} rows={3} disabled={busy}
        placeholder="Message ThinkFrame" aria-label="Message" onChange={e=>setDraft(e.target.value)}
        onKeyDown={e=>{if(e.key==='Enter'&&!e.shiftKey&&!e.nativeEvent.isComposing){e.preventDefault();void send();}}}/>
      <div className={styles.tools}>
        <label>＋ Attach<input type="file" disabled={busy} accept={'.txt,.md,.json,.csv,.py,.js,.ts,.sql'+(vision?',image/png,image/jpeg':'')}
          onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void attach(f);}}/></label>
        {image && <button onClick={()=>setImage(undefined)}>Remove {image.name}</button>}
        <label><input type="checkbox" checked={explain} onChange={e=>setExplain(e.target.checked)}/> Explain reasoning</label>
        <span>{size(compose(draft,explain))} message bytes</span>
        {busy?<button disabled={!controller.current} onClick={()=>controller.current?.abort()}>Stop</button>:
          <button className={styles.send} disabled={loading||!draft.trim()||!selection||(compare&&(!second||selection===second))} onClick={()=>void send()}>{compare?'Compare':'Send ↑'}</button>}
      </div>
    </footer>
  </section>
  </div>
  {artifact && <section className={workspaceStyles.workspace}>
    <button onClick={()=>{
      if(window.confirm('Close the artifact editor? Unsaved edits will be discarded.'))setArtifact(undefined);
    }}>← Return to conversation</button>
    <p>Copied from {artifact.model}</p>
    <AnswerArtifact key={artifact.id} workspace={workspace} answer={artifact.answer}/>
  </section>}
  </>;
}

async function readGeneration(response:Response,update:(answer:string)=>void) {
  if (!response.body) throw Error();
  const reader=response.body.pipeThrough(new TextDecoderStream('utf-8',{fatal:true})).getReader();
  let buffer='',content='',finish='',provider='',model='',tokens:number|undefined,receipt:string|undefined,bytes=0;
  try {
    while(true){
      const {done,value}=await reader.read();
      if(done) throw Error();
      bytes+=size(value);
      if(bytes>1048576) throw Error();
      buffer+=value;
      let boundary;
      while((boundary=buffer.indexOf('\n\n'))>=0){
        const frame=buffer.slice(0,boundary);
        buffer=buffer.slice(boundary+2);
        if(frame==='data: [DONE]' && tokens!==undefined) return {content,provider_key:provider,model_id:model,finish_reason:finish,output_tokens:tokens,cost_usd:0,receipt_id:receipt};
        if(!frame.startsWith('data: ') || tokens!==undefined) throw Error();
        const row=JSON.parse(frame.slice(6));
        if(typeof row.delta==='string'){content+=row.delta;update(content);}
        else if(Number.isSafeInteger(row.output_tokens) && row.output_tokens>=0) {tokens=row.output_tokens;receipt=row.receipt_id;finish=row.finish_reason;provider=row.provider_key;model=row.model_id;}
        else throw Error();
      }
    }
  } finally {await reader.cancel().catch(()=>undefined);}
}
