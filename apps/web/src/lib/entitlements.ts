import { hasNoAsciiControls } from './text-controls';
import { z } from 'zod';

export const entitlementFeatures = ['chat', 'comparisons', 'agents', 'knowledge', 'workflows', 'tools',
  'local_inference', 'gemini_inference', 'speech', 'media', 'cpu_compute', 'gpu_compute'] as const;
export const entitlementLimitFields = [
  { key: 'daily_jobs', label: 'Workspace jobs per UTC day', max: 100000 },
  { key: 'monthly_jobs', label: 'Workspace jobs per UTC month', max: 3100000 },
  { key: 'member_daily_jobs', label: 'Jobs per member per UTC day', max: 100000 },
  { key: 'concurrent_jobs', label: 'Queued and running jobs', max: 128 },
  { key: 'local_input_tokens_monthly', label: 'Local input token reservations per UTC month', max: Number.MAX_SAFE_INTEGER },
  { key: 'local_output_tokens_monthly', label: 'Local output token reservations per UTC month', max: Number.MAX_SAFE_INTEGER },
  { key: 'gemini_tokens_monthly', label: 'Gemini token reservations per UTC month', max: Number.MAX_SAFE_INTEGER },
  { key: 'media_jobs_monthly', label: 'Media job reservations per UTC month', max: 3100000 },
  { key: 'cpu_time_reserved_ms_monthly', label: 'CPU reserved milliseconds per UTC month', max: Number.MAX_SAFE_INTEGER },
  { key: 'gpu_time_reserved_ms_monthly', label: 'GPU reserved milliseconds per UTC month', max: Number.MAX_SAFE_INTEGER },
] as const;
const whole = z.number().int().nonnegative().max(Number.MAX_SAFE_INTEGER);
const identifier = z.string().uuid();
const digest = z.string().regex(/^[0-9a-f]{64}$/);
const features = z.object({ chat: z.boolean(), comparisons: z.boolean(), agents: z.boolean(), knowledge: z.boolean(),
  workflows: z.boolean(), tools: z.boolean(), local_inference: z.boolean(), gemini_inference: z.boolean(),
  speech: z.boolean(), media: z.boolean(), cpu_compute: z.boolean(), gpu_compute: z.boolean() }).strict();
export const entitlementLimits = z.object({ daily_jobs: whole.max(100000), monthly_jobs: whole.max(3100000),
  member_daily_jobs: whole.max(100000), concurrent_jobs: whole.max(128), local_input_tokens_monthly: whole,
  local_output_tokens_monthly: whole, gemini_tokens_monthly: whole, media_jobs_monthly: whole.max(3100000),
  cpu_time_reserved_ms_monthly: whole, gpu_time_reserved_ms_monthly: whole }).strict();
export const entitlementDefinition = z.object({ plan_id: identifier, name: z.string().trim().min(1).max(80).refine(hasNoAsciiControls),
  seat_limit: whole.min(1).max(100000), member_limit: whole.min(1).max(100000), max_period_days: whole.min(1).max(366),
  features, limits: entitlementLimits }).strict().refine((value) => value.member_limit >= value.seat_limit);
const renewal = { period_days: whole.min(1).max(366), renewal_mode: z.enum(['manual', 'automatic']),
  renewal_until: z.string().datetime({ offset: true }).nullable() };
const common = { id: identifier, revision: whole, consent: z.literal(true) };
export const entitlementChange = z.discriminatedUnion('action', [
  z.object({ ...common, action: z.literal('define_plan'), definition: entitlementDefinition }).strict(),
  z.object({ ...common, action: z.literal('withdraw_plan'), plan_id: identifier, plan_revision: whole.min(1) }).strict(),
  z.object({ ...common, ...renewal, action: z.literal('subscribe'), plan_id: identifier, plan_revision: whole.min(1) }).strict(),
  z.object({ ...common, ...renewal, action: z.literal('restore') }).strict(),
  z.object({ ...common, ...renewal, action: z.literal('renew') }).strict(),
  z.object({ ...common, ...renewal, action: z.literal('configure_renewal') }).strict(),
  z.object({ ...common, action: z.literal('suspend') }).strict(),
  z.object({ ...common, action: z.literal('cancel') }).strict(),
  z.object({ ...common, action: z.literal('expire') }).strict(),
]);
export const entitlementCommand = z.object({ workspace_id: identifier, change: entitlementChange.nullable().optional() }).strict();
const definitionRecord = z.object({ schema: z.literal('thinkframe.workspace-plan.v1'), plan_id: identifier,
  state: z.enum(['active', 'withdrawn']), definition: entitlementDefinition, definition_digest: digest,
  previous_definition_digest: digest.nullable(), created_by: identifier, created_at: z.string(),
  withdrawn_at: z.string().optional(), withdrawn_by: identifier.optional() }).strict();
