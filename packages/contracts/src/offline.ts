import { z } from 'zod';

const id = z.string().uuid();
export const fixtureModelSchema = z.enum([
  'fixture/alpha',
  'fixture/beta',
  'fixture/slow',
]);
export const offlineStateSchema = z.enum([
  'queued',
  'running',
  'succeeded',
  'failed',
  'cancelled',
  'reconciliation_required',
]);
export const offlineThreadSchema = z
  .object({
    id,
    workspace_id: id,
    title: z.string().min(1).max(120),
    created_at: z.string(),
  })
  .strict();
export const offlineUsageSchema = z
  .object({
    input_units: z.number().int().min(0).max(65536),
    output_units: z.number().int().min(0).max(8192),
    total_units: z.number().int().min(0).max(73728),
    cost_status: z.literal('not_applicable_synthetic'),
  })
  .strict()
  .refine((u) => u.input_units + u.output_units === u.total_units);
const code = z.string().regex(/^[A-Z][A-Z0-9_]{0,63}$/);
export const offlineLaneSchema = z
  .object({
    model_id: fixtureModelSchema,
    text: z.string().max(8192).nullable(),
    error_code: code.nullable(),
    usage: offlineUsageSchema.nullable(),
  })
  .strict()
  .refine(
    (lane) =>
      (lane.text === null) === (lane.error_code !== null) &&
      (lane.text !== null || lane.usage === null),
  );
export const offlineRunSchema = z
  .object({
    id,
    workspace_id: id,
    thread_id: id.nullable(),
    kind: z.enum(['chat_response', 'comparison']),
    prompt: z.string().min(1).max(4000),
    models: z.array(fixtureModelSchema).min(1).max(3),
    regenerate_id: id.nullable(),
    created_at: z.string(),
    state: offlineStateSchema,
    attempt: z.number().int().min(0).max(5),
    cancel_requested: z.boolean(),
    result: z
      .object({ lanes: z.array(offlineLaneSchema).min(1).max(3) })
      .strict()
      .nullable(),
    error_code: code.nullable(),
    deltas: z
      .array(
        z
          .object({
            sequence: z.number().int().min(1).max(128),
            text: z.string().min(1).max(512),
          })
          .strict(),
      )
      .max(128),
    cancelled_models: z.array(fixtureModelSchema).max(3),
  })
  .strict()
  .refine(
    (r) =>
      new Set(r.models).size === r.models.length &&
      r.cancelled_models.every((m) => r.models.includes(m)) &&
      (r.kind === 'chat_response'
        ? r.thread_id !== null &&
          r.models.length === 1 &&
          r.cancelled_models.length === 0
        : r.thread_id === null &&
          r.models.length >= 2 &&
          r.deltas.length === 0) &&
      (r.state === 'succeeded') === (r.result !== null) &&
      (!r.result ||
        (r.result.lanes.length === r.models.length &&
          r.result.lanes.every((lane, i) => lane.model_id === r.models[i]))) &&
      r.deltas.every((d, i) => d.sequence === i + 1),
  );
export const offlineCancelSchema = z
  .object({
    status: z.enum([
      'CANCEL_REQUESTED',
      'CANCELLED',
      'SUCCEEDED',
      'FAILED',
      'RECONCILIATION_REQUIRED',
    ]),
  })
  .strict();
export const offlineCommandSchema = z.discriminatedUnion('operation', [
  z.object({ operation: z.literal('threads'), workspace_id: id }).strict(),
  z
    .object({
      operation: z.literal('create_thread'),
      workspace_id: id,
      id,
      title: z.string().trim().min(1).max(120),
    })
    .strict(),
  z
    .object({
      operation: z.literal('runs'),
      workspace_id: id,
      thread_id: id.nullable(),
    })
    .strict(),
  z
    .object({
      operation: z.literal('submit'),
      workspace_id: id,
      id,
      thread_id: id.nullable(),
      prompt: z.string().min(1).max(4000),
      models: z.array(fixtureModelSchema).min(1).max(3),
      regenerate_id: id.nullable(),
    })
    .strict(),
  z.object({ operation: z.literal('read'), workspace_id: id, id }).strict(),
  z
    .object({
      operation: z.literal('cancel'),
      workspace_id: id,
      id,
      model: fixtureModelSchema.nullable(),
    })
    .strict(),
]);
export type OfflineCommand = z.infer<typeof offlineCommandSchema>;
export type OfflineThread = z.infer<typeof offlineThreadSchema>;
export type OfflineRun = z.infer<typeof offlineRunSchema>;
export type FixtureModel = z.infer<typeof fixtureModelSchema>;
