import { z } from 'zod';
const id = z.string().uuid();
const count = z.number().int().nonnegative();
const limit = count.max(100000).nullable();
const read = z.object({ workspace_id: id }).strict();
const capacity = read.extend({
  scope: z.literal('capacity'),
  timeline: z.boolean().optional(),
});
const ceilings = {
  revision: count,
  monthly: count.max(3100000).nullable(),
  member_daily: limit,
};
export const capacityReport = read
  .extend({
    status: z
      .enum(['uncapped', 'available', 'near_limit', 'paused', 'exhausted'])
      .optional(),
    compute: z
      .array(
        z
          .object({
            workload: z.enum(['local_chat', 'neural_media', 'model_training']),
            device_class: z.enum(['cpu', 'cuda']),
            attempts: count,
            active: count,
            succeeded: count,
            interrupted: count,
            lease_ms: count,
          })
          .strict(),
      )
      .max(6)
      .optional(),
    daily_counts: z.array(count).min(1).max(31).optional(),
    daily_ceiling: limit.optional(),
    remaining_today: count.nullish(),
    remaining_month: count.nullish(),
    even_daily_share: count.nullish(),
    ...ceilings,
    day: z.string(),
    can_edit: z.boolean(),
    month_admitted: count,
    peak_member: count,
    roles: z
      .array(
        z
          .object({
            role: z.string(),
            calls: count,
            inputs: count,
            outputs: count,
          })
          .strict(),
      )
      .max(16),
    history: z
      .array(
        z
          .object({
            ...ceilings,
            changed_at: z.string(),
            changed_by: id.nullable(),
          })
          .strict(),
      )
      .max(10),
  })
  .strict();
export type CapacityReport = z.infer<typeof capacityReport>;
export const jobKinds = [
  'gemini_chat',
  'local_chat',
  'knowledge_ingest',
  'workflow_run',
  'local_speech',
  'neural_media',
  'model_training',
  'chat_response',
  'comparison',
  'agent_run',
  'team_run',
] as const;
export const governedRoles = ['admin', 'manager', 'member'] as const;
const restrictions = z
  .array(
    z.object({ role: z.enum(governedRoles), kind: z.enum(jobKinds) }).strict(),
  )
  .max(33);
const roles = read.extend({ scope: z.literal('roles') });
export const roleReport = read
  .extend({
    revision: count,
    restrictions,
    can_edit: z.boolean(),
    history: z
      .array(
        z
          .object({
            revision: count,
            restrictions,
            changed_at: z.string(),
            changed_by: id.nullable(),
          })
          .strict(),
      )
      .max(10),
  })
  .strict();
export type RoleReport = z.infer<typeof roleReport>;
export const policyRequest = z.union([
  read,
  roles.strict(),
  roles.extend({ revision: count, restrictions }).strict(),
  capacity.strict(),
  capacity.extend(ceilings).strict(),
  read.extend({ revision: count, daily_jobs: limit }).strict(),
]);
export const policyReport = read
  .extend({
    day: z.string(),
    can_edit: z.boolean(),
    revision: count,
    daily_jobs: limit,
    admissions: count,
    activity: z
      .array(
        z
          .object({
            kind: z.string(),
            retained: count,
            succeeded: count,
            failed: count,
            active: count,
            mean_completion_ms: count.nullable(),
          })
          .strict(),
      )
      .max(32),
    changes: z
      .array(
        z
          .object({
            revision: count,
            daily_jobs: limit,
            changed_at: z.string(),
            changed_by: id.nullable(),
          })
          .strict(),
      )
      .max(10),
  })
  .strict();
export type PolicyReport = z.infer<typeof policyReport>;

const terms = z
  .object({
    id,
    statement_id: id,
    plan_name: z.string().trim().min(1).max(80),
    currency: z.enum(['USD', 'EUR', 'GBP', 'INR']),
    seats: z.number().int().min(1).max(100000),
    monthly_unit_minor: z.number().int().min(0).max(100000000),
  })
  .strict();
const quoteAction = z.discriminatedUnion('action', [
  terms.extend({ action: z.literal('create'), consent: z.literal(true) }),
  z
    .object({ id, action: z.literal('void'), consent: z.literal(true) })
    .strict(),
]);
export type QuoteAction = z.infer<typeof quoteAction>;
export const statementRequest = z.union([
  read,
  read.extend({ revision: count, quote: quoteAction }).strict(),
  read
    .extend({
      revision: count,
      issue_month: z.string().regex(/^[0-9]{4}-(0[1-9]|1[0-2])$/),
    })
    .strict(),
  read.extend({ revision: count, enabled: z.boolean() }).strict(),
]);
const tokens = z.string().regex(/^[0-9]{1,20}$/);
const monthlyRecord = z
  .object({
    month: z.string().regex(/^[0-9]{4}-(0[1-9]|1[0-2])$/),
    receipts: count.positive(),
    input_tokens: tokens,
    output_tokens: tokens,
    total_tokens: tokens,
    cost_status: z.literal('zero_verified'),
  })
  .strict();
export const statementResponse = read
  .extend({
    quotes: z
      .array(
        terms.extend({
          workspace_id: id,
          issued_at: z.string(),
          voided_at: z.string().nullable(),
          kind: z.literal('internal_pro_forma'),
          estimate_minor: z.number().int().nonnegative().safe(),
          amount_due_minor: z.literal(0),
        }),
      )
      .max(500),
    revision: count,
    enabled: z.boolean(),
    can_edit: z.boolean(),
    current_month: z.string(),
    statements: z.array(monthlyRecord).max(12),
    documents: z
      .array(
        z
          .object({
            id,
            month: z.string(),
            issued_at: z.string(),
            subscription_revision: count,
            summary: monthlyRecord,
          })
          .strict(),
      )
      .max(120),
  })
  .strict();
export type StatementResponse = z.infer<typeof statementResponse>;
