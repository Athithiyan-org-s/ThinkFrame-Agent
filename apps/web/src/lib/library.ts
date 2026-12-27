import { agentPolicy } from './local-ai';
import { z } from 'zod';
import { planSchema } from './workflows';

const uuid = z.string().uuid();
const scope = {
  workspace_id: uuid,
  kind: z.enum(['agent', 'artifact', 'workflow']),
};
const target = {
  ...scope,
  id: uuid,
  revision: z.number().int().min(0).max(100),
};
const offset = z.number().int().min(0).max(30000).optional();
export const contentSchema = z.union([
  z.object({ plan: planSchema }).strict(),
  z
    .object({
      policy: agentPolicy.optional(),
      objective: z.string().min(1).max(2000),
      max_output: z.number().int().min(1).max(512),
    })
    .strict(),
  z
    .object({
      studio: z.enum(['creative', 'documents', 'coding', 'research', 'data']),
      text: z.string().min(1).max(12000),
    })
    .strict(),
]);
const asset = {
  ...target,
  project: z.string().trim().min(1).max(80),
  title: z.string().trim().min(1).max(100),
  content: contentSchema,
};
const restoreReview = z.object({
  revision: z.number().int().min(2).max(99),
  digest: z.string().regex(/^[a-f0-9]{64}$/),
}).strict();
export const libraryCommand = z.union([
  restoreReview.extend({
    operation: z.literal('restore_document'), kind: z.literal('artifact'),
    workspace_id: uuid, actor_id: uuid, id: uuid, confirmed: z.literal(true),
    source_revision: z.number().int().positive().max(98),
  }).strict().refine(value => value.source_revision < value.revision),
  z
    .object({ ...scope, operation: z.enum(['browse', 'market']), offset })
    .strict(),
  z
    .object({ ...scope, operation: z.literal('history'), id: uuid, offset })
    .strict(),
  z
    .object({ ...target, operation: z.enum(['delete', 'publish', 'withdraw']) })
    .strict(),
  z.object({ ...asset, operation: z.literal('save') }).strict(),
]);
export const versions = z
  .array(
    z
      .object({
        ...asset,
        actor_id: uuid,
        created_at: z.string(),
        restore: restoreReview.optional(),
        published: z.boolean(),
      })
      .strict()
      .refine(
        (row) =>
          row.kind ===
          ('plan' in row.content
            ? 'workflow'
            : 'objective' in row.content
              ? 'agent'
              : 'artifact'),
      ),
  )
  .max(30);
export type Version = z.infer<typeof versions>[number];
export type LibraryCommand = z.infer<typeof libraryCommand>;

const installationFields = { operation: z.enum(['install', 'upgrade', 'uninstall', 'detach']),
  publisher: uuid, source_id: uuid, source_revision: z.number().int().min(1).max(100),
  copy_revision: z.number().int().min(0).max(100), fingerprint: z.string().regex(/^[a-f0-9]{64}$/) };
export const installationOffer = z.object({ ...installationFields, copy_id: uuid.optional() }).strict()
  .refine((value) => value.operation === 'install' ? value.copy_id === undefined && value.copy_revision === 0 : value.copy_id !== undefined && value.copy_revision >= 1);
export const installationChange = z.object({ ...installationFields, copy_id: uuid, id: uuid, consent: z.literal(true),
  review_digest: z.string().regex(/^[a-f0-9]{64}$/).optional() }).strict()
  .refine((value) => ['install', 'upgrade'].includes(value.operation) ? value.review_digest !== undefined : value.review_digest === undefined);
export const installationCommand = z.object({ operation: z.literal('installations'), workspace_id: uuid,
  kind: z.enum(['agent', 'workflow']), action: z.enum(['catalog', 'installed']), query: z.string().max(80),
  offset: z.number().int().min(0).max(30000), change: installationChange.optional() }).strict();
