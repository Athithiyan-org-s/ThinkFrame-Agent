// Client transport types only. Python owns execution, policy and persistence.
import { z } from 'zod';

const id = z.string().uuid();
const scope = { workspace_id: id };
const contextFields = {
  ...scope,
  id,
  mode: z.enum(['chat', 'agent', 'objective']),
  prompt: z.string().min(1).max(2000),
  max_output: z.number().int().min(1).max(512),
  collection: z.string().min(1).max(80).optional(),
  method: z.enum(['text', 'vector', 'hybrid']).optional(),
  document_query: z.string().min(1).max(256).nullable(),
  use_memories: z.boolean(),
};
export const routePriority = z.enum([
  'bound',
  'first',
  'elapsed',
  'tokens',
  'completion',
]);
const turnScope = {
  ...scope,
  id,
  source_id: id,
  action: z.enum(['edit', 'continue', 'regenerate']),
};
const turnFields = {
  ...turnScope,
  prompt: z.string().min(1).max(4000).optional(),
  max_output: z.number().int().min(1).max(512).optional(),
};
const turnDigest = z.string().regex(/^[0-9a-f]{64}$/);
export const reviewedTurn = z
  .object({
    ...turnScope,
    actor_id: id,
    model_id: z.string().regex(/^models\/[a-zA-Z0-9._-]+$/),
    prompt: z.string().min(1).max(4000),
    max_output: z.number().int().min(1).max(512),
    binding: turnDigest,
    evidence: turnDigest,
    destination: z.string(),
    decision: turnDigest,
  })
  .strict()
  .refine(
    (v) =>
      v.destination ===
      'https://generativelanguage.googleapis.com/v1beta/' +
        v.model_id +
        ':streamGenerateContent?alt=sse',
  );
export const geminiCommand = z.discriminatedUnion('operation', [
  z.object({ ...turnFields, operation: z.literal('turn_preview') }).strict(),
  z
    .object({
      ...turnFields,
      operation: z.literal('turn_submit'),
      decision: turnDigest,
      consent: z.literal(true),
    })
    .strict(),
  z.object({ ...scope, operation: z.literal('hosted_capacity') }).strict(),
  z
    .object({
      ...scope,
      operation: z.literal('objective_start'),
      allow_local_recovery: z.literal(true).optional(),
      id,
      task: z.string().min(1).max(2400),
      aggregate_input_limit: z.number().int().min(1).max(3999996).optional(),
      aggregate_total_limit: z.number().int().min(2).max(4001280).optional(),
      max_output: z.number().int().min(1).max(512),
      consent: z.literal(true),
    })
    .strict(),
  z
    .object({ ...scope, operation: z.literal('objective_stop'), root_id: id })
    .strict(),
  z
    .object({ ...scope, operation: z.literal('objective_read'), root_id: id })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('objective_recovery'),
      root_id: id,
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('objective_forget'),
      root_id: id,
      ids: z.array(id).min(1).max(4),
      consent: z.literal(true),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('objective_siblings'),
      root_id: id,
      revision: z.number().int().min(1).max(2147483646),
      children: z
        .array(
          z
            .object({
              id,
              digest: z.string().regex(/^[a-f0-9]{64}$/),
              consent: z.literal(true),
            })
            .strict(),
        )
        .length(2),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('objective_advance'),
      root_id: id,
      digest: z.string().regex(/^[a-f0-9]{64}$/),
      consent: z.literal(true),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('routes'),
      source_id: id,
      priority: routePriority.optional(),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('reroute'),
      source_id: id,
      id,
      model_id: z
        .string()
        .max(200)
        .regex(/^models\/[a-zA-Z0-9._-]+$/),
      digest: z.string().regex(/^[a-f0-9]{64}$/),
      consent: z.literal(true),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('thread'),
      source_id: id,
      offset: z.number().int().min(0).max(90),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('edit'),
      source_id: id,
      id,
      prompt: z.string().min(1).max(4000),
      max_output: z.number().int().min(1).max(512),
      consent: z.literal(true),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('browse'),
      archived: z.boolean(),
      query: z.string().max(100),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('forget_thread'),
      id,
      conversation_stamp: z.string().regex(/^[0-9a-f]{32}$/),
      turn_count: z.number().int().min(1).max(100),
      consent: z.literal(true),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('organize'),
      id,
      conversation_stamp: z
        .string()
        .regex(/^[a-f0-9]{32}$/)
        .optional(),
      title: z.string().max(100),
      pinned: z.boolean(),
      archived: z.boolean(),
      revision: z.number().int().nonnegative(),
    })
    .strict(),
  z.object({ ...scope, operation: z.literal('list') }).strict(),
  z
    .object({ ...contextFields, operation: z.literal('context_preview') })
    .strict(),
  z
    .object({
      ...contextFields,
      operation: z.literal('context_submit'),
      digest: z.string().regex(/^[a-f0-9]{64}$/),
      consent: z.literal(true),
    })
    .strict(),
  z.object({ ...scope, operation: z.literal('agent_list') }).strict(),
  z
    .object({ ...scope, operation: z.literal('agent_read'), root_id: id })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('agent_start'),
      id,
      task: z.string().min(1).max(1200),
      max_output: z.number().int().min(1).max(512),
      consent: z.literal(true),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('agent_advance'),
      root_id: id,
      stage: z.enum(['review', 'finalize']),
      consent: z.literal(true),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('continue'),
      id,
      source_id: id,
      prompt: z.string().min(1).max(2000),
      max_output: z.number().int().min(1).max(512),
      consent: z.literal(true),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('submit'),
      id,
      prompt: z.string().min(1).max(4000),
      max_output: z.number().int().min(1).max(512),
      consent: z.literal(true),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('regenerate'),
      id,
      source_id: id,
      consent: z.literal(true),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('compare'),
      ids: z
        .array(id)
        .min(2)
        .max(4)
        .refine(
          (ids) =>
            new Set(ids.map((id) => id.toLowerCase())).size === ids.length,
        ),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('read'),
      id,
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('cancel'),
      id,
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('forget'),
      id,
    })
    .strict(),
]);
export type GeminiCommand = z.infer<typeof geminiCommand>;

