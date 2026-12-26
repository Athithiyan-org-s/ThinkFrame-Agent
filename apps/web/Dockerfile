# Build from the repository root. Only public, environment-specific values enter the web bundle.
FROM node:22-bookworm-slim AS dependencies
WORKDIR /app
ENV NEXT_TELEMETRY_DISABLED=1
RUN npm install --global pnpm@10.22.0
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml tsconfig.json ./
COPY packages/ packages/
COPY apps/web/ apps/web/
RUN pnpm install --frozen-lockfile --filter @ai-platform/web...
FROM dependencies AS development
# Next dev updates TypeScript metadata and its cache. Keep its working copy
# in tmpfs so the container image and dependency tree can remain read-only.
USER node
CMD ["sh", "-ec", "mkdir -p /tmp/thinkframe/apps && cp -R /app/apps/web /tmp/thinkframe/apps/ && ln -s /app/node_modules /app/packages /app/tsconfig.json /app/pnpm-lock.yaml /app/package.json /app/pnpm-workspace.yaml /tmp/thinkframe/ && cd /tmp/thinkframe/apps/web && exec node node_modules/next/dist/bin/next dev --hostname 127.0.0.1 --port 3000"]

FROM dependencies AS builder
ARG NEXT_PUBLIC_APP_URL
ARG NEXT_PUBLIC_SUPABASE_URL
ARG NEXT_PUBLIC_SUPABASE_ANON_KEY
ENV THINKFRAME_STANDALONE=1
RUN pnpm --filter @ai-platform/web build

FROM node:22-bookworm-slim
WORKDIR /app
ENV NODE_ENV=production NEXT_TELEMETRY_DISABLED=1 HOSTNAME=127.0.0.1 PORT=3010
COPY --from=builder /app/apps/web/.next/standalone ./
COPY --from=builder /app/apps/web/.next/static ./apps/web/.next/static
COPY --from=builder /app/apps/web/public ./apps/web/public
USER 65532:65532
CMD ["node","apps/web/server.js"]
