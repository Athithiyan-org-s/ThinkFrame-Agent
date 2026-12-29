'use client';

import { useEffect, useState } from 'react';

// Only encrypted .tfc blobs and local timestamps enter IndexedDB. No titles,
// model names, passphrases, authorization or execution records are stored.
type Entry = {id:string; created:number; ciphertext:Blob};
const limit = 20;

async function access(scope:string, action:'list'|'save'|'delete', id?:string, ciphertext?:Blob) {
  return new Promise<Entry[]>((resolve,reject)=>{
    const request=indexedDB.open('thinkframe.conversations.v1',1);
    request.onupgradeneeded=()=>request.result.createObjectStore('archives');
    request.onerror=()=>reject(request.error);
    request.onblocked=()=>reject(Error());
    request.onsuccess=()=>{
      const db=request.result;
      const tx=db.transaction('archives',action==='list'?'readonly':'readwrite');
      const store=tx.objectStore('archives');
      const read=store.get(scope);
      let entries:Entry[]=[];
      tx.onabort=()=>{db.close();reject(tx.error);};
      tx.oncomplete=()=>{db.close();resolve(entries);};
      read.onsuccess=()=>{
        entries=read.result??[];
        if(action==='list')return;
        if(action==='save'){
          if(entries.length>=limit||!ciphertext){tx.abort();return;}
          entries.unshift({id:crypto.randomUUID(),created:Date.now(),ciphertext});
        }else entries=entries.filter(entry=>entry.id!==id);
        if(entries.length)store.put(entries,scope);
        else store.delete(scope);
      };
    };
  });
}

export default function SavedConversations({scope,busy,unlocked,canSave,seal,restore}:{
  scope:string;busy:boolean;unlocked:boolean;canSave:boolean;
  seal:()=>Promise<Blob>;restore:(file:File)=>Promise<void>;
}){
  const [entries,setEntries]=useState<Entry[]>([]);
  const [pending,setPending]=useState(true);
  const [notice,setNotice]=useState('');
  useEffect(()=>{
    let current=true;
    access(scope,'list').then(list=>{if(current)setEntries(list);})
      .catch(()=>{if(current)setNotice('Browser storage unavailable. Use file export instead.');})
      .finally(()=>{if(current)setPending(false);});
    return ()=>{current=false;};
  },[scope]);
  async function change(id?:string){
    if(pending||busy)return;
    if(id&&!window.confirm('Delete this encrypted copy from this browser? This cannot be undone.'))return;
    setPending(true);
    try{
      const data=id?undefined:await seal();
      setEntries(await access(scope,id?'delete':'save',id,data));
      setNotice(id?'Deleted the browser copy.':'Saved an encrypted copy. Keep the passphrase separately.');
    }catch{setNotice('Could not update saved copies. Check archive limits and browser storage.');}
    finally{setPending(false);}
  }
  return <fieldset disabled={pending||busy}>
    <legend>Encrypted copies on this device · {entries.length}/{limit}</legend>
    <button disabled={!canSave||!unlocked||entries.length>=limit} onClick={()=>void change()}>Save encrypted copy</button>
    {notice&&<p role="status">{notice}</p>}
    {entries.map(entry=><div key={entry.id}>
      <time dateTime={new Date(entry.created).toISOString()}>{new Date(entry.created).toLocaleString()}</time>
      <button disabled={!unlocked} onClick={()=>void restore(new File([entry.ciphertext],'conversation.tfc'))}>Open with passphrase</button>
      <button onClick={()=>void change(entry.id)}>Delete copy</button>
    </div>)}
  </fieldset>;
}
