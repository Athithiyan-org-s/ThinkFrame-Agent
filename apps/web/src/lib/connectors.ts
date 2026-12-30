import { z } from 'zod';

export const connectorIds = ['github', 'orcid', 'crossref', 'datacite', 'gemini'] as const;
export const connectorId = z.enum(connectorIds);
const revision = z.number().int().min(0).max(2147483647);
const timestamp = z.string().datetime({ offset: true });
const word = (limit: number) => z.string().min(1).max(limit).regex(/^[a-z_]+$/);
export const connectorHandoff = z.object({
  connector: z.enum(['github', 'orcid']), intent: z.enum(['connect', 'reauthorize']),
  workspace_id: z.string().uuid(), actor_id: z.string().uuid(), revision,
  credential_revision: revision.optional(),
}).strict().refine((value) => value.intent === 'reauthorize'
  ? value.connector === 'github' && value.credential_revision !== undefined
  : value.credential_revision === undefined);
export type ConnectorHandoff = z.infer<typeof connectorHandoff>;

export const connectorCommand = z.object({
  workspace_id: z.string().uuid(), connector_id: connectorId.nullish(),
  offset: z.number().int().min(0).max(30000).default(0),
}).strict();

const connection = z.object({
  state: z.enum(['disconnected', 'connected', 'reauthorization_required', 'pending_authorization',
    'pending_verification', 'credential_verified', 'verification_expired', 'public_lookup']),
  revision, credential_revision: revision.nullable(), identity_label: z.string().max(200).nullable(),
  credential_stored: z.boolean(), credential_kind: z.enum(['oauth_token', 'api_key', 'none']),
  granted_scopes: z.array(z.string().max(80)).max(1), rotation_pending: z.boolean(),
  verification_expires_at: timestamp.nullable(),
  verification_outcome: z.enum(['verified', 'credential_rejected', 'model_unavailable', 'rate_limited', 'provider_unavailable']).nullable(),
}).strict();
const health = z.object({
  status: z.enum(['unobserved', 'observed_success', 'credential_rejected', 'rate_limited', 'review_required', 'unavailable', 'unverified_report']),
  observed_at: timestamp.nullable(), last_success_at: timestamp.nullable(),
  last_outcome: z.enum(['success', 'verified', 'credential_rejected', 'rate_limited', 'provider_unavailable',
    'invalid_response', 'unknown_failure', 'review_credential', 'review_cost', 'requested', 'returned', 'rejected']).nullable(),
  evidence_source: z.enum(['server_profile_observation', 'server_public_works_observation', 'provider_health_ledger', 'caller_activity_journal', 'none']),
  freshness_window_seconds: z.number().int().min(1).max(300), observation_within_window: z.boolean(),
}).strict();
const synchronization = z.object({
  supported: z.boolean(), enabled: z.boolean(), credential_revision: revision.nullable(),
  next_due_at: timestamp.nullable(), lease_until: timestamp.nullable(), failures: z.number().int().min(0).max(3),
}).strict();
const policy = z.object({
  strict_free_required: z.boolean(), context_transfer_consent_required: z.boolean(), execution_authorized: z.literal(false),
  new_exact_authorization_required: z.literal(true), models_with_current_route_evidence: z.array(z.string().max(200)).max(16),
  credential_verification_authorizes_inference: z.literal(false).nullable(), workspace_feature_allowed: z.boolean().nullable(),
}).strict();
const definition = z.object({
  name: z.enum(['GitHub', 'ORCID', 'Crossref', 'DataCite', 'Gemini']),
  authorization: z.enum(['public_profile_oauth', 'authenticate_only_oauth', 'anonymous_exact_doi', 'user_owned_api_key']),
  credential_refresh: z.enum(['explicit_same_account_reauthorization', 'not_applicable_token_discarded', 'not_applicable_anonymous', 'explicit_api_key_replacement']),
  credential_scope: z.string().min(1).max(320), operator_enabled: z.boolean(),
  operator_configuration_verified: z.literal(false), runtime_availability_asserted: z.literal(false),
  capabilities: z.array(z.object({
    id: word(80), label: z.string().min(1).max(100), boundary: z.string().min(1).max(320),
    operator_enabled: z.boolean(), automatic: z.boolean(), external_effect: z.literal(false),
  }).strict()).min(1).max(5),
  management_actions: z.array(z.object({
    operation: word(40), method: z.enum(['GET', 'POST', 'PUT', 'DELETE']),
    path: z.string().max(200).regex(/^\/v1\/[a-zA-Z0-9/{}_-]+$/), revision_required: z.boolean(),
    credential_revision_required: z.boolean(), explicit_consent_required: z.boolean(),
    remote_request: z.boolean(), operator_enabled: z.boolean(),
  }).strict()).max(8),
}).strict();
const activity = z.object({
  id: z.string().uuid(), connector_id: connectorId, event: word(80), created_at: timestamp,
  evidence_source: z.enum(['server_connection_audit', 'server_profile_observation', 'server_public_works_observation',
    'models_list_verification', 'caller_activity_journal']),
  connection_revision: revision.nullable(), credential_revision: revision.nullable(), outcome: word(40).nullable(),
  lease_id: z.string().uuid().nullable(), agent: z.enum(['answer', 'analyze', 'compose', 'outline', 'critique']).nullable(),
  execution_authorized: z.literal(false),
}).strict();
export const connectorRegistry = z.object({
  schema: z.literal('thinkframe.connectors.v1'), workspace_id: z.string().uuid(), actor_id: z.string().uuid(),
  observed_at: timestamp,
  entries: z.array(z.object({id: connectorId, connection, health, synchronization, policy, definition,
    execution_authorized: z.literal(false)}).strict()).min(1).max(5),
  history: z.array(activity).max(50), history_complete: z.boolean(),
  history_retention: z.literal('server_audit_and_bounded_caller_journal'), remote_probe_performed: z.literal(false),
  execution_authorized: z.literal(false),
}).strict();
export type ConnectorRegistry = z.infer<typeof connectorRegistry>;
export type ConnectorEntry = ConnectorRegistry['entries'][number];

