'use client';
import Installations from './installations';
import MarketplaceGovernance from './marketplace-governance';

import ArtifactDelivery from './artifact-delivery';
import ProjectBoard from './project-board';
import { useEffect, useRef, useState } from 'react';
import {
  contentSchema,
  libraryCommand,
  versions,
  type LibraryCommand,
  type Version,
} from '@/lib/library';

export default function ProjectLibrary({
  workspaceId,
  kind,
  read,
  open,
  disabled,
  standalone = false,
}: {
  workspaceId: string;
  kind: Version['kind'];
  read: () => Version['content'];
  open: (content: Version['content']) => void;
  disabled: boolean;
  standalone?: boolean;
}) {
  const scope = { workspace_id: workspaceId, kind };
  const [title, setTitle] = useState('');
  const [project, setProject] = useState('Personal');
  const [base, setBase] = useState<Version | null>(null);
  const [rows, setRows] = useState<Version[]>([]);
  const [page, setPage] = useState<Extract<
    LibraryCommand,
    { offset?: number }
  > | null>(null);
  const [message, setMessage] = useState('');
  const [busy, setBusy] = useState(false);
  const identity = workspaceId + ':' + kind;
  const current = useRef(identity); current.current = identity;
  const active = useRef(false);
  const pendingRequest = useRef<AbortController | undefined>(undefined);
  useEffect(() => {
    active.current = true; setRows([]); setBase(null); setPage(null); setTitle(''); setProject('Personal'); setBusy(false); setMessage('');
    return () => { active.current = false; pendingRequest.current?.abort(); pendingRequest.current = undefined; };
  }, [identity]);
  async function downloadDocument(row: Version, format: string) {
    if (!active.current || pendingRequest.current || row.kind !== 'artifact') return;
    const controller = new AbortController();
    pendingRequest.current = controller;
    setBusy(true);
    try {
      const response = await fetch('/api/ai/library', {
        method: 'POST', redirect: 'error', cache: 'no-store',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ ...scope, operation: 'export_document', id: row.id, revision: row.revision, format }),
        signal: AbortSignal.any([controller.signal, AbortSignal.timeout(18000)]),
      });
      const blob = response.ok ? await response.blob() : null;
      if (pendingRequest.current !== controller || !active.current || current.current !== identity) return;
      if (response.status === 409) { setMessage('Version changed. Reload the current artifact.'); return; }
      if (!blob || blob.type !== 'application/octet-stream' || !blob.size || blob.size > 393216) throw Error();
      const link = document.createElement('a');
      link.href = URL.createObjectURL(blob);
      link.download = `thinkframe-v${row.revision}.${format}`;
      document.body.append(link);
      link.click();
      link.remove();
      setTimeout(() => URL.revokeObjectURL(link.href), 30000);
      setMessage('Download requested for saved version ' + row.revision + '.');
    } catch {
      if (pendingRequest.current === controller) setMessage('Export unavailable. Try DOCX for Unicode or long text.');
    } finally {
      if (pendingRequest.current === controller) { pendingRequest.current = undefined; setBusy(false); }
    }
  }
  async function request(build: () => LibraryCommand) {
    if (!active.current || pendingRequest.current) return;
    const controller = new AbortController(); pendingRequest.current = controller;
    setBusy(true);
    try {
      const cmd = libraryCommand.parse(build());
      const response = await fetch('/api/ai/library', {
        method: 'POST',
        body: JSON.stringify(cmd),
        cache: 'no-store',
        headers: { 'Content-Type': 'application/json' },
        signal: AbortSignal.any([controller.signal, AbortSignal.timeout(18000)]),
      });
      if (!active.current || current.current !== identity || pendingRequest.current !== controller) return;
      if (!response.ok) {
        setMessage(
          response.status === 409
            ? 'Version changed. Open the latest copy before editing.'
            : 'Operation unconfirmed. Refresh your library. Publishing requires an administrator.',
        );
        return;
      }
      const data = versions.parse((await response.json()).data);
      if (!active.current || current.current !== identity || pendingRequest.current !== controller) return;
      if (data.some((row) => row.workspace_id !== workspaceId || row.kind !== kind) ||
        (cmd.operation === 'save' && (data.length !== 1 || data[0].id !== cmd.id || data[0].revision !== cmd.revision + 1)) ||
        (cmd.operation === 'delete' && data.length !== 0) ||
        ((cmd.operation === 'publish' || cmd.operation === 'withdraw') && (data.length !== 1 || data[0].id !== cmd.id ||
          data[0].revision !== cmd.revision || data[0].published !== (cmd.operation === 'publish')))) throw Error();
      if (cmd.operation === 'restore_document') {
        const source = rows.find(row => row.id === cmd.id && row.revision === cmd.source_revision);
        const saved = data[0];
        if (data.length !== 1 || !source || saved.id !== source.id || saved.actor_id !== cmd.actor_id ||
            saved.revision !== cmd.revision + 1 || saved.published || saved.project !== source.project ||
            saved.title !== source.title || !('text' in saved.content) || !('text' in source.content) ||
            saved.content.studio !== source.content.studio || saved.content.text !== source.content.text) throw Error();
        if (base?.id === cmd.id) setBase(null);
        setRows([]); setPage(null);
        setMessage(`Restored v${source.revision} as v${saved.revision}. Your editor draft is unchanged.`);
        return;
      }
      if (
        cmd.operation === 'history' ||
        cmd.operation === 'browse' ||
        cmd.operation === 'market'
      ) {
        setPage(cmd);
        setRows(data);
        setMessage(data.length ? '' : 'No items on this page.');
      } else {
        setPage(null);
        setRows([]);
        if (cmd.operation === 'save' && data[0]) setBase(data[0]);
        if (cmd.operation === 'delete') setBase(null);
        setMessage('Library updated. Browse to see the latest versions.');
      }
    } catch {
      if (active.current && current.current === identity && pendingRequest.current === controller) {
        setRows([]); setPage(null); setBase(null); setMessage('Operation unconfirmed. Read current private versions before another decision; no mutation retry was sent.');
      }
    } finally {
      if (pendingRequest.current === controller) pendingRequest.current = undefined;
      if (active.current && current.current === identity) setBusy(false);
    }
  }

  async function importFile(file: File) {
    try {
      if (file.size > 65536) throw Error();
      const content = contentSchema.parse(JSON.parse(await file.text()));
      if (!active.current || current.current !== identity) return;
      if (
        kind !==
        ('plan' in content
          ? 'workflow'
          : 'objective' in content
            ? 'agent'
            : 'artifact')
      )
        throw Error();
      open(content);
      setBase(null);
      setMessage('Imported into the editor. Review before saving or running.');
    } catch {
      setMessage('Choose a valid ThinkFrame export up to 64 KiB.');
    }
  }

  return (
    <details open={standalone}>
      <summary>Project library · {kind} versions</summary>
      <fieldset disabled={disabled || busy}>
        <legend>Private local storage</legend>
        {kind !== 'artifact' && (
          <Installations
            key={kind + workspaceId}
            kind={kind}
            workspace={workspaceId}
          />
        )}
        {kind === 'artifact' && (
          <ArtifactDelivery
            key={workspaceId}
            workspaceId={workspaceId}
            saved={base}
          />
        )}
        {kind === 'artifact' && (
          <ProjectBoard
            workspaceId={workspaceId}
            saved={base}
            copy={(content) => {
              setBase(null);
              open(content);
            }}
          />
        )}
        <label>
          Project
          <input
            value={project}
            maxLength={80}
            onChange={(event) => setProject(event.target.value)}
          />
        </label>
        <label>
          Title
          <input
            value={title}
            maxLength={100}
            onChange={(event) => setTitle(event.target.value)}
          />
        </label>
        <button
          type="button"
          onClick={() =>
            void request(() => ({
              ...scope,
              operation: 'save',
              id: crypto.randomUUID(),
              revision: 0,
              title,
              project,
              content: read(),
            }))
          }
        >
          Save new copy
        </button>
        {base && (
          <button
            type="button"
            onClick={() =>
              void request(() => ({
                ...scope,
                operation: 'save',
                id: base.id,
                revision: base.revision,
                title,
                project,
                content: read(),
              }))
            }
          >
            Save revision of {base.title} v{base.revision}
          </button>
        )}
        <label>
          Import JSON
          <input
            type="file"
            accept=".json"
            onChange={(event) => {
              const file = event.target.files?.[0];
              event.target.value = '';
              if (file) void importFile(file);
            }}
          />
        </label>
        <button
          type="button"
          onClick={() =>
            void request(() => ({ ...scope, operation: 'browse' }))
          }
        >
          My projects
        </button>
        {kind !== 'artifact' && (
          <button
            type="button"
            onClick={() =>
              void request(() => ({ ...scope, operation: 'market' }))
            }
          >
            Workspace marketplace
          </button>
        )}
        <p role="status">{message}</p>
        {rows.map((row) => (
          <details key={row.actor_id + row.id + row.revision}>
            <summary>
              {row.project} / {row.title} · v{row.revision}
              {row.published ? ' · published' : ''}
            </summary>
            <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
              {JSON.stringify(row.content, null, 2)}
            </pre>
            <a
              download={'thinkframe-' + kind + '.json'}
              href={
                'data:application/json,' +
                encodeURIComponent(JSON.stringify(row.content))
              }
            >
              Export
            </a>
            {page?.operation === 'history' && row.kind === 'artifact' && row.restore && (
              <button type="button" onClick={() => {
                const review = row.restore;
                if (!review || !window.confirm(`Restore v${row.revision} after v${review.revision}? This saves the displayed project, title and content as a new private version. Your editor draft is unchanged.`)) return;
                void request(() => ({
                  workspace_id: workspaceId, actor_id: row.actor_id, kind: 'artifact', id: row.id,
                  operation: 'restore_document', confirmed: true, source_revision: row.revision, ...review,
                }));
              }}>Restore v{row.revision} as v{row.restore.revision + 1}</button>
            )}
            {page?.operation === 'browse' && row.kind === 'artifact' && (
              <fieldset disabled={busy || disabled}>
                <legend>Download saved version {row.revision}</legend>
                <p>PDF uses local fonts for multilingual text. Choose DOCX if a character is unavailable.</p>
                {['docx', 'pdf', 'xlsx', 'pptx'].map(format =>
                  <button type="button" key={format} onClick={() => void downloadDocument(row, format)}>
                    {format.toUpperCase()}
                  </button>)}
              </fieldset>
            )}
            {page?.operation === 'market' ? (
              <button
                type="button"
                onClick={() => {
                  setTitle(row.title);
                  void request(() => ({
                    ...scope,
                    operation: 'save',
                    id: crypto.randomUUID(),
                    revision: 0,
                    project,
                    title: row.title,
                    content: row.content,
                  }));
                }}
              >
                Save detached private copy
              </button>
            ) : (
              <>
                <button
                  type="button"
                  onClick={() => {
                    setBase(page?.operation === 'history' ? null : row);
                    setTitle(row.title);
                    setProject(row.project);
                    open(row.content);
                    setMessage('Loaded into the editor. Nothing has run.');
                  }}
                >
                  Load into editor
                </button>
                {page?.operation === 'browse' && (
                  <>
                    <button
                      type="button"
                      onClick={() =>
                        void request(() => ({
                          ...scope,
                          operation: 'history',
                          id: row.id,
                        }))
                      }
                    >
                      Version history
                    </button>
                    {kind !== 'artifact' && <p>Use publication and private sharing controls below to review this version, its audience and the current listing revision.</p>}
                    <button
                      type="button"
                      onClick={() => {
                        if (
                          confirm(
                            'Permanently remove every version and listing of this item?',
                          )
                        )
                          void request(() => ({
                            ...scope,
                            operation: 'delete',
                            id: row.id,
                            revision: row.revision,
                          }));
                      }}
                    >
                      Delete all versions
                    </button>
                  </>
                )}
              </>
            )}
          </details>
        ))}
        {page && (
          <>
            <button
              type="button"
              disabled={!page.offset}
              onClick={() =>
                void request(() => ({
                  ...page,
                  offset: Math.max(0, (page.offset ?? 0) - 30),
                }))
              }
            >
              Previous
            </button>
            <button
              type="button"
              disabled={rows.length < 30}
              onClick={() =>
                void request(() => ({
                  ...page,
                  offset: (page.offset ?? 0) + 30,
                }))
              }
            >
              Next
            </button>
          </>
        )}
      </fieldset>
      {kind !== 'artifact' && <MarketplaceGovernance key={workspaceId + kind} workspace={workspaceId} kind={kind} />}
    </details>
  );
}