export const installationCatalog = z.object({ workspace_id: uuid, actor_id: uuid, kind: z.enum(['agent', 'workflow']),
  entries: z.array(z.object({ publication: versions.element.nullish(), digest: z.string().regex(/^[a-f0-9]{64}$/).nullish(),
    installation: z.object({ copy_id: uuid, kind: z.enum(['agent', 'workflow']), publisher: uuid, source_id: uuid,
      source_revision: z.number().int().min(1).max(100), copy_revision: z.number().int().min(1).max(100),
      fingerprint: z.string().regex(/^[a-f0-9]{64}$/), review_digest: z.string().regex(/^[a-f0-9]{64}$/).nullish(),
      manifest: z.lazy(() => templateManifest).nullish(), listing_revision: z.number().int().positive().max(2147483647).nullish() }).strict().nullish(),
    changed: z.boolean().nullish(), compatibility: z.enum(['requires_review', 'withdrawn', 'unsupported']), permissions: z.array(z.string().max(80)).max(8),
    grants_inherited: z.literal(false), actions: z.array(installationOffer).max(2),
    compatibility_review: z.lazy(() => templateManifest).nullish(), listing: z.record(z.string(), z.unknown()).nullish(),
  }).strict()).max(10),
  history: z.array(z.object({ id: uuid, action: z.enum(['install', 'upgrade', 'uninstall', 'detach']), copy_id: uuid,
    source_id: uuid, source_revision: z.number().int().min(1).max(100), created_at: z.string(), publisher: uuid.nullish(),
    fingerprint: z.string().regex(/^[a-f0-9]{64}$/).nullish(), review_digest: z.string().regex(/^[a-f0-9]{64}$/).nullish(),
    copy_revision: z.number().int().min(1).max(100).nullish() }).strict()).max(50),
  review_before_install: z.literal(true), execution_authorized: z.literal(false), command_id: uuid.nullish(), reused: z.boolean().nullish(),
  receipt: z.object({ id: uuid, action: z.enum(['install', 'upgrade', 'uninstall', 'detach']), copy_id: uuid,
    copy_revision: z.number().int().min(1).max(100), publisher: uuid, source_id: uuid,
    source_revision: z.number().int().min(1).max(100), fingerprint: z.string().regex(/^[a-f0-9]{64}$/),
    review_digest: z.string().regex(/^[a-f0-9]{64}$/).nullable() }).strict().nullish(),
}).strict();
export type InstallationChange = z.infer<typeof installationChange>;
export type InstallationOffer = z.infer<typeof installationOffer>;
export type InstallationCatalog = z.infer<typeof installationCatalog>;
export type InstallationEntry = InstallationCatalog['entries'][number];

export const templateManifest = z.object({ schema: z.literal('thinkframe.template-manifest.v1'), supported: z.boolean(),
  kind: z.enum(['agent', 'workflow']), permissions: z.array(z.string().max(80)).max(16),
  dependencies: z.array(z.object({ node: z.string().max(80), input_from: z.string().max(80).nullable(),
    condition_from: z.string().max(80).nullable(), capability: z.string().max(80),
    fixed_input_digest: z.string().regex(/^[a-f0-9]{64}$/).nullable() }).strict()).max(16),
  requirements: z.array(z.object({ capability: z.string().max(80), engine: z.string().max(80),
    execution_permission: z.string().max(100), external_effect: z.literal(false) }).strict()).max(16),
  declared_output_ceiling: z.number().int().nonnegative(), declared_support_ceiling: z.number().int().nonnegative().nullable(),
  exact_prompt_tokens_measured: z.literal(false), credentials: z.literal('not_included'), private_context: z.literal('not_included'),
  execution_grants: z.literal('not_included'), execution_authorized: z.literal(false), content_is_untrusted: z.literal(true),
  reason: z.literal('UNSUPPORTED_OR_PRIVILEGED_TEMPLATE').nullish(),
}).strict();
export const templateReviewCommand = z.object({ operation: z.literal('template_review'), workspace_id: uuid,
  kind: z.enum(['agent', 'workflow']), action: z.enum(['install', 'upgrade']), copy_id: uuid,
  copy_revision: z.number().int().min(0).max(99), publisher: uuid, source_id: uuid,
  source_revision: z.number().int().min(1).max(100), fingerprint: z.string().regex(/^[a-f0-9]{64}$/) }).strict();
