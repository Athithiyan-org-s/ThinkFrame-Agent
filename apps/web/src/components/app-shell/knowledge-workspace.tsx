'use client';

import ObjectiveIntakePanel from './objective-intake-panel';

import { useCallback, useEffect, useRef, useState } from 'react';
import KnowledgeLifecyclePanel, { type KnowledgeLifecycleHandle } from './knowledge-lifecycle-panel';
import {
  officePreviewKind,
  knowledgeResponseSchema,
  type KnowledgeCommand,
  type KnowledgeResponse,
} from '@ai-platform/contracts';

type Docs = Extract<KnowledgeResponse, { operation: 'documents' }>['data'];
type Jobs = Extract<KnowledgeResponse, { operation: 'ingests' }>['data'];
type Memories = Extract<KnowledgeResponse, { operation: 'memories' }>['data'];
type Citations = Extract<KnowledgeResponse, { operation: 'search' }>['data'];
type IndexReview = Extract<KnowledgeResponse, { operation: 'consolidate' }>['data'];
type Operation = KnowledgeCommand['operation'];
type WorkspaceCommand = KnowledgeCommand extends infer C
  ? C extends KnowledgeCommand
    ? Omit<C, 'workspace_id'>
    : never
  : never;

export default function KnowledgeWorkspace({
  workspaceId,
  actorId,
  canWrite,
  semantic = false,
}: {
  workspaceId: string;
  actorId: string;
  canWrite: boolean;
  semantic?: boolean;
}) {
  const [includeImages, setIncludeImages] = useState(false);
  const lifecycle = useRef<KnowledgeLifecycleHandle>(null);
  const [lifecycleBusy, setLifecycleBusy] = useState(false);
  const [filing, setFiling] = useState<Record<string, string>>({});
  const [collection, setCollection] = useState('');
  const collections = Array.from(new Set(Object.values(filing))).sort();
  const [review, setReview] = useState<IndexReview>();
  const [docs, setDocs] = useState<Docs>([]);
  const [jobs, setJobs] = useState<Jobs>([]);
  const [memories, setMemories] = useState<Memories>([]);
  const [citations, setCitations] = useState<Citations>([]);
  const [title, setTitle] = useState('');
  const [content, setContent] = useState('');
  const [visibility, setVisibility] = useState<'private' | 'workspace'>(
    'private',
  );
  const [media, setMedia] = useState<
    'text/plain' | 'text/markdown' | 'text/csv' | 'application/json'
  >('text/plain');
  const [query, setQuery] = useState('');
  const [method, setMethod] = useState<'text' | 'vector' | 'hybrid'>('text');
  const [preference, setPreference] = useState('');
  const [retention, setRetention] = useState(30);
  const [memoryVisibility, setMemoryVisibility] = useState<
    'private' | 'workspace'
  >('private');
  const [notice, setNotice] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [pending, setPending] = useState<Extract<
    WorkspaceCommand,
    { operation: 'ingest' }
  > | null>(null);
  const [rebuild, setRebuild] = useState<Extract<
    WorkspaceCommand,
    { operation: 'reindex' }
  > | null>(null);
  const command = useCallback(
    async (input: WorkspaceCommand) => {
      const response = await fetch('/api/ai/knowledge', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-ThinkFrame-Actor': actorId },
        redirect: 'error',
        body: JSON.stringify({ ...input, workspace_id: workspaceId }),
        cache: 'no-store',
      });
      if (!response.ok)
        throw new Error(
          'The request was not completed. Check the library before retrying.',
        );
      const data = knowledgeResponseSchema.parse(await response.json());
      if (data.operation !== input.operation)
        throw new Error('Unexpected response');
      return data;
    },
    [workspaceId, actorId],
  );
  const refresh = useCallback(async () => {
    setReview(undefined);
    const operations: Operation[] = ['documents', 'ingests', 'memories'];
    const result = await Promise.all(
      operations.map((operation) => command({ operation } as WorkspaceCommand)),
    );
    for (const item of result) {
      if (item.operation === 'documents') setDocs(item.data);
      if (item.operation === 'ingests') {
        setJobs(item.data);
        setRebuild((current) => current && item.data.some(
          (job) => job.id === current.id && job.document_id === current.document_id,
        ) ? null : current);
      }
      if (item.operation === 'memories') setMemories(item.data);
    }
  }, [command]);
  const refreshFiling = useCallback(async () => {
    const response = await command({ operation: 'filing' });
    if (response.operation === 'filing') {
      setFiling(
        Object.fromEntries(
          response.data.map((row) => [row.document_id, row.collection]),
        ),
      );
    }
  }, [command]);
  useEffect(() => {
    void refreshFiling().catch(() => setFiling({}));
  }, [refreshFiling]);
  useEffect(() => {
    void refresh().catch(() => setError('Knowledge is unavailable.'));
  }, [refresh]);
  async function perform(fn: () => Promise<void>) {
    setBusy(true);
    setError('');
    setNotice('');
    try {
      await fn();
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Request failed.');
    } finally {
      setBusy(false);
    }
  }
  async function reviewIndexes() {
    setReview(undefined);
    const result = await command({ operation: 'consolidate' });
    if (result.operation !== 'consolidate' || result.data.actor_id !== actorId ||
        result.data.workspace_id !== workspaceId) throw new Error('Review unavailable.');
    setReview(result.data);
  }

  async function clearIndex(doc: IndexReview['documents'][number]) {
    if (!doc.publication_id || !window.confirm(
      'Clear the local search index for “' + doc.title + '” (' + doc.id +
      ')? The document and keyword search will remain available. Rebuild to restore semantic search.',
    )) return;
    setReview(undefined);
    const result = await command({
      operation: 'invalidate_index', document_id: doc.id, publication_id: doc.publication_id,
      revision: doc.revision, confirm: true,
    });
    if (result.operation !== 'invalidate_index' || result.data.actor_id !== actorId ||
        result.data.workspace_id !== workspaceId || result.data.document_id !== doc.id ||
        result.data.publication_id !== doc.publication_id || result.data.revision !== doc.revision)
      throw new Error('Index change unconfirmed. Review current indexes.');
    setCitations([]);
    setNotice('The reviewed index was cleared. Any later rebuild is unaffected.');
    await refresh();
  }

  async function reindex(documentId: string) {
    if (!semantic || !canWrite || busy || lifecycleBusy || (rebuild && rebuild.document_id !== documentId)) return;
    if (!rebuild && jobs.some((job) => job.document_id === documentId &&
        (job.state === 'queued' || job.state === 'running' || job.state === 'reconciliation_required'))) {
      setNotice('This document already has an active or unresolved indexing job. Refresh the library to see the latest state.');
      return;
    }
    const input = rebuild ?? { operation: 'reindex' as const, id: crypto.randomUUID(), document_id: documentId };
    setRebuild(input);
    const result = await command(input);
    if (result.operation !== 'reindex' || result.data.id !== input.id ||
        result.data.document_id !== documentId) throw new Error('Unconfirmed index rebuild.');
    setRebuild(null);
    setNotice('Local index rebuild status: ' + result.data.state);
    await refresh();
  }
  async function upload(file: File) {
    if (!file.size || file.size > 32768)
      throw new Error('Select a document between 1 byte and 32 KiB.');
    if ((title || content) && !window.confirm('Replace the current document draft?')) return;
    const name = Array.from(file.name).slice(0, 160).join('');
    setIncludeImages(false);
    const kind = officePreviewKind(file.name);
    if (kind) {
      const bytes = new Uint8Array(await file.arrayBuffer());
      const result = await command({
        operation: 'office_preview',
        include_images: includeImages && ['docx', 'odt', 'pptx'].includes(kind),
        kind,
        content: btoa(String.fromCharCode(...bytes)),
      });
      if (result.operation !== 'office_preview')
        throw new Error('Document conversion failed.');
      setContent(result.data);
      setTitle(name);
      setMedia('text/plain');
      setVisibility('private');
      setNotice(
        'Review extracted body text before saving. Review cell values and slide text. Review any OCR excerpts. Formatting, formulas, notes and executable objects are omitted.',
      );
      return;
    }
    if (!/\.(txt|md|csv|json)$/i.test(file.name))
      throw new Error(
        'Only .txt, .md, .csv, .json, .png, .pdf, .docx, .pptx, .xlsx, .ods, .odp and .odt files are supported.',
      );
    const text = new TextDecoder('utf-8', {
      fatal: true,
    }).decode(await file.arrayBuffer());
    if (!text.trim() || text.includes('\0')) throw new Error('Choose a nonempty UTF-8 text document.');
    setTitle(name);
    setVisibility('private');
    setContent(text);
    setMedia(
      file.name.toLowerCase().endsWith('.csv')
        ? 'text/csv'
        : file.name.toLowerCase().endsWith('.json')
          ? 'application/json'
          : file.name.toLowerCase().endsWith('.md')
            ? 'text/markdown'
            : 'text/plain',
    );
  }
  async function ingest() {
    const input = pending ?? {
      operation: 'ingest' as const,
      id: crypto.randomUUID(),
      title,
      content,
      visibility,
      media_type: media,
    };
    setPending(input);
    const result = await command(input);
    if (result.operation !== 'ingest' || result.data.id !== input.id)
      throw new Error('Unexpected ingest result');
    setPending(null);
    setTitle('');
    setContent('');
    setMedia('text/plain');
    setVisibility('private');
    setIncludeImages(false);
    setNotice('Document ingestion status: ' + result.data.state);
    await refresh();
  }
  return (
    <div className="workspace-module">
      <h2>Knowledge and memory</h2>
      <ObjectiveIntakePanel key={workspaceId + ('knowledge')} workspace={workspaceId}
        origin={'knowledge'} draft={query} />
      <KnowledgeLifecyclePanel ref={lifecycle} workspace={workspaceId} actor={actorId}
        onBusy={setLifecycleBusy}
        onReindex={semantic && canWrite && !busy && !rebuild
          ? (id) => void perform(() => reindex(id)) : undefined}
        onChanged={async () => { setCitations([]); await Promise.all([refresh(), refreshFiling()]); }} />
      <p>
        {semantic
          ? 'Semantic vectors are generated by your configured local model.'
          : 'Disposable local embeddings only.'}{' '}
        Text and Markdown remain untrusted source material. Sharing is explicit,
        and memories expire.
      </p>
      {error && <p role="alert">{error}</p>}
      {notice && <p role="status">{notice}</p>}
      {semantic && canWrite && (
        <section>
          <button type="button" disabled={busy || lifecycleBusy} onClick={() => void perform(reviewIndexes)}>
            Review duplicates and local indexes
          </button>
          {review && <>
            <p>Exact copies and similar documents at 85% or higher. This review leaves your sources unchanged.</p>
            {review.truncated && <p>Only a subset of sources or matches is shown.</p>}
            {!review.matches.length && <p>No matches found in this review.</p>}
            <ul>{review.matches.map((pair) => (
              <li key={pair.kind + pair.left_id + pair.right_id}>
                {pair.method === 'exact' ? 'Exact copy' : (pair.similarity * 100).toFixed(1) + '% similarity'}
                {[pair.left_id, pair.right_id].map((id) => (
                  <button type="button" key={id} disabled={busy || lifecycleBusy}
                    onClick={() => lifecycle.current?.readTarget({ source_kind: pair.kind, source_id: id })}>
                    Inspect {review.documents.find((d) => d.id === id)?.title ?? pair.kind} · {id}
                  </button>
                ))}
              </li>
            ))}</ul>
            <h3>Local search indexes</h3>
            <p>Clearing an index keeps the document and keyword search. Rebuild to restore semantic search.</p>
            <ul>{review.documents.map((doc) => (
              <li key={doc.id}>{doc.title} · {doc.id}{' '}
                {doc.publication_id ? (
                  <button type="button" disabled={busy || lifecycleBusy}
                    onClick={() => void perform(() => clearIndex(doc))}>Clear index…</button>
                ) : 'No index available to clear'}
              </li>
            ))}</ul>
            <button type="button" onClick={() => setReview(undefined)}>Close review</button>
          </>}
        </section>
      )}
      {semantic && canWrite && rebuild && !busy && (
        <aside>
          <p>Unconfirmed index rebuild {rebuild.id} for document {rebuild.document_id}.
            Refresh to check the queue. Abandoning a retry does not cancel a submitted job.</p>
          <button disabled={lifecycleBusy} onClick={() => void perform(() => reindex(rebuild.document_id))}>
            Retry same rebuild
          </button>
          <button onClick={() => setRebuild(null)}>Abandon rebuild retry</button>
        </aside>
      )}
      <button
        className="button-secondary"
        disabled={busy}
        onClick={() => void perform(refresh)}
      >
        Refresh library
      </button>
      {canWrite && (
        <form
          onSubmit={(e) => {
            e.preventDefault();
            void perform(ingest);
          }}
        >
          <h3>Add document</h3>
          <p>32 KiB UTF-8 document limit. Documents expire after 30 days.</p>
          <label>
            <input
              type="checkbox"
              disabled={busy || !!pending}
              checked={includeImages}
              onChange={(e) => setIncludeImages(e.target.checked)}
            />
            Include English OCR for up to three embedded DOCX, ODT or PPTX PNGs.
            Full images can include hidden or cropped text.
          </label>
          <label>
            Text, Markdown, CSV, JSON, DOCX, PPTX, XLSX, ODT, ODS, ODP, PDF or PNG.
            Optional English OCR supports PNG and scanned and mixed pages in
            PDFs up to three pages long. Review extracted text for missing
            content and errors.
            <input
              type="file"
              accept=".txt,.md,.csv,.json,.docx,.odt,.ods,.odp,.pdf,.png,.pptx,.xlsx"
              disabled={busy || !!pending}
              onChange={(e) => {
                const f = e.target.files?.[0];
                e.target.value = '';
                if (f) void perform(() => upload(f));
              }}
            />
          </label>
          <label>
            {['text/csv', 'application/json'].includes(media) && (
              <span>
                Structured files are indexed as readable text. Both the upload
                and converted text must fit 32 KiB.
              </span>
            )}
            Document title
            <input
              required
              value={title}
              maxLength={160}
              disabled={busy || !!pending}
              onChange={(e) => setTitle(e.target.value)}
            />
          </label>
          <label>
            Document format
            <select
              value={media}
              disabled={busy || !!pending}
              onChange={(e) => setMedia(e.target.value as typeof media)}
            >
              <option value="text/plain">Plain text</option>
              <option value="text/markdown">Markdown</option>
              <option value="text/csv">CSV</option>
              <option value="application/json">JSON</option>
            </select>
          </label>
          <label>
            Document content
            <textarea
              required
              value={content}
              maxLength={32768}
              disabled={busy || !!pending}
              onChange={(e) => setContent(e.target.value)}
            />
          </label>
          <label>
            Document visibility
            <select
              value={visibility}
              disabled={busy || !!pending}
              onChange={(e) =>
                setVisibility(
                  e.target.value === 'workspace' ? 'workspace' : 'private',
                )
              }
            >
              <option value="private">Private</option>
              <option value="workspace">Workspace</option>
            </select>
          </label>
          <button
            className="button-primary"
            disabled={busy || (!pending && (!title.trim() || !content.trim()))}
          >
            {pending ? 'Retry same document' : 'Ingest document'}
          </button>
          {pending && (
            <button
              type="button"
              disabled={busy}
              onClick={() => {
                setPending(null);
                void perform(refresh);
              }}
            >
              Abandon retry and refresh
            </button>
          )}
        </form>
      )}
      <section>
        <h3>Documents</h3>
        <label>
          My collection
          <select
            value={collection}
            onChange={(event) => {
              setCollection(event.target.value);
              setCitations([]);
            }}
          >
            <option value="">All visible documents</option>
            {collections.map((label) => (
              <option key={label}>{label}</option>
            ))}
          </select>
        </label>
        <p>
          Filing changes only your view. Search ranks results within the
          selected collection.
        </p>
        <datalist id="collection-labels">
          {collections.map((label) => (
            <option key={label} value={label} />
          ))}
        </datalist>
        {semantic && canWrite && <p>Review a document you own to rebuild its local search index.</p>}
        {docs.length === 0 && <p>No accessible documents.</p>}
        <ul>
          {docs
            .filter((d) => !collection || filing[d.id] === collection)
            .map((d) => (
              <li key={d.id}>
                <strong>{d.title}</strong> — {d.visibility};{' '}
                {jobs.find((j) => j.document_id === d.id)?.state ?? 'stored'}
                <form
                  key={filing[d.id] ?? ''}
                  onSubmit={(event) => {
                    event.preventDefault();
                    const label = String(
                      new FormData(event.currentTarget).get('collection') ?? '',
                    ).trim();
                    void perform(async () => {
                      await command({
                        operation: 'file',
                        document_id: d.id,
                        collection: label || null,
                      });
                      await refreshFiling();
                      setCollection('');
                      setCitations([]);
                    });
                  }}
                >
                  <label>
                    Personal collection
                    <input
                      name="collection"
                      list="collection-labels"
                      maxLength={80}
                      placeholder="Blank removes filing"
                      defaultValue={filing[d.id] ?? ''}
                    />
                  </label>
                  <button disabled={busy}>Save collection</button>
                </form>
                <p>Expires {new Date(d.expires_at).toLocaleString()}</p>
                <button className="button-secondary" disabled={busy || lifecycleBusy}
                  onClick={() => lifecycle.current?.readTarget({ source_kind: 'document', source_id: d.id })}>
                  {semantic && canWrite ? 'Review source and index' : 'Review source retention or deletion'}
                </button>
              </li>
            ))}
        </ul>
      </section>
      <form
        onSubmit={(e) => {
          e.preventDefault();
          void perform(async () => {
            const res = await command({
              operation: 'search',
              query,
              method,
              ...(collection ? { collection } : {}),
            });
            if (res.operation === 'search') setCitations(res.data);
          });
        }}
      >
        <h3>Retrieve citations</h3>
        <label>
          Search query
          <input
            value={query}
            required
            maxLength={256}
            onChange={(e) => setQuery(e.target.value)}
          />
        </label>
        <label>
          Retrieval method
          <select
            value={method}
            onChange={(e) => {
              const value = e.target.value;
              if (value === 'text' || value === 'vector' || value === 'hybrid') setMethod(value);
              setCitations([]);
            }}
          >
            <option value="text">Full text</option>
            <option value="vector">Local vector</option>
            <option value="hybrid">Full text and local vector</option>
          </select>
        </label>
        <button className="button-primary" disabled={busy || !query.trim()}>
          Search documents
        </button>
      </form>
      <section aria-label="Citations">
        <ul>
          {citations.map((c) => (
            <li key={c.document_id + ':' + c.ordinal}>
              <p>{c.content}</p>
              <small>
                Document {c.document_id}, revision {c.revision}, chunk{' '}
                {c.ordinal}, character {c.start_character}
              </small>
              <button type="button" disabled={busy || lifecycleBusy} onClick={() => lifecycle.current?.readTarget({ source_kind: 'document', source_id: c.document_id, ordinal: c.ordinal })}>Read current exact citation</button>
            </li>
          ))}
        </ul>
      </section>
      <section>
        <h3>Remembered preferences</h3>
        <button type="button" disabled={busy || lifecycleBusy}
          onClick={() => void perform(async () => {
            const result = await command({ operation: 'memories' });
            if (result.operation !== 'memories') throw new Error('Preferences unavailable.');
            setMemories(result.data);
            const own = result.data.filter(row => row.author_id === actorId && Date.parse(row.expires_at) > Date.now());
            if (!own.length) return setNotice('No personal preferences on this page.');
            const file = new Blob([JSON.stringify(own, null, 2)], { type: 'application/json' });
            const link = document.createElement('a');
            link.href = URL.createObjectURL(file);
            link.download = 'thinkframe-preferences.json';
            link.click();
            window.setTimeout(() => URL.revokeObjectURL(link.href), 10000);
            setNotice('Prepared ' + own.length + ' personal preferences from the latest page.');
          })}>Download my preferences from this page</button>
        {canWrite && (
          <form
            onSubmit={(e) => {
              e.preventDefault();
              void perform(async () => {
                await command({
                  operation: 'remember',
                  content: preference,
                  visibility: memoryVisibility,
                  retention_days: retention,
                });
                setPreference('');
                await refresh();
              });
            }}
          >
            <label>
              Preference
              <textarea
                required
                maxLength={1024}
                value={preference}
                onChange={(e) => setPreference(e.target.value)}
              />
            </label>
            <label>
              Memory visibility
              <select
                value={memoryVisibility}
                onChange={(e) =>
                  setMemoryVisibility(
                    e.target.value === 'workspace' ? 'workspace' : 'private',
                  )
                }
              >
                <option value="private">Private</option>
                <option value="workspace">Workspace</option>
              </select>
            </label>
            <label>
              Retention days
              <input
                type="number"
                min={1}
                max={90}
                required
                value={retention}
                onChange={(e) => setRetention(Number(e.target.value))}
              />
            </label>
            <button
              className="button-primary"
              disabled={busy || !preference.trim()}
            >
              Remember preference
            </button>
          </form>
        )}
        <ul>
          {memories.map((m) => (
            <li key={m.id}>
              <p>{m.content}</p>
              {canWrite && m.author_id === actorId && <details>
                <summary>Edit preference</summary>
                <form onSubmit={(event) => {
                  event.preventDefault();
                  const text = String(new FormData(event.currentTarget).get('preference') ?? '').trim();
                  if (!text || text === m.content) return;
                  if (!window.confirm('Replace this ' + m.visibility +
                    ' preference? Its expiry stays the same. References to the previous version will stop resolving.')) return;
                  void perform(async () => {
                    await command({ operation: 'replace_memory', id: m.id, content: text,
                      visibility: m.visibility, expires_at: m.expires_at });
                    setMemories(rows => rows.filter(row => row.id !== m.id));
                    await refresh();
                    setNotice('Preference replaced.');
                  });
                }}>
                  <label>Updated preference
                    <textarea name="preference" required maxLength={1024} defaultValue={m.content}
                      disabled={busy || lifecycleBusy} />
                  </label>
                  <button type="submit" disabled={busy || lifecycleBusy}>Save changes</button>
                </form>
              </details>}
              <small>
                {m.visibility}; expires{' '}
                {new Date(m.expires_at).toLocaleString()}
              </small>
              <button className="button-secondary" disabled={busy || lifecycleBusy}
                onClick={() => lifecycle.current?.readTarget({ source_kind: 'memory', source_id: m.id })}>
                Review memory retention or deletion
              </button>
            </li>
          ))}
        </ul>
      </section>
    </div>
  );
}
