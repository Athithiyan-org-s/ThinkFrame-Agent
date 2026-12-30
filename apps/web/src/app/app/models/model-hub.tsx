'use client';

import { useEffect, useState, type FormEvent } from 'react';
import {
  aiModalitySchema,
  hubDetailSchema,
  hubPageSchema,
  type AiModality,
  type HubDetail,
  type HubModel,
  type HubPage,
  type HubProvider,
  type HubPreferenceIdentity,
} from '@ai-platform/contracts';
import styles from './models.module.css';
import ModelPreferences from './model-preferences';

type Filters = {
  provider: HubProvider;
  search: string;
  inputModality: AiModality | '';
  outputModality: AiModality | '';
  candidatesOnly: boolean;
};
type Query = Filters & { offset: number };
const pageSize = 25;
const initial: Filters = {
  provider: 'openrouter',
  search: '',
  inputModality: '',
  outputModality: '',
  candidatesOnly: true,
};
const names: Record<HubProvider, string> = {
  openrouter: 'OpenRouter',
  gemini: 'Gemini',
  groq: 'Groq',
  deepseek: 'DeepSeek',
};

function ModelCard({
  model,
  onDetail,
}: {
  model: HubModel;
  onDetail: () => void;
}) {
  return (
    <article className={styles.tile}>
      <h3>{model.displayName}</h3>
      <p className="muted">{model.providerModelId}</p>
      <p className={styles.access}>
        {model.accessClass === 'paid'
          ? 'Paid catalog entry — blocked'
          : model.catalogZeroPriceCandidate
            ? 'Zero-price candidate — not verified'
            : 'Eligibility unknown — blocked'}
      </p>
      <dl className={styles.details}>
        <div>
          <dt>Provider</dt>
          <dd>{names[model.providerId]}</dd>
        </div>
        <div>
          <dt>Input</dt>
          <dd>{model.inputModalities.join(', ') || 'Not reported'}</dd>
        </div>
        <div>
          <dt>Output</dt>
          <dd>{model.outputModalities.join(', ') || 'Not reported'}</dd>
        </div>
        <div>
          <dt>Context window</dt>
          <dd>{model.contextWindow ?? 'Not reported'}</dd>
        </div>
      </dl>
      <p className="muted">Availability unknown. Inference unavailable.</p>
      <button className="button-secondary" type="button" onClick={onDetail}>
        View details for {model.displayName}
      </button>
    </article>
  );
}

function failure(status: number) {
  if (status === 401)
    return 'Sign in with a verified account to browse models.';
  if (status === 403)
    return 'An active workspace is required to browse models.';
  return 'The model registry is unavailable or stale. Try again later.';
}

