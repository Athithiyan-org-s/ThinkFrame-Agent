import { z } from 'zod';

const id = z.string().uuid();
const scope = { workspace_id: id };
const mode = z.enum(['chat', 'team']);
const prompt = z.string().min(1).max(8000);
const maxOutput = z.number().int().min(1).max(512);

export const agentPolicy = z
  .object({
    roles: z
      .array(z.enum(['analyze', 'outline', 'compose', 'critique']))
      .max(4),
    support_tokens: z.number().int().min(0).max(768),
    parallelism: z.number().int().min(1).max(2),
  })
  .strict()
  .refine((p) => new Set(p.roles).size === p.roles.length);
export type AgentPolicy = z.infer<typeof agentPolicy>;
const answerGrant = z
  .object({
    agent: z.enum(['answer', 'analyze', 'compose', 'outline', 'critique']),
    tool: z.enum(['sha256', 'text_stats', 'line_diff']),
  })
  .strict();
export type ToolAgent = z.infer<typeof answerGrant>['agent'];
const repositoryGrant = z
  .object({
    agent: z.enum(['answer', 'analyze']),
    tool: z.literal('github_public'),
    consent: z.literal(true),
    revision: z.number().int().min(0).max(2147483646),
    snapshot: z.string().regex(/^[a-f0-9]{64}$/),
  })
  .strict();
const doi = z
  .string()
  .regex(/^10\.[0-9]{4,9}\/[A-Za-z0-9][A-Za-z0-9._():;-]{0,159}$/);
const citationGrant = z
  .object({
    agent: z.enum(['answer', 'analyze']),
    tool: z.enum(['crossref_work', 'datacite_record']),
    consent: z.literal(true),
    doi,
  })
  .strict();
const observedGrant = answerGrant.extend({
  tool: z.enum([
    'sha256',
    'text_stats',
    'line_diff',
    'github_public',
    'crossref_work',
    'datacite_record',
  ]),
});
export const toolHistory = z
  .array(
    observedGrant
      .extend({
        id,
        actor_id: id,
        workspace_id: id,
        created_at: z.string(),
        state: z.enum(['requested', 'returned', 'rejected']),
        objective_id: id.nullish(),
        agent_id: z
          .string()
          .regex(/^[a-z][a-z0-9_-]{0,23}$/)
          .nullish(),
        payload_digest: z
          .string()
          .regex(/^[a-f0-9]{64}$/)
          .nullish(),
        dispatched_at: z.string().nullish(),
      })
      .strict(),
  )
  .max(50);
export type AnswerTool = z.infer<typeof answerGrant>['tool'];

const taskId = z.string().regex(/^[a-z][a-z0-9_-]{0,23}$/);
const digest = z.string().regex(/^[a-f0-9]{64}$/);
const modelNode = z
  .object({
    id: taskId,
    role: z.enum(['analyze', 'outline', 'compose', 'critique']),
    objective: z.string().trim().min(1).max(220),
    after: z.array(taskId).max(2),
  })
  .strict();
const toolNode = answerGrant
  .extend({
    id: taskId,
    role: z.literal('tool'),
    after: z.array(taskId).max(2),
    consent: z.literal(true),
  })
  .strict();
export const explicitPlan = z
  .object({
    explicit: z.literal(true),
    tasks: z
      .array(z.union([modelNode, toolNode]))
      .min(1)
      .max(3),
  })
  .strict()
  .superRefine((plan, ctx) => {
    const seen = new Set<string>();
    for (const node of plan.tasks) {
      if (
        ['plan', 'answer'].includes(node.id) ||
        seen.has(node.id) ||
        new Set(node.after).size !== node.after.length ||
        node.after.some((dep) => !seen.has(dep))
      )
        ctx.addIssue({ code: 'custom', message: 'Invalid explicit graph' });
      seen.add(node.id);
    }
    if (!plan.tasks.some((node) => node.role === 'tool'))
      ctx.addIssue({ code: 'custom', message: 'Choose at least one tool' });
  });
export type ExplicitPlan = z.infer<typeof explicitPlan>;
export type ExplicitNode = ExplicitPlan['tasks'][number];
const nodeToolActivity = answerGrant
  .extend({
    task_id: taskId,
    payload_digest: digest,
    expires_at: z.string(),
    state: z.enum([
      'available',
      'requested',
      'returned',
      'rejected',
      'revoked',
      'expired',
    ]),
    invocation_id: id.nullish(),
    dispatched_at: z.string().nullish(),
    revoked_at: z.string().nullish(),
  })
  .strict()
  .refine(
    (row) =>
      (!['requested', 'returned', 'rejected'].includes(row.state) ||
        Boolean(row.invocation_id)) &&
      (!row.dispatched_at || Boolean(row.invocation_id)) &&
      (row.state === 'revoked') === Boolean(row.revoked_at) &&
      !(row.revoked_at && row.dispatched_at) &&
      (row.state !== 'returned' || Boolean(row.dispatched_at)),
  );

