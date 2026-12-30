import 'server-only';

export function geminiChatAvailable() {
  return (
    process.env.THINKFRAME_GEMINI_CHAT_ENABLED === 'true' &&
    process.env.PYTHON_GEMINI_BYOK_ENABLED === 'true' &&
    process.env.PYTHON_OFFLINE_EXECUTION_ENABLED !== 'true' &&
    Boolean(process.env.PYTHON_CORE_URL)
  );
}

export function geminiContextAvailable() {
  return (
    geminiChatAvailable() &&
    process.env.THINKFRAME_GEMINI_CONTEXT_ENABLED === 'true'
  );
}
