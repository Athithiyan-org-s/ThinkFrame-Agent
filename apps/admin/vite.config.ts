import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

export default defineConfig({
  plugins: [react()],
  cacheDir: process.env.THINKFRAME_ADMIN_CACHE || "node_modules/.vite",
  server: {
    port: 5173,
    strictPort: true,
  },
});