export const evidencePreview = z
  .object({
    ...scope,
    id,
    actor_id: id,
    prompt: z.string().min(1).max(2000),
    digest: z.string().regex(/^[0-9a-f]{64}$/),
  })
  .strict();
export const localCommand = z.discriminatedUnion('operation', [
  z
    .object({
      ...scope,
      operation: z.literal('evidence_preview'),
      id,
      sources: z.array(id).min(1).max(3),
      recovery_root: id.optional(),
      objective: z.string().min(1).max(400),
      consent: z.literal(false),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('released_evidence'),
      id,
      digest: z.string().regex(/^[0-9a-f]{64}$/),
      sources: z.array(id).min(1).max(3),
      recovery_root: id.optional(),
      objective: z.string().min(1).max(400),
      consent: z.literal(true),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('workflow_objective'),
      citation_ranks: z.array(z.number().int().min(1).max(3)).min(1).max(2)
        .refine((v) => v.length === 1 || v[0] < v[1]).optional(),
      id,
      workflow_id: id,
      node: z.string().regex(/^[a-z][a-z0-9_-]{0,39}$/),
      objective: z.string().min(1).max(600),
      consent: z.literal(true),
    })
    .strict(),
  z.object({ ...scope, operation: z.literal('tool_history') }).strict(),
  z.object({ ...scope, operation: z.literal('list') }).strict(),
  z
    .object({
      ...scope,
      operation: z.literal('submit'),
      id,
      mode,
      policy: agentPolicy.optional(),
      grant: answerGrant.optional(),
      explicit_plan: explicitPlan.optional(),
      collection: z.string().min(1).max(80).optional(),
      use_documents: z.boolean().optional(),
      use_memories: z.boolean().optional(),
      prompt: prompt.max(4000),
      max_output: maxOutput,
      parent_id: id.nullable(),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('direct'),
      mode,
      policy: agentPolicy.optional(),
      prompt,
      grant: z.union([answerGrant, repositoryGrant, citationGrant]).optional(),
      collection: z.string().min(1).max(80).optional(),
      max_output: maxOutput,
      use_documents: z.boolean(),
      use_memories: z.boolean(),
      task: z
        .enum(['research', 'coding', 'documents', 'data', 'creative'])
        .optional(),
      data_csv: z.string().max(16384).optional(),
    })
    .strict(),
  z.object({ ...scope, operation: z.literal('read'), id }).strict(),
  z.object({ ...scope, operation: z.literal('cancel'), id }).strict(),
  z
    .object({
      ...scope,
      operation: z.literal('revoke_tool'),
      id,
      consent: z.literal(true),
    })
    .strict(),
  z
    .object({
      ...scope,
      operation: z.literal('revoke_node_tool'),
      id,
      task_id: taskId,
      consent: z.literal(true),
    })
    .strict(),
  z.object({ ...scope, operation: z.literal('forget'), id }).strict(),
]);
export type LocalCommand = z.infer<typeof localCommand>;

const step = z
  .object({
    role: z.enum([
      'chat',
      'draft',
      'review',
      'finalize',
      'analyze',
      'outline',
      'critique',
      'compose',
      'tool',
    ]),
    text: z.string().max(1800),
    prompt_tokens: z.number().int().min(0).max(4096),
    completion_tokens: z.number().int().min(0).max(512),
    task_id: taskId.optional(),
    after: z.array(taskId).max(3).optional(),
    tool: answerGrant.shape.tool.nullish(),
    invocation_id: id.nullish(),
  })
  .strict();
const result = z
  .object({
    model: z.literal('thinkframe-local'),
    text: z.string().min(1).max(32768),
    finish_reason: z.enum(['stop', 'length']),
    prompt_tokens: z.number().int().min(0).max(4096),
    completion_tokens: maxOutput,
    cost_status: z.literal('local_no_provider_charge'),
  })
  .strict();

