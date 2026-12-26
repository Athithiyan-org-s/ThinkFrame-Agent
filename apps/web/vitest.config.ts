import { defineConfig } from 'vitest/config';
import { fileURLToPath } from 'node:url';
export default defineConfig({
  // Next builds preserve JSX for SWC. Vitest must still use the React automatic runtime.
  esbuild: { jsx: "automatic" },
  test: {
    environment: 'jsdom',
    setupFiles: ['./vitest.setup.ts'],
    include: ['src/**/*.test.{ts,tsx}'],
  },
  resolve: {
    alias: {
      '@': fileURLToPath(new URL('./src', import.meta.url)),
      // Vitest imports server handlers outside Next's React Server Components compiler.
      'server-only': 'next/dist/compiled/server-only/empty.js',
    },
  },
});
