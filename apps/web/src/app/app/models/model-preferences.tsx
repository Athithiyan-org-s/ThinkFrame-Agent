'use client';

import { useEffect, useRef, useState } from 'react';
import {
  hubPreferencesSchema,
  type HubPreferenceCommand,
  type HubPreferenceIdentity,
  type HubPreferences,
} from '@ai-platform/contracts';
import styles from './models.module.css';

function key(item: HubPreferenceIdentity) {
  return item.providerId + ':' + item.modelId;
}

async function requestPreferences(
  command?: HubPreferenceCommand,
  signal?: AbortSignal,
) {
  const response = await fetch('/api/ai/models/preferences', {
    method: command ? 'POST' : 'GET',
    ...(command
      ? {
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(command),
        }
      : {}),
    cache: 'no-store',
    credentials: 'same-origin',
    signal: signal ?? AbortSignal.timeout(15000),
  });
  if (!response.ok) throw new Error('Preferences unavailable');
  return hubPreferencesSchema.parse((await response.json()).data);
}

export default function ModelPreferences({
  viewed,
  onOpen,
}: {
  viewed: HubPreferenceIdentity | null;
  onOpen: (item: HubPreferenceIdentity) => void;
}) {
  const [data, setData] = useState<HubPreferences | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [loadedKey, setLoadedKey] = useState<string | null>(null);
  const generation = useRef(0);
  const providerId = viewed?.providerId;
  const modelId = viewed?.modelId;
  const viewKey = viewed ? key(viewed) : '';
  useEffect(() => {
    const current = ++generation.current;
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 15000);
    void (async () => {
      try {
        const next = await requestPreferences(
          providerId && modelId
            ? { providerId, modelId, action: 'view' }
            : undefined,
          controller.signal,
        );
        if (generation.current === current) {
          setData(next);
          setError('');
        }
      } catch {
        if (generation.current === current)
          setError(
            'Personal model preferences unavailable. Reload before retrying.',
          );
      } finally {
        clearTimeout(timeout);
        if (generation.current === current) setLoadedKey(viewKey);
      }
    })();
    return () => {
      generation.current++;
      controller.abort();
      clearTimeout(timeout);
    };
  }, [providerId, modelId, viewKey]);

  async function favorite(item: HubPreferenceIdentity, value: boolean) {
    const current = generation.current;
    setBusy(true);
    setError('');
    try {
      const next = await requestPreferences({
        ...item,
        action: 'favorite',
        favorite: value,
      });
      if (generation.current === current) setData(next);
    } catch {
      if (generation.current === current)
        setError('Preference update not confirmed. Reload before retrying.');
    } finally {
      setBusy(false);
    }
  }

  const pending = busy || loadedKey !== viewKey;
  const isFavorite =
    viewed && data?.favorites.some((item) => key(item) === key(viewed));
  return (
    <section className={styles.tile} aria-label="Personal model preferences">
      <h3>Personal model preferences</h3>
      <p>Saved references do not grant access or enable inference.</p>
      {error && <p role="alert">{error}</p>}
      {pending && <p role="status">Updating preferences…</p>}
      {viewed && (
        <button
          className="button-secondary"
          type="button"
          disabled={pending || !data || !!error}
          onClick={() => void favorite(viewed, !isFavorite)}
        >
          {isFavorite
            ? 'Remove current favorite'
            : 'Save current model as favorite'}
        </button>
      )}
      <section aria-label="Favorite models">
        <h4>Favorites</h4>
        {!data?.favorites.length && <p>No saved models.</p>}
        {data?.favorites.map((item) => (
          <div key={key(item)}>
            <button
              className="button-secondary"
              type="button"
              disabled={busy}
              onClick={() => onOpen(item)}
            >
              Open favorite {item.providerId} / {item.modelId}
            </button>
            <button
              className="button-secondary"
              type="button"
              disabled={pending || !!error}
              onClick={() => void favorite(item, false)}
            >
              Remove favorite {item.providerId} / {item.modelId}
            </button>
          </div>
        ))}
      </section>
      <section aria-label="Recently viewed models">
        <h4>Recently viewed</h4>
        {!data?.recent.length && <p>No recent views.</p>}
        {data?.recent.map((item) => (
          <div key={key(item)}>
            <button
              className="button-secondary"
              type="button"
              disabled={busy}
              onClick={() =>
                onOpen({ providerId: item.providerId, modelId: item.modelId })
              }
            >
              Open recent {item.providerId} / {item.modelId}
            </button>
            <time dateTime={item.viewedAt}>{item.viewedAt}</time>
          </div>
        ))}
      </section>
    </section>
  );
}