const planned = result
  .extend({
    structured: z.boolean().nullish(),
    explicit: z.literal(true).nullish(),
    steps: z.array(step).min(1).max(4),
    total_prompt_tokens: z.number().int().min(0).max(16384),
    total_completion_tokens: z.number().int().min(1).max(1280),
    planning: z
      .object({
        prompt_tokens: z.number().int().min(0).max(4096),
        completion_tokens: z.number().int().min(1).max(256),
        interpretation: z.array(z.object({
          intent: z.enum(['question', 'reasoning', 'mathematics', 'writing', 'coding', 'debugging',
            'research', 'document', 'data_analysis', 'image', 'audio', 'video', 'creative', 'workflow', 'mixed']),
          anchor: z.string().min(4).max(100),
          task_ids: z.array(taskId).max(2),
        }).strict()).min(1).max(4).nullish(),
      })
      .strict()
      .optional(),
    incomplete_tasks: z.array(taskId).min(1).max(3).optional(),
  })
  .strict()
  .superRefine((value, ctx) => {
    const final = value.steps[value.steps.length - 1];
    const incomplete = new Set(value.incomplete_tasks);
    const done = new Set<string>();
    const validGraph = value.steps.every((item) => {
      if (
        !item.task_id ||
        !item.after ||
        incomplete.has(item.task_id) ||
        done.has(item.task_id) ||
        item.after.some(
          (id) => !done.has(id) && !(item === final && incomplete.has(id)),
        )
      )
        return false;
      done.add(item.task_id);
      return true;
    });
    const historical =
      value.steps.every(
        (item) => item.task_id === undefined && item.after === undefined,
      ) &&
      ['chat', 'draft,review,finalize'].includes(
        value.steps.map((item) => item.role).join(','),
      ) &&
      !value.planning &&
      !value.incomplete_tasks;
    const totalOutput = value.steps.reduce(
      (total, item) => total + item.completion_tokens,
      value.planning?.completion_tokens ?? 0,
    );
    const totalInput = value.steps.reduce(
      (total, item) => total + item.prompt_tokens,
      value.planning?.prompt_tokens ?? 0,
    );
    const validUsage = value.steps.every((item) =>
      item.role === 'tool'
        ? Boolean(
            value.explicit &&
              item.tool &&
              item.invocation_id &&
              item.prompt_tokens === 0 &&
              item.completion_tokens === 0,
          )
        : item.completion_tokens > 0 && !item.tool && !item.invocation_id,
    );
    if (
      !validUsage ||
      (value.structured && (value.planning || historical || value.explicit)) ||
      (value.explicit && (value.planning || historical)) ||
      done.size + incomplete.size >
        (value.structured || value.explicit ? 4 : 3) ||
      (!historical &&
        (!validGraph ||
          final.task_id !== 'answer' ||
          final.after?.length !== done.size + incomplete.size - 1)) ||
      totalOutput !== value.total_completion_tokens ||
      totalInput !== value.total_prompt_tokens ||
      final.completion_tokens !== value.completion_tokens ||
      final.prompt_tokens !== value.prompt_tokens
    ) {
      ctx.addIssue({ code: 'custom', message: 'Invalid objective result' });
    }
  });

export const localResult = z.union([planned, result]);
const profileDecimal = z.string().regex(/^-?[0-9]{1,12}(?:[.][0-9]{1,8})?$/);
export const dataProfile = z
  .object({
    rows: z.number().int().min(1).max(250),
    columns: z
      .array(
        z
          .object({
            name: z.string().min(1).max(40).refine((name) =>
              name.trim() === name && !/[\p{Cc}\p{Cs}]/u.test(name) &&
              new TextEncoder().encode(name).length <= 40),
            missing: z.number().int().min(0).max(250),
            numeric: z.number().int().min(0).max(250),
            other: z.number().int().min(0).max(250),
            minimum: profileDecimal.nullable().optional(),
            maximum: profileDecimal.nullable().optional(),
            mean: profileDecimal.nullable().optional(),
          })
          .strict()
          .refine((column) => [column.minimum, column.maximum, column.mean]
            .every((value) => (value != null) === (column.numeric > 0))),
      )
      .min(1)
      .max(12),
  })
  .strict()
  .refine((p) =>
    new Set(p.columns.map((c) => c.name)).size === p.columns.length &&
    p.columns.every((c) => c.missing + c.numeric + c.other === p.rows),
  );