const usage = z
  .object({
    input_tokens: z.number().int().min(0).max(1000000),
    output_tokens: z.number().int().min(1).max(512),
    total_tokens: z.number().int().min(1).max(1000000),
    cost_status: z.literal('zero_verified'),
  })
  .strict();

export const geminiRun = z
  .object({
    receipt: z
      .object({
        id,
        request_id: id,
        verified_at: z.string().datetime({ offset: true }),
        recorded_at: z.string().datetime({ offset: true }),
        release_delay_ms: z.number().int().nonnegative().safe(),
      })
      .strict()
      .nullish(),
    id,
    workspace_id: id,
    actor_id: id,
    kind: z.literal('gemini_chat'),
    state: z.enum([
      'queued',
      'running',
      'succeeded',
      'failed',
      'cancelled',
      'reconciliation_required',
    ]),
    prompt: z.string().min(1).max(4000),
    model_id: z
      .string()
      .regex(/^models\/[a-zA-Z0-9._-]+$/)
      .max(200),
    max_output: z.number().int().min(1).max(512),
    created_at: z.string(),
    expires_at: z.string(),
    error_code: z.string().nullable(),
    answer_state: z.enum(['not_available', 'accounting_pending', 'available']),
    answer: z.string().max(12000).nullable(),
    usage: usage.nullable(),
    timing: z
      .object({
        first_delta_ms: z.number().int().min(0).max(120000),
        stream_ms: z.number().int().min(0).max(120000),
        finish_reason: z.enum(['stop', 'length']),
      })
      .strict()
      .refine((t) => t.first_delta_ms <= t.stream_ms)
      .nullish(),
    queue_to_answer_ms: z.number().int().nonnegative().nullish(),
  })
  .strict()
  .superRefine((row, ctx) => {
    const released = row.answer_state === 'available';
    const invalid = released
      ? row.state !== 'succeeded' ||
        !row.answer?.trim() ||
        !row.usage ||
        row.usage.output_tokens > row.max_output ||
        row.usage.input_tokens + row.usage.output_tokens >
          row.usage.total_tokens ||
        new TextEncoder().encode(row.answer).length > 12000
      : row.answer !== null ||
        row.usage !== null ||
        row.timing != null ||
        (row.answer_state === 'accounting_pending' &&
          row.state !== 'succeeded') ||
        (row.answer_state === 'not_available' && row.state === 'succeeded');
    if (
      invalid ||
      (row.receipt &&
        (row.receipt.request_id !== row.id || row.answer_state !== 'available'))
    )
      ctx.addIssue({ code: 'custom', message: 'Invalid answer release' });
  });
