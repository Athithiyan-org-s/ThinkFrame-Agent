import { privateCoreOrigin } from '@/server/python-core';

export async function POST(request: Request) {
  if (
    process.env.THINKFRAME_GITHUB_SYNC_ENABLED !== 'true' ||
    process.env.THINKFRAME_GITHUB_PROFILE_ENABLED !== 'true'
  )
    return new Response(null, { status: 404 });
  const signature = request.headers.get('x-hub-signature-256');
  if (
    !signature ||
    !/^sha256=[a-f0-9]{64}$/.test(signature) ||
    request.headers.get('x-github-event') !== 'push' ||
    !request.body
  )
    return new Response(null, { status: 403 });
  try {
    const bytes = new Uint8Array(131072);
    const reader = request.body.getReader();
    let size = 0;
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      if (size + value.length > bytes.length) {
        await reader.cancel();
        return new Response(null, { status: 413 });
      }
      bytes.set(value, size);
      size += value.length;
    }
    const upstream = await fetch(
      new URL(
        '/internal/github/push',
        privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
      ),
      {
        method: 'POST',
        cache: 'no-store',
        redirect: 'error',
        signal: AbortSignal.timeout(10000),
        headers: {
          'Content-Type': 'application/json',
          'X-Hub-Signature-256': signature,
          'X-GitHub-Event': 'push',
        },
        body: bytes.slice(0, size),
      },
    );
    await upstream.body?.cancel();
    return new Response(null, {
      status: upstream.ok
        ? 204
        : [400, 403, 404, 413].includes(upstream.status)
          ? upstream.status
          : 503,
    });
  } catch {
    return new Response(null, { status: 503 });
  }
}
