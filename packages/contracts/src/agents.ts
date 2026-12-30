import { z } from 'zod';

const id = z.string().uuid();
const stamp = z.string().datetime({ offset: true });
const workspace = z.object({ workspace_id: id });
const model = z.enum(['fixture/alpha', 'fixture/beta', 'fixture/slow']);
const config = {
  title: z.string().min(1).max(120),
  instructions: z.string().min(1).max(2000),
  model,
  step_limit: z.number().int().min(1).max(25),
  unit_limit: z.number().int().min(1024).max(65536),
  timeout_seconds: z.number().int().min(10).max(120),
};
export const agentDefinitionSchema = workspace
  .extend({
    id,
    version: z.number().int().min(1).max(20),
    ...config,
    created_at: stamp,
  })
  .strict();
const step = z
  .object({
    sequence: z.number().int().min(1).max(3),
    action: z.enum(['draft', 'review', 'finalize']),
    text: z.string().min(1).max(1024),
    input_units: z.number().int().min(1).max(65536),
    output_units: z.number().int().min(1).max(1024),
  })
  .strict()
  .refine(
    (s) =>
      s.action === ['draft', 'review', 'finalize'][s.sequence - 1] &&
      new TextEncoder().encode(s.text).length === s.output_units,
  );
export const agentRunSchema = workspace
  .extend({
    id,
    agent_id: id,
    agent_version: z.number().int().min(1).max(20),
    prompt: z.string().min(1).max(4000),
    created_at: stamp,
    state: z.enum([
      'queued',
      'running',
      'succeeded',
      'failed',
      'cancelled',
      'reconciliation_required',
    ]),
    attempt: z.number().int().min(0).max(5),
    cancel_requested: z.boolean(),
    steps: z.array(step).max(3),
    result: z
      .object({
        text: z.string().min(1).max(1024),
        completed_steps: z.number().int().min(1).max(3),
        total_units: z.number().int().min(1).max(65536),
        cost_status: z.literal('not_applicable_synthetic'),
      })
      .strict()
      .nullable(),
    error_code: z
      .string()
      .regex(/^[A-Z][A-Z0-9_]{0,63}$/)
      .nullable(),
  })
  .strict()
  .refine(
    (r) =>
      r.steps.every((s, i) => s.sequence === i + 1) &&
      (r.state === 'succeeded') === (r.result !== null) &&
      (!r.result ||
        (r.result.completed_steps === r.steps.length &&
          r.result.text === r.steps.at(-1)?.text &&
          r.result.total_units ===
            r.steps.reduce(
              (sum, s) => sum + s.input_units + s.output_units,
              0,
            ))),
  );
export const agentCommandSchema = z.discriminatedUnion('operation', [
  workspace.extend({ operation: z.literal('agents') }).strict(),
  workspace
    .extend({
      operation: z.literal('save'),
      id,
      expected_version: z.number().int().min(0).max(19),
      ...config,
    })
    .strict(),
  workspace
    .extend({
      operation: z.literal('submit'),
      id,
      agent_id: id,
      agent_version: z.number().int().min(1).max(20),
      prompt: z.string().min(1).max(4000),
    })
    .strict(),
  workspace.extend({ operation: z.literal('runs'), agent_id: id }).strict(),
  workspace.extend({ operation: z.literal('read'), id }).strict(),
  workspace.extend({ operation: z.literal('cancel'), id }).strict(),
]);
export const agentResponseSchema = z.discriminatedUnion('operation', [
  z
    .object({
      operation: z.literal('agents'),
      data: z.array(agentDefinitionSchema).max(50),
    })
    .strict(),
  z
    .object({ operation: z.literal('save'), data: agentDefinitionSchema })
    .strict(),
  z.object({ operation: z.literal('submit'), data: agentRunSchema }).strict(),
  z
    .object({
      operation: z.literal('runs'),
      data: z.array(agentRunSchema).max(20),
    })
    .strict(),
  z.object({ operation: z.literal('read'), data: agentRunSchema }).strict(),
  z
    .object({
      operation: z.literal('cancel'),
      data: z
        .object({
          status: z.enum([
            'CANCEL_REQUESTED',
            'CANCELLED',
            'SUCCEEDED',
            'FAILED',
            'RECONCILIATION_REQUIRED',
          ]),
        })
        .strict(),
    })
    .strict(),
]);
export type AgentCommand = z.infer<typeof agentCommandSchema>;
export type AgentDefinition = z.infer<typeof agentDefinitionSchema>;
export type AgentRun = z.infer<typeof agentRunSchema>;