export const templateReviewView = z.object({ schema: z.literal('thinkframe.template-review.v1'), workspace_id: uuid, actor_id: uuid,
  kind: z.enum(['agent', 'workflow']), action: z.enum(['install', 'upgrade']), copy_id: uuid,
  copy_revision: z.number().int().min(0).max(99), publisher: uuid, source_id: uuid,
  source_revision: z.number().int().min(1).max(100), fingerprint: z.string().regex(/^[a-f0-9]{64}$/),
  listing_revision: z.number().int().nonnegative(), listing_digest: z.string().regex(/^[a-f0-9]{64}$/),
  review_digest: z.string().regex(/^[a-f0-9]{64}$/), manifest: templateManifest,
  policy: z.object({ state: z.enum(['unmanaged', 'active', 'renewal_due', 'suspended', 'cancelled', 'expired']),
    revision: z.number().int().nonnegative().nullable(), missing_features: z.array(z.string().max(80)).max(16),
    installation_copies_data_only: z.literal(true) }).strict(),
  execution_authorized: z.literal(false), grants_inherited: z.literal(false),
}).strict();
export type TemplateReview = z.infer<typeof templateReviewView>;
export function confirmedTemplateReview(raw: unknown, command: z.infer<typeof templateReviewCommand>, actor: string) {
  const view = templateReviewView.parse(raw);
  if (view.actor_id !== actor || view.manifest.kind !== command.kind ||
    (['workspace_id', 'kind', 'action', 'copy_id', 'copy_revision', 'publisher', 'source_id', 'source_revision', 'fingerprint'] as const)
      .some((key) => view[key] !== command[key])) throw Error('Template review identity changed');
  return view;
}

export function confirmedInstallationCatalog(raw: unknown, workspace: string, actor: string, kind: string, change?: InstallationChange) {
  const view = installationCatalog.parse(raw);
  if (view.workspace_id !== workspace || view.actor_id !== actor || view.kind !== kind) throw Error('Installation scope changed');
  for (const row of view.entries) {
    const publication = row.publication, installed = row.installation;
    if (publication && (publication.workspace_id !== workspace || publication.kind !== kind || !publication.published)) throw Error('Publication scope changed');
    if (installed && installed.kind !== kind) throw Error('Installation kind changed');
    for (const offer of row.actions) {
      if (offer.operation !== 'install' && (!installed || offer.copy_id !== installed.copy_id || offer.copy_revision !== installed.copy_revision ||
        offer.publisher !== installed.publisher || offer.source_id !== installed.source_id)) throw Error('Copy identity changed');
      if (['install', 'upgrade'].includes(offer.operation)) {
        if (!publication || row.compatibility !== 'requires_review' || offer.publisher !== publication.actor_id || offer.source_id !== publication.id ||
          offer.source_revision !== publication.revision || offer.fingerprint !== row.digest || (offer.operation === 'install' && installed)) throw Error('Reviewed publication changed');
      } else if (!installed || offer.source_revision !== installed.source_revision || offer.fingerprint !== installed.fingerprint) throw Error('Installation fingerprint changed');
    }
  }
  if (change) {
    const receipt = view.receipt;
    if (view.command_id !== change.id || typeof view.reused !== 'boolean' || !receipt || receipt.id !== change.id ||
      receipt.action !== change.operation || receipt.copy_id !== change.copy_id || receipt.publisher !== change.publisher ||
      receipt.source_id !== change.source_id || receipt.source_revision !== change.source_revision || receipt.fingerprint !== change.fingerprint ||
      receipt.review_digest !== (change.review_digest ?? null) ||
      receipt.copy_revision !== change.copy_revision + (['install', 'upgrade'].includes(change.operation) ? 1 : 0)) throw Error('Installation decision unconfirmed');
  }
  return view;
}

const boardStates = z.enum(['planned', 'active', 'done']);
const dependencyIDs = (maximum: number) => z.array(uuid).max(maximum).refine((values) =>
  values.every((value, index) => index === 0 || values[index - 1] < value));
export const boardAction = z.object({
  workspace_id: uuid, kind: z.literal('artifact'), operation: z.literal('board'),
  action: z.enum(['list', 'create', 'read', 'rename', 'add', 'remove', 'task', 'move',
    'discard', 'share', 'withdraw', 'delete', 'propose', 'accept', 'dismiss', 'set_dependencies']),
  replacement: z.string().min(1).max(12000).optional(), board: uuid.optional(),
  revision: z.number().int().min(1).max(2147483647).optional(), person: uuid.optional(),
  title: z.string().trim().min(1).max(200).optional(), item: uuid.optional(),
  version: z.number().int().min(1).max(100).optional(), consent: z.literal(true).optional(),
  state: boardStates.optional(), due: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional(),
  command_id: uuid.optional(), dependencies: z.array(uuid).max(16).transform((values) =>
    values.map((value) => value.toLowerCase()).sort()).optional(),
}).strict().refine((value) => value.action === 'set_dependencies'
  ? !!value.board && !!value.item && !!value.revision && !!value.command_id && value.consent === true &&
    value.dependencies !== undefined && new Set(value.dependencies).size === value.dependencies.length &&
    !value.dependencies.includes(value.item.toLowerCase()) && [value.person, value.title, value.version,
      value.replacement, value.state, value.due].every((item) => item === undefined)
  : value.command_id === undefined && value.dependencies === undefined);