export const directResult = z
  .object({
    tool_activity: observedGrant
      .extend({
        invocation_id: id,
        data: z.union([
          z
            .object({
              doi,
              title: z.string().min(1).max(300),
              publisher: z.string().max(140).optional(),
              authors: z.string().max(290).optional(),
              year: z.number().int().min(1000).max(9999).optional(),
              snapshot: z.string().regex(/^[a-f0-9]{64}$/),
            })
            .strict(),
          z
            .object({
              repositories: z.number().int().min(1).max(5),
              snapshot: z.string().regex(/^[a-f0-9]{64}$/),
            })
            .strict(),
          z
            .object({
              added: z.number().int().min(0).max(512),
              removed: z.number().int().min(0).max(512),
              unchanged: z.number().int().min(0).max(512),
            })
            .strict(),
          z.object({ sha256: z.string().regex(/^[a-f0-9]{64}$/) }).strict(),
          z
            .object({
              bytes: z.number(),
              characters: z.number(),
              lines: z.number(),
              words: z.number(),
            })
            .strict(),
        ]),
      })
      .strict()
      .optional(),
    data_profile: dataProfile.optional(),
    result: localResult,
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
  .strict();
export type DirectResult = z.infer<typeof directResult>;

const modelRoute = z
  .discriminatedUnion('mode', [
    z
      .object({
        mode: z.literal('legacy'),
        alias: z.literal('thinkframe-local'),
      })
      .strict(),
    z
      .object({
        mode: z.literal('registered'),
        alias: z.string().min(1).max(180),
        engine: z.enum(['llama.cpp', 'transformers']),
        artifact_digest: z.string().regex(/^[0-9a-f]{64}$/),
        inventory_digest: z.string().regex(/^[0-9a-f]{64}$/),
        revision: z.string().regex(/^[a-zA-Z0-9._-]{1,80}$/),
        device: z.enum(['cpu', 'cuda']),
        device_identity: z.string().max(40),
        max_output: z.number().int().min(1).max(512),
      })
      .strict(),
  ])
  .superRefine((route, ctx) => {
    if (
      route.mode === 'registered' &&
      (route.alias !==
        `thinkframe-local-${route.artifact_digest}-${route.engine === 'llama.cpp' ? 'llama' : 'transformers'}-${route.device_identity}` ||
        (route.device === 'cpu'
          ? route.device_identity !== 'cpu'
          : !/^GPU-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(
              route.device_identity,
            ) ||
            route.device_identity ===
              'GPU-00000000-0000-0000-0000-000000000000'))
    )
      ctx.addIssue({ code: 'custom', message: 'Invalid local route' });
  });
const promptAccounting = z.object({
  root_id: id,
  input_limit: z.number().int().min(1).max(65536),
  input_reserved: z.number().int().nonnegative(),
  input_remaining: z.number().int().nonnegative(),
  output_limit: z.number().int().min(1).max(5120),
  output_reserved: z.number().int().nonnegative(),
  output_remaining: z.number().int().nonnegative(),
  nodes: z.array(z.object({
    run_id: id,
    node: taskId,
    state: z.enum(['reserved', 'published', 'preflight', 'dispatched', 'settled', 'uncertain']),
    input_tokens: z.number().int().min(1).max(4096),
    output_tokens: maxOutput,
    actual_output_tokens: maxOutput.nullable(),
    attempts: z.number().int().nonnegative().max(8192),
    blocked_reason: z.string().max(256).nullable(),
  }).strict()).max(16),
}).strict().refine(budget =>
  budget.input_limit === budget.input_reserved + budget.input_remaining &&
  budget.output_limit === budget.output_reserved + budget.output_remaining &&
  new Set(budget.nodes.map(item => item.node)).size === budget.nodes.length &&
  budget.nodes.reduce((sum, item) => sum + item.input_tokens, 0) <= budget.input_reserved &&
  budget.nodes.reduce((sum, item) => sum + item.output_tokens, 0) <= budget.output_reserved &&
  budget.nodes.every(item =>
    (item.state === 'settled') === (item.actual_output_tokens !== null) &&
    (item.actual_output_tokens ?? 0) <= item.output_tokens),
);

export const localRun = z
  .object({
    model_route: modelRoute.nullish(),
    prompt_accounting: promptAccounting.nullish(),
    policy: agentPolicy.nullish(),
    explicit_plan: explicitPlan.nullish(),
    node_tool_activity: z.array(nodeToolActivity).min(1).max(3).nullish(),
    grant: answerGrant.nullish(),
    tool_invocation: id.nullish(),
    tool_state: z.enum(['requested', 'returned', 'rejected']).nullish(),
    tool_task_id: z
      .string()
      .regex(/^[a-z][a-z0-9_-]{0,23}$/)
      .nullish(),
    tool_payload_digest: z
      .string()
      .regex(/^[a-f0-9]{64}$/)
      .nullish(),
    tool_dispatched_at: z.string().nullish(),
    tool_revoked_at: z.string().nullish(),
    id,
    workspace_id: id,
    actor_id: id,
    resource_id: id,
    kind: z.literal('local_chat'),
    state: z.enum([
      'queued',
      'running',
      'succeeded',
      'failed',
      'cancelled',
      'reconciliation_required',
    ]),
    attempt: z.number().int().min(0).max(5),
    max_attempts: z.number().int().min(1).max(5),
    fence: z.number().int().min(0).max(Number.MAX_SAFE_INTEGER),
    deadline: z.string(),
    lease_until: z.string().nullable(),
    effect_started: z.boolean(),
    cancel_requested: z.boolean(),
    result: planned.nullable(),
    error_code: z.string().nullable(),
    mode,
    prompt: z.string().min(1).max(4000),
    max_output: maxOutput,
    parent_id: id.nullable(),
    expires_at: z.string(),
    created_at: z.string(),
    knowledge_refs: z
      .array(
        z
          .object({
            kind: z.enum(['document', 'memory']),
            id,
            digest: z.string().regex(/^[a-f0-9]{64}$/),
            revision: z
              .string()
              .regex(/^[a-f0-9]{64}$/)
              .nullish(),
            ordinal: z.number().int().min(0).max(511).nullish(),
          })
          .strict(),
      )
      .min(1)
      .max(6)
      .nullish(),
    activity: z
      .array(
        z
          .object({
            id: taskId,
            role: step.shape.role,
            state: z.enum([
              'pending',
              'running',
              'completed',
              'incomplete',
              'skipped',
            ]),
          })
          .strict(),
      )
      .min(1)
      .max(4)
      .nullish(),
  })
  .strict()
  .superRefine((row, ctx) => {
    const r = row.result;
    if (row.prompt_accounting?.nodes.some(item => item.run_id !== row.id))
      ctx.addIssue({ code: 'custom', message: 'Invalid prompt receipt scope' });
    if (
      row.model_route?.mode === 'registered' &&
      row.model_route.max_output < row.max_output
    )
      ctx.addIssue({ code: 'custom', message: 'Invalid bound route budget' });
    const tools =
      row.explicit_plan?.tasks.filter(
        (node): node is z.infer<typeof toolNode> => node.role === 'tool',
      ) ?? [];
    const history = row.node_tool_activity ?? [];
    if (
      (row.explicit_plan &&
        (row.grant ||
          !row.policy ||
          row.mode !== 'team' ||
          row.parent_id !== null)) ||
      tools.length !== history.length ||
      tools.some(
        (node, i) =>
          node.id !== history[i].task_id ||
          node.agent !== history[i].agent ||
          node.tool !== history[i].tool,
      ) ||
      (r && Boolean(r.explicit) !== Boolean(row.explicit_plan)) ||
      r?.steps.some(
        (step) =>
          step.role === 'tool' &&
          !history.some(
            (item) =>
              item.task_id === step.task_id &&
              item.tool === step.tool &&
              item.invocation_id === step.invocation_id &&
              item.state === 'returned',
          ),
      )
    )
      ctx.addIssue({ code: 'custom', message: 'Invalid tool grant binding' });
    if (
      row.id !== row.resource_id ||
      (row.state === 'succeeded') !== (r !== null) ||
      (r &&
        (new TextEncoder().encode(r.text).length > 12000 ||
          r.completion_tokens > row.max_output))
    )
      ctx.addIssue({ code: 'custom', message: 'Invalid local run' });
  });
export const localHistory = z.array(localRun).max(10);
export const localCancel = z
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
export const localForget = z.object({ removed: z.boolean() }).strict();
export type LocalRun = z.infer<typeof localRun>;

const cellCount = z.number().int().min(0).max(250);
const statistic = z.string().regex(/^-?\d{1,15}(?:\.\d{1,9})?$/).optional();
export const groupedTable = z.object({
  rows: cellCount.min(1),
  group_by: z.string().min(1).max(40),
  measure: z.string().min(1).max(40),
  groups: z.array(z.object({
    label: z.string().max(256),
    numeric: cellCount, missing: cellCount, other: cellCount,
    minimum: statistic, maximum: statistic, total: statistic, mean: statistic, median: statistic,
  }).strict().refine(g => g.numeric + g.other + g.missing > 0 &&
    [g.minimum,g.maximum,g.total,g.mean,g.median].every(v => (v !== undefined) === (g.numeric > 0))))
    .min(1).max(250),
}).strict().refine(t => new Set(t.groups.map(g => g.label)).size === t.groups.length &&
  t.groups.reduce((n,g) => n + g.numeric + g.other + g.missing, 0) === t.rows);
