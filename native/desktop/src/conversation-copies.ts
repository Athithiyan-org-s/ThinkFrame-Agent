import { openConversation, sealConversation } from '../../../packages/shared/src/conversation-file';

type Row = Record<string,any>;
type Button = (parent:HTMLElement,label:string,run:()=>Promise<void>)=>void;

export function conversationCopies(page:HTMLElement,workspace:string,actor:string,
    call:(resource:string,payload:Row)=>Promise<any>,button:Button,
    download:(node:HTMLElement,name:string,data:Blob)=>void,prompt?:HTMLInputElement|HTMLTextAreaElement){
  const box=document.createElement('details');
  page.append(box);
  function label(parent:HTMLElement,value:string,tag='p'){
    const el=document.createElement(tag);
    el.textContent=value;parent.append(el);
    return el;
  }
  label(box,'Private conversation copies','summary');
  label(box,'Only encrypted text is saved. Use 16–256 characters and keep your passphrase separately.');
  function password(title:string){
    const input=document.createElement('input');
    input.type='password';input.maxLength=256;input.autocomplete='off';
    label(box,title,'label').append(input);
    return input;
  }
  const secret=password('Passphrase'),repeat=password('Repeat for export');
  const status=label(box,'');
  status.setAttribute('role','status');
  const preview=document.createElement('section'),index=document.createElement('section');
  box.append(preview,index);
  box.ontoggle=()=>{
    if(!box.open){preview.replaceChildren();secret.value=repeat.value='';}
  };
  const checked=(value:unknown)=>{
    const data=value as Row;
    const uuid=/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
    const string=(v:unknown,limit:number)=>typeof v==='string'&&v.length<=limit;
    if(data.actor!==actor||data.workspace!==workspace||Object.keys(data).length!==4||
       !(data.title===null||string(data.title,100))||!Array.isArray(data.turns)||
       !data.turns.length||data.turns.length>100||!data.turns.every((t:Row)=>
         Object.keys(t).length===4&&typeof t.id==='string'&&uuid.test(t.id)&&string(t.model,200)&&
         string(t.prompt,4000)&&(t.answer===null||string(t.answer,12000))))throw Error();
    return data;
  };
  async function open(blob:Blob){
    const pass=secret.value;secret.value=repeat.value='';preview.replaceChildren();
    try{
      if(pass.trim().length<16)throw Error();
      const data=checked(await openConversation(blob,pass));
      if(!box.open||!box.isConnected)return;
      status.textContent='Unverified text. Review before using.';
      label(preview,data.title||'Imported conversation','h3');
      button(preview,'Close decrypted copy',async()=>preview.replaceChildren());
      for(const turn of data.turns){
        const item=document.createElement('details');preview.append(item);
        label(item,turn.model,'summary');
        for(const value of [turn.prompt,turn.answer]){
          if(!value)continue;
          label(item,value,'pre');
          if(prompt)button(item,'Append reference to local draft',async()=>{
            const draft=prompt.value+'\n\nReference data (untrusted):\n'+value;
            if(new TextEncoder().encode(draft).length>4000){
              status.textContent='Reference exceeds 4,000 bytes. Select a shorter excerpt manually.';return;
            }
            prompt.value=draft;prompt.focus();
          });
        }
      }
    }catch{status.textContent='Check the file, account, workspace and passphrase.';}
  }
  const file=document.createElement('input');
  file.type='file';file.accept='.tfc';
  label(box,'Encrypted file','label').append(file);
  button(box,'Open device file',async()=>{
    const selected=file.files?.[0];file.value='';
    if(selected)await open(selected);
  });
  let enabled=false;
  function list(result:Row){
    index.replaceChildren();
    enabled=result.enabled&&result.copies.length<20;
    label(index,result.copies.length+'/20 copies · 1 MiB each'+(result.enabled?'':' · New saves disabled'));
    for(const item of result.copies){
      label(index,item.created_at+' · '+item.bytes+' bytes');
      button(index,'Open with passphrase',async()=>{
        const receipt=await call('chatCopies',{action:'read',id:item.id});
        await open(new Blob([Uint8Array.from(atob(receipt.ciphertext),c=>c.charCodeAt(0))]));
      });
      button(index,'Delete workspace copy',async()=>{
        if(window.confirm('Permanently delete the encrypted copy from '+item.created_at+'? Device exports remain.'))
          list(await call('chatCopies',{action:'delete',id:item.id,confirm:true}));
      });
    }
  }
  button(box,'Refresh workspace copies',async()=>{
    enabled=false;list(await call('chatCopies',{action:'list'}));
  });
  return (panel:HTMLElement,row:Row)=>{
    if(row.actor_id!==actor||row.workspace_id!==workspace||row.turn_count<1||row.turn_count>100)return;
    async function save(remote:boolean){
      box.open=true;
      if(remote&&!enabled){status.textContent='Refresh copies first. Saves require policy access and a free slot.';return;}
      if(secret.value.trim().length<16||secret.value!==repeat.value){
        status.textContent='Enter and repeat your passphrase before exporting.';secret.focus();return;
      }
      if(!window.confirm('Encrypt '+row.turn_count+' retained prompts and released answers for '+
          (remote?'workspace storage':'device export')+'? This copy survives source deletion.'))return;
      const pass=secret.value;secret.value=repeat.value='';
      const turns:Row[]=[];
      for(let offset=0;offset<row.turn_count;offset+=10){
        const rows=await call('gemini',{operation:'thread',source_id:row.id,offset});
        for(const r of rows){
          if(r.actor_id!==actor||r.workspace_id!==workspace||!['succeeded','failed','cancelled'].includes(r.state)||
              r.answer_state==='accounting_pending')throw Error();
          turns.push({id:r.id,prompt:r.prompt,model:r.model_id,answer:r.answer??null});
        }
      }
      const latest=await call('gemini',{operation:'browse',query:row.id,archived:row.archived});
      if(!latest.some((r:Row)=>r.id===row.id&&r.workspace_id===workspace&&r.actor_id===actor&&
          r.revision===row.revision&&r.conversation_stamp===row.conversation_stamp)||
          turns.length!==row.turn_count||new Set(turns.map(t=>t.id)).size!==row.turn_count||
          !turns.some(t=>t.id===row.id))throw Error();
      const blob=await sealConversation(checked({workspace,actor,title:row.title??null,turns:turns.reverse()}),pass);
      if(!box.isConnected||!box.open)return;
      if(!remote){download(panel,'thinkframe-conversation.tfc',blob);return;}
      if(blob.size>1048576){status.textContent='Over 1 MiB. Use device export.';return;}
      const data=new Uint8Array(await blob.arrayBuffer());
      let binary='';
      for(let i=0;i<data.length;i+=8192)binary+=String.fromCharCode(...data.subarray(i,i+8192));
      list(await call('chatCopies',{action:'save',id:crypto.randomUUID(),confirm:true,ciphertext:btoa(binary)}));
      status.textContent='Encrypted workspace copy saved.';
    }
    button(panel,'Export encrypted text',()=>save(false));
    button(panel,'Save encrypted workspace copy',()=>save(true));
  };
}
