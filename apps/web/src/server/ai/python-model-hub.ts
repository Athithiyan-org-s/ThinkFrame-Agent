import {
  hubDetailQuerySchema,
  hubDetailSchema,
  hubListQuerySchema,
  hubPageSchema,
} from '@ai-platform/contracts';
import { privateCoreOrigin } from '@/server/python-core';

async function boundedJson(response: Response): Promise<unknown> {
  const reader = response.body?.getReader();
  if (!reader) throw new Error('Missing catalog body');
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let text = '';
  let bytes = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      bytes += value.byteLength;
      if (bytes > 1024 * 1024) throw new Error('Catalog body too large');
      text += decoder.decode(value, { stream: true });
    }
    return JSON.parse(text + decoder.decode()) as unknown;
  } finally {
    await reader.cancel().catch(() => undefined);
    reader.releaseLock();
  }
}

function fresh(timestamp: string) {
  const now = Date.now();
  const discovered = Date.parse(timestamp);
  return discovered <= now && discovered >= now - 15 * 60 * 1000;
}

export async function readPythonModelHub(
  origin: string,
  token: string,
  params: URLSearchParams,
) {
  const keys = [...params.keys()];
  if (new Set(keys).size !== keys.length) return { status: 400 as const };
  const detail = params.has('modelId');
  const raw = Object.fromEntries(params);
  const d = hubDetailQuerySchema.safeParse(raw);
  const q = hubListQuerySchema.safeParse(raw);
  if (detail ? !d.success : !q.success) return { status: 400 as const };
  try {
    const url = new URL(
      detail ? '/v1/models/detail' : '/v1/models',
      privateCoreOrigin(origin),
    );
    if (detail && d.success) {
      url.searchParams.set('provider', d.data.provider);
      url.searchParams.set('model_id', d.data.modelId);
    } else if (q.success) {
      url.searchParams.set('provider', q.data.provider);
      url.searchParams.set('search', q.data.search);
      url.searchParams.set('offset', String(q.data.offset));
      url.searchParams.set('limit', String(q.data.limit));
      url.searchParams.set('candidates_only', q.data.candidatesOnly);
      if (q.data.inputModality)
        url.searchParams.set('input_modality', q.data.inputModality);
      if (q.data.outputModality)
        url.searchParams.set('output_modality', q.data.outputModality);
    }
    const response = await fetch(url, {
      headers: { Authorization: 'Bearer ' + token },
      cache: 'no-store',
      redirect: 'error',
      signal: AbortSignal.timeout(12000),
    });
    if (response.status === 401) return { status: 401 as const };
    if (response.status === 403) return { status: 403 as const };
    if (response.status === 404) return { status: 404 as const };
    if (response.status === 400 || response.status === 422)
      return { status: 400 as const };
    if (response.status !== 200) return { status: 503 as const };
    const body = await boundedJson(response);
    if (detail && d.success) {
      const parsed = hubDetailSchema.safeParse(body);
      if (
        !parsed.success ||
        parsed.data.metadata.providerId !== d.data.provider ||
        parsed.data.metadata.providerModelId !== d.data.modelId ||
        !fresh(parsed.data.metadata.discoveredAt)
      )
        return { status: 502 as const };
      return { status: 200 as const, data: parsed.data };
    }
    if (!q.success) return { status: 400 as const };
    const parsed = hubPageSchema.safeParse(body);
    if (!parsed.success) return { status: 502 as const };
    const page = parsed.data;
    const filters = q.data;
    if (
      page.provider !== filters.provider ||
      page.offset !== filters.offset ||
      page.limit !== filters.limit ||
      !fresh(page.discoveredAt) ||
      (filters.candidatesOnly === 'true' &&
        page.matching > page.zeroPriceCandidates) ||
      page.models.some(
        (model) =>
          (filters.candidatesOnly === 'true' &&
            !model.catalogZeroPriceCandidate) ||
          (filters.inputModality &&
            !model.inputModalities.includes(filters.inputModality)) ||
          (filters.outputModality &&
            !model.outputModalities.includes(filters.outputModality)),
      )
    )
      return { status: 502 as const };
    return { status: 200 as const, data: page };
  } catch {
    return { status: 503 as const };
  }
}
