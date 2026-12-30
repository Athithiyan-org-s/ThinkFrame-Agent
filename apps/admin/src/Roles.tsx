import { useState } from 'react';
import { adminApi, AdminApiError, type AdminCapabilities } from './api';

type Assignment = {
  id: string;
  role: string;
  workspace: string | null;
  organization: string | null;
  suspended: boolean;
  updated_at:string;
};

export function Roles({ base, token, capabilities, users, refresh, reviewAdmission }: {
  reviewAdmission?:(scope:"user",id:string)=>void;
  base: string; token: string; capabilities: AdminCapabilities;
  users: Record<string, unknown>[]; refresh: () => Promise<void>;
}) {
  const [target, setTarget] = useState('');
  const [role, setRole] = useState('viewer');
  const [scope, setScope] = useState('platform');
  const [scopeId, setScopeId] = useState('');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const delegate = capabilities.permissions.includes('roles.assign');
  const manage = capabilities.permissions.includes('users.manage');

  async function change(run: () => Promise<unknown>) {
    if (saving) return;
    setSaving(true);
    setError('');
    try {
      await run();
      await refresh();
    } catch (e) {
      setError(e instanceof AdminApiError ? e.message : 'Change unconfirmed. Refresh before retrying.');
    } finally { setSaving(false); }
  }

  return <section className="card">
    <h2>Users &amp; roles</h2>
    <p>Suspension pauses administrative privileges. Personal accounts and workspace data stay intact.</p>
    {delegate && <form className="authbar" onSubmit={event => {
      event.preventDefault();
      if (!window.confirm('Grant ' + role + ' to ' + target + ' at ' + scope + ' scope?')) return;
      void change(() => adminApi.assignRole(base, token, target.trim(), role,
        scope === 'organization' ? scopeId.trim() : undefined,
        scope === 'workspace' ? scopeId.trim() : undefined));
    }}>
      <input required placeholder="User UUID" aria-label="User UUID" value={target} onChange={e => setTarget(e.target.value)} />
      <select aria-label="Administrative role" value={role} onChange={e => setRole(e.target.value)}>
        {['viewer','auditor','billing_admin','model_admin','ops_admin','security_admin','super_admin','owner'].map(r =>
          <option key={r} value={r}>{r.replaceAll('_',' ')}</option>)}
      </select>
      <select aria-label="Scope" value={scope} onChange={e => {setScope(e.target.value);setScopeId('');}}>
        <option value="platform">Platform</option><option value="organization">Organization</option>
        <option value="workspace">Workspace</option>
      </select>
      {scope !== 'platform' && <input required placeholder={scope + ' UUID'} aria-label="Scope UUID"
        value={scopeId} onChange={e => setScopeId(e.target.value)} />}
      <button type="submit" disabled={saving || target === capabilities.user_id || (role === 'owner' && scope !== 'platform')}>Grant role</button>
    </form>}
    {error && <p role="alert" className="error">{error}</p>}
    {!users.length&&<p role="status">No matching accounts.</p>}
    <div className="table-wrap"><table>
      <thead><tr><th>Account</th><th>Administrative assignments</th><th>Actions</th></tr></thead>
      <tbody>{users.map(u => {
        const id = String(u.id);
        const own = id === capabilities.user_id;
        const grants: Assignment[] = Array.isArray(u.assignments) ? u.assignments : [];
        const suspend = grants.some(g => !g.suspended);
        return <tr key={id}>
          <td>{String(u.display_name || u.email || 'Account')}{own && ' · You'}<br/><small>{id}</small><br/>
            {u.eligible===true?'Confirmed and active':u.banned_until&&Date.parse(String(u.banned_until))>Date.now()?
              'Sign-in suspended until '+new Date(String(u.banned_until)).toLocaleString():'Ineligible for administration'}
          </td>
          <td>{!grants.length && 'No grants'}{grants.map(g => <p key={g.id}>
            {g.role} · {g.workspace || g.organization || 'Platform'} {g.suspended && '· Suspended '}
            {delegate && !own && <button type="button" disabled={saving} onClick={() => {
              if (window.confirm('Revoke this ' + g.role + ' assignment?')) void change(() => adminApi.revokeRole(base, token, g.id));
            }}>Revoke</button>}
          </p>)}</td>
          <td>{reviewAdmission && <button type="button" disabled={saving} onClick={()=>reviewAdmission("user",id)}>Workload rules</button>}
          {delegate && !own && u.eligible===true && <button type="button" disabled={saving} onClick={() => setTarget(id)}>Select</button>}
          {manage && !own && grants.length > 0 && <button type="button" disabled={saving||(!suspend&&u.eligible!==true)} onClick={() => {
            const reason = window.prompt((suspend ? 'Suspend' : 'Restore') + ' all administrative grants. Enter the audit reason.');
            if (reason?.trim()) void change(() => adminApi.suspendUser(base, token, id, suspend, reason.trim(),
              Object.fromEntries(grants.map(grant=>[grant.id,grant.updated_at]))));
          }}>{suspend ? 'Suspend grants' : 'Restore grants'}</button>}</td>
        </tr>;
      })}</tbody>
    </table></div>
  </section>;
}