export default function ModelHubClient({
  preferencesEnabled = false,
}: {
  preferencesEnabled?: boolean;
}) {
  const [filters, setFilters] = useState<Filters>(initial);
  const [query, setQuery] = useState<Query>({ ...initial, offset: 0 });
  const [result, setResult] = useState<{
    query: Query;
    data?: HubPage;
    error?: string;
  } | null>(null);
  const [selected, setSelected] = useState<Pick<
    HubModel,
    'providerId' | 'providerModelId'
  > | null>(null);
  const [detail, setDetail] = useState<{
    selected: Pick<HubModel, 'providerId' | 'providerModelId'>;
    data?: HubDetail;
    error?: string;
  } | null>(null);
  const current = result?.query === query ? result : null;
  const page = current?.data;
  const currentDetail =
    selected && detail?.selected === selected ? detail : null;

  useEffect(() => {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 15000);
    let active = true;
    const params = new URLSearchParams({
      provider: query.provider,
      search: query.search,
      offset: String(query.offset),
      limit: String(pageSize),
      candidatesOnly: String(query.candidatesOnly),
    });
    if (query.inputModality) params.set('inputModality', query.inputModality);
    if (query.outputModality)
      params.set('outputModality', query.outputModality);
    void (async () => {
      try {
        const response = await fetch('/api/ai/models?' + params, {
          cache: 'no-store',
          credentials: 'same-origin',
          signal: controller.signal,
        });
        if (!response.ok) {
          if (active) setResult({ query, error: failure(response.status) });
          return;
        }
        const body = await response.json();
        const parsed = hubPageSchema.safeParse(body.data);
        if (
          !parsed.success ||
          parsed.data.provider !== query.provider ||
          parsed.data.offset !== query.offset ||
          parsed.data.limit !== pageSize ||
          controller.signal.aborted
        )
          throw new Error('Invalid catalog');
        if (active) setResult({ query, data: parsed.data });
      } catch {
        if (active) setResult({ query, error: failure(503) });
      } finally {
        clearTimeout(timer);
      }
    })();
    return () => {
      active = false;
      clearTimeout(timer);
      controller.abort();
    };
  }, [query]);

  useEffect(() => {
    if (!selected) return;
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 15000);
    let active = true;
    const params = new URLSearchParams({
      provider: selected.providerId,
      modelId: selected.providerModelId,
    });
    void (async () => {
      try {
        const response = await fetch('/api/ai/models?' + params, {
          cache: 'no-store',
          credentials: 'same-origin',
          signal: controller.signal,
        });
        if (!response.ok) {
          if (active) setDetail({ selected, error: failure(response.status) });
          return;
        }
        const body = await response.json();
        const parsed = hubDetailSchema.safeParse(body.data);
        if (
          !parsed.success ||
          parsed.data.metadata.providerId !== selected.providerId ||
          parsed.data.metadata.providerModelId !== selected.providerModelId ||
          controller.signal.aborted
        )
          throw new Error('Invalid model details');
        if (active) setDetail({ selected, data: parsed.data });
      } catch {
        if (active) setDetail({ selected, error: failure(503) });
      } finally {
        clearTimeout(timer);
      }
    })();
    return () => {
      active = false;
      clearTimeout(timer);
      controller.abort();
    };
  }, [selected]);

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setSelected(null);
    setQuery({ ...filters, offset: 0 });
  }
  function move(offset: number) {
    setSelected(null);
    setQuery({ ...query, offset });
  }
  return (
    <section className={styles.root} aria-labelledby="hub-title">
      <header className="dashboard-welcome">
        <p className="page-eyebrow">Provider gateway · Read-only registry</p>
        <h2 id="hub-title">Model Hub</h2>
        <p>
          Search current registry metadata. Catalog entries never grant
          permission to execute.
        </p>
      </header>
      <div className="feedback feedback-info" role="note">
        This catalog is read-only. Open <a href="/app/chat">Chat</a> to see routes authorized for your current workspace.
      </div>
      <form className={styles.toolbar} onSubmit={submit}>
        <label className={styles.filter}>
          Provider
          <select
            aria-label="Provider"
            value={filters.provider}
            onChange={(e) => {
              const provider = e.target.value as HubProvider;
              setFilters({
                ...filters,
                provider,
                candidatesOnly: provider === 'openrouter',
              });
            }}
          >
            {Object.entries(names).map(([key, label]) => (
              <option key={key} value={key}>
                {label}
              </option>
            ))}
          </select>
        </label>
        <label className={styles.filter}>
          Search models
          <input
            value={filters.search}
            maxLength={160}
            onChange={(e) => setFilters({ ...filters, search: e.target.value })}
          />
        </label>
        {(['inputModality', 'outputModality'] as const).map((key) => (
          <label key={key} className={styles.filter}>
            {key === 'inputModality' ? 'Input capability' : 'Output capability'}
            <select
              value={filters[key]}
              onChange={(e) =>
                setFilters({
                  ...filters,
                  [key]: e.target.value as AiModality | '',
                })
              }
            >
              <option value="">Any reported capability</option>
              {aiModalitySchema.options.map((value) => (
                <option key={value} value={value}>
                  {value}
                </option>
              ))}
            </select>
          </label>
        ))}
        <label className={styles.filter}>
          Catalog filter
          <select
            value={filters.candidatesOnly ? 'candidates' : 'all'}
            onChange={(e) =>
              setFilters({
                ...filters,
                candidatesOnly: e.target.value === 'candidates',
              })
            }
          >
            <option value="candidates">Zero-price candidates</option>
            <option value="all">All discovered models</option>
          </select>
        </label>
        <button className="button-secondary" type="submit">
          Search catalog
        </button>
        <button
          className="button-secondary"
          type="button"
          onClick={() => move(query.offset)}
        >
          Refresh catalog
        </button>
      </form>
      {!current && <p role="status">Loading model catalog…</p>}
      {current?.error && <p role="alert">{current.error}</p>}
      {page && (
        <>
          <dl className={styles.summary} aria-label="Catalog counts">
            <div className={styles.tile}>
              <dt>Discovered models</dt>
              <dd>{page.totalDiscovered}</dd>
            </div>
            <div className={styles.tile}>
              <dt>Zero-price candidates</dt>
              <dd>{page.zeroPriceCandidates}</dd>
            </div>
            <div className={styles.tile}>
              <dt>Verified hosted-free models</dt>
              <dd>{page.verifiedHostedFree}</dd>
            </div>
          </dl>
          <p className="muted">
            Fresh registry snapshot ·{' '}
            <time dateTime={page.discoveredAt}>{page.discoveredAt}</time>
          </p>
          <p role="status">
            {page.models.length
              ? 'Showing ' +
                (page.offset + 1) +
                '–' +
                (page.offset + page.models.length) +
                ' of ' +
                page.matching
              : 'No matching models.'}
          </p>
          <div className={styles.models}>
            {page.models.map((model) => (
              <ModelCard
                key={model.providerModelId}
                model={model}
                onDetail={() => setSelected(model)}
              />
            ))}
          </div>
          <nav className={styles.toolbar} aria-label="Catalog pages">
            <button
              className="button-secondary"
              disabled={query.offset === 0}
              onClick={() => move(Math.max(0, query.offset - pageSize))}
            >
              Previous
            </button>
            <button
              className="button-secondary"
              disabled={page.nextOffset === null}
              onClick={() => page.nextOffset !== null && move(page.nextOffset)}
            >
              Next
            </button>
          </nav>
        </>
      )}
      {preferencesEnabled && (
        <ModelPreferences
          viewed={
            currentDetail?.data
              ? {
                  providerId: currentDetail.data.metadata.providerId,
                  modelId: currentDetail.data.metadata.providerModelId,
                }
              : null
          }
          onOpen={(item: HubPreferenceIdentity) =>
            setSelected({
              providerId: item.providerId,
              providerModelId: item.modelId,
            })
          }
        />
      )}
      {selected && (
        <section className={styles.tile} aria-label="Model details">
          <h3>Model details</h3>
          <button
            className="button-secondary"
            onClick={() => setSelected(null)}
          >
            Close details
          </button>
          {!currentDetail && <p role="status">Loading model details…</p>}
          {currentDetail?.error && <p role="alert">{currentDetail.error}</p>}
          {currentDetail?.data && (
            <>
              <p>{currentDetail.data.metadata.displayName}</p>
              <dl className={styles.details}>
                <div>
                  <dt>Model identifier</dt>
                  <dd>{currentDetail.data.metadata.providerModelId}</dd>
                </div>
                <div>
                  <dt>Access classification</dt>
                  <dd>{currentDetail.data.metadata.accessClass}</dd>
                </div>
                <div>
                  <dt>Availability</dt>
                  <dd>Unknown</dd>
                </div>
                <div>
                  <dt>Verification</dt>
                  <dd>Unverified</dd>
                </div>
                <div>
                  <dt>Commercial use</dt>
                  <dd>Unknown</dd>
                </div>
                <div>
                  <dt>Payment requirement</dt>
                  <dd>Unknown</dd>
                </div>
                <div>
                  <dt>Snapshot</dt>
                  <dd>{currentDetail.data.metadata.discoveredAt}</dd>
                </div>
                {'reportedMethods' in currentDetail.data.metadata && (
                  <>
                    <div>
                      <dt>Reported methods</dt>
                      <dd>
                        {currentDetail.data.metadata.reportedMethods.join(
                          ', ',
                        ) || 'Not reported'}
                      </dd>
                    </div>
                    <div>
                      <dt>Input token limit</dt>
                      <dd>
                        {currentDetail.data.metadata.inputTokenLimit ??
                          'Not reported'}
                      </dd>
                    </div>
                    <div>
                      <dt>Output token limit</dt>
                      <dd>
                        {currentDetail.data.metadata.outputTokenLimit ??
                          'Not reported'}
                      </dd>
                    </div>
                  </>
                )}
              </dl>
              <p>Execution is disabled.</p>
            </>
          )}
        </section>
      )}
    </section>
  );
}
