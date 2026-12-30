export type DelegableRole = {
  role_key:string; display_name:string; description:string; permissions:string[];
};

export interface AdminCapabilities {
  user_id: string;
  roles: string[];
  permissions: string[];
  capabilities: {
    gpu_cuda: boolean|null;
    llama_cpp_cli: boolean|null;
    llama_cpp_server: boolean|null;
    local_models_count: number|null;
    ollama_disabled: boolean;
    free_local_default: boolean;
    paid_providers_optional: boolean;
  };
}

export interface GpuInfo {
  uuid:string;
  name: string;
  vram_total_mib: number;
  vram_used_mib: number;
  vram_free_mib: number;
  utilization_pct: number|null;
  temperature_c: number|null;
}

export interface HardwareTelemetry {
  cpu_count: number;
  sampled_at:number;
  cpu:{scope:'cgroup'|'host'|null;used_pct:number|null};
  ram: { total_mib: number | null; available_mib: number | null; used_pct: number | null };
  gpu: { available: boolean; gpus: GpuInfo[]; error?: string };
  disk: { total_gb: number; free_gb: number };
}

export interface ServiceStatus {
  name: string;
  status: string;
  error?: string | null;
  binary?: string | null;
}

export interface LocalModelFile {
  filename: string;
  relative_path: string;
  directory: string;
  size_gb: number;
  size_mib: number;
  is_mmproj: boolean;
}

export type ModelResources = {
  gpu_uuid?:string;
  n_gpu_layers?:number;
  context_length:number;
  threads?:number;
  reserve_vram_mib?:number;
  min_free_ram_mib?:number;
};

export interface LocalModelInspectResponse {
  gpu_available?:boolean;
  chat_configured?:boolean;
  devices?:GpuInfo[];
  gpu_restricted?:boolean;
  loaded_filename?:string|null;
  cpu_slots?:number;
  admissible?:boolean;
  action: 'scan' | 'check_vram';
  context_length: number;
  vram_available_mib: number|null;
  files: LocalModelFile[];
  size_gb?: number;
  estimated_required_mib?: number;
  fits_vram?: boolean;
  reason?: string;
}