export const geminiHistory = z.array(geminiRun).max(10);
export const geminiCancel = z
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
export const geminiForget = z.object({ removed: z.boolean() }).strict();
export type GeminiRun = z.infer<typeof geminiRun>;

export const geminiAgent = z
  .object({
    root_id: id,
    workspace_id: id,
    actor_id: id,
    task: z.string().min(1).max(1200),
    max_output: z.number().int().min(1).max(512),
    stages: z
      .array(
        z
          .object({
            role: z.enum(['draft', 'review', 'finalize']),
            id,
            run: geminiRun.nullable(),
          })
          .strict(),
      )
      .length(3),
    next_stage: z.enum(['review', 'finalize']).nullable(),
  })
  .strict()
  .superRefine((view, ctx) => {
    if (
      view.stages.map((stage) => stage.role).join(',') !==
        'draft,review,finalize' ||
      view.stages[0].id !== view.root_id ||
      !view.stages[0].run ||
      new Set(view.stages.map((stage) => stage.id)).size !== 3 ||
      view.stages.some(
        (stage) =>
          stage.run &&
          (stage.run.id !== stage.id ||
            stage.run.actor_id !== view.actor_id ||
            stage.run.workspace_id !== view.workspace_id),
      )
    )
      ctx.addIssue({ code: 'custom', message: 'Invalid agent view' });
  });
export type GeminiAgent = z.infer<typeof geminiAgent>;

export const geminiContextPreview = z
  .object({
    ...scope,
    id,
    actor_id: id,
    mode: z.enum(['chat', 'agent', 'objective']),
    model_id: z
      .string()
      .regex(/^models\/[a-zA-Z0-9._-]+$/)
      .max(200),
    max_output: z.number().int().min(1).max(512),
    prompt: z.string().min(1).max(4000),
    digest: z.string().regex(/^[a-f0-9]{64}$/),
    documents: z
      .array(
        z
          .object({
            document_id: id,
            revision: z.string().regex(/^[a-f0-9]{64}$/),
            ordinal: z.number().int().min(0).max(511),
          })
          .strict(),
      )
      .max(4),
    memory_ids: z.array(id).max(2),
  })
  .strict()
  .refine(
    (row) =>
      new TextEncoder().encode(row.prompt).length <= 4000 &&
      row.documents.length + row.memory_ids.length > 0,
  );
export type GeminiContextPreview = z.infer<typeof geminiContextPreview>;

const objectiveBudget = z
  .object({
    limit: z.number().int().min(1).max(1280),
    reserved: z.number().int().min(0).max(1280),
    released: z.number().int().min(0).max(1280),
    support_limit: z.number().int().min(0).max(768),
    support_reserved: z.number().int().min(0).max(768),
  })
  .strict()
  .refine(
    (b) =>
      b.released <= b.reserved &&
      b.reserved <= b.limit &&
      b.support_reserved <= b.support_limit &&
      b.support_reserved <= b.reserved &&
      b.limit - b.support_limit >= 1 &&
      b.limit - b.support_limit <= 512,
  );

const tokenCount = z.number().int().min(0).max(4000000);
const objectiveTokenBudget = z
  .object({
    ...scope,
    actor_id: id,
    root_id: id,
    input_limit: z.number().int().min(1).max(3999996),
    total_limit: z.number().int().min(2).max(4001280),
    input_reserved: tokenCount,
    total_reserved: tokenCount,
    input_charged: tokenCount,
    total_charged: tokenCount,
    verified_input: tokenCount,
    verified_total: tokenCount,
    reservations: z.number().int().min(1).max(4),
    unsettled: z.number().int().min(0).max(4),
    within_limit: z.boolean(),
  })
  .strict()
  .refine(
    (b) =>
      b.total_limit - b.input_limit >= 1 &&
      b.total_limit - b.input_limit <= 1280 &&
      b.input_reserved >= 1 &&
      b.total_reserved >= 2 &&
      b.verified_input <= b.input_charged &&
      b.input_charged <= b.input_reserved &&
      b.input_reserved <= b.total_reserved &&
      b.verified_total <= b.total_charged &&
      b.total_charged <= b.total_reserved &&
      b.input_charged <= b.total_charged &&
      b.verified_input <= b.verified_total &&
      b.unsettled <= b.reservations &&
      b.within_limit ===
        (b.input_charged <= b.input_limit && b.total_charged <= b.total_limit),
  );

