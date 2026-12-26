import path from 'node:path';
import type { NextConfig } from 'next';
const nextConfig: NextConfig = {
  ...(process.env.THINKFRAME_STANDALONE === '1'
    ? {
        output: 'standalone' as const,
        outputFileTracingRoot: path.resolve(process.cwd(), '../..'),
      }
    : {}),
  ...(process.env.NODE_ENV === 'development' && process.env.NEXT_PUBLIC_APP_URL?.startsWith('https://')
    ? { allowedDevOrigins: [new URL(process.env.NEXT_PUBLIC_APP_URL).hostname] }
    : {}),
  poweredByHeader: false,
  reactStrictMode: true,
};
export default nextConfig;
