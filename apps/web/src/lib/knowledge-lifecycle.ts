import { z } from 'zod';

const id = z.string().uuid();
const sha = z.string().regex(/^[a-f0-9]{64}$/);
const timestamp = z.string().datetime({ offset: true }).refine((value) => (value.match(/\.(\d+)/)?.[1].length ?? 0) <= 6);
const kind = z.enum(['document', 'memory']);
const text = (maximum: number) => z.string().min(1).refine((value) => [...value].length <= maximum);
const revision = z.number().int().min(1).max(2147483647);
export const knowledgeCursor = z.object({ created_at: timestamp, source_kind: kind, source_id: id }).strict();
export const knowledgeLifecycleCommand = z.object({
  workspace_id: id, action: z.enum(['list', 'read', 'citation', 'retention', 'forget']), command_id: id.optional(),
  source_kind: kind.optional(), source_id: id.optional(), source_digest: sha.optional(),
  expected_revision: revision.max(2147483646).optional(), ordinal: z.number().int().min(0).max(511).optional(),
  expires_at: timestamp.optional(), before: knowledgeCursor.optional(), consent: z.boolean().default(false),
}).strict().refine((value) => {
  const mutation = value.action === 'retention' || value.action === 'forget', targeted = value.action !== 'list';
  return targeted === (value.source_id !== undefined) && targeted === (value.source_kind !== undefined) &&
    mutation === (value.command_id !== undefined) && mutation === value.consent && mutation === (value.source_digest !== undefined) &&
    mutation === (value.expected_revision !== undefined) && (value.action === 'retention') === (value.expires_at !== undefined) &&
    (value.action === 'citation') === (value.ordinal !== undefined) && (value.action !== 'citation' || value.source_kind === 'document') &&
    (!value.before || value.action === 'list');
});
export type KnowledgeLifecycleCommand = z.infer<typeof knowledgeLifecycleCommand>;
export const knowledgeSource = z.object({
  source_kind: kind, source_id: id, workspace_id: id, author_id: id, source_digest: sha, lifecycle_revision: revision,
  label: text(160), visibility: z.enum(['private', 'workspace']), media_type: z.enum(['text/plain', 'text/markdown']).nullable(),
  created_at: timestamp, expires_at: timestamp, retention_ceiling: timestamp, state: z.enum(['live', 'expired']),
  editable: z.boolean(), chunk_count: z.number().int().min(0).max(512),
}).strict().refine((value) => compareTime(value.expires_at, value.created_at) > 0 &&
  Date.parse(value.retention_ceiling) - Date.parse(value.created_at) === 90 * 86400000 &&
  (value.retention_ceiling.match(/\.(\d+)/)?.[1] ?? '').padEnd(6, '0') === (value.created_at.match(/\.(\d+)/)?.[1] ?? '').padEnd(6, '0') &&
  (value.source_kind === 'memory' ? value.media_type === null && value.chunk_count === 0 : value.media_type !== null));
export type KnowledgeSource = z.infer<typeof knowledgeSource>;
const exactCitation = z.object({
  document_id: id, workspace_id: id, author_id: id, revision: sha, ordinal: z.number().int().min(0).max(511),
  start_character: z.number().int().min(0).max(262143), end_character: z.number().int().min(1).max(262144),
  content: text(1024), content_digest: sha, title: text(160), visibility: z.enum(['private', 'workspace']), created_at: timestamp, expires_at: timestamp,
}).strict().refine((value) => value.end_character - value.start_character === [...value.content].length && Date.parse(value.expires_at) > Date.parse(value.created_at));
export const knowledgeLifecycleReceipt = z.object({
  schema: z.literal('thinkframe.knowledge-lifecycle-receipt.v1'), command_id: id, workspace_id: id, actor_id: id,
  action: z.enum(['retention', 'forget']), source_kind: kind, source_id: id, source_digest: sha,
  previous_revision: revision.max(2147483646), revision, previous_expires_at: timestamp, expires_at: timestamp.nullable(),
  payload_erased: z.boolean(), historical_copies_retained: z.literal(true), created_at: timestamp,
}).strict().refine((value) => value.revision === value.previous_revision + 1 &&
  (value.action === 'forget' ? value.expires_at === null && value.payload_erased : value.expires_at !== null && !value.payload_erased));
export const knowledgeLifecycleReport = z.object({
  schema: z.literal('thinkframe.knowledge-lifecycle.v1'), workspace_id: id, actor_id: id,
  action: z.enum(['list', 'read', 'citation', 'retention', 'forget']), command_id: id.nullable(), source_kind: kind.nullable(), source_id: id.nullable(),
  source: knowledgeSource.nullable(), sources: z.array(knowledgeSource).max(50), citation: exactCitation.nullable(),
  receipt: knowledgeLifecycleReceipt.nullable(), history: z.array(knowledgeLifecycleReceipt).max(50), next_cursor: knowledgeCursor.nullable(),
  reused: z.boolean(), retention_max_days: z.literal(90), historical_copies_retained: z.literal(true),
}).strict();
export type KnowledgeLifecycleReport = z.infer<typeof knowledgeLifecycleReport>;

