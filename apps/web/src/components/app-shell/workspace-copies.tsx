'use client';

import {useRef,useState,useEffect} from 'react';
import {z} from 'zod';

const receipt=z.object({
  enabled:z.boolean(),
  copies:z.array(z.object({id:z.string().uuid(),created_at:z.string().datetime({offset:true}),
    bytes:z.number().int().min(80).max(1048576)})).max(20),
  ciphertext:z.string().max(1398104).nullable(),
});

async function encode(blob:Blob){
  if(blob.size>1048576)throw new RangeError();
  const bytes=new Uint8Array(await blob.arrayBuffer());
  let data='';
  for(let start=0;start<bytes.length;start+=8192)data+=String.fromCharCode(...bytes.subarray(start,start+8192));
  return btoa(data);
}

export default function WorkspaceCopies({workspace,actor,busy,canSave,unlocked,seal,restore}:{
  workspace:string;actor:string;busy:boolean;canSave:boolean;unlocked:boolean;
  seal:()=>Promise<Blob>;restore:(file:File)=>Promise<void>;
}){
  const [entries,setEntries]=useState<z.infer<typeof receipt>['copies']>();
  const [enabled,setEnabled]=useState(false);
  const [notice,setNotice]=useState('');
  const [pending,setPending]=useState(false);
  const request=useRef<AbortController|null>(null);
  useEffect(()=>()=>request.current?.abort(),[]);
  async function run(action:'list'|'save'|'read'|'delete',id?:string){
    if(busy||request.current)return;
    if(action==='save'&&!window.confirm('Store an encrypted text copy of this chat in your current workspace until deleted? Your passphrase stays on this device.'))return;
    if(action==='delete'&&!window.confirm('Permanently delete this workspace copy? This leaves your device copies intact.'))return;
    const controller=new AbortController();
    request.current=controller;
    setPending(true);setNotice('Updating private copies…');
    try{
      const ciphertext=action==='save'?await encode(await seal()):undefined;
      const response=await fetch('/api/ai/chat-copies',{method:'POST',cache:'no-store',signal:controller.signal,
        headers:{'Content-Type':'application/json'},body:JSON.stringify({
          workspace_id:workspace,actor_id:actor,id,action,ciphertext,confirm:action==='save'||action==='delete',
        })});
      if(!response.ok)throw Error();
      const value=receipt.parse(await response.json());
      if(controller.signal.aborted)return;
      setEntries(value.copies);setEnabled(value.enabled);
      if(action==='read'){
        if(!value.ciphertext)throw Error();
        const bytes=Uint8Array.from(atob(value.ciphertext),c=>c.charCodeAt(0));
        if(bytes.length!==value.copies.find(entry=>entry.id===id)?.bytes)throw Error();
        await restore(new File([bytes],'conversation.tfc'));
      }
      setNotice(action==='save'?'Encrypted text saved. Keep your passphrase separately.':
        action==='delete'?'Workspace copy deleted.':value.enabled?'':'New workspace copies are disabled.');
    }catch(error){
      setEnabled(false);
      setNotice(error instanceof RangeError?'Workspace copies are limited to 1 MiB. Use encrypted file export.':
        'Copy operation unconfirmed. Refresh before retrying.');
    }finally{request.current=null;setPending(false);}
  }
  return <fieldset disabled={busy||pending}>
    <legend>Private workspace copies</legend>
    <button onClick={()=>void run('list')}>{entries?'Refresh':'View encrypted copies'}</button>
    {entries&&<>
      <p>{entries.length}/20 · 1 MiB each. Only your account can retrieve these encrypted files with active membership. The server stores the size and date.</p>
      {enabled&&<button disabled={!canSave||!unlocked||entries.length>=20} onClick={()=>void run('save',crypto.randomUUID())}>
        Save encrypted copy to workspace
      </button>}
      {entries.map(entry=><div key={entry.id}>
        <time dateTime={entry.created_at}>{new Date(entry.created_at).toLocaleString()}</time> · {Math.ceil(entry.bytes/1024)} KiB
        <button disabled={!unlocked} onClick={()=>void run('read',entry.id)}>Open with passphrase</button>
        <button onClick={()=>void run('delete',entry.id)}>Delete workspace copy</button>
      </div>)}
    </>}
    <p role="status">{notice}</p>
  </fieldset>;
}
