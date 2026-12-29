'use client';

import { useCallback, useEffect, useState } from 'react';

interface ProviderPreferencesProps {
  apiBase?: string;
}

interface ByokCredential {
  id: string;
  provider_key: string;
  label: string;
  secret_last4: string;
  is_paid: boolean;
}

interface UsageReceipt {
  id: string;
  provider_key: string;
  model_id: string;
  is_paid_execution: boolean;
  input_tokens: number;
  output_tokens: number;
  estimated_cost_usd: number;
}

export default function ProviderPreferences({ apiBase = '' }: ProviderPreferencesProps) {
  const [defaultMode, setDefaultMode] = useState<'free_local' | 'free_cloud' | 'hybrid' | 'paid_authorized'>('free_local');
  const [paidEnabled, setPaidEnabled] = useState(false);
  const [explicitConsent, setExplicitConsent] = useState(false);
  const [dailyLimit, setDailyLimit] = useState('0');
  const [monthlyLimit, setMonthlyLimit] = useState('0');
  const [providerKey, setProviderKey] = useState('openai');
  const [label, setLabel] = useState('');
  const [apiKey, setApiKey] = useState('');
  const [credentials, setCredentials] = useState<ByokCredential[]>([]);
  const [receipts, setReceipts] = useState<UsageReceipt[]>([]);
  const [status, setStatus] = useState<string | null>(null);

  const loadState = useCallback(async () => {
    try {
      const [polRes, byokRes, usageRes] = await Promise.all([
        fetch(`${apiBase}/v1/providers/policy`),
        fetch(`${apiBase}/v1/providers/byok`),
        fetch(`${apiBase}/v1/providers/usage`),
      ]);
      if (polRes.ok) {
        const polData = (await polRes.json()) as {
          policy?: {
            default_mode?: typeof defaultMode;
            paid_enabled?: boolean;
            explicit_consent_at?: string | null;
            daily_spend_limit_usd?: number;
            monthly_spend_limit_usd?: number;
          };
        };
        if (polData.policy) {
          if (polData.policy.default_mode) setDefaultMode(polData.policy.default_mode);
          setPaidEnabled(Boolean(polData.policy.paid_enabled));
          setExplicitConsent(Boolean(polData.policy.explicit_consent_at));
          setDailyLimit(String(polData.policy.daily_spend_limit_usd ?? 0));
          setMonthlyLimit(String(polData.policy.monthly_spend_limit_usd ?? 0));
        }
      }
      if (byokRes.ok) {
        const byokData = (await byokRes.json()) as { credentials?: ByokCredential[] };
        setCredentials(byokData.credentials ?? []);
      }
      if (usageRes.ok) {
        const usageData = (await usageRes.json()) as { receipts?: UsageReceipt[] };
        setReceipts(usageData.receipts ?? []);
      }
    } catch {
      // Unconfigured API base or unauthenticated session leaves defaults
    }
  }, [apiBase]);

  useEffect(() => {
    void loadState();
  }, [loadState]);

  const savePolicy = async () => {
    setStatus(null);
    const res = await fetch(`${apiBase}/v1/providers/policy`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        default_mode: defaultMode,
        paid_enabled: paidEnabled,
        explicit_consent: explicitConsent,
        allow_fallback_to_paid: false,
        daily_spend_limit_usd: Number(dailyLimit) || 0,
        monthly_spend_limit_usd: Number(monthlyLimit) || 0,
        allowed_providers: paidEnabled
          ? ['local_llama_cpp', 'gemini_free', 'openai', 'anthropic', 'gemini', 'openrouter']
          : ['local_llama_cpp', 'gemini_free'],
      }),
    });
    const body = (await res.json().catch(() => ({}))) as { detail?: string };
    setStatus(res.ok ? 'Personal provider policy saved.' : body.detail ?? `Error ${res.status}`);
    if (res.ok) await loadState();
  };

  const saveByok = async () => {
    setStatus(null);
    const res = await fetch(`${apiBase}/v1/providers/byok`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        provider_key: providerKey,
        label: label.trim() || `${providerKey} key`,
        api_key: apiKey,
        is_paid: paidEnabled,
      }),
    });
    const body = (await res.json().catch(() => ({}))) as { detail?: string };
    if (res.ok) {
      setApiKey('');
      setLabel('');
      setStatus('Personal BYOK key saved.');
      await loadState();
    } else {
      setStatus(body.detail ?? `Error ${res.status}`);
    }
  };

  const revokeByok = async (id: string) => {
    setStatus(null);
    const res = await fetch(`${apiBase}/v1/providers/byok/${encodeURIComponent(id)}`, { method: 'DELETE' });
    setStatus(res.ok ? 'BYOK key revoked.' : `Error ${res.status}`);
    if (res.ok) await loadState();
  };

  return (
    <section aria-label="Personal AI provider preferences" style={{ marginTop: '1.5rem', display: 'grid', gap: '0.75rem' }}>
      <h2>Personal AI Providers &amp; Optional Paid Policy</h2>
      <p>Free and local execution is enabled by default. Paid providers require explicit consent and hard USD limits.</p>
      <div style={{ display: 'flex', flexWrap: 'wrap', gap: '0.5rem', alignItems: 'center' }}>
        <select aria-label="Default routing mode" value={defaultMode} onChange={(e) => setDefaultMode(e.target.value as typeof defaultMode)}>
          <option value="free_local">Free &amp; Local (Default)</option>
          <option value="free_cloud">Free Cloud</option>
          <option value="hybrid">Hybrid (Local + Authorized Cloud)</option>
          <option value="paid_authorized">Paid Authorized</option>
        </select>
        <label>
          <input type="checkbox" checked={paidEnabled} onChange={(e) => setPaidEnabled(e.target.checked)} /> Enable Paid Providers
        </label>
        <label>
          <input type="checkbox" checked={explicitConsent} onChange={(e) => setExplicitConsent(e.target.checked)} /> Explicit Consent
        </label>
        <input aria-label="Daily USD limit" value={dailyLimit} onChange={(e) => setDailyLimit(e.target.value)} placeholder="Daily USD" />
        <input aria-label="Monthly USD limit" value={monthlyLimit} onChange={(e) => setMonthlyLimit(e.target.value)} placeholder="Monthly USD" />
        <button type="button" onClick={() => void savePolicy()}>Save Policy</button>
      </div>
      <div style={{ display: 'flex', flexWrap: 'wrap', gap: '0.5rem', alignItems: 'center' }}>
        <select aria-label="BYOK provider" value={providerKey} onChange={(e) => setProviderKey(e.target.value)}>
          <option value="openai">OpenAI</option>
          <option value="anthropic">Anthropic</option>
          <option value="gemini">Gemini</option>
          <option value="openrouter">OpenRouter</option>
          <option value="compatible">OpenAI-Compatible</option>
        </select>
        <input aria-label="Key label" value={label} onChange={(e) => setLabel(e.target.value)} placeholder="Key label" />
        <input aria-label="API key" type="password" value={apiKey} onChange={(e) => setApiKey(e.target.value)} placeholder="sk-..." />
        <button type="button" onClick={() => void saveByok()} disabled={!apiKey.trim()}>Save Personal BYOK</button>
      </div>
      {credentials.length > 0 && (
        <ul>
          {credentials.map((c) => (
            <li key={c.id}>
              {c.provider_key} · {c.label} (****{c.secret_last4}){' '}
              <button type="button" onClick={() => void revokeByok(c.id)}>Revoke</button>
            </li>
          ))}
        </ul>
      )}
      {receipts.length > 0 && (
        <p>Recent receipts: {receipts.length} · Paid total: ${receipts.reduce((acc, r) => acc + Number(r.estimated_cost_usd || 0), 0).toFixed(4)}</p>
      )}
      {status && <p role="status">{status}</p>}
    </section>
  );
}