export class AdminApiError extends Error {
  status: number;
  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

async function request<T>(
  baseUrl: string,
  token: string,
  path: string,
  init?: RequestInit,
): Promise<T> {
  const res = await fetch(`${baseUrl.replace(/\/$/, '')}${path}`, {
    ...init,
    signal:init?.signal??AbortSignal.timeout(path.endsWith('/transfer')?3660000:
      path.endsWith('/load')||path.endsWith('/infer')?150000:45000),
    redirect: "error", cache: "no-store", credentials: "omit",
    headers: {
      'Content-Type': 'application/json',
      Authorization: `Bearer ${token}`,
      ...(init?.headers ?? {}),
    },
  });
  const text = await res.text();
  let parsed: unknown = null;
  try {
    parsed = text ? JSON.parse(text) : null;
  } catch {
    parsed = { detail: text };
  }
  if (!res.ok) {
    const detail =
      parsed && typeof parsed === 'object' && 'detail' in parsed
        ? String((parsed as { detail: unknown }).detail)
        : `HTTP ${res.status}`;
    throw new AdminApiError(res.status, detail);
  }
  return parsed as T;
}

export interface CatalogEntry {
  model_id: string;
  alias: string;
  config_hash: string;
  format: string;
  engine: string;
  model_type: string;
  size_bytes: number;
  capabilities: string[];
  published: boolean;
  changed?: boolean;
  missing?: boolean;
  adapter_type?: string;
}

export type MergeQueue = {
  review:string; ready:boolean;
  jobs:Array<{job:string;method:string;weight_percent:number;sources:string[];state:string;cancel_requested:boolean}>;
};
export type ApprovedSource = {
  repository:string; revision:string; filename:string; size_bytes:number; sha256:string;
};
export type Cursor={before_created_at:string;before_id:string};
type Search={query:string;history:Cursor[]};
function directory<T>(base:string,token:string,path:string,filter:Search,view?:string){
  return request<T&{next:Cursor|null}>(base,token,'/v1/admin/'+path+'/search'+(view?'?view='+encodeURIComponent(view):''),{
    method:'POST',body:JSON.stringify({query:filter.query,...filter.history.at(-1)}),
  });
}

export const adminApi = {
  mergeQueue:(base:string,token:string)=>request<MergeQueue>(base,token,'/v1/admin/local-models/merge'),
  mergeCommand:(base:string,token:string,review:string,job?:string)=>
    request<{review:string;action:string}>(base,token,'/v1/admin/local-models/merge',{
      method:'POST',body:JSON.stringify({review,job,action:job?'cancel':'start'}),
    }),
  sources: (base:string,token:string) =>
    request<{sources:Array<{source:ApprovedSource;installed:boolean}>}>(base,token,'/v1/admin/local-models/sources'),
  transfer: (base:string,token:string,source:ApprovedSource,action:'install'|'delete') =>
    request<{action:string;sha256:string}>(base,token,'/v1/admin/local-models/transfer',{
      method:'POST',body:JSON.stringify({source,action}),
    }),
  inventory: (base: string, token: string) =>
    request<{models: CatalogEntry[]}>(base, token, '/v1/admin/local-models/catalog', {method: 'POST'}),
  publish: (base: string, token: string, model: CatalogEntry, published: boolean) =>
    request<{published: boolean}>(base, token, '/v1/admin/local-models/catalog', {
      method: 'PUT', body: JSON.stringify({model_id: model.model_id, config_hash: model.config_hash, published}),
    }),
  capabilities: (base: string, token: string) =>
    request<AdminCapabilities>(base, token, '/v1/admin/capabilities'),
  hardware: (base: string, token: string) =>
    request<HardwareTelemetry>(base, token, '/v1/admin/telemetry/hardware'),
  services: (base: string, token: string) =>
    request<{ services: ServiceStatus[] }>(base, token, '/v1/admin/infrastructure/services'),
  overview: (base: string, token: string) =>
    request<{
      counts: Record<string, number>;
      maintenance: { maintenance_mode: boolean; draining: boolean; updated_at:string };
    }>(base, token, '/v1/admin/overview'),
  users: (base:string,token:string,filter:Search) =>
    directory<{users:Array<Record<string,unknown>>;delegable_roles:DelegableRole[]}>(base,token,'users',filter),
  suspendUser: (base: string, token: string, userId: string, suspended: boolean, reason: string, expected_assignments:Record<string,string>) =>
    request<{ user_id: string; suspended: boolean }>(
      base,
      token,
      `/v1/admin/users/${encodeURIComponent(userId)}/suspend`,
      { method: 'POST', body: JSON.stringify({ suspended, reason, expected_assignments }) },
    ),
  revokeRole: (base: string, token: string, id: string) =>
    request<{revoked: boolean}>(base, token, '/v1/admin/roles/' + encodeURIComponent(id), {method: 'DELETE'}),
  assignRole: (base: string, token: string, user_id: string, role_key: string, scope:string, expected_permissions:string[], organization_id?: string, workspace_id?: string) =>
    request<{ assigned: boolean; user_id: string; role_key: string }>(
      base,
      token,
      '/v1/admin/roles/assign',
      { method: 'POST', body: JSON.stringify({ user_id, role_key, scope, expected_permissions, organization_id, workspace_id }) },
    ),
  cancelObjective: (base:string,token:string,objectiveId:string,row:Record<string,unknown>,reason:string) =>
    request<{ objective_id: string; status: string }>(
      base,
      token,
      `/v1/admin/objectives/${encodeURIComponent(objectiveId)}/cancel`,
      { method:'POST',body:JSON.stringify({workspace_id:row.workspace_id,expected_version:row.version,reason}) },
    ),
  loadLocalModel: (base: string, token: string, filename: string, resources: ModelResources & {serve_chat:boolean}) =>
    request<{ loaded: boolean; filename: string; pid: number; port: number }>(
      base,
      token,
      '/v1/admin/local-models/load',
      { method: 'POST', body: JSON.stringify({ filename, ...resources }) },
    ),
  unloadLocalModel: (base: string, token: string) =>
    request<{ unloaded: boolean; filename: string | null }>(
      base,
      token,
      '/v1/admin/local-models/unload',
      { method: 'POST' },
    ),
  listings:(base:string,token:string,filter:Search)=>
    directory<{listings:Array<Record<string,unknown>>}>(base,token,'marketplace',filter),
  restrictListing:(base:string,token:string,row:Record<string,unknown>,reason:string)=>
    request<{event_id:string;version:number;blocked:boolean}>(base,token,'/v1/admin/marketplace/restriction',{
      method:'PUT',body:JSON.stringify({workspace_id:row.workspace_id,publisher:row.publisher,
        source_id:row.source_id,event_id:row.id,expected_version:row.version,blocked:!row.platform_blocked,reason}),
    }),
  workspaces: (base:string,token:string,filter:Search) =>
    directory<{workspaces:Array<Record<string,unknown>>}>(base,token,'workspaces',filter),
  objectives: (base:string,token:string,filter:Search)=>
    directory<{objectives:Array<Record<string,unknown>>}>(base,token,'objectives',filter),
  pauseSchedule:(base:string,token:string,row:Record<string,unknown>,reason:string)=>
    request<{id:string;workspace_id:string;state:string;revision:number;runs_created:number}>(base,token,
      '/v1/admin/workflows/schedules/'+encodeURIComponent(String(row.id))+'/pause',{
        method:'POST',body:JSON.stringify({workspace_id:row.workspace_id,revision:row.revision,
          runs_created:row.runs_created,reason}),
      }),
  cancelJob:(base:string,token:string,row:Record<string,unknown>,reason:string)=>
    request<{job_id:string;status:'cancelled'|'cancel_requested'}>(base,token,
      '/v1/admin/jobs/'+encodeURIComponent(String(row.id))+'/cancel',{
        method:'POST',body:JSON.stringify({workspace_id:row.workspace_id,kind:row.kind,fence:row.fence,reason}),
      }),
  operations:(base:string,token:string,area:'agents'|'workflows',view:string,filter:Search)=>
    directory<{records:Array<Record<string,unknown>>}>(base,token,area,filter,view),
  inspectLocalModels: (
    base: string,
    token: string,
    payload: ModelResources & { action: 'scan' | 'check_vram'; filename?: string },
  ) =>
    request<LocalModelInspectResponse>(base, token, '/v1/admin/local-models/inspect', {
      method: 'POST',
      body: JSON.stringify(payload),
    }),
  inferLocalModel: (
    base: string,
    token: string,
    payload: ModelResources & { filename: string; prompt: string; max_tokens: number },
  ) =>
    request<{ model: string; output: string; elapsed_ms: number }>(
      base,
      token,
      '/v1/admin/local-models/infer',
      { method: 'POST', body: JSON.stringify(payload) },
    ),
  usage: (base: string, token: string) =>
    request<{ daily:Array<Record<string,unknown>>; free_accounts: Array<Record<string, unknown>>; provider_health: Array<Record<string, unknown>> }>(
      base,
      token,
      '/v1/admin/usage',
    ),
  features: (base: string, token: string) =>
    request<{ features: Array<Record<string, unknown>> }>(base, token, '/v1/admin/features'),
  featureHistory:(base:string,token:string,id:string,before:number)=>
    request<{versions:{version:number;enabled:boolean;created_at:string}[];more:boolean}>(
      base,token,'/v1/admin/features/'+encodeURIComponent(id)+'/history?before='+before),
  upsertFeature: (
    base: string,
    token: string,
    payload: {
      scope_type: string;
      scope_id: string;
      client_type: string;
      role_key: string;
      expected_version: number;
      config_key: string;
      restore_version?:number;
      config_value: Record<string, unknown>;
      enabled: boolean;
    },
  ) =>
    request<{ feature: Record<string, unknown> }>(base, token, '/v1/admin/features', {
      method: 'PUT',
      body: JSON.stringify(payload),
    }),
  apiKeys: (base: string, token: string) =>
    request<{ api_keys: Array<Record<string, unknown>> }>(base, token, '/v1/admin/api-keys'),
  revokeApiKey:(base:string,token:string,id:string)=>
    request<{id:string;revoked:boolean}>(base,token,'/v1/admin/api-keys/'+encodeURIComponent(id),{method:'DELETE'}),
  rotateApiKey: (base: string, token: string, name: string, existing_key_id?:string) =>
    request<{ id: string; key_prefix: string; secret: string }>(
      base,
      token,
      '/v1/admin/api-keys/rotate',
      { method: 'POST', body: JSON.stringify({ name, existing_key_id, scopes: ['admin.read'] }) },
    ),
  auditEvents: (base:string,token:string,filter:Search) =>
    directory<{events:Array<Record<string,unknown>>}>(base,token,'audit-events',filter),
  providerRates:(base:string,token:string)=>
    request<{configured:boolean;compatible_origin:string|null;rates:Array<Record<string,unknown>>}>(
      base,token,'/v1/admin/providers/rates'),
  providerPolicy: (base: string, token: string,scope_type="platform",scope_id="global") =>
    request<{ policy: Record<string, unknown> }>(base, token, '/v1/admin/providers/policy?'+new URLSearchParams({scope_type,scope_id})),
  updateProviderPolicy: (
    base: string,
    token: string,
    payload: {
      scope_type:string; scope_id:string; expected_updated_at:string|null;
      default_mode: string;
      paid_enabled: boolean;
      explicit_consent: boolean;
      allow_fallback_to_paid: boolean;
      daily_spend_limit_usd: number;
      monthly_spend_limit_usd: number;
      daily_token_limit:number|null;monthly_token_limit:number|null;
      allowed_providers: string[];
    },
  ) =>
    request<{ policy: Record<string, unknown> }>(base, token, '/v1/admin/providers/policy', {
      method: 'PUT',
      body: JSON.stringify(payload),
    }),
  trainingDecision:(base:string,token:string,row:Record<string,unknown>,action:'approve'|'cancel',reason:string)=>
    request<{job_id:string;action:string}>(base,token,'/v1/admin/training/'+encodeURIComponent(String(row.id))+'/decision',{
      method:'POST',body:JSON.stringify({workspace_id:row.workspace_id,decision_digest:row.decision_digest,
        fence:row.fence,expected_state:row.state,expected_approval:row.approved_at,action,reason,confirmed:true})
    }),
  trainingRuns: (base:string,token:string,filter:Search,active:boolean) =>
    request<{execution_enabled:boolean;training_runs:Array<Record<string, unknown>>;next:Cursor|null}>(
      base,token,'/v1/admin/training/search?active='+active,{
        method:'POST',body:JSON.stringify({query:filter.query,...filter.history.at(-1)})}),
  updateMaintenance: (
    base: string,
    token: string,
    maintenance_mode: boolean,
    draining: boolean,
    expected_updated_at:string,
    reason: string,
  ) =>
    request<{ maintenance: { maintenance_mode: boolean; draining: boolean; updated_at:string } }>(
      base,
      token,
      '/v1/admin/maintenance',
      { method: 'POST', body: JSON.stringify({ maintenance_mode, draining, expected_updated_at, reason }) },
    ),
};