const objectiveNext = z
  .object({
    id,
    model_id: z.string().max(200),
    prompt: z.string().min(1).max(4000),
    max_output: z.number().int().min(1).max(512),
    sources: z.array(id).max(3),
    role: z.string().max(24),
    digest: z.string().regex(/^[a-f0-9]{64}$/),
  })
  .strict();

export const objectiveView = z
  .object({
    budget: objectiveBudget.optional(),
    token_budget: objectiveTokenBudget.optional(),
    ...scope,
    root_id: id,
    actor_id: id,
    task: z.string().min(1).max(2400),
    local_job: id.nullish(),
    local_outcome: z
      .enum(['pending', 'queued', 'expired', 'unavailable'])
      .optional(),
    reason: z
      .enum(['stopped', 'missing_request', 'budget_unavailable'])
      .optional(),
    status: z.enum(['waiting', 'ready', 'blocked', 'completed']),
    steps: z
      .array(
        z
          .object({
            node: z.string().regex(/^[a-z][a-z0-9_-]{0,23}$/),
            role: z.enum([
              'plan',
              'answer',
              'analyze',
              'outline',
              'critique',
              'compose',
              'chat',
              'finalize',
            ]),
            run: geminiRun,
          })
          .strict(),
      )
      .min(1)
      .max(4),
    next: objectiveNext.nullable(),
    siblings: z
      .object({
        revision: z.number().int().min(1).max(2147483646),
        children: z.array(objectiveNext).length(2),
      })
      .strict()
      .optional(),
  })
  .strict()
  .refine((v) => {
    const root = v.steps[0]?.run;
    const budget = v.budget;
    if (
      v.token_budget &&
      (v.token_budget.root_id !== v.root_id ||
        v.token_budget.workspace_id !== v.workspace_id ||
        v.token_budget.actor_id !== v.actor_id ||
        (!v.token_budget.within_limit && v.status === 'ready'))
    )
      return false;
    if (v.siblings) {
      const [a, b] = v.siblings.children;
      if (
        !a ||
        !b ||
        !v.next ||
        !root ||
        !budget ||
        v.status !== 'ready' ||
        a.id === b.id ||
        a.digest === b.digest ||
        a.id !== v.next.id ||
        a.digest !== v.next.digest ||
        a.prompt !== v.next.prompt ||
        a.max_output !== v.next.max_output ||
        a.model_id !== v.next.model_id ||
        a.role !== v.next.role ||
        a.sources.join(',') !== v.next.sources.join(',') ||
        budget.reserved + a.max_output + b.max_output > budget.limit ||
        budget.support_reserved + a.max_output + b.max_output >
          budget.support_limit ||
        v.siblings.children.some(
          (child) =>
            !['analyze', 'outline', 'critique', 'compose', 'chat'].includes(
              child.role,
            ) ||
            child.max_output > 256 ||
            child.model_id !== root.model_id ||
            v.steps.some((step) => step.run.id === child.id) ||
            new Set(child.sources).size !== child.sources.length ||
            child.sources.some(
              (source) =>
                !v.steps.some(
                  (step) =>
                    step.run.id === source &&
                    step.run.answer_state === 'available',
                ),
            ),
        )
      )
        return false;
    }
    if (
      budget &&
      (budget.reserved !==
        v.steps.reduce((sum, step) => sum + step.run.max_output, 0) ||
        budget.released !==
          v.steps.reduce(
            (sum, step) => sum + (step.run.usage?.output_tokens ?? 0),
            0,
          ) ||
        budget.support_reserved !==
          v.steps.reduce(
            (sum, step) =>
              sum + (step.node === 'answer' ? 0 : step.run.max_output),
            0,
          ) ||
        (v.next && budget.reserved + v.next.max_output > budget.limit))
    )
      return false;
    return (
      root?.id === v.root_id &&
      v.steps.every(
        ({ run }) =>
          run.workspace_id === v.workspace_id &&
          run.actor_id === v.actor_id &&
          run.model_id === root.model_id,
      ) &&
      (v.status === 'ready') === !!v.next &&
      (!v.next ||
        (new Set(v.next.sources).size === v.next.sources.length &&
          v.next.sources.every((id) =>
            v.steps.some((step) => step.run.id === id),
          ) &&
          v.next.model_id === root.model_id &&
          v.steps.every(({ run }) => run.answer_state === 'available')))
    );
  });
