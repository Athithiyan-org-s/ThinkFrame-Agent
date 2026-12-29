export interface UserProviderPolicy {
  default_mode: 'free_local' | 'free_cloud' | 'hybrid' | 'paid_authorized';
  paid_enabled: boolean;
  explicit_consent: boolean;
  allow_fallback_to_paid: boolean;
  daily_spend_limit_usd: number;
  monthly_spend_limit_usd: number;
  allowed_providers: string[];
}

export async function fetchUserProviderPolicy(apiBase: string, token: string): Promise<UserProviderPolicy> {
  const res = await fetch(`${apiBase.replace(/\/$/, '')}/v1/providers/policy`, {
    headers: { Authorization: `Bearer ${token}` },
  });
  if (!res.ok) throw new Error(`Provider policy request failed (${res.status})`);
  const data = (await res.json()) as { policy: UserProviderPolicy };
  return data.policy;
}

export async function saveUserProviderPolicy(
  apiBase: string,
  token: string,
  policy: UserProviderPolicy,
): Promise<UserProviderPolicy> {
  const res = await fetch(`${apiBase.replace(/\/$/, '')}/v1/providers/policy`, {
    method: 'PUT',
    headers: {
      'Content-Type': 'application/json',
      Authorization: `Bearer ${token}`,
    },
    body: JSON.stringify(policy),
  });
  if (!res.ok) throw new Error(`Provider policy save failed (${res.status})`);
  const data = (await res.json()) as { policy: UserProviderPolicy };
  return data.policy;
}

export async function executeProviderChat(
  apiBase: string,
  token: string,
  payload: {
    provider_key: string;
    model_id: string;
    messages: Array<{ role: string; content: string }>;
    max_tokens?: number;
  },
): Promise<{ content: string; cost_usd: number; input_tokens: number; output_tokens: number }> {
  const res = await fetch(`${apiBase.replace(/\/$/, '')}/v1/providers/chat`, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Authorization: `Bearer ${token}`,
    },
    body: JSON.stringify(payload),
  });
  if (!res.ok) throw new Error(`Provider chat failed (${res.status})`);
  return (await res.json()) as { content: string; cost_usd: number; input_tokens: number; output_tokens: number };
}
