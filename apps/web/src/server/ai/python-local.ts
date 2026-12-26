import 'server-only';

// These are UI availability hints, never execution authority. The Python
// APIs still enforce model configuration, membership, local storage and jobs.
export function localMode() {
  if (
    process.env.THINKFRAME_LOCAL_INFERENCE_ENABLED !== 'true' ||
    process.env.PYTHON_OFFLINE_EXECUTION_ENABLED === 'true'
  )
    return null;
  try {
    const url = new URL(process.env.PYTHON_CORE_URL ?? '');
    const database = new URL(process.env.NEXT_PUBLIC_SUPABASE_URL ?? '');
    for (const origin of [url, database]) {
      if (
        origin.protocol !== 'http:' ||
        !['localhost', '127.0.0.1', '[::1]'].includes(origin.hostname) ||
        !origin.port ||
        origin.username ||
        origin.password ||
        origin.pathname !== '/' ||
        origin.search ||
        origin.hash
      )
        return null;
    }
    return {
      durable: process.env.THINKFRAME_LOCAL_DURABLE_ENABLED === 'true',
      semantic: process.env.PYTHON_SEMANTIC_KNOWLEDGE_ENABLED === 'true',
    };
  } catch {
    return null;
  }
}
