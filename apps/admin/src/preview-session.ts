// Isolated loopback development only. The encrypted envelope belongs to a
// single tab. Neither the session nor the key is written to localStorage.
const encoder = new TextEncoder();

async function openKey() {
  const candidate = await crypto.subtle.generateKey({name:'AES-GCM',length:256},false,['encrypt','decrypt']);
  return new Promise<CryptoKey>((resolve,reject)=>{
    const request = indexedDB.open('thinkframe-admin-preview',1);
    request.onupgradeneeded = () => request.result.createObjectStore('keys');
    request.onerror = () => reject(request.error);
    request.onsuccess = () => {
      const db = request.result;
      const tx = db.transaction('keys','readwrite');
      const store = tx.objectStore('keys');
      const read = store.get('tab-envelope');
      read.onsuccess = () => {
        if (!read.result) store.add(candidate,'tab-envelope');
      };
      tx.oncomplete = () => {db.close();resolve(read.result ?? candidate);};
      tx.onabort = () => {db.close();reject(tx.error);};
    };
  });
}

export function previewStorage(channel:string,envelope:string) {
  const physical = (name:string)=>name===channel?envelope:name;
  const key = openKey();
  const versions = new Map<string,number>();
  function invalidate(name:string) {
    const version=(versions.get(name)??0)+1;
    versions.set(name,version);
    sessionStorage.removeItem(name);
    return version;
  }
  return {
    async getItem(name:string) {
      name=physical(name);
      const raw=sessionStorage.getItem(name);
      if (!raw) return null;
      try {
        const bytes=Uint8Array.from(atob(raw),c=>c.charCodeAt(0));
        const clear=await crypto.subtle.decrypt({
          name:'AES-GCM',iv:bytes.slice(0,12),additionalData:encoder.encode(name),
        },await key,bytes.slice(12));
        return raw===sessionStorage.getItem(name)?new TextDecoder().decode(clear):null;
      } catch {
        if (raw===sessionStorage.getItem(name)) invalidate(name);
        return null;
      }
    },
    async setItem(name:string,value:string) {
      name=physical(name);
      // Keep the last complete envelope until its replacement is encrypted.
      // A refresh or HMR remount during WebCrypto must not erase the session.
      const version=(versions.get(name)??0)+1;
      versions.set(name,version);
      const iv=crypto.getRandomValues(new Uint8Array(12));
      const data=await crypto.subtle.encrypt({
        name:'AES-GCM',iv,additionalData:encoder.encode(name),
      },await key,encoder.encode(value));
      if(versions.get(name)!==version) return;
      const bytes=new Uint8Array(12+data.byteLength);
      bytes.set(iv);bytes.set(new Uint8Array(data),12);
      let binary='';
      for(let i=0;i<bytes.length;i+=8192) binary+=String.fromCharCode(...bytes.subarray(i,i+8192));
      sessionStorage.setItem(name,btoa(binary));
    },
    removeItem(name:string) {invalidate(physical(name));},
  };
}