const subscription = z.object({ schema: z.literal('thinkframe.workspace-subscription.v1'), plan_id: identifier,
  definition_revision: whole.min(1), definition: entitlementDefinition, definition_digest: digest,
  state: z.enum(['active', 'suspended', 'cancelled', 'expired']), started_at: z.string(), changed_at: z.string(),
  changed_by: identifier, change_origin: z.string(), period_days: whole.min(1).max(366), expires_at: z.string(),
  renewal_mode: z.enum(['manual', 'automatic']), renewal_until: z.string().nullable(), renewal_consent_revision: whole.min(1),
  revision: whole.min(1), previous_expires_at: z.string().optional(), renewed_periods: whole.optional() }).strict();
const countText = z.string().regex(/^[0-9]{1,40}$/);
export const entitlementView = z.object({ workspace_id: identifier, actor_id: identifier, revision: whole,
  can_edit: z.boolean(), payments_enabled: z.literal(false), kind: z.literal('internal_execution_policy'),
  state: z.enum(['unmanaged', 'active', 'renewal_due', 'suspended', 'cancelled', 'expired']),
  subscription: subscription.nullable(), features: features.nullable(),
  members: z.object({ members: whole, seats: whole, pending_members: whole, pending_seats: whole }).strict(),
  usage: z.object({ utc_day: z.string(), utc_month: z.string(), daily_jobs: whole, monthly_jobs: whole,
    peak_member_daily_jobs: whole, queued_jobs: whole, running_jobs: whole, occupied_operation_slots: whole,
    resources: z.object({ local_input_tokens: countText, local_output_tokens: countText, gemini_tokens: countText,
      media_jobs: countText, cpu_time_reserved_ms: countText, gpu_time_reserved_ms: countText }).strict(),
    resource_basis: z.literal('conservative_reserved_capacity'), refunds_applied: z.literal(false),
    hardware_utilization_inferred: z.literal(false), provider_usage_inferred: z.literal(false),
    resource_history: z.string(), deleted_reservations_reconstructed: z.literal(false), compute_scope: z.string() }).strict(),
  plans: z.array(z.object({ revision: whole.min(1), plan_id: identifier, record: definitionRecord }).strict()).max(64),
  history: z.array(z.record(z.string(), z.unknown())).max(100),
  supported_features: z.array(z.enum(entitlementFeatures)).max(12), supported_limits: z.array(z.string()).max(10),
  execution_granted: z.literal(false), scope: z.literal('additional_workspace_restrictions'),
  command_id: identifier.optional(), reused: z.boolean().optional(), restriction_only: z.literal(true),
  definition_limit: z.literal(64), history_limit: z.literal(100), history_complete: z.boolean(),
  remaining: z.object({ members: whole, seats: whole, daily_jobs: whole, monthly_jobs: whole, concurrent_jobs: whole,
    resources: z.object({ local_input_tokens: countText, local_output_tokens: countText, gemini_tokens: countText,
      media_jobs: countText, cpu_time_reserved_ms: countText, gpu_time_reserved_ms: countText }).strict() }).strict().nullable(),
}).passthrough();
export type EntitlementView = z.infer<typeof entitlementView>;
export type EntitlementDefinition = z.infer<typeof entitlementDefinition>;
export type EntitlementChange = z.infer<typeof entitlementChange>;

export function confirmedEntitlementView(raw: unknown, workspace: string, actor: string, change?: EntitlementChange): EntitlementView {
  const view = entitlementView.parse(raw);
  if (view.workspace_id !== workspace || view.actor_id !== actor ||
    view.plans.some((plan) => plan.plan_id !== plan.record.plan_id || plan.plan_id !== plan.record.definition.plan_id) ||
    (change && (view.command_id !== change.id || typeof view.reused !== 'boolean' || view.revision <= change.revision))) throw Error('Unconfirmed entitlement receipt');
  return view;
}
