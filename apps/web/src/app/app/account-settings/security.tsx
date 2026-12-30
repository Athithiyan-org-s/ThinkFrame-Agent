'use client';

import {useEffect,useState} from 'react';
import {useAccountSettings} from '@/components/app-shell/account-context';
import styles from './account-settings.module.css';

type Status = {elevated:boolean;count:number;factors:{id:string;name:string}[]};

async function send(actor:string,command:object,signal?:AbortSignal) {
  return fetch('/api/auth/security',{
    method:'POST', cache:'no-store', redirect:'error',signal,
    headers:{'Content-Type':'application/json'},body:JSON.stringify({actor,...command}),
  });
}

export function AccountSecurity() {
  const {actor}=useAccountSettings();
  const [status,setStatus]=useState<Status>();
  const [revision,setRevision]=useState(0);
  const [notice,setNotice]=useState('');
  const [busy,setBusy]=useState(false);
  useEffect(()=>{
    const controller=new AbortController();
    setStatus(undefined);
    if (!actor) return;
    void send(actor,{action:'status'},controller.signal).then(async response=>{
      if (!response.ok) throw Error();
      const data:Status=await response.json();
      if (!controller.signal.aborted) setStatus(data);
    }).catch(()=>{
      if (!controller.signal.aborted) setNotice('Unable to confirm session security. Refresh or sign in again.');
    });
    return ()=>controller.abort();
  },[actor,revision]);

  async function submit(form?:HTMLFormElement) {
    if (!actor || busy) return;
    if (!form && !window.confirm('Sign out all other sessions for this account, including Admin and mobile? Existing access tokens may remain valid until expiry.')) return;
    const data=form && new FormData(form);
    form?.reset();
    setBusy(true);
    setNotice('');
    try {
      const response=await send(actor,data
        ? {action:'verify',factorId:data.get('factor'),code:data.get('code')}
        : {action:'others',confirm:true});
      if (response.status===422) return setNotice('Code rejected. Enter the latest code from the selected authenticator.');
      if (response.status===429) return setNotice('Too many attempts. Wait before trying again.');
      if (!response.ok) throw Error();
      const receipt=await response.json();
      if (data ? receipt.verified!==true : receipt.revoked!==true) throw Error();
      setNotice(data?'Authenticator verified.':'Other sessions cannot refresh. Existing access tokens may remain valid until expiry.');
    } catch {
      setNotice('Security change could not be confirmed. Refresh before retrying.');
    } finally {
      setBusy(false);
      setRevision(n=>n+1);
    }
  }

  return <>
    <h4>Multi-factor authentication</h4>
    {status && <>
      <p>{status.elevated?'This session has two-factor assurance (AAL2).':'This session has single-factor assurance (AAL1).'}
        {' '}Verified factors: {status.count}</p>
      {!status.elevated && status.factors.length>0 && <form className={styles.field} onSubmit={event=>{
        event.preventDefault();void submit(event.currentTarget);
      }}>
        <label htmlFor="security-factor">Authenticator</label>
        <select name="factor" id="security-factor" disabled={busy}>
          {status.factors.map((factor,i)=><option key={factor.id} value={factor.id}>{i+1}. {factor.name}</option>)}
        </select>
        <label htmlFor="security-code">Six-digit verification code</label>
        <input id="security-code" name="code" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]{6}" maxLength={6} required disabled={busy}/>
        <button type="submit" className="button-secondary" disabled={busy}>Verify this session</button>
      </form>}
      {status.elevated && status.count>0 && <button className="button-secondary" type="button" disabled={busy}
        onClick={()=>void submit()}>Sign out other sessions</button>}
    </>}
    <p role="status">{busy?'Updating session…':notice || (!status?'Checking session…':'')}</p>
    <button type="button" className="button-secondary" disabled={busy} onClick={()=>{setNotice('');setRevision(n=>n+1)}}>Refresh security status</button>
  </>;
}
