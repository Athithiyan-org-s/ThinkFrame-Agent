'use client';

import { useEffect, useState } from 'react';
import { aiCatalogSchema, type AiModel } from '@ai-platform/contracts';
import { z } from 'zod';
import styles from './models.module.css';

const pageSize = 25;
const pageSchema = z.object({
  data: aiCatalogSchema.extend({
    models: aiCatalogSchema.shape.models.max(pageSize),
    totalDiscovered: z.number().int().min(0).max(2000),
    zeroPriceCandidates: z.number().int().min(0).max(2000),
    inferenceEnabled: z.literal(false),
    catalogSource: z.enum(['registry', 'live-discovery']),
    nextOffset: z.number().int().min(1).max(2000).nullable(),
  }),
});

type CatalogPage = z.infer<typeof pageSchema>['data'];
type Query = { offset: number; candidatesOnly: boolean };
type Result =
  | { query: Query; data: CatalogPage; error: null }
  | { query: Query; data: null; error: string };

const unavailable = 'The model catalog could not be loaded. Please try again.';

function parsePage(payload: unknown, query: Query): CatalogPage {
  const { data } = pageSchema.parse(payload);
  const total = query.candidatesOnly
    ? data.zeroPriceCandidates
    : data.totalDiscovered;
  const expectedCount = Math.max(0, Math.min(pageSize, total - query.offset));
  const expectedNext =
    query.offset + pageSize < total ? query.offset + pageSize : null;
  if (
    data.zeroPriceCandidates > data.totalDiscovered ||
    data.models.length !== expectedCount ||
    data.nextOffset !== expectedNext ||
    new Set(data.models.map((model) => model.providerModelId)).size !==
      data.models.length ||
    data.models.some(
      (model) =>
        (query.candidatesOnly && !model.catalogZeroPriceCandidate) ||
        (model.catalogZeroPriceCandidate && model.accessClass === 'paid'),
    )
  ) {
    throw new Error('Invalid catalog page');
  }
  return data;
}

function ModelCard({ model }: { model: AiModel }) {
  const access =
    model.accessClass === 'paid'
      ? 'Paid catalog entry — blocked'
      : model.catalogZeroPriceCandidate
        ? 'Zero-price candidate — not verified'
        : 'Eligibility unknown — blocked';

  return (
    <article className={styles.tile}>
      <h3>{model.displayName}</h3>
      <p className="muted">{model.providerModelId}</p>
      <p className={styles.access}>{access}</p>
      <dl className={styles.details}>
        <div>
          <dt>Provider</dt>
          <dd>OpenRouter</dd>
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
      <p className="muted">
        Inference unavailable. Account access not verified.
      </p>
    </article>
  );
}

export default function ModelsPage() {
  const [query, setQuery] = useState<Query>({
    offset: 0,
    candidatesOnly: true,
  });
  const [result, setResult] = useState<Result | null>(null);
  const current = result?.query === query ? result : null;
  const data = current?.data;

  useEffect(() => {
    const controller = new AbortController();
    let active = true;
    const timeout = setTimeout(() => controller.abort(), 15000);
    const params = new URLSearchParams({
      offset: String(query.offset),
      limit: String(pageSize),
      candidatesOnly: String(query.candidatesOnly),
    });

    async function load() {
      try {
        const response = await fetch('/api/ai/models?' + params.toString(), {
          cache: 'no-store',
          credentials: 'same-origin',
          signal: controller.signal,
        });
        if (!response.ok) {
          const error =
            response.status === 401
              ? 'Sign in with a verified account to browse models.'
              : response.status === 403
                ? 'An active workspace is required to browse models.'
                : unavailable;
          if (active) setResult({ query, data: null, error });
          return;
        }

        const next = parsePage(await response.json(), query);
        if (controller.signal.aborted) throw new Error('Request cancelled');
        if (active) setResult({ query, data: next, error: null });
      } catch {
        if (active) setResult({ query, data: null, error: unavailable });
      } finally {
        clearTimeout(timeout);
      }
    }

    void load();
    return () => {
      active = false;
      clearTimeout(timeout);
      controller.abort();
    };
  }, [query]);

  function moveTo(offset: number) {
    setQuery((previous) => ({ ...previous, offset }));
  }

  return (
    <section className={styles.root} aria-labelledby="catalog-title">
      <header className="dashboard-welcome">
        <p className="page-eyebrow">Provider gateway · Read-only preview</p>
        <h2 id="catalog-title">Model catalog preview</h2>
        <p>
          Browse real discovery metadata. Listing a model does not establish
          callable free access, commercial rights or an account quota.
        </p>
      </header>

      <div className="feedback feedback-info" role="note">
        AI execution is disabled. No model can be selected for inference from
        this preview.
      </div>

      <div className={styles.toolbar}>
        <label className={styles.filter}>
          Catalog filter
          <select
            value={query.candidatesOnly ? 'candidates' : 'all'}
            onChange={(event) =>
              setQuery({
                offset: 0,
                candidatesOnly: event.target.value === 'candidates',
              })
            }
          >
            <option value="candidates">Zero-price candidates</option>
            <option value="all">All discovered models</option>
          </select>
        </label>
        <button
          className="button-secondary"
          type="button"
          disabled={!current}
          onClick={() => moveTo(query.offset)}
        >
          Refresh catalog
        </button>
      </div>

      {!current && <p role="status">Loading model catalog…</p>}
      {current?.error && (
        <div className={styles.error}>
          <p role="alert">{current.error}</p>
          <button
            className="button-secondary"
            type="button"
            onClick={() => moveTo(query.offset)}
          >
            Retry
          </button>
        </div>
      )}

      {data && (
        <>
          <dl className={styles.summary} aria-label="Catalog counts">
            <div className={styles.tile}>
              <dt>Discovered models</dt>
              <dd>{data.totalDiscovered}</dd>
            </div>
            <div className={styles.tile}>
              <dt>Zero-price candidates</dt>
              <dd>{data.zeroPriceCandidates}</dd>
            </div>
            <div className={styles.tile}>
              <dt>Verified hosted-free models</dt>
              <dd>{data.verifiedHostedFree}</dd>
            </div>
          </dl>

          <p className="muted">
            Source:{' '}
            {data.catalogSource === 'registry' ? 'Registry' : 'Live discovery'}
            {' · Discovered at '}
            <time dateTime={data.discoveredAt}>{data.discoveredAt}</time>
          </p>
          <p role="status">
            {data.models.length
              ? `Showing ${query.offset + 1}–${query.offset + data.models.length} of ${query.candidatesOnly ? data.zeroPriceCandidates : data.totalDiscovered}`
              : 'No models found in this catalog page.'}
          </p>

          <div className={styles.models}>
            {data.models.map((model) => (
              <ModelCard key={model.providerModelId} model={model} />
            ))}
          </div>

          <nav className={styles.toolbar} aria-label="Catalog pages">
            <button
              className="button-secondary"
              type="button"
              disabled={query.offset === 0}
              onClick={() => moveTo(Math.max(0, query.offset - pageSize))}
            >
              Previous
            </button>
            <button
              className="button-secondary"
              type="button"
              disabled={data.nextOffset === null}
              onClick={() => {
                if (data.nextOffset !== null) moveTo(data.nextOffset);
              }}
            >
              Next
            </button>
          </nav>
        </>
      )}
    </section>
  );
}
