// Retained UI availability only. Python authenticates every knowledge
// command and owns all ingestion, retrieval, retention and memory policy.
import 'server-only';
import { offlineUiEnabled } from './python-offline';

function localOrigin(value: string | undefined, frontend = false) {
  try {
    const url = new URL(value ?? '');
    const loopback = ['127.0.0.1', 'localhost', '[::1]'].includes(url.hostname);
    // The approved local HTTPS frontend does not turn a hosted database or
    // core into local semantic execution. Those origins retain their bounds.
    const transport =
      (url.protocol === 'http:' && loopback && !!url.port) ||
      (frontend &&
        url.protocol === 'https:' &&
        (loopback || /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.localhost$/.test(url.hostname)));
    return (
      transport &&
      !url.username &&
      !url.password &&
      url.pathname === '/' &&
      !url.search &&
      !url.hash
    );
  } catch {
    return false;
  }
}

export function knowledgeMode(): 'disposable' | 'semantic' | null {
  if (offlineUiEnabled()) return 'disposable';
  // Do not make Chat, Compare or Agent Studio available by enabling
  // semantic knowledge. This adapter supports the local stack only.
  if (
    process.env.PYTHON_SEMANTIC_KNOWLEDGE_ENABLED === 'true' &&
    process.env.PYTHON_OFFLINE_EXECUTION_ENABLED !== 'true' &&
    localOrigin(process.env.NEXT_PUBLIC_APP_URL, true) &&
    localOrigin(process.env.NEXT_PUBLIC_SUPABASE_URL) &&
    localOrigin(process.env.PYTHON_CORE_URL)
  )
    return 'semantic';
  return null;
}
