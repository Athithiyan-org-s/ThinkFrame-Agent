import { useCallback, useEffect, useState } from 'react';
import {
  adminApi,
  AdminApiError,
  type AdminCapabilities,
  type HardwareTelemetry,
  type LocalModelInspectResponse,
  type ServiceStatus,
} from './api';

type TabKey =
  | 'overview'
  | 'users'
  | 'workspaces'
  | 'objectives'
  | 'agents'
  | 'workflows'
  | 'models'
  | 'usage'
  | 'features'
  | 'security'
  | 'maintenance';

const TABS: Array<{ key: TabKey; label: string }> = [
  { key: 'overview', label: 'Overview & Telemetry' },
  { key: 'users', label: 'Users & RBAC' },
  { key: 'workspaces', label: 'Workspaces' },
  { key: 'objectives', label: 'Objectives (AAI)' },
  { key: 'agents', label: 'Agents & Teams' },
  { key: 'workflows', label: 'Workflows' },
  { key: 'models', label: 'Local Models & GPU' },
  { key: 'usage', label: 'Providers & Usage' },
  { key: 'features', label: 'Cross-Client Config' },
  { key: 'security', label: 'API Keys & Audit' },
  { key: 'maintenance', label: 'Maintenance' },
];

export function App() {
  const [apiBase, setApiBase] = useState('http://127.0.0.1:8099');
  const [token, setToken] = useState('');
  const [tab, setTab] = useState<TabKey>('overview');
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const [caps, setCaps] = useState<AdminCapabilities | null>(null);
  const [hardware, setHardware] = useState<HardwareTelemetry | null>(null);
  const [services, setServices] = useState<ServiceStatus[]>([]);
  const [overview, setOverview] = useState<{
    counts: Record<string, number>;
    maintenance: { maintenance_mode: boolean; draining: boolean };
  } | null>(null);
  const [rows, setRows] = useState<Array<Record<string, unknown>>>([]);
  const [modelsScan, setModelsScan] = useState<LocalModelInspectResponse | null>(null);
  const [vramCheck, setVramCheck] = useState<LocalModelInspectResponse | null>(null);
  const [inferPrompt, setInferPrompt] = useState('Summarize ThinkFrame autonomous execution in one sentence.');
  const [inferOutput, setInferOutput] = useState<string | null>(null);
  const [rotatedSecret, setRotatedSecret] = useState<string | null>(null);

  const loadActiveTab = useCallback(async () => {
    if (!token.trim()) return;
    setLoading(true);
    setError(null);
    try {
      const c = await adminApi.capabilities(apiBase, token);
      setCaps(c);

      if (tab === 'overview') {
        const [hw, svc, ov] = await Promise.all([
          adminApi.hardware(apiBase, token),
          adminApi.services(apiBase, token),
          adminApi.overview(apiBase, token),
        ]);
        setHardware(hw);
        setServices(svc.services);
        setOverview(ov);
      } else if (tab === 'users') {
        const res = await adminApi.users(apiBase, token);
        setRows(res.users);
      } else if (tab === 'workspaces') {
        const res = await adminApi.workspaces(apiBase, token);
        setRows(res.workspaces);
      } else if (tab === 'objectives') {
        const res = await adminApi.objectives(apiBase, token);
        setRows(res.objectives);
      } else if (tab === 'agents') {
        const res = await adminApi.agents(apiBase, token);
        setRows(res.agents);
      } else if (tab === 'workflows') {
        const res = await adminApi.workflows(apiBase, token);
        setRows(res.definitions);
      } else if (tab === 'models') {
        const scan = await adminApi.inspectLocalModels(apiBase, token, {
          action: 'scan',
          context_length: 2048,
        });
        setModelsScan(scan);
      } else if (tab === 'usage') {
        const res = await adminApi.usage(apiBase, token);
        setRows(res.provider_health);
      } else if (tab === 'features') {
        const res = await adminApi.features(apiBase, token);
        setRows(res.features);
      } else if (tab === 'security') {
        const [keys, audit] = await Promise.all([
          adminApi.apiKeys(apiBase, token),
          adminApi.auditEvents(apiBase, token),
        ]);
        setRows([...keys.api_keys, ...audit.events]);
      } else if (tab === 'maintenance') {
        const ov = await adminApi.overview(apiBase, token);
        setOverview(ov);
      }
    } catch (err) {
      if (err instanceof AdminApiError) {
        setError(`[${err.status}] ${err.message}`);
      } else {
        setError(err instanceof Error ? err.message : 'Request failed');
      }
    } finally {
      setLoading(false);
    }
  }, [apiBase, tab, token]);

  useEffect(() => {
    void loadActiveTab();
  }, [loadActiveTab]);

  return (
    <div className="shell">
      <header className="topbar">
        <div>
          <h1>ThinkFrame AI Admin</h1>
          <span className="subtitle">Local Control Plane · Strict Free · AAL2 Enforced</span>
        </div>
        <div className="authbar">
          <input
            aria-label="Core API URL"
            value={apiBase}
            onChange={(e) => setApiBase(e.target.value)}
            placeholder="http://127.0.0.1:8099"
          />
          <input
            aria-label="Supabase AAL2 Bearer Token"
            type="password"
            value={token}
            onChange={(e) => setToken(e.target.value)}
            placeholder="Paste Supabase AAL2 JWT..."
          />
          <button type="button" onClick={() => void loadActiveTab()} disabled={loading || !token.trim()}>
            {loading ? 'Loading...' : 'Connect / Refresh'}
          </button>
        </div>
      </header>

      <div className="layout">
        <nav className="sidebar" aria-label="Admin sections">
          {TABS.map((t) => (
            <button
              key={t.key}
              type="button"
              className={tab === t.key ? 'nav-btn active' : 'nav-btn'}
              onClick={() => setTab(t.key)}
            >
              {t.label}
            </button>
          ))}
        </nav>

        <main className="content">
          {!token.trim() && (
            <div className="card notice">
              Enter an authenticated Supabase AAL2 JWT above to inspect real database, Redis, GPU, and AAI state.
            </div>
          )}
          {error && <div className="card error">{error}</div>}

          {caps && tab === 'overview' && (
            <div className="grid">
              <section className="card">
                <h2>Capabilities & Roles</h2>
                <p>Roles: {caps.roles.join(', ')}</p>
                <p>CUDA GPU: {caps.capabilities.gpu_cuda ? 'Available' : 'Unavailable'}</p>
                <p>llama.cpp Server: {caps.capabilities.llama_cpp_server ? 'Available' : 'Unavailable'}</p>
                <p>Approved GGUF Models: {caps.capabilities.local_models_count}</p>
                <p>Ollama Disabled: {String(caps.capabilities.ollama_disabled)}</p>
              </section>

              {hardware && (
                <section className="card">
                  <h2>Hardware Telemetry</h2>
                  <p>CPU Cores: {hardware.cpu_count}</p>
                  <p>
                    RAM: {hardware.ram.available_mib ?? '?'} / {hardware.ram.total_mib ?? '?'} MiB free (
                    {hardware.ram.used_pct ?? '?'}% used)
                  </p>
                  {hardware.gpu.gpus.map((g) => (
                    <p key={g.name}>
                      GPU: {g.name} · {g.vram_free_mib} / {g.vram_total_mib} MiB free · {g.temperature_c}°C
                    </p>
                  ))}
                  <p>
                    Disk: {hardware.disk.free_gb} / {hardware.disk.total_gb} GB free
                  </p>
                </section>
              )}

              <section className="card">
                <h2>Infrastructure Services</h2>
                <ul>
                  {services.map((s) => (
                    <li key={s.name}>
                      <strong>{s.name}</strong>: {s.status}
                      {s.error ? ` (${s.error})` : ''}
                    </li>
                  ))}
                </ul>
              </section>

              {overview && (
                <section className="card">
                  <h2>Platform Records</h2>
                  {Object.entries(overview.counts).map(([k, v]) => (
                    <p key={k}>
                      {k}: <strong>{v}</strong>
                    </p>
                  ))}
                </section>
              )}
            </div>
          )}

          {caps && tab === 'models' && modelsScan && (
            <section className="card">
              <h2>Approved Local GGUF Models (VRAM Free: {modelsScan.vram_available_mib} MiB)</h2>
              <div className="table-wrap">
                <table>
                  <thead>
                    <tr>
                      <th>Filename</th>
                      <th>Size (GB)</th>
                      <th>Actions</th>
                    </tr>
                  </thead>
                  <tbody>
                    {modelsScan.files.map((f) => (
                      <tr key={f.relative_path}>
                        <td>{f.filename}</td>
                        <td>{f.size_gb}</td>
                        <td>
                          <button
                            type="button"
                            onClick={async () => {
                              const res = await adminApi.inspectLocalModels(apiBase, token, {
                                action: 'check_vram',
                                filename: f.filename,
                                context_length: 2048,
                              });
                              setVramCheck(res);
                            }}
                          >
                            Check VRAM
                          </button>{' '}
                          {!f.is_mmproj && (
                            <button
                              type="button"
                              onClick={async () => {
                                setLoading(true);
                                try {
                                  const res = await adminApi.inferLocalModel(apiBase, token, {
                                    filename: f.filename,
                                    prompt: inferPrompt,
                                    context_length: 2048,
                                    max_tokens: 48,
                                  });
                                  setInferOutput(`${res.model} (${res.elapsed_ms} ms): ${res.output}`);
                                } catch (e) {
                                  setError(e instanceof Error ? e.message : 'Inference failed');
                                } finally {
                                  setLoading(false);
                                }
                              }}
                            >
                              Run GPU Inference
                            </button>
                          )}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              <div className="prompt-box">
                <input
                  value={inferPrompt}
                  onChange={(e) => setInferPrompt(e.target.value)}
                  aria-label="Local inference prompt"
                />
              </div>
              {vramCheck && <p className="notice">{vramCheck.reason}</p>}
              {inferOutput && <pre className="output">{inferOutput}</pre>}
            </section>
          )}

          {caps && tab === 'security' && (
            <section className="card">
              <h2>API Keys & Redacted Audit Events</h2>
              <button
                type="button"
                onClick={async () => {
                  const res = await adminApi.rotateApiKey(apiBase, token, 'console-key');
                  setRotatedSecret(`${res.key_prefix}... -> ${res.secret}`);
                  await loadActiveTab();
                }}
              >
                Rotate Admin API Key
              </button>
              {rotatedSecret && <p className="notice">New key (shown once): {rotatedSecret}</p>}
              <pre className="output">{JSON.stringify(rows, null, 2)}</pre>
            </section>
          )}

          {caps && tab === 'maintenance' && overview && (
            <section className="card">
              <h2>Maintenance & Workload Draining</h2>
              <p>Maintenance Mode: {String(overview.maintenance.maintenance_mode)}</p>
              <p>Workload Draining: {String(overview.maintenance.draining)}</p>
              <button
                type="button"
                onClick={async () => {
                  await adminApi.updateMaintenance(
                    apiBase,
                    token,
                    !overview.maintenance.maintenance_mode,
                    overview.maintenance.draining,
                    'Admin console toggle',
                  );
                  await loadActiveTab();
                }}
              >
                Toggle Maintenance Mode
              </button>
            </section>
          )}

          {caps && !['overview', 'models', 'security', 'maintenance'].includes(tab) && (
            <section className="card">
              <h2>{TABS.find((t) => t.key === tab)?.label}</h2>
              {rows.length === 0 ? (
                <p>No records returned from backend.</p>
              ) : (
                <pre className="output">{JSON.stringify(rows, null, 2)}</pre>
              )}
            </section>
          )}
        </main>
      </div>
    </div>
  );
}
