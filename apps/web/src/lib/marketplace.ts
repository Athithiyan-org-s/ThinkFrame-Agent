import { hasNoAsciiControls } from './text-controls';
import { z } from 'zod';
import { templateManifest } from './library';

const uuid = z.string().uuid();
const sha = z.string().regex(/^[a-f0-9]{64}$/);
const base = { id: uuid, publisher: uuid, source_id: uuid, source_revision: z.number().int().min(1).max(100),
  fingerprint: sha, listing_revision: z.number().int().min(0).max(2147483646), consent: z.literal(true), reason: z.string().trim().min(1).max(200).refine(hasNoAsciiControls) };
const share = { recipients: z.array(uuid).max(25), group_id: uuid.nullable(), group_revision: z.number().int().positive().nullable(),
  members_digest: sha.nullable(), expires_at: z.string().datetime({ offset: true }).nullable() };
export const marketplaceChange = z.union([
  z.object({ ...base, ...share, action: z.enum(['publish', 'share_users', 'share_group']) }).strict(),
  z.object({ ...base, action: z.enum(['withdraw', 'restrict', 'restore']) }).strict(),
]).refine((value) => {
  if (!('recipients' in value)) return true;
  if (new Set(value.recipients).size !== value.recipients.length) return false;
  if (value.action === 'publish') return !value.recipients.length && value.group_id === null && value.group_revision === null && value.members_digest === null && value.expires_at === null;
  if (value.action === 'share_users') return value.recipients.length > 0 && value.group_id === null && value.group_revision === null && value.members_digest === null && value.expires_at !== null;
  return !value.recipients.length && value.group_id !== null && value.group_revision !== null && value.members_digest !== null && value.expires_at !== null;
});
export const marketplaceCommand = z.object({ operation: z.literal('marketplace_governance'), workspace_id: uuid,
  kind: z.enum(['agent', 'workflow']), action: z.enum(['list', 'history']), query: z.string().max(80).default(''),
  offset: z.number().int().min(0).max(30000).default(0), publisher: uuid.optional(), source_id: uuid.optional(),
  change: marketplaceChange.optional() }).strict()
  .refine((value) => Boolean(value.publisher) === Boolean(value.source_id) && (value.action !== 'history' || Boolean(value.source_id)));
const listing = z.object({ revision: z.number().int().nonnegative(), publisher: uuid, source_id: uuid,
  source_revision: z.number().int().min(1).max(100), fingerprint: sha, status: z.string().max(40), visibility: z.string().max(40),
  recipients: z.array(uuid).max(25), group_id: uuid.nullable(), group_revision: z.number().int().positive().nullable(),
  members_digest: sha.nullable(), expires_at: z.string().nullable(), blocked: z.boolean() }).passthrough();
export const marketplaceView = z.object({ workspace_id: uuid, actor_id: uuid, kind: z.enum(['agent', 'workflow']), can_admin: z.boolean(),
  entries: z.array(z.object({ publisher: uuid, source_id: uuid, source_revision: z.number().int().min(1).max(100), fingerprint: sha,
    title: z.string().max(100), project: z.string().max(80), own: z.boolean(), can_manage: z.boolean(), can_moderate: z.boolean(),
    manifest: templateManifest, listing }).strict()).max(30),
  groups: z.array(z.object({ id: uuid, name: z.string().max(80), revision: z.number().int().positive(),
    members_digest: sha, members: z.array(uuid).min(1).max(25) }).strict()).max(100),
  recipients: z.array(z.object({ id: uuid, groups: z.array(uuid) }).strict()).max(100), recipients_complete: z.boolean(),
  history: z.array(z.object({ id: uuid, actor_id: uuid.nullable(), publisher: uuid.nullable(), source_id: uuid, source_revision: z.number().int().min(1).max(100),
    action: z.string().max(40), fingerprint: sha, listing_revision: z.number().int().positive(), created_at: z.string(),
    metadata: z.record(z.string(), z.unknown()) }).strict()).max(50), history_complete: z.boolean(), execution_authorized: z.literal(false),
  command_id: uuid.nullish(), reused: z.boolean().nullish(), receipt: z.object({ id: uuid, action: z.string().max(40), publisher: uuid,
    source_id: uuid, source_revision: z.number().int().min(1).max(100), fingerprint: sha, listing_revision: z.number().int().positive() }).strict().nullish(),
}).strict();
export type MarketplaceChange = z.infer<typeof marketplaceChange>;
export type MarketplaceCommand = z.infer<typeof marketplaceCommand>;
export type MarketplaceView = z.infer<typeof marketplaceView>;
export type MarketplaceEntry = MarketplaceView['entries'][number];
export function confirmedMarketplace(raw: unknown, command: MarketplaceCommand, actor: string) {
  const view = marketplaceView.parse(raw);
  if (view.workspace_id !== command.workspace_id || view.actor_id !== actor || view.kind !== command.kind ||
    view.entries.some((row) => row.manifest.kind !== command.kind || row.own !== (row.publisher === actor) || row.can_manage !== row.own ||
      (row.can_moderate && !view.can_admin) || row.listing.publisher !== row.publisher || row.listing.source_id !== row.source_id ||
      (command.source_id && (row.source_id !== command.source_id || row.publisher !== command.publisher))) ||
    view.groups.some((group) => !group.members.includes(actor)) ||
    view.history.some((event) => (!view.can_admin && event.publisher !== actor) || (command.source_id && (event.source_id !== command.source_id || event.publisher !== command.publisher)))) throw Error('Marketplace scope changed');
  if (command.change) {
    const change = command.change, receipt = view.receipt;
    if (!receipt || view.command_id !== change.id || typeof view.reused !== 'boolean' || receipt.id !== change.id || receipt.action !== change.action ||
      receipt.publisher !== change.publisher || receipt.source_id !== change.source_id || receipt.source_revision !== change.source_revision ||
      receipt.fingerprint !== change.fingerprint || receipt.listing_revision !== change.listing_revision + 1) throw Error('Marketplace command unconfirmed');
  }
  return view;
}
