/// <reference types="vite/client" />
import { adminApi, AdminApiError } from './api';
import { apiBase, client, forgetPreview } from './admin-auth';
import { useEffect, useRef, useState, type ReactNode } from 'react';

type Factor = {id: string; label: string};
type Step = 'password' | 'enroll' | 'verify';

export function AdminSession({ children }: {
  children: (api: string, token: string, disconnect: () => void) => ReactNode;
}) {
  const [step, setStep] = useState<Step>('password');
  const [factors, setFactors] = useState<Factor[]>([]);
  const [factor, setFactor] = useState('');
  const [qr, setQr] = useState('');
  const [checking,setChecking]=useState(Boolean(client));
  const [retry,setRetry]=useState(0);
  const [unavailable,setUnavailable]=useState(false);
  const [token, setToken] = useState('');
  const [notice, setNotice] = useState('');
  const [busy, setBusy] = useState(false);
  const [visible, setVisible] = useState(false);
  const generation = useRef(0);

  function clear() {
    generation.current++;
    setChecking(false);setUnavailable(false);
    setToken('');
    setStep('password');
    setFactor('');
    setFactors([]);
    setQr('');
    setVisible(false);
    setNotice('');
  }

  async function disconnect() {
    clear();
    if (!client) return;
    setBusy(true);
    try {
      const {error} = await client.auth.signOut({scope:'local'});
      if (error) setNotice('Session closed here. Server sign-out could not be confirmed.');
    } finally { forgetPreview(); setBusy(false); }
  }

  useEffect(() => {
    if (!client) return;
    const auth = client.auth;
    let active = true;
    const {data} = auth.onAuthStateChange((event, session) => {
      if (event==='SIGNED_OUT'||(event==='INITIAL_SESSION'&&!session))clear();
      if ((event === 'INITIAL_SESSION' || event === 'TOKEN_REFRESHED') && session) {
        const version = ++generation.current;
        setChecking(true);setUnavailable(false);
        const restore = async () => {
          const level = await auth.mfa.getAuthenticatorAssuranceLevel(session.access_token);
          if (!active || version !== generation.current) return;
          if(level.error)throw level.error;
          if (level.data?.currentLevel !== 'aal2' || !session.user.email_confirmed_at) {
            clear();
            forgetPreview();
            return;
          }
          for (const delay of [0, 1000, 2500, 5000,10000,15000]) {
            if (delay) await new Promise(resolve=>window.setTimeout(resolve,delay));
            if (!active || version !== generation.current) return;
            try {
              const caps = await adminApi.capabilities(apiBase, session.access_token);
              if (!active || version !== generation.current) return;
              if (caps.user_id !== session.user.id || !caps.permissions.includes('dashboard.read')) break;
              if(!session.expires_at||session.expires_at*1000<=Date.now())break;
              setChecking(false);
              setToken(session.access_token);
              setNotice('');
              return;
            } catch (error) {
              if (error instanceof AdminApiError && [401,403].includes(error.status)) break;
              if(delay===15000)throw error;
              if (active && version === generation.current) {
                setToken('');
                setNotice('Reconnecting to the administration service…');
              }
            }
          }
          if(active&&version===generation.current){
            clear();forgetPreview();
            setNotice('Administrator access expired. Sign in again.');
          }
        };
        window.setTimeout(() => void restore().catch(() => {
          if (active && version === generation.current) {
            setToken('');setChecking(false);setUnavailable(true);
            setNotice('Unable to confirm administrator access. Reconnect when the service is available.');
          }
        }), 0);
      }
    });
    return () => { active = false; data.subscription.unsubscribe(); };
  }, [retry]);

  useEffect(() => {
    if (!token || !client) return;
    const current = generation.current;
    const auth = client.auth;
    const renew = async () => {
      const {data, error} = await auth.getSession();
      if (generation.current !== current) return;
      if(error&&(!error.status||error.status>=500)){
        setToken('');setChecking(true);setRetry(n=>n+1);return;
      }
      if (error || !data.session || !data.session.expires_at || data.session.expires_at * 1000 <= Date.now()) {
        clear();
        forgetPreview();
        setNotice('Session expired. Sign in again.');
      }
    };
    const timer = window.setInterval(renew, 30000);
    window.addEventListener('focus', renew);
    return () => {
      window.clearInterval(timer);
      window.removeEventListener('focus', renew);
    };
  }, [token]);

  async function submit(data: FormData) {
    if (busy || checking || !client || !apiBase) return;
    setUnavailable(false);
    const auth = client.auth;
    setBusy(true);
    setNotice('');
    try {
      if (step === 'password') {
        generation.current++;
        const login = await auth.signInWithPassword({
          email: String(data.get('email')).trim(), password: String(data.get('password')),
        });
        if (login.error || !login.data.user.email_confirmed_at) throw Error();
        const allowed = await client.rpc('admin_sign_in_eligible');
        if (allowed.error || allowed.data !== true) {
          await disconnect();
          setNotice(allowed.error ? 'Unable to confirm access. Try again later.' : 'This account has no active platform role.');
          return;
        }
        const list = await auth.mfa.listFactors();
        if (list.error) throw Error();
        const options = list.data.totp.filter(item => item.status === 'verified').map((item, index) =>
          ({id:item.id, label:item.friendly_name || 'Authenticator ' + (index + 1)}));
        setFactors(options);
        setFactor(options[0]?.id ?? '');
        setStep(options.length ? 'verify' : 'enroll');
        setVisible(false);
        return;
      }
      if (step === 'enroll') {
        const result = await auth.mfa.enroll({factorType:'totp', issuer:'ThinkFrame Admin',
          friendlyName:'ThinkFrame ' + new Date().toISOString()});
        if (result.error) throw Error();
        setQr(result.data.totp.qr_code);
        setFactor(result.data.id);
        setStep('verify');
        return;
      }
      const result = await auth.mfa.challengeAndVerify({factorId:factor,code:String(data.get('code')).trim()});
      if (result.error) throw Error();
      setQr('');
      const {data:{session}} = await auth.getSession();
      const level = await auth.mfa.getAuthenticatorAssuranceLevel();
      if (!session || level.data?.currentLevel !== 'aal2') {
        await disconnect();
        setNotice('Verification did not establish an AAL2 session. Sign in again.');
        return;
      }
      try {
        const capabilities = await adminApi.capabilities(apiBase, session.access_token);
        if (capabilities.user_id !== session.user.id || !capabilities.permissions.includes('dashboard.read')) throw Error();
        setToken(session.access_token);
      } catch {
        await disconnect();
        setNotice('Admin access could not be confirmed. Sign in again.');
      }
    } catch {
      if (step === 'password') await disconnect();
      setNotice(step === 'verify' ? 'Code not accepted. Enter a new six-digit code.' :
        step === 'enroll' ? 'Authenticator setup unavailable. Try again.' : 'Unable to sign in. Check your email and password.');
    } finally {
      setBusy(false);
    }
  }

  if (token) return children(apiBase, token, disconnect);
  const login = step === 'password';
  return <main className="admin-access">
    <section aria-labelledby="signin-heading" className="access-panel">
      <div className="access-brand"><span aria-hidden="true">TF</span> ThinkFrame <small>Admin</small></div>
      <div className="access-track" aria-label={login ? 'Step 1 of 2' : 'Step 2 of 2'}>
        <span className="active">01 &nbsp; Sign in</span>
        <span className={login ? '' : 'active'}>02 &nbsp; Verification</span>
      </div>
      <h1 id="signin-heading">{login ? 'Administrator sign-in' : step === 'enroll' ? 'Set up an authenticator' : 'Verify your identity'}</h1>
      <p>{login ? 'Use the email address assigned to your platform role.' :
        step === 'enroll' ? 'Connect an authenticator app to protect your administrator account.' :
        qr ? 'Scan this private QR code in your authenticator app. Then enter the code it generates.' :
        'Enter the six-digit code from your authenticator app.'}</p>
      {qr && <img className="access-code" src={qr} alt="Private authenticator enrollment QR code" />}
      <form key={step} onSubmit={event => {
        event.preventDefault();
        const form = event.currentTarget;
        const values = new FormData(form);
        form.reset();
        void submit(values);
      }}>
        {login && <>
          <label>Email address<input type="email" name="email" required autoComplete="username" placeholder="name@company.com" /></label>
          <label>Password<span className="access-password">
            <input type={visible ? 'text' : 'password'} name="password" required autoComplete="current-password" />
            <button type="button" onClick={() => setVisible(!visible)} aria-pressed={visible}>{visible ? 'Hide' : 'Show'}</button>
          </span></label>
        </>}
        {step === 'verify' && <>
          {factors.length > 1 && <label>Authenticator<select value={factor} onChange={e => setFactor(e.target.value)}>
            {factors.map(item => <option value={item.id} key={item.id}>{item.label}</option>)}
          </select></label>}
          <label>Verification code<input name="code" inputMode="numeric" autoComplete="one-time-code"
            pattern="[0-9]{6}" maxLength={6} placeholder="000000" required /></label>
        </>}
        <div role="alert">{!client || !apiBase ? 'Admin authentication is not configured.' : notice}</div>
        <button className="access-primary" disabled={busy || checking || !client || !apiBase} type="submit">
          {checking?'Confirming session…':busy ? 'Please wait…' : login ? 'Continue →' : step === 'enroll' ? 'Generate private QR code' : 'Verify and open dashboard'}
        </button>
        {unavailable&&<button type="button" disabled={busy} onClick={()=>{
          setChecking(true);setUnavailable(false);setRetry(n=>n+1);
        }}>Reconnect session</button>}
        {checking&&<button type="button" disabled={busy} onClick={()=>void disconnect()}>Sign out</button>}
        {!login && <button type="button" disabled={busy} onClick={() => void disconnect()}>Back to sign-in</button>}
      </form>
      <footer>Restricted access · Multi-factor authentication required</footer>
    </section>
  </main>;
}