export const boardTask = z.object({
  id: uuid, title: z.string().max(200), assigned: uuid, due: z.string().nullish(), state: boardStates,
  dependencies: dependencyIDs(16), blocked_by: dependencyIDs(16), missing_dependencies: dependencyIDs(16),
  dependents: dependencyIDs(100), reopen_blocked_by: dependencyIDs(100),
  readiness: z.enum(['ready', 'blocked']),
  dependency_reason: z.enum(['dependencies_incomplete', 'dependency_unavailable', 'dependency_cycle']).nullish(),
  allowed_states: z.array(boardStates).max(3), can_edit_dependencies: z.boolean(), can_discard: z.boolean(),
}).strict().refine((task) => !task.dependencies.includes(task.id) &&
  task.blocked_by.every((id) => task.dependencies.includes(id)) &&
  task.missing_dependencies.every((id) => task.blocked_by.includes(id)) &&
  (task.readiness === 'ready') === (task.blocked_by.length === 0) &&
  (task.dependency_reason == null) === (task.readiness === 'ready') &&
  new Set(task.allowed_states).size === task.allowed_states.length && !task.allowed_states.includes(task.state));
export const boardDependencyReceipt = z.object({
  id: uuid, board: uuid, task: uuid, previous_revision: z.number().int().min(1).max(2147483647),
  revision: z.number().int().min(1).max(2147483647), dependencies: dependencyIDs(16),
  changed: z.boolean(), created_at: z.string().datetime({ offset: true }),
}).strict().refine((receipt) => receipt.revision === receipt.previous_revision + Number(receipt.changed));
export const boardView = z.object({
  workspace_id: uuid, actor_id: uuid,
  boards: z.array(z.object({ id: uuid, name: z.string().max(80), owner_id: uuid,
    revision: z.number().int().min(1).max(2147483647) }).strict()).max(100),
  edits: z.array(z.object({ id: uuid, author: uuid, artifact: uuid,
    version: z.number().int().min(1).max(100), proposer: uuid,
    replacement: z.string().min(1).max(24000), created_at: z.string() }).strict()).max(12).optional(),
  members: z.array(uuid).max(25).optional(), artifacts: versions.optional(),
  tasks: z.array(boardTask).max(100).optional(), dependency_limit: z.literal(16), execution_authorized: z.literal(false),
  command_id: uuid.optional(), dependency_receipt: boardDependencyReceipt.optional(), reused: z.boolean().optional(),
}).strict().refine((view) => {
  const tasks = view.tasks ?? [], ids = new Set(tasks.map((task) => task.id));
  return ids.size === tasks.length && new Set(view.boards.map((board) => board.id)).size === view.boards.length &&
    new Set(view.members ?? []).size === (view.members?.length ?? 0) && tasks.every((task) =>
      task.missing_dependencies.length === task.dependencies.filter((id) => !ids.has(id)).length &&
      task.missing_dependencies.every((id) => !ids.has(id)) &&
      task.dependents.every((id) => ids.has(id)) && task.reopen_blocked_by.every((id) => ids.has(id)));
});
export type BoardAction = z.infer<typeof boardAction>;
export type BoardView = z.infer<typeof boardView>;
export type BoardTask = z.infer<typeof boardTask>;

