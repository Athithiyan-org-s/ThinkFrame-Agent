import { defineConfig } from '@playwright/test';

// Application CI provisions a disposable Supabase stack and the retained Next
// client. Respect an explicitly selected backend or a configured Python core.
const disposableClient =
  process.env.GITHUB_ACTIONS === 'true' &&
  process.env.RUNNER_ENVIRONMENT === 'github-hosted' &&
  process.env.GITHUB_WORKFLOW === 'Application CI' &&
  ['http://127.0.0.1:55433', 'http://localhost:55433'].includes(
    process.env.NEXT_PUBLIC_SUPABASE_URL ?? '',
  ) &&
  !process.env.PYTHON_CORE_URL &&
  process.env.THINKFRAME_PYTHON_PRIMARY === undefined;

export default defineConfig({
  testDir: './tests/e2e',
  // The CI fixture uses one synthetic Supabase user; serialize browser sessions
  // to avoid concurrent auth refreshes and isolate browser test state.
  workers: process.env.CI ? 1 : undefined,
  use: { baseURL: 'http://127.0.0.1:3000', headless: true },
  webServer: {
    ...(disposableClient && { env: { THINKFRAME_PYTHON_PRIMARY: 'false' } }),
    command: process.env.CI
      ? 'pnpm --filter @ai-platform/web start'
      : 'pnpm --filter @ai-platform/web dev',
    url: 'http://127.0.0.1:3000',
    reuseExistingServer: !process.env.CI,
    timeout: 120000,
  },
});