export type ObjectiveView = z.infer<typeof objectiveView>;

const retainedObjectiveEntry = z
  .object({
    id,
    node: z.string().regex(/^[a-z][a-z0-9_-]{0,23}$/),
    state: z.enum([
      'queued',
      'running',
      'succeeded',
      'failed',
      'cancelled',
      'reconciliation_required',
    ]),
    created_at: z.string().datetime({ offset: true }),
    expires_at: z.string().datetime({ offset: true }),
    answer_state: z.enum(['not_available', 'accounting_pending', 'available']),
    receipt_id: id.nullable(),
    released_output_tokens: z.number().int().min(1).max(512).nullable(),
  })
  .strict()
  .refine(
    (row) =>
      Date.parse(row.expires_at) > Date.parse(row.created_at) &&
      (row.answer_state === 'available') ===
        (row.released_output_tokens !== null) &&
      (row.answer_state === 'available'
        ? row.state === 'succeeded'
        : row.receipt_id === null),
  );
export const objectiveRecoveryView = z
  .object({
    ...scope,
    root_id: id,
    actor_id: id,
    root_status: z.enum(['retained', 'unavailable']),
    entries: z.array(retainedObjectiveEntry).min(1).max(4),
  })
  .strict()
  .refine(
    (view) =>
      new Set(view.entries.map((row) => row.id)).size === view.entries.length &&
      new Set(view.entries.map((row) => row.node)).size ===
        view.entries.length &&
      view.entries.some((row) => row.id === view.root_id) ===
        (view.root_status === 'retained'),
  );
export type ObjectiveRecoveryView = z.infer<typeof objectiveRecoveryView>;

export const historyIndex = z
  .array(
    z
      .object({
        conversation_stamp: z.string().regex(/^[a-f0-9]{32}$/),
        turn_count: z.number().int().positive(),
        ...scope,
        id,
        actor_id: id,
        created_at: z.string(),
        state: z.string().max(40),
        revision: z.number().int().nonnegative(),
        archived: z.boolean(),
        pinned: z.boolean(),
        title: z.string().max(200).nullable(),
        preview: z.string().max(200),
        objective: z.boolean(),
      })
      .strict(),
  )
  .max(100);
export type HistoryEntry = z.infer<typeof historyIndex>[number];

export const routeChoices = z
  .object({
    priority: routePriority.optional(),
    ...scope,
    actor_id: id,
    source_id: id,
    prompt: z.string().min(1).max(4000),
    max_output: z.number().int().min(1).max(512),
    options: z
      .array(
        z
          .object({
            model_id: z
              .string()
              .max(200)
              .regex(/^models\/[a-zA-Z0-9._-]+$/),
            samples: z.number().int().min(0).max(24),
            remaining_requests: z.number().int().positive().safe(),
            median_ms: z.number().int().min(0).max(120000).nullable(),
            length_stops: z.number().int().min(0).max(24).optional(),
            median_tokens: z
              .number()
              .int()
              .positive()
              .safe()
              .nullable()
              .optional(),
            median_first_ms: z.number().int().min(0).max(120000).nullable(),
            digest: z.string().regex(/^[a-f0-9]{64}$/),
            input_bound: z.number().int().min(1).max(999999),
          })
          .strict(),
      )
      .max(16),
  })
  .strict();

// Advisory actor-scoped policy status, not an execution grant or a quota preview.
export const hostedEffectCapacity = z
  .object({
    ...scope,
    actor_id: id,
    revision: z.number().int().min(0).max(2147483646),
    enforced: z.boolean(),
    policy_valid_until: z.string().datetime({ offset: true }).nullable(),
    one_in_flight: z.literal(true),
    scope_status: z.enum([
      'inactive',
      'expired',
      'missing',
      'blocked',
      'configured',
    ]),
    own_claimed: z.number().int().nonnegative().safe(),
    own_uncertain: z.number().int().nonnegative().safe(),
  })
  .strict()
  .refine(
    (row) =>
      row.enforced === (row.policy_valid_until !== null) &&
      row.enforced === (row.scope_status !== 'inactive'),
  );
