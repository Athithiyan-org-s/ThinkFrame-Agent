import { z } from 'zod';

const previewKind = z.enum(['docx', 'odt', 'ods', 'odp', 'pdf', 'png', 'xlsx', 'pptx']);

export function officePreviewKind(name: string) {
  const match = /\.([a-z]+)$/i.exec(name);
  return match ? previewKind.safeParse(match[1].toLowerCase()).data : undefined;
}

const workspace = z.object({ workspace_id: z.string().uuid() });
const visibility = z.enum(['private', 'workspace']);
const id = z.string().uuid();
const timestamp = z.string().datetime({ offset: true });
const indexTarget = {
  document_id: id,
  revision: z.string().regex(/^[a-f0-9]{64}$/),
  publication_id: id,
};
export const knowledgeCommandSchema = z.discriminatedUnion('operation', [
  workspace
    .extend({
      operation: z.literal('office_preview'),
      include_images: z.boolean().optional(),
      kind: previewKind.or(z.literal('xlsx_csv')),
      content: z.string().min(1).max(43692),
    })
    .strict(),
  workspace.extend({ operation: z.literal('filing') }).strict(),
  workspace.extend({
    operation: z.literal('consolidate'),
    similarity_threshold: z.number().min(0).max(1).optional(),
    max_results: z.number().int().min(1).max(200).optional(),
  }).strict(),
  workspace.extend({
    operation: z.literal('invalidate_index'), ...indexTarget, confirm: z.literal(true),
  }).strict(),
  workspace
    .extend({
      operation: z.literal('file'),
      document_id: id,
      collection: z.string().min(1).max(80).nullable(),
    })
    .strict(),
  workspace.extend({ operation: z.literal('documents') }).strict(),
  workspace.extend({ operation: z.literal('ingests') }).strict(),
  workspace.extend({ operation: z.literal('reindex'), id, document_id: id }).strict(),
  workspace.extend({ operation: z.literal('memories') }).strict(),
  workspace
    .extend({
      operation: z.literal('ingest'),
      id,
      title: z.string().min(1).max(160),
      visibility,
      media_type: z.enum([
        'text/plain',
        'text/markdown',
        'text/csv',
        'application/json',
      ]),
      content: z.string().min(1).max(32768),
    })
    .strict(),
  workspace
    .extend({
      operation: z.literal('search'),
      query: z.string().min(1).max(256),
      collection: z.string().min(1).max(80).optional(),
      method: z.enum(['text', 'vector', 'hybrid']),
    })
    .strict(),
  workspace
    .extend({
      operation: z.literal('remember'),
      content: z.string().min(1).max(1024),
      visibility,
      retention_days: z.number().int().min(1).max(90),
    })
    .strict(),
  workspace.extend({
    operation: z.literal('replace_memory'), id, visibility, expires_at: timestamp,
    content: z.string().min(1).max(1024),
  }).strict(),
  workspace.extend({ operation: z.literal('forget_document'), id }).strict(),
  workspace.extend({ operation: z.literal('forget_memory'), id }).strict(),
]);
export type KnowledgeCommand = z.infer<typeof knowledgeCommandSchema>;
export const documentSchema = z
  .object({
    id,
    title: z.string().max(160),
    visibility,
    revision: z.string().regex(/^[0-9a-f]{64}$/),
    created_at: timestamp,
    expires_at: timestamp,
  })
  .strict();
export const ingestSchema = z
  .object({
    id,
    document_id: id,
    state: z.enum([
      'queued',
      'running',
      'succeeded',
      'failed',
      'cancelled',
      'reconciliation_required',
    ]),
  })
  .strict();
export const citationSchema = z
  .object({
    document_id: id,
    revision: z.string().regex(/^[0-9a-f]{64}$/),
    ordinal: z.number().int().min(0).max(511),
    start_character: z.number().int().min(0).max(262143),
    content: z.string().max(1024),
    distance: z.number().min(0).max(1).nullable(),
  })
  .strict();
export const memorySchema = z
  .object({
    id,
    author_id: id,
    content: z.string().max(1024),
    visibility,
    created_at: timestamp,
    expires_at: timestamp,
  })
  .strict();
const indexReview = z.object({
  workspace_id: id,
  actor_id: id,
  truncated: z.boolean(),
  documents: z.array(z.object({
    id, title: z.string().min(1).max(320), revision: indexTarget.revision, publication_id: id.nullable(),
  }).strict()).max(100),
  matches: z.array(z.object({
    kind: z.enum(['document', 'memory']), left_id: id, right_id: id,
    method: z.enum(['exact', 'cosine']), similarity: z.number().min(0).max(1),
  }).strict()).max(200),
}).strict().refine(({ documents, matches }) => {
  const docs = new Map(documents.map((d) => [d.id, d]));
  return docs.size === documents.length && matches.every((pair) => {
    if (pair.left_id >= pair.right_id || (pair.method === 'exact' && pair.similarity !== 1)) return false;
    if (pair.kind === 'memory') return pair.method === 'exact';
    const left = docs.get(pair.left_id), right = docs.get(pair.right_id);
    return left && right && (pair.method === 'exact'
      ? left.revision === right.revision
      : left.revision !== right.revision && !!left.publication_id && !!right.publication_id);
  });
});
export const knowledgeResponseSchema = z.discriminatedUnion('operation', [
  z.object({ operation: z.literal('consolidate'), data: indexReview }).strict(),
  z.object({
    operation: z.literal('invalidate_index'),
    data: z.object({ workspace_id: id, actor_id: id, ...indexTarget, reused: z.boolean() }).strict(),
  }).strict(),
  z
    .object({
      operation: z.literal('office_preview'),
      data: z.string().min(1).max(32768),
    })
    .strict(),
  z
    .object({
      operation: z.literal('filing'),
      data: z
        .array(
          z
            .object({ document_id: id, collection: z.string().min(1).max(80) })
            .strict(),
        )
        .max(100),
    })
    .strict(),
  z.object({ operation: z.literal('file'), data: z.boolean() }).strict(),
  z
    .object({
      operation: z.literal('documents'),
      data: z.array(documentSchema).max(100),
    })
    .strict(),
  z
    .object({
      operation: z.literal('ingests'),
      data: z.array(ingestSchema).max(100),
    })
    .strict(),
  z
    .object({
      operation: z.literal('memories'),
      data: z.array(memorySchema).max(100),
    })
    .strict(),
  z.object({ operation: z.literal('ingest'), data: ingestSchema }).strict(),
  z.object({ operation: z.literal('reindex'), data: ingestSchema }).strict(),
  z
    .object({
      operation: z.literal('search'),
      data: z.array(citationSchema).max(20),
    })
    .strict(),
  z.object({ operation: z.literal('remember'), data: id }).strict(),
  z.object({ operation: z.literal('replace_memory'), data: id }).strict(),
  z
    .object({ operation: z.literal('forget_document'), data: z.boolean() })
    .strict(),
  z
    .object({ operation: z.literal('forget_memory'), data: z.boolean() })
    .strict(),
]);
export type KnowledgeResponse = z.infer<typeof knowledgeResponseSchema>;