export function confirmedBoardView(raw: unknown, command: BoardAction, actor: string): BoardView {
  const view = boardView.parse(raw), workspace = command.workspace_id.toLowerCase();
  if (view.workspace_id !== workspace || view.actor_id !== actor ||
      view.edits?.some((edit) => ![edit.author, edit.proposer].includes(actor) ||
        !view.members?.includes(edit.author) || !view.members?.includes(edit.proposer)) ||
      view.artifacts?.some((row) => row.workspace_id !== workspace || row.kind !== 'artifact' ||
        !view.members?.includes(row.actor_id)) ||
      (!['list', 'delete'].includes(command.action) && (view.boards.length !== 1 ||
        view.boards[0].id !== command.board?.toLowerCase() || !view.members?.includes(actor))) ||
      command.action === 'delete' && view.boards.length !== 0) throw Error('Project scope changed');
  if (command.action === 'set_dependencies') {
    const receipt = view.dependency_receipt, expected = command.dependencies!;
    if (!receipt || view.command_id !== command.command_id?.toLowerCase() || view.reused === undefined ||
        receipt.id !== command.command_id?.toLowerCase() || receipt.board !== command.board?.toLowerCase() ||
        receipt.task !== command.item?.toLowerCase() || receipt.previous_revision !== command.revision ||
        receipt.dependencies.length !== expected.length || receipt.dependencies.some((id, index) => id !== expected[index]) ||
        view.boards[0].revision < receipt.revision) throw Error('Dependency change receipt differs from review');
    if (!view.reused) {
      const task = view.tasks?.find((item) => item.id === receipt.task);
      if (!task || view.boards[0].revision !== receipt.revision || task.dependencies.length !== expected.length ||
          task.dependencies.some((id, index) => id !== expected[index])) throw Error('Dependency change is unconfirmed');
    }
  } else if (view.command_id !== undefined || view.dependency_receipt !== undefined || view.reused !== undefined) {
    throw Error('Unexpected project dependency receipt');
  }
  return view;
}

const host = z
  .string()
  .max(253)
  .regex(/^[a-z0-9][a-z0-9.-]*\.[a-z]{2,63}$/);
const digest = z.string().regex(/^[0-9a-f]{64}$/);
const agentId = z.string().regex(/^[a-z][a-z0-9_-]{0,23}$/);
export const externalAction = z.enum([
  'create_work_item_v1',
  'publish_review_notice_v1',
]);
export type ExternalAction = z.infer<typeof externalAction>;
export const actionPaths: Record<ExternalAction, string> = {
  create_work_item_v1: '/thinkframe/work-items',
  publish_review_notice_v1: '/thinkframe/review-notices',
};
export function deliveryPath(effect?: ExternalAction) {
  return effect ? actionPaths[effect] : '/thinkframe/artifacts';
}
const delivery = {
  workspace_id: uuid,
  operation: z.literal('delivery'),
  kind: z.literal('artifact'),
};
export const deliveryCommand = z.union([
  z.object({ ...delivery, action: z.literal('list') }).strict(),
  z.object({ ...delivery, action: z.literal('review'), id: uuid }).strict(),
  z
    .object({
      ...delivery,
      action: z.literal('request'),
      id: uuid,
      host,
      artifact: uuid,
      revision: z.number().int().positive(),
      content: z.object({ studio: z.string(), text: z.string() }).strict(),
      consent: z.literal(true),
      objective_id: uuid.optional(),
      agent_id: agentId.optional(),
      external_action: externalAction.optional(),
    })
    .strict(),
  z
    .object({
      ...delivery,
      action: z.enum(['approve', 'reject', 'queue', 'revoke']),
      id: uuid,
      host,
      digest,
      binding_digest: digest.optional(),
      external_action: externalAction.optional(),
      consent: z.literal(true),
    })
    .strict(),
]);
export const inboxSchema = z
  .object({
    workspace_id: uuid,
    actor_id: uuid,
    admin: z.boolean(),
    destination: host.optional(),
    enabled_actions: z.array(externalAction).max(2).optional(),
    body: z.string().max(32000).optional(),
    entries: z
      .array(
        z
          .object({
            workspace_id: uuid,
            id: uuid,
            artifact: uuid,
            revision: z.number().int().positive(),
            host,
            author: uuid,
            digest,
            reviewer: uuid.optional(),
            saved_at: z.string(),
            created_at: z.string(),
            expires_at: z.string(),
            objective_id: uuid.optional(),
            agent_id: agentId.optional(),
            binding_digest: digest.optional(),
            external_action: externalAction.optional(),
            receipt_id: uuid.optional(),
            receipt_digest: digest.optional(),
            receipt_outcome: z.enum(['applied', 'not_applied']).optional(),
            receipt_observed_at: z.string().optional(),
            decided_at: z.string().optional(),
            queued_at: z.string().optional(),
            sent_at: z.string().optional(),
            closed_at: z.string().optional(),
            state: z.enum([
              'pending',
              'approved',
              'rejected',
              'revoked',
              'queued',
              'sending',
              'accepted',
              'unknown',
              'expired',
            ]),
          })
          .strict(),
      )
      .max(50),
  })
  .strict();
export type Inbox = z.infer<typeof inboxSchema>;
export type DeliveryCommand = z.infer<typeof deliveryCommand>;