export function confirmedConnectors(raw: unknown, workspace: string, actor: string, selected?: string | null) {
  const result = connectorRegistry.parse(raw);
  const expected = selected ? [selected] : [...connectorIds];
  if (result.workspace_id !== workspace || result.actor_id !== actor
      || result.entries.map((entry) => entry.id).join(',') !== expected.join(',')
      || result.history.some((event) => selected && event.connector_id !== selected)) throw Error('Connector scope changed');
  return result;
}

export const githubConnection = z.object({
  workspace_id: z.string().uuid(), actor_id: z.string().uuid(), revision, login: z.string().regex(/^[a-zA-Z0-9-]{1,39}$/).nullable(),
  public_repos: z.number().int().nonnegative().nullable(), synced_at: timestamp.nullable(),
  authorize_url: z.string().max(2048).nullable(), auto_sync: z.boolean(), failures: z.number().int().min(0).max(3),
  snapshot: z.string().regex(/^[0-9a-f]{64}$/).nullable(),
  repositories: z.array(z.object({name: z.string().regex(/^[A-Za-z0-9._-]{1,100}$/), language: z.string().max(80).nullable(),
    open_items: z.number().int().nonnegative(), stars: z.number().int().nonnegative(), archived: z.boolean(), updated_at: timestamp}).strict()).max(5).nullable(),
  credential_revision: revision, credential_state: z.enum(['disconnected', 'present', 'rejected']),
  health_observed_at: timestamp.nullable(), last_success_at: timestamp.nullable(),
  last_outcome: z.enum(['success', 'credential_rejected', 'rate_limited', 'provider_unavailable', 'invalid_response', 'unknown_failure']).nullable(),
  rotation_pending: z.boolean(),
}).strict();
export type GitHubConnection = z.infer<typeof githubConnection>;
