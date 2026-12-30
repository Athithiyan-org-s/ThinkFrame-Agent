type Command =
  | { action: 'login'; email: string; password: string }
  | { action: 'signup'; name: string; email: string; password: string; next: string }
  | { action: 'resend'; email: string; next: string }
  | { action: 'recover'; email: string }
  | { action: 'reset'; password: string };

export async function submitAuth(command: Command): Promise<{ signedIn?: boolean }> {
  const response = await fetch('/api/auth/session', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(command),
    cache: 'no-store',
    redirect: 'error',
  });
  const result = await response.json();
  if (!response.ok) throw new Error(result.error || 'Authentication request failed.');
  return result;
}