function instant(value: string): [number, string] {
  const fraction = value.match(/\.(\d+)/)?.[1] ?? '';
  return [Date.parse(value), fraction.slice(3).padEnd(9, '0')];
}
function compareTime(left: string, right: string) {
  const a = instant(left), b = instant(right);
  return a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : a[1] < b[1] ? -1 : a[1] > b[1] ? 1 : 0;
}
function compareSource(left: z.infer<typeof knowledgeCursor>, right: z.infer<typeof knowledgeCursor>) {
  return compareTime(left.created_at, right.created_at) || (left.source_kind < right.source_kind ? -1 : left.source_kind > right.source_kind ? 1 : 0) ||
    (left.source_id < right.source_id ? -1 : left.source_id > right.source_id ? 1 : 0);
}
export async function confirmedKnowledgeLifecycle(raw: unknown, workspaceId: string, actorId: string, command: KnowledgeLifecycleCommand): Promise<KnowledgeLifecycleReport> {
  const body = knowledgeLifecycleCommand.parse(command), value = knowledgeLifecycleReport.parse(raw);
  const target = (source: { source_kind: string; source_id: string }) => source.source_kind === body.source_kind && source.source_id === body.source_id?.toLowerCase();
  const mutation = body.action === 'retention' || body.action === 'forget';
  if (body.workspace_id.toLowerCase() !== workspaceId || value.workspace_id !== workspaceId || value.actor_id !== actorId || value.action !== body.action ||
    value.command_id !== (body.command_id?.toLowerCase() ?? null) || value.source_kind !== (body.source_kind ?? null) || value.source_id !== (body.source_id?.toLowerCase() ?? null) ||
    value.reused && !mutation || (value.receipt !== null) !== mutation || value.sources.some((source) => source.workspace_id !== workspaceId) ||
    new Set(value.sources.map((source) => source.source_kind + ':' + source.source_id)).size !== value.sources.length ||
    value.source && (value.source.workspace_id !== workspaceId || !target(value.source)) ||
    value.history.some((receipt) => receipt.workspace_id !== workspaceId || receipt.actor_id !== actorId) ||
    new Set(value.history.map((receipt) => receipt.command_id)).size !== value.history.length) throw Error('Knowledge lifecycle scope changed');
  if ([...value.sources, ...(value.source ? [value.source] : [])].some((source) =>
    (source.visibility === 'private' || source.state === 'expired') && source.author_id !== actorId)) throw Error('Private source scope changed');
  if (body.action === 'list') {
    if (value.source !== null || value.citation !== null || value.sources.some((source, index) => index > 0 && compareSource(value.sources[index - 1], source) <= 0) ||
      body.before && value.sources.some((source) => compareSource(source, body.before!) >= 0)) throw Error('Knowledge pagination changed');
    if (value.next_cursor && (value.sources.length !== 50 || compareSource(value.next_cursor, value.sources[value.sources.length - 1]) !== 0)) throw Error('Knowledge cursor changed');
  } else if (value.sources.length || value.next_cursor !== null) throw Error('Unexpected knowledge listing');
  if ((body.action === 'read' || body.action === 'retention' && !value.reused) && value.source === null) throw Error('Missing current knowledge source');
  if (body.action === 'forget' && value.source !== null) throw Error('Forgotten source was returned');
  if (body.action !== 'citation' && value.citation !== null) throw Error('Unexpected citation');
  if (body.action === 'citation') {
    const citation = value.citation, source = value.source;
    if (!citation || !source || source.state !== 'live' || source.source_kind !== 'document' || citation.workspace_id !== workspaceId ||
      citation.document_id !== source.source_id || citation.ordinal !== body.ordinal || citation.ordinal >= source.chunk_count || citation.revision !== source.source_digest || citation.author_id !== source.author_id ||
      citation.title !== source.label || citation.visibility !== source.visibility || compareTime(citation.created_at, source.created_at) !== 0 ||
      compareTime(citation.expires_at, source.expires_at) !== 0) throw Error('Exact citation source changed');
    const digest = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(citation.content))), (byte) => byte.toString(16).padStart(2, '0')).join('');
    if (digest !== citation.content_digest) throw Error('Citation content digest changed');
  }
  if (mutation) {
    const receipt = value.receipt!;
    if (receipt.workspace_id !== workspaceId || receipt.actor_id !== actorId || receipt.command_id !== body.command_id?.toLowerCase() || !target(receipt) ||
      receipt.action !== body.action || receipt.source_digest !== body.source_digest || receipt.previous_revision !== body.expected_revision ||
      body.action === 'retention' && (!receipt.expires_at || compareTime(receipt.expires_at, body.expires_at!) !== 0) ||
      value.source && (value.source.source_digest !== receipt.source_digest || value.source.lifecycle_revision < receipt.revision ||
        value.source.lifecycle_revision === receipt.revision && (!receipt.expires_at || compareTime(value.source.expires_at, receipt.expires_at) !== 0))) throw Error('Knowledge mutation receipt changed');
  }
  return value;
}
