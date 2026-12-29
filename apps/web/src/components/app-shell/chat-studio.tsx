'use client';

import { useEffect, useRef, useState } from 'react';
import Link from 'next/link';
import { streamLocalChat } from '@/lib/local-token-stream';
import { decrypt, encrypt, transcript } from './conversation-archive';
import ObjectiveIntakePanel from './objective-intake-panel';
import SavedConversations from './saved-conversations';
import AnswerArtifact from './answer-artifact';
import workspaceStyles from '@/app/app/[module]/workspace.module.css';
import styles from './chat-studio.module.css';

type Model = {provider_key: string; model_id: string; maximum_cost_usd?: number};
type Reply = {model: string; answer: string; state: 'waiting'|'complete'|'interrupted'|'imported'; usage?: string};
type Turn = {prompt: string; replies: Reply[]; preferred: number};
type Thread = {title: string; turns: Turn[]};
const blank = (): Thread => ({title:'New conversation',turns:[]});
const key = (model: Model) => model.provider_key + '/' + model.model_id;
const size = (text: string) => new TextEncoder().encode(text).length;

export default function ChatStudio({workspace,actor,stream,vision,compare}: {
  workspace:string;actor:string;stream:boolean;vision:boolean;compare:boolean;
}) {
  const [threads,setThreads] = useState<Thread[]>([blank()]);
  const [index,setIndex] = useState(0);
  const current = threads[index];
  const [draft,setDraft] = useState('');
  const [models,setModels] = useState<Model[]>([]);
  const [selection,setSelection] = useState('');
  const [second,setSecond] = useState('');
  const [image,setImage] = useState<File>();
  const [explain,setExplain] = useState(false);
  const [notice,setNotice] = useState('');
  const [busy,setBusy] = useState(false);
  const [loading,setLoading] = useState(true);
  const [filter,setFilter] = useState('');
  const [passphrase,setPassphrase] = useState('');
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
  const controller = useRef<AbortController | null>(null);
  const composer = useRef<HTMLTextAreaElement>(null);
  const feed = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const abort = new AbortController();
    setLoading(true);
    setNotice('');
    void fetch('/api/ai/providers/models',{cache:'no-store',signal:abort.signal})
      .then(async response => {
        if (!response.ok) throw Error();
        const {models} = await response.json();
        if (!Array.isArray(models)) throw Error();
        return models.filter((model:Model)=>model && typeof model.model_id==='string' &&
          ((model.provider_key==='local_llama_cpp' && model.maximum_cost_usd===undefined) ||
          (['openai','anthropic','compatible','openrouter','gemini'].includes(model.provider_key)
            && typeof model.maximum_cost_usd==='number' && model.maximum_cost_usd>0))) as Model[];
       }).catch(() => {
        if(!abort.signal.aborted) setNotice('Model discovery failed. Refresh models to retry.');
        return [] as Model[];
      }).then(values => {
        if (abort.signal.aborted) return;
        const available: Model[] = stream ? [{provider_key:'local',model_id:'thinkframe-local'},...values] : values;
        setModels(available);
        setSelection(available.find(m => m.maximum_cost_usd === undefined) ?
          key(available.find(m => m.maximum_cost_usd === undefined)!) : '');
        setSecond('');
        setLoading(false);
      });
    return () => abort.abort();
  },[stream,refresh]);

  useEffect(() => () => controller.current?.abort(),[]);
  useEffect(() => {
    if (busy && feed.current) feed.current.scrollTop = feed.current.scrollHeight;
  },[busy,current]);

  function selectThread(which:number) {
    setIndex(which);setPassphrase('');setDraft('');setImage(undefined);setNotice('');setHistory(false);
  }
  function start(thread:Thread = blank()) {
    setThreads(old => [...old,thread]);selectThread(threads.length);
  }
  useEffect(()=>{
    function newChat(){
      if(busy || controller.current)return;
      if(artifact && !window.confirm('Close this artifact draft and open a new chat? Unsaved edits will be lost.')) return;
      if(draft && !window.confirm('Discard the unsent message and start a new chat?'))return;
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
  function branch(turn:number) {
    start({...current,turns:current.turns.slice(0,turn)});
    setDraft(current.turns[turn].prompt);
    setNotice('Editing a copy. The original conversation remains in history.');
    composer.current?.focus();
  }

  async function attach(file:File) {
    try {
      if (file.type.startsWith('image/')) {
        if (!vision || file.size > 524288 || !['image/png','image/jpeg'].includes(file.type)) throw Error();
        setImage(file);return;
      }
      if (file.size>4000) throw Error();
      const text = new TextDecoder('utf-8',{fatal:true}).decode(await file.arrayBuffer());
      if (!text.trim() || text.includes('\0')) throw Error();
      const message = draft+'\n\n['+file.name+']\n'+text;
      if (size(message)>8000) throw Error();
      setDraft(message);
      setNotice('Attachment text added for review. Edit it before sending.');
    } catch {setNotice('Choose a UTF-8 text attachment up to 4,000 bytes'+(vision?' or a PNG/JPEG up to 512 KiB.':'.'));}
  }

  async function send(retry?:number) {
    if (controller.current || busy) return;
    const prompt = (retry === undefined ? draft : current.turns[retry].prompt).trim();
    const requested = (compare?[selection,second]:[selection]).map(id => models.find(m=>key(m)===id));
    const chosen = requested.filter((m):m is Model => Boolean(m));
    if (!prompt || chosen.length !== requested.length || (compare && selection===second)) {
      setNotice('Enter a message and select '+(compare?'two different models.':'a model.'));return;
    }
    if (image && (retry!==undefined || chosen.some(m=>m.provider_key!=='local'))) {
      setNotice('Use the local vision route alone for images.');return;
    }
    const previous = current.turns.slice(0,retry ?? current.turns.length);
    const context = previous.flatMap(t => {
      const reply = t.replies[t.preferred];
      return reply.state==='complete' ? [{role:'user',content:t.prompt},{role:'assistant',content:reply.answer}] : [];
    });
    const message = prompt+(explain?'\nExplain your conclusion with a concise rationale, evidence and assumptions.':'');
    const messages = [...context,{role:'user',content:message}];
    const input = context.length ? messages.map(m=>m.role+'\n'+m.content).join('\n\n') : message;
    if (size(input)>8000) { setNotice('The conversation exceeds 8,000 bytes. Start a new chat or shorten the message.');return; }
    const paid = chosen.filter(m=>m.maximum_cost_usd!==undefined);
    if (paid.length && !window.confirm('Send this message, included text attachments and '+context.length/2+
      ' prior exchanges to '+paid.map(m=>key(m)+' (up to $'+m.maximum_cost_usd+')').join(', ')+
      ' using your personal credentials?')) return;
    const abort = new AbortController();
    controller.current=abort;setBusy(true);setNotice('');
    const replies:Reply[] = chosen.map(model=>({model:key(model),answer:'',state:'waiting'}));
    const title = previous.length ? current.title : prompt.slice(0,65);
    const destination = retry===undefined ? index : threads.length;
    const snapshot = () => ({title,turns:[...previous,{prompt,replies:[...replies],preferred:0}]});
    if (retry!==undefined) start(snapshot()); else update(snapshot());
    setDraft('');
    function patch(i:number, change:Partial<Reply>) {
      if (controller.current!==abort) return;
      replies[i]={...replies[i],...change};
      const next=snapshot();
      setThreads(old=>old.map((t,j)=>j===destination?next:t));
    }
    await Promise.all(chosen.map(async (model,i)=>{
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
          const result=await streamLocalChat({workspace_id:workspace,request_id,prompt:input,max_output:512,image:encoded},
            abort.signal,answer=>patch(i,{answer}));
          patch(i,{answer:result.result.text,state:'complete',usage:result.result.completion_tokens+' output tokens · Local'});
        } else {
          const response=await fetch('/api/ai/providers/chat',{method:'POST',signal:abort.signal,cache:'no-store',
            headers:{'Content-Type':'application/json'},body:JSON.stringify({provider_key:model.provider_key,model_id:model.model_id,maximum_cost_usd:model.maximum_cost_usd,workspace_id:workspace,
              request_id,messages,stream:model.provider_key==="local_llama_cpp",max_tokens:512,paid_consent:model.maximum_cost_usd!==undefined})});
          const result=response.ok && response.headers.get('content-type')?.startsWith('text/event-stream')
            ? await readGeneration(response,answer=>patch(i,{answer})) : await response.json();
          if(!response.ok || !result.content?.trim()) throw Error();
          patch(i,{answer:result.content,state:'complete',usage:result.output_tokens+' output tokens · $'+result.cost_usd});
        }
      } catch {
        patch(i,{state:'interrupted',usage:abort.signal.aborted?'Stopped waiting. Execution may still finish.':
          'No confirmed answer. Review model availability and usage before retrying.'});
      }
    }));
    if(controller.current===abort){controller.current=null;setBusy(false);setImage(undefined);}
  }

  async function seal() {
    if(passphrase.trim().length<16 || !current.turns.length) throw Error();
    setBusy(true);
    try {
        const turns=current.turns.map(t=>({id:crypto.randomUUID(),model:t.replies[t.preferred].model,
          prompt:t.prompt,answer:t.replies[t.preferred].answer||null}));
        return await encrypt(transcript.parse({actor,workspace,title:current.title,turns}),passphrase);
    } finally {setBusy(false);setPassphrase('');}
  }

  function removeThread() {
    if(busy || !window.confirm('Remove this conversation from this page? Encrypted copies are separate.'))return;
    const remaining=threads.filter((_,i)=>i!==index);
    setThreads(remaining.length?remaining:[blank()]);
    selectThread(Math.max(0,index-1));
  }

  async function archive(file?:File) {
    if(passphrase.trim().length<16 || busy) return;
    setBusy(true);
    try {
      if (file) {
        const data=await decrypt(file,passphrase);
        if(data.workspace!==workspace || data.actor!==actor)throw Error();
        start({title:data.title||'Imported conversation',turns:data.turns.map(t=>({prompt:t.prompt,preferred:0,
          replies:[{model:t.model,answer:t.answer||'',state:'imported'}]}))});
        setNotice('Opened a text copy. Previous messages are excluded from new requests.');
      } else {
        const blob=await seal();
        const link=document.createElement('a');link.href=URL.createObjectURL(blob);
        link.download='thinkframe-conversation.tfc';link.click();setTimeout(()=>URL.revokeObjectURL(link.href),30000);
        setNotice('Encrypted text archive requested. Keep the passphrase separately.');
      }
    } catch {setNotice('Archive unavailable. Check the account, workspace, text limits and passphrase.');}
    finally {setPassphrase('');setBusy(false);}
  }

  function picker(id:string,change:(id:string)=>void,label:string) {
    return <select aria-label={label} disabled={busy||loading} value={id} onChange={e=>change(e.target.value)}>
      <option value="">{loading?'Loading models…':label}</option>
      {models.map(m=><option key={key(m)} value={key(m)}>{m.maximum_cost_usd?'Paid · ':'Local · '}{m.model_id}{m.maximum_cost_usd?' / '+m.provider_key:''}</option>)}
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
      <button disabled={busy||loading} onClick={()=>setRefresh(refresh+1)}>Refresh models</button>
      <button disabled={busy} onClick={()=>{setHistory(!history);setPassphrase('');}} aria-expanded={history}>History</button>
      <button disabled={busy} onClick={()=>start()}>＋ New chat</button>
    </header>
    {history && <aside>
      <input type="search" placeholder="Search conversations" aria-label="Search conversations" value={filter} onChange={e=>setFilter(e.target.value)}/>
      {threads.map((thread,i)=>[thread.title,...thread.turns.map(t=>t.prompt)].join(' ').toLowerCase().includes(filter.toLowerCase()) &&
        <button key={i} disabled={busy} onClick={()=>selectThread(i)}>{thread.title}</button>)}
      <button disabled={busy} onClick={removeThread}>Remove current conversation</button>
      <p>Conversations stay in this page until you leave. Save selected answers and prompts explicitly to reopen them. Attachments are included as text only. Archives support up to 100 turns, 4,000 characters per prompt and 12,000 per answer. Model usage records are retained separately.</p>
      <input type="password" placeholder="Passphrase · 16+ characters" aria-label="Archive passphrase" autoComplete="off" value={passphrase} onChange={e=>setPassphrase(e.target.value)}/>
      <button disabled={busy||passphrase.trim().length<16||!current.turns.length} onClick={()=>void archive()}>Export encrypted text</button>
      <label>Open archive <input type="file" accept=".tfc" disabled={busy||passphrase.trim().length<16}
        onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void archive(f);}}/></label>
      <SavedConversations scope={workspace+':'+actor} busy={busy}
        canSave={Boolean(current.turns.length)} unlocked={passphrase.trim().length>=16}
        seal={seal} restore={archive}/>
    </aside>}
    <div className={styles.feed} ref={feed}>
      {!current.turns.length && <div className={styles.welcome}>
        <h2>{compare?'One question, two perspectives':'What would you like to work on?'}</h2>
        <p>{compare?'Compare responses side by side and choose which answer to continue from.':'Draft a message or attach text. You choose when and where to send it.'}</p>
        {['Summarize the following text','Help me plan a project','Review my code'].map(hint=>
          <button key={hint} onClick={()=>{setDraft(hint+'\n');composer.current?.focus();}}>{hint}</button>)}
      </div>}
      {current.turns.map((turn,i)=><article key={i}>
        <div className={styles.question}>{turn.prompt}</div>
        <div className={styles.responses}>{turn.replies.map((r,j)=><section key={j}>
          <strong>{r.model}</strong>
          <div className={styles.answer}>{r.answer || (r.state==='waiting'?'Generating…':'')}</div>
          <small>{r.usage || r.state}</small>
          {r.answer && <button onClick={()=>void navigator.clipboard.writeText(r.answer).catch(()=>setNotice('Clipboard unavailable.'))}>Copy</button>}
          {r.state==='complete' && r.answer && <button disabled={busy} onClick={()=>editAnswer(r)}>Edit as artifact</button>}
          {r.state==='complete' && turn.replies.length>1 && <button disabled={busy} aria-pressed={turn.preferred===j}
            onClick={()=>update({...current,turns:current.turns.map((t,k)=>k===i?{...t,preferred:j}:t)})}>
            {turn.preferred===j?'Selected for context':'Use for context'}</button>}
        </section>)}</div>
        <button disabled={busy} onClick={()=>branch(i)}>Edit as new chat</button>
        <button disabled={busy||!selection} onClick={()=>void send(i)}>Regenerate text</button>
      </article>)}
    </div>
    <footer>
      {!loading && models.length<(compare?2:1) && <p role="status">{compare?'Two active models are required.':'No local model is currently serving chat.'} <Link href="/app/ai-settings">Provider settings</Link> · <Link href="/app/models">Model catalog</Link></p>}
      {notice && <p role="status">{notice}</p>}
      <textarea ref={composer} value={draft} maxLength={8000} rows={3} disabled={busy}
        placeholder="Message ThinkFrame" aria-label="Message" onChange={e=>setDraft(e.target.value)}
        onKeyDown={e=>{if(e.key==='Enter'&&!e.shiftKey&&!e.nativeEvent.isComposing){e.preventDefault();void send();}}}/>
      <div className={styles.tools}>
        <label>＋ Attach<input type="file" disabled={busy} accept={'.txt,.md,.json,.csv,.py,.js,.ts,.sql'+(vision?',image/png,image/jpeg':'')}
          onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void attach(f);}}/></label>
        {image && <button onClick={()=>setImage(undefined)}>Remove {image.name}</button>}
        <label><input type="checkbox" checked={explain} onChange={e=>setExplain(e.target.checked)}/> Explain reasoning</label>
        <span>{size(draft)} bytes</span>
        {busy?<button disabled={!controller.current} onClick={()=>controller.current?.abort()}>Stop</button>:
          <button className={styles.send} disabled={!draft.trim()||!selection||(compare&&(!second||selection===second))} onClick={()=>void send()}>{compare?'Compare':'Send ↑'}</button>}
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
  let buffer='',content='',tokens:number|undefined,bytes=0;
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
        if(frame==='data: [DONE]' && tokens!==undefined) return {content,output_tokens:tokens,cost_usd:0};
        if(!frame.startsWith('data: ') || tokens!==undefined) throw Error();
        const row=JSON.parse(frame.slice(6));
        if(typeof row.delta==='string'){content+=row.delta;update(content);}
        else if(Number.isSafeInteger(row.output_tokens) && row.output_tokens>=0) tokens=row.output_tokens;
        else throw Error();
      }
    }
  } finally {await reader.cancel().catch(()=>undefined);}
}
