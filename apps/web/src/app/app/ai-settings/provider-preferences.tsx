'use client';

import { useState } from 'react';

interface ProviderPreferencesProps {
  apiBase?: string;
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
  const [status, setStatus] = useState<string | null>(null);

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
    } else {
      setStatus(body.detail ?? `Error ${res.status}`);
    }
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
      {status && <p role="status">{status}</p>}
    </section>
  );
}
